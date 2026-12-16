import CoreFoundation
import CoreGraphics
import Foundation

/// Decodes the outer platform-channel argument payload.
enum ArgumentUtils {
    /// Requires a string-keyed codec map.
    static func requireMap(_ value: Any?) throws -> [String: Any] {
        guard let values = value as? [String: Any] else { throw MlKitPluginError.invalidArguments }
        return values
    }
}

/// Typed access to codec arguments without coercing strings or Boolean values to numbers.
extension Dictionary where Key == String, Value == Any {
    /// Requires a nested map under the requested channel key.
    func requireMap(_ key: String) throws -> [String: Any] {
        try ArgumentUtils.requireMap(self[key])
    }

    /// Requires a Boolean while rejecting numeric zero and one values.
    func requireBoolean(_ key: String) throws -> Bool {
        guard let number = self[key] as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { throw MlKitPluginError.invalidArguments }
        return number.boolValue
    }

    /// Requires a finite number without imposing application-specific ranges.
    func requireFiniteDouble(_ key: String) throws -> Double {
        try requireNumber(self[key]).doubleValue
    }

    /// Requires an exactly representable Int without truncation or overflow.
    func requireInt(_ key: String) throws -> Int {
        guard let value = Int(exactly: try requireInt64(key)) else { throw MlKitPluginError.invalidArguments }
        return value
    }

    /// Requires an exact Int64 while preserving integer precision beyond Double's exact range.
    func requireInt64(_ key: String) throws -> Int64 {
        let number = try requireNumber(self[key])
        let value: Int64?
        switch String(cString: number.objCType) {
        case "f", "d":
            // NSNumber's integer conversion can accept 2^63 as Int64.max.
            value = Int64(exactly: number.doubleValue)
        default:
            value = number as? Int64
        }
        guard let value = value else { throw MlKitPluginError.invalidArguments }
        return value
    }

    /// Decodes positive finite viewport dimensions, preserving subpixel sizes.
    func requireSize() throws -> CGSize {
        let width = try requireFiniteDouble("width")
        let height = try requireFiniteDouble("height")
        guard width > 0, height > 0 else { throw MlKitPluginError.invalidArguments }
        return CGSize(width: width, height: height)
    }

    /// Rejects codec Boolean values and non-finite numbers before numeric conversion.
    private func requireNumber(_ value: Any?) throws -> NSNumber {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
            throw MlKitPluginError.invalidArguments
        }
        return number
    }
}
