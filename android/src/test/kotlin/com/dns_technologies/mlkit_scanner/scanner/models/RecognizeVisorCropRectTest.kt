package com.dns_technologies.mlkit_scanner.scanner.models

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.ScannerTestSupport.cropArguments
import org.junit.Assert.assertSame
import org.junit.Test

internal class RecognizeVisorCropRectTest {
    @Test
    fun `map factory requires all crop components`() {
        for (key in cropArguments.keys) {
            assertSame(PluginError.InvalidArguments, runCatching {
                RecognizeVisorCropRect.fromMap(cropArguments - key)
            }.exceptionOrNull())
        }
    }

    @Test
    fun `map factory rejects invalid components`() {
        listOf(
            mapOf("scaleWidth" to true),
            mapOf("scaleHeight" to Double.POSITIVE_INFINITY),
            mapOf("offsetX" to Double.NaN),
            mapOf("offsetY" to Double.NEGATIVE_INFINITY),
            mapOf("scaleWidth" to "0.5"),
        ).forEach { arguments ->
            assertSame(
                PluginError.InvalidArguments,
                runCatching { RecognizeVisorCropRect.fromMap(cropArguments + arguments) }.exceptionOrNull(),
            )
        }
    }
}
