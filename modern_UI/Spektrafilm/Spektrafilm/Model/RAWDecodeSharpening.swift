import CoreImage
import Foundation

/// Optional system edge sharpening at the RAW input boundary. This does not
/// touch demosaicing, lens correction, local contrast, or the scanner stage.
enum RAWDecodeSharpening {
    static let preferenceKey = "ui2.rawDecodeSharpening"

    static func apply(to raw: CIRAWFilter, useSystemDefault: Bool) {
        if !useSystemDefault, raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
    }
}

/// Shared by the desktop and mobile targets. Select the decoder before reading
/// calibration, native dimensions or adjustment support from the filter.
enum RAWDecoder {
    static let localContrastKey = "ui2.rawDecodeLocalContrast"

    static func cacheStamp(version: String, useSystemLocalContrast: Bool, sharpening: Bool) -> String {
        let contrast = useSystemLocalContrast ? "system" : "off"
        return "|apple-raw-v2=\(version)|contrast=\(contrast)|sharpen=\(sharpening)"
    }

    // Mobile originals are private, immutable library copies. Desktop URLs can
    // be overwritten in place or atomically replaced during the same session.
    private struct Source: Hashable {
        let url: URL
#if os(macOS)
        let volume: UInt64
        let file: UInt64
        let modified: Date
        let size: UInt64
#endif

        init?(_ url: URL) {
            self.url = url
#if os(macOS)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
                  let volume = attributes[.systemNumber] as? NSNumber,
                  let file = attributes[.systemFileNumber] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? NSNumber else { return nil }
            self.volume = volume.uint64Value
            self.file = file.uint64Value
            self.modified = modified
            self.size = size.uint64Value
#endif
        }
    }

    private final class Versions: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Source: (version: String, stock: Bool)] = [:]

        func known(_ source: Source) -> String? { lock.withLock { values[source]?.version } }
        func usesStock(_ source: Source) -> Bool { lock.withLock { values[source]?.stock == true } }

        func remember(_ version: String, for source: Source, stock: Bool, probe: Bool = false) {
            lock.withLock {
                if let current = values[source], probe || current.stock { return }
                values[source] = (version, stock)
            }
        }
    }
    private static let versions = Versions()
    static func knownVersion(for url: URL) -> String? {
        Source(url).flatMap { versions.known($0) }
    }

#if DEBUG && os(iOS)
    // Model a preview selected before the native decoder returns its real
    // version, even on simulators that only offer one DNG decoder.
    static func seedPreviewVersionForTesting(_ version: String, for url: URL) {
        if let source = Source(url) { versions.remember(version, for: source, stock: false) }
    }
#endif

    /// Cold cache lookup only. Never render pixels or assume that OS 27 means RAW 9.
    static func version(for url: URL) -> String {
        let source = Source(url)
        if let source, let value = versions.known(source) { return value }
        guard let filter = CIRAWFilter(imageURL: url) else { return "unavailable" }
        if let version = preferred(in: filter.supportedDecoderVersions), version != filter.decoderVersion {
            filter.decoderVersion = version
        }
        let selected = filter.decoderVersion.rawValue
        guard let source else { return selected }
        versions.remember(selected, for: source, stock: false, probe: true)
        return versions.known(source) ?? selected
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
                              source url: URL? = nil, _ read: (CIRAWFilter) throws -> Value?) rethrows -> Value? {
        // Capture before opening so a late result cannot tag a replacement file.
        let source = url.flatMap { Source($0) }
        guard let raw = make() else { return nil }
        let useStock = source.map { versions.usesStock($0) } ?? false
        var selected = raw
        var fellBack = false
        if !useStock, let version = preferred(in: raw.supportedDecoderVersions), version != raw.decoderVersion {
            raw.decoderVersion = version
            if raw.decoderVersion == version,
               let value = try read(prepared(raw, useSystemLocalContrast: useSystemLocalContrast)) {
                if let source { versions.remember(raw.decoderVersion.rawValue, for: source, stock: false) }
                return value
            }
            guard let stock = make() else { return nil }
            selected = stock
            fellBack = true
        }
        guard let value = try read(prepared(selected, useSystemLocalContrast: useSystemLocalContrast)) else { return nil }
        if let source { versions.remember(selected.decoderVersion.rawValue, for: source, stock: useStock || fellBack) }
        return value
    }

    static func decode<Value>(_ url: URL, useSystemLocalContrast: Bool = false,
                              _ read: (CIRAWFilter) throws -> Value?) rethrows -> Value? {
        try decode(useSystemLocalContrast: useSystemLocalContrast, make: { CIRAWFilter(imageURL: url) },
                   source: url, read)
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
