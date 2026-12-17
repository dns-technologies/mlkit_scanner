package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.TexturePluginFixture
import android.os.Looper
import android.util.Size
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
internal class CaptureLeaseTest {
    private val viewport = Size(320, 480)

    @Test fun `capture replies with the adjusted resolution and the retained rate after a rejection`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val reply = TexturePluginFixture.Reply()
        val failure = PluginError.CameraError("Frame rate rejected")

        lease.launchCapture(reply) { rejections ->
            rejections.add(SettingRejection("resolution", Size(640, 480)))
            rejections.add(SettingRejection("fps", 24, failure))
        }
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(mapOf(
            "resolution" to mapOf("width" to 640, "height" to 480),
            "fps" to 24,
            "fpsMessage" to failure.channelMessage,
        ), reply.value)
        assertEquals(1, reply.replies)
        lease.close()
    }

    @Test fun `closing capture cancels pending operation and completes reply exactly once`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val result = TexturePluginFixture.Reply()
        val cancelled = CompletableDeferred<Unit>()
        lease.launchCapture(result) {
            try {
                awaitCancellation()
            } finally {
                cancelled.complete(Unit)
            }
        }
        shadowOf(Looper.getMainLooper()).idle()
        lease.close()
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(cancelled.isCompleted)
        assertEquals(1, result.replies)
        assertNotNull(result.error)
        lease.close()
        assertEquals(1, result.replies)
    }
    @Test fun `closing capture revokes its scan subscription`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        lease.startScan("1", 0)
        lease.activateScan {}
        assertEquals("1", lease.activeSubscriptionId)

        lease.close()
        lease.close()

        assertNull(lease.activeSubscriptionId)
        lease.activateScan { fail("Unexpected restart") }
    }

    @Test fun `a scan replaced during activation cannot be revived by the old start`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        lease.startScan("first", 10)
        lease.activateScan { lease.startScan("second", 20) }

        assertNull(lease.activeSubscriptionId)
        lease.updatePendingPeriod(30)
        lease.activateScan { assertEquals(30, it) }
        assertEquals("second", lease.activeSubscriptionId)
        lease.close()
    }

    @Test fun `a failed start permanently closes its endpoint`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        lease.startScan("first", 10)
        val failure = IllegalStateException("activation")
        assertSame(failure, runCatching { lease.activateScan { throw failure } }.exceptionOrNull())
        lease.activateScan { fail("Unexpected retry") }
        assertNull(lease.activeSubscriptionId)
        lease.close()
    }

    @Test fun `reentrant capture cancellation replies even if the superseded work has not started`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val thirdResult = TexturePluginFixture.Reply()
        val first = object : MethodChannel.Result {
            override fun success(result: Any?) = error("unexpected success")
            override fun notImplemented() = error("unexpected notImplemented")

            override fun error(code: String, message: String?, details: Any?) {
                lease.launchCapture(thirdResult) {}
            }
        }
        lease.launchCapture(first) { awaitCancellation() }
        shadowOf(Looper.getMainLooper()).idle()
        val secondResult = TexturePluginFixture.Reply()

        lease.launchCapture(secondResult) {}
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals(1, secondResult.replies)
        assertNotNull(secondResult.error)
        assertEquals(1, thirdResult.replies)
        assertNull(thirdResult.error)
        lease.close()
    }

    @Test fun `same consumer receives distinct ownership leases`() {
        val consumer = ScannerConsumer(1, viewport)
        val a = CaptureLease(consumer, "a"); val b = CaptureLease(consumer, "b")
        assertNotEquals(a.id, b.id)
        a.close()
        b.startScan("scan", 0)
        b.activateScan {}
        assertEquals("scan", b.activeSubscriptionId)
        b.close()
    }

    @Test fun `control acknowledges true only once after the device finishes`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val reply = TexturePluginFixture.Reply()
        val completion = CompletableDeferred<Unit>()
        lease.launchControl(reply) { completion.await() }
        assertEquals(0, reply.replies)

        completion.complete(Unit)
        shadowOf(Looper.getMainLooper()).idle()
        lease.close()

        assertEquals(1, reply.replies)
        assertEquals(true, reply.value)
    }

    @Test fun `a failed control preserves its typed error`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val reply = TexturePluginFixture.Reply()
        lease.launchControl(reply) { throw PluginError.DeviceHasNotZoom }
        lease.close()

        assertEquals(1, reply.replies)
        assertEquals(PluginError.DeviceHasNotZoom.errorCode, reply.error)
    }

    @Test fun `closed capture rejects an immediate control without running its body`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val reply = TexturePluginFixture.Reply()
        lease.close()
        lease.launchControl(reply) { fail("Unexpected control") }

        assertEquals(1, reply.replies)
        assertEquals(PluginError.CameraSessionDisposed.errorCode, reply.error)
    }

    @Test fun `a control that finishes after cancellation cannot report success`() {
        val lease = CaptureLease(ScannerConsumer(1, viewport), "capture")
        val reply = TexturePluginFixture.Reply()
        lease.launchControl(reply) { lease.close() }

        assertEquals(1, reply.replies)
        assertEquals(PluginError.CameraSessionDisposed.errorCode, reply.error)
    }
}
