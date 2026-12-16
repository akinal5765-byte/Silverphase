import Foundation

@main struct SonyWiFiStatusTests {
    @MainActor static func checkHandoff() async throws {
        let gate = MobileSonyConnectionGate()
        let first = UUID(), second = UUID(), returning = UUID()
        let started = try await gate.claim(first)
        let stoleLiveSession = try await gate.claim(second)
        precondition(started && !stoleLiveSession)
        gate.retire(first)
        let abandoned = Task { @MainActor in try await gate.claim(UUID()) }
        let waiting = Task { @MainActor in try await gate.claim(second) }
        try await Task.sleep(for: .milliseconds(80))
        abandoned.cancel()
        do {
            _ = try await abandoned.value
            preconditionFailure("Cancelled reconnect acquired a session")
        } catch is CancellationError {}
        precondition(gate.draining)
        gate.release(first)
        let acquired = try await waiting.value
        precondition(acquired && !gate.draining)
        gate.retire(first)
        gate.release(first)
        let displaced = try await gate.claim(returning)
        precondition(!displaced && !gate.draining, "Stale teardown displaced the new link")
        gate.retire(second)
        gate.release(second)
        let reconnected = try await gate.claim(returning)
        precondition(reconnected)
        gate.retire(returning)
        gate.release(returning)
    }

    @MainActor static func main() async throws {
        try await checkHandoff()
        for (value, state): (UInt8, MobileSonyWiFiState) in [(0, .off), (1, .starting), (2, .ready), (3, .stopping)] {
            let result = MobileSonyWiFiState.parse(Data([4, 0, 1, value, 0]))
            precondition(result?.state == state && result?.reason == 0)
        }
        let later = MobileSonyWiFiState.parse(Data([2, 0, 99, 4, 0, 1, 0, 4]))
        precondition(later?.state == .off && later?.reason == 4)
        for malformed: [UInt8] in [[], [4,0,1,2], [1,2], [4,0,1,4,0], [2,0,1], [2,0,9]] {
            precondition(MobileSonyWiFiState.parse(Data(malformed)) == nil)
        }
        precondition(MobileSonyWiFiAssociation.matches("DIRECT-01:ILCE-7RM5", expected: "DIRECT-01:ILCE-7RM5"))
        precondition(!MobileSonyWiFiAssociation.matches(nil, expected: "DIRECT-01:ILCE-7RM5"))
        precondition(!MobileSonyWiFiAssociation.matches("Home Wi-Fi", expected: "DIRECT-01:ILCE-7RM5"))
        precondition(!MobileSonyWiFiAssociation.matches("DIRECT-02:ILCE-7RM5", expected: "DIRECT-01:ILCE-7RM5"))
        precondition(!MobileSonyWiFiAssociation.matches("", expected: ""))
        precondition(!MobileSonyWiFiAssociation.matches("Café", expected: "Cafe\u{0301}"))
        print("6 Sony Wi-Fi association checks passed (exact, hidden, unrelated, other camera, empty, byte difference).")
        print("11 Sony Wi-Fi state fixtures passed (ready, starting, stopping, reason and malformed).")
    }
}
