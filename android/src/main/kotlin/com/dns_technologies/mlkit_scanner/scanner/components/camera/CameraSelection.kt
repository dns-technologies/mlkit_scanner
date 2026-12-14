package com.dns_technologies.mlkit_scanner.scanner.components.camera

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.optionalBoolean
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireInt

/**
 * Camera requested by a capture.
 *
 * @property position Direction the camera faces, encoded as a platform code.
 * @property id Opaque identifier of the selected lens.
 * @property isLogical Whether the selection represents an entire group of lenses.
 */
data class CameraSelection(val position: Int, val id: String, val isLogical: Boolean = false) {
    /** Encodes the camera for the platform channel. */
    fun toMap(): Map<String, Any> = buildMap {
        put("position", position)
        put("id", id)
        put("type", UNKNOWN_TYPE)
        if (isLogical) put("isLogical", true)
    }

    companion object {
        /** Rear-facing camera position on the channel. */
        const val BACK = 1
        /** Front-facing camera position on the channel. */
        const val FRONT = 2
        /** Platform code for an unknown lens type. */
        private const val UNKNOWN_TYPE = 6

        /** Decodes the lens identity and rejects invalid positions and blank IDs. */
        fun from(values: Map<*, *>): CameraSelection {
            val position = values.requireInt("position")
            val id = values["id"] as? String
            if (position !in BACK..FRONT || id.isNullOrBlank()) throw PluginError.InvalidArguments
            return CameraSelection(position, id, values.optionalBoolean("isLogical") ?: false)
        }
    }
}
