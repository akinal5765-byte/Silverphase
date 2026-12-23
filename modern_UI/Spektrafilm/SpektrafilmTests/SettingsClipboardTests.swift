//  SettingsClipboardTests.swift — RFC-027's paste semantics, with no window,
//  no engine and no file: `SettingsClip.applied(to:)` is Sidecar in, Sidecar
//  out, and everything a paste *means* is decided there.

import AppKit
import XCTest

final class SettingsClipboardTests: XCTestCase {
    @MainActor func testProcessGroupsReuseInspectorTitlesAndOrder() {
        XCTAssertEqual(ClipboardItem.filmMetering.group, .camera)
        XCTAssertEqual(ClipboardItem.filmExposure.group, .camera)
        let symbols = InspectorStage.allCases.map { $0.symbol }
        XCTAssertEqual(Set(symbols).count, symbols.count)
        for name in symbols {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
        let groups: [ClipboardGroup] = [.camera, .film, .print, .grading, .filmEdge]
        let stages: [InspectorStage] = [.camera, .film, .print, .grading, .filmEdge]
        XCTAssertEqual(Array(ClipboardGroup.topLevel.prefix(groups.count)), groups)
        XCTAssertEqual(InspectorStage.allCases, stages + [.geometry])
        XCTAssertEqual(ClipboardGroup.print.presentedSubgroups, [.development, .output])
        XCTAssertEqual(ClipboardItem.colourSeparation.group, .film)
        XCTAssertTrue(ClipboardGroup.print.selectionItems.contains(.developmentContrast))
        XCTAssertFalse(ClipboardGroup.print.selectionItems.contains(.colourSeparation))
        XCTAssertEqual(groups.map(\.title), stages.map(\.title))
    }

    func testClipboardDoesNotRunDefaultPaperOnFilmSelection() {
        var src = Sidecar()
        src.params.filmStock = "fujifilm_pro_400h"
        src.params.printStock = "kodak_ultra_endura" // intentionally not Fuji's default
        var target = Sidecar()
        target.params.filmStock = "kodak_portra_400"
        target.params.printStock = "kodak_supra_endura"

        let filmOnly = SettingsClip(items: [.filmStock], settings: src, sourceName: "source").applied(to: target)
        XCTAssertEqual(filmOnly.params.filmStock, src.params.filmStock)
        XCTAssertEqual(filmOnly.params.printStock, target.params.printStock)

        let filmAndPaper = SettingsClip(items: [.filmStock, .paper], settings: src, sourceName: "source").applied(to: target)
        XCTAssertEqual(filmAndPaper.params.filmStock, src.params.filmStock)
        XCTAssertEqual(filmAndPaper.params.printStock, src.params.printStock)
    }

    @MainActor func testEditPresetPersistenceAndClipboardParity() throws {
        let domain = "clipboard-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var source = Sidecar()
        source.params.filmStock = "fujifilm_pro_400h"
        source.params.printStock = "kodak_ultra_endura"
        source.params.hsl = ["hsl_blue_hue": 20, "hsl_red_lightness": -12]
        source.params.wheels = ["grade_shadows_hue": 200, "grade_shadows_saturation": 36]
        source.params.wheelsEnabled = false
        source.params.globalColour = ["grade_vibrance": 11]
        source.decode.temperature = 4321 // Camera's As Shot value must not be archived.
        source.solvedEV = 5.12345
        let request = SettingsCopyRequest(settings: source, sourceName: "private original.arw",
                                          items: ClipboardItem.offered, sourceSize: CGSize(width: 1200, height: 800),
                                          supportsCameraMatch: true, isPair: false)
        let fields = SettingsClip.capturePreset(request)
        for item in [ClipboardItem.filmStock, .paper, .method, .whiteBalance, .cropRatio] {
            XCTAssertNotNil(fields[item.rawValue])
        }
        XCTAssertNil(fields["masks"])
        XCTAssertNil(fields["dateBack"])
        let payload = fields.values.compactMap { String(data: $0, encoding: .utf8) }.joined()
        XCTAssertFalse(payload.contains("private original"))
        XCTAssertFalse(payload.contains("4321"))
        XCTAssertFalse(payload.contains("5.12345"))
        XCTAssertFalse(payload.contains("directScanBeforeReversal"))
        let preset = EditPreset(name: "Test look", fields: fields)
        XCTAssertTrue(EditPresetStore(defaults: defaults).save(preset))
        let restored = try XCTUnwrap(EditPresetStore(defaults: defaults).presets.first)
        XCTAssertEqual(restored, preset)
        var target = Sidecar()
        target.params.darkroomRoute = .digital
        target.params.digitalScan.tint = 3
        func snapshot(_ ids: Set<String>) throws -> SettingsClip {
            try XCTUnwrap(SettingsClip(preset: EditPreset(name: restored.name, fields: fields.filter { ids.contains($0.key) })))
        }
        let film = try snapshot(["filmStock"])
        let paper = try snapshot(["paperStock"])
        let all = try XCTUnwrap(SettingsClip(preset: restored))
        XCTAssertEqual(Set(all.items.map(\.rawValue)), Set(fields.keys))
        target.params.hsl = ["hsl_orange_saturation": 30]
        let legacy = try snapshot(Set(fields.keys).subtracting(["hsl"]))
        XCTAssertEqual(legacy.applied(to: target).params.hsl, target.params.hsl)
        XCTAssertEqual(all.applied(to: target).params.hsl, source.params.hsl)
        target.params.wheels = ["grade_balance": 55]
        let prior = try snapshot(Set(fields.keys).subtracting(["wheels", "globalColour"]))
        XCTAssertEqual(prior.applied(to: target).params.wheels, target.params.wheels)
        let wheels = try snapshot(["wheels"]).applied(to: target)
        XCTAssertEqual(wheels.params.wheels, source.params.wheels)
        XCTAssertFalse(wheels.params.wheelsEnabled)
        XCTAssertEqual(wheels.params.globalColour, target.params.globalColour)
        let global = try snapshot(["globalColour"]).applied(to: target)
        XCTAssertEqual(global.params.globalColour, source.params.globalColour)
        XCTAssertEqual(global.params.wheels, target.params.wheels)
        var expected = target
        expected.params.hsl = source.params.hsl
        XCTAssertEqual(try snapshot(["hsl"]).applied(to: target), expected)
        let materials = SettingsClip.presetMaterials(restored)
        XCTAssertEqual(materials.film?.id, source.params.filmStock)
        XCTAssertEqual(materials.paper?.id, source.params.printStock)
        XCTAssertEqual(materials.film?.isFotufilm, false)
        XCTAssertEqual(film.applied(to: target), SettingsClip(items: [.filmStock], settings: source, sourceName: "source").applied(to: target))
        XCTAssertEqual(paper.applied(to: target), target, "Paper alone must not put a Digital Scan onto paper")
        XCTAssertEqual(paper.applied(to: target), SettingsClip(items: [.paper], settings: source, sourceName: "source").applied(to: target))
        let optical = try snapshot(["paperStock", "method"])
        XCTAssertEqual(optical.applied(to: target).params.darkroomRoute, .paper)
        XCTAssertEqual(optical.applied(to: target).params.printStock, source.params.printStock)
        XCTAssertEqual(optical.applied(to: target).params.digitalScan.tint, target.params.digitalScan.tint)
        target.params.filmStock = "fujifilm_velvia_100"
        XCTAssertEqual(optical.applied(to: target), target)
    }

    @MainActor func testDesktopPresetSheetBudgetsFourCoverRows() {
        let regular = EditPresetDesktopLayout.height(visibleScreen: 900, reporting: false)
        let reporting = EditPresetDesktopLayout.height(visibleScreen: 900, reporting: true)
        XCTAssertEqual(regular - EditPresetDesktopLayout.frameChrome, 4 * EditPresetDesktopLayout.rowPitch)
        XCTAssertEqual(reporting - regular, 44)
        XCTAssertLessThanOrEqual(EditPresetDesktopLayout.height(visibleScreen: 430, reporting: true), 430 * 0.85)
    }

    func testPresetArtworkUsesStoredFilmAndPaperWithoutFallback() throws {
        let encoder = JSONEncoder()
        let preset = EditPreset(name: "Saved stock", fields: [
            "filmStock": try encoder.encode(["params.filmStock": "cinestill_400d_fotufilm"]),
            "paperStock": try encoder.encode(["params.printStock": "silverphase_neutral_bw_print_experimental"]),
        ])
        let materials = SettingsClip.presetMaterials(preset)
        XCTAssertEqual(materials.film?.id, "cinestill_400d_fotufilm")
        XCTAssertEqual(materials.film?.isFotufilm, true)
        XCTAssertNotNil(materials.film?.packagingArtworkURL)
        XCTAssertEqual(materials.paper?.id, "ilford_multigrade_iv_rc", "Look up legacy IDs through the actual catalogue")
        XCTAssertFalse(materials.subtitle.contains("_fotufilm"))

        let missing = EditPreset(name: "Unavailable", fields: [
            "filmStock": try encoder.encode(["params.filmStock": "missing_fotufilm"]),
            "paperStock": try encoder.encode(["params.printStock": "cinestill_400d_fotufilm"]),
        ])
        let unresolved = SettingsClip.presetMaterials(missing)
        XCTAssertNil(unresolved.film)
        XCTAssertNil(unresolved.paper, "Reject a film ID in the paper field")
        XCTAssertTrue(unresolved.subtitle.isEmpty)
    }

    func testRememberedLegacyGroupsMigrateToProcessStages() {
        XCTAssertEqual(ClipboardGroup.fromStored(["filmAndPaper"]), [.film, .filmEdge, .print, .output])
        XCTAssertEqual(ClipboardGroup.fromStored(["filmEffects"]), [.camera, .film, .filmEdge, .development])
        XCTAssertEqual(ClipboardGroup.fromStored(["printEffects"]), [.print, .output])
        XCTAssertEqual(ClipboardGroup.fromStored(["exposure", "whiteBalance", "scenePlacement"]), [.camera, .print])
        XCTAssertEqual(ClipboardGroup.fromStored(["output", "development", "unknown"]), [.output, .development])
    }

    func testAppearanceOwnsGateAndIndependentLeak() {
        XCTAssertTrue(ClipboardGroup.filmEdge.items.contains(.filmEdge))
        XCTAssertTrue(ClipboardGroup.filmEdge.items.contains(.dateBack))
        XCTAssertTrue(ClipboardGroup.filmEdge.items.contains(.wideLeak))
        let t = target()
        let leak = SettingsClip(items: [.wideLeak], settings: source(), sourceName: "src").applied(to: t)
        XCTAssertTrue(leak.params.filmEdge.wideEnabled)
        XCTAssertEqual(leak.params.filmEdge.active, t.params.filmEdge.active)
        XCTAssertEqual(leak.params.filmEdge.format, t.params.filmEdge.format)
        XCTAssertEqual(leak.params.exposureCompensationEV, t.params.exposureCompensationEV)
    }

    func testEachItemOnlyCopiesItsOwnFields() {
        let t = target()
        let before = leaves(t)
        for group in ClipboardGroup.allCases {
            var s = source()
            // Compare field ownership within one route. Method changes can make
            // other selected fields inactive, a separate compatibility contract.
            if group == .print { s.params.darkroomRoute = t.params.darkroomRoute }
            let afterAll = leaves(SettingsClip(groups: [group], settings: s, sourceName: "src").applied(to: t))
            for item in group.items {
                let after = leaves(SettingsClip(items: [item], settings: s, sourceName: "src").applied(to: t))
                for path in before.keys {
                    let belongs = item.paths.contains { owned(path, by: $0) }
                    let invalidatesMeter = item == .filmMetering && path == "solvedEV"
                    XCTAssertEqual(after[path], belongs || invalidatesMeter ? afterAll[path] : before[path],
                                   "\(item.rawValue): \(path)")
                }
            }
            for path in before.keys {
                XCTAssertLessThanOrEqual(group.items.filter { item in
                    item.paths.contains { owned(path, by: $0) }
                }.count, 1, "Multiple choices own \(path)")
            }
        }
    }

    func testRememberedSelectionsMigrateWithoutExpandingIndividualChoices() {
        XCTAssertEqual(ClipboardItem.fromStored(["item.grain", "item.noSuchItem"]), [.grain])
        XCTAssertEqual(ClipboardItem.fromStored(["item.paperStock"]), [.paper], "New independent paper selections must stay independent after restart")
        XCTAssertEqual(ClipboardItem.fromStored(["item.paper"]), [.paper, .method, .paperGrade])
        XCTAssertEqual(ClipboardItem.fromStored(["camera", "item.grain"]),
                       Set(ClipboardGroup.camera.items + [.grain]))
        XCTAssertEqual(ClipboardItem.fromStored(["filmAndPaper"]),
                       Set([ClipboardGroup.film, .filmEdge, .print, .output].flatMap(\.items)))
    }

    @MainActor func testCopyChoicesReuseInspectorCopyAndHideUnavailablePrep() {
        let labels: [(ClipboardItem, String)] = [
            (.prepExposure, CameraSection.Copy.prepExposure),
            (.prepDetail, CameraSection.Copy.prepDetail),
            (.prepVibrance, CameraSection.Copy.prepVibrance),
            (.lensFilter, CameraSection.Copy.lensFilter),
            (.whiteBalance, CameraSection.Copy.whiteBalance),
            (.colourSeparation, L(.developmentColorSeparation)),
            (.paperGrade, PrintProfileSection.Copy.paperGrade),
            (.preflash, L(.printPreflash)),
            (.scannerSharpening, ScanOutputSection.Copy.scanSharpening),
        ]
        for (item, title) in labels { XCTAssertEqual(item.title, title) }
        XCTAssertEqual(ClipboardGroup.filmEdge.title, InspectorStage.filmEdge.title)
        let r = SettingsCopyRequest(settings: Sidecar(), sourceName: "flat.tif", items: ClipboardItem.offered,
                                    sourceSize: nil, supportsCameraMatch: false, isPair: false)
        XCTAssertFalse(r.items.contains(.matchCameraPreview))
        XCTAssertFalse(r.items.contains(.scenePlacement))
        XCTAssertFalse(r.items.contains(.legacyTone))
        XCTAssertTrue(r.items.contains(.basicExposure))
        XCTAssertFalse(r.items.contains(.filmExposure))
        XCTAssertFalse(r.items.contains(.prepDetail))
        var prior = Sidecar()
        prior.params.cameraTone.prepDetail = 12
        let legacy = SettingsCopyRequest(settings: prior, sourceName: "legacy.tif", items: ClipboardItem.offered,
                                         sourceSize: nil, supportsCameraMatch: false, isPair: false)
        XCTAssertTrue(legacy.items.contains(.prepDetail))
    }

    func testPreflashDoesNotChangeTheLegacyMasterSwitchOrGlare() {
        var s = source()
        s.params.printEffects = false
        s.params.glareActive = true
        let t = target()
        let out = SettingsClip(items: [.preflash], settings: s, sourceName: "src").applied(to: t)
        XCTAssertEqual(out.params.preflashExposure, s.params.preflashExposure)
        XCTAssertEqual(out.params.printEffects, t.params.printEffects)
        XCTAssertEqual(out.params.glareActive, t.params.glareActive)
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    @MainActor func testDamageNestedOnlyUnderScanAndUsesInspectorLabels() {
        let choices: [ClipboardItem] = [.damageDust, .damageCleanliness, .damageScratches, .damageAdvance]
        let labels = [FilmDamageSection.Copy.dust, FilmDamageSection.Copy.cleanliness,
                      FilmDamageSection.Copy.scratches, FilmDamageSection.Copy.advance]
        let request = SettingsCopyRequest(settings: Sidecar(), sourceName: "src", items: Set(choices),
                                          sourceSize: nil, supportsCameraMatch: false, isPair: false)
        XCTAssertFalse(ClipboardGroup.topLevel.contains(.output))
        XCTAssertFalse(ClipboardGroup.topLevel.contains(.filmDamage))
        XCTAssertEqual(ClipboardGroup.topLevel.flatMap(\.presentedSubgroups), [.development, .output, .filmDamage])
        XCTAssertEqual(ClipboardGroup.filmEdge.presentedSubgroups, [.filmDamage])
        XCTAssertEqual(ClipboardGroup.output.items, [.hdr, .glare, .scannerSharpening])
        XCTAssertEqual(ClipboardGroup.filmEdge.selectionItems, ClipboardGroup.filmEdge.items + choices)
        XCTAssertEqual(ClipboardGroup.filmDamage.selectionItems, choices)
        XCTAssertEqual(ClipboardGroup.filmDamage.title, FilmDamageSection.Copy.damage)
        XCTAssertEqual(choices.map(\.title), labels)
        XCTAssertTrue(Set(choices).isSubset(of: request.offered))
        XCTAssertEqual(ClipboardItem.fromStored(["item.damageDust", "item.damageAdvance"]),
                       [.damageDust, .damageAdvance])
        XCTAssertTrue(ClipboardItem.fromStored(["output"]).isDisjoint(with: choices))
    }

    func testDamagePlacementPreservesUnselectedLayersAndLegacyRecipes() {
        var src = source()
        src.params.filmDamage.seed = 42
        src.params.filmDamage.atlasVersion = .legacy
        src.params.filmDamage.densityTrial = 1
        src.params.filmDamage.scanCleanliness = nil // old recipe with no current setting
        src.params.filmDamage.scratches = false

        var target = target()
        target.params.filmDamage.seed = 43
        target.params.filmDamage.atlasVersion = .screened
        target.params.filmDamage.densityTrial = 2
        target.params.filmDamage.scratches = true
        target.params.filmDamage.scanCleanliness = .clean
        target.params.filmDamage.direction = 1

        func paste(_ items: Set<ClipboardItem>, onto target: Sidecar) -> FilmDamageSettings {
            let clip = SettingsClip(items: items, settings: src, sourceName: "src")
            var result = clip.applied(to: target)
            var placements = SettingsClip.PastePlacements(clip: clip)
            placements.update(&result, previous: target, items: clip.items)
            return result.params.filmDamage
        }
        let original = target.params.filmDamage
        XCTAssertEqual(paste([.scannerSharpening], onto: target), original)

        var expected = original
        expected.scratches = false
        XCTAssertEqual(paste([.damageScratches], onto: target), expected,
                       "pasting only off does not move dust or discard a recorded placement")

        expected = original
        expected.scanCleanliness = .standard
        XCTAssertEqual(paste([.damageCleanliness], onto: target), expected,
                       "when dust is off, copy the setting without moving active scratches")

        let on = paste([.damageDust], onto: target)
        XCTAssertTrue(on.dust)
        XCTAssertTrue(on.scratches)
        XCTAssertEqual(on.direction, original.direction)
        XCTAssertEqual(on.scanCleanliness, original.scanCleanliness)
        XCTAssertEqual(on.densityTrial, original.densityTrial)
        XCTAssertEqual(on.effectiveAtlasVersion, .unified)
        XCTAssertNotEqual(on.seed, original.seed)
        XCTAssertNotEqual(on.seed, src.params.filmDamage.seed)

        let straight = paste([.damageAdvance], onto: target)
        XCTAssertTrue(straight.scratches)
        XCTAssertEqual(straight.direction, src.params.filmDamage.direction)
        XCTAssertNotEqual(straight.seed, original.seed)
    }
#endif

    // MARK: - the model, walked

    /// Every stored leaf of a value, by its model name, as text. A struct is
    /// walked into; anything else (an enum, an optional, an array) is a leaf.
    private func leaves(_ value: Any, _ prefix: String = "") -> [String: String] {
        var out: [String: String] = [:]
        for child in Mirror(reflecting: value).children {
            guard let name = child.label else { continue }
            let path = prefix.isEmpty ? name : "\(prefix).\(name)"
            let m = Mirror(reflecting: child.value)
            if m.displayStyle == .struct, !(child.value is CGSize), !(child.value is CGPoint),
               !(child.value is UUID) {
                out.merge(leaves(child.value, path)) { a, _ in a }
            } else {
                out[path] = String(describing: child.value)
            }
        }
        return out
    }

    private func owned(_ path: String, by prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix + ".")
    }

    private func owners(of path: String) -> [String] {
        ClipboardGroup.allCases.filter { g in g.paths.contains { owned(path, by: $0) } }.map(\.rawValue)
            + ClipboardGroup.notCopied.keys.filter { owned(path, by: $0) }.map { "notCopied:\($0)" }
    }

    /// **The parity check.** A field added to the sidecar is either copied by
    /// one group or listed as not copied, with a reason. Unowned, a paste
    /// would silently leave it behind; owned twice, two boxes would fight
    /// over it.
    func testEveryStoredFieldHasExactlyOneOwner() {
        var s = Sidecar()
        s.solvedEV = 0          // an optional is a leaf either way; set so it reads plainly
        for path in leaves(s).keys.sorted() {
            let o = owners(of: path)
            XCTAssertEqual(o.count, 1, "\(path) is owned by \(o.isEmpty ? "nothing" : o.joined(separator: ", "))")
        }
    }

    /// And the reverse: every declared path names a real field, so a rename
    /// cannot leave a group owning nothing.
    func testEveryDeclaredPathNamesAStoredField() {
        let paths = Set(leaves(Sidecar()).keys)
        for g in ClipboardGroup.allCases {
            for p in g.paths {
                XCTAssertTrue(paths.contains { owned($0, by: p) }, "\(g.rawValue) declares \(p), which is not a field")
            }
        }
        for p in ClipboardGroup.notCopied.keys {
            XCTAssertTrue(paths.contains { owned($0, by: p) }, "notCopied declares \(p), which is not a field")
        }
    }

    // MARK: - a source that differs everywhere

    /// A frame whose every setting differs from a new frame's.
    private func source() -> Sidecar {
        var s = Sidecar()
        s.decode.whiteBalance = .custom
        s.decode.temperature = 3400
        s.decode.tint = 12
        s.decode.lensCorrection = true
        var p = FilmParams()
        p.filmStock = "kodak_gold_200"
        p.printStock = "fujifilm_crystal_archive_typeii"
        p.scanFilm = true
        p.extendedDynamicRange = true
        p.exposureCompensationEV = 1.5
        p.autoExposureMethod = "protect_highlights"
        p.autoExposure = false
        p.hsl = ["hsl_green_saturation": 28]
        p.wheels = ["grade_midtones_saturation": 25]
        p.globalColour = ["grade_saturation": -10]
        p.filmFormatMM = 60
        p.filmFrame = "120"
        p.filmSide = FilmSide.long.rawValue
        p.sideLengthMM = 56
        p.grainActive = false
        p.basicTone = BasicTone(exposure: 1, contrast: 2, highlights: -30, shadows: 4, whites: 5, blacks: -6)
        p.grainSoftness = 1.6
        p.halationActive = false
        p.glareActive = false
        p.scannerSharpeningActive = false
        p.scannerSharpeningStrength = 1.6
#if SILVERPHASE_FILM_DAMAGE_LAB
        p.filmDamage.dust = true
        p.filmDamage.scratches = true
        p.filmDamage.scanCleanliness = .moreTraces
        p.filmDamage.direction = 2
#endif
        p.developmentContrast = 1.2
        p.colorSeparation = 0.8
        p.effects.couplersActive = false
        p.paperGrade = .five
        p.cameraFilter = .red
        p.filmEdge.active = true; p.filmEdge.frameNumber = 17
        p.filmEdge.wideEnabled = true; p.filmEdge.wideLight = 1.2
        p.dateBack.active = true; p.dateBack.customText = "26 10 12"
        p.printBrightnessStops = 0.5
        p.yFilterShift = 0.2
        p.mFilterShift = -0.1
        p.preflashExposure = 0.01
        p.printEffects = false
        p.contrastMask.active = true
        p.contrastMask.highlights = 1.5
        p.effects.grain = 1.4
        p.halationAmount = 2
        p.sceneLatitude.highlightPullBack = 2
        p.sceneLatitude.shadowPullBack = 1
        p.sceneLatitude.highlightPercentile = 99
        // The source's own fit: what must never be pasted.
        p.sceneLatitude.active = true
        p.sceneLatitude.highlightKnee = 0.75
        p.sceneLatitude.highlightRoom = 1.25
        p.sceneLatitude.shadowKnee = -1.5
        p.sceneLatitude.shadowRoom = 0.5
        s.params = p
        s.adjustments.exposure = 1
        s.geometry.crop = CropRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        s.masks = [EditMask.make(.linearGradient)]
        s.solvedEV = 1.23
        s.state = .processed
        return s
    }

    private func target() -> Sidecar {
        var t = Sidecar()
        t.solvedEV = 0.4
        t.decode.temperature = 5100     // this frame's own As Shot numbers
        t.decode.tint = -3
        return t
    }

    private func changed(_ a: Sidecar, _ b: Sidecar) -> Set<String> {
        let la = leaves(a), lb = leaves(b)
        return Set(la.keys.filter { la[$0] != lb[$0] })
    }

    // MARK: - each group writes its own fields and no others

    func testEachGroupAloneChangesOnlyItsOwnFields() {
        let t = target()
        for g in ClipboardGroup.allCases where g != .crop {
            let out = SettingsClip(groups: [g], settings: source(), sourceName: "src").applied(to: t)
            let diff = changed(out, t)
            XCTAssertFalse(diff.isEmpty, "\(g.rawValue) pasted nothing")
            // The one field outside a group a paste may touch: Exposure clears
            // the report of the old meter.
            let allowed = g == .camera ? ["solvedEV"] : []
            for path in diff where !g.paths.contains(where: { owned(path, by: $0) }) && !allowed.contains(path) {
                XCTFail("pasting \(g.rawValue) changed \(path), which it does not own")
            }
        }
    }

    func testNoGroupsChangesNothing() {
        let t = target()
        XCTAssertEqual(SettingsClip(groups: [], settings: source(), sourceName: "src").applied(to: t), t)
    }

    func testAllGroupsLeaveTheFrameItsCropGradeLensAndState() {
        let t = target()
        let out = SettingsClip(groups: Set(ClipboardGroup.allCases), settings: source(), sourceName: "src").applied(to: t)
        XCTAssertEqual(out.geometry, t.geometry)
        XCTAssertEqual(out.adjustments, t.adjustments)
        XCTAssertEqual(out.decode.lensCorrection, t.decode.lensCorrection)
        XCTAssertEqual(out.state, t.state)
    }

    func testCropCopiesOnlyNumericRatioAndFitsTurnedTarget() throws {
        var src = source()
        src.geometry.crop = CropRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8)
        src.geometry.aspect = .free
        src.geometry.flipV = true
        let clip = SettingsClip(items: [.cropRatio], settings: src, sourceName: "src",
                                sourceSize: CGSize(width: 4000, height: 3000))
        XCTAssertEqual(try XCTUnwrap(clip.cropRatio), 1, accuracy: 0.000001)
        // A 4:3 source crop, no matter what the preset label says.
        src.geometry.crop = CropRect(x: 0.1, y: 0.2, width: 0.8, height: 0.8)
        let ratioClip = SettingsClip(items: [.cropRatio], settings: src, sourceName: "src",
                                     sourceSize: CGSize(width: 4000, height: 3000))
        let size = CGSize(width: 6000, height: 4000)
        var t = target()
        t.geometry.crop = CropRect(x: 0.2, y: 0.15, width: 0.56, height: 0.65)
        t.geometry.quarterTurns = 1
        t.geometry.angle = 12
        t.geometry.flipH = true
        let out = ratioClip.applied(to: t, targetSize: size)
        XCTAssertTrue(out.geometry.fits(in: size))
        XCTAssertEqual(out.geometry.centre.x, t.geometry.centre.x, accuracy: 0.000001)
        XCTAssertEqual(out.geometry.centre.y, t.geometry.centre.y, accuracy: 0.000001)
        XCTAssertEqual(out.geometry.angle, 12)
        XCTAssertEqual(out.geometry.quarterTurns, 1)
        XCTAssertTrue(out.geometry.flipH)
        XCTAssertFalse(out.geometry.flipV)
        XCTAssertEqual(out.geometry.crop.height / (out.geometry.crop.width * 1.5), 0.75, accuracy: 0.000001)
        XCTAssertEqual(out.params, t.params)
        XCTAssertEqual(ratioClip.applied(to: out, targetSize: size), out)
        XCTAssertEqual(ratioClip.applied(to: t), t)
    }

    func testFilmEdgeAndDateDoNotCopySourceFraming() throws {
        var src = source()
        src.params.filmEdge.framing = "source framing"
        src.params.dateBack.framing = "source framing"
        let t = target()
        let clip = SettingsClip(items: [.filmEdge, .dateBack], settings: src, sourceName: "src")
        let out = clip.applied(to: t)
        XCTAssertEqual(out.geometry, t.geometry)
        XCTAssertNotEqual(out.params.filmEdge.framing, src.params.filmEdge.framing)
        XCTAssertNotEqual(out.params.dateBack.framing, src.params.dateBack.framing)
    }

    // MARK: - settings, not solved numbers

    func testCopyOffersOnlyNonzeroManualPrepExposureWithoutCopyingMatch() {
        var original = source()
        original.params.cameraTone = CameraTone()
        original.params.selectMeter(EditorMeter.original)
        original.params.cameraTone.matchedCameraExposure = 0.75
        original.params.cameraTone.prepDetail = 12
        var destination = target()
        destination.params.selectMeter(EditorMeter.original)
        destination.params.cameraTone.matchedCameraExposure = -1.25
        destination.params.cameraTone.prepExposure = 0.25

        for offset: Double? in [nil, 0, -0.5, 0.5] {
            original.params.cameraTone.prepExposure = offset
            let request = SettingsCopyRequest(settings: original, sourceName: "legacy.arw",
                                              items: [.prepExposure, .filmMetering, .matchCameraPreview],
                                              sourceSize: nil, supportsCameraMatch: true, isPair: false)
            let copiesOffset = (offset ?? 0) != 0
            XCTAssertEqual(request.offered.contains(.prepExposure), copiesOffset)
            XCTAssertFalse(request.offered.contains(.matchCameraPreview))
            XCTAssertEqual(request.items, copiesOffset ? [.prepExposure, .filmMetering] : [.filmMetering])
            let pasted = SettingsClip(items: request.items, settings: request.settings,
                                      sourceName: request.sourceName).applied(to: destination)
            XCTAssertEqual(pasted.params.cameraTone.prepExposure, copiesOffset ? offset : 0.25)
            XCTAssertEqual(pasted.params.cameraTone.matchedCameraExposure, -1.25)
            XCTAssertEqual(pasted.params.editorMeter, EditorMeter.original)
        }
    }

    func testCameraBrightnessAndManualExposureAreIndependentChoices() {
        var original = source()
        original.params.cameraTone.matchesCameraBrightness = true
        original.params.cameraTone.matchedCameraExposure = 0.8
        original.params.cameraTone.prepExposure = -0.2
        original.params.cameraTone.prepVibrance = 31
        original.params.cameraTone.prepDetail = 12

        var t = target()
        t.params.cameraTone.prepExposure = 0.1
        t.params.cameraTone.prepDetail = 6
        let matching = SettingsClip(items: [.matchCameraPreview], settings: original, sourceName: "src")
        var on = matching.applied(to: t)
        XCTAssertEqual(on.params.cameraTone.matchesCameraBrightness, true)
        XCTAssertNil(on.params.cameraTone.matchedCameraExposure)
        XCTAssertEqual(on.params.cameraTone.prepExposure, 0.1)
        XCTAssertEqual(matching.applied(to: t, supportsCameraMatch: false), t)

        on.params.cameraTone.matchedCameraExposure = 1.2
        let exposure = SettingsClip(items: [.prepExposure], settings: original, sourceName: "src").applied(to: on)
        XCTAssertEqual(exposure.params.cameraTone.prepExposure, -0.2)
        XCTAssertEqual(exposure.params.cameraTone.matchedCameraExposure, 1.2)

        let colour = SettingsClip(items: [.prepVibrance], settings: original, sourceName: "src").applied(to: t)
        XCTAssertEqual(colour.params.cameraTone.prepVibrance, 31)
        XCTAssertEqual(colour.params.cameraTone.prepDetail, 6)
        XCTAssertEqual(colour.params.cameraTone.prepExposure, 0.1)
    }

    func testAsShotWhiteBalancePastesTheWordNotTheSourcesKelvin() {
        var s = source()
        s.decode.whiteBalance = .asShot
        s.decode.temperature = 3400      // the *source* camera's
        let out = SettingsClip(groups: [.camera], settings: s, sourceName: "src").applied(to: target())
        XCTAssertEqual(out.decode.whiteBalance, .asShot)
        XCTAssertEqual(out.decode.temperature, 5100, "As Shot carried the source camera's Kelvin")
        XCTAssertEqual(out.decode.tint, -3)
        XCTAssertEqual(out.params.yFilterShift, target().params.yFilterShift, "capture must not copy enlarger filters")
    }

    func testACustomWhiteBalancePastesItsNumbers() {
        let out = SettingsClip(groups: [.camera], settings: source(), sourceName: "src").applied(to: target())
        XCTAssertEqual(out.decode.whiteBalance, .custom)
        XCTAssertEqual(out.decode.temperature, 3400)
        XCTAssertEqual(out.decode.tint, 12)
    }

    func testExposureClearsTheReportOnlyWhenTheMeterChanges() {
        let filmOnly = SettingsClip(groups: [.film], settings: source(), sourceName: "src").applied(to: target())
        XCTAssertEqual(filmOnly.solvedEV, target().solvedEV)
        XCTAssertEqual(filmOnly.params.exposureCompensationEV, target().params.exposureCompensationEV)
        let changedMeter = SettingsClip(groups: [.camera], settings: source(), sourceName: "src").applied(to: target())
        XCTAssertNil(changedMeter.solvedEV, "the old meter's report survived a change of meter")
        XCTAssertEqual(changedMeter.params.exposureCompensationEV, 1.5)

        var sameMeter = source()
        sameMeter.params.autoExposure = true
        sameMeter.params.autoExposureMethod = FilmParams().autoExposureMethod
        let kept = SettingsClip(groups: [.camera], settings: sameMeter, sourceName: "src").applied(to: target())
        XCTAssertEqual(kept.solvedEV, 0.4, "the report was dropped although the meter is the same")
    }

    /// The defect behind "high-contrast photos blow out": the source's fitted
    /// curve is its own histogram, and must not be pasted.
    func testScenePlacementPastesTheIntentAndNeverTheCurve() {
        let out = SettingsClip(groups: [.camera], settings: source(), sourceName: "src").applied(to: target())
        let l = out.params.sceneLatitude
        XCTAssertEqual(l.highlightPullBack, 2)
        XCTAssertEqual(l.shadowPullBack, 1)
        XCTAssertEqual(l.highlightPercentile, 99)
        let identity = SceneLatitudeSettings()
        XCTAssertFalse(l.active, "the source's curve was pasted as active")
        XCTAssertEqual(l.highlightKnee, identity.highlightKnee)
        XCTAssertEqual(l.highlightRoom, identity.highlightRoom)
        XCTAssertEqual(l.shadowKnee, identity.shadowKnee)
        XCTAssertEqual(l.shadowRoom, identity.shadowRoom)
        XCTAssertTrue(out.placementNeedsFit)
    }

    func testAPlacementWithNoPullBackNeedsNoFit() {
        var s = source()
        s.params.sceneLatitude = SceneLatitudeSettings()
        var t = target()
        t.params.sceneLatitude.active = true
        t.params.sceneLatitude.highlightPullBack = 3
        let out = SettingsClip(groups: [.camera], settings: s, sourceName: "src").applied(to: t)
        XCTAssertEqual(out.params.sceneLatitude, SceneLatitudeSettings())
        XCTAssertFalse(out.placementNeedsFit)
    }

    func testFilmAndPaperKeepsASlideFilmScanned() {
        var s = source()
        s.params.filmStock = "fujifilm_provia_100f"
        s.params.scanFilm = true
        let out = SettingsClip(groups: [.film, .print], settings: s, sourceName: "src").applied(to: target())
        XCTAssertEqual(out.params.filmStock, "fujifilm_provia_100f")
        XCTAssertTrue(out.params.scanFilm)
    }

    // MARK: - the flag on disk

    func testPlacementNeedsFitRoundTripsAndDefaultsToFalse() throws {
        var s = Sidecar()
        s.placementNeedsFit = true
        let back = try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(back.placementNeedsFit)

        let plain = try JSONEncoder().encode(Sidecar())
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("placementNeedsFit"),
                       "a sidecar with nothing pending grew a field")
        XCTAssertFalse(try JSONDecoder().decode(Sidecar.self, from: plain).placementNeedsFit)
    }
}
