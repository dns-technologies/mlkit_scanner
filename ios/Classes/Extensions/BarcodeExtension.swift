//
//  BarcodeExtension.swift
//  mlkit_scanner
//
//  Created by DNS Technologies LLC on 12.04.2023.
//

import Foundation
import MLKitBarcodeScanning

extension Barcode {

    /// Maps a decoded symbol and normalizes its bounds within the image supplied to ML Kit.
    func scannerBarcode(in size: CGSize) -> ScannerBarcode? {
        guard let rawValue = rawValue else { return nil }
        let bounds: [Double]?
        if !frame.isEmpty, !frame.isInfinite, size.width > 0, size.height > 0 {
            bounds = [Double(frame.minX / size.width), Double(frame.minY / size.height),
                      Double(frame.maxX / size.width), Double(frame.maxY / size.height)]
        } else {
            bounds = nil
        }
        return ScannerBarcode(rawValue: rawValue, displayValue: displayValue,
            format: format == .all ? 0 : format.rawValue, valueType: valueType.rawValue, boundingBox: bounds)
    }
}
