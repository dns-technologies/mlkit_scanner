import Foundation

/// Cancellable barcode result endpoint whose mutation and delivery require the main thread.
final class ScanResultSubscription {
    /// Called on the main thread with each recognized frame until cancellation.
    private var onResult: (([ScannerBarcode]) -> Void)?

    init(_ onResult: @escaping ([ScannerBarcode]) -> Void) {
        self.onResult = onResult
    }

    /// Stops all future callback delivery, including results already queued on the main thread.
    func cancel() {
        onResult = nil
    }

    /// Delivers a frame of barcodes on main if the subscription is still active.
    func deliver(_ result: [ScannerBarcode]) {
        onResult?(result)
    }
}
