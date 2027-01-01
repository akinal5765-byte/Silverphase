import XCTest

@MainActor
final class SessionDisplayCacheTests: XCTestCase {
    func testRAWSharpeningSeparatesDecodeAndPrintKeysButNotFlatFiles() {
        for ext in ["dng", "spektrapair", "jpeg"] {
            let url = URL(fileURLWithPath: "/nonexistent/test." + ext)
            let settings = DecodeSettings()
            let displayOff = Session.displayCacheKey(url: url, settings: settings, previewLongEdge: 2048, engineVersion: "test")
            let displayOn = Session.displayCacheKey(url: url, settings: settings, previewLongEdge: 2048,
                                                    engineVersion: "test", useSystemRAWSharpening: true)
            let printOff = Session.printCacheKey(url: url, params: .default, decode: settings, tier: .live,
                                                previewLongEdge: 2048, engineVersion: "test")
            let printOn = Session.printCacheKey(url: url, params: .default, decode: settings, tier: .live,
                                               previewLongEdge: 2048, engineVersion: "test", useSystemRAWSharpening: true)
            let displayContrast = Session.displayCacheKey(url: url, settings: settings, previewLongEdge: 2048,
                                                          engineVersion: "test", useSystemRAWLocalContrast: true)
            let printContrast = Session.printCacheKey(url: url, params: .default, decode: settings, tier: .live,
                                                      previewLongEdge: 2048, engineVersion: "test", useSystemRAWLocalContrast: true)
            XCTAssertEqual(displayOff == displayContrast, ext == "jpeg", ext)
            XCTAssertEqual(printOff == printContrast, ext == "jpeg", ext)
            XCTAssertEqual(displayOn == displayContrast, ext == "jpeg", ext)
            XCTAssertEqual(printOn == printContrast, ext == "jpeg", ext)
            let versions = ext == "spektrapair" ? ["8/8", "9/8", "8/9DNG"] : ["8", "9", "9DNG"]
            let display = versions.map { version in
                Session.displayCacheKey(url: url, settings: settings, previewLongEdge: 2048,
                                        engineVersion: "test", decoderVersion: version).configuration
            }
            let prints = versions.map { version in
                Session.printCacheKey(url: url, params: .default, decode: settings, tier: .live,
                                      previewLongEdge: 2048, engineVersion: "test", decoderVersion: version).configuration
            }
            XCTAssertEqual(Set(display).count, ext == "jpeg" ? 1 : 3, ext)
            XCTAssertEqual(Set(prints).count, ext == "jpeg" ? 1 : 3, ext)
            XCTAssertEqual(displayOff == displayOn, ext == "jpeg", ext)
            XCTAssertEqual(printOff == printOn, ext == "jpeg", ext)
        }
    }

    func testFileIdentitySurvivesRenameButRejectsReplacementAndMissingFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appending(path: "a.arw")
        let renamed = directory.appending(path: "b.arw")
        try Data([1, 2, 3]).write(to: original)
        let initial = try XCTUnwrap(CacheKey.fileIdentity(for: original))
        try FileManager.default.moveItem(at: original, to: renamed)
        XCTAssertEqual(CacheKey.fileIdentity(for: renamed), initial)
        XCTAssertNil(CacheKey.fileIdentity(for: original))
        try Data([4, 5, 6]).write(to: renamed, options: .atomic)
        let replacement = try XCTUnwrap(CacheKey.fileIdentity(for: renamed))
        XCTAssertNotEqual(replacement, initial)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: renamed.path)
        XCTAssertNotEqual(CacheKey.fileIdentity(for: renamed), replacement)
    }

    func testPrintIdentityKeepsExactWireValuesAndEngineFraming() {
        var a = FilmParams.default
        a.exposureCompensationEV = 1.23401
        var b = a
        b.exposureCompensationEV = 1.23402
        XCTAssertNotEqual(Session.printStamp(a), Session.printStamp(b))
        a.filmEdge.active = true
        b = a
        b.filmEdge.framing = "different-cut"
        XCTAssertNotEqual(Session.printStamp(a), Session.printStamp(b))
    }

    func testSelectOnlyPublishesVerifiedResidentPrintAndOriginal() throws {
        let directory = cacheRoot()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = Sidecar.storeDirectory
        Sidecar.useStore(at: directory)
        defer { Sidecar.useStore(at: previous); try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "a.tif")
        let second = directory.appending(path: "b.tif")
        try PortTestFrame.write(to: url)
        try PortTestFrame.write(to: second, highContrast: true)
        let session = Session(diagnostics: try freshDiagnostics())
        session.diagnostics.noteCapabilities(json: nil, version: "test")
        let store = session.renderer.store
        let original = try XCTUnwrap(store.makeWritable(width: 16, height: 12))
        let print = try XCTUnwrap(store.makeWritable(width: 16, height: 12))
        let saved = Sidecar()
        try saved.save(for: url)
        let source = Session.displayCacheKey(url: url, settings: saved.decode,
            previewLongEdge: session.previewLongEdge, engineVersion: "test")
        let key = Session.printCacheKey(url: url, params: saved.params, decode: saved.decode, tier: .live,
            previewLongEdge: session.previewLongEdge, engineVersion: "test")
        store.setSource(original, for: url, cacheKey: source)
        store.setPrint(print, for: url, cacheKey: key)
        // All assertions inspect the synchronous first picture, before the
        // queued decoder can hide an incorrect resident restoration.
        session.select(url)
        XCTAssertTrue(session.renderer.live === print)
        XCTAssertTrue(session.renderer.original === original)
        session.setTemperature(7100)
        session.select(second)
        session.select(url)
        XCTAssertEqual(session.sidecar.decode.temperature, 7100)
        XCTAssertNil(session.renderer.live)
        XCTAssertNil(session.renderer.original)
        XCTAssertNil(store.print(for: url))

        session.select(second)
        try saved.save(for: url)
        store.setPrint(print, for: url) // unkeyed interactive draft
        store.setSource(original, for: url)
        session.select(url)
        XCTAssertNil(session.renderer.live)
        XCTAssertNil(session.renderer.original)

        session.select(second)
        store.setPrint(print, for: url, cacheKey: key)
        store.setSource(original, for: url, cacheKey: source)
        try Data(contentsOf: second).write(to: url, options: .atomic)
        session.select(url)
        XCTAssertNil(session.renderer.live)
        XCTAssertNil(session.renderer.original)
        XCTAssertEqual(session.decodeCount, 0)
        session.remove(url)
    }

    func testCameraFitStampBindsWBAndReturnsOnlyToFullMatchingDecode() {
        let url = URL(fileURLWithPath: "/nonexistent/case.ARW")
        let original = DecodeKey(url: url, settings: DecodeSettings(), decoderVersion: "9")
        var replaced = original
        replaced.sourceIdentity = "first"
        let firstFit = replaced.cameraMatchStamp()
        replaced.sourceIdentity = "replacement"
        XCTAssertNotEqual(firstFit, replaced.cameraMatchStamp())
        var changed = original.settings
        changed.temperature = 6500 // readout only while as-shot
        let asShot = DecodeKey(url: url, settings: changed, decoderVersion: "9")
        XCTAssertEqual(asShot.cameraMatchStamp(), original.cameraMatchStamp())
        changed.whiteBalance = .custom
        let warmer = DecodeKey(url: url, settings: changed, decoderVersion: "9")
        XCTAssertNotEqual(warmer.cameraMatchStamp(), original.cameraMatchStamp())
        XCTAssertNotEqual(warmer.cameraMatchStamp(rawPreviewEdge: 1600), warmer.cameraMatchStamp())
        changed.tint = 15
        let tinted = DecodeKey(url: url, settings: changed, decoderVersion: "9")
        XCTAssertNotEqual(warmer.cameraMatchStamp(), tinted.cameraMatchStamp())
    }

    func testDecodeChangeReplacesOnlyAutomaticCameraExposure() {
        var tone = CameraTone()
        tone.matchesCameraBrightness = true
        tone.prepExposure = 2.5
        tone.matchedCameraExposure = 1
        tone.matchedCameraHighlightLimited = true
        let current = RAWDecoder.cacheStamp(version: "9", useSystemLocalContrast: false, sharpening: false)
        tone.invalidateCameraMatch(for: current)
        XCTAssertTrue(tone.needsCameraBrightnessMatch, "legacy fit must be recomputed")
        XCTAssertNil(tone.matchedCameraHighlightLimited)
        tone.matchedCameraDecode = current
        tone.matchedCameraExposure = 1
        tone.invalidateCameraMatch(for: current)
        XCTAssertEqual(tone.effectivePrepExposure, 3)
        XCTAssertEqual(tone.prepExposure, 2.5)
        tone.invalidateCameraMatch(for: RAWDecoder.cacheStamp(version: "8", useSystemLocalContrast: false, sharpening: false))
        XCTAssertTrue(tone.needsCameraBrightnessMatch)
        tone.cameraBrightnessMatchFailed = true
        tone.matchedCameraDecode = current
        tone.invalidateCameraMatch(for: current)
        XCTAssertFalse(tone.needsCameraBrightnessMatch)
        tone.invalidateCameraMatch(for: RAWDecoder.cacheStamp(version: "9", useSystemLocalContrast: true, sharpening: false))
        XCTAssertTrue(tone.needsCameraBrightnessMatch)
        XCTAssertEqual(tone.prepExposure, 2.5)
    }

    private func smokeFrame() throws -> URL {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "tests/Test_image/_smoke_1mp.tif")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path),
                          "the 1 MP smoke frame is not in this checkout")
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "spk-display-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return url
    }

    private func freshDiagnostics() throws -> Diagnostics {
        let name = "spk-display-defaults-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return Diagnostics(defaults: defaults)
    }

    private func cacheRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "spk-display-store-\(UUID().uuidString)")
    }

    private func waitUntil(_ what: String, timeout: Double = 10,
                           _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("timed out waiting for \(what)")
    }

    func testDisplayHitRestoresRGBAWithoutBecomingLinearDecodeData() async throws {
        let url = try smokeFrame()
        let diagnostics = try freshDiagnostics()
        let store = try DiskCacheStore(root: cacheRoot())
        let session = Session(diagnostics: diagnostics, diskCache: store)
        // Every disk-cache key carries the engine version, and warm-up
        // publishes it from a detached task. Wait for the real one rather than
        // planting a stub and racing it: a stub only survived while the lookup
        // beat warm-up, so this test passed on a cold process and failed once
        // enough earlier tests had warmed the engine. See `Session.awaitBoot`.
        try await waitUntil("warm-up to publish the engine version") {
            diagnostics.engineVersion != nil
        }
        let engineVersion = try XCTUnwrap(diagnostics.engineVersion)

        let pixels = Data([
            0x00, 0x00, 0x80, 0xff, 0x00, 0x00, 0xff, 0xff,
            0x00, 0x00, 0xff, 0x00, 0x00, 0x00, 0x80, 0x80,
        ])
        let key = Session.displayCacheKey(
            url: url,
            settings: DecodeSettings(),
            previewLongEdge: session.previewLongEdge,
            engineVersion: engineVersion
        )
        try await store.store(
            key: key,
            data: pixels,
            width: 2,
            height: 1,
            sourceWidth: 5_504,
            sourceHeight: 8_256,
            format: "rgba16Unorm",
            costMs: 485
        )

        session.open(urls: [url])
        try await waitUntil("the display cache to land") {
            session.displayCacheHitCount == 1
        }
        XCTAssertNil(session.lastDisplayCacheMiss,
                     "the open did not use the planted entry; the lookup stopped at this step")

        let texture = try XCTUnwrap(session.renderer.store.source(for: url))
        XCTAssertEqual(texture.width, 2)
        XCTAssertEqual(texture.height, 1)
        XCTAssertEqual(texture.rgba16Bytes(), pixels)
        XCTAssertEqual(session.sourceLongEdge, 8_256)
        XCTAssertNil(session.decoded,
                     "an RGBA display entry must not satisfy the linear decode contract")
        XCTAssertEqual(session.decodeCount, 0,
                       "a display-cache hit constructed a CIRAWFilter and decoded the frame")

        session.requestPrint()
        try await waitUntil("the linear decode on demand", timeout: 30) {
            session.decodeCount == 1 && session.decoded != nil
        }
    }
}
