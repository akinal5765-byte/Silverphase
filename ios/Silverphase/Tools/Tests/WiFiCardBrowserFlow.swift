import Foundation
import ImageIO
import UniformTypeIdentifiers
func T(_ en: String, _ zh: String, _ zhHant: String) -> String { en }
struct MobileTetherWiFiPhoto: Sendable, Identifiable { let id: UInt64; let name: String; let byteCount: Int; var cameraRatingRaw: UInt32? = nil; var cameraProtectRaw: UInt32? = nil; var pixelWidth = 0; var pixelHeight = 0; var filterDate: Date? = nil }
actor MobileTetherWiFiSession {
    var page = 0
    var failedOnSecond = false
    private(set) var closed = false
    private var sparseFormats = false
    private var loseNetwork = false
    static func connect(host: String) async throws -> MobileTetherWiFiSession {
        let session = Self()
        await session.configure(host: host)
        return session
    }
    private func configure(host: String) {
        sparseFormats = host == "192.168.1.43"
        loseNetwork = host == "192.168.1.42"
    }
    func nextPage() async throws -> [MobileTetherWiFiPhoto] {
        defer { page += 1 }
        if sparseFormats {
            switch page {
            case 0: return [.init(id: 11, name: "A.ARW", byteCount: 3)]
            case 1: return [.init(id: 12, name: "B.JPG", byteCount: 3)]
            case 2: return [.init(id: 13, name: "C.HIF", byteCount: 3)]
            case 3: return [.init(id: 14, name: "D.ARW", byteCount: 3)]
            case 4: return [.init(id: 15, name: "E.JPG", byteCount: 3)]
            default: return []
            }
        }
        if page == 0 { return [.init(id: 1, name: "A.ARW", byteCount: 3), .init(id: 2, name: "B.ARW", byteCount: 3), .init(id: 3, name: "C.ARW", byteCount: 3)] }
        return []
    }
    func photos(on day: Date) async throws -> [MobileTetherWiFiPhoto]? {
        [.init(id: 5, name: "Older.ARW", byteCount: 3)]
    }
    func preview(_ photo: MobileTetherWiFiPhoto) async throws -> Data { Data() }
    func thumbnail(_ photo: MobileTetherWiFiPhoto) async throws -> Data { Data() }
    func download(_ photo: MobileTetherWiFiPhoto, to destination: URL) async throws {
        // A fatal transport must not try any remaining original on this session.
        precondition(!closed, "download invoked after closing the session")
        if loseNetwork && photo.id == 2 {
            closed = true
            throw URLError(.networkConnectionLost)
        }
        if photo.id == 2, !failedOnSecond {
            failedOnSecond = true
            try Data([1, 2]).write(to: destination)
        } else { try Data([1, 2, 3]).write(to: destination) }
    }
    func close() async { closed = true }
}
@MainActor final class MobileSonyCameraLink {
    static var enabled: Bool { false }
    static var lastLoss: (@MainActor () -> Void)?
    func connect(reuse: Bool, progress: (String) -> Void, onLoss: @escaping @MainActor () -> Void) async throws -> MobileTetherWiFiSession {
        Self.lastLoss = onLoss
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

    static func checkSonyGridRaster() {
        func carrier(_ w: Int, _ h: Int, paint: CGRect,
                     color: CGColor = CGColor(red: 0.2, green: 0.7, blue: 0.98, alpha: 1),
                     simulatedChroma: CGColor? = nil) -> CGImage {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.setFillColor(color); c.fill(paint)
            if let simulatedChroma {
                // Exact post-decode example independent of platform JPEG
                // encoder subsampling: two blue-only inner matte rows.
                c.setFillColor(simulatedChroma)
                c.fill(CGRect(x: 0, y: 5, width: w, height: 2))
                c.fill(CGRect(x: 0, y: h-7, width: w, height: 2))
                return c.makeImage()!
            }
            let data = NSMutableData()
            let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, c.makeImage()!, nil)
            precondition(CGImageDestinationFinalize(destination))
            return decode(data as Data)
        }
        func decode(_ data: Data) -> CGImage {
            let source = CGImageSourceCreateWithData(data as CFData, nil)!
            let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, opts)!
        }
        let landscapeRect = CGRect(x: 0, y: 7, width: 160, height: 106)
        let landscape = carrier(160, 120, paint: landscapeRect)
        let warmPurple = CGColor(red: 0.38, green: 0.33, blue: 0.96, alpha: 1)
        let saturatedJPEG = carrier(160, 120, paint: landscapeRect, color: warmPurple)
        let chromaRinging = carrier(160, 120, paint: landscapeRect, color: warmPurple,
                                    simulatedChroma: CGColor(red: 0, green: 0, blue: 0.24, alpha: 1))
        let realDarkEdge = carrier(160, 120, paint: landscapeRect, color: warmPurple,
                                   simulatedChroma: CGColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1))
        let portrait = carrier(120, 160, paint: CGRect(x: 7, y: 0, width: 106, height: 160))
        let sidePadded = carrier(160, 120, paint: CGRect(x: 40, y: 0, width: 80, height: 120))
        let unpadded = carrier(160, 120, paint: CGRect(x: 0, y: 0, width: 160, height: 120))
        let asymmetric = carrier(160, 120, paint: CGRect(x: 0, y: 7, width: 160, height: 113))
        let night = carrier(160, 120, paint: CGRect(x: 20, y: 48, width: 10, height: 10))
        for (image, sw, sh, w, h) in [
            (landscape, 9504, 6336, 160, 106), (portrait, 9504, 6336, 106, 160),
            (saturatedJPEG, 9504, 6336, 160, 106), (chromaRinging, 9504, 6336, 160, 106),
            (realDarkEdge, 9504, 6336, 160, 120),
            (sidePadded, 6336, 9504, 80, 120), (unpadded, 9504, 6336, 160, 120),
            (asymmetric, 9504, 6336, 160, 120), (night, 9504, 6336, 160, 120),
            (landscape, 0, 0, 160, 120), (landscape, 4000, 3000, 160, 120)] {
            let shown = MobileSonyGridRaster.normalize(image, width: sw, height: sh)
            precondition(shown.width == w && shown.height == h,
                         "Source \(sw)×\(sh), thumb \(image.width)×\(image.height): got \(shown.width)×\(shown.height), expected \(w)×\(h)")
        }
        if let file = ProcessInfo.processInfo.environment["SILVERPHASE_PUBLIC_6235_THUMB"] {
            // Optional local reproduction from raw.pixls.us sample 6235. No external photo is bundled.
            let real = decode(try! Data(contentsOf: URL(fileURLWithPath: file)))
            let shown = MobileSonyGridRaster.normalize(real, width: 9504, height: 6336)
            precondition(shown.width == 160 && shown.height == 106)
            print("Public ILCE-7RM5 sample 6235: \(real.width)×\(real.height) → \(shown.width)×\(shown.height)")
        }
        print("Sony DCF JPEG decode and 11 grid geometry checks passed")
    }

    @MainActor static func checkSparseFormatPages() async {
        let state = MobileTetherWiFiCardState()
        let raw = MobileTetherCatalogueFilter(format: .raw)
        state.connect("192.168.1.43")
        await spinUntil { state.photos.count == 1 && !state.loadingPage }
        precondition(state.photos.filter(raw.includes).map(\.id) == [11])
        state.toggle(11)
        state.loadMore(matching: raw)
        await spinUntil { !state.loadingPage }
        precondition(state.pageRevision == 4 && state.hasMore)
        precondition(state.photos.filter(raw.includes).map(\.id) == [11, 14])
        precondition(state.selected == [11])
        state.loadMore(matching: raw)
        await spinUntil { !state.loadingPage }
        precondition(!state.hasMore && state.pageRevision == 6)
        state.disconnect()
    }

    @MainActor static func checkFatalTransferDisconnect() async {
        let state = MobileTetherWiFiCardState()
        state.connect("192.168.1.42")
        await spinUntil { state.connected && state.photos.count == 3 }
        state.toggleVisibleSelection([1, 2, 3])
        var saved = [String]()
        var savedBytes: Data?
        state.importSelection { url, name in
            saved.append(name)
            savedBytes = try? Data(contentsOf: url)
            return true
        }
        await spinUntil { !state.importing }
        precondition(!state.connected && !state.connecting)
        precondition(state.error?.contains("connection lost") == true)
        precondition(saved == ["A.ARW"] && savedBytes == Data([1, 2, 3]))
        state.connect("192.168.1.2")
        await spinUntil { state.connected && state.photos.count == 3 }
        precondition(state.error == nil)
        state.disconnect()
    }

    @MainActor static func checkSonyReconnect() async {
        let state = MobileTetherWiFiCardState()
        state.connectSony(reuse: false)
        await spinUntil { state.connected && state.photos.count == 3 }
        guard let stale = MobileSonyCameraLink.lastLoss else { preconditionFailure() }
        state.disconnect()
        state.connectSony(reuse: true)
        await spinUntil { state.connected && state.photos.count == 3 }
        stale()
        precondition(state.connected && state.error == nil)
        // A watch cancelling itself while reporting loss must still reset the UI.
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            MobileSonyCameraLink.lastLoss?()
        }.value
        precondition(!state.connected && !state.connecting && state.photos.isEmpty && state.error != nil)
        state.connectSony(reuse: true)
        await spinUntil { state.connected && state.photos.count == 3 }
        state.disconnect()
        MobileSonyCameraLink.lastLoss = nil
    }

    @MainActor static func main() async {
        await checkSonyReconnect()
        checkSonyGridRaster()
        await checkSparseFormatPages()
        await checkFatalTransferDisconnect()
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
        let day = Date()
        state.selectDate(day)
        await spinUntil { !state.dateLoading }
        precondition(state.catalogue(for: day).map(\.id) == [5] && !state.hasMore(for: day))
        state.toggle(5)
        state.selectDate(nil)
        precondition(state.selected == [5] && !state.photos.contains { $0.id == 5 })
        state.importSelection { _, name in imports.append(name); return true }
        await spinUntil { !state.importing }
        precondition(imports.last == "Older.ARW")
        state.loadMore()
        await spinUntil { !state.hasMore && !state.loadingPage && state.pageRevision == 3 }
        state.disconnect()
        precondition(!state.connected && state.photos.isEmpty && state.imported.isEmpty)
        print("Wi-Fi browser flow assertions passed")
    }
}
