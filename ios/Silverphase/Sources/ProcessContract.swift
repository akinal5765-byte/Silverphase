import CoreGraphics
import Foundation

/// Captured from the current desktop FilmParams.default.wire by the desktop
/// contract test; never substitute the engine/reference defaults for the UI.
enum MobileProcessContract {
    struct Frame: Decodable, Sendable { let id: String; let short: Double; let long: Double }
    struct UI: Decodable, Sendable { let frames: [Frame] }
    struct Contract: Decodable, Sendable { let wire: [String: WireValue]; let ui: UI }
    private static let loaded: Result<Contract, Error> = Result {
        guard let url = Bundle.main.url(forResource: "DesktopControlDefaults", withExtension: "json", subdirectory: StockCatalog.resourceDirectory) else {
            throw MobileFailure.message(TDetached("The reference defaults used to compare against the desktop are missing", "缺少与桌面端对照的默认参数", "缺少與桌面端對照的預設參數"))
        }
        return try JSONDecoder().decode(Contract.self, from: Data(contentsOf: url))
    }
    private static let paperGrades: Result<[String: [String: Double]], Error> = Result {
        guard let url = Bundle.main.url(forResource: "paper_grades", withExtension: "json",
                                        subdirectory: StockCatalog.resourceDirectory + "/engine"),
              let table = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        else { return [:] }
        return table["grades"] as? [String: [String: Double]] ?? [:]
    }
    static var defaults: [String: WireValue] { (try? loaded.get().wire) ?? [:] }
    static var frames: [Frame] { (try? loaded.get().ui.frames) ?? [] }
    static let clientDefaults: [String: WireValue] = [
        "_hslEnabled": .bool(true), "_wheelsEnabled": .bool(true), "_globalColourEnabled": .bool(true),
        "film_strength": .double(100),
        "film_concentration": .double(100),
        "film_colour_active": .bool(true),
        "_grainAmount": .double(1), "_grainSoftness": .double(1), "_scannerActive": .bool(false), "_scannerStrength": .double(1),
        "_filmFrame": .string("135"), "_filmSide": .string("short"), "_sideLengthMM": .double(24), "_sideUnit": .string("mm"),
        "_dateOrder": .string("japan"), "_dateWithData": .bool(false), "_whiteBalancePreset": .string("asShot"),
        "_printEffects": .bool(true), "_printBrightnessStops": .double(0), "_diBlue": .bool(false),
        "overscan_format": .string("135"), "overscan_mode": .string("strip"), "overscan_gate": .string("auto"),
        "overscan_holes": .string("white"), "overscan_carrier": .string("none"), "overscan_fog": .double(1),
        "overscan_perf_wear": .double(0),
        "overscan_perf_rim": .double(0),
        "overscan_perf_halo": .double(0),
        "overscan_perf_seed_light": .double(1),
        "_fullScan": .string("strip"), "_wideEnabled": .bool(false),
        "overscan_wide_light": .double(0.7),
        "overscan_wide_angle": .double(0),
        "overscan_wide_depth": .double(0.65),
        "overscan_wide_soft": .double(0.5),
        "overscan_wide_seed": .double(1),
        "overscan_leaks": .double(0), "overscan_frame_number": .double(0), "overscan_camera_seed": .double(1), "overscan_frame_seed": .double(1),
        "date_imprint_style": .string("lcd"), "date_imprint_text": .string(""), "date_imprint_placement": .string("frame"),
        "date_imprint_corner": .string("br"), "date_imprint_ev": .double(3.5), "date_imprint_size": .double(1),
        "date_imprint_inset_x": .double(3), "date_imprint_inset_y": .double(2.4),
    ]
    static let gradingKeys = MixerBand.allKeys + GradeControl.allKeys + ["_hslEnabled", "_wheelsEnabled", "_globalColourEnabled"]
    static let developmentKeys = ["density_curve_gamma"]
    static let emulsionKeys = ["dir_couplers_active", "dir_couplers_amount"]
    static let basicToneKeys = ["basic_contrast", "basic_highlights", "basic_shadows", "basic_whites", "basic_blacks"]
    static let legacyToneKeys = [
        "camera_tone_highlights", "camera_tone_shadows", "camera_tone_whites", "camera_tone_blacks",
    ]
    static let prepToneKeys = [
        "camera_local_tone_brights", "camera_local_tone_darks", "camera_prep_exposure_ev",
        "camera_prep_contrast", "camera_prep_lift", "camera_prep_gain", "camera_prep_detail",
        "camera_prep_vibrance", "camera_prep_saturation",
    ]
    static let cameraToneKeys = ["basic_exposure_ev"] + basicToneKeys + legacyToneKeys + prepToneKeys
    static let cameraToneRange = -100.0...100.0

    static let steps: [String: Double] = [
        "basic_exposure_ev": 0.05, "basic_contrast": 1, "basic_highlights": 1,
        "basic_shadows": 1, "basic_whites": 1, "basic_blacks": 1,
        "scan_exposure_ev": 0.05, "scan_warmth": 1, "scan_tint": 1, "scan_contrast": 1, "scan_softness": 1,
        "camera_prep_exposure_ev": 0.05, "_temperature": 100, "_tint": 5, "exposure_compensation_ev": 1.0 / 3,
        "_grainAmount": 0.1, "grain_size_scale": 0.1, "_grainSoftness": 0.1,
        "halation_headroom_ev": 0.1, "halation_amount": 0.1, "halation_scatter_amount": 0.1, "density_curve_gamma": 0.05,
        "dir_couplers_amount": 0.05, "print_contrast": 0.05, "y_filter_shift": 1, "m_filter_shift": 1,
        "preflash_exposure": 0.005, "_scannerStrength": 0.1, "glare_amount": 0.1,
        "camera_diffusion_strength": 0.125, "enlarger_diffusion_strength": 0.125,
        "camera_diffusion_range": 0.1, "enlarger_diffusion_range": 0.1, "overscan_frame_number": 1,
    ]

    static func ownGrain(_ id: String) -> Double {
        switch StockCatalog.canonicalID(id) {
        case "kodak_tri_x_400": 1.70
        case "ilford_hp5_plus_400": 1.49
        case "kodak_tmax_100": 0.74
        case "fujifilm_neopan_acros_100_ii": 0.64
        default: 1
        }
    }
    static func scanSharpeningEnabled(_ recipe: [String: WireValue]) -> Bool {
        if let enabled = recipe["_scannerActive"]?.boolValue { return enabled }
        // A persisted wire-only strength describes an explicit legacy recipe.
        return (recipe["scanner_sharpening_amount"]?.doubleValue ?? 0) > 0
    }
    static func wideEnabled(_ recipe: [String: WireValue]) -> Bool {
        recipe["_wideEnabled"]?.boolValue ?? (recipe["overscan_active"]?.boolValue == true &&
            (recipe["overscan_wide_light"]?.doubleValue ?? 0) > 0)
    }

    static func rendersFilmColour(_ recipe: [String: WireValue]) -> Bool {
        recipe["film_colour_active"]?.boolValue != false && (recipe["film_strength"]?.doubleValue ?? 100) > 0
    }

    static func mixesFilm(_ recipe: [String: WireValue]) -> Bool {
        rendersFilmColour(recipe) && (recipe["film_strength"]?.doubleValue ?? 100) < 100 &&
            !(recipe["digital_intermediate"]?.boolValue == true && recipe["scan_film"]?.boolValue != true)
    }

    static func filmFormatMM(_ recipe: [String: WireValue], aspect: Double) -> WireValue {
        let side = recipe["_filmSide"]?.stringValue ?? "short"
        let length = recipe["_sideLengthMM"]?.doubleValue ?? 24
        return .double(min(200, max(4, side == "long" ? length : length * max(aspect, 1 / max(0.001, aspect)))))
    }

    static func wire(_ recipe: [String: WireValue], aspect: Double) throws -> [String: WireValue] {
        var values = try loaded.get().wire
        for (key, value) in recipe where !key.hasPrefix("_") { values[key] = value }
        values[MobileCameraPrep.exposure] = .double(rendersFilmColour(recipe) ? MobileCameraPrep.totalExposure(recipe) : (recipe[MobileCameraPrep.exposure]?.doubleValue ?? 0).clamped(to: MobileCameraPrep.range))
        func number(_ key: String, _ fallback: Double) -> Double { recipe[key]?.doubleValue ?? fallback }
        func bool(_ key: String, _ fallback: Bool) -> Bool { recipe[key]?.boolValue ?? fallback }
        let film = values["film_stock"]?.stringValue ?? "kodak_portra_400"
        let positive = StockCatalog.shared.stock(film)?.isPositive == true
        let paper = values["print_stock"]?.stringValue ?? "kodak_supra_endura"
        let calibrated = StockCatalog.shared.stock(paper)?.supportsHighlightExpansion != false
        let upstreamBW = ownGrain(film) != 1
        let scan = positive || values["scan_film"]?.boolValue == true
        values["film_colour_active"] = .bool(rendersFilmColour(recipe))
        values["film_match_ev"] = .double(mixesFilm(recipe) ? MobileCameraPrep.startingExposure(recipe) : 0)
        let di = values["film_colour_active"]?.boolValue != false && !scan && values["digital_intermediate"]?.boolValue == true
        if !rendersFilmColour(recipe) { values["auto_exposure"] = .bool(false); values["scene_latitude_active"] = .bool(false) }
        values["scan_film"] = .bool(scan)
        let digital = rendersFilmColour(recipe) && !scan && !di && bool("digital_scan", false)
        if !scan && !bool("digital_intermediate", false) && bool("digital_scan", false) && number("film_strength", 100) <= 0 {
            values["grain_active"] = .bool(false)
            values["halation_active"] = .bool(false)
        }
        values["digital_scan"] = .bool(digital)
        values["digital_intermediate"] = .bool(di)
        for key in MixerBand.allKeys {
            let amount = bool("_hslEnabled", true) ? number(key, 0).clamped(to: -100...100) : 0
            values[key] = .double(amount)
        }
        for key in GradeControl.allKeys {
            let toggle = GradeControl.globalKeys.contains(key) ? "_globalColourEnabled" : "_wheelsEnabled"
            let amount = bool(toggle, true) ? number(key, 0).clamped(to: GradeControl.range(key)) : 0
            values[key] = .double(amount)
        }
        values["digital_intermediate_blue_compensation"] = .bool(di && bool("_diBlue", false))
        values["grain_amount"] = .double(min(2, number("_grainAmount", recipe["grain_amount"]?.doubleValue.map { $0 / ownGrain(film) } ?? 1) * ownGrain(film)))
        values["grain_softness"] = .double(number("_grainSoftness", number("grain_softness", 0.65) / 0.65) * 0.65)
        values["grain_sublayers_active"] = .bool(!upstreamBW && values["grain_active"]?.boolValue == true && values["grain_sublayers_active"]?.boolValue == true)
        values["scanner_sharpening_amount"] = .double(!di && scanSharpeningEnabled(recipe) ? 0.7 * number("_scannerStrength", number("scanner_sharpening_amount", 0.7) / 0.7) : 0)
        if let stops = recipe["_printBrightnessStops"]?.doubleValue { values["print_exposure"] = .double(pow(2, -stops)) }
        let effects = bool("_printEffects", true)
        values["glare_active"] = .bool(!scan && !di && !digital && effects && values["glare_active"]?.boolValue == true)
        if !effects { values["preflash_exposure"] = .double(0) }
        values["extended_dynamic_range"] = .bool(!scan && !di && !digital && calibrated && values["extended_dynamic_range"]?.boolValue == true)
        if scan || di || digital { values["enlarger_diffusion_active"] = .bool(false) }
        if di || digital { values["scene_latitude_active"] = .bool(false) }
        if recipe["film_format_mm"] == nil || recipe["_filmFrame"] != nil || recipe["_filmSide"] != nil {
            values["film_format_mm"] = filmFormatMM(recipe, aspect: aspect)
        }
        if paper == "ilford_multigrade_iv_rc", !scan, !di, !digital {
            if let grade = try paperGrades.get()[recipe["_paperGrade"]?.stringValue ?? "2"] {
                for key in ["m_filter_neutral", "y_filter_neutral", "c_filter_neutral"] { if let v = grade[key] { values[key] = .double(v) } }
                values["print_exposure"] = .double(min(20, max(0.05, (values["print_exposure"]?.doubleValue ?? 1) * (grade["print_exposure"] ?? 1))))
                values["m_filter_shift"] = .double(0); values["y_filter_shift"] = .double(0)
            }
        }
        // Off stages still show their desktop defaults before first activation.
        for (key, value) in clientDefaults where !key.hasPrefix("_") && values[key] == nil { values[key] = value }
        values["overscan_wide_light"] = .double(wideEnabled(recipe) ? number("overscan_wide_light", 0.7) : 0)
        if recipe["overscan_format"]?.stringValue == "135_full_67" {
            values["overscan_mode"] = .string(recipe["_fullScan"]?.stringValue == "center24" ? "center24" : "strip")
            values["overscan_gate"] = .string("square")
        }
        if values["overscan_mode"]?.stringValue != "strip" { values["overscan_carrier"] = .string("none") }
        return values
    }
}

/// The stored prep exposure is a manual offset while matching is enabled.
enum MobileCameraPrep {
    static let exposure = "camera_prep_exposure_ev"
    static let match = "_matchCameraBrightness"
    static let baseline = "_matchedCameraExposure"
    static let limited = "_matchedCameraHighlightLimited"
    static let failure = "_cameraBrightnessMatchFailure"
    static let decodeStamp = "_matchedCameraDecode"
    static let resultKeys = [baseline, limited, failure, decodeStamp]

    static func invalidateDecode(_ stamp: String, in recipe: inout [String: WireValue],
                                 holdingFrom start: [String: WireValue]? = nil) {
        guard enabled(recipe),
              recipe[decodeStamp]?.stringValue != MobileRAWInput.matchStamp(stamp, recipe: start ?? recipe) else { return }
        for key in resultKeys { recipe[key] = nil }
    }
    static let range = -CameraBrightnessFit.limit...CameraBrightnessFit.limit

    static func enabled(_ recipe: [String: WireValue]) -> Bool { recipe[match]?.boolValue == true }

    static func needsMatch(_ recipe: [String: WireValue]) -> Bool {
        MobileProcessContract.rendersFilmColour(recipe) && enabled(recipe)
            && recipe["digital_intermediate"]?.boolValue != true
            && recipe[baseline] == nil && recipe[failure] == nil
    }

    static func selectMeter(_ id: String, in recipe: inout [String: WireValue]) {
        guard id != EditorMeter.legacy else { return }
        recipe[match] = id == EditorMeter.original ? .bool(true) : nil
        for key in resultKeys { recipe[key] = nil }
        let automatic = id != EditorMeter.original && id != EditorMeter.manual
        recipe["auto_exposure"] = .bool(automatic)
        if automatic { recipe["auto_exposure_method"] = .string(id) }
    }

    static func invalidateMatch(from old: [String: WireValue], in recipe: inout [String: WireValue]) {
        guard enabled(recipe) else { return }
        let keys = ["auto_exposure", "film_stock", "print_stock", "scan_film", "digital_intermediate", "digital_scan", "_temperature", "_tint", "_lens"]
        if keys.contains(where: { old[$0] != recipe[$0] }) {
            for key in resultKeys { recipe[key] = nil }
        }
    }

    static func startingExposure(_ recipe: [String: WireValue]) -> Double {
        MobileProcessContract.rendersFilmColour(recipe) && enabled(recipe) ? (recipe[baseline]?.doubleValue ?? 0).clamped(to: range) : 0
    }

    static func totalExposure(_ recipe: [String: WireValue]) -> Double {
        (startingExposure(recipe) + (recipe[exposure]?.doubleValue ?? 0)).clamped(to: range)
    }

    static func setEnabled(_ enabled: Bool, in recipe: inout [String: WireValue]) {
        guard enabled != self.enabled(recipe) else { return }
        let total = enabled ? 0 : totalExposure(recipe)
        recipe[match] = enabled ? .bool(true) : nil
        recipe[exposure] = total == 0 ? nil : .double(total)
        for key in resultKeys { recipe[key] = nil }
    }
}
