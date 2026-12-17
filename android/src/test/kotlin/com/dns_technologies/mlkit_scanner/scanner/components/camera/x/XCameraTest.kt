package com.dns_technologies.mlkit_scanner.scanner.components.camera.x

import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testConfiguration
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testCamera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.x.XCameraFixture.Companion.withCameraFixture
import android.graphics.Rect as AndroidRect
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.TotalCaptureResult
import android.os.Looper
import android.util.Rational
import android.util.Range
import android.util.Size
import android.view.Surface
import androidx.camera.camera2.impl.Camera2ImplConfig
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.core.CameraControl
import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraState
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.FocusMeteringResult
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageInfo
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.UseCase
import androidx.camera.core.ZoomState
import androidx.camera.core.impl.CameraInfoInternal
import androidx.camera.core.impl.CameraInternal
import androidx.camera.core.impl.StreamSpec
import androidx.camera.core.internal.ViewPorts
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraAvailability
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewState
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraStreamOptions
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.scannerForTest
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.view.TextureRegistry
import java.util.concurrent.CancellationException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.experimental.runners.Enclosed
import org.junit.runner.RunWith
import org.junit.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyFloat
import org.mockito.Mockito.*
import org.mockito.Mockito.doAnswer
import org.mockito.Mockito.doReturn
import org.mockito.Mockito.doThrow
import org.mockito.Mockito.mock
import org.mockito.Mockito.never
import org.mockito.Mockito.verify
import org.mockito.Mockito.verifyNoInteractions
import org.robolectric.annotation.Config
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowLooper

@RunWith(Enclosed::class)
internal class XCameraTest {
    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class StreamSettings {
        @Test fun `closest range prefers a stable rate and tolerates missing capabilities`() {
            val ranges = listOf(Range(15, 30), Range(15, 15), Range(30, 30))
            assertEquals(Range(30, 30), XCamera.closestFrameRate(28, ranges))
            assertEquals(Range(15, 15), XCamera.closestFrameRate(10, ranges))
            assertNull(XCamera.closestFrameRate(30, emptyList()))
        }

        @Test fun `stopping an analysis-only stream detaches the analyzer and permits reuse`() = withCameraFixture { f ->
            val stream = testConfiguration.stream.copy(previewEnabled = false)
            f.start(stream = stream)
            val analysis = f.groups.single().useCases.single() as ImageAnalysis
            assertNotNull(f.analyzerOrNull())
            f.camera.unbind()
            verify(f.provider).unbind(analysis)
            verify(f.producer, never()).release()
            assertNull(f.analyzerOrNull())
            f.start(stream = stream)
            assertTrue(f.camera.isReady)
            assertNotNull(f.analyzerOrNull())
        }

        @Test fun `live FPS changes only the repeating request and waits for Camera2 acknowledgment`() = withCameraFixture { f ->
            f.targets[0] = CameraTarget(testCamera, CameraSelector.DEFAULT_BACK_CAMERA,
                frameRates = listOf(Range(15, 15), Range(15, 30), Range(30, 30)))
            f.start()
            val analyzer = f.analyzer()
            val preview = f.groups.single().useCases.filterIsInstance<Preview>().single()
            val control = mock(Camera2CameraControl::class.java)
            val ack = CameraTestFuture<Void?>()
            val rates = mutableListOf<Range<Int>?>()
            doAnswer {
                val options = it.getArgument<CaptureRequestOptions>(0)
                rates += options.getCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE)
                ack
            }.`when`(control).addCaptureRequestOptions(XCameraFixture.anyValue())
            mockStatic(Camera2CameraControl::class.java).use { interop ->
                interop.`when`<Camera2CameraControl> { Camera2CameraControl.from(f.control) }.thenReturn(control)
                val result = f.camera.setFrameRate(14)
                assertFalse(result.isCompleted)
                assertEquals(listOf(Range(15, 15)), rates)
                ack.complete(null)
                ShadowLooper.idleMainLooper()
                assertTrue(result.isCompleted && !result.isCancelled)
                assertEquals(15, f.camera.targetFps)
                f.start(stream = testConfiguration.stream.copy(fps = 14))
                assertEquals(1, f.groups.size)
                assertSame(analyzer, f.analyzer())
                assertNotNull(preview.surfaceProvider)
                assertTrue(f.camera.setFrameRate(15).isCompleted)
                assertEquals(1, rates.size)
                f.start(stream = testConfiguration.stream.copy(fps = 30))
                assertEquals(1, f.groups.size)
                assertEquals(Range(30, 30), rates.last())
                f.camera.unbind()
                verify(control).clearCaptureRequestOptions()
            }
        }

        @Test fun `resolution change retires the previous texture only after CameraX returns the old surface`() = withCameraFixture { f ->
            f.start()
            val preview = f.groups.single().useCases.filterIsInstance<Preview>().single()
            val first = PreviewSurfaceRequest()
            preview.surfaceProvider!!.onSurfaceRequested(first.request)
            f.nextProducer = mock(TextureRegistry.SurfaceProducer::class.java)
            f.start(stream = testConfiguration.stream.copy(width = 640, height = 480))
            verify(f.producer, never()).release()
            assertNull(f.previews.last())
            verify(f.nextProducer).setCallback(any())
            first.finish()
            verify(f.producer).release()
            verify(f.nextProducer, never()).release()
        }

        @Test fun `resume reuses the configured outputs after closing the device`() = withCameraFixture { f ->
            f.start()
            val group = f.groups.single()
            val preview = group.useCases.filterIsInstance<Preview>().single()
            val analysis = group.useCases.filterIsInstance<ImageAnalysis>().single()
            val previous = f.analyzer()
            f.camera.unbind()
            verify(f.provider).unbind(preview, analysis)
            assertNull(f.analyzerOrNull())
            assertFalse(f.camera.isBound())

            f.start()
            assertSame(group, f.groups.last())
            assertTrue(previous !== f.analyzer())
            verify(f.producer, never()).release()
            assertTrue(f.camera.isReady)

            f.camera.unbind()
            f.start(stream = testConfiguration.stream.copy(fps = 15))
            assertTrue(group !== f.groups.last())
        }

        @Test fun `disabling preview while idle replaces the texture but reuses the use cases`() = withCameraFixture { f ->
            f.start()
            val group = f.groups.single()
            f.camera.unbind()
            f.camera.discardPreview()
            verify(f.producer).release()
            f.nextProducer = mock(TextureRegistry.SurfaceProducer::class.java)
            f.start()
            assertSame(group, f.groups.last())
            verify(f.nextProducer).setCallback(any())
        }

        @Test fun `toggling preview keeps the camera and analysis bound and replaces only the texture`() = withCameraFixture { f ->
            f.start()
            val preview = f.groups.single().useCases.filterIsInstance<Preview>().single()
            val analysis = f.analyzer()
            val first = PreviewSurfaceRequest()
            preview.surfaceProvider!!.onSurfaceRequested(first.request)
            f.start(stream = testConfiguration.stream.copy(previewEnabled = false))
            assertNull(preview.surfaceProvider)
            assertSame(analysis, f.analyzer())
            assertNull(f.previews.last())
            verify(first.request, never()).invalidate()

            f.nextProducer = mock(TextureRegistry.SurfaceProducer::class.java)
            f.start()
            assertNotNull(preview.surfaceProvider)
            assertSame(analysis, f.analyzer())
            assertEquals(1, f.groups.size)
            assertTrue(f.camera.isReady)
            first.finish()
            verify(f.producer).release()
        }

        @Test fun `analysis stays active when preview is removed and preview can be restored`() = withCameraFixture { f ->
            f.targets[0] = CameraTarget(testCamera, CameraSelector.DEFAULT_BACK_CAMERA,
                frameRates = listOf(Range(15, 15), Range(30, 30)))
            f.start()
            val stream = CameraStreamOptions(960, 540, 17, previewEnabled = false)
            f.start(stream = stream)
            val analysis = f.groups.last().useCases.single() as ImageAnalysis
            val filter = requireNotNull(analysis.resolutionSelector?.resolutionFilter)
            val sizes = listOf(Size(1920, 1080), Size(640, 480), Size(1280, 720), Size(960, 540))
            assertEquals(Size(960, 540), filter.filter(sizes, 90).first())
            assertEquals(Size(640, 480), filter.filter(sizes.dropLast(1), 0).first())
            assertEquals(Range(15, 15), Camera2ImplConfig(analysis.currentConfig)
                .getCaptureRequestOption(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, null))
            val image = mock(ImageProxy::class.java)
            f.analyzer().analyze(image)
            ShadowLooper.idleMainLooper()
            verify(image).close()
            assertTrue(f.camera.isReady)
            verify(f.producer).release()
            f.nextProducer = mock(TextureRegistry.SurfaceProducer::class.java)
            f.start(stream = stream.copy(previewEnabled = true))
            verify(f.nextProducer).setCallback(any())
            assertEquals(1, f.groups.last().useCases.filterIsInstance<Preview>().size)
        }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class LensSelection {
        @Test fun `switching lenses ignores the previous open state until the device reopens`() = withCameraFixture { f ->
            val lens = CameraSelection(CameraSelection.BACK, "5", isLogical = false)
            f.targets += CameraTarget(lens, CameraSelector.DEFAULT_BACK_CAMERA, physical = true)
            f.start()
            f.start(selection = lens)
            val ready = f.readiness
            assertFalse(ready.isCompleted)
            assertFalse(f.camera.isReady)
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSING)
            f.deviceState.value = CameraState.create(CameraState.Type.OPENING)
            assertFalse(ready.isCompleted)
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
            assertTrue(ready.isCompleted && !ready.isCancelled)
            assertTrue(f.camera.isReady)
        }

        @Test fun `a lens switch without a device restart is ready on its first frame`() = withCameraFixture { f ->
            val lens = CameraSelection(CameraSelection.BACK, "5", isLogical = false)
            f.targets += CameraTarget(lens, CameraSelector.DEFAULT_BACK_CAMERA, physical = true)
            f.start()
            f.start(selection = lens)
            val preview = f.groups.last().useCases.filterIsInstance<Preview>().single()
            val surface = PreviewSurfaceRequest()
            val callback = requireNotNull(Camera2ImplConfig(preview.currentConfig).getSessionCaptureCallback(null))
            val session = mock(CameraCaptureSession::class.java)
            val request = mock(CaptureRequest::class.java)
            val result = mock(TotalCaptureResult::class.java)
            doReturn(1L).`when`(result).frameNumber
            preview.surfaceProvider!!.onSurfaceRequested(surface.request)
            assertFalse(f.readiness.isCompleted)
            callback.onCaptureStarted(session, request, 0, 1)
            callback.onCaptureCompleted(session, request, result)
            ShadowLooper.idleMainLooper()
            assertTrue(f.readiness.isCompleted && !f.readiness.isCancelled)
            assertTrue(f.camera.isReady)
            surface.finish()
        }

        @Test fun fixedFocusLensSkipsMeteringAndReset() = withCameraFixture { f ->
            val front = CameraSelection(CameraSelection.FRONT, "1", isLogical = false)
            f.targets += CameraTarget(front, CameraSelector.DEFAULT_FRONT_CAMERA, supportsPointFocus = false)
            f.start(selection = front)
            assertTrue(f.camera.resetFocus().isCompleted)
            assertTrue(f.camera.focus(0, 0F, 0F).isCompleted)
            verify(f.control, never()).cancelFocusAndMetering()
            verify(f.control, never()).startFocusAndMetering(any())
        }

        @Test fun explicitLensPinsBothStreamsAndSwitchingCamerasClearsThePin() = withCameraFixture { f ->
            val rear = CameraSelection(1, "3", isLogical = false)
            val front = CameraSelection(2, "1", isLogical = false)
            val selector = CameraSelector.Builder().requireLensFacing(CameraSelector.LENS_FACING_BACK).build()
            f.targets += CameraTarget(rear, selector, physical = true)
            f.targets += CameraTarget(front, CameraSelector.DEFAULT_FRONT_CAMERA)
            f.start(selection = rear)
            f.start(selection = rear.copy())
            assertSame(selector, f.selectors.single())
            assertEquals(2, f.groups.single().useCases.size)
            f.groups.single().useCases.forEach {
                assertEquals("3", Camera2ImplConfig(it.currentConfig).getPhysicalCameraId(null))
            }
            f.start(selection = front)
            assertSame(CameraSelector.DEFAULT_FRONT_CAMERA, f.selectors.last())
            val surface = PreviewSurfaceRequest()
            f.groups.last().useCases.filterIsInstance<Preview>().single().surfaceProvider!!.onSurfaceRequested(surface.request)
            assertEquals(true, f.previews.last()?.mirrored)
            surface.finish()
            f.start(selection = testCamera)
            assertSame(CameraSelector.DEFAULT_BACK_CAMERA, f.selectors.last())
            assertEquals(3, f.groups.size)
            f.groups.last().useCases.forEach { assertNull(Camera2ImplConfig(it.currentConfig).getPhysicalCameraId(null)) }
        }

        @Test fun missingLensCannotFallBackToAutomaticSelection() = withCameraFixture { f ->
            f.start(selection = CameraSelection(1, "missing", isLogical = false))
            assertTrue(f.errors.single() is PluginError.CameraError)
            assertTrue(f.groups.isEmpty())
        }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class PreviewLifecycle {
        @Test fun `streaming preview callbacks do not enqueue main thread work`() = withCameraFixture { f ->
            f.start()
            val preview = f.groups.single().useCases.filterIsInstance<Preview>().single()
            val surface = PreviewSurfaceRequest()
            val callback = requireNotNull(Camera2ImplConfig(preview.currentConfig).getSessionCaptureCallback(null))
            val session = mock(CameraCaptureSession::class.java)
            val request = mock(CaptureRequest::class.java)
            val first = mock(TotalCaptureResult::class.java)
            doReturn(1L).`when`(first).frameNumber
            preview.surfaceProvider!!.onSurfaceRequested(surface.request)
            callback.onCaptureStarted(session, request, 0, 1)
            callback.onCaptureCompleted(session, request, first)
            ShadowLooper.idleMainLooper()
            assertEquals(CameraPreviewState.Streaming, f.previews.last()?.state)
            val next = mock(TotalCaptureResult::class.java)

            callback.onCaptureStarted(session, request, 1, 2)
            callback.onCaptureCompleted(session, request, next)

            assertTrue(shadowOf(Looper.getMainLooper()).isIdle)
            verifyNoInteractions(next)
            surface.finish()
        }

        @Test fun `queued start from an old surface cannot confirm replacement preview`() = withCameraFixture { f ->
            f.start()
            val preview = f.groups.single().useCases.filterIsInstance<Preview>().single()
            val first = PreviewSurfaceRequest()
            val second = PreviewSurfaceRequest()
            val callback = requireNotNull(Camera2ImplConfig(preview.currentConfig).getSessionCaptureCallback(null))
            val session = mock(CameraCaptureSession::class.java)
            val request = mock(CaptureRequest::class.java)
            val stale = mock(TotalCaptureResult::class.java)
            doReturn(1L).`when`(stale).frameNumber
            preview.surfaceProvider!!.onSurfaceRequested(first.request)
            callback.onCaptureStarted(session, request, 0, 1)

            preview.surfaceProvider!!.onSurfaceRequested(second.request)
            callback.onCaptureCompleted(session, request, stale)
            ShadowLooper.idleMainLooper()

            assertEquals(CameraPreviewState.Starting, f.previews.last()?.state)
            val current = mock(TotalCaptureResult::class.java)
            doReturn(2L).`when`(current).frameNumber
            callback.onCaptureStarted(session, request, 1, 2)
            callback.onCaptureCompleted(session, request, current)
            ShadowLooper.idleMainLooper()
            assertEquals(CameraPreviewState.Streaming, f.previews.last()?.state)
            first.finish()
            second.finish()
        }

        @Test fun `preview disposal failure still unregisters display listener`() {
            val displays = mock(android.hardware.display.DisplayManager::class.java)
            val context = object : android.content.ContextWrapper(RuntimeEnvironment.getApplication()) {
                override fun getSystemService(name: String): Any? =
                    if (name == android.content.Context.DISPLAY_SERVICE) displays else super.getSystemService(name)
            }
            val producer = mock(TextureRegistry.SurfaceProducer::class.java)
            val failure = IllegalStateException("Preview callback failed")
            val camera = XCamera(context, { producer }, { throw failure })

            val error = runCatching { camera.dispose() }.exceptionOrNull()

            assertSame(failure, error)
            assertTrue(camera.disposal.isCompleted)
            verify(displays).unregisterDisplayListener(any())
            verify(producer, never()).release()
            camera.dispose()
            verify(displays, times(1)).unregisterDisplayListener(any())
        }
        @Test fun `unbound controls fail and disposed adapter cannot restart`() = withCameraFixture { f ->
            for (action in listOf<() -> Deferred<Unit>>(f.camera::resetFocus, { f.camera.focus(3000, 0F, 0F) },
                { f.camera.setZoomRatio(2F) }, { f.camera.setTorch(true) })) {
                assertSame(PluginError.CameraIsNotInitialized, runCatching(action).exceptionOrNull())
            }
            f.camera.dispose(); f.camera.dispose()
            assertSame(PluginError.CameraSessionDisposed, runCatching { f.start() }.exceptionOrNull())
            verify(f.producer, never()).release()
        }
        @Test fun `device availability is independent from Flutter widget layout`() = withCameraFixture { f ->
            f.start()
            assertTrue(f.camera.isBound()); assertEquals(listOf(CameraAvailability.Open), f.availability)
            for (state in CameraState.Type.entries) {
                f.deviceState.value = CameraState.create(state)
                assertEquals(state == CameraState.Type.OPEN, f.availability.last() == CameraAvailability.Open)
            }
        }
        @Test fun `shared viewport preserves full preview and analysis frames at every rotation`() = withCameraFixture { f ->
            f.start()
            val group = f.groups.single()
            val viewport = requireNotNull(group.viewPort)
            val preview = group.useCases.filterIsInstance<Preview>().single()
            val analysis = group.useCases.filterIsInstance<ImageAnalysis>().single()
            val streams = mapOf(
                preview to StreamSpec.builder(Size(1920, 1080)).build(),
                analysis to StreamSpec.builder(Size(1280, 720)).build(),
            )

            for (rotation in listOf(0, 90, 180, 270)) {
                val crops = ViewPorts.calculateViewPortRects(
                    AndroidRect(0, 0, 4080, 3060), false, viewport.aspectRatio,
                    rotation, viewport.scaleType, viewport.layoutDirection, streams,
                )

                assertEquals("Preview crop at $rotation degrees", AndroidRect(0, 0, 1920, 1080), crops[preview])
                assertEquals("Analysis crop at $rotation degrees", AndroidRect(0, 0, 1280, 720), crops[analysis])
            }
        }
        @Test fun `surface restore after explicit pause cannot resurrect capture`() = withCameraFixture { f ->
            f.start(); f.surfaceCallback.onSurfaceCleanup(); f.camera.unbind()
            f.surfaceCallback.onSurfaceAvailable()
            assertFalse(f.camera.isBound()); assertEquals(1, f.groups.size)
        }
        @Test fun `repeated surface loss preserves the pending start until restoration`() = withCameraFixture { f ->
            f.start(completeProvider = false)
            val waiting = f.readiness

            f.surfaceCallback.onSurfaceCleanup()
            f.surfaceCallback.onSurfaceCleanup()
            f.surfaceCallback.onSurfaceAvailable()
            f.future.complete(f.provider)
            org.robolectric.shadows.ShadowLooper.idleMainLooper()

            assertTrue(f.camera.isReady)
            assertTrue(waiting.isCompleted)
            assertFalse(waiting.isCancelled)
            assertEquals(1, f.groups.size)
        }

        @Test fun `surface restore resumes current binding with the same texture producer`() = withCameraFixture { f ->
            f.start(); f.surfaceCallback.onSurfaceCleanup(); f.surfaceCallback.onSurfaceAvailable()
            org.robolectric.shadows.ShadowLooper.idleMainLooper()
            assertTrue(f.camera.isBound()); assertEquals(2, f.groups.size)
            verify(f.producer, never()).release()
        }
        @Test fun `focus cover transform maps widget center and corners to rotated source`() {
            val center = XCamera.sourcePoint(.5F, .5F, 1280F, 720F, Size(400, 800), 90)
            assertEquals(640F, center.x, .01F); assertEquals(360F, center.y, .01F)
            val corner = XCamera.sourcePoint(0F, 0F, 1280F, 720F, Size(400, 800), 90)
            assertEquals(0F, corner.x, .01F); assertEquals(680F, corner.y, .01F)
        }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class Binding {
        @Test
        fun `binding completion waits until the device opens`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()

            assertTrue(f.camera.isBound())
            assertFalse(f.camera.isReady)
            assertFalse(f.readiness.isCompleted)

            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)

            assertTrue(f.camera.isReady)
            assertTrue(f.readiness.isCompleted)
            assertFalse(f.readiness.isCancelled)
        }

        @Test
        fun `open callbacks observe readiness on initial binding and surface restoration`() = withCameraFixture { f ->
            val observed = mutableListOf<Boolean>()
            f.onAvailability = { if (it == CameraAvailability.Open) observed += f.camera.isReady }

            f.start()
            f.surfaceCallback.onSurfaceCleanup()
            f.surfaceCallback.onSurfaceAvailable()
            ShadowLooper.idleMainLooper()

            assertEquals(listOf(true, true), observed)
        }

        @Test
        fun `concurrent starts share one binding completion`() = withCameraFixture { f ->
            f.start(completeProvider = false)
            val first = f.readiness
            f.start(completeProvider = false)

            assertSame(first, f.readiness)
            f.future.complete(f.provider)
            ShadowLooper.idleMainLooper()

            assertTrue(first.isCompleted)
            assertTrue(f.camera.isReady)
            assertEquals(1, f.groups.size)
        }

        @Test
        fun `surface restoration completes the original pending start`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()
            val waiting = f.readiness

            f.surfaceCallback.onSurfaceCleanup()
            assertFalse(waiting.isCompleted)
            f.surfaceCallback.onSurfaceAvailable()
            ShadowLooper.idleMainLooper()
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)

            assertTrue(waiting.isCompleted)
            assertFalse(waiting.isCancelled)
            assertTrue(f.camera.isReady)
            assertEquals(2, f.groups.size)
        }

        @Test
        fun `pause from a surface-loss callback prevents automatic restart`() = withCameraFixture { f ->
            f.start()
            f.onAvailability = { if (it is CameraAvailability.Closed) f.camera.unbind() }

            f.surfaceCallback.onSurfaceCleanup()
            f.surfaceCallback.onSurfaceAvailable()
            ShadowLooper.idleMainLooper()

            assertFalse(f.camera.isBound())
            assertFalse(f.camera.isReady)
            assertEquals(1, f.groups.size)
        }

        @Test
        fun `unbind cancels the previous wait without affecting a replacement start`() = withCameraFixture { f ->
            f.start(completeProvider = false)
            val previous = f.readiness
            f.camera.unbind()
            f.start(completeProvider = false)

            assertTrue(previous.isCancelled)
            assertNotSame(previous, f.readiness)
            assertFalse(f.readiness.isCompleted)
            f.future.complete(f.provider)
            ShadowLooper.idleMainLooper()

            assertTrue(f.camera.isReady)
            assertFalse(f.readiness.isCancelled)
            assertEquals(1, f.groups.size)
        }

        @Test
        fun `failure from a replaced binding cannot fail the current camera`() = withCameraFixture { f ->
            val obsoleteFailure = IllegalStateException("Old binding failed")
            var replace = true
            f.bindAction = {
                if (replace) {
                    replace = false
                    f.camera.unbind()
                    f.start(completeProvider = false)
                    throw obsoleteFailure
                }
                f.nativeCamera
            }

            f.start()

            assertTrue(f.camera.isReady)
            assertTrue(f.errors.isEmpty())
            assertFalse(f.readiness.isCancelled)
        }

        @Test
        fun `obsolete failure cannot complete the wait shared with surface restoration`() = withCameraFixture { f ->
            var replace = true
            f.bindAction = {
                if (replace) {
                    replace = false
                    f.surfaceCallback.onSurfaceCleanup()
                    f.surfaceCallback.onSurfaceAvailable()
                    error("Obsolete surface binding")
                }
                f.nativeCamera
            }

            f.start()

            assertTrue(f.camera.isReady)
            assertFalse(f.readiness.isCancelled)
            assertTrue(f.errors.isEmpty())
        }

        @Test
        fun `replacement started by cleanup does not receive the old startup failure`() = withCameraFixture { f ->
            var failFirst = true
            var replace = true
            f.onAvailability = {
                if (it == CameraAvailability.Open && failFirst) {
                    failFirst = false
                    error("Old availability publication")
                }
                if (it is CameraAvailability.Closed && replace) {
                    replace = false
                    f.start(completeProvider = false)
                }
            }

            f.start()

            assertTrue(f.camera.isReady)
            assertFalse(f.readiness.isCancelled)
            assertTrue(f.errors.isEmpty())
        }

        @Test
        fun `opening failure preserves native state diagnostics without a consumer`() = withCameraFixture { f ->
            val cause = IllegalStateException("Device disconnected")
            val stateError = CameraState.StateError.create(CameraState.ERROR_CAMERA_FATAL_ERROR, cause)
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED, stateError)
            f.start()

            val failure = runBlocking { runCatching { f.readiness.await() }.exceptionOrNull() } as PluginError.CameraError

            assertEquals("Camera failed to open", failure.message)
            assertEquals(stateError.code, failure.cameraStateErrorCode)
            assertSame(cause, failure.cause)
            assertNull(failure.viewId)
            assertFalse(f.camera.isReady)
        }

        @Test
        fun `reopening after an error creates a fresh successful completion`() = withCameraFixture { f ->
            f.start()
            val previous = f.readiness
            val error = CameraState.StateError.create(CameraState.ERROR_CAMERA_FATAL_ERROR)
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED, error)
            f.start(completeProvider = false)

            assertNotSame(previous, f.readiness)
            assertTrue(f.readiness.isCancelled)
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
            f.start(completeProvider = false)

            assertTrue(f.camera.isReady)
            assertTrue(f.readiness.isCompleted)
            assertFalse(f.readiness.isCancelled)
            assertEquals(1, f.groups.size)
        }

        @Test
        fun `cancelling one waiter leaves shared camera startup active`() = withCameraFixture { f ->
            runBlocking {
                f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
                f.start()
                val waiting = launch(start = CoroutineStart.UNDISPATCHED) { f.readiness.await() }

                waiting.cancel()
                waiting.join()

                assertFalse(f.readiness.isCancelled)
                f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
                assertTrue(f.camera.isReady)
                f.readiness.await()
            }
        }

        @Test
        fun `late provider completion after disposal does not bind or report error`() = withCameraFixture { f ->
            f.start(completeProvider = false)
            f.camera.dispose()
            f.future.complete(f.provider)
            ShadowLooper.idleMainLooper()

            assertTrue(f.groups.isEmpty())
            assertTrue(f.errors.isEmpty())
            assertFalse(f.future.isCancelled)
            verify(f.executor, never()).shutdown()
            verify(f.executor, never()).shutdownNow()
        }

        @Test
        fun `provider failure reports once without leaving a pending binding`() = withCameraFixture { f ->
            f.start(completeProvider = false)
            val failure = IllegalStateException("Provider unavailable")
            f.future.fail(failure)
            ShadowLooper.idleMainLooper()
            f.layout()

            assertFalse(f.camera.isBound())
            assertTrue(f.groups.isEmpty())
            assertEquals(1, f.errors.size)
            assertSame(failure, f.errors.single().cause)
        }

        @Test
        fun `failed bind permits a fresh start`() = withCameraFixture { f ->
            f.bindAction = { error("First attempt failed") }
            f.start()
            f.bindAction = { f.nativeCamera }
            f.start()

            assertTrue(f.camera.isBound())
            assertEquals(1, f.initialized)
            assertEquals(2, f.groups.size)
            assertEquals(1, f.errors.size)
        }

        @Test
        fun `dispose during provider initial bind releases the returned use cases`() = withCameraFixture { f ->
            f.bindAction = { f.camera.dispose(); f.nativeCamera }
            f.start()

            assertFalse(f.camera.isBound())
            assertEquals(0, f.initialized)
            verify(f.provider).unbind(*f.groups.single().useCases.toTypedArray())
        }

        @Test
        fun `device errors preserve code and cause even while already closed`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()
            val cause = IllegalStateException("Device disconnected")
            val error = CameraState.StateError.create(CameraState.ERROR_CAMERA_FATAL_ERROR, cause)
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED, error)

            assertEquals(CameraAvailability.Closed(error.code, cause), f.availability.last())
        }

        @Test
        fun `disposing from availability callback does not initialize or leak observers`() = withCameraFixture { f ->
            f.onAvailability = { if (it == CameraAvailability.Open) f.camera.dispose() }
            f.start()

            assertFalse(f.camera.isBound())
            assertEquals(0, f.initialized)
            assertFalse(f.deviceState.hasObservers())
        }

        @Test
        fun `stream configuration error is reported even while device and preview remain open`() = withCameraFixture { f ->
            f.start()
            val cause = IllegalStateException("Stream configuration failed")
            val error = CameraState.StateError.create(CameraState.ERROR_STREAM_CONFIG, cause)
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN, error)

            assertEquals(CameraAvailability.Closed(error.code, cause), f.availability.last())
        }

        @Test
        fun `disposal from startup completion cannot revive the camera`() = withCameraFixture { f ->
            f.onInit = {
                f.camera.dispose()
            }
            f.start()

            assertSame(PluginError.CameraSessionDisposed, runCatching { f.start() }.exceptionOrNull())
            assertFalse(f.camera.isBound())
        }

        @Test
        fun `closed callback sees unbound state and can start another binding`() = withCameraFixture { f ->
            f.start()
            var boundDuringClose: Boolean? = null
            f.onAvailability = {
                if (it is CameraAvailability.Closed) {
                    boundDuringClose = f.camera.isBound()
                    f.onAvailability = {}
                    f.start()
                }
            }

            f.camera.unbind()
            ShadowLooper.idleMainLooper()

            assertEquals(false, boundDuringClose)
            assertEquals(2, f.groups.size)
            assertTrue(f.camera.isBound())
        }

        @Test
        fun `availability observer failure releases binding and reports startup failure`() = withCameraFixture { f ->
            val error = IllegalStateException("Availability callback failed")
            f.onAvailability = { if (it == CameraAvailability.Open) throw error }
            f.start()

            assertFalse(f.camera.isBound())
            assertEquals(listOf(error), f.errors)
            var failure: Throwable? = null
            f.readiness.invokeOnCompletion { failure = it }
            assertSame(error, failure)
            assertFalse(f.deviceState.hasObservers())
        }

        @Test
        fun `old observer cannot change replacement binding when CameraX reuses camera`() = withCameraFixture { f ->
            f.start()
            val oldObserver = f.deviceState.observers.single()
            f.camera.unbind()
            f.start()
            assertEquals(2, f.groups.size)
            val before = f.availability.toList()

            oldObserver.onChanged(CameraState.create(CameraState.Type.CLOSED))

            assertEquals(before, f.availability)
        }

        @Test
        fun `failed bind cleans up only the use cases it attempted to bind`() = withCameraFixture { f ->
            f.bindAction = { throw IllegalArgumentException("Unsupported use case combination") }
            f.start()

            assertFalse(f.camera.isBound())
            assertEquals(1, f.errors.size)
            verify(f.provider).unbind(*f.groups.single().useCases.toTypedArray())
            verify(f.provider, never()).unbindAll()
        }

        @Test
        fun `late provider completion after unbind does not resurrect camera`() = withCameraFixture { f ->
            f.start(completeProvider = false)
            f.camera.unbind()
            f.future.complete(f.provider)
            ShadowLooper.idleMainLooper()

            assertFalse(f.camera.isBound())
            assertTrue(f.groups.isEmpty())
            assertEquals(0, f.initialized)
            assertTrue(f.errors.isEmpty())
            assertFalse(f.future.isCancelled)
        }

    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class Controls {
        @Test
        fun `first reset after a confirmed close completes without another camera frame`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
            doReturn(CameraTestFuture<Void?>()).`when`(f.control).cancelFocusAndMetering()

            val initial = f.camera.resetFocus()

            assertTrue(initial.isCompleted)
            verify(f.control, never()).cancelFocusAndMetering()
        }

        @Test
        fun `later reset on the same binding awaits CameraX`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
            doReturn(CameraTestFuture<Void?>()).`when`(f.control).cancelFocusAndMetering()
            f.camera.resetFocus()

            val reused = f.camera.resetFocus()

            assertFalse(reused.isCompleted)
            verify(f.control).cancelFocusAndMetering()
        }

        @Test
        fun `error during opening requires a focus reset after recovery`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()
            val error = CameraState.StateError.create(CameraState.ERROR_STREAM_CONFIG)
            f.deviceState.value = CameraState.create(CameraState.Type.OPENING, error)
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
            doReturn(CameraTestFuture<Void?>()).`when`(f.control).cancelFocusAndMetering()

            val reset = f.camera.resetFocus()

            assertFalse(reset.isCompleted)
            verify(f.control).cancelFocusAndMetering()
        }

        @Test
        fun `interrupted metering before first reset still requires a hardware reset`() = withCameraFixture { f ->
            f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
            f.start()
            f.deviceState.value = CameraState.create(CameraState.Type.OPEN)
            attachPreviewStream(f)
            val metering = CameraTestFuture<FocusMeteringResult>()
            doReturn(metering).`when`(f.control).startFocusAndMetering(any())
            doReturn(CameraTestFuture<Void?>()).`when`(f.control).cancelFocusAndMetering()
            f.camera.focus(0, 0.5F, 0.5F).cancel()

            val reset = f.camera.resetFocus()

            assertTrue(metering.isCancelled)
            assertFalse(reset.isCompleted)
            verify(f.control).cancelFocusAndMetering()
        }

        private fun attachPreviewStream(f: XCameraFixture) {
            val preview = f.groups.single().useCases.filterIsInstance<Preview>().single()
            val camera = mock(CameraInternal::class.java)
            doReturn(mock(CameraInfoInternal::class.java)).`when`(camera).cameraInfoInternal
            // The fixture replaces ProcessCameraProvider, so install the stream metadata normally supplied by it.
            UseCase::class.java.getDeclaredField("mCamera").apply {
                isAccessible = true
                set(preview, camera)
            }
            UseCase::class.java.getDeclaredField("mAttachedStreamSpec").apply {
                isAccessible = true
                set(preview, StreamSpec.builder(Size(1280, 720)).build())
            }
        }

        @Test
        fun `synchronous SDK failure describes the requested zoom and preserves its cause`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                setZoomBounds(f)
                val cause = IllegalStateException("Camera disconnected")
                doThrow(cause).`when`(f.control).setZoomRatio(2F)

                val error = runCatching { f.camera.setZoomRatio(2F).await() }.exceptionOrNull() as PluginError.CameraError

                assertTrue(error.message.contains("zoom"))
                assertTrue(error.message.contains("2.0"))
                assertSame(cause, error.cause)
            }
        }

        @Test
        fun `zoom rejects unavailable state and non-finite or out-of-range values`() = withCameraFixture { f ->
            f.start()
            assertSame(PluginError.CameraIsNotInitialized,
                runCatching { f.camera.setZoomRatio(2F) }.exceptionOrNull())
            setZoomBounds(f)
            for (value in listOf(Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY, 0.49F, 4.01F)) {
                assertSame(PluginError.InvalidArguments,
                    runCatching { f.camera.setZoomRatio(value) }.exceptionOrNull())
            }
            verify(f.control, never()).setZoomRatio(anyFloat())
        }

        @Test
        fun `zoom accepts both device bounds and waits for hardware completion`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                setZoomBounds(f)
                for (value in listOf(0.5F, 4F)) {
                    val future = CameraTestFuture<Void?>()
                    doReturn(future).`when`(f.control).setZoomRatio(value)
                    val result = f.camera.setZoomRatio(value)
                    assertFalse(result.isCompleted)
                    future.complete(null)
                    result.await()
                    verify(f.control).setZoomRatio(value)
                }
            }
        }

        @Test
        fun `torch off without flash is no-op but torch on reports unsupported hardware`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                f.camera.setTorch(false).await()
                assertSame(PluginError.DeviceHasNotFlash,
                    runCatching { f.camera.setTorch(true) }.exceptionOrNull())
                verifyNoInteractions(f.control)
            }
        }

        @Test
        fun `torch forwards the requested state and preserves asynchronous failure`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                doReturn(true).`when`(f.cameraInfo).hasFlashUnit()
                val future = CameraTestFuture<Void?>()
                doReturn(future).`when`(f.control).enableTorch(true)
                val result = f.camera.setTorch(true)
                assertFalse(result.isCompleted)
                val cause = IllegalStateException("Torch rejected")
                future.fail(cause)

                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertTrue(error.message.contains("torch"))
                assertSame(cause, error.cause)
            }
        }

        @Test
        fun `focus rejects non-finite coordinates before metering`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                for ((x, y) in listOf(Float.NaN to 0F, 0F to Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY to 0F)) {
                    assertSame(PluginError.InvalidArguments,
                        runCatching { f.camera.focus(1000L, x, y) }.exceptionOrNull())
                }


                verifyNoInteractions(f.control)
            }
        }

        @Test
        fun `reset focus waits for CameraX and reports focus failure`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                val future = CameraTestFuture<Void?>()
                doReturn(future).`when`(f.control).cancelFocusAndMetering()
                val result = f.camera.resetFocus()
                assertFalse(result.isCompleted)
                val cause = IllegalStateException("Camera closed")
                future.fail(cause)

                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertTrue(error.message.contains("focus"))
                assertSame(cause, error.cause)
            }
        }

        @Test
        fun `unbind rejects later controls but does not claim to cancel in-flight hardware operation`() = withCameraFixture { f ->
            runBlocking {
                f.start()
                val future = CameraTestFuture<Void?>()
                doReturn(future).`when`(f.control).cancelFocusAndMetering()
                val result = f.camera.resetFocus()
                f.camera.unbind()

                assertFalse(future.isCancelled)
                assertSame(PluginError.CameraIsNotInitialized,
                    runCatching { f.camera.resetFocus() }.exceptionOrNull())
                future.complete(null)
                result.await()
            }
        }

        @Test
        fun `every control rejects calls after unbind and disposal`() = withCameraFixture { f ->
            f.start()
            val controls = listOf<() -> Deferred<Unit>>(
                f.camera::resetFocus,
                { f.camera.focus(3000L, 0F, 0F) },
                { f.camera.focus(3000L, Float.NaN, 0F) },
                { f.camera.setZoomRatio(2F) },
                { f.camera.setZoomRatio(Float.NaN) },
                { f.camera.setTorch(true) },
                { f.camera.setTorch(false) },
            )
            for (release in listOf(f.camera::unbind, f.camera::dispose)) {
                release()
                controls.forEach { control ->
                    assertSame(PluginError.CameraIsNotInitialized, runCatching { control() }.exceptionOrNull())
                }
            }
            verifyNoInteractions(f.control)
        }

        private fun setZoomBounds(f: XCameraFixture) {
            val zoom = mock(ZoomState::class.java)
            doReturn(0.5F).`when`(zoom).minZoomRatio
            doReturn(4F).`when`(zoom).maxZoomRatio
            f.zoomState.value = zoom
        }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class ControlCompletion {
        @Test
        fun `camera control deferred waits for future`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                assertFalse(result.isCompleted)
                future.complete(null)
                result.await()
                assertTrue(result.isCompleted)
            }
        }

        @Test
        fun `already completed future completes deferred immediately`() {
            val future = CameraTestFuture<Void?>()
            future.complete(null)
            withResetFocus(future) { result ->
                assertTrue(result.isCompleted)
                result.await()
            }
        }

        @Test
        fun `failure describes the camera action and preserves original cause without cancelling source`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                val cause = IllegalStateException("Camera rejected operation")
                future.fail(cause)

                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertTrue(error.message.contains("focus"))
                assertSame(cause, error.cause)
                assertNull(future.interruptionRequested)
            }
        }

        @Test
        fun `cancelling deferred requests non-interrupting future cancellation`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                result.cancel()

                assertTrue(future.isCancelled)
                assertEquals(false, future.interruptionRequested)
                assertTrue(runCatching { result.await() }.exceptionOrNull() is CancellationException)
            }
        }

        @Test
        fun `source cancellation is a camera failure not cancellation of the caller`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                future.cancel(false)

                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertTrue(error.message.contains("focus"))
                assertTrue(error.cause is CancellationException)
            }
        }

        @Test
        fun `cancelling one waiter does not cancel operation or another waiter`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                coroutineScope {
                    val waiter = launch(start = CoroutineStart.UNDISPATCHED) { result.await() }
                    waiter.cancel()
                    waiter.join()

                    assertFalse(result.isCompleted)
                    assertFalse(future.isCancelled)
                    future.complete(null)
                    result.await()
                }
            }
        }

        @Test
        fun `listener registration failure describes the failed camera action`() {
            val future = mock(ListenableFuture::class.java)
            val cause = IllegalStateException("Listener registration failed")
            doThrow(cause).`when`(future).addListener(any(Runnable::class.java), any(Executor::class.java))
            withResetFocus(future) { result ->
                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertTrue(error.message.contains("focus"))
                assertSame(cause, error.cause)
            }
        }

        @Test
        fun `CameraX cancellation is normalized without changing its original channel cause`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                val cause = IllegalStateException("Wrapper", CameraControl.OperationCanceledException("Camera closed"))
                future.fail(cause)

                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertSame(cause, error.cause)
                assertSame(cause, error.contextualize(42).cause)
                assertEquals(setOf("stacktrace"), (error.details as Map<*, *>).keys)
            }
        }

        @Test
        fun `cyclic native failure preserves its original cause`() {
            val future = CameraTestFuture<Void?>()
            withResetFocus(future) { result ->
                val first = IllegalStateException("First")
                val second = IllegalStateException("Second", first)
                first.initCause(second)
                future.fail(first)

                val error = runCatching { result.await() }.exceptionOrNull() as PluginError.CameraError
                assertSame(first, error.cause)
            }
        }

        private fun withResetFocus(future: ListenableFuture<*>, block: suspend (Deferred<Unit>) -> Unit) =
            withCameraFixture { f ->
                f.start()
                doReturn(future).`when`(f.control).cancelFocusAndMetering()
                runBlocking { block(f.camera.resetFocus()) }
            }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class Analysis {
        @Test
        fun `preview only does not register image analysis until recognition starts`() = withCameraFixture { f ->
            val scanner = scannerForTest(f.camera, mock(ImageBarcodeAnalyzer::class.java))
            try {
                f.start()

                assertTrue(f.camera.isReady)
                assertNull(f.analyzerOrNull())
                scanner.startScan(0)
                assertNotNull(f.analyzerOrNull())
                scanner.pauseScan()
                assertNull(f.analyzerOrNull())
                assertTrue(f.camera.isReady)
                assertEquals(1, f.groups.size)
            } finally {
                scanner.dispose()
            }
        }

        @Test
        fun `queued image from cleared analyzer cannot consume resumed scan's first recognition`() = withCameraFixture { f ->
            val barcodes = listOf(Barcode("active", null, 1, 1))
            val analyzer = object : ImageBarcodeAnalyzer(barcodeFormats = 0, delay = 0, currentTimeMs = { 0L }) {
                override fun analyzeFrame(frame: CameraFrame, cropRect: Rect?): List<Barcode> = barcodes

                override fun disposeAnalyzer() = Unit
            }
            val scanner = scannerForTest(f.camera, analyzer)
            val results = mutableListOf<List<Barcode>>()
            scanner.subscribeToScanResults(results::add)
            try {
                f.start()
                scanner.setCropArea(testConfiguration.cropArea)
                scanner.startScan(5_000)
                val previous = f.analyzer()
                val stale = image()
                val fresh = image()

                scanner.pauseScan()
                scanner.startScan(5_000)
                previous.analyze(stale)

                assertTrue(results.isEmpty())
                verify(stale, never()).imageInfo
                verify(stale).close()
                f.analyzer().analyze(fresh)
                assertEquals(listOf(barcodes), results)
                verify(fresh).close()
                assertEquals(1, f.groups.size)
            } finally {
                scanner.dispose()
            }
        }

        @Test
        fun `device availability withdraws and restores analysis on the same binding`() = withCameraFixture { f ->
            val scanner = scannerForTest(f.camera, mock(ImageBarcodeAnalyzer::class.java))
            val zoomState = mock(ZoomState::class.java)
            doReturn(1F).`when`(zoomState).minZoomRatio
            doReturn(4F).`when`(zoomState).maxZoomRatio
            f.zoomState.value = zoomState
            val control = CameraTestFuture<Void?>().apply { complete(null) }
            doReturn(control).`when`(f.control).setZoomRatio(1F)
            doReturn(control).`when`(f.control).cancelFocusAndMetering()
            val calls = CoroutineScope(Dispatchers.Unconfined)
            try {
                val capture = calls.async { scanner.capture(testConfiguration) }
                f.future.complete(f.provider)
                ShadowLooper.idleMainLooper()
                assertTrue(capture.isCompleted)
                runBlocking { capture.await() }
                assertNull(f.analyzerOrNull())
                scanner.startScan(0)
                val previous = f.analyzer()

                f.deviceState.value = CameraState.create(CameraState.Type.CLOSED)
                assertNull(f.analyzerOrNull())
                f.deviceState.value = CameraState.create(CameraState.Type.OPEN)

                assertNotSame(previous, f.analyzer())
                assertTrue(f.camera.isReady)
                assertEquals(1, f.groups.size)
            } finally {
                calls.cancel()
                scanner.dispose()
            }
        }

        @Test
        fun `frame callback borrows image until returning then it closes once`() = withCameraFixture { f ->
            val image = image()
            var borrowed: CameraFrame? = null
            f.onFrame = {
                borrowed = it
                verify(image, never()).close()
            }
            f.start()
            f.analyzer().analyze(image)

            val frame = requireNotNull(borrowed)
            verify(image).close()
            assertTrue(runCatching { frame.useNv21(null) { _, _, _, _ -> } }.isFailure)
            frame.close()
            verify(image).close()
        }

        @Test
        fun `frame callback may close early without double-close by adapter`() = withCameraFixture { f ->
            val image = image()
            f.onFrame = { it.close() }
            f.start()
            f.analyzer().analyze(image)
            verify(image).close()
        }

        @Test
        fun `callback exception still closes frame and does not break next frame`() = withCameraFixture { f ->
            val first = image()
            val second = image()
            var count = 0
            f.onFrame = {
                count++
                error("Consumer failed")
            }
            f.start()
            f.analyzer().analyze(first)
            f.analyzer().analyze(second)

            assertEquals(2, count)
            verify(first).close()
            verify(second).close()
            assertTrue(f.errors.isEmpty())
        }

        @Test
        fun `frame construction failure closes raw proxy without invoking consumer`() = withCameraFixture { f ->
            val image = image()
            var count = 0
            f.onFrame = { count++ }
            doThrow(IllegalStateException("Invalid metadata")).`when`(image).imageInfo
            f.start()
            f.analyzer().analyze(image)

            assertEquals(0, count)
            verify(image).close()
        }

        @Test
        fun `queued callback after unbind closes without constructing or delivering frame`() = withCameraFixture { f ->
            val image = image()
            var count = 0
            f.onFrame = { count++ }
            f.start()
            val queued = f.analyzer()
            f.camera.unbind()
            queued.analyze(image)

            assertEquals(0, count)
            verify(image).close()
            verify(image, never()).imageInfo
        }

        @Test
        fun `old analyzer cannot deliver into replacement binding`() = withCameraFixture { f ->
            val stale = image()
            val fresh = image()
            var count = 0
            f.onFrame = { count++ }
            f.start()
            val oldAnalyzer = f.analyzer()
            f.camera.unbind()
            f.start()
            oldAnalyzer.analyze(stale)
            f.analyzer().analyze(fresh)

            assertEquals(1, count)
            verify(stale).close()
            verify(stale, never()).imageInfo
            verify(fresh).close()
        }

        @Test
        fun `size-only layout updates crop used by next frame without rebinding`() = withCameraFixture { f ->
            val crops = mutableListOf<Rect>()
            f.onFrame = { crops += it.cropRect }
            f.start()
            f.layout(400, 800)
            f.layout(800, 400)
            f.layout(8, 6)
            f.analyzer().analyze(image())
            f.layout(1, 1)
            f.analyzer().analyze(image())

            assertEquals(listOf(
                Rect(0, 0, 8, 6),
                Rect(1, 0, 7, 6),
            ), crops)
            assertEquals(1, f.groups.size)
            assertEquals(1, f.initialized)
            verify(f.provider, never()).unbindAll()
        }

        @Test
        fun `already admitted frame completes its scope across disposal while later callbacks are rejected`() = withCameraFixture { f ->
            val active = image()
            val late = image()
            val entered = CountDownLatch(1)
            val finish = CountDownLatch(1)
            val executor = Executors.newSingleThreadExecutor()
            f.onFrame = {
                entered.countDown()
                assertTrue(finish.await(5, TimeUnit.SECONDS))
                assertEquals(8, it.width)
            }
            f.start()
            val analyzer = f.analyzer()
            try {
                val result = executor.submit { analyzer.analyze(active) }
                assertTrue(entered.await(5, TimeUnit.SECONDS))
                f.camera.dispose()
                verify(active, never()).close()
                finish.countDown()
                result.get(5, TimeUnit.SECONDS)
                analyzer.analyze(late)

                verify(active).close()
                verify(late).close()
                verify(late, never()).imageInfo
            } finally {
                finish.countDown()
                executor.shutdownNow()
            }
        }

        private fun image(): ImageProxy {
            val image = mock(ImageProxy::class.java)
            val info = mock(ImageInfo::class.java)
            doReturn(info).`when`(image).imageInfo
            doReturn(8).`when`(image).width
            doReturn(6).`when`(image).height
            doReturn(AndroidRect(0, 0, 8, 6)).`when`(image).cropRect
            return image
        }
    }
}
