import Foundation

/// Inputs to the two fixed-size camera meter samples. Originals in the mobile
/// library are immutable, with a unique URL per import. Film, paper, crop and
/// the manual EV are *not* inputs to the RAW decoder.
struct MobileRAWInput: Equatable, Sendable {
    static let versionKey = "_rawRequestedVersion"
    static let sharpeningKey = "_rawDecodeSharpening"
    static let contrastKey = "_rawDecodeLocalContrast"
    static let adjustments = ["_temperature", "_tint", "_lens"]

    let url: URL
    let version: String
    let sharpening: Bool
    let localContrast: Bool
    let temperature: Double?
    let tint: Double?
    let lens: Bool

    init?(url: URL, recipe: [String: ParamValue], knownVersion: String?) {
        guard let version = knownVersion, version != "unavailable",
              recipe[Self.versionKey]?.stringValue == version else { return nil }
        self.url = url
        self.version = version
        sharpening = recipe[Self.sharpeningKey]?.boolValue == true
        localContrast = recipe[Self.contrastKey]?.boolValue == true
        temperature = recipe["_temperature"]?.doubleValue
        tint = recipe["_tint"]?.doubleValue
        lens = recipe["_lens"]?.boolValue == true
    }

    // Preserve existing as-shot records. A custom WB or corrected lens must
    // prove it belongs to this decode, even after undo or library restoration.
    static func matchStamp(_ decoder: String, recipe: [String: ParamValue]) -> String {
        let t = recipe["_temperature"]?.doubleValue
        let tint = recipe["_tint"]?.doubleValue
        let lens = recipe["_lens"]?.boolValue == true
        guard t != nil || tint != nil || lens else { return decoder }
        func axis(_ value: Double?) -> String { value.map { String($0.bitPattern) } ?? "as-shot" }
        return decoder + "|wb=\(axis(t)),\(axis(tint))|lens=\(lens)"
    }

    struct LiveKey: Equatable {
        let url: URL
        let version: String
        let sharpening: Bool
        let localContrast: Bool
        let megapixels: Double
        let setsTemperature: Bool
        let setsTint: Bool
    }

    /// A single draft filter, only while dragging an ordinary smaller RAW.
    /// DNG must take RAWDecoder.output's full-frame and budget checks each time.
    func liveKey(megapixels: Double, nativeMP: Double, availableBytes: Double,
                 lowPower: Bool, isDNG: Bool) -> LiveKey? {
        guard !lowPower, !isDNG, url.pathExtension.lowercased() != "dng",
              !version.hasSuffix(".dng"), !lens, megapixels > 0, megapixels <= 3,
              nativeMP > megapixels, nativeMP <= 48,
              availableBytes > 600_000_000 + nativeMP * 70_000_000 else { return nil }
        return LiveKey(url: url, version: version, sharpening: sharpening,
                       localContrast: localContrast, megapixels: megapixels,
                       setsTemperature: temperature != nil, setsTint: tint != nil)
    }

    static func interactionEdge(_ requested: Int, lowPower: Bool) -> Int {
        min(max(800, requested), lowPower ? 800 : 1080)
    }
}
