import Foundation

/// A JSON scalar for `params_delta`.
enum ParamValue: Codable, Equatable, Sendable, CustomStringConvertible {
    case double(Double), bool(Bool), string(String)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else { self = .string(try c.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .double(let d): try c.encode(d)
        case .bool(let b): try c.encode(b)
        case .string(let s): try c.encode(s)
        }
    }
    var description: String {
        switch self {
        case .double(let d): String(format: "%.4g", d)
        case .bool(let b): b ? "true" : "false"
        case .string(let s): s
        }
    }
    var doubleValue: Double? { if case .double(let d) = self { d } else { nil } }
    var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
    var stringValue: String? { if case .string(let s) = self { s } else { nil } }
}

/// Output selection is exclusive even when decoding older combinations of flags.
enum DarkroomRoute: String, CaseIterable, Sendable {
    case paper, digital, direct, cineon

    /// Only the enlarger makes a print on paper. Direct (including forced
    /// reversal), digital positive and legacy Cineon never consume a paper.
    var usesPaper: Bool { self == .paper }

    // Lab-only shortcut beside paper materials; the Method menu is available
    // in standard builds and deliberately does not use this switch.
    static var offersDigitalScanInMaterialBrowser: Bool {
#if SILVERPHASE_DIGITAL_SCAN_LAB
        true
#else
        false
#endif
    }

    func choices(positive: Bool) -> [Self] {
        if positive { return [.direct] }
        let methods: [Self] = [.paper, .digital, .direct]
        // Keep Cineon usable for an existing edit, not a fourth new method.
        return self == .cineon ? methods + [.cineon] : methods
    }

    // Reversal always looks at the developed positive. Remember a negative's
    // explicit Direct setting across that detour without treating the forced
    // scan bit of an older reversal recipe as an explicit user choice.
    static func stockPolarityChange(
        wasPositive: Bool, isPositive: Bool, direct: Bool, directBeforeReversal: Bool
    ) -> (direct: Bool, directBeforeReversal: Bool)? {
        if isPositive {
            return (true, wasPositive ? directBeforeReversal : direct)
        }
        if wasPositive { return (directBeforeReversal, false) }
        return nil
    }

    static func resolve(direct: Bool, cineon: Bool, digital: Bool) -> Self {
        if direct { return .direct }
        if cineon { return .cineon }
        return digital ? .digital : .paper
    }
}

/// Display-positive settings, kept independent of print filtration.
struct DigitalScan: Codable, Equatable, Sendable {
    var enabled = false
    var exposure = 0.0
    var contrast = 0.0
    var softness = 0.0
    var warmth = 0.0
    var tint = 0.0

    static let keys = ["scan_exposure_ev", "scan_contrast", "scan_softness", "scan_warmth", "scan_tint"]

}
