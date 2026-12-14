package com.dns_technologies.mlkit_scanner.scanner.components.camera

import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireBoolean
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireInt
import com.dns_technologies.mlkit_scanner.utils.ArgumentUtils.requireMap

/** Requested camera output shared by preview and recognition. */
data class CameraStreamOptions(
    /** Target width in sensor pixels. */
    val width: Int,
    /** Target height in sensor pixels. */
    val height: Int,
    /** Target camera frames per second. */
    val fps: Int,
    /** Whether to bind a Flutter preview alongside image analysis. */
    val previewEnabled: Boolean,
) {
    companion object {
        /** Validates the stream settings of a capture. */
        internal fun from(values: Map<*, *>): CameraStreamOptions {
            val size = values.requireMap("resolution")
            val options = CameraStreamOptions(
                width = size.requireInt("width"),
                height = size.requireInt("height"),
                fps = values.requireInt("fps"),
                previewEnabled = values.requireBoolean("previewEnabled"),
            )
            if (options.width <= 0 || options.height <= 0 || options.fps <= 0) throw PluginError.InvalidArguments
            return options
        }
    }
}
