package com.dns_technologies.mlkit_scanner.scanner.components.camera.x

import android.hardware.camera2.CameraCharacteristics
import android.util.Range
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.core.CameraInfo
import androidx.camera.core.CameraSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.lifecycle.MutableLiveData
import androidx.camera.core.ZoomState
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraSelection
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.*
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
internal class CameraCatalogTest {
    @Test fun lensCapabilitiesMatchTheDeviceOpenedForCapture() {
        val selector = CameraSelector.DEFAULT_BACK_CAMERA
        val lens = CameraSelection(CameraSelection.BACK, "2", isLogical = false)
        val group = CameraTarget(
            CameraSelection(CameraSelection.BACK, "0", isLogical = true), selector,
            minZoomRatio = 0.6F, maxZoomRatio = 10F,
            frameRates = listOf(Range(15, 30), Range(30, 30), Range(12, 12)),
            lenses = listOf(CameraTarget(lens, selector, physical = true, minZoomRatio = 0.6F, maxZoomRatio = 10F)),
        )
        val direct = CameraTarget(lens, selector, hasTorch = true, minZoomRatio = 1F, maxZoomRatio = 4F, frameRates = listOf(Range(30, 60)))
        val cameras = listOf(direct, group)
        val descriptor = CameraCatalog.describe(cameras).single()
        val nested = (descriptor["lenses"] as List<*>).single() as Map<*, *>
        assertEquals(1.0, nested["minZoomRatio"])
        assertEquals(4.0, nested["maxZoomRatio"])
        assertEquals(true, nested["hasTorch"])
        assertEquals(10.0, descriptor["maxZoomRatio"])
        assertEquals(
            listOf(mapOf("min" to 15, "max" to 30), mapOf("min" to 30, "max" to 30), mapOf("min" to 12, "max" to 12)),
            descriptor["fpsRanges"],
        )
        assertEquals(listOf(mapOf("min" to 30, "max" to 60)), nested["fpsRanges"])
    }

    @Test fun groupAndMainLensCanShareAnIdWithoutHidingTheGroup() {
        val selector = CameraSelector.DEFAULT_BACK_CAMERA
        val lens = CameraTarget(CameraSelection(CameraSelection.BACK, "0", isLogical = false), selector, physical = true)
        val group = CameraTarget(lens.selection.copy(isLogical = true), selector, lenses = listOf(lens))
        val front = CameraTarget(CameraSelection(CameraSelection.FRONT, "1", isLogical = false), CameraSelector.DEFAULT_FRONT_CAMERA)

        val cameras = CameraCatalog.describe(listOf(group, front))

        assertEquals(listOf("0", "1"), cameras.map { it["id"] })
        val nested = (cameras.first()["lenses"] as List<*>).single() as Map<*, *>
        assertEquals("0", nested["id"])
        assertEquals(emptyList<Any>(), cameras.last()["lenses"])
    }

    @Test fun discoveryKeepsBothDirectionsAndPhysicalLensesWithoutOptionalControls() {
        val provider = mock(ProcessCameraProvider::class.java)
        mockStatic(Camera2CameraInfo::class.java).use { interop ->
            fun device(id: String, front: Boolean = false, flash: Boolean = true, focus: Int = 1): CameraInfo {
                val info = mock(CameraInfo::class.java)
                val camera2 = mock(Camera2CameraInfo::class.java)
                doReturn(MutableLiveData<ZoomState>()).`when`(info).zoomState
                interop.`when`<Camera2CameraInfo> { Camera2CameraInfo.from(info) }.thenReturn(camera2)
                doReturn(id).`when`(camera2).cameraId
                doReturn(focus).`when`(camera2).getCameraCharacteristic(CameraCharacteristics.CONTROL_MAX_REGIONS_AF)
                doReturn(flash).`when`(camera2).getCameraCharacteristic(CameraCharacteristics.FLASH_INFO_AVAILABLE)
                val selector = if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
                doReturn(selector).`when`(info).cameraSelector
                doReturn(selector.lensFacing).`when`(info).lensFacing
                doReturn(flash).`when`(info).hasFlashUnit()
                return info
            }
            val rear = device("0")
            doReturn(true).`when`(rear).isLogicalMultiCameraSupported
            doReturn(setOf(device("3"), device("4", flash = false), device("5", focus = 0))).`when`(rear).physicalCameraInfos
            val front = device("1", front = true)
            doReturn(listOf(rear, front, device("2", front = true, flash = false), device("6", focus = 0)))
                .`when`(provider).availableCameraInfos
            val cameras = CameraCatalog.available(provider)
            val group = cameras.first()
            assertEquals(listOf("0", "1", "2", "6"), cameras.map { it.selection.id })
            assertTrue(group.selection.isLogical)
            assertFalse(group.physical)
            assertEquals(listOf("3", "4", "5"), group.lenses.map { it.selection.id })
            assertFalse(group.lenses[1].hasTorch)
            assertFalse(group.lenses[2].supportsPointFocus)
            assertFalse(cameras[2].hasTorch)
            assertFalse(cameras[3].supportsPointFocus)
            assertSame(group, CameraCatalog.resolve(CameraSelection(1, "0", true), cameras))
            assertTrue(CameraCatalog.resolve(CameraSelection(1, "4", isLogical = false), cameras).physical)
            assertEquals(listOf("0", "1", "2", "6"), CameraCatalog.describe(cameras).map { it["id"] })
        }
    }
}
