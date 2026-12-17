package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.fullCrop
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testConfiguration
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.captureForTest
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.scannerForTest
import android.os.Handler
import android.os.Looper
import android.view.View
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Camera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraAvailability
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewDescription
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraPreviewState
import com.dns_technologies.mlkit_scanner.scanner.components.camera.OnCameraAvailabilityChanged
import com.dns_technologies.mlkit_scanner.scanner.components.camera.OnCameraFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.OnError
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import java.time.Duration
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.SupervisorJob
import org.junit.Assert.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.experimental.runners.Enclosed
import org.junit.runner.RunWith
import org.junit.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyLong
import org.mockito.ArgumentMatchers.eq
import org.mockito.Mockito.*
import org.mockito.Mockito.doAnswer
import org.mockito.Mockito.doReturn
import org.mockito.Mockito.doThrow
import org.mockito.Mockito.mock
import org.mockito.Mockito.never
import org.mockito.Mockito.verify
import org.mockito.Mockito.verifyNoMoreInteractions
import org.robolectric.annotation.Config
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

@RunWith(Enclosed::class)
internal class ScannerTest {
    class RecognitionAndControls {
        @Test
        fun `capture retains formats across scan pauses and resets them on the next capture`() = runBlocking {
            val fixture = Fixture()
            try {
                fixture.scanner.capture(testConfiguration.copy(barcodeFormats = 256 or 32))
                fixture.scanner.startScan(0)
                fixture.scanner.pauseScan()
                fixture.scanner.startScan(0)
                assertEquals(256 or 32, fixture.analyzer.barcodeFormats)
                fixture.scanner.capture(testConfiguration)
                assertEquals(0, fixture.analyzer.barcodeFormats)
            } finally {
                fixture.scanner.dispose()
            }
        }

        @Test
        fun `paused scanner does not send camera frame to analyzer`() {
            val fixture = Fixture()
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 100)
            fixture.scanner.pauseScan()

            fixture.emitFrame()

            assertEquals(0, fixture.materializedFrames)
            assertEquals(0, fixture.analyzer.acceptedAnalysisCalls)
            assertEquals(1, fixture.closedFrames)
        }

        @Test
        fun `analyzer materializes frames only when time based attempt is due`() {
            val fixture = Fixture()
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 100)

            fixture.emitFrame()
            fixture.setCurrentTimeMs(FAILED_ANALYSIS_INTERVAL_MS - 1)
            fixture.emitFrame()
            fixture.setCurrentTimeMs(FAILED_ANALYSIS_INTERVAL_MS)
            fixture.emitFrame()

            assertEquals(2, fixture.materializedFrames)
            assertEquals(3, fixture.closedFrames)
            assertEquals(2, fixture.analyzer.acceptedAnalysisCalls)
        }

        @Test
        fun `scanner passes calculated crop to analyzer`() {
            val fixture = Fixture()
            val cropArea = fullCrop.copy(scaleWidth = 0.5, scaleHeight = 0.5)
            fixture.scanner.captureForTest()
            fixture.scanner.setCropArea(cropArea)
            fixture.scanner.startScan(periodMs = 100)

            fixture.emitFrame()

            assertEquals(Rect(180, 320, 540, 960), fixture.lastCropRect)
        }

        @Test
        fun `front preview mirrors the recognition area and barcode bounds`() {
            val barcode = Barcode("code", null, 1, 1, listOf(0.0, 0.25, 0.25, 0.5))
            val fixture = Fixture(analysisResult = listOf(barcode))
            val received = mutableListOf<List<Barcode>>()
            fixture.scanner.subscribeToScanResults(received::add)
            fixture.scanner.captureForTest()
            fixture.scanner.setCropArea(fullCrop.copy(scaleWidth = 0.5, centerOffsetX = 0.5))
            fixture.scanner.startScan(periodMs = 0)

            fixture.emitFrame(mirror = true)

            assertEquals(Rect(0, 0, 360, 1280), fixture.lastCropRect)
            assertEquals(listOf(0.75, 0.25, 1.0, 0.5), received.single().single().boundingBox)
        }

        @Test
        fun `scanner analyzes only the CameraX preview crop when custom crop is absent`() {
            val fixture = Fixture(frameCropRect = Rect(10, 20, 710, 1260))
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 0)

            fixture.emitFrame()

            assertEquals(Rect(10, 20, 710, 1260), fixture.lastCropRect)
        }

        @Test
        fun `scanner safely aligns odd CameraX preview crop when custom crop is absent`() {
            val fixture = Fixture(frameCropRect = Rect(11, 21, 709, 1259))
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 0)

            fixture.emitFrame()

            assertEquals(Rect(12, 22, 708, 1258), fixture.lastCropRect)
        }

        @Test
        fun `scanner skips analyzer when crop is outside preview`() {
            val fixture = Fixture()
            fixture.scanner.captureForTest()
            fixture.scanner.setCropArea(
                fullCrop.copy(
                    scaleWidth = 0.2,
                    scaleHeight = 0.2,
                    centerOffsetX = 3.0,
                ),
            )
            fixture.scanner.startScan(periodMs = 0)

            fixture.emitFrame()

            assertEquals(0, fixture.analyzer.acceptedAnalysisCalls)
            assertEquals(1, fixture.closedFrames)
        }

        @Test
        fun `zoom before capture is rejected by scanner`() = runBlocking {
            val fixture = Fixture()

            val error = runCatching { fixture.scanner.setZoomRatio(2.0F) }.exceptionOrNull()

            assertTrue(error is PluginError.CameraError)
            assertEquals(emptyList<Float>(), fixture.camera.zoomRatioValues)
        }

        @Test
        fun `zoomRatio is applied through the camera adapter`() = runBlocking {
            val fixture = Fixture()

            fixture.scanner.captureForTest()
            fixture.scanner.setZoomRatio(2.0F)

            assertEquals(listOf(1.0F, 2.0F), fixture.camera.zoomRatioValues)
        }

        @Test
        fun `resumed scan analyzes immediately and keeps its own unsuccessful cooldown`() {
            val fixture = Fixture()
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 250)
            fixture.emitFrame()
            fixture.scanner.pauseScan()
            fixture.setCurrentTimeMs(100)

            fixture.scanner.startScan(250)
            fixture.emitFrame()

            assertEquals(2, fixture.analyzer.acceptedAnalysisCalls)
            fixture.setCurrentTimeMs(100 + FAILED_ANALYSIS_INTERVAL_MS - 1)
            fixture.emitFrame()
            assertEquals(2, fixture.analyzer.acceptedAnalysisCalls)
            fixture.setCurrentTimeMs(100 + FAILED_ANALYSIS_INTERVAL_MS)
            fixture.emitFrame()
            assertEquals(3, fixture.analyzer.acceptedAnalysisCalls)
        }

        @Test
        fun `new owner analyzes immediately during previous owner's successful cooldown`() {
            val fixture = Fixture(analysisResult = BARCODES)
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 5_000)
            fixture.emitFrame()
            val next = mock(ScannerConsumer::class.java)
            doReturn(43).`when`(next).viewId
            doReturn(mock(android.util.Size::class.java)).`when`(next).size

            fixture.scanner.select(next)
            fixture.scanner.captureForTest()
            fixture.scanner.startScan(periodMs = 0)
            fixture.emitFrame()

            assertEquals(2, fixture.analyzer.acceptedAnalysisCalls)
        }

        @Test
        fun `start scan updates analyzer period`() {
            val fixture = Fixture(analysisResult = BARCODES)
            fixture.scanner.captureForTest()

            fixture.scanner.startScan(periodMs = 250)
            fixture.emitFrame()
            fixture.setCurrentTimeMs(249)
            fixture.emitFrame()

            assertEquals(1, fixture.analyzer.acceptedAnalysisCalls)

            fixture.setCurrentTimeMs(250)
            fixture.emitFrame()

            assertEquals(2, fixture.analyzer.acceptedAnalysisCalls)
        }

        @Test
        fun `cancelled analysis cannot publish or throttle a restarted scan`() {
            val analysisStarted = CountDownLatch(1)
            val allowAnalysisToFinish = CountDownLatch(1)
            val analyzer = BlockingResultAnalyzer(analysisStarted, allowAnalysisToFinish)
            val camera = FakeCamera()
            val scanner = scannerForTest(camera, analyzer)
            val received = mutableListOf<List<Barcode>>()
            scanner.subscribeToScanResults(received::add)
            scanner.captureForTest()
            scanner.startScan(periodMs = 0)
            val executor = Executors.newSingleThreadExecutor()

            try {
                val analysis = executor.submit { camera.emitFrame(testFrame()) }
                assertTrue(analysisStarted.await(TEST_TIMEOUT_MS, TimeUnit.MILLISECONDS))

                scanner.pauseScan()
                scanner.startScan(5_000)
                allowAnalysisToFinish.countDown()
                analysis.get(TEST_TIMEOUT_MS, TimeUnit.MILLISECONDS)

                assertTrue(received.isEmpty())
                camera.emitFrame(testFrame())
                assertEquals(listOf(BARCODES), received)
            } finally {
                allowAnalysisToFinish.countDown()
                executor.shutdownNow()
            }
        }

        @Test
        fun `cancelled frame still preparing its crop does not enter recognition`() {
            val cropRequested = CountDownLatch(1)
            val allowCrop = CountDownLatch(1)
            val analyzer = FakeAnalyzer({ 0L }, BARCODES)
            val camera = FakeCamera()
            val scanner = scannerForTest(camera, analyzer)
            scanner.captureForTest()
            scanner.startScan(periodMs = 5_000)
            val executor = Executors.newSingleThreadExecutor()

            try {
                val stale = executor.submit {
                    camera.emitFrame(testFrame {
                        cropRequested.countDown()
                        assertTrue(allowCrop.await(TEST_TIMEOUT_MS, TimeUnit.MILLISECONDS))
                    })
                }
                assertTrue(cropRequested.await(TEST_TIMEOUT_MS, TimeUnit.MILLISECONDS))

                scanner.pauseScan()
                scanner.startScan(periodMs = 5_000)
                allowCrop.countDown()
                stale.get(TEST_TIMEOUT_MS, TimeUnit.MILLISECONDS)

                assertEquals(0, analyzer.acceptedAnalysisCalls)
                camera.emitFrame(testFrame())
                assertEquals(1, analyzer.acceptedAnalysisCalls)
            } finally {
                allowCrop.countDown()
                executor.shutdownNow()
                scanner.dispose()
            }
        }

        @Test
        fun `active scan job publishes analyzer result`() {
            val camera = FakeCamera()
            val scanner = scannerForTest(camera, ResultAnalyzer())
            val received = mutableListOf<List<Barcode>>()
            scanner.subscribeToScanResults(received::add)
            scanner.captureForTest()
            scanner.startScan(periodMs = 0)

            camera.emitFrame(testFrame())

            assertEquals(listOf(BARCODES), received)
        }

        private class Fixture(
            private val frameCropRect: Rect = Rect(0, 0, 720, 1280),
            analysisResult: List<Barcode>? = null,
        ) {
            private var currentTimeMs = 0L
            val camera = FakeCamera()
            val analyzer = FakeAnalyzer({ currentTimeMs }, analysisResult)
            val scanner = scannerForTest(camera, analyzer)
            var materializedFrames = 0
                private set
            var closedFrames = 0
                private set
            val lastCropRect: Rect?
                get() = analyzer.lastCropRect

            fun setCurrentTimeMs(value: Long) {
                currentTimeMs = value
            }

            fun emitFrame(mirror: Boolean = false) {
                camera.emitFrame(
                    object : CameraFrame {
                        override val mirrored = mirror
                        override val width = 720
                        override val height = 1280
                        override val rotationDegree = 0
                        override val cropRect = frameCropRect

                        override fun <T> useNv21(
                            cropRect: Rect?,
                            block: (ByteArray, Int, Int, Int) -> T,
                        ): T {
                            materializedFrames += 1
                            return block(ByteArray(1), width, height, rotationDegree)
                        }

                        override fun close() {
                            closedFrames += 1
                        }
                    },
                )
            }
        }

        private class FakeAnalyzer(
            currentTimeMs: () -> Long,
            private val analysisResult: List<Barcode>?,
        ) : ImageBarcodeAnalyzer(barcodeFormats = 0, delay = 0, currentTimeMs = currentTimeMs) {
            var acceptedAnalysisCalls = 0
                private set
            var lastCropRect: Rect? = null
                private set

            override fun analyzeFrame(frame: CameraFrame, cropRect: Rect?): List<Barcode>? {
                lastCropRect = cropRect
                frame.useNv21(
                    cropRect = cropRect,
                    block = { _, _, _, _ -> acceptedAnalysisCalls += 1 },
                )
                return analysisResult
            }

            override fun disposeAnalyzer() = Unit
        }

        private class BlockingResultAnalyzer(
            private val analysisStarted: CountDownLatch,
            private val allowAnalysisToFinish: CountDownLatch,
        ) : ImageBarcodeAnalyzer(barcodeFormats = 0, delay = 0, currentTimeMs = { 0L }) {
            override fun analyzeFrame(frame: CameraFrame, cropRect: Rect?): List<Barcode> {
                analysisStarted.countDown()
                allowAnalysisToFinish.await(TEST_TIMEOUT_MS, TimeUnit.MILLISECONDS)
                return BARCODES
            }

            override fun disposeAnalyzer() = Unit
        }

        private class ResultAnalyzer : ImageBarcodeAnalyzer(barcodeFormats = 0, delay = 0, currentTimeMs = { 0L }) {
            override fun analyzeFrame(frame: CameraFrame, cropRect: Rect?): List<Barcode> = BARCODES

            override fun disposeAnalyzer() = Unit
        }

        private class FakeCamera : Camera {
            override var torchEnabled: Boolean? = false
            override var isReady = false
            override var onPreviewChanged: (CameraPreviewDescription?) -> Unit = {}
            override val disposal = CompletableDeferred<Unit>()
            val zoomRatioValues = mutableListOf<Float>()
            private var onFrame: OnCameraFrame? = null

            override fun updateGeometry(size: android.util.Size) = Unit

            override fun bind(
                lifecycleOwner: LifecycleOwner,
                analysisExecutor: ExecutorService,
                onAvailabilityChanged: OnCameraAvailabilityChanged,
                onError: OnError,
                selection: com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection,
                stream: com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraStreamOptions,
            ): Deferred<Unit> {
                isReady = true
                onAvailabilityChanged(com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraAvailability.Open)
                return CompletableDeferred(Unit)
            }

            fun emitFrame(frame: CameraFrame) {
                frame.use { onFrame?.invoke(it) }
            }

            override fun setFrameReceiver(onFrame: OnCameraFrame?) {
                this.onFrame = onFrame
            }

            override fun isBound(): Boolean = isReady

            override fun resetFocus(): Deferred<Unit> = completedControl()

            override fun focus(resetDelayMs: Long, x: Float, y: Float): Deferred<Unit> = completedControl()

            override fun setFrameRate(fps: Int): Deferred<Unit> = completedControl()

            override fun setZoomRatio(ratio: Float): Deferred<Unit> {
                val result = completedControl()
                zoomRatioValues += ratio
                return result
            }

            override fun setTorch(enabled: Boolean): Deferred<Unit> {
                val completion = completedControl()
                torchEnabled = enabled
                return completion
            }

            private fun completedControl(): Deferred<Unit> {
                if (!isBound()) throw PluginError.CameraIsNotInitialized
                return CompletableDeferred(Unit)
            }

            override fun refreshPreview() = Unit
            override fun discardPreview() = Unit

            override fun unbind() {
                isReady = false
            }

            override fun dispose() {
                unbind()
                disposal.complete(Unit)
            }
        }

        private companion object {
            const val TEST_TIMEOUT_MS = 1_000L
            const val FAILED_ANALYSIS_INTERVAL_MS = 1_000L
            val BARCODES = listOf(Barcode(
                rawValue = "1234567890",
                displayValue = "1234567890",
                format = 1,
                valueType = 1,
            ))

            fun testFrame(beforeCrop: () -> Unit = {}): CameraFrame = object : CameraFrame {
                override val width = 720
                override val height = 1280
                override val rotationDegree = 0
                override val cropRect: Rect
                    get() {
                        beforeCrop()
                        return Rect(0, 0, width, height)
                    }

                override fun <T> useNv21(
                    cropRect: Rect?,
                    block: (ByteArray, Int, Int, Int) -> T,
                ): T = block(ByteArray(1), width, height, rotationDegree)

                override fun close() = Unit
            }
        }
    }

    /** Camera setup, incremental controls and interruptions during capture. */
    class Capture {
        @Test
        fun `initial zoom is applied before waiting for focus reset`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val focus = CompletableDeferred<Unit>()
                doReturn(focus).`when`(f.camera).resetFocus()
                f.scanner.select(f.first)

                val capture = f.calls.async { f.scanner.capture(testConfiguration.copy(zoomRatio = 3F)) }
                f.open()

                assertFalse(capture.isCompleted)
                verify(f.camera).setZoomRatio(3F)
                verify(f.camera).resetFocus()

                focus.complete(Unit)
                capture.await()
            } finally { f.close() }
        }

        @Test
        fun `capture applies all settings before binding focus and starting analysis`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                clearInvocations(f.camera, f.first)
                val zoom = CompletableDeferred<Unit>()
                val torch = CompletableDeferred<Unit>()
                f.zoom += zoom
                doReturn(torch).`when`(f.camera).setTorch(true)
                val configure = f.calls.async {
                    f.scanner.select(f.first)
                    f.scanner.capture(testConfiguration.copy(zoomRatio = 3F, torchEnabled = true))
                }
                zoom.complete(Unit)
                verify(f.camera).setTorch(true)
                torch.complete(Unit)
                configure.await()
                inOrder(f.camera, f.first).apply {
                    verify(f.camera).setZoomRatio(3F)
                    verify(f.camera).setTorch(true)
                }
            } finally { f.close() }
        }

        @Test
        fun `point controls keep preview focus and analysis running`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                clearInvocations(f.camera, f.first)
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                val change = f.calls.async { f.scanner.setZoomRatio(3F) }
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
                zoom.complete(Unit)
                change.await()
                f.scanner.setTorch(true)
                f.scanner.setScanPeriod(250)
                f.scanner.setCropArea(fullCrop.copy(scaleWidth = 0.5))
                verify(f.camera, never()).resetFocus()
            } finally { f.close() }
        }

        @Test
        fun `capture waits for the camera adapter before applying controls`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val capture = f.capture()
                assertFalse(capture.isCompleted)
                verify(f.camera, never()).resetFocus()

                f.open()
                capture.await()

                verify(f.camera).setZoomRatio(1F)
                verify(f.camera).setTorch(false)
            } finally { f.close() }
        }

        @Test
        fun `capture borrows Activity lifecycle and uses SDK readiness in STARTED state`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                (f.host.lifecycle as LifecycleRegistry).currentState = Lifecycle.State.STARTED
                val capture = f.capture()
                assertSame(f.host.lifecycle, f.boundOwners.single().lifecycle)
                assertFalse(capture.isCompleted)
                f.open()
                capture.await()
                assertEquals(Lifecycle.State.STARTED, f.host.lifecycle.currentState)
            } finally { f.close() }
        }

        @Test
        fun `synchronous bind failure preserves primary error through failing cleanup`() = runBlocking<Unit> {
            val f = Fixture()
            val failure = IllegalStateException("binding")
            val cleanup = IllegalStateException("dispose")
            doThrow(failure).`when`(f.camera).bind(anyValue(), anyValue(), anyValue(), anyValue(), anyValue(), anyValue())
            doThrow(cleanup).`when`(f.camera).dispose()
            val result = f.capture()
            val error = runCatching { result.await() }.exceptionOrNull()
            assertEquals(failure.message, error?.message)
            assertTrue(failure.suppressed.contains(cleanup))
            assertTrue(f.scanner.isDisposed)
            f.close()
        }

        @Test
        fun `recovered OPEN permits a new capture after a temporary camera error`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val first = f.capture()
                f.availability(CameraAvailability.Closed(errorCode = 3))
                assertTrue(runCatching { first.await() }.exceptionOrNull() is PluginError.CameraError)
                f.availability(CameraAvailability.Open)
                f.capture().await()
            } finally { f.close() }
        }

        @Test
        fun `camera opening failure completes capture before readiness`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val capture = f.capture()
                f.availability(CameraAvailability.Closed(errorCode = 3))
                assertTrue(capture.isCompleted)
                val failure = runCatching { capture.await() }.exceptionOrNull()
                assertTrue(failure is PluginError.CameraError)
                f.availability(CameraAvailability.Open)
                f.capture().await()
            } finally { f.close() }
        }

        @Test
        fun `capture waits for controls before acknowledging readiness`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                val capture = f.capture()
                f.open()
                assertFalse(capture.isCompleted)
                verify(f.camera, never()).setTorch(false)
                zoom.complete(Unit)
                capture.await()
            } finally { f.close() }
        }

        @Test
        fun `recognition waits for capture settings to be confirmed`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val pendingZoom = CompletableDeferred<Unit>()
                f.zoom += pendingZoom
                val capture = f.capture()
                f.open()

                f.scanner.startScan(1000)
                f.emitFrame()

                assertFalse(capture.isCompleted)
                verify(f.analyzer, never()).analyze(anyValue(), anyValue(), anyValue())

                pendingZoom.complete(Unit)
                capture.await()
                f.emitFrame()
                f.drain()

                assertEquals(listOf(42 to BARCODES), f.results)
                verify(f.analyzer).analyze(anyValue(), anyValue(), anyValue())
            } finally { f.close() }
        }

        @Test
        fun `closing the camera during configuration cancels capture and keeps analysis stopped on reopen`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val pendingZoom = CompletableDeferred<Unit>()
                f.zoom += pendingZoom
                val capture = f.capture()
                f.open()
                f.scanner.startScan(1000)

                f.availability(CameraAvailability.Closed())

                assertTrue(pendingZoom.isCancelled)
                assertTrue(runCatching { capture.await() }.exceptionOrNull() is CancellationException)

                f.open()
                f.emitFrame()
                f.drain()

                assertTrue(f.results.isEmpty())
                verify(f.analyzer, never()).analyze(anyValue(), anyValue(), anyValue())
            } finally { f.close() }
        }

        @Test
        fun `a superseded capture cannot confirm settings for the same owner`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val pendingZoom = CompletableDeferred<Unit>()
                f.zoom += pendingZoom
                val capture = f.capture()
                f.open()

                f.scanner.setZoomRatio(2F)

                assertTrue(pendingZoom.isCancelled)
                assertTrue(runCatching { capture.await() }.exceptionOrNull() is CancellationException)

                f.scanner.startScan(1000)
                f.emitFrame()
                f.drain()

                assertTrue(f.results.isEmpty())
                verify(f.analyzer, never()).analyze(anyValue(), anyValue(), anyValue())
            } finally { f.close() }
        }


        @Test
        fun `release cancels actual SDK future and prevents remaining capture controls`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                val capture = f.capture()
                f.open()
                f.scanner.releaseCapture()
                capture.await()
                assertTrue(zoom.isCancelled)
                verify(f.camera, never()).setTorch(false)
            } finally { f.close() }
        }

        @Test
        fun `Activity detach cancels SDK control and unbinds immediately while retaining adapters`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                val capture = f.capture()
                f.open()

                f.scanner.detachActivity()
                capture.await()

                assertTrue(zoom.isCancelled)
                assertNull(f.scanner.viewId)
                assertFalse(f.scanner.isDisposed)
                verify(f.camera).unbind()
                verify(f.camera, never()).setTorch(false)
                verify(f.camera, never()).dispose()
                verify(f.analyzer, never()).dispose()
                assertTrue(f.delays.isEmpty())
                assertEquals(Lifecycle.State.RESUMED, f.host.lifecycle.currentState)
            } finally { f.close() }
        }

        @Test
        fun `next Dart capture waits for the replacement Activity binding`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val oldCapture = f.capture()
                f.scanner.detachActivity()
                oldCapture.await()
                val replacement = mock(Lifecycle::class.java)

                f.scanner.attachActivity(replacement)
                assertEquals(1, f.boundOwners.size)
                f.scanner.select(f.second)
                val capture = f.calls.async {
                    f.scanner.capture(testConfiguration.copy(zoomRatio = 4F, torchEnabled = true))
                }
                assertEquals(2, f.boundOwners.size)
                assertSame(replacement, f.boundOwners.last().lifecycle)

                assertFalse(capture.isCompleted)
                assertFalse(f.scanner.isDisposed)
                f.availability(CameraAvailability.Open)
                capture.await()

                verify(f.camera).setZoomRatio(4F)
                verify(f.camera).setTorch(true)
                assertEquals(43, f.scanner.viewId)
                verify(f.camera, never()).dispose()
            } finally { f.close() }
        }

        @Test
        fun `Activity detach forgets readiness of previously open camera`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.detachActivity()
                f.scanner.attachActivity(mock(Lifecycle::class.java))
                val capture = f.capture()
                assertEquals(2, f.boundOwners.size)
                assertFalse(capture.isCompleted)
                f.availability(CameraAvailability.Open)
                capture.await()
            } finally { f.close() }
        }

        @Test
        fun `caller cancellation also cancels its hardware future`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                val capture = f.capture()
                f.open()
                capture.cancelAndJoin()
                assertTrue(zoom.isCancelled)
            } finally { f.close() }
        }

        @Test
        fun `release keeps SDK resources until Flutter requests disposal`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.releaseCapture()
                assertTrue(f.delays.isEmpty())
                assertEquals(Lifecycle.State.RESUMED, f.host.lifecycle.currentState)
                assertFalse(f.scanner.isDisposed)
                assertTrue(f.timers.isEmpty())
                f.scanner.dispose()
                assertTrue(f.scanner.isDisposed)
                assertEquals(Lifecycle.State.RESUMED, f.host.lifecycle.currentState)
                verify(f.camera).dispose()
            } finally { f.close() }
        }

        @Test
        fun `unchanged settings are reused during camera handoff`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.releaseCapture()
                clearInvocations(f.camera)

                f.scanner.select(f.second)
                f.scanner.capture(testConfiguration)

                verify(f.camera, never()).setZoomRatio(anyFloat())
                verify(f.camera, never()).setTorch(anyBoolean())
                verify(f.camera, never()).resetFocus()
            } finally { f.close() }
        }

        @Test
        fun `changing only the torch does not reapply zoom or focus`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.releaseCapture()
                clearInvocations(f.camera)

                f.scanner.select(f.second)
                f.scanner.capture(testConfiguration.copy(torchEnabled = true))

                verify(f.camera).setTorch(true)
                verify(f.camera, never()).setZoomRatio(anyFloat())
                verify(f.camera, never()).resetFocus()
            } finally { f.close() }
        }

        @Test
        fun `a torch that turned off must be enabled again`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.setTorch(true)
                f.scanner.releaseCapture()
                f.cameraTorch = false
                clearInvocations(f.camera)

                f.scanner.select(f.second)
                f.scanner.capture(testConfiguration.copy(torchEnabled = true))

                verify(f.camera).setTorch(true)
                assertTrue(f.cameraTorch)
            } finally { f.close() }
        }

        @Test
        fun `an interrupted camera control requires all settings to be reapplied`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                val pending = CompletableDeferred<Unit>()
                f.zoom += pending
                val old = f.calls.async { runCatching { f.scanner.setZoomRatio(2F) } }
                f.scanner.releaseCapture()
                clearInvocations(f.camera)

                f.scanner.select(f.second)
                f.scanner.capture(testConfiguration)
                old.await()

                assertTrue(pending.isCancelled)
                verify(f.camera).setZoomRatio(1F)
                verify(f.camera).setTorch(false)
                verify(f.camera).resetFocus()
            } finally { f.close() }
        }

        @Test
        fun `full snapshot is applied afresh on every capture`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.select(f.second)
                f.scanner.capture(testConfiguration.copy(zoomRatio = 4F, torchEnabled = true))
                verify(f.camera).setZoomRatio(4F)
                verify(f.camera).setTorch(true)
                f.scanner.startScan(120)
                f.emitFrame()
                verify(f.analyzer).analyze(anyValue(), anyValue(), anyValue())
            } finally { f.close() }
        }

        @Test
        fun `queued barcode is dropped after release and recapture of same view`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                f.emitFrame()
                assertTrue(f.posts.isNotEmpty())
                f.scanner.releaseCapture()
                f.scanner.select(f.first)
                f.scanner.capture(testConfiguration)
                f.scanner.startScan(0)
                f.drain()
                assertTrue(f.results.isEmpty())
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `cancel and restart replace delivery subscription without changing preview`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                f.emitFrame()
                f.scanner.pauseScan()
                f.scanner.startScan(0)
                f.drain()
                assertTrue(f.results.isEmpty())
                assertEquals(42, f.scanner.viewId)
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `SDK CLOSED suppresses queued worker results`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                f.emitFrame()
                f.availability(CameraAvailability.Closed())
                f.drain()
                assertTrue(f.results.isEmpty())
            } finally { f.close() }
        }

        @Test
        fun `a failed focus reset on a live camera does not block the torch`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                doAnswer { throw PluginError.CameraError("Focus reset failed") }.`when`(f.camera).resetFocus()
                f.scanner.capture(testConfiguration.copy(torchEnabled = true))
                verify(f.camera).resetFocus()
                verify(f.camera).setTorch(true)
            } finally { f.close() }
        }

        @Test
        fun `capture reports the nearest frame rate and restores it after reopening`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                doReturn(24).`when`(f.camera).targetFps

                val changes = f.scanner.capture(testConfiguration)

                assertEquals(listOf(SettingRejection("fps", 24)), changes)
                f.availability(CameraAvailability.Closed())
                clearInvocations(f.camera)
                f.open()
                verify(f.camera).setFrameRate(24)
            } finally { f.close() }
        }

        @Test
        fun `capture collects zoom and torch failures and retains recognition`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                doReturn(1.5F).`when`(f.camera).zoomRatio
                f.zoom += CompletableDeferred<Unit>().apply { completeExceptionally(PluginError.InvalidArguments) }
                doAnswer { throw PluginError.DeviceHasNotFlash }.`when`(f.camera).setTorch(true)
                val changes = f.scanner.capture(testConfiguration.copy(zoomRatio = 3F, torchEnabled = true))
                assertEquals(listOf(
                    SettingRejection("zoomRatio", 1.5F, PluginError.InvalidArguments),
                    SettingRejection("torchEnabled", false, PluginError.DeviceHasNotFlash),
                ), changes)
                f.availability(CameraAvailability.Closed())
                clearInvocations(f.camera)
                f.open()
                verify(f.camera).setZoomRatio(1.5F)
                verify(f.camera).setTorch(false)
                f.scanner.startScan(0)
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `reopening restores the latest controls before resuming analysis`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.setFrameRate(15)
                f.scanner.setZoomRatio(2F)
                f.scanner.setTorch(true)
                f.scanner.startScan(0)
                f.availability(CameraAvailability.Closed())
                f.cameraTorch = false
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                clearInvocations(f.camera)

                f.open()
                f.emitFrame()
                f.drain()
                assertTrue(f.results.isEmpty())
                verify(f.camera).setFrameRate(15)
                verify(f.camera).setZoomRatio(2F)
                zoom.complete(Unit)
                verify(f.camera).resetFocus()
                verify(f.camera).setTorch(true)
                assertTrue(f.cameraTorch)
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `a rejected rate change keeps the nearest confirmed target when the device stops reporting it`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                doReturn(24).`when`(f.camera).targetFps
                assertEquals(SettingRejection("fps", 24), f.scanner.setFrameRate(25))
                doReturn(null).`when`(f.camera).targetFps
                doAnswer { throw PluginError.InvalidArguments }.`when`(f.camera).setFrameRate(60)

                val rejection = f.scanner.setFrameRate(60)

                assertEquals(SettingRejection("fps", 24, PluginError.InvalidArguments), rejection)
                f.availability(CameraAvailability.Closed())
                f.open()
                verify(f.camera).setFrameRate(24)
            } finally { f.close() }
        }

        @Test
        fun `restoring the actual zoom after a rejected change does not send another command`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                doReturn(1.5F).`when`(f.camera).zoomRatio
                f.zoom += CompletableDeferred<Unit>().apply { completeExceptionally(PluginError.InvalidArguments) }

                val rejection = f.scanner.setZoomRatio(3F)

                assertEquals(SettingRejection("zoomRatio", 1.5F, PluginError.InvalidArguments), rejection)
                assertNull(f.scanner.setZoomRatio(1.5F))
                verify(f.camera, never()).setZoomRatio(1.5F)
                assertNull(f.scanner.setTorch(true))
                assertTrue(f.cameraTorch)
            } finally { f.close() }
        }

        @Test
        fun `a rejected zoom does not erase the last confirmed settings on reopen`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.setZoomRatio(2F)
                f.scanner.startScan(0)
                f.zoom += CompletableDeferred<Unit>().apply { completeExceptionally(IllegalStateException("zoom")) }
                assertTrue(runCatching { f.scanner.setZoomRatio(3F) }.exceptionOrNull() is PluginError.CameraError)
                f.availability(CameraAvailability.Closed())
                clearInvocations(f.camera)

                f.open()
                verify(f.camera).setZoomRatio(2F)
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `a second interruption retains the settings until restoration succeeds`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.setTorch(true)
                f.scanner.startScan(0)
                f.availability(CameraAvailability.Closed())
                f.cameraTorch = false
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                f.open()
                f.availability(CameraAvailability.Closed())
                assertTrue(zoom.isCancelled)

                f.open()
                assertTrue(f.cameraTorch)
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `failed restoration releases the device without admitting frames`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                f.availability(CameraAvailability.Closed())
                doReturn(1.5F).`when`(f.camera).zoomRatio
                f.zoom += CompletableDeferred<Unit>().apply { completeExceptionally(IllegalStateException("zoom")) }

                f.open()
                assertTrue(f.scanner.isDisposed)
                assertTrue(f.released.single() is PluginError.CameraError)
                f.emitFrame()
                f.drain()
                assertTrue(f.results.isEmpty())
            } finally { f.close() }
        }

        @Test
        fun `a control change during restoration follows the restored snapshot`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.setTorch(true)
                f.availability(CameraAvailability.Closed())
                f.cameraTorch = false
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                f.open()
                val update = f.calls.async { f.scanner.setZoomRatio(3F) }
                assertFalse(update.isCompleted)
                zoom.complete(Unit)
                update.await()
                assertTrue(f.cameraTorch)
                verify(f.camera).setZoomRatio(3F)
            } finally { f.close() }
        }

        @Test
        fun `releasing a capture cancels restoration without reviving its scan`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                f.availability(CameraAvailability.Closed())
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                f.open()
                f.scanner.releaseCapture()
                assertTrue(zoom.isCancelled)
                f.emitFrame()
                f.drain()
                assertTrue(f.results.isEmpty())
                assertFalse(f.scanner.isDisposed)
            } finally { f.close() }
        }

        @Test
        fun `closing stops analysis and reopening cannot revive queued results`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.scanner.startScan(0)
                f.emitFrame()
                f.availability(CameraAvailability.Closed())
                f.emitFrame()
                verify(f.analyzer).analyze(anyValue(), anyValue(), anyValue())
                f.availability(CameraAvailability.Open)
                f.drain()
                assertTrue(f.results.isEmpty())
                f.emitFrame()
                f.drain()
                assertEquals(listOf(42 to BARCODES), f.results)
            } finally { f.close() }
        }

        @Test
        fun `startup failure releases hardware but not borrowed view`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val capture = f.capture()
                val failure = IllegalStateException("bind")
                f.failed(failure)
                // Await may copy ordinary exceptions to recover coroutine stack frames.
                val reported = runCatching { capture.await() }.exceptionOrNull()
                assertEquals(failure.javaClass, reported?.javaClass)
                assertEquals(failure.message, reported?.message)
                assertTrue(f.scanner.isDisposed)
                verify(f.camera).dispose()
                assertEquals(listOf(failure), f.released)
            } finally { f.close() }
        }

        @Test
        fun `cleanup failure does not skip terminal notification or view detachment`() = runBlocking<Unit> {
            val f = Fixture()
            f.activate()
            val failure = IllegalStateException("dispose")
            doThrow(failure).`when`(f.camera).dispose()
            assertSame(failure, runCatching { f.scanner.dispose() }.exceptionOrNull())
            assertTrue(f.scanner.isDisposed)
            assertFalse(f.scannerScope.isActive)
            assertNull(f.scanner.viewId)
            assertEquals(1, f.released.size)
            f.scanner.dispose()
            verify(f.camera).dispose()
            f.close()
        }

        @Test
        fun `camera failure carries its cause and current view address`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.zoom += CompletableDeferred<Unit>().apply { completeExceptionally(IllegalStateException("zoom")) }
                val error = runCatching { f.scanner.setZoomRatio(2F) }.exceptionOrNull()
                assertTrue(error is PluginError.CameraError)
                error as PluginError.CameraError
                assertEquals("zoom", error.cause?.message)
                assertEquals(42, error.viewId)
            } finally { f.close() }
        }

        @Test
        fun `camera failure preserves its local description and original native cause`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                val cause = IllegalStateException("Device disconnected")
                val failure = PluginError.CameraError("Failed to set camera zoom ratio to 2.0", cause = cause)
                f.zoom += CompletableDeferred<Unit>().apply { completeExceptionally(failure) }

                val error = runCatching { f.scanner.setZoomRatio(2F) }.exceptionOrNull() as PluginError.CameraError

                assertEquals(failure.message, error.message)
                assertSame(cause, error.cause)
                assertEquals(42, error.viewId)
            } finally { f.close() }
        }

        @Test
        fun `controls before camera readiness identify the selected consumer`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.scanner.select(f.first)

                val error = runCatching { f.scanner.setZoomRatio(2F) }.exceptionOrNull() as PluginError.CameraError

                assertEquals("Camera is not ready", error.message)
                assertEquals(42, error.viewId)
                verify(f.camera, never()).setZoomRatio(anyFloat())
            } finally { f.close() }
        }

        @Test
        fun `native focus does not cancel an outstanding Dart control`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                val pending = CompletableDeferred<Unit>()
                f.zoom += pending
                val command = f.calls.async { f.scanner.setZoomRatio(2F) }
                f.scanner.focus(100, 0F, 0F)
                assertFalse(pending.isCancelled)
                verify(f.camera, never()).focus(anyLong(), anyFloat(), anyFloat())
                pending.complete(Unit)
                command.await()
            } finally { f.close() }
        }

        @Test
        fun `new focus gesture supersedes a pending gesture without restarting preview`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                clearInvocations(f.camera)
                val pending = CompletableDeferred<Unit>()
                doReturn(pending, CompletableDeferred(Unit)).`when`(f.camera).focus(anyLong(), anyFloat(), anyFloat())
                f.scanner.focus(500L, 10F, 20F)
                f.scanner.focus(500L, 30F, 40F)
                assertTrue(pending.isCancelled)
                verify(f.camera).focus(500L, 30F, 40F)
                verify(f.camera, never()).resetFocus()
                verify(f.camera, never()).setZoomRatio(anyFloat())
                verify(f.camera, never()).setTorch(anyBoolean())
            } finally { f.close() }
        }

        @Test
        fun `release during SDK call cancels the returned future before admitting another control`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                val pending = CompletableDeferred<Unit>()
                doAnswer {
                    f.scanner.releaseCapture()
                    pending
                }.`when`(f.camera).setZoomRatio(anyFloat())
                val capture = f.capture()
                f.open()
                capture.await()
                assertTrue(pending.isCancelled)
                verify(f.camera, never()).setTorch(false)
            } finally { f.close() }
        }

        @Test
        fun `SDK completion from worker thread preserves original control failure`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                val pending = CompletableDeferred<Unit>()
                val failure = IllegalStateException("SDK failure")
                f.zoom += pending
                val result = f.calls.async { runCatching { f.scanner.setZoomRatio(2F) }.exceptionOrNull() }
                withContext(Dispatchers.Default) { pending.completeExceptionally(failure) }
                val error = result.await() as PluginError.CameraError
                assertSame(failure, error.cause)
                assertEquals(42, error.viewId)
            } finally { f.close() }
        }

        @Test
        fun `SDK cancellation is a control error when the caller is still active`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                f.zoom += CompletableDeferred<Unit>().apply { cancel() }
                val error = runCatching { f.scanner.setZoomRatio(2F) }.exceptionOrNull()
                assertTrue(error is PluginError.CameraError)
                assertTrue((error as PluginError.CameraError).cause is CancellationException)
            } finally { f.close() }
        }

        @Test
        fun `focus uses current preview dimensions and offsets`() = runBlocking<Unit> {
            val f = Fixture()
            try {
                f.activate()
                val preview = f.first.size
                doReturn(100).`when`(preview).width
                doReturn(200).`when`(preview).height
                doReturn(CompletableDeferred(Unit)).`when`(f.camera).focus(anyLong(), anyFloat(), anyFloat())

                f.scanner.focus(3000L, 12F, -34F)
                verify(f.camera).focus(3000L, 62F, 66F)

                doReturn(101).`when`(preview).width
                doReturn(205).`when`(preview).height
                f.scanner.focus(3000L, 12F, -34F)
                verify(f.camera).focus(3000L, 62.5F, 68.5F)
            } finally { f.close() }
        }

        @Test
        fun `release cancels a focus gesture before its SDK dispatch`() = runBlocking<Unit> {
            val queued = ArrayDeque<Runnable>()
            var deferDispatch = false
            val dispatcher = object : CoroutineDispatcher() {
                override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) {
                    if (deferDispatch) queued += block else block.run()
                }
            }
            val f = Fixture(dispatcher)
            try {
                f.activate()
                deferDispatch = true
                f.scanner.focus(1000L, 0F, 0F)
                f.scanner.releaseCapture()
                f.scanner.select(f.second)
                while (queued.isNotEmpty()) queued.removeFirst().run()
                verify(f.camera, never()).focus(anyLong(), anyFloat(), anyFloat())
                assertEquals(43, f.scanner.viewId)
            } finally { f.close() }
        }

        @Test
        fun `queued focus cannot cancel a Dart control admitted before the gesture runs`() = runBlocking<Unit> {
            val queued = ArrayDeque<Runnable>()
            var deferDispatch = false
            val dispatcher = object : CoroutineDispatcher() {
                override fun dispatch(context: kotlin.coroutines.CoroutineContext, block: Runnable) {
                    if (deferDispatch) queued += block else block.run()
                }
            }
            val f = Fixture(dispatcher)
            try {
                f.activate()
                deferDispatch = true
                f.scanner.focus(1000L, 0F, 0F)
                val zoom = CompletableDeferred<Unit>()
                f.zoom += zoom
                val control = f.calls.async { f.scanner.setZoomRatio(2F) }
                while (queued.isNotEmpty()) queued.removeFirst().run()

                verify(f.camera, never()).focus(anyLong(), anyFloat(), anyFloat())
                assertFalse(zoom.isCancelled)
                assertFalse(control.isCompleted)
                zoom.complete(Unit)
                while (queued.isNotEmpty()) queued.removeFirst().run()
                control.await()
            } finally { f.close() }
        }

        private class Fixture(dispatcher: CoroutineDispatcher = Dispatchers.Unconfined) {
            val scannerScope = CoroutineScope(SupervisorJob() + dispatcher)
            val camera = mock(Camera::class.java)
            val analyzer = mock(ImageBarcodeAnalyzer::class.java)
            val host = object : LifecycleOwner {
                override val lifecycle = LifecycleRegistry.createUnsafe(this).apply {
                    currentState = Lifecycle.State.RESUMED
                }
            }
            val boundOwners = mutableListOf<LifecycleOwner>()
            val handler = mock(Handler::class.java)
            val first = view(42)
            val second = view(43)
            val calls = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
            val posts = ArrayDeque<Runnable>()
            val timers = mutableListOf<Runnable>()
            val delays = mutableListOf<Long>()
            val zoom = ArrayDeque<Deferred<Unit>>()
            val results = mutableListOf<Pair<Int, List<Barcode>>>()
            val released = mutableListOf<Throwable>()
            var onFrame: OnCameraFrame? = null
            lateinit var availability: (CameraAvailability) -> Unit
            lateinit var failed: (Exception) -> Unit
            lateinit var previewReady: () -> Unit
            val scanner: Scanner
            private var readiness = CompletableDeferred<Unit>()
            var cameraTorch = false
            private var cameraReady = false
            private var bound = false

            init {
                doAnswer { posts += it.getArgument<Runnable>(0); true }.`when`(handler).post(anyValue())
                doAnswer {
                    timers += it.getArgument<Runnable>(0); delays += it.getArgument<Long>(1); true
                }.`when`(handler).postDelayed(anyValue(), anyLong())
                doAnswer { timers.remove(it.getArgument<Runnable>(0)); null }.`when`(handler).removeCallbacks(anyValue())
                doReturn(CompletableDeferred(Unit)).`when`(camera).setFrameRate(org.mockito.ArgumentMatchers.anyInt())
                doReturn(CompletableDeferred(Unit)).`when`(camera).resetFocus()
                doAnswer { cameraTorch }.`when`(camera).torchEnabled
                doAnswer { cameraTorch = it.getArgument(0); CompletableDeferred(Unit) }.`when`(camera).setTorch(anyBoolean())
                doAnswer { zoom.removeFirstOrNull() ?: CompletableDeferred(Unit) }.`when`(camera).setZoomRatio(anyFloat())
                doAnswer { cameraReady }.`when`(camera).isReady
                doAnswer {
                    bound = false
                    cameraReady = false
                    readiness.cancel()
                    readiness = CompletableDeferred<Unit>()
                    null
                }.`when`(camera).unbind()
                doAnswer { onFrame = it.getArgument(0); null }.`when`(camera).setFrameReceiver(org.mockito.ArgumentMatchers.any())
                doAnswer {
                    if (!bound) {
                        bound = true
                        boundOwners += it.getArgument<LifecycleOwner>(0)
                        val notify = it.getArgument<OnCameraAvailabilityChanged>(2)
                        availability = { state ->
                            cameraReady = state == CameraAvailability.Open
                            if (readiness.isCompleted && !cameraReady || readiness.isCancelled) readiness = CompletableDeferred()
                            if (cameraReady) readiness.complete(Unit)
                            else if (state is CameraAvailability.Closed && state.errorCode != null)
                                readiness.completeExceptionally(PluginError.CameraError("Camera failed to open",
                                    cause = state.cause, cameraStateErrorCode = state.errorCode))
                            notify(state)
                        }
                        failed = it.getArgument(3)
                    }
                    readiness
                }.`when`(camera).bind(anyValue(), anyValue(), anyValue(), anyValue(), anyValue(), anyValue())
                doReturn(BARCODES).`when`(analyzer).analyze(anyValue(), anyValue(), anyValue())

                scanner = Scanner(camera, analyzer, handler, { _, cause -> released += cause },
                    { id, barcode -> results += id to barcode }, scannerScope)
                scanner.attachActivity(host.lifecycle)
            }

            fun capture(): Deferred<Unit> {
                scanner.select(first)
                return calls.async { scanner.capture(testConfiguration) }
            }

            suspend fun activate() {
                val capture = capture()
                open()
                capture.await()
            }

            fun emitFrame() {
                val frame = mock(CameraFrame::class.java)
                doReturn(Rect(0, 0, 100, 100)).`when`(frame).cropRect
                onFrame?.invoke(frame)
            }
            fun open() { availability(CameraAvailability.Open) }
            fun drain() { while (posts.isNotEmpty()) posts.removeFirst().run() }
            fun close() { scanner.dispose(); calls.cancel() }

            private fun view(id: Int) = mock(ScannerConsumer::class.java).also {
                doReturn(id).`when`(it).viewId
                doReturn(mock(android.util.Size::class.java)).`when`(it).size
            }
        }

        private companion object {
            val BARCODES = listOf(Barcode("value", "value", 1, 1))
            fun <T> anyValue(): T = any<T>()
        }
    }

    @RunWith(RobolectricTestRunner::class)
    @Config(sdk = [34])
    class IdleShutdown {
        @Test fun `release preserves resources beyond the former native grace period`() {
            val camera = mock(Camera::class.java)
            val analyzer = mock(ImageBarcodeAnalyzer::class.java)
            val scanner = Scanner(camera, analyzer, Handler(Looper.getMainLooper()), { _, _ -> })
            scanner.select(ScannerConsumer(42, mock(android.util.Size::class.java)))
            scanner.releaseCapture()
            scanner.releaseCapture()
            shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1))
            assertNull(scanner.viewId)
            assertFalse(scanner.isDisposed)
            verify(camera, never()).unbind()
            verify(camera, never()).dispose()
            verify(analyzer, never()).dispose()
            scanner.dispose()
            verify(camera).dispose()
            verify(analyzer).dispose()
        }
        @Test fun `disabling both consumers drops the preview without disposing the scanner`() {
            val camera = mock(Camera::class.java)
            val scanner = scannerForTest(camera, mock(ImageBarcodeAnalyzer::class.java))
            scanner.pauseCamera(retainPreview = false)
            verify(camera).unbind()
            verify(camera).discardPreview()
            verify(camera, never()).dispose()
            scanner.dispose()
        }

        @Test fun `manual pause unbinds immediately without destroying the texture owner`() {
            val camera = mock(Camera::class.java)
            val scanner = Scanner(camera, mock(ImageBarcodeAnalyzer::class.java), Handler(Looper.getMainLooper()), { _, _ -> })
            scanner.select(ScannerConsumer(42, mock(android.util.Size::class.java)))
            scanner.pauseCamera(retainPreview = true)
            verify(camera).unbind()
            verify(camera, never()).discardPreview()
            verify(camera, never()).dispose()
            assertNull(scanner.viewId)
            scanner.dispose()
        }
    }

    class Lifetime {
        @Test
        fun `disposal releases each component only once`() = withScanner { f ->
            f.scanner.dispose()
            f.scanner.dispose()

            verify(f.camera).dispose()
            verify(f.analyzer).dispose()
            assertTrue(f.executor.isShutdown)
        }

        @Test
        fun `camera cleanup failure does not skip executor or analyzer cleanup`() = withScanner { f ->
            val failure = IllegalStateException("Camera cleanup failed")
            doThrow(failure).`when`(f.camera).dispose()

            assertSame(failure, runCatching { f.scanner.dispose() }.exceptionOrNull())
            assertTrue(f.executor.isShutdown)
            verify(f.analyzer).dispose()
            f.scanner.dispose()
            verify(f.camera).dispose()
        }

        @Test
        fun `cleanup preserves the first failure and suppresses the later failure`() = withScanner { f ->
            val first = IllegalStateException("Camera cleanup failed")
            val second = IllegalStateException("Analyzer cleanup failed")
            doThrow(first).`when`(f.camera).dispose()
            doThrow(second).`when`(f.analyzer).dispose()

            val error = runCatching { f.scanner.dispose() }.exceptionOrNull()

            assertSame(first, error)
            assertEquals(listOf(second), first.suppressed.toList())
            assertTrue(f.executor.isShutdown)
        }

        @Test
        fun `released scanner rejects camera restart and new subscriptions`() = withScanner { f ->
            f.scanner.dispose()

            assertTrue(runCatching { f.startCamera() }.exceptionOrNull() is IllegalStateException)
            assertSame(PluginError.CameraSessionDisposed,
                runCatching { f.scanner.subscribeToScanResults {} }.exceptionOrNull())
            assertEquals(1, f.bindCount)
        }

        @Test
        fun `released scanner cannot resume analysis of already queued frames`() = withScanner { f ->
            f.scanner.dispose()
            f.scanner.startScan(0)
            f.scanner.startScan(0)

            f.emitFrame()

            verify(f.analyzer, never()).analyze(equalTo(f.frame), equalTo(BOUNDS), anyValue())
        }

        @Test
        fun `pause and resume inside first callback suppress remaining old-run deliveries`() = withScanner { f ->
            val received = mutableListOf<String>()
            f.scanner.subscribeToScanResults {
                received += "first"
                f.scanner.pauseScan()
                f.scanner.startScan(0)
            }
            f.scanner.subscribeToScanResults { received += "second" }

            f.emitFrame()

            assertEquals(listOf("first"), received)
        }

        @Test
        fun `disposal inside first callback suppresses remaining deliveries`() = withScanner { f ->
            val received = mutableListOf<String>()
            f.scanner.subscribeToScanResults {
                received += "first"
                f.scanner.dispose()
            }
            f.scanner.subscribeToScanResults { received += "second" }

            f.emitFrame()

            assertEquals(listOf("first"), received)
        }

        @Test
        fun `cancelling a later listener inside a callback skips it in the current result`() = withScanner { f ->
            val received = mutableListOf<String>()
            lateinit var second: ScanResultSubscription
            f.scanner.subscribeToScanResults {
                received += "first"
                second.cancel()
            }
            second = f.scanner.subscribeToScanResults { received += "second" }

            f.emitFrame()

            assertEquals(listOf("first"), received)
        }

        @Test
        fun `repeated camera starts reuse the owned serial executor`() = withScanner { f ->
            val executor = f.executor

            f.startCamera()

            assertSame(executor, f.executor)
            assertEquals(2, f.bindCount)
        }

        @Test
        fun `cleanup tolerates the same exception from multiple resources`() = withScanner { f ->
            val failure = IllegalStateException("Shared cleanup error")
            doThrow(failure).`when`(f.camera).dispose()
            doThrow(failure).`when`(f.analyzer).dispose()

            assertSame(failure, runCatching { f.scanner.dispose() }.exceptionOrNull())
            assertTrue(failure.suppressed.isEmpty())
            assertTrue(f.executor.isShutdown)
        }

        @Test
        fun `camera cleanup can reenter disposal without releasing anything twice`() = withScanner { f ->
            doAnswer { f.scanner.dispose() }.`when`(f.camera).dispose()

            f.scanner.dispose()

            verify(f.camera).dispose()
            verify(f.analyzer).dispose()
        }

        @Test
        fun `analyzer cleanup failure leaves the scanner terminal`() = withScanner { f ->
            val failure = IllegalStateException("Analyzer cleanup failed")
            doThrow(failure).`when`(f.analyzer).dispose()

            assertSame(failure, runCatching { f.scanner.dispose() }.exceptionOrNull())
            f.scanner.dispose()

            verify(f.analyzer).dispose()
            assertTrue(f.executor.isShutdown)
        }

        @Test
        fun `disposal rejects an in-flight result without waiting for recognition`() = withScanner { f ->
            val started = CountDownLatch(1)
            val finish = CountDownLatch(1)
            val executor = Executors.newSingleThreadExecutor()
            var deliveries = 0
            f.scanner.subscribeToScanResults { deliveries++ }
            doAnswer {
                started.countDown()
                assertTrue(finish.await(1, TimeUnit.SECONDS))
                BARCODES
            }.`when`(f.analyzer).analyze(equalTo(f.frame), equalTo(BOUNDS), anyValue())
            try {
                val work = executor.submit { f.emitFrame() }
                assertTrue(started.await(1, TimeUnit.SECONDS))

                f.scanner.dispose()
                finish.countDown()
                work.get(1, TimeUnit.SECONDS)

                assertEquals(0, deliveries)
            } finally {
                finish.countDown()
                executor.shutdownNow()
            }
        }

        private fun withScanner(block: (Fixture) -> Unit) {
            val fixture = Fixture()
            try {
                block(fixture)
            } finally {
                runCatching { fixture.scanner.dispose() }
                fixture.executor.shutdownNow()
            }
        }

        private class Fixture {
            val camera = mock(Camera::class.java)
            val analyzer = mock(ImageBarcodeAnalyzer::class.java)
            val frame = mock(CameraFrame::class.java)
            val view = mock(ScannerConsumer::class.java)
            lateinit var scanner: Scanner
            lateinit var executor: ExecutorService
            var onFrame: OnCameraFrame? = null
            var bindCount = 0

            init {
                doReturn(kotlinx.coroutines.CompletableDeferred(Unit)).`when`(camera).resetFocus()
                doReturn(kotlinx.coroutines.CompletableDeferred(Unit)).`when`(camera).setZoomRatio(org.mockito.ArgumentMatchers.anyFloat())
                doReturn(kotlinx.coroutines.CompletableDeferred(Unit)).`when`(camera).setTorch(org.mockito.ArgumentMatchers.anyBoolean())
                scanner = scannerForTest(camera, analyzer, view)
                doReturn(BOUNDS).`when`(frame).cropRect
                doReturn(BARCODES).`when`(analyzer).analyze(equalTo(frame), equalTo(BOUNDS), anyValue())
                doAnswer { onFrame = it.getArgument(0); null }.`when`(camera).setFrameReceiver(org.mockito.ArgumentMatchers.any())
                doAnswer {
                    bindCount++
                    executor = it.getArgument(1)
                    doReturn(true).`when`(camera).isReady
                    it.getArgument<com.dns_technologies.mlkit_scanner.scanner.components.camera.OnCameraAvailabilityChanged>(2)(
                        com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraAvailability.Open)
                    CompletableDeferred(Unit)
                }.`when`(camera).bind(anyValue(), anyValue(), anyValue(), anyValue(), anyValue(), anyValue())
                startCamera()
                scanner.startScan(0)
            }

            fun startCamera() { scanner.select(view); scanner.captureForTest() }
            fun emitFrame() = onFrame?.invoke(frame)
        }

        private companion object {
            val BOUNDS = Rect(0, 0, 100, 100)
            val BARCODES = listOf(Barcode("value", "value", 1, 1))
            fun <T> anyValue(): T = any<T>()
            fun <T> equalTo(value: T): T = eq(value) ?: value
        }
    }

    class Ownership {
        @Test fun `scanner owns preview publications and rejects them after disposal`() {
            val camera = mock(Camera::class.java)
            val analyzer = mock(ImageBarcodeAnalyzer::class.java)
            val disposal = CompletableDeferred<Unit>()
            doReturn(disposal).`when`(camera).disposal
            lateinit var publish: (CameraPreviewDescription?) -> Unit
            doAnswer { publish = it.getArgument(0); null }.`when`(camera).onPreviewChanged = anyValue()
            val descriptions = mutableListOf<CameraPreviewDescription?>()
            val scanner = Scanner(camera, analyzer, mock(Handler::class.java), { _, _ -> },
                scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
                onPreviewChanged = { _, description -> descriptions += description })

            val preview = CameraPreviewDescription(
                textureId = 7, width = 1280, height = 720, rotationDegrees = 90,
                mirrored = false, state = CameraPreviewState.Streaming,
                cropRect = Rect(0, 0, 1280, 720),
            )
            publish(preview)
            scanner.dispose()
            publish(preview.copy(textureId = 9))

            assertEquals(listOf(preview), descriptions)
            verify(camera).dispose()
            verify(analyzer).dispose()
            assertFalse(scanner.disposal.isCompleted)
            disposal.complete(Unit)
            assertTrue(scanner.disposal.isCompleted)
        }

        @Test fun `scanner factory owns cleanup when analyzer creation fails`() {
            val camera = mock(Camera::class.java)
            val failure = IllegalStateException("Cannot create analyzer")
            val cleanup = IllegalStateException("Camera cleanup failed")
            doThrow(cleanup).`when`(camera).dispose()

            val error = runCatching {
                Scanner.create({ camera }, { throw failure }, mock(Handler::class.java),
                    { _, _ -> }, { _, _ -> }, { _, _ -> })
            }.exceptionOrNull()

            assertSame(failure, error)
            assertEquals(listOf(cleanup), failure.suppressed.toList())
            verify(camera).dispose()
        }

        private fun <T> anyValue(): T = any<T>()
    }
}
