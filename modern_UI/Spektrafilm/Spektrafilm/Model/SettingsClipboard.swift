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
    /// The boxes the copy dialog shows. 遮罩 (the Tone Mask and local masks) is not
    /// offered while both are withdrawn (`FeatureFlags`): a box for settings
    /// that cannot be seen or changed would be a box that lies. The group stays
    /// in the model, so its fields keep their one owner.
    static var offered: [ClipboardGroup] {
        allCases.filter { $0 != .masks || FeatureFlags.masks || FeatureFlags.toneMask }
    }

    case camera, film, development, print, output, crop, masks

    /// Only the remembered checkbox selection uses the old group IDs.
    /// Map their coverage onto the current process stages; photo sidecars are unchanged.
    static func fromStored(_ names: [String]) -> Set<ClipboardGroup> {
        let legacy: [String: Set<ClipboardGroup>] = [
            "filmAndPaper": [.film, .print, .output],
            "exposure": [.film, .print], "whiteBalance": [.camera, .print],
            "filmEffects": [.camera, .film, .development],
            "printEffects": [.print, .output], "scenePlacement": [.camera],
        ]
        return names.reduce(into: []) { result, name in
            if let group = Self(rawValue: name) { result.insert(group) }
            else if let groups = legacy[name] { result.formUnion(groups) }
        }
    }

    var id: String { rawValue }

    /// The stored fields this group owns, as prefixes of the encoded sidecar
    /// (`params.effects` owns every `params.effects.*`).
    ///
    /// **Every stored field has exactly one owner or a `notCopied` reason**,
    /// and `SettingsClipboardTests` enforces it by walking the model. A new
    /// field fails that test until someone decides which it is.
    var items: [ClipboardItem] { ClipboardItem.allCases.filter { $0.group == self } }
    var paths: [String] { items.flatMap(\.paths) }

    /// Stored fields no group owns, and why.
    static let notCopied: [String: String] = [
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

    @MainActor var title: String {
        switch self {
        case .camera: InspectorStage.camera.title
        case .film: InspectorStage.film.title
        case .development: InspectorStage.development.title
        case .print: InspectorStage.print.title
        case .output: InspectorStage.output.title
        case .crop: ClipboardItem.cropRatio.title
        case .masks: L(.clipMasks)
        }
    }

    @MainActor var help: String {
        switch self {
        case .camera: T("Prep tone, white balance, lens filters and scene placement. The target fits its own scene.", "入片影调、白平衡、镜头滤镜与场景安置；目标照片按自身画面重新拟合。", "入片影調、白平衡、鏡頭濾鏡與場景安置；目標照片按自身畫面重新擬合。")
        case .film: T("Film stock, metering, film exposure, format, grain, halation and scatter.", "胶片型号、测光、胶片曝光、画幅、颗粒、光晕与散射。", "膠片型號、測光、膠片曝光、畫幅、顆粒、光暈與散射。")
        case .development: T("Development contrast and colour separation.", "显影反差与色彩分离。", "顯影反差與色彩分離。")
        case .print: T("Paper/output mode, print exposure, filter pack, preflash and enlarger diffusion.", "相纸与输出模式、印相曝光、滤色、预闪及柔光放大。", "相紙與輸出模式、印相曝光、濾色、預閃及柔光放大。")
        case .output: T("Scan sharpening, print glare and highlight expansion.", "扫描锐化、印相眩光与高光层次保留。", "掃描銳化、印相眩光與高光層次保留。")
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
        let items = names.compactMap { name -> Self? in
            guard name.hasPrefix("item.") else { return nil }
            return Self(rawValue: String(name.dropFirst(5)))
        }
        return Set(items).union(ClipboardGroup.fromStored(names).flatMap(\.items))
    }

    case lensFilter
    case whiteBalance
    case cameraDiffusion
    case prepTone
    case scenePlacement
    case filmStock
    case filmColour
    case filmMetering
    case filmExposure
    case filmFormat
    case filmEdge
    case dateBack
    case grain
    case halation
    case scatter
    case developmentContrast
    case colourSeparation
    case paper
    case printExposure
    case printFiltration
    case preflash
    case printContrast
    case enlargerDiffusion
    case hdr
    case glare
    case scannerSharpening
    case cropRatio
    case masks

    var group: ClipboardGroup {
        switch self {
        case .lensFilter, .whiteBalance, .cameraDiffusion, .prepTone, .scenePlacement: .camera
        case .filmStock, .filmColour, .filmMetering, .filmExposure, .filmFormat, .filmEdge, .dateBack, .grain, .halation, .scatter: .film
        case .developmentContrast, .colourSeparation: .development
        case .paper, .printExposure, .printFiltration, .preflash, .printContrast, .enlargerDiffusion: .print
        case .hdr, .glare, .scannerSharpening: .output
        case .cropRatio: .crop
        case .masks: .masks
        }
    }

    var paths: [String] {
        switch self {
        case .lensFilter: ["params.cameraFilter"]
        case .whiteBalance: ["decode.whiteBalance", "decode.temperature", "decode.tint"]
        case .cameraDiffusion: ["params.cameraDiffusion", "params.cameraDiffusionStrength", "params.cameraDiffusionRange"]
        case .prepTone: ["params.cameraTone"]
        case .scenePlacement: ["params.sceneLatitude", "placementNeedsFit"]
        case .filmStock: ["params.filmStock"]
        case .filmColour: ["params.filmColourActive"]
        case .filmMetering: ["params.autoExposure", "params.autoExposureMethod"]
        case .filmExposure: ["params.exposureCompensationEV"]
        case .filmFormat: ["params.filmFormatMM", "params.filmFrame", "params.filmSide", "params.sideLengthMM"]
        case .filmEdge: ["params.filmEdge"]
        case .dateBack: ["params.dateBack"]
        case .grain: ["params.grainActive", "params.grainSizeScale", "params.grainSoftness", "params.effects.grain", "params.effects.grainLayered"]
        case .halation: ["params.halationActive", "params.halationAmount", "params.halationHeadroom", "params.antihalationMode"]
        case .scatter: ["params.effects.scatter"]
        case .developmentContrast: ["params.developmentContrast"]
        case .colourSeparation: ["params.colorSeparation", "params.effects.couplersActive"]
        case .paper: ["params.printStock", "params.scanFilm", "params.digitalIntermediate", "params.paperGrade"]
        case .printExposure: ["params.printBrightnessStops"]
        case .printFiltration: ["params.yFilterShift", "params.mFilterShift"]
        case .preflash: ["params.printEffects", "params.preflashExposure"]
        case .printContrast: ["params.printContrast"]
        case .enlargerDiffusion: ["params.enlargerDiffusion", "params.enlargerDiffusionStrength", "params.enlargerDiffusionRange"]
        case .hdr: ["params.extendedDynamicRange"]
        case .glare: ["params.glareActive", "params.effects.glare"]
        case .scannerSharpening: ["params.scannerSharpeningActive", "params.scannerSharpeningStrength"]
        case .cropRatio: ["geometry.crop", "geometry.aspect", "geometry.intendedSize"]
        case .masks: ["params.contrastMask", "masks"]
        }
    }

    @MainActor var title: String {
        switch self {
        case .lensFilter: T("Lens Filter", "镜头滤镜", "鏡頭濾鏡")
        case .whiteBalance: T("White Balance", "白平衡", "白平衡")
        case .cameraDiffusion: T("Camera Diffusion", "镜头柔光", "鏡頭柔光")
        case .prepTone: T("Prep Tone and Exposure", "预处理影调与曝光", "前處理影調與曝光")
        case .scenePlacement: T("Scene Placement", "场景安置", "場景安置")
        case .filmStock: T("Film Stock", "胶片型号", "底片型號")
        case .filmColour: T("Film Colour", "胶片色彩", "底片色彩")
        case .filmMetering: T("Film Metering", "胶片测光", "底片測光")
        case .filmExposure: T("Film Exposure Compensation", "胶片曝光补偿", "底片曝光補償")
        case .filmFormat: T("Film Format", "胶片画幅", "底片片幅")
        case .filmEdge: T("Film Edge", "胶片片边", "底片邊框")
        case .dateBack: T("Date Stamp", "日期印记", "日期戳記")
        case .grain: T("Grain", "颗粒", "顆粒")
        case .halation: T("Halation", "光晕", "光暈")
        case .scatter: T("Film Scatter", "胶片散射", "底片散射")
        case .developmentContrast: T("Development Contrast", "显影反差", "顯影反差")
        case .colourSeparation: T("Colour Separation", "色彩分离", "色彩分離")
        case .paper: T("Paper and Output Mode", "相纸与输出模式", "相紙與輸出模式")
        case .printExposure: T("Print Exposure", "印相曝光", "印相曝光")
        case .printFiltration: T("Print Colour Filtration", "印相滤色", "印相濾色")
        case .preflash: T("Print Effects and Preflash", "印相效果与预闪", "印相效果與預閃")
        case .printContrast: T("Print Contrast", "印相反差", "印相反差")
        case .enlargerDiffusion: T("Enlarger Diffusion", "放大机柔光", "放大機柔光")
        case .hdr: T("Extended Dynamic Range", "扩展动态范围", "延伸動態範圍")
        case .glare: T("Print Glare", "印相眩光", "印相眩光")
        case .scannerSharpening: T("Scan Sharpening", "扫描锐化", "掃描銳利化")
        case .cropRatio: T("Crop Ratio", "裁切比例", "裁切比例")
        case .masks: L(.clipMasks)
        }
    }
}

struct SettingsClip: Equatable, Sendable {
    let items: Set<ClipboardItem>
    var groups: Set<ClipboardGroup> { Set(items.map(\.group)) }

    let cropRatio: Double?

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
    func applied(to target: Sidecar, targetSize: CGSize? = nil) -> Sidecar {
        var out = target
        let s = settings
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
        if items.contains(.prepTone) {
            var tone = s.params.cameraTone
            tone.clearCameraBrightnessMatch()
            var targetTone = target.params.cameraTone
            let matchEnabled = tone.matchesCameraBrightness == true
            let targetWasMatched = targetTone.matchesCameraBrightness == true
            if matchEnabled != targetWasMatched {
                targetTone.setCameraBrightnessMatching(matchEnabled)
            }
            if matchEnabled || targetWasMatched {
                tone.prepExposure = targetTone.prepExposure
                tone.matchedCameraExposure = targetTone.matchedCameraExposure
                tone.cameraBrightnessMatchFailed = targetTone.cameraBrightnessMatchFailed
                tone.matchedCameraHighlightLimited = targetTone.matchedCameraHighlightLimited
            }
            out.params.cameraTone = tone
        }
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
        }
        if items.contains(.filmColour) {
            out.params.filmColourActive = s.params.filmColourActive
        }
        if items.contains(.filmMetering) {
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
            out.params.filmEdge.framing = target.params.filmEdge.framing
        }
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
        if items.contains(.paper) {
            out.params.printStock = s.params.printStock
            out.params.scanFilm = s.params.scanFilm
            out.params.digitalIntermediate = s.params.digitalIntermediate
            out.params.paperGrade = s.params.paperGrade
        }
        if items.contains(.printExposure) {
            out.params.printBrightnessStops = s.params.printBrightnessStops
        }
        if items.contains(.printFiltration) {
            out.params.yFilterShift = s.params.yFilterShift
            out.params.mFilterShift = s.params.mFilterShift
        }
        if items.contains(.preflash) {
            out.params.printEffects = s.params.printEffects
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
        return out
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

    var offered: Set<ClipboardItem> {
        sourceSize == nil ? ClipboardItem.offered.subtracting([.cropRatio]) : ClipboardItem.offered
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
