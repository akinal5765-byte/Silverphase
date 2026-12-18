//  SettingsClipboardSessionTests.swift — RFC-027 through a real `Session` and
//  the engine: what a paste does to the *print*, not to the interface.
//
//  The user's report was "the exposure and the display copied, but choosing
//  the film again shows it did not". The interface was right and the print was
//  wrong, so every check here that matters reads pixels or the sidecar on disk,
//  never a label.
//
//  Every frame is a copy in a fresh temporary directory: a develop writes a
//  sidecar, and the checkout's fixtures are shared with every other suite.

import Metal
import XCTest

@MainActor
final class SettingsClipboardSessionTests: XCTestCase {

    private static func fixture(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "tests/Test_image/\(relativePath)")
    }

    /// Copies of one fixture, each in a directory of its own so each has its
    /// own sidecar.
    private func copies(of relativePath: String, count: Int = 1) throws -> [URL] {
        let source = Self.fixture(relativePath)
        let exists = FileManager.default.fileExists(atPath: source.path)
        return try (0..<count).map { i in
            let dir = FileManager.default.temporaryDirectory
                .appending(path: "spk-clipboard-\(i)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appending(path: exists ? source.lastPathComponent : "synthetic.tif")
            if exists { try FileManager.default.copyItem(at: source, to: url) }
            else { try PortTestFrame.write(to: url, highContrast: relativePath.hasSuffix(".ARW")) }
            addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
            return url
        }
    }

    func testCropOnlyPasteUpdatesCanvasAndOfflineSidecarWithOneUndo() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 2)
        let s = Session()
        s.open(urls: urls)
        s.click(urls[0])
        try await waitUntil("source size") { s.decoded?.sourceURL == urls[0] }
        let size = try XCTUnwrap(s.decoded?.pixelSize)
        let original = s.sidecar.geometry
        s.sidecar.geometry = original.applyingClipboardCropRatio(1, in: size)
        s.requestCopySettings()
        let request = try XCTUnwrap(s.copySettingsRequest)
        s.confirmCopySettings(requestID: request.id, items: [.cropRatio])
        s.sidecar.geometry = original
        s.click(urls[1], command: true)
        XCTAssertEqual(Set(s.pasteTargets), Set(urls))
        s.pasteSettings()
        XCTAssertEqual(s.geometry, s.renderer.geometry)
        XCTAssertEqual(try XCTUnwrap(s.geometry.clipboardCropRatio(in: size)), 1, accuracy: 0.000001)
        let offline = try XCTUnwrap(Sidecar.load(for: urls[1]))
        let offlineSize = try XCTUnwrap(ImageDecoder.clipboardSourceSize(urls[1]))
        XCTAssertEqual(try XCTUnwrap(offline.geometry.clipboardCropRatio(in: offlineSize)), 1, accuracy: 0.000001)
        XCTAssertTrue(offline.geometry.fits(in: offlineSize))
        XCTAssertEqual(s.thumbnailGeometry(for: urls[1]), offline.geometry)
        s.undo()
        XCTAssertEqual(s.geometry, original)
        XCTAssertEqual(s.thumbnailGeometry(for: urls[1]), .default)
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    func testDamagePasteGivesCanvasAndOfflineTargetsUniqueStoredSeedsAndUndo() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 3)
        let key = Session.clipboardGroupsKey
        let remembered = UserDefaults.standard.object(forKey: key)
        defer {
            if let remembered { UserDefaults.standard.set(remembered, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        var target = Sidecar()
        target.params.filmDamage.seed = 789
        target.params.filmDamage.atlasVersion = .screened
        for url in urls { try target.save(for: url) }

        let s = Session()
        s.open(urls: urls)
        s.click(urls[0])
        try await waitUntil("source to decode") { s.decoded?.sourceURL == urls[0] }
        let original = s.sidecar
        var source = original
        source.params.filmDamage = .init(dust: true, scratches: true, seed: 456,
                                         direction: 2, scanCleanliness: .moreTraces, atlasVersion: .legacy)
        s.sidecar = source
        s.requestCopySettings()
        let request = try XCTUnwrap(s.copySettingsRequest)
        s.confirmCopySettings(requestID: request.id, groups: [.filmDamage])
        s.sidecar = original
        s.click(urls[1], command: true)
        s.click(urls[2], command: true)
        XCTAssertEqual(Set(s.pasteTargets), Set(urls))

        s.pasteSettings()
        s.flushSave()
        let results = try urls.map { try XCTUnwrap(Sidecar.load(for: $0)).params.filmDamage }
        XCTAssertEqual(Set(results.map(\.seed)).count, urls.count)
        for damage in results {
            XCTAssertNotEqual(damage.seed, 0)
            XCTAssertNotEqual(damage.seed, original.params.filmDamage.seed)
            XCTAssertNotEqual(damage.seed, source.params.filmDamage.seed)
            XCTAssertTrue(damage.dust)
            XCTAssertTrue(damage.scratches)
            XCTAssertEqual(damage.scanCleanliness, .moreTraces)
            XCTAssertEqual(damage.direction, 2)
            XCTAssertEqual(damage.effectiveAtlasVersion, .unified)
        }
        XCTAssertEqual(s.params.filmDamage, results[0], "the disk and canvas must use the same placement")
        s.pasteSettings()
        let repeatSeed = s.params.filmDamage.seed
        XCTAssertNotEqual(repeatSeed, results[0].seed, "pasting again asks for a fresh placement")
        s.undo()
        XCTAssertEqual(s.params.filmDamage, results[0], "rapid repeated pastes are distinct undo steps")
        s.undo()
        s.flushSave()
        XCTAssertEqual(s.params.filmDamage, original.params.filmDamage)
        XCTAssertEqual(try XCTUnwrap(Sidecar.load(for: urls[0])).params.filmDamage, original.params.filmDamage)
        for url in urls.dropFirst() {
            XCTAssertNil(Sidecar.load(for: url), "Both undos restore the pre-paste state of every selected photo")
        }
    }
#endif

    // MARK: - §5.1 the develop race

    /// An edit made while the engine is being handed the frame reaches the
    /// print.
    ///
    /// The hook runs between building the `open` delta and sending it, which is
    /// the window a paste lands in when it follows a frame switch. The control
    /// is the same frame developed with the edit from the start. The edit is
    /// +2 stops of enlarger brightness: large and global, so a whole-frame
    /// mean sees it far above grain's noise.
    func testAnEditDuringTheOpenReachesThePrint() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 2)

        let racing = Session()
        racing.afterOpenDeltaForTesting = { [unowned racing] in
            racing.afterOpenDeltaForTesting = nil
            var p = racing.params
            p.printBrightnessStops = 2
            racing.params = p
        }
        racing.open(urls: [urls[0]])
        try await waitUntil("the frame to decode") { racing.decoded != nil }
        try await waitUntil("the engine to warm up") { racing.serviceReady }
        racing.requestPrint()
        try await settle(racing)
        XCTAssertEqual(racing.params.printBrightnessStops, 2)

        let control = Session()
        control.open(urls: [urls[1]])
        try await waitUntil("the control to decode") { control.decoded != nil }
        try await waitUntil("the control engine to warm up") { control.serviceReady }
        var p = control.params
        p.printBrightnessStops = 2
        control.params = p
        try await settle(control)

        let got = try meanLuma(racing, urls[0])
        let want = try meanLuma(control, urls[1])
        XCTAssertEqual(got / want, 1, accuracy: 0.03,
                       "the print does not carry the edit made during the open (mean \(got) against \(want))")
    }

    // MARK: - pasting onto frames that are not on the canvas

    func testOfflineCropPresetRestoresExistingThumbnailOnUndo() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 2)
        let target = urls[1]
        let size = try XCTUnwrap(ImageDecoder.clipboardSourceSize(target))
        var old = Sidecar()
        old.geometry = old.geometry.applyingClipboardCropRatio(2.35, in: size)
        XCTAssertNotEqual(old.geometry, .default)
        try old.save(for: target)
        let session = Session()
        session.open(urls: urls)
        try await waitUntil("fixture selection") { session.selection == urls[0] }
        XCTAssertEqual(session.thumbnailGeometry(for: target), old.geometry)
        let preset = EditPreset(name: "Square", fields: [ClipboardItem.cropRatio.rawValue: try JSONEncoder().encode(1.0)])
        XCTAssertEqual(session.applyPreset(preset, to: [target]).changed, 1)
        let saved = try XCTUnwrap(Sidecar.load(for: target))
        XCTAssertNotEqual(saved.geometry, old.geometry)
        XCTAssertEqual(session.thumbnailGeometry(for: target), saved.geometry)
        session.undo()
        XCTAssertEqual(Sidecar.load(for: target)?.geometry, old.geometry)
        XCTAssertEqual(session.thumbnailGeometry(for: target), old.geometry)
    }

    func testEditPresetUndoRestoresEveryTargetSidecar() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 3)
        let (a, b, c) = (urls[0], urls[1], urls[2])
        let session = Session()
        session.open(urls: urls)
        try await waitUntil("fixture selection") { session.selection == a }
        var old = Sidecar()
        old.params.filmStock = "kodak_portra_400"
        old.params.printStock = "kodak_ultra_endura"
        try old.save(for: b)
        var source = Sidecar()
        source.params.filmStock = "kodak_gold_200"
        source.params.printStock = "kodak_portra_endura"
        source.params.hsl = ["hsl_green_saturation": -30, "hsl_blue_lightness": 10]
        let request = SettingsCopyRequest(settings: source, sourceName: "Source", items: [.filmStock, .paper, .method, .hsl],
                                          sourceSize: nil, supportsCameraMatch: false, isPair: false)
        let preset = EditPreset(name: "Gold", fields: SettingsClip.capturePreset(request))
        let result = session.applyPreset(preset, to: [a, b, c])
        XCTAssertEqual(result.changed, 3)
        XCTAssertEqual(Sidecar.load(for: b)?.params.filmStock, "kodak_gold_200")
        XCTAssertEqual(Sidecar.load(for: b)?.params.printStock, "kodak_portra_endura")
        XCTAssertEqual(Sidecar.load(for: c)?.params.filmStock, "kodak_gold_200")
        XCTAssertEqual(Sidecar.load(for: c)?.params.printStock, "kodak_portra_endura")
        XCTAssertEqual(session.params.hsl, source.params.hsl)
        XCTAssertEqual(Sidecar.load(for: b)?.params.hsl, source.params.hsl)
        XCTAssertEqual(Sidecar.load(for: c)?.params.hsl, source.params.hsl)
        session.undo()
        XCTAssertTrue(session.params.hsl.isEmpty)
        XCTAssertEqual(session.params.filmStock, "kodak_portra_400")
        XCTAssertEqual(Sidecar.load(for: b)?.params, old.params)
        XCTAssertNil(Sidecar.load(for: c))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Sidecar.url(for: c).path))

        // The offline preset created c's first sidecar. Undo must evict its
        // old path from the in-memory identity index, not just delete the file.
        let savedAgain = c.deletingLastPathComponent().appendingPathComponent("saved-again.tif")
        let movedAgain = c.deletingLastPathComponent().appendingPathComponent("renamed-after-save.tif")
        defer {
            Sidecar.remove(for: savedAgain)
            Sidecar.remove(for: movedAgain)
        }
        try FileManager.default.moveItem(at: c, to: savedAgain)
        XCTAssertFalse(Sidecar.orphans().contains { $0.url == Sidecar.url(for: c) },
                       "Undo must not leave an orphaned index entry pointing to a deleted sidecar")
        var newer = Sidecar()
        newer.params.filmStock = "fujifilm_pro_400h"
        try newer.save(for: savedAgain)
        try FileManager.default.moveItem(at: savedAgain, to: movedAgain)
        XCTAssertEqual(Sidecar.load(for: movedAgain)?.params.filmStock, "fujifilm_pro_400h",
                       "The latest edit must follow the renamed file in the same session")
    }

    /// PRD R2: a pasted frame never shows its old look. Its sidecar is written
    /// at once, its resident print is dropped (`select` would show it first),
    /// and opening it develops it with the pasted film rather than stopping at
    /// the decode.
    func testAPasteOntoPickedFramesWritesThemAndOpeningOneDevelopsIt() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 3)
        let (a, b, c) = (urls[0], urls[1], urls[2])
        let s = Session()
        s.open(urls: urls)
        try await waitUntil("the engine to warm up") { s.serviceReady }

        // b has been printed, so it has a resident print to lose.
        s.click(b)
        try await waitUntil("b to decode") { s.decoded != nil }
        s.requestPrint()
        try await settle(s)
        XCTAssertNotNil(s.renderer.store.print(for: b))

        s.click(a)
        try await waitUntil("a to decode") { s.selection == a && s.decoded != nil }
        s.selectFilmStock("kodak_gold_200")
        // Let a's own develop finish first. A develop still in flight when the
        // canvas moves follows the newest load (`ensureDeveloped`) and would
        // develop b by itself, which is not what this test is about.
        try await settle(s)
        s.clipboardGroups = [.film, .print]
        s.copySettings()
        XCTAssertEqual(s.clipboard?.groups, [.film, .print])
        s.click(b, command: true)
        s.click(c, command: true)
        XCTAssertEqual(Set(s.pasteTargets), Set(urls))
        s.pasteSettings()

        for url in [b, c] {
            let saved = try XCTUnwrap(Sidecar.load(for: url), "\(url.lastPathComponent) has no sidecar")
            XCTAssertEqual(saved.params.filmStock, "kodak_gold_200")
            XCTAssertEqual(saved.state, .stale)
            XCTAssertEqual(s.frameStates[url], .stale)
        }
        XCTAssertNil(s.renderer.store.print(for: b), "b's old print would be shown when it is opened")

        s.click(b)
        try await waitUntil("b to develop on open", timeout: 90) {
            s.selection == b && s.serviceSessionIDForExport != nil && s.frameStates[b] == .processed
        }
        XCTAssertEqual(s.params.filmStock, "kodak_gold_200")
        XCTAssertEqual(s.scheduler.sent.filmStock, "kodak_gold_200")
        s.flushSave()
        XCTAssertEqual(Sidecar.load(for: b)?.state, .processed, "the develop did not clear the stale mark on disk")
    }

    /// PRD R4: one ⌘Z undoes the whole paste on the frame on the canvas.
    func testOneUndoRestoresTheWholePaste() async throws {
        let url = try copies(of: "_smoke_1mp.tif")[0]
        let s = Session()
        s.open(urls: [url])
        try await waitUntil("the frame to decode") { s.decoded != nil }
        let before = s.sidecar

        var p = s.params
        p.filmStock = "kodak_gold_200"
        p.printBrightnessStops = 1
        p.effects.grain = 1.5
        s.clipboardGroups = Set(ClipboardGroup.allCases)
        s.sidecar.params = p        // the source state, without an undo step of its own
        s.copySettings()
        s.sidecar = before

        // Edits within half a second share an undo step; the paste is its own.
        try await Task.sleep(for: .milliseconds(600))
        s.pasteSettings()
        XCTAssertEqual(s.params.filmStock, "kodak_gold_200")
        XCTAssertEqual(s.params.effects.grain, 1.5)
        s.undo()
        XCTAssertEqual(s.sidecar.params, before.params)
        XCTAssertEqual(s.sidecar.decode, before.decode)
    }

    /// PRD R6.
    func testPasteIsRefusedDuringABatchExport() async throws {
        let url = try copies(of: "_smoke_1mp.tif")[0]
        let s = Session()
        s.open(urls: [url])
        try await waitUntil("the frame to decode") { s.decoded != nil }
        s.copySettings()
        var p = s.params
        p.printBrightnessStops = 1
        s.params = p
        s.batchExporting = true
        XCTAssertFalse(s.canPasteSettings)
        s.pasteSettings()
        XCTAssertEqual(s.params.printBrightnessStops, 1, "a paste landed during a batch export")
        s.batchExporting = false
    }

    // MARK: - §5.2 the placement is fitted on the target

    /// A pasted Scene Placement is the target's own Fit at the pasted
    /// pull-back — the same curve a person placing it by hand gets — and not
    /// the source's.
    func testAPastedPlacementIsFittedOnTheTarget() async throws {
        let smoke = try copies(of: "_smoke_1mp.tif")[0]
        let raw = try copies(of: "A7m3/DSC03710.ARW")[0]
        let s = Session()
        s.open(urls: [smoke, raw])
        try await waitUntil("the engine to warm up") { s.serviceReady }

        // A pull-back both frames can take: a stop past the larger of the two
        // minimums the Fit reports.
        func developAndMeasure(_ url: URL) async throws -> Double {
            s.click(url)
            try await waitUntil("\(url.lastPathComponent) to decode", timeout: 60) {
                s.selection == url && s.decoded != nil
            }
            s.requestPrint()
            try await settle(s)
            let m = await s.measureLatitude()
            let reply = try XCTUnwrap(m, "\(url.lastPathComponent) cannot be measured: \(s.latitude.failure ?? "no reason")")
            return reply.fit.highlight.minimumPullBack
        }
        let pullBack = max(try await developAndMeasure(smoke), try await developAndMeasure(raw), 0) + 1

        // The target's own fit, by hand: the control.
        let direct = await s.placeSceneNow(highlight: pullBack, shadow: 0)
        XCTAssertEqual(direct?.fit.valid, true, "the RAW refused \(pullBack) stops: \(String(describing: direct?.fit.issues))")
        let byHand = s.params.sceneLatitude
        XCTAssertTrue(byHand.active)
        s.resetScenePlacement()
        try await settle(s)

        // The source: the smoke frame, placed at the same pull-back.
        s.click(smoke)
        // A frame reopened from the display cache has no `decoded`; the
        // develop decodes it itself (`ensureDeveloped`).
        XCTAssertEqual(s.selection, smoke)
        s.requestPrint()
        try await settle(s)
        let placed = await s.placeSceneNow(highlight: pullBack, shadow: 0)
        XCTAssertEqual(placed?.fit.valid, true, "the smoke frame refused \(pullBack) stops")
        try await settle(s)
        let sourceCurve = s.params.sceneLatitude
        XCTAssertNotEqual(sourceCurve.highlightKnee, byHand.highlightKnee,
                          "the two frames fit the same curve, so this test cannot tell a paste from a fit")
        s.clipboardGroups = [.camera]
        s.copySettings()

        s.click(raw)
        XCTAssertEqual(s.selection, raw)
        s.pasteSettings()
        XCTAssertTrue(s.sidecar.placementNeedsFit)
        try await waitUntil("the pasted placement to be fitted", timeout: 90) {
            s.serviceSessionIDForExport != nil && !s.sidecar.placementNeedsFit
        }
        let pasted = s.params.sceneLatitude
        XCTAssertTrue(pasted.active)
        XCTAssertEqual(pasted.highlightPullBack, pullBack)
        XCTAssertEqual(pasted.highlightKnee, byHand.highlightKnee, accuracy: 1e-6)
        XCTAssertEqual(pasted.highlightRoom, byHand.highlightRoom, accuracy: 1e-6)
        XCTAssertEqual(pasted.shadowKnee, byHand.shadowKnee, accuracy: 1e-6)
        XCTAssertEqual(pasted.shadowRoom, byHand.shadowRoom, accuracy: 1e-6)
    }

    func testMultiplePicksDisableCopyAndAllowPasteWithoutAnOpenCanvasFrame() async throws {
        let urls = try copies(of: "_smoke_1mp.tif", count: 3)
        let s = Session()
        s.open(urls: urls)
        try await waitUntil("the source to decode") { s.decoded != nil }
        s.sidecar.params.printBrightnessStops = 2
        // Print exposure belongs to the Print stage after process-group migration.
        s.clipboardGroups = [.print]
        s.copySettings()
        for url in urls where url != s.selection { s.click(url, command: true) }
        XCTAssertEqual(s.pasteTargets.count, 3)
        XCTAssertFalse(s.canRequestCopySettings)
        XCTAssertFalse(s.canCopySettings)
        s.requestCopySettings()
        XCTAssertNil(s.copySettingsRequest)
        // The selected batch is sufficient; an open canvas is not required.
        s.selection = nil
        XCTAssertTrue(s.canPasteSettings)
        s.pasteSettings()
        for url in urls {
            XCTAssertEqual(Sidecar.load(for: url)?.params.printBrightnessStops, 2)
            XCTAssertEqual(s.frameStates[url], .stale)
        }
    }

    // MARK: - helpers

    /// Developed, nothing queued, and the last render landed.
    private func settle(_ s: Session) async throws {
        try await waitUntil("the develop", timeout: 90) {
            s.serviceSessionIDForExport != nil && !s.busy && !s.scheduler.pending
        }
        // A render requested by the trailing `request` is still in flight for a
        // moment after `pending` clears; the print lands with it.
        try await Task.sleep(for: .milliseconds(800))
        try await waitUntil("the queue to drain", timeout: 30) { !s.busy && !s.scheduler.pending }
    }

    private func meanLuma(_ s: Session, _ url: URL) throws -> Double {
        let tex = try XCTUnwrap(s.renderer.store.print(for: url), "no print is resident")
        let px = try samples(tex, s.renderer.device)
        var sum = 0.0, n = 0.0
        for i in stride(from: 0, to: px.count - 3, by: 4) {
            sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
            n += 1
        }
        return sum / max(n, 1)
    }

    private func samples(_ texture: MTLTexture, _ device: MTLDevice) throws -> [UInt16] {
        XCTAssertEqual(texture.pixelFormat, .rgba16Unorm)
        guard texture.pixelFormat == .rgba16Unorm else { return [] }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: texture.width,
                                                         height: texture.height, mipmapped: false)
        d.storageMode = .shared
        let copy = try XCTUnwrap(device.makeTexture(descriptor: d))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: texture, to: copy)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        var out = [UInt16](repeating: 0, count: texture.width * texture.height * 4)
        out.withUnsafeMutableBytes {
            copy.getBytes($0.baseAddress!, bytesPerRow: texture.width * 8,
                          from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return out
    }

    private func waitUntil(_ what: String, timeout: Double = 30,
                           _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what)")
    }
}
