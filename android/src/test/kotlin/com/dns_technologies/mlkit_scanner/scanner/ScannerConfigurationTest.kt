package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.captureArguments
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.cropArguments
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testCamera
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.testConfiguration
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

internal class ScannerConfigurationTest {
    @Test
    fun `camera settings parse without Dart recognition preferences`() {
        assertEquals(testConfiguration, ScannerConfiguration.from(captureArguments))
    }

    @Test
    fun `capture parses settings for analysis without preview`() {
        val stream = ScannerConfiguration.from(captureArguments + mapOf(
            "resolution" to mapOf("width" to 960, "height" to 540), "fps" to 15, "previewEnabled" to false,
        )).stream
        assertEquals(960, stream.width)
        assertEquals(540, stream.height)
        assertEquals(15, stream.fps)
        assertEquals(false, stream.previewEnabled)
    }

    @Test
    fun `capture keeps the selected camera identity`() {
        val camera = CameraSelection(CameraSelection.BACK, "3", isLogical = false)
        assertEquals(mapOf("id" to "3", "position" to 1, "type" to 6, "isLogical" to false), camera.toMap())
        assertEquals(camera, ScannerConfiguration.from(captureArguments + ("camera" to camera.toMap())).camera)
    }

    @Test
    fun `capture decodes a combination of barcode formats`() {
        val formats = 256 or 32
        assertEquals(formats, ScannerConfiguration.from(captureArguments + ("barcodeFormats" to formats)).barcodeFormats)
    }

    @Test
    fun `required fields cannot be omitted`() {
        for (key in captureArguments.keys) {
            assertSame(PluginError.InvalidArguments, runCatching {
                ScannerConfiguration.from(captureArguments - key)
            }.exceptionOrNull())
            assertSame(PluginError.InvalidArguments, runCatching {
                ScannerConfiguration.from(captureArguments + (key to null))
            }.exceptionOrNull())
        }
        assertSame(PluginError.InvalidArguments, runCatching {
            ScannerConfiguration.from(captureArguments + ("camera" to (testCamera.toMap() - "isLogical")))
        }.exceptionOrNull())
    }

    @Test
    fun `malformed fields cannot be decoded`() {
        for ((key, value) in listOf(
            "zoomRatio" to true, "zoomRatio" to Double.NaN, "zoomRatio" to Double.MIN_VALUE,
            "torchEnabled" to 1, "cropRect" to mapOf("scaleWidth" to "bad"),
            "camera" to null, "camera" to mapOf("position" to 1, "id" to ""),
            "barcodeFormats" to -1, "barcodeFormats" to 8192, "barcodeFormats" to 1.5,
            "fps" to null, "fps" to 0, "fps" to 1.5, "previewEnabled" to 1,
            "resolution" to mapOf("width" to -1, "height" to 540), "resolution" to mapOf("width" to 960),
        )) {
            assertSame(PluginError.InvalidArguments, runCatching {
                ScannerConfiguration.from(captureArguments + (key to value))
            }.exceptionOrNull())
        }
    }

    @Test
    fun `decoding leaves application ranges to Dart`() {
        val decoded = ScannerConfiguration.from(captureArguments + mapOf(
            "zoomRatio" to 0.0, "cropRect" to (cropArguments + ("scaleWidth" to -1.0)),
        ))
        assertEquals(0F, decoded.zoomRatio)
        assertEquals(-1.0, decoded.cropArea.scaleWidth, 0.0)
    }
}
