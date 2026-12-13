package com.dns_technologies.mlkit_scanner.permissions

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import androidx.annotation.MainThread
import androidx.annotation.VisibleForTesting
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Owns a queue of runtime permission requests, with at most one Android request in flight. Callers
 * requesting the same permission share its result, including while it is queued.
 *
 * All entry points run on the main thread, including coroutine calls and their resumptions.
 * Permission results must be forwarded to onRequestPermissionsResult; an Activity is retained only while attached.
 * Configuration changes preserve requests, whereas final detach completes them as denied.
 */
@MainThread
internal class PermissionGateway(
    /** Checks whether the given Activity already has the requested permission. */
    private val permissionChecker: (Activity, String) -> Boolean = { activity, permission ->
        ContextCompat.checkSelfPermission(activity, permission) == PackageManager.PERMISSION_GRANTED
    },
    /** Requests a system permission prompt for the supplied Activity, permission and request code. */
    private val permissionRequester: (Activity, String, Int) -> Unit =
        { activity, permission, requestCode ->
            ActivityCompat.requestPermissions(activity, arrayOf(permission), requestCode)
        },
) {
    /** Activity retained between attach and detach calls. */
    private var activity: Activity? = null
    /** Outstanding requests in prompt order, grouped by permission. */
    private val pendingRequests = linkedMapOf<String, PermissionRequest>()

    /** Rechecks the outstanding request and resumes queued work on the new Activity. */
    fun attach(activity: Activity) {
        this.activity = activity
        pendingRequests.values.firstOrNull()?.let { request ->
            if (permissionChecker(activity, request.permission)) complete(request, isGranted = true)
        }
        dispatchNext()
    }

    /** Releases the old Activity without interrupting the system request or its callers. */
    fun detachForConfigChange() {
        activity = null
    }

    /** Ends the Activity attachment and completes all outstanding requests as denied. Safe to repeat. */
    fun detachFinal() {
        activity = null
        val requests = pendingRequests.values.toList()
        pendingRequests.clear()
        requests.forEach { it.result.complete(false) }
    }

    /** Returns whether camera access is granted, prompting the user if needed. */
    suspend fun requestCameraPermission(): Boolean =
        requestPermission(Manifest.permission.CAMERA, requestCode = 0)

    /**
     * Requests access to [permission], which must be an OS-supported runtime permission declared
     * in the manifest. The [requestCode] must remain stable for that permission and differ from
     * codes used by other permissions and request owners in the same Activity.
     *
     * Different permissions are requested sequentially. Cancelling one caller does not cancel
     * another caller's wait. A queued request with no active callers is discarded; a dispatched
     * request stays owned until its callback or final detach because Android cannot cancel it.
     * During configuration detach, callers can join existing requests but cannot create new ones.
     */
    @VisibleForTesting(otherwise = VisibleForTesting.PRIVATE)
    internal suspend fun requestPermission(permission: String, requestCode: Int): Boolean {
        val callerContext = currentCoroutineContext()
        callerContext.ensureActive()
        require(permission.isNotBlank()) { "Permission name must not be blank" }
        val currentActivity = activity
        if (currentActivity != null && permissionChecker(currentActivity, permission)) return true
        val request =
            pendingRequests[permission]
                ?: run {
                    if (currentActivity == null) return false
                    // No suspension between looking up a request and publishing its owner.
                    PermissionRequest(permission, requestCode).also {
                        pendingRequests[permission] = it
                    }
                }
        val caller = callerContext[Job]
        request.callers += caller
        return try {
            dispatchNext()
            request.result.await()
        } finally {
            request.callers.remove(caller)
            if (!request.isDispatched && !request.hasActiveCallers) {
                complete(request, isGranted = false)
                dispatchNext()
            }
        }
    }

    /** Handles the active prompt's result. Returns false for unrelated callbacks. Invalid results deny access. */
    fun onPermissionResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ): Boolean {
        val request = pendingRequests.values.firstOrNull() ?: return false
        if (!request.isDispatched || requestCode != request.requestCode) return false
        val isGranted =
            if (permissions.isEmpty() && grantResults.isEmpty()) {
                false
            } else {
                if (permissions.singleOrNull() != request.permission) return false
                // During configuration detach, this complete single-permission result is
                // sufficient.
                // With an Activity, recheck the requested permission rather than trusting stale
                // data.
                when (val result = grantResults.singleOrNull()) {
                    PackageManager.PERMISSION_GRANTED,
                    PackageManager.PERMISSION_DENIED ->
                        activity?.let { permissionChecker(it, request.permission) }
                            ?: (result == PackageManager.PERMISSION_GRANTED)
                    else -> false
                }
            }
        complete(request, isGranted)
        dispatchNext()
        return true
    }

    /** Advances waiting callers while allowing at most one system permission prompt. */
    private fun dispatchNext() {
        while (pendingRequests.isNotEmpty()) {
            val currentActivity = activity ?: return
            // Completion can resume callers that change the queue, so read its live head each time.
            val request = pendingRequests.values.first()
            if (request.isDispatched) return
            if (!request.hasActiveCallers) {
                complete(request, isGranted = false)
                continue
            }
            if (permissionChecker(currentActivity, request.permission)) {
                complete(request, isGranted = true)
                continue
            }
            try {
                request.dispatch(currentActivity, permissionRequester)
                return
            } catch (error: CancellationException) {
                if (remove(request)) request.result.cancel(error)
            } catch (_: RuntimeException) {
                complete(request, isGranted = false)
            }
        }
    }

    /** Completes the permission request for all waiting callers. */
    private fun complete(request: PermissionRequest, isGranted: Boolean) {
        if (!remove(request)) return
        request.result.complete(isGranted)
    }

    /** Removes a pending permission request, leaving any replacement intact. */
    private fun remove(request: PermissionRequest): Boolean {
        // An old caller's cleanup must not remove a replacement under the same permission key.
        if (pendingRequests[request.permission] !== request) return false
        pendingRequests.remove(request.permission)
        return true
    }

    /**
     * Shared callers and Android prompt ownership for one permission.
     *
     * @property permission Android permission name used as the pending-request key.
     * @property requestCode Correlation code supplied by the permission-specific entry point.
     */
    private class PermissionRequest(val permission: String, val requestCode: Int) {
        // No parent Job: caller cancellation must not cancel the shared Android request.
        /** Shared completion independent of every caller's cancellation job. */
        val result = CompletableDeferred<Boolean>()
        /** Jobs currently awaiting this request; null represents a caller without a job. */
        val callers = mutableListOf<Job?>()
        // Check jobs directly: cancellation can precede execution of a caller's finally block.
        /** Whether any caller is still waiting for the permission result. */
        val hasActiveCallers: Boolean
            get() = callers.any { it?.isActive != false }

        /** Whether Android already owns this prompt and must eventually return its result. */
        var isDispatched = false
            private set

        /** Opens the system prompt and marks this request as awaiting an Android result. */
        fun dispatch(activity: Activity, requester: (Activity, String, Int) -> Unit) {
            // Publish correlation before Android can invoke a synchronous callback.
            isDispatched = true
            requester(activity, permission, requestCode)
        }
    }
}
