package com.dns_technologies.mlkit_scanner.scanner

import android.util.Size
import com.dns_technologies.mlkit_scanner.PluginError

/**
 * A rejected or adjusted camera setting.
 *
 * @property field Setting name in the channel reply.
 * @property actual Confirmed value that remains in effect.
 * @property error Cause of the rejection, or null for a supported alternative.
 */
internal data class SettingRejection<T : Any>(val field: String, val actual: T, val error: PluginError? = null) {
    /** Adds the accepted value and available diagnostics to a settings reply. */
    fun writeTo(reply: MutableMap<String, Any>) {
        reply[field] = when (actual) {
            is Float -> actual.toDouble()
            is Size -> mapOf("width" to actual.width, "height" to actual.height)
            else -> actual
        }
        if (error != null) reply[field + "Message"] = error.channelMessage
        if (error === PluginError.DeviceHasNotFlash) reply["flashUnsupported"] = true
    }
}
