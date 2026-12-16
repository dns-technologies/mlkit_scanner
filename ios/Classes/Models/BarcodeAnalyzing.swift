/// Configurable barcode recognition with subscription-scoped frame delivery.
protocol BarcodeAnalyzing: AnyObject {
    /// Format mask used to create the recognizer. Zero enables all formats.
    var barcodeFormats: Int { get }

    /// Sets the cooldown in milliseconds after a successful recognition.
    func setDelay(delay: Int)

    /// Updates the normalized area analyzed in future frames.
    func updateCropRect(cropRect: CropRect)

    /// Replaces the current result subscription. The callback receives barcodes on the main thread.
    func subscribe(_ onResult: @escaping ([ScannerBarcode]) -> Void) -> ScanResultSubscription

    /// Creates a frame receiver bound to the supplied result subscription.
    func input(for listener: ScanResultSubscription) -> RecognitionHandler

    /// Revokes current result delivery, including already queued results.
    func unsubscribe()
}
