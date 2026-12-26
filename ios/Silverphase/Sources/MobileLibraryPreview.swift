import Foundation
import CryptoKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// The filename binds a disposable preview to the exact edit that produced it.
/// A pasted/undone edit never displays another recipe's finished photograph.
enum MobileLibraryPreview {
    private static let lock = NSLock()
    // The rendered defaults changed; an older finished thumbnail need not
    // represent the same recipe in this pipeline.
    private static let rasterVersion = 5
    private struct Key: Encodable {
        let rasterVersion: Int
        let recipe: [String: ParamValue]
        let geometry: MobileGeometry
        let cropRemapsEffects: Bool
        let diBlueCompensation: Bool
        let rawDecoder: String?
    }
    static func url(photo: MobilePhoto, cropRemapsEffects: Bool, diBlueCompensation: Bool,
                    rawDecodeSharpening: Bool = false, rawDecodeLocalContrast: Bool = false,
                    decoderVersion: String = "unavailable", rasterVersion: Int = MobileLibraryPreview.rasterVersion) -> URL {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let decoder = photo.isRAWSource ? RAWDecoder.cacheStamp(version: decoderVersion,
            useSystemLocalContrast: rawDecodeLocalContrast, sharpening: rawDecodeSharpening) : nil
        var recipe = photo.recipe
        // Stale fit metadata is not render input. Use the same effective recipe
        // for cold preheat, grid lookup and the post-render concurrency guard.
        if let decoder { MobileCameraPrep.invalidateDecode(decoder, in: &recipe) }
        let key = Key(rasterVersion: rasterVersion, recipe: recipe, geometry: photo.geometry,
                      cropRemapsEffects: cropRemapsEffects, diBlueCompensation: diBlueCompensation,
                      rawDecoder: decoder)
        let digest = SHA256.hash(data: (try? encoder.encode(key)) ?? Data()).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appendingPathComponent("Silverphase-Previews", isDirectory: true)
            .appendingPathComponent(photo.id.uuidString + "-" + digest + ".jpg")
    }
    // Only the first screen and a small scroll margin. No paths, recipes
    // or pixels in the index. A system update invalidates decoder hints.
    struct LaunchTile: Codable, Equatable, Sendable {
        let id: UUID
        let decoder: String?
    }
    struct LaunchIndex: Codable, Equatable, Sendable {
        static let limit = 48
        let system: String
        let tiles: [LaunchTile]
        // Independent of the 48 preheated bitmaps. Also locate previously
        // developed RAW frames when scrolling beyond the launch window.
        var decoders: [UUID: String]? = nil

        static func load(from url: URL) -> Self? {
            guard let data = try? Data(contentsOf: url),
                  let index = try? JSONDecoder().decode(Self.self, from: data),
                  index.system == ProcessInfo.processInfo.operatingSystemVersionString,
                  index.tiles.count <= limit else { return nil }
            return index
        }
    }

    // Imported originals are immutable. Keep the grid fallback separate from
    // finished previews: it must never satisfy a render, export or quality check.
    static func sourceThumbnail(_ id: UUID) -> URL {
        URL.cachesDirectory.appendingPathComponent("Silverphase-SourceThumbnails", isDirectory: true)
            .appendingPathComponent(id.uuidString + ".jpg")
    }

    // Do not tie up either visible decoder with JPEG encoding. Bound the
    // retained bitmaps during a fast flick. Skipped writes can retry on demand.
    private static let sourceWrites = DispatchQueue(label: "Silverphase.SourceThumbnails", qos: .utility)
    private static let writeSlots = DispatchSemaphore(value: 6)

    static func enqueueSourceThumbnail(_ image: CGImage, id: UUID, original: URL) {
        guard writeSlots.wait(timeout: .now()) == .success else { return }
        sourceWrites.async {
            defer { writeSlots.signal() }
            storeSourceThumbnail(image, id: id, original: original)
        }
    }

#if DEBUG
    static func finishSourceWrites() async {
        await withCheckedContinuation { continuation in
            sourceWrites.async { continuation.resume() }
        }
    }
#endif

    private static func storeSourceThumbnail(_ image: CGImage, id: UUID, original: URL) {
        let url = sourceThumbnail(id)
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(writer), !Task.isCancelled else { return }
        lock.lock(); defer { lock.unlock() }
        // Deletion removes the original before evicting its caches.
        guard FileManager.default.fileExists(atPath: original.path) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (data as Data).write(to: url, options: .atomic)
    }

    static func remove(_ id: UUID) { remove([id]) }

    static func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let prefixes = Set(ids.map { $0.uuidString + "-" })
        lock.lock(); defer { lock.unlock() }
        for id in ids { try? FileManager.default.removeItem(at: sourceThumbnail(id)) }
        let folder = URL.cachesDirectory.appendingPathComponent("Silverphase-Previews", isDirectory: true)
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where prefixes.contains(String(file.lastPathComponent.prefix(37))) {
            try? FileManager.default.removeItem(at: file)
        }
    }
    // These are size-capped JPEG caches, never imported camera originals.
    // Read the current file, not ImageIO's URL state: a failed destination
    // can be replaced at the same path during a later idle pass.
    static func cachedImageSource(at url: URL) -> CGImageSource? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func pixelEdge(at url: URL) -> Int? {
        guard let source = cachedImageSource(at: url),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return max(width, height)
    }

    @discardableResult static func write(_ image: CGImage, to url: URL, source: URL,
                                         longerEdgeOnly: Bool = false) -> Bool {
        writeResult(image, to: url, source: source, longerEdgeOnly: longerEdgeOnly) == .written
    }

    enum WriteResult { case written, alreadySufficient, failed }
    static func writeResult(_ image: CGImage, to url: URL, source: URL, longerEdgeOnly: Bool) -> WriteResult {
        lock.lock(); defer { lock.unlock() }
        let edge = min(LibraryThumbnailSizePolicy.maximumEdge, max(image.width, image.height))
        let previous = pixelEdge(at: url) ?? 0
        guard FileManager.default.fileExists(atPath: source.path) else { return .failed }
        guard previous <= edge, !longerEdgeOnly || previous < edge else { return .alreadySufficient }
        return autoreleasepool {
            do {
                let folder = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let scale = min(1, Double(LibraryThumbnailSizePolicy.maximumEdge) / Double(max(image.width, image.height)))
                let input = MobileSimulationSize.resizeForPreview(CIImage(cgImage: image), scale: scale)
                let context = CIContext(options: [.cacheIntermediates: false])
                defer { context.clearCaches() }
                guard let small = context.createCGImage(input, from: input.extent, format: .RGBA8, colorSpace: image.colorSpace) else { return .failed }
                let data = NSMutableData()
                guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return .failed }
                CGImageDestinationAddImage(writer, small, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                guard CGImageDestinationFinalize(writer) else { return .failed }
                try (data as Data).write(to: url, options: .atomic)
                if !longerEdgeOnly {
                    // iOS can express the same file URL differently; compare names within this directory.
                    for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                        where old.lastPathComponent != url.lastPathComponent &&
                        old.lastPathComponent.hasPrefix(String(url.lastPathComponent.prefix(36)) + "-") {
                        try? FileManager.default.removeItem(at: old)
                    }
                }
                return .written
            } catch { return .failed } // Disposable cache; source and recipe remain authoritative.
        }
    }
}
