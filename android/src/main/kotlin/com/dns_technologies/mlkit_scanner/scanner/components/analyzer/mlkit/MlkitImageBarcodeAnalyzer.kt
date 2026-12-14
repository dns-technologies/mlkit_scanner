package com.dns_technologies.mlkit_scanner.scanner.components.analyzer.mlkit

import android.os.Looper
import android.util.Log
import androidx.annotation.WorkerThread
import com.dns_technologies.mlkit_scanner.PluginConstants
import com.dns_technologies.mlkit_scanner.scanner.components.analyzer.ImageBarcodeAnalyzer
import com.dns_technologies.mlkit_scanner.scanner.components.camera.CameraFrame
import com.dns_technologies.mlkit_scanner.scanner.components.camera.Rect
import com.dns_technologies.mlkit_scanner.scanner.models.Barcode
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.barcode.BarcodeScanner
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode as MlkitBarcode
import com.google.mlkit.vision.common.InputImage

/**
 * Recognizes all barcodes with raw values using ML Kit and a borrowed NV21 buffer. The worker
 * stays inside the frame's buffer scope until the asynchronous task has finished.
 */
class MlkitImageBarcodeAnalyzer
internal constructor(
    barcodeFormats: Int,
    delay: Int,
    /** Creates a recognizer for a capture's format mask. */
    private val scannerFactory: (Int) -> BarcodeScanner,
    currentTimeMs: () -> Long,
    /** Reports recognition failures without exposing backend exceptions to callers. */
    private val logError: (String) -> Unit,
    /** Constructs an ML Kit image from the currently borrowed NV21 bytes. */
    private val fromByteArray: (ByteArray, Int, Int, Int, Int) -> InputImage =
        InputImage::fromByteArray,
) : ImageBarcodeAnalyzer(barcodeFormats, delay, currentTimeMs) {
    /** Owned ML Kit recognizer shared across frames until the selected formats change. */
    private var barcodeScanner: ConfiguredBarcodeScanner? = null

    constructor(barcodeFormats: Int, delay: Int) :
        this(
            barcodeFormats = barcodeFormats,
            delay = delay,
            scannerFactory = { formats ->
                if (formats == 0) BarcodeScanning.getClient()
                else BarcodeScanning.getClient(BarcodeScannerOptions.Builder().setBarcodeFormats(formats).build())
            },
            currentTimeMs = android.os.SystemClock::elapsedRealtime,
            logError = { message -> Log.e(PluginConstants.LOG_TAG, message) },
        )

    @WorkerThread
    override fun analyzeFrame(frame: CameraFrame, cropRect: Rect?): List<Barcode>? {
        check(Looper.myLooper() != Looper.getMainLooper()) {
            "ML Kit analysis requires a worker thread"
        }
        if (Thread.currentThread().isInterrupted) return null
        return frame.useNv21(cropRect) { bytes, width, height, rotation ->
            analyzeImage(
                fromByteArray(bytes, width, height, rotation, InputImage.IMAGE_FORMAT_NV21)
            )
        }
    }

    override fun disposeAnalyzer() {
        barcodeScanner?.close()
    }

    /** Swap recognizers only inside exclusive analysis, after the previous task released its frame. */
    private fun scannerFor(formats: Int): BarcodeScanner {
        val previous = barcodeScanner
        if (previous?.formats == formats) return previous
        val next = ConfiguredBarcodeScanner(formats, scannerFactory)
        barcodeScanner = next
        previous?.close()
        return next
    }

    /** Recognizes barcodes synchronously and keeps borrowed image data valid until ML Kit finishes, even after interruption. */
    private fun analyzeImage(image: InputImage): List<Barcode>? {
        var interrupted = false
        try {
            val task = scannerFor(barcodeFormats).process(image)
            while (true) {
                try {
                    val barcodes = Tasks.await(task)
                    if (interrupted || Thread.currentThread().isInterrupted) return null
                    return barcodes.mapNotNull { it.toScannerBarcode(image) }
                } catch (_: InterruptedException) {
                    // Interrupting await does not stop ML Kit from reading the borrowed bytes.
                    // Finish this same task before releasing its buffer or closing the scanner.
                    interrupted = true
                }
            }
        } catch (error: Exception) {
            logError(error.message ?: error.javaClass.simpleName)
            return null
        } finally {
            if (interrupted) Thread.currentThread().interrupt()
        }
    }

    /** Maps the recognition result at the adapter boundary without leaking backend types. */
    private fun MlkitBarcode.toScannerBarcode(image: InputImage): Barcode? {
        val rawValue = rawValue ?: return null
        // ML Kit boxes use upright coordinates, while InputImage describes the packed crop.
        val swapAxes = image.rotationDegrees == 90 || image.rotationDegrees == 270
        val width = (if (swapAxes) image.height else image.width).toDouble()
        val height = (if (swapAxes) image.width else image.height).toDouble()
        val box = boundingBox
        val bounds = if (box != null && !box.isEmpty && width > 0 && height > 0) {
            // Drop an out-of-frame UPC-E false positive without losing its neighbors.
            if (format == MlkitBarcode.FORMAT_UPC_E &&
                (box.right <= 0 || box.bottom <= 0 || box.left >= width || box.top >= height)
            ) return null
            listOf(box.left / width, box.top / height, box.right / width, box.bottom / height)
        } else null
        return Barcode(
            rawValue = rawValue,
            displayValue = displayValue,
            format = if (format == MlkitBarcode.FORMAT_UNKNOWN) UNKNOWN_FORMAT_CODE else format,
            valueType = valueType,
            boundingBox = bounds,
        )
    }

    /** Retains the exact format mask used to create the ML Kit client. */
    private class ConfiguredBarcodeScanner(
        val formats: Int,
        factory: (Int) -> BarcodeScanner,
    ) : BarcodeScanner by factory(formats)

    private companion object {
        // Normalize the backend's unknown-format marker to the cross-platform contract value.
        /** Cross-platform code used when ML Kit cannot identify a barcode format. */
        const val UNKNOWN_FORMAT_CODE = 0
    }
}
