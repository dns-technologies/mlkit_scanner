package com.dns_technologies.mlkit_scanner.scanner

import android.os.Handler
import androidx.lifecycle.Lifecycle
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Camera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraStreamOptions
import com.dns_technologies.mlkit_scanner.scanner.models.RecognizeVisorCropRect
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import org.mockito.Mockito.doReturn
import org.mockito.Mockito.mock

/** Construction and activation of scanners for synchronous tests. */
internal object ScannerTestSupport {
    /** Explicit rear camera shared by capture fixtures. */
    val testCamera = CameraSelection(CameraSelection.BACK, "0", isLogical = false)

    /** Full viewport for captures without a custom visor. */
    val fullCrop = RecognizeVisorCropRect(1.0, 1.0, 0.0, 0.0)

    /** Complete capture shared by the native scanner tests. */
    val testConfiguration = ScannerConfiguration(
        zoomRatio = 1F, torchEnabled = false, cropArea = fullCrop, barcodeFormats = 0,
        camera = testCamera, stream = CameraStreamOptions(1280, 720, 30, previewEnabled = true),
    )

    /** Complete normalized crop in channel coordinates. */
    val cropArguments = mapOf("scaleWidth" to 1.0, "scaleHeight" to 1.0, "offsetX" to 0.0, "offsetY" to 0.0)

    /** Channel payload corresponding to [testConfiguration]. */
    val captureArguments = mapOf(
        "camera" to testCamera.toMap(), "zoomRatio" to 1.0, "torchEnabled" to false,
        "cropRect" to cropArguments, "barcodeFormats" to 0, "fps" to 30,
        "resolution" to mapOf("width" to 1280, "height" to 720), "previewEnabled" to true,
    )

    /** Real scanner with a ready preview and synchronous main dispatcher for frame/lifetime tests. */
    fun scannerForTest(
        camera: Camera,
        analyzer: ImageBarcodeAnalyzer,
        view: ScannerConsumer = mock(ScannerConsumer::class.java),
    ): Scanner {
        doReturn(42).`when`(view).viewId
        doReturn(mock(android.util.Size::class.java)).`when`(view).size
        return Scanner(camera, analyzer, mock(Handler::class.java), { _, _ -> },
            scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)).apply {
            select(view)
            attachActivity(mock(Lifecycle::class.java))
        }
    }

    /** Activates a selected test consumer with default controls. */
    fun Scanner.captureForTest() = runBlocking {
        capture(testConfiguration)
    }
}
