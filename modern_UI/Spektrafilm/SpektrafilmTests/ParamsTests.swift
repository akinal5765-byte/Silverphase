import CoreGraphics
import XCTest

final class ParamsTests: XCTestCase {
    func testWheelsAndGlobalColourRoundTripAndBypassIndependently() throws {
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(FilmParams.default)) as? [String: Any])
        for key in ["wheels", "wheelsEnabled", "globalColour", "globalColourEnabled"] { legacy[key] = nil }
        let original = try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(original, .default)
        var edited = original
        edited.wheels = ["grade_shadows_hue": 211, "grade_shadows_saturation": 20, "grade_balance": -18]
        edited.globalColour = ["grade_vibrance": 40, "grade_saturation": -9]
        let delta = edited.delta(from: original)
        XCTAssertEqual(delta.layers, [.print])
        XCTAssertEqual(delta.delta["grade_shadows_hue"], .double(211))
        XCTAssertEqual(delta.delta.count, 5)
        XCTAssertTrue(Set(GradeControl.allKeys).isSubset(of: FilmParams.liveMutable))
        edited.wheelsEnabled = false
        XCTAssertEqual(Set(edited.delta(from: original).delta.keys), Set(GradeControl.globalKeys))
        edited.globalColourEnabled = false
        XCTAssertEqual(edited.fullDelta, original.fullDelta)
        let restored = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(edited))
        XCTAssertEqual(restored, edited)
    }

    func testResetWheelTintPreservesLightnessOtherZonesAndGlobalColour() {
        var mixed = FilmParams.default
        mixed.wheels = ["grade_midtones_hue": 210, "grade_midtones_saturation": 70, "grade_midtones_lightness": 17,
                        "grade_shadows_hue": 42, "grade_shadows_saturation": 70, "grade_balance": -11, "grade_blending": 32]
        mixed.globalColour = ["grade_vibrance": 55]
        var expected = mixed
        expected.wheels["grade_midtones_hue"] = nil
        expected.wheels["grade_midtones_saturation"] = nil
        let reset = mixed.resettingWheelTint(.midtones)
        XCTAssertEqual(expected, reset)
        XCTAssertEqual(reset.resettingWheelTint(.midtones), reset)
        XCTAssertEqual(Set(reset.delta(from: mixed).delta.keys), Set(GradeZone.midtones.tintKeys))
    }

    @MainActor func testWheelCoordinatesClampAndRetainHueAtCentre() {
        let edge = GradeWheel.coordinates(CGPoint(x: 75, y: -40), radius: 75, previousHue: 19)
        XCTAssertEqual(edge.0, 270)
        XCTAssertEqual(edge.1, 100)
        let centre = GradeWheel.coordinates(CGPoint(x: 75, y: 75), radius: 75, previousHue: 19)
        XCTAssertEqual(centre.0, 19)
        XCTAssertEqual(centre.1, 0)
    }

    func testMixerIsPrintOnlyAndBypassPreservesTheRecipe() throws {
        let encoded = try JSONEncoder().encode(FilmParams.default)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "hsl")
        legacy.removeValue(forKey: "hslEnabled")
        let old = try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertTrue(old.hslEnabled)
        XCTAssertEqual(old.hsl, [:])
        XCTAssertEqual(Set(MixerBand.allKeys).count, 24)
        var edited = old
        edited.hsl = ["hsl_orange_hue": 19, "hsl_blue_lightness": -33]
        let change = edited.delta(from: old)
        XCTAssertEqual(change.layers, [.print])
        XCTAssertEqual(change.delta, ["hsl_orange_hue": .double(19), "hsl_blue_lightness": .double(-33)])
        edited.hslEnabled = false
        XCTAssertEqual(edited.fullDelta, old.fullDelta)
        var restored = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(edited))
        XCTAssertFalse(restored.hslEnabled)
        restored.hslEnabled = true
        XCTAssertEqual(restored.delta(from: old).delta, change.delta)
    }

    func testNegativeDarkroomChoiceSurvivesReversalDetourAndSidecar() throws {
        for route in [DarkroomRoute.paper, .digital, .direct, .cineon] {
            var params = FilmParams.default
            params.darkroomRoute = route
            params.applyStockPolarity(wasPositive: false, isPositive: false)
            XCTAssertEqual(params.darkroomRoute, route)
            params.applyStockPolarity(wasPositive: false, isPositive: true)
            params.applyStockPolarity(wasPositive: true, isPositive: true)
            XCTAssertEqual(params.fullDelta["scan_film"], .bool(true))
            XCTAssertNil(params.fullDelta["directScanBeforeReversal"])
            let data = try JSONEncoder().encode(params)
            var reopened = try JSONDecoder().decode(FilmParams.self, from: data)
            reopened.applyStockPolarity(wasPositive: true, isPositive: false)
            XCTAssertEqual(reopened.darkroomRoute, route)
            XCTAssertNil(reopened.directScanBeforeReversal)
        }
        var oldReversal = FilmParams.default
        oldReversal.scanFilm = true
        oldReversal.applyStockPolarity(wasPositive: true, isPositive: false)
        XCTAssertEqual(oldReversal.darkroomRoute, .paper)
    }

    func testDigitalScanIsAnExclusivePrintStage() throws {
        var p = FilmParams.default
        let paper = p
        p.darkroomRoute = .digital
        p.digitalScan.exposure = 0.75
        XCTAssertEqual(p.fullDelta["digital_scan"], .bool(true))
        XCTAssertEqual(p.fullDelta["digital_intermediate"], .bool(false))
        XCTAssertEqual(p.fullDelta["scan_film"], .bool(false))
        XCTAssertEqual(p.delta(from: paper).layers, [.print])
        let saved = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: saved).digitalScan, p.digitalScan)
        p.filmStrength = 50
        XCTAssertTrue(p.mixesFilm)
        p.grainActive = true
        p.halationActive = true
        p.filmStrength = 0
        for key in ["digital_scan", "grain_active", "grain_sublayers_active", "halation_active"] {
            XCTAssertEqual(p.fullDelta[key], .bool(false), key)
        }
        p.filmStrength = 100
        XCTAssertEqual(p.fullDelta["grain_active"], .bool(true))
        XCTAssertEqual(p.fullDelta["halation_active"], .bool(true))
        for mode in [DarkroomRoute.cineon, .direct, .paper] {
            p.darkroomRoute = mode
            XCTAssertEqual(p.fullDelta["digital_scan"], .bool(false))
        }
        p.darkroomRoute = .digital
        XCTAssertEqual(p.digitalScan.exposure, 0.75)
    }

    func testExposureAndToneResetIndependentlyWithLegacyCompensation() throws {
        var p = FilmParams.default
        p.basicTone = BasicTone(exposure: 1.25, contrast: 10, highlights: -65)
        p.exposureCompensationEV = -0.5
        let saved = try JSONEncoder().encode(p)
        var restored = try JSONDecoder().decode(FilmParams.self, from: saved)
        XCTAssertEqual(restored.fullDelta, p.fullDelta)
        restored.basicTone.resetTone()
        XCTAssertEqual(restored.basicTone, BasicTone(exposure: 1.25))
        XCTAssertEqual(restored.exposureCompensationEV, -0.5)
        p.selectMeter(EditorMeter.manual)
        XCTAssertTrue(p.hasExposureOffset)
        p.resetExposure()
        XCTAssertFalse(p.hasExposureOffset)
        XCTAssertEqual(p.basicTone.highlights, -65)
        XCTAssertEqual(p.basicTone.contrast, 10)
        XCTAssertEqual(p.editorMeter, EditorMeter.manual)
    }

    func testDevelopmentSurvivesDarkroomRouteChanges() {
        var p = FilmParams.default
        p.developmentContrast = 1.2
        p.colorSeparation = 0.75
        for route in [DarkroomRoute.digital, .paper, .direct, .paper] {
            p.darkroomRoute = route
            XCTAssertEqual(p.fullDelta["density_curve_gamma"], .double(1.2))
            XCTAssertEqual(p.fullDelta["dir_couplers_amount"], .double(0.75))
        }
    }

    func testBasicToneRoundTripAndMeterIsolation() throws {
        var p = FilmParams.default
        p.basicTone = BasicTone(exposure: 1.25, contrast: 10, highlights: -50, shadows: 25, whites: -15, blacks: -10)
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(p)).basicTone, p.basicTone)
        let fit = CameraBrightnessMatch.renderInputs(for: p)
        for (key, value, layer) in p.wire where key.hasPrefix("basic_") {
            XCTAssertEqual(layer, .shoot)
            XCTAssertNotEqual(value, .double(0))
            XCTAssertEqual(fit[key], .double(0))
        }
        p.filmStrength = 0
        XCTAssertEqual(p.fullDelta["basic_highlights"], .double(-50))
        p.filmColourActive = false
        XCTAssertEqual(p.fullDelta["basic_exposure_ev"], .double(1.25))
    }

    func testEditorMeterUsesOnePhotoSpecificBaseline() throws {
        var p = FilmParams.initial(for: URL(fileURLWithPath: "/tmp/raw.ARW"))
        XCTAssertEqual(p.editorMeter, EditorMeter.original)
        XCTAssertEqual(p.fullDelta["auto_exposure"], .bool(false))
        XCTAssertTrue(p.cameraTone.needsCameraBrightnessMatch)
        XCTAssertEqual(EditorMeter.options(raw: true, current: p.editorMeter),
                       ["match_original", "balanced", "protect_highlights", "custom"])
        XCTAssertFalse(EditorMeter.options(raw: false, current: "balanced").contains(EditorMeter.original))
        XCTAssertEqual(FilmParams.initial(for: URL(fileURLWithPath: "/tmp/image.tif")), .default)
        p.cameraTone.matchedCameraExposure = 1.2
        p.exposureCompensationEV = -0.5
        p.filmStrength = 50
        let trial = CameraBrightnessMatch.renderInputs(for: p)
        XCTAssertEqual(trial["film_strength"], .double(100))
        XCTAssertEqual(trial["exposure_compensation_ev"], .double(0))
        XCTAssertEqual(p.fullDelta["camera_prep_exposure_ev"], .double(1.2))
        p.selectMeter("balanced")
        XCTAssertNil(p.cameraTone.matchedCameraExposure)
        XCTAssertEqual(p.fullDelta["auto_exposure"], .bool(true))
        XCTAssertEqual(p.exposureCompensationEV, -0.5)
        p.selectMeter("protect_shadows")
        let old = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(old.editorMeter, "protect_shadows")
        XCTAssertTrue(EditorMeter.options(raw: true, current: old.editorMeter).contains("protect_shadows"))
    }

    func testStrengthZeroPreservesSwitchAndBypassesColour() {
        var p = FilmParams.default
        p.filmStrength = 0
        XCTAssertTrue(p.filmColourActive)
        XCTAssertEqual(p.fullDelta["film_colour_active"], .bool(false))
        p.filmStrength = 45
        XCTAssertTrue(p.mixesFilm)
        XCTAssertEqual(p.fullDelta["film_strength"], .double(45))
    }

    func testNeutralKeepsManualPrepWithoutDoubleApplyingCameraMatch() {
        var p = FilmParams.default
        p.cameraTone.matchesCameraBrightness = true
        p.cameraTone.matchedCameraExposure = 1
        p.cameraTone.prepExposure = 0.25
        p.filmColourActive = false
        XCTAssertEqual(p.fullDelta["camera_prep_exposure_ev"], .double(0.25))
        p.filmColourActive = true
        XCTAssertEqual(p.fullDelta["camera_prep_exposure_ev"], .double(1.25))
    }

    func testRetiredPrintCompensationSettingDoesNotAffectSavedPhotos() throws {
        let original = FilmParams.default
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json["printExposureCompensation"] = true
        let restored = try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(restored, original)
        XCTAssertNil(restored.fullDelta["print_exposure_compensation"])
    }

    func testCameraFiltersSaveAndInvalidateNegative() throws {
        var p = FilmParams.default
        XCTAssertEqual(p.cameraFilter, .off)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        json.removeValue(forKey: "cameraFilter")
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: json)).cameraFilter, .off)
        json["cameraFilter"] = "w99"
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: json)).cameraFilter, .off)
        for filter in CameraFilterChoice.allCases {
            p.cameraFilter = filter
            XCTAssertEqual(p.fullDelta["camera_filter"], .string(filter.rawValue))
            XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(p)), p)
            if filter != .off { XCTAssertEqual(p.delta(from: .default).layers, [.shoot]) }
        }
        XCTAssertEqual(CameraFilterChoice.allCases.count, 9)
    }


    func testMultigradeSelectionUsesPackAndExposureCompensation() throws {
        var p = FilmParams.default
        p.filmStock = "kodak_tri_x_400"
        p.printStock = "ilford_multigrade_iv_rc"
        p.printBrightnessStops = 1
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        json["paperGrade"] = "5"
        let selected = try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(selected.fullDelta["m_filter_neutral"], .double(151.7))
        XCTAssertEqual(selected.fullDelta["y_filter_neutral"], .double(0))
        XCTAssertEqual(selected.fullDelta["print_exposure"]?.doubleValue ?? 0, 0.5 * 1.3507, accuracy: 1e-10)
        XCTAssertEqual(selected.delta(from: p).layers, [.print])
    }

    func testPaperGradeDefaultsRoundTripsAndKeepsColorSettings() throws {
        var p = FilmParams.default
        XCTAssertEqual(p.paperGrade, .two)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        json.removeValue(forKey: "paperGrade")
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: json)).paperGrade, .two)
        json["paperGrade"] = "unknown"
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: json)).paperGrade, .two)
        for grade in PaperGrade.allCases {
            p.paperGrade = grade
            let restored = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(p))
            XCTAssertEqual(restored, p)
            XCTAssertTrue(p.delta(from: .default).delta.isEmpty, "grade has no effect on a colour paper")
        }
        p.paperGrade = .five
        p.printStock = "ilford_multigrade_iv_rc"
        p.mFilterShift = 21
        p.yFilterShift = -13
        XCTAssertEqual(p.fullDelta["m_filter_shift"], .double(0))
        XCTAssertEqual(p.fullDelta["y_filter_shift"], .double(0))
        p.scanFilm = true
        var other = p; other.paperGrade = .softest
        XCTAssertTrue(p.delta(from: other).delta.isEmpty)
        p.scanFilm = false; p.digitalIntermediate = true
        other = p; other.paperGrade = .softest
        XCTAssertTrue(p.delta(from: other).delta.isEmpty)
        p.digitalIntermediate = false; p.printStock = "kodak_supra_endura"
        XCTAssertEqual(p.fullDelta["m_filter_shift"], .double(21))
        XCTAssertEqual(p.fullDelta["y_filter_shift"], .double(-13))
        XCTAssertEqual(p.paperGrade, .five)
    }

    func testEveryMultigradePackMatchesTheShippedTable() throws {
        let url = try XCTUnwrap(StockCatalog.bundle.url(forResource: "paper_grades", withExtension: "json", subdirectory: "Resources/engine"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let grades = try XCTUnwrap(json["grades"] as? [String: [String: Double]])
        XCTAssertEqual(Set(grades.keys), Set(PaperGrade.allCases.map(\.rawValue)))
        for grade in PaperGrade.allCases {
            var p = FilmParams.default
            p.printStock = "ilford_multigrade_iv_rc"; p.paperGrade = grade
            let row = try XCTUnwrap(grades[grade.rawValue])
            XCTAssertEqual(p.fullDelta["m_filter_neutral"], .double(row["m_filter_neutral"]!))
            XCTAssertEqual(p.fullDelta["y_filter_neutral"], .double(row["y_filter_neutral"]!))
            XCTAssertEqual(p.fullDelta["print_exposure"], .double(row["print_exposure"]!))
            p.printBrightnessStops = -100
            XCTAssertLessThanOrEqual(p.effectivePrintExposure, 20)
        }
    }

    func testUpstreamBlackWhiteWireAndLegacySidecars() throws {
        for (stock, grain) in [("kodak_tri_x_400", 1.70), ("ilford_hp5_plus_400", 1.49),
                               ("kodak_tmax_100", 0.74), ("fujifilm_neopan_acros_100_ii", 0.64)] {
            var p = FilmParams.default
            p.filmStock = stock
            p.printStock = "ilford_multigrade_iv_rc"
            p.effects.grain = 1
            p.effects.grainLayered = true
            XCTAssertEqual(p.fullDelta["grain_amount"], .double(grain))
            XCTAssertEqual(p.fullDelta["grain_sublayers_active"], .bool(false))
            XCTAssertEqual(p.fullDelta["extended_dynamic_range"], .bool(false))
            XCTAssertEqual(p.fullDelta["y_filter_neutral"], .double(68))
            p.effects.grain = 2
            XCTAssertEqual(p.fullDelta["grain_amount"], .double(min(2, 2 * grain)))
        }
        for stock in ["kodak_tri_x_400", "ilford_hp5_plus_400"] {
            var old = FilmParams.default
            old.filmStock = stock + "_experimental"
            old.printStock = "silverphase_neutral_bw_print_experimental"
            let restored = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(old))
            XCTAssertEqual(restored.filmStock, stock)
            XCTAssertEqual(restored.printStock, "ilford_multigrade_iv_rc")
            XCTAssertEqual(restored.fullDelta, old.fullDelta)
        }
        var retired = FilmParams.default
        retired.filmStock = "ilford_xp2_super_400_experimental"
        let restored = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(retired))
        XCTAssertEqual(restored.filmStock, retired.filmStock, "a missing material must not silently become another film")
        XCTAssertNil(StockCatalog(stocks: StockCatalog.shared.stocks.filter { !$0.isExperimental }).stock(restored.filmStock))
    }

    func testGrainSoftnessRoutesToFilmWithoutChangingParticleSize() {
        var p = FilmParams.default
        XCTAssertEqual(p.fullDelta["grain_softness"], .double(0.65))
        p.grainSoftness = 2
        let delta = p.delta(from: .default)
        XCTAssertEqual(delta.layers, [.shoot])
        XCTAssertEqual(delta.delta, ["grain_softness": .double(1.3)])
        XCTAssertEqual(p.grainSizeScale, 1)
        p.grainSoftness = -1
        XCTAssertEqual(p.fullDelta["grain_softness"], .double(0))
        p.grainSoftness = 9
        XCTAssertEqual(p.fullDelta["grain_softness"], .double(1.3))
    }

    func testGrainSoftnessSidecarCompatibilityAndRoundTrip() throws {
        let original = Sidecar()
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        var params = try XCTUnwrap(root["params"] as? [String: Any])
        params.removeValue(forKey: "grainSoftness")
        root["params"] = params
        let legacy = try JSONDecoder().decode(Sidecar.self, from: JSONSerialization.data(withJSONObject: root))
        XCTAssertEqual(legacy.params, original.params)
        var changed = original
        changed.params.grainSoftness = 0
        let restored = try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(restored.params, changed.params)
    }

    func testScannerSharpeningRoutesToScanAndPreservesStrengthWhenOff() {
        var p = FilmParams.default
        XCTAssertFalse(p.scannerSharpeningActive)
        XCTAssertEqual(p.fullDelta["scanner_sharpening_amount"], .double(0))
        p.scannerSharpeningActive = true
        XCTAssertEqual(p.fullDelta["scanner_sharpening_amount"], .double(0.7))
        p.scannerSharpeningStrength = 2
        XCTAssertEqual(p.delta(from: .default).layers, [.print])
        XCTAssertEqual(p.delta(from: .default).delta["scanner_sharpening_amount"], .double(1.4))
        p.scannerSharpeningActive = false
        XCTAssertEqual(p.fullDelta["scanner_sharpening_amount"], .double(0))
        XCTAssertEqual(p.scannerSharpeningStrength, 2)
        p.scannerSharpeningActive = true
        XCTAssertEqual(p.fullDelta["scanner_sharpening_amount"], .double(1.4))
        p.scannerSharpeningStrength = -1
        XCTAssertEqual(p.fullDelta["scanner_sharpening_amount"], .double(0))
        p.scannerSharpeningStrength = 9
        XCTAssertEqual(p.fullDelta["scanner_sharpening_amount"], .double(1.4))
    }

    func testScannerSharpeningSidecarCompatibilityAndRoundTrip() throws {
        let original = Sidecar()
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        var params = try XCTUnwrap(root["params"] as? [String: Any])
        params.removeValue(forKey: "scannerSharpeningActive")
        params.removeValue(forKey: "scannerSharpeningStrength")
        root["params"] = params
        let legacy = try JSONDecoder().decode(Sidecar.self, from: JSONSerialization.data(withJSONObject: root))
        var legacyExpected = original.params
        legacyExpected.scannerSharpeningActive = true
        XCTAssertEqual(legacy.params, legacyExpected)

        var changed = original
        changed.params.scannerSharpeningActive = true
        changed.params.scannerSharpeningStrength = 1.6
        let restored = try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(restored.params, changed.params)
    }

    func testDeltaMatchesKeyedComparisonAcrossRecipeLayouts() {
        let base = FilmParams.default
        var drag = base
        drag.printBrightnessStops = 1
        drag.exposureCompensationEV = -0.5
        var legacy = drag
        legacy.autoExposureMethod = nil
        var graded = drag
        graded.printStock = "ilford_multigrade_iv_rc"
        graded.paperGrade = .five
        var differentFilm = graded
        differentFilm.filmStock = "kodak_tri_x_400"
        let recipes = [base, drag, legacy, graded, differentFilm]
        for previous in recipes {
            let before = previous.fullDelta
            for next in recipes {
                let changed = next.wire.filter { before[$0.name] != $0.value }
                let expected = Dictionary(uniqueKeysWithValues: changed.map { ($0.name, $0.value) })
                var layers = Set(changed.map { $0.layer })
                if expected["film_stock"] != nil { layers.insert(.print) }
                let actual = next.delta(from: previous)
                XCTAssertEqual(actual.delta, expected)
                XCTAssertEqual(actual.layers, layers)
            }
        }
    }

    func testDeltaIsEmptyForEqualParams() {
        let (d, l) = FilmParams.default.delta(from: .default)
        XCTAssertTrue(d.isEmpty); XCTAssertTrue(l.isEmpty)
    }

    func testPrintSliderRoutesToPrintLayer() {
        var p = FilmParams.default
        p.printBrightnessStops = 1
        let (d, l) = p.delta(from: .default)
        XCTAssertEqual(l, [.print])
        XCTAssertEqual(d["print_exposure"]?.doubleValue ?? 0, 0.5, accuracy: 1e-9, "brighter by one stop = half the enlarger exposure")
    }

    func testPrintFilterShiftsStayInKodakCCUnits() {
        var p = FilmParams.default
        p.yFilterShift = -50
        p.mFilterShift = 50
        let (delta, layers) = p.delta(from: .default)
        XCTAssertEqual(layers, [.print])
        XCTAssertEqual(delta["y_filter_shift"], .double(-50))
        XCTAssertEqual(delta["m_filter_shift"], .double(50))

        // Existing sidecars with fractional CC values are passed through,
        // not silently rescaled when the UI range grows.
        p = .default
        p.yFilterShift = 0.4
        XCTAssertEqual(p.delta(from: .default).delta["y_filter_shift"], .double(0.4))
    }

    func testPhysicalControlsRouteToTheirActualStages() {
        var p = FilmParams.default
        p.halationAmount = 1.5
        p.developmentContrast = 1.1
        p.colorSeparation = 0.8
        let shoot = p.delta(from: .default)
        XCTAssertEqual(shoot.layers, [.shoot])
        XCTAssertEqual(shoot.delta["halation_amount"], .double(1.5))
        XCTAssertEqual(shoot.delta["density_curve_gamma"], .double(1.1))
        XCTAssertEqual(shoot.delta["dir_couplers_amount"], .double(0.8))

        p = .default
        p.halationAmount = 4
        XCTAssertEqual(p.delta(from: .default).delta["halation_amount"], .double(4))

        p = .default
        p.antihalationMode = "none"
        XCTAssertEqual(p.delta(from: .default).layers, [.shoot])
        XCTAssertEqual(p.delta(from: .default).delta["antihalation_mode"], .string("none"))

        p = .default
        p.preflashExposure = 0.25
        let printDelta = p.delta(from: .default)
        XCTAssertEqual(printDelta.layers, [.print])
        XCTAssertEqual(printDelta.delta["preflash_exposure"], .double(0.25))
    }

    func testGrainSizeAndPrintContrastKeepTheirStageAndIdentity() {
        let defaults = FilmParams.default
        XCTAssertEqual(defaults.grainSizeScale, 1)
        XCTAssertEqual(defaults.printContrast, 1)
        var p = defaults
        p.grainSizeScale = 1.5
        var delta = p.delta(from: defaults)
        XCTAssertEqual(delta.layers, [.shoot])
        XCTAssertEqual(delta.delta["grain_size_scale"], .double(1.5))

        p = defaults
        p.printContrast = 1.2
        delta = p.delta(from: defaults)
        XCTAssertEqual(delta.layers, [.print])
        XCTAssertEqual(delta.delta["print_contrast"], .double(1.2))
    }

    func testDiffusionRoutesToItsPhysicalStage() {
        var p = FilmParams.default
        p.cameraDiffusion = DiffusionChoice.blackProMist.rawValue
        p.cameraDiffusionStrength = 1
        var delta = p.delta(from: .default)
        XCTAssertEqual(delta.layers, [.shoot])
        XCTAssertEqual(delta.delta["camera_diffusion_active"], .bool(true))
        XCTAssertEqual(delta.delta["camera_diffusion_strength"], .double(1))
        p = .default
        p.cameraDiffusionRange = 1.5
        delta = p.delta(from: .default)
        XCTAssertEqual(delta.layers, [.shoot])
        XCTAssertEqual(delta.delta["camera_diffusion_range"], .double(1.5))

        p = .default
        p.enlargerDiffusion = DiffusionChoice.cinebloom.rawValue
        delta = p.delta(from: .default)
        XCTAssertEqual(delta.layers, [.print])
        XCTAssertEqual(delta.delta["enlarger_diffusion_family"], .string("cinebloom"))
        p.scanFilm = true
        XCTAssertEqual(p.wire.first { $0.name == "enlarger_diffusion_active" }?.value, .bool(false))

        p = .default
        p.enlargerDiffusionRange = 0.8
        delta = p.delta(from: .default)
        XCTAssertEqual(delta.layers, [.print])
        XCTAssertEqual(delta.delta["enlarger_diffusion_range"], .double(0.8))
    }

    func testOldSidecarDefaultsNewScaleAndContrastToIdentity() throws {
        let original = Sidecar()
        guard var root = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any],
              var params = root["params"] as? [String: Any] else {
            return XCTFail("encoded sidecar did not contain params")
        }
        params.removeValue(forKey: "grainSizeScale")
        params.removeValue(forKey: "printContrast")
        for key in ["cameraDiffusion", "cameraDiffusionStrength", "cameraDiffusionRange",
                    "enlargerDiffusion", "enlargerDiffusionStrength", "enlargerDiffusionRange"] {
            params.removeValue(forKey: key)
        }
        root["params"] = params
        let legacy = try JSONSerialization.data(withJSONObject: root)
        XCTAssertEqual(try JSONDecoder().decode(Sidecar.self, from: legacy).params, original.params)
    }

    func testOldSidecarDefaultsNewPhysicalControlsToProfileValues() throws {
        let original = Sidecar()
        guard var root = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any],
              var params = root["params"] as? [String: Any] else {
            return XCTFail("encoded sidecar did not contain params")
        }
        for key in ["halationAmount", "antihalationMode", "developmentContrast", "colorSeparation", "preflashExposure"] {
            params.removeValue(forKey: key)
        }
        root["params"] = params
        let old = try JSONSerialization.data(withJSONObject: root)
        XCTAssertEqual(try JSONDecoder().decode(Sidecar.self, from: old).params, original.params)
    }

    func testPreflashKeepsLegacyRawValueThroughSidecarAndWire() throws {
        var sidecar = Sidecar()
        sidecar.params.preflashExposure = 0.25
        let decoded = try JSONDecoder().decode(Sidecar.self,
                                               from: JSONEncoder().encode(sidecar))
        XCTAssertEqual(decoded.params.preflashExposure, 0.25)
        XCTAssertEqual(decoded.params.delta(from: .default).delta["preflash_exposure"],
                       .double(0.25))
    }

    func testExtendedDynamicRangeDefaultsOnAndRoutesToPrintLayer() {
        XCTAssertTrue(FilmParams.default.extendedDynamicRange)
        XCTAssertEqual(FilmParams.default.wire.first { $0.name == "extended_dynamic_range" }?.value,
                       .bool(true))

        var p = FilmParams.default
        p.extendedDynamicRange = false
        let (delta, layers) = p.delta(from: .default)
        XCTAssertEqual(layers, [.print])
        XCTAssertEqual(delta["extended_dynamic_range"], .bool(false))

        // The preference stays in the sidecar when the Positive / No Print
        // Profile row is selected, but its effective wire value is forced off
        // so direct film scanning cannot be changed by a persisted EDR choice.
        p.extendedDynamicRange = true
        p.scanFilm = true
        XCTAssertTrue(p.extendedDynamicRange)
        XCTAssertFalse(p.effectiveExtendedDynamicRange)
        var activePrint = FilmParams.default
        activePrint.extendedDynamicRange = true
        XCTAssertEqual(p.delta(from: activePrint).delta["extended_dynamic_range"], .bool(false))
    }

    func testSidecarMissingOnlyExtendedDynamicRangeDefaultsOff() throws {
        var sidecar = Sidecar()
        sidecar.params.extendedDynamicRange = true
        let original = sidecar.params
        guard var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sidecar)) as? [String: Any],
              var params = object["params"] as? [String: Any]
        else { return XCTFail("encoded sidecar did not contain params") }
        XCTAssertNotNil(params.removeValue(forKey: "extendedDynamicRange"))
        object["params"] = params
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(Sidecar.self, from: legacy)

        var expected = original
        expected.extendedDynamicRange = false
        XCTAssertEqual(decoded.params, expected)
    }

    func testShootFieldsRouteToShootLayer() {
        var p = FilmParams.default
        p.grainActive = false
        p.filmFormatMM = 56
        let (d, l) = p.delta(from: .default)
        XCTAssertEqual(l, [.shoot])
        XCTAssertEqual(Set(d.keys), ["grain_active", "grain_sublayers_active", "film_format_mm"])
    }

    func testFilmChangeInvalidatesBothLayers() {
        var p = FilmParams.default
        p.filmStock = "kodak_vision3_250d"
        XCTAssertEqual(p.delta(from: .default).layers, [.shoot, .print])
    }

    func testCameraBrightnessRecoversExposureAndProtectsHighlights() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func sample(ev: Double, brightPatch: Bool = false) throws -> CameraBrightnessMatch.Sample {
            let image = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                bytesPerRow: 128, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let linear = 0.10 * exp2(ev)
            let encoded = CGFloat(1.055 * pow(linear, 1 / 2.4) - 0.055)
            image.setFillColor(red: encoded, green: encoded, blue: encoded, alpha: 1)
            image.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            if brightPatch {
                image.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                image.fill(CGRect(x: 4, y: 4, width: 3, height: 16))
            }
            return try CameraBrightnessMatch.Sample(XCTUnwrap(image.makeImage()), space: space)
        }
        let reference = try sample(ev: 1.25)
        let matched = try await CameraBrightnessMatch.fit(reference) { try sample(ev: $0) }
        XCTAssertEqual(matched.exposure, 1.25, accuracy: 0.06)
        var trials: [Double] = []
        let seeded = try await CameraBrightnessMatch.fit(reference, previewSeed: 1.25) { ev in
            trials.append(ev)
            return try sample(ev: ev)
        }
        XCTAssertEqual(trials, [0, 1.25], "a valid neighbouring fit needs only two real trials")
        XCTAssertEqual(seeded.exposure, 1.25, accuracy: 0.06)
        let rejectedSeed = try await CameraBrightnessMatch.fit(reference, previewSeed: 1.25) { ev in
            try sample(ev: ev, brightPatch: ev > 0.5)
        }
        XCTAssertTrue(rejectedSeed.highlightLimited, "a previous fit cannot bypass the new preview's highlight guard")
        XCTAssertEqual(rejectedSeed.exposure, 0.5, accuracy: 0.02)
        let protected = try await CameraBrightnessMatch.fit(reference) { ev in
            try sample(ev: ev, brightPatch: ev > 0.5)
        }
        XCTAssertTrue(protected.highlightLimited)
        XCTAssertEqual(protected.exposure, 0.5, accuracy: 0.02)
    }

    func testCameraBrightnessSwitchKeepsACompletedMatchUntilReenabled() {
        var params = FilmParams.default
        params.cameraTone.prepExposure = 0.5
        params.cameraTone.setCameraBrightnessMatching(true)
        XCTAssertNil(params.cameraTone.prepExposure)
        XCTAssertTrue(params.cameraTone.needsCameraBrightnessMatch)
        params.cameraTone.matchedCameraExposure = 1.25
        params.exposureCompensationEV = 1
        params.printStock = "kodak_2383"
        XCTAssertFalse(params.cameraTone.needsCameraBrightnessMatch)
        XCTAssertEqual(params.cameraTone.cameraExposureBaseline, 1.25)
        params.cameraTone.prepExposure = -0.25
        XCTAssertEqual(params.cameraTone.prepOffsetRange, -4.25...1.75)
        params.cameraTone.setCameraBrightnessMatching(false)
        XCTAssertEqual(params.cameraTone.prepExposure, 1)
        XCTAssertEqual(params.cameraTone.effectivePrepExposure, 1)
        params.cameraTone.setCameraBrightnessMatching(true)
        XCTAssertTrue(params.cameraTone.needsCameraBrightnessMatch)
        params.cameraTone.cameraBrightnessMatchFailed = true
        XCTAssertFalse(params.cameraTone.needsCameraBrightnessMatch)
    }

    func testCameraBrightnessRenderIgnoresPrepPrintExposureAndGrain() {
        var params = FilmParams.default
        let inputs = CameraBrightnessMatch.renderInputs(for: params)
        params.cameraTone.localBrights = -50
        params.cameraTone.prepExposure = 0.3
        params.printBrightnessStops = 0.5
        params.grainActive = false
        XCTAssertEqual(CameraBrightnessMatch.renderInputs(for: params), inputs)
        params.printStock = "kodak_2383"
        XCTAssertNotEqual(CameraBrightnessMatch.renderInputs(for: params), inputs)
    }

    func testLocalTonePreservesLegacyRecipesAndInvalidatesTheNegative() throws {
        let oldTone = Data(#"{"highlights":-30,"shadows":10,"whites":5,"blacks":0}"#.utf8)
        var old = FilmParams.default
        old.cameraTone = try JSONDecoder().decode(CameraTone.self, from: oldTone)
        XCTAssertEqual(old.cameraTone.highlights, -30)
        XCTAssertEqual(old.cameraTone.whites, 5)
        XCTAssertEqual(old.fullDelta["camera_local_tone_brights"], .double(0))
        XCTAssertEqual(old.fullDelta["camera_local_tone_darks"], .double(0))

        var new = old
        new.cameraTone.localBrights = -45
        new.cameraTone.localDarks = 30
        new.cameraTone.prepExposure = 0.5
        new.cameraTone.prepSaturation = -20
        let restored = try JSONDecoder().decode(FilmParams.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(restored, new)
        XCTAssertEqual(restored.delta(from: old).layers, [.shoot])
        XCTAssertEqual(restored.delta(from: old).delta, [
            "camera_local_tone_brights": .double(-45),
            "camera_local_tone_darks": .double(30),
            "camera_prep_exposure_ev": .double(0.5),
            "camera_prep_saturation": .double(-20),
        ])
    }

    func testWireNamesMatchTheServiceSchema() {
        // The host's shipped subset of engine/src/core/params.cpp. A rename
        // must be mirrored here or the delta is rejected at runtime.
        let known: Set<String> = ["overscan_active", "overscan_wide_light", "date_imprint_active", "scene_latitude_split", "scene_latitude_b_active", "camera_filter", "film_stock", "print_stock", "exposure_compensation_ev", "film_format_mm",
                                  "basic_exposure_ev", "basic_contrast", "basic_highlights", "basic_shadows", "basic_whites", "basic_blacks",
                                  "film_strength",
                                  "film_match_ev",
                                  "film_concentration",
                                  "film_colour_active",
                                  "grain_active", "grain_sublayers_active", "grain_size_scale", "grain_softness",
                                  "camera_tone_highlights", "camera_tone_shadows", "camera_tone_whites", "camera_tone_blacks",
                                  "camera_local_tone_brights", "camera_local_tone_darks",
                                  "camera_prep_exposure_ev", "camera_prep_contrast", "camera_prep_lift", "camera_prep_gain",
                                  "camera_prep_detail", "camera_prep_vibrance", "camera_prep_saturation",
                                  "camera_diffusion_active", "camera_diffusion_family", "camera_diffusion_strength", "camera_diffusion_range",
                                  "enlarger_diffusion_active", "enlarger_diffusion_family", "enlarger_diffusion_strength", "enlarger_diffusion_range",
                                  "halation_active", "print_exposure", "print_contrast",
                                  "y_filter_shift", "m_filter_shift", "glare_active", "scan_film",
                                  "extended_dynamic_range", "halation_amount", "halation_headroom_ev", "antihalation_mode", "density_curve_gamma",
                                  "dir_couplers_amount", "dir_couplers_active", "preflash_exposure",
                                  "grain_amount", "glare_amount", "halation_scatter_amount", "scanner_sharpening_amount",
                                  "digital_scan", "scan_exposure_ev", "scan_contrast", "scan_softness", "scan_warmth", "scan_tint",
                                  "digital_intermediate", "digital_intermediate_blue_compensation",
                                  "contrast_mask_active", "contrast_mask_highlights", "contrast_mask_shadows",
                                  "contrast_mask_core", "contrast_mask_scale", "contrast_mask_scheme",
                                  "scene_latitude_active", "scene_latitude_norm", "scene_latitude_highlight_knee",
                                  "scene_latitude_highlight_room", "scene_latitude_shadow_knee", "scene_latitude_shadow_room",
                                  "scene_latitude_rolloff", "scene_latitude_max_lift",
                                  // RFC-015 §3. Shoot layer; absent from a legacy
                                  // frame's delta, which is why this list holds
                                  // the name and `wire` only carries it when set.
                                  "auto_exposure_method",
                                  // The AE Method pill's `Custom` — the meter
                                  // switched off. Declared by the engine all
                                  // along (`camera.auto_exposure`) and never
                                  // sent until the 2026-09-17 rework, which is
                                  // why `Custom` needed no new field.
                                  "auto_exposure"]
        XCTAssertEqual(Set(FilmParams.default.wire.map(\.name)), known.union(MixerBand.allKeys).union(GradeControl.allKeys))
    }

    /// `Custom` is `auto_exposure = false` and nothing else, and the four
    /// intents are the flag **plus** the method — so turning the meter off and
    /// on again comes back to the intent it had.
    func testAEMethodIsTheFlagAndTheMethod() {
        var p = FilmParams.default
        XCTAssertEqual(AEMethod.of(p), .legacy)

        AEMethod.custom.apply(to: &p)
        XCTAssertFalse(p.autoExposure)
        XCTAssertEqual(p.autoExposureMethod, "center_weighted", "Custom must not forget the intent")
        XCTAssertEqual(AEMethod.of(p), .custom)
        XCTAssertEqual(p.delta(from: .default).delta["auto_exposure"], .bool(false))
        XCTAssertNil(p.delta(from: .default).delta["auto_exposure_method"],
                     "turning the meter off is not a change of intent")

        AEMethod.metered(.protectHighlights).apply(to: &p)
        XCTAssertTrue(p.autoExposure)
        XCTAssertEqual(p.autoExposureMethod, "protect_highlights")

        // A sidecar written before the method existed: the engine's own
        // `center_weighted`, now also selectable from the menu.
        let previous = p
        AEMethod.legacy.apply(to: &p)
        XCTAssertEqual(p.autoExposureMethod, "center_weighted")
        XCTAssertEqual(AEMethod.of(p), .legacy)
        XCTAssertTrue(AEMethod.offered.contains(.legacy))
        XCTAssertEqual(p.delta(from: previous).delta["auto_exposure_method"],
                       .string("center_weighted"), "Selecting the original meter must reach an already-open engine session")
    }

    /// The physical frame: the user says a type, a side and a length, and the
    /// engine gets a **long edge**.
    func testTheFrameDerivesTheEngineSLongEdge() {
        let m: (FilmSide, Double, Double) -> Double = { Session.filmFormatMM(side: $0, sideLengthMM: $1, aspect: $2) }
        // 135, short side 24, on a 3:2 photograph — the drawing's own row, and
        // it has to come out at the 36 the old single-number Format sent.
        XCTAssertEqual(m(.short, 24, 3.0 / 2.0), 36, accuracy: 1e-9)
        // Side = Long passes straight through, whatever the photograph is.
        XCTAssertEqual(m(.long, 36, 3.0 / 2.0), 36, accuracy: 1e-9)
        XCTAssertEqual(m(.long, 36, 1.0), 36, accuracy: 1e-9)
        // **The whole reason there are three controls.** One `120` entry, one
        // 56 mm short side, and 645 / 6×6 / 6×7 each come out right because
        // the photograph's own aspect is what closes the gap.
        XCTAssertEqual(m(.short, 56, 1.0), 56, accuracy: 1e-9)          // 6×6
        XCTAssertEqual(m(.short, 56, 7.0 / 6.0), 65.333, accuracy: 0.01) // 6×7
        XCTAssertEqual(m(.short, 56, 4.0 / 3.0), 74.666, accuracy: 0.01) // 6×8
        // An aspect below 1 is a portrait photograph, which is the same frame
        // turned round — not a shorter long edge.
        XCTAssertEqual(m(.short, 24, 0.5), 24, accuracy: 1e-9)
        // And the service's range is a range: 200 is the ceiling, 4 the floor.
        XCTAssertEqual(m(.short, 56, 20), 200, accuracy: 1e-9)
        XCTAssertEqual(m(.long, 1, 1), 4, accuracy: 1e-9)
    }

    func testCustomSideLengthMatchesTheEngineRange() {
        let aspect = 3.0 / 2.0
        let short = Session.customSideLength(500, side: .short, aspect: aspect)
        XCTAssertEqual(short, 200 / aspect, accuracy: 1e-9)
        XCTAssertEqual(Session.filmFormatMM(side: .short, sideLengthMM: short,
                                            aspect: aspect), 200, accuracy: 1e-9)

        let long = Session.customSideLength(500, side: .long, aspect: aspect)
        XCTAssertEqual(long, 200, accuracy: 1e-9)
        XCTAssertEqual(Session.filmFormatMM(side: .long, sideLengthMM: long,
                                            aspect: aspect), 200, accuracy: 1e-9)

        let minimum = Session.customSideLength(0, side: .short, aspect: aspect)
        XCTAssertEqual(minimum, 4 / aspect, accuracy: 1e-9)
        XCTAssertEqual(Session.filmFormatMM(side: .short, sideLengthMM: minimum,
                                            aspect: aspect), 4, accuracy: 1e-9)
    }

    /// Every preset lands inside the service's 4…200 on an ordinary
    /// photograph, on either side.
    func testEveryFilmFrameIsWithinTheServiceRange() {
        for f in FilmFrame.all {
            for side in FilmSide.allCases {
                let mm = Session.filmFormatMM(side: side, sideLengthMM: f.side(side),
                                              aspect: 3.0 / 2.0)
                XCTAssertTrue((4...200).contains(mm), "\(f.id) \(side.rawValue) → \(mm)")
            }
        }
        XCTAssertEqual(FilmFrame.named("135").short, 24)
        XCTAssertEqual(FilmFrame.named("nonsense").id, FilmFrame.custom.id,
                       "an unknown id is Custom, not a crash")
    }

    /// Display only, and it has to survive the round trip a typed value makes.
    func testSideUnitsConvert() {
        XCTAssertEqual(SideUnit.mm.fromMM(24), 24, accuracy: 1e-9)
        XCTAssertEqual(SideUnit.cm.fromMM(56), 5.6, accuracy: 1e-9)
        XCTAssertEqual(SideUnit.inch.fromMM(25.4), 1, accuracy: 1e-9)
        for u in SideUnit.allCases {
            XCTAssertEqual(u.toMM(u.fromMM(56)), 56, accuracy: 1e-9, u.rawValue)
        }
        // Three decimals on inches, because 135 is 0.945 in and at one decimal
        // every still format reads as the same film.
        XCTAssertGreaterThan(SideUnit.inch.decimals, SideUnit.mm.decimals)
    }

    func testParamValueJSON() throws {
        let enc = try JSONEncoder().encode(["a": ParamValue.double(1.5), "b": .bool(true), "c": .string("x")])
        let dec = try JSONDecoder().decode([String: ParamValue].self, from: enc)
        XCTAssertEqual(dec["a"], .double(1.5)); XCTAssertEqual(dec["b"], .bool(true)); XCTAssertEqual(dec["c"], .string("x"))
    }

    func testSidecarRoundTrip() throws {
        var s = Sidecar()
        s.params.yFilterShift = 0.3
        s.adjustments.curves.rgb.insert(CGPoint(x: 0.4, y: 0.5))
        s.geometry.crop = CropRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(Sidecar.self, from: data)
        XCTAssertEqual(back, s)
    }
}
