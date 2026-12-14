package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Camera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraFrame
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import com.dns_technologies.mlkit_scanner.scanner.models.RecognizeVisorCropRect
import com.dns_technologies.mlkit_scanner.scanner.utils.ScanAreaState
import com.dns_technologies.mlkit_scanner.utils.ExceptionCollector
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.Job

/** Owns frame processing and synchronous listener delivery across camera captures. */
internal class FrameAnalysis(
    /** Source of frames whose receiver is attached only while recognition is active. */
    private val camera: Camera,
    /** Owned recognition backend shared across scans and released during disposal. */
    private val analyzer: ImageBarcodeAnalyzer,
    /** Supplies the latest normalized crop on the analysis worker, or null for the full preview. */
    private val cropArea: () -> RecognizeVisorCropRect?,
) {
    /** Lazily allocated worker shared by camera frame callbacks. */
    private var analysisExecutor: ExecutorService? = null
    /** Protects analysis eligibility and listener membership across threads. */
    private val scanJobLock = Any()
    /** Active analysis lifetime, shared by frames until recognition pauses. */
    private var scanJob: Job? = null
    /** Cached recognition bounds for frames with matching geometry on the analysis worker. */
    private val scanAreaState = ScanAreaState()
    /** Synchronous result listeners guarded by [scanJobLock]. */
    private val scanResultListeners = linkedSetOf<OnScanResultListener>()

    /** Whether analysis has permanently stopped accepting frames and subscriptions. */
    private var isDisposed = false

    /** Returns the shared analysis worker, creating it on first use. Throws after shutdown. */
    fun getOrCreateAnalysisExecutor(): ExecutorService =
        synchronized(scanJobLock) {
            if (isDisposed) throw PluginError.CameraSessionDisposed
            analysisExecutor ?: Executors.newSingleThreadExecutor().also { analysisExecutor = it }
        }

    /** Resumes analysis with the period already retained by the analyzer. */
    fun resume() {
        val activeScan = synchronized(scanJobLock) {
            if (isDisposed || scanJob?.isActive == true) return
            Job().also { scanJob = it }
        }
        try {
            camera.setFrameReceiver { frame -> analyzeFrame(frame, activeScan) }
        } catch (error: Exception) {
            synchronized(scanJobLock) {
                if (scanJob === activeScan) revokeJob()
            }
            throw error
        }
    }

    /** Pauses frame analysis without releasing analyzer resources. */
    fun pause() {
        if (revokeJob()) camera.setFrameReceiver(null)
    }

    /** Revokes the active scan and returns whether a frame receiver needs to be detached. */
    private fun revokeJob(): Boolean = synchronized(scanJobLock) {
        val previous = scanJob ?: return@synchronized false
        scanJob = null
        previous.cancel()
        true
    }

    /** Sets the cooldown in milliseconds after a successful recognition. */
    fun setScanPeriod(periodMs: Int) {
        synchronized(scanJobLock) { if (!isDisposed) analyzer.updatePeriod(periodMs) }
    }

    /** Subscribes to decoded results; the same listener is registered at most once. */
    fun subscribe(listener: OnScanResultListener): ScanResultSubscription {
        synchronized(scanJobLock) {
            if (isDisposed) throw PluginError.CameraSessionDisposed
            scanResultListeners += listener
        }
        return ScanResultSubscription {
            synchronized(scanJobLock) { scanResultListeners -= listener }
        }
    }

    /** Processes the frame only for the scan that registered its receiver. */
    private fun analyzeFrame(frame: CameraFrame, activeScan: Job) {
        if (!activeScan.isActive) return
        val area = cropArea()
        val source = if (frame.mirrored && area != null) area.copy(centerOffsetX = -area.centerOffsetX) else area
        val cropRect = scanAreaState.resolve(frame, source)
        if (cropRect.isEmpty) return
        val result = analyzer.analyze(frame, cropRect, activeScan) ?: return
        emitScanResult(if (frame.mirrored) result.map { it.mirrored() } else result, activeScan)
    }

    /** Delivers results to active listeners while recognition remains enabled. */
    private fun emitScanResult(result: List<Barcode>, activeScan: Job) =
        synchronized(scanJobLock) {
            // A listener can synchronously pause/restart scanning or cancel another subscription.
            // Snapshot iteration tolerates those edits; recheck eligibility before each delivery.
            for (listener in scanResultListeners.toList()) {
                if (!activeScan.isActive) return
                if (listener in scanResultListeners) listener(result)
            }
        }

    /** Permanently stops frame processing and result delivery without releasing the worker. */
    fun stop() = synchronized(scanJobLock) {
        isDisposed = true
        revokeJob()
        scanResultListeners.clear()
    }

    /** Shuts down the analysis worker and releases the analyzer. The camera must already be detached from the worker. */
    fun dispose() {
        val failures = ExceptionCollector()
        failures.attempt { analysisExecutor?.shutdownNow() }
        failures.attempt(analyzer::dispose)
        failures.throwIfFailed()
    }
}

/** Receives decoded results synchronously on the analysis thread. */
typealias OnScanResultListener = (result: List<Barcode>) -> Unit

/** Handle used to stop receiving scanner results. */
class ScanResultSubscription internal constructor(onCancel: () -> Unit) {
    /** One-time cleanup callback for removing this listener. */
    private val cancellation = AtomicReference<(() -> Unit)?>(onCancel)

    /** Unsubscribes the listener. Concurrent or repeated calls run cleanup at most once. */
    fun cancel() {
        // Clear ownership before invoking user code, including reentrant or throwing cleanup.
        cancellation.getAndSet(null)?.invoke()
    }
}
