package com.dns_technologies.mlkit_scanner.scanner.models

import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireFiniteDouble

/**
 * Defines the recognized area inside the scanner camera preview.
 *
 * @property scaleWidth Recognition area width as a fraction of the preview width.
 * @property scaleHeight Recognition area height as a fraction of the preview height.
 * @property centerOffsetX Horizontal center offset relative to the preview center.
 * @property centerOffsetY Vertical center offset relative to the preview center.
 */
data class RecognizeVisorCropRect(
    val scaleWidth: Double,
    val scaleHeight: Double,
    val centerOffsetX: Double,
    val centerOffsetY: Double,
) {
    companion object {
        /** Decodes the complete normalized recognition area. */
        internal fun fromMap(arguments: Map<*, *>): RecognizeVisorCropRect = RecognizeVisorCropRect(
            scaleWidth = arguments.requireFiniteDouble("scaleWidth"),
            scaleHeight = arguments.requireFiniteDouble("scaleHeight"),
            centerOffsetX = arguments.requireFiniteDouble("offsetX"),
            centerOffsetY = arguments.requireFiniteDouble("offsetY"),
        )
    }
}
