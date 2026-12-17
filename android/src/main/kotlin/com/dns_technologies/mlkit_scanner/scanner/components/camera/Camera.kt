package com.dns_technologies.mlkit_scanner.scanner.components.camera

import android.util.Size
import androidx.lifecycle.LifecycleOwner
import java.util.concurrent.ExecutorService
import kotlinx.coroutines.Deferred

/** Callback invoked when camera initialization fails. */
typealias OnError = (e: Exception) -> Unit

/** Called with a borrowed frame that is valid only until the callback returns. */
typealias OnCameraFrame = (frame: CameraFrame) -> Unit

/** Callback invoked when the camera device opens or becomes unavailable. */
typealias OnCameraAvailabilityChanged = (availability: CameraAvailability) -> Unit

/** Camera device availability and optional opening failure. */
sealed interface CameraAvailability {
    /** The camera device is open; preview-frame delivery is tracked separately. */
    data object Open : CameraAvailability

    /**
     * The device is not open; an optional camera error explains the transition.
     *
     * @property errorCode Original state error code reported by the camera, when known.
     * @property cause Original camera failure retained for diagnostics.
     */
    data class Closed(val errorCode: Int? = null, val cause: Throwable? = null) :
        CameraAvailability
}

/**
 * Camera binding, preview delivery and asynchronous device controls.
 *
 * Lifecycle calls, control calls and state callbacks run on the main thread. Controls act on the
 * current binding and return their asynchronous completion. Calls must be ordered externally;
 * cancelling a returned result does not guarantee cancellation of hardware work.
 */
interface Camera {
    /** Whether the current binding has opened and can accept device controls. */
    val isReady: Boolean

    /** Observed torch state, or null when the camera state is unknown. */
    val torchEnabled: Boolean?

    /** Current absolute zoom factor, or null when the device cannot report it. */
    val zoomRatio: Float? get() = null

    /** Upper limit of the active frame rate range in frames per second, or null while unconfirmed. */
    val targetFps: Int? get() = null

    /** Analysis frame dimensions in pixels before rotation, or null when the size is unknown. */
    val analysisSize: Size? get() = null

    /** Reports current preview metadata, or null when output is withdrawn. */
    var onPreviewChanged: (CameraPreviewDescription?) -> Unit

    /** Completion of camera and preview resource disposal. */
    val disposal: Deferred<Unit>

    /** Updates the preview viewport used to map recognition crops and focus coordinates. */
    fun updateGeometry(size: Size)

    /**
     * Binds preview and analysis, completing after the device opens. Concurrent starts share
     * the same completion. Cancelling a waiter does not unbind the shared camera.
     */
    fun bind(
        lifecycleOwner: LifecycleOwner,
        analysisExecutor: ExecutorService,
        onAvailabilityChanged: OnCameraAvailabilityChanged,
        onError: OnError,
        selection: CameraSelection,
        stream: CameraStreamOptions,
    ): Deferred<Unit>

    /** Sets the frame callback for current and future bindings. Passing null leaves only the preview active. */
    fun setFrameReceiver(onFrame: OnCameraFrame?)

    /** Returns true when the camera has an active lifecycle binding. */
    fun isBound(): Boolean

    /** Clears metering regions and restores continuous focus when supported. */
    fun resetFocus(): Deferred<Unit>

    /**
     * Focuses at [x], [y] in preview viewport pixels, measured from its top-left corner. The caller
     * chooses the point; a non-positive delay disables auto-reset.
     */
    fun focus(resetDelayMs: Long, x: Float, y: Float): Deferred<Unit>

    /** Updates the running capture's target frame rate without replacing its outputs. */
    fun setFrameRate(fps: Int): Deferred<Unit>

    /** Applies an absolute zoom ratio within the current device's supported range. */
    fun setZoomRatio(ratio: Float): Deferred<Unit>

    /** Applies an absolute torch state; disabling an absent flash unit is a no-op. */
    fun setTorch(enabled: Boolean): Deferred<Unit>

    /** Removes the active lifecycle binding while keeping camera resources reusable. */
    fun unbind()

    /** Requires a frame captured after a new owner takes over an already running stream. */
    fun refreshPreview()

    /** Discards the last preview frame so it cannot reappear on a future stream. */
    fun discardPreview()

    /** Releases all camera and preview resources. */
    fun dispose()
}
