#if SILVERPHASE_APP && (DEBUG || SILVERPHASE_SONY_CAMERA_CANDIDATE)
import Foundation

// Version-four Sony card datasets. Interoperability reference: Alpha GPS
// SonyContentCatalog.kt, 69155325a2665e560dcf8f9352d7b26c7aa8d797 (GPL-3.0).
enum MobileSonyCardCatalog {
    struct Companion: Equatable, Sendable {
        let id: UInt64
        let name: String
        let size: Int
        let pixelWidth: Int
        let pixelHeight: Int
    }
    struct Entry: Equatable, Sendable {
        let id: UInt64
        let name: String
        let size: Int
        let created: UInt64
        let modified: UInt64
        let localCreated: UInt64
        let ratingRaw: UInt32
        let protectRaw: UInt32
        let pixelWidth: Int
        let pixelHeight: Int

        var companion: Companion? = nil
        var isCompanion = false

        func matchesOriginal(_ other: Self) -> Bool {
            id == other.id && name == other.name && size == other.size
                && created == other.created && modified == other.modified && localCreated == other.localCreated
                && pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight
        }
    }
    struct Batch: Sendable {
        let identity: Data
        let records: Int
        let lastTimestamp: UInt64?
        let entries: [Entry]
    }
    enum Failure: Error { case malformed }
    private struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - offset else { throw Failure.malformed }
            let start = offset
            offset += count
            return data.subdata(in: start..<offset)
        }

        mutating func uint(_ width: Int) throws -> UInt64 {
            let value = try bytes(width)
            return value.enumerated().reduce(0) { $0 | UInt64($1.element) << ($1.offset * 8) }
        }

        mutating func bounded(_ max: Int) throws -> Int {
            let value = try uint(4)
            guard value <= UInt64(max) else { throw Failure.malformed }
            return Int(value)
        }
    }

    static func operations(_ data: Data) throws -> Set<UInt16> {
        var r = Reader(data: data)
        _ = try r.bytes(8)
        let extensionLength = Int(try r.uint(1))
        _ = try r.bytes(extensionLength * 2 + 2)
        let count = try r.bounded(4096)
        var result: Set<UInt16> = []
        for _ in 0..<count { result.insert(UInt16(try r.uint(2))) }
        return result
    }

    static func serverMajor(_ data: Data) -> Int? {
        guard data.count <= 65_536, let xml = String(data: data, encoding: .utf8) else { return nil }
        let body = xml.replacingOccurrences(of: "(?s)<!--.*?-->", with: "", options: .regularExpression)
        guard !body.contains("<!"), let regex = try? NSRegularExpression(
            pattern: #"<((?:[A-Za-z_][\w.-]*:)?X_ServerVersion)(?:\s+[^<>]*)?>\s*([0-9]+)(?:\.[0-9]+)?\s*</\1\s*>"#) else { return nil }
        let matches = regex.matches(in: body, range: NSRange(body.startIndex..., in: body))
        guard matches.count == 1, let range = Range(matches[0].range(at: 2), in: body) else { return nil }
        return Int(body[range])
    }

    static func dates(_ data: Data) throws -> [UInt64] {
        var r = Reader(data: data)
        let count = try r.bounded(100_000)
        guard data.count == 4 + count * 8 else { throw Failure.malformed }
        var result = Set<UInt64>()
        for _ in 0..<count {
            let value = try r.uint(8)
            guard value < UInt64(Int64.max) - 86_400_000 else { throw Failure.malformed }
            result.insert(value - value % 86_400_000)
        }
        return result.sorted(by: >)
    }

    static func parse(_ data: Data, localTime: Bool) throws -> Batch {
        guard data.count <= 2 * 1024 * 1024 else { throw Failure.malformed }
        var r = Reader(data: data)
        _ = try r.bytes(12)
        let identity = try r.bytes(128)
        guard try r.uint(4) == 1 else { throw Failure.malformed }
        let records = try r.bounded(1000)
        var results: [Entry] = []
        var ids = Set<UInt64>()
        var last: UInt64?
        for _ in 0..<records {
            _ = try r.bytes(4)
            let content = try r.uint(4)
            _ = try r.bytes(20)
            let created = try r.uint(8), modified = try r.uint(8), local = try r.uint(8)
            guard [created, modified, local].allSatisfy({ $0 < UInt64(Int64.max) }) else { throw Failure.malformed }
            let timestamp = localTime ? local : created
            if let previous = last { last = max(previous, timestamp) } else { last = timestamp }
            _ = try r.uint(8)
            // The v4 reference documents two adjacent fields. Keep their
            // wire values until the camera verifies the rating/protect domains.
            let ratingRaw = UInt32(try r.uint(4))
            let protectRaw = UInt32(try r.uint(4))
            let dummy = try r.uint(4) != 0
            let marks = try r.bounded(4096)
            _ = try r.bytes(marks)
            let fileCount = try r.bounded(64)
            let recordStart = results.count
            for _ in 0..<fileCount {
                let file = try r.uint(2)
                _ = try r.bytes(2)
                let pathLength = try r.bounded(4096)
                let pathBytes = try r.bytes(pathLength)
                guard let path = String(data: pathBytes, encoding: .utf8) else { throw Failure.malformed }
                let format = try r.uint(4), size = try r.uint(8)
                _ = try r.bytes(32)
                // Sony v4 file record: optional still-image parameters follow the UMID.
                // Unknown/invalid sizes must not invalidate an otherwise usable card item.
                var width = 0, height = 0
                if try r.uint(4) != 0 {
                    let w = try r.uint(4), h = try r.uint(4)
                    if (1...200_000).contains(w), (1...200_000).contains(h) {
                        width = Int(w); height = Int(h)
                    }
                }
                if try r.uint(4) != 0 { _ = try r.bytes(76) }
                if try r.uint(4) != 0 { _ = try r.bytes(16) }
                guard !dummy, (1...3).contains(file), (1...(256 * 1024 * 1024)).contains(size),
                      format == 0xb101 || format == 0x3801 || format == 0xb110 else { continue }
                let filename = path.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                    .split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
                let ext = (filename as NSString).pathExtension.lowercased()
                guard !filename.isEmpty, filename.utf8.count <= 200,
                      filename.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
                      (format == 0xb101 && ext == "arw") || (format == 0x3801 && ["jpg","jpeg"].contains(ext)) ||
                      (format == 0xb110 && ["heif","heic","hif"].contains(ext)) else { continue }
                let id = (UInt64(1) << 56) | file << 32 | content
                guard ids.insert(id).inserted else { throw Failure.malformed }
                results.append(.init(id: id, name: filename, size: Int(size), created: created,
                                     modified: modified, localCreated: local, ratingRaw: ratingRaw, protectRaw: protectRaw,
                                     pixelWidth: width, pixelHeight: height))
            }
            // Only pair two verified files from the same Sony capture record.
            // Never infer relationships by filename, timestamps or nearby IDs.
            if fileCount == 2, results.count == recordStart + 2 {
                let pair = recordStart..<(recordStart + 2)
                if let raw = pair.first(where: { (results[$0].name as NSString).pathExtension.lowercased() == "arw" }),
                   let direct = pair.first(where: { $0 != raw && (results[$0].name as NSString).pathExtension.lowercased() != "arw" }) {
                    let alternate = results[direct]
                    results[raw].companion = .init(id: alternate.id, name: alternate.name, size: alternate.size,
                        pixelWidth: alternate.pixelWidth, pixelHeight: alternate.pixelHeight)
                    results[direct].isCompanion = true
                }
            }
        }
        guard r.offset == data.count else { throw Failure.malformed }
        return .init(identity: identity, records: records, lastTimestamp: last, entries: results)
    }
}
#endif
