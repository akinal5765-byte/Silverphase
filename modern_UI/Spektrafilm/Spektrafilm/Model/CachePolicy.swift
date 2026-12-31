import Foundation
import CryptoKit

enum CacheKind: String, Codable, Hashable, Sendable {
    case decode
    case source
    case printLive = "print_live"
    case printFull = "print_full"
    case thumbnail
}

enum CacheTier: String, Codable, Hashable, Sendable {
    case live
    case full
}

/// One key for the RAM heap and the disk index. `sourceIdentity` is the
/// inode/volume/size/mtime identity; `configuration` is the encoded decode or
/// print configuration that changes pixels.
struct CacheKey: Codable, Hashable, Sendable {
    static let formatVersion = 2

    let version: Int
    let kind: CacheKind
    let sourceIdentity: String
    let configuration: String
    let tier: CacheTier?
    let previewLongEdge: Int?
    let engineVersion: String

    init(kind: CacheKind, sourceIdentity: String, configuration: String,
         tier: CacheTier? = nil, previewLongEdge: Int? = nil,
         engineVersion: String, version: Int = CacheKey.formatVersion) {
        self.version = version
        self.kind = kind
        self.sourceIdentity = sourceIdentity
        self.configuration = configuration
        self.tier = tier
        self.previewLongEdge = previewLongEdge
        self.engineVersion = engineVersion
    }

    /// File identity without the path, so a rename is a hit and modification
    /// elsewhere is a miss.
    static func sourceIdentity(for url: URL) -> String {
        verifiedSourceIdentity(for: url) ?? url.standardizedFileURL.path
    }

    /// A path is useful for indexing an absent source, but cannot certify
    /// pixels. Read fresh attributes even when the URL was kept by Finder or
    /// the filmstrip across an in-place edit or an atomic replacement.
    static func verifiedSourceIdentity(for url: URL) -> String? {
        if url.pathExtension.lowercased() == HalfFramePair.fileExtension {
            guard let pair = HalfFramePair.load(url), let data = try? Data(contentsOf: url) else { return nil }
            let holes = [pair.left, pair.right].compactMap { $0 }
            let dependencies = holes.compactMap { verifiedSourceIdentity(for: $0.url) }
            guard dependencies.count == holes.count else { return nil }
            return SHA256.hash(data: data + Data(dependencies.joined(separator: "|").utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        return fileIdentity(for: url)
    }

    static func fileIdentity(for url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              let volume = attributes[.systemNumber] as? NSNumber,
              let file = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(volume.uint64Value)|\(file.uint64Value)|\(size.uint64Value)|\(modified.timeIntervalSince1970)"
    }

    static func encodedConfiguration<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try! encoder.encode(value), as: UTF8.self)
    }
}

/// The mutable half of one cache value. Both the RAM entry and the SQLite row
/// rank through `priority(clock:)`.
struct CacheValue: Equatable, Sendable {
    var hits: Int
    let costMs: Double
    let bytes: Int
    var lastUsed: Double

    init(hits: Int = 0, costMs: Double, bytes: Int, lastUsed: Double) {
        self.hits = hits
        self.costMs = costMs
        self.bytes = bytes
        self.lastUsed = lastUsed
    }

    func priority(clock: Double) -> Double {
        gdsfPriority(hits: hits, costMs: costMs, bytes: bytes, clock: clock)
    }

    mutating func hit(at clock: Double) {
        hits += 1
        lastUsed = clock
    }
}

/// GDSF-shaped value density from IMPL §6.3. `clock` is the priority of the
/// last evicted entry, and prevents an old high-value entry from becoming
/// immortal.
func gdsfPriority(hits: Int, costMs: Double, bytes: Int, clock: Double) -> Double {
    clock + Double(max(1, hits)) * max(0, costMs) / (Double(max(1, bytes)) / 1_000_000)
}
