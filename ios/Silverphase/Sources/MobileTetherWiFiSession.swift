#if SILVERPHASE_APP && (DEBUG || SILVERPHASE_SONY_CAMERA_CANDIDATE)
import Foundation
import Network

struct MobileTetherWiFiPhoto: Sendable, Identifiable {
    let id: UInt64
    let name: String
    let byteCount: Int
    var capturedAt: Date? = nil
    // Sony gives the camera's local capture date separately from the timestamp.
    var cameraDay: DateComponents? = nil
    var cameraRatingRaw: UInt32? = nil
    var cameraProtectRaw: UInt32? = nil
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var companion: MobileSonyCardCatalog.Companion? = nil

    var importMarks: MobileImportedPhotoMarks { .init(ratingRaw: cameraRatingRaw, protectRaw: cameraProtectRaw) }

    var filterDate: Date? {
        if let cameraDay, let date = Calendar(identifier: .gregorian).date(from: cameraDay) { return date }
        return capturedAt
    }
}

/// Debug-only PTP/IP transport. Standard sessions remain available to the old
/// manual diagnostic; the Sony lab uses the verified direct Wi-Fi gateway
/// and a capability-gated, read-only firmware v4 catalogue path.
actor MobileTetherWiFiSession {
    enum Failure: LocalizedError {
        case invalidAddress, timedOut, disconnected, malformed, limit, busy
        case pairingRejected, operationRejected(UInt16), changed, destinationExists

        var errorDescription: String? {
            switch self {
            case .invalidAddress: "Enter the camera’s local IPv4 address after joining its Wi-Fi network."
            case .timedOut: "The camera did not respond in time."
            case .disconnected: "The camera disconnected."
            case .malformed: "The camera returned an invalid PTP/IP response."
            case .limit: "The camera response exceeded this test build’s transfer limits."
            case .busy: "Another camera operation is taking too long."
            case .pairingRejected: "The camera did not accept this PTP/IP session. Use the camera’s documented transfer mode and pairing."
            case let .operationRejected(code): String(format: "The camera rejected the read operation (0x%04X).", code)
            case .changed: "The selected camera file changed. Refresh the camera catalogue."
            case .destinationExists: "The import destination already exists."
            }
        }
    }

    private enum Operation: UInt16 {
        case deviceInfo = 0x1001, sonySession = 0x9210, sonyConnect = 0x9201, sonyExtended = 0x9202
        case sonyVersion = 0x9216, sonyDescription = 0x923a, sonyDates = 0x923b, sonyList = 0x923c
        case sonyRead = 0x923d, sonyThumb = 0x923e
        case openSession = 0x1002, closeSession = 0x1003, getStorageIDs = 0x1004, getObjectHandles = 0x1007
        case getObjectInfo = 0x1008, getObject = 0x1009, getThumb = 0x100A
    }

    private static let metaLimit = 8 * 1024 * 1024
    private static let originalLimit = 256 * 1024 * 1024
    private static let pageSize = 20
    private static let knownExtensions: Set<String> = [
        "arw", "jpg", "jpeg", "heic", "heif", "dng", "nef", "nrw",
        "raf", "cr2", "cr3", "rw2", "orf", "pef", "srw", "tif", "tiff"
    ]

    private let command: MobileTetherWiFiWire
    private let event: MobileTetherWiFiWire
    private var eventPump: Task<Void, Never>?
    private var transaction: UInt32 = 0
    private var busy = false
    private(set) var closed = false

    private var modernSony = false
    private var sessionOpen = false
    private var responseParameters: [UInt32] = []
    private var sonyDays: [UInt64]?
    private var sonyPending: [MobileTetherWiFiPhoto] = []
    private var sonyFiles: [UInt64: MobileSonyCardCatalog.Entry] = [:]
    private var sonyIdentity: Data?
    private var sonyDateIndex = false

    private var storageIDs: [UInt32]?
    private var storageCursor = 0
    private var handles: [UInt32] = []
    private var handleCursor = 0
    private var seenHandles: Set<UInt32> = []

    private init(command: MobileTetherWiFiWire, event: MobileTetherWiFiWire) {
        self.command = command
        self.event = event
    }

    static func connect(host: String) async throws -> MobileTetherWiFiSession {
        try await openTransport(host: host, clientID: UUID(), sony: false)
    }

    static func connectSony(host: String, clientID: UUID) async throws -> MobileTetherWiFiSession {
        try await openTransport(host: host, clientID: clientID, sony: true)
    }

    private static func openTransport(host: String, clientID: UUID, sony: Bool) async throws -> MobileTetherWiFiSession {
        let address = try privateIPv4(host)
        let command = MobileTetherWiFiWire(address)
        let event = MobileTetherWiFiWire(address)
        let deadline = DispatchTime.now() + .seconds(16)
        do {
            try await command.start(deadline)
            var uuid = clientID.uuid
            var hello = withUnsafeBytes(of: &uuid) { Data($0) }
            for codeUnit in "Silverphase".utf16 { hello.appendInteger(codeUnit) }
            hello.appendInteger(UInt16(0))
            hello.appendInteger(UInt32(0x10000))
            try await command.sendPacket(kind: 1, body: hello, deadline: deadline)
            let ack = try await command.readSmallPacket(max: 1_024, deadline: deadline)
            guard ack.kind != 5 else { throw Failure.pairingRejected }
            guard ack.kind == 2, ack.body.count >= 26, (ack.body.count - 24).isMultiple(of: 2),
                  try ack.body.integer(at: ack.body.count - 6, as: UInt16.self) == 0 else {
                throw Failure.malformed
            }
            try await event.start(deadline)
            try await event.sendPacket(kind: 3, body: Data(ack.body.prefix(4)), deadline: deadline)
            let eventAck = try await event.readSmallPacket(max: 64, deadline: deadline)
            guard eventAck.kind != 5 else { throw Failure.pairingRejected }
            guard eventAck.kind == 4, eventAck.body.isEmpty else { throw Failure.malformed }

            let session = MobileTetherWiFiSession(command: command, event: event)
            try await session.activate(deadline, sony: sony)
            return session
        } catch {
            command.cancel()
            event.cancel()
            throw error
        }
    }

    private func activate(_ deadline: DispatchTime, sony: Bool) async throws {
        eventPump = Task.detached {
            [event, command] in
            do {
                while !Task.isCancelled {
                    let deadline = DispatchTime.now() + .seconds(900)
                    let packet = try await event.readSmallPacket(max: 64, deadline: deadline)
                    // Do not synchronize camera settings or object status from events.
                    switch packet.kind {
                    case 8: continue
                    case 13 where packet.body.isEmpty:
                        try await event.sendPacket(kind: 14, body: Data(), deadline: .now() + .seconds(5))
                    case 14 where packet.body.isEmpty: continue
                    default: throw Failure.malformed
                    }
                }
            } catch {
                event.cancel()
                command.cancel()
            }
        }
        if sony {
            do {
                try await initializeSony()
            } catch {
                await close()
                throw error
            }
        } else {
            _ = try await request(.openSession, parameters: [1], limit: 0, deadline: deadline)
            sessionOpen = true
        }
    }

    private func initializeSony() async throws {
        let limit = 65_536
        let deadline = DispatchTime.now() + .seconds(25)
        let info = try await request(.deviceInfo, limit: limit, deadline: deadline)
        let ops = try MobileSonyCardCatalog.operations(info)
        guard Set<UInt16>([0x9201, 0x9202, 0x9210, 0x923a, 0x923c, 0x923d]).isSubset(of: ops) else {
            throw Failure.operationRejected(0x2005)
        }
        _ = try await request(.sonyDescription, parameters: [1], limit: limit, deadline: deadline)
        let did = try await request(.sonyDescription, parameters: [2], limit: limit, deadline: deadline)
        guard let version = MobileSonyCardCatalog.serverMajor(did), version >= 4 else {
            throw Failure.operationRejected(0x2005)
        }
        _ = try await request(.sonySession, parameters: [1, 2], limit: 0, deadline: deadline)
        sessionOpen = true
        for step: UInt32 in [1, 2] {
            _ = try await request(.sonyConnect, parameters: [step, 0, 0], limit: limit, deadline: deadline)
        }
        var vendorVersion: UInt32 = 0
        if ops.contains(0x9216) {
            _ = try await request(.sonyVersion, limit: 0, deadline: deadline)
            vendorVersion = responseParameters.first ?? 0
        }
        _ = try await request(.sonyExtended, parameters: vendorVersion >= 310 ? [300, 1] : [300],
                              limit: limit, deadline: deadline)
        _ = try await request(.sonyConnect, parameters: [3, 0, 0], limit: limit, deadline: deadline)
        modernSony = true
        sonyDateIndex = ops.contains(0x923b)
    }

    private func sonyFetch(_ time: UInt64, count: UInt32, deadline: DispatchTime) async throws -> MobileSonyCardCatalog.Batch {
        let data = try await request(.sonyList, parameters: Self.parts(time) + [count, 1, sonyDateIndex ? 1 : 0],
                                     limit: 2 * 1024 * 1024, deadline: deadline)
        let batch = try MobileSonyCardCatalog.parse(data, localTime: sonyDateIndex)
        guard sonyIdentity == nil || sonyIdentity == batch.identity else { throw Failure.changed }
        sonyIdentity = batch.identity
        return batch
    }

    private static func parts(_ v: UInt64) -> [UInt32] {
        [UInt32(truncatingIfNeeded: v), UInt32(v >> 32)]
    }

    private func sonyCatalogueDay(_ day: UInt64, deadline: DispatchTime) async throws -> [MobileTetherWiFiPhoto] {
        let batch = try await sonyFetch(day, count: 1000, deadline: deadline)
        let dayEnd = day + 86_400_000
        // Refuse partial days rather than silently giving an incomplete selection.
        if batch.records == 1000, !sonyDateIndex || (batch.lastTimestamp ?? 0) < dayEnd {
            throw Failure.limit
        }
        var cameraCalendar = Calendar(identifier: .gregorian)
        cameraCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return try batch.entries.sorted(by: { $0.localCreated > $1.localCreated }).compactMap { entry in
            if sonyDateIndex, !(day..<dayEnd).contains(entry.localCreated) { return nil }
            guard sonyFiles[entry.id] != nil || sonyFiles.count < 100_000 else { throw Failure.limit }
            sonyFiles[entry.id] = entry
            if entry.isCompanion { return nil }
            let date = entry.created > 0 ? Date(timeIntervalSince1970: Double(entry.created) / 1000) : nil
            let cameraDay = entry.localCreated > 0 ? cameraCalendar.dateComponents([.year, .month, .day],
                from: Date(timeIntervalSince1970: Double(entry.localCreated) / 1000)) : nil
            return .init(id: entry.id, name: entry.name, byteCount: entry.size, capturedAt: date,
                         cameraDay: cameraDay, cameraRatingRaw: entry.ratingRaw, cameraProtectRaw: entry.protectRaw,
                         pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight, companion: entry.companion)
        }
    }

    // The date index uses the camera's wall calendar, represented as a UTC
    // midnight bucket. Never send the phone's local midnight instant as-is.
    func photos(on day: Date) async throws -> [MobileTetherWiFiPhoto]? {
        guard modernSony, sonyDateIndex else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        let dateComponents = gregorian.dateComponents([.year, .month, .day], from: day)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let absolute = gregorian.date(from: dateComponents) else { return [] }
        let seconds = absolute.timeIntervalSince1970
        guard seconds >= 0, seconds < 4_200_000_000 else { return [] }
        try await reserve()
        defer { busy = false }
        return try await sonyCatalogueDay(UInt64(seconds) * 1000, deadline: .now() + .seconds(20))
    }

    private func nextSonyPage() async throws -> [MobileTetherWiFiPhoto] {
        let deadline = DispatchTime.now() + .seconds(35)
        if sonyDays == nil {
            if sonyDateIndex {
                let dates = try await request(.sonyDates, parameters: [1], limit: 800_004, deadline: deadline)
                sonyDays = try MobileSonyCardCatalog.dates(dates)
            } else { sonyDays = [0] }
        }
        while sonyPending.count < Self.pageSize, let day = sonyDays?.first {
            sonyPending += try await sonyCatalogueDay(day, deadline: deadline)
            sonyDays?.removeFirst()
        }
        let result = Array(sonyPending.prefix(Self.pageSize))
        sonyPending.removeFirst(result.count)
        return result
    }

    func nextPage() async throws -> [MobileTetherWiFiPhoto] {
        try await reserve()
        defer { busy = false }
        do {
            if modernSony { return try await nextSonyPage() }
            let deadline = DispatchTime.now() + .seconds(35)
            if storageIDs == nil {
                let data = try await request(.getStorageIDs, limit: 4 + 4 * 64, deadline: deadline)
                storageIDs = try Self.decodeIDs(data, limit: 64)
            }
            guard let storageIDs else { throw Failure.malformed }
            var page: [MobileTetherWiFiPhoto] = []
            while page.count < Self.pageSize {
                if handleCursor == handles.count {
                    guard storageCursor < storageIDs.count else { break }
                    let storage = storageIDs[storageCursor]
                    storageCursor += 1
                    let data = try await request(.getObjectHandles, parameters: [storage, 0, 0],
                                                 limit: 400_004, deadline: deadline)
                    handles = try Self.decodeIDs(data, limit: 100_000)
                    handleCursor = 0
                    continue
                }
                let handle = handles[handleCursor]
                handleCursor += 1
                guard seenHandles.insert(handle).inserted else { continue }
                guard seenHandles.count <= 100_000 else { throw Failure.limit }
                let data = try await request(.getObjectInfo, parameters: [handle],
                                             limit: 65_536, deadline: deadline)
                let object = try Self.decodeObjectInfo(data, id: handle)
                if let object { page.append(object) }
            }
            return page
        } catch {
            stop()
            throw error
        }
    }

    func thumbnail(_ photo: MobileTetherWiFiPhoto) async throws -> Data {
        try await reserve()
        defer { busy = false }
        do {
            let data = try await request(modernSony ? .sonyThumb : .getThumb,
                                         parameters: modernSony ? Self.parts(photo.id) + [1] : [UInt32(photo.id)],
                                         limit: Self.metaLimit, deadline: .now() + .seconds(12))
            guard !data.isEmpty else { throw Failure.malformed }
            return data
        } catch Failure.operationRejected(let code) {
            if code == 0x2003 || code == 0x2004 || code == 0x201e { stop() }
            throw Failure.operationRejected(code)
        } catch {
            stop()
            throw error
        }
    }

    // Camera-provided viewing rendition only. Swiping must not download
    // originals or add anything to the local library.
    func preview(_ photo: MobileTetherWiFiPhoto) async throws -> Data {
        guard modernSony else { return try await thumbnail(photo) }
        try await reserve()
        defer { busy = false }
        do {
            return try await request(.sonyThumb, parameters: Self.parts(photo.id) + [2],
                                     limit: 8 * 1024 * 1024, deadline: .now() + .seconds(9))
        } catch let Failure.operationRejected(code) {
            if code == 0x2003 || code == 0x2004 || code == 0x201e { stop() }
            throw Failure.operationRejected(code)
        } catch {
            stop()
            throw error
        }
    }

    func download(_ photo: MobileTetherWiFiPhoto, to destination: URL,
                  progress: (@MainActor @Sendable (Int) -> Void)? = nil) async throws -> MobileImportedPhotoMarks {
        try await reserve()
        defer { busy = false }
        guard (1...Self.originalLimit).contains(photo.byteCount) else { throw Failure.limit }
        guard destination.isFileURL else { throw Failure.malformed }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw Failure.destinationExists }

        do {
            var marks = MobileImportedPhotoMarks()
            if modernSony {
                guard let expected = sonyFiles[photo.id] else { throw Failure.changed }
                let batch = try await sonyFetch(sonyDateIndex ? expected.localCreated : expected.created, count: 1000,
                                                deadline: .now() + .seconds(15))
                // Revalidate the same original, but do not reject independent
                // mark changes. Take the actual marks paired with this transfer.
                guard let actual = batch.entries.first(where: { $0.matchesOriginal(expected) }) else {
                    throw Failure.changed
                }
                marks = .init(ratingRaw: actual.ratingRaw, protectRaw: actual.protectRaw)
            } else {
                let handle = UInt32(photo.id)
                let data = try await request(.getObjectInfo, parameters: [handle], limit: 65_536,
                                             deadline: .now() + .seconds(12))
                guard let current = try Self.decodeObjectInfo(data, id: handle),
                      current.name == photo.name, current.byteCount == photo.byteCount else { throw Failure.changed }
            }
            let staging = destination.deletingLastPathComponent()
                .appendingPathComponent(".silverphase-\(UUID().uuidString).part")
            guard fm.createFile(atPath: staging.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            defer { try? fm.removeItem(at: staging) }
            let file = try FileHandle(forUpdating: staging)
            defer { try? file.close() }
            let deadline = DispatchTime.now() + .seconds(180)
            if modernSony {
                guard let expected = sonyFiles[photo.id] else { throw Failure.changed }
                var offset = 0
                while offset < photo.byteCount {
                    let count = min(2 * 1024 * 1024, photo.byteCount - offset)
                    let chunk = try await request(.sonyRead, parameters: Self.parts(photo.id) + Self.parts(UInt64(offset)) + [UInt32(count)],
                                                  limit: count, expectedLength: count, deadline: deadline)
                    if responseParameters.count >= 2 {
                        let timestamp = UInt64(responseParameters[0]) | UInt64(responseParameters[1]) << 32
                        guard timestamp <= expected.modified else { throw Failure.changed }
                    }
                    try file.write(contentsOf: chunk)
                    offset += chunk.count
                    await progress?(offset)
                }
            } else {
                _ = try await request(.getObject, parameters: [UInt32(photo.id)], limit: photo.byteCount,
                                      expectedLength: photo.byteCount, file: file, progress: progress, deadline: deadline)
            }
            let ext = (photo.name as NSString).pathExtension.lowercased()
            if ext == "arw" {
                try file.seek(toOffset: 0)
                let signature = try file.read(upToCount: 4)
                guard signature == Data([0x49, 0x49, 0x2a, 0]) ||
                        signature == Data([0x4d, 0x4d, 0, 0x2a]) else { throw Failure.malformed }
            }
            try file.close()
            try Task.checkCancellation()
            guard !closed else { throw Failure.disconnected }
            try fm.moveItem(at: staging, to: destination)
            return marks
        } catch {
            stop()
            throw error
        }
    }

    func close() async {
        // Close a quiet session cleanly so cameras can accept the next client.
        // An in-flight operation must instead retire both channels immediately.
        if !closed, !busy, sessionOpen {
            busy = true
            _ = try? await request(.closeSession, limit: 0, deadline: .now() + .seconds(1))
        }
        stop()
    }

    private func stop() {
        closed = true
        eventPump?.cancel()
        eventPump = nil
        command.cancel()
        event.cancel()
    }

    private func reserve() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(25))
        while busy {
            guard !closed else { throw Failure.disconnected }
            guard clock.now < deadline else { throw Failure.busy }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard !closed else { throw Failure.disconnected }
        busy = true
    }

    private func request(_ op: Operation, parameters: [UInt32] = [], limit: Int,
                         expectedLength: Int? = nil, file: FileHandle? = nil,
                         progress: (@MainActor @Sendable (Int) -> Void)? = nil,
                         deadline: DispatchTime) async throws -> Data {
        try Task.checkCancellation()
        guard !closed, transaction < UInt32.max else { throw Failure.disconnected }
        let id = transaction
        transaction += 1
        var body = Data()
        body.appendInteger(UInt32(1)) // no data, or camera-to-phone data
        body.appendInteger(op.rawValue)
        body.appendInteger(id)
        for p in parameters { body.appendInteger(p) }
        try await command.sendPacket(kind: 6, body: body, deadline: deadline)
        let expectsData = limit > 0
        responseParameters = []
        var total: Int?
        var lastReported = 0
        var transferred = 0
        var ended = false
        var result = Data()
        while true {
            let packet = try await command.readHeader(deadline)
            switch packet.kind {
            case 7:
                guard (6...26).contains(packet.length), (packet.length - 6).isMultiple(of: 4) else {
                    throw Failure.malformed
                }
                let response = try await command.readExactly(packet.length, deadline)
                let code = try response.integer(at: 0, as: UInt16.self)
                guard try response.integer(at: 2, as: UInt32.self) == id else { throw Failure.malformed }
                guard code == 0x2001 else {
                    guard total == nil || ended else { throw Failure.malformed }
                    throw Failure.operationRejected(code)
                }
                if expectsData {
                    guard ended, total == transferred else { throw Failure.malformed }
                } else {
                    guard total == nil else { throw Failure.malformed }
                }
                for offset in stride(from: 6, to: response.count, by: 4) {
                    responseParameters.append(try response.integer(at: offset, as: UInt32.self))
                }
                return result
            case 9:
                guard total == nil, expectsData, packet.length == 12 else { throw Failure.malformed }
                let start = try await command.readExactly(12, deadline)
                guard try start.integer(at: 0, as: UInt32.self) == id else { throw Failure.malformed }
                let announced = try start.integer(at: 4, as: UInt64.self)
                guard announced <= UInt64(limit) else { throw Failure.limit }
                total = Int(announced)
                guard expectedLength == nil || total == expectedLength else { throw Failure.changed }
            case 10, 12:
                guard let total, !ended, packet.length >= 4,
                      packet.length - 4 <= total - transferred,
                      packet.kind == 12 || packet.length > 4 else { throw Failure.malformed }
                let streamID = try await command.readExactly(4, deadline)
                guard try streamID.integer(at: 0, as: UInt32.self) == id else { throw Failure.malformed }
                var remaining = packet.length - 4
                transferred += remaining
                while remaining > 0 {
                    let chunk = try await command.readExactly(min(remaining, 64 * 1024), deadline)
                    if let file { try file.write(contentsOf: chunk) } else { result.append(chunk) }
                    remaining -= chunk.count
                    let bytes = transferred - remaining
                    if let progress, (bytes == total || bytes - lastReported >= 2 * 1024 * 1024) {
                        lastReported = bytes
                        await progress(bytes)
                    }
                }
                ended = packet.kind == 12
            default:
                throw Failure.malformed
            }
        }
    }

    // Internal for fixture validation; no side effects.
    static func privateIPv4(_ input: String) throws -> IPv4Address {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4, let ip = IPv4Address(raw) else { throw Failure.invalidAddress }
        let octets = Array(ip.rawValue)
        guard octets.count == 4 else { throw Failure.invalidAddress }
        let a = octets[0], b = octets[1]
        guard a == 10 || (a == 172 && (16...31).contains(b)) ||
              (a == 192 && b == 168) || (a == 169 && b == 254) else { throw Failure.invalidAddress }
        return ip
    }

    static func decodeIDs(_ data: Data, limit: Int) throws -> [UInt32] {
        let count = Int(try data.integer(at: 0, as: UInt32.self))
        guard count <= limit else { throw Failure.limit }
        guard data.count == 4 + 4 * count else { throw Failure.malformed }
        return try (0..<count).map { try data.integer(at: 4 + 4 * $0, as: UInt32.self) }
    }

    static func decodeObjectInfo(_ data: Data, id: UInt32) throws -> MobileTetherWiFiPhoto? {
        guard data.count >= 53 else { throw Failure.malformed }
        guard try data.integer(at: 4, as: UInt16.self) != 0x3001 else { return nil }
        let length = Int(data[52]) * 2
        guard length > 2 else { return nil }
        guard data.count >= 53 + length, try data.integer(at: 51 + length, as: UInt16.self) == 0,
              let name = String(data: data[53..<(51 + length)], encoding: .utf16LittleEndian) else {
            throw Failure.malformed
        }
        let stem = name as NSString
        guard !name.contains("/"), !name.contains("\\"), !name.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }), knownExtensions.contains(stem.pathExtension.lowercased()) else { return nil }
        let bytes = Int(try data.integer(at: 8, as: UInt32.self))
        guard (1...originalLimit).contains(bytes) else { return nil }
        return .init(id: UInt64(id), name: name, byteCount: bytes)
    }
}

nonisolated private final class MobileTetherWiFiWire: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "Silverphase.PTPIP.wifi")
    private typealias Failure = MobileTetherWiFiSession.Failure

    init(_ address: IPv4Address) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        connection = NWConnection(host: .ipv4(address), port: 15740, using: parameters)
    }

    func start(_ deadline: DispatchTime) async throws {
        try await attempt(deadline) { [connection, queue] (done: MobileTetherWiFiOneShot<Void>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: done.finish(.success(()))
                case let .failed(error): done.finish(.failure(error))
                case .cancelled: done.finish(.failure(Failure.disconnected))
                default: break  // .waiting is bounded by the connection deadline
                }
            }
            connection.start(queue: queue)
        }
        connection.stateUpdateHandler = nil
    }

    func cancel() {
        connection.cancel()
    }

    func readHeader(_ deadline: DispatchTime) async throws -> (kind: UInt32, length: Int) {
        let header = try await readExactly(8, deadline)
        let size = Int(try header.integer(at: 0, as: UInt32.self))
        guard size >= 8 else { throw Failure.malformed }
        return (try header.integer(at: 4, as: UInt32.self), size - 8)
    }

    func readSmallPacket(max: Int, deadline: DispatchTime) async throws -> (kind: UInt32, body: Data) {
        let header = try await readHeader(deadline)
        guard header.length <= max else { throw Failure.limit }
        return (header.kind, try await readExactly(header.length, deadline))
    }

    func sendPacket(kind: UInt32, body: Data, deadline: DispatchTime) async throws {
        var data = Data()
        data.appendInteger(UInt32(8 + body.count))
        data.appendInteger(kind)
        data.append(body)
        try await attempt(deadline) { [connection, data] (done: MobileTetherWiFiOneShot<Void>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.finish(.failure(error)) } else { done.finish(.success(())) }
            })
        }
    }

    func readExactly(_ count: Int, _ deadline: DispatchTime) async throws -> Data {
        var result = Data()
        while result.count < count {
            let wanted = count - result.count
            let received: Data = try await attempt(deadline) { [connection] done in
                connection.receive(minimumIncompleteLength: wanted, maximumLength: wanted) { data, _, _, error in
                    if let error { done.finish(.failure(error)) }
                    else if let data, !data.isEmpty { done.finish(.success(Data(data))) }
                    else { done.finish(.failure(Failure.disconnected)) }
                }
            }
            result.append(received)
        }
        return result
    }

    private func attempt<T: Sendable>(
        _ deadline: DispatchTime,
        operation: @Sendable (MobileTetherWiFiOneShot<T>) -> Void
    ) async throws -> T {
        try Task.checkCancellation()
        guard DispatchTime.now() < deadline else { throw Failure.timedOut }
        let done = MobileTetherWiFiOneShot<T>()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: deadline)
        timer.setEventHandler { [connection] in
            if done.finish(.failure(Failure.timedOut)) { connection.cancel() }
        }
        timer.resume()
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if done.install(continuation) { operation(done) }
            }
        } onCancel: { [connection] in
            if done.finish(.failure(CancellationError())) { connection.cancel() }
        }
    }
}

// Multiple terminal callbacks can race. A cancelled/timed-out operation must
// wake its caller exactly once and never send later traffic on a stale socket.
nonisolated private final class MobileTetherWiFiOneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, any Error>?
    private var continuation: CheckedContinuation<T, any Error>?

    func install(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    @discardableResult
    func finish(_ result: Result<T, any Error>) -> Bool {
        lock.lock()
        if self.result != nil {
            lock.unlock()
            return false
        }
        self.result = result
        let waiter = continuation
        continuation = nil
        lock.unlock()
        waiter?.resume(with: result)
        return true
    }
}

private extension Data {
    nonisolated func integer<T: FixedWidthInteger>(at offset: Int, as: T.Type) throws -> T {
        guard offset >= 0, offset <= count - MemoryLayout<T>.size else {
            throw MobileTetherWiFiSession.Failure.malformed
        }
        return withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }

    nonisolated mutating func appendInteger<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
#endif
