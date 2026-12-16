import AVFoundation

extension CameraStreamOptions {
    /// Prefers the closest dimensions, then the closest rate at those dimensions.
    func closestFormat(in formats: [AVCaptureDevice.Format]) -> AVCaptureDevice.Format? {
        var best: AVCaptureDevice.Format?
        var distance = (Double.infinity, Double.infinity)
        let rate = Double(fps)
        for format in formats {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let dx = Double(size.width) - Double(resolution.width)
            let dy = Double(size.height) - Double(resolution.height)
            let pixels = dx * dx + dy * dy
            guard pixels <= distance.0 else { continue }
            let error = closestRange(in: format, to: rate)?.distance(to: rate) ?? .infinity
            if (pixels, error) < distance {
                best = format
                distance = (pixels, error)
            }
        }
        return best
    }

    /// Whether the current format can deliver the requested rate without a format switch.
    func supportsFrameRate(_ format: AVCaptureDevice.Format) -> Bool {
        format.videoSupportedFrameRateRanges.contains { $0.distance(to: Double(fps)) == 0 }
    }

    /// Preserves the device's exact timing at fractional frame rate limits.
    func frameDuration(for format: AVCaptureDevice.Format) -> CMTime {
        guard let range = closestRange(in: format, to: Double(fps)) else { return .invalid }
        if Double(fps) <= range.minFrameRate { return range.maxFrameDuration }
        if Double(fps) >= range.maxFrameRate { return range.minFrameDuration }
        return CMTime(value: 1, timescale: fps)
    }

    /// Selects a range containing the requested frame rate or the nearest supported range.
    private func closestRange(in format: AVCaptureDevice.Format, to rate: Double) -> AVFrameRateRange? {
        format.videoSupportedFrameRateRanges.min { $0.distance(to: rate) < $1.distance(to: rate) }
    }
}

private extension AVFrameRateRange {
    /// Gap to the nearest supported rate, zero for rates inside the range.
    func distance(to rate: Double) -> Double {
        max(0, minFrameRate - rate, rate - maxFrameRate)
    }
}
