package com.dns_technologies.mlkit_scanner

import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.cropArguments
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.fullCrop
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testConfiguration
import com.dns_technologies.mlkit_scanner.ErrorAssertions.verifyError
import kotlin.coroutines.Continuation
import kotlin.coroutines.intrinsics.COROUTINE_SUSPENDED
import kotlin.coroutines.resume
import kotlinx.coroutines.runBlocking
import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.util.Size
import com.dns_technologies.mlkit_scanner.permissions.PermissionGateway
import com.dns_technologies.mlkit_scanner.scanner.CaptureLease
import com.dns_technologies.mlkit_scanner.scanner.Scanner
import com.dns_technologies.mlkit_scanner.scanner.SettingRejection
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewDescription
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewState
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.*
import org.junit.experimental.runners.Enclosed
import org.junit.runner.RunWith
import org.junit.Test
import org.mockito.Mockito.*
import org.robolectric.annotation.Config
import org.robolectric.RobolectricTestRunner

@RunWith(Enclosed::class)
internal class MlkitScannerPluginTest {
    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class CaptureAndControls {
        /** Active native capture used by the control routing tests. */
        private val controls by lazy {
            TexturePluginFixture().apply {
                call("capture", arguments(1, "active"))
                clearInvocations(scanner)
            }
        }

        @Test fun `permission completes before scanner receives any capture work`() {
            val f = PermissionFixture()
            clearInvocations(f.plugin.scanner)
            val reply = f.capture(1)
            assertEquals(1, f.prompts)
            assertEquals(0, reply.replies)
            verifyNoInteractions(f.plugin.scanner)
            f.complete(false)
            assertEquals(PluginError.AuthorizationCameraError.errorCode, reply.error)
            assertEquals(1, reply.replies)
            verifyNoInteractions(f.plugin.scanner)
        }

        @Test fun `closing capture cannot revive scanner after late permission approval`() {
            val f = PermissionFixture()
            val reply = f.capture(1)
            val lease = "permission-1"
            f.plugin.call("release", mapOf("captureId" to lease))
            clearInvocations(f.plugin.scanner)
            f.complete(true)
            assertEquals(1, reply.replies)
            assertEquals(PluginError.CameraSessionDisposed.errorCode, reply.error)
            verifyNoInteractions(f.plugin.scanner)
        }

        @Test fun `replacement capture shares pending permission prompt without reviving old owner`() {
            val f = PermissionFixture()
            val first = f.capture(1)
            val second = f.capture(2)
            clearInvocations(f.plugin.scanner)
            assertEquals(1, f.prompts)
            assertEquals(PluginError.CameraSessionDisposed.errorCode, first.error)
            f.complete(false)
            assertEquals(1, first.replies)
            assertEquals(1, second.replies)
            assertEquals(PluginError.AuthorizationCameraError.errorCode, second.error)
            verifyNoInteractions(f.plugin.scanner)
        }

        @Test fun `canceling recognition during capture closes the pending scan lease`() {
            val f = PermissionFixture()
            val reply = f.capture(1, "scan")
            assertEquals(0, reply.replies)
            val cancel = f.plugin.call("cancelScan", mapOf("captureId" to "permission-1"))
            assertEquals(true, cancel.value)
            clearInvocations(f.plugin.scanner)

            f.complete(true)

            assertEquals(1, reply.replies)
            assertNull(reply.error)
            verify(f.plugin.scanner, never()).startScan(anyInt())
        }


        @Test
        fun `recapturing with the same ID cancels the previous wait for permission`() {
            val f = PermissionFixture()
            val first = f.capture(1, "first")
            val replacement = f.capture(1, "second")

            assertEquals(1, f.prompts)
            assertEquals(1, first.replies)
            assertEquals(PluginError.CameraSessionDisposed.errorCode, first.error)
            assertEquals(0, replacement.replies)

            f.complete(true)

            assertEquals(1, first.replies)
            assertEquals(1, replacement.replies)
            assertNull(replacement.error)
            assertEquals(1, mockingDetails(f.plugin.scanner).invocations.count { it.method.name == "select" })
            verify(f.plugin.scanner, times(1)).startScan(0)
        }

        @Test
        fun `deferred scanning starts only the latest subscription with its delay`() {
            val f = PermissionFixture()
            val capture = f.capture(1, "initial")

            val scan = f.plugin.call("startScan",
                mapOf("captureId" to "permission-1", "subscriptionId" to "replacement", "delay" to 215))
            val delay = f.plugin.call("setScanDelay", mapOf("captureId" to "permission-1", "delay" to 325))

            assertEquals(1, scan.replies)
            assertEquals(1, delay.replies)
            assertNull(scan.error)
            assertEquals(true, delay.value)
            verify(f.plugin.scanner, never()).startScan(anyInt())

            f.complete(true)

            assertEquals(1, capture.replies)
            assertNull(capture.error)
            verify(f.plugin.scanner).startScan(325)
            verify(f.plugin.scanner, never()).startScan(0)
            verify(f.plugin.scanner, never()).startScan(215)
        }

        @Test
        fun `an invalid delay is rejected while capture without a subscription is pending`() {
            val f = PermissionFixture()
            val capture = f.capture(1)

            val delay = f.plugin.call("setScanDelay", mapOf("captureId" to "permission-1"))

            assertEquals(1, delay.replies)
            assertEquals(PluginError.InvalidArguments.errorCode, delay.error)
            assertEquals(0, capture.replies)
            verify(f.plugin.scanner, never()).setScanPeriod(anyInt())
            f.complete(false)
        }


        private class PermissionFixture {
            val plugin = TexturePluginFixture()
            var granted = false
            var prompts = 0
            private val gateway = PermissionGateway(
                permissionChecker = { _, _ -> granted },
                permissionRequester = { _, _, _ -> prompts++ },
            )
            init {
                gateway.attach(mock(Activity::class.java))
                plugin.set("permissions", gateway)
            }
            fun capture(viewId: Int, scan: String? = null) = plugin.call("capture", plugin.arguments(viewId, "permission-$viewId") + mapOf("subscriptionId" to scan))
            fun complete(allowed: Boolean) {
                granted = allowed
                assertTrue(gateway.onPermissionResult(0, arrayOf(Manifest.permission.CAMERA),
                    intArrayOf(if (allowed) PackageManager.PERMISSION_GRANTED else PackageManager.PERMISSION_DENIED)))
            }
        }

        @Test fun `engine detach disposes hardware and rejects subsequent work`() {
            val f = TexturePluginFixture(); f.open(1)
            f.plugin.onDetachedFromEngine(mock(FlutterPlugin.FlutterPluginBinding::class.java))
            verify(f.scanner).dispose()
            assertEquals(PluginError.CameraSessionDisposed.errorCode, f.call("capture", f.arguments(2)).error)
        }
        @Test fun `invalid consumer cannot allocate a capture`() {
            val f = TexturePluginFixture()
            for (id in listOf(-1, true, "1")) {
                assertEquals(PluginError.InvalidArguments.errorCode, f.call("capture", f.arguments(id)).error)
            }
        }

        // region Capture-scoped controls
        /** Routes a control through the same capture check as a Flutter call. */
        private fun executeControl(call: MethodCall, result: MethodChannel.Result) {
            val arguments = call.arguments
            val scoped = when {
                arguments is Map<*, *> -> arguments + ("captureId" to "active")
                call.method == "cancelScan" -> mapOf("captureId" to "active")
                else -> arguments
            }
            controls.plugin.onMethodCall(MethodCall(call.method, scoped), result)
        }

        @Test
        fun `CancelScan applies arguments without view or subscription identifiers`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("cancelScan", null), reply)
            verify(scanner).pauseScan()
            verify(reply).success(true)
        }

        @Test
        fun `SetScanDelay applies arguments without view or subscription identifiers`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("setScanDelay", mapOf("delay" to 300)), reply)
            verify(scanner).setScanPeriod(300)
            verify(reply).success(true)
        }

        @Test
        fun `SetScanDelay rejects malformed arguments before invoking scanner`() {
            val scanner = controls.scanner
            for (arguments in listOf(mapOf("delay" to true))) {
                val reply = mock(MethodChannel.Result::class.java)
                executeControl(MethodCall("setScanDelay", arguments), reply)
                verifyError(reply, PluginError.InvalidArguments)
            }
            verifyNoInteractions(scanner)
        }

        @Test
        fun `SetScanDelay delay range remains validated by Dart`() {
            val scanner = controls.scanner
            executeControl(MethodCall("setScanDelay", mapOf("delay" to -1)), mock(MethodChannel.Result::class.java))
            verify(scanner).setScanPeriod(-1)
        }

        @Test
        fun `SetZoomRatio applies arguments without view or subscription identifiers`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("setZoomRatio", mapOf("value" to 2.5)), reply)
            verify(scanner).setZoomRatio(2.5F)
            verify(reply).success(true)
        }

        @Test
        fun `SetZoomRatio camera control failure preserves its typed channel error and completes once`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val failure = PluginError.CameraError("Failed to set camera zoom ratio to 2.5", viewId = 42)
            doAnswer { throw failure }.`when`(scanner).setZoomRatio(2.5F)
            val reply = mock(MethodChannel.Result::class.java)

            executeControl(MethodCall("setZoomRatio", mapOf("value" to 2.5)), reply)

            verifyError(reply, failure)
            verifyNoMoreInteractions(reply)
            verify(scanner).setZoomRatio(2.5F)
        }

        @Test
        fun `SetZoomRatio rejects malformed arguments before invoking scanner`() {
            val scanner = controls.scanner
            for (arguments in listOf(null, mapOf("value" to "bad"))) {
                val reply = mock(MethodChannel.Result::class.java)
                executeControl(MethodCall("setZoomRatio", arguments), reply)
                verifyError(reply, PluginError.InvalidArguments)
            }
            verifyNoInteractions(scanner)
        }

        @Test
        fun `SetCropArea applies arguments without view or subscription identifiers`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("setCropAreaMethod", mapOf("cropRect" to (cropArguments + ("scaleWidth" to 0.5)))), reply)
            verify(scanner).setCropArea(fullCrop.copy(scaleWidth = 0.5))
            verify(reply).success(true)
        }

        @Test
        fun `SetCropArea rejects malformed arguments before invoking scanner`() {
            val scanner = controls.scanner
            for (arguments in listOf(mapOf("cropRect" to "bad"))) {
                val reply = mock(MethodChannel.Result::class.java)
                executeControl(MethodCall("setCropAreaMethod", arguments), reply)
                verifyError(reply, PluginError.InvalidArguments)
            }
            verifyNoInteractions(scanner)
        }

        @Test
        fun `ToggleFlash applies arguments without view or subscription identifiers`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("toggleFlash", mapOf("value" to true)), reply)
            verify(scanner).setTorch(true)
            verify(reply).success(true)
        }

        @Test
        fun `ToggleFlash rejects malformed arguments before invoking scanner`() {
            val scanner = controls.scanner
            for (arguments in listOf(mapOf("value" to 1))) {
                val reply = mock(MethodChannel.Result::class.java)
                executeControl(MethodCall("toggleFlash", arguments), reply)
                verifyError(reply, PluginError.InvalidArguments)
            }
            verifyNoInteractions(scanner)
        }

        @Test
        fun `UpdateCameraSettings applies all supplied settings with one acknowledgment`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("updateCameraSettings", mapOf(
                "fps" to 24, "zoomRatio" to 2.5, "torchEnabled" to true, "cropRect" to (cropArguments + ("scaleWidth" to 0.5)),
            )), reply)
            val order = inOrder(scanner, reply)
            order.verify(scanner).setFrameRate(24)
            order.verify(scanner).setCropArea(fullCrop.copy(scaleWidth = 0.5))
            order.verify(scanner).setZoomRatio(2.5F)
            order.verify(scanner).setTorch(true)
            order.verify(reply).success(true)
            verifyNoMoreInteractions(scanner, reply)
        }

        @Test
        fun `UpdateCameraSettings combines the nearest rate and two control rejections in one reply`() = runBlocking<Unit> {
            val scanner = controls.scanner
            doReturn(SettingRejection("fps", 24)).`when`(scanner).setFrameRate(25)
            doReturn(SettingRejection("zoomRatio", 1.5F, PluginError.DeviceHasNotZoom)).`when`(scanner).setZoomRatio(2F)
            doReturn(SettingRejection("torchEnabled", false, PluginError.DeviceHasNotFlash)).`when`(scanner).setTorch(true)
            val reply = mock(MethodChannel.Result::class.java)

            executeControl(MethodCall("updateCameraSettings", mapOf("fps" to 25, "zoomRatio" to 2.0, "torchEnabled" to true)), reply)

            verify(reply).success(mapOf(
                "fps" to 24,
                "zoomRatio" to 1.5, "zoomRatioMessage" to PluginError.DeviceHasNotZoom.channelMessage,
                "torchEnabled" to false, "torchEnabledMessage" to PluginError.DeviceHasNotFlash.channelMessage,
                "flashUnsupported" to true,
            ))
            verifyNoMoreInteractions(reply)
        }

        @Test
        fun `UpdateCameraSettings omitted fields are untouched and false torch is applied`() = runBlocking<Unit> {
            val scanner = controls.scanner
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("updateCameraSettings", mapOf("torchEnabled" to false)), reply)
            verify(scanner).setTorch(false)
            verifyNoMoreInteractions(scanner)
            verify(reply).success(true)
        }

        @Test
        fun `UpdateCameraSettings malformed batch is rejected before any control runs`() {
            val scanner = controls.scanner
            val invalid = listOf(
                null,
                mapOf("zoomRatio" to 2.0, "torchEnabled" to 1),
                mapOf("zoomRatio" to 2.0, "cropRect" to "bad"),
                mapOf("zoomRatio" to 2.0, "fps" to 0),
                mapOf("fps" to -1),
                mapOf("fps" to 1.5),
                mapOf("zoomRatio" to "2.0"),
                mapOf("zoomRatio" to Double.NaN),
                mapOf("zoomRatio" to Double.MAX_VALUE),
                mapOf("zoomRatio" to true),
                mapOf("torchEnabled" to null),
                mapOf("cropRect" to null),
            )
            for (arguments in invalid) {
                val reply = mock(MethodChannel.Result::class.java)
                executeControl(MethodCall("updateCameraSettings", arguments), reply)
                verifyError(reply, PluginError.InvalidArguments)
                verifyNoMoreInteractions(reply)
            }
            verifyNoInteractions(scanner)
        }

        @Test
        fun `UpdateCameraSettings reply waits for the last asynchronous control`() = runBlocking<Unit> {
            val scanner = controls.scanner
            lateinit var torch: Continuation<SettingRejection<Boolean>?>
            doAnswer {
                @Suppress("UNCHECKED_CAST")
                torch = it.rawArguments.last() as Continuation<SettingRejection<Boolean>?>
                COROUTINE_SUSPENDED
            }.`when`(scanner).setTorch(true)
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("updateCameraSettings", mapOf("zoomRatio" to 2.0, "torchEnabled" to true)), reply)
            verify(scanner).setZoomRatio(2.0F)
            verify(scanner).setTorch(true)
            verifyNoInteractions(reply)
            torch.resume(null)
            verify(reply).success(true)
            verifyNoMoreInteractions(reply)
        }

        @Test
        fun `UpdateCameraSettings lease revoked during zoom prevents torch from reaching a replacement owner`() = runBlocking<Unit> {
            val scanner = controls.scanner
            lateinit var zoom: Continuation<SettingRejection<Float>?>
            doAnswer {
                @Suppress("UNCHECKED_CAST")
                zoom = it.rawArguments.last() as Continuation<SettingRejection<Float>?>
                COROUTINE_SUSPENDED
            }.`when`(scanner).setZoomRatio(2.0F)
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("updateCameraSettings", mapOf("zoomRatio" to 2.0, "torchEnabled" to true)), reply)
            verifyNoInteractions(reply)
            controls.open(2)
            zoom.resume(null)
            verify(scanner, never()).setTorch(true)
            verifyError(reply, PluginError.CameraSessionDisposed)
            verifyNoMoreInteractions(reply)
        }

        @Test
        fun `UpdateCameraSettings failure after crop stops remaining controls and reports once`() = runBlocking<Unit> {
            val scanner = controls.scanner
            doAnswer { throw PluginError.CameraIsNotInitialized }.`when`(scanner).setZoomRatio(2.0F)
            val reply = mock(MethodChannel.Result::class.java)
            executeControl(MethodCall("updateCameraSettings", mapOf(
                "cropRect" to (cropArguments + ("scaleWidth" to 0.5)), "zoomRatio" to 2.0, "torchEnabled" to true,
            )), reply)
            verify(scanner).setCropArea(fullCrop.copy(scaleWidth = 0.5))
            verify(scanner, never()).setTorch(true)
            verifyError(reply, PluginError.CameraIsNotInitialized)
            verifyNoMoreInteractions(reply)
        }

        @Test fun `a completed batch reports success only once after capture release`() {
            val result = controls.call("updateCameraSettings", mapOf("captureId" to "active", "zoomRatio" to 2.0))

            controls.call("release", mapOf("captureId" to "active"))

            assertEquals(true, result.value)
            assertEquals(1, result.replies)
        }

        @Test fun `a synchronous control acknowledges the active capture once`() {
            val reply = controls.call("setScanDelay", mapOf("captureId" to "active", "delay" to 10))

            assertEquals(true, reply.value)
            assertEquals(1, reply.replies)
        }

        @Test fun `a synchronous scanner failure returns one typed error`() {
            val scanner = controls.scanner
            doAnswer { throw PluginError.InvalidArguments }.`when`(scanner).setScanPeriod(10)

            val reply = controls.call("setScanDelay", mapOf("captureId" to "active", "delay" to 10))

            assertEquals(PluginError.InvalidArguments.errorCode, reply.error)
            assertEquals(1, reply.replies)
        }
        // endregion
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class ActivityLifecycle {
        @Test fun `final Activity detach releases listeners and hardware when camera unbind fails`() = kotlinx.coroutines.runBlocking<Unit> {
            val f = TexturePluginFixture()
            f.open(1)
            val failure = IllegalStateException("Camera unbind failed")
            doThrow(failure).`when`(f.scanner).detachActivity()

            val error = runCatching { f.plugin.onDetachedFromActivity() }.exceptionOrNull()

            assertSame(failure, error)
            verify(f.activityBinding).removeRequestPermissionsResultListener(any())
            verify(f.scanner).dispose()
            assertFalse(f.permissions.requestCameraPermission())
        }
        @Test fun `engine detach releases Activity and permissions even when scanner cleanup fails`() = kotlinx.coroutines.runBlocking<Unit> {
            val f = TexturePluginFixture()
            f.open(1)
            val failure = IllegalStateException("Analyzer cleanup failed")
            doThrow(failure).`when`(f.scanner).dispose()

            val error = runCatching {
                f.plugin.onDetachedFromEngine(mock(FlutterPlugin.FlutterPluginBinding::class.java))
            }.exceptionOrNull()

            assertSame(failure, error)
            verify(f.activityBinding).removeRequestPermissionsResultListener(any())
            assertFalse(f.permissions.requestCameraPermission())
            assertEquals(PluginError.CameraSessionDisposed.errorCode, f.call("capture", f.arguments(2)).error)
        }
        @Test fun `cleanup failure still waits for actual surface disposal before replying`() {
            val f = TexturePluginFixture()
            val disposal = kotlinx.coroutines.CompletableDeferred<Unit>()
            doReturn(disposal).`when`(f.scanner).disposal
            doThrow(IllegalStateException("analyzer cleanup failed")).`when`(f.scanner).dispose()
            val reply = f.call("disposeScanner")
            assertEquals(0, reply.replies)
            disposal.complete(Unit)
            assertEquals(1, reply.replies)
            assertNotNull(reply.error)
        }
        @Test fun `repeated disposal waits for the same scanner resource completion`() {
            val f = TexturePluginFixture()
            val disposal = kotlinx.coroutines.CompletableDeferred<Unit>()
            doReturn(disposal).`when`(f.scanner).disposal
            val first = f.call("disposeScanner")
            val second = f.call("disposeScanner")
            assertEquals(0, first.replies); assertEquals(0, second.replies)
            verify(f.scanner, times(1)).dispose()
            disposal.complete(Unit)
            assertEquals(1, first.replies); assertEquals(1, second.replies)
        }
        @Test fun `dispose allows a fresh capture without retaining registrations`() {
            val f = TexturePluginFixture(); f.open(1)
            assertNull(f.call("disposeScanner").error); verify(f.scanner).dispose()
            f.set("scanner", f.scanner)
            assertNotNull(f.open(1))
        }
        @Test fun `capture waits for previous hardware disposal before selecting the next owner`() = kotlinx.coroutines.runBlocking<Unit> {
            val f = TexturePluginFixture()
            f.open(1)
            val disposal = kotlinx.coroutines.CompletableDeferred<Unit>()
            doReturn(disposal).`when`(f.scanner).disposal
            val disposing = f.call("disposeScanner")
            f.set("scanner", f.scanner)
            clearInvocations(f.scanner)

            val capture = f.call("capture", f.arguments(2))
            val lease = f.plugin.javaClass.getDeclaredField("selected").apply { isAccessible = true }
                .get(f.plugin) as CaptureLease

            assertEquals(0, capture.replies)
            verify(f.scanner, never()).select(lease.consumer)
            verify(f.scanner, never()).capture(testConfiguration)
            disposal.complete(Unit)

            assertEquals(1, disposing.replies)
            assertNull(disposing.error)
            assertEquals(1, capture.replies)
            assertNull(capture.error)
            assertEquals(2, lease.consumer.viewId)
            verify(f.scanner).select(lease.consumer)
            verify(f.scanner).capture(testConfiguration)
        }

        @Test fun `pause succeeds before hardware allocation`() {
            val f = TexturePluginFixture(); f.set("scanner", null)
            val lease = f.open(1)
            val reply = f.call("pauseCameraMethod", mapOf("captureId" to lease, "retainPreview" to true))
            assertNull(reply.error); assertEquals(1, reply.replies)
        }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class ChannelEvents {
        @Test fun `geometry conversion preserves rounded dimensions and tiny positive viewports`() {
            val f = TexturePluginFixture()
            val captureId = f.open(1)
            val lease = f.plugin.javaClass.getDeclaredField("selected").apply { isAccessible = true }
                .get(f.plugin) as CaptureLease

            val reply = f.call("updatePreviewGeometry", mapOf(
                "captureId" to captureId, "width" to 100.5, "height" to 0.01,
            ))

            assertNull(reply.error)
            assertEquals(Size(101, 1), lease.consumer.size)
            verify(f.scanner).updateGeometry()
        }

        @Test fun `invalid geometry leaves the viewport and scanner untouched`() {
            val f = TexturePluginFixture()
            val captureId = f.open(1)
            val lease = f.plugin.javaClass.getDeclaredField("selected").apply { isAccessible = true }
                .get(f.plugin) as CaptureLease
            clearInvocations(f.scanner)

            for (width in listOf(null, true, "100", 0, -1, Double.NaN, Double.POSITIVE_INFINITY,
                Int.MAX_VALUE.toDouble() + 1)) {
                val reply = f.call("updatePreviewGeometry", mapOf(
                    "captureId" to captureId, "width" to width, "height" to 100,
                ))
                assertEquals("Invalid width: $width", PluginError.InvalidArguments.errorCode, reply.error)
                assertEquals(1, reply.replies)
            }

            assertEquals(Size(1, 1), lease.consumer.size)
            verifyNoInteractions(f.scanner)
        }

        @Test fun `terminal failure after startup is reported once to the configured owner`() {
            val f = TexturePluginFixture()
            val channel = mock(MethodChannel::class.java)
            f.set("channel", channel)
            val id = f.open(42)
            val failure = PluginError.CameraError("restore failed")
            val release = f.plugin.javaClass.getDeclaredMethod("onScannerReleased", Scanner::class.java, Throwable::class.java)
                .apply { isAccessible = true }

            release.invoke(f.plugin, f.scanner, failure)
            release.invoke(f.plugin, f.scanner, failure)

            verify(channel).invokeMethod("onCaptureError", mapOf(
                "viewId" to 42, "captureId" to id,
                "error" to mapOf("code" to "9", "message" to "restore failed", "stacktrace" to failure.stackTraceToString()),
            ))
            verifyNoMoreInteractions(channel)
        }

        @Test fun `preview registration and subscriptions preserve the complete channel snapshot`() {
            val f = TexturePluginFixture()
            val description = mapOf<String, Any>(
                "textureId" to 7L, "width" to 1280, "height" to 720,
                "rotationDegrees" to 90, "mirrored" to false, "state" to "streaming",
                "cropLeft" to 160, "cropTop" to 0, "cropWidth" to 960, "cropHeight" to 720,
            )
            val preview = CameraPreviewDescription(
                textureId = 7, width = 1280, height = 720, rotationDegrees = 90,
                mirrored = false, state = CameraPreviewState.Streaming,
                cropRect = Rect(160, 0, 1120, 720),
            )
            f.plugin.javaClass.getDeclaredMethod("publishPreview", CameraPreviewDescription::class.java)
                .apply { isAccessible = true }.invoke(f.plugin, preview)

            val subscription = f.call("subscribePreview", mapOf("subscriptionId" to "stream")).value as Map<*, *>

            assertEquals(description, subscription["description"])
        }

        @Test fun `preview events preserve state names and explicit output withdrawal`() {
            val f = TexturePluginFixture()
            val channel = mock(MethodChannel::class.java)
            f.set("channel", channel)
            f.call("subscribePreview", mapOf("subscriptionId" to "stream"))
            val publish = f.plugin.javaClass
                .getDeclaredMethod("publishPreview", CameraPreviewDescription::class.java)
                .apply { isAccessible = true }
            val preview = CameraPreviewDescription(
                textureId = 7, width = 720, height = 1280, rotationDegrees = 0,
                mirrored = true, state = CameraPreviewState.Starting,
                cropRect = Rect(0, 0, 720, 1280),
            )

            for ((state, name) in listOf(
                CameraPreviewState.Starting to "starting",
                CameraPreviewState.Streaming to "streaming",
                CameraPreviewState.Paused to "paused",
            )) {
                publish.invoke(f.plugin, preview.copy(state = state))

                verify(channel).invokeMethod("onPreviewState", mapOf(
                    "subscriptionId" to "stream",
                    "description" to mapOf(
                        "textureId" to 7L, "width" to 720, "height" to 1280,
                        "rotationDegrees" to 0, "mirrored" to true, "state" to name,
                        "cropLeft" to 0, "cropTop" to 0, "cropWidth" to 720, "cropHeight" to 1280,
                    ),
                ))
            }
            publish.invoke(f.plugin, null)

            verify(channel).invokeMethod("onPreviewState", mapOf(
                "subscriptionId" to "stream", "description" to null,
            ))
            assertNull((f.call("subscribePreview", mapOf("subscriptionId" to "stream")).value as Map<*, *>)["description"])
        }

        @Test fun `batched settings reject an obsolete lease before validating the settings`() = kotlinx.coroutines.runBlocking<Unit> {
            val f = TexturePluginFixture()
            val old = f.open(1)
            val current = f.open(2)
            clearInvocations(f.scanner)
            val stale = f.call("updateCameraSettings", mapOf("captureId" to old, "torchEnabled" to 1))
            assertEquals(PluginError.CameraSessionDisposed.errorCode, stale.error)
            assertEquals(1, stale.replies)
            val malformed = f.call("updateCameraSettings", mapOf("captureId" to current, "torchEnabled" to 1))
            assertEquals(PluginError.InvalidArguments.errorCode, malformed.error)
            assertEquals(1, malformed.replies)
            verifyNoInteractions(f.scanner)

            val reply = f.call("updateCameraSettings", mapOf("captureId" to current, "zoomRatio" to 2.0, "torchEnabled" to false))
            verify(f.scanner).setZoomRatio(2.0F)
            verify(f.scanner).setTorch(false)
            assertNull(reply.error)
            assertEquals(1, reply.replies)
        }

        @Test fun `stale lease cannot change or pause current scanner`() {
            val f = TexturePluginFixture()
            val old = f.open(1); val current = f.open(2)
            clearInvocations(f.scanner)
            val reply = f.call("pauseCameraMethod", mapOf("captureId" to old, "retainPreview" to true))
            assertEquals(PluginError.CameraSessionDisposed.errorCode, reply.error)
            verifyNoInteractions(f.scanner)
            assertNull(f.call("pauseCameraMethod", mapOf("captureId" to current, "retainPreview" to true)).error)
            verify(f.scanner).pauseCamera(true)
        }
        @Test fun `late close of an old lease leaves current lease valid`() {
            val f = TexturePluginFixture(); val a = f.open(1); val b = f.open(2)
            f.call("release", mapOf("captureId" to a))
            assertNull(f.call("setScanDelay", mapOf("captureId" to b, "delay" to 100)).error)
            verify(f.scanner).setScanPeriod(100)
        }
        @Test fun `a stale preview unsubscribe cannot withdraw the current stream`() {
            val f = TexturePluginFixture()
            val channel = mock(MethodChannel::class.java)
            f.set("channel", channel)
            f.call("subscribePreview", mapOf("subscriptionId" to "old"))
            f.call("subscribePreview", mapOf("subscriptionId" to "active"))
            f.call("unsubscribePreview", mapOf("subscriptionId" to "old"))
            f.call("disposeScanner")

            verify(channel).invokeMethod("onPreviewState", mapOf("subscriptionId" to "active", "description" to null))
            f.call("unsubscribePreview", mapOf("subscriptionId" to "active"))
            f.call("disposeScanner")
            verifyNoMoreInteractions(channel)
        }

        @Test fun `canceling a scan stops result delivery and preserves capture`() {
            val f = TexturePluginFixture()
            val capture = f.open(1)
            f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "first", "delay" to 0))
            val lease = f.plugin.javaClass.getDeclaredField("selected").apply { isAccessible = true }.get(f.plugin) as CaptureLease
            assertEquals("first", lease.activeSubscriptionId)

            assertNull(f.call("cancelScan", mapOf("captureId" to capture)).error)
            assertNull(lease.activeSubscriptionId)

            assertNull(f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "second", "delay" to 0)).error)
            assertEquals("second", lease.activeSubscriptionId)
        }

        @Test fun `an invalid delay leaves the active scan unchanged`() {
            val f = TexturePluginFixture()
            val capture = f.open(1)
            clearInvocations(f.scanner)

            for (delay in listOf(-1, 0.5, true, "1")) {
                val reply = f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "scan", "delay" to delay))
                assertEquals(PluginError.InvalidArguments.errorCode, reply.error)
            }

            verifyNoInteractions(f.scanner)
            assertNull(f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "scan", "delay" to 250)).error)
            verify(f.scanner).startScan(250)
        }

        @Test fun `missing or empty scan endpoint leaves the current recognition subscription active`() {
            val f = TexturePluginFixture()
            val capture = f.open(1)
            f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "active", "delay" to 0))
            val lease = f.plugin.javaClass.getDeclaredField("selected").apply { isAccessible = true }
                .get(f.plugin) as CaptureLease
            clearInvocations(f.scanner)

            for (endpoint in listOf(null, "", 1)) {
                val reply = f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to endpoint, "delay" to 0))

                assertEquals(PluginError.InvalidArguments.errorCode, reply.error)
                assertEquals(1, reply.replies)
                assertEquals("active", lease.activeSubscriptionId)
            }

            verifyNoInteractions(f.scanner)
        }

        @Test fun `a new scan closes the previous lease without stopping the camera`() {
            val f = TexturePluginFixture()
            val capture = f.open(1)
            f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "first", "delay" to 0))
            val lease = f.plugin.javaClass.getDeclaredField("selected").apply { isAccessible = true }.get(f.plugin) as CaptureLease
            assertEquals("first", lease.activeSubscriptionId)
            clearInvocations(f.scanner)

            val result = f.call("startScan", mapOf("captureId" to capture, "subscriptionId" to "second", "delay" to 0))

            assertNull(result.error)
            assertEquals("second", lease.activeSubscriptionId)
            verify(f.scanner).pauseScan()
            verify(f.scanner).startScan(0)
            verify(f.scanner, never()).pauseCamera(true)
        }

    }
}
