package com.dns_technologies.mlkit_scanner.scanner.components.camera.x

import android.content.Context
import android.graphics.PointF
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.TotalCaptureResult
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Build
import android.os.Looper
import android.util.Log
import android.util.Range
import android.util.Rational
import android.util.Size
import android.view.Display
import android.view.Surface
import androidx.annotation.MainThread
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera as AndroidXCamera
import androidx.camera.core.CameraState as AndroidXCameraState
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceOrientedMeteringPointFactory
import androidx.camera.core.UseCaseGroup
import androidx.camera.core.ViewPort
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.Observer
import com.dns_technologies.mlkit_scanner.PluginConstants
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.camera.*
import com.dns_technologies.mlkit_scanner.scanner.utils.ImageProxyNv21Converter
import com.dns_technologies.mlkit_scanner.utils.ExceptionCollector
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.view.TextureRegistry
import java.util.concurrent.CancellationException
import java.util.concurrent.ExecutionException
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred

/** Owns CameraX binding readiness, device controls and persistent preview output. */
@MainThread
@androidx.annotation.OptIn(ExperimentalCamera2Interop::class)
internal class XCamera(
    context: Context,
    createProducer: () -> TextureRegistry.SurfaceProducer,
    publish: (CameraPreviewDescription?) -> Unit = {},
    /** Supported lens choices for an explicit capture request. */
    private val cameras: (ProcessCameraProvider) -> List<CameraTarget> = CameraCatalog::available,
    /** Supplies the process camera provider for a new binding attempt. */
    private val providerLoader: () -> ListenableFuture<ProcessCameraProvider> = {
        ProcessCameraProvider.getInstance(context.applicationContext)
    },
) : Camera {
    override var onPreviewChanged: (CameraPreviewDescription?) -> Unit = publish
    /** Reusable NV21 conversion buffers shared by analysis frames. */
    private val nv21Converter = ImageProxyNv21Converter()
    /** Serial executor for CameraX state and preview callbacks. */
    private val mainExecutor = ContextCompat.getMainExecutor(context)
    /** System display source used to follow device rotation. */
    private val displayManager = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    /** Persistent Flutter texture output owned by this camera adapter. */
    private val output = CameraTextureOutput(createProducer, mainExecutor) { onPreviewChanged(it) }
    override val disposal: Deferred<Unit>
        get() = output.disposal

    /** Loaded process provider used to unbind only this adapter's use cases. */
    private var provider: ProcessCameraProvider? = null
    /** Analysis endpoint retained across temporary surface loss, or null for preview only. */
    private var frameReceiver: OnCameraFrame? = null
    /** Current binding phase shared with camera and analysis callbacks. */
    @Volatile private var state: BindingState = Idle()
    /** The currently attached use cases, if any. */
    private val binding: Binding? get() = state as? Binding
    /** Latest preview viewport size, published to the analysis worker. */
    @Volatile private lateinit var previewSize: Size
    /** Completion shared by callers waiting for the current binding to open. */
    private var readiness = CompletableDeferred<Unit>()
    override val torchEnabled: Boolean?
        get() = binding?.camera?.cameraInfo?.torchState?.value?.let { it == androidx.camera.core.TorchState.ON }
    override val zoomRatio: Float?
        get() = binding?.camera?.cameraInfo?.zoomState?.value?.zoomRatio
    override val targetFps: Int?
        get() = binding?.targetFps
    override val analysisSize: Size?
        get() = binding?.outputs?.analysis?.resolutionInfo?.resolution
    override val isReady: Boolean
        get() = binding?.isReady == true
    /** Current default-display rotation. */
    private val rotation: Int
        get() = displayManager.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: Surface.ROTATION_0

    /** Updates both use cases when the default display rotates. */
    private val displayListener =
        object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(id: Int) = Unit

            override fun onDisplayRemoved(id: Int) = Unit

            override fun onDisplayChanged(id: Int) {
                if (id != Display.DEFAULT_DISPLAY) return
                binding?.outputs?.updateRotation(rotation)
            }
        }

    init {
        displayManager.registerDisplayListener(displayListener, Handler(Looper.getMainLooper()))
        output.setSurfaceCallbacks(::onSurfaceLost, ::onSurfaceRestored)
    }

    /** Detaches the camera while retaining the active or pending start request for surface restoration. */
    private fun onSurfaceLost() {
        val start = when (val current = state) {
            is Start -> current
            is Binding -> current.start
            else -> return
        }
        if (start.stream.previewEnabled) detachBinding(Suspended(start))
    }

    /** Restarts a suspended binding without interrupting callers waiting for the camera to open. */
    private fun onSurfaceRestored() {
        val suspended = state as? Suspended ?: return
        startBinding(suspended.start.copy())
    }

    override fun updateGeometry(size: Size) {
        previewSize = size
    }

    override fun bind(
        lifecycleOwner: LifecycleOwner,
        analysisExecutor: ExecutorService,
        onAvailabilityChanged: OnCameraAvailabilityChanged,
        onError: OnError,
        selection: CameraSelection,
        stream: CameraStreamOptions,
    ): Deferred<Unit> {
        val active = when (val current = state) {
            Disposed -> throw PluginError.CameraSessionDisposed
            is Idle -> null
            is Start -> current
            is Binding -> current.start
            is Suspended -> current.start
        }
        if (active != null && active.selection == selection) {
            val current = binding
            if (current != null && current.isReady &&
                active.stream.copy(fps = stream.fps, previewEnabled = stream.previewEnabled) == stream &&
                (active.stream.previewEnabled == stream.previewEnabled || current.switchPreview(stream))
            ) return current.setFrameRate(stream.fps)
            if (active.stream == stream) return readiness
        }
        val retained = (state as? Idle)?.outputs
        if (active != null) stopBinding(Idle())
        // A replaced binding must not sample pixels queued by the previous camera or size.
        if (active != null || retained?.let { it.selection != selection || it.stream != stream } == true || !stream.previewEnabled) {
            discardPreview()
        }
        if (stream.previewEnabled) output.enable()
        return startBinding(Start(lifecycleOwner, analysisExecutor, onAvailabilityChanged, onError, selection, stream), switching = active != null)
    }

    /** Starts one SDK binding, preserving the original completion across surface loss. */
    private fun startBinding(start: Start, switching: Boolean = false): Deferred<Unit> {
        if (readiness.isCompleted) readiness = CompletableDeferred()
        val completion = readiness
        val reusable = (state as? Idle)?.outputs
        val future = providerLoader()
        state = start
        future.addListener(
            {
                if (state !== start) return@addListener
                var attempted: Outputs? = null
                try {
                    val loaded = future.get()
                    output.mirrored = start.mirrored
                    val outputs = reusable?.takeIf {
                        provider === loaded && it.selection == start.selection && it.stream == start.stream
                    } ?: Outputs(start.selection, start.stream, CameraCatalog.resolve(start.selection, cameras(loaded)))
                    provider = loaded
                    attempted = outputs
                    outputs.updateRotation(rotation)
                    outputs.preview?.setSurfaceProvider(output)
                    val camera = loaded.bindToLifecycle(start.owner, outputs.target.selector, outputs.group)
                    if (state !== start) {
                        outputs.unbind(loaded)
                        return@addListener
                    }
                    val current = Binding(start, camera, outputs)
                    state = current
                    current.attach(switching)
                } catch (error: Exception) {
                    // Cleanup may start a replacement synchronously. Only the original idle
                    // state can report this attempt's failure to its waiters and owner.
                    val idle = Idle()
                    if (binding?.start === start) {
                        detachBinding(idle)
                    } else {
                        if (state === start) state = idle
                        attempted?.unbind(provider)
                    }
                    if (state === idle) {
                        completion.completeExceptionally(error)
                        if (state === idle) start.onError(error)
                    }
                }
            },
            mainExecutor,
        )
        return completion
    }

    /** Configured use cases can be rebound after a stop without retaining the Activity or its observers. */
    private inner class Outputs(
        /** Lens or logical camera requested by the caller. */
        val selection: CameraSelection,
        /** Settings used when assembling the group, including whether a preview exists. */
        val stream: CameraStreamOptions,
        /** Device and lens resolved for this group. */
        val target: CameraTarget,
    ) {
        /** First-frame notifications associated with this group's preview. */
        val callback = FirstFrameCallback()
        /** Use case for the visible camera image, absent on an analysis-only start. */
        val preview: Preview?
        /** Source of frames for barcode recognition. */
        val analysis: ImageAnalysis
        /** CameraX outputs with a shared viewport. */
        val group: UseCaseGroup

        init {
            val physicalId = target.takeIf { it.physical }?.selection?.id
            val resolution = resolutionSelector(stream)
            val fps = closestFrameRate(stream.fps, target.frameRates)
            preview = if (stream.previewEnabled) createPreview(callback, physicalId, resolution, fps) else null
            analysis =
                ImageAnalysis.Builder()
                    .setTargetRotation(rotation)
                    .setResolutionSelector(resolution)
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .apply {
                        val interop = Camera2Interop.Extender(this)
                        if (fps != null) interop.setCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fps)
                        if (physicalId != null && Build.VERSION.SDK_INT >= 28) {
                            interop.setPhysicalCameraId(physicalId)
                        }
                    }
                    .build()
            group =
                UseCaseGroup.Builder()
                    .setViewPort(
                        // Keep the full sensor area in both outputs to avoid discarding source pixels.
                        ViewPort.Builder(Rational(stream.width, stream.height), Surface.ROTATION_0)
                            .setScaleType(ViewPort.FIT)
                            .build()
                    )
                    .apply { if (preview != null) addUseCase(preview) }
                    .addUseCase(analysis)
                    .build()
        }

        /** Keeps both outputs aligned when the display rotated during a pause. */
        fun updateRotation(rotation: Int) {
            preview?.targetRotation = rotation
            analysis.targetRotation = rotation
        }

        /** Releases the device and clears callbacks that belong to the previous capture. */
        fun unbind(provider: ProcessCameraProvider?) {
            callback.reset()
            provider?.unbind(*group.useCases.toTypedArray())
            analysis.clearAnalyzer()
        }
    }

    /** Creates a camera preview with frame-readiness notifications. */
    private fun createPreview(callback: FirstFrameCallback, physicalId: String?, resolution: ResolutionSelector, fps: Range<Int>?): Preview {
        val builder =
            Preview.Builder().setTargetRotation(rotation).setResolutionSelector(resolution)
        val interop = Camera2Interop.Extender(builder).setSessionCaptureCallback(callback)
        if (fps != null) interop.setCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fps)
        if (physicalId != null && Build.VERSION.SDK_INT >= 28) interop.setPhysicalCameraId(physicalId)
        return builder.build()
    }

    override fun setFrameReceiver(onFrame: OnCameraFrame?) {
        if (state === Disposed) return
        frameReceiver = onFrame
        binding?.setFrameReceiver(onFrame)
    }

    override fun isBound() = binding != null

    override fun resetFocus(): Deferred<Unit> = requireBinding().resetFocus()

    override fun focus(resetDelayMs: Long, x: Float, y: Float): Deferred<Unit> =
        requireBinding().focus(resetDelayMs, x, y)

    override fun setFrameRate(fps: Int): Deferred<Unit> = requireBinding().setFrameRate(fps)

    override fun setZoomRatio(ratio: Float): Deferred<Unit> {
        val camera = requireBinding().camera
        val zoom = camera.cameraInfo.zoomState.value ?: throw PluginError.CameraIsNotInitialized
        if (!ratio.isFinite() || ratio !in zoom.minZoomRatio..zoom.maxZoomRatio)
            throw PluginError.InvalidArguments
        return cameraCall("Failed to set camera zoom ratio to $ratio") {
            camera.cameraControl.setZoomRatio(ratio)
        }
    }

    override fun setTorch(enabled: Boolean): Deferred<Unit> {
        val camera = requireBinding().camera
        if (!camera.cameraInfo.hasFlashUnit()) {
            if (enabled) throw PluginError.DeviceHasNotFlash
            return CompletableDeferred(Unit)
        }
        return cameraCall("Failed to set camera torch to $enabled") {
            camera.cameraControl.enableTorch(enabled)
        }
    }

    /** Returns the active binding or reports an uninitialized scanner. */
    private fun requireBinding() = binding ?: throw PluginError.CameraIsNotInitialized

    override fun refreshPreview() = output.refresh()

    override fun discardPreview() = output.discard()

    override fun unbind() {
        if (state !== Disposed) stopBinding(Idle(binding?.outputs))
    }

    /** Stops the binding and cancels pending requests for camera readiness. */
    private fun stopBinding(next: BindingState) {
        val waiting = readiness
        readiness = CompletableDeferred()
        try {
            detachBinding(next)
        } finally {
            waiting.cancel()
        }
    }

    /** Detaches the current camera and reports closure. Callbacks observe [next] even during cleanup. */
    private fun detachBinding(next: BindingState) {
        val previous = binding
        state = next
        if (readiness.isCompleted) readiness = CompletableDeferred()
        previous?.detach()
    }

    override fun dispose() {
        if (state === Disposed) return
        frameReceiver = null
        val failures = ExceptionCollector()
        failures.attempt { stopBinding(Disposed) }
        failures.attempt(output::dispose)
        failures.attempt { displayManager.unregisterDisplayListener(displayListener) }
        failures.attempt(nv21Converter::dispose)
        failures.throwIfFailed()
    }

    /** Mutually exclusive phases of a camera binding. */
    private sealed interface BindingState

    /** Unbound camera that can accept a new start request. */
    private class Idle(val outputs: Outputs? = null) : BindingState

    /**
     * Camera binding suspended until a preview surface becomes available.
     *
     * @property start Original request to resume when the surface returns.
     */
    private class Suspended(val start: Start) : BindingState

    /** Terminal state that rejects new bindings and stale callbacks. */
    private object Disposed : BindingState

    /** Request for a single attempt to bind the camera to an Activity. */
    private data class Start(
        /** Activity lifecycle borrowed for this binding attempt. */
        val owner: LifecycleOwner,
        /** Worker that owns frame analysis callbacks. */
        val executor: ExecutorService,
        /** Called when the camera opens or becomes unavailable during this binding. */
        val onAvailability: OnCameraAvailabilityChanged,
        /** Called with the exception that prevented camera startup. */
        val onError: OnError,
        /** Lens retained across temporary surface loss. */
        val selection: CameraSelection,
        /** Stream settings retained across temporary surface loss. */
        var stream: CameraStreamOptions,
    ) : BindingState {
        /** Front preview coordinates run opposite to the analysis buffer's horizontal axis. */
        val mirrored: Boolean get() = selection.position == CameraSelection.FRONT
    }

    /** Confirms the first frame of a preview stream by matching capture starts and completions. */
    private inner class FirstFrameCallback : CameraCaptureSession.CaptureCallback() {
        /** First-frame request being tracked on main. */
        private var tracking: CameraTextureOutput.FirstFrame? = null
        /** Camera2 session that started the candidate captures. */
        private var captureSession: CameraCaptureSession? = null
        /** Recent candidate frame numbers from that session, stored on main. */
        private val frames = mutableSetOf<Long>()

        /** Releases the previous session even when it closed before its first result. */
        fun reset() {
            frames.clear()
            captureSession = null
            tracking = null
        }

        override fun onCaptureStarted(
            session: CameraCaptureSession,
            request: CaptureRequest,
            timestamp: Long,
            frameNumber: Long,
        ) {
            val firstFrame = output.awaitedFrame ?: return
            if (binding?.outputs?.callback !== this) return
            mainExecutor.execute {
                if (binding?.outputs?.callback !== this || output.awaitedFrame !== firstFrame) return@execute
                if (tracking !== firstFrame || captureSession !== session) {
                    tracking = firstFrame
                    captureSession = session
                    frames.clear()
                }
                frames.add(frameNumber)
                // Bound retained frames if Camera2 omits a completion.
                frames.removeAll { it < frameNumber - 8 }
            }
        }

        override fun onCaptureCompleted(
            session: CameraCaptureSession,
            request: CaptureRequest,
            result: TotalCaptureResult,
        ) {
            val firstFrame = output.awaitedFrame ?: return
            if (binding?.outputs?.callback !== this) return
            // Pass only the frame number so the main-thread queue does not retain Camera2 metadata.
            val frameNumber = result.frameNumber
            mainExecutor.execute {
                if (binding?.outputs?.callback !== this || output.awaitedFrame !== firstFrame ||
                    tracking !== firstFrame || captureSession !== session ||
                    !frames.remove(frameNumber)
                ) return@execute
                reset()
                binding?.confirmFirstFrame()
                output.frameCaptured(firstFrame)
            }
        }
    }

    /** CameraX use cases, device readiness and focus state for one camera binding. */
    private inner class Binding(
        /** Start request associated with these bound use cases. */
        val start: Start,
        /** CameraX camera used for readiness observation and device controls. */
        val camera: AndroidXCamera,
        /** Reusable outputs associated with this binding. */
        val outputs: Outputs,
    ) : BindingState {
        private val preview = outputs.preview
        private val analysis = outputs.analysis
        private val supportsPointFocus = outputs.target.supportsPointFocus
        /** Camera2 request overrides owned by this binding, created only for live FPS changes. */
        private var frameRateControl: Camera2CameraControl? = null
        /** Last acknowledged exposure range, invalidated when Camera2 closes the device. */
        private var appliedRange = closestFrameRate(outputs.stream.fps, outputs.target.frameRates)
        /** Target frame rate in frames per second, or null while the exposure range is unconfirmed. */
        val targetFps: Int? get() = appliedRange?.upper
        /** Last delivered state used to suppress duplicate readiness notifications. */
        private var availability: CameraAvailability? = null
        /** Whether binding setup is complete and camera availability can be reported. */
        private var initialized = false
        /** CameraX can replay the previous lens's OPEN state before closing and reopening the device. */
        @Volatile private var awaitingFreshOpen = false
        /** Whether the attached device is open and ready for controls. */
        val isReady: Boolean get() = initialized && !awaitingFreshOpen && availability == CameraAvailability.Open
        /** Whether a confirmed closed device can use its default metering on the first capture. */
        private var canSkipFirstFocusReset = false
        /** Current frame analyzer, or null while only preview is active. */
        @Volatile private var analyzer: ImageAnalysis.Analyzer? = null
        /** Observer for device availability changes during this camera binding. */
        private val observer =
            Observer<AndroidXCameraState> { state ->
                if (binding === this) updateAvailability(state)
            }

        /** Starts frame delivery and publishes device availability once observation is installed. */
        fun attach(switching: Boolean) {
            setFrameReceiver(frameReceiver)
            camera.cameraInfo.cameraState.observeForever(observer)
            if (binding !== this) return
            initialized = true
            awaitingFreshOpen = switching && availability == CameraAvailability.Open
            if (!awaitingFreshOpen) publishAvailability()
        }

        /** A frame from the replacement stream confirms readiness if CameraX kept the device open. */
        fun confirmFirstFrame() {
            if (!awaitingFreshOpen) return
            awaitingFreshOpen = false
            publishAvailability()
        }

        /** Replaces only the exposure range on the current repeating request. */
        fun setFrameRate(fps: Int): Deferred<Unit> {
            start.stream = start.stream.copy(fps = fps)
            val range = closestFrameRate(fps, outputs.target.frameRates)
            if (range == null || range == appliedRange) return CompletableDeferred(Unit)
            val previous = appliedRange
            appliedRange = null
            val change = cameraCall("Failed to set camera frame rate to $fps") {
                val control = frameRateControl ?: Camera2CameraControl.from(camera.cameraControl).also { frameRateControl = it }
                val options = CaptureRequestOptions.Builder()
                    .setCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, range)
                    .build()
                control.addCaptureRequestOptions(options)
            }
            // Confirm the target on the main thread before the scanner reads it for its reply.
            val confirmed = CompletableDeferred<Unit>()
            confirmed.invokeOnCompletion { if (confirmed.isCancelled) change.cancel() }
            change.invokeOnCompletion { error ->
                mainExecutor.execute {
                    if (confirmed.isCompleted) return@execute
                    if (binding === this && isReady) appliedRange = if (error == null) range else previous
                    if (error == null) confirmed.complete(Unit) else confirmed.completeExceptionally(error)
                }
            }
            return confirmed
        }

        /** Stops or resumes an existing preview without unbinding the camera or analysis use case. */
        fun switchPreview(stream: CameraStreamOptions): Boolean {
            if (preview == null || !isReady) return false
            start.stream = stream
            if (stream.previewEnabled) {
                output.enable()
                output.cameraAvailable(true)
                preview.setSurfaceProvider(output)
            } else {
                preview.setSurfaceProvider(null)
                outputs.callback.reset()
                output.discard()
            }
            if (frameReceiver == null) setFrameReceiver(null)
            return true
        }

        /** Stops callbacks and releases only this binding's use cases before reporting closure. */
        fun detach() {
            camera.cameraInfo.cameraState.removeObserver(observer)
            analyzer = null
            frameRateControl?.clearCaptureRequestOptions()
            outputs.unbind(provider)
            output.pause()
            start.onAvailability(CameraAvailability.Closed())
        }

        /** Restores autofocus unless this device is known to have its initial metering settings. */
        fun resetFocus(): Deferred<Unit> {
            if (!supportsPointFocus) return CompletableDeferred(Unit)
            val alreadyDefault = isReady && canSkipFirstFocusReset
            canSkipFirstFocusReset = false
            if (alreadyDefault) return CompletableDeferred(Unit)
            return cameraCall("Failed to reset camera focus") {
                camera.cameraControl.cancelFocusAndMetering()
            }
        }

        /** Applies a viewport focus point to the bound camera in its current rotation. */
        fun focus(resetDelayMs: Long, x: Float, y: Float): Deferred<Unit> {
            if (!supportsPointFocus) return CompletableDeferred(Unit)
            if (!x.isFinite() || !y.isFinite()) throw PluginError.InvalidArguments
            val source = if (start.stream.previewEnabled) preview ?: analysis else analysis
            val resolution = (if (start.stream.previewEnabled) preview?.resolutionInfo else analysis.resolutionInfo)
                ?: throw PluginError.CameraIsNotInitialized
            val crop = resolution.cropRect
            val degree = camera.cameraInfo.getSensorRotationDegrees(rotation)
            val point =
                sourcePoint(
                    if (start.mirrored) 1F - x / previewSize.width else x / previewSize.width,
                    y / previewSize.height,
                    crop.width().toFloat(),
                    crop.height().toFloat(),
                    previewSize,
                    degree,
                )
            val factory =
                SurfaceOrientedMeteringPointFactory(
                    resolution.resolution.width.toFloat(),
                    resolution.resolution.height.toFloat(),
                    source,
                )
            val metering = factory.createPoint(crop.left + point.x, crop.top + point.y)
            val action =
                FocusMeteringAction.Builder(metering)
                    .apply {
                        if (resetDelayMs > 0) setAutoCancelDuration(resetDelayMs, TimeUnit.MILLISECONDS)
                        else disableAutoCancel()
                    }
                    .build()
            canSkipFirstFocusReset = false
            return cameraCall("Failed to focus camera at ($x, $y)") {
                camera.cameraControl.startFocusAndMetering(action)
            }
        }

        /** Changes the repeating analysis target without replacing this camera binding. */
        fun setFrameReceiver(onFrame: OnCameraFrame?) {
            val previous = analyzer
            // Without a preview, analysis is the only repeating stream. Keep it active while
            // controls await frames, including before recognition starts and during cooldowns.
            val next = if (onFrame == null && (start.stream.previewEnabled || binding !== this)) null else
                object : ImageAnalysis.Analyzer {
                    override fun analyze(image: androidx.camera.core.ImageProxy) {
                        var frame: XCameraFrame? = null
                        try {
                            if (binding !== this@Binding || analyzer !== this) return
                            if (preview == null && awaitingFreshOpen) mainExecutor.execute {
                                if (binding === this@Binding) confirmFirstFrame()
                            }
                            val deliver = onFrame ?: return
                            val size = previewSize
                            frame = XCameraFrame(image, nv21Converter, size.width, size.height, start.mirrored)
                            if (binding === this@Binding && analyzer === this) deliver(frame)
                        } catch (error: Exception) {
                            Log.e(PluginConstants.LOG_TAG, "Camera analysis failed", error)
                        } finally {
                            frame?.close() ?: image.close()
                        }
                    }
                }
            analyzer = next
            // With no analyzer, preview can continue without delivering images to the analysis worker.
            if (next != null) analysis.setAnalyzer(start.executor, next)
            else if (previous != null) analysis.clearAnalyzer()
        }

        /** Updates device readiness and reports changes to the current binding's listener. */
        private fun updateAvailability(state: AndroidXCameraState) {
            // A clean initial CLOSED state confirms default metering and saves waiting for a reset.
            // An already open device can be shared and may still have a metering region.
            if (availability == null && state.type == AndroidXCameraState.Type.CLOSED && state.error == null)
                canSkipFirstFocusReset = true
            if (state.error != null) canSkipFirstFocusReset = false
            val next =
                if (state.type == AndroidXCameraState.Type.OPEN && state.error == null)
                    CameraAvailability.Open
                else CameraAvailability.Closed(state.error?.code, state.error?.cause)
            if (next == availability) return
            awaitingFreshOpen = false
            availability = next
            if (next == CameraAvailability.Open) {
                if (readiness.isCancelled) readiness = CompletableDeferred()
            } else {
                if (frameRateControl != null) appliedRange = null
                if (readiness.isCompleted) readiness = CompletableDeferred()
                val closed = next as CameraAvailability.Closed
                if (closed.errorCode != null) readiness.completeExceptionally(
                    PluginError.CameraError(
                        "Camera failed to open", cause = closed.cause,
                        cameraStateErrorCode = closed.errorCode,
                    )
                )
            }
            if (start.stream.previewEnabled) output.cameraAvailable(next == CameraAvailability.Open)
            if (initialized) publishAvailability()
        }

        /** Notifies the listener of the current device state and completes pending waits when the camera is ready. */
        private fun publishAvailability() {
            val state = availability ?: return
            start.onAvailability(state)
            if (binding === this && isReady) readiness.complete(Unit)
        }
    }

    companion object {
        /** Prefer the closest upper rate, then the narrowest range at that rate. */
        internal fun closestFrameRate(fps: Int, ranges: List<Range<Int>>): Range<Int>? =
            ranges.minWithOrNull(compareBy({ abs(it.upper - fps) }, { it.upper }, { -it.lower }))

        /** Ranks sensor sizes by pixel distance, keeping all fallbacks for CameraX stream negotiation. */
        private fun resolutionSelector(stream: CameraStreamOptions): ResolutionSelector =
            ResolutionSelector.Builder()
                .setResolutionFilter { sizes, _ ->
                    sizes.sortedBy { size ->
                        val dx = size.width.toLong() - stream.width
                        val dy = size.height.toLong() - stream.height
                        dx * dx + dy * dy
                    }
                }
                .build()

        /** Maps a normalized fill-center viewport point into unrotated source coordinates. */
        internal fun sourcePoint(
            x: Float,
            y: Float,
            width: Float,
            height: Float,
            viewport: Size,
            rotation: Int,
        ): PointF {
            val swapped = rotation % 180 != 0
            val uprightWidth = if (swapped) height else width
            val uprightHeight = if (swapped) width else height
            val scale = maxOf(viewport.width / uprightWidth, viewport.height / uprightHeight)
            val visibleWidth = viewport.width / scale
            val visibleHeight = viewport.height / scale
            val uprightX = (uprightWidth - visibleWidth) / 2 + x.coerceIn(0F, 1F) * visibleWidth
            val uprightY = (uprightHeight - visibleHeight) / 2 + y.coerceIn(0F, 1F) * visibleHeight
            return when (rotation) {
                90 -> PointF(uprightY, height - uprightX)
                180 -> PointF(width - uprightX, height - uprightY)
                270 -> PointF(width - uprightY, uprightX)
                else -> PointF(uprightX, uprightY)
            }
        }

        /** Returns a cancellable camera operation that preserves the original cause of SDK failures. */
        fun cameraCall(message: String, call: () -> ListenableFuture<*>): Deferred<Unit> {
            val result = CompletableDeferred<Unit>()
            /** Completes the camera operation with the underlying SDK failure as its cause. */
            fun fail(error: Exception) {
                val cause = if (error is ExecutionException) error.cause ?: error else error
                result.completeExceptionally(
                    PluginError.CameraError(message, cause = cause)
                )
            }
            val future = try {
                call()
            } catch (error: Exception) {
                fail(error)
                return result
            }
            result.invokeOnCompletion { cause -> if (cause is CancellationException) future.cancel(false) }
            try {
                future.addListener(
                    {
                        if (result.isCompleted) return@addListener
                        try {
                            future.get()
                            result.complete(Unit)
                        } catch (error: Exception) {
                            fail(error)
                        }
                    },
                    Runnable::run,
                ) // The completed future's get() cannot block this listener.
            } catch (error: Exception) {
                fail(error)
            }
            return result
        }
    }
}
