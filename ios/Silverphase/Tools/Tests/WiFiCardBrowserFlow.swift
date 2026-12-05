import Foundation
import ImageIO
import UniformTypeIdentifiers
func T(_ en: String, _ zh: String, _ zhHant: String) -> String { en }
struct MobileTetherWiFiPhoto: Sendable, Identifiable {
    let id: UInt64
    let name: String
    let byteCount: Int
    var capturedAt: Date?
    var cameraDay: DateComponents?
    var cameraRatingRaw: UInt32?
    var cameraProtectRaw: UInt32?
    var pixelWidth = 0, pixelHeight = 0
    var companion: MobileSonyCardCatalog.Companion?
    var filterDate: Date?
    var importMarks: MobileImportedPhotoMarks { .init(ratingRaw: cameraRatingRaw, protectRaw: cameraProtectRaw) }
}

actor MobileTetherWiFiSession {
    var page = 0
    var closed = false
    var sparseMarks = false
    var pairedFixture = false
    var loseNetwork = false
    var failedOnSecond = false
    static func connect(host: String) async throws -> MobileTetherWiFiSession {
        let session = Self()
        if host == "192.168.1.42" { await session.useDisconnectFixture() }
        if host == "192.168.1.43" { await session.useMarkFixture() }
        if host == "192.168.1.44" { await session.enablePairFixture() }
        return session
    }
    private func enablePairFixture() { pairedFixture = true }
    private func useMarkFixture() { sparseMarks = true }
    private func useDisconnectFixture() { loseNetwork = true }
    func nextPage() async throws -> [MobileTetherWiFiPhoto] {
        defer { page += 1 }
        if pairedFixture {
            switch page {
            case 0: return [.init(id: 101, name: "A.ARW", byteCount: 3,
                companion: .init(id: 201, name: "A.JPG", size: 3, pixelWidth: 1000, pixelHeight: 800))]
            case 1: return [.init(id: 102, name: "B.ARW", byteCount: 3,
                companion: .init(id: 202, name: "B.HIF", size: 3, pixelWidth: 1200, pixelHeight: 800)),
                .init(id: 103, name: "C.ARW", byteCount: 3), .init(id: 104, name: "D.JPG", byteCount: 3)]
            default: return []
            }
        }
        if sparseMarks {
            switch page {
            case 0: return [.init(id: 11, name: "A.ARW", byteCount: 3, cameraRatingRaw: 5, cameraProtectRaw: 1)]
            case 1: return [.init(id: 12, name: "B.ARW", byteCount: 3)]
            case 2: return [.init(id: 13, name: "C.ARW", byteCount: 3, cameraRatingRaw: 5, cameraProtectRaw: UInt32.max)]
            case 3: return [.init(id: 14, name: "D.JPG", byteCount: 3, cameraRatingRaw: 5, cameraProtectRaw: 1)]
            case 4: return [.init(id: 15, name: "E.ARW", byteCount: 3, cameraRatingRaw: 3, cameraProtectRaw: 1)]
            case 5: return [.init(id: 16, name: "F.ARW", byteCount: 3, cameraRatingRaw: 0, cameraProtectRaw: 0)]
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
    func download(_ photo: MobileTetherWiFiPhoto, to destination: URL, progress: (@MainActor @Sendable (Int) -> Void)? = nil) async throws -> MobileImportedPhotoMarks {
        await progress?(1)
        if loseNetwork { closed = true; throw CancellationError() }
        if photo.id == 2, !failedOnSecond {
            failedOnSecond = true
            try Data([1, 2]).write(to: destination)
        } else { try Data([1, 2, 3]).write(to: destination) }
        return switch photo.id {
        case 1: .init(ratingRaw: 5, protectRaw: 1)
        case 2: .init(ratingRaw: 0, protectRaw: 0)
        case 3: .init(ratingRaw: UInt32.max, protectRaw: 10)
        default: .init()
        }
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
@MainActor final class TestLease: MobileCameraImportLease {
    var active = false
    var grant = true
    var stop: (@MainActor () -> Void)?
    var begun: [Int] = []
    var outcomes: [Bool] = []
    var updates: [Int64] = []
    private var live = false
    func begin(total: Int, granted: @escaping @MainActor () -> Void, foregroundOnly: @escaping @MainActor () -> Void, stopped: @escaping @MainActor () -> Void) {
        precondition(!live)
        begun.append(total); updates.removeAll(); live = true; stop = stopped; active = grant
        if grant { granted() } else { foregroundOnly() }
    }
    func update(units: Int64, saved: Int) {
        precondition(live && units >= (updates.last ?? 0))
        updates.append(units)
    }
    func finish(success: Bool) {
        guard live else { return }
        live = false; active = false; stop = nil; outcomes.append(success)
    }
}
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

    @MainActor static func checkBackgroundBatch() async {
        let granted = TestLease()
        let card = MobileTetherWiFiCardState(importLease: granted)
        card.connect("192.168.1.2"); await spinUntil { card.photos.count == 3 }
        precondition(granted.begun.isEmpty)
        card.toggle(1); card.toggle(3)
        var restored: [String] = []
        card.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { url, name, marks in
            precondition((try? Data(contentsOf: url)) == Data([1, 2, 3]))
            if name == "A.ARW" { precondition(marks.rating == 5 && marks.isProtected == true) }
            else { precondition(marks.rating == nil && marks.isProtected == nil) }
            restored.append(name); return true
        })
        card.enterBackground()
        precondition(card.connected && card.batchProgress?.supportsBackground == true)
        card.loadMore()  // must never run a background catalogue after this batch
        await spinUntil { !card.importing }
        precondition(granted.begun == [2] && granted.outcomes == [true])
        precondition(granted.updates.contains { $0 > 0 && $0 < 1000 } && granted.updates.last == 2000)
        precondition(!card.connected && card.batchProgress?.succeeded == 2 && restored == ["A.ARW", "C.ARW"])
        card.enterForeground(); precondition(!card.connected, "never reconnect automatically")

        let denied = TestLease(); denied.grant = false
        let fallback = MobileTetherWiFiCardState(importLease: denied)
        fallback.connect("192.168.1.2"); await spinUntil { fallback.connected && !fallback.photos.isEmpty }
        fallback.toggle(1)
        fallback.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { _, _, _ in preconditionFailure("No grant: must stop on background transition") })
        precondition(fallback.batchProgress?.supportsBackground == false)
        fallback.enterBackground()
        precondition(!fallback.connected && denied.outcomes == [false])
        fallback.enterForeground(); fallback.connect("192.168.1.2"); await spinUntil { !fallback.photos.isEmpty }
        fallback.toggle(1)
        fallback.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { _, _, _ in true })
        await spinUntil { !fallback.importing }
        precondition(fallback.imported == [1], "scheduler denial must not break foreground import")

        let cancelled = TestLease()
        let inflight = MobileTetherWiFiCardState(importLease: cancelled)
        inflight.connect("192.168.1.2"); await spinUntil { !inflight.photos.isEmpty }
        inflight.toggle(1); inflight.toggle(3)
        var receiver: CheckedContinuation<Void, Never>?
        var handoff: URL?
        var saved: [String] = []
        inflight.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { url, name, _ in
            handoff = url
            await withCheckedContinuation { receiver = $0 }
            precondition(FileManager.default.fileExists(atPath: url.path), "do not remove a file handed to library")
            saved.append(name); return true
        })
        await spinUntil { receiver != nil }
        inflight.enterBackground()
        let expire = cancelled.stop
        expire?(); expire?()
        precondition(!inflight.connected && inflight.savingCurrentFile && cancelled.outcomes == [false])
        receiver?.resume()
        await spinUntil { !inflight.savingCurrentFile }
        precondition(saved == ["A.ARW"] && !(FileManager.default.fileExists(atPath: handoff!.path)))
        precondition(!inflight.connected)

        let partial = TestLease()
        let broken = MobileTetherWiFiCardState(importLease: partial)
        broken.connect("192.168.1.2"); await spinUntil { !broken.photos.isEmpty }
        broken.toggle(2); broken.toggle(3)
        broken.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { _, _, _ in preconditionFailure("Incomplete original or remainder saved after failure") })
        broken.enterBackground(); await spinUntil { !broken.connected }
        precondition(partial.outcomes == [false] && broken.error != nil)

        let lost = TestLease()
        let disconnected = MobileTetherWiFiCardState(importLease: lost)
        disconnected.connect("192.168.1.42"); await spinUntil { !disconnected.photos.isEmpty }
        disconnected.toggle(1); disconnected.toggle(3)
        disconnected.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { _, _, _ in preconditionFailure("Broken connection cannot save") })
        disconnected.enterBackground(); await spinUntil { !disconnected.connected }
        precondition(lost.outcomes == [false] && disconnected.error?.contains("connection lost") == true)
    }

    @MainActor static func checkGalleryMarkFilters() async {
        let state = MobileTetherWiFiCardState(importLease: TestLease())
        let query = MobileTetherCatalogueFilter(format: .raw, rating: .atLeast(3), protection: .locked)
        state.connect("192.168.1.43")
        await spinUntil { state.photos.count == 1 && !state.loadingPage }
        state.toggle(11)
        state.loadMore(matching: query)
        await spinUntil { !state.loadingPage }
        precondition(state.pageRevision == 5 && state.hasMore)
        precondition(state.catalogue(for: nil).filter(query.includes).map(\.id) == [11, 15])
        // A user can keep a checked result while scrolling/filtering to another.
        let unmarked = MobileTetherCatalogueFilter(rating: .unrated, protection: .unlocked)
        state.loadMore(matching: unmarked)
        await spinUntil { !state.loadingPage }
        precondition(state.catalogue(for: nil).filter(unmarked.includes).map(\.id) == [16])
        state.toggleVisibleSelection([16])
        state.loadMore(matching: query)
        await spinUntil { !state.hasMore && !state.loadingPage }
        precondition(state.selected == [11, 16])
        var saved = [String]()
        state.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { _, name, _ in saved.append(name); return true })
        await spinUntil { !state.importing }
        precondition(saved == ["A.ARW","F.ARW"])
        let today = Calendar.current.startOfDay(for: Date())
        let previous = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        var dates = query
        dates.day = today
        var candidate = state.photos[0]
        candidate.filterDate = today; precondition(dates.includes(candidate))
        candidate.filterDate = previous; precondition(!dates.includes(candidate))
        candidate.filterDate = nil; precondition(!dates.includes(candidate))
        candidate.cameraRatingRaw = UInt32.max; candidate.cameraProtectRaw = UInt32.max
        precondition(!unmarked.includes(candidate) && MobileTetherCatalogueFilter().includes(candidate))
        precondition(!LibraryPhotoProtectionFilter.locked.matches(nil) && !LibraryPhotoProtectionFilter.unlocked.matches(nil))
        precondition(!LibraryPhotoRatingFilter.unrated.matches(nil) && !LibraryPhotoRatingFilter.atLeast(1).matches(nil))
        state.disconnect()
    }

    @MainActor static func checkPairedImport() async {
        let state = MobileTetherWiFiCardState()
        state.connect("192.168.1.44")
        await spinUntil { state.photos.count == 1 }
        state.toggle(101)
        state.loadMore(matching: .init(format: .heif))
        await spinUntil { state.photos.count == 4 && !state.loadingPage }
        let photos = state.photos
        precondition(photos.compactMap(\.formatBadge) == ["RAW+JPEG", "RAW+HEIF", "RAW", "JPEG"])
        precondition(photos.filter(MobileTetherCatalogueFilter(format: .jpeg).includes).map(\.id) == [101, 104])
        precondition(photos.filter(MobileTetherCatalogueFilter(format: .heif).includes).map(\.id) == [102])
        precondition(photos.filter(MobileTetherCatalogueFilter(format: .paired).includes).map(\.id) == [101, 102])
        precondition(photos.filter(MobileTetherCatalogueFilter(format: .raw).includes).map(\.id) == [101, 102, 103])
        state.toggleVisibleSelection([102, 103, 104]) // prior selection outside the filter is kept
        var choice: MobileCameraImportPlan?
        state.prepareImport(choose: { choice = $0 }, save: { _, _, _ in preconditionFailure("Need a choice") })
        guard let choice else { preconditionFailure("Missing pair confirmation") }
        precondition(!state.importing && choice.requiresChoice)
        precondition(choice.targets(.raw).map { $0.photo.id } == [101, 102, 103, 104])
        precondition(choice.targets(.cameraRendered).map { $0.photo.id } == [201, 202, 103, 104])
        var saved: [String] = []
        state.importSelection(choice, preference: .cameraRendered) { _, name, _ in
            saved.append(name)
            return name != "B.HIF"
        }
        await spinUntil { !state.importing }
        precondition(saved == ["A.JPG", "B.HIF", "C.ARW", "D.JPG"])
        precondition(state.imported == [101, 103, 104] && state.selected == [102])
        state.importSelection(choice, preference: .raw) { _, _, _ in preconditionFailure("Stale batch must not import") }
        precondition(!state.importing)
        state.disconnect()
        print("Paired Wi-Fi browser flow passed: mixed formats, filters, choice, single fallback, retry and stale confirmation")
    }

    @MainActor static func main() async {
        checkSonyGridRaster()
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
        state.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { url, name, marks in
            precondition((try? Data(contentsOf: url)) == Data([1, 2, 3]))
            imports.append(name); staged.append(url)
            return true
        })
        await spinUntil { !state.importing }
        precondition(imports == ["C.ARW"] && state.selected == [2])
        precondition(state.batchProgress?.finished == 2 && state.batchProgress?.succeeded == 1)
        guard let firstResult = state.batchProgress, firstResult.completed else { preconditionFailure("Missing batch result") }
        state.dismissBatchProgress(firstResult.id)
        precondition(state.batchProgress != nil, "A stale progress token cannot clear the result")
        precondition(!FileManager.default.fileExists(atPath: staged[0].path))
        state.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { url, name, marks in
            precondition(name == "B.ARW" && marks.rating == 0 && marks.isProtected == false)
            imports.append(name); staged.append(url)
            return true
        })
        await spinUntil { !state.importing }
        precondition(imports == ["C.ARW", "B.ARW"] && state.selected.isEmpty && state.imported == [2, 3])
        precondition(staged[0].deletingLastPathComponent() != staged[1].deletingLastPathComponent())
        state.toggle(2)
        precondition(state.selected.isEmpty, "Already saved files cannot reenter this camera session's selection")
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
        state.prepareImport(choose: { _ in preconditionFailure("Single formats do not ask for a choice") }, save: { _, name, _ in imports.append(name); return true })
        await spinUntil { !state.importing }
        precondition(imports.last == "Older.ARW")
        state.loadMore()
        await spinUntil { !state.hasMore && !state.loadingPage && state.pageRevision == 3 }
        state.disconnect()
        precondition(!state.connected && state.photos.isEmpty && state.imported.isEmpty)
        await checkPairedImport()
        await checkGalleryMarkFilters()
        await checkBackgroundBatch()
        print("Wi-Fi browser flow assertions passed (including background admission, transfer, expiration and fallback)")
    }
}
