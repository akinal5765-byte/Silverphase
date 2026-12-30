//  FrontendPolicyTests.swift — the pure decisions added with the polish pass.
//
//  These are not coverage for its own sake. Each one pins a rule whose wrong
//  value is invisible in a screenshot: whether a frame gets a native render at
//  all, whether two files share a sidecar, and whether a resident render is
//  still the truth.

import AppKit
import Metal
import XCTest

private actor ControlledSchedulerRender {
    private var pending: [CheckedContinuation<RenderOutcome, Error>] = []
    private(set) var requests: [RenderRequest] = []

    var count: Int { pending.count }

    func render(_ method: Method, _ request: RenderRequest) async throws -> RenderOutcome {
        requests.append(request)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RenderOutcome, Error>) in
            pending.append(continuation)
        }
    }

    func finishNext() {
        let continuation = pending.removeFirst()
        continuation.resume(returning: RenderOutcome(
            response: RenderResponse(progressID: "test", tier: "live", elapsedMs: 1,
                                     reprint: true, negativeWasCached: true,
                                     previewPath: nil, exportPath: nil, rawPath: nil,
                                     width: 1, height: 1),
            texture: nil, progress: nil))
    }
}

@MainActor
final class RenderSchedulerTests: XCTestCase {
    func testFitProvenanceWithoutWireChangeSettlesScheduler() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(debounce: (.zero, .zero), render: { method, request in
            try await controlled.render(method, request)
        })
        var matched = FilmParams.default
        matched.selectMeter(EditorMeter.original)
        matched.cameraTone.matchedCameraExposure = 0
        matched.cameraTone.matchedCameraDecode = "old-fit"
        _ = scheduler.reset(sessionID: "match-metadata", params: matched, previewEdge: 2560)
        var updated = matched
        updated.cameraTone.matchedCameraDecode = "new-fit"
        XCTAssertTrue(updated.delta(from: matched).delta.isEmpty)
        scheduler.request(updated)
        try await waitFor { !scheduler.pending }
        XCTAssertEqual(scheduler.sent.cameraTone.matchedCameraDecode, "new-fit")
        let count = await controlled.count
        XCTAssertEqual(count, 0)
        scheduler.invalidate()
    }

    func testShootLayerEditsAlsoPresentFramesBeforeRelease() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(debounce: (.milliseconds(300), .milliseconds(300)), render: { method, request in
            try await controlled.render(method, request)
        })
        _ = scheduler.reset(sessionID: "shoot-stream", params: .default, previewEdge: 2560)
        var applied: [Double] = []
        scheduler.onResult = { [weak scheduler] _, _ in
            if let scheduler { applied.append(scheduler.sent.exposureCompensationEV) }
        }
        scheduler.setInteraction(true, pixelLongEdge: 2560, elapsedMs: 100)
        var edit = FilmParams.default
        edit.exposureCompensationEV = 0.5
        scheduler.request(edit)
        try await waitFor { await controlled.count == 1 }
        edit.exposureCompensationEV = 1
        scheduler.request(edit)
        await controlled.finishNext()
        try await waitFor { let count = await controlled.count; return applied == [0.5] && count == 1 }
        let requests = await controlled.requests
        XCTAssertEqual(requests.first?.layer, "shoot")
        await controlled.finishNext()
        try await waitFor { applied == [0.5, 1] && !scheduler.pending }
        scheduler.invalidate()
    }

    func testDraggingPresentsCompletedFramesWhileNewerEditsArePending() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(debounce: (.zero, .zero), render: { method, request in
            try await controlled.render(method, request)
        })
        _ = scheduler.reset(sessionID: "dragging", params: .default, previewEdge: 2560)
        var applied: [Double] = []
        scheduler.onResult = { _, _ in applied.append(scheduler.sent.printBrightnessStops) }
        scheduler.setInteraction(true, pixelLongEdge: 2560, elapsedMs: 100)
        var edit = FilmParams.default
        edit.printBrightnessStops = 0.5
        scheduler.request(edit)
        try await waitFor { await controlled.count == 1 }
        edit.printBrightnessStops = 0.8
        scheduler.request(edit)
        await controlled.finishNext()
        try await waitFor { let count = await controlled.count; return applied == [0.5] && count == 1 }
        await controlled.finishNext()
        try await waitFor { applied == [0.5, 0.8] && !scheduler.pending }
        scheduler.invalidate()
    }

    func testRulerValueAreaDragsAndOnlyEntersTextOnDoubleClick() throws {
        let input = DesktopRulerInput.InputView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        input.valueEntryWidth = 48
        var edits = 0
        var resets = 0
        var drags: [Double] = []
        input.editValue = { edits += 1 }
        input.reset = { resets += 1 }
        input.change = { drags.append($0) }

        func event(_ type: NSEvent.EventType, x: CGFloat, clicks: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 12),
                                           modifierFlags: [], timestamp: 1, windowNumber: 0,
                                           context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }

        input.mouseDown(with: try event(.leftMouseDown, x: 180, clicks: 1))
        input.mouseUp(with: try event(.leftMouseUp, x: 180, clicks: 1))
        XCTAssertEqual(edits, 0)

        input.mouseDown(with: try event(.leftMouseDown, x: 180, clicks: 2))
        input.mouseUp(with: try event(.leftMouseUp, x: 180, clicks: 2))
        XCTAssertEqual(edits, 1)
        XCTAssertEqual(resets, 0)

        input.mouseDown(with: try event(.leftMouseDown, x: 180, clicks: 2))
        input.mouseDragged(with: try event(.leftMouseDragged, x: 155, clicks: 2))
        input.mouseUp(with: try event(.leftMouseUp, x: 155, clicks: 2))
        XCTAssertEqual(drags, [-25])
        XCTAssertEqual(edits, 1)

        input.mouseDown(with: try event(.leftMouseDown, x: 80, clicks: 2))
        input.mouseUp(with: try event(.leftMouseUp, x: 80, clicks: 2))
        XCTAssertEqual(resets, 1)
    }

    func testHapticGateOnlyRequestsFeedbackForChangedSliderTicks() {
        XCTAssertFalse(RulerFeedbackGate.shouldPerform(draggingSlider: false, previousTick: 0, tick: 1, elapsed: 1))
        XCTAssertFalse(RulerFeedbackGate.shouldPerform(draggingSlider: true, previousTick: nil, tick: 1, elapsed: 1))
        XCTAssertFalse(RulerFeedbackGate.shouldPerform(draggingSlider: true, previousTick: 1, tick: 1, elapsed: 1))
        XCTAssertFalse(RulerFeedbackGate.shouldPerform(draggingSlider: true, previousTick: 0, tick: 1, elapsed: 0.01))
        XCTAssertTrue(RulerFeedbackGate.shouldPerform(draggingSlider: true, previousTick: 0, tick: 1, elapsed: 1))
    }

    func testReleaseRestoresQualityThroughTheSameSerialLoop() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(debounce: (.zero, .zero), render: { method, request in
            try await controlled.render(method, request)
        })
        _ = scheduler.reset(sessionID: "adaptive", params: .default, previewEdge: 2560)
        var applied = 0
        scheduler.onResult = { _, _ in applied += 1 }
        scheduler.setInteraction(true, pixelLongEdge: 1100, elapsedMs: 1000)
        var edit = FilmParams.default
        edit.printBrightnessStops = 0.5
        scheduler.request(edit)
        try await waitFor { await controlled.count == 1 }
        let first = await controlled.requests
        XCTAssertEqual(first.first?.paramsDelta?["preview_long_edge"], .double(1600))
        scheduler.setInteraction(false, pixelLongEdge: 1100, elapsedMs: 100)
        await controlled.finishNext()
        try await waitFor { await controlled.requests.count == 2 }
        XCTAssertEqual(applied, 0, "an in-flight soft result must not cover the released value")
        let requests = await controlled.requests
        XCTAssertEqual(requests.last?.paramsDelta?["preview_long_edge"], .double(2560))
        await controlled.finishNext()
        try await waitFor { !scheduler.pending && applied == 1 }
        XCTAssertEqual(scheduler.renderedPreviewEdge, 2560)
        XCTAssertEqual(scheduler.sent, edit)
    }

    @MainActor
    func testMissingSavedMaterialExplainsRecoveryWithoutExposingPaths() {
        let stock = "missing_saved_film"
        let raw = "no profile '\(stock)' (cannot open /private/photo/material.json)"
        let message = EngineMessage.userFacing(EngineClient.ClientError.engine(raw))
        XCTAssertTrue(message.contains(stock))
        XCTAssertFalse(message.contains("/private/photo"))
        XCTAssertNotEqual(message, raw)
    }

    func testDesktopRulerUsesIOSPrecisionAndLandmarks() {
        XCTAssertEqual(ToolRulerScale.quantized(0.85, in: -4...4, resolution: 0.01), 0.85, accuracy: 1e-9)
        let ticks = ToolRulerScale.ticks(in: -4...4, range: -4...4, step: 1 / 3, anchor: 0, keyMarks: [])
        XCTAssertEqual(ticks.filter { abs($0.value) < 1e-9 }.count, 1)
        XCTAssertTrue(ticks.first { abs($0.value - 1) < 1e-9 }?.major == true)
        XCTAssertEqual(ToolRulerScale.advanced(0.85, forward: true, range: -4...4, resolution: 0.01), 0.86, accuracy: 1e-9)
    }

    func testInteractionResolutionHasBoundedHysteresis() {
        XCTAssertEqual(RenderScheduler.nextInteractionEdge(1600, elapsedMs: 201, ceiling: 2560), 1280)
        XCTAssertEqual(RenderScheduler.nextInteractionEdge(800, elapsedMs: 300, ceiling: 2560), 800)
        XCTAssertEqual(RenderScheduler.nextInteractionEdge(2500, elapsedMs: 69, ceiling: 2560), 2560)
        XCTAssertEqual(RenderScheduler.nextInteractionEdge(1600, elapsedMs: 100, ceiling: 2560), 1600)
    }

    func testAnOlderParameterResultNeverReachesTheCanvas() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(render: { method, request in
            try await controlled.render(method, request)
        })
        var applied = 0
        scheduler.onResult = { _, _ in applied += 1 }
        _ = scheduler.reset(sessionID: "test", params: .default)

        var first = FilmParams.default
        first.printBrightnessStops = 0.5
        scheduler.request(first)
        try await waitFor { await controlled.count == 1 }

        var latest = first
        latest.printBrightnessStops = 1.0
        scheduler.request(latest)
        await controlled.finishNext()
        try await waitFor { await controlled.count == 1 && scheduler.sent == first }
        XCTAssertEqual(applied, 0, "the old print must never cover the newer slider value")

        await controlled.finishNext()
        try await waitFor { applied == 1 && scheduler.sent == latest }
        XCTAssertFalse(scheduler.pending)
    }

    func testAnOldLoopCannotClearTheNewSessionsLoop() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(render: { method, request in
            try await controlled.render(method, request)
        })
        var first = FilmParams.default
        first.printBrightnessStops = 0.5
        _ = scheduler.reset(sessionID: "first", params: .default)
        scheduler.request(first)
        try await waitFor { await controlled.count == 1 }

        var second = FilmParams.default
        second.printBrightnessStops = 1.0
        _ = scheduler.reset(sessionID: "second", params: .default)
        scheduler.request(second)
        try await waitFor { await controlled.count == 2 }
        await controlled.finishNext() // the old session finishes after reset
        try await waitFor { await controlled.count == 1 }

        var latest = second
        latest.printBrightnessStops = 1.5
        scheduler.request(latest)
        try await Task.sleep(for: .milliseconds(100))
        let active = await controlled.count
        XCTAssertEqual(active, 1, "a second loop must not start beside the new session's render")

        await controlled.finishNext()
        try await waitFor { await controlled.count == 1 && scheduler.sent == second }
        await controlled.finishNext()
        try await waitFor { scheduler.sent == latest && !scheduler.pending }
    }

    /// The debounce is counted from the last edit, not charged again after
    /// every render: an edit that has already sat out its window while the
    /// previous render ran is sent the moment that render returns. A lone
    /// edit still waits the whole window.
    ///
    /// The window is widened to 300 ms so neither half depends on timer
    /// jitter: the old fixed sleep would leave the second render unsent at
    /// the 120 ms check, and the new one has nothing left to wait.
    func testAnEditMadeDuringARenderIsNotDebouncedAgain() async throws {
        let controlled = ControlledSchedulerRender()
        let scheduler = RenderScheduler(debounce: (.milliseconds(300), .milliseconds(300)),
                                        render: { method, request in
            try await controlled.render(method, request)
        })
        _ = scheduler.reset(sessionID: "test", params: .default)

        var first = FilmParams.default
        first.printBrightnessStops = 0.5
        scheduler.request(first)
        try await Task.sleep(for: .milliseconds(120))
        let early = await controlled.count
        XCTAssertEqual(early, 0, "a lone edit still waits out its debounce")
        try await waitFor { await controlled.count == 1 }

        var latest = first
        latest.printBrightnessStops = 1.0
        scheduler.request(latest)
        try await Task.sleep(for: .milliseconds(400))
        await controlled.finishNext()
        try await Task.sleep(for: .milliseconds(120))
        let active = await controlled.count
        XCTAssertEqual(active, 1, "the edit already waited while the render ran")

        await controlled.finishNext()
        try await waitFor { scheduler.sent == latest && !scheduler.pending }
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("the controlled render did not reach its expected state")
    }
}

@MainActor
final class FrontendPolicyTests: XCTestCase {
    func testGitHubUpdatesReportAnExhaustedRateLimit() throws {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: DesktopGitHubRelease.releasesURL, statusCode: 403, httpVersion: "HTTP/2",
            headerFields: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1793864585"]
        ))
        XCTAssertThrowsError(try DesktopGitHubRelease.parse(Data(), response: response)) { error in
            guard case DesktopGitHubRelease.CheckError.rateLimited(let retryAt) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
            XCTAssertEqual(retryAt, Date(timeIntervalSince1970: 1793864585))
        }
    }

    func testGitHubUpdatesUseTheNewestStableMacPackage() throws {
        func release(_ version: String, mac: Bool = true, prerelease: Bool = false, tagPrefix: String = "v") -> [String: Any] {
            let name = "Silverphase-\(version)" + (mac ? "-macOS-arm64.dmg" : "-iOS-unsigned.ipa")
            let url = "https://github.com/akinal5765-byte/Silverphase/releases/download/\(tagPrefix)\(version)/\(name)"
            return ["tag_name": "\(tagPrefix)\(version)", "draft": false, "prerelease": prerelease,
                    "assets": [["name": name, "browser_download_url": url]]]
        }

        let releases = [release("2.0.0", mac: false), release("1.8.0", prerelease: true),
                        release("1.0.9"), release("1.0.10", tagPrefix: "macos-v")]
        let latest = try XCTUnwrap(DesktopGitHubRelease.latest(in: JSONSerialization.data(withJSONObject: releases)))
        XCTAssertEqual(latest.version, "1.0.10")
        XCTAssertEqual(latest.downloadURL.lastPathComponent, "Silverphase-1.0.10-macOS-arm64.dmg")
    }

    func testRulerInteractionAndNextEditHaveSeparateUndoSteps() {
        let session = Session()
        session.selection = FileManager.default.temporaryDirectory.appending(path: "ruler-undo-\(UUID().uuidString).tif")
        let original = session.params.exposureCompensationEV
        session.parameterInteraction(true)
        var params = session.params
        params.exposureCompensationEV = 0.85
        session.params = params
        params.exposureCompensationEV = 1.23
        session.params = params
        session.parameterInteraction(false)
        params.exposureCompensationEV = 2
        session.params = params
        session.undo()
        XCTAssertEqual(session.params.exposureCompensationEV, 1.23)
        session.undo()
        XCTAssertEqual(session.params.exposureCompensationEV, original)
    }


    /// The four slide films are the four the catalogue calls positive, and
    /// none of them declares a paper.
    ///
    /// Pinned against the catalogue rather than a hard-coded list: the rule is
    /// "a positive has no print stage", and a profile added later should be
    /// caught by `type` rather than by someone remembering this test.
    func testTheCatalogueKnowsWhichFilmsAreSlides() {
        let catalog = StockCatalog.shared
        let positives = catalog.films.filter { $0.isPositive && !$0.isExperimental }.map(\.id).sorted()
        XCTAssertEqual(positives, ["fujifilm_provia_100f", "fujifilm_velvia_100",
                                   "kodak_ektachrome_100", "kodak_kodachrome_64"])
        for film in catalog.films where film.isPositive {
            XCTAssertNil(film.targetPrint,
                         "\(film.id) is a positive and must declare no paper")
        }
    }

    /// A slide film cannot be printed onto paper, and the refusal is in the
    /// model rather than only in the greying.
    ///
    /// `PrintProfileSection` greys the rows so the interface says *why*, but a
    /// rule enforced only by a disabled row is a rule any other caller — a
    /// menu item, a restored sidecar — walks straight past.
    func testASlideFilmRefusesAPaperAndScansInstead() {
        let session = Session()
        var p = session.params
        p.filmStock = "kodak_portra_400"
        p.printStock = "kodak_portra_endura"
        p.scanFilm = false
        session.params = p

        // A negative prints, and the paper takes.
        session.selectPrintStock("kodak_super_endura")
        XCTAssertEqual(session.params.printStock, "kodak_super_endura")
        XCTAssertFalse(session.params.scanFilm)
        XCTAssertFalse(session.filmIsPositive)

        // Switching to a slide film scans it.
        var q = session.params; q.filmStock = "fujifilm_velvia_100"; session.params = q
        XCTAssertTrue(session.filmIsPositive)
        session.applyFilmStageRule()
        XCTAssertTrue(session.params.scanFilm, "a positive is scanned, not printed")

        // And the paper list is now inert.
        session.selectPrintStock("kodak_portra_endura")
        XCTAssertEqual(session.params.printStock, "kodak_super_endura",
                       "a paper chosen while a slide film is loaded must not take")
        XCTAssertTrue(session.params.scanFilm)

        // The paper it had is *kept*, not cleared, so going back restores it.
        var r = session.params; r.filmStock = "kodak_portra_400"; session.params = r
        XCTAssertFalse(session.filmIsPositive)
        session.selectPrintStock("kodak_portra_endura")
        XCTAssertEqual(session.params.printStock, "kodak_portra_endura")
        XCTAssertFalse(session.params.scanFilm)
    }

    /// Both rails start folded, every time, so the photograph has the window.
    ///
    /// The old persisted flags must not override the photograph-first default.
    func testRailsStartFoldedAndStageSelectionTogglesInspector() {
        UserDefaults.standard.set(true, forKey: Session.uiKey + "leftCollapsed")
        UserDefaults.standard.set(true, forKey: Session.uiKey + "rightCollapsed")
        let savedFilmSection = UserDefaults.standard.object(forKey: Session.uiKey + "section.film")
        let savedOutputSection = UserDefaults.standard.object(forKey: Session.uiKey + "section.print")
        defer {
            UserDefaults.standard.removeObject(forKey: Session.uiKey + "leftCollapsed")
            UserDefaults.standard.removeObject(forKey: Session.uiKey + "rightCollapsed")
            for (key, value) in [("section.film", savedFilmSection),
                                 ("section.print", savedOutputSection)] {
                let fullKey = Session.uiKey + key
                if let value { UserDefaults.standard.set(value, forKey: fullKey) }
                else { UserDefaults.standard.removeObject(forKey: fullKey) }
            }
        }
        let session = Session()
        XCTAssertTrue(session.leftCollapsed)
        XCTAssertTrue(session.rightCollapsed)

        // They still open for as long as the window lives.
        session.leftCollapsed = false
        XCTAssertFalse(session.leftCollapsed)
        session.selectInspectorStage(.film)
        XCTAssertFalse(session.rightCollapsed)
        XCTAssertEqual(session.inspectorStage, .film)
        session.selectInspectorStage(.film)
        XCTAssertTrue(session.rightCollapsed)
        UserDefaults.standard.set(false, forKey: Session.uiKey + "section.print")
        session.selectInspectorStage(.print)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: Session.uiKey + "section.print"))
    }

    /// **There is one layout, and the fold does not outlive the window.**
    ///
    /// The three-region layout and the menu that chose between it and the
    /// floating one are gone (2026-09-26). What has to survive is the rule the
    /// chooser was also enforcing: a rail folded is a momentary state, so a
    /// new session always opens on the photograph with both rails away, and a
    /// stale `leftCollapsed` key in the store changes nothing.
    func testThereIsOneLayoutAndTheFoldDoesNotPersist() {
        let key = Session.uiKey + "leftCollapsed"
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.set(false, forKey: key)
        let session = Session()
        XCTAssertTrue(session.leftCollapsed,
                      "a stale key must not open the window with a rail out")
        XCTAssertTrue(session.rightCollapsed)
        // It still folds for as long as the window lives.
        session.leftCollapsed = false
        XCTAssertFalse(session.leftCollapsed)
    }

    func testBlackWhiteSelectionPairsNeutralPaperWithoutLosingColorSettings() {
        let session = Session()
        let previousCouplers = session.params.effects.couplersActive
        let previousEDR = session.params.extendedDynamicRange
        session.selectFilmStock("ilford_hp5_plus_400_experimental")
        XCTAssertTrue(session.filmIsMonochrome && session.paperIsMonochrome)
        XCTAssertFalse(session.filmIsPositive)
        XCTAssertEqual(session.params.printStock, "ilford_multigrade_iv_rc")
        XCTAssertEqual(session.params.filmStock, "ilford_hp5_plus_400")
        XCTAssertEqual(session.params.effects.couplersActive, previousCouplers)
        XCTAssertEqual(session.params.extendedDynamicRange, previousEDR)
        XCTAssertFalse(session.params.effectiveExtendedDynamicRange)
        XCTAssertEqual(session.params.wire.first { $0.name == "extended_dynamic_range" }?.value, .bool(false))
        session.selectFilmStock("kodak_portra_400")
        XCTAssertFalse(session.filmIsMonochrome || session.paperIsMonochrome)
        XCTAssertEqual(session.params.effects.couplersActive, previousCouplers)
        XCTAssertEqual(session.params.extendedDynamicRange, previousEDR)
    }

    func testExplicitFilmChoicePicksDefaultPaperWithoutChangingDarkroomMethod() {
        let key = Session.uiKey + "materialBrowser.recent"
        let previous = UserDefaults.standard.object(forKey: key)
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let session = Session()
        for method in [DarkroomRoute.paper, .digital, .direct, .cineon] {
            var saved = session.params
            saved.filmStock = "kodak_portra_400"
            saved.printStock = "kodak_supra_endura"
            saved.darkroomRoute = method
            session.params = saved
            XCTAssertEqual(session.params.printStock, saved.printStock, "Reading a saved pairing never normalizes it")
            session.selectFilmStock(saved.filmStock)
            XCTAssertEqual(session.params.printStock, saved.printStock, "Reselecting the same film isn't a new pairing")

            session.selectFilmStock("fujifilm_pro_400h")
            XCTAssertEqual(session.params.printStock, "fujifilm_crystal_archive_typeii")
            XCTAssertEqual(session.effectiveDarkroomRoute, method, "Choosing film never chooses a process")

            session.selectFilmStock("fujifilm_velvia_100")
            XCTAssertEqual(session.effectiveDarkroomRoute, .direct)
            XCTAssertEqual(session.params.printStock, "fujifilm_crystal_archive_typeii", "Reversal never takes a paper")

            session.selectFilmStock("ilford_hp5_plus_400")
            XCTAssertEqual(session.params.printStock, "ilford_multigrade_iv_rc")
            XCTAssertEqual(session.effectiveDarkroomRoute, method, "Leaving reversal restores the negative's process")
        }
    }

    func testModernFilmChooserAndStockSelectionShareTheRailRules() {
        let session = Session()
        XCTAssertFalse(session.modernFilmChooserActive)
        session.selectInspectorStage(.film)
        XCTAssertTrue(session.modernFilmChooserActive)
        session.leftCollapsed = false
        XCTAssertTrue(session.modernFilmChooserActive,
                      "The old left rail must not control film mode")

        session.selectFilmStock("fujifilm_velvia_100")
        XCTAssertEqual(session.params.filmStock, "fujifilm_velvia_100")
        XCTAssertTrue(session.params.scanFilm)

        session.selectFilmStock("kodak_portra_400")
        XCTAssertEqual(session.params.filmStock, "kodak_portra_400")
        XCTAssertFalse(session.params.scanFilm,
                       "Returning from a slide film should restore the paper stage")
        XCTAssertEqual(session.params.printStock,
                       session.catalog.stock("kodak_portra_400")?.targetPrint)

        session.selectInspectorStage(.film)
        XCTAssertFalse(session.modernFilmChooserActive)
        session.selectInspectorStage(.film)
        XCTAssertTrue(session.modernFilmChooserActive)
    }

    /// When a frame gets a native render: whenever it is bigger than the
    /// preview resolution, and not otherwise. A 1600 px frame has nothing to
    /// gain from a 2560 px render of itself, and the engine never upscales.
    ///
    /// This is all that is left of the zoom ladder (2026-09-12). Zoom used to
    /// pick the resolution; now the *frame* does, the edit settling is what
    /// starts the render, and the zoom readout means native pixels either way.
    func testTheNativeRenderPolicy() {
        XCTAssertTrue(Session.wantsFullRender(frameLongEdge: 8256, previewEdge: 2560))
        XCTAssertFalse(Session.wantsFullRender(frameLongEdge: 1600, previewEdge: 2560))
        XCTAssertFalse(Session.wantsFullRender(frameLongEdge: 2560, previewEdge: 2560),
                       "a frame exactly at the preview resolution is already its own pixels")
        XCTAssertTrue(Session.wantsFullRender(frameLongEdge: 2561, previewEdge: 2560))
        // The setting *is* the threshold, which is what makes it worth having:
        // raising it past the frame turns the native render off.
        XCTAssertFalse(Session.wantsFullRender(frameLongEdge: 3000, previewEdge: 3400))
        XCTAssertTrue(Session.wantsFullRender(frameLongEdge: 3000, previewEdge: 2560))
    }

    /// The setting: what a fresh install gets, the discrete choices it accepts,
    /// and that setting it sticks.
    ///
    /// The clamp matters because the value crosses the wire, where the
    /// engine's own range check would reject it as a user error.
    ///
    /// **"A fresh install" is asserted on a throwaway suite, not on
    /// `Session().previewLongEdge`.** That reads the process-wide store, so it
    /// asserts about *this machine* rather than about the code — and it did
    /// fail for exactly that reason, on a value (1200) left behind by a test
    /// whose `UserDefaults` write outlived a killed run. `PanelWidthStore` is
    /// read the same way for the same reason. What survives from that version
    /// is the setter half, which is the app's own path.
    /// The open contract, pinned because the panels that feed it are being
    /// rebuilt.
    ///
    /// Both keys below are load-bearing in a way that fails *silently* if a
    /// rework drops them, which is why they are asserted rather than left to
    /// the open path to get right:
    ///
    ///  - Without `preview_long_edge` the engine renders the live tier at its
    ///    own default rather than the user's chosen resolution.
    ///  - Without `product_defaults` the engine keeps the reference's
    ///    `print_exposure_compensation`, and Camera Exp. Comp. stops moving
    ///    the finished print's brightness. Nothing throws; every print just
    ///    comes out at a different brightness than the build before it.
    ///
    /// The engine used to infer the second from the presence of the first, so
    /// moving the preview resolution into a `set_params` after open was enough
    /// to change every rendered print with no test failing. It is an explicit
    /// key now, and this is the test that keeps it sent.
    func testTheOpenDeltaCarriesTheSessionSettingsAndTheProductDefaults() throws {
        let delta = Session.openDelta(sidecar: Sidecar(), previewLongEdge: 1920)

        XCTAssertEqual(delta["preview_long_edge"], .double(1920),
                       "the open delta stopped carrying the preview resolution")
        XCTAssertEqual(delta["product_defaults"], .bool(true),
                       "the open delta stopped asking for the product's defaults")

        // And the frame's own settings still ride with it: the delta is the
        // sidecar's, extended, not a replacement for it.
        for (key, value) in Sidecar().params.fullDelta {
            XCTAssertEqual(delta[key], value, "the open delta dropped \(key) from the sidecar")
        }
    }

    func testThePreviewResolutionDefaultsAndClamps() throws {
        XCTAssertEqual(Session.defaultPreviewEdge, 2560)
        XCTAssertEqual(Session.previewEdgeChoices, [3840, 2560, 1920, 1080])

        let suite = "preview-edge-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(Session.previewEdge(in: defaults), Session.defaultPreviewEdge,
                       "a fresh install does not start at the default")
        // Read back through the throwaway suite, so nothing here can be
        // poisoned by the machine — including the argument domain, which is
        // how `-ui2.previewLongEdge 6000` reaches the app and which
        // `removeVolatileDomain(forName:)` cannot unset.
        defaults.set(6000, forKey: Session.previewEdgeKey)
        XCTAssertEqual(Session.previewEdge(in: defaults), 3840,
                       "a stored resolution was not mapped to the nearest choice")
        defaults.set(99_999, forKey: Session.previewEdgeKey)
        XCTAssertEqual(Session.previewEdge(in: defaults), 3840, "the upper choice was not enforced")
        defaults.set(100, forKey: Session.previewEdgeKey)
        XCTAssertEqual(Session.previewEdge(in: defaults), 1080, "the lower choice was not enforced")

        // And the setter, on a live session: it clamps *and* writes, which is
        // what a stored value has to survive.
        let session = Session()
        let original = session.previewLongEdge
        addTeardownBlock { UserDefaults.standard.set(original, forKey: Session.previewEdgeKey) }
        session.setPreviewLongEdge(100)
        XCTAssertEqual(session.previewLongEdge, 1080, "the lower choice was not enforced")
        session.setPreviewLongEdge(99_999)
        XCTAssertEqual(session.previewLongEdge, 3840, "the upper choice was not enforced")
        XCTAssertEqual(Session.previewEdge(in: .standard), 3840,
                       "the setter did not write through to the store")
    }

    /// The label, and everything that reads it, is measured against the
    /// **native** frame however small the texture on screen is.
    ///
    /// DSC03710 decodes to 6000 × 4000 and the canvas holds a 2560 px preview
    /// of it. Measuring the zoom against that texture made Fit read 109 % on a
    /// large window, where the honest answer is ~29 %, and made "100 %" mean a
    /// third of the frame's pixels per device pixel.
    func testTheZoomLabelIsMeasuredAgainstTheNativeFrame() async throws {
        let url = try rawFrame("A7m3/DSC03710.ARW")
        let session = Session()
        session.open(urls: [url])
        // The decode is all this needs: the native size comes from it, and no
        // develop is required to know how big the frame is.
        try await waitUntil("the frame to decode", timeout: 120) { session.decoded != nil }
        let native = try XCTUnwrap(session.decoded?.pixelSize)
        XCTAssertEqual(native.width, 6000, accuracy: 1, "not the frame this test is about")
        XCTAssertEqual(native.height, 4000, accuracy: 1)
        // The texture on the canvas is a tier; the size the viewport is
        // expressed against is the frame — which is the whole of D4.
        let texture = try XCTUnwrap(session.renderer.live)
        XCTAssertLessThan(CGFloat(texture.width), native.width, "the canvas is holding the frame itself")
        XCTAssertEqual(session.renderer.sourceSize?.width ?? 0, native.width,
                       "the viewport is expressed against the texture, not the frame")

        // A canvas of 1200 × 800 points at 2 device pixels per point.
        var vp = session.renderer.viewport
        vp.viewport = CGSize(width: 1200, height: 800)
        vp.backingScale = 2
        session.renderer.viewport = vp

        session.zoomToFit()
        // Fitted: 1200 points of 6000 native px, at 2 device px per point, is
        // 0.4 — device px over native px, which is what the label means.
        let fitted = 1200 * 2 / native.width
        XCTAssertEqual(Double(session.zoomPercent), Double(fitted * 100), accuracy: 1,
                       "Fit is measured against the texture, not the frame")

        session.zoomTo(fraction: 1.0)
        XCTAssertEqual(session.zoomPercent, 100)
        let onScreen = session.renderer.viewport.image.width * session.renderer.viewport.scale * 2
        XCTAssertEqual(Double(onScreen), Double(native.width), accuracy: 1,
                       "100 % is not one native pixel per device pixel")
    }

    /// The native-render slot is a cache keyed on **data**: the frame it
    /// belongs to and the parameters it was made from. Nothing else may be
    /// served — another frame's render, or one made from a grade the user has
    /// since changed, is a different picture. The undo case is the reason the
    /// key is the parameters rather than "whatever arrived last": a slider
    /// dragged back to where it started makes the resident render correct
    /// again, and `applyRender` shows it rather than re-rendering.
    func testTheNativeRenderSlotAnswersOnlyMatchingParameters() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let store = TextureStore(device: device)
        let a = URL(fileURLWithPath: "/tmp/a.NEF"), b = URL(fileURLWithPath: "/tmp/b.NEF")
        let tex = try XCTUnwrap(store.makeWritable(width: 8, height: 8))
        store.setFullRender(tex, stamp: "s1", for: a)

        XCTAssertTrue(store.fullRender(for: a, stamp: "s1") === tex)
        XCTAssertNil(store.fullRender(for: b, stamp: "s1"), "another frame's render was served")
        XCTAssertNil(store.fullRender(for: a, stamp: "s2"),
                     "a render the grade moved on from was served")

        store.dropFullRender()
        XCTAssertNil(store.fullRender(for: a, stamp: "s1"), "the dropped render came back")
    }

    /// The stamp is what makes validity a question about data. Two different
    /// parameter sets must not collide, and one set must be stable.
    func testPrintStampDistinguishesParameters() {
        var p = FilmParams.default
        let base = Session.printStamp(p)
        XCTAssertEqual(base, Session.printStamp(FilmParams.default))
        p.printBrightnessStops += 0.5
        XCTAssertNotEqual(base, Session.printStamp(p))
    }

    /// HANDOFF §3.2: `a.NEF` and `a.tif` in one folder must not share one
    /// sidecar. The store is flat, so the rule has to hold on the *key* now
    /// rather than on a path — and it has one more case to answer than it
    /// used to, because two shoots can each contain a `_DSC2949.NEF`.
    func testSidecarKeysDistinguishFramesThatWouldOtherwiseCollide() {
        let dir = URL(fileURLWithPath: "/tmp/photos")
        let nef = Sidecar.url(for: dir.appending(path: "a.NEF"))
        let tif = Sidecar.url(for: dir.appending(path: "a.tif"))
        XCTAssertNotEqual(nef, tif, "one stem, two extensions, two frames")
        XCTAssertTrue(nef.lastPathComponent.hasPrefix("a.NEF-"),
                      "the file name is still readable: \(nef.lastPathComponent)")
        XCTAssertTrue(nef.lastPathComponent.hasSuffix(".spektra.json"))

        // The case a flat store adds: the same file name in two folders.
        let other = Sidecar.url(for: URL(fileURLWithPath: "/tmp/other").appending(path: "a.NEF"))
        XCTAssertNotEqual(nef, other, "same name, different shoot, different settings")

        // And the same frame reached by two spellings of one path is one frame.
        let round = Sidecar.url(for: URL(fileURLWithPath: "/tmp/photos/../photos/a.NEF"))
        XCTAssertEqual(nef, round)
    }

    /// The settings do not live in the user's photo folders any more, and
    /// they emphatically do not live in the app bundle — which is signed,
    /// replaced on update, and often not writable. Application Support is
    /// the only correct answer, and this is what says so.
    func testSidecarsLiveInApplicationSupportAndNotBesideTheImageOrInTheBundle() {
        // The *default* store, not the one this test process is redirected
        // to: under XCTest the store is a temp directory on purpose, so
        // asserting on `storeDirectory` here would only be asserting that the
        // redirect works.
        let real = Sidecar.defaultStoreDirectory.path
        XCTAssertTrue(real.hasSuffix("/Library/Application Support/Silverphase/Sidecars"), real)
        XCTAssertFalse(real.contains(".app/"), "a sidecar must never be written into the bundle")
        let url = Sidecar.url(for: URL(fileURLWithPath: "/tmp/photos/a.NEF"))
        XCTAssertFalse(url.path.hasPrefix("/tmp/photos"), "a sidecar must not be written beside the image")
        // The old neighbour name still resolves, because migration reads it.
        XCTAssertEqual(Sidecar.neighbourURL(for: URL(fileURLWithPath: "/tmp/photos/a.NEF")).lastPathComponent,
                       "a.NEF.spektra.json")
        XCTAssertEqual(Sidecar.legacyURL(for: URL(fileURLWithPath: "/tmp/photos/a.NEF")).lastPathComponent,
                       "a.spektra.json")
    }

    @MainActor
    func testDesktopRuntimeUsesSilverphaseNamespaces() {
        XCTAssertEqual(DesktopIdentity.bundleIdentifier, "com.silverphase.editor")
        XCTAssertEqual(Sidecar.defaultStoreDirectory.deletingLastPathComponent(), DesktopIdentity.supportDirectory)
        XCTAssertEqual(ExportRecipeStore.url.deletingLastPathComponent(), DesktopIdentity.supportDirectory)
        XCTAssertEqual(Session.cacheRoot.lastPathComponent, DesktopIdentity.bundleIdentifier)
        XCTAssertTrue(Diagnostics.defaultLogDirectory.path.hasSuffix("/Library/Logs/Silverphase"))
        XCTAssertEqual(DesktopGitHubRelease.releasesURL.path, "/akinal5765-byte/Silverphase/releases")
    }

    /// The edge case a path-keyed store creates, and the one the old
    /// beside-the-image scheme never had: **move or rename the photograph and
    /// its edits must follow it.** The key is the path, so a moved frame
    /// looks like a new one; the sidecar records the file's own identity so
    /// it can be recognised again and re-keyed.
    func testEditsSurviveMovingAndRenamingTheImage() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-move-\(UUID().uuidString)")
        let shoot = dir.appending(path: "Tokyo"), archive = dir.appending(path: "Archive")
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A file with enough bytes to have a head digest worth taking.
        let original = shoot.appending(path: "_DSC2949.NEF")
        try Data((0..<70_000).map { UInt8($0 % 251) }).write(to: original)

        var edited = Sidecar()
        edited.geometry.angle = 3.25
        try edited.save(for: original)
        defer { Sidecar.remove(for: original) }
        XCTAssertEqual(Sidecar.load(for: original)?.geometry.angle, 3.25)

        // Renamed *and* moved to another folder — both parts of the key change.
        let moved = archive.appending(path: "tokyo-rooftop.NEF")
        try FileManager.default.moveItem(at: original, to: moved)
        defer { Sidecar.remove(for: moved) }

        XCTAssertNotEqual(Sidecar.url(for: moved), Sidecar.url(for: original),
                          "the premise: a moved frame has a different key")
        XCTAssertEqual(Sidecar.load(for: moved)?.geometry.angle, 3.25,
                       "the edits must follow the photograph")
        // And it is re-keyed, so the next open is a direct hit and the old
        // entry is not left behind as an orphan.
        XCTAssertTrue(FileManager.default.fileExists(atPath: Sidecar.url(for: moved).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: Sidecar.url(for: original).path),
                       "the stale key must not linger once the frame is found again")
    }

    /// A **copy** is not a move. Two byte-identical files are two frames, and
    /// the one that already has settings must keep them to itself — otherwise
    /// duplicating a folder would silently make both copies share one grade.
    /// The rule that separates them: a sidecar is only adopted by a different
    /// path when the file it was written for has *gone*.
    func testACopyDoesNotInheritTheOriginalsEdits() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let original = dir.appending(path: "a.NEF")
        try Data((0..<70_000).map { UInt8($0 % 251) }).write(to: original)
        var edited = Sidecar()
        edited.geometry.angle = 9.5
        try edited.save(for: original)
        defer { Sidecar.remove(for: original) }

        // Same bytes, same size, same head digest — and the original is still
        // there, which is the whole difference.
        let duplicate = dir.appending(path: "a-copy.NEF")
        try FileManager.default.copyItem(at: original, to: duplicate)
        defer { Sidecar.remove(for: duplicate) }

        XCTAssertNil(Sidecar.load(for: duplicate),
                     "a copy must start clean, not inherit the original's grade")
        XCTAssertEqual(Sidecar.load(for: original)?.geometry.angle, 9.5,
                       "and the original must be untouched by having been copied")
    }

    /// Two different photographs that happen to share a file name stay
    /// separate — the case that worried the user. The key carries the whole
    /// path, and the identity fallback must not merge them either: different
    /// bytes, different digests, no match.
    func testTwoFramesWithTheSameNameKeepSeparateSettings() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-same-\(UUID().uuidString)")
        let a = dir.appending(path: "Tokyo"), b = dir.appending(path: "Paris")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tokyo = a.appending(path: "_DSC2949.NEF"), paris = b.appending(path: "_DSC2949.NEF")
        try Data((0..<70_000).map { UInt8($0 % 251) }).write(to: tokyo)
        try Data((0..<70_000).map { UInt8(($0 &+ 7) % 251) }).write(to: paris)
        defer { Sidecar.remove(for: tokyo); Sidecar.remove(for: paris) }

        var one = Sidecar(); one.geometry.angle = 1
        var two = Sidecar(); two.geometry.angle = 2
        try one.save(for: tokyo)
        try two.save(for: paris)

        XCTAssertEqual(Sidecar.load(for: tokyo)?.geometry.angle, 1)
        XCTAssertEqual(Sidecar.load(for: paris)?.geometry.angle, 2,
                       "one name, two photographs, two sets of settings")
    }

    func testPortableSidecarsAreNotDeletedAndResetCannotReimportThem() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-sidecar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appending(path: "a.NEF")

        var written = Sidecar()
        written.geometry.angle = 7.5
        let neighbour = Sidecar.neighbourURL(for: image)
        let enc = JSONEncoder()
        try enc.encode(written).write(to: neighbour)
        let original = try Data(contentsOf: neighbour)
        var stemSidecar = Sidecar()
        stemSidecar.geometry.angle = 9.5
        let legacy = Sidecar.legacyURL(for: image)
        let stemOriginal = try enc.encode(stemSidecar)
        try stemOriginal.write(to: legacy)
        defer { try? FileManager.default.removeItem(at: Sidecar.url(for: image)) }

        let loaded = try XCTUnwrap(Sidecar.load(for: image))
        XCTAssertEqual(loaded.geometry.angle, 7.5, "the full-name fallback comes first")
        XCTAssertTrue(FileManager.default.fileExists(atPath: Sidecar.url(for: image).path))
        Sidecar.remove(for: image)
        XCTAssertEqual(Sidecar.load(for: image)?.geometry, Geometry.default)
        XCTAssertEqual(try Data(contentsOf: neighbour), original)
        XCTAssertEqual(try Data(contentsOf: legacy), stemOriginal)
    }

    // MARK: - helpers

    /// A camera frame, copied out of the checkout: opening one writes a
    /// sidecar beside it, and the checkout's copy is shared with every other
    /// suite (see `develop-writes-a-sidecar-copy-the-fixture`).
    private func rawFrame(_ relativePath: String) throws -> URL {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "tests/Test_image/\(relativePath)")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path),
                          "\(relativePath) is not in this checkout")
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-zoom-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return url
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
