import XCTest

final class PhotoImportTests: XCTestCase {
    private typealias LocalizedCase = (String, String, String, String, String, String)

    @MainActor func testCameraApertureControlScreenshots() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-toolbar-shutter-check", "--camera-aperture-layout-check",
                               "-mobile.language", "simplifiedChinese"]
        app.launch()
        defer { app.terminate() }
        func capture(_ name: String) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20)); camera.tap()
        let options = app.buttons["camera.options"]
        let status = app.buttons["camera.status.aperture"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        XCTAssertTrue(status.waitForExistence(timeout: 4) && status.isHittable)
        XCTAssertTrue((status.value as? String)?.contains("1.8") == true)
        capture("01-Capture")
        options.tap()
        let tile = app.buttons["camera.aperture"]
        XCTAssertTrue(tile.waitForExistence(timeout: 4) && tile.isHittable)
        capture("02-Capture-Controls")
        tile.tap()
        let ruler = app.descendants(matching: .any)["camera.aperture.ruler"]
        XCTAssertTrue(ruler.waitForExistence(timeout: 4))
        capture("03-Aperture-Panel")
        app.buttons["camera.quick.close"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 4) && status.isHittable)
        status.tap()
        XCTAssertTrue(ruler.waitForExistence(timeout: 4), "Status and tile open the same aperture detail")
#else
        throw XCTSkip("Uses a simulated lens configuration, not real hardware.")
#endif
    }

    @MainActor func testCameraOutputAspectHasOneSheetEntry() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-toolbar-shutter-check", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        let shutter = app.buttons["camera.shutter"], options = app.buttons["camera.options"]
        let aspect = app.buttons["camera.outputAspect"], close = app.buttons["camera.quick.close"]
        let status = app.buttons["camera.status.aspect"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        let format = app.buttons["camera.status.format"]
        XCTAssertTrue(shutter.isHittable && options.isHittable && format.exists)
        XCTAssertTrue(status.exists && status.isHittable, "Actual original ratio is a core shooting status")
        XCTAssertEqual(status.value as? String, "Original ratio · 4:3")
        XCTAssertEqual(shutter.frame.midY, options.frame.midY, accuracy: 3)
        XCTAssertGreaterThan(options.frame.midX, shutter.frame.midX)
        let gallery = app.buttons["camera.latest"], film = app.buttons["camera.film"]
        for control in [gallery, film, options] {
            XCTAssertEqual(control.frame.width, 44, accuracy: 2)
            XCTAssertEqual(control.frame.height, 44, accuracy: 2)
            XCTAssertEqual(control.frame.midY, shutter.frame.midY, accuracy: 3)
        }
        XCTAssertGreaterThanOrEqual(options.frame.minX - film.frame.maxX, 10)
        XCTAssertEqual(shutter.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(format.frame.midY, shutter.frame.midY)
        XCTAssertFalse(aspect.exists)
        XCTAssertTrue(format.isHittable)
        XCTAssertFalse(app.buttons["camera.status.flash"].exists, "Disabled flash need not occupy a status slot")
        XCTAssertFalse(app.buttons["camera.flash"].exists)
        XCTAssertFalse(app.buttons["camera.diffusion"].exists)
        let closedImage = XCTAttachment(screenshot: app.screenshot())
        closedImage.name = "Camera reference layout - closed"
        closedImage.lifetime = .keepAlways; add(closedImage)

        format.tap()
        XCTAssertTrue(app.buttons["Prefer RAW capture"].waitForExistence(timeout: 6))
        XCTAssertFalse(options.isHittable || shutter.isHittable)
        app.buttons["camera.quick.back"].tap()
        XCTAssertTrue(aspect.waitForExistence(timeout: 6) && close.exists)
        XCTAssertFalse(options.isHittable || shutter.isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "camera.outputAspect").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "camera.flash").count, 1)
        XCTAssertFalse(app.buttons["camera.quick.diffusion"].exists)
        XCTAssertEqual(aspect.value as? String, "Original ratio")
        let openedImage = XCTAttachment(screenshot: app.screenshot())
        openedImage.name = "Camera reference layout - open"
        openedImage.lifetime = .keepAlways; add(openedImage)

        for (label, value, badge) in [("2.35:1", "2.35:1", "2.35:1"), ("XPan · 65:24", "XPan", "XPan"), ("Original ratio", "Original ratio", "4:3")] {
            aspect.tap()
            let choice = app.buttons[label].firstMatch
            let rail = app.descendants(matching: .any)["camera.aspect.rail"]
            XCTAssertTrue(rail.waitForExistence(timeout: 3))
            for _ in 0..<3 where !choice.isHittable {
                if label == "Original ratio" { rail.swipeDown() } else { rail.swipeUp() }
            }
            XCTAssertTrue(choice.isHittable)
            choice.tap()
            app.buttons["camera.quick.back"].tap()
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: aspect)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 3), .completed)
            XCTAssertGreaterThanOrEqual(aspect.frame.width, 62)
            close.tap()
            XCTAssertTrue(shutter.waitForExistence(timeout: 4) && shutter.isHittable)
            XCTAssertFalse(aspect.exists)
            shutter.tap()
            XCTAssertFalse(options.isEnabled)
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: options)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 6), .completed)
            XCTAssertTrue(status.waitForExistence(timeout: 4) && status.isHittable)
            XCTAssertEqual(status.value as? String, value == "Original ratio" ? "Original ratio · " + badge : badge)
            status.tap()
            XCTAssertTrue(rail.waitForExistence(timeout: 4))
            app.buttons["camera.quick.back"].tap()
            XCTAssertTrue(aspect.waitForExistence(timeout: 4))
            XCTAssertEqual(aspect.value as? String, value)
        }
        close.tap()
        app.buttons["camera.back"].tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 5)); camera.tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        XCTAssertTrue(options.isHittable && !aspect.exists)
#else
        throw XCTSkip("This test uses simulator-only camera preference isolation.")
#endif
    }

    @MainActor func testDuoFoldedPortraitControlModalReclaimsSidebarAndScrolls() throws {
#if targetEnvironment(simulator)
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Phone simulator only") }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-toolbar-shutter-check", "--camera-folded-modal-layout-check",
                               "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        let options = app.buttons["camera.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8)); options.tap()
        let sheet = app.descendants(matching: .any)["camera.quick.sheet"]
        let close = app.buttons["camera.quick.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 6)); XCTAssertTrue(close.isHittable)
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            close.frame.maxX > app.frame.maxX - 40 && close.frame.minY > app.frame.minY + app.frame.height * 0.32
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed,
                       "folded controls reclaim the side rail below the status area: \(close.frame), \(app.frame)")
        XCTAssertFalse(app.buttons["camera.shutter"].isHittable)
        XCTAssertTrue(sheet.exists)
        let initialClose = close.frame
        let gridShot = XCTAttachment(screenshot: app.screenshot())
        gridShot.name = "Folded portrait camera controls, simulated right status rail"
        gridShot.lifetime = .keepAlways; add(gridShot)
        let scroll = app.scrollViews["camera.quick.scroll"]
        XCTAssertTrue(scroll.exists)
        let initialGridBottom = scroll.frame.maxY
        let flash = app.buttons["camera.flash"]
        let metering = app.buttons["camera.metering"]
        XCTAssertTrue(flash.exists && metering.exists)
        // 4 × 98pt tiles + 3 × 8pt gaps + 48pt outer/content insets.
        if app.frame.width >= 464 {
            XCTAssertEqual(flash.frame.minY, metering.frame.minY, accuracy: 4)
            XCTAssertGreaterThan(metering.frame.midX, app.frame.midX)
        } else {
            XCTAssertGreaterThan(metering.frame.minY, flash.frame.minY + 40,
                                 "Narrow folded hosts keep three columns")
        }
        let preview = app.buttons["camera.preview"]
        // The bottom icon may already be partly hittable while its caption
        // is clipped. Exercise a real scroll and require the full row inside.
        scroll.swipeUp()
        for _ in 0..<3 {
            if preview.exists && preview.isHittable &&
                preview.frame.height >= 96 && preview.frame.maxY <= scroll.frame.maxY + 1 { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(preview.isHittable, "last row must be reachable")
        XCTAssertGreaterThanOrEqual(preview.frame.height, 96, "entire tile and caption are visible")
        XCTAssertLessThanOrEqual(preview.frame.maxY, scroll.frame.maxY + 1, "last row fits inside scroll viewport")
        let scrolledShot = XCTAttachment(screenshot: app.screenshot())
        scrolledShot.name = "Folded portrait controls, scrolled last row"
        scrolledShot.lifetime = .keepAlways; add(scrolledShot)
        preview.tap()
        let back = app.buttons["camera.quick.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        XCTAssertTrue(back.isHittable)
        XCTAssertGreaterThan(close.frame.maxX, app.frame.maxX - 40)
        XCTAssertGreaterThan(close.frame.minY, app.frame.height * 0.32)
        back.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        close.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        let film = app.buttons["camera.film"]
        XCTAssertTrue(film.isHittable); film.tap()
        let filmClose = app.buttons["camera.film-picker-close"]
        XCTAssertTrue(filmClose.waitForExistence(timeout: 4))
        XCTAssertTrue(filmClose.isHittable)
        let filmGrid = app.scrollViews["camera.film-picker-grid"]
        XCTAssertTrue(filmGrid.waitForExistence(timeout: 4))
        XCTAssertEqual(filmClose.frame.maxX, initialClose.maxX, accuracy: 6,
                       "Both camera panels reclaim the same modal width")
        XCTAssertEqual(filmClose.frame.minY, initialClose.minY, accuracy: 12,
                       "Both primary camera panels use the same height cap")
        XCTAssertEqual(filmGrid.frame.maxY, initialGridBottom, accuracy: 6,
                       "Both scroll regions respect the same bottom boundary")
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "camera.film-picker-stock."))
        let visibleBefore = choices.allElementsBoundByIndex.filter(\.isHittable).map(\.identifier)
        filmGrid.swipeUp()
        XCTAssertTrue(filmClose.isHittable)
        XCTAssertNotEqual(choices.allElementsBoundByIndex.filter(\.isHittable).map(\.identifier), visibleBefore)
        guard let stock = choices.allElementsBoundByIndex.first(where: \.isHittable) else {
            return XCTFail("No selectable film after scrolling")
        }
        stock.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5))
#else
        throw XCTSkip("Simulator-only folded safe-area fixture.")
#endif
    }

    @MainActor func testCameraQuickControlsPersistAndReleaseTheShutter() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-toolbar-shutter-check", "-mobile.language", "english"]
        defer { app.terminate() }
        let options = app.buttons["camera.options"], shutter = app.buttons["camera.shutter"]
        let back = app.buttons["camera.quick.back"]
        let grain = app.buttons["camera.grain"], halo = app.buttons["camera.halation"]
        let diffusion = app.buttons["camera.diffusion"]
        func openCamera() {
            app.launch()
            let camera = app.buttons["library.camera"]
            XCTAssertTrue(camera.waitForExistence(timeout: 15))
            camera.tap()
            XCTAssertTrue(options.waitForExistence(timeout: 10))
            XCTAssertFalse(grain.exists)
            options.tap()
            XCTAssertTrue(halo.waitForExistence(timeout: 4))
        }
        func changeAmount(_ id: String) -> String {
            let ruler = app.descendants(matching: .any)[id + ".ruler"]
            XCTAssertTrue(ruler.waitForExistence(timeout: 4))
            let before = ruler.value as? String
            let start = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
            let end = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.5))
            start.press(forDuration: 0.15, thenDragTo: end)
            let after = ruler.value as? String
            XCTAssertNotNil(after)
            XCTAssertNotEqual(before, after)
            return after ?? ""
        }
        openCamera()
        XCTAssertEqual(grain.value as? String, "Follow film")
        XCTAssertEqual(halo.value as? String, "Follow film")
        XCTAssertTrue(halo.frame.maxX <= grain.frame.minX && grain.frame.maxX <= diffusion.frame.minX)
        XCTAssertEqual(halo.frame.midY, grain.frame.midY, accuracy: 4)
        XCTAssertFalse(shutter.isHittable)
        XCTAssertTrue(app.buttons["camera.outputAspect"].isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "camera.diffusion").count, 1)
        let flash = app.buttons["camera.flash"]
        flash.tap()
        let autoFlash = app.buttons["Auto"].firstMatch
        XCTAssertTrue(autoFlash.waitForExistence(timeout: 4))
        autoFlash.tap()
        XCTAssertTrue(autoFlash.isSelected)
        back.tap()
        XCTAssertEqual(flash.value as? String, "Auto")
        let grid = XCTAttachment(screenshot: app.screenshot())
        grid.name = "Camera quick controls"; grid.lifetime = .keepAlways; add(grid)
        grain.tap()
        let amount = changeAmount("camera.grain")
        let grainMode = app.descendants(matching: .any)["camera.grain.mode"]
        XCTAssertTrue(grainMode.waitForExistence(timeout: 4))
        grainMode.buttons["Off"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["camera.grain.ruler"].exists)
        back.tap()
        XCTAssertEqual(grain.value as? String, "Off")
        halo.tap()
        XCTAssertTrue(app.buttons["High"].exists && app.buttons["Medium"].exists && app.buttons["Low"].exists)
        app.buttons["High"].tap()
        _ = changeAmount("camera.halation")
        app.descendants(matching: .any)["camera.halation.ruler"].doubleTap()
        app.buttons["Off"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["camera.halation.ruler"].exists)
        app.buttons["Follow film"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["camera.halation.ruler"].exists)
        back.tap()
        XCTAssertEqual(halo.value as? String, "Follow film")

        diffusion.tap()
        let family = app.descendants(matching: .any)["camera.diffusion.family"]
        let glimmer = app.buttons["Glimmerglass"].firstMatch
        XCTAssertTrue(glimmer.waitForExistence(timeout: 4))
        glimmer.tap()
        let strength = changeAmount("camera.diffusion")
        back.tap()
        app.buttons["camera.metering"].tap()
        let balanced = app.buttons["Balanced"].firstMatch
        XCTAssertTrue(balanced.waitForExistence(timeout: 4))
        balanced.tap()
        back.tap()
        app.buttons["camera.outputAspect"].tap()
        let ratio = app.buttons["XPan · 65:24"].firstMatch
        let aspectRail = app.descendants(matching: .any)["camera.aspect.rail"]
        XCTAssertTrue(aspectRail.waitForExistence(timeout: 4))
        for _ in 0..<3 where !ratio.isHittable { aspectRail.swipeUp() }
        XCTAssertTrue(ratio.isHittable)
        ratio.tap()
        back.tap()
        app.buttons["camera.exposure"].tap()
        _ = changeAmount("camera.exposure")
        app.buttons["camera.quick.close"].tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 4) && shutter.isHittable)
        shutter.tap()
        XCTAssertFalse(back.exists)
        XCTAssertFalse(options.isEnabled)
        let idle = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: options)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 5), .completed)
        let json = try XCTUnwrap(shutter.value as? String)
        let shot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(shot["grainEnabled"] as? Bool, false)
        XCTAssertGreaterThan(try XCTUnwrap(shot["grainMultiplier"] as? Double), 1)
        XCTAssertEqual(shot["halationEnabled"] as? Bool, true)
        XCTAssertEqual(shot["halationAmount"] as? Double, 1)
        XCTAssertEqual(shot["diffusion"] as? String, "glimmerglass")
        XCTAssertGreaterThan(try XCTUnwrap(shot["diffusionStrength"] as? Double), 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(shot["exposureCompensationEV"] as? Double), 0)
        XCTAssertEqual(shot["metering"] as? String, "balanced")
        XCTAssertEqual(shot["outputAspect"] as? String, "XPan")

        app.terminate()
        openCamera()
        XCTAssertEqual(flash.value as? String, "Auto", "An explicit flash mode survives a full app relaunch")
        XCTAssertEqual(grain.value as? String, "Off")
        XCTAssertEqual(diffusion.value as? String, "Glimmerglass")
        XCTAssertEqual(app.buttons["camera.exposure"].value as? String, 0.0.formatted(.number.precision(.fractionLength(1))))
        grain.tap()
        XCTAssertFalse(app.descendants(matching: .any)["camera.grain.ruler"].exists)
        grainMode.buttons["On"].tap()
        let restored = app.descendants(matching: .any)["camera.grain.ruler"]
        XCTAssertEqual(restored.value as? String, amount)
        back.tap()
        diffusion.tap()
        XCTAssertTrue(family.waitForExistence(timeout: 4))
        XCTAssertEqual(app.descendants(matching: .any)["camera.diffusion.ruler"].value as? String, strength)
        app.buttons["camera.quick.close"].tap()
        app.buttons["camera.film"].tap()
        XCTAssertTrue(app.buttons["camera.film-picker-close"].waitForExistence(timeout: 4))
        XCTAssertFalse(family.exists)
        app.buttons["camera.film-picker-close"].tap()
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertFalse(grain.exists)
#else
        throw XCTSkip("Uses simulator-only isolated preferences and shutter state.")
#endif
    }

    @MainActor func testCameraLowMemorySaveTemporarilyBlocksOverlap() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-memory-pressure-check", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15))
        camera.tap()
        let shutter = app.buttons["camera.shutter"], back = app.buttons["camera.back"], latest = app.buttons["camera.latest"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        XCTAssertTrue(shutter.isEnabled && back.isEnabled && latest.isEnabled)
        shutter.tap()
        let blocked = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !shutter.isEnabled && !back.isEnabled && !latest.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [blocked], timeout: 2), .completed)
        let recovered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            shutter.isEnabled && back.isEnabled && latest.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [recovered], timeout: 8), .completed)
#else
        throw XCTSkip("This test uses simulator-only camera pressure injection.")
#endif
    }

    @MainActor func testCameraForegroundDuringRecoveryKeepsShutterAtHighHeadroom() throws {
        try checkCameraForegroundDuringRecovery(lowHeadroom: false)
    }

    @MainActor func testCameraForegroundDuringRecoveryBlocksShutterOnlyAtLowHeadroom() throws {
        try checkCameraForegroundDuringRecovery(lowHeadroom: true)
    }

    @MainActor private func checkCameraForegroundDuringRecovery(lowHeadroom: Bool) throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-resume-check", "-mobile.language", "english"] + (lowHeadroom ? ["--camera-resume-low"] : [])
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        let shutter = app.buttons["camera.shutter"], latest = app.buttons["camera.latest"]
        let format = app.buttons["camera.format"], aspect = app.buttons["camera.outputAspect"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10)); XCTAssertTrue(shutter.isEnabled)
        app.buttons["camera.options"].tap()
        XCTAssertTrue(format.waitForExistence(timeout: 4) && format.isEnabled)
        let initialFormat = format.value as? String
        XCTAssertNotNil(initialFormat)
        app.buttons["camera.quick.close"].tap()
        shutter.tap()
        let saving = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Saving to Photos…"), object: latest)
        XCTAssertEqual(XCTWaiter.wait(for: [saving], timeout: 3), .completed, "Recovery belongs on the thumbnail")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        XCTAssertEqual(latest.value as? String, "Saving to Photos…", "Save progress should survive the foreground transition")
        XCTAssertFalse(app.buttons["Retry"].exists, "Normal foreground recovery is not a camera failure")
        XCTAssertFalse(app.staticTexts["Saving to Photos…"].exists, "Do not duplicate thumbnail progress over the finder")
        XCTAssertEqual(shutter.isEnabled, !lowHeadroom, "Shutter availability follows real headroom, not the presence of a recovery job")
        app.buttons["camera.options"].tap()
        XCTAssertTrue(format.waitForExistence(timeout: 4))
        XCTAssertEqual(format.isEnabled, !lowHeadroom, "The RAW/12MP/highest-resolution menu must not prewarm a format during memory pressure")
        XCTAssertTrue(aspect.isEnabled, "Unrelated settings must remain available")
        XCTAssertFalse(latest.isHittable, "The sheet owns interaction while the save is in flight")
        if lowHeadroom {
            // The fixture also submits a stale preference binding after the
            // budget falls, exercising the guard inside the real action.
            XCTAssertEqual(format.value as? String, initialFormat, "A stale format setter must not mutate preferences while recovery lacks headroom")
        } else {
            format.tap()
            let desired = initialFormat == "ProRAW" ? "Standard capture" : "Prefer RAW capture"
            let raw = app.buttons[desired].firstMatch
            XCTAssertTrue(raw.waitForExistence(timeout: 3))
            raw.tap()
            app.buttons["camera.quick.back"].tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let value = format.value as? String
                return value == (initialFormat == "ProRAW" ? "JPEG" : "ProRAW")
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "High-headroom format preference must change")
        }
        app.buttons["camera.quick.close"].tap()
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            shutter.isEnabled && latest.isEnabled && (latest.value as? String) != "Saving to Photos…"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 20), .completed)
#else
        throw XCTSkip("This test uses a simulator-only recovery fixture instead of the camera sensor.")
#endif
    }

    @MainActor func testCameraForegroundWhileReviewingPhotoResumesOnDismissal() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "--camera-resume-check", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        let shutter = app.buttons["camera.shutter"], latest = app.buttons["camera.latest"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10)); XCTAssertTrue(shutter.isEnabled)
        XCTAssertEqual(latest.label, "Review Photo")
        latest.tap()
        let photo = app.images["photo-detail.image"], back = app.buttons["photo-detail.back"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8)); XCTAssertEqual(back.label, "Back to Camera")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(photo.waitForExistence(timeout: 8), "Returning to foreground must keep the photo review open")
        XCTAssertFalse(shutter.isHittable, "The sensor must stay paused while the review cover is visible")
        back.tap()
        XCTAssertTrue(shutter.waitForExistence(timeout: 8))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: shutter)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, "Closing the review after foreground activation must not retain the background pause")
        XCTAssertFalse(app.buttons["Retry"].exists)
#else
        throw XCTSkip("This test uses a simulator-only camera readiness fixture instead of the sensor.")
#endif
    }

    @MainActor func testCaptureExposureReferenceMenu() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["SILVERPHASE_TEST_CAMERA_PREFERENCES"] = UUID().uuidString
        let language = ProcessInfo.processInfo.environment["DARKROOM_LANGUAGE"] ?? "english"
        let labels = ["english": ["Use Original Brightness", "Center weighted"], "simplifiedChinese": ["以原片亮度为基准", "中央加权"],
                      "german": ["Originalhelligkeit als Referenz", "Mittenbetont"]]
        guard let options = labels[language] else { return XCTFail("Missing menu fixture for " + language) }
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check", "-mobile.language", language]
        app.launch(); defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 20)); camera.tap()
        let meter = app.buttons["camera.metering"]
        XCTAssertTrue(app.buttons["camera.options"].waitForExistence(timeout: 10))
        app.buttons["camera.options"].tap()
        XCTAssertTrue(meter.waitForExistence(timeout: 12))
        XCTAssertEqual(meter.value as? String, options[0], "An unset preference starts on original brightness")
        meter.tap()
        let other = app.buttons[options[1]].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(0.7)) // Wait for the native glass menu animation in the evidence.
        let evidence = XCTAttachment(screenshot: app.screenshot()); evidence.name = "Camera film exposure"; evidence.lifetime = .keepAlways; add(evidence)
        let help = app.buttons["camera.exposure-reference-help"].firstMatch
        XCTAssertTrue(help.exists)
        if !help.isHittable { app.scrollViews.firstMatch.swipeUp() }
        help.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        XCTAssertTrue(alert.staticTexts.allElementsBoundByIndex.contains { $0.label.contains("RAW") })
        alert.buttons.firstMatch.tap()
        if !other.isHittable {
            for scroll in app.scrollViews.allElementsBoundByIndex.reversed() where !other.isHittable {
                if scroll.frame.width > scroll.frame.height { scroll.swipeLeft() }
                else { scroll.swipeUp() }
            }
        }
        other.tap()
        app.buttons["camera.quick.back"].tap()
        XCTAssertEqual(meter.value as? String, options[1])
        // The second launch uses the same test-only suite and must honor the
        // manual choice, without setting or "resetting" any normal app preference.
        app.terminate(); app.launch()
        XCTAssertTrue(camera.waitForExistence(timeout: 20)); camera.tap()
        XCTAssertTrue(app.buttons["camera.options"].waitForExistence(timeout: 10))
        app.buttons["camera.options"].tap()
        XCTAssertTrue(meter.waitForExistence(timeout: 12))
        XCTAssertEqual(meter.value as? String, options[1])
#else
        throw XCTSkip("This test uses simulator-only camera preference isolation.")
#endif
    }

    @MainActor func testJapaneseKoreanGermanLibraryCameraAndExport() {
        checkLocalizedLibraryCameraAndExport([
            ("ja", "ja_JP", "system", "写真情報", "キャンセル", "フィルムを選ぶ"),
            ("en", "ko_KR", "korean", "사진 정보", "취소", "필름 선택"),
            ("en", "de_DE", "german", "Fotoinformationen", "Abbrechen", "Film auswählen"),
        ])
    }

    @MainActor func testFrenchSpanishLibraryCameraAndExport() {
        checkLocalizedLibraryCameraAndExport([
            ("fr", "fr_FR", "system", "Informations sur la photo", "Annuler", "Choisir une pellicule"),
            ("en", "es_MX", "spanish", "Información de la foto", "Cancelar", "Elegir película"),
        ])
    }

    @MainActor private func checkLocalizedLibraryCameraAndExport(_ cases: [LocalizedCase]) {
        XCUIDevice.shared.orientation = .portrait
        for (language, locale, override, infoLabel, cancelLabel, filmLabel) in cases {
            let app = XCUIApplication()
            app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-format-fixture",
                                   "--library-photo-info-fixture", "--camera-layout-check",
                                   "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
                                   "-mobile.language", override]
            app.launch()
            defer { app.terminate() }

            let source = app.buttons["library.photo.来源"]
            guard source.waitForExistence(timeout: 18) else { return XCTFail("Library fixture: \(locale)") }
            source.tap()

            let info = app.buttons["photo-detail.info"]
            guard info.waitForExistence(timeout: 8) else { return XCTFail("Photo inspector: \(locale)") }
            info.tap()
            let title = app.staticTexts["photo-info.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertEqual(title.label, infoLabel)
            captureLocalization(app, name: "Photo info \(locale)")
            app.buttons["photo-info.done"].tap()

            if override == "spanish" || language == "fr" {
                let chooser = app.buttons["photo-detail.film"]
                guard chooser.waitForExistence(timeout: 8) else { return XCTFail("Film chooser: \(locale)") }
                chooser.tap()
                let noColour = app.buttons["photo-detail.film-stock.no-film-colour"]
                guard noColour.waitForExistence(timeout: 8) else { return XCTFail("No Film Colour: \(locale)") }
                XCTAssertEqual(noColour.label, language == "fr" ? "Sans rendu couleur" : "Sin color de película")
                captureLocalization(app, name: "Film Colour \(locale)")
                app.buttons["photo-detail.film-close"].tap()
            }

            let export = app.buttons["photo-detail.export"]
            guard export.waitForExistence(timeout: 8) else { return XCTFail("Export entry: \(locale)") }
            export.tap()
            let cancel = app.buttons["library.export-done"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 8))
            XCTAssertEqual(cancel.label, cancelLabel)
            if override == "spanish" || language == "fr" {
                XCTAssertEqual(app.staticTexts["export.selected-count"].label,
                               language == "fr" ? "1 photo sélectionnée" : "1 foto seleccionada")
            }
            captureLocalization(app, name: "Export \(locale)")
            cancel.tap()
            app.buttons["photo-detail.back"].tap()

            let camera = app.buttons["library.camera"]
            guard camera.waitForExistence(timeout: 8) else { return XCTFail("Camera entry: \(locale)") }
            camera.tap()
            let film = app.buttons["camera.film"]
            XCTAssertTrue(film.waitForExistence(timeout: 8))
            XCTAssertEqual(film.label, filmLabel)
            film.tap()
            let close = app.buttons["camera.film-picker-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 8))
            captureLocalization(app, name: "Camera film picker \(locale)")
            close.tap()
        }
    }

    @MainActor private func captureLocalization(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testVersionHistoryShowsInstalledVersionAndEarlierRecords() {
        let app = XCUIApplication()
        app.launchArguments = ["--about-ui", "-AppleLanguages", "(en)", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }
        let menu = app.buttons["library.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        let about = app.buttons.matching(NSPredicate(format: "label == %@", "About Silverphase")).firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 8))
        about.tap()
        let installed = app.staticTexts["about.version"]
        XCTAssertTrue(installed.waitForExistence(timeout: 8))
        let version = installed.label.split(separator: " ").dropFirst().first.map(String.init)
        let history = app.buttons["about.version-history"]
        XCTAssertTrue(history.exists)
        history.tap()
        guard let version else { return XCTFail("Version footer has no installed version") }
        let current = app.staticTexts["release-history.version." + version]
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        let earlier = app.staticTexts["release-history.version.1.3.0"]
        if !earlier.isHittable { app.swipeUp() }
        XCTAssertTrue(earlier.exists)
    }

    @MainActor func testPhotoInfoShowsOriginalMetadata() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-format-fixture",
                               "--library-photo-info-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func info(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "photo-info." + id).firstMatch
        }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        source.tap()
        let infoButton = app.buttons["photo-detail.info"]
        XCTAssertTrue(infoButton.waitForExistence(timeout: 6))
        infoButton.tap()
        XCTAssertTrue(info("filename").waitForExistence(timeout: 6))
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone,
           app.frame.width < app.frame.height {
            let title = app.staticTexts["photo-info.title"]
            let partialY = title.frame.minY
            XCTAssertGreaterThan(partialY, app.frame.height * 0.25, "The inspector starts as a half sheet")
            let top = app.coordinate(withNormalizedOffset: .zero)
            let grab = top.withOffset(CGVector(dx: app.scrollViews["photo-info.scroll"].frame.midX - app.frame.minX,
                                               dy: partialY - app.frame.minY - 12))
            grab.press(forDuration: 0.05, thenDragTo: grab.withOffset(CGVector(dx: 0, dy: -app.frame.height * 0.42)))
            let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                title.frame.minY < partialY - app.frame.height * 0.16
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 6), .completed)
        }
        XCTAssertTrue(info("camera").waitForExistence(timeout: 6))
        XCTAssertTrue(info("camera").label.contains("Example Camera Co. M1"))
        XCTAssertTrue(info("iso").label.contains("400"))
        XCTAssertTrue(info("shutter").label.contains("1/125"))
        let metadata = XCTAttachment(screenshot: app.screenshot())
        metadata.name = "Photo info: capture metadata"
        metadata.lifetime = .keepAlways
        add(metadata)
        let scroll = app.scrollViews["photo-info.scroll"]
        scroll.swipeUp()
        XCTAssertTrue(info("dimensions").label.contains("96 × 64"))
        XCTAssertTrue(info("size").exists)
        XCTAssertTrue(info("film").exists)
        app.buttons["photo-info.done"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: info("done"))
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 6), .completed)
    }

    @MainActor func testPhotoInfoOmitsMissingCaptureFields() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-format-fixture",
                               "--library-photo-info-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func info(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "photo-info." + id).firstMatch
        }
        let png = app.buttons["library.photo.目标 A"]
        XCTAssertTrue(png.waitForExistence(timeout: 15))
        png.tap()
        let infoButton = app.buttons["photo-detail.info"]
        XCTAssertTrue(infoButton.waitForExistence(timeout: 6))
        infoButton.tap()
        XCTAssertTrue(info("dimensions").waitForExistence(timeout: 6))
        XCTAssertFalse(info("camera").exists)
        XCTAssertFalse(info("iso").exists)
    }

    @MainActor func testPhotoDetailToolsAndDynamicFormatFilter() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-format-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        let png = app.buttons["library.photo.目标 A"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        XCTAssertTrue(png.exists)
        source.tap()
        for id in ["rating", "flag", "film", "menu", "export", "info", "edit"] {
            let control = app.descendants(matching: .any).matching(identifier: "photo-detail." + id).firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5), id + "\n" + app.debugDescription)
        }
        XCTAssertFalse(app.buttons["editor.menu"].exists)
        func control(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "photo-detail." + id).firstMatch
        }
        let date = control("date")
        XCTAssertTrue(date.exists)
        let back = control("back").frame
        let tools = ["rating", "flag", "film"].map { control($0).frame }
        XCTAssertGreaterThanOrEqual(date.frame.minX + 1, back.maxX)
        XCTAssertLessThanOrEqual(date.frame.maxX, tools[0].minX + 1)
        XCTAssertEqual(date.frame.midY, back.midY, accuracy: 8)
        for tool in tools {
            XCTAssertEqual(tool.midY, back.midY, accuracy: 8)
        }
        let layout = app.buttons["photo-detail.edit"].frame.midY
        let film = app.descendants(matching: .any).matching(identifier: "photo-detail.film").firstMatch
        XCTAssertGreaterThan(layout, app.frame.height * 0.62)
        XCTAssertTrue(film.exists)
        app.buttons["photo-detail.info"].tap()
        XCTAssertTrue(app.staticTexts["photo-info.title"].waitForExistence(timeout: 6))
        app.buttons["photo-info.done"].tap()
        app.buttons["photo-detail.back"].tap()
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        app.buttons["library.menu"].tap()
        app.buttons["library.format-filter"].tap()
        XCTAssertTrue(app.buttons["JPG"].exists)
        XCTAssertTrue(app.buttons["TIFF"].exists)
        XCTAssertFalse(app.buttons["ARW"].exists)
        app.buttons["PNG"].tap()
        XCTAssertTrue(png.waitForExistence(timeout: 5))
        XCTAssertFalse(source.exists)
        png.tap()
        app.buttons["photo-detail.edit"].tap()
        XCTAssertTrue(app.buttons["editor.menu"].waitForExistence(timeout: 12) ||
                      app.images["editor.canvas"].waitForExistence(timeout: 6))
        let closeEditor = app.buttons["editor.library"]
        if !closeEditor.exists { app.buttons["editor.menu"].tap() }
        XCTAssertTrue(closeEditor.waitForExistence(timeout: 6))
        closeEditor.tap()
        let preview = app.descendants(matching: .any).matching(identifier: "photo-detail.image").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertEqual(preview.label, "目标 A")
    }

    #if targetEnvironment(simulator)
    @MainActor func testDuoWideToolbarFilmNameRemainsVisible() throws {
        guard ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
            else { throw XCTSkip("Run on a Duo simulator") }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--gallery-duo-test-wide-film-name"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        source.tap()
        let film = app.buttons["photo-detail.film"]
        XCTAssertTrue(film.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(film.frame.width, 100, "Wide style must not be collapsed by the toolbar host")
        XCTAssertTrue(app.buttons["photo-detail.rating"].isHittable)
        XCTAssertTrue(app.buttons["photo-detail.flag"].isHittable)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Duo landscape named film trigger"
        shot.lifetime = .keepAlways
        add(shot)
        film.tap()
        XCTAssertTrue(app.staticTexts["photo-detail.film-title"].waitForExistence(timeout: 6))
        app.buttons["photo-detail.film-close"].tap()
        XCTAssertTrue(film.isHittable)
    }

    @MainActor func testDuoPortraitPhotoDetailDistributesControls() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--gallery-duo-portrait-layout"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18)); source.tap()
        func button(_ id: String) -> XCUIElement { app.buttons["photo-detail." + id] }
        let back = button("back")
        let metadata = ["rating", "flag", "film"].map(button)
        let actions = ["export", "menu", "info", "edit", "delete"].map(button)
        for element in [back] + metadata + actions { XCTAssertTrue(element.waitForExistence(timeout: 5)) }
        let window = app.frame
        XCTAssertLessThan(back.frame.midX, window.minX + window.width * 0.25)
        for element in metadata {
            XCTAssertGreaterThan(element.frame.midX, window.midX - 20)
            XCTAssertEqual(element.frame.midY, back.frame.midY, accuracy: 8)
        }
        for (left, right) in zip(actions, actions.dropFirst()) {
            XCTAssertLessThan(left.frame.midX, right.frame.midX)
            XCTAssertEqual(left.frame.midY, right.frame.midY, accuracy: 8)
        }
        for action in actions {
            XCTAssertGreaterThan(action.frame.midY, window.minY + window.height * 0.75)
        }
        let export = actions[0]
        let strip = app.descendants(matching: .any).matching(identifier: "photo-detail.filmstrip").firstMatch
        XCTAssertTrue(strip.exists)
        XCTAssertLessThanOrEqual(strip.frame.maxY, export.frame.minY + 3)
    }
    #endif

    @MainActor func testIPadPortraitPhotoToolbarShowsFilmName() throws {
        try verifyIPadPhotoToolbarShowsFilmName(.portrait)
    }

    @MainActor func testIPadLandscapePhotoToolbarShowsFilmName() throws {
        try verifyIPadPhotoToolbarShowsFilmName(.landscapeLeft)
    }

    @MainActor private func verifyIPadPhotoActionGrouping(in app: XCUIApplication) throws {
        func button(_ id: String) -> XCUIElement { app.buttons["photo-detail." + id] }
        let more = button("menu"), film = button("film")
        let bottom = ["export", "info", "edit", "delete"].map(button)
        for control in [more, film] + bottom {
            XCTAssertTrue(control.waitForExistence(timeout: 6))
            XCTAssertTrue(control.isHittable)
        }
        XCTAssertLessThan(more.frame.midY, app.frame.height * 0.25)
        XCTAssertGreaterThan(more.frame.minX, film.frame.maxX + 2)
        let otherTop = ["back", "rating", "flag", "film"].map(button)
        for control in otherTop { XCTAssertLessThan(control.frame.midX, more.frame.midX) }
        for control in bottom { XCTAssertGreaterThan(control.frame.midY, app.frame.height * 0.75) }
        let frames = bottom.map(\.frame)
        let gaps = zip(frames, frames.dropFirst()).map { $1.minX - $0.maxX }
        XCTAssertGreaterThan(gaps[0], max(gaps[1], gaps[2]) + 2, "Export stays apart from the info/edit/delete group")
        XCTAssertLessThan(bottom[0].frame.midX, app.frame.midX)
        XCTAssertGreaterThan(bottom[1].frame.midX, app.frame.midX)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "iPad unified gallery action grouping"
        shot.lifetime = .keepAlways
        add(shot)
        more.tap()
        let fit = button("zoom-to-fit")
        XCTAssertTrue(fit.waitForExistence(timeout: 5)); fit.tap()
        XCTAssertTrue(fit.waitForNonExistence(timeout: 5))
    }

    @MainActor private func verifyIPadPhotoToolbarShowsFilmName(_ orientation: UIDeviceOrientation) throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad audit") }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        XCUIDevice.shared.orientation = orientation
        let oriented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (app.frame.width > app.frame.height) == (orientation == .landscapeLeft)
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [oriented], timeout: 8), .completed)
        source.tap()
        let film = app.buttons["photo-detail.film"]
        XCTAssertTrue(film.waitForExistence(timeout: 6))
        XCTAssertEqual(app.frame.width > app.frame.height, orientation == .landscapeLeft)
        XCTAssertGreaterThan(film.frame.width, 148, "The iPad name needs more room than the Duo label")
        for id in ["rating", "flag", "menu", "edit", "info", "export", "delete", "back"] {
            XCTAssertTrue(app.buttons["photo-detail." + id].isHittable, id)
        }
        XCTAssertFalse(app.buttons["TopOverflowBarButtonItem"].exists)
        XCTAssertLessThan(film.frame.midY, app.frame.height * 0.25)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "iPad film label " + String(orientation.rawValue)
        shot.lifetime = .keepAlways
        add(shot)
        film.tap()
        XCTAssertTrue(app.staticTexts["photo-detail.film-title"].waitForExistence(timeout: 6))
        app.buttons["photo-detail.film-close"].tap()
        XCTAssertTrue(film.isHittable)
        try verifyIPadPhotoActionGrouping(in: app)
    }

    @MainActor func testPhotoDetailToolbarMetadataMenusKeepTheirSlots() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        source.tap()
        let rating = app.buttons["photo-detail.rating"]
        let flag = app.buttons["photo-detail.flag"]
        let film = app.buttons["photo-detail.film"]
        XCTAssertTrue(rating.waitForExistence(timeout: 6))
        XCTAssertTrue(flag.isHittable)
        XCTAssertTrue(film.isHittable)
        let controls = [rating, flag, film]
        let frames = controls.map(\.frame)
        rating.tap()
        let threeStars = app.buttons["3 ★"]
        XCTAssertTrue(threeStars.waitForExistence(timeout: 5))
        threeStars.tap()
        let rated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "3 / 5"), object: rating)
        XCTAssertEqual(XCTWaiter.wait(for: [rated], timeout: 5), .completed)
        flag.tap()
        let pick = app.buttons["Pick"]
        XCTAssertTrue(pick.waitForExistence(timeout: 5))
        pick.tap()
        XCTAssertTrue(pick.waitForNonExistence(timeout: 5))
        for (control, frame) in zip(controls, frames) {
            XCTAssertEqual(control.frame, frame, "Choosing an option must not resize or move the toolbar chip")
        }
        film.tap()
        XCTAssertTrue(app.staticTexts["photo-detail.film-title"].waitForExistence(timeout: 6))
        app.buttons["photo-detail.film-close"].tap()
        XCTAssertTrue(film.isHittable)

        // Exercise the reference native menu in the same screen recording.
        app.buttons["photo-detail.menu"].tap()
        let fit = app.buttons["photo-detail.zoom-to-fit"]
        XCTAssertTrue(fit.waitForExistence(timeout: 5))
        fit.tap()
        XCTAssertTrue(fit.waitForNonExistence(timeout: 5))
        XCTAssertTrue(film.isHittable)
    }

    @MainActor func testMaterialCardsShareNamesMetadataAndVisualOrder() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--paper-route-fixture",
                               "-mobile.language", "english"]
        app.launch(); defer { app.terminate() }
        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 18)); photo.tap()
        let film = app.buttons["photo-detail.film"]
        XCTAssertTrue(film.waitForExistence(timeout: 8)); film.tap()

        let first = app.buttons["photo-detail.film-stock.fujifilm_provia_100f"]
        let second = app.buttons["photo-detail.film-stock.fujifilm_velvia_100"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        XCTAssertEqual(first.label, "Fujifilm Provia 100F")
        XCTAssertEqual(first.value as? String, "Positive · ISO 100")
        let a = first.frame, b = second.frame
        XCTAssertTrue(abs(a.midY - b.midY) < 4 ? a.midX < b.midX : a.midY < b.midY)
        func evidence(_ title: String) {
            let screen = XCTAttachment(screenshot: app.screenshot())
            screen.name = title
            screen.lifetime = .keepAlways; add(screen)
        }
        evidence("Material cards — film")
        app.buttons["photo-detail.film-close"].tap()
        let editor = app.buttons["photo-detail.edit"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8)); editor.tap()
        let darkroom = app.processStage("print")
        XCTAssertTrue(darkroom.waitForExistence(timeout: 14)); darkroom.tap()
        let method = app.buttons["editor.darkroom.method"]
        XCTAssertTrue(method.waitForExistence(timeout: 8))
        if ProcessInfo.processInfo.environment["PAPER_WIDE"] == "1" {
            XCUIDevice.shared.orientation = .landscapeLeft
            let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 8), .completed)
        }
        let entry = app.buttons["editor.change-paper"]
        let toggle = app.buttons["editor.material-toggle"]
        if entry.exists { entry.tap() }
        else if toggle.exists { toggle.tap() }
        let paper = app.buttons["materials.stock.kodak_portra_endura"].firstMatch
        XCTAssertTrue(paper.waitForExistence(timeout: 10))
        XCTAssertTrue(paper.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(paper.label, "Kodak Professional Portra Endura, Paper")
        XCTAssertEqual(paper.value as? String, "Selected")
        evidence("Material cards — paper")
        paper.tap()
    }

    @MainActor func testSelectNegsFilmInExperimentalPicker() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "-mobile.language", "english"]
        app.launch(); defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18)); source.tap()
        let film = app.buttons["photo-detail.film"]
        XCTAssertTrue(film.waitForExistence(timeout: 8)); film.tap()
        let filter = app.buttons["photo-detail.film-filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 6)); filter.tap()
        app.buttons["photo-detail.film-filter.experimental"].tap()
        let search = app.textFields["photo-detail.film-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 6)); search.tap(); search.typeText("Portra 400NC")
        let imported = app.buttons["photo-detail.film-stock.kodak_portra_400nc_negs"]
        XCTAssertTrue(imported.waitForExistence(timeout: 6))
        XCTAssertTrue(imported.label.hasSuffix(", Negs"), imported.label)
        XCTAssertEqual(imported.value as? String, "Negative · ISO 400")
        imported.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 6))
        // On compact Duo the native toolbar can collapse the label to an icon.
        // Reopen the picker to verify the saved ID rather than that toolbar’s AX text.
        film.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap(); search.typeText("Portra 400NC")
        XCTAssertTrue(imported.waitForExistence(timeout: 6))
        XCTAssertTrue(imported.isSelected, "Reopened picker must select the exact Negs entry. " + imported.debugDescription)
        // The search keyboard can cover the compact picker’s close button;
        // selecting the existing material dismisses through the normal action.
        imported.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 6))
        let edit = app.buttons["photo-detail.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 6)); edit.tap()
        let darkroom = app.processStage("print")
        XCTAssertTrue(darkroom.waitForExistence(timeout: 14)); darkroom.tap()
        let method = app.buttons["editor.darkroom.method"]
        XCTAssertTrue(method.waitForExistence(timeout: 8))
        if !method.isHittable {
            let panel = app.descendants(matching: .any)["editor.parameters"].firstMatch
            for _ in 0..<3 where !method.isHittable { panel.swipeUp() }
        }
        XCTAssertTrue(method.isHittable)
        XCTAssertEqual(method.value as? String, "Optical Print")
        for title in ["Digital Scan (Beta)", "Direct Film Scan", "Optical Print"] {
            method.tap()
            let option = app.buttons[title].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            option.tap()
            XCTAssertEqual(method.value as? String, title)
        }
    }

    @MainActor func testPhotoDetailFilmPickerSearchAndSelection() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 16))
        source.tap()
        let film = app.buttons["photo-detail.film"]
        XCTAssertTrue(film.waitForExistence(timeout: 8))
        let initialWidth = film.frame.width
        if app.frame.width < 440 {
            let more = app.buttons["photo-detail.menu"]
            if more.exists, more.frame.midY < app.frame.height * 0.38 {
                XCTAssertEqual(initialWidth, more.frame.width, accuracy: 3,
                               "The compact film trigger uses the same native sizing as More")
            } else {
                XCTAssertLessThanOrEqual(initialWidth, 48, "A tight toolbar uses an icon-only item")
            }
        } else if UIDevice.current.userInterfaceIdiom == .pad, app.frame.width >= 680 {
            XCTAssertGreaterThan(initialWidth, 148)
        } else {
            XCTAssertTrue((32...48).contains(initialWidth) || (138...172).contains(initialWidth),
                          "The film item should be either icon-only or have room for its name")
        }
        let buttonFrame = film.frame
        film.tap()
        let title = app.staticTexts["photo-detail.film-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertLessThan(abs(title.frame.midY - buttonFrame.midY), 170,
                          "The film picker should open near its top toolbar button, not as a bottom sheet")
        let firstCard = app.buttons["photo-detail.film-stock.no-film-colour"]
        XCTAssertTrue(firstCard.waitForExistence(timeout: 5))
        XCTAssertEqual(title.frame.minX, firstCard.frame.minX, accuracy: 3,
                       "Title and card grid share the same horizontal inset")
        // There is no "selected first" sort: after the no-colour action,
        // the still reversal stocks precede colour/B&W negatives and studies.
        let firstFilm = app.buttons["photo-detail.film-stock.fujifilm_provia_100f"]
        let secondFilm = app.buttons["photo-detail.film-stock.fujifilm_velvia_100"]
        XCTAssertTrue(firstFilm.waitForExistence(timeout: 6))
        XCTAssertTrue(secondFilm.waitForExistence(timeout: 6))
        XCTAssertEqual(firstFilm.label, "Fujifilm Provia 100F")
        XCTAssertEqual(firstFilm.value as? String, "Positive · ISO 100")
        let lead = firstFilm.frame, next = secondFilm.frame
        XCTAssertTrue(abs(lead.midY - next.midY) < 4 ? lead.midX < next.midX : lead.midY < next.midY)

        let presentation = XCTAttachment(screenshot: app.screenshot())
        presentation.name = "Film picker anchored to toolbar"
        presentation.lifetime = .keepAlways
        add(presentation)
        let filter = app.buttons["photo-detail.film-filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        filter.tap()
        let monochrome = app.buttons["photo-detail.film-filter.monochrome"]
        XCTAssertTrue(monochrome.waitForExistence(timeout: 5))
        monochrome.tap()
        XCTAssertFalse(app.buttons["photo-detail.film-stock.kodak_portra_400"].exists)
        filter.tap()
        app.buttons["photo-detail.film-filter.all"].tap()
        let search = app.textFields["photo-detail.film-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        search.typeText("Agfachrome 100")
        let fotufilm = app.buttons["photo-detail.film-stock.agfa_agfachrome_100_fotufilm"]
        XCTAssertTrue(fotufilm.waitForExistence(timeout: 6))
        XCTAssertNotEqual(fotufilm.value as? String, "Fotufilm", "Origin is a cover badge, not the speed label")
        let clear = app.buttons["photo-detail.film-clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        search.tap()
        search.typeText("HP5")
        let stock = app.buttons["photo-detail.film-stock.ilford_hp5_plus_400"]
        XCTAssertTrue(stock.waitForExistence(timeout: 6))
        stock.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 6))
        XCTAssertTrue((film.value as? String)?.contains("HP5") == true)
        XCTAssertEqual(film.frame.width, initialWidth, accuracy: 3, "Film name changes must not resize the chip")
        film.tap()
        // The current film no longer jumps ahead of the stable catalog.
        // Find it in that order by search rather than assuming it is first.
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        if (search.value as? String) != "HP5" {
            search.tap(); search.typeText("HP5")
        }
        XCTAssertTrue(stock.waitForExistence(timeout: 6))
        XCTAssertTrue(stock.isSelected)
        app.buttons["photo-detail.film-close"].tap()
    }

    @MainActor func testPhotoDetailZoomPanPagingAndChrome() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-format-fixture",
                               "--documentation-captures", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        source.tap()
        let photo = app.descendants(matching: .any).matching(identifier: "photo-detail.image").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertEqual(photo.label, "来源")
        func waitForZoom(_ value: String) -> Bool {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: photo)
            return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
        }
        let edit = app.buttons["photo-detail.edit"]
        let strip = app.descendants(matching: .any).matching(identifier: "photo-detail.filmstrip").firstMatch
        XCTAssertTrue(waitForZoom("100%"))
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        photo.doubleTap()
        XCTAssertTrue(waitForZoom("250%"))
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
        for id in ["photo-detail.back", "photo-detail.info", "photo-detail.film", "photo-detail.export"] {
            XCTAssertTrue(app.buttons[id].waitForNonExistence(timeout: 5), "Zoom must hide \(id) in every toolbar lane")
        }
        photo.swipeLeft()
        XCTAssertEqual(photo.label, "来源")
        XCTAssertFalse(edit.exists)
        photo.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        photo.swipeUp()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
        photo.swipeDown()
        XCTAssertFalse(edit.exists)
        photo.doubleTap()
        XCTAssertTrue(waitForZoom("100%"))
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        photo.pinch(withScale: 1.6, velocity: 1)
        let zoomed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@ AND value != nil", "100%"), object: photo)
        XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 5), .completed)
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
        photo.pinch(withScale: 0.45, velocity: -1)
        XCTAssertTrue(waitForZoom("100%"))
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        photo.swipeLeft()
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "目标 A"), object: photo)
        XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 5), .completed)
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForNonExistence(timeout: 5))
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 5))
    }

    @MainActor func testPhotoDetailFilmstripRepeatedLongScrubsSettleAndStayResponsive() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "--gallery-raw-badge-fixture", "--gallery-tile-audit", "--photo-detail-strip-audit",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let first = app.buttons["library.photo.Frame 000"]
        XCTAssertTrue(first.waitForExistence(timeout: 25)); first.tap()
        let photo = app.images["photo-detail.image"]
        let strip = app.descendants(matching: .any).matching(identifier: "photo-detail.filmstrip").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        func frameNumber() -> Int { Int(photo.label.split(separator: " ").last ?? "") ?? -1 }
        // Real UIKit pan/deceleration gestures across cold and warm thumbnail
        // windows, then reverse; not programmatic selection of a single item.
        for direction in [true, false, true, false] {
            let before = frameNumber()
            for _ in 0..<5 {
                if direction { strip.swipeLeft(velocity: .fast) }
                else { strip.swipeRight(velocity: .fast) }
            }
            XCTAssertTrue(photo.exists)
            let after = frameNumber()
            XCTAssertGreaterThanOrEqual(after, 0)
            if direction { XCTAssertGreaterThan(after, before + 10) }
            else { XCTAssertLessThan(after, before - 10) }
            let chosen = strip.descendants(matching: .any).matching(NSPredicate(format: "label == %@", photo.label)).firstMatch
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "36pt"), object: chosen)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed)
            XCTAssertEqual(photo.label, chosen.label)
        }
        // Returning and reopening checks that the scene and UI are not stuck.
        app.buttons["photo-detail.back"].tap()
        XCTAssertTrue(photo.waitForNonExistence(timeout: 8))
        let grid = app.collectionViews["library.native-grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 8))
        let target = grid.buttons.allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(target)
        target?.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
    }

    @MainActor func testPhotoDetailFilmstripDragUpdatesCanvas() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures",
                               "--photo-detail-strip-audit"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        source.tap()
        let photo = app.images["photo-detail.image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertEqual(photo.label, "来源")
        let strip = app.descendants(matching: .any).matching(identifier: "photo-detail.filmstrip").firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 6))
        let tiles = strip.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "photo-detail.thumb."))
        let first = tiles.matching(NSPredicate(format: "label == %@", "来源")).firstMatch
        XCTAssertTrue(first.exists)
        XCTAssertEqual(first.value as? String, "36pt")
        XCTAssertTrue(tiles.matching(NSPredicate(format: "value == %@", "26pt")).firstMatch.exists)
        let right = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.50))
        let left = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.50))
        right.press(forDuration: 0.08, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.18)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", "来源"), object: photo)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        left.press(forDuration: 0.08, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.18)
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "来源"), object: photo)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "36pt"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
    }

    @MainActor func testPhotoDetailDiagonalPagingAndPullDown() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures",
                               "--photo-detail-geometry-audit"]
        app.launch()
        defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        source.tap()
        let photo = app.images["photo-detail.image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        let date = app.descendants(matching: .any).matching(identifier: "photo-detail.date").firstMatch
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        let back = app.buttons["photo-detail.back"].frame
        XCTAssertGreaterThanOrEqual(date.frame.minX + 1, back.maxX)
        XCTAssertEqual(date.frame.midY, back.midY, accuracy: 8, "The date sits beside Back on the left")
        let start = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.79, dy: 0.42))
        let diagonal = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.55))
        start.press(forDuration: 0.06, thenDragTo: diagonal)
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "目标 A"), object: photo)
        XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 8), .completed)
        XCTAssertTrue(app.buttons["photo-detail.back"].exists)
        let pose = try XCTUnwrap(photo.value as? String).split(separator: "|")
        if pose.count == 3 {
            let image = pose[1].split(separator: ",").compactMap { Double($0) }
            let viewport = pose[2].split(separator: ",").compactMap { Double($0) }
            if image.count == 4 && viewport.count == 4 {
                XCTAssertEqual(image[0] + image[2] / 2, viewport[0] + viewport[2] / 2, accuracy: 30)
                XCTAssertEqual(image[1] + image[3] / 2, viewport[1] + viewport[3] / 2, accuracy: 3)
            } else { XCTFail("Expected image and viewport bounds") }
        } else { XCTFail("Expected a fitted image pose") }
        let pullBase = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.30))
        let shortPull = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.36))
        pullBase.press(forDuration: 0.15, thenDragTo: shortPull, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["photo-detail.back"].waitForExistence(timeout: 5))
        XCTAssertEqual(photo.label, "目标 A")
        let drop = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.74))
        pullBase.press(forDuration: 0.06, thenDragTo: drop)
        XCTAssertTrue(photo.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["library.photo.目标 A"].waitForExistence(timeout: 6))
    }

    @MainActor func testPhotoDetailChromeDoesNotMoveTheCanvas() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures",
                               "--photo-detail-geometry-audit"]
        app.launch()
        defer { app.terminate() }
        let cell = app.buttons["library.photo.来源"]
        XCTAssertTrue(cell.waitForExistence(timeout: 18))
        cell.tap()
        let canvas = app.images["photo-detail.image"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        let edit = app.buttons["photo-detail.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        for zoom in [100, 250] {
            if zoom != 100 { canvas.doubleTap() }
            let set = NSPredicate(format: "value BEGINSWITH %@", "\(zoom)%|")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: set, object: canvas)], timeout: 6), .completed)
            let before = try XCTUnwrap(canvas.value as? String)
            let windowSize = app.frame.size
            let bounds = before.split(separator: "|").last?.split(separator: ",").compactMap { Int($0) } ?? []
            XCTAssertEqual(bounds.count, 4)
            if bounds.count == 4 {
                XCTAssertEqual(CGFloat(bounds[2]), windowSize.width, accuracy: 2)
                XCTAssertEqual(CGFloat(bounds[3]), windowSize.height, accuracy: 2)
            }
            #if targetEnvironment(simulator)
            if zoom == 100 {
                let image = before.split(separator: "|").dropFirst().first?.split(separator: ",").compactMap { Int($0) } ?? []
                guard image.count == 4, bounds.count == 4 else { return XCTFail("Missing fit geometry") }
                XCTAssertLessThanOrEqual(image[2], bounds[2] + 1)
                XCTAssertLessThanOrEqual(image[3], bounds[3] + 1)
                XCTAssertTrue(abs(image[2] - bounds[2]) <= 1 || abs(image[3] - bounds[3]) <= 1,
                              "Fit should reach a window edge without cropping the photograph")
            }
            #endif
            if zoom == 100 { XCTAssertTrue(edit.waitForExistence(timeout: 5)) }
            else { XCTAssertTrue(edit.waitForNonExistence(timeout: 5)) }
            canvas.tap()
            if zoom == 100 { XCTAssertTrue(edit.waitForNonExistence(timeout: 5)) }
            else { XCTAssertTrue(edit.waitForExistence(timeout: 5)) }
            XCTAssertEqual(canvas.value as? String, before)
            canvas.tap()
            if zoom == 100 { XCTAssertTrue(edit.waitForExistence(timeout: 5)) }
            else { XCTAssertTrue(edit.waitForNonExistence(timeout: 5)) }
            XCTAssertEqual(canvas.value as? String, before)
        }
    }

    @MainActor func testSelectAllDeletionKeepsLockedPhotoUntilExplicitUnlock() {
        let app = XCUIApplication()
        let fixture = ["--library-ui-regression", "--library-protection-fixture",
                       "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-mobile.language", "english"]
        app.launchArguments = fixture + ["--reset-library-fixture"]
        app.launch()
        defer { app.terminate() }

        let locked = app.buttons["library.photo.来源"]
        let unlocked = app.buttons["library.photo.目标 A"]
        XCTAssertTrue(locked.waitForExistence(timeout: 15))
        app.buttons["library.select"].tap()
        app.buttons["library.select-all"].tap()
        app.buttons["library.selection-menu"].tap()
        app.buttons["Remove from Library"].tap()
        let confirmation = app.alerts["Remove from Library?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Delete 2 from the library and keep 1 locked")).firstMatch.exists)
        confirmation.buttons["Delete"].tap()
        XCTAssertTrue(unlocked.waitForNonExistence(timeout: 5))
        XCTAssertTrue(locked.exists)

        app.buttons["library.selection-menu"].tap()
        app.buttons["Remove from Library"].tap()
        XCTAssertTrue(app.staticTexts["Locked photos kept"].waitForExistence(timeout: 5))
        XCTAssertFalse(confirmation.exists)
        XCTAssertTrue(locked.exists)

        app.terminate()
        app.launchArguments = fixture
        app.launch()
        XCTAssertTrue(locked.waitForExistence(timeout: 15))
        locked.tap()
        let trash = app.buttons["photo-detail.delete"]
        XCTAssertTrue(trash.waitForExistence(timeout: 8)); XCTAssertFalse(trash.isEnabled)
        app.buttons["photo-detail.menu"].tap()
        app.buttons["Unlock Photo"].tap()
        XCTAssertTrue(trash.isEnabled)
        trash.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Delete"].tap()
        XCTAssertTrue(locked.waitForNonExistence(timeout: 5))
    }

    @MainActor func testPhotoDetailTrashUsesLibraryConfirmation() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let cell = app.buttons["library.photo.来源"]
        XCTAssertTrue(cell.waitForExistence(timeout: 18))
        cell.tap()
        let trash = app.buttons["photo-detail.delete"]
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap()
        let alert = app.alerts["Remove from Library?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.images["photo-detail.image"].exists)
        trash.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].tap()
        XCTAssertTrue(cell.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["library.photo.目标 A"].waitForExistence(timeout: 5))
    }

    @MainActor func testPhotoDetailHoldOriginalRestoresZoom() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures",
                               "--gallery-compare-audit"]
        app.launch()
        defer { app.terminate() }
        let cell = app.buttons["library.photo.来源"]
        XCTAssertTrue(cell.waitForExistence(timeout: 18))
        cell.tap()
        let photo = app.images["photo-detail.image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        photo.doubleTap()
        let zoomed = NSPredicate(format: "value == %@", "250%")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: zoomed, object: photo)], timeout: 6), .completed)
        photo.press(forDuration: 1.6)
        XCTAssertTrue(photo.exists)
        XCTAssertEqual(photo.value as? String, "250%")
        XCTAssertEqual(photo.label, "来源")
        XCTAssertFalse(app.staticTexts["photo-detail.original-hold"].exists)
    }

    @MainActor func testPhotoDetailNativeZoomAndOriginal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--gallery-native-audit",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let cell = app.buttons["library.photo.来源"]
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        cell.tap()
        let photo = app.images["photo-detail.image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 12))
        let menu = app.descendants(matching: .any).matching(identifier: "photo-detail.menu").firstMatch
        menu.tap()
        let actualPixels = app.buttons["photo-detail.native-zoom"]
        XCTAssertTrue(actualPixels.waitForExistence(timeout: 6))
        actualPixels.tap()
        let badge = app.staticTexts["photo-detail.native-status"]
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        let native = NSPredicate(format: "label IN %@", ["Full resolution", "原始分辨率", "原始解析度"])
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: native, object: badge)], timeout: 35), .completed)
        let zoom = photo.value as? String
        XCTAssertNotEqual(zoom, "100%")
        photo.press(forDuration: 3)
        XCTAssertFalse(app.staticTexts["photo-detail.original-hold"].exists)
        XCTAssertEqual(photo.value as? String, zoom)
        menu.tap()
        let fit = app.buttons["photo-detail.zoom-to-fit"]
        XCTAssertTrue(fit.waitForExistence(timeout: 6))
        fit.tap()
        let atFit = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "100%"), object: photo)
        XCTAssertEqual(XCTWaiter.wait(for: [atFit], timeout: 8), .completed)
        XCTAssertTrue(badge.waitForNonExistence(timeout: 5))
    }

    @MainActor func testPhotoDetailPromotesZoomViewportWithoutMoving() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--gallery-tile-audit"]
        app.launch()
        defer { app.terminate() }
        let cell = app.buttons["library.photo.来源"]
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        cell.tap()
        let photo = app.images["photo-detail.image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 12))
        let fitted = NSPredicate { _, _ in
            let fields = (photo.value as? String)?.split(separator: "-")
            guard let fields, fields.count == 3, let edge = Int(fields[1]) else { return false }
            return fields[0] == "fit" && fields[2] == "100" && edge >= 1080 && edge < 3120
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fitted, object: nil)], timeout: 35), .completed)
        photo.doubleTap()
        let zoomed = NSPredicate(format: "value BEGINSWITH %@ AND value ENDSWITH %@", "tile-", "-250")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: zoomed, object: photo)], timeout: 50), .completed)
        XCTAssertEqual(photo.label, "来源")
        photo.doubleTap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fitted, object: nil)], timeout: 8), .completed)
    }

    @MainActor func testPhotoDetailPromotesWarmThumbnail() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               "--documentation-captures", "--photo-detail-resolution-audit"]
        app.launch()
        defer { app.terminate() }
        let cell = app.buttons["library.photo.来源"]
        XCTAssertTrue(cell.waitForExistence(timeout: 18))
        let photo = app.images["photo-detail.image"]
        let final = NSPredicate { _, _ in
            guard let value = photo.value as? String, value.hasPrefix("developed-"),
                  let pixels = Int(value.dropFirst("developed-".count)) else { return false }
            return pixels > 384
        }
        for _ in 0..<2 {
            cell.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 8))
            let expectation = XCTNSPredicateExpectation(predicate: final, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed)
            app.buttons["photo-detail.back"].tap()
            XCTAssertTrue(cell.waitForExistence(timeout: 8))
        }
    }

    @MainActor func testParameterLabelsAcrossChineseLocales() throws {
        for language in ["yue-Hant-HK", "zh-Hant-TW", "zh-Hans-CN"] {
            let app = XCUIApplication()
            app.launchArguments = ["--ipad-chrome-regression", "--parameter-label-regression",
                                   "-AppleLanguages", "(\(language))", "-AppleLocale", language]
            app.launch()
            XCTAssertTrue(app.processStage("film").waitForExistence(timeout: 15))
            app.processStage("film").tap()
            for label in ["颗粒强度 · 倍率", "颗粒", "胶片光晕"] {
                let title = app.staticTexts[label].firstMatch
                XCTAssertTrue(title.waitForExistence(timeout: 5))
                XCTAssertGreaterThan(title.frame.width, 20)
                // AX existence passed while the actual glyphs were invisible.
                // The uniform material fixture isolates their painted contrast.
                let image = try XCTUnwrap(title.screenshot().image.cgImage)
                let w = image.width, h = image.height
                var bytes = [UInt8](repeating: 0, count: w * h * 4)
                try bytes.withUnsafeMutableBytes { storage in
                    let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                let luminances = stride(from: 0, to: bytes.count, by: 4).map {
                    (Int(bytes[$0]) * 54 + Int(bytes[$0 + 1]) * 183 + Int(bytes[$0 + 2]) * 19) / 256
                }
                let background = luminances.sorted()[luminances.count / 2]
                XCTAssertGreaterThan(luminances.filter { $0 > background + 20 }.count, 12,
                                     "\(label) must be painted for \(language), not just exposed to accessibility")
            }
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Parameter labels \(language)"
            capture.lifetime = .keepAlways
            add(capture)
            app.terminate()
        }
    }

    @MainActor func testCameraThumbnailOpensPhotoDetailAndReturnsToCamera() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let tile = app.buttons["library.photo.目标 B"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        app.buttons["library.camera"].tap()
        let latest = app.buttons["camera.latest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertEqual(latest.label, "Review Photo")
        latest.tap()
        let photo = app.images["photo-detail.image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertTrue(["来源", "目标 A", "目标 B"].contains(photo.label))
        XCTAssertTrue(app.buttons["photo-detail.edit"].exists)
        let back = app.buttons["photo-detail.back"]
        XCTAssertEqual(back.label, "Back to Camera")
        back.tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["camera.back"].exists)
    }

    @MainActor func testCameraPreviewStatusAvoidsNavigation() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check",
                               "-mobile.camera.previewMode", "approximate"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        let back = app.buttons["camera.back"], status = app.buttons["camera.look-status"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertFalse(status.exists, "Routine preview startup must not crowd the status area")
            XCTAssertTrue(app.frame.insetBy(dx: -2, dy: -2).contains(back.frame))
        }
    }

    @MainActor func testCameraChromeKeepsFixedLayoutWhenDeviceTurns() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check", "-mobile.camera.previewMode", "approximate"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15))
        camera.tap()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        let film = app.buttons["camera.film"]
        let options = app.buttons["camera.options"]
        XCTAssertTrue(film.exists); XCTAssertTrue(options.exists)
        let status = app.buttons["camera.look-status"]
        let back = app.buttons["camera.back"]
        XCTAssertTrue(back.exists)
        XCTAssertFalse(status.exists, "Routine preview must stay out of the status strip")
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
        let controls = [shutter, film, options]
        let original = controls.map(\.frame)
        XCTAssertGreaterThan(original[0].midY, app.frame.height * 0.6)
        for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .portraitUpsideDown, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertFalse(status.exists, "Routine preview must not consume a status slot after rotation")
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                zip(controls, original).contains { control, frame in
                    abs(control.frame.midX - frame.midX) > 2 || abs(control.frame.midY - frame.midY) > 2 ||
                    abs(control.frame.width - frame.width) > 2 || abs(control.frame.height - frame.height) > 2
                }
            }, object: nil)
            moved.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 2), .completed,
                           "Camera controls keep their device-relative bounds when the phone turns")
        }
        app.buttons["camera.latest"].tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        let libraryRotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        libraryRotated.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [libraryRotated], timeout: 2), .completed,
                       "Ordinary-phone library retains its portrait policy after camera dismissal")
    }

    @MainActor private func duoFinderBounds(_ grip: XCUIElement) -> CGRect? {
        guard let value = grip.value as? String else { return nil }
        let values = value.split(separator: ",").compactMap { Double($0) }
        guard values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    @MainActor private func assertDuoGrip(_ app: XCUIApplication, splitFinder: Bool? = nil, bottom: Bool = false,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let shutter = app.buttons["camera.shutter"], gallery = app.buttons["camera.latest"]
        let film = app.buttons["camera.film"], options = app.buttons["camera.options"]
        let grip = app.otherElements[bottom ? "camera.bottom-grip" : "camera.side-grip"]
        for control in [shutter, gallery, film, options, grip] {
            XCTAssertTrue(control.waitForExistence(timeout: 5), file: file, line: line)
        }
        let geometry = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.duoFinderBounds(grip) != nil
        }, object: nil)
        guard XCTWaiter.wait(for: [geometry], timeout: 4) == .completed,
              let finder = duoFinderBounds(grip) else {
            XCTFail("The empty simulator finder must still report layout bounds", file: file, line: line)
            return
        }
        let b = shutter.frame
        let snapshot = XCTAttachment(screenshot: app.screenshot())
        snapshot.name = "Duo capture grip"
        snapshot.lifetime = .keepAlways
        add(snapshot)
        print("Duo grip: finder=\(finder) bank=\(grip.frame) shutter=\(b) gallery=\(gallery.frame) film=\(film.frame) options=\(options.frame)")
        let isSplit = splitFinder ?? app.descendants(matching: .any)["camera.landscape-film-wheel"].exists
        if isSplit {
            XCTAssertEqual(finder.width / app.frame.width, 0.52, accuracy: 0.04, file: file, line: line)
            XCTAssertGreaterThan(finder.minX, app.frame.minX + app.frame.width * 0.43, file: file, line: line)
        } else {
            // A Duo scene can omit its uneven safe-area margins.
            XCTAssertLessThanOrEqual(finder.width, app.frame.width + 2, file: file, line: line)
            XCTAssertGreaterThanOrEqual(finder.width, app.frame.width * 0.75, file: file, line: line)
        }
        XCTAssertTrue(finder.insetBy(dx: -2, dy: -2).contains(b), file: file, line: line)
        XCTAssertEqual(b.width, 68, accuracy: 2, file: file, line: line)
        XCTAssertEqual(b.height, 68, accuracy: 2, file: file, line: line)
        if bottom {
            XCTAssertGreaterThan(b.midY, finder.midY, file: file, line: line)
            XCTAssertLessThan(finder.maxY - b.midY, 100, file: file, line: line)
            XCTAssertLessThan(gallery.frame.midX, b.midX, file: file, line: line)
            XCTAssertGreaterThan(film.frame.midX, b.midX, file: file, line: line)
            XCTAssertGreaterThan(options.frame.midX, film.frame.midX, file: file, line: line)
            XCTAssertEqual(options.frame.midY, b.midY, accuracy: 3, file: file, line: line)
            XCTAssertEqual(film.frame.midY, b.midY, accuracy: 3, file: file, line: line)
            XCTAssertGreaterThanOrEqual(options.frame.minX - film.frame.maxX, 7, file: file, line: line)
        } else {
            XCTAssertGreaterThan(b.midX, app.frame.midX + app.frame.width * 0.12, file: file, line: line)
            XCTAssertEqual(b.midY, finder.midY, accuracy: isSplit ? 18 : 3, file: file, line: line)
            // The one quarter-turn maps folded leading to bottom, trailing to top.
            XCTAssertGreaterThan(gallery.frame.midY, b.midY, file: file, line: line)
            XCTAssertLessThan(film.frame.midY, b.midY, file: file, line: line)
            XCTAssertLessThan(options.frame.midY, film.frame.midY, file: file, line: line)
            XCTAssertEqual(options.frame.midX, b.midX, accuracy: 3, file: file, line: line)
            XCTAssertEqual(film.frame.midX, b.midX, accuracy: 3, file: file, line: line)
            XCTAssertGreaterThanOrEqual(film.frame.minY - options.frame.maxY, 7, file: file, line: line)
        }
        for button in [gallery, film, options] {
            XCTAssertEqual(button.frame.width, 44, accuracy: 2, file: file, line: line)
            XCTAssertEqual(button.frame.height, 44, accuracy: 2, file: file, line: line)
        }
        for button in [gallery, shutter, film, options] {
            XCTAssertTrue(grip.frame.insetBy(dx: -2, dy: -2).contains(button.frame), file: file, line: line)
        }
        for id in ["camera.flip", "camera.portrait"] where app.buttons[id].exists {
            XCTAssertGreaterThanOrEqual(app.buttons[id].frame.minX, grip.frame.minX - 2, file: file, line: line)
            XCTAssertEqual(app.buttons[id].frame.width, 44, accuracy: 2, file: file, line: line)
            XCTAssertEqual(app.buttons[id].frame.height, 44, accuracy: 2, file: file, line: line)
        }
    }

    @MainActor func testDuoUnfoldedShutterGroupAtFinderBottom() {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               "--camera-layout-check", "--camera-duo-layout-check"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = orientation
            assertDuoGrip(app, bottom: true)
            app.buttons["camera.options"].tap()
            let flash = app.buttons["camera.flash"]
            XCTAssertTrue(flash.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["camera.shutter"].isHittable)
            app.buttons["camera.quick.close"].tap()
            XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 4))
        }
    }

    @MainActor func testDuoWaistCameraControlLayout() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               "--camera-layout-check", "--camera-waist-layout-check"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        assertDuoGrip(app)
        let lower = duoFinderBounds(app.otherElements["camera.side-grip"]) ?? .null
        XCTAssertGreaterThan(lower.minY, app.frame.height * 0.45)
        for id in ["camera.back", "camera.options", "camera.latest", "camera.shutter", "camera.film"] {
            let item = app.buttons[id]
            XCTAssertTrue(item.exists)
            XCTAssertGreaterThanOrEqual(item.frame.minY, lower.minY - 2)
        }
        app.buttons["camera.options"].tap()
        let closeSheet = app.buttons["camera.quick.close"]
        XCTAssertTrue(closeSheet.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(closeSheet.frame.minY, lower.minY - 2)
        XCTAssertLessThanOrEqual(closeSheet.frame.maxY, lower.maxY + 2)
        XCTAssertFalse(app.buttons["camera.shutter"].isHittable)
        XCTAssertTrue(app.buttons["camera.flash"].exists)
        closeSheet.tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 4))
        let centerFilm = app.buttons["camera.waist-film.0"]
        let backFilm = app.buttons["camera.waist-film.-1"]
        let wheel = app.descendants(matching: .any)["camera.waist-film-wheel"]
        for tile in [backFilm, centerFilm] {
            XCTAssertTrue(tile.waitForExistence(timeout: 5))
            XCTAssertLessThan(tile.frame.maxY, lower.minY, "Film stack stays above the hinge")
        }
        let before = plainWalletFilmName(centerFilm.label)
        swipeWallet(wheel: wheel, front: centerFilm)
        assertWalletSelection(wheel: wheel, front: centerFilm, differentFrom: before)

        let previous = plainWalletFilmName(centerFilm.label)
        let railTap = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: centerFilm.frame.midX - app.frame.minX, dy: centerFilm.frame.midY - app.frame.minY)
        )
        let close = app.buttons["camera.film-picker-close"]
        app.buttons["camera.film"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["camera.shutter"].isHittable, "The modal owns hits, not the camera underneath")
        railTap.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 4), .completed,
                       "An upper-panel tap closes the picker without interacting with the film rail")
        XCTAssertEqual(wheel.value as? String, previous)
        // Open the catalogue without first waiting for this swipe to settle.
        // Its choice must remain selected when the previous coast ends.
        swipeWallet(wheel: wheel, front: centerFilm)
        app.buttons["camera.film"].tap()
        let choices = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@",
            "camera.film-choice.", "camera.film-picker-stock."
        ))
        let grid = app.scrollViews["camera.film-picker-grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        let beforeScroll = choices.allElementsBoundByIndex.filter(\.isHittable).map(\.identifier)
        grid.swipeUp()
        XCTAssertTrue(close.isHittable, "The picker stays open when the grid scrolls")
        XCTAssertNotEqual(choices.allElementsBoundByIndex.filter(\.isHittable).map(\.identifier), beforeScroll)
        guard let choice = choices.allElementsBoundByIndex.first(where: { $0.isHittable && $0.label != previous }) else {
            XCTFail("The lower film picker did not reveal another stock")
            return
        }
        let requested = choice.label.replacingOccurrences(of: " (Fotufilm)", with: "")
        choice.tap()
        let synchronized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            centerFilm.exists && self.plainWalletFilmName(centerFilm.label) == requested && (wheel.value as? String) == requested
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [synchronized], timeout: 5), .completed)
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = "Tabletop film wheel after scrolling and lower-picker selection"
        photo.lifetime = .keepAlways
        add(photo)
        XCTAssertTrue(app.buttons["camera.shutter"].exists)
        XCTAssertFalse(app.switches["camera.waist-outer-print"].exists)
    }

    private nonisolated func plainWalletFilmName(_ label: String) -> String {
        label.replacingOccurrences(of: ", Fotufilm", with: "")
    }

    @MainActor private func swipeWallet(wheel: XCUIElement, front: XCUIElement) {
        let startY = front.frame.midY
        let direction: CGFloat = startY - wheel.frame.minY >= wheel.frame.maxY - startY ? -1 : 1
        let start = front.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let finish = start.withOffset(CGVector(dx: 0, dy: direction * wheel.frame.height * 0.32))
        start.press(forDuration: 0.05, thenDragTo: finish)
    }

    @MainActor private func assertWalletSelection(wheel: XCUIElement, front: XCUIElement, differentFrom before: String) {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard front.exists else { return false }
            let name = self.plainWalletFilmName(front.label)
            return name != before && (wheel.value as? String) == name
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
    }

    @MainActor func testDuoLandscapeWalletSelectsWithoutMovingFinder() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               "--camera-layout-check", "--camera-duo-layout-check"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        let wheel = app.descendants(matching: .any)["camera.landscape-film-wheel"]
        let front = app.buttons["camera.landscape-film.0"]
        let grip = app.otherElements["camera.bottom-grip"]
        let shutter = app.buttons["camera.shutter"]
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height && app.frame.width >= 540 && self.duoFinderBounds(grip) != nil
        }, object: nil)
        guard XCTWaiter.wait(for: [landscape], timeout: 8) == .completed else {
            throw XCTSkip("The simulator did not provide an unfolded landscape camera viewport")
        }
        XCTAssertTrue(wheel.waitForExistence(timeout: 8))
        XCTAssertTrue(front.exists)
        assertDuoGrip(app, splitFinder: true, bottom: true)
        guard let finder = duoFinderBounds(grip) else { return XCTFail("Missing right finder bounds") }
        XCTAssertLessThanOrEqual(wheel.frame.maxX, finder.minX)
        XCTAssertGreaterThan(front.frame.width, wheel.frame.width * 0.65)
        let shutterFrame = shutter.frame
        let before = plainWalletFilmName(front.label)
        swipeWallet(wheel: wheel, front: front)
        assertWalletSelection(wheel: wheel, front: front, differentFrom: before)
        XCTAssertEqual(duoFinderBounds(grip), finder)
        XCTAssertEqual(shutter.frame, shutterFrame)
        XCUIDevice.shared.orientation = .portrait
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: wheel)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
    }

    @MainActor func testPhoneCameraFilmPickerFollowsHoldingDirectionWithPortraitScene() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("iPhone only") }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        defer { app.terminate() }
        for angle in [-90, 90, 0] {
            if app.state != .notRunning { app.terminate() }
            app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                                   "--camera-layout-check", "--camera-picker-test-angle=\(angle)"]
            app.launch()
            let camera = app.buttons["library.camera"]
            XCTAssertTrue(camera.waitForExistence(timeout: 12)); camera.tap()
            let film = app.buttons["camera.film"]
            XCTAssertTrue(film.waitForExistence(timeout: 8)); film.tap()
            let title = app.staticTexts["camera.film-picker-title"]
            let close = app.buttons["camera.film-picker-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 6))
            XCTAssertTrue(close.isHittable)
            XCTAssertTrue(app.textFields["camera.film-picker-search"].isHittable)
            XCTAssertFalse(app.buttons["camera.shutter"].isHittable)
            if angle < 0 {
                XCTAssertGreaterThan(title.frame.midY, close.frame.midY)
                XCTAssertEqual(title.frame.midX, close.frame.midX, accuracy: 12)
            } else if angle > 0 {
                XCTAssertLessThan(title.frame.midY, close.frame.midY)
                XCTAssertEqual(title.frame.midX, close.frame.midX, accuracy: 12)
            } else {
                XCTAssertLessThan(title.frame.midX, close.frame.midX)
                XCTAssertEqual(title.frame.midY, close.frame.midY, accuracy: 12)
            }
            close.tap()
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 6), .completed)
        }
    }

    @MainActor func testTabletCameraFilmPickerStaysUpright() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Run on an iPad simulator") }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check"]
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }

        let title = app.staticTexts["camera.film-picker-title"]
        let close = app.buttons["camera.film-picker-close"]
        func verifyPicker() {
            XCTAssertTrue(title.waitForExistence(timeout: 6))
            XCTAssertTrue(close.isHittable)
            XCTAssertLessThan(title.frame.midX, close.frame.midX)
            XCTAssertEqual(title.frame.midY, close.frame.midY, accuracy: 12,
                           "In scene coordinates the title and close button are on the same row")
            XCTAssertFalse(app.buttons["camera.shutter"].isHittable)
            XCTAssertTrue(app.textFields["camera.film-picker-search"].isHittable)
        }

        for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .portrait] {
            if app.state != .notRunning { app.terminate() }
            XCUIDevice.shared.orientation = orientation
            app.launch()
            let camera = app.buttons["library.camera"]
            XCTAssertTrue(camera.waitForExistence(timeout: 12)); camera.tap()
            let film = app.buttons["camera.film"]
            XCTAssertTrue(film.waitForExistence(timeout: 8))
            film.tap()
            verifyPicker()
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = "ipad-camera-film-picker-\(orientation.rawValue)"
            evidence.lifetime = .keepAlways
            add(evidence)
            if orientation == .landscapeLeft {
                XCUIDevice.shared.orientation = .landscapeRight
                verifyPicker()
            }
            close.tap()
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 6), .completed)
        }
    }

    @MainActor func testTabletCameraCanvasAndWorkspaceRotation() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Run on an iPad simulator") }
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--camera-layout-check", "-mobile.camera.previewMode", "approximate"]
        app.launch()
        defer { app.terminate() }
        let camera = app.buttons["library.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15)); camera.tap()
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 10))
        let diameter = shutter.frame.width
        var hostTurns = Set<Int>()
        func verifyCanvas() throws {
            let canvas = app.otherElements["camera.canvas"]
            XCTAssertTrue(canvas.exists)
            let turn = try XCTUnwrap(Int(canvas.value as? String ?? ""))
            hostTurns.insert(turn)
            let frame = app.frame, button = shutter.frame
            XCTAssertEqual(button.width, diameter, accuracy: 2)
            XCTAssertEqual(button.height, diameter, accuracy: 2)
            // Assert device-relative layout using the actual host coordinates.
            // The OS may keep a host direction when the physical device turns.
            switch turn {
            case -90:
                XCTAssertGreaterThan(button.midX, frame.width * 0.7)
                XCTAssertGreaterThan(button.midY, frame.height * 0.3)
                XCTAssertLessThan(button.midY, frame.height * 0.7)
            case 90:
                XCTAssertLessThan(button.midX, frame.width * 0.3)
                XCTAssertGreaterThan(button.midY, frame.height * 0.3)
                XCTAssertLessThan(button.midY, frame.height * 0.7)
            case 180, -180: XCTAssertLessThan(button.midY, frame.height * 0.3)
            default: XCTAssertGreaterThan(button.midY, frame.height * 0.6)
            }
            XCTAssertTrue(app.buttons["camera.film"].exists)
            XCTAssertFalse(app.buttons["camera.diffusion"].exists)
            app.buttons["camera.options"].tap()
            let flash = app.buttons["camera.flash"], aspect = app.buttons["camera.outputAspect"]
            XCTAssertTrue(flash.waitForExistence(timeout: 4) && aspect.exists)
            XCTAssertEqual(flash.frame.midY, aspect.frame.midY, accuracy: 4)
            XCTAssertFalse(shutter.isHittable)
            app.buttons["camera.quick.close"].tap()
        }
        for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            try verifyCanvas()
        }
        app.buttons["camera.latest"].tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        // Enter from each landscape workspace as well. This exercises both
        // host directions even on systems that suppress in-camera 180° turns.
        for orientation in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = orientation
            camera.tap()
            XCTAssertTrue(shutter.waitForExistence(timeout: 5))
            try verifyCanvas()
            app.buttons["camera.latest"].tap()
            XCTAssertTrue(camera.waitForExistence(timeout: 5))
        }
        let evidence = XCTAttachment(string: "Observed camera host quarter turns: \(hostTurns.sorted())")
        evidence.lifetime = .keepAlways; add(evidence)
        XCUIDevice.shared.orientation = .landscapeLeft
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed,
                       "iPad library recovers its existing landscape behaviour after camera dismissal")
    }

    @MainActor func testOrdinaryPhoneFilmEntrySwipesAndOpensInPlaceGrid() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures"]
        app.launch()
        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(app.frame.height, app.frame.width, "Ordinary phone launches in portrait even while held sideways")
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        XCTAssertTrue(app.images["editor.canvas"].waitForExistence(timeout: 15))
        app.processStage("film").tap()
        let entry = app.buttons["editor.change-film"]
        let grid = app.scrollViews["editor.film-picker-grid"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        let original = entry.label
        let deck = XCTAttachment(screenshot: app.screenshot())
        deck.name = "Standard iPhone film cover flow"; deck.lifetime = .keepAlways; add(deck)
        let from = entry.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.33))
        let to = entry.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.33))
        from.press(forDuration: 0.05, thenDragTo: to)
        XCTAssertNotEqual(entry.label, original, "A horizontal swipe selects an adjacent film")
        XCTAssertFalse(grid.exists, "Swiping must not open the picker")
        to.press(forDuration: 0.05, thenDragTo: from)
        XCTAssertEqual(entry.label, original)
        let upper = entry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.19))
        let lower = entry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.49))
        upper.press(forDuration: 0.05, thenDragTo: lower)
        XCTAssertEqual(entry.label, original, "Vertical scrolling must not switch films")
        XCTAssertFalse(grid.exists)
        entry.tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["editor.canvas"].exists, "The grid replaces the existing inspector body")
        XCTAssertFalse(app.buttons["editor.film-picker-close"].exists, "No additional picker window")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.film-picker-stock."))
        let visible = cards.allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertTrue(visible.count >= 2)
        XCTAssertGreaterThan(Set(visible.map { Int($0.frame.midX.rounded()) }).count, 1, "The chooser uses multiple columns")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Standard iPhone inline film grid"; capture.lifetime = .keepAlways; add(capture)
        let search = app.textFields["editor.film-picker-search"]
        search.tap(); search.typeText("Gold 200")
        let gold = app.buttons["editor.film-picker-stock.kodak_gold_200"]
        XCTAssertTrue(gold.waitForExistence(timeout: 3)); gold.tap()
        XCTAssertTrue(grid.exists, "Keep the grid open for comparing live previews")
        XCTAssertTrue(gold.isSelected)
        app.buttons["editor.material-done"].tap()
        XCTAssertTrue(entry.label.contains("Gold 200"))
        // The special first card is part of the same geometry as the stock cards.
        entry.tap()
        let firstStock = app.buttons["editor.film-picker-stock.fujifilm_provia_100f"]
        XCTAssertTrue(firstStock.waitForExistence(timeout: 5)); firstStock.tap()
        app.buttons["editor.material-done"].tap()
        to.press(forDuration: 0.05, thenDragTo: from)
        XCTAssertTrue(entry.label.contains("不套用胶片色彩"), entry.label)
        XCTAssertFalse(grid.exists)
        let colourOff = XCTAttachment(screenshot: app.screenshot())
        colourOff.name = "Film deck on No Film Colour"; colourOff.lifetime = .keepAlways; add(colourOff)
        from.press(forDuration: 0.05, thenDragTo: to)
        XCTAssertTrue(entry.label.contains("Provia 100F"), entry.label)

        entry.tap()
        app.textFields["editor.film-picker-search"].tap()
        app.textFields["editor.film-picker-search"].typeText("Gold 200")
        XCTAssertTrue(gold.waitForExistence(timeout: 5)); gold.tap()
        app.buttons["editor.material-done"].tap()

        app.processStage("print").tap()
        let paperEntry = app.buttons["editor.change-paper"]
        let paperGrid = app.scrollViews["materials.paper-grid"]
        XCTAssertTrue(paperEntry.waitForExistence(timeout: 5))
        let originalPaper = paperEntry.label
        XCTAssertTrue(originalPaper.contains("Portra Endura"), "Switching to Gold restores its declared paper")
        let paperFrom = paperEntry.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.33))
        let paperTo = paperEntry.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.33))
        paperTo.press(forDuration: 0.05, thenDragTo: paperFrom)
        XCTAssertNotEqual(paperEntry.label, originalPaper)
        XCTAssertFalse(paperGrid.exists)
        paperEntry.tap()
        XCTAssertTrue(paperGrid.waitForExistence(timeout: 5))
        let papers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "materials.stock."))
        let visiblePapers = papers.allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertGreaterThan(Set(visiblePapers.map { Int($0.frame.midX.rounded()) }).count, 1)
        XCTAssertFalse(app.buttons["materials.stock.digital-intermediate"].exists,
                       "Process routes are not material cards")
        app.buttons["editor.material-done"].tap()
        let method = app.buttons["editor.darkroom.method"]
        XCTAssertTrue(method.waitForExistence(timeout: 5))
        method.tap()
        app.buttons["数字冲扫（实验）"].firstMatch.tap()
        XCTAssertFalse(paperEntry.isEnabled)
        XCTAssertTrue(paperEntry.label.contains("不使用相纸"), paperEntry.label)
        let paperOff = XCTAttachment(screenshot: app.screenshot())
        paperOff.name = "Paper deck on No Print Profile"; paperOff.lifetime = .keepAlways; add(paperOff)
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertGreaterThan(app.frame.height, app.frame.width, "Editing remains portrait")
        let pixels = try XCTUnwrap(UIImage(data: XCUIScreen.main.screenshot().pngRepresentation))
        XCTAssertGreaterThan(pixels.size.height, pixels.size.width)
        app.terminate()
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    @MainActor func testFilmDamageInspector() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        for language in ["simplifiedChinese", "english"] {
            let chinese = language == "simplifiedChinese"
            app.launchArguments = ["--ipad-chrome-regression", "--parameter-label-regression", "--film-damage-inspector-ui",
                                   "-mobile.language", language]
            app.launch()
            defer { app.terminate() }
            let stage = app.processStage("output")
            XCTAssertTrue(stage.waitForExistence(timeout: 15)); stage.tap()
            let panel = app.descendants(matching: .any).matching(identifier: "editor.parameters").firstMatch
            XCTAssertTrue(panel.waitForExistence(timeout: 4))
            let handle = app.descendants(matching: .any).matching(identifier: "editor.panel-resize").firstMatch
            if UIDevice.current.userInterfaceIdiom == .phone && handle.isHittable {
                let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: -350)))
            }
            let dust = app.buttons["filmDamageDust"]
            let scratches = app.buttons["filmDamageScratches"]
            let clean = app.buttons["filmDamageCleanliness"]
            let direction = app.buttons["filmDamageTransport"]
            let regenerate = app.buttons["filmDamageRegenerate"]
            let heading = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                chinese ? "胶片瑕疵" : "Film Damage", chinese ? "实验" : "Experimental")).firstMatch
            func reveal(_ element: XCUIElement) {
                for _ in 0..<6 {
                    if element.isHittable { return }
                    panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.76))
                        .press(forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36)))
                }
            }
            func capture(_ name: String) {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "Film damage - " + language + " - " + name
                shot.lifetime = .keepAlways; add(shot)
            }
            reveal(dust)
            XCTAssertTrue(dust.isHittable)
            XCTAssertTrue(heading.exists, "Experimental belongs on the whole heading")
            XCTAssertEqual(dust.value as? String, chinese ? "已关闭" : "Off")
            XCTAssertFalse(clean.exists); XCTAssertFalse(direction.exists)
            XCTAssertFalse(regenerate.isEnabled)
            capture("off")
            dust.tap()
            XCTAssertTrue(clean.waitForExistence(timeout: 3)); XCTAssertFalse(direction.exists)
            XCTAssertEqual(dust.value as? String, chinese ? "已开启" : "On")
            reveal(clean); clean.tap()
            let more = app.buttons[chinese ? "保留更多痕迹" : "More Traces"]
            XCTAssertTrue(more.waitForExistence(timeout: 3)); more.tap()
            reveal(scratches); scratches.tap()
            XCTAssertTrue(direction.waitForExistence(timeout: 3))
            reveal(direction); direction.tap()
            let vertical = app.buttons[chinese ? "纵向" : "Vertical"]
            XCTAssertTrue(vertical.waitForExistence(timeout: 3)); vertical.tap()
            XCTAssertEqual(clean.frame.minX, direction.frame.minX, accuracy: 1)
            XCTAssertEqual(clean.frame.maxX, direction.frame.maxX, accuracy: 1)
            XCTAssertLessThan(dust.frame.minY, clean.frame.minY)
            XCTAssertLessThan(clean.frame.minY, scratches.frame.minY)
            XCTAssertLessThan(scratches.frame.minY, direction.frame.minY)
            reveal(regenerate); XCTAssertTrue(regenerate.isHittable && regenerate.isEnabled)
            capture("on")
            regenerate.tap()
            scratches.tap()
            XCTAssertTrue(direction.waitForNonExistence(timeout: 3))
            XCTAssertTrue(clean.exists && regenerate.isEnabled)
            dust.tap()
            XCTAssertTrue(clean.waitForNonExistence(timeout: 3))
            XCTAssertFalse(regenerate.isEnabled)
            app.terminate()
        }
    }
#endif

    @MainActor func testCaptureCompactPhoneDocumentation() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--documentation-captures"]
        app.launch()
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Documentation - " + name; shot.lifetime = .keepAlways; add(shot)
        }
        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15)); photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        let canvas = app.images["editor.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["editor.library"].exists)
        canvas.tap()
        let panel = app.descendants(matching: .any).matching(identifier: "editor.parameters").firstMatch
        app.processStage("output").tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "扫描")
        let handle = app.descendants(matching: .any).matching(identifier: "editor.panel-resize").firstMatch
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: -350)))
        capture("portrait-panel")
        app.buttons["editor.panel-collapse"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        canvas.pinch(withScale: 2, velocity: 1)
        capture("portrait-canvas")
        app.processStage("film").tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "胶片")
        app.buttons["editor.change-film"].tap()
        XCTAssertTrue(app.scrollViews["editor.film-picker-grid"].waitForExistence(timeout: 3))
        capture("portrait-materials")
        app.buttons["editor.material-done"].tap()
        app.buttons["editor.panel-collapse"].tap()
        app.buttons["editor.export"].tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "导出成片")
        let naming = app.buttons["export.naming.original"]
        for _ in 0..<8 { if naming.isHittable { break }; panel.swipeUp() }
        XCTAssertTrue(naming.isHittable)
        capture("portrait-export-naming")
        app.buttons["editor.menu"].tap()
        XCTAssertFalse(app.buttons["设置"].exists)
        XCTAssertFalse(app.buttons["关于 Silverphase"].exists)
        app.tap()
        app.buttons["editor.library"].tap()
        let backFromDetail = app.buttons["photo-detail.back"]
        XCTAssertTrue(backFromDetail.waitForExistence(timeout: 6))
        backFromDetail.tap()
        let libraryMenu = app.buttons["library.menu"]
        XCTAssertTrue(libraryMenu.waitForExistence(timeout: 6)); libraryMenu.tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        let storage = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "应用内图库")).firstMatch
        for _ in 0..<5 { if storage.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(storage.isHittable)
        capture("portrait-settings")
        app.terminate()
    }

    @MainActor func testCompactPhonePanelFloatsOverStableCanvas() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--compact-editor-ui-regression"]
        app.launch()
        let tabs = app.descendants(matching: .any).matching(identifier: "editor.compact-tabs").firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 15))
        let canvas = app.descendants(matching: .any).matching(identifier: "editor.canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(canvas.frame.width, app.frame.width * 0.95, "Portrait canvas must not reserve a side toolbar column")
        XCTAssertLessThanOrEqual(canvas.frame.minY, app.frame.minY + 2)
        XCTAssertGreaterThanOrEqual(canvas.frame.maxY, app.frame.maxY - 2)
        XCTAssertFalse(app.navigationBars.staticTexts["预处理"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "editor.photo-info").firstMatch.exists)
        canvas.pinch(withScale: 2, velocity: 1)
        let fit = try XCTUnwrap(canvas.value as? String)
        XCTAssertTrue(fit.contains("pixels:"))
        XCTAssertFalse(app.staticTexts["无法读取图像"].exists)
        XCTAssertFalse(app.buttons["editor.material-summary"].exists)
        XCTAssertFalse(app.buttons["editor.undo"].exists)
        XCTAssertTrue(app.buttons["editor.export"].exists)
        XCTAssertTrue(app.buttons["editor.menu"].exists)
        for stage in ["camera", "film", "development", "print", "output", "geometry", "filmEdge"] {
            let button = app.processStage(stage)
            XCTAssertTrue(button.isHittable, "All seven process destinations must be reachable")
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            button.tap()
            XCTAssertEqual(canvas.value as? String, fit, "Switching process must preserve the photo's fit and transform")
        }
        let tabsFrame = tabs.frame
        let firstStage = app.processStage("camera")
        let lastStage = app.processStage("filmEdge")
        let firstFrame = firstStage.frame
        firstStage.press(forDuration: 0.1, thenDragTo: lastStage)
        XCTAssertEqual(tabs.frame, tabsFrame, "Dragging selects a segment without moving the whole bar")
        XCTAssertEqual(app.processStage("camera").frame, firstFrame)
        XCTAssertTrue(lastStage.isSelected, "Native glass drag selection remains available")
        app.processStage("camera").tap()
        let panel = app.descendants(matching: .any).matching(identifier: "editor.parameters").firstMatch
        let originalHeight = panel.frame.height
        let handle = app.descendants(matching: .any).matching(identifier: "editor.panel-resize").firstMatch
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -350)))
        XCTAssertGreaterThan(panel.frame.height, originalHeight)
        XCTAssertLessThanOrEqual(panel.frame.height, 520.5)
        XCTAssertEqual(canvas.value as? String, fit, "Expanding a floating panel cannot shrink the photograph")
        let expanded = XCTAttachment(screenshot: app.screenshot()); expanded.name = "Compact phone expanded panel"; expanded.lifetime = .keepAlways; add(expanded)
        app.buttons["editor.panel-collapse"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        XCTAssertEqual(canvas.value as? String, fit, "Collapsing the panel cannot resize the photograph")
        let collapsed = XCTAttachment(screenshot: app.screenshot()); collapsed.name = "Compact phone collapsed panel"; collapsed.lifetime = .keepAlways; add(collapsed)
        app.processStage("film").tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "胶片")
        XCTAssertFalse(app.buttons["editor.material-toggle"].exists)
        app.buttons["editor.change-film"].tap()
        XCTAssertTrue(app.scrollViews["editor.film-picker-grid"].waitForExistence(timeout: 3))
        app.buttons["editor.material-done"].tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "胶片")
        XCTAssertEqual(canvas.value as? String, fit)
        app.buttons["editor.export"].tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "导出成片")
        XCTAssertEqual(canvas.value as? String, fit)
        app.terminate()
    }

    @MainActor func testSelectedProcessReopensPanelAndLeavesExport() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--compact-editor-ui-regression"]
        app.launch()
        defer { app.terminate() }
        let camera = app.processStage("camera")
        XCTAssertTrue(camera.waitForExistence(timeout: 15))
        camera.tap()
        let panel = app.descendants(matching: .any).matching(identifier: "editor.parameters").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        app.buttons["editor.panel-collapse"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        XCTAssertTrue(camera.isSelected)
        camera.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 3), "Tapping the selected process must reopen its panel")
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "预处理")
        app.buttons["editor.export"].tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "导出成片")
        XCTAssertTrue(camera.isSelected)
        camera.tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "预处理",
                       "Tapping the selected process must leave export")
    }

    @MainActor func testFoldedDuoKeepsNativeSideNavigation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--compact-editor-ui-regression"]
        app.launch()
        let camera = app.buttons["预处理"]
        XCTAssertTrue(camera.waitForExistence(timeout: 15))
        let panel = app.descendants(matching: .any).matching(identifier: "editor.parameters").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "editor.compact-tabs").firstMatch.exists)
        XCTAssertGreaterThan(camera.frame.midX, panel.frame.maxX)
        app.terminate()
    }

    @MainActor func testDuoReturnIsAtTopLeading() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        app.launch()
        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        let back = app.buttons["editor.library"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertLessThan(back.frame.midX, app.frame.midX)
        XCTAssertLessThan(back.frame.maxY, app.frame.height * 0.25)
        defer { XCUIDevice.shared.orientation = .portrait }
        let info = app.descendants(matching: .any).matching(identifier: "editor.photo-info").firstMatch
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                info.exists && info.frame.minY >= back.frame.maxY + 8 && info.frame.minY <= back.frame.maxY + 32 && !info.frame.intersects(back.frame)
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
            XCTAssertFalse(app.navigationBars.staticTexts["预处理"].exists)
            XCTAssertFalse(info.label.contains("来源"))
            XCTAssertFalse(info.label.contains("96"))
            let orientationShot = XCTAttachment(screenshot: app.screenshot())
            orientationShot.name = "Status below return - " + String(orientation.rawValue)
            orientationShot.lifetime = .keepAlways; add(orientationShot)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Duo top leading return"; shot.lifetime = .keepAlways; add(shot)
        back.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        app.terminate()
    }

    @MainActor func testDarkroomMethodOnEligibleNegative() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        let language = ProcessInfo.processInfo.environment["DARKROOM_LANGUAGE"] ?? "english"
        app.launchArguments += ["-mobile.language", language]
        app.launch()
        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 20)); photo.tap()
        let edit = app.buttons["photo-detail.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12)); edit.tap()
        let tab = app.processStage("print")
        XCTAssertTrue(tab.waitForExistence(timeout: 20)); tab.tap()
        if ProcessInfo.processInfo.environment["DARKROOM_LANDSCAPE"] == "1" {
            XCUIDevice.shared.orientation = .landscapeLeft
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 8), .completed, "Do not mistake a rotated device for an actual wide app window")
        }
        let method = app.buttons["editor.darkroom.method"]
        XCTAssertTrue(method.waitForExistence(timeout: 10))
        if !method.isHittable {
            let panel = app.descendants(matching: .any)["editor.parameters"].firstMatch
            for _ in 0..<3 where !method.isHittable { panel.swipeUp() }
        }
        XCTAssertTrue(method.isHittable)
        let options = [
            "english": ["Optical Print", "Digital Scan (Beta)", "Direct Film Scan"],
            "simplifiedChinese": ["光学印放", "数字冲扫（实验）", "胶片直扫"],
            "traditionalChinese": ["光學印放", "數位沖掃（實驗）", "膠片直掃"],
            "german": ["Optischer Abzug", "Digitalscan (Beta)", "Film direkt scannen"],
        ]
        let titles = try XCTUnwrap(options[language], "Add localized expectations for this test language")
        XCTAssertEqual(method.value as? String, titles[0], "Optical Print remains the initial method")
        // Select all three, including a return to optical. No Lab configuration.
        for title in [titles[1], titles[2], titles[0]] {
            method.tap()
            let option = app.buttons[title].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            option.tap()
            XCTAssertEqual(method.value as? String, title)
        }
    }

    @MainActor func testDarkroomPaperFollowsSelectedMethod() throws {
        try checkDarkroomPaper(pasteMethod: false)
    }

    @MainActor func testMethodOnlyGalleryPasteRestoresTargetPaperAfterFilmScroll() throws {
        try checkDarkroomPaper(pasteMethod: true)
    }

    @MainActor private func checkDarkroomPaper(pasteMethod: Bool) throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               pasteMethod ? "--paper-method-paste-fixture" : "--paper-route-fixture",
                               "-mobile.language", "english"]
        app.launch(); defer { app.terminate() }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 18))
        let photo = pasteMethod ? app.buttons["library.photo.目标 A"] : source
        if pasteMethod {
            source.press(forDuration: 1)
            let copy = app.buttons["Copy edits"].firstMatch
            XCTAssertTrue(copy.waitForExistence(timeout: 8)); copy.tap()
            let clear = app.buttons["Clear"]
            XCTAssertTrue(clear.waitForExistence(timeout: 8)); clear.tap()
            let confirm = app.buttons["clipboard.confirm-copy"]
            XCTAssertFalse(confirm.isEnabled)
            app.buttons["clipboard.expand.print"].tap()
            let methodLeaf = app.buttons["clipboard.item.method"]
            let sheet = app.collectionViews.firstMatch
            for _ in 0..<7 where !methodLeaf.isHittable { sheet.swipeUp() }
            XCTAssertTrue(methodLeaf.isHittable); methodLeaf.tap()
            XCTAssertTrue(confirm.isEnabled); confirm.tap()
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
            XCTAssertTrue(photo.waitForExistence(timeout: 8)); photo.press(forDuration: 1)
            let paste = app.buttons["Paste edits"].firstMatch
            XCTAssertTrue(paste.waitForExistence(timeout: 8)); XCTAssertTrue(paste.isEnabled); paste.tap()
            XCTAssertTrue(paste.waitForNonExistence(timeout: 5))
        }
        photo.tap()
        let edit = app.buttons["photo-detail.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12)); edit.tap()
        let darkroom = app.processStage("print")
        XCTAssertTrue(darkroom.waitForExistence(timeout: 18)); darkroom.tap()

        let entry = app.buttons["editor.change-paper"]
        let browser = app.descendants(matching: .any)["editor.material-browser"].firstMatch
        let toggle = app.buttons["editor.material-toggle"]
        let paper = app.buttons["materials.stock.kodak_portra_endura"]
        let method = app.buttons["editor.darkroom.method"]
        XCTAssertTrue(method.waitForExistence(timeout: 10))
        if ProcessInfo.processInfo.environment["PAPER_WIDE"] == "1" {
            XCUIDevice.shared.orientation = .landscapeLeft
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 8), .completed, "Landscape proof needs a genuinely wide viewport")
        }
        let ordinaryPhone = entry.exists
        let compactDuo = !ordinaryPhone && toggle.exists
        let initialLabel = ordinaryPhone ? entry.label : ""
        func checkOpticalPaper() {
            if ordinaryPhone {
                XCTAssertTrue(entry.exists && entry.isEnabled)
                if !pasteMethod { XCTAssertEqual(entry.label, initialLabel) }
                XCTAssertTrue(entry.label.contains("Portra"))
                XCTAssertFalse(browser.exists, "Returning must not forcibly open the compact grid")
            } else if compactDuo {
                XCTAssertTrue(toggle.exists && toggle.isEnabled)
                XCTAssertFalse(browser.exists, "Returning must not forcibly open the compact Duo picker")
            } else {
                XCTAssertTrue(browser.waitForExistence(timeout: 4))
                let shelf = browser.scrollViews["materials.stock-scroll"].firstMatch
                XCTAssertTrue(shelf.exists)
                // A full-app accessibility snapshot can take several seconds
                // on Duo. Do not spend one shared deadline on four IPC queries.
                let card = shelf.buttons["materials.stock.kodak_portra_endura"].firstMatch
                XCTAssertTrue(card.waitForExistence(timeout: 10), "The row must contain the target paper, not just a header")
                XCTAssertTrue(card.wait(for: \.isHittable, toEqual: true, timeout: 8))
                XCTAssertGreaterThan(shelf.frame.intersection(card.frame).width, 24)
                XCTAssertEqual(card.value as? String, "Selected")
            }
        }
        func select(_ name: String) {
            if !method.isHittable {
                let panel = app.descendants(matching: .any)["editor.parameters"].firstMatch
                for _ in 0..<3 where !method.isHittable { panel.swipeUp() }
            }
            XCTAssertTrue(method.isHittable); method.tap()
            let item = app.buttons[name].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 4))
            item.tap()
            XCTAssertEqual(method.value as? String, name)
        }
        let film = app.processStage("film")
        func returnFromFilm(deepScroll: Bool = false) {
            film.tap()
            if deepScroll && !ordinaryPhone && !compactDuo {
                let shelf = browser.scrollViews["materials.stock-scroll"].firstMatch
                if shelf.waitForExistence(timeout: 4) {
                    for _ in 0..<5 { shelf.swipeLeft(velocity: .fast) }
                }
            }
            darkroom.tap()
            XCTAssertTrue(method.waitForExistence(timeout: 6))
        }
        if pasteMethod {
            XCTAssertEqual(method.value as? String, "Digital Scan (Beta)")
            XCTAssertFalse(browser.exists); XCTAssertFalse(toggle.exists)
            if ordinaryPhone { XCTAssertTrue(entry.exists && !entry.isEnabled) }
            returnFromFilm(deepScroll: true)
            XCTAssertEqual(method.value as? String, "Digital Scan (Beta)")
            XCTAssertFalse(browser.exists)
            select("Optical Print")
            checkOpticalPaper()
            if ordinaryPhone { entry.tap() } else if compactDuo { toggle.tap() }
            XCTAssertTrue(paper.waitForExistence(timeout: 10))
            XCTAssertEqual(paper.value as? String, "Selected")
            XCTAssertEqual(paper.label, "Kodak Professional Portra Endura, Paper")
            XCTAssertTrue(paper.isHittable)
            let screen = XCTAttachment(screenshot: app.screenshot())
            screen.name = "Material parity · Optical paper card"
            screen.lifetime = .keepAlways; add(screen)
            paper.tap()
            return
        }
        let modes = ["Digital Scan (Beta)", "Direct Film Scan", "Digital Scan (Beta)", "Direct Film Scan"]
        for (index, mode) in modes.enumerated() {
            returnFromFilm(deepScroll: index.isMultiple(of: 2))
            checkOpticalPaper()
            if index == 0 {
                let screen = XCTAttachment(screenshot: app.screenshot()); screen.name = "Visible Optical papers after Film"
                screen.lifetime = .keepAlways; add(screen)
            }
            select(mode)
            returnFromFilm()
            XCTAssertEqual(method.value as? String, mode)
            XCTAssertTrue(browser.waitForNonExistence(timeout: 4))
            XCTAssertFalse(toggle.exists)
            if ordinaryPhone {
                XCTAssertTrue(entry.exists)
                XCTAssertFalse(entry.isEnabled, "The compact entry must not react to taps or gestures")
            }
            if index < 2 {
                let screen = XCTAttachment(screenshot: app.screenshot()); screen.name = mode + " without paper picker"
                screen.lifetime = .keepAlways; add(screen)
            }
            select("Optical Print")
            checkOpticalPaper()
        }
        if ordinaryPhone || compactDuo {
            if ordinaryPhone { entry.tap() } else { toggle.tap() }
            XCTAssertTrue(browser.waitForExistence(timeout: 4), "Optical must restore the existing paper entry")
            XCTAssertTrue(paper.waitForExistence(timeout: 5))
            XCTAssertEqual(paper.value as? String, "Selected")
        }
    }

    @MainActor func testCameraPrepAndHiddenSimulationSizeInEditor() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }

        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        XCTAssertTrue(app.images["editor.canvas"].waitForExistence(timeout: 15))
        let film = app.processStage("film")
        XCTAssertTrue(film.waitForExistence(timeout: 15))
        film.tap()
        let panel = app.descendants(matching: .any)["editor.parameters"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let handle = app.descendants(matching: .any)["editor.panel-resize"].firstMatch
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: -350)))
        XCTAssertFalse(app.buttons["editor.simulation-size"].exists)

        app.processStage("camera").tap()
        let scroll = panel.scrollViews.firstMatch
        let readout = app.buttons["Enter Prep Exposure · EV"]
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.7))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
        for _ in 0..<6 where !readout.isHittable {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(readout.isHittable, app.debugDescription)
        readout.tap()
        let entryAlert = app.alerts["Enter Prep Exposure · EV"]
        XCTAssertTrue(entryAlert.waitForExistence(timeout: 5))
        let exposure = entryAlert.textFields.firstMatch
        let prior = exposure.value as? String ?? ""
        exposure.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: prior.count) + "0.50")
        entryAlert.buttons["OK"].tap()
        let ruler = app.descendants(matching: .any)["ruler.Prep Exposure · EV"].firstMatch
        XCTAssertEqual(ruler.value as? String, "0.50")
        XCTAssertFalse(app.buttons["Match Camera Preview Brightness"].exists, "Rendered photos cannot match an embedded RAW preview")
    }

    @MainActor func testRestoreOriginalSimulationSizeForExistingEdit() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture",
                               "--legacy-simulation-fixture", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }

        let photo = app.buttons["library.photo.目标 A"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        XCTAssertTrue(app.images["editor.canvas"].waitForExistence(timeout: 15))
        app.processStage("film").tap()
        XCTAssertFalse(app.buttons["editor.simulation-size"].exists)
        let menu = app.buttons["Process actions"]
        menu.tap()
        let restore = app.buttons["Restore Original Simulation Size"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        menu.tap()
        XCTAssertTrue(app.buttons["Reset This Stage"].waitForExistence(timeout: 5))
        XCTAssertFalse(restore.exists)
    }

    @MainActor func testAboutShowsLayerlightWithoutScrolling() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--about-ui", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }

        let menu = app.buttons["library.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        app.buttons["About Silverphase"].tap()
        let promo = app.descendants(matching: .any)["related-app.layerlight"].firstMatch
        XCTAssertTrue(promo.waitForExistence(timeout: 5))
        XCTAssertTrue(promo.isHittable)
        XCTAssertTrue(app.frame.contains(promo.frame))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "About first screen"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["What’s New"].tap()
        let release = app.navigationBars["What’s New in 1.3.0"]
        XCTAssertTrue(release.waitForExistence(timeout: 5))
        release.buttons.firstMatch.tap()
        app.buttons["Open-source Licences & Credits"].tap()
        XCTAssertTrue(app.staticTexts["Silverphase-GPL-3.0.txt"].waitForExistence(timeout: 5))
    }

    @MainActor func testAboutCanCopyTheCurrentMaterialFingerprint() {
        let app = XCUIApplication()
        app.launchArguments = ["--about-ui", "-mobile.language", "english"]
        app.launch()
        defer { app.terminate() }

        let menu = app.buttons["library.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        app.buttons["About Silverphase"].tap()
        let copy = app.buttons["about.copy-material-fingerprint"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        if !copy.isHittable { app.swipeUp() }
        copy.tap()
        XCTAssertTrue(app.staticTexts["about.material-fingerprint-copied"].waitForExistence(timeout: 5))
    }

    @MainActor func testLibraryNativeToolbarLayout() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad {
            let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.width > app.frame.height }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
        }
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["原图缩略图"].exists)
        XCTAssertFalse(app.staticTexts["编辑预览"].exists)
        XCTAssertFalse(app.staticTexts["来源"].exists, "Filenames belong in photo information")
        XCTAssertFalse(app.buttons["星级"].exists)
        XCTAssertFalse(app.buttons["旗标"].exists)
        app.buttons["library.menu"].tap()
        app.buttons["旗标"].tap()
        app.buttons["保留"].tap()
        XCTAssertFalse(source.exists)
        app.buttons["library.menu"].tap()
        app.buttons["清除筛选"].tap()
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        app.buttons["library.select"].tap()
        let all = app.buttons["library.select-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["library.edit-selected"].exists)
        let controls = XCTAttachment(screenshot: app.screenshot())
        controls.name = "Selection controls before select all"; controls.lifetime = .keepAlways; add(controls)
        all.tap()
        XCTAssertEqual(source.value as? String, "已选择")
        XCTAssertTrue(app.buttons["library.edit-selected"].isEnabled)
        XCTAssertTrue(app.buttons["library.export-selected"].isEnabled)
        XCTAssertFalse(app.buttons["星级"].exists)
        XCTAssertFalse(app.buttons["旗标"].exists)
        XCTAssertEqual(all.label, "清空选择")
        XCTAssertTrue(all.isHittable)
        for id in ["library.edit-selected", "library.export-selected", "library.selection-menu"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.isHittable, "Selected-photo action must be directly reachable: " + id)
            if abs(button.frame.midX - all.frame.midX) < button.frame.width / 2 {
                XCTAssertGreaterThan(button.frame.midY, all.frame.maxY, "Batch actions follow selection controls in the side rail")
            } else {
                XCTAssertGreaterThan(button.frame.midY, source.frame.maxY, "Batch actions belong below the photo grid")
            }
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Native gallery toolbar"; attachment.lifetime = .keepAlways; add(attachment)
        all.tap()
        XCTAssertEqual(source.value as? String, "未选择")
        XCTAssertFalse(app.buttons["library.export-selected"].exists)
        app.terminate()
    }

    @MainActor func testOriginalRatioGalleryScrollAndEntry() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "-mobile.library.squareThumbnails", "NO", "-mobile.library.newestFirst", "NO"]
        app.launch()
        defer { app.terminate() }
        let grid = app.descendants(matching: .any).matching(identifier: "library.native-grid").firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 20))
        let first = app.buttons["library.photo.Frame 000"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.isHittable)
        let scrollOptions = XCTMeasureOptions()
        scrollOptions.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: scrollOptions) {
            grid.swipeUp(velocity: .fast)
            grid.swipeDown(velocity: .fast)
        }
        grid.swipeUp(velocity: .fast)
        grid.swipeUp(velocity: .fast)
        XCTAssertFalse(first.isHittable, "A fast swipe must move the native gallery past its first tile")
        let visible = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo.Frame ")).allElementsBoundByIndex
        guard let tile = visible.first(where: { $0.isHittable }) else { return XCTFail("No reusable photo cell is hittable") }
        tile.tap()
        XCTAssertTrue(app.buttons["photo-detail.info"].waitForExistence(timeout: 10))
    }

    @MainActor func testOrdinaryPhoneLibraryHeadingBesideImport() throws {
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        guard UIDevice.current.userInterfaceIdiom == .phone, !model.isEmpty, model != "iPhone19,4" else {
            throw XCTSkip("Requires an ordinary non-foldable iPhone simulator.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "-mobile.library.newestFirst", "NO", "-mobile.language", "simplifiedChinese"]
        app.launch()
        defer { app.terminate() }
        let grid = app.collectionViews["library.native-grid"]
        let plus = app.buttons["library.import"]
        let title = app.staticTexts["library.brand"]
        let date = app.staticTexts["library.visible-date"]
        let menu = app.buttons["library.menu"]
        XCTAssertTrue(grid.waitForExistence(timeout: 20))
        XCTAssertTrue(title.waitForExistence(timeout: 5) && date.waitForExistence(timeout: 5))
        XCTAssertTrue(plus.isHittable && menu.isHittable)
        XCTAssertGreaterThanOrEqual(title.frame.minX, plus.frame.maxX - 1)
        XCTAssertLessThan(title.frame.midY, date.frame.midY)
        XCTAssertLessThanOrEqual(date.frame.maxY, plus.frame.maxY + 6)
        XCTAssertLessThan(date.frame.maxX, menu.frame.minX)
        XCTAssertGreaterThanOrEqual(app.buttons["library.photo.Frame 000"].frame.minY, date.frame.maxY)
        let initial = date.label
        grid.swipeUp(velocity: .fast)
        grid.swipeUp(velocity: .fast)
        XCTAssertNotEqual(date.label, initial)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Inline library title and date"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["library.select"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
        XCTAssertFalse(date.exists)
        app.buttons["library.select"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4) && date.exists)
    }

    @MainActor func testOriginalRatioGalleryEdgesAndLiveDate() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "-mobile.library.squareThumbnails", "NO", "-mobile.library.newestFirst", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let grid = app.descendants(matching: .any).matching(identifier: "library.native-grid").firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 20))
        let heading = app.staticTexts["library.brand"]
        let visibleDate = app.staticTexts["library.visible-date"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, "Silverphase")
        XCTAssertTrue(visibleDate.waitForExistence(timeout: 5))
        let initialDate = visibleDate.label
        XCTAssertFalse(initialDate.isEmpty)
        XCTAssertEqual(grid.frame.minY, app.frame.minY, accuracy: 2, "Grid extends behind the system top edge")
        XCTAssertEqual(grid.frame.maxY, app.frame.maxY, accuracy: 2, "Grid extends behind the bottom safe area")
        XCTAssertNotEqual(initialDate, "Date unknown")
        let first = app.buttons["library.photo.Frame 000"]
        XCTAssertTrue(first.isHittable)
        XCTAssertGreaterThanOrEqual(first.frame.minY, visibleDate.frame.maxY,
                                    "At rest the first row is not underneath the heading")
        grid.swipeUp(velocity: .fast)
        grid.swipeUp(velocity: .fast)
        XCTAssertNotEqual(visibleDate.label, initialDate)
        XCTAssertTrue(heading.exists)
        let buttons = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo.Frame "))
            .allElementsBoundByIndex.filter(\.isHittable).map(\.frame)
        // Accessibility may extend the tappable area of a short tile, which
        // makes accessibility-frame intersections unsuitable for visual gaps.
        // Read the painted gaps between the synthetic colored tile centers.
        let columns = Set(buttons.map { Int($0.midX.rounded()) }).sorted()
        let screenshot = app.screenshot()
        let scrolledHeader = XCTAttachment(screenshot: screenshot)
        scrolledHeader.name = "Native scroll edge and updated gallery date"
        scrolledHeader.lifetime = .keepAlways
        add(scrolledHeader)
        assertGalleryPaintedGaps(screenshot.image, in: app.frame, columns: columns,
                                 top: visibleDate.frame.maxY + 20, bottom: grid.frame.maxY - 42)
    }

    private func assertGalleryPaintedGaps(_ image: UIImage, in app: CGRect, columns: [Int], top: CGFloat,
                                         bottom: CGFloat, exact: Bool = false, expectBadges: Bool = false,
                                         occlusion: CGRect = .null) {
        guard let cgImage = image.cgImage else { return XCTFail("Gallery screenshot has no pixel data") }
        let width = cgImage.width, height = cgImage.height
        let scaleX = CGFloat(width) / app.width, scaleY = CGFloat(height) / app.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let painted = rgba.withUnsafeMutableBytes { storage -> Bool in
            guard let ctx = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard painted else { return XCTFail("Couldn't read gallery screenshot") }
        // A floating control paints over the raster on compact phones. Never
        // classify its coloured pixels as photo pixels or its glyph as a gap.
        func lastSampleRow(in column: Int) -> Int {
            let x = CGFloat(column)
            let crossesButton = !occlusion.isNull && x >= occlusion.minX && x <= occlusion.maxX
            let limit = crossesButton ? min(bottom, occlusion.minY) : bottom
            return min(height, Int((limit - app.minY) * scaleY))
        }
        if expectBadges {
            // A hosted button's accessibility frame is not its painted
            // rect (particularly near the lower safe area). Use the solid
            // raster itself as the coordinate reference for the badge.
            func channels(_ x: Int, _ y: Int) -> (Int, Int, Int) {
                guard (0..<width).contains(x), (0..<height).contains(y) else { return (0, 0, 0) }
                let i = (y * width + x) * 4
                return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
            }
            func color(_ x: Int, _ y: Int) -> Bool {
                let (r, g, b) = channels(x, y)
                return max(r, g, b) - min(r, g, b) > 22
            }
            var checked = 0
            let first = max(0, Int((top - app.minY) * scaleY))
            for col in columns {
                let last = lastSampleRow(in: col)
                guard first < last else { continue }
                let center = Int((CGFloat(col) - app.minX) * scaleX)
                var runStart: Int?
                for y in first..<last {
                    if color(center, y) {
                        if runStart == nil { runStart = y }
                        continue
                    }
                    guard let start = runStart else { continue }
                    runStart = nil
                    guard start > first, y - start > Int(48 * scaleY) else { continue }
                    let mid = (start + y) / 2
                    var left = center
                    while left > 0, color(left - 1, mid) { left -= 1 }
                    guard center - left > Int(24 * scaleX) else { continue }
                    let testX = left + Int(18 * scaleX)
                    let (r, g, b) = channels(center, start + Int(11 * scaleY))
                    func isPill(_ x: Int, _ row: Int) -> Bool {
                        let (a, b0, c) = channels(x, row)
                        return Double(a + b0 + c) < Double(r + g + b) * 0.60
                    }
                    let painted = (start + Int(2 * scaleY)..<start + Int(14 * scaleY)).first { isPill(testX, $0) }
                    guard let painted else { XCTFail("No RAW badge at full raster top"); continue }
                    XCTAssertEqual(CGFloat(painted - start) / scaleY, 4, accuracy: 1.2)
                    let row = start + Int(12 * scaleY)
                    let edge = (left + Int(2 * scaleX)..<left + Int(13 * scaleX)).first { isPill($0, row) }
                    guard let edge else { XCTFail("No RAW badge at full raster left"); continue }
                    XCTAssertEqual(CGFloat(edge - left) / scaleX, 4, accuracy: 1.4)
                    checked += 1
                }
            }
            XCTAssertGreaterThanOrEqual(checked, 3, "Measured RAW badges relative to actual raster edges")
        }
        var gaps = 0
        for column in columns {
            let x = Int((CGFloat(column) - app.minX) * scaleX)
            guard x >= 0, x < width else { continue }
            var previousTile = false
            var gapStart: Int?
            let first = max(0, Int((top - app.minY) * scaleY)), last = lastSampleRow(in: column)
            guard first < last else { continue }
            for y in first..<last {
                let i = (y * width + x) * 4
                let r = Int(rgba[i]), g = Int(rgba[i + 1]), b = Int(rgba[i + 2])
                let isTile = max(r, g, b) - min(r, g, b) > 22
                if isTile {
                    if let start = gapStart {
                        let size = CGFloat(y - start) / scaleY
                        // The fitted raster can add padding inside the tile,
                        // but it must not draw into the planned gap.
                        XCTAssertGreaterThanOrEqual(size, 3, "Raster does not intrude into the tile gap")
                        if exact { XCTAssertEqual(size, 4, accuracy: 1.2, "The raster fills the native tile without padding") }
                        if abs(size - 4) <= 1.2 { gaps += 1 }
                    }
                    gapStart = nil
                } else if previousTile { gapStart = y }
                previousTile = isTile
            }
        }
        XCTAssertGreaterThanOrEqual(gaps, 3, "Check rendered gaps across the recycled grid")
    }

    @MainActor func testVisibleGalleryPreviewRefreshesAfterRAWPreferenceChange() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "--gallery-rendering-pref-fixture", "-mobile.library.squareThumbnails", "NO",
                               "-mobile.library.newestFirst", "NO", "-mobile.language", "english",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let tile = app.buttons["library.photo.Frame 000"]
        let menu = app.buttons["library.menu"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        XCTAssertTrue(tile.isHittable)
        let originalFrame = tile.frame

        func centerRed() -> UInt8? {
            guard let cg = app.screenshot().image.cgImage else { return nil }
            let x = (originalFrame.midX - app.frame.minX) * CGFloat(cg.width) / app.frame.width
            let y = (originalFrame.midY - app.frame.minY) * CGFloat(cg.height) / app.frame.height
            guard let pixel = cg.cropping(to: CGRect(x: x.rounded(.down), y: y.rounded(.down), width: 1, height: 1)) else { return nil }
            var rgb = [UInt8](repeating: 0, count: 4)
            return rgb.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return bytes[0]
            }
        }
        func waitForRed(_ valid: @escaping (UInt8) -> Bool) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                centerRed().map(valid) ?? false
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed)
        }
        waitForRed { (5..<95).contains($0) }
        menu.tap()
        app.buttons["Settings"].tap()
        let sharp = app.switches["settings.rendering.rawDecodeSharpening"]
        for _ in 0..<4 {
            if sharp.isHittable && sharp.frame.midY < app.frame.maxY - 90 { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(sharp.isHittable)
        XCTAssertEqual(sharp.value as? String, "0")
        // SwiftUI exposes the whole row as a switch, but the label does not toggle it.
        sharp.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: sharp)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        app.buttons["settings.close"].tap()
        XCTAssertTrue(tile.isHittable)
        XCTAssertEqual(tile.frame, originalFrame, "No scrolling or relayout to rebind a visible cell")
        waitForRed { $0 > 115 }

        menu.tap()
        app.buttons["Settings"].tap()
        let contrast = app.switches["settings.rendering.rawDecodeLocalContrast"]
        for _ in 0..<4 {
            if contrast.isHittable && contrast.frame.midY < app.frame.maxY - 90 { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertEqual(contrast.value as? String, "0")
        contrast.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let contrastOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: contrast)
        XCTAssertEqual(XCTWaiter.wait(for: [contrastOn], timeout: 5), .completed)
        XCTAssertEqual(sharp.value as? String, "1")
        app.buttons["settings.close"].tap()
        waitForRed { (5..<95).contains($0) }
    }

    @MainActor func testGalleryDisplaysSeparateMarkBadges() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "--gallery-mark-badge-fixture", "-mobile.library.squareThumbnails", "YES",
                               "-mobile.library.thumbnailSize", "小", "-mobile.library.newestFirst", "NO"]
        app.launch()
        defer { app.terminate() }
        let grid = app.collectionViews["library.native-grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 20))
        for index in 0..<16 {
            let id = String(format: "library.photo.Frame %03d", index)
            let cell = grid.cells.containing(.button, identifier: id).firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 5))
            // Check the two rails on the real screenshot, inside the plates'
            // blank padding and above/below glyph ink.
            let screenshot = cell.screenshot()
            let cg = try XCTUnwrap(screenshot.image.cgImage)
            let w = cg.width, h = cg.height, scale = CGFloat(w) / cell.frame.width
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            try pixels.withUnsafeMutableBytes { data in
                let ctx = try XCTUnwrap(CGContext(data: data.baseAddress, width: w, height: h, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            func luminance(_ x: Int, _ y: Int) -> Int {
                let i = (y * w + x) * 4
                return Int(pixels[i]) + Int(pixels[i+1]) + Int(pixels[i+2])
            }
            let base = luminance(w / 2, h / 2)
            XCTAssertGreaterThan(base, 110, "Solid-color thumbnail must actually have loaded")
            func plates(at row: Int) -> [Range<Int>] {
                var runs: [Range<Int>] = []
                var start: Int?
                for x in 0...w {
                    if x < w && luminance(x, row) < base / 2 {
                        if start == nil { start = x }
                    } else if let left = start {
                        if x - left > Int(4 * scale) { runs.append(left..<x) }
                        start = nil
                    }
                }
                return runs
            }
            let upper = plates(at: Int(5.5 * scale))
            let lower = plates(at: h - Int(5.5 * scale))
            XCTAssertEqual(upper.count, index & 1, "Format top-left: frame \(index)")
            XCTAssertEqual(lower.count, (index >> 1).nonzeroBitCount, "Rating, flag and key bottom-left: frame \(index)")
            for runs in [upper, lower] {
                for pair in zip(runs, runs.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(CGFloat(pair.1.lowerBound - pair.0.upperBound) / scale, 2)
                }
                if let left = runs.first?.lowerBound { XCTAssertGreaterThanOrEqual(CGFloat(left) / scale, 3) }
                if let right = runs.last?.upperBound { XCTAssertGreaterThanOrEqual(CGFloat(w - right) / scale, 3) }
            }
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Gallery corner marks — smallest square tiles"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testGalleryRasterEdgesAreStableWithDifferentPreviewAspect() {
        for square in ["NO", "YES"] {
            let app = XCUIApplication()
            app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                                   "--gallery-raster-mismatch", "--gallery-raw-badge-fixture", "-mobile.library.squareThumbnails", square,
                                   "-mobile.library.newestFirst", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            defer { app.terminate() }
            let grid = app.collectionViews["library.native-grid"]
            let date = app.staticTexts["library.visible-date"]
            XCTAssertTrue(grid.waitForExistence(timeout: 20))
            XCTAssertTrue(date.waitForExistence(timeout: 6))
            let initialDate = date.label
            grid.swipeUp(velocity: .fast)
            grid.swipeUp(velocity: .fast)
            XCTAssertNotEqual(date.label, initialDate)
            let photos = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.photo.Frame "))
                .allElementsBoundByIndex.filter(\.isHittable)
            let columns = Set(photos.map { Int($0.frame.midX.rounded()) }).sorted()
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "Raster fills visible gallery tiles (square " + square + ")"
            attachment.lifetime = .keepAlways
            add(attachment)
            let camera = app.buttons["library.camera"]
            let frame = camera.exists ? camera.frame : CGRect.null
            let floating = frame.minY > app.frame.midY ? frame.insetBy(dx: -4, dy: -4) : .null
            assertGalleryPaintedGaps(screenshot.image, in: app.frame, columns: columns,
                                     top: date.frame.maxY + 25, bottom: grid.frame.maxY - 3, exact: true,
                                     expectBadges: true, occlusion: floating)
        }
    }

    @MainActor func testLibraryLongPressThenReturnToOffscreenDetailPhoto() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture", "--gallery-raw-badge-fixture",
                               "-mobile.library.squareThumbnails", "NO", "-mobile.library.newestFirst", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let grid = app.collectionViews["library.native-grid"]
        let first = app.buttons["library.photo.Frame 000"]
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        let startingPhotos = Set(grid.buttons.allElementsBoundByIndex.filter(\.isHittable).map(\.label))
        XCTAssertGreaterThan(startingPhotos.count, 1)

        first.press(forDuration: 0.85)
        let info = app.buttons["Photo Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 5), "Long press still opens the grid actions")
        let lifted = XCTAttachment(screenshot: app.screenshot())
        lifted.name = "Long-press lift with the complete RAW photo card"
        lifted.lifetime = .keepAlways
        add(lifted)
        info.tap()
        let done = app.buttons["photo-info.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        done.tap()
        first.tap()
        let photo = app.images["photo-detail.image"]
        let strip = app.descendants(matching: .any).matching(identifier: "photo-detail.filmstrip").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        XCTAssertEqual(photo.label, "Frame 000")
        for _ in 0..<4 {
            if !startingPhotos.contains(photo.label) { break }
            strip.swipeLeft(velocity: .fast)
        }
        let target = photo.label
        XCTAssertTrue(target.hasPrefix("Frame "))
        XCTAssertFalse(startingPhotos.contains(target), "The destination was outside the starting viewport")
        app.buttons["photo-detail.back"].tap()
        XCTAssertTrue(photo.waitForNonExistence(timeout: 8))
        let tile = app.buttons["library.photo." + target]
        let destination = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: tile)
        XCTAssertEqual(XCTWaiter.wait(for: [destination], timeout: 6), .completed)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Grid after returning to an offscreen photo"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testGalleryShapeSwitchKeepsOneScreenWideScroller() {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture", "--library-scroll-fixture",
                               "-mobile.library.newestFirst", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let grid = app.collectionViews["library.native-grid"]
        let menu = app.buttons["library.menu"]
        let day = app.staticTexts["library.visible-date"]
        XCTAssertTrue(grid.waitForExistence(timeout: 20))
        func selectShape(_ mode: String, _ label: String) {
            menu.tap()
            app.buttons["Photo shape"].tap()
            app.buttons[label].tap()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", mode), object: grid)], timeout: 8), .completed)
        }
        if grid.value as? String != "square" { selectShape("square", "Square") }
        let first = app.buttons["library.photo.Frame 000"]
        XCTAssertTrue(first.isHittable)
        XCTAssertEqual(first.frame.width, first.frame.height, accuracy: 0.6)
        let initialFrame = grid.frame
        XCTAssertEqual(initialFrame.maxX, app.frame.maxX, accuracy: 2,
                       "The native indicator is at the window edge, outside the side rail")
        let modes: [(mode: String, label: String)] = [("original", "Original ratio"), ("square", "Square"),
                                                    ("original", "Original ratio"), ("square", "Square")]
        for (mode, label) in modes {
            grid.swipeUp(velocity: .fast)
            selectShape(mode, label)
            XCTAssertTrue(grid.isHittable)
            let frame = grid.frame
            XCTAssertEqual(frame.minX, initialFrame.minX, accuracy: 0.5)
            XCTAssertEqual(frame.maxX, initialFrame.maxX, accuracy: 0.5)
            XCTAssertEqual(frame.minY, initialFrame.minY, accuracy: 0.5)
            XCTAssertEqual(frame.maxY, initialFrame.maxY, accuracy: 0.5)
            XCTAssertTrue(day.exists)
            let before = day.label
            grid.swipeUp(velocity: .fast)
            XCTAssertNotEqual(day.label, before, "Scrolling responds after a shape change")
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Shared gallery layout - " + mode
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    @MainActor func testLibrarySwipeSelection() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        app.launch()
        let source = app.buttons["library.photo.来源"]
        let first = app.buttons["library.photo.目标 A"]
        let other = app.buttons["library.photo.目标 B"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        app.buttons["library.select"].tap()
        XCTAssertEqual(app.buttons["library.select-all"].label, "全选")
        let start = source.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4))
        let end = first.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.4))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertEqual(source.value as? String, "已选择")
        XCTAssertEqual(first.value as? String, "已选择")
        XCTAssertEqual(other.value as? String, "未选择")
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertEqual(source.value as? String, "未选择")
        XCTAssertEqual(first.value as? String, "未选择")
        source.tap()
        end.press(forDuration: 0.05, thenDragTo: start)
        XCTAssertEqual(source.value as? String, "已选择", "A reverse stroke adds a range without toggling earlier selected cards")
        XCTAssertEqual(first.value as? String, "已选择")
        XCTAssertFalse(app.buttons["editor.menu"].exists, "Selection swipes must never open an editor")
        app.terminate()
    }

    @MainActor func testLibrarySelectionEditingExportAndColdRestore() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        app.launch()
        let source = app.buttons["library.photo.来源"]
        let first = app.buttons["library.photo.目标 A"]
        let second = app.buttons["library.photo.目标 B"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        app.buttons["library.select"].tap(); source.tap()
        app.buttons["library.selection-menu"].tap(); app.buttons["复制编辑项"].tap()
        XCTAssertTrue(app.buttons["clipboard.confirm-copy"].waitForExistence(timeout: 3))
        app.buttons["清除"].tap()
        app.buttons["clipboard.group.film"].tap() // The assertions below verify film exposure.
        app.buttons["clipboard.confirm-copy"].tap()
        XCTAssertTrue(app.buttons["clipboard.confirm-copy"].waitForNonExistence(timeout: 3))
        source.tap(); first.tap(); second.tap()
        app.buttons["library.selection-menu"].tap(); app.buttons["粘贴到所选 2 张"].tap()
        XCTAssertEqual(first.value as? String, "已选择")
        XCTAssertEqual(second.value as? String, "已选择")
        app.buttons["library.selection-menu"].tap()
        let rating = app.buttons["评分"]
        XCTAssertTrue(rating.waitForExistence(timeout: 3))
        rating.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let fourStars = app.buttons["4 星"]
        XCTAssertTrue(fourStars.waitForExistence(timeout: 3))
        fourStars.tap()
        let grid = XCTAttachment(screenshot: app.screenshot()); grid.name = "Persistent library selection"; grid.lifetime = .keepAlways; add(grid)
        app.buttons["library.export-selected"].tap()
        XCTAssertTrue(app.staticTexts["export.selected-count"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["export.selected-count"].label, "已选 2 张照片")
        app.buttons["library.export-done"].tap()
        app.buttons["library.edit-selected"].tap()
        XCTAssertTrue(app.buttons["editor.apply-batch"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["filmstrip.photo.目标 A"].exists)
        XCTAssertFalse(app.buttons["filmstrip.photo.来源"].exists)
        app.buttons["editor.apply-batch"].tap()
        XCTAssertTrue(app.navigationBars["批量应用编辑项"].waitForExistence(timeout: 3))
        app.buttons["取消"].tap()
        if app.buttons["editor.library"].exists { app.buttons["editor.library"].tap() }
        else { app.buttons["editor.menu"].tap(); app.buttons["editor.library"].tap() }
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.value as? String, "已选择")
        app.buttons["library.select"].tap()
        first.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        XCTAssertTrue(app.buttons["editor.menu"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["filmstrip.photo.目标 A"].exists, "Single-photo editing hides filmstrip")
        let ruler = app.openFilmExposure()
        for _ in 0..<5 { if ruler.isHittable { break }; app.otherElements["editor.parameters"].swipeUp() }
        XCTAssertEqual(ruler.value as? String, "1.00")
        app.terminate()
        app.launchArguments = ["--library-ui-regression"]
        app.launch()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        app.buttons["library.menu"].tap()
        app.buttons["星级"].tap(); app.buttons["至少 4 星"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 3)); XCTAssertTrue(second.exists); XCTAssertFalse(source.exists)
        first.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        XCTAssertTrue(app.buttons["editor.menu"].waitForExistence(timeout: 5))
        let reopenedRuler = app.openFilmExposure()
        for _ in 0..<5 { if reopenedRuler.isHittable { break }; app.otherElements["editor.parameters"].swipeUp() }
        XCTAssertEqual(reopenedRuler.value as? String, "1.00", "Pasted edit survives actual process termination")
        app.terminate()
    }

    @MainActor func testNamedEditPresetFromPhotoDetail() {
        let app = XCUIApplication()
        let fixture = ["--library-ui-regression", "--edit-preset-material-fixture", "-mobile.language", "zh-Hans"]
        app.launchArguments = fixture + ["--reset-library-fixture"]
        let isDuoSimulator = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad || isDuoSimulator
            ? .landscapeLeft : .portrait
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        app.launch()
        let source = app.buttons["library.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        source.tap()
        let more = app.buttons["photo-detail.menu"]
        let entry = app.buttons["presets.detail-open"]
        let create = app.buttons["presets.new"]
        func openPresets() {
            XCTAssertTrue(more.waitForExistence(timeout: 10))
            more.tap()
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
            XCTAssertTrue(create.waitForExistence(timeout: 8))
        }
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["复制编辑项"].tap()
        XCTAssertTrue(app.buttons["clipboard.confirm-copy"].waitForExistence(timeout: 8))
        app.buttons["清除"].tap()
        app.buttons["clipboard.expand.film"].tap()
        app.buttons["clipboard.item.filmStock"].tap()
        XCTAssertEqual(app.buttons["clipboard.group.film"].value as? String, "部分选中")
        let reference = XCTAttachment(screenshot: app.screenshot())
        reference.name = "Copy Reference — Partially Selected Film"
        reference.lifetime = .keepAlways
        add(reference)
        app.buttons["取消"].tap()
        openPresets()
        XCTAssertTrue(app.staticTexts["保存一张照片上的可复用编辑，之后就能应用到其他照片。"].waitForExistence(timeout: 5),
                      "The fixture preset domain starts empty")
        let manage = app.buttons["presets.manage"]
        let applyButton = app.buttons["presets.apply"]
        XCTAssertFalse(manage.isEnabled, "No presets to manage")
        XCTAssertFalse(applyButton.isEnabled, "No preset to apply")
        let emptyPanel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        emptyPanel.name = "Edit Presets — Empty (disabled actions)"
        emptyPanel.lifetime = .keepAlways
        add(emptyPanel)
        create.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let name = "QA " + String(UUID().uuidString.prefix(8))
        alert.textFields.firstMatch.tap()
        alert.textFields.firstMatch.typeText(name)
        alert.buttons["保存"].tap()
        let saved = app.staticTexts[name]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["presets.apply"].isEnabled)
        let row = app.buttons["presets.row"].firstMatch
        XCTAssertTrue(row.label.contains("CineStill 400D"))
        XCTAssertTrue(row.label.contains("Kodak Professional Ultra Endura"))
        XCTAssertEqual(row.value as? String, "Fotufilm")
        XCTAssertLessThan(abs(app.buttons["presets.done"].frame.maxX - app.buttons["presets.manage"].frame.maxX), 2,
                          "Completion and management use the same trailing edge")
        XCTAssertFalse(app.buttons["presets.scope"].exists)
        XCTAssertFalse(app.buttons["clipboard.expand.film"].exists)
        XCTAssertTrue(manage.isEnabled)
        let activePanel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        activePanel.name = "Edit Presets — Available (enabled actions)"
        activePanel.lifetime = .keepAlways
        add(activePanel)
        manage.tap()
        XCTAssertFalse(applyButton.isEnabled, "Cannot apply while managing")
        manage.tap()
        XCTAssertTrue(applyButton.isEnabled)

        app.terminate()
        app.launchArguments = fixture // Do not reset the isolated store on restart.
        app.launch()
        let target = app.buttons["library.photo.目标 A"]
        XCTAssertTrue(target.waitForExistence(timeout: 15))
        target.tap()
        openPresets()
        XCTAssertTrue(saved.waitForExistence(timeout: 8), "Named presets survive a process restart")
        saved.tap()
        let search = app.textFields["presets.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("no match")
        XCTAssertTrue(app.staticTexts["没有匹配的预设"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["presets.apply"].isEnabled, "Hidden presets must not be applied")
        app.buttons["presets.clear-search"].tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["presets.apply"].isEnabled, "Clearing search restores the same selected preset")
        saved.tap()
        XCTAssertTrue(row.label.contains("CineStill 400D") && row.label.contains("Kodak Professional Ultra Endura"),
                      "The card shows the saved film and paper, not the target photo's stocks")
        let apply = app.buttons["presets.apply"]
        XCTAssertTrue(apply.isEnabled)
        apply.tap()
        let undo = app.buttons["presets.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))

        create.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let ordinaryName = "QA Standard"
        alert.textFields.firstMatch.tap()
        alert.textFields.firstMatch.typeText(ordinaryName)
        alert.buttons["保存"].tap()
        let ordinary = app.buttons.matching(identifier: "presets.row").matching(NSPredicate(format: "label CONTAINS %@", ordinaryName)).firstMatch
        XCTAssertTrue(ordinary.waitForExistence(timeout: 5))
        XCTAssertTrue(ordinary.label.contains("Kodak Portra 400") || ordinary.label.contains("Kodak Professional Portra 400"))
        XCTAssertTrue(ordinary.label.contains("Kodak Professional Portra Endura"))
        XCTAssertNotEqual(ordinary.value as? String, "Fotufilm", "Ordinary film is not given a source badge")
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = "Named Edit Presets — Film Covers"
        photo.lifetime = .keepAlways
        add(photo)
    }

    @MainActor func testIPadNativeProcessPickerAndActions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--library-ui-regression", "--reset-library-fixture"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        let photo = app.buttons["library.photo.来源"]
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        photo.tap()
        XCTAssertTrue(app.buttons["photo-detail.edit"].waitForExistence(timeout: 6)); app.buttons["photo-detail.edit"].tap()
        let picker = app.descendants(matching: .any).matching(identifier: "editor.horizontal-process-picker").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 15))
        XCTAssertFalse(app.otherElements["editor.primary-navigation"].exists)
        let canvas = app.descendants(matching: .any).matching(identifier: "editor.canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let portrait = orientation == .portrait
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                portrait ? app.frame.height > app.frame.width : app.frame.width > app.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed)
            for id in ["camera", "film", "development", "print", "output", "geometry", "filmEdge"] {
                let segment = app.processStage(id)
                XCTAssertTrue(segment.isHittable, "Seven native stages remain reachable: " + id)
                XCTAssertGreaterThanOrEqual(segment.frame.width, 44)
                segment.tap()
                XCTAssertTrue(segment.isSelected)
            }
            app.processStage("camera").tap()
            canvas.pinch(withScale: 2, velocity: 1)
            let transform = try XCTUnwrap(canvas.value as? String)
            let frame = picker.frame
            app.processStage("camera").press(forDuration: 0.1, thenDragTo: app.processStage("filmEdge"))
            XCTAssertTrue(app.processStage("filmEdge").isSelected)
            XCTAssertEqual(picker.frame, frame, "Dragging changes selection without moving the dock")
            XCTAssertEqual(canvas.value as? String, transform)
            XCTAssertLessThanOrEqual(canvas.frame.minY, app.frame.minY + 2)
            XCTAssertGreaterThanOrEqual(canvas.frame.maxY, app.frame.maxY - 2)
            for id in ["editor.library", "editor.export", "editor.menu"] {
                let action = app.buttons[id]
                XCTAssertTrue(action.isHittable)
                XCTAssertLessThan(abs(action.frame.midY - picker.frame.midY), 4,
                                  "Process picker and all actions must share one native toolbar row: " + id)
                XCTAssertFalse(action.frame.intersects(picker.frame))
            }
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = portrait ? "iPad native portrait" : "iPad native landscape"
            capture.lifetime = .keepAlways; add(capture)
        }
        let menu = app.buttons["editor.menu"]
        XCTAssertTrue(menu.isHittable)
        menu.tap()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 3))
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
        app.buttons["完成"].tap()
        XCTAssertTrue(menu.isHittable)
        app.terminate()
        app.launchArguments = ["--layout-audit"]
        app.launch()
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        for id in ["camera", "film", "development", "print", "output", "geometry", "filmEdge"] {
            XCTAssertFalse(app.processStage(id).isEnabled, "Empty sessions keep process selection disabled")
        }
        app.terminate()
    }

    @MainActor func testDarkroomCopySheetOffersActualLeaves() {
        let app = XCUIApplication()
        let language = ProcessInfo.processInfo.environment["DARKROOM_LANGUAGE"] ?? "english"
        app.launchArguments = ["--clipboard-ui-regression", "-mobile.language", language]
        app.launch(); defer { app.terminate() }
        let copy = app.buttons["clipboard.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 15)); copy.tap()
        let expand = app.buttons["clipboard.expand.print"]
        XCTAssertTrue(expand.waitForExistence(timeout: 8)); expand.tap()
        let leaf = app.buttons["clipboard.item.developmentContrast"]
        let sheet = app.collectionViews.firstMatch
        for _ in 0..<7 where !leaf.isHittable { sheet.swipeUp() }
        XCTAssertTrue(leaf.isHittable)
        XCTAssertFalse(app.buttons["clipboard.group.development"].exists)
        XCTAssertFalse(app.buttons["clipboard.item.paperGrade"].exists, "Ordinary colour paper has filters instead of grades")
        let before = leaf.value as? String ?? ""
        leaf.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before), object: leaf)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 3), .completed)
        let evidence = XCTAttachment(screenshot: app.screenshot()); evidence.name = "Copy Darkroom hierarchy"; evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor func testCopyOverviewKeepsLongFilenameAndActionsOnOneLine() {
        let app = XCUIApplication()
        let name = "DSC09285_very_long_camera_original_filename_2026-11-30.DNG"
        app.launchArguments = ["--clipboard-ui-regression", "--clipboard-long-filename", "-mobile.language", "simplifiedChinese"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["filmstrip.photo." + name].waitForExistence(timeout: 10))
        app.buttons["clipboard.copy"].tap()
        let filename = app.descendants(matching: .any)["clipboard.source-name"].firstMatch
        XCTAssertTrue(filename.waitForExistence(timeout: 3))
        let all = app.buttons["全选"], clear = app.buttons["清除"]
        XCTAssertEqual(filename.label, name, "VoiceOver can still read the entire filename")
        XCTAssertTrue(all.isHittable && clear.isHittable)
        XCTAssertEqual(filename.frame.midY, all.frame.midY, accuracy: 2)
        XCTAssertEqual(all.frame.midY, clear.frame.midY, accuracy: 2)
        XCTAssertLessThanOrEqual(filename.frame.maxX, all.frame.minX)
        XCTAssertLessThan(all.frame.midX, clear.frame.midX)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Copy overview with long DNG filename"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    @MainActor func testFilmDamageCopyOptions() {
        let app = XCUIApplication()
        app.launchArguments = ["--clipboard-ui-regression"]
        app.launch()
        func scrollRows(up: Bool) {
            let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.77))
            let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.52))
            (up ? lower : upper).press(forDuration: 0.05, thenDragTo: up ? upper : lower,
                                        withVelocity: .slow, thenHoldForDuration: 0.10)
        }
        func reveal(_ element: XCUIElement, preferEarlier: Bool = false) {
            for _ in 0..<6 where !element.isHittable { scrollRows(up: !preferEarlier) }
            for _ in 0..<6 where !element.isHittable { scrollRows(up: preferEarlier) }
            XCTAssertTrue(element.isHittable)
        }
        func state(_ element: XCUIElement, preferEarlier: Bool = false) -> String? {
            // A long expanded Form virtualizes offscreen rows on Duo.
            if !element.exists { reveal(element, preferEarlier: preferEarlier) }
            return element.value as? String
        }
        func check(_ element: XCUIElement, preferEarlier: Bool = false) {
            reveal(element, preferEarlier: preferEarlier)
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        }
        func keepScreenshot(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        let copy = app.buttons["clipboard.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        copy.tap()
        let confirm = app.buttons["clipboard.confirm-copy"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        let selectAll = app.buttons["全选"], clear = app.buttons["清除"]
        clear.tap()
        XCTAssertFalse(confirm.isEnabled)
        let disclosure = app.buttons["clipboard.expand.filmDamage"]
        let group = app.buttons["clipboard.group.filmDamage"]
        let scanDisclosure = app.buttons["clipboard.expand.output"]
        let scan = app.buttons["clipboard.group.output"]
        let sharpening = app.buttons["clipboard.item.scannerSharpening"]
        let dust = app.buttons["clipboard.item.damageDust"]
        let advance = app.buttons["clipboard.item.damageAdvance"]
        reveal(scanDisclosure)
        XCTAssertFalse(disclosure.exists, "Film Damage must not be a second top-level row")
        XCTAssertFalse(group.exists)
        XCTAssertFalse(sharpening.exists)
        XCTAssertFalse(dust.exists)
        keepScreenshot("Copy groups with Scan collapsed")

        // The parent row's text and chevron disclose; only its checkbox selects.
        scanDisclosure.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.5)).tap()
        XCTAssertTrue(sharpening.waitForExistence(timeout: 3))
        reveal(disclosure)
        XCTAssertEqual(group.label, "胶片瑕疵")
        XCTAssertEqual(app.buttons.matching(identifier: "clipboard.group.filmDamage").count, 1)
        XCTAssertGreaterThan(disclosure.frame.minX, scanDisclosure.frame.minX)
        XCTAssertGreaterThan(group.frame.midY, scan.frame.midY)
        XCTAssertEqual(group.frame.maxX, scan.frame.maxX, accuracy: 1, "Use the existing checkbox column")
        XCTAssertEqual(state(scan, preferEarlier: true), "未选择")
        XCTAssertEqual(state(group, preferEarlier: true), "未选择")
        XCTAssertFalse(dust.exists)
        // Bring the whole subgroup row above the lower edge for the evidence image.
        scrollRows(up: true)
        reveal(disclosure)
        keepScreenshot("Scan expanded with Film Damage as a collapsed subgroup")

        disclosure.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.5)).tap()
        let children = [("damageDust", "灰尘与毛发"), ("damageCleanliness", "扫描洁净度"),
                        ("damageScratches", "划痕"), ("damageAdvance", "过片方向")]
        for (id, label) in children {
            let button = app.buttons["clipboard.item." + id]
            reveal(button)
            XCTAssertEqual(button.label, label)
            XCTAssertEqual(state(button), "未选择")
            XCTAssertGreaterThan(button.frame.midY, group.frame.midY)
        }
        XCTAssertFalse(app.buttons["clipboard.item.damageSeed"].exists)

        // A normal scan control and the subgroup remain independently selectable.
        check(sharpening, preferEarlier: true)
        XCTAssertEqual(state(scan, preferEarlier: true), "部分选中")
        XCTAssertEqual(state(group, preferEarlier: true), "未选择")
        check(advance)
        XCTAssertEqual(state(advance), "已选择")
        XCTAssertEqual(state(group, preferEarlier: true), "部分选中")
        XCTAssertEqual(state(scan, preferEarlier: true), "部分选中")
        XCTAssertEqual(state(sharpening, preferEarlier: true), "已选择")
        reveal(group, preferEarlier: true)
        keepScreenshot("Film Damage expanded with a single damage option selected")

        check(group, preferEarlier: true)
        XCTAssertEqual(state(group, preferEarlier: true), "已选择")
        XCTAssertEqual(state(advance), "已选择")
        XCTAssertEqual(state(scan, preferEarlier: true), "部分选中")
        check(group, preferEarlier: true)
        XCTAssertEqual(state(group, preferEarlier: true), "未选择")
        XCTAssertEqual(state(advance), "未选择")
        XCTAssertEqual(state(sharpening, preferEarlier: true), "已选择")

        check(scan, preferEarlier: true)
        XCTAssertEqual(state(scan, preferEarlier: true), "已选择")
        XCTAssertEqual(state(group, preferEarlier: true), "已选择")
        XCTAssertEqual(state(advance), "已选择")
        check(scan, preferEarlier: true)
        XCTAssertEqual(state(scan, preferEarlier: true), "未选择")
        XCTAssertEqual(state(group, preferEarlier: true), "未选择")

        reveal(scanDisclosure, preferEarlier: true)
        scanDisclosure.tap()
        XCTAssertTrue(disclosure.waitForNonExistence(timeout: 3))
        XCTAssertFalse(advance.exists)
        XCTAssertFalse(sharpening.exists)
        reveal(selectAll, preferEarlier: true)
        selectAll.tap()
        reveal(scanDisclosure)
        XCTAssertEqual(state(scan, preferEarlier: true), "已选择")
        XCTAssertFalse(disclosure.exists, "Select All must not open a disclosure")
        scanDisclosure.tap()
        reveal(disclosure)
        XCTAssertEqual(state(group, preferEarlier: true), "已选择")
        reveal(clear, preferEarlier: true)
        clear.tap()
        reveal(disclosure)
        XCTAssertEqual(state(scan, preferEarlier: true), "未选择")
        XCTAssertEqual(state(group, preferEarlier: true), "未选择")
        check(group, preferEarlier: true)
        // Duo can hide the native top toolbar while the long form is scrolled.
        reveal(confirm, preferEarlier: true)
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3))
    }
#endif

    @MainActor func testSelectiveCopyAndMultiPhotoPaste() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--clipboard-ui-regression"]
        app.launch()
        let source = app.buttons["filmstrip.photo.来源"]
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        let toolbar = XCTAttachment(screenshot: app.screenshot()); toolbar.name = "Photo toolbar icons"; toolbar.lifetime = .keepAlways; add(toolbar)
        app.buttons["clipboard.copy"].tap()
        XCTAssertTrue(app.buttons["clipboard.confirm-copy"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["clipboard.group.film"].value as? String, "已选择")
        app.buttons["清除"].tap()
        XCTAssertFalse(app.buttons["clipboard.confirm-copy"].isEnabled)
        XCTAssertEqual(app.buttons["clipboard.group.film"].value as? String, "未选择")
        let disclosure = app.buttons["clipboard.expand.film"]
        let checkbox = app.buttons["clipboard.group.film"]
        let rowMiddle = disclosure.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.5))
        let exposure = app.buttons["clipboard.item.filmExposure"]
        rowMiddle.tap()
        XCTAssertTrue(exposure.waitForExistence(timeout: 3))
        XCTAssertEqual(checkbox.value as? String, "未选择", "The middle opens the group without checking it")
        checkbox.tap()
        XCTAssertEqual(checkbox.value as? String, "已选择")
        XCTAssertTrue(exposure.exists, "The trailing checkbox does not collapse the group")
        checkbox.tap()
        XCTAssertEqual(checkbox.value as? String, "未选择")
        rowMiddle.tap()
        XCTAssertTrue(exposure.waitForNonExistence(timeout: 3))
        XCTAssertEqual(checkbox.value as? String, "未选择")
        disclosure.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertTrue(exposure.waitForExistence(timeout: 3))
        for _ in 0..<3 { if exposure.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(exposure.isHittable)
        XCTAssertEqual(exposure.label, "胶片曝光 · EV")
        let sheet = XCTAttachment(screenshot: app.screenshot())
        sheet.name = "Copy checkboxes before selection"; sheet.lifetime = .keepAlways; add(sheet)
        let leftOffset = disclosure.frame.midX - exposure.frame.midX
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: leftOffset, dy: 0)).tap()
        XCTAssertEqual(exposure.value as? String, "未选择", "Leaf text and middle are not selection targets")
        exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        XCTAssertEqual(exposure.value as? String, "已选择")
        XCTAssertEqual(app.buttons["clipboard.group.film"].value as? String, "部分选中", "A single child is not a whole-group selection")
        XCTAssertTrue(app.buttons["clipboard.confirm-copy"].isEnabled)
        let copySheet = XCTAttachment(screenshot: app.screenshot()); copySheet.name = "Copy parameter scope"; copySheet.lifetime = .keepAlways; add(copySheet)
        app.buttons["clipboard.confirm-copy"].tap()
        XCTAssertTrue(app.buttons["clipboard.confirm-copy"].waitForNonExistence(timeout: 3))
        let first = app.buttons["filmstrip.photo.目标 A"]
        let second = app.buttons["filmstrip.photo.目标 B"]
        first.press(forDuration: 1)
        let menu = XCTAttachment(screenshot: app.screenshot()); menu.name = "Photo context menu"; menu.lifetime = .keepAlways; add(menu)
        app.buttons["选择多张"].tap()
        XCTAssertEqual(first.value as? String, "已选择")
        XCTAssertEqual(second.value as? String, "未选择")
        second.tap()
        XCTAssertEqual(second.value as? String, "已选择")
        XCTAssertEqual(app.buttons["clipboard.paste-selected"].label, "粘贴到 2 张")
        let selected = XCTAttachment(screenshot: app.screenshot()); selected.name = "Multi-photo paste selection"; selected.lifetime = .keepAlways; add(selected)
        app.buttons["clipboard.paste-selected"].tap()
        XCTAssertTrue(app.buttons["clipboard.paste-selected"].exists, "Paste must not open another range sheet or exit selection")
        XCTAssertFalse(app.buttons["clipboard.confirm-copy"].exists)
        app.buttons["filmstrip.done"].tap()
        first.tap()
        let ruler = app.openFilmExposure()
        for _ in 0..<5 { if ruler.isHittable { break }; app.otherElements["editor.parameters"].swipeUp() }
        XCTAssertEqual(ruler.value as? String, "1.00")
        if app.buttons["editor.undo"].exists { app.buttons["editor.undo"].tap() }
        else { app.buttons["editor.menu"].tap(); app.buttons["撤销"].tap() }
        XCTAssertEqual(ruler.value as? String, "-1.00", "A single undo must reverse batch paste after changing preview")
        let collapse = app.buttons["editor.panel-collapse"]
        if !second.exists && collapse.exists { collapse.tap() }
        XCTAssertTrue(second.waitForExistence(timeout: 4))
        second.tap()
        let secondRuler = ruler.exists ? ruler : app.openFilmExposure()
        XCTAssertEqual(secondRuler.value as? String, "-2.00", "The same undo must also restore the second target")
        if app.buttons["editor.redo"].exists { app.buttons["editor.redo"].tap() }
        else { app.buttons["editor.menu"].tap(); app.buttons["重做"].tap() }
        XCTAssertEqual(secondRuler.value as? String, "1.00")
        if !app.buttons["filmstrip.select"].exists && collapse.exists { collapse.tap() }
        app.buttons["filmstrip.select"].tap()
        XCTAssertFalse(app.buttons["clipboard.paste-selected"].isEnabled)
        first.tap()
        XCTAssertEqual(app.buttons["clipboard.paste-selected"].label, "粘贴到 1 张")
        app.buttons["filmstrip.done"].tap()
        app.terminate()
    }

    @MainActor func testGradingStageEditsOnlyTheSelectedBandAndResetsIt() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--ipad-chrome-regression", "--parameter-label-regression", "-mobile.language", "zh-Hans"]
        app.launch()
        defer { app.terminate() }
        let stage = app.processStage("grading")
        XCTAssertTrue(stage.waitForExistence(timeout: 20))
        stage.tap()
        let orange = app.buttons["mixer.orange"], blue = app.buttons["mixer.blue"]
        let reset = app.buttons["重置此颜色"]
        let hue = app.descendants(matching: .any).matching(identifier: "ruler.色相").firstMatch
        XCTAssertTrue(orange.waitForExistence(timeout: 8))
        orange.tap()
        for _ in 0..<4 { if hue.isHittable { break }; app.otherElements["editor.parameters"].swipeUp() }
        XCTAssertTrue(hue.isHittable && hue.isEnabled)
        let baseline = try XCTUnwrap(hue.value as? String)
        let start = hue.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 55, dy: 0)))
        let edited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", baseline), object: hue)
        XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 5), .completed)
        let orangeValue = try XCTUnwrap(hue.value as? String)
        XCTAssertLessThan(try XCTUnwrap(Double(orangeValue)), try XCTUnwrap(Double(baseline)),
                          "Dragging the scale right brings lower values under the centre pointer")
        for _ in 0..<4 { if blue.isHittable { break }; app.otherElements["editor.parameters"].swipeDown() }
        blue.tap()
        XCTAssertEqual(hue.value as? String, baseline)
        orange.tap()
        XCTAssertEqual(hue.value as? String, orangeValue)
        reset.tap()
        XCTAssertEqual(hue.value as? String, baseline)
#else
        throw XCTSkip("The editable deterministic fixture is simulator-only.")
#endif
    }

    @MainActor func testMovingGradingRulerStopsAtBothLimitsAndUndoes() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--ipad-chrome-regression", "--parameter-label-regression", "-mobile.language", "zh-Hans"]
        app.launch()
        defer { app.terminate() }
        let stage = app.processStage("grading")
        XCTAssertTrue(stage.waitForExistence(timeout: 20))
        stage.tap()
        let hue = app.descendants(matching: .any).matching(identifier: "ruler.色相").firstMatch
        let panel = app.otherElements["editor.parameters"]
        for _ in 0..<4 { if hue.isHittable { break }; panel.swipeUp() }
        XCTAssertTrue(hue.isHittable)
        func read() throws -> Double { try XCTUnwrap(Double(try XCTUnwrap(hue.value as? String))) }
        func pan(_ from: CGFloat, _ to: CGFloat, _ speed: XCUIGestureVelocity) {
            let start = hue.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
            let end = hue.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: speed, thenHoldForDuration: 0)
        }
        func undo() {
            if app.buttons["editor.undo"].exists { app.buttons["editor.undo"].tap() }
            else { app.buttons["editor.menu"].tap(); app.buttons["撤销"].tap() }
        }
        let initial = try read()
        pan(0.05, 0.95, .fast)
        XCTAssertEqual(try read(), -100)
        pan(0.65, 0.45, .slow)
        XCTAssertGreaterThan(try read(), -100)
        undo(); XCTAssertEqual(try read(), -100)
        undo(); XCTAssertEqual(try read(), initial)
        pan(0.95, 0.05, .fast)
        XCTAssertEqual(try read(), 100)
        undo(); XCTAssertEqual(try read(), initial)
#else
        throw XCTSkip("The editable deterministic fixture is simulator-only.")
#endif
    }

    @MainActor func testWheelKnobDoubleTapResetsOnlyTheSelectedTintAndCanUndo() throws {
#if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["--ipad-chrome-regression", "--parameter-label-regression", "-mobile.language", "zh-Hans"]
        app.launch()
        defer { app.terminate() }
        let stage = app.processStage("grading")
        XCTAssertTrue(stage.waitForExistence(timeout: 20))
        stage.tap()
        let tool = app.segmentedControls["grading.tools"].buttons["三向色轮"]
        XCTAssertTrue(tool.waitForExistence(timeout: 5))
        tool.tap()
        let knob = app.descendants(matching: .any).matching(identifier: "grading.knob.shadows").firstMatch
        let panel = app.otherElements["editor.parameters"]
        for _ in 0..<4 { if knob.isHittable { break }; panel.swipeUp() }
        XCTAssertTrue(knob.isHittable, app.debugDescription)
        let neutral = try XCTUnwrap(knob.value as? String)
        let drag = knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        drag.press(forDuration: 0.1, thenDragTo: drag.withOffset(CGVector(dx: 35, dy: -10)))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", neutral), object: knob)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        let tinted = try XCTUnwrap(knob.value as? String)
        knob.doubleTap()
        let reset = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", neutral), object: knob)
        XCTAssertEqual(XCTWaiter.wait(for: [reset], timeout: 5), .completed)
        if app.buttons["editor.undo"].exists { app.buttons["editor.undo"].tap() }
        else { app.buttons["editor.menu"].tap(); app.buttons["撤销"].tap() }
        XCTAssertEqual(knob.value as? String, tinted, "Resetting hue and saturation is one undo step")
#else
        throw XCTSkip("The editable deterministic fixture is simulator-only.")
#endif
    }

    @MainActor func testRulerDoubleTapResetsWithoutContextMenu() throws {
        let app = XCUIApplication()
#if targetEnvironment(simulator)
        // This gesture does not need a full export or a positive process-memory
        // budget. Use the normal editor with its deterministic in-memory image.
        app.launchArguments = ["--ipad-chrome-regression", "--parameter-label-regression", "-mobile.language", "zh-Hans"]
        app.launch()
#else
        app.launchArguments = ["--smoke-test"]
        // Can attach to the smoke fixture opened by devicectl when Xcode's
        // debugger launch channel is unavailable on the paired device.
        if app.state == .notRunning { app.launch() } else { app.activate() }
#endif
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["editor.export"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed)
        app.processStage("camera").tap()
        let ruler = app.descendants(matching: .any).matching(identifier: "ruler.曝光 · EV").firstMatch
        for _ in 0..<5 { if ruler.isHittable { break }; app.otherElements["editor.parameters"].swipeUp() }
        XCTAssertTrue(ruler.isHittable && ruler.isEnabled, app.debugDescription)
        // The camera-prep baseline is camera-dependent; read it before editing.
        let baseline = try XCTUnwrap(ruler.value as? String)
        // Exercise the same physical drag and double tap as a person. Numeric
        // entry is a separate control and is not needed to seed a nonzero EV.
        let first = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        first.press(forDuration: 0.1, thenDragTo: first.withOffset(CGVector(dx: 54, dy: 0)))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", baseline), object: ruler)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        ruler.doubleTap()
        let reset = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", baseline), object: ruler)
        XCTAssertEqual(XCTWaiter.wait(for: [reset], timeout: 5), .completed, "Physical double tap failed to restore the default")
        // A subsequent edit must still reset to the default, never undo the
        // reset back to the previous edited value.
        let start = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -48, dy: 0)))
        let editedAgain = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", baseline), object: ruler)
        XCTAssertEqual(XCTWaiter.wait(for: [editedAgain], timeout: 3), .completed)
        ruler.doubleTap()
        let defaultAgain = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", baseline), object: ruler)
        XCTAssertEqual(XCTWaiter.wait(for: [defaultAgain], timeout: 5), .completed)
        ruler.press(forDuration: 0.8)
        XCTAssertFalse(app.buttons["重置曝光 · EV"].exists)
        XCTAssertFalse(app.buttons["重置场景置位"].exists)
        app.terminate()
    }
    @MainActor func testHalationMenuRefreshesAfterMaximumAmount() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-ui-regression"]
        app.launch()
        let pending = app.staticTexts["轻点照片开始印相"]
        XCTAssertTrue(pending.waitForExistence(timeout: 45))
        let canvas = app.descendants(matching: .any).matching(identifier: "editor.canvas").firstMatch
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4)).tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 6))
        app.buttons["胶片"].tap()
        let amount = app.buttons["输入光晕强度"]
        for _ in 0..<4 { if amount.isHittable { break }; app.otherElements["editor.parameters"].swipeUp() }
        XCTAssertTrue(amount.isHittable)
        amount.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        let previous = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + "4")
        app.alerts.buttons["确定"].tap()
        if app.alerts.firstMatch.exists { app.alerts.buttons["确定"].tap() }
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["处理中…"].waitForNonExistence(timeout: 20))
        let before = canvas.value as? String ?? ""
        app.buttons["胶片光晕"].tap()
        app.buttons["高"].tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before), object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 20), .completed, "Menu selection did not publish a new preview image")
        XCTAssertTrue(app.staticTexts["高"].exists)
        app.terminate()
    }
    @MainActor func testCanvasTapStageZoomAndComparison() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--interaction-ui-regression"]
        app.launch()
        let pending = app.staticTexts["轻点照片开始印相"]
        XCTAssertTrue(pending.waitForExistence(timeout: 45))
        let canvas = app.descendants(matching: .any).matching(identifier: "editor.canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4)).tap()
        XCTAssertTrue(pending.waitForNonExistence(timeout: 6), "A physical canvas tap must start the development animation")
        XCTAssertTrue(app.staticTexts["显影中…"].waitForNonExistence(timeout: 6))
        let menu = app.buttons["editor.menu"]
        menu.tap()
        app.buttons["1:1 原始像素"].tap()
        let native = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", "native;"), object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [native], timeout: 5), .completed)
        XCTAssertTrue(app.staticTexts["原始像素"].waitForExistence(timeout: 45))
        let dragStart = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4))
        dragStart.press(forDuration: 0.1, thenDragTo: dragStart.withOffset(CGVector(dx: 45, dy: 28)))
        let originalTransform = canvas.value as? String
        print("Stage controls: " + app.buttons.allElementsBoundByIndex.map { $0.identifier + ":" + $0.label }.joined(separator: " | "))
        for title in ["胶片", "显影", "彩色放大", "扫描", "预处理"] {
            app.buttons[title].tap()
            XCTAssertEqual(canvas.value as? String, originalTransform, "Stage changed the canvas transform: " + title)
        }
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4)).press(forDuration: 0.7)
        XCTAssertEqual(canvas.value as? String, originalTransform)
        XCTAssertTrue(app.staticTexts["原始像素"].waitForExistence(timeout: 2), "Comparison discarded native detail")
        canvas.pinch(withScale: 1.2, velocity: 0.5)
        let manualTransform = canvas.value as? String
        XCTAssertTrue(manualTransform?.hasPrefix("manual;") == true)
        for title in ["胶片", "预处理"] {
            app.buttons[title].tap()
            XCTAssertEqual(canvas.value as? String, manualTransform, "Stage changed the manually zoomed physical pixel scale")
        }
        app.terminate()
    }
    @MainActor func testCropHandlesAndRotationAreInteractive() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--smoke-test"]
        app.launch()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["editor.export"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 45), .completed)
        let tab = app.tabBars.firstMatch.buttons["构图"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5)); tab.tap()
        let canvas = app.descendants(matching: .any)["crop.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let original = canvas.value as? String
        let handle = app.descendants(matching: .any)["crop.handle.bottomRight"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5)); XCTAssertTrue(handle.isHittable)
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -35, dy: -30)))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", original ?? ""), object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        app.buttons["恢复完整画面"].tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", original ?? ""), object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
        app.buttons["向右旋转"].tap()
        XCTAssertNotEqual(canvas.value as? String, original)
        app.buttons["水平翻转"].tap()
        XCTAssertTrue((canvas.value as? String)?.hasSuffix(";1;1;0") == true)
        app.terminate()
    }
    @MainActor func testSideProcessAndActionsAlignToOppositeEdges() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--compact-editor-ui-regression"]
        app.launch()
        let first = app.processStage("camera")
        let last = app.processStage("filmEdge")
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        let export = app.buttons["editor.export"]
        let menu = app.buttons["editor.menu"]
        XCTAssertTrue(export.isHittable); XCTAssertTrue(menu.isHittable)
        XCTAssertLessThan(export.frame.maxY, first.frame.minY)
        XCTAssertLessThan(menu.frame.maxY, first.frame.minY)
        XCTAssertGreaterThanOrEqual(last.frame.maxY, app.frame.maxY - 44, "Process group must align to the bottom safe edge")
        XCTAssertLessThanOrEqual(last.frame.maxY, app.frame.maxY)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Duo top actions and bottom process group"; capture.lifetime = .keepAlways; add(capture)
        app.terminate()
    }

    @MainActor func testSideProcessSurvivesToolbarPressure() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--compact-editor-ui-regression", "--side-toolbar-pressure"]
        app.launch()
        // Require actual system overflow, rather than assuming that the
        // additional item consumed space or that this is a crowded layout.
        let overflow = app.buttons.matching(NSPredicate(format: "identifier CONTAINS %@", "OverflowBarButtonItem")).firstMatch
        XCTAssertTrue(overflow.waitForExistence(timeout: 15), "The test must actually trigger native toolbar overflow")
        for id in ["camera", "film", "development", "print", "output", "geometry", "filmEdge"] {
            let control = app.processStage(id)
            XCTAssertTrue(control.waitForExistence(timeout: 5))
            XCTAssertTrue(control.isHittable, "Process must remain outside overflow: " + id)
            XCTAssertGreaterThanOrEqual(control.frame.height, 43.5)
            control.tap()
            XCTAssertTrue(control.isSelected)
        }
        let photo = app.buttons["filmstrip.photo.Compact layout fixture"]
        XCTAssertTrue(photo.exists)
        XCTAssertGreaterThanOrEqual(photo.frame.maxY, app.frame.maxY - 50, "Moving the process group upward must not shorten the workspace")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Duo process selection under toolbar pressure"; capture.lifetime = .keepAlways; add(capture)
        app.terminate()
    }

    @MainActor func testImportedPhotoActivatesNativeStagesAndTracksSelection() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        for arguments in [["--layout-audit"], ["--compact-editor-ui-regression"]] {
            app.launchArguments = arguments
            app.launch()
            let menu = app.buttons["editor.menu"]
            XCTAssertTrue(menu.waitForExistence(timeout: 8))
            XCTAssertFalse(app.otherElements["editor.primary-navigation"].exists)
            if arguments.contains("--compact-editor-ui-regression") {
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["editor.export"])
                XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed)
            }
            XCTAssertFalse(app.tabBars.firstMatch.exists, "Seven stages must avoid system tab overflow")
            for (id, title) in [("camera", "预处理"), ("film", "胶片"), ("development", "显影"), ("print", "彩色放大"), ("output", "扫描"), ("geometry", "构图"), ("filmEdge", "片边")] {
                let control = app.processStage(id)
                XCTAssertTrue(control.waitForExistence(timeout: 5), "Missing native stage: " + title)
                if !arguments.contains("--compact-editor-ui-regression") {
                    XCTAssertFalse(control.isEnabled, "Empty session must keep stages disabled: " + title)
                    continue
                }
                XCTAssertTrue(control.isEnabled)
                XCTAssertTrue(control.isHittable)
                control.tap()
                let titleMatches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", title), object: app.staticTexts["inspector.title"])
                XCTAssertEqual(XCTWaiter.wait(for: [titleMatches], timeout: 3), .completed)
                XCTAssertTrue(control.isSelected, "Native segment has no selected state: " + title)
            }
            XCTAssertTrue(app.buttons["editor.export"].exists)
            XCTAssertFalse(app.buttons["editor.compare"].exists)
            menu.tap()
            XCTAssertTrue(app.buttons["从照片导入"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.buttons["从文件导入"].exists)
            app.terminate()
        }
    }

    @MainActor func testExpandedStagesAreDirectMainNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--smoke-test"]
        app.launch()
        XCTAssertGreaterThan(min(app.frame.width, app.frame.height), 600, "Run this gate on the actually opened Duo inner display")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["导出"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed)
        for stage in ["camera", "film", "development", "print", "output", "geometry"] {
            XCTAssertTrue(app.processStage(stage).exists, "Stage must be on the main editor: " + stage)
        }
        app.processStage("film").tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "胶片")
        app.processStage("development").tap()
        XCTAssertEqual(app.staticTexts["inspector.title"].label, "显影")
        app.buttons["收起面板"].tap()
        XCTAssertTrue(app.processStage("camera").isHittable)
    }

    @MainActor func testFinishedRenderSavesToPhotos() throws {
        // The test simulator grants photos-add before the suite; never change
        // privacy settings on a real phone or use a personal image as input.
        let app = XCUIApplication()
        app.launchArguments = ["--smoke-test"]
        app.launch()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["导出"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed)
        app.buttons["导出"].tap()
        let save = app.buttons["export.photos"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.staticTexts["photos.saved"].waitForExistence(timeout: 35), app.debugDescription)
        XCTAssertFalse(app.staticTexts["delivery.error"].exists)
    }

    @MainActor func testExportOffersSaveToPhotos() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--smoke-test"]
        app.launch()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["导出"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed)
        app.buttons["导出"].tap()
        XCTAssertTrue(app.buttons["export.photos"].waitForExistence(timeout: 5), app.debugDescription)
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }
    // Seed the simulator library with the app's generated Synthetic.tif using
    // simctl addmedia before this suite. Never use personal photos as fixtures.
    @MainActor func testSelectedPhotoImportsIntoEditor() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertFalse(app.buttons["导出"].isEnabled)
        app.buttons["import.menu"].tap()
        app.buttons["import.photos"].tap()
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 8), app.debugDescription)
        photo.tap()
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成", "Add", "添加"])).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3), app.debugDescription)
        add.tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["导出"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 25), .completed, app.debugDescription)
        XCTAssertFalse(app.alerts["处理未完成"].exists)
    }

    @MainActor func testPhotoMenuPresentsSystemPickerAndCanCancel() throws {
        let app = XCUIApplication()
        app.launch()
        app.buttons["import.menu"].tap()
        let action = app.buttons["import.photos"]
        XCTAssertTrue(action.waitForExistence(timeout: 3), app.debugDescription)
        action.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(app.buttons["import.menu"].waitForExistence(timeout: 3))
    }
}

private extension XCUIApplication {
    func openFilmExposure() -> XCUIElement {
        processStage("film").tap()
        let parameters = buttons["editor.material-toggle"]
        let ruler = descendants(matching: .any).matching(identifier: "ruler.胶片曝光 · EV").firstMatch
        if parameters.exists && !ruler.exists { parameters.tap() }
        return ruler
    }

    func processStage(_ id: String) -> XCUIElement {
        let button = buttons["stage." + id]
        if button.exists { return button }
        // Native segments expose their image's identifier and use its label
        // for VoiceOver. Query the containing button to exercise real tracking.
        return buttons.containing(.image, identifier: "stage." + id).firstMatch
    }
}
