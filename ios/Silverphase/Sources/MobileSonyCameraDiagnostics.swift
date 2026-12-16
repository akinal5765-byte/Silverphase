#if SILVERPHASE_APP && DEBUG
import Foundation
import Observation
import OSLog

enum MobileSonyWiFiState: UInt8 {
    case off = 0, starting, ready, stopping

    static func parse(_ data: Data) -> (state: Self, reason: UInt8)? {
        let bytes = Array(data)
        var start = 0
        while start < bytes.count {
            let length = Int(bytes[start])
            guard length >= 2, start + 1 + length <= bytes.count else { return nil }
            if bytes[start + 1] == 0, bytes[start + 2] == 1 {
                guard length >= 4, let state = Self(rawValue: bytes[start + 3]) else { return nil }
                return (state, bytes[start + 4])
            }
            start += 1 + length
        }
        return nil
    }
}

enum MobileSonyWiFiAssociation {
    static func matches(_ current: String?, expected: String) -> Bool {
        // Nil can mean iOS withheld the SSID, not that the current Wi-Fi is safe.
        guard let current, !expected.isEmpty else { return false }
        return current.utf8.elementsEqual(expected.utf8)
    }
}

/// A browser can disappear while its old link is still releasing iOS resources.
/// Only queue behind teardown. Never displace another window's live connection.
@MainActor
@Observable
final class MobileSonyConnectionGate {
    static let shared = MobileSonyConnectionGate()
    private var owner: UUID?
    private(set) var draining = false

    func claim(_ id: UUID) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while draining {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard owner == nil else { return false }
        owner = id
        return true
    }

    func retire(_ id: UUID) {
        if owner == id { draining = true }
    }

    func release(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        draining = false
    }
}

/// Records only connection stages and numerical error codes, not addresses,
/// Bluetooth identifiers, passwords, card contents, or filenames.
@MainActor
enum MobileSonyCameraTrace {
    private static let logger = Logger(subsystem: "com.silverphase.editor.sonycameralab", category: "connection")
    private static let date = ISO8601DateFormatter()
    static func record(_ stage: String, error: (any Error)? = nil) {
        let code = (error as NSError?).map { " [\($0.domain):\($0.code)]" } ?? ""
        let line = "\(date.string(from: Date())) \(stage)\(code)\n"
        logger.notice("\(line, privacy: .public)")
        guard let directory = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true) else { return }
        let file = directory.appendingPathComponent("SonyCameraConnection.log")
        let old = (try? Data(contentsOf: file)) ?? Data()
        try? (Data(old.suffix(16_384)) + Data(line.utf8)).write(to: file, options: .atomic)
    }
}
#endif
