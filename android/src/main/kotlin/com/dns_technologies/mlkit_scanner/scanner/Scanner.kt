package com.dns_technologies.mlkit_scanner.scanner

import android.os.Handler
import android.util.Log
import androidx.annotation.MainThread
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.dns_technologies.mlkit_scanner.PluginConstants
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Camera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraAvailability
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewDescription
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraStreamOptions
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import com.dns_technologies.mlkit_scanner.scanner.models.RecognizeVisorCropRect
import com.dns_technologies.mlkit_scanner.utils.ExceptionCollector
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.android.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus
import kotlinx.coroutines.suspendCancellableCoroutine

/** Coordinates camera capture, controls, recognition and resource lifetime. */
@MainThread
internal class Scanner(
    /** Camera adapter owned by this scanner until terminal disposal. */
    private val camera: Camera,
    /** Recognition backend whose resources outlive individual capture leases. */
    private val analyzer: ImageBarcodeAnalyzer,
    /** Dispatcher used to deliver analysis results on the main thread. */
    private val mainHandler: Handler,
    /** Called with this scanner and the reason for shutdown after terminal cleanup has been attempted. */
    private val onReleased: (Scanner, Throwable) -> Unit,
    /** Called on the main thread with the selected consumer ID and a recognized barcode. */
    private val onResult: (Int, List<Barcode>) -> Unit = { _, _ -> },
    /** Coroutine scope for camera controls and result delivery until scanner disposal. */
    private val scope: CoroutineScope = createScope(),
    /** Called with this scanner and its new preview metadata, or null metadata when the output is withdrawn. */
    private val onPreviewChanged: (Scanner, CameraPreviewDescription?) -> Unit = { _, _ -> },
) {
    /** Completes once owned camera and preview resources finish asynchronous disposal. */
    val disposal: Deferred<Unit>
        get() = camera.disposal

    init {
        camera.onPreviewChanged = { description ->
            if (!isDisposed) onPreviewChanged(this, description)
        }
        camera.setFrameReceiver(null)
    }
    /** Selected camera consumer, or null while the camera has no owner. */
    private var view: ScannerConsumer? = null
    /** Identifier of the borrowed consumer, or null after its selection is revoked. */
    val viewId: Int?
        get() = view?.viewId

    /** Last acknowledged settings, retained across a device interruption or a rejected change. */
    private var confirmedConfiguration: ScannerConfiguration? = null
    /** Which controls can be reused without another camera request. */
    private var controls = ControlState.Unknown
    /** Settings still known to match the hardware zoom and torch. */
    private val appliedConfiguration: ScannerConfiguration?
        get() = when (controls) {
            ControlState.Applied, ControlState.FocusChanged -> confirmedConfiguration
            ControlState.Unknown, ControlState.Interrupted -> null
        }
    /** Confirmed target in frames per second, or null while the device cannot report it. */
    private val activeFps: Int? get() = camera.targetFps?.takeIf { it > 0 }
    /** Latest recognition region, published from controls to the analysis worker. */
    @Volatile private lateinit var cropArea: RecognizeVisorCropRect
    /** Frame processing and recognition subscriptions shared across camera captures. */
    private val analysis = FrameAnalysis(camera, analyzer) { cropArea }

    /** Terminal failure published to control and analysis threads. */
    @Volatile private var closeCause: Throwable? = null
    /** Current camera-control coroutine, replaced or cancelled by subsequent work. */
    private var operation: Deferred<*>? = null
    /** Whether the pending control is a focus request that another gesture may replace. */
    private var operationIsFocus = false
    /** Active subscription lifetime used to reject queued results from older scans. */
    private var scan: Scan? = null
    /** Identity of the capture whose settings are still unconfirmed. */
    private var pendingCapture: Any? = null
    /** Configuration work that must be cancelled when the camera closes. */
    private var captureControls: Job? = null
    /** Activity lifecycle borrowed for camera binding until detachment. */
    private var lifecycleOwner: LifecycleOwner? = null
    /** Whether terminal cleanup has revoked further scanner work. */
    val isDisposed: Boolean
        get() = closeCause != null

    /** Selects the camera consumer; release may interrupt an unfinished capture. */
    fun select(target: ScannerConsumer) {
        check(!isDisposed) { "Scanner is disposed" }

        pendingCapture = null
        cancelOperation()
        pauseScan()

        if (view !== target && camera.isReady) camera.refreshPreview()
        view = target
        camera.updateGeometry(target.size)
    }

    /**
     * Starts capture with camera permission already granted.
     * Returns all recoverable rejections, or null when no adjustment was needed.
     */
    suspend fun capture(configuration: ScannerConfiguration): List<SettingRejection<*>>? {
        if (viewId == null) return null
        if (controls == ControlState.Interrupted) controls = ControlState.Unknown
        val capture = Any()
        pendingCapture = capture
        // Camera2 may still deliver frames from the previous zoom, AF or torch configuration.
        analysis.pause()
        val rejections = runOperation { id ->
            currentCoroutineContext().ensureActive()
            val rate = prepareStream(configuration)
            cropArea = configuration.cropArea
            val result = applyControls(id, configuration, rate)
            if (pendingCapture !== capture) throw CancellationException("Camera configuration was interrupted")
            analyzer.barcodeFormats = configuration.barcodeFormats
            pendingCapture = null
            scan?.resumeIfReady()
            result
        }
        if (pendingCapture === capture) throw CancellationException("Camera configuration was interrupted")
        return rejections?.takeIf { it.isNotEmpty() }
    }

    /** Opens the requested stream. Only a rate change on an otherwise unchanged stream can fail independently. */
    private suspend fun prepareStream(configuration: ScannerConfiguration): SettingRejection<Int>? {
        val previous = appliedConfiguration
        val stream = configuration.stream
        val rateOnly = previous != null && previous.camera == configuration.camera &&
            previous.stream.fps != stream.fps && previous.stream.copy(fps = stream.fps) == stream
        return applySetting("fps", stream.fps, fallback = { if (rateOnly) activeFps ?: previous?.stream?.fps else null }) {
            awaitCameraReady(configuration)
            activeFps ?: stream.fps
        }
    }

    /** Reports a change in analysis dimensions when the active camera exposes its frame size. */
    private fun adjustedResolution(stream: CameraStreamOptions) = camera.analysisSize
        ?.takeIf { it.width != stream.width || it.height != stream.height }
        ?.let { SettingRejection("resolution", it) }

    /**
     * Confirms the capture settings together after all independent controls have run.
     * A reopened device must restore its retained controls before recognition can resume.
     */
    private suspend fun applyControls(
        id: Int,
        configuration: ScannerConfiguration,
        streamRate: SettingRejection<Int>? = null,
    ): List<SettingRejection<*>> {
        val context = currentCoroutineContext()
        context.ensureActive()
        val job = context[Job]
        captureControls = job
        try {
            val stream = configuration.stream
            val rate = if (controls == ControlState.Interrupted) applyFrameRate(id, stream.fps) else streamRate
            // Focus reset can wait for a camera frame, so apply framing first.
            val zoom = applyZoom(id, configuration.zoomRatio)
            resetFocus(id)
            val torch = applyTorch(id, configuration.torchEnabled)

            context.ensureActive()
            if (!camera.isReady) throw CancellationException("Camera configuration was interrupted")
            confirmedConfiguration = configuration.copy(
                cropArea = cropArea,
                stream = stream.copy(fps = rate?.actual ?: stream.fps),
                zoomRatio = zoom?.actual ?: configuration.zoomRatio,
                torchEnabled = torch?.actual ?: configuration.torchEnabled,
            )
            controls = ControlState.Applied
            return listOfNotNull(rate, adjustedResolution(stream), zoom, torch)
        } finally {
            if (captureControls === job) captureControls = null
        }
    }

    /** Resets point focus when needed. A recoverable focus failure leaves other controls available. */
    private suspend fun resetFocus(id: Int) {
        if (controls == ControlState.Applied) return
        try {
            control(id, camera::resetFocus)
        } catch (error: PluginError.CameraError) {
            if (!camera.isReady || isDisposed) throw error
            Log.w(PluginConstants.LOG_TAG, "Camera focus reset failed", error)
        }
    }

    /** Updates the target frame rate and retains the rate accepted by the camera. */
    suspend fun setFrameRate(fps: Int) = updateControl { id ->
        val rejection = applyFrameRate(id, fps)
        confirmedConfiguration = confirmedConfiguration?.let { it.copy(stream = it.stream.copy(fps = rejection?.actual ?: fps)) }
        rejection
    }

    /** Updates the retained absolute zoom factor. */
    suspend fun setZoomRatio(value: Float) = updateControl { id ->
        val rejection = applyZoom(id, value)
        confirmedConfiguration = confirmedConfiguration?.copy(zoomRatio = rejection?.actual ?: value)
        rejection
    }

    /** Updates the retained torch state. */
    suspend fun setTorch(enabled: Boolean) = updateControl { id ->
        val rejection = applyTorch(id, enabled)
        confirmedConfiguration = confirmedConfiguration?.copy(torchEnabled = rejection?.actual ?: enabled)
        rejection
    }

    /** Reports the nearest supported target or retains the last confirmed rate on failure. */
    private suspend fun applyFrameRate(id: Int, fps: Int) =
        applySetting("fps", fps, fallback = { activeFps ?: confirmedConfiguration?.stream?.fps }) {
            control(id) { camera.setFrameRate(fps) }
            activeFps ?: fps
        }

    /** Retains the device's current zoom factor if a change fails. */
    private suspend fun applyZoom(id: Int, zoom: Float) =
        applySetting("zoomRatio", zoom, fallback = { camera.zoomRatio?.takeIf { it > 0 } }) {
            if (appliedConfiguration?.zoomRatio != zoom) control(id) { camera.setZoomRatio(zoom) }
            zoom
        }

    /** Retains the observed torch state on failure. A missing torch is always off. */
    private suspend fun applyTorch(id: Int, enabled: Boolean) =
        applySetting("torchEnabled", enabled, fallback = { if (it === PluginError.DeviceHasNotFlash) false else camera.torchEnabled }) {
            if (appliedConfiguration?.torchEnabled != enabled || camera.torchEnabled != enabled) {
                control(id) { camera.setTorch(enabled) }
            }
            enabled
        }

    /**
     * Returns null for an exact match and the actual value for a rejection or adjustment.
     * Session loss, failed restoration and unknown fallback values stop the operation.
     */
    private suspend fun <T : Any> applySetting(
        field: String,
        requested: T,
        fallback: (PluginError) -> T?,
        apply: suspend () -> T,
    ): SettingRejection<T>? {
        val actual = try {
            apply()
        } catch (error: PluginError) {
            if (!canRecover(error)) throw error
            val retained = fallback(error) ?: throw error
            return SettingRejection(field, retained, error)
        }
        return if (actual == requested) null else SettingRejection(field, actual)
    }

    /** Only individual control failures on a live camera permit the remaining changes to run. */
    private fun canRecover(error: PluginError): Boolean {
        if (isDisposed || !camera.isReady || controls == ControlState.Interrupted) return false
        return error is PluginError.CameraError || error === PluginError.InvalidArguments ||
            error === PluginError.DeviceHasNotFlash || error === PluginError.DeviceHasNotZoom
    }

    /**
     * Requests focus at a pixel offset from the viewport center. A nonpositive [resetDelayMs] locks focus.
     * A gesture can replace pending focus but is ignored while another control is busy.
     */
    fun focus(resetDelayMs: Long, offsetX: Float, offsetY: Float) {
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            if (operation != null && !operationIsFocus || !camera.isReady) return@launch
            try {
                if (controls == ControlState.Applied) controls = ControlState.FocusChanged
                runOperation(isFocus = true) { id ->
                    val size = view?.size ?: throw PluginError.CameraSessionDisposed
                    control(id) {
                        camera.focus(resetDelayMs, size.width / 2F + offsetX, size.height / 2F + offsetY)
                    }
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Log.w(PluginConstants.LOG_TAG, "Camera focus failed", error)
            }
        }
    }

    /** Starts or resumes recognition with a cooldown of [periodMs] milliseconds after each success. */
    fun startScan(periodMs: Int) {
        val id = viewId ?: return
        setScanPeriod(periodMs)
        if (scan == null) {
            scan = Scan(id)
        }
        scan?.resumeIfReady()
    }

    /** Revokes the subscription and invalidates analysis even if cancellation fails. */
    fun pauseScan() {
        val previous = scan
        scan = null
        val failures = ExceptionCollector()
        failures.attempt { previous?.cancel() }
        failures.attempt(analysis::pause)

        failures.throwIfFailed()
    }

    /** Publishes a new recognition crop for subsequent frames. */
    fun setCropArea(crop: RecognizeVisorCropRect) {
        cropArea = crop
        confirmedConfiguration = confirmedConfiguration?.copy(cropArea = crop)
    }

    /** Revokes the consumer without stopping the shared camera stream. */
    fun releaseCapture() {
        if (viewId == null) return
        view = null
        pendingCapture = null

        val failures = ExceptionCollector()
        failures.attempt(::cancelOperation)
        failures.attempt(::pauseScan)

        failures.throwIfFailed()
    }

    /** Applies the selected consumer's viewport size to the camera. */
    fun updateGeometry() {
        view?.let { camera.updateGeometry(it.size) }
    }

    /** Releases capture ownership and unbinds the reusable camera stream. */
    fun pauseCamera(retainPreview: Boolean) {
        invalidateCameraSettings()
        releaseCapture()
        camera.unbind()
        if (!retainPreview) camera.discardPreview()
    }

    /** Requests focus at the center of the recognition area, with an optional reset delay in milliseconds. */
    fun focusCropCenter(resetDelayMs: Long) {
        val size = view?.size ?: return
        val crop = cropArea
        focus(
            resetDelayMs,
            (crop.centerOffsetX * size.width / 2).toFloat(),
            (crop.centerOffsetY * size.height / 2).toFloat(),
        )
    }

    /** Borrows the Activity lifecycle, detaching any different previous owner. */
    fun attachActivity(lifecycle: Lifecycle) {
        if (isDisposed || lifecycleOwner?.lifecycle === lifecycle) return
        if (lifecycleOwner != null) detachActivity()
        lifecycleOwner =
            object : LifecycleOwner {
                override val lifecycle: Lifecycle = lifecycle
            }
    }

    /**
     * Detaches the Activity and releases its active capture.
     */
    fun detachActivity() {
        if (isDisposed) return
        lifecycleOwner = null
        val failures = ExceptionCollector()
        failures.attempt(::releaseCapture)
        failures.attempt(camera::unbind)
        failures.throwIfFailed()
    }

    /** Permanently releases scanner resources. Cleanup continues after a failure and reports the first error. */
    fun dispose(cause: Throwable = PluginError.CameraSessionDisposed) {
        if (isDisposed) return

        closeCause = cause
        analysis.stop()
        view = null
        pendingCapture = null
        lifecycleOwner = null
        val failures = ExceptionCollector()
        failures.attempt(::cancelOperation)
        failures.attempt(::pauseScan)

        failures.attempt(camera::dispose)
        failures.attempt(analysis::dispose)
        failures.attempt { scope.cancel() }
        failures.attempt { onReleased(this, cause) }
        failures.throwIfFailed()
    }

    /** Starts the camera for the borrowed Activity and waits until controls are available. */
    private suspend fun awaitCameraReady(configuration: ScannerConfiguration) {
        try {
            camera.bind(
                lifecycleOwner = lifecycleOwner ?: throw PluginError.CameraSessionDisposed,
                analysisExecutor = analysis.getOrCreateAnalysisExecutor(),
                onAvailabilityChanged = ::onAvailabilityChanged,
                onError = { error -> if (!isDisposed) dispose(error) },
                selection = configuration.camera,
                stream = configuration.stream,
            ).await()
        } catch (error: Exception) {
            if (error is CancellationException || error is PluginError.CameraError) throw error
            try {
                dispose(error)
            } catch (cleanup: Exception) {
                if (cleanup !== error) error.addSuppressed(cleanup)
            }
            throw error
        }
    }

    /** Restores the selected owner's controls before allowing frames from a reopened device. */
    private fun onAvailabilityChanged(availability: CameraAvailability) {
        if (isDisposed) return
        if (availability is CameraAvailability.Closed) {
            controls = if (view != null && pendingCapture == null && confirmedConfiguration != null) {
                ControlState.Interrupted
            } else {
                ControlState.Unknown
            }
            captureControls?.cancel()
            scan?.resumeIfReady()
            return
        }

        if (controls != ControlState.Interrupted) return
        val settings = confirmedConfiguration ?: return
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                runOperation { id ->
                    applyControls(id, settings)
                    scan?.resumeIfReady()
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                if (controls == ControlState.Interrupted) dispose(error)
            }
        }
    }

    /** Orders incremental changes after restoration without delaying a replacement capture. */
    private suspend fun <T> updateControl(action: suspend (Int) -> T): T? {
        if (controls == ControlState.Interrupted && camera.isReady) operation?.await()
        return runOperation(action = action)
    }

    /**
     * Applies a control to a ready camera and associates failures with [viewId].
     * Cancelling the operation also cancels its pending camera request.
     */
    private suspend fun control(viewId: Int, call: () -> Deferred<Unit>) {
        val context = currentCoroutineContext()
        context.ensureActive()
        if (!camera.isReady) throw PluginError.CameraError("Camera is not ready", viewId)
        try {
            // Carry failures as data to retain the original SDK exception across dispatchers.
            val failure = suspendCancellableCoroutine<Throwable?> { completion ->
                val pending = call()
                val listener = pending.invokeOnCompletion { completion.resume(it) }
                completion.invokeOnCancellation {
                    listener.dispose()
                    pending.cancel()
                }
            }
            failure?.let { throw it }
            context.ensureActive()
        } catch (error: Exception) {
            if (error is CancellationException && !context.isActive) throw error
            throw when (error) {
                is PluginError -> error
                else -> PluginError.CameraError("Camera operation failed", viewId, error)
            }
        }
    }

    /** Cancels superseded work and returns the result, or null if ownership is absent or revoked. */
    private suspend fun <T> runOperation(isFocus: Boolean = false, action: suspend (Int) -> T): T? {
        val id = viewId ?: return null
        val work = scope.async(start = CoroutineStart.LAZY) {
            try {
                action(id)
            } catch (error: PluginError.CameraError) {
                throw error.contextualize(id)
            }
        }
        val previous = operation
        operation = work
        operationIsFocus = isFocus
        try {
            if (previous != null) invalidateCameraSettings()
            previous?.cancel()
            work.start()
            return work.await()
        } catch (error: CancellationException) {
            if (operation === work) invalidateCameraSettings()
            closeCause?.let { throw it }
            if (operation === work) throw error
            return null
        } catch (error: Exception) {
            if (operation === work) invalidateCameraSettings()
            throw error
        } finally {
            if (operation === work) operation = null
            work.cancel()
        }
    }

    /** Ends the owner's work and keeps only settings still known to match the shared camera. */
    private fun cancelOperation() {
        val previous = operation
        operation = null
        if (previous != null || appliedConfiguration == null) {
            controls = ControlState.Unknown
            confirmedConfiguration = null
        }
        previous?.cancel()
    }

    /** Invalidates settings that must be restored before the camera can be reused. */
    private fun invalidateCameraSettings() {
        if (controls != ControlState.Interrupted) controls = ControlState.Unknown
    }

    /** Hardware state relative to the last successfully applied configuration. */
    private enum class ControlState {
        /** The next capture must confirm every control. */
        Unknown,
        /** All retained controls match the active camera. */
        Applied,
        /** Zoom and torch remain confirmed after a focus gesture. */
        FocusChanged,
        /** The device must restore its retained controls before delivering frames. */
        Interrupted,
    }

    /**
     * Recognition subscription for one capture. Queued results expire with this subscription,
     * even if the next capture uses the same consumer ID.
     *
     * @property id Consumer identifier attached to recognition results.
     */
    private inner class Scan(private val id: Int) {
        /** Main-thread result jobs cancelled independently for this scan subscription. */
        private val deliveries =
            CoroutineScope(
                scope.coroutineContext +
                    SupervisorJob(scope.coroutineContext[Job]) +
                    mainHandler.asCoroutineDispatcher()
            )
        /** Analysis listener owned exclusively by this scan lifetime. */
        private val subscription = subscribeToScanResults { barcodes ->
            deliveries.launch {
                if (scan === this@Scan && viewId == id && camera.isReady) onResult(id, barcodes)
            }
        }

        /** Enables analysis only for this selected, ready scan and drops stale deliveries. */
        fun resumeIfReady() {
            if (scan === this && viewId == id && camera.isReady) {
                if (pendingCapture == null && controls != ControlState.Interrupted) analysis.resume()
            } else {
                // Closing and reopening must not revive results from the previous camera stream.
                analysis.pause()
                deliveries.coroutineContext.cancelChildren()
            }
        }

        /** Cancels queued result delivery and unregisters the analysis listener. */
        fun cancel() {
            try {
                deliveries.cancel()
            } finally {
                subscription.cancel()
            }
        }
    }

    /** Sets the cooldown in milliseconds after a successful recognition. */
    fun setScanPeriod(periodMs: Int) = analysis.setScanPeriod(periodMs)

    /** Registers a listener for synchronous results on the analysis worker and returns its cancellation handle. */
    fun subscribeToScanResults(listener: OnScanResultListener): ScanResultSubscription =
        analysis.subscribe(listener)

    internal companion object {
        /** Builds owned resources and cleans up a camera if analyzer creation fails. */
        fun create(
            cameraFactory: () -> Camera,
            analyzerFactory: () -> ImageBarcodeAnalyzer,
            mainHandler: Handler,
            onReleased: (Scanner, Throwable) -> Unit,
            onResult: (Int, List<Barcode>) -> Unit,
            onPreviewChanged: (Scanner, CameraPreviewDescription?) -> Unit,
        ): Scanner {
            val camera = cameraFactory()
            var analyzer: ImageBarcodeAnalyzer? = null
            try {
                analyzer = analyzerFactory()
                return Scanner(camera, analyzer, mainHandler, onReleased, onResult,
                    onPreviewChanged = onPreviewChanged)
            } catch (error: Exception) {
                val failures = ExceptionCollector(error)
                failures.attempt(camera::dispose)
                failures.attempt { analyzer?.dispose() }
                failures.throwIfFailed()
                throw error
            }
        }

        /** Creates the scanner's main-thread supervisor with uncaught-error logging. */
        fun createScope(): CoroutineScope =
            MainScope() +
                CoroutineExceptionHandler { _, error ->
                    Log.e(PluginConstants.LOG_TAG, "Scanner failed", error)
                }
    }
}
