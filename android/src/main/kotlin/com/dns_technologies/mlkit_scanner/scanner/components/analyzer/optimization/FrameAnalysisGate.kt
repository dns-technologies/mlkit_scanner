package com.dns_technologies.mlkit_scanner.scanner.components.analyzer.optimization

import android.os.SystemClock
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.LumaGrid
import com.dns_technologies.mlkit_scanner.scanner.components.camera.LumaSamplingFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlinx.coroutines.Job

/** Tracks cooldown for the current scan. Frame checks and completions must be serialized. */
internal class FrameAnalysisGate(
    successfulScanPeriodMs: Int,
    /** Monotonic clock in milliseconds for recognition and scene sampling deadlines. */
    private val currentTimeMs: () -> Long = SystemClock::elapsedRealtime,
) {
    /** Cooldown in milliseconds read at successful completion and adjustable from another thread. */
    private val successfulScanPeriodMs = AtomicInteger(successfulScanPeriodMs)
    /** Scan whose cooldown and reference samples are currently valid. */
    private var scan: Job? = null
    /** Earliest time for a regular recognition attempt on the monotonic clock. */
    private var nextAnalysisTimeMs = 0L
    /** Earliest time to check whether the scene has changed during a cooldown. */
    private var nextSceneProbeMs = 0L
    /** Luma samples from the most recent regularly scheduled frame admitted for analysis. */
    private val referenceSamples = ByteArray(LumaGrid.SAMPLE_COUNT)
    /** Reusable buffer for comparing a candidate frame with the reference scene. */
    private val probeSamples = ByteArray(LumaGrid.SAMPLE_COUNT)
    /** Signed sample positions from the previous weak change awaiting confirmation. */
    private val pendingWeakChanges = IntArray(WEAK_CHANGE_COUNT)
    /** Signed sample positions from the current probe, with the sign indicating brightening or darkening. */
    private val currentWeakChanges = IntArray(WEAK_CHANGE_COUNT)
    /** Whether a matching weak change on the next probe is sufficient for an early retry. */
    private var hasPendingWeakChange = false
    /** Whether the current analysis is an early retry triggered by a scene change. */
    private var acceptedEarlyRetry = false
    /** Whether the reference samples are valid for scene comparison. */
    private var hasReference = false
    /** Crop used for the reference samples, or null for the full frame. */
    private var referenceCrop: Rect? = null
    /** Reference frame width in pixels used to reject comparisons across resolution changes. */
    private var referenceWidth = 0
    /** Reference frame height in pixels used to reject comparisons across resolution changes. */
    private var referenceHeight = 0
    /** Reference orientation in degrees used to reject comparisons across rotations. */
    private var referenceRotation = 0

    /**
     * Decides whether to analyze the frame and records the scene for possible retries.
     * A new scan is immediately eligible regardless of the previous cooldown.
     */
    fun acceptsFrame(scan: Job? = null, frame: CameraFrame? = null, cropRect: Rect? = null): Boolean {
        if (this.scan !== scan) {
            this.scan = scan
            nextAnalysisTimeMs = 0L
            clearReference()
        }
        val now = currentTimeMs()
        val lumaFrame = frame as? LumaSamplingFrame
        if (now >= nextAnalysisTimeMs) {
            hasPendingWeakChange = false
            acceptedEarlyRetry = false
            hasReference = lumaFrame?.sampleLuma(cropRect, referenceSamples) == true
            if (hasReference && lumaFrame != null) {
                referenceCrop = cropRect
                referenceWidth = lumaFrame.width
                referenceHeight = lumaFrame.height
                referenceRotation = lumaFrame.rotationDegree
            }
            return true
        }

        val sceneRetry = acceptsSceneRetry(now, lumaFrame, cropRect)
        // One scene retry per miss prevents repeated analysis of a moving background.
        if (sceneRetry) clearReference()
        acceptedEarlyRetry = sceneRetry
        return sceneRetry
    }

    /** Allows an early attempt after a scene change if enough time remains before the scheduled retry. */
    private fun acceptsSceneRetry(now: Long, lumaFrame: LumaSamplingFrame?, cropRect: Rect?): Boolean {
        if (!hasReference || now < nextSceneProbeMs) return false
        if (lumaFrame == null) {
            hasPendingWeakChange = false
            return false
        }
        // Leave a buffer before the scheduled attempt because the early retry uses the same analyzer.
        if (nextAnalysisTimeMs - now < SCENE_RETRY_GUARD_MS) return false
        if (referenceCrop != cropRect || referenceWidth != lumaFrame.width ||
            referenceHeight != lumaFrame.height || referenceRotation != lumaFrame.rotationDegree
        ) {
            clearReference()
            return false
        }
        nextSceneProbeMs = now + SCENE_PROBE_INTERVAL_MS
        if (!lumaFrame.sampleLuma(cropRect, probeSamples)) {
            hasPendingWeakChange = false
            return false
        }
        return sceneChanged()
    }

    /** Updates the cooldown read when a successful recognition completes. */
    fun updateSuccessfulScanPeriod(periodMs: Int) {
        successfulScanPeriodMs.set(periodMs)
    }

    /** Updates the recognition deadline after an attempt. A failed early retry preserves the regular deadline. */
    fun completeAnalysis(barcodeFound: Boolean) {
        val now = currentTimeMs()
        if (barcodeFound) {
            nextAnalysisTimeMs = now + successfulScanPeriodMs.get().toLong()
            clearReference()
        } else if (!acceptedEarlyRetry) {
            nextAnalysisTimeMs = now + FAILED_ANALYSIS_INTERVAL_MS
            nextSceneProbeMs = now + EARLIEST_SCENE_RETRY_MS
        }
        acceptedEarlyRetry = false
    }

    /** Discards the baseline and any unconfirmed changes without moving the next analysis deadline. */
    private fun clearReference() {
        hasReference = false
        referenceCrop = null
        hasPendingWeakChange = false
    }

    /** Accepts a strong change immediately or a weaker change repeated at the same positions in the same direction. */
    private fun sceneChanged(): Boolean {
        var significant = 0
        for (index in referenceSamples.indices) {
            val previous = referenceSamples[index].toInt() and 0xff
            val next = probeSamples[index].toInt() and 0xff
            val delta = next - previous
            if (abs(delta) < MIN_LUMA_CHANGE) continue
            if (significant == WEAK_CHANGE_COUNT) return true
            // One-based indices preserve the direction of the first sample.
            currentWeakChanges[significant++] = if (delta > 0) index + 1 else -(index + 1)
        }
        if (significant != WEAK_CHANGE_COUNT) {
            hasPendingWeakChange = false
            return false
        }
        // Confirm weak changes at the same locations and in the same direction to reject one-off exposure shifts.
        val confirmed = hasPendingWeakChange && currentWeakChanges.contentEquals(pendingWeakChanges)
        currentWeakChanges.copyInto(pendingWeakChanges)
        hasPendingWeakChange = true
        return confirmed
    }

    private companion object {
        /** Delay after a regular recognition attempt finds no barcode. */
        const val FAILED_ANALYSIS_INTERVAL_MS = 1_000L
        /** Minimum time after a miss before a scene change may trigger another attempt. */
        const val EARLIEST_SCENE_RETRY_MS = 150L
        /** Minimum interval between luma checks during the same cooldown. */
        const val SCENE_PROBE_INTERVAL_MS = 100L
        /** Time reserved before a scheduled attempt to avoid starting a competing early retry. */
        const val SCENE_RETRY_GUARD_MS = 100L
        /** Smallest absolute brightness difference that counts as a changed sample. */
        const val MIN_LUMA_CHANGE = 24
        /** Number of changed samples sufficient to trigger an immediate retry. */
        const val MIN_CHANGED_SAMPLES = 4
        /** Number of changed samples that require a matching second probe before retrying. */
        const val WEAK_CHANGE_COUNT = MIN_CHANGED_SAMPLES - 1
    }
}
