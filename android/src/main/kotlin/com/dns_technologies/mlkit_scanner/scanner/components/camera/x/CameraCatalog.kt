package com.dns_technologies.mlkit_scanner.scanner.components.camera.x

import android.hardware.camera2.CameraCharacteristics
import android.os.Build
import android.util.Range
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.CameraSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import com.dns_technologies.mlkit_scanner.PluginError
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import kotlin.math.abs

/** A selectable lens and the CameraX device through which it is opened. */
internal class CameraTarget(
    /** Identity of the selected lens. */
    val selection: CameraSelection,
    /** Selector for the CameraX device that owns the output. */
    val selector: CameraSelector,
    /** True when CameraX needs a physical output ID on both use cases. */
    val physical: Boolean = false,
    /** Whether continuous illumination is supported. */
    val hasTorch: Boolean = false,
    /** Whether autofocus can target a region of the image. */
    val supportsPointFocus: Boolean = false,
    /** Minimum absolute zoom of the camera controls. */
    val minZoomRatio: Float = 1F,
    /** Maximum absolute zoom of the camera controls. */
    val maxZoomRatio: Float = 1F,
    /** Supported exposure frame rates of the device carrying this stream. */
    val frameRates: List<Range<Int>> = emptyList(),
    /** Individually addressable lenses, with the primary lens first. */
    val lenses: List<CameraTarget> = emptyList(),
)

/** Selectable front and rear cameras and their physical lenses. */
@androidx.annotation.OptIn(ExperimentalCamera2Interop::class)
internal object CameraCatalog {
    /** Available devices and individually addressable physical lenses. */
    fun available(provider: ProcessCameraProvider): List<CameraTarget> = buildList {
        for (info in provider.availableCameraInfos) {
            val position = when (info.lensFacing) {
                CameraSelector.LENS_FACING_BACK -> CameraSelection.BACK
                CameraSelector.LENS_FACING_FRONT -> CameraSelection.FRONT
                else -> continue
            }
            val device = Camera2CameraInfo.from(info)
            val zoom = info.zoomState.value
            val selector = info.cameraSelector
            val hasTorch = info.hasFlashUnit()
            val focus = device.supportsPointFocus()
            val rates = device.getCameraCharacteristic(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)?.toList().orEmpty()
            val lenses = if (Build.VERSION.SDK_INT >= 28 && info.isLogicalMultiCameraSupported) {
                val reference = device.relativeFocalLength()
                info.physicalCameraInfos.map { Camera2CameraInfo.from(it) }
                    .sortedWith(compareBy({ it.distanceTo(reference) }, { it.cameraId }))
                    .map { lens ->
                        CameraTarget(
                            CameraSelection(position, lens.cameraId, isLogical = false), selector, physical = true,
                            hasTorch = hasTorch && lens.getCameraCharacteristic(CameraCharacteristics.FLASH_INFO_AVAILABLE) != false,
                            supportsPointFocus = focus && lens.supportsPointFocus(),
                            minZoomRatio = zoom?.minZoomRatio ?: 1F,
                            maxZoomRatio = zoom?.maxZoomRatio ?: 1F,
                            frameRates = rates,
                        )
                    }
            } else emptyList()
            add(CameraTarget(
                CameraSelection(position, device.cameraId, isLogical = lenses.isNotEmpty()), selector,
                hasTorch = hasTorch, supportsPointFocus = focus,
                minZoomRatio = zoom?.minZoomRatio ?: 1F, maxZoomRatio = zoom?.maxZoomRatio ?: 1F,
                lenses = lenses,
                frameRates = rates,
            ))
        }
    }

    /** Standalone cameras and groups with each lens described by the target used for capture. */
    fun describe(available: List<CameraTarget>): List<Map<String, Any>> {
        val lensSelections = buildSet {
            for (camera in available) camera.lenses.mapTo(this) { it.selection }
        }
        return available.mapNotNull { camera ->
            if (camera.selection in lensSelections) return@mapNotNull null
            val lenses = camera.lenses.map { resolve(it.selection, available).descriptor() }
            camera.descriptor() + ("lenses" to lenses)
        }
    }

    /** Camera identity and supported controls. */
    private fun CameraTarget.descriptor(): Map<String, Any> = selection.toMap() + mapOf(
        "hasTorch" to hasTorch,
        "supportsPointFocus" to supportsPointFocus,
        "minZoomRatio" to minZoomRatio.toDouble(),
        "maxZoomRatio" to maxZoomRatio.toDouble(),
        "fpsRanges" to frameRates.map { mapOf("min" to it.lower, "max" to it.upper) },
    )

    /** A stale ID must not silently activate a different lens. */
    fun resolve(request: CameraSelection, available: List<CameraTarget>): CameraTarget =
        available.firstOrNull { it.selection == request }
            ?: available.firstNotNullOfOrNull { group -> group.lenses.firstOrNull { it.selection == request } }
            ?: throw PluginError.CameraError("Requested camera is unavailable")

    /** Focal length relative to sensor width for comparing fields of view across lenses. */
    private fun Camera2CameraInfo.relativeFocalLength(): Float? {
        val width = getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)?.width ?: return null
        val focal = getCameraCharacteristic(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
        return if (width > 0 && focal != null && focal > 0) focal / width else null
    }

    /** Proximity to the logical camera's nominal field of view, when calibration is available. */
    private fun Camera2CameraInfo.distanceTo(reference: Float?): Float {
        val focal = relativeFocalLength() ?: return Float.MAX_VALUE
        return if (reference == null) Float.MAX_VALUE else abs(focal - reference)
    }

    /** Whether autofocus can target a specific region of the image. */
    private fun Camera2CameraInfo.supportsPointFocus(): Boolean =
        (getCameraCharacteristic(CameraCharacteristics.CONTROL_MAX_REGIONS_AF) ?: 0) > 0
}
