package com.dns_technologies.mlkit_scanner.scanner.components.camera.x

import androidx.camera.core.Preview
import androidx.camera.core.SurfaceRequest
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewDescription
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewState
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import com.dns_technologies.mlkit_scanner.utils.ExceptionCollector
import io.flutter.view.TextureRegistry
import java.util.concurrent.Executor
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred

/** Manages a Flutter texture's surfaces, frame readiness and metadata. */
internal class CameraTextureOutput(
    /** Creates an independent Flutter texture for each preview lifetime. */
    private val createProducer: () -> TextureRegistry.SurfaceProducer,
    /** Serial callback executor used for CameraX surface and transformation updates. */
    private val executor: Executor,
    /** Called with new texture metadata, or null when the preview becomes unavailable. */
    private val publish: (CameraPreviewDescription?) -> Unit,
) : Preview.SurfaceProvider {
    /** Current CameraX surface request, also used to reject stale frame completions. */
    private var request: SurfaceRequest? = null
    /** Latest crop and rotation metadata belonging to the current request. */
    private var transformation: SurfaceRequest.TransformationInfo? = null
    /** Availability of frames on the current surface, including a retained paused frame. */
    private var state = CameraPreviewState.Starting
    /** Whether the upright preview is horizontally mirrored. */
    var mirrored = false
    /** Whether the camera is open and can deliver new preview frames. */
    private var cameraOpen = false
    /** First-frame request visible to camera callbacks until the current stream is confirmed. */
    @Volatile var awaitedFrame: FirstFrame? = null
        private set
    /** Whether the texture has stopped accepting surfaces and frame confirmations. */
    private var closed = false
    /** Requests whose surface-return callbacks must complete before texture release. */
    private val provided = mutableMapOf<SurfaceRequest, TextureRegistry.SurfaceProducer>()
    /** Completion of producer release, including any release failure. */
    private val released = CompletableDeferred<Unit>()
    /** Awaitable completion of texture release after CameraX returns its surfaces. */
    val disposal: Deferred<Unit>
        get() = released

    /** Called when the current texture surface becomes unavailable. */
    private var onSurfaceLost: () -> Unit = {}
    /** Called when the texture can provide a surface again. */
    private var onSurfaceRestored: () -> Unit = {}

    /** Active texture, retained on pause and absent when preview is disabled. */
    private var producer: TextureRegistry.SurfaceProducer? = null

    /** Surface callbacks only apply to the currently registered texture. */
    private fun newTexture(): TextureRegistry.SurfaceProducer {
        val texture = createProducer()
        texture.setCallback(
            object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceCleanup() {
                    if (closed || producer !== texture) return
                    clearRequest()
                    publish(null)
                    onSurfaceLost()
                }

                override fun onSurfaceAvailable() {
                    if (!closed && producer === texture) onSurfaceRestored()
                }
            }
        )
        return texture
    }

    /** Creates a texture for a new preview or reuses the one retained on pause. */
    fun enable() {
        if (!closed && producer == null) producer = newTexture()
    }

    /** Removes the old texture ID while allowing CameraX to finish using its surfaces. */
    fun discard() {
        val previous = producer ?: return
        val inUse = previous in provided.values
        producer = null
        cameraOpen = false
        val failures = ExceptionCollector()
        failures.attempt { previous.setCallback(null) }
        // CameraX still owns the inactive surface. Invalidating it would reset the capture session.
        val inactive = request
        resetRequest()
        failures.attempt { inactive?.clearTransformationInfoListener() }
        failures.attempt { publish(null) }
        if (!inUse) failures.attempt(previous::release)
        failures.throwIfFailed()
    }

    /** Installs the matching loss and restoration handlers for this texture. */
    fun setSurfaceCallbacks(onLost: () -> Unit, onRestored: () -> Unit) {
        onSurfaceLost = onLost
        onSurfaceRestored = onRestored
    }

    override fun onSurfaceRequested(next: SurfaceRequest) {
        val producer = producer
        if (closed || producer == null) {
            next.willNotProvideSurface()
            return
        }
        if (request === next || next in provided) return
        clearRequest()
        request = next
        producer.setSize(next.resolution.width, next.resolution.height)
        val target = producer.surface
        if (cameraOpen) awaitedFrame = FirstFrame()
        next.setTransformationInfoListener(executor) { info ->
            if (request !== next || closed) return@setTransformationInfoListener
            transformation = info
            emit()
        }
        provided[next] = producer
        try {
            next.provideSurface(target, executor) {
                if (request === next) resetRequest()
                surfaceReturned(next)
            }
        } catch (error: Exception) {
            surfaceReturned(next)
            clearRequest()
            throw error
        }
    }

    /** A retired texture may still be borrowed by multiple outgoing surface requests. */
    private fun surfaceReturned(surface: SurfaceRequest) {
        val owner = provided.remove(surface) ?: return
        try {
            if (owner !== producer && owner !in provided.values) owner.release()
        } finally {
            finishDisposal()
        }
    }

    /** Confirms that the current stream has produced a frame. Display of that frame may happen later. */
    fun frameCaptured(frame: FirstFrame) {
        if (awaitedFrame !== frame) return
        awaitedFrame = null
        state = CameraPreviewState.Streaming
        emit()
    }

    /** Identity of a surface and camera-open interval awaiting its first completed capture. */
    class FirstFrame

    /** Starts a new first-frame check on a warm stream without replacing its surface. */
    fun refresh() {
        if (closed || !cameraOpen || request == null) return
        state = CameraPreviewState.Starting
        awaitedFrame = FirstFrame()
        emit()
    }

    /** Pauses preview delivery while retaining the last available frame. */
    fun pause() {
        if (closed) return
        cameraAvailable(false)
        clearRequest()
    }

    /** Updates preview readiness when the camera closes or reopens. Reopening requires a fresh frame. */
    fun cameraAvailable(available: Boolean) {
        if (closed) return
        cameraOpen = available
        if (available) {
            if (state != CameraPreviewState.Streaming && request != null && awaitedFrame == null) awaitedFrame = FirstFrame()
        } else {
            awaitedFrame = null
            if (state == CameraPreviewState.Streaming) state = CameraPreviewState.Paused
            emit()
        }
    }

    /** Publishes the source crop and rotation not already applied by the producer. */
    private fun emit() {
        val info = transformation ?: return
        val size = request?.resolution ?: return
        val producer = producer ?: return
        val automatic = producer.handlesCropAndRotation()
        val rotation = info.rotationDegrees
        val swapped = automatic && rotation % 180 != 0
        val crop =
            if (automatic)
                Rect(
                    0,
                    0,
                    if (swapped) size.height else size.width,
                    if (swapped) size.width else size.height,
                )
            else info.cropRect.let { Rect(it.left, it.top, it.right, it.bottom) }
        publish(
            CameraPreviewDescription(
                textureId = producer.id(),
                width = if (swapped) size.height else size.width,
                height = if (swapped) size.width else size.height,
                rotationDegrees = if (automatic) 0 else rotation,
                mirrored = mirrored,
                state = state,
                cropRect = crop,
            )
        )
    }

    /** Invalidates surface metadata and frame confirmations for the outgoing request. */
    private fun resetRequest() {
        request = null
        transformation = null
        awaitedFrame = null
        state = CameraPreviewState.Starting
    }

    /** Withdraws the current camera surface. */
    private fun clearRequest() {
        val previous = request
        resetRequest()
        previous?.clearTransformationInfoListener()
        previous?.invalidate()
    }

    /** Rejects further work and starts release once all provided surfaces return. */
    fun dispose() {
        if (closed) return
        closed = true
        val failures = ExceptionCollector()
        failures.attempt { producer?.setCallback(null) }
        failures.attempt(::clearRequest)
        failures.attempt { publish(null) }
        failures.attempt(::finishDisposal)
        failures.throwIfFailed()
    }

    /** Releases the producer exactly once after CameraX has relinquished every surface. */
    private fun finishDisposal() {
        if (!closed || provided.isNotEmpty() || released.isCompleted) return
        try {
            producer?.release()
            released.complete(Unit)
        } catch (error: Exception) {
            released.completeExceptionally(error)
        }
    }
}
