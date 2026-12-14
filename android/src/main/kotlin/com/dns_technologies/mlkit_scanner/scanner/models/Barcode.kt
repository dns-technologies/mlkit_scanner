package com.dns_technologies.mlkit_scanner.scanner.models

/**
 * Recognized barcode contents and classification codes.
 *
 * @property rawValue Value as it was encoded in the barcode.
 * @property displayValue User-friendly representation of the barcode value, when available.
 * @property format Stable barcode format code.
 * @property valueType Stable barcode content type code.
 * @property boundingBox Left, top, right and bottom relative to the upright recognition area.
 */
class Barcode(
    val rawValue: String,
    val displayValue: String?,
    val format: Int,
    val valueType: Int,
    val boundingBox: List<Double>? = null,
) {
    /** Maps an upright detection into the mirrored front preview. */
    internal fun mirrored(): Barcode {
        val box = boundingBox ?: return this
        return Barcode(rawValue, displayValue, format, valueType, listOf(1 - box[2], box[1], 1 - box[0], box[3]))
    }

    /** Serializes barcode values into a string-keyed map. */
    fun toMap(): Map<String, Any?> = buildMap {
        put("raw_value", rawValue)
        put("display_value", displayValue)
        put("format", format)
        put("value_type", valueType)
        if (boundingBox != null) put("bounding_box", boundingBox)
    }
}
