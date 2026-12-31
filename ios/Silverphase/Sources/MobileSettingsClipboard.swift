import Foundation

/// Copy user intent, never resolved meter/scene/EXIF values. Each selected
/// group replaces its overrides, including removing overrides absent at source.
enum MobileClipboardGroup: String, CaseIterable, Identifiable, Sendable {
    case camera, film, development, print, output, grading
#if SILVERPHASE_FILM_DAMAGE_LAB
    case filmDamage
#endif
    case filmEdge, geometry
    var id: String { rawValue }
    static let defaults = Set(allCases.filter { $0 != .geometry })
    /// The group's name in the clipboard sheet. `@MainActor` for the same
    /// reason `MobileStage.title` is: the copy comes from the language setting.
    @MainActor var title: String {
        switch self {
        case .camera: MobileStage.camera.title
        case .film: MobileStage.film.title
        case .development: T("Development", "显影", "顯影")
        case .print: MobileStage.print.title
        case .output: T("Scan", "扫描", "掃描")
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .filmDamage: ProcessControls.Copy.filmDamage
#endif
        case .grading: MobileStage.grading.title
        case .filmEdge: MobileStage.filmEdge.title
        case .geometry: T("Crop ratio", "裁切比例", "裁切比例")
        }
    }
    @MainActor var detail: String {
        switch self {
        case .camera:
            T("Metering, exposure, basic tone, white balance, filters and scene placement.", "测光、曝光、基础影调、白平衡、滤镜与场景置位。", "測光、曝光、基礎影調、白平衡、濾鏡與場景置位。")
        case .film:
            T("Film stock, strength, emulsion, film size, grain and halation.", "胶片型号、模拟强度、乳剂特性、胶片尺寸、颗粒与光晕。", "膠片型號、模擬強度、乳劑特性、膠片尺寸、顆粒與光暈。")
        case .development:
            ProcessControls.Copy.developmentContrast
        case .print:
            T("Development, imaging process and scanning.", "显影、成像工艺与扫描。", "顯影、成像工藝與掃描。")
        case .output:
            T("Scan sharpening, paper glare and highlight expansion.", "扫描锐化、相纸眩光与高光层次展开。", "掃描銳化、相紙眩光與高光層次展開。")
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .filmDamage:
            T("Copies the selected settings with a new pattern for each photo.", "复制所选设置，每张照片上的痕迹会重新生成。", "複製所選設定，每張照片上的痕跡會重新產生。")
#endif
        case .grading: GradeTool.summary
        case .filmEdge:
            T("Format, edges, fog, light leaks and the date back; an automatic date comes from the target photo.", "画幅、片边、灰雾、全片与边缘漏光及日期后背；自动日期取目标照片。", "畫幅、片邊、灰霧、全片與邊緣漏光及日期背；自動日期取目標照片。")
        case .geometry:
            T("Copies the aspect ratio only, following the target's orientation; the target's crop centre, straightening, rotation and flip are kept.", "仅复制宽高比例，横竖跟随目标；保留目标的构图中心、校直、旋转与翻转。", "僅複製寬高比例，橫豎跟隨目標；保留目標的構圖中心、校直、旋轉與翻轉。")
        }
    }
    var items: [MobileClipboardItem] { MobileClipboardItem.allCases.filter { $0.group == self } }
    var keys: Set<String> { Set(items.flatMap(\.keys)) }

    static var pickerRoots: [Self] {
        allCases.filter { group in !allCases.contains { $0.pickerChildren.contains(group) } }
    }
    var pickerChildren: [Self] {
        if self == .print { return [.development, .output] }
#if SILVERPHASE_FILM_DAMAGE_LAB
        if self == .filmEdge { return [.filmDamage] }
#endif
        return []
    }
    var pickerItems: [MobileClipboardItem] { items + pickerChildren.flatMap(\.pickerItems) }
}

enum MobileClipboardItem: String, CaseIterable, Identifiable, Sendable {
    var id: String { rawValue }
    static let defaults = Set(MobileClipboardGroup.defaults.flatMap(\.items))

    static let optical: Set<Self> = [.paper, .enlargerExposure, .paperContrast, .paperGrade, .yellow, .magenta,
                                     .printEffects, .preflash, .enlargerDiffusion, .paperGlare, .paperGlareStrength, .highlightExpansion]
    static let digital: Set<Self> = [.scanExposure, .scanContrast, .scanTransition, .scanWarmth, .scanTint]

    /// Both copy and presets describe the visible settings, not dormant film/paper values.
    static func route(in recipe: [String: WireValue], stock: Stock?) -> DarkroomRoute {
        .resolve(direct: stock?.isPositive == true || recipe["scan_film"]?.boolValue == true,
                 cineon: recipe["digital_intermediate"]?.boolValue == true,
                 digital: recipe["digital_scan"]?.boolValue == true)
    }

    static func offered(for source: MobilePhoto) -> Set<Self> {
        var result = Set(allCases)
        result.remove(.matchCameraPreview) // Metering owns the matching mode, not its fitted EV.
        if (source.recipe[MobileCameraPrep.exposure]?.doubleValue ?? 0) == 0 { result.remove(.prepExposure) }
        if (source.recipe["exposure_compensation_ev"]?.doubleValue ?? 0) == 0 { result.remove(.filmExposure) }
        if !MobileProcessContract.prepToneKeys.contains(where: { (source.recipe[$0]?.doubleValue ?? 0) != 0 }) {
            result.subtract([.brights, .darks, .contrast, .lift, .gain, .midtones, .colourBoost, .saturation])
        }
        if !source.isRAWSource {
            result.subtract([.matchCameraPreview, .whiteBalance])
        }
        if source.recipe["digital_intermediate"]?.boolValue == true {
            result.remove(.matchCameraPreview)
        }
        if !MobileProcessContract.legacyToneKeys.contains(where: { source.recipe[$0] != nil }) {
            result.remove(.legacyTone)
        }
        if (source.recipe["_placementHighlight"]?.doubleValue ?? 0) <= 0 &&
            (source.recipe["_placementShadow"]?.doubleValue ?? 0) <= 0 {
            result.remove(.legacyPlacement)
        }
        // Match what Darkroom can actually edit for this source. Do not
        // transport dormant paper/scan settings when using Select All.
        let recipe = source.recipe
        let stock = StockCatalog.shared.stock(recipe["film_stock"]?.stringValue ?? "kodak_portra_400")
        let paper = recipe["print_stock"]?.stringValue ?? "kodak_supra_endura"
        let route = route(in: recipe, stock: stock)
        if !MobileProcessContract.rendersFilmColour(recipe) {
            result.subtract(optical.union(digital).union([.method, .developmentContrast, .dirEffect, .scannerSharpening, .scannerStrength]))
        } else {
            if route != .paper { result.subtract(optical) }
            else if paper == "ilford_multigrade_iv_rc" { result.subtract([.yellow, .magenta, .highlightExpansion]) }
            else { result.remove(.paperGrade) }
            if StockCatalog.shared.stock(paper)?.supportsHighlightExpansion == false { result.remove(.highlightExpansion) }
            if route != .digital { result.subtract(digital) }
            if stock?.isMonochrome == true { result.subtract([.scanWarmth, .scanTint, .dirEffect]) }
            if route == .cineon { result.subtract([.hsl, .wheels, .globalColour, .scannerSharpening, .scannerStrength]) }
            // A reversal stock implies direct output; it is not an explicit
            // request to change another negative's method.
            if stock?.isPositive == true { result.remove(.method) }
        }
        return result
    }

    case matchCameraPreview
    case basicExposure, basicContrast, basicHighlights, basicShadows, basicWhites, basicBlacks
    case prepExposure
    case brights
    case darks
    case contrast
    case lift
    case gain
    case midtones
    case colourBoost
    case saturation
    case legacyTone
    case whiteBalance
    case colourFilter
    case cameraDiffusion
    case legacyPlacement
    case filmStock
    case filmColour
    case hsl, wheels, globalColour
    case metering
    case filmExposure
    case wideLeak
    case filmFormat
    case grain
    case halation
    case scatter
    case developmentContrast
    case dirEffect
    case method, scanExposure, scanContrast, scanTransition, scanWarmth, scanTint
    case paper
    case enlargerExposure
    case paperContrast
    case paperGrade
    case yellow
    case magenta
    case printEffects
    case preflash
    case enlargerDiffusion
    case scannerSharpening
    case scannerStrength
    case paperGlare
    case paperGlareStrength
    case highlightExpansion
#if SILVERPHASE_FILM_DAMAGE_LAB
    case damageDust
    case damageCleanliness
    case damageScratches
    case damageAdvance
#endif
    case filmEdge
    case edgeFormat
    case edgeRendering
    case edgeGate
    case edgeHoles
    case edgeCarrier
    case edgeFrameNumber
    case edgeFog
    case edgeLeaks
    case edgeBody
    case edgeAdvance
    case dateBack
    case cropRatio

    var group: MobileClipboardGroup {
        switch self {
        case .basicExposure, .basicContrast, .basicHighlights, .basicShadows, .basicWhites, .basicBlacks: .camera
        case .matchCameraPreview, .prepExposure, .brights, .darks, .contrast,
             .lift, .gain, .midtones, .colourBoost, .saturation,
             .legacyTone, .whiteBalance, .colourFilter, .cameraDiffusion, .legacyPlacement: .camera
        case .metering, .filmExposure: .camera
        case .filmStock, .filmColour, .filmFormat,
             .grain, .halation, .scatter: .film
        case .developmentContrast: .development
        case .dirEffect: .film
        case .method, .scanExposure, .scanContrast, .scanTransition, .scanWarmth, .scanTint,
             .paper, .enlargerExposure, .paperContrast, .paperGrade, .yellow,
             .magenta, .printEffects, .preflash, .enlargerDiffusion: .print
        case .scannerSharpening, .scannerStrength, .paperGlare, .paperGlareStrength, .highlightExpansion: .output
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .damageDust, .damageCleanliness, .damageScratches, .damageAdvance: .filmDamage
#endif
        case .hsl, .wheels, .globalColour: .grading
        case .wideLeak, .filmEdge, .edgeFormat, .edgeRendering, .edgeGate, .edgeHoles,
             .edgeCarrier, .edgeFrameNumber, .edgeFog, .edgeLeaks, .edgeBody, .edgeAdvance, .dateBack: .filmEdge
        case .cropRatio: .geometry
        }
    }

    var keys: Set<String> {
        switch self {
        case .matchCameraPreview: [MobileCameraPrep.match]
        case .basicExposure: ["basic_exposure_ev"]
        case .basicContrast: ["basic_contrast"]
        case .basicHighlights: ["basic_highlights"]
        case .basicShadows: ["basic_shadows"]
        case .basicWhites: ["basic_whites"]
        case .basicBlacks: ["basic_blacks"]
        case .prepExposure: [MobileCameraPrep.exposure]
        case .brights: ["camera_local_tone_brights"]
        case .darks: ["camera_local_tone_darks"]
        case .contrast: ["camera_prep_contrast"]
        case .lift: ["camera_prep_lift"]
        case .gain: ["camera_prep_gain"]
        case .midtones: ["camera_prep_detail"]
        case .colourBoost: ["camera_prep_vibrance"]
        case .saturation: ["camera_prep_saturation"]
        case .legacyTone: Set(MobileProcessContract.legacyToneKeys)
        case .whiteBalance: ["_whiteBalancePreset", "_temperature", "_tint"]
        case .colourFilter: ["camera_filter"]
        case .cameraDiffusion: ["camera_diffusion_active", "camera_diffusion_family", "camera_diffusion_strength", "camera_diffusion_range"]
        case .legacyPlacement: ["_placementHighlight", "_placementShadow"]
        case .filmStock: ["film_stock"]
        case .hsl: Set(MixerBand.allKeys + ["_hslEnabled"])
        case .wheels: Set(GradeControl.wheelKeys + ["_wheelsEnabled"])
        case .globalColour: Set(GradeControl.globalKeys + ["_globalColourEnabled"])
        case .filmColour: ["film_colour_active", "film_concentration", "film_strength"]
        case .metering: ["auto_exposure", "auto_exposure_method"]
        case .filmExposure: ["exposure_compensation_ev"]
        case .filmFormat: ["film_format_mm", "_filmFrame", "_filmSide", "_sideLengthMM", "_sideUnit"]
        case .grain: ["grain_active", "grain_sublayers_active", "_grainAmount", "grain_amount", "grain_size_scale", "_grainSoftness", "grain_softness"]
        case .halation: ["halation_active", "antihalation_mode", "halation_headroom_ev", "halation_amount"]
        case .scatter: ["halation_scatter_amount"]
        case .developmentContrast: ["density_curve_gamma"]
        case .dirEffect: ["dir_couplers_active", "dir_couplers_amount"]
        case .method: ["scan_film", "digital_intermediate", "digital_scan"]
        case .paper: ["print_stock"]
        case .scanExposure: ["scan_exposure_ev"]
        case .scanContrast: ["scan_contrast"]
        case .scanTransition: ["scan_softness"]
        case .scanWarmth: ["scan_warmth"]
        case .scanTint: ["scan_tint"]
        case .enlargerExposure: ["_printBrightnessStops", "print_exposure"]
        case .paperContrast: ["print_contrast"]
        case .paperGrade: ["_paperGrade", "c_filter_neutral", "m_filter_neutral", "y_filter_neutral"]
        case .yellow: ["y_filter_shift"]
        case .magenta: ["m_filter_shift"]
        case .printEffects: ["_printEffects"]
        case .preflash: ["preflash_exposure"]
        case .enlargerDiffusion: ["enlarger_diffusion_active", "enlarger_diffusion_family", "enlarger_diffusion_strength", "enlarger_diffusion_range"]
        case .scannerSharpening: ["_scannerActive"]
        case .scannerStrength: ["_scannerStrength"]
        case .paperGlare: ["glare_active"]
        case .paperGlareStrength: ["glare_amount"]
        case .highlightExpansion: ["extended_dynamic_range"]
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .damageDust: [MobileFilmDamageRecipe.dust]
        case .damageCleanliness: [MobileFilmDamageRecipe.cleanliness]
        case .damageScratches: [MobileFilmDamageRecipe.scratches]
        case .damageAdvance: [MobileFilmDamageRecipe.transport]
#endif
        case .filmEdge: ["overscan_active"]
        case .edgeFormat: ["overscan_format"]
        case .edgeRendering: ["overscan_mode", "_fullScan"]
        case .edgeGate: ["overscan_gate"]
        case .edgeHoles: ["overscan_perf_wear", "overscan_holes"]
        case .edgeCarrier: ["overscan_carrier"]
        case .edgeFrameNumber: ["overscan_frame_number"]
        case .edgeFog: ["overscan_fog"]
        case .wideLeak: ["_wideEnabled", "overscan_wide_seed", "overscan_wide_soft", "overscan_wide_depth", "overscan_wide_angle", "overscan_wide_light"]
        case .edgeLeaks: ["overscan_perf_seed_light", "overscan_perf_halo", "overscan_perf_rim", "overscan_leaks"]
        case .edgeBody: ["overscan_camera_seed"]
        case .edgeAdvance: ["overscan_frame_seed"]
        case .dateBack: ["date_imprint_active", "date_imprint_text", "date_imprint_style", "date_imprint_placement", "date_imprint_ev", "date_imprint_size", "date_imprint_corner", "date_imprint_inset_x", "date_imprint_inset_y", "_dateOrder", "_dateWithData"]
        case .cropRatio: []
        }
    }

    // Photo-specific date text and captured placement aren't durable looks.
    var retainedByPreset: Bool { self != .dateBack && self != .legacyPlacement && self != .matchCameraPreview }
    var presetKeys: Set<String> {
        keys.union(self == .metering ? [MobileCameraPrep.match] :
            self == .scannerSharpening || self == .scannerStrength ? ["scanner_sharpening_amount"] : [])
    }

    @MainActor var title: String {
        switch self {
        case .matchCameraPreview: ProcessControls.Copy.matchCameraPreview
        case .basicExposure: ProcessControls.Copy.basicExposure
        case .basicContrast: ProcessControls.Copy.basicContrast
        case .basicHighlights: ProcessControls.Copy.basicHighlights
        case .basicShadows: ProcessControls.Copy.basicShadows
        case .basicWhites: ProcessControls.Copy.basicWhites
        case .basicBlacks: ProcessControls.Copy.basicBlacks
        case .prepExposure: ProcessControls.Copy.prepExposure
        case .brights: ProcessControls.Copy.brights
        case .darks: ProcessControls.Copy.darks
        case .contrast: ProcessControls.Copy.contrast
        case .lift: ProcessControls.Copy.lift
        case .gain: ProcessControls.Copy.gain
        case .midtones: ProcessControls.Copy.midtones
        case .colourBoost: ProcessControls.Copy.colourBoost
        case .saturation: ProcessControls.Copy.saturation
        case .legacyTone: ProcessControls.Copy.legacyTone
        case .whiteBalance: ProcessControls.Copy.whiteBalance
        case .colourFilter: ProcessControls.Copy.colourFilter
        case .cameraDiffusion: ProcessControls.Copy.cameraDiffusion
        case .legacyPlacement: T("Legacy Scene Placement", "旧场景置位", "舊場景置位")
        case .filmStock: T("Film Stock", "胶片型号", "膠片型號")
        case .hsl: T("Colour Mixer", "色彩混合器", "色彩混合器")
        case .wheels: GradeTool.wheels.title
        case .globalColour: GradeTool.global.title
        case .filmColour: ProcessControls.Copy.filmColour
        case .metering: ProcessControls.Copy.metering
        case .wideLeak: T("Full-frame Leak", "全片漏光", "全片漏光")
        case .filmExposure: ProcessControls.Copy.filmExposure
        case .filmFormat: ProcessControls.Copy.filmFormat
        case .grain: ProcessControls.Copy.grain
        case .halation: ProcessControls.Copy.halation
        case .scatter: ProcessControls.Copy.scatter
        case .developmentContrast: ProcessControls.Copy.developmentContrast
        case .dirEffect: ProcessControls.Copy.dirEffect
        case .method: ProcessControls.Copy.method
        case .scanExposure: ProcessControls.Copy.scanExposure
        case .scanContrast: ProcessControls.Copy.scanContrast
        case .scanTransition: ProcessControls.Copy.scanTransition
        case .scanWarmth: ProcessControls.Copy.scanWarmth
        case .scanTint: ProcessControls.Copy.scanTint
        case .paper: ProcessControls.Copy.paper
        case .enlargerExposure: ProcessControls.Copy.enlargerExposure
        case .paperContrast: ProcessControls.Copy.paperContrast
        case .paperGrade: ProcessControls.Copy.paperGrade
        case .yellow: ProcessControls.Copy.yellow
        case .magenta: ProcessControls.Copy.magenta
        case .printEffects: ProcessControls.Copy.printEffects
        case .preflash: ProcessControls.Copy.preflash
        case .enlargerDiffusion: ProcessControls.Copy.enlargerDiffusion
        case .scannerSharpening: ProcessControls.Copy.scannerSharpening
        case .scannerStrength: ProcessControls.Copy.scannerStrength
        case .paperGlare: ProcessControls.Copy.paperGlare
        case .paperGlareStrength: ProcessControls.Copy.paperGlareStrength
        case .highlightExpansion: ProcessControls.Copy.highlightExpansion
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .damageDust: ProcessControls.Copy.damageDust
        case .damageCleanliness: ProcessControls.Copy.damageCleanliness
        case .damageScratches: ProcessControls.Copy.damageScratches
        case .damageAdvance: ProcessControls.Copy.damageAdvance
#endif
        case .filmEdge: ProcessControls.Copy.filmEdge
        case .edgeFormat: ProcessControls.Copy.edgeFormat
        case .edgeRendering: ProcessControls.Copy.edgeRendering
        case .edgeGate: ProcessControls.Copy.edgeGate
        case .edgeHoles: ProcessControls.Copy.edgeHoles
        case .edgeCarrier: ProcessControls.Copy.edgeCarrier
        case .edgeFrameNumber: ProcessControls.Copy.edgeFrameNumber
        case .edgeFog: ProcessControls.Copy.edgeFog
        case .edgeLeaks: ProcessControls.Copy.edgeLeaks
        case .edgeBody: ProcessControls.Copy.edgeBody
        case .edgeAdvance: ProcessControls.Copy.edgeAdvance
        case .dateBack: ProcessControls.Copy.dateBack
        case .cropRatio: MobileClipboardGroup.geometry.title
        }
    }
}

struct MobileSettingsClip {
    let sourceName: String
    let items: Set<MobileClipboardItem>
    var groups: Set<MobileClipboardGroup> { Set(items.map(\.group)) }
    private let recipe: [String: WireValue]
    private let cropRatio: Double
#if SILVERPHASE_FILM_DAMAGE_LAB
    // Only used to exclude the source arrangement from new draws.
    private let sourceDamageSeed: UInt32
#endif

    init(source: MobilePhoto, groups: Set<MobileClipboardGroup>) {
        self.init(source: source, items: Set(groups.flatMap(\.items)))
    }

    init(source: MobilePhoto, items: Set<MobileClipboardItem>) {
        sourceName = source.name
        self.items = items
#if SILVERPHASE_FILM_DAMAGE_LAB
        sourceDamageSeed = MobileFilmDamageRecipe.settings(source.recipe).seed
        recipe = source.recipe.filter { $0.key != MobileFilmDamageRecipe.seed && $0.key != MobileFilmDamageRecipe.atlasVersion }
#else
        recipe = source.recipe
#endif
        let crop = source.geometry.value.crop
        let ratio = max(0.001, crop.width * source.sourceAspect / max(0.001, crop.height))
        cropRatio = max(ratio, 1 / ratio)
    }
    static func presetMaterials(_ preset: EditPreset) -> EditPresetMaterials {
        func savedID(_ item: MobileClipboardItem) -> String? {
            guard let data = preset.fields[item.rawValue], let key = item.keys.first,
                  let values = try? JSONDecoder().decode([String: WireValue].self, from: data) else { return nil }
            return values[key]?.stringValue
        }
        return EditPresetMaterials(filmID: savedID(.filmStock), paperID: savedID(.paper))
    }

    init?(preset: EditPreset) {
        var selected: Set<MobileClipboardItem> = []
        var values: [String: WireValue] = [:]
        var ratio = 1.0
        for (id, data) in preset.fields {
            guard let item = MobileClipboardItem(rawValue: id), item.retainedByPreset else { continue }
            if item == .cropRatio {
                guard let saved = try? JSONDecoder().decode(Double.self, from: data),
                      saved.isFinite, saved >= 1 else { continue }
                ratio = saved
            } else {
                guard let entry = try? JSONDecoder().decode([String: WireValue].self, from: data) else { continue }
                values.merge(entry.filter { item.presetKeys.contains($0.key) }) { old, _ in old }
            }
            selected.insert(item)
        }
        guard !selected.isEmpty else { return nil }
        items = selected
        recipe = values
        cropRatio = ratio
        sourceName = preset.name
#if SILVERPHASE_FILM_DAMAGE_LAB
        sourceDamageSeed = 0
#endif
    }

    static func capturePreset(_ photo: MobilePhoto) -> [String: Data] {
        let offered = MobileClipboardItem.offered(for: photo).filter(\.retainedByPreset)
        let clip = Self(source: photo, items: Set(offered))
        var fields: [String: Data] = [:]
        let encoder = JSONEncoder()
        for item in offered {
            if item == .method, photo.recipe["digital_intermediate"]?.boolValue == true { continue }
            if item == .cropRatio { fields[item.rawValue] = try? encoder.encode(clip.cropRatio); continue }
            var values = clip.recipe.filter { item.presetKeys.contains($0.key) }
            // Absence of a saved override still means that this item was selected.
            // Material IDs are explicit so absent legacy IDs cannot silently choose another stock.
            if item == .filmStock, values["film_stock"] == nil { values["film_stock"] = .string("kodak_portra_400") }
            if item == .whiteBalance, (values["_whiteBalancePreset"]?.stringValue ?? "asShot") == "asShot" {
                values["_temperature"] = nil
                values["_tint"] = nil
            }
            if item == .paper, values["print_stock"] == nil { values["print_stock"] = .string("kodak_supra_endura") }
            fields[item.rawValue] = try? encoder.encode(values)
        }
        return fields
    }

    func applicableItems(to target: MobilePhoto) -> Set<MobileClipboardItem> {
        var applicable = target.isRAWSource || target.recipe["_raw"]?.boolValue == true
            ? items : items.subtracting([.matchCameraPreview, .whiteBalance])
        if MobileCameraPrep.enabled(recipe) && (!target.isRAWSource || target.recipe["digital_intermediate"]?.boolValue == true) {
            applicable.remove(.metering)
        }
        if let id = recipe["film_stock"]?.stringValue, StockCatalog.shared.stock(id)?.isFilm != true {
            applicable.remove(.filmStock)
        }
        var candidate = target.recipe
        for item in [MobileClipboardItem.filmStock, .filmColour, .paper, .method] where applicable.contains(item) {
            for key in item.keys { candidate[key] = recipe[key] }
        }
        let stock = StockCatalog.shared.stock(candidate["film_stock"]?.stringValue ?? "kodak_portra_400")
        let paper = StockCatalog.shared.stock(candidate["print_stock"]?.stringValue ?? "kodak_supra_endura")
        if stock?.isPositive == true { applicable.remove(.method) }

        // A change from reversal to negative restores the target's previous Direct state;
        // compatibility has to be checked against that same final route.
        let priorPositive = StockCatalog.shared.stock(target.recipe["film_stock"]?.stringValue ?? "kodak_portra_400")?.isPositive == true
        if !applicable.contains(.method), applicable.contains(.filmStock),
           let restored = DarkroomRoute.stockPolarityChange(wasPositive: priorPositive, isPositive: stock?.isPositive == true,
             direct: target.recipe["scan_film"]?.boolValue == true, directBeforeReversal: target.recipe["_directScanBeforeReversal"]?.boolValue == true) {
            candidate["scan_film"] = .bool(restored.direct)
        }
        let route = MobileClipboardItem.route(in: candidate, stock: stock)
        if !MobileProcessContract.rendersFilmColour(candidate) {
            applicable.subtract(MobileClipboardItem.optical.union(MobileClipboardItem.digital).union([.method, .developmentContrast, .dirEffect, .scannerSharpening, .scannerStrength]))
        } else {
            if route != .paper { applicable.subtract(MobileClipboardItem.optical) }
            else if paper?.isPaper != true { applicable.subtract(MobileClipboardItem.optical) }
            else if paper?.id == "ilford_multigrade_iv_rc" { applicable.subtract([.yellow, .magenta, .highlightExpansion]) }
            else { applicable.remove(.paperGrade) }
            if paper?.supportsHighlightExpansion == false { applicable.remove(.highlightExpansion) }
            if route != .digital { applicable.subtract(MobileClipboardItem.digital) }
            if stock?.isMonochrome == true { applicable.subtract([.scanWarmth, .scanTint, .dirEffect]) }
            if route == .cineon { applicable.subtract([.hsl, .wheels, .globalColour, .scannerSharpening, .scannerStrength]) }
        }
        return applicable
    }

    @MainActor var summary: String {
        // The enumeration comma is a word, not punctuation: English joins with
        // ", " and both Chinese columns with "、".
        MobileClipboardGroup.pickerRoots.filter { !items.isDisjoint(with: $0.pickerItems) }
            .map(\.title)
            .joined(separator: T(", ", "、", "、"))
    }
    func applied(to target: MobilePhoto) -> MobilePhoto {
#if SILVERPHASE_FILM_DAMAGE_LAB
        var seeds = damagePasteSeeds(for: [target])
        return applied(to: target, damageSeeds: &seeds)
#else
        return applyingSelectedSettings(to: target)
#endif
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    func damagePasteSeeds(for targets: [MobilePhoto]) -> FilmDamagePasteSeeds {
        let excluded = groups.contains(.filmDamage)
            ? [sourceDamageSeed] + targets.map { MobileFilmDamageRecipe.settings($0.recipe).seed }
            : []
        return FilmDamagePasteSeeds(excluding: excluded)
    }

    func applied(to target: MobilePhoto, damageSeeds: inout FilmDamagePasteSeeds) -> MobilePhoto {
        var result = applyingSelectedSettings(to: target)
        guard groups.contains(.filmDamage) else { return result }
        let previous = MobileFilmDamageRecipe.settings(target.recipe)
        let chosen = MobileFilmDamageRecipe.settings(result.recipe)
        if chosen.requiresNewPlacement(
            pastesDustSettings: !items.isDisjoint(with: [.damageDust, .damageCleanliness]),
            pastesScratchSettings: !items.isDisjoint(with: [.damageScratches, .damageAdvance])
        ) {
            // Placement is per photo. Existing atlases are read for replay,
            // but a newly generated pattern always uses the bundled atlas.
            result.recipe[MobileFilmDamageRecipe.seed] = .double(Double(damageSeeds.next(avoiding: previous.seed)))
            result.recipe[MobileFilmDamageRecipe.atlasVersion] = .string(FilmDamageAtlasVersion.unified.rawValue)
        } else if chosen.effectiveAtlasVersion != previous.effectiveAtlasVersion {
            // Sparse writes must not change implicit target atlas inference.
            result.recipe[MobileFilmDamageRecipe.atlasVersion] = .string(previous.effectiveAtlasVersion.rawValue)
        }
        return result
    }
#endif

    private func applyingSelectedSettings(to target: MobilePhoto) -> MobilePhoto {
        var result = target
        let applicable = applicableItems(to: target)
        let resultingStock = (applicable.contains(.filmStock) ? recipe : target.recipe)["film_stock"]?.stringValue ?? "kodak_portra_400"
        let wasPositive = StockCatalog.shared.stock(target.recipe["film_stock"]?.stringValue ?? "kodak_portra_400")?.isPositive == true
        let willBePositive = StockCatalog.shared.stock(resultingStock)?.isPositive == true
        for key in applicable.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
            where ![MobileCameraPrep.match, "_scannerActive", "_scannerStrength"].contains(key) {
            result.recipe[key] = recipe[key]
        }
        if applicable.contains(.filmStock), let restored = DarkroomRoute.stockPolarityChange(
            wasPositive: wasPositive, isPositive: willBePositive, direct: target.recipe["scan_film"]?.boolValue == true,
            directBeforeReversal: target.recipe["_directScanBeforeReversal"]?.boolValue == true) {
            if !applicable.contains(.method) { result.recipe["scan_film"] = .bool(restored.direct) }
            result.recipe["_directScanBeforeReversal"] = restored.directBeforeReversal ? .bool(true) : nil
        }
        if applicable.contains(.method) { result.recipe["_directScanBeforeReversal"] = nil }
        if applicable.contains(.wideLeak), recipe["overscan_wide_light"] != nil {
            result.recipe["_wideEnabled"] = .bool(MobileProcessContract.wideEnabled(recipe))
        } else if !applicable.contains(.wideLeak), applicable.contains(.filmEdge), target.recipe["overscan_wide_light"] != nil {
            result.recipe["_wideEnabled"] = .bool(MobileProcessContract.wideEnabled(target.recipe))
        }
        // Legacy recipes infer both settings from a single engine scalar.
        // Migrate only the requested control into its modern override.
        if applicable.contains(.scannerSharpening) {
            let enabled = MobileProcessContract.scanSharpeningEnabled(recipe)
            if enabled != MobileProcessContract.scanSharpeningEnabled(target.recipe) {
                result.recipe["_scannerActive"] = .bool(enabled)
            }
        }
        if applicable.contains(.scannerStrength) {
            let strength = recipe["_scannerStrength"]?.doubleValue
                ?? recipe["scanner_sharpening_amount"]?.doubleValue.map { $0 / 0.7 } ?? 1
            let targetStrength = target.recipe["_scannerStrength"]?.doubleValue
                ?? target.recipe["scanner_sharpening_amount"]?.doubleValue.map { $0 / 0.7 } ?? 1
            if strength != targetStrength { result.recipe["_scannerStrength"] = .double(strength) }
        }
        if applicable.contains(.matchCameraPreview) || applicable.contains(.metering),
           result.recipe["digital_intermediate"]?.boolValue != true {
            let enabled = MobileCameraPrep.enabled(recipe)
            if enabled != MobileCameraPrep.enabled(target.recipe) {
                result.recipe[MobileCameraPrep.match] = enabled ? .bool(true) : nil
                for key in MobileCameraPrep.resultKeys { result.recipe[key] = nil }
            }
        }
        // As Shot means the target camera, never the source’s Kelvin or tint.
        if applicable.contains(.whiteBalance), (recipe["_whiteBalancePreset"]?.stringValue ?? "asShot") == "asShot" {
            result.recipe.removeValue(forKey: "_temperature")
            result.recipe.removeValue(forKey: "_tint")
        }
        if items.contains(.cropRatio) {
            let aspect = max(0.001, target.sourceAspect)
            let size = CGSize(width: 3000 * aspect, height: 3000)
            var g = target.geometry.value
            let turned = g.quarterTurns % 2 != 0
            var currentRatio = g.crop.width * aspect / max(0.001, g.crop.height)
            if turned { currentRatio = 1 / currentRatio }
            // A square crop has no orientation: use the target's turned source.
            let portrait = abs(currentRatio - 1) < 0.000001 ? (turned ? aspect > 1 : aspect < 1) : currentRatio < 1
            var ratio = portrait ? 1 / cropRatio : cropRatio
            if turned { ratio = 1 / ratio }
            let centre = g.centre
            let area = max(0.000001, g.crop.width * size.width * g.crop.height * size.height)
            let width = sqrt(area * ratio) / size.width
            let height = sqrt(area / ratio) / size.height
            g.crop = CropRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height)
            g.aspect = CropAspect.allCases.first { preset in
                preset.fixedRatio.map { abs($0 - ratio) < 0.000001 } ?? false
            } ?? (abs(ratio - aspect) < 0.000001 ? .original : .free)
            g = g.fitted(in: size)
            g.intendedSize = CGSize(width: g.crop.width, height: g.crop.height)
            result.geometry = MobileGeometry(value: g)
        }
        MobileCameraPrep.invalidateMatch(from: target.recipe, in: &result.recipe)
        return result
    }
}

struct MobileSettingsCopyRequest: Identifiable {
    let id = UUID()
    let source: MobilePhoto
    let items: Set<MobileClipboardItem>
    var offered: Set<MobileClipboardItem> { MobileClipboardItem.offered(for: source) }
}

/// History only owns editable fields. Undo cannot restore an old filename,
/// rating, flag or import metadata, nor resurrect a removed photograph.
struct MobileEditSnapshot {
    let recipe: [String: WireValue]
    let geometry: MobileGeometry
    init(_ photo: MobilePhoto) { recipe = photo.recipe; geometry = photo.geometry }
    func applied(to photo: MobilePhoto) -> MobilePhoto {
        var result = photo; result.recipe = recipe; result.geometry = geometry; return result
    }
    func matches(_ photo: MobilePhoto) -> Bool { recipe == photo.recipe && geometry == photo.geometry }
}
typealias MobileEditTransaction = [UUID: MobileEditSnapshot]
