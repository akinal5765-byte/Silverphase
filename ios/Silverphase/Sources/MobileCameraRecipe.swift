import Foundation

// Shared by capture, the editor and the lock-screen handoff. These select the
// film pipeline's metering, exposure compensation and diffusion, independently of AVFoundation exposure.
//
// `title` is `@MainActor` because the copy comes from `T(_:_:_:)`, which reads
// the language setting; every use of it is in a view or a capture-chrome label.
// The wire values (`rawValue`) are untouched by translation — they are what the
// sidecar and the engine read.
enum MobileMeteringMode: String, CaseIterable, Codable, Sendable {
    case sourceBrightness = "match_original"
    case custom, balanced, center, protect_highlights, protect_shadows, center_weighted

    /// The preview and processed captures already have an input exposure.
    /// Only a RAW still has a reference render to fit after capture.
    var usesFilmMeter: Bool { self != .sourceBrightness && self != .custom }

    @MainActor var title: String {
        switch self {
        case .sourceBrightness: T("Use Original Brightness", "以原片亮度为基准", "以原片亮度為基準")
        case .custom:
            T("Auto exposure off (RAW baseline)", "关闭胶片自动测光", "關閉膠片自動測光")
        case .balanced: T("Balanced", "均衡", "均衡")
        case .center: T("Center", "中央主体", "中央主體")
        case .protect_highlights: T("Protect highlights", "保护高光", "保護高光")
        case .protect_shadows: T("Protect shadows", "保护阴影", "保護陰影")
        case .center_weighted: T("Center weighted", "中央加权", "中央加權")
        }
    }
}

enum MobileDiffusionFilter: String, CaseIterable, Codable, Sendable {
    case off, glimmerglass, black_pro_mist, pro_mist, cinebloom

    /// The four filters keep the brand names they are sold under, and the two
    /// Pro-Mist densities are named — which is the line the desktop table
    /// draws too (its 简体 column says 黑柔 / 白柔). Translating
    /// `Black Pro-Mist` into words would invent a product; leaving the
    /// densities in English would leave a Chinese reader with nothing to tell
    /// the two apart but the word "Black".
    @MainActor var title: String {
        switch self {
        case .off: T("Off", "关闭", "關閉")
        case .glimmerglass: "Glimmerglass"
        case .black_pro_mist: T("Black Pro-Mist", "黑柔", "黑柔")
        case .pro_mist: T("Pro-Mist", "白柔", "白柔")
        case .cinebloom: "CineBloom"
        }
    }
}

/// Long-to-short side presets. The preview connection and the oriented
/// still can have different axes, so resolve each in its own coordinates.
enum MobileCameraAspect: String, CaseIterable, Codable, Sendable {
    case original, square = "1:1", fiveFour = "5:4", fourThree = "4:3"
    case sevenFive = "7:5", threeTwo = "3:2", sixteenNine = "16:9"
    case twoOne = "2:1", cinema = "2.35:1", xpan = "XPan"

    func ratio(for source: Double) -> Double {
        let landscape: Double
        switch self {
        case .original: return source
        case .square: return 1
        case .fiveFour: landscape = 5.0 / 4
        case .fourThree: landscape = 4.0 / 3
        case .sevenFive: landscape = 7.0 / 5
        case .threeTwo: landscape = 3.0 / 2
        case .sixteenNine: landscape = 16.0 / 9
        case .twoOne: landscape = 2
        case .cinema: landscape = 2.35
        case .xpan: landscape = 65.0 / 24
        }
        return source < 1 ? 1 / landscape : landscape
    }
}

struct MobileCameraRecipe: Codable, Equatable, Hashable, Sendable {
    static let defaultPrefersRAW = true
    static let defaultPrefers12MP = true
    static let exposureCompensationRange: ClosedRange<Double> = -4...4
    static let defaultFilmID = "kodak_portra_400"
    // Optional so captures from earlier extension versions remain readable.
    var filmID: String? = nil
    var metering: MobileMeteringMode = .sourceBrightness
    var diffusion: MobileDiffusionFilter = .off
    var exposureCompensationEV: Double? = nil
    var cropZoom: Double? = nil
    var outputAspect: MobileCameraAspect? = nil
    // Square front-camera originals have no long edge to tell us which
    // axis of the viewfinder the selected frame followed at exposure.
    var squareSourceSwapsAxes: Bool? = nil
    var prefersRAW: Bool? = nil
    var prefers12MP: Bool? = nil

    // Absent in older journals, app contexts and locked-camera sidecars.
    // Keep switches separate so disabling an effect preserves the chosen amount.
    var halationEnabled: Bool? = nil
    var halationAmount: Double? = nil
    var grainEnabled: Bool? = nil
    var grainMultiplier: Double? = nil
    var diffusionStrength: Double? = nil

    static let halationRange = 0.1...4.0
    static let grainRange = 0.1...2.0
    static let diffusionRange = 0.125...2.0

    private func bounded(_ value: Double?, in range: ClosedRange<Double>, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    var resolvedHalation: Double { bounded(halationAmount, in: Self.halationRange, fallback: 1) }
    var resolvedGrain: Double { bounded(grainMultiplier, in: Self.grainRange, fallback: 1) }
    var resolvedDiffusion: Double { bounded(diffusionStrength, in: Self.diffusionRange, fallback: 0.5) }

    // Never invalidate a colour table or wait for a frame to reflect a
    // still-only edit. Only the native preview computes spatial halation.
    func viewfinderRecipe(native: Bool) -> Self {
        var recipe = self
        recipe.grainEnabled = nil
        recipe.grainMultiplier = nil
        if !native { recipe.halationEnabled = nil }
        if recipe.halationEnabled != true { recipe.halationAmount = nil }
        if diffusion == .off { recipe.diffusionStrength = nil }
        return recipe
    }

    var withoutExposureCompensation: Self {
        var recipe = self
        recipe.exposureCompensationEV = nil
        return recipe
    }

    var resolvedExposureCompensationEV: Double? {
        guard let exposureCompensationEV, exposureCompensationEV.isFinite else { return nil }
        let range = Self.exposureCompensationRange
        return min(max(exposureCompensationEV, range.lowerBound), range.upperBound)
    }

    static func sidecar(for original: URL) -> URL {
        original.appendingPathExtension("camera.json")
    }

#if SILVERPHASE_APP
    func captureGeometry(sourceAspect: Double) -> MobileGeometry {
        let zoom = cropZoom.flatMap { $0.isFinite && $0 > 1 ? $0 : nil } ?? 1
        var geometry = Geometry()
        var width = 1 / zoom, height = width
        if let outputAspect, outputAspect != .original, sourceAspect.isFinite, sourceAspect > 0 {
            let oriented = outputAspect.ratio(for: sourceAspect)
            let target = sourceAspect == 1 && squareSourceSwapsAxes == true ? 1 / oriented : oriented
            width *= min(1, target / sourceAspect)
            height *= min(1, sourceAspect / target)
            // Keep existing editor locks where supported. Custom panoramas
            // remain ordinary editable rectangles in the current file format.
            geometry.aspect = CropAspect.allCases.first { $0.fixedRatio == target } ?? .free
        }
        geometry.crop = CropRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
        return MobileGeometry(value: geometry)
    }

    var values: [String: WireValue] {
        var result: [String: WireValue] = [
            "auto_exposure": .bool(metering.usesFilmMeter),
            "camera_diffusion_active": .bool(diffusion != .off),
            "camera_diffusion_strength": .double(resolvedDiffusion),
            "camera_diffusion_range": .double(1),
        ]
        if let halationEnabled { result["halation_active"] = .bool(halationEnabled) }
        if halationAmount != nil { result["halation_amount"] = .double(resolvedHalation) }
        if let grainEnabled { result["grain_active"] = .bool(grainEnabled) }
        // The editor multiplies by the selected stock's own grain exactly once.
        if grainMultiplier != nil { result["_grainAmount"] = .double(resolvedGrain) }
        if let ev = resolvedExposureCompensationEV {
            result["exposure_compensation_ev"] = .double(ev)
        }
        if metering.usesFilmMeter { result["auto_exposure_method"] = .string(metering.rawValue) }
        if diffusion != .off { result["camera_diffusion_family"] = .string(diffusion.rawValue) }
        return result
    }
#endif
}
