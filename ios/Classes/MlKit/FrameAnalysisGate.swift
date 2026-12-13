import Foundation

/// Serializes analysis and applies cooldowns within the current recognition subscription.
final class FrameAnalysisGate {
    /// Eligibility of an outstanding analysis to set the next recognition deadline.
    private enum AnalysisState {
        /// No analysis is running.
        case idle
        /// Analysis whose outcome determines the next cooldown.
        case current
        /// Analysis that must finish before newer work can start.
        case obsolete
    }

    /// Cooldown in milliseconds after an analysis finds no barcode.
    private static let failedAnalysisIntervalMilliseconds = 1_000

    /// Protects analysis status, the recognition deadline and the configured cooldown across threads.
    private let lock = NSLock()

    /// Monotonic time source in milliseconds for recognition deadlines.
    private let currentTimeMilliseconds: () -> TimeInterval

    /// Cooldown in milliseconds following a successful recognition.
    private var successfulScanPeriodMilliseconds: Int

    /// Earliest time in monotonic milliseconds at which another analysis may start.
    private var nextAnalysisTimeMilliseconds: TimeInterval = 0

    /// Status of the current attempt and whether its result may affect the next cooldown.
    private var analysisState: AnalysisState = .idle

    init(
        successfulScanPeriodMilliseconds: Int,
        currentTimeMilliseconds: @escaping () -> TimeInterval = {
            ProcessInfo.processInfo.systemUptime * 1_000
        }
    ) {
        self.successfulScanPeriodMilliseconds = successfulScanPeriodMilliseconds
        self.currentTimeMilliseconds = currentTimeMilliseconds
    }

    /// Reserves the next analysis slot and returns true if no attempt or cooldown blocks it.
    func beginAnalysis() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard analysisState == .idle,
              currentTimeMilliseconds() >= nextAnalysisTimeMilliseconds else {
            return false
        }
        analysisState = .current
        return true
    }

    /// Ends the analysis and applies its cooldown if it still belongs to the current subscription.
    func completeAnalysis(barcodeFound: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if analysisState == .current {
            let cooldown = barcodeFound
                ? successfulScanPeriodMilliseconds
                : Self.failedAnalysisIntervalMilliseconds
            nextAnalysisTimeMilliseconds = currentTimeMilliseconds() + TimeInterval(cooldown)
        }
        analysisState = .idle
    }

    /// Makes the next subscription eligible as soon as any unfinished analysis completes.
    func resetCooldown() {
        lock.lock()
        nextAnalysisTimeMilliseconds = 0
        if analysisState == .current { analysisState = .obsolete }
        lock.unlock()
    }

    /// Updates the cooldown applied after future successful recognitions.
    func updateSuccessfulScanPeriod(_ periodMilliseconds: Int) {
        lock.lock()
        successfulScanPeriodMilliseconds = periodMilliseconds
        lock.unlock()
    }
}
