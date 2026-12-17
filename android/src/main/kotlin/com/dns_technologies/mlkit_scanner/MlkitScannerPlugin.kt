package com.dns_technologies.mlkit_scanner

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import com.dns_technologies.mlkit_scanner.PluginError.Companion.fail
import com.dns_technologies.mlkit_scanner.permissions.PermissionGateway
import com.dns_technologies.mlkit_scanner.scanner.*
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.mlkit.MlkitImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewDescription
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewState
import com.dns_technologies.mlkit_scanner.scanner.components.camera.x.XCamera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.x.CameraCatalog
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import com.dns_technologies.mlkit_scanner.scanner.models.RecognizeVisorCropRect
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireBoolean
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireFiniteFloat
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireInt
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireMap
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireSize
import com.dns_technologies.mlkit_scanner.utils.ExceptionCollector
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.embedding.engine.plugins.lifecycle.FlutterLifecycleAdapter
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import io.flutter.view.TextureRegistry
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/** Routes scanner commands and events and manages engine and Activity attachment. */
class MlkitScannerPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    /** Channel used for command replies and preview/recognition events while attached. */
    private var channel: MethodChannel? = null
    /** Application context borrowed from the current engine attachment. */
    private var context: Context? = null
    /** Engine registry used to allocate the shared preview texture. */
    private var textures: TextureRegistry? = null
    /** Current camera and recognition coordinator, created on the first capture. */
    private var scanner: Scanner? = null
    /** Scanner retained until its owned resources finish asynchronous disposal. */
    private var disposingScanner: Scanner? = null
    /** Subscription ID for the shared native preview stream, or null when no listener is registered. */
    private var previewId: String? = null
    /** Latest texture description returned to new preview subscriptions. */
    private var preview: CameraPreviewDescription? = null
    /** Exclusive owner of camera controls and recognition results for the current capture. */
    private var selected: CaptureLease? = null
    /** Permission requests that survive Activity configuration changes. */
    private val permissions = PermissionGateway()
    /** Current Activity attachment that owns the permission listener. */
    private var activityBinding: ActivityPluginBinding? = null
    /** Listener for permission results from the attached Activity. */
    private val permissionListener =
        PluginRegistry.RequestPermissionsResultListener(permissions::onPermissionResult)
    /** Lifecycle of the Activity hosting the current Flutter engine. */
    private val ActivityPluginBinding.activityLifecycle: Lifecycle
        get() = FlutterLifecycleAdapter.getActivityLifecycle(this)

    /** Main-thread dispatcher for result delivery and deferred disposal replies. */
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        textures = binding.textureRegistry
        channel =
            MethodChannel(binding.binaryMessenger, PluginConstants.channelName).also {
                it.setMethodCallHandler(this)
            }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        try {
            val failures = ExceptionCollector()
            failures.attempt(::disposeResources)
            failures.attempt { detach(true) }
            failures.throwIfFailed()
        } finally {
            previewId = null
            channel?.setMethodCallHandler(null)
            channel = null
            context = null
            textures = null
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) = attach(binding)

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        attach(binding)

    override fun onDetachedFromActivityForConfigChanges() = detach(false)

    override fun onDetachedFromActivity() = detach(true)

    /** Connects permission callbacks and the camera to the attached Activity. */
    private fun attach(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(permissionListener)
        permissions.attach(binding.activity)
        scanner?.attachActivity(binding.activityLifecycle)
    }

    /** Revokes capture ownership and applies temporary or terminal Activity cleanup. */
    private fun detach(final: Boolean) {
        val binding = activityBinding
        activityBinding = null
        val failures = ExceptionCollector()
        failures.attempt(::closeSelected)
        failures.attempt { scanner?.detachActivity() }
        failures.attempt { binding?.removeRequestPermissionsResultListener(permissionListener) }
        if (final) {
            failures.attempt(permissions::detachFinal)
            failures.attempt(::disposeResources)
        } else failures.attempt(permissions::detachForConfigChange)
        failures.throwIfFailed()
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        if (channel == null) {
            result.fail(PluginError.CameraSessionDisposed)
            return
        }
        try {
            when (call.method) {
                "getAvailableCameras" -> getAvailableCameras(result)
                "subscribePreview" -> {
                    previewId = (call.arguments.requireMap()["subscriptionId"] as? String)
                        ?.takeIf { it.isNotEmpty() } ?: throw PluginError.InvalidArguments
                    result.success(mapOf("description" to preview?.toMap()))
                }
                "unsubscribePreview" -> {
                    if (previewId == call.arguments.requireMap()["subscriptionId"]) previewId = null
                    result.success(null)
                }
                "capture" -> capture(call.arguments.requireMap(), result)
                "release" -> {
                    if (selected?.id == call.arguments.requireMap()["captureId"]) closeSelected()
                    result.success(null)
                }
                "disposeScanner" -> disposeScanner(result)
                else -> executeScoped(call, result)
            }
        } catch (error: Exception) {
            result.fail(error)
        }
    }

    /** Lists cameras and their lenses without opening a capture. */
    private fun getAvailableCameras(result: Result) {
        val app = context ?: throw PluginError.CameraSessionDisposed
        val provider = ProcessCameraProvider.getInstance(app)
        provider.addListener({
            try {
                result.success(CameraCatalog.describe(CameraCatalog.available(provider.get())))
            } catch (error: Exception) {
                result.fail(PluginError.CameraError("Failed to discover cameras", cause = error))
            }
        }, ContextCompat.getMainExecutor(app))
    }

    /** Runs a command for the current capture and rejects requests from former owners. */
    private fun executeScoped(call: MethodCall, reply: Result) {
        val values = call.arguments.requireMap()
        val lease =
            selected?.takeIf { it.id == values["captureId"] }
                ?: throw PluginError.CameraSessionDisposed
        val current = {
            if (selected !== lease) throw PluginError.CameraSessionDisposed
            scanner ?: throw PluginError.CameraIsNotInitialized
        }
        when (call.method) {
            "pauseCameraMethod" -> {
                val retainPreview = values.requireBoolean("retainPreview")
                scanner?.pauseCamera(retainPreview)
                closeSelected()
                reply.success(null)
            }
            "updatePreviewGeometry" -> {
                lease.consumer.size = values.requireSize()
                current().updateGeometry()
                reply.success(null)
            }
            "focus" -> {
                val locked = values.requireBoolean("locked")
                current().focusCropCenter(if (locked) 0 else 3000)
                reply.success(null)
            }
            "startScan" -> {
                val id = values["subscriptionId"] as? String ?: throw PluginError.InvalidArguments
                val delay = values.requireInt("delay")
                if (delay < 0) throw PluginError.InvalidArguments
                if (!lease.configured && !lease.configuring)
                    throw PluginError.CameraIsNotInitialized
                // Flutter can subscribe while camera controls are pending. Start analysis after they are confirmed.
                lease.startScan(id, delay)
                scanner?.pauseScan()
                if (lease.configured) lease.activateScan(current()::startScan)
                reply.success(null)
            }
            "cancelScan" -> {
                lease.cancelScan()
                if (lease.configuring) scanner?.pauseScan() else current().pauseScan()
                reply.success(true)
            }
            "setScanDelay" -> {
                val delay = values.requireInt("delay")
                if (lease.configuring) lease.updatePendingPeriod(delay) else current().setScanPeriod(delay)
                reply.success(true)
            }
            "setCropAreaMethod" -> {
                val crop = RecognizeVisorCropRect.fromMap(values.requireMap("cropRect"))
                current().setCropArea(crop)
                reply.success(true)
            }
            "setZoomRatio" -> lease.launchControl(reply) {
                val zoom = values.requireFiniteFloat("value")
                current().setZoomRatio(zoom)?.error?.let { throw it }
            }
            "toggleFlash" -> lease.launchControl(reply) {
                val enabled = values.requireBoolean("value")
                current().setTorch(enabled)?.error?.let { throw it }
            }
            "updateCameraSettings" -> lease.launchControl(reply) { rejections ->
                applyCameraSettings(values, current, rejections)
            }
            else -> reply.notImplemented()
        }
    }

    /**
     * Applies independent controls and collects adjustments and rejection details in [rejections].
     * Invalid arguments leave all controls unchanged.
     * A change of owner cancels any remaining controls.
     */
    private suspend fun applyCameraSettings(values: Map<*, *>, current: () -> Scanner, rejections: MutableList<SettingRejection<*>>) {
        val fps = if ("fps" in values) values.requireInt("fps") else null
        if (fps != null && fps <= 0) throw PluginError.InvalidArguments
        val zoom = if ("zoomRatio" in values) values.requireFiniteFloat("zoomRatio") else null
        val torch = if ("torchEnabled" in values) values.requireBoolean("torchEnabled") else null
        val crop = if ("cropRect" in values) RecognizeVisorCropRect.fromMap(values.requireMap("cropRect")) else null

        if (fps != null) current().setFrameRate(fps)?.let(rejections::add)
        if (crop != null) current().setCropArea(crop)
        if (zoom != null) current().setZoomRatio(zoom)?.let(rejections::add)
        if (torch != null) current().setTorch(torch)?.let(rejections::add)
    }

    /** Releases scanner resources and replies once all preview surfaces have been returned. */
    private fun disposeScanner(result: Result) {
        val device = scanner ?: disposingScanner
        val cleanupError = runCatching { disposeResources() }.exceptionOrNull()

        /** Reports cleanup failures only after all outstanding surfaces have returned. */
        fun finish(error: Throwable?) {
            val failure = cleanupError ?: error
            if (failure == null) result.success(null)
            else result.fail(failure)
        }

        if (device == null) return finish(null)
        device.disposal.invokeOnCompletion { error ->
            if (Looper.myLooper() == Looper.getMainLooper()) finish(error)
            else mainHandler.post { finish(error) }
        }
    }

    /** Acquires camera ownership with a complete camera and recognition snapshot. */
    private fun capture(values: Map<*, *>, result: Result) {
        val viewId = values.requireInt("viewId")
        val id = (values["captureId"] as? String)?.takeIf { it.isNotEmpty() }
            ?: throw PluginError.InvalidArguments
        if (viewId < 0) throw PluginError.InvalidArguments
        val configuration = ScannerConfiguration.from(values["configuration"])
        val geometry = values.requireMap("geometry").requireSize()
        val delay = values.requireInt("delay")
        if (delay < 0) throw PluginError.InvalidArguments
        val scanId = values["subscriptionId"]
        if (scanId != null && (scanId !is String || scanId.isEmpty()))
            throw PluginError.InvalidArguments
        val lease = selected?.takeIf { it.id == id }?.apply {
            if (consumer.viewId != viewId) throw PluginError.InvalidArguments
            consumer.size = geometry
        } ?: run {
            closeSelected()
            CaptureLease(ScannerConsumer(viewId, geometry), id).also { selected = it }
        }
        lease.cancelScan()
        if (lease.configured) scanner?.pauseScan()
        (scanId as? String)?.let { lease.startScan(it, delay) }
        lease.launchCapture(result) { rejections ->
            if (!permissions.requestCameraPermission())
                throw PluginError.AuthorizationCameraError
            ensureSelected(lease)
            disposingScanner?.disposal?.await()
            ensureSelected(lease)
            val lifecycle =
                activityBinding?.activityLifecycle ?: throw PluginError.CameraSessionDisposed
            val device =
                scanner
                    ?: createScanner(configuration.barcodeFormats, delay).also {
                        scanner = it
                        it.attachActivity(lifecycle)
                    }
            device.select(lease.consumer)
            device.capture(configuration)?.let(rejections::addAll)
            ensureSelected(lease)
            lease.markConfigured()
            lease.activateScan(device::startScan)
        }
    }

    /** Rejects both a replaced owner and superseded setup work under the same ID. */
    private suspend fun ensureSelected(lease: CaptureLease) {
        currentCoroutineContext().ensureActive()
        if (selected !== lease) throw PluginError.CameraSessionDisposed
    }

    /** Releases camera ownership and cancels outstanding capture work. */
    private fun closeSelected() {
        val old = selected ?: return
        selected = null
        val failures = ExceptionCollector()
        failures.attempt(old::close)
        failures.attempt { scanner?.releaseCapture() }
        failures.throwIfFailed()
    }

    /** Releases the current capture and scanner resources, reporting the first cleanup failure. */
    private fun disposeResources() {
        val failures = ExceptionCollector()
        failures.attempt(::closeSelected)
        val old = scanner
        scanner = null
        if (old != null) trackDisposal(old)
        failures.attempt { old?.dispose() }
        publishPreview(null)
        failures.throwIfFailed()
    }

    /** Creates the shared texture camera and recognition coordinator for this engine. */
    private fun createScanner(barcodeFormats: Int, delay: Int): Scanner = Scanner.create(
        cameraFactory = {
            XCamera(requireNotNull(context), requireNotNull(textures)::createSurfaceProducer)
        },
        analyzerFactory = { MlkitImageBarcodeAnalyzer(barcodeFormats, delay) },
        mainHandler = mainHandler,
        onReleased = ::onScannerReleased,
        onResult = ::emitResult,
        onPreviewChanged = { device, description ->
            if (scanner === device) publishPreview(description)
        },
    )

    /** Withdraws the preview and reports failures after the original capture has already succeeded. */
    private fun onScannerReleased(device: Scanner, cause: Throwable) {
        if (scanner !== device) return
        scanner = null
        trackDisposal(device)
        publishPreview(null)
        val lease = selected?.takeIf { it.configured } ?: return
        if (cause === PluginError.CameraSessionDisposed) return
        val error = cause as? PluginError ?: PluginError.CameraError("Camera stopped", cause = cause)
        channel?.invokeMethod(
            "onCaptureError",
            mapOf(
                "viewId" to lease.consumer.viewId,
                "captureId" to lease.id,
                "error" to mapOf("code" to error.errorCode, "message" to error.channelMessage) + error.details,
            ),
        )
    }

    /** Tracks an unfinished camera disposal so subsequent callers can await its completion. */
    private fun trackDisposal(device: Scanner) {
        disposingScanner = device
        device.disposal.invokeOnCompletion {
            val clear = Runnable {
                if (disposingScanner === device) disposingScanner = null
            }
            if (Looper.myLooper() == Looper.getMainLooper()) clear.run()
            else mainHandler.post(clear)
        }
    }

    /** Publishes the current texture metadata and keeps a snapshot for new subscriptions. */
    private fun publishPreview(description: CameraPreviewDescription?) {
        preview = description
        val id = previewId ?: return
        channel?.invokeMethod("onPreviewState", mapOf("subscriptionId" to id, "description" to description?.toMap()))
    }

    /** Encodes texture geometry and frame availability for the platform channel. */
    private fun CameraPreviewDescription.toMap(): Map<String, Any> = mapOf(
        "textureId" to textureId,
        "width" to width,
        "height" to height,
        "rotationDegrees" to rotationDegrees,
        "mirrored" to mirrored,
        "state" to when (state) {
            CameraPreviewState.Starting -> "starting"
            CameraPreviewState.Streaming -> "streaming"
            CameraPreviewState.Paused -> "paused"
        },
        "cropLeft" to cropRect.left,
        "cropTop" to cropRect.top,
        "cropWidth" to cropRect.width,
        "cropHeight" to cropRect.height,
    )

    /** Delivers one frame of barcodes only to the active capture's enabled scan subscription. */
    private fun emitResult(viewId: Int, barcodes: List<Barcode>) {
        val lease = selected?.takeIf { it.consumer.viewId == viewId } ?: return
        val subscriptionId = lease.activeSubscriptionId ?: return
        channel?.invokeMethod(
            "onScanResult",
            mapOf(
                "viewId" to viewId,
                "captureId" to lease.id,
                "subscriptionId" to subscriptionId,
                "barcodes" to barcodes.map(Barcode::toMap),
            ),
        )
    }
}
