import CoreImage
import Foundation

/// Optional system edge sharpening at the RAW input boundary. This does not
/// touch demosaicing, lens correction, local contrast, or the scanner stage.
enum RAWDecodeSharpening {
    static let disabledStamp = "|raw-sharpening-off-v1"

    static func apply(to raw: CIRAWFilter, useSystemDefault: Bool) {
        if !useSystemDefault, raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
    }
}

/// Shared by the desktop and mobile targets. Select the decoder before reading
/// calibration, native dimensions or adjustment support from the filter.
enum RAWDecoder {
    static let localContrastKey = "ui2.rawDecodeLocalContrast"

    static func cacheStamp(useSystemLocalContrast: Bool) -> String {
        let contrast = useSystemLocalContrast ? "|raw-local-contrast-system-v1" : "|raw-local-contrast-off-v1"
        if #available(iOS 27, macOS 27, *) { return "|apple-raw9-v1" + contrast }
        return contrast
    }

    // Apply after selecting the decoder. Handle edge contrast independently
    // of the user's sharpening preference, including on a stock retry.
    private static func prepared(_ raw: CIRAWFilter, useSystemLocalContrast: Bool) -> CIRAWFilter {
        if !useSystemLocalContrast, raw.isContrastSupported { raw.contrastAmount = 0 }
        return raw
    }

    static func preferred(in versions: [CIRAWDecoderVersion]) -> CIRAWDecoderVersion? {
        if #available(iOS 27, macOS 27, *) {
            if versions.contains(.version9) { return .version9 }
            if versions.contains(.version9DNG) { return .version9DNG }
        }
        return nil
    }

    /// A nil result rejects the whole attempt, including any comparison image.
    /// Recreate the filter so no adjustments survive a switch back to stock.
    /// Thrown errors (especially cancellation) must never trigger a retry.
    static func decode<Value>(useSystemLocalContrast: Bool = false, make: () -> CIRAWFilter?,
                              _ read: (CIRAWFilter) throws -> Value?) rethrows -> Value? {
        guard let raw = make() else { return nil }
        guard let version = preferred(in: raw.supportedDecoderVersions),
              version != raw.decoderVersion else { return try read(prepared(raw, useSystemLocalContrast: useSystemLocalContrast)) }
        raw.decoderVersion = version
        if raw.decoderVersion == version, let value = try read(prepared(raw, useSystemLocalContrast: useSystemLocalContrast)) { return value }
        guard let stock = make() else { return nil }
        return try read(prepared(stock, useSystemLocalContrast: useSystemLocalContrast))
    }

    static func decode<Value>(_ url: URL, useSystemLocalContrast: Bool = false,
                              _ read: (CIRAWFilter) throws -> Value?) rethrows -> Value? {
        try decode(useSystemLocalContrast: useSystemLocalContrast, make: { CIRAWFilter(imageURL: url) }, read)
    }

    static func companion(_ url: URL, matching raw: CIRAWFilter,
                          useSystemLocalContrast: Bool = false) -> CIRAWFilter? {
        guard let other = CIRAWFilter(imageURL: url) else { return nil }
        let version = raw.decoderVersion
        if other.decoderVersion != version {
            guard other.supportedDecoderVersions.contains(version) else { return nil }
            other.decoderVersion = version
            guard other.decoderVersion == version else { return nil }
        }
        return prepared(other, useSystemLocalContrast: useSystemLocalContrast)
    }

    static func nativeSize(_ url: URL) -> CGSize? {
        decode(url) { raw in
            let size = raw.nativeSize
            return size.width > 0 && size.height > 0 ? size : nil
        }
    }

    static func neutral(at point: CGPoint, in url: URL, useSystemLocalContrast: Bool) -> (Double, Double)? {
        decode(url, useSystemLocalContrast: useSystemLocalContrast) { raw in
            guard let extent = raw.outputImage?.extent else { return nil }
            raw.neutralLocation = CGPoint(x: extent.minX + point.x * extent.width,
                                          y: extent.minY + (1 - point.y) * extent.height)
            return (Double(raw.neutralTemperature), Double(raw.neutralTint))
        }
    }
}
