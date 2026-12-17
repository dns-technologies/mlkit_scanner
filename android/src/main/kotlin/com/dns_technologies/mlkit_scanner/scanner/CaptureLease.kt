package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.PluginError.Companion.fail
import io.flutter.plugin.common.MethodChannel.Result
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive

/**
 * Exclusive camera ownership and the operations cancelled when ownership ends.
 *
 * @property consumer Consumer that owns this capture.
 * @property id Capture identifier shared by commands and events.
 */
internal class CaptureLease(val consumer: ScannerConsumer, val id: String) {
    /** Main-thread supervisor cancelled when capture ownership is revoked. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** Current recognition request, absent after cancellation or a failed start. */
    private var scan: Scan? = null
    /** ID of the subscription eligible to receive results, or null while recognition is inactive or starting. */
    val activeSubscriptionId: String? get() = scan?.takeIf { it.pendingDelay == null }?.id
    /** Pending camera setup that a new capture with the same ID can replace. */
    private var captureWork: Job? = null
    /** Whether scan commands can still be queued for a pending camera setup. */
    val configuring: Boolean get() = !configured && captureWork != null
    /** Whether the current capture has acknowledged its camera settings. */
    var configured = false
        private set

    /**
     * Starts [action] immediately and reports cancellation even if the device finishes late.
     * On success, [reply] receives the collected rejections or true for an exact match.
     */
    fun launchControl(reply: Result, action: suspend (MutableList<SettingRejection<*>>) -> Unit) {
        val rejections = mutableListOf<SettingRejection<*>>()
        val work = scope.async(start = CoroutineStart.UNDISPATCHED) {
            ensureActive()
            action(rejections)
        }
        work.invokeOnCompletion { error -> reply.complete(rejections, true, error) }
    }

    /** Completes a call once, translating capture cancellation into the channel disposal error. */
    private fun Result.complete(rejections: List<SettingRejection<*>>, successValue: Any?, error: Throwable?) {
        when (error) {
            null -> {
                val changes = buildMap<String, Any> { rejections.forEach { it.writeTo(this) } }
                success(changes.ifEmpty { successValue })
            }
            is CancellationException -> fail(PluginError.CameraSessionDisposed)
            else -> fail(error)
        }
    }

    /**
     * Starts camera setup and cancels the previous attempt. Each request receives one reply,
     * even if cancelled before startup. A successful reply carries rejections or null for an exact match.
     */
    fun launchCapture(reply: Result, action: suspend (MutableList<SettingRejection<*>>) -> Unit) {
        val rejections = mutableListOf<SettingRejection<*>>()
        val next = scope.async(start = CoroutineStart.LAZY) { action(rejections) }
        val previous = captureWork
        captureWork = next
        configured = false
        next.invokeOnCompletion { error ->
            if (captureWork === next) captureWork = null
            reply.complete(rejections, null, error)
        }
        // Cancelling the previous request may synchronously start another capture.
        previous?.cancel()
        next.start()
    }

    /** Allows subsequent scans to start immediately after camera setup succeeds. */
    fun markConfigured() {
        configured = true
    }

    /** Replaces the subscription immediately, even while the camera is starting. */
    fun startScan(id: String, periodMs: Int) {
        if (!scope.isActive) throw PluginError.CameraSessionDisposed
        if (id.isEmpty()) throw PluginError.InvalidArguments
        scan = Scan(id, periodMs)
    }

    /** Sets the recognition cooldown in milliseconds for a scan awaiting camera setup. */
    fun updatePendingPeriod(value: Int) {
        scan?.takeIf { it.pendingDelay != null }?.pendingDelay = value
    }

    /** Starts the pending scan and enables result delivery only if the request remains current. */
    fun activateScan(start: (Int) -> Unit) {
        val request = scan ?: return
        val delay = request.pendingDelay ?: return
        try {
            start(delay)
            request.pendingDelay = null
        } catch (error: Exception) {
            if (scan === request) scan = null
            throw error
        }
    }

    /** Revokes recognition independently of camera ownership. */
    fun cancelScan() {
        scan = null
    }

    /** Cancels camera setup and controls and revokes recognition. */
    fun close() {
        cancelScan()
        scope.cancel()
    }

    /**
     * Recognition subscription for a single capture.
     *
     * @property id Identifier attached to results for this subscription.
     * @property pendingDelay Cooldown in milliseconds, or null once recognition is active.
     */
    private class Scan(val id: String, var pendingDelay: Int?)
}
