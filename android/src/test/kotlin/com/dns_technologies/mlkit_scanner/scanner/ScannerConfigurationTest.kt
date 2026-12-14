package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testCamera
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

internal class ScannerConfigurationTest {
    private val arguments = mapOf("camera" to testCamera.toMap(), "zoomRatio" to 1.0, "torchEnabled" to false,
        "cropRect" to null)

    @Test
    fun `camera settings parse without Dart recognition preferences`() {
        assertEquals(ScannerConfiguration(camera = testCamera), ScannerConfiguration.from(arguments))
    }

    @Test
    fun `capture keeps the selected camera identity`() {
        val camera = CameraSelection(CameraSelection.BACK, "3")
        assertEquals(mapOf("id" to "3", "position" to 1, "type" to 6), camera.toMap())
        assertEquals(camera, ScannerConfiguration.from(arguments + ("camera" to camera.toMap())).camera)
    }

    @Test
    fun `capture decodes a combination of barcode formats`() {
        val formats = 256 or 32
        assertEquals(formats, ScannerConfiguration.from(arguments + ("barcodeFormats" to formats)).barcodeFormats)
    }

    @Test
    fun `required fields cannot be omitted`() {
        for (key in listOf("camera", "zoomRatio", "torchEnabled")) {
            assertSame(PluginError.InvalidArguments, runCatching {
                ScannerConfiguration.from(arguments - key)
            }.exceptionOrNull())
        }
    }

    @Test
    fun `malformed fields cannot be decoded`() {
        for ((key, value) in listOf(
            "zoomRatio" to true, "zoomRatio" to Double.NaN, "zoomRatio" to Double.MIN_VALUE,
            "torchEnabled" to 1, "cropRect" to mapOf("scaleWidth" to "bad"),
            "camera" to null, "camera" to mapOf("position" to 1, "id" to ""),
            "barcodeFormats" to -1, "barcodeFormats" to 8192, "barcodeFormats" to 1.5,
        )) {
            assertSame(PluginError.InvalidArguments, runCatching {
                ScannerConfiguration.from(arguments + (key to value))
            }.exceptionOrNull())
        }
    }

    @Test
    fun `decoding leaves application ranges to Dart`() {
        val decoded = ScannerConfiguration.from(arguments + mapOf(
            "zoomRatio" to 0.0, "cropRect" to mapOf("scaleWidth" to -1.0),
        ))
        assertEquals(0F, decoded.zoomRatio)
        assertEquals(-1.0, decoded.cropArea?.scaleWidth)
    }
}
