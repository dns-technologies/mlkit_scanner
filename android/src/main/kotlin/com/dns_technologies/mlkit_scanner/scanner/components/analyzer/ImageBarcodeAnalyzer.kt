package com.dns_technologies.mlkit_scanner.scanner.components.analyzer

import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.optimization.FrameAnalysisGate
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import kotlinx.coroutines.Job

/**
 * Base class for barcode analyzers independent of a concrete image-analysis library.
 *
 * Provides time-based frame throttling, exclusive frame processing and thread-safe resource
 * disposal to every implementation.
 *
 * @param barcodeFormats Format mask of the initial capture.
 * @param delay Cooldown in milliseconds after a successful recognition.
 * @param currentTimeMs Monotonic clock used by the analysis throttle.
 */
abstract class ImageBarcodeAnalyzer
protected constructor(
    barcodeFormats: Int,
    delay: Int,
    currentTimeMs: () -> Long = android.os.SystemClock::elapsedRealtime,
) {
    /** Format mask published by the current capture before frame delivery resumes. */
    @Volatile internal var barcodeFormats: Int = barcodeFormats

    /** Monotonic cooldown gate accessed by the exclusive analysis invocation. */
    private val frameAnalysisGate = FrameAnalysisGate(delay, currentTimeMs)
    /** Protects analysis ownership and deferred disposal decisions. */
    private val lifecycleLock = Any()
    // Guarded by lifecycleLock. Recognition and resource cleanup never hold this lock.
    /** Whether a frame is currently being analyzed, guarded by [lifecycleLock]. */
    private var isAnalyzing = false
    /** Whether new frames are rejected and remaining resources are due for cleanup. */
    private var isDisposed = false

    /**
     * Attempts recognition synchronously; busy, disposed or throttled calls return null. The caller
     * owns [frame] and must keep it open until this call returns.
     */
    fun analyze(frame: CameraFrame, cropRect: Rect?): List<Barcode>? = analyze(frame, cropRect, null)

    /** Attempts recognition within a scan whose cancellation revokes frame eligibility. */
    internal fun analyze(frame: CameraFrame, cropRect: Rect?, scan: Job?): List<Barcode>? {
        synchronized(lifecycleLock) {
            if (isDisposed || isAnalyzing || scan?.isActive == false) return null
            isAnalyzing = true
        }
        return try {
            if (!frameAnalysisGate.acceptsFrame(scan, frame, cropRect) || scan?.isActive == false) return null
            var result: List<Barcode>? = null
            try {
                analyzeFrame(frame, cropRect)?.takeIf { it.isNotEmpty() }.also { result = it }
            } finally {
                if (scan?.isActive != false) {
                    frameAnalysisGate.completeAnalysis(barcodeFound = result != null)
                }
            }
        } finally {
            val shouldClose =
                synchronized(lifecycleLock) {
                    isAnalyzing = false
                    isDisposed
                }
            if (shouldClose) disposeAnalyzer()
        }
    }

    /** Updates the cooldown applied only after a successful recognition. */
    fun updatePeriod(periodMs: Int) {
        frameAnalysisGate.updateSuccessfulScanPeriod(periodMs)
    }

    /**
     * Rejects new analysis and closes idle resources on the calling thread. An active invocation
     * owns deferred cleanup; this call does not wait for it or invalidate its result.
     */
    fun dispose() {
        val shouldClose =
            synchronized(lifecycleLock) {
                if (isDisposed) return
                isDisposed = true
                !isAnalyzing
            }
        // Either this call owns cleanup, or the active analyze() will do it in its finally.
        if (shouldClose) disposeAnalyzer()
    }

    /**
     * Analyzes an accepted frame. Implementations must finish all access to borrowed frame data
     * before returning, including SDK work that continues after a thread is interrupted.
     */
    protected abstract fun analyzeFrame(frame: CameraFrame, cropRect: Rect?): List<Barcode>?

    /** Releases owned resources once, on the disposing thread or the last analysis thread. */
    protected abstract fun disposeAnalyzer()
}
