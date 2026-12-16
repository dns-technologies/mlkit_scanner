package com.dns_technologies.mlkit_scanner.scanner

import android.util.Size

/**
 * Camera consumer with retained preview geometry.
 *
 * @property viewId Logical identity of this consumer.
 * @property size Viewport dimensions for crop and focus coordinate mapping.
 */
internal class ScannerConsumer(val viewId: Int, var size: Size)
