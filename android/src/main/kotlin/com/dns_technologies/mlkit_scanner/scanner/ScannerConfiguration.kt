package com.dns_technologies.mlkit_scanner.scanner

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import com.dns_technologies.mlkit_scanner.scanner.models.RecognizeVisorCropRect
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.optionalMap
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireBoolean
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireFiniteFloat
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireInt
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireMap

/** Camera settings to apply when activating a capture. */
internal data class ScannerConfiguration(
    /** Absolute zoom ratio to apply when capture starts. */
    val zoomRatio: Float = 1F,
    /** Desired torch state for this capture snapshot. */
    val torchEnabled: Boolean = false,
    /** Optional recognition region expressed relative to the preview viewport. */
    val cropArea: RecognizeVisorCropRect? = null,
    /** Bit mask of the 13 supported formats, or zero to recognize all formats. */
    val barcodeFormats: Int = 0,
    /** Selected camera or physical lens for this capture. */
    val camera: CameraSelection,
) {
    companion object {
        /** Decodes camera settings from a capture argument map. */
        fun from(arguments: Any?): ScannerConfiguration {
            val values = arguments.requireMap()
            val formats = if ("barcodeFormats" in values) values.requireInt("barcodeFormats") else 0
            if (formats !in 0..0x1FFF) throw PluginError.InvalidArguments
            return ScannerConfiguration(
                zoomRatio = values.requireFiniteFloat("zoomRatio"),
                torchEnabled = values.requireBoolean("torchEnabled"),
                cropArea = values.optionalMap("cropRect")?.let(RecognizeVisorCropRect::fromMap),
                barcodeFormats = formats,
                camera = CameraSelection.from(values.requireMap("camera")),
            )
        }
    }
}
