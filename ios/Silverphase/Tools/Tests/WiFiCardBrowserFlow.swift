import Foundation
func T(_ en: String, _ zh: String, _ zhHant: String) -> String { en }
struct MobileTetherWiFiPhoto: Sendable, Identifiable { let id: UInt64; let name: String; let byteCount: Int }
actor MobileTetherWiFiSession {
    var page = 0
    var failedOnSecond = false
    static func connect(host: String) async throws -> MobileTetherWiFiSession { Self() }
    func nextPage() async throws -> [MobileTetherWiFiPhoto] {
        defer { page += 1 }
        if page == 0 { return [.init(id: 1, name: "A.ARW", byteCount: 3), .init(id: 2, name: "B.ARW", byteCount: 3), .init(id: 3, name: "C.ARW", byteCount: 3)] }
        return []
    }
    func preview(_ photo: MobileTetherWiFiPhoto) async throws -> Data { Data() }
    func thumbnail(_ photo: MobileTetherWiFiPhoto) async throws -> Data { Data() }
    func download(_ photo: MobileTetherWiFiPhoto, to destination: URL) async throws {
        if photo.id == 2, !failedOnSecond {
            failedOnSecond = true
            try Data([1, 2]).write(to: destination)
        } else { try Data([1, 2, 3]).write(to: destination) }
    }
    func close() async {}
}
@MainActor final class MobileSonyCameraLink {
    static var enabled: Bool { false }
    func connect(reuse: Bool, progress: (String) -> Void, onLoss: @escaping @MainActor () -> Void) async throws -> MobileTetherWiFiSession {
        progress("Test connection")
        return MobileTetherWiFiSession()
    }
    func disconnect() {}
}
@MainActor enum MobileSonyCameraTrace { static func record(_ stage: String, error: (any Error)? = nil) {} }
@main struct Flow {
    @MainActor static func spinUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(2)) }
        precondition(condition())
    }

    @MainActor static func main() async {
        precondition(MobileTetherPhotoFormat.raw.matches("A.ArW"))
        precondition(MobileTetherPhotoFormat.jpeg.matches("A.JPEG") && MobileTetherPhotoFormat.jpeg.matches("B.JPG"))
        precondition(MobileTetherPhotoFormat.heif.matches("A.HIF") && MobileTetherPhotoFormat.heif.matches("B.HEIC"))
        precondition(!MobileTetherPhotoFormat.raw.matches("A.JPG") && MobileTetherPhotoFormat.other.matches("test.TIF"))
        let state = MobileTetherWiFiCardState()
        state.connect("8.8.8.8")
        precondition(state.error != nil && !state.connected)
        state.connect("192.168.1.2")
        await spinUntil { state.photos.count == 3 }
        var imports: [String] = []
        var staged: [URL] = []
        precondition(imports.isEmpty && state.selected.isEmpty && state.pageRevision == 1)
        state.toggle(2)
        state.toggleVisibleSelection([1, 3, 999])
        precondition(state.selected == [1, 2, 3], "select only known visible items, preserving other selection")
        state.toggleVisibleSelection([1, 3])
        precondition(state.selected == [2], "clear only visible items")
        state.toggle(3)
        state.clearSelectionOutside([2, 3])
        precondition(state.selected == [2, 3])
        state.importSelection { url, name in
            precondition((try? Data(contentsOf: url)) == Data([1, 2, 3]))
            imports.append(name); staged.append(url)
            return true
        }
        await spinUntil { !state.importing }
        precondition(imports == ["C.ARW"] && state.selected == [2])
        precondition(state.batchProgress?.finished == 2 && state.batchProgress?.succeeded == 1)
        guard let firstResult = state.batchProgress, firstResult.completed else { preconditionFailure("Missing batch result") }
        state.dismissBatchProgress(firstResult.id)
        precondition(state.batchProgress != nil, "A stale progress token cannot clear the result")
        precondition(!FileManager.default.fileExists(atPath: staged[0].path))
        state.importSelection { url, name in
            imports.append(name); staged.append(url)
            return true
        }
        await spinUntil { !state.importing }
        precondition(imports == ["C.ARW", "B.ARW"] && state.selected.isEmpty && state.imported == [2, 3])
        precondition(staged[0].deletingLastPathComponent() != staged[1].deletingLastPathComponent())
        state.dismissBatchProgress(firstResult.resultID)
        guard let retryResult = state.batchProgress, retryResult.completed, retryResult.succeeded == 1 else {
            preconditionFailure("An earlier result cannot dismiss the retry")
        }
        state.dismissBatchProgress(retryResult.resultID)
        precondition(state.batchProgress == nil)
        state.loadMore()
        await spinUntil { !state.hasMore && !state.loadingPage && state.pageRevision == 2 }
        state.disconnect()
        precondition(!state.connected && state.photos.isEmpty && state.imported.isEmpty)
        print("Wi-Fi browser flow assertions passed")
    }
}
