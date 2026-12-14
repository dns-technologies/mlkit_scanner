package com.dns_technologies.mlkit_scanner.scanner

import android.os.Handler
import androidx.lifecycle.Lifecycle
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Camera
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import org.mockito.Mockito.doReturn
import org.mockito.Mockito.mock

/** Construction and activation of scanners for synchronous tests. */
internal object ScannerTestSupport {
    /** Explicit rear camera shared by capture fixtures. */
    val testCamera = CameraSelection(CameraSelection.BACK, "0")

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
        capture(ScannerConfiguration(camera = testCamera))
    }
}
