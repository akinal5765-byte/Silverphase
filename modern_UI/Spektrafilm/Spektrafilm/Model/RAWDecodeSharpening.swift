import CoreImage
import Foundation
#if os(iOS)
import Darwin
#endif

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

    // Xcode 27.1's CoreImage headers omit availability annotations on the
    // RAW 9 global constants. Referencing .version9 / .version9DNG, even
    // inside #available, creates strong dyld imports absent on iOS 18.
    // Match the SDK's version identifiers against the filter's advertised
    // values instead. These are String identifiers, not CoreImage globals.
    private static let raw9Identifier = "9"
    private static let raw9DNGIdentifier = "9.dng"

    static func cacheStamp(version: String, useSystemLocalContrast: Bool, sharpening: Bool) -> String {
        let contrast = useSystemLocalContrast ? "system" : "off"
        // Old scaled DNG 9 pictures and brightness fits contain the wrong field
        // of view. Only invalidate affected sources, including half-frame pairs.
        let fixedDNG = version.split(separator: "/").contains("9.dng") ? "|full-frame-scale-v1" : ""
        return fixedDNG + "|apple-raw-v2=\(version)|contrast=\(contrast)|sharpen=\(sharpening)"
    }

    /// DNG decoder 9 can report the requested extent while returning pixels
    /// from only the upper-left quarter. Its native result is correct. Keep
    /// the RAW graph lazy and downsample the complete, oriented extent in CI.
    static func output(_ raw: CIRAWFilter, scale: CGFloat) -> CIImage? {
        guard scale.isFinite, scale > 0 else { return nil }
        let ratio = min(scale, 1)
        if #available(iOS 27, macOS 27, *), raw.decoderVersion.rawValue == raw9DNGIdentifier, ratio < 1 {
            raw.scaleFactor = 1
            guard let full = raw.outputImage else { return nil }
            let e = full.extent
            guard !e.isInfinite, !e.isEmpty, !e.isNull else { return nil }
            let w = max(1, (e.width * ratio).rounded()), h = max(1, (e.height * ratio).rounded())
            return full.transformed(by: .init(translationX: -e.minX, y: -e.minY))
                .transformed(by: .init(scaleX: w / e.width, y: h / e.height))
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        raw.scaleFactor = Float(ratio)
        return raw.outputImage
    }

    /// Match the mobile detail renderer's conservative allowance for native
    /// work. Use the true sensor size, not the requested thumbnail size.
    static func fitsNativeDNGBudget(_ native: CGSize, availableBytes: Double) -> Bool {
        let pixels = Double(native.width * native.height)
        return pixels.isFinite && pixels > 0 && availableBytes > pixels * 70 + 600_000_000
    }

    private static func preferStockForBudget(_ candidate: CIRAWDecoderVersion, raw: CIRAWFilter) -> Bool {
#if os(iOS)
        if #available(iOS 27, *), candidate.rawValue == raw9DNGIdentifier, raw.decoderVersion != candidate {
            return !fitsNativeDNGBudget(raw.nativeSize, availableBytes: Double(os_proc_available_memory()))
        }
#endif
        return false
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
        if let version = preferred(in: filter.supportedDecoderVersions), version != filter.decoderVersion,
           !preferStockForBudget(version, raw: filter) {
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
            return versions.first { $0.rawValue == raw9Identifier }
                ?? versions.first { $0.rawValue == raw9DNGIdentifier }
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
        let candidate = preferred(in: raw.supportedDecoderVersions)
        // Pin budget fallback only after the stock filter really succeeds.
        // Reuse the existing version-change, cache and exposure-refit path.
        let useStock = (source.map { versions.usesStock($0) } ?? false)
            || (candidate.map { preferStockForBudget($0, raw: raw) } ?? false)
        var selected = raw
        var fellBack = false
        if !useStock, let version = candidate, version != raw.decoderVersion {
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

    /// Validate the real RAW path before enrolling an external source, rather
    /// than trusting ImageIO's embedded JPEG dimensions. Use the same selected
    /// decoder and stock fallback as development. Probe a small pixel region:
    /// asking for a native-sized render on every import would compete with the
    /// editor and camera, and merely constructing a lazy CIImage proves little.
    static func externalImportSize(_ url: URL) -> CGSize? {
        let context = CIContext(options: [.cacheIntermediates: false])
        return decode(url) { raw in
            let native = raw.nativeSize
            let version = raw.decoderVersion.rawValue
            guard native.width.isFinite, native.height.isFinite,
                  native.width > 0, native.height > 0,
                  !version.isEmpty, version != "None",
                  raw.supportedDecoderVersions.contains(raw.decoderVersion) else { return nil }
            // Only test decodability, not the frame or colour of a developed
            // preview. RAW 9 DNG's reduced-scale framing defect is handled
            // separately in output(_:scale:) during actual development.
            raw.scaleFactor = Float(min(1, 256 / max(native.width, native.height)))
            guard let image = raw.outputImage else { return nil }
            let extent = image.extent
            guard !extent.isNull, !extent.isInfinite, !extent.isEmpty,
                  extent.width.isFinite, extent.height.isFinite else { return nil }
            let width = min(32, extent.width), height = min(32, extent.height)
            let sample = CGRect(x: extent.midX - width / 2, y: extent.midY - height / 2,
                                width: width, height: height)
            guard let rendered = context.createCGImage(image, from: sample, format: .RGBA8,
                                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false),
                  rendered.width > 0, rendered.height > 0 else { return nil }
            // Some decoder implementations mutate nativeSize after output; keep
            // the original sensor dimensions for budgets, aspect and metadata.
            return native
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
