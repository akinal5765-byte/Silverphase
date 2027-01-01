//  Session.swift — all application state, on the main actor.
//
//  One `Session` per app. It owns the library, the current frame's sidecar,
//  the renderer, the service client and the scheduler, and it is the only
//  thing views bind to. The flows worth knowing:
//
//    select(frame)  →  decode (Core Image, off main)  →  the display decode on canvas
//
//  Opening stops at the decode. The develop is the slow half of the path —
//  the *linear* decode rendered for the engine and the `open` that borrows
//  it — and it happens when someone asks for the print, not when they ask to
//  look at the frame. The display decode never reaches the engine:
//
//    Solve          →  linear decode → EngineFrame     →  engine open
//                   →  solve(exposure)                 →  the Exp. Comp. baseline
//                   →  solve(both)                     →  the enlarger filter pack
//                   →  reprint(live)                   →  print on canvas
//    params edit    →  the develop if the engine does not hold the frame yet,
//                      else scheduler.request         →  reprint/preview_render
//    adjustments    →  renderer.layer2 (no service)    →  redraw
//    decode edit    →  re-decode (both looks)          →  reopen
//    an edit settles→  reprint(preview resolution)      →  the full render follows
//    open(folder)   →  Browse, nothing rendered        →  select() enters Print

import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class Session: CanvasHost {
    // MARK: library
    private(set) var frames: [Frame] = [] {
        didSet {
            orderedPicks = nil
            frameIDs = frames.map(\.id)
            framePositions = Dictionary(uniqueKeysWithValues: frameIDs.enumerated().map { ($0.element, $0.offset) })
        }
    }
    private(set) var frameIDs: [URL] = []
    @ObservationIgnored private var framePositions: [URL: Int] = [:]
    @ObservationIgnored private var orderedPicks: (items: [Frame], urls: [URL])?
    private(set) var frameStates: [URL: FrameState] = [:]
    var selection: URL?

    /// The picked frames, as a set. `selectedFrames` is the read side.
    ///
    /// `private(set)` on purpose. Four things move it and nothing else may:
    /// `click`, which is the person; `open(urls:)`, where a new folder is a
    /// new set; `remove(_:)`, where a frame that goes takes its membership
    /// with it; and `select(_:)`'s callers are deliberately *not* among them —
    /// putting a frame on the canvas is not picking it, which is the whole
    /// reason the export run can walk a batch without eating it. Writable from
    /// a view, this would be a fifth notion of "selected".
    private(set) var picked: Set<URL> = [] {
        didSet { orderedPicks = nil }
    }
    /// Last direct pick; range gestures keep this fixed until another direct pick.
    private var pickAnchor: URL?

    /// Every picked frame, **in display order**.
    ///
    /// One property, so the filmstrip, the Browse grid and the export page
    /// cannot disagree about which photographs "the selected images" are —
    /// `notes.md` says "the export setting is applied to all the selected
    /// images", and RFC-017 §8 Q2 wants apply-to-all to take "the selection
    /// when there is one, the folder otherwise". When that lands this is its
    /// input; today the export page's batch is its only reader.
    ///
    /// Deliberately *not* `selection`. That one is what is on the canvas, and
    /// ⌘-click must be able to grow this set without moving it (`notes.md`:
    /// "the viewed image stays as the one the user is previously on").
    var selectedFrames: [URL] { orderedSelection.urls }
    var selectedFrameItems: [Frame] { orderedSelection.items }

    private var orderedSelection: (items: [Frame], urls: [URL]) {
        // Read both observable inputs even on a cache hit, so every view tracks changes.
        let library = frames
        let members = picked
        if let orderedPicks { return orderedPicks }
        let items: [Frame]
        if members.isEmpty {
            items = []
        } else if members.count == 1, let url = members.first, let index = framePositions[url] {
            items = [library[index]]
        } else {
            items = library.filter { members.contains($0.id) }
        }
        let result = (items: items, urls: items.map(\.id))
        orderedPicks = result
        return result
    }

    /// The canvas becomes a contact sheet only for an actual batch.
    var modernBatchGridActive: Bool { selectedFrames.count > 1 }

    /// Membership alone. The export page's grids want this and not `framing`:
    /// they draw every chosen frame the same way (`notes.md`) rather than
    /// distinguishing the one on the canvas.
    func isPicked(_ url: URL) -> Bool { picked.contains(url) }

    /// How a cell is framed, from the one place that knows.
    ///
    /// Both surfaces ask this, so "the filmstrip and Browse agree" is a
    /// property of the code rather than a convention two files keep in step
    /// by hand — which is what the two of them have failed to do before.
    func framing(of url: URL) -> FrameFraming {
        if url == selection { return .open }
        return picked.contains(url) ? .picked : .none
    }

    var libraryTitle: String = ""
    /// A Finder drop belongs to the sequence visible when the gesture began.
    /// An explicit open or clearing the last frame invalidates in-flight drops.
    @ObservationIgnored private var libraryRevision: UInt64 = 0
    @ObservationIgnored private var pendingPhotoDrop: Task<Void, Never>?

    // MARK: the current frame
    var sidecar = Sidecar()
    /// Old saved output grades remain visible, but new projects never create
    /// one. The right rail labels this compatibility state explicitly.
    var usesLegacyGrade: Bool { sidecar.adjustments.enabled && !sidecar.adjustments.isNeutral }

    /// Make a recoverable copy before leaving the old output-grade workflow.
    /// The backup suffix is deliberately outside Sidecar's indexed extension.
    func convertLegacyGradeToPhysicalOnly() {
        guard usesLegacyGrade, let image = selection else { return }
        let originalURL = Sidecar.url(for: image)
        let backupURL = originalURL.appendingPathExtension("legacy-grade-backup-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: originalURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            var archived = sidecar
            archived.source = Sidecar.identity(of: image)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(archived).write(to: backupURL, options: .atomic)
            adjustments = .default
            status = T("Physical-only render. The prior grade is saved as \(backupURL.lastPathComponent).", "仅使用物理工艺渲染。原调色已保存为 \(backupURL.lastPathComponent)。", "僅使用物理工藝算繪。原調色已儲存為 \(backupURL.lastPathComponent)。")
        } catch {
            status = T("Could not back up the legacy grade: \(error.localizedDescription)", "无法备份旧版调色：\(error.localizedDescription)", "無法備份舊版調色：\(error.localizedDescription)")
        }
    }
#if SILVERPHASE_FILM_DAMAGE_LAB
    var canApplyFilmDamage: Bool {
        !digitalIntermediateActive && (!params.scanFilm || filmIsPositive)
            && !params.filmPresentationActive && workingSpaceName == Self.defaultWorkingSpace
            && renderer.filmDamageResourcesAvailable(for: params.filmDamage.effectiveAtlasVersion)
    }

    var filmDamagePlan: FilmDamagePlan? {
        let damage = params.filmDamage
        guard canApplyFilmDamage, damage.dust || damage.scratches else { return nil }
        let size = decoded?.pixelSize ?? displaySourceSize ?? .zero
        let aspect: Double = min(size.width, size.height) > 0
            ? Double(max(size.width, size.height) / min(size.width, size.height)) : 1.5
        let long = Self.filmFormatMM(side: FilmSide(rawValue: params.filmSide) ?? .short,
                                    sideLengthMM: params.sideLengthMM, aspect: aspect)
        let uprightAspect: Double? = min(size.width, size.height) > 0
            ? Double(size.width/size.height) : nil
        let matchesScan = !CommandLine.arguments.contains("--film-damage-proof-legacy-optics")
        let knownStock = catalog.stock(params.filmStock) != nil
        let canUse135 = matchesScan && params.filmFrame == "135" && params.rendersFilmColour
            && knownStock && !filmIsMonochrome
        let args = CommandLine.arguments
        let dustLook = args.firstIndex(of: "--film-damage-proof-super8-look")
            .flatMap { args.indices.contains($0+1) ? FilmDamagePlan.Super8DustLook(rawValue: args[$0+1]) : nil }
        let s8Shoulder = args.firstIndex(of: "--film-damage-proof-s8-bright-shoulder")
            .flatMap { args.indices.contains($0+1) ? Float(args[$0+1]) : nil }
            .flatMap { $0.isFinite ? max(0,min(0.45,$0)) : nil }
        let shadowDebris = args.firstIndex(of: "--film-damage-proof-s8-shadow-debris")
            .flatMap { args.indices.contains($0+1) ? Float(args[$0+1]) : nil }
            .flatMap { $0.isFinite ? max(0,min(0.85,$0)) : nil }
        let s8ReversalBright = args.firstIndex(of: "--film-damage-proof-s8-reversal-bright")
            .flatMap { args.indices.contains($0+1) ? Float(args[$0+1]) : nil }
            .flatMap { $0.isFinite ? max(0, min(0.74, $0)) : nil }
        let canUseSuper8Reversal = matchesScan && params.filmFrame == "Super 8"
            && params.rendersFilmColour && knownStock && filmIsPositive && !filmIsMonochrome
        return .init(settings: damage, format: params.filmFrame, longMM: long, uprightAspect: uprightAspect,
                     restrained135: !CommandLine.arguments.contains("--film-damage-proof-keep-135-highlights"),
                     scanned135: canUse135 ? (filmIsPositive ? .colorReversal : .colorNegative) : nil,
                     observedSuper8Fibers: matchesScan && params.filmFrame == "Super 8",
                     revisedDustCalibration: !args.contains("--film-damage-proof-previous-dust"),
                     super8DustLook: dustLook ?? .shapeAndOptics,
                     selectModulatedBrightTracks: !args.contains("--film-damage-proof-original-scratch-masks"),
                     super8BrightTrackShoulder: s8Shoulder ?? FilmDamagePlan.calibratedSuper8TrackShoulder,
                     super8ShadowDebrisMix: shadowDebris ?? FilmDamagePlan.calibratedSuper8ShadowDebrisMix,
                     super8ReversalBrightDustFraction: canUseSuper8Reversal ? (s8ReversalBright ?? FilmDamagePlan.calibratedSuper8ReversalBrightDustFraction) : nil)
    }
#endif
    var halfFramePair: HalfFramePair?
    var params: FilmParams {
        get { sidecar.params }
        set { guard newValue != sidecar.params else { return }
              PerformanceTrace.event("Physical Parameter Changed")
              let old = sidecar.params
              var p = newValue
              resolveFilmPresentation(&p)
              if cameraMatchContextChanged(from: old, to: p) {
                  invalidateCameraBrightnessRequest()
                  if p.cameraTone.matchesCameraBrightness == true { p.cameraTone.clearCameraBrightnessMatch() }
              } else if old.cameraTone.matchedCameraDecode != p.cameraTone.matchedCameraDecode {
                  // Reselecting Match Original intentionally asks for a fresh
                  // fit even when the choice's label has not changed.
                  invalidateCameraBrightnessRequest()
              }
              let sizeChanged = old.filmImageLongEdge != p.filmImageLongEdge
              let colourChanged = old.rendersFilmColour != p.rendersFilmColour || old.mixesFilm != p.mixesFilm
              let inputChanged = colourChanged || sizeChanged || old.filmEdge.effective != p.filmEdge.effective || old.filmEdge.format != p.filmEdge.format || old.filmPresentationActive != p.filmPresentationActive || (halfFramePair != nil && p.delta(from: old).layers.contains(.shoot))
              guard !inputChanged || halfFramePair != nil || validateFilmImageSize(p, geometry: geometry) else { return }
              pushUndo()
              if renderer.holdForNegative || renderer.showingFilmScan {
                  negativePending = false
                  ceremonyArmed = false
                  renderer.cancelFilmDevelopment()
              }
              sidecar.params = p
#if SILVERPHASE_FILM_DAMAGE_LAB
              if p.filmDamage != old.filmDamage {
                  renderer.needsDraw?()
                  var withoutDamage = p
                  withoutDamage.filmDamage = old.filmDamage
                  if withoutDamage == old { scheduleSave(); return }
              }
#endif
              if p.filmPresentationActive { comparing = false; toggledOriginal(false) }
              renderer.geometry = p.filmPresentationActive ? .default : sidecar.geometry
              if inputChanged {
                  if sizeChanged || colourChanged { wantsDevelop = true }
                  if var pair = halfFramePair, let url = selection { pair.onStrip = p.filmEdge.effective; try? pair.save(to: url); halfFramePair = pair }
                  scheduleReopen()
              } else { requestPrint() }
              markStale(); scheduleSave() }
    }
    var adjustments: Adjustments {
        get { sidecar.adjustments }
        set { guard newValue != sidecar.adjustments else { return }
              PerformanceTrace.event("Output Adjustment Changed")
              pushUndo()
              let curvesChanged = newValue.curves != sidecar.adjustments.curves
              sidecar.adjustments = newValue
              renderer.legacyGradeActive = usesLegacyGrade
              renderer.layer2 = newValue.uniforms
              if curvesChanged { renderer.setCurves(newValue.curves) } else { renderer.needsDraw?() }
              scheduleSave() }
    }
    var decode: DecodeSettings {
        get { interactiveDecodeWanted ?? sidecar.decode }
        set {
            guard newValue != decode else { return }
            // Re-decode an existing print as a print, including a restored
            // cached print whose engine session has not been opened yet.
            if serviceSessionID != nil || selection.flatMap({ renderer.store.print(for: $0) }) != nil {
                wantsDevelop = true
            }
            pushUndo()
            // Keep the last valid fit with the last decoded image. The
            // replacement decode invalidates its stamp when it actually lands.
            // Clearing the baseline here let the scheduler render at zero EV
            // while the replacement RAW was still being decoded.
            if parameterInteractionActive || interactiveDecodeTask != nil {
                interactiveDecodeWanted = newValue
                scheduleSave()
                startInteractiveDecode()
            } else {
                invalidateCameraBrightnessRequest()
                sidecar.decode = newValue; scheduleSave(); scheduleReopen()
            }
        }
    }
    /// Crop, straighten, quarter turns and flips. Every mutation goes
    /// through `Geometry`'s own fitted-by-construction methods, so nothing
    /// assigned here can put a corner outside the frame.
    var geometry: Geometry {
        get { sidecar.geometry }
        set { guard halfFramePair == nil, newValue != sidecar.geometry else { return }
              let resizeChanged = params.filmImageLongEdge != nil &&
                  (sidecar.geometry.crop.width != newValue.crop.width || sidecar.geometry.crop.height != newValue.crop.height)
              guard !resizeChanged || validateFilmImageSize(params, geometry: newValue) else { return }
              pushUndo()
              sidecar.geometry = newValue
              renderer.geometry = params.filmPresentationActive ? .default : newValue
              if params.filmPresentationActive {
                  sidecar.params.filmEdge.framing = (try? JSONEncoder().encode(newValue).base64EncodedString()) ?? ""
                  scheduleReopen()
              } else if resizeChanged {
                  markStale()
                  scheduleReopen()
              }
              // A crop changes the physical scale only if the user has said
              // it should (`physicalAspect`). Off — the default — this is a
              // no-op, and the check is here rather than inside so that the
              // common case does not walk the arithmetic on every drag event.
              if Session.recalculateEffectsAfterCrop { recomputeFilmFormat() }
              scheduleSave() }
    }
    /// The live tier's pixel size, which is what the geometry is normalised
    /// against. Zero before the first image lands.
    var sourceImageSize: CGSize { renderer.sourceSize ?? .zero }

    /// The frame's **own** pixels, whatever tier is on the canvas, or nil
    /// before a decode has landed.
    ///
    /// `renderer.sourceSize` is the size the viewport is expressed against,
    /// and since D4 that is the native frame: "100 %" has to mean one native
    /// pixel per device pixel while a 1600 px live tier of a 6000 px frame is
    /// on screen, not one *texture* pixel. A nil means "the frame's size is
    /// not known yet", and the callers pass it as "leave the size alone".
    private var nativeSourceSize: CGSize? { decoded?.pixelSize ?? displaySourceSize }

    var filmImageOriginalLongEdge: Int {
        guard let source = nativeSourceSize else { return 0 }
        let picture = FilmCanvasInput.pictureSize(source, params: params, geometry: geometry)
        return Int(max(picture.width, picture.height).rounded())
    }

    func setFilmImageLongEdge(_ edge: Int?) -> Bool {
        guard nativeSourceSize != nil, selection != nil, halfFramePair == nil else { return false }
        var next = params
        next.filmImageLongEdge = edge
        params = next
        return params.filmImageLongEdge == edge
    }

    private func validateFilmImageSize(_ params: FilmParams, geometry: Geometry) -> Bool {
        guard let source = nativeSourceSize else { return true }
        let valid = fitsFilmImageSize(params, geometry: geometry, source: source)
        if !valid { status = filmSizeLimitMessage }
        return valid
    }

    private func fitsFilmImageSize(_ params: FilmParams, geometry: Geometry, source: CGSize) -> Bool {
        guard let target = params.filmImageLongEdge else { return true }
        let picture = FilmCanvasInput.pictureSize(source, params: params, geometry: geometry)
        let frame = params.filmPresentationActive ? picture : source
        do {
            let size = try FilmCanvasInput.workingSize(source: frame, crop: picture, longEdge: target)
            guard Int(size.width * size.height) <= renderer.device.maxBufferLength / 16 else {
                throw FilmCanvasInput.SizeError.limits
            }
            return true
        } catch {
            return false
        }
    }

    private var filmSizeLimitMessage: String {
        T("The requested size and crop exceed the film frame's pixel limit.",
          "这个尺寸与裁切组合超过了入片像素上限。",
          "這個尺寸與裁切組合超過了入片像素上限。")
    }

    // MARK: masks (蒙版) — Layer 2, local
    //
    // A mask is a region plus its own adjustments (`Model/Mask.swift`), so it
    // runs in the same kernel the right panel does and reaches no service.
    // Everything here is one write path: change the list, repack, redraw.

    var masks: [EditMask] {
        get { sidecar.masks }
        set { guard newValue != sidecar.masks else { return }
              pushUndo()
              sidecar.masks = newValue
              syncMasks()
              scheduleSave() }
    }
    /// The mask being edited. Its region is tinted red on the canvas (unless
    /// the overlay is off) and its handles are draggable.
    var selectedMaskID: UUID? { didSet { guard oldValue != selectedMaskID else { return }; syncMasks() } }
    /// The red coverage tint. Every editor has one and every editor's users
    /// turn it off, so it is a toggle rather than a mode.
    var maskOverlayVisible = true { didSet { guard oldValue != maskOverlayVisible else { return }; syncMasks() } }
    /// The colour-range component waiting for an eyedropper click, if any.
    var maskColorPick: UUID?

    var selectedMask: EditMask? {
        get { masks.first { $0.id == selectedMaskID } }
        set {
            guard let newValue, let i = masks.firstIndex(where: { $0.id == newValue.id }) else { return }
            var list = masks; list[i] = newValue; masks = list
        }
    }

    /// Repack for the kernel. Disabled and empty masks are dropped here
    /// rather than branched on per pixel, so the shader's loop is only over
    /// masks that can actually do something.
    private func syncMasks() {
        // `FeatureFlags.masks` is off while the user redesigns the system.
        // The sidecar still carries whatever masks it had — nothing is
        // deleted — but none of them reaches a pixel, so a frame saved with
        // masks looks the same as one saved without while the feature is
        // withdrawn. That is the difference between hiding a feature and
        // hiding its effect, and only the second one is honest.
        guard FeatureFlags.masks else {
            guard !renderer.masks.isEmpty || renderer.maskOverlay >= 0 else { return }
            renderer.masks = []
            renderer.maskOverlay = -1
            renderer.needsDraw?()
            return
        }
        let live = masks.filter { $0.enabled && !$0.isEmpty }.prefix(EditMask.maxCount)
        renderer.masks = live.map { $0.uniform() }
        renderer.maskOverlay = maskOverlayVisible
            ? Int32(live.firstIndex { $0.id == selectedMaskID }.map(Int32.init) ?? -1)
            : -1
        renderer.needsDraw?()
    }

    /// The draggable grips on the selected mask's geometry, in
    /// source-normalised coordinates. `CanvasNSView` hit-tests these and
    /// `MaskOverlay` draws them, so the two cannot disagree about where a
    /// grip is.
    var maskHandles: [MaskHandle] {
        guard FeatureFlags.masks else { return [] }
        guard let m = selectedMask, m.enabled, sourceImageSize.width > 1 else { return [] }
        let size = sourceImageSize
        return m.components.flatMap { c -> [MaskHandle] in
            switch c.kind {
            case .linearGradient:
                [MaskHandle(component: c.id, role: .a, position: c.a),
                 MaskHandle(component: c.id, role: .b, position: c.b)]
            case .radialGradient:
                [MaskHandle(component: c.id, role: .centre, position: c.a),
                 MaskHandle(component: c.id, role: .radiusX, position: MaskGeometry.point(on: c, at: 0, imageSize: size)),
                 MaskHandle(component: c.id, role: .radiusY, position: MaskGeometry.point(on: c, at: .pi / 2, imageSize: size)),
                 MaskHandle(component: c.id, role: .rotate, position: MaskGeometry.point(on: c, at: 0, scale: 1.3, imageSize: size))]
            default: []
            }
        }
    }

    /// Apply a grip drag. `n` is where the pointer is, source-normalised.
    func maskHandleDragged(_ h: MaskHandle, to n: CGPoint) {
        guard var m = selectedMask, let i = m.components.firstIndex(where: { $0.id == h.component }) else { return }
        var c = m.components[i]
        let size = sourceImageSize
        // Long-edge units, matching `toLongEdge` in the shader — the radii
        // are in them, so the arithmetic has to be too or a drag on a 3:2
        // frame resizes the wrong axis.
        let long = max(size.width, size.height)
        let sx = size.width / long, sy = size.height / long
        switch h.role {
        case .a: c.a = n
        case .b: c.b = n
        case .centre:
            let d = CGSize(width: n.x - c.a.x, height: n.y - c.a.y)
            c.a = n
            // A linear component in the same mask does not move with a
            // radial's centre, but a radial's own geometry is its centre, so
            // there is nothing else to carry.
            _ = d
        case .radiusX, .radiusY, .rotate:
            let dx = (n.x - c.a.x) * sx, dy = (n.y - c.a.y) * sy
            if h.role == .rotate {
                c.angle = atan2(dy, dx) * 180 / .pi
            } else {
                let a = c.angle * .pi / 180
                let ex = dx * cos(a) + dy * sin(a)
                let ey = -dx * sin(a) + dy * cos(a)
                if h.role == .radiusX { c.radii.width = max(abs(ex), 0.01) }
                else { c.radii.height = max(abs(ey), 0.01) }
            }
        }
        m.components[i] = c
        selectedMask = m
    }

    func addMask(_ kind: MaskComponentKind) {
        guard masks.count < EditMask.maxCount else {
            lastError = "Eight masks is the limit."
            return
        }
        var m = EditMask.make(kind)
        // Names repeat in Lightroom too, but a number is worth more than a
        // second "Radial Gradient" in the list.
        let n = masks.filter { $0.name.hasPrefix(kind.label) }.count
        if n > 0 { m.name = "\(kind.label) \(n + 1)" }
        masks.append(m)
        selectedMaskID = m.id
    }

    func deleteMask(_ id: UUID) {
        masks.removeAll { $0.id == id }
        if selectedMaskID == id { selectedMaskID = masks.last?.id }
    }

    func duplicateMask(_ id: UUID) {
        guard masks.count < EditMask.maxCount, var m = masks.first(where: { $0.id == id }) else { return }
        m.id = UUID()
        m.name += " copy"
        m.components = m.components.map { var c = $0; c.id = UUID(); return c }
        masks.append(m)
        selectedMaskID = m.id
    }
    private let decodeResidency: DecodeResidency
    var decoded: DecodedImage? { decodeResidency.image }
    /// The source's native long edge. The escalation decision is about the
    /// *file's* resolution, not the live tier's 1600 px: a 45 MP frame needs a
    /// real render long before a 2 MP one does.
    private(set) var sourceLongEdge: CGFloat = 0
    private(set) var exif: EXIFReadout?
    private var exifTask: Task<Void, Never>?
    private var exifGeneration = 0
    private let exifReader: @Sendable (URL) -> EXIFReadout?

    // MARK: ui state
    //
    // Keys are namespaced. The previous version of this app shipped under the
    // same bundle identifier and left its own `leftCollapsed`,
    // `filmstripCollapsed`, `dock.*` and `panel.*` values behind, so an
    // unprefixed key is not this app's state — it is whatever that build last
    // wrote, and it opened this one with both panels and the filmstrip folded
    // away for no reason the user could see.
    nonisolated static let uiKey = "ui2."
    // **The two rails start folded**, leaving the photograph the full width
    // of the window. They are deliberately not
    // restored from the last session.
    //
    // Opening a rail is a momentary thing you do to choose a material or edit
    // parameters. Writing it to disk would mean one such moment decides
    // how the app looks every time it is opened afterwards. The comment above
    // describes the previous build shipping exactly that bug from stale keys;
    // restoring our own is the same outcome by a tidier route.
    //
    // They still fold, and the fold still lasts as long as the window does.
    // It just does not outlive it.
    var leftCollapsed = true
    var rightCollapsed = true
    /// **Which physical stage the rail is showing.** The rail shows one at a
    /// time; the tool bar's stage buttons and this property are the only way
    /// it changes.
    var inspectorStage: InspectorStage = .camera
    /// The right-hand Film stage is the material-selection mode: the bottom
    /// slot becomes the film and paper chooser instead of the navigator.
    var panelsHidden = false
    func togglePanels() { panelsHidden.toggle() }
    var showsBottomStrip: Bool {
        !panelsHidden && !frames.isEmpty && (!isLightroomEditing || modernFilmChooserActive || darkroomPaperBrowserActive)
    }
    var bottomChromeOcclusion: CGFloat {
        showsBottomStrip && (!filmstripCollapsed || darkroomPaperBrowserActive)
            ? Theme.Metric.modernBottomStripHeight + Theme.Metric.modernSurfaceGutter : 0
    }

    var modernFilmChooserActive: Bool {
        !modernBatchGridActive && !showExport
            && !rightCollapsed && inspectorStage == .film
    }
    // Darkroom optical print uses the bottom shelf for paper, just as the
    // Film stage uses it for film. This is derived from the visible stage
    // and current recipe, never from a separate toggle or saved tab.
    var darkroomPaperBrowserActive: Bool {
        !frames.isEmpty && selection != nil && !modernBatchGridActive && !showExport
            && !rightCollapsed && !panelsHidden && inspectorStage == .print && effectiveDarkroomRoute.usesPaper
    }

    func setCanvasOcclusion(left: CGFloat, right: CGFloat,
                            top: CGFloat = 0, bottom: CGFloat = 0) {
        let old = renderer.viewport
        renderer.viewport.setObscuredEdges(left: left, right: right, top: top, bottom: bottom)
        guard renderer.viewport != old else { return }
        if renderer.editingCrop { renderer.fitRotatedPhoto() }
        viewportChanged()
        renderer.needsDraw?()
    }

    func selectInspectorStage(_ stage: InspectorStage) {
        let wasExporting = showExport
        showExport = false
        if !panelsHidden && !wasExporting && !rightCollapsed && inspectorStage == stage {
            rightCollapsed = true
        } else {
            panelsHidden = false
            revealInspectorStage(stage)
        }
    }

    private func revealInspectorStage(_ stage: InspectorStage) {
        inspectorStage = stage
        // A stage is a destination. Restore its controls if the group was
        // saved as folded by an older inspector layout.
        let key = stage == .geometry ? "crop" : stage.rawValue
        UserDefaults.standard.set(true, forKey: Session.uiKey + "section." + key)
        rightCollapsed = false
    }
    var topCollapsed = UserDefaults.standard.bool(forKey: Session.uiKey + "topCollapsed") { didSet { UserDefaults.standard.set(topCollapsed, forKey: Session.uiKey + "topCollapsed") } }
    var filmstripCollapsed = UserDefaults.standard.bool(forKey: Session.uiKey + "filmstripCollapsed") { didSet { UserDefaults.standard.set(filmstripCollapsed, forKey: Session.uiKey + "filmstripCollapsed") } }
    /// Snapshot mode only: hold both rails at `PanelWidthRange.standard`.
    ///
    /// A rail's width is the user's and persists, so a rail dragged wide in
    /// some earlier session would be what every capture measured — the same
    /// defect the collapse flags had, which cost a round of "the layout
    /// drifted" before anyone noticed a card was simply absent. A capture is
    /// a check against the drawing, and the drawing's width is `standard`.
    var snapshotPanelWidths = false

    var tool: CanvasTool = .select {
        didSet {
            guard oldValue != tool else { return }
            // Entering the crop tool shows the whole frame; leaving it fits
            // the crop. The renderer does both from this one flag.
            renderer.editingCrop = tool == .crop
            // Entering the tool pivots on the crop's centre without moving
            // anything, so no viewport change announces it — take the mirror
            // straight from the renderer.
            cropPivot = renderer.cropPivot
            // What Esc goes back to. Taken on the way *in*, so a crop the user
            // spent a minute on is not lost by leaving the tool with the
            // mouse and coming back — only Esc discards, and only back to
            // where this session of the tool started.
            cropEntryGeometry = tool == .crop ? geometry : nil
            renderer.needsDraw?()
        }
    }
    /// The crop as it was when the crop tool was entered. See `cancelCrop`.
    private var cropEntryGeometry: Geometry?

    /// Zoom and pan are the crop tool's business while it is up: the view
    /// there is fitted to the whole (turned) photograph and the user cannot
    /// move it — see `Renderer.fitRotatedPhoto`. Every control that would
    /// move it is disabled and greyed rather than left to no-op, so the
    /// toolbar says why nothing happens.
    var zoomLocked: Bool { tool == .crop }

    /// Return: keep what is on screen and leave the tool.
    func commitCrop() {
        guard tool == .crop else { return }
        cropEntryGeometry = nil
        tool = .select
    }

    /// Esc: put the crop back to where the tool was entered and leave.
    ///
    /// Not an undo step of its own — `geometry`'s setter already pushes one —
    /// so ⌘Z after an Esc reaches the edit before the crop, which is what
    /// "cancel" is supposed to have left behind.
    func cancelCrop() {
        guard tool == .crop else { return }
        if let g = cropEntryGeometry, g != geometry { geometry = g }
        cropEntryGeometry = nil
        tool = .select
    }
    /// An observable mirror of the renderer's viewport, so `CropOverlay` can
    /// draw handles in view coordinates. The renderer is not `@Observable`
    /// and should not become so — it is touched per draw.
    private(set) var viewportSnapshot = ViewportState()
    /// The Latitude section's measurement and Scene Placement's refusals
    /// (`Model/Latitude.swift`).
    let latitude = LatitudeModel()
    /// The crop tool's pivot, mirrored from the renderer for the same reason
    /// and the same audience: the overlay draws in edit space, which is a
    /// rotation about this point. The renderer owns it — it feeds the uniform
    /// and carries the re-pivot rule — and every change it makes to it is
    /// accompanied by a viewport change, so this stays current through
    /// `viewportChanged` (plus the tool's own entry, which moves nothing).
    private(set) var cropPivot = CGPoint(x: 0.5, y: 0.5)
    /// The ⌘-drag straighten line, while one is being drawn.
    private(set) var straightenPreview: StraightenLine?
    /// Which executor the service is rendering with, once `open` has said.
    /// Shown in the status bar: "it feels slow" is not diagnosable without
    /// it, and the app ran a whole session on the CPU core because nothing
    /// asked.
    private(set) var backend: Capabilities.Backend?
    var renderCore: String? { backend?.renderCore }
    var curvePickerActive = false
    var wbPickerActive = false
    var pickerActive: Bool { curvePickerActive || wbPickerActive || maskColorPick != nil }
    var zoomPercent = 100
    var isFit = true
    /// Mirrors `Renderer.showOriginal` so the canvas badge can react: the
    /// renderer is a plain class, not `@Observable`.
    var showingOriginal = false

    // MARK: the negative-to-positive moment

    /// Whether the **next** print to land gets the ceremony — the frame
    /// arriving as the film that was just developed, and being wiped to the
    /// print when the reader presses Print.
    ///
    /// Armed by an open and consumed by the first print that lands, so it is
    /// the first frame of a batch (or the only frame of a handoff) whose
    /// develop gets it and every later one that does not. Switching away from
    /// a frame that is still showing its film disarms nothing and loses
    /// nothing: the flag is already spent, so coming back auto-develops.
    private var ceremonyArmed = false
    /// The frame is on the canvas as its **film**, waiting for Print.
    private(set) var negativePending = false

    /// Print the negative: bring the print up in the paper.
    ///
    /// The film gives way to paper, then neutral and color densities emerge
    /// across the whole sheet. DI uses a short scan crossfade instead.
    /// The canvas owns the duration
    /// (`Renderer.printDevelopSeconds`) because it owns the clock.
    func printNegative() {
        guard negativePending, renderer.filmScan != nil else { return }
        negativePending = false
        // The canvas owns the *how* of the animation — it is the only thing
        // that knows when a frame is being drawn, and a sleep loop here is what
        // made the first version judder. See `Renderer.printTheNegative`.
        renderer.printTheNegative()
    }

    /// Ask the engine for this frame as the **film** rather than as the print
    /// of it, and put it on the canvas with the wipe at 0 — all film.
    ///
    /// `spk_preview_scan` renders on a probe copy of the parameters, so the
    /// session is untouched: `scan_film` is the paper list's "No Print
    /// Profile" and setting it on the wire would move the interface.
    private func requestFilmScan(for url: URL) {
        let generation = serviceGeneration
        let recipe = params
        Task { [weak self, client] in
            let texture = (try? await client.previewScan(tier: "live"))?.texture
            await MainActor.run {
                guard let self, self.serviceGeneration == generation,
                      self.params == recipe else { return }
                self.finishFilmScan(texture, for: url)
            }
        }
    }

    /// Resolve the one-frame hold on every result for the selected frame.
    /// A newer render may make this scan obsolete while it is in flight; in
    /// that case show the print already in hand rather than leaving the canvas
    /// blank. A result for a frame we have left must not alter the new frame.
    func finishFilmScan(_ texture: MTLTexture?, for url: URL) {
        guard selection == url else { return }
        guard let texture, !busy else {
            renderer.holdForNegative = false
            return
        }
        guard !renderer.reduceMotion(), !params.scanFilm else {
            renderer.cancelFilmDevelopment()
            negativePending = false
            return
        }
        renderer.developmentStyle = (digitalIntermediateActive || params.scansDigitally) ? .scan : .paper
        renderer.filmScan = texture
        renderer.develop = 0
        renderer.holdForNegative = false
        negativePending = true
        status = T("\(url.lastPathComponent)  ·  the film, developed", "\(url.lastPathComponent) · 胶片已显影", "\(url.lastPathComponent) · 底片已顯影")
    }

    /// Canvas information: under the histogram in Modern, top-right in Traditional.
    ///
    /// One list rather than conditions written into the view. Traditional's
    /// `CompareOverlay` also uses the count to avoid its top-right "After"
    /// label colliding with that layout's badge stack.
    var canvasBadges: [String] { canvasStatusBadges(includeResolution: true) }

    func canvasStatusBadges(includeResolution: Bool) -> [String] {
        var badges: [String] = []
        // **Before the develop lands, the canvas is the decode**, and that has
        // to be said out loud. It was not: a plain photograph with a "preview"
        // badge reads as "here is your print, at preview resolution" — and it
        // is not a print at all, it is Apple's decode with no film in it. A
        // user dropped a frame, saw the untouched photograph under a badge
        // that said "preview", and concluded the film and paper they had
        // chosen were not being applied; clicking Solve appeared to fix it,
        // because that re-rendered. Measured on a 60 MP frame the gap is
        // ~4.4 s to the first print and ~4.8 s more to the full one.
        //
        // The condition is the same one `scheduleNativeOriginal` uses to
        // decide whether the canvas is still the decode — the print store,
        // not a flag — so the two cannot disagree.
        if let url = selection, renderer.store.print(for: url) == nil || renderer.holdForNegative {
            badges.append(L(.statusDecodeOnly))
        }
        // Space is a decode-vs-print comparison, and the spec's "show
        // original" was ambiguous about which; the label says which
        // (HANDOFF §6) — and that the decode is Apple's rendering of it.
        if showingOriginal { badges.append(T("original · decode", "原图 · 解码", "原圖 · 解碼")) }
        if includeResolution {
            if fullPending { badges.append(L(.statusFullPending)) }
            else if renderer.showsFullRender { badges.append(L(.statusFull)) }
        }
        // **"preview" means "this is your print, at preview resolution"** — so
        // it is only true once a print exists. Before that the badge above
        // already says the canvas is still developing, and printing both read
        // as "显影中… / preview", which is one fact told twice.
        if previewSoft && selection != nil, renderer.store.print(for: selection!) != nil {
            badges.append(T("preview", "预览", "預覽"))
        }
        // Refusals are visible on the existing canvas surface. A forecast or
        // reserve-only shortfall never claims that work was refused.
        if let refusal { badges.append(refusal.badge) }
        if let hint = nativeOriginalMemoryAction { badges.append(hint) }
        return badges
    }

    /// A frame the app declined to render, and why (§11.5). Set from
    /// `EngineMessage`'s classification rather than by matching text here, so
    /// the badge, the sentence in the status bar and the `error` record cannot
    /// disagree about what happened.
    private(set) var refusal: Refusal?
    struct Refusal: Equatable, Sendable {
        var badge: String
        var message: String
        var kind: EngineMessage.Kind
        var operation: String? = nil
    }

    // Forecasts and reserve-only shortfalls are diagnostic, not UI errors.
    private var warnedAboutProjection = false
    private var nativeOriginalMemoryBlocked = false
    var nativeOriginalMemoryAction: String? {
        guard nativeOriginalMemoryBlocked, comparing || showingOriginal else { return nil }
        return T("Full-size original unavailable. Close other apps and try again.",
                 "无法加载全尺寸原图。关闭其他应用后重试。",
                 "無法載入完整尺寸的原圖。關閉其他 App 後再試。")
    }

    // MARK: before / after
    //
    // Capture One's split: the decoded frame on the left of a draggable line,
    // the print on its right, both through the same crop. The shader does the
    // pixels (`canvasFragment`); `Canvas/CompareOverlay.swift` does the line,
    // the handle and the two labels, because a one-point line drawn into the
    // image would be resampled with it.
    //
    // These mirror the renderer, which is not `@Observable` — the same
    // arrangement `viewportSnapshot` uses and for the same reason.

    var comparing = false {
        didSet {
            guard oldValue != comparing else { return }
            if comparing { leaveCropTool(); requestNativeOriginal(trigger: "comparing") }
            renderer.compareSplit = comparing
        }
    }
    /// 0…1 across the output. Stored here so the overlay can bind to it.
    var comparePosition: Double = 0.5 {
        didSet {
            let clamped = comparePosition.clamped(to: 0...1)
            if clamped != comparePosition { comparePosition = clamped; return }
            renderer.comparePosition = Float(comparePosition)
        }
    }
    /// There has to be something to compare against: the decode preview, which
    /// arrives with the frame.
    var canCompare: Bool { selection != nil && renderer.canCompare && !params.filmPresentationActive }
    var histogram: [Float] = Array(repeating: 0, count: 1024)
    var hoverValue: SIMD3<Float>?      // encoded RGB under the cursor, for the curve readout
    var status = T("Open a folder or an image to begin.", "打开文件夹或图像即可开始。", "開啟檔案夾或影像即可開始。")
    var busy = false
    var previewSoft = false            // the canvas shows a stale/interpolated print
    /// Whether the canvas holds the frame at its **own** resolution with
    /// nothing pending — no interpolated print, no render on its way, and no
    /// deferred native original. What the snapshot harness waits on before it
    /// captures.
    var canvasIsSettled: Bool {
        !fullPending && !nativeOriginalInFlight && (!wantsFullRender || renderer.showsFullRender)
    }
    var serviceReady = false
    var lastError: String?
    var exportProgress: Double?
    /// A batch export is walking the picked set (`ExportPage.run`).
    ///
    /// The exporter writes **whatever frame is open**, and the run opens each
    /// frame in turn with `select`. While this is set, every *person's* way of
    /// changing the open frame or the set — `click`, `open(_:)`, `togglePick`,
    /// `open(urls:)`, the arrow keys through `click` — is a no-op, so a click
    /// mid-batch cannot put a different frame under the file being written.
    /// `select` itself is not gated: it is the run's own door.
    var lightroomDestination: URL?
    var lightroomInput: URL?
    var batchExporting = false

    /// Every library frame's geometry as last saved, for the thumbnails that
    /// mask each frame's crop (`CropMaskedThumbnail`). Read from the sidecars
    /// `open(urls:)` already loads, and kept by `flushSave` and
    /// `refreshState`. The open frame is not read from here — see
    /// `thumbnailGeometry(for:)`.
    private(set) var savedGeometry: [URL: Geometry] = [:]

    /// The geometry a frame's thumbnail is drawn with: the live one for the
    /// frame on the canvas, so a crop drag shows in the strip as it happens,
    /// and the saved one for every other.
    func thumbnailGeometry(for url: URL) -> Geometry {
        url == selection ? geometry : (savedGeometry[url] ?? .default)
    }
    var lastRenderMs: Double = 0
    private var statusBase: String?
    var stockWarning: String?
    var showExport = false

    // MARK: - colour

    /// The space the engine develops into **and the space the canvas draws in**,
    /// as the *engine* named it (RFC-018 §5.1).
    ///
    /// One name where there used to be two. It is read from every open reply
    /// rather than assumed — `spk_open`'s convention is ProPhoto RGB, but an
    /// explicit `io.output_color_space` in the delta wins — and it is now the
    /// only colour fact on this line, because the canvas is *tagged* with this
    /// space and ColorSync converts for the display. There is no display space
    /// for the app to name.
    private(set) var workingSpaceName = Session.defaultWorkingSpace
    /// What a session renders into when the engine has not said otherwise.
    /// The engine's own default, spelled once here so the two can be compared
    /// rather than silently agreed with.
    static let defaultWorkingSpace = "ProPhoto RGB"

    // MARK: - the fast stock flip

    /// Print stocks with a shipped preview LUT, and what each was baked
    /// against. Read from the engine once the wire is agreed; empty when
    /// none are bundled, which is what hides the feature rather than letting
    /// it fail when pressed.
    private(set) var printLUTStocks: [String: PrintLUTEntry] = [:]

    /// Show the baked print LUT the instant a paper is picked, and let the
    /// real reprint replace it.
    ///
    /// **Off by default, and not out of caution.** The table bakes the whole
    /// print+scan chain at the *bake's* settings, so the user's print
    /// exposure, filter pack and preflash do not reach it, and neither does
    /// glare. On an ungraded frame that is a free look at the paper; on a
    /// graded one it is a flash of somebody else's grade before the real
    /// render lands. Which of those a given user wants is theirs to say, so
    /// it is a switch with the caveat written next to it.
    private static let rawDecodeSharpeningKey = RAWDecodeSharpening.preferenceKey
    var useSystemRAWSharpening = UserDefaults.standard.bool(forKey: rawDecodeSharpeningKey) {
        didSet {
            guard oldValue != useSystemRAWSharpening else { return }
            UserDefaults.standard.set(useSystemRAWSharpening, forKey: Self.rawDecodeSharpeningKey)
            rawDecodePreferencesChanged()
        }
    }

    var useSystemRAWLocalContrast = UserDefaults.standard.bool(forKey: RAWDecoder.localContrastKey) {
        didSet {
            guard oldValue != useSystemRAWLocalContrast else { return }
            UserDefaults.standard.set(useSystemRAWLocalContrast, forKey: RAWDecoder.localContrastKey)
            rawDecodePreferencesChanged()
        }
    }

    private func rawDecodePreferencesChanged() {
        cameraBrightnessRequest = UUID()
        cameraBrightnessFailure = nil
        renderer.store.invalidateFrames(where: ImageDecoder.usesRAWDecoder)
        guard let url = selection, ImageDecoder.usesRAWDecoder(url) else { return }
        cancelInteractiveDecode()
        loadTask?.cancel()
        cancelNativeOriginal()
        developTask?.cancel(); developTask = nil
        fullTask?.cancel(); fullTask = nil
        renderer.dropFullRender()
        decodeIsStale = true
        wantsDevelop = true
        renderer.original = nil
        scheduleReopen()
    }

    var fastStockPreview: Bool = UserDefaults.standard.bool(forKey: "fastStockPreview") {
        didSet { UserDefaults.standard.set(fastStockPreview, forKey: "fastStockPreview") }
    }

    /// Bumped by every render that reaches the canvas. A stock preview that
    /// resolves *after* the real print has landed must not overwrite it, and
    /// comparing this before and after the await is how that is known —
    /// `serviceGeneration` does not move for a print-layer edit.
    private var rendersLanded = 0

    // The Browse grid is gone (2026-09-17). Opening a folder no longer
    // switches the window to a separate worklist page: the frames land in the
    // filmstrip and the editor stays on screen with nothing selected.
    //
    // What the grid was *for* is kept, and it is the part that matters — a
    // folder still renders **nothing** until a frame is chosen, so opening
    // one does not spend seven seconds and 363 MB developing whichever frame
    // sorts first (HANDOFF-FRONTEND-POLISH §2). That guarantee never needed a
    // page of its own; it needed `selection` to stay nil, which is what
    // `unloadSelection()` below does.

    // MARK: - the preview resolution, and the original image
    //
    // Two states, not a ladder (the product decision of 2026-09-12):
    //
    //   1. **the preview resolution.** One of four settable long edges
    //      (3840, 2560, 1920 or 1080; 2560 by default) and what every
    //      interactive edit renders at. It is the engine's `live` tier: the
    //      *name* is the wire's (contract §1.2.3, the three tier names are
    //      load-bearing), while the chosen size is the user's
    //      (`io.preview_long_edge`).
    //   2. **the original image.** A render at the frame's own resolution,
    //      started once the edit stops moving, and what the canvas shows when
    //      it lands.
    //
    // Zoom selects neither. It used to: `wantedTier` escalated live → preview
    // → full as the zoom passed each tier's native scale and the sharper
    // render replaced the one on screen when it landed. That ladder is gone —
    // one working resolution plus the finished picture is Capture One's model
    // (预览图像), and it is what the user asked for. The zoom readout still
    // means native pixels and the viewport is still expressed against the
    // frame (D4); the canvas is simply soft above the preview resolution until
    // the original lands, which is what `previewSoft` reports.
    //
    // What the sizes cost, measured on the 45 MP Nikon Z7 II frame
    // (8256×5504, grain and glare off) on the GPU core — a live reprint:
    //
    //   | long edge     | reprint |
    //   |---------------|---------|
    //   | 1600 (before) |  6.2 ms |
    //   | 2560 (default)| 13.7 ms |
    //   | 8192 (native) | 121.7 ms|
    //
    // So the interactive render is 7 ms a frame more expensive than it was and
    // still far inside a drag; the native render is 0.12 s and runs once per
    // settled edit rather than on every zoom step. The memory argument that
    // shaped the old two-step escalation is unchanged, and is now the reason
    // there is exactly *one* native render alive at a time: 360 MB at 45 MP,
    // 1.2 GB at 151 MP.

    /// Long edges offered by the preview picker. These are deliberately
    /// discrete: a preview size is a small set of predictable memory/render
    /// costs, not a value that benefits from pixel-by-pixel tuning.
    nonisolated static let previewEdgeChoices = [3840, 2560, 1920, 1080]
    /// Kept as a coarse compatibility range for callers that only need the
    /// bounds. Settings and persistence use `previewEdgeChoices` as the
    /// actual constraint.
    nonisolated static let previewEdgeRange = 1080...3840
    /// A fresh install's preview resolution — Capture One's own default for
    /// its preview image, and 2.56× the pixels of the 1600 it replaces.
    nonisolated static let defaultPreviewEdge = 2560
    nonisolated static let previewEdgeKey = Session.uiKey + "previewLongEdge"
    /// How long the edit must be still before the native render is committed
    /// to. It cannot be cancelled once the engine has started it, so some
    /// wait is right; 400 ms is a slider release and one breath.
    nonisolated static let fullRenderDebounceMs = 400

    /// The long edge every interactive edit renders at — the engine's `live`
    /// tier, and what the app sends as `preview_long_edge`.
    private(set) var previewLongEdge: Int = Session.previewEdge(in: .standard)

    /// The rule, as a function of a defaults object.
    ///
    /// Split out so it can be tested on a **throwaway suite**, the way
    /// `PanelWidthStore` is. That is not a style preference: the obvious test
    /// — put the value in the argument domain, build a `Session`, check it —
    /// cannot be undone. `removeVolatileDomain(forName: UserDefaults
    /// .argumentDomain)` does not take, so the value stays for the rest of the
    /// process and every later `Session()` in the same test run reads it. That
    /// is not hypothetical: it happened here, and it surfaced three tests away
    /// as `the canvas is holding the frame itself` in
    /// `FrontendPolicyTests.testTheZoomLabelIsMeasuredAgainstTheNativeFrame`,
    /// whose canvas had been quietly raised to 8192.
    nonisolated static func previewEdge(in defaults: UserDefaults) -> Int {
        (defaults.object(forKey: previewEdgeKey) as? Int)
            .map { nearestPreviewEdge($0) } ?? defaultPreviewEdge
    }

    /// Map values persisted by older builds (or supplied through launch
    /// arguments) to the nearest supported picker value.
    nonisolated static func nearestPreviewEdge(_ edge: Int) -> Int {
        previewEdgeChoices.min { lhs, rhs in
            let leftDistance = abs(lhs - edge)
            let rightDistance = abs(rhs - edge)
            return leftDistance == rightDistance ? lhs < rhs : leftDistance < rightDistance
        } ?? defaultPreviewEdge
    }

    /// Set it. A build-layer field: the engine rebuilds its pipeline and drops
    /// the live tier's cached image and negative (`spk_set_params`), so the
    /// reprint that follows is made at the new size. Nothing else moves — the
    /// decode, the sidecar and the export are unaffected — and the native
    /// render that follows picks the change up for free.
    func setPreviewLongEdge(_ edge: Int) {
        let clamped = Session.nearestPreviewEdge(edge)
        guard clamped != previewLongEdge else { return }
        previewLongEdge = clamped
        UserDefaults.standard.set(clamped, forKey: Session.previewEdgeKey)
        guard serviceSessionID != nil, selection != nil else { return }
        scheduler.setPreviewEdge(clamped)
    }

    /// The native render in flight, and whether the canvas is waiting on one.
    private(set) var fullPending = false
    private var fullTask: Task<Void, Never>?
    private var fullGeneration = 0

    /// The settings clipboard (RFC-027): what ⇧⌘C took, with the groups it was
    /// taken with. In memory; a relaunch starts empty.
    private(set) var clipboard: SettingsClip?
    var copySettingsRequest: SettingsCopyRequest?
    var editPresetRequest: EditPresetRequest<URL>?
    let editPresets = EditPresetStore()

    /// Last confirmed individual choices, migrated from stage IDs if needed.
    private(set) var clipboardItems = Session.storedClipboardItems() {
        didSet {
            UserDefaults.standard.set(clipboardItems.map { "item." + $0.rawValue }.sorted(),
                                      forKey: Self.clipboardGroupsKey)
        }
    }

    var clipboardGroups: Set<ClipboardGroup> {
        get { Set(clipboardItems.map(\.group)) }
        set { clipboardItems = Set(newValue.flatMap(\.items)) }
    }

    nonisolated static let clipboardGroupsKey = uiKey + "clipboard.groups"

    private static func storedClipboardItems() -> Set<ClipboardItem> {
        guard let raw = UserDefaults.standard.stringArray(forKey: clipboardGroupsKey)
        else { return ClipboardItem.offered.subtracting([.cropRatio]) }
        return ClipboardItem.fromStored(raw)
    }

    // MARK: undo and the work clock

    private var undoStack: [Sidecar] = []
    private var undoPairs: [HalfFramePair?] = []
    private var undoBatchSidecars: [[URL: Sidecar?]] = []
    private var lastUndoAt = Date.distantPast
    private(set) var workSeconds: Double = 0
    private var workStarted: Date?
    private var workClock: Task<Void, Never>?
    /// Anything that holds the service or the user's attention. Drives the
    /// elapsed-time readout in the top bar; the service cannot report real
    /// progress over a blocking stdio transport (see `startClock`).
    var working: Bool { busy || fullPending || exportProgress != nil }

    // MARK: engine
    let renderer: Renderer
    let client: EngineClient
    let scheduler: RenderScheduler
    /// The app's diagnostics model (RFC-016). One object rather than a
    /// singleton reached for directly, so a test can hand in a session whose
    /// samples and records go to a directory of its own — but the app's is
    /// `.shared`, which is also what the Settings page binds to, so the memory
    /// numbers the page shows and the ones this session records are the same
    /// numbers from the same sampler (§8.5).
    let diagnostics: Diagnostics
    /// The display-only disk cache. It is separate from `DecodeResidency`
    /// because a cached RGBA preview cannot satisfy white-balance sampling or
    /// the engine's linear frame input.
    private let diskCache: DiskCacheStore?
    private let printWriteback: PrintWriteback?
    /// What the disk cache currently holds, for the Settings readout. Sampled
    /// on demand rather than maintained: the store is the one that knows, and
    /// a running total kept here would be a second source of truth that drifts
    /// every time an eviction happens without the app asking.
    private(set) var diskCacheBytes: UInt64 = 0
    /// Nil when the cache could not be opened at all — the readout says so
    /// rather than showing a confident 0.
    var hasDiskCache: Bool { diskCache != nil }
    /// The record's door. `diagnostics.log` and not `Log.shared` for the same
    /// reason: a test that injects a `Diagnostics` gets its records too.
    var log: Log { diagnostics.log }
    let catalog = StockCatalog.shared
    let materialLibrary = MaterialBrowserLibrary()
    let photoMarks = PhotoMarkLibrary()
    private var serviceSessionID: String?
    private var engineArenaHandle: MemoryArena.Handle?
    /// Approximate engine session footprint for a 45 MP frame (PRD/IMPL-RFC-019-memory.md §3.2);
    /// this is an accounting estimate, not a live measurement.
    private static let engineArenaEstimateBytes = 1_200_000_000
    var serviceSessionIDForExport: String? {
        guard interactiveDecodeWanted == nil, !decodeIsStale, !cameraBrightnessNeedsMatch,
              let d = decoded, d.rawPreviewEdge == nil else { return nil }
        return serviceSessionID
    }
    var inputReopenPending: Bool { reopenTask != nil }
    private var serviceGeneration = 0

    // MARK: the develop, on request
    //
    // A frame opens onto its *decode* — the display decode, Apple's own
    // rendering of the RAW (`DecodedImage.display`). It is what the user asked
    // to look at, it lands in a few hundred milliseconds, and it is the
    // picture the frame actually is. The develop — the linear decode rendered
    // for the engine, `open`, the solve and the first print, about half a
    // second at 45 MP — happens when someone asks for the *print*: Solve, an
    // edit, an export, a capture. `wantsDevelop` is that request, and it
    // survives a re-decode because a white-balance change is also a request
    // to see the result.

    /// Whether this frame's develop has been asked for.
    private var wantsDevelop = false
    /// Tests only: called after the develop's `open` delta is built and before
    /// it is sent, which is the one point where an edit lands on a session the
    /// engine is being handed without it (RFC-027 §5.1).
    @ObservationIgnored var afterOpenDeltaForTesting: (() -> Void)?
    /// What each of RFC-015 §2.3's four intents would choose for the frame on
    /// screen, as the last develop's `solve` reported them.
    ///
    /// Per frame and not persisted, like the decode itself: the numbers are a
    /// property of *this* frame's pixels, and a stale map would put another
    /// frame's exposure under this one's Tone pill. It exists so the Exp.
    /// Comp. sublabel can stay true across a Tone change without waiting for
    /// the develop's round trip — which is the reason `solve` reports all four
    /// at once.
    private var exposureEvByMethod: [String: Double]?
    /// Whether `decoded` has been superseded by a re-decode that has not
    /// landed yet.
    ///
    /// The reopen window is the one moment `decoded` is a frame the engine
    /// must not be handed: the white balance has changed, the new decode is
    /// still in flight, and `decoded` is the *previous* one. A develop asked
    /// for in that window would open the engine on a frame the user has
    /// already changed away from — and worse, `load`'s own tail calls
    /// `ensureDeveloped` and would find that session waiting for it, which is
    /// how a white-balance change came to do nothing at all (RFC-015 §1.1).
    ///
    /// It is a flag rather than `decoded = nil` because the white-balance
    /// panel reads `decoded` (`setWhiteBalance`, `pickNeutral`): clearing it
    /// for the length of a re-decode would blank and refill the panel on every
    /// drag.
    private var decodeIsStale = false
    /// The develop in flight, if any. Anything that needs the engine to hold
    /// the frame awaits it rather than starting a second one — which is what
    /// Solve pressed while the decode is still landing turns into.
    private var developTask: Task<String?, Never>?
    /// The decode in flight. `ensureDeveloped` waits on it; a reopen replaces it.
    private var loadTask: Task<Void, Never>?
    private var pendingInitialCameraCrop: URL?
    /// A restored print is shown immediately, then its engine session is
    /// prepared after a short navigation debounce. A later click cancels it.
    private var restoredPrintTask: Task<Void, Never>?
    /// The single-flight frame pipeline (IMP §3, step 1). Every heavy stage of
    /// a load — RAW decode, preview render, native original — runs on its one
    /// serial queue under a generation that a frame switch supersedes.
    /// Detached tasks inherit no cancellation, which is how five stale jobs
    /// used to run to completion per click; a stale job here stops at its
    /// first checkpoint, and the blocking Metal wait runs off the cooperative
    /// pool.
    private let pipeline = FramePipeline()
    /// The open path's clock for the frame being loaded (RFC-016 §3). Set by
    /// `load`, so a develop that joins the open in flight reports the open's
    /// whole path — the decode and the preview texture included — rather than
    /// starting its own record at the engine.
    private var openClock: LoadClock?
    /// The largest texture side this app's device will make, from the engine's
    /// capabilities. Metal publishes no such property (D1), and over it
    /// `MTLTextureDescriptor` asserts rather than returning nil, so the app
    /// must stay inside it. Nil until capabilities land.
    private var maxTextureEdge: Int?
    /// The background render of the *native* original (D3). One per selected
    /// frame: it is a full-resolution texture (363 MB at 45 MP, 1.2 GB at
    /// 151 MP), so it is replaced rather than accumulated, and the preview
    /// cache that makes switching frames instant stays at the live tier.
    private var nativeOriginalTask: Task<Void, Never>?
    /// The schedule key, count and delay state are read by the tests that pin
    /// one deferred native original per (frame, decode).
    private(set) var nativeOriginalKey: (URL, Int)?
    private(set) var nativeOriginalScheduleCount = 0
    private(set) var nativeOriginalPendingDelay = false
    /// True from the moment a native-original task is scheduled until it lands
    /// or is cancelled; `canvasIsSettled` and the snapshot harness wait on it.
    private(set) var nativeOriginalInFlight = false
    private var nativeOriginalToken = 0
    private var decodedGeneration = 0
    // Replaced on every adoption. A stale load finishes only its own barrier.
    @ObservationIgnored private var rawPreparation: RAWPreparation?
    var displaySourceSize: CGSize?
    /// Testable counters for the two paths Q5 separates. A display-cache hit
    /// must leave `decodeCount` unchanged.
    private(set) var displayCacheHitCount = 0
    private(set) var decodeCount = 0
    /// Why the last display-cache lookup did not answer, or nil if it did.
    /// Cleared on a hit, so it always describes the most recent lookup rather
    /// than the worst one ever seen. A test that expects a hit reads this to
    /// say *which* step failed instead of only that the open decoded.
    private(set) var lastDisplayCacheMiss: CacheMissReason?
    private var wasPastPreview = false
    private var saveTask: Task<Void, Never>?
    private var reopenTask: Task<Void, Never>?
    private var printWritebackTask: Task<Void, Never>?
    // Decode and render caches rebuild on demand. Leave the old shared cache
    // intact: SpektraLab may still use it.
    nonisolated static let cacheRoot = DesktopIdentity.cacheDirectory
    nonisolated static var diskCacheRoot: URL { cacheRoot.appending(path: "store") }

    init(renderer: Renderer? = nil, diagnostics: Diagnostics = .shared,
         diskCache: DiskCacheStore? = nil,
         exifReader: @escaping @Sendable (URL) -> EXIFReadout? = EXIFReadout.read) {
        guard let renderer = renderer ?? Renderer(arena: diagnostics.arena) else {
            fatalError("Metal is required")
        }
        precondition(renderer.arena === diagnostics.arena,
                     "Session.renderer and Diagnostics must share one MemoryArena")
        self.renderer = renderer
        self.diagnostics = diagnostics
        self.exifReader = exifReader
        self.decodeResidency = DecodeResidency(arena: diagnostics.arena)
        let cache = diskCache ?? (try? DiskCacheStore(root: Self.diskCacheRoot,
                                                     capBytes: diagnostics.diskCacheCapBytes))
        self.diskCache = cache
        ThumbnailCache.shared.useDiskCache(cache)
        self.printWriteback = cache.map { PrintWriteback(store: $0) }
        // The engine is in this process now (RFC-014): no subprocess, no
        // workspace directory, and no walking up to a checkout's `.venv`. It
        // gets the canvas's own `MTLDevice`, so a render lands in a texture
        // the canvas can draw without a copy.
        client = EngineClient(device: renderer.device, log: diagnostics.log)
        scheduler = RenderScheduler(client: client, log: diagnostics.log)
        scheduler.onResult = { [weak self] r, gen in self?.applyRender(r, generation: gen) }
        scheduler.onError = { [weak self] error in
            // Three, deliberately: the status line gets something a user can
            // act on, the canvas trace keeps the engine's own words, and the
            // log gets both plus what produced it (RFC-016 §3 `error`).
            self?.noteFailure(error, operation: "render")
        }
        scheduler.onBusy = { [weak self] b in
            guard let self else { return }
            self.busy = b
            if b { self.startClock() }
        }
        renderer.onHistogram = { [weak self] h in self?.histogram = h }
        renderer.onViewportChanged = { [weak self] in self?.viewportChanged() }
        // RFC-028: a Digital Intermediate's pixels are Cineon codes. The
        // canvas, Post-Dev and every rendered export read them through the DI
        // view (`CineonLUT`); only the Digital Intermediate export writes the
        // codes themselves.
        renderer.layer2DecodesCineon = { [weak self] in self?.digitalIntermediateActive ?? false }
#if SILVERPHASE_FILM_DAMAGE_LAB
        renderer.filmDamagePlan = { [weak self] in self?.filmDamagePlan }
#endif
        renderer.layer2 = sidecar.adjustments.uniforms
        renderer.legacyGradeActive = usesLegacyGrade
        Session.removeLegacyLinearCache()
        if let cache {
            Task.detached(priority: .utility) {
                try? await cache.garbageCollect()
                try? await cache.trimToCap()
            }
            // The Settings row and the store, joined here because this is the
            // object that has both. A cap changed while the app is running is
            // applied at once, not at the next launch: lowering it is how a
            // person asks for the disk back.
            diagnostics.onDiskCacheCapChanged = { bytes in
                Task.detached(priority: .utility) { try? await cache.setCapBytes(bytes) }
            }
            Task { [weak self] in
                let bytes = (try? await cache.totalBytes()) ?? 0
                await MainActor.run { self?.diskCacheBytes = bytes }
            }
        }
        Task { await client.set(onTermination: { [weak self] reason in
            Task { @MainActor in self?.serviceReady = false; self?.status = reason; self?.lastError = reason }
        }) }
        bootTask = warmUp()
    }

    /// Start the service and pay for its imports before anyone asks it to do
    /// something.
    ///
    /// `call` starts the process lazily, so the first request of the session
    /// was always `open` — and it carried ~1.9 s of Python interpreter start
    /// and module import (numpy, mlx, colour-science) on its back. Measured
    /// through the app: `service.open` 4.5 s cold against 2.6 s for the same
    /// call in a warm process. The app knows at launch that it is going to
    /// need the service, so it should not make the user's first frame pay for
    /// finding that out.
    ///
    /// `capabilities` is the request to warm with: it touches the import path
    /// and the Metal device, and it is how the client learns which executor
    /// it got — so the status bar can say "Metal" before a frame is open
    /// rather than after the first render.
    /// Awaited by the first `open` (see `bootTask`), so warm-up is a *gate*
    /// rather than a race. `ServiceClient` is an actor and serialises calls in
    /// submission order, so `capabilities` normally landed first anyway — but
    /// "normally" is not a guarantee: a frame restored at launch can submit
    /// `open` first, and then the first `open` carries the whole interpreter
    /// start on its back, which is the bug this method exists to prevent.
    @discardableResult
    private func warmUp() -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            do {
                let caps: Capabilities = try await self.client.call(.capabilities, as: Capabilities.self)
                self.accept(caps)
                canvasLog("service warm · core=\(caps.backend?.renderCore ?? "?") · engine \(caps.engine)")
                // §1.1: "which engine am I actually running?" — a whole day
                // went to an app rendering on an engine nobody had chosen, so
                // this is one record at startup carrying the version, the
                // resources directory, the render core and both size limits.
                let bundled = await self.client.resourcesAreBundled
                let resourcesPath = self.client.resources.path
                if let json = await self.client.capabilitiesJSON {
                    self.diagnostics.noteCapabilities(json: json, version: caps.engine)
                }
                self.log.info(.engine, "capabilities", [
                    .init("version", caps.version),
                    .init("engine", caps.engine),
                    .init("render_core", caps.backend?.renderCore ?? "unreported"),
                    .init("backend", caps.backend?.label ?? "unreported"),
                    .init("gpu", caps.backend?.gpu ?? ""),
                    .init("precision", caps.backend?.workingPrecision ?? ""),
                    .init("max_mp", caps.maxMP),
                    .init("max_texture_dimension_2d", caps.maxTextureDimension2D ?? 0),
                    .init("transport", caps.transportVersion),
                    .init("schema", caps.schemaVersion),
                    .init("tiers", caps.tiers.keys.sorted().joined(separator: ",")),
                    .init("resources", bundled ? "bundle" : resourcesPath),
                ])
            } catch {
                // Deliberately not swallowed. This used to be `try?`, so a
                // capabilities block the client could not decode looked
                // exactly like a service that had not started yet — and the
                // first symptom would have been the *next* thing to fail,
                // several seconds later, somewhere else.
                canvasLog("warm-up failed: \(error)")
                self.serviceBlocked = Session.capabilitiesFailure(error)
                // The boot window must not trap the user in it. A service we
                // cannot talk to is a thing to say in the editor, where the
                // blocking panel and its restart button already live.
                self.bootPhase = .failed(Session.capabilitiesFailure(error))
                return
            }
            self.bootPhase = .warming
            await self.payFirstFrameSetup()
            self.bootPhase = .ready
        }
    }

    /// `warm_up` (RFC-013 §3): build the profile pair and its pipeline before
    /// the first `open` asks for them.
    ///
    /// This is not the same saving as `capabilities`. That one pays the
    /// interpreter start and the imports; this one pays the *pipeline
    /// construction* for a stock pair — the filming `tc_lut`, the enlarger and
    /// scanner LUTs, the fused kernel constants. Measured by the backend at
    /// ~130 ms, removing 124 ms from a 1 MP first open and 169–502 ms from a
    /// 45 MP one.
    ///
    /// It is warmed with the **sidecar's** stocks, not the defaults: the engine
    /// builds a pipeline for the pair it is handed, so warming
    /// `portra_400 / supra_endura` when the restored frame wants
    /// `provia_100f / 2383` pays the cost twice and saves nothing.
    ///
    /// A failed step is not fatal — the work is simply paid again inside
    /// `open` — so this logs and returns rather than blocking the app.
    private func payFirstFrameSetup() async {
        let p = sidecar.params
        do {
            let r: WarmUpResponse = try await client.call(
                .warmUp, WarmUpRequest(filmStock: p.filmStock, printStock: p.printStock),
                as: WarmUpResponse.self)
            warmUpMs = r.totalMs
            let failed = r.failedSteps
            canvasLog("warm_up: \(Int(r.totalMs ?? 0)) ms · core=\(r.renderCore ?? "?")"
                      + (r.alreadyWarm == true ? " · already warm" : "")
                      + (failed.isEmpty ? "" : " · FAILED: \(failed.joined(separator: ", "))"))
            // §3 `engine`: every `warm_up` with its elapsed time. A step that
            // failed is not fatal — it is paid again inside `open` — so this is
            // a `warn` rather than an `error` when it happens.
            log.log(failed.isEmpty ? .info : .warn, .engine, "warm_up", [
                .init("ms", r.totalMs ?? 0),
                .init("core", r.renderCore ?? "?"),
                .init("already_warm", r.alreadyWarm ?? false),
                .init("failed", failed.joined(separator: ",")),
            ])
        } catch {
            // Older services do not have the method at all, which is fine:
            // the wire addition is optional and a client that skips it behaves
            // exactly as it did before (handoff §"Wire").
            canvasLog("warm_up unavailable or failed: \(error)")
            log.warn(.engine, "warm_up unavailable", [.init("error", "\(error)")])
        }
    }

    /// Awaited before the first `open`. Nil once boot has been paid.
    private var bootTask: Task<Void, Never>?
    /// What `warm_up` cost, for the open-path log.
    private var warmUpMs: Double?

    // MARK: - boot
    //
    // RFC-012 §6 and RFC-013 §3: the app has a fixed amount of setup to do
    // before it can render anything, and it should do it while the user is
    // looking at something that says so — the way Photoshop and Capture One
    // start with a small window before their main one.
    //
    // The rule that keeps this from being a slow app with a logo: **the boot
    // window must cover work the app has to do anyway.** Nothing here sleeps,
    // nothing is padded, and if the engine is already warm the window is on
    // screen for a few frames and gone. What it buys is not time — it is that
    // the ~1.3 s of interpreter start and pipeline construction happens
    // somewhere the user can see a reason for it, instead of inside their
    // first photograph.

    enum BootPhase: Equatable, Sendable {
        case starting            // spawning the process, paying imports
        case warming             // building the pipeline for the sidecar's stocks
        case ready
        case failed(String)

        /// The line the boot window prints. A failure is its own message
        /// (there is nobody to translate a capabilities refusal), so the
        /// window draws that case directly and this only covers the three
        /// that are copy — see `S.boot*`.
        var message: String {
            if case .failed(let why) = self { return why }
            return ""
        }
    }

    private(set) var bootPhase: BootPhase = .starting
    /// True once the app is fit to show its main window.
    var booted: Bool { if case .ready = bootPhase { true } else { false } }

    /// Why the app will not render, or nil. Contract §2: "FE refuses to start
    /// against a transport version it does not know, with a visible error
    /// rather than a blank canvas."
    private(set) var serviceBlocked: String?

    /// Take a capabilities block and decide whether we can talk to it.
    private func accept(_ caps: Capabilities) {
        if let why = caps.unsupportedTransport {
            serviceBlocked = why
            serviceReady = false
            return
        }
        serviceBlocked = nil
        backend = caps.backend
        serviceReady = true
        // Metal publishes no maximum-texture property, so this comes from the
        // engine, which probes the device (`capabilities.max_texture_dimension_2d`).
        // Nil from an engine that does not report it.
        if let edge = caps.maxTextureDimension2D, edge > 0 { maxTextureEdge = Int(edge) }
        if let why = caps.schemaMismatch { stockWarning = why }
        Task { [client] in
            let catalog = (try? await client.printLUTCatalog()) ?? [:]
            await MainActor.run { self.printLUTStocks = catalog }
        }
    }

    /// A decoding failure against `capabilities` is a wire problem, and the
    /// message has to say so — `keyNotFound(CodingKeys(stringValue:
    /// "transport_version"))` is true and useless.
    static func capabilitiesFailure(_ error: Error) -> String {
        guard let d = error as? DecodingError else {
            return "The render service did not answer `capabilities`: \(error)"
        }
        let field: String
        switch d {
        case .keyNotFound(let key, _): field = key.stringValue
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx):
            field = ctx.codingPath.map(\.stringValue).joined(separator: ".")
        default: field = "?"
        }
        return "The render service's `capabilities` block is missing or malformed "
             + "at `\(field)`. The app cannot tell which wire it is speaking, so it "
             + "will not render. See CONTRACT-frontend-backend.md §2."
    }

    // MARK: - library

    func open(urls: [URL]) {
        if isLightroomEditing && urls != lightroomInput.map({ [$0] }) {
            status = T("Finish or close the Lightroom edit before opening another photo.", "请先完成或关闭 Lightroom 编辑，再打开另一张照片。", "請先完成或關閉 Lightroom 編輯，再開啟另一張照片。")
            return
        }
        guard !batchExporting else { status = T("An export is running.", "正在导出。", "正在匯出。"); return }
        let new = Library.frames(from: urls)
        guard !new.isEmpty else { status = T("Nothing openable in the selection.", "所选项目中没有可打开的文件。", "所選項目中沒有可開啟的檔案。"); return }
        libraryRevision &+= 1
        pendingPhotoDrop = nil
        replaceLibrary(with: new, urls: urls)
    }

    /// The window's Finder drop entry point. Resolve batches immediately but
    /// apply them in gesture order; a slow provider must not reorder repeated
    /// drops or add its files into a different explicitly opened sequence.
    func acceptPhotoDrop(_ providers: [NSItemProvider]) -> Task<Void, Never>? {
        guard !isLightroomEditing, !batchExporting, !providers.isEmpty else { return nil }
        let revision = libraryRevision
        let previous = pendingPhotoDrop
        let task = Task { @MainActor [weak self] in
            let urls = await Library.droppedFileURLs(from: providers)
            await previous?.value
            guard let self, self.libraryRevision == revision,
                  !self.isLightroomEditing, !self.batchExporting,
                  !urls.isEmpty else { return }
            self.appendDroppedPhotos(urls: urls)
        }
        pendingPhotoDrop = task
        return task
    }

    /// Dragging onto the editor extends its sequence. Unlike explicit Open,
    /// this must not invalidate the viewed frame, its undo/edit state, picked
    /// set, thumbnail generation or native darkroom session.
    private func appendDroppedPhotos(urls: [URL]) {
        let added = Library.frames(from: urls, excluding: frames)
        guard !added.isEmpty else { return }
        if frames.isEmpty {
            // Same initial selection/develop ceremony as Open, but this is
            // still the same drop sequence for any already queued gestures.
            replaceLibrary(with: added, urls: urls)
            return
        }

        for frame in added {
            let saved = Sidecar.load(for: frame.id)
            frameStates[frame.id] = saved?.state ?? .unprocessed
            savedGeometry[frame.id] = saved?.geometry ?? .default
        }
        frames.append(contentsOf: added)
        // The sequence may now span several folders. Don't describe it
        // using only the first folder's title.
        libraryTitle = T("\(frames.count) files", "\(frames.count) 张照片", "\(frames.count) 張照片")
    }

    private func replaceLibrary(with new: [Frame], urls: [URL]) {
        if let selection, !new.contains(where: { $0.id == selection }) {
            enqueuePrintWriteback(for: selection)
        }
        ThumbnailCache.shared.clear()
        frames = new
        // One read per frame, for both things the library shows of it.
        var states = Dictionary<URL, FrameState>(minimumCapacity: new.count)
        var geometries = Dictionary<URL, Geometry>(minimumCapacity: new.count)
        for frame in new {
            let saved = Sidecar.load(for: frame.id)
            states[frame.id] = saved?.state ?? .unprocessed
            geometries[frame.id] = saved?.geometry ?? .default
        }
        frameStates = states
        savedGeometry = geometries
        libraryTitle = urls.count == 1 ? urls[0].lastPathComponent : "\(new.count) files"
        renderer.store.removeAll()
        // A new folder is a new set: whatever was picked belongs to the
        // library that was open, and carrying it across would leave the batch
        // holding frames that are no longer in `frames` — which is exactly
        // what `selectedFrames` maps over, so they would vanish silently and
        // the count would disagree with the set. Dropped here, at the one
        // point where `frames` is replaced.
        picked = []
        pickAnchor = nil
        // Explicit Open or the first drop into an empty editor begins a new
        // sequence. One file means "develop this".
        //
        // **A batch opens on its first frame too** (2026-09-23). It used to
        // render nothing until a frame was chosen, on the argument that
        // rendering the alphabetically-first frame "spen[t] seven seconds and
        // 363 MB on a guess" (HANDOFF §2). But a folder that opens onto an
        // empty canvas saying "pick one in the filmstrip to develop" is a
        // worse guess than the first frame is: the reader dropped a folder to
        // look at it, and the frame they see is a *film scan* — the ceremony's
        // negative — which is the cheapest thing to be wrong about. The
        // develop it costs is the same one a frame switch costs.
        // The **first** frame of this open gets the negative-to-positive
        // moment; every later one develops the ordinary way. Armed here and
        // consumed by the first print that lands (see `ceremonyArmed`).
        showExport = false
        revealInspectorStage(.camera)
        ceremonyArmed = true
        click(new[0].id)
    }

    /// Put the session down to nothing selected, keeping `frames`.
    ///
    /// This was `enterBrowse()` and it is the same teardown; only the page it
    /// used to switch to has gone. The name says what it does rather than
    /// where it went, because it is also what `remove(_:)` calls when the
    /// open frame is the one dropped.
    private func unloadSelection() {
        flushSave()
        reopenTask?.cancel(); reopenTask = nil
        cancelInteractiveDecode()
        restoredPrintTask?.cancel(); restoredPrintTask = nil
        exifTask?.cancel(); exifTask = nil
        exifGeneration &+= 1
        if let selection { enqueuePrintWriteback(for: selection) }
        selection = nil
        halfFramePair = nil
        renderer.store.dropIdleScratch()
        decodeResidency.clear()
        displaySourceSize = nil
        decodeIsStale = false
        exposureEvByMethod = nil
        wantsDevelop = false
        developTask?.cancel(); developTask = nil
        sourceLongEdge = 0
        exif = nil
        stockWarning = nil
        previewSoft = false
        refusal = nil
        warnedAboutProjection = false
        fullPending = false
        fullTask?.cancel(); fullTask = nil
        client.cancelBackgroundRender()
        fullGeneration += 1
        loadTask?.cancel()
        pipeline.supersede()
        renderer.dropFullRender()
        renderer.setLive(nil)
        renderer.original = nil
        cancelNativeOriginal()
        decodedGeneration = 0
        scheduler.invalidate()
        releaseEngineAccounting()
        serviceSessionID = nil
        status = T("\(frames.count) frames · pick one in the filmstrip to develop.", "共 \(frames.count) 张照片 · 在胶片条中选择一张显影。", "共 \(frames.count) 張照片 · 從底片列選取一張進行顯影。")
    }

    func openPanel() { let urls = Library.chooseFilesOrFolder(); if !urls.isEmpty { open(urls: urls) } }

    /// Re-read a frame's sidecar state — used after a reset from the grid.
    func refreshState(for url: URL) {
        let saved = Sidecar.load(for: url)
        frameStates[url] = saved?.state ?? .unprocessed
        savedGeometry[url] = saved?.geometry ?? .default
        if url == selection { sidecar = saved ?? Sidecar() }
    }

    /// Drop a frame from the session. Never touches the file.
    ///
    /// It leaves the picked set with it: `selectedFrames` maps over `frames`,
    /// so a url left in the set would be invisible — the batch would be short
    /// by one with nothing on screen to say which one.
    func remove(_ url: URL) {
        if selection == url { enqueuePrintWriteback(for: url) }
        frames.removeAll { $0.id == url }
        frameStates[url] = nil
        picked.remove(url)
        if pickAnchor == url { pickAnchor = selection == url ? nil : selection }
        renderer.store.invalidatePrint(for: url)
        if frames.isEmpty {
            libraryRevision &+= 1
            pendingPhotoDrop = nil
            selection = nil
            halfFramePair = nil
            renderer.setLive(nil)
            status = T("Open a folder or an image to begin.", "打开文件夹或图像即可开始。", "開啟檔案夾或影像即可開始。")
        } else if selection == url {
            unloadSelection()
        }
    }

    /// A chevron or an arrow key: the same act as a plain click on the
    /// neighbouring frame, and it collapses the set for the same reason.
    func selectRelative(_ delta: Int) {
        guard let selection, let i = framePositions[selection] else { return }
        let j = (i + delta).clamped(to: 0...(frames.count - 1))
        if j != i { click(frames[j].id) }
    }

    /// A left click on a thumbnail — the only thing the person can do that
    /// adds to or removes from the picked set.
    ///
    /// `command` is the ⌘ modifier. A plain click picks exactly this frame,
    /// collapsing whatever set there was, and opens it; ⌘-click toggles one
    /// frame's membership and **leaves the canvas where it is**, which is what
    /// `notes.md` asks for ("the viewed image stays as the one the user is
    /// previously on"). ⇧-click replaces the picked set with the inclusive
    /// range from the last direct pick; ⌘⇧-click adds that range. Both leave
    /// the viewed frame in place and in the set.
    ///
    /// The modifier is a parameter and not read off `NSEvent` in here, so that
    /// what a ⌘-click does is testable without synthesising one — the reading
    /// itself stays in the gesture, once, at each call site.
    /// A filtered surface supplies its displayed order as `rangeScope`.
    /// Hidden frames must not be reintroduced by the range or its anchor.
    func click(_ url: URL, command: Bool = false, shift: Bool = false, rangeScope: [URL]? = nil) {
        guard !batchExporting else { return }
        guard framePositions[url] != nil else { return }
        if shift {
            let order = rangeScope?.filter { framePositions[$0] != nil } ?? frameIDs
            let visible = Set(order)
            guard visible.contains(url) else { return }
            let anchor = [pickAnchor, selection, url].compactMap { $0 }.first { visible.contains($0) } ?? url
            guard let start = order.firstIndex(of: anchor),
                  let end = order.firstIndex(of: url) else { return }
            let range = Set(order[min(start, end)...max(start, end)])
            // An additive range leaves existing picks alone; a plain range
            // replaces them, but always keeps the displayed frame in the set.
            let viewed = selection.flatMap { visible.contains($0) ? $0 : nil }
            picked = command ? picked.union(range) : range.union(viewed.map { [$0] } ?? [])
            pickAnchor = anchor
            // Preserve the viewed-frame invariant without silently selecting a
            // hidden photo. Additive selection intentionally keeps old picks.
            if !command && viewed == nil { select(url) }
            return
        }
        guard command else {
            picked = [url]
            pickAnchor = url
            select(url)
            return
        }
        togglePick(url)
        pickAnchor = url
    }

    /// Select exactly the navigator's visible photos, not the backing library.
    func selectAllFrames(in scope: [URL]? = nil) {
        guard !batchExporting else { return }
        let order = scope?.filter { framePositions[$0] != nil } ?? frameIDs
        guard let first = order.first else { return }
        picked = Set(order)
        pickAnchor = first
        if selection.map({ picked.contains($0) }) != true { select(first) }
    }

    /// One frame in or out of the set, canvas unmoved.
    ///
    /// The open frame cannot leave it. A batch that excludes the photograph on
    /// the canvas is a state with nothing to read off it — the export page
    /// proves the frame it is about to write, so a set without that frame in
    /// it is a proof of something the run will not produce — and it is
    /// reachable by a single ⌘-click, which is how a person loses a selection
    /// they never meant to lose. ⌘-clicking the open frame is therefore a
    /// no-op rather than an unselect, and the way to drop it is to open
    /// another frame.
    func togglePick(_ url: URL) {
        guard !batchExporting else { return }
        guard picked.contains(url) else { picked.insert(url); return }
        guard url != selection else { return }
        picked.remove(url)
    }

    /// Put a frame on the canvas without touching the picked set.
    ///
    /// Not `click`: a plain click collapses the set, which is right in the
    /// filmstrip (the set is invisible there) and wrong on the export page,
    /// where the set *is* the page's content. Not `select` either: `select` is
    /// the internal load, and the export run calls it deliberately for that
    /// reason. This is the person's gesture on a page whose list is the batch.
    func open(_ url: URL) {
        guard !batchExporting, picked.contains(url) else { return }
        select(url)
    }

    func select(_ url: URL) {
        let selectionTrace = PerformanceTrace.begin("Frame Select UI")
        let selectionStarted = Date()
        defer {
            PerformanceTrace.end("Frame Select UI", selectionTrace)
            canvasLog("frame select synchronous \(Int(Date().timeIntervalSince(selectionStarted) * 1000)) ms")
        }
        guard url != selection || decoded == nil else { return }
        exifTask?.cancel(); exifTask = nil
        exifGeneration &+= 1
        let exifToken = exifGeneration
        restoredPrintTask?.cancel(); restoredPrintTask = nil
        flushSave()
        reopenTask?.cancel(); reopenTask = nil
        cancelInteractiveDecode()
        renderer.store.dropIdleScratch()
        if let leaving = selection, leaving != url {
            enqueuePrintWriteback(for: leaving)
        }
        loadTask?.cancel()
        // End the previous canvas before publishing any new selection
        // state. The full-size slot belongs to one open only.
        renderer.original = nil
        renderer.dropFullRender()
        renderer.store.dropFullRender()
        renderer.setLive(nil)
        if selection != url { undoStack.removeAll(); undoPairs.removeAll(); undoBatchSidecars.removeAll(); lastUndoAt = .distantPast }
        selection = url
        invalidateCameraBrightnessRequest()
        halfFramePair = HalfFramePair.load(url)
        latitude.clear()
        previewSoft = false
        sourceLongEdge = 0
        // A new frame invalidates the previous frame's native render; the
        // print that lands for *this* one asks for its own.
        //
        // Cancelling the task is not enough once the render is in the engine:
        // it holds the actor until it finishes, and the new frame's open
        // would queue behind seconds of a picture nobody will see.
        fullPending = false
        fullTask?.cancel(); fullTask = nil
        client.cancelBackgroundRender()
        fullGeneration += 1
        // A new frame has asked for nothing yet — but **it has a film and a
        // paper**, because the product hands every frame both. So the first
        // thing that belongs on the canvas is a *print* of them, and this is
        // the request for it. See `load`'s gate.
        wantsDevelop = true
        developTask?.cancel(); developTask = nil
        let sidecarStarted = Date()
        let saved = Sidecar.load(for: url)
        sidecar = saved ?? Sidecar()
        if saved == nil { sidecar.params = .initial(for: url) }
        // Any existing sidecar wins, including a deliberate Reset or a file
        // from a newer build that this reader couldn't decode.
        let readCameraCrop = saved == nil && url.pathExtension.lowercased() == "3fr" &&
            !FileManager.default.fileExists(atPath: Sidecar.url(for: url).path)
        pendingInitialCameraCrop = readCameraCrop ? url : nil
        canvasLog("frame select sidecar \(Int(Date().timeIntervalSince(sidecarStarted) * 1000)) ms")
        // Except a frame with an edit the engine has not rendered — a paste
        // made while another frame was on the canvas (RFC-027 §4). That edit
        // asked for a develop as surely as a slider does, and without one the
        // frame would open onto its bare decode. Nothing else saves `.stale`.
        if sidecar.state == .stale { wantsDevelop = true }
        renderer.layer2 = sidecar.adjustments.uniforms
        renderer.legacyGradeActive = usesLegacyGrade
        renderer.setCurves(sidecar.adjustments.curves)
        renderer.geometry = params.filmPresentationActive ? .default : sidecar.geometry
        selectedMaskID = sidecar.masks.first?.id
        syncMasks()
        decodeResidency.clear()
        displaySourceSize = nil
        decodeIsStale = false
        exposureEvByMethod = nil
        openClock = nil
        // The ceremony does not follow a frame change: whatever film was
        // waiting to be printed belongs to the frame that is going away, and
        // coming back to that frame auto-develops it (`ceremonyArmed` is
        // already spent).
        negativePending = false
        renderer.cancelFilmDevelopment()
        exif = nil
        let readEXIF = exifReader
        exifTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let started = Date()
            let readout = readEXIF(url)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.exifGeneration == exifToken,
                      self.selection == url else { return }
                self.exif = readout
                self.exifTask = nil
                canvasLog("frame select EXIF background \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            }
        }
        stockWarning = nil
        // A refusal and the active diagnostic forecast belong to the
        // outgoing frame, not to the next one.
        refusal = nil
        warnedAboutProjection = false
        // A URL only locates a candidate. In particular, switching away
        // during the WB debounce saves the new edit before its pixels exist.
        restoreResidentPreviews(for: url)
        previewSoft = true
        cancelNativeOriginal()
        decodedGeneration = 0
        scheduler.invalidate()
        releaseEngineAccounting()
        serviceSessionID = nil
        // A memory boundary (§3): what switching frames costs is the question
        // behind "switching frames is slow".
        sampleMemory("frame_switch")
        let gen = pipeline.supersede()
        loadTask = Task {
            if readCameraCrop {
                let crop = await Task.detached(priority: .userInitiated) {
                    ImageDecoder.initialHasselbladGeometry(url)
                }.value
                guard !Task.isCancelled, selection == url, pipeline.isCurrent(gen) else { return }
                pendingInitialCameraCrop = nil
                if let crop, sidecar.geometry == .default,
                   !FileManager.default.fileExists(atPath: Sidecar.url(for: url).path) {
                    sidecar.geometry = crop
                    savedGeometry[url] = crop
                    renderer.geometry = params.filmPresentationActive ? .default : crop
                }
            }
            await load(url, generation: gen)
            // **The develop, after the load never inside it.** `load` has two
            // early returns and the display-cache one — the path most opens
            // take, because the cache is written the first time a frame is
            // decoded — holds a *decode*, not a print. Nothing there ever
            // asked for the develop; the cached decode went on the canvas and
            // hid it, and with the decode off the canvas (see `select`) the
            // hole showed as a canvas that said 显影中… for ever.
            //
            // Here rather than inside `load` because `ensureDeveloped` waits
            // on `loadTask`: a load that asked for its own develop would wait
            // on itself. This closure is about to end, so the develop it
            // spawns finds a task that finishes.
            if wantsDevelop, selection == url, !Task.isCancelled, pipeline.isCurrent(gen),
               decoded != nil || displaySourceSize != nil {
                if renderer.store.print(for: url) == nil {
                    requestPrint()
                } else if serviceSessionID == nil {
                    // The disk/live cache is a fast first picture, not a
                    // reason to leave the selected frame unprepared until
                    // zoom. Debounce scrubbing across the navigator so only
                    // the frame the person settles on pays for the decode.
                    restoredPrintTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(200))
                        guard let self, !Task.isCancelled, self.selection == url else { return }
                        _ = await self.ensureDeveloped()
                    }
                }
            }
        }
        // `prefetchNeighbours(of:)` was deleted here (IMPL-decode-pipeline §4).
        // It had three defects and no measurement behind it: its entries were
        // never removed and never cancelled — not on a frame change, not in
        // `open(urls:)`, not on completion — so a 200-frame folder accumulated
        // 200 retained tasks and full decodes; the `prefetch[f.id] == nil`
        // guard meant a frame prefetched once was never prefetched again, even
        // after `TextureStore`'s LRU (capacity 8) had evicted its texture, so
        // the cache it existed to fill went cold and stayed cold; and
        // `.background` plus a blocking `waitUntilCompleted` is the worst case
        // for the cooperative pool. Rebuild it — same pipeline, strictly below
        // the foreground job, entries removed on completion and cancelled on
        // frame change — only if a measurement with step 1 and then the decode
        // cache in place says the misses matter. None was ever taken.
    }

    // MARK: - the load pipeline

    /// Wall-clock for one stage of the open path, logged under
    /// `SPEKTRAFILM_CANVAS_LOG=1`.
    ///
    /// This exists because "opening a frame takes eight seconds" is not
    /// actionable and points at the wrong half of the app. The render service
    /// is the visible, instrumented part — it reports `elapsed_ms` and the
    /// status bar shows it — so a slow open reads as a slow *render*. It was
    /// not: with the GPU-native core a live reprint is ~20 ms and the eight
    /// seconds are the client's own RAW decode and the 363 MB TIFF it writes
    /// to hand the frame over. One line per stage is the difference between
    /// knowing that and guessing it.
    /// A **class**, not a struct, and that is load-bearing: one open is one
    /// instrument, and a develop that joins an open already in flight (Solve
    /// pressed while the decode is still landing) has to report *that* open's
    /// stages. Handed by value, the second caller starts from zero and the
    /// `open` record describes half the path it is supposed to describe — which
    /// is exactly what RFC-016 §3 asks a record to fix.
    final class LoadClock {
        private var last = Date()
        private var total = Date()
        private var parts: [String] = []
        /// The same laps, as record fields (RFC-016 §3 `open`: "carrying the
        /// LoadClock stages as fields rather than a prose line"). Milliseconds
        /// as a `Double`, not the integer the stderr line rounds to — a 1 MP
        /// frame's `preview-texture` is under a millisecond often enough that
        /// rounding it to 0 would make the field a lie.
        private(set) var stages: [LogField] = []

        func lap(_ name: String) {
            let now = Date()
            let ms = now.timeIntervalSince(last) * 1000
            parts.append("\(name) \(Int(ms))")
            stages.append(.init(LoadClock.fieldName(name), ms))
            last = now
        }

        func summary() -> String {
            "open path (ms): " + parts.joined(separator: " · ") +
            " · TOTAL \(Int(Date().timeIntervalSince(total) * 1000))"
        }

        func totalMs() -> Double { Date().timeIntervalSince(total) * 1000 }

        /// Session setup a cold frame has to pay again before a print can be
        /// restored or recomputed.
        var setupMs: Double {
            let wanted = Set([
                Self.fieldName("decode"),
                Self.fieldName("camera-fit"),
                Self.fieldName("frame"),
                Self.fieldName("engine.open"),
                Self.fieldName("solve"),
            ])
            return stages.filter { wanted.contains($0.name) }.reduce(0) { total, field in
                switch field.value {
                case .double(let value): total + value
                case .int(let value): total + Double(value)
                case .string, .bool: total
                }
            }
        }

        /// `engine.open` → `engine_open_ms`. The log's keys are snake_case and
        /// greppable; the stderr line keeps the engine's own spelling, because
        /// `AGENTS.md` documents it and people grep for it.
        static func fieldName(_ stage: String) -> String {
            stage.replacingOccurrences(of: "-", with: "_")
                 .replacingOccurrences(of: ".", with: "_") + "_ms"
        }
    }

    /// Cancel the task keyed to the current frame/decode and invalidate its
    /// token so a late cancellation cannot clear a newer task's state.
    private func cancelNativeOriginal() {
        nativeOriginalTask?.cancel()
        nativeOriginalTask = nil
        nativeOriginalPendingDelay = false
        nativeOriginalToken &+= 1
        nativeOriginalInFlight = false
        nativeOriginalKey = nil
        nativeOriginalMemoryBlocked = false
        wasPastPreview = false
    }

    private func requestNativeOriginal(trigger: String) {
        // The pending camera fit is reading the same lazy RAW reference.
        // A native-sized Original will be queued when the settled print
        // arrives (the display preview remains available meanwhile).
        guard !cameraBrightnessNeedsMatch, !decodeIsStale, decoded?.rawPreviewEdge == nil else { return }
        guard let url = selection else { return }
        guard let d = decoded else {
            Task {
                guard await ensureDecoded() != nil, selection == url else { return }
                requestNativeOriginal(trigger: trigger)
            }
            return
        }
        // Zoom is already mirrored through viewportChanged; no new canvas
        // plumbing is needed. If that mirror is ever removed, keep this hook
        // as the place to instrument the zoom-past-preview trigger.
        guard trigger == "comparing" || trigger == "original" || trigger == "idle_delay"
                || wantsFullRender else { return }
        let key = (url, decodedGeneration)
        // A normal zoom needs the native print, not a second full-size
        // decode for Compare. On a tight forecast do not start those two
        // GPU jobs together. Explicitly asking for Original or Compare is
        // still immediate and still evaluates at the original dimensions.
        let deferForMemory = trigger == "zoom_past_preview" && !comparing && !showingOriginal
            && !diagnostics.projection(pixels: Int(d.pixelSize.width * d.pixelSize.height)).fits
        if deferForMemory {
            log.debug(.canvas, "native original deferred for full print memory")
        }
        if let existing = nativeOriginalKey, existing == key {
            // One render per (frame, decode). The idle delay is still
            // interruptible by a person asking for the original now; an
            // in-flight or landed render is not asked for again.
            let preemptsDelay = nativeOriginalPendingDelay && !deferForMemory
                && (trigger == "comparing" || trigger == "original" || trigger == "zoom_past_preview")
            guard preemptsDelay else { return }
        }
        log.info(.canvas, "native original trigger", [.init("trigger", trigger),
                                                       .init("frame", url.lastPathComponent)])
        // This optional native-size decode is asked through the cache rule: it
        // is skippable, even though the texture is pinned once it lands. A
        // pinned registration itself is never refused (RFC-019 §1 rule 2);
        // this is the check the old debt comment pointed at.
        let allocationBytes = nativeOriginalAllocationBytes(d)
        // Best-effort cache preflight only: this sample prediction is not a
        // reservation, and the pinned original below remains user-owned.
        let explicitlyRequested = trigger == "comparing" || trigger == "original"
        if explicitlyRequested, nativeOriginalMemoryBlocked {
            // When asked to retry, look again rather than telling someone who
            // just closed other apps about the old memory sample.
            sampleMemory("native_original_retry")
        }
        guard diagnostics.arena.wouldAdmitCache(bytes: allocationBytes) else {
            // A quiet background skip is fine. Only an actual refusal of
            // the original that was just requested needs a way forward.
            if explicitlyRequested {
                let residentBytes = renderer.original.map { $0.width * $0.height * 8 } ?? 0
                nativeOriginalMemoryBlocked = residentBytes < allocationBytes
            }
            log.info(.canvas, "native original skipped", [
                .init("trigger", trigger),
                .init("frame", url.lastPathComponent),
                .init("bytes", allocationBytes),
                .init("reason", "memory_admission"),
            ])
            return
        }
        if explicitlyRequested { nativeOriginalMemoryBlocked = false }
        scheduleNativeOriginal(d, for: url, settings: sidecar.decode,
                               generation: decodedGeneration,
                               delayMs: trigger == "idle_delay" || deferForMemory ? Session.fullRenderDebounceMs : 0)
    }

    /// How long idle work waits for the canvas to settle before running anyway.
    nonisolated static let nativeOriginalSettleCapSeconds = 30

    /// Whether nothing the user is waiting on is still owed to `url`: no
    /// develop, no edit in flight or owed, and the native render either
    /// landed or not wanted. The gate for work that is only *nice to have*.
    private func canvasIsSettledForIdleWork(_ url: URL) -> Bool {
        guard selection == url else { return true }
        if busy || fullPending || scheduler.pending || developTask != nil { return false }
        guard serviceSessionID != nil else {
            // Not developed: settled only if nothing has asked for a print.
            return !wantsDevelop
        }
        return !wantsFullRender || renderer.showsFullRender
    }

    /// Bytes for the native original after applying the same max-edge clamp
    /// `scheduleNativeOriginal` uses. The allocation never exceeds the frame's
    /// own aspect ratio or the engine-published texture edge.
    private func nativeOriginalAllocationBytes(_ d: DecodedImage) -> Int {
        let source = d.pixelSize
        let sourceEdge = max(source.width, source.height)
        guard sourceEdge > 0 else { return 0 }
        let edge = min(Int(sourceEdge), maxTextureEdge ?? previewLongEdge)
        let scale = min(1, Double(edge) / Double(sourceEdge))
        let width = max(1, Int((source.width * scale).rounded(.up)))
        let height = max(1, Int((source.height * scale).rounded(.up)))
        return width * height * 8
    }

    /// Render the *display* decode at the frame's own size and hand it to the
    /// canvas as the original.
    ///
    /// The same picture the live-tier preview is — Core Image's rendering of
    /// the RAW, not a second interpretation of it — at the size of the frame.
    /// `makePreviewTexture` with the native long edge resamples nothing: the
    /// scale comes out 1, and the only cost is the texture.
    ///
    /// Dropped rather than shown if anything has moved on by the time it
    /// lands: another frame selected, or a different decode (a white balance
    /// change) started. It is not kept in `renderer.store`, which is the
    /// small-texture cache the instant frame switch depends on.
    private func scheduleNativeOriginal(_ d: DecodedImage, for url: URL, settings: DecodeSettings,
                                        generation: Int, delayMs: Int = 0) {
        nativeOriginalTask?.cancel()
        nativeOriginalToken &+= 1
        let token = nativeOriginalToken
        nativeOriginalKey = (url, generation)
        nativeOriginalPendingDelay = delayMs > 0
        nativeOriginalInFlight = true
        nativeOriginalScheduleCount += 1
        let device = renderer.device
        // The frame's own size, capped at the largest texture the device will
        // make: past that the descriptor *asserts* and takes the process with
        // it, which is the case the engine refuses the frame for in the first
        // place. Falling back to the live tier keeps an older engine (one that
        // reports no limit) from crashing the app.
        let longEdge = min(Int(max(d.pixelSize.width, d.pixelSize.height)),
                           maxTextureEdge ?? previewLongEdge)
        let started = Date()
        let pipeline = self.pipeline
        nativeOriginalTask = Task { [weak self] in
            defer {
                if let self, self.nativeOriginalToken == token {
                    self.nativeOriginalInFlight = false
                }
            }
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
                // The idle trigger is *idle*: a native-size Core Image render
                // (0.5–0.9 s of GPU and ~0.5 GB at 26–60 MP) that nobody has
                // asked to see yet. Fired on a fixed delay it landed in the
                // middle of the develop, on the same serial pipeline and the
                // same GPU, and pushed the first print and the full render
                // back. It now waits for the canvas to settle — capped, so a
                // full render that never comes cannot starve it — and stays
                // preemptible throughout: `nativeOriginalPendingDelay` is
                // still true, so Compare or a zoom past the preview schedules
                // it at once, exactly as it did during the delay.
                let deadline = ContinuousClock.now + .seconds(Session.nativeOriginalSettleCapSeconds)
                while let self, !Task.isCancelled, self.nativeOriginalToken == token,
                      !self.canvasIsSettledForIdleWork(url), ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if let self, self.nativeOriginalToken == token {
                    self.nativeOriginalPendingDelay = false
                }
            }
            guard let self, !Task.isCancelled else { return }
            // An explicit Compare can preempt the idle delay, but must
            // not start another native RAW evaluation beside the open.
            if ImageDecoder.usesRAWDecoder(url) {
                await self.loadTask?.value
                guard !Task.isCancelled, self.nativeOriginalToken == token,
                      pipeline.isCurrent(generation), self.currentDecode(d, for: url) else { return }
            }
            let box: TextureBox
            if FeatureFlags.framePipeline {
                box = (try? await pipeline.run(generation: generation) { checkpoint in
                    TextureBox(try ImageDecoder.makePreviewTexture(d, device: device, maxEdge: longEdge, checkpoint: checkpoint))
                }) ?? TextureBox(nil)
            } else {
                box = TextureBox(ImageDecoder.makePreviewTexture(d, device: device, maxEdge: longEdge))
            }
            guard !Task.isCancelled, self.selection == url,
                  self.sidecar.decode == settings, let tex = box.texture else { return }
            self.nativeOriginalMemoryBlocked = false
            self.renderer.original = tex
            // And onto the canvas, while the canvas is still the decode. Since
            // D4 the viewport is expressed against the *frame*, so a 1600 px
            // preview stretched into it claimed the frame's size while showing
            // a smaller picture — and the Original button, which showed the
            // native decode, then looked sharper than the thing it is the
            // original of. The same texture object, so this costs nothing, and
            // the store is left alone: it holds small textures for the instant
            // frame switch, and a native one there would fill it.
            //
            // Never over a print: a develop that lands first owns the canvas.
            // `previewSoft` is the direct question — is the canvas showing
            // something other than the print — and the store lookup is the
            // same answer from the cache, which an eviction could lose.
            // A reopen (a white balance change) and a frame switch both go
            // through `load`, which puts the small preview up first — the open
            // stays as fast as it was — and this replaces it when it lands.
            // `previewSoft` stays true either way: this is still not a print.
            // **Not onto the canvas.** The native decode is kept for the
            // Original comparison and for the full render to line up with, but
            // it is not a print and the canvas no longer pretends it is. What
            // the user sees first is the developed preview; before that the
            // canvas carries the status line and the badge that say so.
            self.renderer.original = tex
            canvasLog("original \(url.lastPathComponent) at \(tex.width)x\(tex.height) "
                      + "landed in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            self.renderer.needsDraw?()
        }
    }

    /// Everything that rides with an `open`, in one place.
    ///
    /// **This is the frontend's half of the open contract.** It is a named,
    /// tested function rather than six lines in the middle of `load` because
    /// the panels that feed it are being rebuilt, and two of the three entries
    /// below are decisions the engine cannot re-derive if a rework drops them:
    ///
    ///  - `fullDelta` is the frame's own settings, from the sidecar.
    ///  - `preview_long_edge` is a *session* setting, not a frame parameter,
    ///    which is why it is added here rather than living in the sidecar: a
    ///    frame copied to another library must not carry the resolution its
    ///    author happened to be using.
    ///  - `product_defaults` asks the engine for SpektraLab's defaults rather
    ///    than the reference's — today, that Camera Exp. Comp. moves the
    ///    finished print's brightness instead of only the negative's placement
    ///    on the film curve. The engine used to infer this from the presence
    ///    of `preview_long_edge`, so moving the preview resolution to a
    ///    `set_params` after open would have silently changed every print.
    ///    `FrontendPolicyTests` pins both keys for that reason.
    nonisolated static func openDelta(sidecar: Sidecar, previewLongEdge: Int) -> [String: ParamValue] {
        var delta = sidecar.params.fullDelta
        delta["preview_long_edge"] = .double(Double(previewLongEdge))
        delta["product_defaults"] = .bool(true)
        return delta
    }

    nonisolated static func displayCacheKey(url: URL, settings: DecodeSettings,
                                            previewLongEdge: Int,
                                            engineVersion: String, useSystemRAWSharpening: Bool = false,
                                            useSystemRAWLocalContrast: Bool = false, decoderVersion: String? = nil,
                                            sourceIdentity: String? = nil) -> CacheKey {
        CacheKey(
            kind: .decode,
            sourceIdentity: sourceIdentity ?? CacheKey.sourceIdentity(for: url),
            configuration: CacheKey.encodedConfiguration(settings)
                + ImageDecoder.decoderStamp(for: url, useSystemRAWLocalContrast: useSystemRAWLocalContrast,
                                            sharpening: useSystemRAWSharpening, version: decoderVersion),
            previewLongEdge: previewLongEdge,
            engineVersion: engineVersion
        )
    }

    nonisolated static func printCacheKey(url: URL, params: FilmParams,
                                          decode: DecodeSettings, tier: CacheTier,
                                          previewLongEdge: Int,
                                          engineVersion: String, useSystemRAWSharpening: Bool = false,
                                          useSystemRAWLocalContrast: Bool = false, decoderVersion: String? = nil,
                                          sourceIdentity: String? = nil) -> CacheKey {
        CacheKey(
            kind: tier == .live ? .printLive : .printFull,
            sourceIdentity: sourceIdentity ?? CacheKey.sourceIdentity(for: url),
            // The engine sees the linear decode. A white-balance or lens
            // correction edit changes that input even when film params do
            // not; omitting it restored an old print until zoom forced a
            // fresh render.
            configuration: printStamp(params) + "|" + CacheKey.encodedConfiguration(decode)
                + ImageDecoder.decoderStamp(for: url, useSystemRAWLocalContrast: useSystemRAWLocalContrast,
                                            sharpening: useSystemRAWSharpening, version: decoderVersion),
            tier: tier,
            previewLongEdge: tier == .live ? previewLongEdge : nil,
            engineVersion: engineVersion
        )
    }

    /// The synchronous selection path never constructs a RAW filter to
    /// validate a hit. A cold/unknown decoder falls through to normal load.
    private func lookupDecodeKey(for url: URL, settings: DecodeSettings) -> DecodeKey? {
        let version = ImageDecoder.expectedVersion(for: url, cachedOnly: true)
        guard !ImageDecoder.usesRAWDecoder(url) || version != nil,
              let source = CacheKey.verifiedSourceIdentity(for: url) else { return nil }
        return DecodeKey(url: url, settings: settings, useSystemRAWSharpening: useSystemRAWSharpening,
                         useSystemRAWLocalContrast: useSystemRAWLocalContrast, decoderVersion: version,
                         sourceIdentity: source)
    }

    private func displayKey(_ decode: DecodeKey, edge: Int) -> CacheKey? {
        guard let engine = diagnostics.engineVersion, let source = decode.sourceIdentity else { return nil }
        return Self.displayCacheKey(url: decode.url, settings: decode.settings, previewLongEdge: edge,
            engineVersion: engine, useSystemRAWSharpening: decode.useSystemRAWSharpening,
            useSystemRAWLocalContrast: decode.useSystemRAWLocalContrast,
            decoderVersion: decode.decoderVersion, sourceIdentity: source)
    }

    private func printKey(_ decode: DecodeKey, params: FilmParams, tier: CacheTier, edge: Int) -> CacheKey? {
        guard let engine = diagnostics.engineVersion, let source = decode.sourceIdentity,
              params.filmImageLongEdge == nil else { return nil }
        if requiresCameraBrightnessMatch(params) {
            guard !params.cameraTone.needsCameraBrightnessMatch,
                  params.cameraTone.matchedCameraDecode == decode.cameraMatchStamp() else { return nil }
        }
        return Self.printCacheKey(url: decode.url, params: params, decode: decode.settings, tier: tier,
            previewLongEdge: edge, engineVersion: engine, useSystemRAWSharpening: decode.useSystemRAWSharpening,
            useSystemRAWLocalContrast: decode.useSystemRAWLocalContrast,
            decoderVersion: decode.decoderVersion, sourceIdentity: source)
    }

    private func renderedPrintKey(tier: CacheTier) -> CacheKey? {
        guard let decode = decodeResidency.key, decoded?.rawPreviewEdge == nil else { return nil }
        return printKey(decode, params: scheduler.sent, tier: tier, edge: renderedPreviewEdge)
    }

    private func restoreResidentPreviews(for url: URL) {
        let candidate = renderer.store.printEntry(for: url)
        guard candidate != nil || renderer.store.source(for: url) != nil else { return }
        guard let decode = lookupDecodeKey(for: url, settings: sidecar.decode) else {
            renderer.store.invalidatePrint(for: url)
            return
        }
        if let key = displayKey(decode, edge: previewLongEdge) {
            renderer.original = renderer.store.source(for: url, matching: key)
        }
        guard let candidate, let stored = candidate.cacheKey,
              stored == printKey(decode, params: sidecar.params, tier: .live, edge: previewLongEdge) else {
            // Keep URL-only existence checks (first print, pending state)
            // from mistaking a rejected print for the one on the canvas.
            renderer.store.invalidatePrint(for: url)
            return
        }
        displaySourceSize = CGSize(width: candidate.sourceWidth, height: candidate.sourceHeight)
        renderer.setLive(candidate.texture, logical: filmCanvasLogicalSize(candidate.texture))
    }

    /// Resolve a finished print from disk without decoding or opening the
    /// engine. Layer 2 and geometry are applied at draw time, so the stored
    /// bytes are the same live/full engine output the canvas would otherwise
    /// wait to recompute.
    private func cachedPrint(for url: URL) async -> (texture: MTLTexture, sourceSize: CGSize,
                                                      costMs: Double, key: CacheKey)? {
        guard sidecar.params.filmImageLongEdge == nil, let diskCache else { return nil }
        _ = await ImageDecoder.cacheDecoderVersion(for: url)
        guard !Task.isCancelled, selection == url,
              let decode = lookupDecodeKey(for: url, settings: sidecar.decode),
              let key = printKey(decode, params: sidecar.params, tier: .live, edge: previewLongEdge),
              let payload = try? await diskCache.load(key),
              !Task.isCancelled, selection == url, !decodeIsStale,
              decode == lookupDecodeKey(for: url, settings: sidecar.decode),
              key == printKey(decode, params: sidecar.params, tier: .live, edge: previewLongEdge),
              payload.kind == .printLive,
              payload.format == "rgba16Unorm",
              let texture = renderer.store.uploadRGBA16(
                  data: payload.data, width: payload.width, height: payload.height
              ) else { return nil }
        return (texture,
                CGSize(width: payload.sourceWidth, height: payload.sourceHeight),
                payload.costMs,
                key)
    }

    /// Resolve a display picture without constructing a `DecodedImage`.
    ///
    /// The disk entry is deliberately RGBA-only. It may be drawn and compared,
    /// but it is not allowed to satisfy `decoded`, the engine input, or the
    /// white-balance sampler.
    func displayPicture(for url: URL, settings: DecodeSettings) async -> DisplayPicture? {
        _ = await ImageDecoder.cacheDecoderVersion(for: url)
        guard !Task.isCancelled, let key = lookupDecodeKey(for: url, settings: settings) else { return nil }
        guard let cacheKey = displayKey(key, edge: previewLongEdge) else {
            return noteDisplayMiss(.engineUnknown, url: url)
        }
        if !decodeIsStale, decodeResidency.contains(key), let d = decoded, d.rawPreviewEdge == nil,
           let texture = renderer.store.source(for: url, matching: cacheKey) {
            return DisplayPicture(texture: texture, sourceSize: d.pixelSize, costMs: 0, key: cacheKey)
        }
        guard let diskCache else { return noteDisplayMiss(.noStore, url: url) }
        let started = Date()
        let payload: DiskCachePayload?
        do { payload = try await diskCache.load(cacheKey) }
        catch { return noteDisplayMiss(.lookupFailed, url: url, error: error) }
        guard !Task.isCancelled, key == lookupDecodeKey(for: url, settings: settings),
              cacheKey == displayKey(key, edge: previewLongEdge) else { return nil }
        guard let payload else { return noteDisplayMiss(.noEntry, url: url) }
        guard payload.kind == .decode else { return noteDisplayMiss(.wrongKind, url: url) }
        guard payload.format == "rgba16Unorm" else { return noteDisplayMiss(.wrongFormat, url: url) }
        guard let texture = renderer.store.uploadRGBA16(
            data: payload.data, width: payload.width, height: payload.height
        ) else { return noteDisplayMiss(.uploadFailed, url: url) }
        lastDisplayCacheMiss = nil
        return DisplayPicture(
            texture: texture,
            sourceSize: CGSize(width: payload.sourceWidth, height: payload.sourceHeight),
            costMs: Date().timeIntervalSince(started) * 1000, key: cacheKey
        )
    }

    /// Record why the display cache did not answer, and return the `nil` the
    /// caller was going to return anyway.
    ///
    /// `noEntry` is logged at `debug` because a cold cache is the normal state
    /// of a frame nobody has opened. Everything else is `info`: something was
    /// stored and could not be used, and the user is about to pay for a decode
    /// that should not have been necessary.
    @discardableResult
    private func noteDisplayMiss(_ reason: CacheMissReason, url: URL,
                                 error: Error? = nil) -> DisplayPicture? {
        lastDisplayCacheMiss = reason
        var fields: [LogField] = [.init("reason", reason.rawValue)]
        if diagnostics.includeFileNamesInBundle { fields.append(.init("file", url.lastPathComponent)) }
        if let error { fields.append(.init("error", String(describing: error))) }
        if reason == .noEntry {
            log.debug(.open, "display-cache miss", fields)
        } else {
            log.info(.open, "display-cache miss", fields)
        }
        return nil
    }

    private func load(_ url: URL, generation: Int, requiresDecode: Bool = false, rawPreviewEdge: Int? = nil) async {
        status = requiresDecode ? T("Decoding \(url.lastPathComponent)…", "正在解码 \(url.lastPathComponent)…", "正在解碼 \(url.lastPathComponent)…")
                                : T("Opening \(url.lastPathComponent)…", "正在打开 \(url.lastPathComponent)…", "正在開啟 \(url.lastPathComponent)…")
        // Kept on the session as well as in this scope: a develop asked for
        // from outside (`Solve` while the decode is landing, an export) joins
        // *this* open and must report its laps, not an empty clock of its own.
        let clock = LoadClock()
        openClock = clock
        // Before the first cache key is built, not merely before the engine is
        // called: the key carries `diagnostics.engineVersion`, and warm-up is
        // what publishes it. See `awaitBoot`.
        await awaitBoot(clock)
        guard !Task.isCancelled, selection == url else { return }
        let settings = sidecar.decode
        let sharpen = useSystemRAWSharpening
        let localContrast = useSystemRAWLocalContrast
        let device = renderer.device
        let edge = min(previewLongEdge, rawPreviewEdge ?? previewLongEdge)
        // **The ceremony's frame does not take the print cache.**
        //
        // The negative is the engine's own `scan_film` render of *this* frame
        // (`spk_preview_scan`), so it needs the engine session to hold the
        // frame — which is precisely what the cached print exists to avoid.
        // Serving the cache here skipped the whole open and, with it, the
        // ceremony: a folder opened a second time (everything cached) showed its
        // first frame as a finished print, with no negative and no develop. The
        // user's report was exactly that, with the status line that gives it
        // away: "restored print".
        //
        // The moment is worth one develop, and it is the **same** develop a
        // first-ever import pays for the same frame; every other frame in the
        // open — and every later open of a frame that has been through the
        // ceremony — still comes from the cache.
        if !requiresDecode, !ceremonyArmed, !wantsDevelop, let picture = await cachedPrint(for: url) {
            guard !Task.isCancelled, selection == url, pipeline.isCurrent(generation),
                  !decodeIsStale, sidecar.decode == settings else { return }
            sourceLongEdge = max(picture.sourceSize.width, picture.sourceSize.height)
            displaySourceSize = picture.sourceSize
            renderer.store.setPrint(
                picture.texture, stamp: Self.printStamp(sidecar.params), for: url,
                costMs: picture.costMs, cacheKey: picture.key,
                sourceWidth: Int(picture.sourceSize.width.rounded()),
                sourceHeight: Int(picture.sourceSize.height.rounded())
            )
            renderer.setLive(picture.texture, logical: filmCanvasLogicalSize(picture.texture))
            previewSoft = false
            clock.lap("print-cache")
            noteOpen(clock, url: url, mode: "print-cache", pixels: picture.sourceSize)
            status = T("\(url.lastPathComponent)  ·  restored print", "\(url.lastPathComponent) · 已恢复印相", "\(url.lastPathComponent) · 印相已回復")
            return
        }
        if !requiresDecode, !wantsDevelop, let picture = await displayPicture(for: url, settings: settings) {
            guard !Task.isCancelled, selection == url, pipeline.isCurrent(generation),
                  sidecar.decode == settings, !decodeIsStale else { return }
            displayCacheHitCount += 1
            sourceLongEdge = max(picture.sourceSize.width, picture.sourceSize.height)
            displaySourceSize = picture.sourceSize
            renderer.store.setSource(picture.texture, for: url, costMs: picture.costMs, cacheKey: picture.key)
            renderer.original = picture.texture
            // The decode is kept for Original and for the full render; it is
            // not put on the canvas (see `select`). `previewSoft` stays true
            // because what the canvas is waiting for is a print.
            previewSoft = true
            clock.lap("display-cache")
            noteOpen(clock, url: url, mode: "display-cache", pixels: picture.sourceSize)
            status = T("\(url.lastPathComponent)  ·  cached preview", "\(url.lastPathComponent) · 缓存预览", "\(url.lastPathComponent) · 快取預覽")
            // The develop is asked for by the caller, after `load` returns —
            // **not here**. `ensureDeveloped` waits on `loadTask`, and inside
            // `load` that is this very task: asking from here waits on
            // itself. See `select`.
            return
        }
        // Decode and preview, and then the frame is *on the canvas* — that is
        // the whole of an open. The develop is `develop(_:_:clock:)`, below,
        // and it runs only if it has been asked for (`wantsDevelop`).
        let source = CacheKey.verifiedSourceIdentity(for: url)
        let d: DecodedImage
        let reserve = rawReserveBytes
        decodeCount += 1
        do {
            if FeatureFlags.framePipeline {
                let reusable = rawPreviewEdge != nil && source != nil &&
                    interactiveRAWDecoder?.key.sourceIdentity == source ? interactiveRAWDecoder : nil
                d = try await pipeline.run(generation: generation) { checkpoint in
                    if let reusable {
                        return try reusable.decode(settings: settings, reserveBytes: reserve, checkpoint: checkpoint)
                    }
                    return try ImageDecoder.decode(url, settings: settings, rawPreviewEdge: rawPreviewEdge, useSystemRAWSharpening: sharpen, useSystemRAWLocalContrast: localContrast, checkpoint: checkpoint)
                }
            } else {
                d = try ImageDecoder.decode(url, settings: settings, rawPreviewEdge: rawPreviewEdge, useSystemRAWSharpening: sharpen, useSystemRAWLocalContrast: localContrast)
            }
            guard source == CacheKey.verifiedSourceIdentity(for: url) else {
                throw CocoaError(.fileReadUnknown)
            }
        } catch {
            guard !Task.isCancelled, selection == url, pipeline.isCurrent(generation),
                  sidecar.decode == settings else {
                noteOpen(clock, url: url, mode: "superseded", pixels: nil)
                return
            }
            // Keep the last print on screen, but retire the old decode. It
            // cannot satisfy a retry, a sample or an export of this request.
            decodeResidency.clear()
            decodedGeneration = 0
            displaySourceSize = nil
            decodeIsStale = false
            if rawPreviewEdge == nil {
                renderer.original = nil
                noteFailure(error, operation: "decode", frame: url.lastPathComponent)
            }
            noteOpen(clock, url: url, mode: "decode-failed", pixels: nil)
            return
        }
        clock.lap("decode")
        guard !Task.isCancelled, selection == url, pipeline.isCurrent(generation),
              sidecar.decode == settings else {
            noteOpen(clock, url: url, mode: "superseded", pixels: nil)
            return
        }
        clearMemoryRefusal(after: "decode")
        if sidecar.decode.whiteBalance == .asShot, let t = d.asShotTemperature,
           let tn = d.asShotTint,
           (sidecar.decode.temperature != t || sidecar.decode.tint != tn) {
            sidecar.decode.temperature = t
            sidecar.decode.tint = tn
        }
        let key = DecodeKey(url: url, settings: sidecar.decode, useSystemRAWSharpening: sharpen,
                            useSystemRAWLocalContrast: localContrast, decoderVersion: d.decoderVersion, sourceIdentity: source)
        // A preceding fit on this same photo may suggest the next trial while
        // dragging, but it never certifies a changed RAW. The candidate must
        // pass the new reference's midtone and highlight checks.
        cameraBrightnessPreviewSeed = nil
        if d.isRAW {
            let tone = sidecar.params.cameraTone
            if d.rawPreviewEdge != nil, parameterInteractionActive,
               let previousKey = decodeResidency.key, previousKey.url == url, previousKey.sourceIdentity == source,
               let previous = decoded, tone.matchedCameraDecode == previousKey.cameraMatchStamp(rawPreviewEdge: previous.rawPreviewEdge),
               tone.cameraBrightnessMatchFailed != true, let exposure = tone.matchedCameraExposure {
                cameraBrightnessPreviewSeed = (generation, exposure)
            }
            if d.rawPreviewEdge != nil || source == nil, tone.matchesCameraBrightness == true {
                // Every draft or unverifiable source needs its own fit,
                // including fallback from the reusable decoder.
                sidecar.params.cameraTone.clearCameraBrightnessMatch()
            } else {
                sidecar.params.cameraTone.invalidateCameraMatch(for: key.cameraMatchStamp(rawPreviewEdge: d.rawPreviewEdge))
            }
        }
        decodeResidency.adopt(d, for: key)
        decodedGeneration = generation
        decodeIsStale = false
        sourceLongEdge = max(d.pixelSize.width, d.pixelSize.height)
        displaySourceSize = d.pixelSize
        // The physical frame's long edge is half the user's description and
        // half this photograph's shape (`physicalAspect`), so it cannot be
        // settled until a decode has landed — a sidecar restored on launch
        // carries the description and a `film_format_mm` computed against
        // whatever the *last* frame's aspect was.
        recomputeFilmFormat(beforeOpen: true)
        sampleMemory("decode")
        // The two Apple RAW looks are independent. For the ordinary,
        // unframed linear input, use distinct CI contexts and materialize
        // the native input beside the reduced Original when the live memory
        // budget permits. The fitter waits for both prepared samples; it
        // never evaluates the SAME lazy display graph concurrently.
        let prepareMeter = d.isRAW && halfFramePair == nil &&
            url.pathExtension.lowercased() != "dng" && !sidecar.decode.lensCorrection
        let parallel = wantsDevelop && d.rawPreviewEdge == nil &&
            canShareUnframedRAWInput(d, params: params) &&
            allowIndependentRAWLooks(d.pixelSize)
        // A pair may contain RAWs even though its composite is tagged flat.
        let preparation = ImageDecoder.usesRAWDecoder(url) ? RAWPreparation(admitted: parallel) : nil
        rawPreparation = preparation
        if wantsDevelop, serviceSessionID == nil, developTask == nil, preparation == nil || parallel {
            Task { [weak self] in
                guard let self, self.pipeline.isCurrent(generation), self.currentDecode(d, for: url) else { return }
                _ = await self.ensureDeveloped(clock: clock, joiningInteractiveDecode: true)
            }
        }
        if prepareMeter { canvasLog("raw materialization policy: " + (parallel ? "independent parallel looks" : "serial/reference cache")) }
        let displayStarted = Date()
        let lease = DecodeLease(d)
        let preview: TextureBox
        if FeatureFlags.framePipeline {
            preview = (try? await withTaskCancellationHandler {
                try await pipeline.run(generation: generation) { checkpoint in
                    try checkpoint()
                    guard let image = lease.take() else { throw CancellationError() }
                    return TextureBox(try ImageDecoder.makePreparedPreviewTexture(
                        image, device: device, maxEdge: edge, prepareMeter: prepareMeter,
                        storageMode: .shared, checkpoint: checkpoint))
                }
            } onCancel: {
                lease.release()
            }) ?? TextureBox(nil)
        } else {
            preview = TextureBox(try? ImageDecoder.makePreparedPreviewTexture(
                d, device: device, maxEdge: edge, prepareMeter: prepareMeter, storageMode: .shared
            ))
            lease.release()
        }
        clock.lap("preview-texture")
        if parallel { canvasLog("independent display materialization \(Int(Date().timeIntervalSince(displayStarted) * 1000)) ms") }
        guard !Task.isCancelled, pipeline.isCurrent(generation), currentDecode(d, for: url) else {
            preparation?.finishDisplay(accepted: false)
            noteOpen(clock, url: url, mode: "superseded", pixels: nil)
            return
        }
        preparation?.finishDisplay(accepted: true)
        var diskWrite: (key: CacheKey, data: Data, width: Int, height: Int,
                        sourceWidth: Int, sourceHeight: Int, costMs: Double)?
        if let tex = preview.texture, !Task.isCancelled, selection == url {
            let cacheKey = d.rawPreviewEdge == nil ? displayKey(key, edge: edge) : nil
            renderer.store.setSource(tex, for: url, costMs: clock.totalMs(), cacheKey: cacheKey)
            renderer.original = tex
            // Not onto the canvas: the decode is what Original shows and what
            // the full render is measured against, and the canvas waits for a
            // print. See `select`. The develop now runs beside this, so the
            // print may already be up — `applyRender` has settled
            // `previewSoft` for it then, and this must not undo that.
            if renderer.store.print(for: url) == nil { previewSoft = true }
            if diskCache != nil, let cacheKey {
                let readbackStarted = Date()
                diskWrite = (cacheKey, tex.rgba16Bytes(), tex.width, tex.height,
                             Int(d.pixelSize.width.rounded()),
                             Int(d.pixelSize.height.rounded()), clock.totalMs())
                canvasLog("display-cache readback \(Int(Date().timeIntervalSince(readbackStarted) * 1000)) ms")
            }
        }
        // Native original is deferred until evidence says it is useful: this
        // idle trigger is the baseline against which compare and zoom fires
        // are measured. The texture and clamp remain exactly the old path.
        requestNativeOriginal(trigger: "idle_delay")
        if let diskCache, let diskWrite {
            let storeStarted = Date()
            try? await diskCache.store(
                key: diskWrite.key,
                data: diskWrite.data,
                width: diskWrite.width,
                height: diskWrite.height,
                sourceWidth: diskWrite.sourceWidth,
                sourceHeight: diskWrite.sourceHeight,
                format: "rgba16Unorm",
                costMs: diskWrite.costMs
            )
            canvasLog("display-cache store \(Int(Date().timeIntervalSince(storeStarted) * 1000)) ms")
        }
        guard !Task.isCancelled, pipeline.isCurrent(generation), currentDecode(d, for: url) else { return }
        guard wantsDevelop else {
            clock.lap("decode-only")
            canvasLog(clock.summary()
                      + "  ·  \(url.lastPathComponent) decoded — no develop was asked for")
            noteOpen(clock, url: url, mode: "decode", pixels: d.pixelSize)
            // Only reachable for a frame that was unloaded or opened without a
            // selection; the canvas is deliberately left with no picture
            // rather than with a decode that is not the print.
            status = renderer.store.print(for: url) == nil
                ? T("\(url.lastPathComponent)  ·  decoded", "\(url.lastPathComponent) · 已解码", "\(url.lastPathComponent) · 已解碼")
                : T("\(url.lastPathComponent)  ·  showing its last print.", "\(url.lastPathComponent) · 正在显示上次印相。", "\(url.lastPathComponent) · 正在顯示上次印相。")
            return
        }
        // Handed the clock so the develop continues the same line: the decode
        // and the preview it lapped are the first half of *this* open, and a
        // summary that starts at `frame` would hide them.
        await ensureDeveloped(clock: clock, joiningInteractiveDecode: true)
    }

    /// The develop: the *linear* decode rendered for the engine, the engine's
    /// session for the frame, and the print that replaces the decode on the
    /// canvas. The display decode on the canvas plays no part in it.
    ///
    /// This is the slow half of the open path and it is deliberately not on
    /// it.
    @discardableResult
    private func develop(_ url: URL, _ d: DecodedImage, clock: LoadClock) async -> String? {
        await openInService(d, for: url, clock: clock)
    }

    /// Resolve the linear decode on demand.
    ///
    /// A display-cache open deliberately stops with `decoded == nil`. The
    /// first operation that needs scene-linear pixels — develop, white-balance
    /// sampling, neutral picking, export — comes through here and turns the
    /// preview-only landing into a real decode.
    func ensureDecoded(waitForInteractiveDecode: Bool = true) async -> DecodedImage? {
        guard let url = selection else { return nil }
        if waitForInteractiveDecode, !(await settleInteractiveDecode()) { return nil }
        guard selection == url, !Task.isCancelled else { return nil }

        while true {
            if !decodeIsStale, decodeResidency.key?.url == url,
               decodeResidency.key?.settings == sidecar.decode, let image = decoded {
                return image
            }
            guard let load = loadTask else { break }
            await load.value
            guard selection == url, !Task.isCancelled else { return nil }
            if !decodeIsStale, decodeResidency.key?.url == url,
               decodeResidency.key?.settings == sidecar.decode, let image = decoded {
                return image
            }
            // If a newer reopen replaced this task, await that one too. If
            // this is still the newest task, it completed as a display-only
            // load or failed; either way, stop waiting and try a linear decode.
            if loadTask != load { continue }
            break
        }

        let generation = pipeline.supersede()
        let task = Task { await load(url, generation: generation, requiresDecode: true) }
        loadTask = task
        await task.value
        guard selection == url, !decodeIsStale,
              decodeResidency.key?.url == url, decodeResidency.key?.settings == sidecar.decode else { return nil }
        return decoded
    }

    /// The develop, as something every caller can await.
    ///
    /// Two callers must not develop the same frame twice, and the second one is
    /// not rare — Solve pressed while the decode is still landing, an export
    /// started the moment a frame was picked. So this waits for a decode that
    /// has not landed yet and joins a develop already in flight, rather than
    /// starting another. Returns the engine's session id, or nil if the frame
    /// did not land.
    @discardableResult
    func ensureDeveloped(clock: LoadClock = LoadClock(), joiningInteractiveDecode: Bool = false) async -> String? {
        let requestedURL = selection
        if !joiningInteractiveDecode {
            guard await settleInteractiveDecode() else { return nil }
            while let task = reopenTask {
                await task.value
                guard selection == requestedURL, !Task.isCancelled else { return nil }
                if reopenTask == task { break }
            }
        }
        guard selection == requestedURL, !Task.isCancelled else { return nil }
        // An external request can arrive after an in-place replacement,
        // without a selection change to invalidate the old service handle.
        if !joiningInteractiveDecode, let url = requestedURL, let key = decodeResidency.key,
           key.url == url, let source = key.sourceIdentity,
           source != CacheKey.verifiedSourceIdentity(for: url) {
            guard await reopenSelectedFrame(url), selection == url else { return nil }
        }
        let result = await developCurrentFrame(clock: clock, requestedURL: requestedURL)
        guard !Task.isCancelled, selection == requestedURL else { return nil }
        if !joiningInteractiveDecode, result != serviceSessionIDForExport { return nil }
        return result
    }

    private func developCurrentFrame(clock: LoadClock, requestedURL: URL?) async -> String? {
        // `load` is what produces a decodable frame, so waiting for it is what
        // makes Solve during an open mean the same thing as Solve a moment
        // later. It is a no-op once the frame is on the canvas, and `load`'s
        // own tail comes back through here with the decode already in hand, so
        // the two cannot wait on each other.
        //
        // A *stale* decode is the other half of that wait. `decoded` is still
        // the frame the reopen is replacing, so developing now would open the
        // engine on the old white balance — and `load`'s tail would then come
        // back through here, find that session waiting, and keep it.
        //
        // Waiting once is not enough: a drag on the Kelvin slider supersedes
        // one load with another, and the load this call first waited on is
        // then cancelled with the frame still stale. Giving up there is what
        // made Solve, Export and a slider release do *nothing* while the drag
        // was settling, so the loop follows to whichever load is newest and
        // waits for that one instead. It terminates because a load is only
        // superseded by a newer load — which this then waits on — and every
        // iteration awaits a task that is already cancelled or will finish.
        guard await ensureDecoded(waitForInteractiveDecode: false) != nil else { return nil }
        // An engine handle exists before its first print does. Join the
        // in-flight develop before returning that handle, or a serial RAW
        // update can cancel a frame which has never reached the canvas.
        if let task = developTask {
            let sid = await task.value
            finishDevelopTask(task, sessionID: sid, requestedURL: requestedURL)
            if cameraBrightnessNeedsMatch, selection == requestedURL, sid != nil, !Task.isCancelled {
                return await ensureDeveloped(clock: clock, joiningInteractiveDecode: true)
            }
            return sid
        }
        if let sid = serviceSessionID, !cameraBrightnessNeedsMatch { return sid }
        guard let url = selection, let d = decoded else { return nil }
        // The open's clock when there is one (see `openClock`): a develop
        // joining an open in flight continues that path's record.
        let clock = openClock ?? clock
        let task = Task { [weak self] in await self?.develop(url, d, clock: clock) }
        developTask = task
        let sid = await task.value
        finishDevelopTask(task, sessionID: sid, requestedURL: requestedURL)
        if cameraBrightnessNeedsMatch, selection == requestedURL, sid != nil, !Task.isCancelled {
            return await ensureDeveloped(clock: clock, joiningInteractiveDecode: true)
        }
        return sid
    }

    private func finishDevelopTask(_ task: Task<String?, Never>, sessionID: String?, requestedURL: URL?) {
        guard developTask == task else { return }
        developTask = nil
        // A UI edit can arrive after openInService queued its final delta but
        // before this await resumes. Forward the latest state once now that
        // the initial render no longer owns the scheduler.
        if let sessionID, sessionID == serviceSessionID, selection == requestedURL,
           !decodeIsStale, !cameraBrightnessNeedsMatch {
            scheduler.request(params)
            if decoded?.rawPreviewEdge == nil, !parameterInteractionActive { scheduleWhiteBalanceWarmup() }
        }
    }

    /// Ask for the print of the frame on screen.
    ///
    /// Two cases, and the difference between them is the shape of the open
    /// path: the engine already holds the frame, so the delta goes to the
    /// scheduler; or it does not, and this *is* the request to develop.
    /// Everything that wants a picture rather than a decode comes through
    /// here — a parameter edit, an undo, a paste, an export, a capture.
    func requestPrint() {
        wantsDevelop = true
        // The initial develop owns its first render; it will send the newest
        // parameters (or re-fit) when it finishes. Starting the scheduler here
        // could make its sent stamp describe a different texture.
        guard developTask == nil else { return }
        if serviceSessionID != nil, !cameraBrightnessNeedsMatch, !decodeIsStale {
            if fullPending { client.cancelBackgroundRender() }
            scheduler.request(params)
        } else {
            // Never send an unresolved Match Original value through the
            // scheduler merely because the user is still dragging.
            Task { await ensureDeveloped() }
        }
    }

    /// The warm-up gate, not a race (RFC-013 §2.2). Costs nothing once boot has
    /// been paid, and on the path that matters — a frame restored at launch
    /// submitting `open` before `capabilities` has landed — it is the
    /// difference between the user's first frame paying the interpreter start
    /// and it having been paid already.
    ///
    /// **It also settles `diagnostics.engineVersion`, which every disk-cache
    /// key is built from.** That is why the gate is now at the top of `load`
    /// and not only here. `warmUp` publishes the version from a detached task,
    /// so before it lands `engineVersion` is nil and a key is built from the
    /// literal `"unknown"` — a key nothing was ever stored under, and one that
    /// a later *write* would never reuse. Every lookup in that window missed,
    /// and the open silently paid for a decode it had already cached. The
    /// suite saw this as `SessionDisplayCacheTests` failing only when enough
    /// earlier tests had warmed the engine to make `capabilities` return
    /// before the lookup rather than after it.
    private func awaitBoot(_ clock: LoadClock?) async {
        guard let boot = bootTask else { return }
        await boot.value
        bootTask = nil
        clock?.lap("warm-up")
    }

    private func openInService(_ d: DecodedImage, for url: URL, clock: LoadClock) async -> String? {
        let clock = clock
        await awaitBoot(clock)
        if serviceBlocked != nil { status = serviceBlocked!; return nil }
        guard currentDecode(d, for: url), !Task.isCancelled else { return nil }
        // Every entry point, including Solve and Export during open, must
        // obey the same barrier even with a cached fit or matching disabled.
        let independent = rawPreparation?.mayOverlap(
            independent: canShareUnframedRAWInput(d, params: params),
            withinBudget: allowIndependentRAWLooks(d.pixelSize)) == true
        if let preparation = rawPreparation, !independent {
            guard await preparation.waitForDisplay(), currentDecode(d, for: url),
                  !Task.isCancelled else { return nil }
        }
        let fittingCameraBrightness = cameraBrightnessNeedsMatch
        let sharePrimary = fittingCameraBrightness && canShareUnframedRAWInput(d, params: params) &&
            d.lifetime.meterLinear == nil &&
            (independent || d.rawPreviewEdge != nil || allowIndependentRAWLooks(d.pixelSize))
        if fittingCameraBrightness && !sharePrimary {
            guard await prepareCameraBrightness(for: d, url: url) else { return nil }
            clock.lap("camera-fit")
        }
        // §11.5, before the engine takes the frame on: what this is expected to
        // cost, measured against what is free. A forecast that does not fit is
        // recorded either way, without treating a predicted shortfall as an
        // allocation failure.
        if params.filmImageLongEdge == nil || halfFramePair != nil {
            let edge = halfFramePair == nil ? d.rawPreviewEdge : nil
            noteProjection(pixels: Self.developProjectionPixels(d.pixelSize, rawPreviewEdge: edge), operation: "develop")
        }
        status = T("Developing…", "正在显影…", "正在顯影…")
        // Preserved rather than cleared: Solve sets it around the develop *and*
        // the solve that follows, and clearing it here would open a window in
        // which the button looks ready while the engine is still working.
        let wasBusy = busy
        busy = true
        startClock()
        defer { busy = wasBusy }
        do {
            let r: OpenResponse
            // What the open actually carries. The scheduler is reset to *this*,
            // not to the sidecar after the await: an edit made while the engine
            // was being handed the frame is not on the engine, and recording it
            // as sent is how a paste showed the new film over the old print
            // (RFC-027 §5.1). The `request` at the end of the develop sends it.
            var resolved = sidecar.params
            resolveFilmPresentation(&resolved)
            sidecar.params = resolved
            var opened = sidecar.params
            let openedPreviewEdge: Int
            do {
                // Its own scope, so the 727 MB buffer is gone before the solve
                // and the first render run — at -Onone too, where a value is
                // otherwise kept to the end of the function. The engine keeps
                // nothing of it (`spk_open_device` borrows for the call).
                let device = renderer.device
                let p = sidecar.params, g = sidecar.geometry, pair = halfFramePair
                let inputSize: CGSize?
                if let target = p.filmImageLongEdge, pair == nil {
                    let picture = FilmCanvasInput.pictureSize(d.pixelSize, params: p, geometry: g)
                    let source = p.filmPresentationActive ? picture : d.pixelSize
                    let working = try FilmCanvasInput.workingSize(source: source, crop: picture, longEdge: target)
                    guard Int(working.width * working.height) <= device.maxBufferLength / 16 else {
                        throw FilmCanvasInput.SizeError.limits
                    }
                    inputSize = working
                    noteProjection(pixels: Int(working.width * working.height), operation: "develop")
                } else {
                    inputSize = nil
                }
                // Capture the validated geometry before leaving the actor.
                // Framed, resized, mixed-colour or paired inputs must retain
                // the independent unclipped RAW sample for matching.
                let mayShareMeter = sharePrimary && canShareUnframedRAWInput(d, params: p)
                let linearStarted = Date()
                let frameTask = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let context = independent ? ImageDecoder.makeContext(device: device) : ImageDecoder.context
                    var image = FilmCanvasInput.image(d, params: p, geometry: g)
                    var prepared = p
                    if let pair {
                        let result = try await FilmCanvasInput.exposePair(d, pair: pair, params: p, device: device)
                        image = result.image
                        prepared.sceneLatitude = result.first ?? SceneLatitudeSettings()
                        prepared.pairSceneLatitude = result.second
                    }
                    if let inputSize, d.rawPreviewEdge == nil {
                        image = FilmCanvasInput.resize(image, to: inputSize)
                    }
                    var primary = try ImageDecoder.engineFrame(from: image, device: device, maxEdge: d.rawPreviewEdge, context: context)
                    try Task.checkCancellation()
                    if mayShareMeter, d.lifetime.meterLinear == nil,
                       let sample = try? ImageDecoder.meterFrame(from: primary, device: device, context: context) {
                        d.lifetime.keepMeterLinear(sample)
                    }
                    if p.mixesFilm && (d.isRAW || pair != nil) {
                        var neutral = p
                        neutral.filmColourActive = false
                        var base = FilmCanvasInput.image(d, params: neutral, geometry: g)
                        if let pair {
                            base = try await FilmCanvasInput.exposePair(d, pair: pair, params: neutral, device: device).image
                        }
                        if let inputSize, d.rawPreviewEdge == nil { base = FilmCanvasInput.resize(base, to: inputSize) }
                        let other = try ImageDecoder.engineFrame(from: base, device: device, maxEdge: d.rawPreviewEdge)
                        guard other.width == primary.width, other.height == primary.height else { throw FilmCanvasInput.SizeError.limits }
                        primary.neutralBuffer = other.buffer
                    }
                    try Task.checkCancellation()
                    return (frame: primary, params: prepared)
                }
                let frame = try await withTaskCancellationHandler {
                    try await frameTask.value
                } onCancel: { frameTask.cancel() }
                clock.lap("frame")
                if independent { canvasLog("independent linear materialization \(Int(Date().timeIntervalSince(linearStarted) * 1000)) ms") }
                // Building the linear frame itself suspends. The user's
                // chosen film/meter may have changed after the first fit.
                let matchingAfterFrame = cameraBrightnessNeedsMatch
                guard await prepareCameraBrightness(for: d, url: url) else { return nil }
                if matchingAfterFrame { clock.lap("camera-fit") }
                if pair != nil { sidecar.params.sceneLatitude = frame.params.sceneLatitude; sidecar.params.pairSceneLatitude = frame.params.pairSceneLatitude }
                opened = sidecar.params
                openedPreviewEdge = min(previewLongEdge, d.rawPreviewEdge ?? previewLongEdge)
                let delta = Self.openDelta(sidecar: sidecar, previewLongEdge: openedPreviewEdge)
                afterOpenDeltaForTesting?()
                r = try await client.open(frame.frame, paramsDelta: delta)
            }
            // The client holds one session; open replaces it. The handle follows
            // the session, not the develop, so an open only ever replaces this
            // accounted residency and a rejected develop leaves it intact.
            releaseEngineAccounting()
            engineArenaHandle = diagnostics.arena.registerPinned(bytes: Self.engineArenaEstimateBytes,
                                                                  kind: "engine")
            clock.lap("engine.open")
            sampleMemory("engine.open")
            // `open` echoes the whole block, so the check happens here too:
            // a service can be restarted under a running app.
            if let caps = r.capabilities {
                accept(caps)
                if let why = serviceBlocked { status = why; return nil }
            }
            guard currentDecode(d, for: url), !Task.isCancelled else { return nil }
            serviceReady = true
            serviceSessionID = r.sessionID
            // Before the first render can reach the canvas, so nothing is ever
            // drawn in a space the layer cannot show. §5.1: the space comes
            // from the reply, because an explicit `io.output_color_space` in a
            // delta overrides the convention and this is the only place the
            // app can find out which one it got.
            noteWorkingSpace(r.params["output_color_space"]?.stringValue
                             ?? Self.defaultWorkingSpace)
            let openedGeneration = scheduler.reset(sessionID: r.sessionID, params: opened, previewEdge: openedPreviewEdge)
            serviceGeneration = openedGeneration
            // What the engine's own auto-exposure chose for this frame. The
            // Exp. Comp. slider is an offset from it, so the UI has to know
            // the baseline to show it (HANDOFF §4). `solve(target:"exposure")`
            // measures and reports without touching the session, so it belongs
            // here; the filter pack is `solveNow`'s half, because it is what
            // the Solve pill means.
            if let solved = try? await client.call(.solve, SolveRequest(sessionID: r.sessionID, target: "exposure"), as: SolveResponse.self),
               let ev = solved.solvedParams["exposure_compensation_ev"],
               currentDecode(d, for: url), !Task.isCancelled {
                sidecar.solvedEV = ev
                // And what the *other* three intents would have chosen, from
                // the same sample. Kept for the Tone pill: switching intent is
                // a shoot-layer edit, so the label would otherwise be a film
                // render behind (RFC-015 §3).
                exposureEvByMethod = solved.exposureEvByMethod
                scheduleSave()
            }
            clock.lap("solve")
            let rr = try await client.render(.reprint, RenderRequest(sessionID: r.sessionID))
            clock.lap("reprint")
            canvasLog(clock.summary()
                      + (warmUpMs.map { "  ·  warm_up \(Int($0)) ms" } ?? "")
                      + "  ·  core=\(renderCore ?? "?")"
                      + (backend?.sessionCache.map { "  ·  \($0.summary)" } ?? ""))
            guard currentDecode(d, for: url), !Task.isCancelled,
                  openedGeneration == serviceGeneration else { return nil }
            // The engine opened a particular recipe. An edit or a paste
            // during that open must not briefly publish its older pixels,
            // nor stamp them with the newly requested matching baseline.
            let stillRequested = sidecar.params.delta(from: opened).delta.isEmpty
            if stillRequested, !cameraBrightnessNeedsMatch {
                applyRender(rr, generation: openedGeneration, finishesDevelop: true)
            } else {
                noteRenderOutcome(rr.response, generation: openedGeneration, outcome: "superseded")
            }
            if d.rawPreviewEdge == nil, !cameraBrightnessNeedsMatch, previewLongEdge != openedPreviewEdge { scheduler.setPreviewEdge(previewLongEdge) }
            if !cameraBrightnessNeedsMatch, parameterInteractionActive {
                let viewport = renderer.viewport
                let fit = max(viewport.image.width, viewport.image.height) * viewport.fitScale * viewport.backingScale
                scheduler.setInteraction(true, pixelLongEdge: Double(fit), elapsedMs: lastRenderMs)
            }
            noteOpen(clock, url: url, mode: "develop",
                     pixels: CGSize(width: r.meta.width, height: r.meta.height))
            // What the status line names is the working space and the space on
            // screen. It used to name the *input* space — a third thing again,
            // so the bar read "ProPhoto RGB" under a Display P3 picture
            // (RFC-018 §4.1). `detectedInput` still carries the input space
            // for anyone who asks; it is just no longer presented as either of
            // the two this line is about.
            statusBase = "\(url.lastPathComponent)  ·  \(r.meta.width)×\(r.meta.height)  ·  \(colourSummary)"
            if let b = backend, b.isSlowPath {
                // Loud, because the symptom is otherwise just "slow" and the
                // cause is usually that the engine is not in this checkout.
                stockWarning = T("Rendering on the \(b.label) path, not the GPU core — see HANDOFF-GPU-WIRING.md.", "正在通过 \(b.label) 路径渲染，未使用 GPU 核心。请参阅 HANDOFF-GPU-WIRING.md。", "正在透過 \(b.label) 路徑算繪，未使用 GPU 核心。請參閱 HANDOFF-GPU-WIRING.md。")
            }
            status = renderedStatus(base: statusBase!, reprint: rr.response.reprint, ms: Int(rr.response.elapsedMs))
            // The user may have moved a slider while the film side was running.
            // ensureDeveloped joins this develop and retries when a newer
            // fit is required. No zero-EV provisional delta may escape.
            if !cameraBrightnessNeedsMatch { scheduler.request(sidecar.params) }
            return r.sessionID
        } catch {
            guard !Task.isCancelled, currentDecode(d, for: url) else { return nil }
            noteFailure(error, operation: "develop", frame: url.lastPathComponent,
                        pixels: Int(d.pixelSize.width * d.pixelSize.height))
            // Keep actionable memory guidance in the status line; the raw
            // allocation error is already in the error record.
            if error is FilmCanvasInput.SizeError { status = filmSizeLimitMessage }
            else if EngineMessage.kind(error) != .memory { status = "\(error)" }
            if case EngineClient.ClientError.noResources = error { serviceReady = false }
            return nil
        }
    }

    // MARK: - colour

    /// What the status line says about colour: **one space**, the one the
    /// picture is in and the one the canvas is tagged with.
    ///
    /// It used to read `ProPhoto RGB → Display P3`, and before that it named
    /// the *input* space under a picture in another one (RFC-018 §4.1). Neither
    /// is true now: ColorSync converts the tagged canvas for whatever display
    /// this is, so there is no second space for the app to name — and the user
    /// asked for less of this in the interface rather than more ("there's not
    /// much need to actually explaining that much, right?").
    private func renderedStatus(base: String, reprint: Bool, ms: Int) -> String {
        if reprint { return T("\(base)  ·  reprint \(ms) ms", "\(base) · 重新印相 \(ms) ms", "\(base) · 重新印相 \(ms) ms") }
        return T("\(base)  ·  render \(ms) ms", "\(base) · 渲染 \(ms) ms", "\(base) · 算繪 \(ms) ms")
    }

    private var colourSummary: String { workingSpaceName }

    /// Record the space the engine resolved for this session.
    ///
    /// Nothing is installed and nothing is fetched: the canvas draws this space
    /// and is tagged with it, and the engine's colour numbers are fetched only
    /// when an export or a proof actually needs to convert to a destination
    /// (`ColourManagement`, from `Exporter` and `SoftProof`).
    private func noteWorkingSpace(_ source: String) {
        workingSpaceName = source
        log.info(.engine, "working_space", [.init("space", source)])
    }

    private func applyRender(_ outcome: RenderOutcome, generation: Int, finishesDevelop: Bool = false) {
        rendersLanded += 1
        let r = outcome.response
        guard generation == serviceGeneration else {
            noteRenderOutcome(r, generation: generation, outcome: "superseded")
            canvasLog("applyRender dropped: generation \(generation) != \(serviceGeneration)"); return
        }
        guard let url = selection else { canvasLog("applyRender dropped: no selection"); return }
        guard let d = decoded, currentDecode(d, for: url),
              !cameraBrightnessNeedsMatch, cameraBrightnessReady(for: scheduler.sent) else {
            noteRenderOutcome(r, generation: generation, outcome: "superseded")
            return
        }
        if ImageDecoder.usesRAWDecoder(url),
           decodeResidency.key?.useSystemRAWSharpening != useSystemRAWSharpening ||
           decodeResidency.key?.useSystemRAWLocalContrast != useSystemRAWLocalContrast {
            noteRenderOutcome(r, generation: generation, outcome: "superseded")
            return
        }
        guard let tex = outcome.texture, let w = r.width, let h = r.height else {
            noteRenderOutcome(r, generation: generation, outcome: "no_pixels")
            canvasLog("applyRender dropped: the engine returned no texture"); return
        }
        noteRenderOutcome(r, generation: generation, outcome: "applied")
        clearMemoryRefusal(after: finishesDevelop ? "develop" : "render")
        canvasLog("applyRender uploaded \(w)x\(h)")
        // Before the store takes it: whether this is the frame's first print
        // decides whether it is a memory boundary (§3).
        let firstPrint = renderer.store.print(for: url) == nil
        let sourceSize = decoded?.pixelSize
        let printKey = renderedPrintKey(tier: .live)
        renderer.store.setPrint(
            tex, stamp: Self.printStamp(scheduler.sent), for: url,
            costMs: r.elapsedMs + (openClock?.setupMs ?? 0),
            cacheKey: printKey,
            sourceWidth: sourceSize.map { Int($0.width.rounded()) },
            sourceHeight: sourceSize.map { Int($0.height.rounded()) }
        )
        // The frame's own size, and only when it is known: passing nil leaves
        // whatever the decode established (D4).
        renderer.setLive(tex, logical: filmCanvasLogicalSize(tex, previewEdge: renderedPreviewEdge))
        // This print is at the **preview resolution**. For a frame bigger than
        // that it is interpolated at 100 %, so it is not the finished picture
        // yet — the native render that follows is, and this flag is what says
        // so. It is also what the export harness waits on, which is the other
        // reason it must not clear until the native render lands.
        previewSoft = wantsFullRender
        lastRenderMs = r.elapsedMs
        if let base = statusBase { status = renderedStatus(base: base, reprint: r.reprint, ms: Int(r.elapsedMs)) }
        // The ceremony, if this is the open's first print: the frame comes
        // back as the film that was just developed, and Print reveals it.
        if ceremonyArmed {
            ceremonyArmed = false
            // **Hold the canvas.** The print is in hand — `setLive` above put
            // it there — but this frame is about to arrive as its *film*, and
            // drawing the print for the second or so the scan takes would
            // spoil the moment it exists for. Blank until the film lands.
            if !params.scanFilm && !renderer.reduceMotion() {
                renderer.holdForNegative = true
                requestFilmScan(for: url)
            }
        }
        frameStates[url] = .processed
        sidecar.state = .processed
        scheduleSave()
        updateThumbnail(url, from: tex)
        if requiresCameraBrightnessMatch(params) { requestNativeOriginal(trigger: "idle_delay") }
        scheduleLatitudeRefresh()
        resolvePendingPlacement()
        if firstPrint || finishesDevelop {
            let sample = sampleMemory(firstPrint ? "first_print" : "develop_render")
            if finishesDevelop { settleMemoryProjection("develop", at: sample) }
        }
        // The native render is the next step. A resident one made from
        // *different* parameters is no longer the print on screen, and showing
        // it would be showing a different film; one made from these parameters
        // is still the truth, so an undo — or a slider dragged back to where
        // it started — shows it again instead of re-rendering.
        if !wantsFullRender {
            // Nothing a native render could add: after the crop the frame is
            // no bigger than the preview resolution, so what is on the canvas
            // already is the frame's own pixels.
            fullTask?.cancel(); fullTask = nil
            fullPending = false
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            previewSoft = false
        } else if let resident = renderer.store.fullRender(for: url, stamp: printStamp) {
            fullTask?.cancel(); fullTask = nil
            fullPending = false
            renderer.setFullRender(resident)
            previewSoft = false
        } else {
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            scheduleFullRender()
        }
    }

    /// The app's half of §3 `render`. The engine's record says what a render
    /// cost (`EngineClient.noteRender`); this one says what became of it —
    /// applied, superseded, or dropped because the engine returned no pixels —
    /// and which generation it belonged to.
    ///
    /// `debug`, because it answers a second question ("did the render I am
    /// looking at actually land?"), asked while diagnosing rather than in
    /// general. The `info` record is the one that is always exactly one per
    /// render; a superseded render has no `applied` line beside it, which is
    /// itself the answer.
    private func noteRenderOutcome(_ r: RenderResponse, generation: Int, outcome: String) {
        log.debug(.render, "outcome", [
            .init("outcome", outcome),
            .init("generation", generation),
            .init("service_generation", serviceGeneration),
            .init("renders_landed", rendersLanded),
            .init("tier", r.tier),
            .init("px", (r.width ?? 0) * (r.height ?? 0)),
            .init("ms", r.elapsedMs),
            .init("frame", selection?.lastPathComponent ?? "-"),
        ])
    }

    private func markStale() {
        guard let url = selection, frameStates[url] == .processed else { return }
        // The service will catch up within a reprint; only the *thumbnail*
        // goes stale, and it clears when the next render lands.
        frameStates[url] = .stale
    }

    private func updateThumbnail(_ url: URL, from tex: MTLTexture) {
        // A 640 px edge remains sharp in the 240 pt batch grid on Retina and
        // is still tiny compared with the live print this is derived from.
        let maxEdge = 640
        var edit = sidecar
        let rawKey = decodeResidency.key.flatMap { $0.url == url ? $0 : nil }
        // Cache precisely the recipe that produced the texture, not a newer
        // slider or clipboard request which the scheduler has not rendered.
        edit.params = scheduler.sent
        if let rawKey { edit.decode = rawKey.settings }
        let localContrast = rawKey?.useSystemRAWLocalContrast ?? useSystemRAWLocalContrast
        let sharpening = rawKey?.useSystemRAWSharpening ?? useSystemRAWSharpening
        let ticket = ThumbnailCache.shared.beginRenderedThumbnail(for: url)
        let long = max(tex.width, tex.height)
        let renderer = self.renderer
        let input = TextureBox(tex)
        // The resize is awaited rather than waited on: it used to hold the
        // main thread in `waitUntilCompleted` on every landed print, which is
        // every slider release. Same kernel, same size, same pixels.
        Task { @MainActor in
            guard let tex = input.texture else { return }
            var source: MTLTexture
            if long > maxEdge {
                let scale = Double(maxEdge) / Double(long)
                let w = max(1, Int((Double(tex.width) * scale).rounded()))
                let h = max(1, Int((Double(tex.height) * scale).rounded()))
                guard let small = await renderer.applyResizeAsync(tex, width: w, height: h) else { return }
                source = small
            } else {
                source = tex
            }
            if edit.params.digitalIntermediateActive(filmIsPositive: self.catalog.stock(edit.params.filmStock)?.isPositive ?? false),
               let view = renderer.applyCineonView(to: source) { source = view }
            Session.encodeThumbnail(TextureBox(source), maxEdge: maxEdge, url: url,
                                    edit: edit, ticket: ticket, localContrast: localContrast,
                                    sharpening: sharpening, decoderVersion: rawKey?.decoderVersion)
        }
    }

    /// The CPU half of `updateThumbnail`: readback, scale, store, announce.
    private nonisolated static func encodeThumbnail(_ box: TextureBox, maxEdge: Int, url: URL,
                                                    edit: Sidecar,
                                                    ticket: Int, localContrast: Bool,
                                                    sharpening: Bool, decoderVersion: String?) {
        Task.detached(priority: .utility) {
            guard let cg = box.texture?.makeCGImage() else { return }
            let s = Double(maxEdge) / Double(max(cg.width, cg.height))
            let w = max(1, Int(Double(cg.width) * s)), h = max(1, Int(Double(cg.height) * s))
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: ImageDecoder.displayP3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            if let small = ctx.makeImage() {
                ThumbnailCache.shared.store(small, for: url, edit: edit, ticket: ticket,
                                            useSystemRAWLocalContrast: localContrast, sharpening: sharpening,
                                            decoderVersion: decoderVersion)
            }
            await MainActor.run { NotificationCenter.default.post(name: .thumbnailUpdated, object: url) }
        }
    }

    // MARK: - the retired decode cache

    /// Where the linear-TIFF handoff cache used to live.
    nonisolated static var legacyLinearCache: URL { cacheRoot.appending(path: "linear") }

    /// Delete what the linear-TIFF cache left behind.
    ///
    /// The cache existed because the engine once lived in another process and
    /// took a file. Since RFC-014 it has taken pixels, so every entry was a
    /// file this process wrote only to read back, at 6.4–7.1 s per 45 MP
    /// frame; the frame now goes to the engine straight from the decode, and
    /// nothing reads these files. They were up to 4 GB (a 4 GB LRU, 363 MB an
    /// entry), which is the user's disk, not ours to keep. Off the main
    /// thread, and quiet on failure: a directory that is already gone is the
    /// normal case after the first launch.
    /// Re-read what the store holds. Called by the Settings page on the timer
    /// it already runs; nothing else needs the number.
    func refreshDiskCacheUsage() {
        guard let diskCache else { return }
        Task { [weak self] in
            let bytes = (try? await diskCache.totalBytes()) ?? 0
            await MainActor.run { self?.diskCacheBytes = bytes }
        }
    }

    /// Empty it. Everything here can be remade from the original files, which
    /// is why this needs no confirmation and why the caption says so.
    func clearDiskCacheNow() {
        guard let diskCache else { return }
        ThumbnailCache.shared.clear()
        Task { [weak self] in
            await ThumbnailCache.shared.finishPendingDiskWrites()
            try? await diskCache.clearAll()
            let bytes = (try? await diskCache.totalBytes()) ?? 0
            await MainActor.run { self?.diskCacheBytes = bytes }
        }
    }

    nonisolated static func removeLegacyLinearCache() {
        let dir = legacyLinearCache
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func reloadFilmPresentation() { scheduleReopen() }

    // One bounded reusable RAW workspace per current drag. Never retained
    // across a selection, export settle, or the final native decode.
    @ObservationIgnored private var interactiveRAWDecoder: InteractiveRAWDecoder?
    @ObservationIgnored private var interactiveCameraMatchClient: EngineClient?
    @ObservationIgnored private var whiteBalanceWarmTask: Task<Void, Never>?
    @ObservationIgnored private var whiteBalanceWarmExpiry: Task<Void, Never>?
    @ObservationIgnored private var whiteBalanceWarmToken = UUID()
    @ObservationIgnored private var whiteBalanceWarmStarted = false
    @ObservationIgnored private var whiteBalanceHovering = false
    private(set) var whiteBalancePreviewWarmed = false
    @ObservationIgnored private var interactivePreviewInFlight = false
    private var forceFullInteractiveDecode = false
    private var interactiveDecodeWanted: DecodeSettings?
    private var interactiveDecodeTask: Task<Void, Never>?
    private var interactiveDecodeToken = UUID()

    private func interactiveRAWKey(url: URL, edge: Int, settings: DecodeSettings) -> InteractiveRAWDecoder.Key? {
        guard ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased()),
              FeatureFlags.framePipeline, url.pathExtension.lowercased() != "dng", !settings.lensCorrection,
              let source = CacheKey.verifiedSourceIdentity(for: url) else { return nil }
        return InteractiveRAWDecoder.Key(url: url, edge: edge, lensCorrection: settings.lensCorrection,
                                         sharpening: useSystemRAWSharpening, localContrast: useSystemRAWLocalContrast,
                                         sourceIdentity: source)
    }

    /// Hovering over the temperature/tint controls is an explicit signal that
    /// the user may adjust WB next. Do not pre-decode every selected RAW.
    /// A short delay avoids work just for crossing the rail, a time limit
    /// bounds idle memory, and a frame switch cancels the serial pipeline job.
    func setWhiteBalanceHover(_ hovering: Bool) {
        guard hovering != whiteBalanceHovering else { return }
        whiteBalanceHovering = hovering
        if hovering { scheduleWhiteBalanceWarmup() }
        else if !parameterInteractionActive { discardWhiteBalanceWorkspace() }
    }

    private func scheduleWhiteBalanceWarmup() {
        guard whiteBalanceHovering, !parameterInteractionActive, whiteBalanceWarmTask == nil,
              interactiveRAWDecoder == nil, interactiveDecodeTask == nil else { return }
        let token = UUID()
        whiteBalanceWarmToken = token
        whiteBalanceWarmTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if whiteBalanceWarmToken == token {
                    whiteBalanceWarmTask = nil
                    whiteBalanceWarmStarted = false
                }
            }
            try? await Task.sleep(for: .milliseconds(180))
            // A pending native/background render is more important than
            // speculative work. Wait briefly only while still hovered; a
            // real gesture cancels this queued (not-started) warmup.
            for _ in 0..<20 {
                if Task.isCancelled || !whiteBalanceHovering || parameterInteractionActive { return }
                if !busy && !scheduler.pending && !decodeIsStale && !fullPending { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, whiteBalanceHovering, !parameterInteractionActive,
                  !busy, !scheduler.pending, !decodeIsStale, !fullPending, !batchExportActive,
                  let url = selection, let d = decoded, d.isRAW, d.rawPreviewEdge == nil,
                  let key = interactiveRAWKey(url: url, edge: min(previewLongEdge, 1080), settings: sidecar.decode) else { return }
            whiteBalanceWarmStarted = true
            let reserve = rawReserveBytes
            let decoder = InteractiveRAWDecoder(key: key, device: renderer.device, parallelPreparation: true)
            interactiveRAWDecoder = decoder
            let settings = sidecar.decode
            let generation = decodedGeneration
            if requiresCameraBrightnessMatch(params), interactiveCameraMatchClient == nil {
                interactiveCameraMatchClient = EngineClient(device: renderer.device)
            }
            let fitter = interactiveCameraMatchClient
            // Start the tiny independent matching engine in parallel with
            // the serial RAW workspace. Neither touches the active canvas.
            async let fitReady: Void = warmCameraMatchClient(fitter)
            let prepared: Bool = (try? await pipeline.run(generation: generation) { checkpoint in
                let image = try decoder.decode(settings: settings, reserveBytes: reserve, checkpoint: checkpoint)
                return image.rawPreviewEdge != nil
            }) ?? false
            _ = await fitReady
            guard !Task.isCancelled, whiteBalanceWarmToken == token, selection == url,
                  pipeline.isCurrent(generation), prepared else {
                if whiteBalanceWarmToken == token { discardWhiteBalanceWorkspace() }
                return
            }
            whiteBalancePreviewWarmed = true
            whiteBalanceWarmExpiry?.cancel()
            whiteBalanceWarmExpiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard let self, !Task.isCancelled, whiteBalanceWarmToken == token,
                      !parameterInteractionActive else { return }
                discardWhiteBalanceWorkspace()
            }
        }
    }

    private nonisolated func warmCameraMatchClient(_ fitter: EngineClient?) async {
        if let fitter { try? await fitter.start() }
    }

    private func discardWhiteBalanceWorkspace() {
        whiteBalanceWarmToken = UUID()
        whiteBalanceWarmTask?.cancel()
        whiteBalanceWarmTask = nil
        whiteBalanceWarmStarted = false
        whiteBalanceWarmExpiry?.cancel()
        whiteBalanceWarmExpiry = nil
        whiteBalancePreviewWarmed = false
        interactiveRAWDecoder = nil
        interactiveCameraMatchClient = nil
    }

    private func cancelInFlightInteractivePreview() {
        guard interactivePreviewInFlight else { return }
        loadTask?.cancel()
        developTask?.cancel()
    }

    private var editSnapshot: Sidecar {
        var result = sidecar
        if let wanted = interactiveDecodeWanted { result.decode = wanted }
        return result
    }

    private var needsInteractiveSettlement: Bool {
        interactiveDecodeWanted != nil || interactiveDecodeTask != nil || decoded?.rawPreviewEdge != nil
    }

    private func settleInteractiveDecode() async -> Bool {
        if batchExporting { discardWhiteBalanceWorkspace() }
        guard needsInteractiveSettlement else { return true }
        forceFullInteractiveDecode = true
        cancelInFlightInteractivePreview()
        discardWhiteBalanceWorkspace()
        interactiveDecodeWanted = interactiveDecodeWanted ?? sidecar.decode
        startInteractiveDecode()
        let token = interactiveDecodeToken
        await interactiveDecodeTask?.value
        // A caller joining a failed final decode must see the failure,
        // without launching another decode in ensureDecoded.
        return token == interactiveDecodeToken && !needsInteractiveSettlement &&
            decoded != nil && !decodeIsStale && !Task.isCancelled
    }

    private func cancelInteractiveDecode() {
        if interactiveDecodeTask != nil {
            loadTask?.cancel()
            developTask?.cancel(); developTask = nil
        }
        interactiveDecodeTask?.cancel()
        discardWhiteBalanceWorkspace()
        interactivePreviewInFlight = false
        interactiveDecodeTask = nil
        interactiveDecodeWanted = nil
        forceFullInteractiveDecode = false
        interactiveDecodeToken = UUID()
    }

    private func startInteractiveDecode() {
        guard interactiveDecodeTask == nil, let url = selection else { return }
        reopenTask?.cancel(); reopenTask = nil
        let token = UUID()
        interactiveDecodeToken = token
        interactiveDecodeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if interactiveDecodeToken == token {
                    if !parameterInteractionActive || forceFullInteractiveDecode { discardWhiteBalanceWorkspace() }
                    interactivePreviewInFlight = false
                    interactiveDecodeTask = nil
                    if !parameterInteractionActive { scheduleWhiteBalanceWarmup() }
                }
            }
            // Join an already-running predictive warmup, but never delay
            // real input to wait for the hover debounce.
            if let warm = whiteBalanceWarmTask {
                if whiteBalanceWarmStarted { await warm.value }
                else { discardWhiteBalanceWorkspace() }
            }
            // One decode/develop at a time. Keep its decode settings pinned
            // until completion so buffers and cache keys describe the same
            // image; the numeric UI and persistence expose the newest request.
            while !Task.isCancelled, interactiveDecodeToken == token, selection == url,
                  let target = interactiveDecodeWanted {
                if sidecar.decode != target { invalidateCameraBrightnessRequest() }
                sidecar.decode = target
                // Dragging needs colour feedback, not a retina-sized source.
                // The settled decode always reopens at native quality.
                let previewEdge = parameterInteractionActive && !forceFullInteractiveDecode ? min(previewLongEdge, 1080) : nil
                if let edge = previewEdge, let key = interactiveRAWKey(url: url, edge: edge, settings: target) {
                    if interactiveRAWDecoder?.key != key {
                        interactiveRAWDecoder = InteractiveRAWDecoder(key: key, device: renderer.device, parallelPreparation: true)
                    }
                } else { interactiveRAWDecoder = nil }
                if previewEdge != nil, requiresCameraBrightnessMatch(params) {
                    if interactiveCameraMatchClient == nil {
                        let fitter = EngineClient(device: renderer.device)
                        interactiveCameraMatchClient = fitter
                        Task { try? await fitter.start() }
                    }
                } else { interactiveCameraMatchClient = nil }
                interactivePreviewInFlight = previewEdge != nil
                let adopted = await reopenSelectedFrame(url, rawPreviewEdge: previewEdge)
                guard !Task.isCancelled, interactiveDecodeToken == token, selection == url else { return }
                interactivePreviewInFlight = false
                if previewEdge != nil && (!parameterInteractionActive || forceFullInteractiveDecode) {
                    // A released preview may have been cancelled before
                    // adopting pixels. Always reopen the final RAW anyway.
                    continue
                }
                if interactiveDecodeWanted == target {
                    // A failed draft still owes one native attempt on
                    // release. A failed native attempt is terminal. Never
                    // infer the next tier from a previous resident image.
                    if !adopted, previewEdge != nil { return }
                    interactiveDecodeWanted = nil
                    forceFullInteractiveDecode = false
                    flushSave()
                    if adopted, !parameterInteractionActive { scheduleFullRender() }
                    return
                }
            }
        }
    }

    private func scheduleReopen() {
        restoredPrintTask?.cancel(); restoredPrintTask = nil
        reopenTask?.cancel()
        guard let url = selection else { reopenTask = nil; return }
        // A scheduled reopen is not an active decode yet, but old renders
        // already no longer describe the requested edit.
        decodeIsStale = true
        fullTask?.cancel(); fullTask = nil
        if fullPending { client.cancelBackgroundRender() }
        fullGeneration += 1
        reopenTask = Task {
            defer { if !Task.isCancelled { reopenTask = nil } }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, selection == url else { return }
            await reopenSelectedFrame(url)
        }
    }

    @discardableResult
    private func reopenSelectedFrame(_ url: URL, rawPreviewEdge: Int? = nil) async -> Bool {
        guard !Task.isCancelled, selection == url else { return false }
        loadTask?.cancel()
        // A develop of the *previous* decode is not the develop of this
        // one: it would open the engine on a TIFF that is already
        // superseded. `wantsDevelop` is left alone, so a frame that was
        // never developed is re-decoded and nothing more.
        developTask?.cancel(); developTask = nil
        renderer.store.invalidatePrint(for: url)
        previewSoft = true
        // The four intents' EVs belong to the decode being replaced, so
        // they go with it: the label would otherwise be quoting the old
        // exposure while the new decode is on its way. The develop that
        // follows is what refills them.
        exposureEvByMethod = nil
        // The engine keeps the frame the *previous* decode made, and it
        // has no idea a decode happened after it. Without this, `load`'s
        // tail would find that session already there, decide the frame was
        // developed, and reprint from the old decode — a white-balance
        // change that changes nothing the user can see. Dropping the
        // session is what `select` and `unloadSelection` do on a frame change;
        // a re-decode is a frame change as far as the engine is concerned
        // (RFC-015 §1.1).
        scheduler.invalidate()
        releaseEngineAccounting()
        serviceSessionID = nil
        // The native render is made from the engine's frame too, so it
        // would otherwise keep the old white balance. Both copies have to
        // go: the renderer's is the one on screen now, and the store's is
        // the one `applyRender` would find and show again.
        //
        // The store's copy is the subtle one. The slot is stamped with
        // `printStamp`, which is the *film* params — a white balance is a
        // decode setting and does not appear in it, so the resident render
        // still matches its own stamp and the cache serves it back as if
        // it were current, which puts the old colour on screen.
        fullPending = false
        fullTask?.cancel(); fullTask = nil
        client.cancelBackgroundRender()
        fullGeneration += 1
        renderer.dropFullRender()
        renderer.store.dropFullRender()
        cancelNativeOriginal()
        decodedGeneration = 0
        // `decoded` is still the frame the user has just changed *away*
        // from, and it stays there until the new decode lands — the panel
        // reads it (`setWhiteBalance`, `pickNeutral`) and clearing it
        // would blank and refill the white-balance controls on every drag.
        // So the develop is told instead: until the new decode is in hand,
        // a develop would open the engine on the old frame, and `load`'s
        // tail would then keep that session as if it were the new one.
        decodeIsStale = true
        let gen = pipeline.supersede()
        let task = Task { await load(url, generation: gen, requiresDecode: true, rawPreviewEdge: rawPreviewEdge) }
        loadTask = task
        await task.value
        return !task.isCancelled && pipeline.isCurrent(gen) && decodedGeneration == gen &&
            selection == url && !decodeIsStale && decoded != nil &&
            (rawPreviewEdge != nil || decoded?.rawPreviewEdge == nil)
    }

    // MARK: - sidecar

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            flushSave()
        }
    }

    func flushSave() {
        saveTask?.cancel()
        guard let url = selection else { return }
        if pendingInitialCameraCrop == url {
            var initial = Sidecar()
            initial.params = .initial(for: url)
            if sidecar == initial { return }
        }
        try? editSnapshot.save(for: url)
        savedGeometry[url] = sidecar.geometry
    }

    // MARK: - white balance

    /// The camera's own white balance for the frame on screen, or nil until a
    /// decode has landed. Ticking an "As Shot" box means pinning to these, so
    /// with nothing to pin to the boxes are disabled (`WhiteBalanceBoxes`).
    var asShotWhiteBalance: WhiteBalanceBoxes.AsShot? {
        guard let d = decoded, let t = d.asShotTemperature, let tn = d.asShotTint else { return nil }
        return (t, tn)
    }

    /// What the two "As Shot" boxes read right now.
    var whiteBalanceBoxes: WhiteBalanceBoxes {
        WhiteBalanceBoxes(decode, asShot: asShotWhiteBalance)
    }

    func setTempAsShot(_ on: Bool) {
        decode = whiteBalanceBoxes.applying(temp: on, tint: nil, to: decode, asShot: asShotWhiteBalance)
    }

    func setTintAsShot(_ on: Bool) {
        decode = whiteBalanceBoxes.applying(temp: nil, tint: on, to: decode, asShot: asShotWhiteBalance)
    }

    /// Dragging the temperature slider. The axis is no longer the camera's, so
    /// the decode becomes `.custom` at the value shown — and whether the
    /// "As Shot" box then reads ticked is `WhiteBalanceBoxes`' question, not
    /// this one's: dragging onto the camera's own value is the same picture as
    /// `.asShot` and reads the same way.
    func setTemperature(_ kelvin: Double) {
        var d = decode
        d.temperature = kelvin
        d.whiteBalance = .custom
        decode = d
    }

    func setTint(_ tint: Double) {
        var d = decode
        d.tint = tint
        d.whiteBalance = .custom
        decode = d
    }

    func setWhiteBalance(_ mode: DecodeSettings.WhiteBalance) {
        var d = decode
        d.whiteBalance = mode
        if let k = mode.kelvin { d.temperature = k; d.tint = 0 }
        else if mode == .asShot, let dec = decoded, let t = dec.asShotTemperature, let tn = dec.asShotTint { d.temperature = t; d.tint = tn }
        decode = d
    }

    func pickNeutral(at n: CGPoint) {
        guard let url = selection else { return }
        Task {
            guard let dec = await ensureDecoded(), dec.isRAW else { return }
            let localContrast = useSystemRAWLocalContrast
            let result = await Task.detached(priority: .userInitiated) {
                ImageDecoder.neutral(at: n, in: url, useSystemRAWLocalContrast: localContrast)
            }.value
            guard let r = result, selection == url else { return }
            var d = decode
            d.whiteBalance = .custom; d.temperature = r.temperature; d.tint = r.tint
            decode = d
        }
    }

    // MARK: - CanvasHost

    func viewportChanged() {
        viewportSnapshot = renderer.viewport
        // Every re-pivot compensates the viewport, so this funnel is where
        // the mirror catches up: the two cannot disagree while both are read
        // from the renderer at the same moment.
        cropPivot = renderer.cropPivot
        guard renderer.base != nil else { zoomPercent = 0; isFit = true; return }
        zoomPercent = renderer.viewport.zoomPercent
        if croppedLongEdge > 0 {
            // The zoom at which the drawn frame outgrows the preview tier's
            // texture. The trigger is the crossing, not the state: a pan,
            // resize or magnify while already past it must not ask again.
            let pastPreview = wantsFullRender && renderer.viewport.needsDetail(
                frameLongEdge: croppedLongEdge, previewEdge: renderedPreviewEdge)
            if pastPreview && !wasPastPreview {
                scheduleFullRender()
                requestNativeOriginal(trigger: "zoom_past_preview")
            }
            wasPastPreview = pastPreview
        } else {
            wasPastPreview = false
        }
        // While the crop tool is up the view is fitted to the whole
        // photograph rather than to the frame, so its scale is no longer
        // `fitScale` — but it is fitted, and the pill should say so.
        isFit = renderer.viewport.isFit || renderer.editingCrop
    }
    func picked(normalised n: CGPoint) {
        if wbPickerActive { wbPickerActive = false; pickNeutral(at: n) }
        else if curvePickerActive { curvePickerActive = false; addCurvePoint(at: n) }
        else if let id = maskColorPick { maskColorPick = nil; pickMaskColor(id, at: n) }
    }

    /// Sample the print under the cursor into a colour-range component. Read
    /// from the *base* texture — the print before Layer 2 — because that is
    /// what the shader's coverage test compares against.
    private func pickMaskColor(_ component: UUID, at n: CGPoint) {
        guard let base = renderer.base, let rgb = Session.sample(base, at: n),
              var m = selectedMask, let i = m.components.firstIndex(where: { $0.id == component }) else { return }
        m.components[i].color = SIMD3<Double>(Double(rgb.x), Double(rgb.y), Double(rgb.z))
        selectedMask = m
    }
    /// Pick a paper. The one place print stock is chosen, so the fast flip
    /// has one place to hook into.
    ///
    /// The preview is started **before** the parameter is set, and that
    /// ordering is the whole of why it is fast: `EngineClient` is an actor,
    /// so a table lookup queued behind the reprint the setter schedules
    /// would arrive after the thing it was meant to precede.
    /// Whether the chosen film is a reversal (slide) stock — Provia, Velvia,
    /// Ektachrome, Kodachrome.
    ///
    /// A positive is already a viewable image, so the paper stage has nothing
    /// to interpret: the print list greys out and the frame is scanned rather
    /// than printed. The catalogue has carried `type` since it was generated
    /// and nothing read it until now.
    var filmIsPositive: Bool { catalog.stock(params.filmStock)?.isPositive ?? false }
    var effectiveDarkroomRoute: DarkroomRoute { filmIsPositive ? .direct : params.darkroomRoute }

    var filmIsMonochrome: Bool { catalog.stock(params.filmStock)?.isMonochrome ?? false }
    var paperIsMonochrome: Bool { catalog.stock(params.printStock)?.isMonochrome ?? false }

    /// Shared by the rail and the compact film chooser so both apply the
    /// declared paper pairing and slide-film rule in exactly the same way.
    func selectFilmStock(_ stock: String) {
        guard let film = catalog.stock(stock), film.isFilm else { return }
        materialLibrary.recordUse(film.id)
        // Selecting the already-active film isn't an edit. Keep its manually
        // chosen paper and any saved legacy route or polarity state.
        guard StockCatalog.canonicalID(params.filmStock) != film.id else { return }
        let wasPositive = filmIsPositive
        var p = params
        p.filmStock = film.id
        p.applyStockPolarity(wasPositive: wasPositive, isPositive: film.isPositive)
        if let paper = catalog.defaultPaper(for: film) { p.printStock = paper.id }
        params = p
        applyFilmStageRule()
    }

    /// RFC-028: whether this frame renders as a Digital Intermediate.
    var digitalIntermediateActive: Bool {
        params.digitalIntermediateActive(filmIsPositive: filmIsPositive)
    }

    /// Choose the Digital Intermediate in the print list. Like "No Print
    /// Profile" it leaves the paper where it was, so choosing a paper again
    /// comes back to it.
    func selectDigitalIntermediate() {
        guard !filmIsPositive else { return }
        materialLibrary.recordUse(MaterialBrowserChoice.diID)
        var p = params
        p.darkroomRoute = .cineon
        params = p
    }

    /// Settings ▸ Rendering: the DI's optional blue-sector compensation. An
    /// app setting (`FilmParams.diBlueCompensation`), so the open frame is
    /// pushed and reprinted here; every other frame reads it at open.
    var diBlueCompensation: Bool {
        get { FilmParams.diBlueCompensation }
        set {
            guard newValue != FilmParams.diBlueCompensation else { return }
            UserDefaults.standard.set(newValue, forKey: FilmParams.diBlueCompensationKey)
            diBlueCompensationRevision += 1
            guard digitalIntermediateActive, let sid = serviceSessionID, selection != nil else { return }
            Task { [weak self] in
                guard let self else { return }
                _ = try? await self.client.call(.setParams,
                    SetParamsRequest(sessionID: sid,
                                     paramsDelta: ["digital_intermediate_blue_compensation": .bool(newValue)]),
                    as: SetParamsResponse.self)
                guard self.serviceSessionID == sid, self.selection != nil else { return }
                if let rr = try? await self.client.render(.reprint, RenderRequest(sessionID: sid)) {
                    self.applyRender(rr, generation: self.serviceGeneration)
                }
            }
        }
    }
    /// Observation hook for the Settings toggle; the value lives in defaults.
    private(set) var diBlueCompensationRevision = 0

    func selectDigitalScan() {
        guard !filmIsPositive else { return }
        materialLibrary.recordUse(MaterialBrowserChoice.digitalScanID)
        var p = params
        p.darkroomRoute = .digital
        params = p
    }

    func selectScanFilm() {
        guard !filmIsPositive else { return }
        materialLibrary.recordUse(MaterialBrowserChoice.scanID)
        var p = params
        p.darkroomRoute = .direct
        params = p
    }

    func selectPrintStock(_ stock: String) {
        // The one gate. `PrintProfileSection` greys the rows so the interface
        // says why, but the rule lives here so that a menu item, a sidecar or
        // a future caller cannot route around it.
        guard !filmIsPositive else { return }
        materialLibrary.recordUse(stock)
        if !params.scansDigitally, fastStockPreview, printLUTStocks[stock] != nil { startStockPreview(stock) }
        var p = params
        p.printStock = StockCatalog.canonicalID(stock)
        p.darkroomRoute = .paper
        params = p
    }

    /// A reversal is always scanned. This guard is also used for process
    /// edits that don't select a stock, so it must never assign a paper.
    /// Only an explicit new negative selection follows its declared paper.
    func applyFilmStageRule() {
        guard filmIsPositive, !params.scanFilm else { return }
        var p = params; p.scanFilm = true; params = p
    }

    /// The Camera section's Tone pill: which exposure intent the engine meters
    /// with (RFC-015 §2.3).
    ///
    /// A shoot-layer edit, so it re-renders the negative — and the Exp. Comp.
    /// sublabel ("auto +x EV") is a *report* of what the meter chose, so it has
    /// to be the new intent's number the moment the pill moves rather than a
    /// film render later. `retargetSolvedEV` is that, and it is a separate
    /// method because the pill is not the only thing that can change the Tone:
    /// so can a paste, which replaces `params` whole.
    ///
    /// `params`' setter is what pushes undo, requests the print and schedules
    /// the save, so this must go through it rather than around it.
    // MARK: - AE Method, Film Exposure, Lens Correction and the physical frame
    //
    // The Camera and Film sections of the 2026-09-17 drawing, wired. Every one
    // of these goes through an **existing** schema field: `auto_exposure`,
    // `auto_exposure_method`, `exposure_compensation_ev`, `film_format_mm` on
    // the engine side, and `CIRAWFilter` on the decode side. No route and no
    // parameter was added for any of it.

    /// The AE Method pill: the four metering intents plus `Custom`, which is
    /// the meter switched off (`AEMethod`).
    var aeMethod: AEMethod {
        get { AEMethod.of(params) }
        set {
            guard newValue != aeMethod else { return }
            var p = params
            p.selectMeter(EditorMeter.manual)
            newValue.apply(to: &p)
            params = p
            retargetSolvedEV()
        }
    }

    func setEditorMeter(_ id: String) {
        var p = params
        p.selectMeter(id)
        params = p
        retargetSolvedEV()
    }

    func clearFilmMeteringAndExposure() {
        guard params.editorMeter != EditorMeter.manual || params.hasExposureOffset else { return }
        var p = params
        p.selectMeter(EditorMeter.manual)
        p.resetExposure()
        params = p
        retargetSolvedEV()
    }

    /// Whether the Lens Correction row can be used at all, and why not.
    ///
    /// The PRD's two rules, in the order it states them: only RAW can be
    /// corrected, and a RAW that does not carry the manufacturer's correction
    /// has nothing to switch — Core Image is already doing the standard thing
    /// from EXIF. Both come back as a greyed row rather than as a control that
    /// looks live and changes nothing.
    var lensCorrectionEnabled: Bool {
        guard let d = decoded else { return false }
        return d.isRAW && d.lensCorrectionSupported
    }

    var lensCorrectionReason: String {
        guard let d = decoded else { return T("Open a frame to correct its lens.",
          "打开图像后即可进行镜头校正。",
          "開啟影像後即可進行鏡頭校正。") }
        if !d.isRAW { return T("Lens correction applies to RAW input only.",
          "镜头校正仅适用于 RAW 图像。",
          "鏡頭校正僅適用於 RAW 影像。") }
        if !d.lensCorrectionSupported {
            return T("This RAW carries no lens correction. Core Image is already applying the standard EXIF correction.",
                     "此 RAW 不包含镜头校正数据。Core Image 已在应用标准 EXIF 校正。",
                     "此 RAW 不含鏡頭校正資料。Core Image 已套用標準 EXIF 校正。")
        }
        return ""
    }

    func setLensCorrection(_ on: Bool) {
        var d = decode
        d.lensCorrection = on
        decode = d
    }

    // MARK: the physical frame

    var filmFrame: FilmFrame { FilmFrame.named(params.filmFrame) }
    var filmSide: FilmSide { FilmSide(rawValue: params.filmSide) ?? .short }

    func setFilmFrame(_ frame: FilmFrame) {
        var p = params
        p.filmFrame = frame.id
        // A preset **shows its own** side length; only Custom keeps the
        // user's. That is the PRD's "shows the actual Side length if
        // non-custom film type is selected".
        if frame.id != FilmFrame.custom.id {
            p.sideLengthMM = frame.side(filmSide)
        } else {
            p.sideLengthMM = Self.customSideLength(p.sideLengthMM, side: filmSide,
                                                   aspect: physicalAspect)
        }
        p.filmFormatMM = derivedFilmFormatMM(side: filmSide, sideLengthMM: p.sideLengthMM)
        params = p
    }

    func setFilmSide(_ side: FilmSide) {
        var p = params
        p.filmSide = side.rawValue
        if p.filmFrame != FilmFrame.custom.id {
            p.sideLengthMM = FilmFrame.named(p.filmFrame).side(side)
        } else {
            p.sideLengthMM = Self.customSideLength(p.sideLengthMM, side: side,
                                                   aspect: physicalAspect)
        }
        p.filmFormatMM = derivedFilmFormatMM(side: side, sideLengthMM: p.sideLengthMM)
        params = p
    }

    /// Side Length, in millimetres. Only Custom may be typed into, which the
    /// view enforces by greying the field; this clamps anyway, because a
    /// number arriving from a pasted sidecar has not been through the view.
    func setSideLengthMM(_ mm: Double) {
        var p = params
        p.filmFrame = FilmFrame.custom.id
        p.sideLengthMM = Self.customSideLength(mm, side: filmSide,
                                               aspect: physicalAspect)
        p.filmFormatMM = Self.filmFormatMM(side: filmSide, sideLengthMM: p.sideLengthMM,
                                           aspect: physicalAspect)
        params = p
    }

    /// Re-derive `film_format_mm` from the frame the user described and the
    /// photograph's own shape. Called whenever either half can have changed:
    /// a decode landing, and a crop while the setting below is on.
    ///
    /// **`beforeOpen` is not an optimisation.** On the open path this runs
    /// between the decode landing and the engine's `open`, and going through
    /// the `params` setter there would `requestPrint()` — which is a develop,
    /// during an open that is contracted to stop at the decode
    /// (`OpenPathTests.testAnOpenStopsAtTheDecode`, which is how this was
    /// found). The value still reaches the engine, because `openDelta` is
    /// built from the sidecar a moment later and now carries it.
    func recomputeFilmFormat(beforeOpen: Bool = false) {
        let sideLength = filmFrame.id == FilmFrame.custom.id
            ? Self.customSideLength(params.sideLengthMM, side: filmSide, aspect: physicalAspect)
            : params.sideLengthMM
        let mm = Self.filmFormatMM(side: filmSide, sideLengthMM: sideLength,
                                   aspect: physicalAspect, cropScale: cropScale)
        guard abs(mm - params.filmFormatMM) > 0.001
                || sideLength != params.sideLengthMM else { return }
        if beforeOpen {
            sidecar.params.sideLengthMM = sideLength
            sidecar.params.filmFormatMM = mm
            scheduleSave()
        } else {
            var p = params
            p.sideLengthMM = sideLength
            p.filmFormatMM = mm
            params = p
        }
    }

    /// Keep a Custom field in the range the engine can actually use. For a
    /// short-side entry the ceiling depends on this photograph's aspect.
    nonisolated static func customSideLengthRange(side: FilmSide,
                                                   aspect: Double) -> ClosedRange<Double> {
        let scale = side == .long ? 1.0 : max(aspect, 1)
        return (4 / scale)...(200 / scale)
    }

    nonisolated static func customSideLength(_ mm: Double, side: FilmSide,
                                              aspect: Double) -> Double {
        let range = customSideLengthRange(side: side, aspect: aspect)
        return (mm.isFinite ? mm : range.lowerBound).clamped(to: range)
    }

    /// long ÷ short of the photograph, as the physical scale sees it.
    ///
    /// **Whether a crop counts is the user's decision** (PRD: "if a crop
    /// happens, user can decide in settings if the effects are
    /// recalculated"), and the default is that it does not. Off is also the
    /// physically true answer: cropping a negative does not make its grain
    /// coarser, it shows you less of the same negative. On means the opposite
    /// statement — that the cropped rectangle *is* the frame, re-mapped — and
    /// it is what someone shooting a 6×17 out of a 3:2 file wants.
    var physicalAspect: Double {
        let (w, h) = physicalFrame
        guard w > 0, h > 0 else { return 3.0 / 2.0 }
        return max(w, h) / min(w, h)
    }

    /// How many times the frame's long edge the crop's long edge is, when the
    /// crop is the frame; 1 when it is not.
    ///
    /// The engine never sees the crop — it develops the whole source and the
    /// crop is cut afterwards — and it derives the pixel pitch from the
    /// **source's** long edge (`pipeline.cpp`, `preprocess.crop_rescale`).
    /// So "the crop is a 36 mm frame" has to be said as "the source is
    /// 36 mm × this": the crop's own pixels at the crop's own pitch. Without
    /// it only the crop's *shape* reached the engine, so a crop to half the
    /// frame at the same ratio changed nothing at all, and a full-height 1:1
    /// out of a 3:2 135 frame — a 24 × 24 mm square of the same negative,
    /// whose grain should not change — came out 1.5× coarser.
    var cropScale: Double {
        guard Session.recalculateEffectsAfterCrop,
              let size = decoded?.pixelSize, size.width > 0, size.height > 0 else { return 1 }
        let (w, h) = physicalFrame
        guard w > 0, h > 0 else { return 1 }
        return max(Double(size.width), Double(size.height)) / max(w, h)
    }

    /// The frame the physical scale is measured on, in pixels: the source,
    /// or the crop when the setting says the crop is the frame. The crop's
    /// size in pixels is the same at any straighten angle.
    private var physicalFrame: (Double, Double) {
        guard let size = decoded?.pixelSize, size.width > 0, size.height > 0 else { return (0, 0) }
        var w = Double(size.width), h = Double(size.height)
        if Session.recalculateEffectsAfterCrop {
            let c = sidecar.geometry.crop
            w *= c.width; h *= c.height
        }
        return (w, h)
    }

    /// `film_format_mm` for this frame, from the user's side and length.
    func derivedFilmFormatMM(side: FilmSide, sideLengthMM: Double) -> Double {
        Self.filmFormatMM(side: side, sideLengthMM: sideLengthMM,
                          aspect: physicalAspect, cropScale: cropScale)
    }

    /// The engine's number, from the user's. It wants the frame's **long
    /// edge**; Side = Short means the length describes the other one, so the
    /// aspect is what closes the gap. `cropScale` carries a crop's physical
    /// frame out to the source's long edge (see `cropScale`).
    ///
    /// Clamped to the service's own 4…200: an extreme aspect with a 56 mm
    /// short side is arithmetic the engine would refuse, and a refused
    /// `set_params` is a render that does not happen rather than a frame that
    /// looks wrong. It is also where the crop-is-the-frame mode stops: a crop
    /// under about a fifth of a 135 frame's long edge asks for more than
    /// 200 mm, and its grain stops growing there.
    nonisolated static func filmFormatMM(side: FilmSide, sideLengthMM: Double,
                                         aspect: Double, cropScale: Double = 1) -> Double {
        let long = side == .long ? sideLengthMM : sideLengthMM * max(aspect, 1)
        return (long * max(cropScale, 1)).clamped(to: 4...200)
    }

    /// "Recalculate film effects after a crop" — `physicalAspect`'s switch,
    /// and a Settings toggle rather than a control on the rail: it is a
    /// statement about what a crop *means* in this app, not a per-frame edit.
    nonisolated static let cropRecalcKey = Session.uiKey + "recalculateEffectsAfterCrop"
    static var recalculateEffectsAfterCrop: Bool {
        get { UserDefaults.standard.bool(forKey: cropRecalcKey) }
        set { UserDefaults.standard.set(newValue, forKey: cropRecalcKey) }
    }

    /// RFC-025's *Decouple effects*: whether the Film section shows a strength
    /// for each effect beside its switch. A view preference, not an edit --
    /// `FilmParams.effects` is on the wire either way, so turning this off
    /// hides the sliders and never changes a picture. Read with `@AppStorage`
    /// under this key where a view has to follow it.
    nonisolated static let decoupleEffectsKey = Session.uiKey + "decoupleEffects"

    func setAutoExposureMethod(_ method: String?) {
        guard method != params.autoExposureMethod else { return }
        var p = params
        p.autoExposureMethod = method
        params = p
        retargetSolvedEV()
    }

    /// Put the EV the meter *would* report for the current Tone under the Exp.
    /// Comp. sublabel, from the map the last develop's `solve` left behind —
    /// which is why `solve` reports all four intents at once.
    ///
    /// Called by everything that changes the Tone: the pill above and
    /// `pasteSettings`, whose clip carries one. A method the map does not carry
    /// — a legacy sidecar's `nil`, or a frame that has never been developed —
    /// leaves the label alone for the develop to fill in.
    ///
    /// Undo needs no equivalent: it restores the whole `Sidecar`, `solvedEV`
    /// included, so the label comes back with the parameters that produced it.
    private func retargetSolvedEV() {
        guard let ev = sidecar.params.autoExposureMethod.flatMap({ exposureEvByMethod?[$0] })
        else { return }
        sidecar.solvedEV = ev
        scheduleSave()
    }

    private func startStockPreview(_ stock: String) {
        guard let url = selection, serviceSessionID != nil else { return }
        let landed = rendersLanded
        Task { [weak self, client] in
            guard let outcome = try? await client.previewStockLUT(stock, tier: "live"),
                  let texture = outcome.texture else { return }
            await MainActor.run {
                guard let self, self.selection == url, self.rendersLanded == landed,
                      self.params.printStock == stock, !self.params.scanFilm,
                      !self.params.digitalIntermediate, !self.params.scansDigitally else { return }
                // Not `store.setPrint`: this is not the print, and caching it
                // as one would hand it back on the next frame switch as
                // though the pipeline had produced it. It goes on the canvas
                // and is replaced by the render that is already on its way.
                self.renderer.setLive(texture)
                self.previewSoft = true
                let ms = String(format: "%.1f", outcome.meta.applyMs)
                self.status = T("\(stock) from the baked print LUT in \(ms) ms — no glare, and not your print grade; the real print is rendering.", "已用预计算的印相 LUT 为 \(stock) 生成快速预览（\(ms) ms），未应用耀光与印相调色。正在渲染完整印相。", "已用預先計算的印相 LUT 為 \(stock) 產生快速預覽（\(ms) ms），未套用耀光與印相調色。正在算繪完整印相。")
            }
        }
    }

    func geometryChanged(_ g: Geometry) { geometry = g }
    func straightenPreview(_ line: StraightenLine?) { straightenPreview = line }
    func stepFrame(_ delta: Int) { selectRelative(delta) }
    var canMatchCameraBrightness: Bool {
        guard let selection, ImageDecoder.rawExtensions.contains(selection.pathExtension.lowercased()) else {
            return false
        }
        return halfFramePair == nil && !digitalIntermediateActive
    }

    private func canShareUnframedRAWInput(_ d: DecodedImage, params p: FilmParams) -> Bool {
        d.isRAW && d.sourceURL.pathExtension.lowercased() != "dng" &&
            decodeResidency.key?.settings.lensCorrection == false &&
            halfFramePair == nil && p.rendersFilmColour && !p.mixesFilm &&
            !p.filmPresentationActive && p.filmImageLongEdge == nil
    }

    private var rawReserveBytes: UInt64 {
        UInt64(diagnostics.memoryReserveMegabytes) * 1_000_000
    }

    private func allowIndependentRAWLooks(_ size: CGSize) -> Bool {
        RAWPreparation.allowsParallel(size: size, freeBytes: MemorySampler.freeBytes(), reserveBytes: rawReserveBytes)
    }

    private func requiresCameraBrightnessMatch(_ p: FilmParams) -> Bool {
        guard let url = selection, ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased()),
              halfFramePair == nil, p.rendersFilmColour, p.cameraTone.matchesCameraBrightness == true else { return false }
        return !p.digitalIntermediateActive(filmIsPositive: catalog.stock(p.filmStock)?.isPositive ?? false)
    }

    private func cameraBrightnessReady(for p: FilmParams) -> Bool {
        guard requiresCameraBrightnessMatch(p) else { return true }
        guard !decodeIsStale, let key = decodeResidency.key, key.url == selection,
              key.settings == sidecar.decode, let d = decoded else { return false }
        return !p.cameraTone.needsCameraBrightnessMatch &&
            p.cameraTone.matchedCameraDecode == key.cameraMatchStamp(rawPreviewEdge: d.rawPreviewEdge)
    }

    private var cameraBrightnessNeedsMatch: Bool { !cameraBrightnessReady(for: params) }

    @ObservationIgnored private var cameraBrightnessPreviewSeed: (generation: Int, exposure: Double)?
    private var cameraBrightnessRequest = UUID()
    private var cameraBrightnessFailure: (url: URL, reason: String)?

    private func invalidateCameraBrightnessRequest() {
        cameraBrightnessRequest = UUID()
        cameraBrightnessFailure = nil
    }

    /// Only changes to the established automatic metering context refit the
    /// automatic baseline. Manual creative tone/exposure offsets remain edits.
    private func cameraMatchContextChanged(from old: FilmParams, to new: FilmParams) -> Bool {
        old.editorMeter != new.editorMeter || old.filmStock != new.filmStock ||
            old.printStock != new.printStock || old.scanFilm != new.scanFilm ||
            old.darkroomRoute != new.darkroomRoute
    }

    private func currentDecode(_ d: DecodedImage, for url: URL) -> Bool {
        guard selection == url, !decodeIsStale, let key = decodeResidency.key,
              key.url == url, key.settings == sidecar.decode,
              decoded?.lifetime === d.lifetime else { return false }
        if let wanted = interactiveDecodeWanted {
            let requested = DecodeKey(url: url, settings: wanted).cameraMatchSettings
            if key.cameraMatchSettings != requested {
                // The serial loop already coalesces pending WB ticks. A
                // completed preview of the current in-flight decode is useful
                // during the drag, even when another tick is queued. It must
                // still carry that exact decode's own valid camera fit.
                // A lens change is not a WB tick; release/export is strict.
                guard parameterInteractionActive, !forceFullInteractiveDecode,
                      d.rawPreviewEdge != nil,
                      key.cameraMatchSettings.lensCorrection == requested.lensCorrection else { return false }
            }
        }
        // After release the preview-tier RAW no longer represents the
        // requested settled frame. Holding the last valid print until the
        // full-tier fit prevents a late low-quality brightness flash.
        return d.rawPreviewEdge == nil || (parameterInteractionActive && !forceFullInteractiveDecode)
    }

    private func prepareCameraBrightness(for d: DecodedImage, url: URL) async -> Bool {
        while currentDecode(d, for: url), !Task.isCancelled, cameraBrightnessNeedsMatch {
            // A fit always consumes the display reference, including
            // when the film or meter changed during a parallel open.
            guard let preparation = rawPreparation, await preparation.waitForDisplay(),
                  currentDecode(d, for: url), !Task.isCancelled else { return false }
            // A replaced fit request is not a failed fit. Retry the latest
            // metering context on these pixels; a replaced decode exits.
            await resolveCameraBrightness(for: d, url: url)
        }
        return currentDecode(d, for: url) && !Task.isCancelled
    }
    var cameraBrightnessMessage: String {
        guard canMatchCameraBrightness, params.cameraTone.matchesCameraBrightness == true else { return "" }
        if cameraBrightnessNeedsMatch {
            return T("Matching…", "正在匹配…", "正在比對…")
        }
        if let failure = cameraBrightnessFailure, failure.url == selection { return failure.reason }
        if params.cameraTone.matchedCameraExposure == nil {
            return T("Could not match the original.", "无法匹配原图亮度。", "無法比對原圖亮度。")
        }
        return ""
    }

    func setCameraBrightnessMatching(_ enabled: Bool) {
        guard canMatchCameraBrightness, (params.cameraTone.matchesCameraBrightness == true) != enabled else { return }
        cameraBrightnessRequest = UUID()
        cameraBrightnessFailure = nil
        var updated = params
        updated.cameraTone.setCameraBrightnessMatching(enabled)
        params = updated
    }

    private func resolveCameraBrightness(for decoded: DecodedImage, url: URL) async {
        guard currentDecode(decoded, for: url), decoded.isRAW, !Task.isCancelled,
              let key = decodeResidency.key, key.url == url else { return }
        let stamp = key.cameraMatchStamp(rawPreviewEdge: decoded.rawPreviewEdge)
        sidecar.params.cameraTone.invalidateCameraMatch(for: stamp)
        let request = cameraBrightnessRequest
        let delta = CameraBrightnessMatch.renderInputs(for: params)
        let device = renderer.device
        let previewSeed = decoded.rawPreviewEdge != nil && parameterInteractionActive &&
            cameraBrightnessPreviewSeed?.generation == decodedGeneration ? cameraBrightnessPreviewSeed?.exposure : nil
        cameraBrightnessFailure = nil
        let previewClient = decoded.rawPreviewEdge != nil && parameterInteractionActive ? interactiveCameraMatchClient : nil
        let fitTask = Task.detached(priority: .userInitiated) {
            do {
                return Result<CameraBrightnessMatch.Fit, Error>.success(
                    try await CameraBrightnessMatch.exposure(for: decoded, params: delta, device: device,
                                                             previewSeed: previewSeed, previewClient: previewClient))
            } catch {
                return .failure(error)
            }
        }
        let result = await withTaskCancellationHandler {
            await fitTask.value
        } onCancel: {
            fitTask.cancel()
        }
        guard currentDecode(decoded, for: url), cameraBrightnessNeedsMatch,
              cameraBrightnessRequest == request, !Task.isCancelled else { return }
        sidecar.params.cameraTone.matchedCameraDecode = stamp
        switch result {
        case .success(let fit):
            sidecar.params.cameraTone.matchedCameraExposure = fit.exposure
            sidecar.params.cameraTone.matchedCameraHighlightLimited = fit.highlightLimited ? true : nil
            // effectivePrepExposure clamps the sum. Preserve the saved manual offset.
        case .failure(let error):
            let reason: String
            switch error {
            case CameraBrightnessMatch.Failure.reference:
                reason = T("Original image unavailable.", "原图不可用。", "原圖不可用。")
            case CameraBrightnessMatch.Failure.midtones:
                reason = T("Too few midtones in the original.", "原图中可用的中间调太少。", "原圖中可用的中間調太少。")
            case CameraBrightnessMatch.Failure.range:
                reason = T("The match is outside ±3 EV.", "亮度差超出 ±3 EV。", "亮度差超出 ±3 EV。")
            default:
                reason = T("Could not match the original.", "无法匹配原图亮度。", "無法比對原圖亮度。")
            }
            sidecar.params.cameraTone.cameraBrightnessMatchFailed = true
            sidecar.params.cameraTone.matchedCameraHighlightLimited = nil
            cameraBrightnessFailure = (url, reason)
        }
        scheduleSave()
    }

    func rateFrame(_ rating: Int) {
        let targets = selectedFrames.isEmpty ? selection.map { [$0] } ?? [] : selectedFrames
        do {
            for image in targets {
                var marks = photoMarks.marks(for: image)
                marks.rating = rating
                try photoMarks.set(marks, for: image)
            }
        } catch {
            refusal = Refusal(badge: T("Photo marks", "照片标记", "照片標記"),
                              message: error.localizedDescription, kind: .unknown)
        }
    }
    func toggledOriginal(_ on: Bool) {
        if on && (params.filmPresentationActive) { return }
        if on { leaveCropTool() }
        // A person asking for the original now, like Compare: an idle native
        // original still waiting for the canvas to settle is run at once.
        // Retry a skipped native original as well when its decode is already
        // resident. Do not trigger a decode just to prewarm this texture.
        if on, nativeOriginalPendingDelay || (decoded != nil && nativeOriginalKey == nil) {
            requestNativeOriginal(trigger: "original")
        }
        renderer.showOriginal = on
        showingOriginal = on
    }

    /// A click on the picture that was not a drag: print the negative, if that
    /// is what the canvas is holding.
    ///
    /// **防呆: the whole preview is the target.** The bar's Print button appears
    /// for the one moment a frame has ever been a negative, in a bar nobody has
    /// looked at yet, so the picture itself takes the same action — clicking the
    /// frame is the first thing anyone tries. Returns whether it did anything,
    /// which is also what keeps the gesture honest: at every other moment a
    /// click on the canvas is still just a click (`CanvasClicksTests` pins both
    /// halves).
    @discardableResult
    func canvasClicked() -> Bool {
        guard negativePending, renderer.filmScan != nil else { return false }
        printNegative()
        return true
    }

    /// Showing the original and cropping are two different questions about
    /// the frame, and the answers are drawn on top of one another: the crop
    /// handles, the thirds grid and the straighten line all sit over a
    /// picture that is no longer the one being cropped, and the before/after
    /// split's slider runs through the middle of them. The user asked for the
    /// simple resolution rather than a layering rule — "simply quit crop when
    /// show original is enabled" — so this is that, in the one place both
    /// entry points go through.
    ///
    /// It does not restore the crop tool afterwards. Coming back to the crop
    /// is a decision, and a tool that reappears under the pointer because a
    /// comparison ended is a tool nobody asked for.
    private func leaveCropTool() {
        guard tool == .crop else { return }
        tool = .select
    }

    func hovered(normalised n: CGPoint?) {
        guard let n, let base = renderer.base else { hoverValue = nil; return }
        hoverValue = Session.sample(base, at: n)
    }
    func contextMenu() -> NSMenu? {
        let m = NSMenu()
        let fit = m.addItem(withTitle: L(.menuZoomFit), action: #selector(zoomFit), keyEquivalent: "")
        fit.target = self; fit.isEnabled = !zoomLocked
        let hundred = m.addItem(withTitle: L(.menuZoomHundred), action: #selector(zoomHundred), keyEquivalent: "")
        hundred.target = self; hundred.isEnabled = !zoomLocked
        m.addItem(.separator())
        let copy = m.addItem(withTitle: L(.menuCopySettings), action: #selector(copyMenu), keyEquivalent: "")
        copy.target = self; copy.isEnabled = canRequestCopySettings
        let paste = m.addItem(withTitle: L(.menuPasteSettings), action: #selector(pasteMenu), keyEquivalent: "")
        paste.target = self; paste.isEnabled = canPasteSettings
        let presets = m.addItem(withTitle: EditPresetCopy.menu, action: #selector(editPresetsMenu), keyEquivalent: "")
        presets.target = self; presets.isEnabled = canOpenEditPresets
        m.addItem(.separator())
        m.addItem(withTitle: L(.menuResetCrop), action: #selector(resetCrop), keyEquivalent: "").target = self
        m.addItem(withTitle: L(.menuExport), action: #selector(exportMenu), keyEquivalent: "").target = self
        return m
    }
    @objc private func zoomFit() { zoomToFit() }
    @objc private func zoomHundred() { zoomTo(fraction: 1) }
    @objc private func copyMenu() { requestCopySettings() }
    @objc private func pasteMenu() { pasteSettings() }
    @objc private func editPresetsMenu() { requestEditPresets() }
    @objc private func resetCrop() { geometry = .default }
    @objc private func exportMenu() { if !isLightroomEditing { showExport = true } }

    /// What the engine's auto-exposure solved for this frame. The Exp. Comp.
    /// slider is an offset from it, so the UI has to say what the zero means
    /// (HANDOFF §4). The value comes from `solve(target:"exposure")` after
    /// `open` and is stored in the sidecar.
    var solvedEVLabel: String? {
        guard let ev = sidecar.solvedEV else { return nil }
        return String(format: "auto %+.1f EV", ev)
    }

    func zoomToFit() {
        guard !zoomLocked else { return }
        renderer.viewport.fit(); viewportChanged(); renderer.needsDraw?()
    }
    /// The navigator's click and drag: put the frame's normalised point `n` at
    /// the centre of the canvas, at the current zoom. The one clamp still
    /// applies, so near an edge the view stops at the edge rather than showing
    /// the surround. Nothing to do at fit, where there is nowhere to go.
    func centreView(onNormalised n: CGPoint) {
        guard !zoomLocked else { return }
        var v = renderer.viewport
        guard !v.isFit else { return }
        v.offset = CGPoint(x: v.visibleCentre.x - n.x * v.image.width * v.scale,
                           y: v.visibleCentre.y - n.y * v.image.height * v.scale)
        v.clamp()
        renderer.viewport = v
        viewportChanged(); renderer.needsDraw?()
    }
    func zoomTo(fraction: CGFloat) {
        guard !zoomLocked else { return }
        let v = renderer.viewport
        renderer.viewport.setScale(fraction * v.hundredScale, about: v.visibleCentre)
        viewportChanged(); renderer.needsDraw?()
    }
    func zoomStep(_ dir: Int) {
        guard !zoomLocked else { return }
        let v = renderer.viewport
        renderer.viewport.stepZoom(dir, about: v.visibleCentre)
        viewportChanged(); renderer.needsDraw?()
    }

    /// The Straighten slider's write. A scrub is a stream of writes and the
    /// view must not rescale under it, so this holds the refit until the
    /// end of the gesture — `ScrubSlider.onCommit`, which fires on release
    /// and on a typed value — instead of letting every degree refit the
    /// canvas. Every other angle entry point writes `geometry` directly and
    /// refits at once: the menu, "Straighten to 0°", an undo and the canvas
    /// gestures are all single writes.
    func scrubStraighten(to degrees: Double) {
        renderer.beginRotation()
        geometry = geometry.straightened(to: degrees, in: sourceImageSize)
    }

    /// The end of a Straighten scrub: refit the crop tool's view, once.
    func straightenScrubEnded() { renderer.endRotation() }

    private func addCurvePoint(at n: CGPoint) {
        guard let base = renderer.base, let v = Session.sample(base, at: n) else { return }
        var a = adjustments
        let l = 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
        var c = a.curves[.rgb]
        let x = CGFloat(l)
        c.insert(CGPoint(x: x, y: c.evaluate(x)))
        a.curves[.rgb] = c
        adjustments = a
    }

    /// Read one pixel of an rgba16Unorm texture (shared storage).
    nonisolated static func sample(_ tex: MTLTexture, at n: CGPoint) -> SIMD3<Float>? {
        guard tex.storageMode == .shared || tex.storageMode == .managed else { return nil }
        let x = Int(n.x * CGFloat(tex.width - 1)), y = Int(n.y * CGFloat(tex.height - 1))
        var px = [UInt16](repeating: 0, count: 4)
        tex.getBytes(&px, bytesPerRow: 8, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return SIMD3(Float(px[0]) / 65535, Float(px[1]) / 65535, Float(px[2]) / 65535)
    }

    // MARK: - the native render
    //
    // The model is at the top of the file, next to its state (search for "the
    // preview resolution, and the original image"). What lives here is the
    // machinery the zoom ladder used to own and the two-state model still
    // needs: when to start the native render, and whether this frame is worth
    // one at all.

    /// The Layer 1 parameters a print was made from, as a comparable string.
    /// This is what stamps a native render, so whether a resident texture is
    /// still the truth is a question about *data* rather than about which
    /// callback happened to run last.
    nonisolated static func printStamp(_ p: FilmParams) -> String {
        // ParamValue.description is formatted for display (four significant
        // digits). Distinct exposure/grade values must never share a stamp.
        var wire = CacheKey.encodedConfiguration(p.fullDelta)
        if let framing = p.engineFramingKey { wire += "|framing=" + framing }
        guard let edge = p.filmImageLongEdge else { return wire }
        return "\(wire);filmImageLongEdge=\(edge)"
    }

    /// What the *service* currently holds — not `sidecar.params`, which may
    /// already be a slider ahead of it. The live print on screen was made
    /// from `sent`, so stamping the native render with anything else would
    /// let the two disagree about which film they are showing.
    private var printStamp: String { Session.printStamp(scheduler.sent) }

    /// The long edge of what is actually on screen, in source pixels. A 20 %
    /// crop of a 45 MP frame has a 1651 px long edge, which the preview
    /// resolution may already cover — a native render would spend 360 MB on
    /// detail the crop threw away.
    private var croppedLongEdge: CGFloat {
        if let edge = params.filmImageLongEdge, halfFramePair == nil { return CGFloat(edge) }
        guard let live = renderer.sourceSize, max(live.width, live.height) > 0 else { return sourceLongEdge }
        let out = renderer.geometry.outputSize(for: live)
        return sourceLongEdge * max(out.width, out.height) / max(live.width, live.height)
    }

    /// Whether a frame of this size — after the crop — has anything a native
    /// render would add at this preview resolution. A pure decision, so the
    /// policy is testable without a frame, a session or a GPU.
    nonisolated static func wantsFullRender(frameLongEdge: CGFloat, previewEdge: Int) -> Bool {
        frameLongEdge > CGFloat(previewEdge)
    }

    /// Whether *this* frame has anything a native render would add.
    var renderedPreviewEdge: Int { scheduler.renderedPreviewEdge ?? previewLongEdge }

    private var wantsFullRender: Bool {
        sourceLongEdge > 0 && Session.wantsFullRender(frameLongEdge: croppedLongEdge,
                                                      previewEdge: renderedPreviewEdge)
    }

    /// Ask for the frame at its own resolution, once the edit has settled.
    ///
    /// Called when a print lands (`applyRender`) — the moment the canvas holds
    /// the current parameters at the preview resolution. The debounce is what
    /// keeps a dragged slider from starting one per step; the generation is
    /// what keeps a slow render from landing on a frame or a grade the user
    /// has moved on from.
    private func scheduleFullRender() {
        fullTask?.cancel()
        fullTask = nil
        fullPending = false
        guard !batchExportActive, !parameterInteractionActive, interactiveDecodeWanted == nil, decoded?.rawPreviewEdge == nil else { return }
        // Match the mobile detail policy: retain the developed preview until
        // the displayed image exceeds its pixel budget, with 15% hysteresis.
        // Rendering remains whole-frame so metering and spatial physics agree.
        guard renderer.viewport.needsDetail(frameLongEdge: croppedLongEdge,
                                           previewEdge: renderedPreviewEdge) else { return }
        guard wantsFullRender, let url = selection, let sid = serviceSessionID else { return }
        fullGeneration += 1
        let gen = fullGeneration
        fullTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Session.fullRenderDebounceMs))
            guard let self, !Task.isCancelled, gen == self.fullGeneration else { return }
            await self.renderFullRender(for: url, sessionID: sid, generation: gen)
        }
    }

    /// A batch already requests a native-size print for each file. Keep the
    /// canvas's independent native render from competing with that request.
    private var batchExportActive = false

    func beginBatchExport() {
        if batchExporting { discardWhiteBalanceWorkspace() }
        batchExportActive = true
        fullTask?.cancel()
        fullTask = nil
        if fullPending { client.cancelBackgroundRender() }
        fullPending = false
        fullGeneration += 1
    }

    func endBatchExport() {
        batchExportActive = false
        if wantsFullRender && !renderer.showsFullRender { scheduleFullRender() }
    }

    /// The export's engine result is the same full-tier working-space print
    /// that the canvas would request. Retain it before Layer 2, geometry and
    /// output colour conversion so the canvas keeps its native-resolution
    /// behaviour without asking the engine to produce it twice.
    func adoptBatchExportRender(_ outcome: RenderOutcome, sessionID sid: String) {
        guard batchExportActive, serviceSessionIDForExport == sid, !scheduler.pending,
              let url = selection, let tex = outcome.texture else { return }
        let sourceSize = decoded?.pixelSize
        let key = renderedPrintKey(tier: .full)
        renderer.store.setFullRender(
            tex, stamp: printStamp,
            costMs: outcome.response.elapsedMs + (openClock?.setupMs ?? 0),
            cacheKey: key,
            sourceWidth: sourceSize.map { Int($0.width.rounded()) },
            sourceHeight: sourceSize.map { Int($0.height.rounded()) },
            for: url
        )
        renderer.setFullRender(tex)
        previewSoft = false
    }

    /// Hand a frame's finished print textures to the bounded disk writer.
    /// This runs on leaving a frame; the current frame's live tier stays in
    /// RAM because restoring it would cost more than its warm reprint.
    private func enqueuePrintWriteback(for url: URL) {
        guard let printWriteback else { return }
        let live = renderer.store.printEntry(for: url)
        let full = renderer.store.fullEntry(for: url)
        Task {
            if let live, let key = live.cacheKey {
                await printWriteback.enqueue(StagedPrint(
                    key: key,
                    texture: live.texture,
                    sourceWidth: live.sourceWidth,
                    sourceHeight: live.sourceHeight,
                    costMs: live.costMs
                ))
            }
            if let full, let key = full.cacheKey {
                await printWriteback.enqueue(StagedPrint(
                    key: key,
                    texture: full.texture,
                    sourceWidth: full.sourceWidth,
                    sourceHeight: full.sourceHeight,
                    costMs: full.costMs
                ))
            }
        }
        schedulePrintWriteback()
    }

    /// Drain only when the current frame is settled. New work reschedules
    /// itself; a backlog can never compete with a live edit.
    private func schedulePrintWriteback() {
        printWritebackTask?.cancel()
        guard printWriteback != nil else { return }
        printWritebackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Session.fullRenderDebounceMs))
            guard let self else { return }
            while !Task.isCancelled {
                if !busy && !fullPending && !scheduler.pending {
                    await printWriteback?.drain()
                    if await printWriteback?.isEmpty == true { return }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func renderFullRender(for url: URL, sessionID sid: String, generation gen: Int) async {
        // The transport is single-flight, so this sits in front of the user's
        // next slider release. The rule is the one the ladder used: never
        // start one while an edit is owed a render — wait for the scheduler to
        // go idle and ask again, rather than dropping it.
        guard !batchExportActive, !busy, !scheduler.pending, !cameraBrightnessNeedsMatch, !decodeIsStale,
              selection == url, serviceSessionID == sid, gen == fullGeneration, wantsFullRender else {
            if !batchExportActive, selection == url, serviceSessionID == sid { scheduleFullRender() }
            return
        }
        guard renderer.viewport.needsDetail(frameLongEdge: croppedLongEdge,
                                           previewEdge: renderedPreviewEdge), !parameterInteractionActive else { return }
        fullPending = true
        startClock()
        // Stamped here, before the call, from what the service holds. The
        // guard above has just established that no edit is owed a render, so
        // `sent` is exactly what this reprint will be made from.
        let stamp = printStamp
        // The peak §11.5 is about — 7.6 GB at 45 MP and the largest single
        // allocation the app ever asks for. The frame is already open, so this
        // is the last cheap moment to say so; the crop only ever makes it
        // smaller, which is why the forecast uses the frame's own pixels.
        if let size = decoded?.pixelSize {
            noteProjection(pixels: Int(size.width * size.height), operation: "full")
        }
        canvasLog("full render requested for \(url.lastPathComponent)")
        defer { fullPending = false }
        do {
            let outcome = try await client.render(.reprint,
                RenderRequest(sessionID: sid, tier: "full"), cancellable: true)
            let r = outcome.response
            // A render already committed to the engine outlives a cancelled
            // `fullTask`, and a reopen (a white-balance change) moves neither
            // the generation nor the selection. What it does move is the
            // session: a render made from any session but the one on screen is
            // a different decode, and storing it under a stamp that still
            // matches would serve the old colour on the next edit.
            guard gen == fullGeneration, selection == url, sid == serviceSessionID,
                  !decodeIsStale, !cameraBrightnessNeedsMatch, cameraBrightnessReady(for: scheduler.sent),
                  let tex = outcome.texture, let w = r.width, let h = r.height else { return }
            let sourceSize = decoded?.pixelSize
            let key = renderedPrintKey(tier: .full)
            renderer.store.setFullRender(
                tex, stamp: stamp, costMs: r.elapsedMs + (openClock?.setupMs ?? 0),
                cacheKey: key,
                sourceWidth: sourceSize.map { Int($0.width.rounded()) },
                sourceHeight: sourceSize.map { Int($0.height.rounded()) },
                for: url
            )
            renderer.setFullRender(tex)
            // The canvas is the frame at its own resolution now, which is the
            // whole point: nothing on screen is interpolated any more.
            previewSoft = false
            canvasLog("full render \(w)x\(h) landed in \(Int(r.elapsedMs)) ms")
            clearMemoryRefusal(after: "full_render")
            settleMemoryProjection("full", at: sampleMemory("full_render"))
            if let base = statusBase { status = base }
            schedulePrintWriteback()
        } catch EngineClient.ClientError.cancelled {
            // Asked for, not a failure: an edit, a frame change or a reopen
            // stopped it. The first two land a print that asks again; this
            // covers the edit that turned out to change nothing (a drag back
            // to where it started), which lands no print and would otherwise
            // leave the canvas at preview resolution.
            canvasLog("full render cancelled for \(url.lastPathComponent)")
            if selection == url, serviceSessionID == sid { scheduleFullRender() }
        } catch {
            noteFailure(error, operation: "full_render", frame: url.lastPathComponent)
        }
    }

    // MARK: - editing history, clipboard, service

    /// Snapshot before a mutation, coalesced. A slider drag sets its value
    /// dozens of times and only the state before the drag is worth keeping.
    private var parameterInteractionActive = false

    func parameterInteraction(_ active: Bool) {
        guard active != parameterInteractionActive else { return }
        let viewport = renderer.viewport
        let fitPixels = max(viewport.image.width, viewport.image.height) * viewport.fitScale * viewport.backingScale
        if developTask == nil, !cameraBrightnessNeedsMatch, !decodeIsStale {
            scheduler.setInteraction(active, pixelLongEdge: Double(fitPixels), elapsedMs: lastRenderMs)
        }
        if active {
            fullTask?.cancel(); fullTask = nil
            fullGeneration += 1
            if fullPending { client.cancelBackgroundRender() }
        }
        if active {
            lastUndoAt = .distantPast
            pushUndo()
        }
        parameterInteractionActive = active
        if !active {
            cancelInFlightInteractivePreview()
            discardWhiteBalanceWorkspace()
            lastUndoAt = .distantPast
            if needsInteractiveSettlement {
                interactiveDecodeWanted = interactiveDecodeWanted ?? sidecar.decode
                startInteractiveDecode()
                return // This reopen owns the final fit, print and detail render.
            }
            if cameraBrightnessNeedsMatch { requestPrint() }
            else if !scheduler.pending { scheduleFullRender() }
        }
    }

    func pushUndo(force: Bool = false) {
        guard !parameterInteractionActive else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastUndoAt) > 0.5 else { return }
        lastUndoAt = now
        undoPairs.append(halfFramePair)
        undoStack.append(editSnapshot)
        undoBatchSidecars.append([:])
        if undoStack.count > 60 { undoStack.removeFirst(); undoPairs.removeFirst(); undoBatchSidecars.removeFirst() }
    }

    var canUndo: Bool { !undoStack.isEmpty }

    /// Undo is a deterministic re-render from a snapshot: the params are tiny,
    /// the service never needs to know, and grain is baked into its cached
    /// negative so a reprint is stable (HANDOFF §5).
    func undo() {
        guard !batchExporting, selection != nil, let previous = undoStack.popLast() else { return }
        let priorPair = undoPairs.popLast() ?? nil
        var failures = 0
        for (url, original) in undoBatchSidecars.popLast() ?? [:] {
            do {
                if var original {
                    original.state = .stale
                    try original.save(for: url)
                } else {
                    try Sidecar.removeForPresetUndo(for: url)
                }
                savedGeometry[url] = original?.geometry ?? .default
                renderer.store.setPrint(nil, for: url)
                frameStates[url] = .stale
            } catch {
                failures += 1
                noteFailure(error, operation: "undoPaste", frame: url.lastPathComponent)
            }
        }
        let changedPair = halfFramePair != priorPair
        if changedPair, let pair = priorPair, let url = selection { try? pair.save(to: url); halfFramePair = pair }
        let current = editSnapshot
        cancelInteractiveDecode()
        invalidateCameraBrightnessRequest()
        sidecar = previous
        renderer.layer2 = previous.adjustments.uniforms
        renderer.legacyGradeActive = usesLegacyGrade
        renderer.setCurves(previous.adjustments.curves)
        renderer.geometry = params.filmPresentationActive ? .default : previous.geometry
        selectedMaskID = previous.masks.first { $0.id == selectedMaskID }?.id ?? previous.masks.last?.id
        syncMasks()
#if SILVERPHASE_FILM_DAMAGE_LAB
        if previous.params.filmDamage != current.params.filmDamage { renderer.needsDraw?() }
#endif
        if current.decode != previous.decode || changedPair || current.params.filmImageLongEdge != previous.params.filmImageLongEdge ||
            (previous.params.filmImageLongEdge != nil &&
             (current.geometry.crop.width != previous.geometry.crop.width ||
              current.geometry.crop.height != previous.geometry.crop.height)) ||
            current.params.rendersFilmColour != previous.params.rendersFilmColour || current.params.mixesFilm != previous.params.mixesFilm ||
            current.params.filmEdge.effective != previous.params.filmEdge.effective || current.params.filmEdge.format != previous.params.filmEdge.format || current.params.filmPresentationActive != previous.params.filmPresentationActive || ((previous.params.filmPresentationActive) && current.geometry != previous.geometry) {
            previewSoft = true
            scheduleReopen()
        } else {
            requestPrint()
        }
        markStale()
        scheduleSave()
        lastUndoAt = .distantPast
        status = failures == 0 ? T("Undo — \(undoStack.count) steps left.", "已撤销 · 还可撤销 \(undoStack.count) 步。", "已復原 · 還可復原 \(undoStack.count) 步。") :
            T("Could not undo changes to \(failures) photos", "\(failures) 张照片未能撤销", "無法復原 \(failures) 張照片的變更")
    }

    var canRequestCopySettings: Bool { selection != nil && selectedFrames.count <= 1 && !batchExporting && copySettingsRequest == nil }
    var canCopySettings: Bool { selection != nil && selectedFrames.count <= 1 && !clipboardItems.intersection(ClipboardItem.offered).isEmpty && !batchExporting }

    func requestCopySettings() {
        guard canRequestCopySettings, let url = selection else { return }
        copySettingsRequest = makeSettingsCopyRequest(for: url)
    }

    private func makeSettingsCopyRequest(for url: URL, readCropSize: Bool = true) -> SettingsCopyRequest {
        SettingsCopyRequest(settings: sidecar, sourceName: url.lastPathComponent, items: clipboardItems,
                            sourceSize: readCropSize ? clipboardSize(for: url) : nil,
                            supportsCameraMatch: canMatchCameraBrightness,
                            isPair: url.pathExtension.lowercased() == HalfFramePair.fileExtension)
    }

    private func clipboardSize(for url: URL) -> CGSize? {
        guard url.pathExtension.lowercased() != HalfFramePair.fileExtension else { return nil }
        if let decoded, decoded.sourceURL == url { return decoded.pixelSize }
        return ImageDecoder.clipboardSourceSize(url)
    }

    func confirmCopySettings(requestID: UUID, groups: Set<ClipboardGroup>) {
        confirmCopySettings(requestID: requestID, items: Set(groups.flatMap(\.items)))
    }

    func confirmCopySettings(requestID: UUID, items: Set<ClipboardItem>) {
        guard !batchExporting, let request = copySettingsRequest, request.id == requestID else { return }
        let selected = items.intersection(request.offered)
        guard !selected.isEmpty else { return }
        clipboardItems = selected.union(clipboardItems.subtracting(request.offered))
        let clip = SettingsClip(items: selected, settings: request.settings,
                                sourceName: request.sourceName, sourceSize: request.sourceSize)
        clipboard = clip
        let count = clip.displayedGroups.count
        status = T("Copied \(count) groups from \(request.sourceName).", "已从 \(request.sourceName) 复制 \(count) 组设置。", "已從 \(request.sourceName) 拷貝 \(count) 組設定。")
        copySettingsRequest = nil
    }

    var canPasteSettings: Bool { clipboard != nil && !pasteTargets.isEmpty && !batchExporting && copySettingsRequest == nil }

    /// Where a paste goes: every picked frame, which always includes the one
    /// on the canvas (`togglePick`), or that frame alone.
    var pasteTargets: [URL] {
        let picked = selectedFrames
        if !picked.isEmpty { return picked }
        return selection.map { [$0] } ?? []
    }

    /// Take the ticked groups from the frame on the canvas (RFC-027 §3).
    func copySettings() {
        guard canCopySettings, let url = selection else { return }
        let request = makeSettingsCopyRequest(for: url, readCropSize: clipboardItems.contains(.cropRatio))
        guard !request.items.isEmpty else { return }
        let clip = SettingsClip(items: request.items, settings: request.settings,
                                sourceName: request.sourceName, sourceSize: request.sourceSize)
        clipboard = clip
        let count = clip.displayedGroups.count
        let total = ClipboardGroup.topLevel.count
        status = T("Copied \(count) of \(total) groups from \(url.lastPathComponent).", "已从 \(url.lastPathComponent) 复制 \(count)/\(total) 组设置。", "已從 \(url.lastPathComponent) 拷貝 \(count)/\(total) 組設定。")
    }

    var canOpenEditPresets: Bool { !pasteTargets.isEmpty && !batchExporting && copySettingsRequest == nil }

    func requestEditPresets() {
        guard canOpenEditPresets else { return }
        parameterInteraction(false)
        let targets = Set(pasteTargets)
        let source = selection.flatMap { url in
            targets.count == 1 && targets.contains(url) && halfFramePair == nil ? url : nil
        }
        editPresetRequest = EditPresetRequest(targets: targets, source: source)
    }

    func captureEditPreset(for url: URL?) -> [String: Data]? {
        guard let url, selection == url, halfFramePair == nil else { return nil }
        return SettingsClip.capturePreset(makeSettingsCopyRequest(for: url))
    }

    func pasteSettings() {
        guard canPasteSettings, let clip = clipboard else { return }
        _ = applyEditClip(clip, to: Set(pasteTargets))
    }

    func applyPreset(_ preset: EditPreset, to targets: Set<URL>) -> EditPresetResult {
        guard let clip = SettingsClip(preset: preset) else { return EditPresetResult() }
        return applyEditClip(clip, to: targets)
    }

    private func applyEditClip(_ clip: SettingsClip, to targets: Set<URL>) -> EditPresetResult {
        guard !batchExporting, !targets.isEmpty else { return EditPresetResult() }
        parameterInteraction(false)
        let open = selection
        var result = EditPresetResult()
        var originals: [URL: Sidecar?] = [:]
        var placements = SettingsClip.PastePlacements(clip: clip)
        for url in targets.sorted(by: { $0.path < $1.path }) where url != open {
            let original = Sidecar.load(for: url)
            var current = original ?? Sidecar()
            if original == nil { current.params = .initial(for: url) }
            if clip.applicableItems(to: current, supportsCameraMatch: ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased())) != clip.items {
                result.skipped += 1
            }
            do {
                if try pasteOffline(clip, to: url, original: original, placements: &placements) {
                    result.changed += 1
                    originals[url] = .some(original)
                }
            } catch {
                result.failed += 1
                noteFailure(error, operation: "paste", frame: url.lastPathComponent)
            }
        }
        var liveChanged = false
        if let open, targets.contains(open) {
            if clip.applicableItems(to: sidecar, supportsCameraMatch: ImageDecoder.rawExtensions.contains(open.pathExtension.lowercased())) != clip.items {
                result.skipped += 1
            }
            liveChanged = pasteLive(clip, placements: &placements)
            if liveChanged { result.changed += 1 }
        }
        if !originals.isEmpty {
            if !liveChanged { pushUndo(force: true) }
            if !undoBatchSidecars.isEmpty { undoBatchSidecars[undoBatchSidecars.count - 1] = originals }
        }
        status = [result.title, result.detail].filter { !$0.isEmpty }.joined(separator: " · ")
        return result
    }

    /// The paste on the frame on the canvas: one undo step, then each side
    /// effect the individual setters would have had.
    @discardableResult
    private func pasteLive(_ clip: SettingsClip, placements: inout SettingsClip.PastePlacements) -> Bool {
        let previous = sidecar
        let size = clip.cropRatio != nil ? selection.flatMap { clipboardSize(for: $0) } : nil
        var next = pastedSidecar(clip, to: previous, sourceSize: size, url: selection)
        placements.update(&next, previous: previous, items: clip.items)
        guard next != previous else { return false }
        // A paste is an explicit command even inside the slider coalescing window.
        pushUndo(force: true)
#if SILVERPHASE_FILM_DAMAGE_LAB
        if next.params.filmDamage != previous.params.filmDamage {
            var withoutDamage = next
            withoutDamage.params.filmDamage = previous.params.filmDamage
            if withoutDamage == previous {
                // Film damage overlays the canvas; nothing changed in the native print.
                sidecar = next
                renderer.needsDraw?()
                scheduleSave()
                return true
            }
        }
#endif
        let cropChanged = next.geometry != previous.geometry
        let resized = next.params.filmImageLongEdge != nil &&
            (next.geometry.crop.width != previous.geometry.crop.width ||
             next.geometry.crop.height != previous.geometry.crop.height)
        let mustReopen = next.decode != previous.decode || resized ||
            next.params.filmPresentationActive != previous.params.filmPresentationActive ||
            next.params.rendersFilmColour != previous.params.rendersFilmColour || next.params.mixesFilm != previous.params.mixesFilm ||
            next.params.filmEdge.effective != previous.params.filmEdge.effective ||
            next.params.filmEdge.format != previous.params.filmEdge.format ||
            next.params.engineFramingKey != previous.params.engineFramingKey
        if next.decode != previous.decode || cameraMatchContextChanged(from: previous.params, to: next.params) ||
            next.params.cameraTone.matchedCameraDecode != previous.params.cameraTone.matchedCameraDecode {
            invalidateCameraBrightnessRequest()
        }
        sidecar = next
        renderer.geometry = params.filmPresentationActive ? .default : next.geometry
        if clip.items.contains(.filmFormat) || (cropChanged && Self.recalculateEffectsAfterCrop) {
            recomputeFilmFormat(beforeOpen: true)
        }
        if clip.items.contains(.filmMetering) { retargetSolvedEV() }
        if clip.items.contains(.masks) {
            selectedMaskID = sidecar.masks.first?.id
            syncMasks()
        }
        if mustReopen {
            previewSoft = true
            scheduleReopen()
        } else {
            requestPrint()
        }
        markStale()
        scheduleSave()
        // A developed frame can fit at once; one that is not yet will when its
        // first render lands (`applyRender`).
        resolvePendingPlacement()
        return true
    }

    /// The Fit that completes a pasted Scene Placement (`resolvePendingPlacement`).
    ///
    /// Written straight to the sidecar with **no undo step**: it is the second
    /// half of the paste, not an edit of its own. The undo snapshot the paste
    /// pushed has the flag clear, so ⌘Z goes back past both halves at once and
    /// can never land on a state that fits again.
    func finishPastedPlacement(_ placement: SceneLatitudeSettings) {
        sidecar.params.sceneLatitude = placement
        sidecar.placementNeedsFit = false
        requestPrint()
        markStale()
        scheduleSave()
    }

    /// The paste on a frame that is not on the canvas: written to its sidecar
    /// now, rendered when it is next opened. Its resident print is the old
    /// look and `select` would show it first, so it goes (PRD R2).
    private func pasteOffline(_ clip: SettingsClip, to url: URL, original: Sidecar?, placements: inout SettingsClip.PastePlacements) throws -> Bool {
        let size = clip.cropRatio != nil ? clipboardSize(for: url) : nil
        var current = Sidecar()
        current.params = .initial(for: url)
        if let original { current = original }
        else if size != nil, let seed = ImageDecoder.initialHasselbladGeometry(url) { current.geometry = seed }
        var next = pastedSidecar(clip, to: current, sourceSize: size, url: url)
        placements.update(&next, previous: current, items: clip.items)
        guard next != current else { return false }
        next.state = .stale
        try next.save(for: url)
        savedGeometry[url] = next.geometry
        renderer.store.setPrint(nil, for: url)
        frameStates[url] = .stale
        return true
    }

    private func pastedSidecar(_ clip: SettingsClip, to target: Sidecar, sourceSize: CGSize?, url: URL?) -> Sidecar {
        let supportsCameraMatch = url.map { ImageDecoder.rawExtensions.contains($0.pathExtension.lowercased()) } ?? false
        let next = clip.applied(to: target, targetSize: sourceSize, supportsCameraMatch: supportsCameraMatch)
        if next.geometry != target.geometry, let sourceSize,
           !fitsFilmImageSize(next.params, geometry: next.geometry, source: sourceSize) {
            // Skip an oversized crop without discarding other selected settings.
            return clip.applied(to: target, supportsCameraMatch: supportsCameraMatch)
        }
        return next
    }

    // MARK: - solve, and looking at the original

    /// Solve needs the engine, a frame, and nothing already in flight. It does
    /// **not** need the frame to be in the engine yet: on a frame that is
    /// still only decoded, pressing it *is* the develop, and the solve lands
    /// on top of the session that develop made.
    var canSolve: Bool {
        serviceReady && serviceBlocked == nil && selection != nil && !busy
    }

    /// Ask the engine to solve this frame: auto-exposure **and** the enlarger
    /// filter pack for the paper that is selected.
    ///
    /// The develop already ran `solve(target: "exposure")`, which measures and
    /// reports the baseline the Exp. Comp. slider is an offset from. This is
    /// `target: "both"` — the same measurement plus the filter pack — and it is
    /// a button rather than something that happens on open because it is the
    /// user saying "print this frame".
    ///
    /// The Y/M filter shifts are offsets from the solved neutrals, so they go
    /// back to zero here — leaving a shift on top of a freshly solved pack
    /// means "solve" would visibly not solve.
    func solveNow() {
        guard serviceReady, selection != nil else {
            status = T("The render service is not running.", "渲染服务未运行。", "算繪服務未執行。"); return
        }
        guard !busy else { return }
        wantsDevelop = true
        busy = true
        startClock()
        status = T("Solving…", "正在计算配光…", "正在計算配光…")
        Task {
            defer { busy = false }
            do {
                // On a frame that is still only decoded, Solve is also the
                // develop — and the session it returns is the one to solve.
                guard let sid = await ensureDeveloped(), serviceSessionID == sid else { return }
                try await solveFilterPack(sessionID: sid)
                guard serviceSessionID == sid else { return }
                let rr = try await client.render(.reprint, RenderRequest(sessionID: sid))
                guard serviceSessionID == sid else { return }
                applyRender(rr, generation: serviceGeneration)
                status = T("Solved  ·  reprint \(Int(rr.response.elapsedMs)) ms", "配光已完成 · 重新印相 \(Int(rr.response.elapsedMs)) ms", "配光已完成 · 重新印相 \(Int(rr.response.elapsedMs)) ms")
                scheduleSave()
            } catch {
                noteFailure(error, operation: "solve", frame: selection?.lastPathComponent)
                if EngineMessage.kind(error) != .memory { status = "\(error)" }
            }
        }
    }

    /// `solve(target: "both")`: the auto-exposure the develop already reported
    /// plus the enlarger filter pack for the paper on the session.
    ///
    /// Zeroing the Y/M shifts is part of it — they are offsets from the solved
    /// neutrals, and a shift left on top of a freshly solved pack means Solve
    /// visibly did not solve. The scheduler's `sent` no longer describes the
    /// session once the pack has been re-solved, so its generation is reopened
    /// rather than trusted.
    private func solveFilterPack(sessionID sid: String) async throws {
        _ = try await client.call(.solve, SolveRequest(sessionID: sid, target: "both"),
                                  as: SolveResponse.self)
        guard serviceSessionID == sid else { return }
        var p = params
        p.yFilterShift = 0
        p.mFilterShift = 0
        params = p
        scheduler.invalidate()
        serviceGeneration = scheduler.reset(sessionID: sid, params: p, previewEdge: scheduler.renderedPreviewEdge ?? previewLongEdge)
    }

    /// The Python process can die; `ServiceClient.start()` is idempotent, so a
    /// restart is a stop and a reload from the sidecar (HANDOFF §5).
    func restartService() {
        flushSave()
        reopenTask?.cancel(); reopenTask = nil
        cancelInteractiveDecode()
        loadTask?.cancel()
        // A develop in flight belongs to the engine that is being stopped.
        developTask?.cancel(); developTask = nil
        Task {
            await client.stop()
            serviceReady = false
            releaseEngineAccounting()
        serviceSessionID = nil
            scheduler.invalidate()
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            cancelNativeOriginal()
            decodedGeneration = 0
            guard let url = selection else { status = T("Render service stopped.", "渲染服务已停止。", "算繪服務已停止。"); return }
            status = T("Restarting the render service…", "正在重启渲染服务…", "正在重新啟動算繪服務…")
            let gen = pipeline.supersede()
            loadTask = Task { await load(url, generation: gen) }
        }
    }

    // MARK: - diagnostics (RFC-016)

    /// The one place a failure becomes three things: a sentence for the user,
    /// an `error` record with the engine's own words beside it (§3), and — for
    /// the classes that are refusals rather than breakage — a badge in the
    /// window (§11.5: "a refusal is a visible event, not just a log line").
    ///
    /// The classification comes from `EngineMessage`, so the sentence the user
    /// reads and the `kind` in the record cannot disagree.
    func noteFailure(_ error: Error, operation: String, frame: String? = nil, pixels: Int? = nil) {
        let raw = EngineMessage.technical(error)
        let kind = EngineMessage.kind(error)
        let message = EngineMessage.userFacing(error)
        var fields: [LogField] = [
            .init("op", operation), .init("kind", kind.rawValue),
            .init("raw", raw), .init("user", message),
        ]
        if let frame { fields.append(.init("frame", frame)) }
        if let pixels { fields.append(.init("px", pixels)) }
        log.error(.error, "\(operation) failed", fields)
        canvasLog("\(operation) failed: \(raw)")
        diagnostics.noteError(message)
        lastError = message
        status = message
        if kind.isRefusal, let badge = kind.badge {
            refusal = Refusal(badge: badge, message: message, kind: kind, operation: operation)
        }
    }

    /// A healthy preview must not dismiss an unrelated failure to zoom or
    /// export. A successful retry of the same current render does.
    private func clearMemoryRefusal(after operation: String) {
        guard let current = refusal, current.kind == .memory, current.operation == operation else { return }
        if lastError == current.message { lastError = nil }
        refusal = nil
    }

    /// A `memory` boundary sample (§3): after the decode, after `engine.open`,
    /// after the first print, **after a full render**, after an export, on a
    /// frame switch.
    ///
    /// The full-tier one was missing until 2026-09-20, and its absence was the
    /// reason a user could not check RFC-020's own numbers on their own
    /// machine. Every boundary here was a moment somebody had asked about
    /// except the one the memory work is *about*: the full render is where the
    /// engine holds nine planes at once, it is the 15.6 GB in RFC-020 §1.1,
    /// and nothing sampled it. `peakBytes` is a running maximum, so what the
    /// Settings page called "Session peak" was the highest of the *other*
    /// boundaries — a number that could only under-report, and did, unless the
    /// Settings page happened to be open with its own 2 s timer running.
    ///
    /// Taken after the texture has landed rather than during the render: the
    /// pool is not returned at `end_frame` (RFC-020 §3.1), so the high-water
    /// is still charged to the process here. That is the same place §1.1's
    /// table takes its "render full" row, which is what makes the app's
    /// number and the RFC's comparable at all.
    ///
    /// Through the session's own `Diagnostics`, so the record and the Settings
    /// page's readout are the same sample — one sampler, one number (§8.5).
    @discardableResult
    func sampleMemory(_ reason: String) -> MemorySample {
        diagnostics.sampler.sample(reason, frame: selection?.lastPathComponent)
    }

    private func releaseEngineAccounting() {
        if let handle = engineArenaHandle { diagnostics.arena.release(handle); engineArenaHandle = nil }
    }

    /// A RAW decoded at a smaller scale has *logical* native coordinates for
    /// geometry. Only in that case does engineFrame actually cap both sides.
    /// Allow two pixels for outward rounding of its integral extent, and
    /// assume a square rather than guessing the aspect after geometry.
    /// Do not use the live tier setting here: a normal open still ingests
    /// the full frame even when a much smaller live print is requested.
    nonisolated static func developProjectionPixels(_ size: CGSize, rawPreviewEdge: Int?) -> Int {
        let native = Int(size.width * size.height)
        guard let edge = rawPreviewEdge, edge > 0, CGFloat(edge) < max(size.width, size.height) else {
            return native
        }
        return min(native, (edge + 2) * (edge + 2))
    }

    /// Forecast what this frame will cost before the engine takes it on, and
    /// record the answer either way (§11.5).
    ///
    /// A forecast does not refuse any work, so it belongs in diagnostics.
    /// Actual failures still use the user-facing refusal path.
    @discardableResult
    private func noteProjection(pixels: Int, operation: String) -> Diagnostics.MemoryProjection {
        let projection = diagnostics.noteProjection(pixels: pixels, operation: operation,
                                                    frame: selection?.lastPathComponent)
        warnedAboutProjection = !projection.fits
        return projection
    }

    /// Record the observed headroom after successful, current work. Even an
    /// observed reserve shortfall isn't a UI error when the image has landed.
    private func settleMemoryProjection(_ operation: String, at sample: MemorySample) {
        let reserve = UInt64(diagnostics.memoryReserveMegabytes) * 1_000_000
        let wasForecast = warnedAboutProjection
        warnedAboutProjection = false
        if !diagnostics.allowOverReserve, sample.freeBytes < reserve {
            log.warn(.memory, "render finished below memory reserve", [
                .init("op", operation), .init("seq", sample.seq),
            ])
        } else if wasForecast {
            log.info(.memory, "render finished with memory reserve intact", [
                .init("op", operation), .init("seq", sample.seq),
            ])
        }
    }

    /// §3 `open`: one record per frame open, the `LoadClock` stages as fields
    /// rather than the prose line the stderr summary is, plus the frame's own
    /// pixels and whether this was a develop or a decode and nothing more.
    private func noteOpen(_ clock: LoadClock, url: URL, mode: String, pixels: CGSize?) {
        var fields = clock.stages
        fields.append(.init("mode", mode))
        fields.append(.init("frame", url.lastPathComponent))
        fields.append(.init("total_ms", clock.totalMs()))
        if let pixels, pixels.width > 0, pixels.height > 0 {
            fields.append(.init("w", Int(pixels.width)))
            fields.append(.init("h", Int(pixels.height)))
            fields.append(.init("px", Int(pixels.width * pixels.height)))
        }
        if let core = renderCore { fields.append(.init("core", core)) }
        log.info(.open, mode, fields)
    }

    /// Elapsed time for the current piece of work. The service cannot report
    /// real progress: `reprint` does not return until the render is finished,
    /// and the transport is single-flight, so `progress` can never be polled
    /// while a render is in flight. Elapsed time is the honest substitute.
    private func startClock() {
        guard workClock == nil else { return }
        workStarted = Date()
        workSeconds = 0
        workClock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                if let start = self.workStarted { self.workSeconds = Date().timeIntervalSince(start) }
                if !self.working { break }
            }
            self?.workClock = nil
            self?.workStarted = nil
            self?.workSeconds = 0
        }
    }

    // MARK: - reset helpers

    func resetParams() { params = selection.map { FilmParams.initial(for: $0) } ?? .default }
    func resetAdjustments() { adjustments = Adjustments(enabled: adjustments.enabled) }
}

/// Metal textures are thread-safe to hand across; the protocol just is not
/// marked Sendable. The box states the intent in one place.
struct TextureBox: @unchecked Sendable { let texture: MTLTexture?; init(_ t: MTLTexture?) { texture = t } }

/// A disk-cache hit is a display picture, not a decode. Carrying the source
/// dimensions separately keeps the viewport honest without pretending the
/// linear `DecodedImage` exists.
struct DisplayPicture: @unchecked Sendable {
    let texture: MTLTexture
    let sourceSize: CGSize
    let costMs: Double
    let key: CacheKey
}

/// Why a disk-cache lookup did not produce a picture.
///
/// The lookup used to be one `guard … else { return nil }` chain, which made
/// every step below indistinguishable from "nothing was stored". That is the
/// wrong shape for a cache: a cold cache and a *broken* one then look
/// identical from the outside, and the only visible symptom of either is that
/// the open quietly costs a full decode. RFC-019's display cache is worth
/// ~0.5 s and a decode's worth of memory per open, so a cache that has
/// stopped working has to be able to say so.
///
/// `noEntry` is the ordinary cold miss and is not interesting. The other four
/// all mean something was stored and could not be used, which is a defect
/// somewhere — a stale format, a key that moved, or a device that would not
/// give us a texture.
enum CacheMissReason: String, Sendable {
    /// No disk cache is attached to this session at all.
    case noStore
    /// Warm-up has not published an engine version, so any key built here
    /// would carry the literal `"unknown"` — a namespace nothing is stored
    /// under and nothing useful would ever be stored under. Reachable only
    /// when warm-up *failed*, since `load` now gates on it; the engine is
    /// blocked in that case and the frame is not going to render anyway.
    case engineUnknown
    /// The store threw. A miss that is really an error, and the `try?` that
    /// used to swallow it is the reason this enum exists.
    case lookupFailed
    /// Nothing under this key. The ordinary cold miss.
    case noEntry
    /// An entry under this key, but for a different kind of payload.
    case wrongKind
    /// An entry in a format this build cannot upload.
    case wrongFormat
    /// The bytes were there and the texture was not: `makeTexture` returned
    /// nil, which at this size means the device refused the allocation.
    case uploadFailed
}

/// Shares `SPEKTRAFILM_CANVAS_LOG=1` with `Renderer`: the canvas being blank
/// is a whole-pipeline symptom, so both ends of it log under one switch.
///
/// Since RFC-016 §9 step 2 the call sites are unchanged and every line is also
/// a `debug` record in the `canvas` category (§3): at Normal it reaches the
/// ring and not the file, so a canvas trace is available in a diagnostic
/// bundle without having had the switch on — which is the whole reason the
/// ring exists. The stderr behaviour is untouched, verbatim, including the
/// `session: ` prefix and `Renderer.logDraws`' gate: `AGENTS.md` documents
/// that line and people grep for it.
@MainActor
func canvasLog(_ message: @autoclosure () -> String) {
    if Renderer.logDraws {
        let text = message()
        Log.shared.debug(.canvas, text)
        FileHandle.standardError.write(Data("session: \(text)\n".utf8))
    } else {
        // Not evaluated unless a sink takes it (§5.3): a draw happens sixty
        // times a second and its message is a `String(format:)`.
        Log.shared.debug(.canvas, message())
    }
}

extension Notification.Name { static let thumbnailUpdated = Notification.Name("thumbnailUpdated") }

extension EngineClient {
    func set(onTermination: @escaping @Sendable (String) -> Void) { self.onTermination = onTermination }
}

/// ISO / shutter / aperture for the histogram caption, via ImageIO.
struct EXIFReadout: Sendable {
    var iso: String?, shutter: String?, aperture: String?
    @MainActor static func summary(_ readouts: [EXIFReadout?]) -> String {
        guard !readouts.isEmpty else { return "" }
        let fields: [(String, KeyPath<EXIFReadout, String?>)] = [
            (T("Aperture", "光圈", "光圈"), \.aperture),
            (T("Shutter", "快门", "快門"), \.shutter),
            ("ISO", \.iso),
        ]
        return fields.compactMap { label, key in
            let values = readouts.map { $0?[keyPath: key] }
            guard values.contains(where: { $0 != nil }) else { return nil }
            return Set(values).count == 1 ? values[0] : label + " " + T("Mixed", "多种", "多種")
        }.joined(separator: " · ")
    }
    static func read(_ url: URL) -> EXIFReadout? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        var r = EXIFReadout()
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { r.iso = "ISO \(iso)" }
        if let t = exif[kCGImagePropertyExifExposureTime] as? Double, t.isFinite, t > 0 {
            r.shutter = t >= 1 ? String(format: "%g s", t) : "1/\(Int(min(1 / t, Double(Int.max / 2)).rounded())) s"
        }
        if let f = exif[kCGImagePropertyExifFNumber] as? Double { r.aperture = String(format: "f/%g", f) }
        return r
    }
}

extension Session {
    /// The service session id an export needs, developing the frame first if
    /// it is still only decoded. An export is a request for the picture, so it
    /// is also a request for the develop.
    func currentServiceSession() async -> String? { await ensureDeveloped() }
}
