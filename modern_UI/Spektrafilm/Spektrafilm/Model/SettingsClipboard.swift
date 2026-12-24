//  SettingsClipboard.swift — RFC-027: what ⇧⌘C takes and what ⇧⌘V writes.
//
//  Selective settings clipboard, with groups chosen in the copy dialog. The
//  groups are ticked **at copy time**: a clip is the source frame's settings
//  plus the groups it was taken with, and a paste writes exactly those.
//
//  A paste writes **settings, not solved numbers** (the user's decision,
//  2026-09-28). The target meters its own exposure, keeps its own camera
//  white balance under As Shot, and fits its own Scene Placement curve. The
//  source's fitted curve is never pasted: it is the source photograph's
//  histogram in absolute scene stops, and on a contrastier frame it was what
//  blew the print out.
//
//  `applied(to:)` is pure, Sidecar in and Sidecar out, so the whole meaning of
//  a paste is testable without a window, an engine or a file. `Session`
//  decides only how the result reaches a frame.

import Foundation

enum ClipboardGroup: String, CaseIterable, Codable, Sendable, Identifiable {
    /// The groups the copy dialog can present at any level. 遮罩 (the Tone Mask and local masks) is not
    /// offered while both are withdrawn (`FeatureFlags`): a box for settings
    /// that cannot be seen or changed would be a box that lies. The group stays
    /// in the model, so its fields keep their one owner.
    static var offered: [ClipboardGroup] {
        allCases.filter { $0 != .masks || FeatureFlags.masks || FeatureFlags.toneMask }
    }

    case camera, film, development, print, output, grading
#if SILVERPHASE_FILM_DAMAGE_LAB
    case filmDamage
#endif
    case filmEdge, crop, masks

    /// Only the remembered checkbox selection uses the old group IDs.
    /// Map their coverage onto the current process stages; photo sidecars are unchanged.
    static func fromStored(_ names: [String]) -> Set<ClipboardGroup> {
        let legacy: [String: Set<ClipboardGroup>] = [
            "filmAndPaper": [.film, .print, .output],
            "exposure": [.camera, .print], "whiteBalance": [.camera, .print],
            "filmEffects": [.camera, .film, .development],
            "printEffects": [.print, .output], "scenePlacement": [.camera],
        ]
        return names.reduce(into: []) { result, name in
            if let group = Self(rawValue: name) { result.insert(group) }
            else if let groups = legacy[name] { result.formUnion(groups) }
            if result.contains(.film) { result.insert(.filmEdge) }
        }
    }

    var id: String { rawValue }

    private var presentationParent: ClipboardGroup? {
        if self == .development { return .print }
        if self == .output { return .print }
#if SILVERPHASE_FILM_DAMAGE_LAB
        if self == .filmDamage { return .filmEdge }
#endif
        return nil
    }

    static var topLevel: [ClipboardGroup] { offered.filter { $0.presentationParent == nil } }

    var presentedSubgroups: [ClipboardGroup] {
        Self.offered.filter { $0.presentationParent == self }
    }

    /// A parent checkbox covers all offered descendants. This is presentation
    /// only; old group selections still resolve to their original owned items.
    var selectionItems: [ClipboardItem] { items + presentedSubgroups.flatMap(\.selectionItems) }

    /// The stored fields this group owns, as prefixes of the encoded sidecar
    /// (`params.effects` owns every `params.effects.*`).
    ///
    /// **Every stored field has exactly one owner or a `notCopied` reason**,
    /// and `SettingsClipboardTests` enforces it by walking the model. A new
    /// field fails that test until someone decides which it is.
    var items: [ClipboardItem] {
        if self == .camera {
            return [.filmMetering, .filmExposure, .basicExposure, .basicContrast, .basicHighlights, .basicShadows, .basicWhites, .basicBlacks,
                    .matchCameraPreview, .prepExposure, .prepBrights, .prepDarks,
                    .prepContrast, .prepLift, .prepGain, .prepDetail, .prepVibrance,
                    .prepSaturation, .legacyTone, .whiteBalance, .lensFilter,
                    .cameraDiffusion, .scenePlacement]
        }
        return ClipboardItem.allCases.filter { $0.group == self }
    }
    var paths: [String] { items.flatMap(\.paths) }

    /// Stored fields no group owns, and why.
    static let notCopied: [String: String] = {
        var paths: [String: String] = [
            "params.cameraTone.matchedCameraDecode": "fit decoder belongs to the target photograph",
            "params.cameraTone.matchedCameraExposure": "fit belongs to the target photograph",
            "params.cameraTone.cameraBrightnessMatchFailed": "fit status belongs to the target photograph",
            "params.cameraTone.matchedCameraHighlightLimited": "fit status belongs to the target photograph",
            "params.directScanBeforeReversal": "the target photograph's suspended negative route during a reversal-film detour",
            "params.printEffects": "legacy master switch also gates paper glare and tone masks",
            "params.filmImageLongEdge": "working resolution follows the individual photograph and its crop",
            "params.pairSceneLatitude": "resolved from each pair hole, fitted again on reopen",
            "params.pairSceneLatitudeSplit": "derived from pair spacing, resolved again on reopen",
            "decode.lensCorrection": "a property of the lens, not of the look",
            "adjustments": "the Post-Dev grade, outside the 2026-09-23 positioning",
            "geometry.angle": "straightening stays with the target",
            "geometry.quarterTurns": "rotation stays with the target",
            "geometry.flipH": "mirroring stays with the target",
            "geometry.flipV": "mirroring stays with the target",
            "solvedEV": "a report of the meter, refilled by the target's own develop",
            "state": "whether the frame has been rendered",
            "source": "which file the sidecar belongs to",
            "schemaVersion": "the file format",
            "decoder": "the file format",
        ]
#if SILVERPHASE_FILM_DAMAGE_LAB
        paths["params.filmDamage.seed"] = "placement belongs to the target photograph"
        paths["params.filmDamage.atlasVersion"] = "new placements use the current atlas, not the source atlas"
        paths["params.filmDamage.densityTrial"] = "legacy density trial is not a selectable setting"
#endif
        return paths
    }()

    @MainActor var title: String {
        switch self {
        case .camera: InspectorStage.camera.title
        case .film: InspectorStage.film.title
        case .development: L(.sectionDevelopment)
        case .print: InspectorStage.print.title
        case .output: T("Scan", "扫描", "掃描")
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .filmDamage: FilmDamageSection.Copy.damage
#endif
        case .grading: InspectorStage.grading.title
        case .filmEdge: InspectorStage.filmEdge.title
        case .crop: ClipboardItem.cropRatio.title
        case .masks: L(.clipMasks)
        }
    }

    @MainActor var help: String {
        switch self {
        case .camera: T("Metering, exposure, basic tone, white balance, lens filters and scene placement. The target fits its own scene.", "测光、曝光、基础影调、白平衡、镜头滤镜与场景安置；目标照片按自身画面重新拟合。", "測光、曝光、基礎影調、白平衡、鏡頭濾鏡與場景安置；目標照片按自身畫面重新擬合。")
        case .film: T("Film stock, strength, emulsion, film size, grain and halation.", "胶片型号、模拟强度、乳剂特性、胶片尺寸、颗粒与光晕。", "膠片型號、模擬強度、乳劑特性、膠片尺寸、顆粒與光暈。")
        case .development: L(.developmentContrast)
        case .print: T("Paper/output mode, print exposure, filter pack, preflash and enlarger diffusion.", "相纸与输出模式、印相曝光、滤色、预闪及柔光放大。", "相紙與輸出模式、印相曝光、濾色、預閃及柔光放大。")
        case .grading: GradeTool.summary
        case .output: T("Scan sharpening, print glare and highlight expansion.", "扫描锐化、印相眩光与高光层次保留。", "掃描銳化、印相眩光與高光層次保留。")
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .filmDamage:
            T("Copies the selected settings with a new pattern for each photo.", "复制所选设置，每张照片上的痕迹会重新生成。", "複製所選設定，每張照片上的痕跡會重新產生。")
#endif
        case .filmEdge: InspectorStage.filmEdge.title
        case .crop: T("Copies only the aspect ratio and follows the target’s orientation. Keeps the target’s crop centre, straightening, rotation and flips.", "只复制宽高比，横竖跟随目标照片，保留目标的裁切中心、校直、旋转与翻转。", "只複製長寬比，橫豎跟隨目標照片，保留目標的裁切中心、校直、旋轉與翻轉。")
        case .masks: L(.clipMasksHelp)
        }
    }
}

/// Independent choices within a process stage. Related switches and their
/// values travel together. No selection is persisted in a photo sidecar.
enum ClipboardItem: String, CaseIterable, Identifiable, Sendable {
    var id: String { rawValue }

    static var offered: Set<Self> { Set(ClipboardGroup.offered.flatMap(\.items)) }
    static func fromStored(_ names: [String]) -> Set<Self> {
        let items = names.flatMap { name -> [Self] in
            if name == "item.prepTone" { return prepToneItems }
            if name == "item.paper" { return [.paper, .method, .paperGrade] }
            if name == "item.paperProfile" { return [.paper, .method] + scanTuning }
            if name == "item.printFiltration" { return [.printYellow, .printMagenta] }
            guard name.hasPrefix("item."), let item = Self(rawValue: String(name.dropFirst(5))) else { return [] }
            return [item]
        }
        return Set(items).union(ClipboardGroup.fromStored(names).flatMap(\.items))
    }

    static let modernPrepItems: [Self] = [
        .matchCameraPreview, .prepExposure, .prepBrights, .prepDarks, .prepContrast,
        .prepLift, .prepGain, .prepDetail, .prepVibrance, .prepSaturation,
    ]
    private static let prepToneItems = modernPrepItems + [.legacyTone]

    case lensFilter
    case whiteBalance
    case cameraDiffusion
    case matchCameraPreview
    case basicExposure, basicContrast, basicHighlights, basicShadows, basicWhites, basicBlacks
    case prepExposure
    case prepBrights
    case prepDarks
    case prepContrast
    case prepLift
    case prepGain
    case prepDetail
    case prepVibrance
    case prepSaturation
    case legacyTone
    case scenePlacement
    case filmStock
    case filmColour
    case hsl, wheels, globalColour
    case filmMetering
    case filmExposure
    case wideLeak
    case filmFormat
    case filmEdge
    case dateBack
    case grain
    case halation
    case scatter
    case developmentContrast
    case colourSeparation
    case paper = "paperStock"
    case method, scanExposure, scanContrast, scanTransition, scanWarmth, scanTint
    static let scanTuning: [Self] = [.scanExposure, .scanContrast, .scanTransition, .scanWarmth, .scanTint]
    case paperGrade
    case printExposure
    case printYellow
    case printMagenta
    case preflash
    case printContrast
    case enlargerDiffusion
    case hdr
    case glare
    case scannerSharpening
#if SILVERPHASE_FILM_DAMAGE_LAB
    case damageDust, damageCleanliness, damageScratches, damageAdvance
#endif
    case cropRatio
    case masks

    var group: ClipboardGroup {
        switch self {
        case .basicExposure, .basicContrast, .basicHighlights, .basicShadows, .basicWhites, .basicBlacks: .camera
        case .lensFilter, .whiteBalance, .cameraDiffusion, .scenePlacement, .legacyTone,
             .matchCameraPreview, .prepExposure, .prepBrights, .prepDarks, .prepContrast,
             .prepLift, .prepGain, .prepDetail, .prepVibrance, .prepSaturation: .camera
        case .filmMetering, .filmExposure: .camera
        case .filmStock, .filmColour, .filmFormat, .grain, .halation, .scatter: .film
        case .developmentContrast: .development
        case .colourSeparation: .film
        case .paper, .method, .scanExposure, .scanContrast, .scanTransition, .scanWarmth, .scanTint, .paperGrade, .printExposure, .printYellow, .printMagenta, .preflash, .printContrast, .enlargerDiffusion: .print
        case .hdr, .glare, .scannerSharpening: .output
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .damageDust, .damageCleanliness, .damageScratches, .damageAdvance: .filmDamage
#endif
        case .hsl, .wheels, .globalColour: .grading
        case .wideLeak, .filmEdge, .dateBack: .filmEdge
        case .cropRatio: .crop
        case .masks: .masks
        }
    }

    var paths: [String] {
        switch self {
        case .lensFilter: ["params.cameraFilter"]
        case .whiteBalance: ["decode.whiteBalance", "decode.temperature", "decode.tint"]
        case .cameraDiffusion: ["params.cameraDiffusion", "params.cameraDiffusionStrength", "params.cameraDiffusionRange"]
        case .matchCameraPreview: ["params.cameraTone.matchesCameraBrightness"]
        case .basicExposure: ["params.basicTone.exposure"]
        case .basicContrast: ["params.basicTone.contrast"]
        case .basicHighlights: ["params.basicTone.highlights"]
        case .basicShadows: ["params.basicTone.shadows"]
        case .basicWhites: ["params.basicTone.whites"]
        case .basicBlacks: ["params.basicTone.blacks"]
        case .prepExposure: ["params.cameraTone.prepExposure"]
        case .legacyTone: ["params.cameraTone.highlights", "params.cameraTone.shadows",
                           "params.cameraTone.whites", "params.cameraTone.blacks"]
        case .prepBrights: ["params.cameraTone.localBrights"]
        case .prepDarks: ["params.cameraTone.localDarks"]
        case .prepContrast: ["params.cameraTone.prepContrast"]
        case .prepLift: ["params.cameraTone.prepLift"]
        case .prepGain: ["params.cameraTone.prepGain"]
        case .prepDetail: ["params.cameraTone.prepDetail"]
        case .prepVibrance: ["params.cameraTone.prepVibrance"]
        case .prepSaturation: ["params.cameraTone.prepSaturation"]
        case .scenePlacement: ["params.sceneLatitude", "placementNeedsFit"]
        case .filmStock: ["params.filmStock"]
        case .hsl: ["params.hsl", "params.hslEnabled"]
        case .wheels: ["params.wheels", "params.wheelsEnabled"]
        case .globalColour: ["params.globalColour", "params.globalColourEnabled"]
        case .filmColour: ["params.filmConcentration", "params.filmStrength", "params.filmColourActive"]
        case .filmMetering: ["params.autoExposure", "params.autoExposureMethod"]
        case .wideLeak: ["params.filmEdge.wideEnabled", "params.filmEdge.wideLight", "params.filmEdge.wideAngle", "params.filmEdge.wideDepth", "params.filmEdge.wideSoft", "params.filmEdge.wideSeed"]
        case .filmExposure: ["params.exposureCompensationEV"]
        case .filmFormat: ["params.filmFormatMM", "params.filmFrame", "params.filmSide", "params.sideLengthMM"]
        case .filmEdge:
            ["active", "format", "view", "gate", "carrier", "holes", "cameraSeed", "frameSeed",
             "frameNumber", "fog", "perfWear", "perfRim", "perfHalo", "perfSeed", "centerScan",
             "leaks", "edgeText", "customLabel", "fNumber", "framing", "pair", "seeded"].map { "params.filmEdge." + $0 }
        case .dateBack: ["params.dateBack"]
        case .grain: ["params.grainActive", "params.grainSizeScale", "params.grainSoftness", "params.effects.grain", "params.effects.grainLayered"]
        case .halation: ["params.halationActive", "params.halationAmount", "params.halationHeadroom", "params.antihalationMode"]
        case .scatter: ["params.effects.scatter"]
        case .developmentContrast: ["params.developmentContrast"]
        case .colourSeparation: ["params.colorSeparation", "params.effects.couplersActive"]
        case .paper: ["params.printStock"]
        case .method: ["params.scanFilm", "params.digitalIntermediate", "params.digitalScan.enabled"]
        case .scanExposure: ["params.digitalScan.exposure"]
        case .scanContrast: ["params.digitalScan.contrast"]
        case .scanTransition: ["params.digitalScan.softness"]
        case .scanWarmth: ["params.digitalScan.warmth"]
        case .scanTint: ["params.digitalScan.tint"]
        case .paperGrade: ["params.paperGrade"]
        case .printExposure: ["params.printBrightnessStops"]
        case .printYellow: ["params.yFilterShift"]
        case .printMagenta: ["params.mFilterShift"]
        case .preflash: ["params.preflashExposure"]
        case .printContrast: ["params.printContrast"]
        case .enlargerDiffusion: ["params.enlargerDiffusion", "params.enlargerDiffusionStrength", "params.enlargerDiffusionRange"]
        case .hdr: ["params.extendedDynamicRange"]
        case .glare: ["params.glareActive", "params.effects.glare"]
        case .scannerSharpening: ["params.scannerSharpeningActive", "params.scannerSharpeningStrength"]
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .damageDust: ["params.filmDamage.dust"]
        case .damageCleanliness: ["params.filmDamage.scanCleanliness"]
        case .damageScratches: ["params.filmDamage.scratches"]
        case .damageAdvance: ["params.filmDamage.direction"]
#endif
        case .cropRatio: ["geometry.crop", "geometry.aspect", "geometry.intendedSize"]
        case .masks: ["params.contrastMask", "masks"]
        }
    }

    @MainActor var title: String {
        switch self {
        case .lensFilter: CameraSection.Copy.lensFilter
        case .whiteBalance: CameraSection.Copy.whiteBalance
        case .cameraDiffusion: L(.cameraDiffusion)
        case .matchCameraPreview: CameraSection.Copy.matchCameraPreview
        case .basicExposure: CameraSection.Copy.basicExposure
        case .basicContrast: CameraSection.Copy.basicContrast
        case .basicHighlights: CameraSection.Copy.basicHighlights
        case .basicShadows: CameraSection.Copy.basicShadows
        case .basicWhites: CameraSection.Copy.basicWhites
        case .basicBlacks: CameraSection.Copy.basicBlacks
        case .prepExposure: CameraSection.Copy.prepExposure
        case .prepBrights: CameraSection.Copy.prepBrights
        case .prepDarks: CameraSection.Copy.prepDarks
        case .prepContrast: CameraSection.Copy.prepContrast
        case .prepLift: CameraSection.Copy.prepLift
        case .prepGain: CameraSection.Copy.prepGain
        case .prepDetail: CameraSection.Copy.prepDetail
        case .prepVibrance: CameraSection.Copy.prepVibrance
        case .prepSaturation: CameraSection.Copy.prepSaturation
        case .legacyTone: CameraSection.Copy.legacyTone
        case .scenePlacement: CameraSection.Copy.scenePlacement
        case .filmStock: T("Film Stock", "胶片型号", "底片型號")
        case .hsl: T("Colour Mixer", "色彩混合器", "色彩混合器")
        case .wheels: GradeTool.wheels.title
        case .globalColour: GradeTool.global.title
        case .filmColour: FilmSection.Copy.filmColour
        case .filmMetering: L(.cameraMetering)
        case .wideLeak: T("Full-frame Leak", "全片漏光", "全片漏光")
        case .filmExposure: L(.filmExposure)
        case .filmFormat: L(.filmFormat)
        case .filmEdge: FilmEdgeSection.Copy.edge
        case .dateBack: FilmEdgeSection.Copy.dateBack
        case .grain: L(.filmGrain)
        case .halation: L(.filmHalation)
        case .scatter: L(.filmScatterStrength)
        case .developmentContrast: L(.developmentContrast)
        case .colourSeparation: L(.developmentColorSeparation)
        case .paper: T("Paper", "相纸", "相紙")
        case .method: T("Imaging Method", "方式", "方式")
        case .scanExposure: T("Scan Exposure", "扫描曝光", "掃描曝光")
        case .scanContrast: T("Scan Contrast", "扫描反差", "掃描反差")
        case .scanTransition: T("Scan Softness", "扫描过渡", "掃描過渡")
        case .scanWarmth: T("Scan Warmth", "扫描冷暖", "掃描冷暖")
        case .scanTint: T("Scan Tint", "扫描色偏", "掃描色偏")
        case .paperGrade: PrintProfileSection.Copy.paperGrade
        case .printExposure: L(.printExposure)
        case .printYellow: L(.printYellow)
        case .printMagenta: L(.printMagenta)
        case .preflash: L(.printPreflash)
        case .printContrast: L(.printContrast)
        case .enlargerDiffusion: L(.enlargerDiffusion)
        case .hdr: L(.printEDR)
        case .glare: L(.filmGlare)
        case .scannerSharpening: ScanOutputSection.Copy.scanSharpening
#if SILVERPHASE_FILM_DAMAGE_LAB
        case .damageDust: FilmDamageSection.Copy.dust
        case .damageCleanliness: FilmDamageSection.Copy.cleanliness
        case .damageScratches: FilmDamageSection.Copy.scratches
        case .damageAdvance: FilmDamageSection.Copy.advance
#endif
        case .cropRatio: T("Crop Ratio", "裁切比例", "裁切比例")
        case .masks: L(.clipMasks)
        }
    }
}

struct SettingsClip: Equatable, Sendable {
    let items: Set<ClipboardItem>
    var groups: Set<ClipboardGroup> { Set(items.map(\.group)) }
    var displayedGroups: [ClipboardGroup] {
        ClipboardGroup.topLevel.filter { !items.isDisjoint(with: $0.selectionItems) }
    }

    let cropRatio: Double?

    init(items: Set<ClipboardItem>, settings: Sidecar, sourceName: String, cropRatio: Double?) {
        self.items = items
        self.settings = settings
        self.sourceName = sourceName
        self.cropRatio = cropRatio
    }

    init(items: Set<ClipboardItem>, settings: Sidecar, sourceName: String, sourceSize: CGSize? = nil) {
        self.items = items
        self.settings = settings
        self.sourceName = sourceName
        self.cropRatio = items.contains(.cropRatio) ? sourceSize.flatMap {
            settings.geometry.clipboardCropRatio(in: $0)
        } : nil
    }

    init(groups: Set<ClipboardGroup>, settings: Sidecar, sourceName: String) {
        self.init(items: Set(groups.flatMap(\.items)), settings: settings, sourceName: sourceName)
    }
    /// The source frame's settings when it was copied.
    var settings: Sidecar
    /// The source frame's file name, for the section's "what is held" line.
    var sourceName: String

    /// `target` with this clip's groups written into it, and nothing else.
    func applied(to target: Sidecar, targetSize: CGSize? = nil, supportsCameraMatch: Bool = true) -> Sidecar {
        var out = target
        let s = settings
        let items = applicableItems(to: target, supportsCameraMatch: supportsCameraMatch)
        if items.contains(.lensFilter) {
            out.params.cameraFilter = s.params.cameraFilter
        }
        if items.contains(.whiteBalance) {
            out.decode.whiteBalance = s.decode.whiteBalance
            // As Shot is the *target's* camera: its numbers are its own, and
            // the source's Kelvin must not come with the word.
            if s.decode.whiteBalance != .asShot {
                out.decode.temperature = s.decode.temperature
                out.decode.tint = s.decode.tint
            }
        }
        if items.contains(.cameraDiffusion) {
            out.params.cameraDiffusion = s.params.cameraDiffusion
            out.params.cameraDiffusionStrength = s.params.cameraDiffusionStrength
            out.params.cameraDiffusionRange = s.params.cameraDiffusionRange
        }
        if (items.contains(.filmMetering) || items.contains(.matchCameraPreview)) && supportsCameraMatch {
            let enabled = s.params.cameraTone.matchesCameraBrightness == true
            if enabled != (out.params.cameraTone.matchesCameraBrightness == true) {
                out.params.cameraTone.matchesCameraBrightness = enabled ? true : nil
                out.params.cameraTone.clearCameraBrightnessMatch()
            }
        }
        if items.contains(.basicExposure) { out.params.basicTone.exposure = s.params.basicTone.exposure }
        if items.contains(.basicContrast) { out.params.basicTone.contrast = s.params.basicTone.contrast }
        if items.contains(.basicHighlights) { out.params.basicTone.highlights = s.params.basicTone.highlights }
        if items.contains(.basicShadows) { out.params.basicTone.shadows = s.params.basicTone.shadows }
        if items.contains(.basicWhites) { out.params.basicTone.whites = s.params.basicTone.whites }
        if items.contains(.basicBlacks) { out.params.basicTone.blacks = s.params.basicTone.blacks }
        if items.contains(.prepExposure) {
            // Transfer the hand-set offset, never the matched starting EV.
            out.params.cameraTone.prepExposure = s.params.cameraTone.prepExposure
        }
        if items.contains(.legacyTone) {
            out.params.cameraTone.highlights = s.params.cameraTone.highlights
            out.params.cameraTone.shadows = s.params.cameraTone.shadows
            out.params.cameraTone.whites = s.params.cameraTone.whites
            out.params.cameraTone.blacks = s.params.cameraTone.blacks
        }
        if items.contains(.prepBrights) { out.params.cameraTone.localBrights = s.params.cameraTone.localBrights }
        if items.contains(.prepDarks) { out.params.cameraTone.localDarks = s.params.cameraTone.localDarks }
        if items.contains(.prepContrast) { out.params.cameraTone.prepContrast = s.params.cameraTone.prepContrast }
        if items.contains(.prepLift) { out.params.cameraTone.prepLift = s.params.cameraTone.prepLift }
        if items.contains(.prepGain) { out.params.cameraTone.prepGain = s.params.cameraTone.prepGain }
        if items.contains(.prepDetail) { out.params.cameraTone.prepDetail = s.params.cameraTone.prepDetail }
        if items.contains(.prepVibrance) { out.params.cameraTone.prepVibrance = s.params.cameraTone.prepVibrance }
        if items.contains(.prepSaturation) { out.params.cameraTone.prepSaturation = s.params.cameraTone.prepSaturation }
        if items.contains(.scenePlacement) {
            // The intent and the Fit's inputs; the curve stays the identity
            // until the target's own Fit lands (`resolvePendingPlacement`).
            let from = s.params.sceneLatitude
            var to = SceneLatitudeSettings()
            to.highlightPullBack = from.highlightPullBack
            to.shadowPullBack = from.shadowPullBack
            to.highlightPercentile = from.highlightPercentile
            to.shadowPercentile = from.shadowPercentile
            to.rolloff = from.rolloff
            to.maxLift = from.maxLift
            to.norm = from.norm
            out.params.sceneLatitude = to
            out.placementNeedsFit = to.highlightPullBack > 0 || to.shadowPullBack > 0
        }
        if items.contains(.filmStock) {
            out.params.filmStock = s.params.filmStock
            out.params.applyStockPolarity(wasPositive: StockCatalog.shared.stock(target.params.filmStock)?.isPositive == true,
                                          isPositive: StockCatalog.shared.stock(s.params.filmStock)?.isPositive == true)
        }
        if items.contains(.wheels) {
            out.params.wheels = s.params.wheels
            out.params.wheelsEnabled = s.params.wheelsEnabled
        }
        if items.contains(.globalColour) {
            out.params.globalColour = s.params.globalColour
            out.params.globalColourEnabled = s.params.globalColourEnabled
        }
        if items.contains(.hsl) {
            out.params.hsl = s.params.hsl
            out.params.hslEnabled = s.params.hslEnabled
        }
        if items.contains(.filmColour) {
            out.params.filmStrength = s.params.filmStrength
            out.params.filmConcentration = s.params.filmConcentration
            out.params.filmColourActive = s.params.filmColourActive
        }
        if items.contains(.filmMetering) && (supportsCameraMatch || s.params.cameraTone.matchesCameraBrightness != true) {
            let meterChanged = out.params.autoExposure != s.params.autoExposure
                || out.params.autoExposureMethod != s.params.autoExposureMethod
            out.params.autoExposure = s.params.autoExposure
            out.params.autoExposureMethod = s.params.autoExposureMethod
            // The target's report is of the target's old meter. Nil until its
            // develop, or `retargetSolvedEV`, measures the new one.
            if meterChanged { out.solvedEV = nil }
        }
        if items.contains(.filmExposure) {
            out.params.exposureCompensationEV = s.params.exposureCompensationEV
        }
        if items.contains(.filmFormat) {
            out.params.filmFormatMM = s.params.filmFormatMM
            out.params.filmFrame = s.params.filmFrame
            out.params.filmSide = s.params.filmSide
            out.params.sideLengthMM = s.params.sideLengthMM
        }
        if items.contains(.filmEdge) {
            out.params.filmEdge = s.params.filmEdge
            out.params.filmEdge.copyWideLeak(from: target.params.filmEdge)
            out.params.filmEdge.framing = target.params.filmEdge.framing
        }
        if items.contains(.wideLeak) { out.params.filmEdge.copyWideLeak(from: s.params.filmEdge) }
        if items.contains(.dateBack) {
            out.params.dateBack = s.params.dateBack
            out.params.dateBack.framing = target.params.dateBack.framing
        }
        if items.contains(.grain) {
            out.params.grainActive = s.params.grainActive
            out.params.grainSizeScale = s.params.grainSizeScale
            out.params.grainSoftness = s.params.grainSoftness
            out.params.effects.grain = s.params.effects.grain
            out.params.effects.grainLayered = s.params.effects.grainLayered
        }
        if items.contains(.halation) {
            out.params.halationActive = s.params.halationActive
            out.params.halationAmount = s.params.halationAmount
            out.params.halationHeadroom = s.params.halationHeadroom
            out.params.antihalationMode = s.params.antihalationMode
        }
        if items.contains(.scatter) {
            out.params.effects.scatter = s.params.effects.scatter
        }
        if items.contains(.developmentContrast) {
            out.params.developmentContrast = s.params.developmentContrast
        }
        if items.contains(.colourSeparation) {
            out.params.colorSeparation = s.params.colorSeparation
            out.params.effects.couplersActive = s.params.effects.couplersActive
        }
        if items.contains(.method) { out.params.darkroomRoute = s.params.darkroomRoute }
        if items.contains(.paper) { out.params.printStock = s.params.printStock }
        if items.contains(.scanExposure) { out.params.digitalScan.exposure = s.params.digitalScan.exposure }
        if items.contains(.scanContrast) { out.params.digitalScan.contrast = s.params.digitalScan.contrast }
        if items.contains(.scanTransition) { out.params.digitalScan.softness = s.params.digitalScan.softness }
        if items.contains(.scanWarmth) { out.params.digitalScan.warmth = s.params.digitalScan.warmth }
        if items.contains(.scanTint) { out.params.digitalScan.tint = s.params.digitalScan.tint }
        if items.contains(.paperGrade) {
            out.params.paperGrade = s.params.paperGrade
        }
        if items.contains(.printExposure) {
            out.params.printBrightnessStops = s.params.printBrightnessStops
        }
        if items.contains(.printYellow) { out.params.yFilterShift = s.params.yFilterShift }
        if items.contains(.printMagenta) { out.params.mFilterShift = s.params.mFilterShift }
        if items.contains(.preflash) {
            out.params.preflashExposure = s.params.preflashExposure
        }
        if items.contains(.printContrast) {
            out.params.printContrast = s.params.printContrast
        }
        if items.contains(.enlargerDiffusion) {
            out.params.enlargerDiffusion = s.params.enlargerDiffusion
            out.params.enlargerDiffusionStrength = s.params.enlargerDiffusionStrength
            out.params.enlargerDiffusionRange = s.params.enlargerDiffusionRange
        }
        if items.contains(.hdr) {
            out.params.extendedDynamicRange = s.params.extendedDynamicRange
        }
        if items.contains(.glare) {
            out.params.glareActive = s.params.glareActive
            out.params.effects.glare = s.params.effects.glare
        }
        if items.contains(.scannerSharpening) {
            out.params.scannerSharpeningActive = s.params.scannerSharpeningActive
            out.params.scannerSharpeningStrength = s.params.scannerSharpeningStrength
        }
#if SILVERPHASE_FILM_DAMAGE_LAB
        let damage = s.params.filmDamage
        if items.contains(.damageDust) { out.params.filmDamage.dust = damage.dust }
        if items.contains(.damageCleanliness) {
            out.params.filmDamage.scanCleanliness = damage.scanCleanliness ?? .standard
        }
        if items.contains(.damageScratches) { out.params.filmDamage.scratches = damage.scratches }
        if items.contains(.damageAdvance) { out.params.filmDamage.direction = damage.direction }
#endif
        if items.contains(.masks) {
            out.params.contrastMask = s.params.contrastMask
            out.masks = s.masks
        }
        if let cropRatio, let targetSize {
            out.geometry = out.geometry.applyingClipboardCropRatio(cropRatio, in: targetSize)
        }
        if out.geometry != target.geometry || items.contains(.filmEdge) || items.contains(.dateBack) {
            // This is a derived engine input, never a framing copied from the source.
            let framing = out.geometry.isIdentity ? "" : ((try? JSONEncoder().encode(out.geometry).base64EncodedString()) ?? "")
            if out.params.filmEdge.effective && (out.geometry != target.geometry || items.contains(.filmEdge)) {
                out.params.filmEdge.framing = framing
            }
            if out.params.dateBack.effective(filmEdge: out.params.filmEdge)
                && (out.geometry != target.geometry || items.contains(.dateBack)) {
                out.params.dateBack.framing = framing
            }
        }
        if out.params.cameraTone.matchesCameraBrightness == true,
           out.params.filmStock != target.params.filmStock || out.params.printStock != target.params.printStock ||
           out.params.scanFilm != target.params.scanFilm || out.params.darkroomRoute != target.params.darkroomRoute ||
           out.decode != target.decode || out.params.autoExposure != target.params.autoExposure {
            out.params.cameraTone.clearCameraBrightnessMatch()
        }
        return out
    }

    /// A single placement allocator covers both the canvas and offline
    /// targets. The deterministic settings copy above never copies a seed.
    struct PastePlacements {
#if SILVERPHASE_FILM_DAMAGE_LAB
        private var seeds: FilmDamagePasteSeeds
#endif

        init(clip: SettingsClip) {
#if SILVERPHASE_FILM_DAMAGE_LAB
            seeds = FilmDamagePasteSeeds(excluding: [clip.settings.params.filmDamage.seed])
#endif
        }

        mutating func update(_ result: inout Sidecar, previous: Sidecar, items: Set<ClipboardItem>) {
#if SILVERPHASE_FILM_DAMAGE_LAB
            let damage = result.params.filmDamage
            guard damage.requiresNewPlacement(
                pastesDustSettings: !items.isDisjoint(with: [.damageDust, .damageCleanliness]),
                pastesScratchSettings: !items.isDisjoint(with: [.damageScratches, .damageAdvance])
            ) else { return }
            // Both layers share a placement seed. Generate once per image,
            // after rejecting any oversized crop, and keep the result on disk.
            result.params.filmDamage.seed = seeds.next(avoiding: previous.params.filmDamage.seed)
            result.params.filmDamage.atlasVersion = .unified
#endif
        }
    }
}

/// A frozen source while the copy dialog is open. Checkbox edits are a draft;
/// neither the clipboard nor the remembered selection changes until confirmation.
struct SettingsCopyRequest: Identifiable {
    let id = UUID()
    let settings: Sidecar
    let sourceName: String
    let items: Set<ClipboardItem>
    let sourceSize: CGSize?
    let offered: Set<ClipboardItem>

    init(settings: Sidecar, sourceName: String, items: Set<ClipboardItem>,
         sourceSize: CGSize?, supportsCameraMatch: Bool, isPair: Bool) {
        self.settings = settings
        self.sourceName = sourceName
        self.sourceSize = sourceSize
        var offered = ClipboardItem.supported(in: settings.params)
        if sourceSize == nil { offered.remove(.cropRatio) }
        offered.remove(.matchCameraPreview) // Film Metering owns the matching mode, not its fitted EV.
        if (settings.params.cameraTone.prepExposure ?? 0) == 0 { offered.remove(.prepExposure) }
        if settings.params.exposureCompensationEV == 0 { offered.remove(.filmExposure) }
        if !settings.params.cameraTone.hasPrepAdjustments { offered.subtract(ClipboardItem.modernPrepItems) }
        if isPair { offered.subtract(ClipboardItem.modernPrepItems) }
        if isPair || !supportsCameraMatch { offered.remove(.whiteBalance) }
        if !isPair && !settings.params.cameraTone.hasLegacyAdjustments { offered.remove(.legacyTone) }
        let placement = settings.params.sceneLatitude
        if !placement.active && !settings.placementNeedsFit &&
            placement.highlightPullBack == 0 && placement.shadowPullBack == 0 {
            offered.remove(.scenePlacement)
        }
        self.offered = offered
        self.items = items.intersection(offered)
    }
}


// Matches the mobile copy policy: copy the numeric ratio, not the source crop.
// At the same ratio this is a no-op, preserving the target’s intended-size memory.
extension Geometry {
    func clipboardCropRatio(in size: CGSize) -> Double? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              crop.width.isFinite, crop.height.isFinite, crop.width > 0, crop.height > 0 else { return nil }
        let ratio = crop.width * (size.width / size.height) / crop.height
        guard ratio.isFinite, ratio > 0 else { return nil }
        return max(ratio, 1 / ratio)
    }

    func applyingClipboardCropRatio(_ longRatio: Double, in size: CGSize) -> Self {
        guard clipboardCropRatio(in: size) != nil, longRatio.isFinite, longRatio >= 1 else { return self }
        let sourceAspect = size.width / size.height
        let unturnedRatio = crop.width * sourceAspect / crop.height
        let turned = quarterTurns % 2 != 0
        let currentRatio = turned ? 1 / unturnedRatio : unturnedRatio
        let portrait = abs(currentRatio - 1) < 0.000001
            ? (turned ? sourceAspect > 1 : sourceAspect < 1) : currentRatio < 1
        let displayedRatio = portrait ? 1 / longRatio : longRatio
        let ratio = turned ? 1 / displayedRatio : displayedRatio
        guard abs(ratio - unturnedRatio) > 0.000001 else { return self }
        let area = crop.width * size.width * crop.height * size.height
        let width = sqrt(area * ratio) / size.width
        let height = sqrt(area / ratio) / size.height
        var next = self
        next.crop = CropRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height)
        next.aspect = CropAspect.allCases.first { preset in
            preset.fixedRatio.map { abs($0 - ratio) < 0.000001 } ?? false
        } ?? (abs(ratio - sourceAspect) < 0.000001 ? .original : .free)
        next = next.fitted(in: size)
        next.intendedSize = CGSize(width: next.crop.width, height: next.crop.height)
        return next
    }
}
