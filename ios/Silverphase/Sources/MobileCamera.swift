import AVFoundation
import AVKit
import Combine
import CoreImage
import CoreMotion
import Darwin
import ImageIO
import OSLog
import SwiftUI
import UniformTypeIdentifiers

#if SILVERPHASE_APP
struct MobileCameraDevelopment: Sendable {
    let image: CGImage // camera reveal matches its P3 export
    let libraryImage: CGImage // use the ordinary editor’s unproofed working rendition
    let animation: MobileDevelopmentAssets?
}

/// One centered photographic surface, with the aperture applied *after* the
/// pixel rotation. Both animated development and the fallback still use it.
struct MobileCameraPrintSurface<Content: View>: View {
    let envelope: CGSize
    let aspect: CGFloat
    let rotation: Double
    let sharedAperture: Bool
    let cover: Bool
    let squareCorners: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let swapsAxes = abs(rotation.remainder(dividingBy: 180)) == 90
        let sourceBounds = swapsAxes ? CGSize(width: envelope.height, height: envelope.width) : envelope
        let print = MobileCameraViewfinderGeometry.aspectSize(in: sourceBounds, aspect: aspect, cover: cover)
        let visible = sharedAperture ? envelope
            : CGSize(width: swapsAxes ? print.height : print.width, height: swapsAxes ? print.width : print.height)
        content()
            .frame(width: print.width, height: print.height)
            .clipShape(.rect(cornerRadius: squareCorners ? 0 : 20))
            .rotationEffect(.degrees(rotation))
            .frame(width: visible.width, height: visible.height)
            .clipped()
    }
}

/// A ruler can send several changes before the system stores its first
/// app context. Finish that write, then deliver only the newest snapshot.
@MainActor final class CameraContextWriter {
    static let shared = CameraContextWriter(write: writeSystemContext)

    private static func writeSystemContext(_ snapshot: MobileCameraRecipe) async {
        do { try await SilverphaseCameraCaptureIntent.updateAppContext(snapshot) }
        catch {
            Logger(subsystem: "com.silverphase.editor", category: "Camera")
                .notice("Could not update lock-screen camera preferences")
        }
    }
    private let write: @MainActor (MobileCameraRecipe) async -> Void
    private var pending: MobileCameraRecipe?
    private(set) var worker: Task<Void, Never>?

    init(write: @escaping @MainActor (MobileCameraRecipe) async -> Void) {
        self.write = write
    }

    func submit(_ recipe: MobileCameraRecipe) {
        pending = recipe
        guard worker == nil else { return }
        worker = Task {
            while let next = pending {
                pending = nil
                await write(next)
            }
            worker = nil
        }
    }
}

/// Working-set allowance for another AVFoundation capture plus live look.
enum CameraOverlapMemory {
    // Estimate only incremental work (RAW/ISP buffers and serialization).
    // The actual exporter retains its independent, strict safety check.
    static func captureReserve(megapixels: Double, raw: Bool) -> Double {
        (max(0.1, megapixels) * (raw ? 24 : 16) + 256) * 1_000_000
    }
    static func liveReserve(_ mode: MobileCameraPreviewMode) -> Double {
        switch mode { case .system: 0; case .approximate: 160_000_000; case .native: 320_000_000 }
    }
    static func permitsStart(available: Double, export: Double, overlap: Double) -> Bool {
        available > export + overlap
    }
    static func permitsOverlap(available: Double, overlap: Double) -> Bool {
        available > overlap
    }
}

/// The recovery worker reserves the same one-writer slot as a regular
/// camera export. Measure before allocating the recovered render, then use
/// actual remaining headroom while it is underway (not its full estimate twice).
struct CameraRecoveryOverlapBudget: Equatable {
    let id = UUID()
    let availableAtStart: Double
    let required: Double

    func permits(available: Double, overlap: Double) -> Bool {
        CameraOverlapMemory.permitsStart(available: availableAtStart, export: required, overlap: overlap) &&
        CameraOverlapMemory.permitsOverlap(available: available, overlap: overlap)
    }
}

/// A second capture can enter the library while the first is encoding when
/// the process has headroom for both. Pressure is sticky until the queued work
/// drains: do not oscillate the live engine as its allocations come and go.
@MainActor @Observable final class CameraWriteQueue {
    private(set) var count = 0
    private(set) var restrictOverlap = false
    private var tail: Task<Void, Never>?
    var hasCapacity: Bool { count < 2 && !restrictOverlap }

    func constrainForStart(available: Double, export: Double, overlap: Double) {
        if !CameraOverlapMemory.permitsStart(available: available, export: export, overlap: overlap) {
            restrictOverlap = true
        }
    }
    func sample(available: Double, overlap: Double) {
        if count > 0 && !CameraOverlapMemory.permitsOverlap(available: available, overlap: overlap) {
            restrictOverlap = true
        }
    }
    func constrain() { if count > 0 { restrictOverlap = true } }

    func enqueue(requiredMemory: Double = 0, available: Double = .infinity, overlap: Double = 0,
                 _ write: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tail
        count += 1
        constrainForStart(available: available, export: requiredMemory, overlap: overlap)
        let task = Task {
            await previous?.value
            await write()
            count -= 1
            if count == 0 { tail = nil; restrictOverlap = false }
        }
        tail = task
        return task
    }
}

/// Retries are allowed only before a Photos transaction has been submitted.
struct CameraSaveRetryBudget {
    private var memoryRetries = 0
    private var foregroundRetries = 0
    mutating func delay(after error: Error) -> Duration? {
        if (error is MobileExportMemoryError || (error as? MobileFailure)?.isOutOfMemory == true), memoryRetries < 2 {
            memoryRetries += 1
            return .milliseconds(memoryRetries == 1 ? 350 : 800)
        }
        if error is CancellationError, foregroundRetries == 0 {
            foregroundRetries += 1
            return .zero
        }
        return nil
    }
}

/// Display-only handoff. A landed finder frame is not an imported photo.
/// A shot token protects the provisional frame; a photo ID protects the
/// asynchronous developed result. Neither can change the document or export.
struct CameraThumbnailPresentation<Preview> {
    private(set) var pendingCaptureID: UUID?
    private(set) var landedPreview: Preview?
    private(set) var latestPhotoID: UUID?
    private(set) var latestPreview: Preview?

    mutating func begin(_ captureID: UUID) {
        pendingCaptureID = captureID
        landedPreview = nil
    }

    mutating func land(_ preview: Preview, captureID: UUID) {
        guard pendingCaptureID == captureID else { return }
        landedPreview = preview
    }

    mutating func imported(_ photoID: UUID, captureID: UUID, snapshot: Preview?) {
        guard pendingCaptureID == captureID else { return }
        latestPhotoID = photoID
        latestPreview = snapshot ?? landedPreview
        pendingCaptureID = nil
        landedPreview = nil
    }

    mutating func captureFailed(_ captureID: UUID) {
        guard pendingCaptureID == captureID else { return }
        pendingCaptureID = nil
        landedPreview = nil
    }

    mutating func developed(_ preview: Preview?, photoID: UUID) {
        guard latestPhotoID == photoID else { return }
        latestPreview = preview
    }
}

/// Presentation permission is deliberately independent of the capture and
/// writer. Closing the camera or losing the finder must not cancel a file
/// already being captured/imported, or allow a late frame to reopen the UI.
struct CameraRevealLifetime {
    private(set) var captureID: UUID?
    mutating func begin(_ id: UUID, animated: Bool) { captureID = animated ? id : nil }
    func permits(_ id: UUID) -> Bool { captureID == id }
    @discardableResult mutating func end(_ id: UUID) -> Bool {
        guard permits(id) else { return false }
        captureID = nil
        return true
    }
}

/// The display buffer is already oriented, mirrored and zoomed by the finder.
/// Match its selected optical aperture without touching the captured original
/// or running the still-image processing pipeline on the shutter path.
enum CameraFinderSnapshot {
    static func cropped(_ image: CGImage, aspect: MobileCameraAspect, finderAspect: CGFloat) -> CGImage? {
        guard aspect != .original else { return image }
        let source = CGSize(width: image.width, height: image.height)
        let target = aspect.ratio(for: finderAspect)
        let fitted = MobileCameraViewfinderGeometry.aspectSize(in: source, aspect: target, cover: false)
        guard fitted.width > 0, fitted.height > 0 else { return nil }
        let width = max(1, fitted.width.rounded()), height = max(1, fitted.height.rounded())
        let rect = CGRect(x: ((source.width - width) / 2).rounded(.down),
                          y: ((source.height - height) / 2).rounded(.down),
                          width: width, height: height)
        return image.cropping(to: rect)
    }
}

private struct CameraPhotoBounds: PreferenceKey {
    enum Role: Hashable { case preview, fullPreview, thumbnail }
    static let defaultValue: [Role: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Role: Anchor<CGRect>], nextValue: () -> [Role: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

#endif

private extension MobileCameraFlashPreference {
    init(_ mode: AVCaptureDevice.FlashMode) {
        switch mode {
        case .auto: self = .auto
        case .on: self = .on
        default: self = .off
        }
    }
    var captureMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: .auto
        case .on: .on
        case .off: .off
        }
    }
}

struct MobileCameraView: View {
#if SILVERPHASE_APP
    let initialHingeClosed: Bool?
    let thumbnailForPhoto: (UUID) -> URL?
    let libraryPhotoID: UUID?
    let isReviewingPhoto: Bool
    let containsPhoto: (UUID) -> Bool
    let mirrorsFrontCamera: Bool
    @Binding var prefersRAW: Bool
    @Binding var prefers12MP: Bool
    let documentRecoveryBudget: CameraRecoveryOverlapBudget?
    let recoveryAdmitsCapture: (Double, Double, Int) -> Bool
    let waitForCameraRecovery: () async -> Bool
    let cameraSaveSettings: () -> CameraSaveSettings
    let beginCapture: () -> CameraSaveBackgroundLease
    let endCapture: (CameraSaveBackgroundLease) -> Void
    let importPhoto: (Data, MobileCaptureFormat, Stock?, MobileCameraRecipe, CameraSaveSettings, Bool) async throws -> MobilePhoto
    let developPhoto: (MobilePhoto, Bool) async throws -> (photo: MobilePhoto, presentation: MobileCameraDevelopment)
    let savePhoto: (MobilePhoto, CameraSaveBackgroundLease) async throws -> Void
    let saveMemoryRequirement: (MobilePhoto) -> Double
    let saveFailed: (UUID) -> Void
    let reviewPhoto: (UUID) -> Void
#else
    let storeCapture: (Data, MobileCaptureFormat, MobileCameraRecipe) async throws -> Void
    let openLibrary: () -> Void
    let lockedHingeClosed: Bool?
    private let mirrorsFrontCamera = false
    @State private var prefersRAW = MobileCameraRecipe.defaultPrefersRAW
    @State private var prefers12MP = MobileCameraRecipe.defaultPrefers12MP
    @State private var loadedCameraContext = false
#endif

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
#if SILVERPHASE_APP
    @AppStorage("mobile.camera.film") private var filmID = ""
    @AppStorage(MobileCameraPreviewMode.key) private var previewMode = MobileCameraPreviewMode.initial()
    private var showsFilmPreview: Bool { previewMode != .system }
    @AppStorage(MobileCaptureLocation.preferenceKey) private var recordsLocation = true
    @State private var lookEngine = MobileCameraLookEngine()
    @State private var fastLookEngine = MobileCameraFastLookEngine()
    @State private var lookFrame: MobileCameraLookResult?
    @State private var lookUnavailable = false
    @State private var quickFilmWheelMounted = false
    @State private var filmPreviewSelection = MobileCameraFilmPreviewSelection()
    @AppStorage(MobileCameraFlashPreference.preferenceKey) private var preferredFlash = MobileCameraFlashPreference.off
    @AppStorage("mobile.camera.portraitRearLens") private var portraitRearLensRaw = ""
    @AppStorage("mobile.camera.metering") private var metering = MobileMeteringMode.sourceBrightness
    @AppStorage("mobile.camera.diffusion") private var diffusion = MobileDiffusionFilter.off
    @AppStorage("mobile.camera.filmFrame") private var filmFrameID = "135"
    @AppStorage("mobile.camera.filmSide") private var filmSide = FilmSide.short
    @AppStorage("mobile.camera.filmCustomLengthMM") private var filmCustomLengthMM = 24.0
    @AppStorage("mobile.camera.filmSizeUnit") private var filmSizeUnit = MobileCameraFilmSize.Unit.mm
    @AppStorage("mobile.camera.halationEnabled") private var halationEnabled = true
    @AppStorage("mobile.camera.halationAmount") private var halationAmount = 1.0
    @AppStorage("mobile.camera.grainEnabled") private var grainEnabled = true
    @AppStorage("mobile.camera.grainMultiplier") private var grainMultiplier = 1.0
    @AppStorage("mobile.camera.diffusionStrength") private var diffusionStrength = 0.5
    @AppStorage("mobile.camera.halationMode") private var halationMode = MobileHalationMode.profile
    @AppStorage("mobile.camera.halationScatter") private var halationScatter = 1.0
    @AppStorage("mobile.camera.halationHeadroom") private var halationHeadroom = 4.0
    @AppStorage("mobile.camera.grainSublayers") private var grainSublayers = true
    @AppStorage("mobile.camera.grainSize") private var grainSize = 1.0
    @AppStorage("mobile.camera.grainSoftness") private var grainSoftness = 1.0
    @AppStorage("mobile.camera.diffusionSpread") private var diffusionSpread = 1.0
    @AppStorage("mobile.camera.outputAspect") private var outputAspect = MobileCameraAspect.original
    @AppStorage("mobile.camera.goldenGrid") private var showsGoldenGrid = true
    @AppStorage("mobile.camera.useGoldenRatio") private var usesGoldenRatio = false
    @AppStorage("mobile.camera.level") private var showsLevel = true
#else
    // The secure capture extension cannot persist UserDefaults. Keep controls
    // in session state, seeded from CameraCaptureIntent.appContext below.
    @State private var filmID = ""
    @State private var preferredFlash = MobileCameraFlashPreference.off
    @State private var portraitRearLensRaw = ""
    @State private var metering = MobileMeteringMode.sourceBrightness
    @State private var diffusion = MobileDiffusionFilter.off
    @State private var filmFrameID = "135"
    @State private var filmSide = FilmSide.short
    @State private var filmCustomLengthMM = 24.0
    @State private var filmSizeUnit = MobileCameraFilmSize.Unit.mm
    @State private var halationEnabled = true
    @State private var halationAmount = 1.0
    @State private var grainEnabled = true
    @State private var grainMultiplier = 1.0
    @State private var diffusionStrength = 0.5
    @State private var halationMode = MobileHalationMode.profile
    @State private var halationScatter = 1.0
    @State private var halationHeadroom = 4.0
    @State private var grainSublayers = true
    @State private var grainSize = 1.0
    @State private var grainSoftness = 1.0
    @State private var diffusionSpread = 1.0
    @State private var outputAspect = MobileCameraAspect.original
    @State private var showsGoldenGrid = true
    @State private var usesGoldenRatio = false
    @State private var showsLevel = true
#endif
#if SILVERPHASE_APP
    @State private var hingeClosed: Bool?
    @State private var hasObservedHinge = false
    @State private var nativeSceneInterrupted = false
    @State private var nativeScenePausedCapture = false
    @State private var nativeResumePending = false
    @State private var nativeResumeStartRequested = false
    @State private var nativeResumeAwaitingStart = false
    @State private var nativeResumeFailed = false
    @State private var nativeResumeGeneration = 0
    @State private var nativeResumeError: String?
    @State private var restrictedRecoveryID: UUID?
#if DEBUG
    @State private var cameraFinderTestBounds: CGRect = .zero
#endif
#endif
    @State private var camera = MobileStillCamera()
    @State private var configuration: MobileCameraConfiguration?
    @State private var lens = MobileCameraLens.wide
    @State private var rearLens = MobileCameraLens.wide
    @State private var switching = false
    @State private var observedFlashAvailable = false
    @State private var exposure: Double = 0
    // The sensor point survives an aperture/rotation change; the projected
    // point is optional because the locked subject can leave the live crop.
    @State private var focusDevicePoint: CGPoint?
    @State private var focusPoint: CGPoint?
    @State private var focusLocked = false
    @State private var focusFeedbackID = 0
    @State private var exposureDrag: MobileCameraExposureControl.Drag?
    private var draggingExposure: Bool { exposureDrag != nil }
    @State private var previewAngle: CGFloat = 90
    @State private var frontFraming: MobileFrontFraming = .portrait
    @State private var portraitMode = false
    @State private var levelRoll: Double?
    @State private var deviceQuarterTurn = 0.0
    @State private var updatedCaptureFormat: MobileCaptureFormat?
    @State private var updatedCaptureMegapixels: Double?
    @State private var panel = CameraPanel.closed
    private var showingFilms: Bool { panel == .films }
    private var showingCameraModal: Bool { showingFilms || panel.usesFinder }
    @State private var automaticAperture: Float?
    @State private var updatingAperture = false
    @State private var updatingCaptureMode = false
    @State private var measuredCapturePose: MobileCameraCapturePose?
    @State private var sceneQuarterTurn = 0.0
#if SILVERPHASE_APP
    @State private var preparingUltraWidePreview: AVCaptureDevice?
    @State private var rearSelfieOnHostDisplay = false
    private var followsInterface: Bool {
        // Duo can move the same camera window to the other display while
        // open. In both cases UIKit already puts the controls upright.
        isDuoLayoutCheck || rearSelfieOnHostDisplay || hasObservedHinge || effectiveHingeClosed != nil
    }
    private var usesInnerCameraLayout: Bool {
        isDuoLayoutCheck || (!rearSelfieOnHostDisplay && effectiveHingeClosed == false)
    }

    private var pinsFoldedControls: Bool {
        MobileCameraViewfinderGeometry.pinsFoldedControls(isInner: usesInnerCameraLayout,
            hingeClosed: effectiveHingeClosed, rearSelfie: rearSelfieOnHostDisplay)
    }

    private var effectiveHingeClosed: Bool? {
        isFoldedModalLayoutCheck ? true : hingeClosed ?? initialHingeClosed
    }

    private var isFoldedModalLayoutCheck: Bool {
#if DEBUG && targetEnvironment(simulator)
        isLayoutCheck && ProcessInfo.processInfo.arguments.contains("--camera-folded-modal-layout-check")
#else
        false
#endif
    }

    private var isDuoLayoutCheck: Bool {
#if DEBUG
        isWaistLayoutCheck || ProcessInfo.processInfo.arguments.contains("--camera-duo-layout-check")
#else
        false
#endif
    }
    private var isWaistLayoutCheck: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--camera-waist-layout-check")
#else
        false
#endif
    }
    private var interfaceQuarterTurn: Double { followsInterface ? sceneQuarterTurn : 0 }
#else
    private let interfaceQuarterTurn = 0.0
    private let followsInterface = false
#endif
    private var shutterPose: MobileCameraCapturePose? {
        followsInterface ? nil : measuredCapturePose
    }
    private var controlRotationTarget: Double {
#if SILVERPHASE_APP
        if usesFullOuterAperture {
            // iOS may keep the outer window portrait while the user rolls
            // the device. Rotate the existing glyphs, not the control frames.
            let device = Double(measuredCapturePose?.rawValue ?? Int(deviceQuarterTurn))
            return MobileCameraViewfinderGeometry.outerControlRotation(
                scene: pinsFoldedControls ? 0 : sceneQuarterTurn, device: device)
        }
#endif
        return followsInterface ? 0 : -Double(shutterPose?.rawValue ?? Int(deviceQuarterTurn))
    }
    @State private var controlRotation = 0.0
    private var finderToolRotation: Double {
#if SILVERPHASE_APP
        // Keep legacy finder-tool mounting for overlays unrelated to
        // the folded reticle and level.
        if usesFullOuterAperture && !rearSelfieOnHostDisplay { return 0 }
#endif
        return controlRotation
    }

    @State private var capturing = false
#if SILVERPHASE_APP
    @State private var writes = CameraWriteQueue()
    @State private var originalInFlight = false
#if DEBUG
    @State private var shutterStartedAt: TimeInterval = 0
#endif
    @State private var thumbnail = CameraThumbnailPresentation<CGImage>()
    @State private var revealLifetime = CameraRevealLifetime()
    @State private var finderPrint: CGImage?
    @State private var finderProgress = 0.0
    @State private var reveal: MobileCameraDevelopment?
    @State private var shutterPresentation = MobileCameraShutterPresentation()
    @State private var revealOpacity = 0.0
    @State private var landingPhoto = false
    @State private var photoAtThumbnail = false
#endif
    @State private var previewing = false
    @State private var changingPhysicalLens = false
    @State private var switchFrame: CGImage?
#if SILVERPHASE_APP
    @State private var frozenSwitchGeneration: UInt64 = 0
#endif
    @State private var issue: String?
    @State private var showsFilmExposureHelp = false
    @State private var failure: String?
    @State private var retry = 0

    private static let pickerFilms = StockCatalog.shared.filmsInMaterialOrder
    private var films: [Stock] { Self.pickerFilms }
    private var film: Stock? {
#if SILVERPHASE_APP
        let defaultID = MobileProcessContract.defaults["film_stock"]?.stringValue ?? MobileCameraRecipe.defaultFilmID
#else
        let defaultID = MobileCameraRecipe.defaultFilmID
#endif
        let id = filmID.isEmpty ? defaultID : filmID
        // The picker order is presentation-only. An unknown saved stock
        // still falls back to the same catalog entry as older builds.
        return films.first { $0.id == id } ?? StockCatalog.shared.filmsForPicker.first
    }
    // Cropping belongs to the saved still, never to the live look's cache key.
    private var stillRecipe: MobileCameraRecipe {
        var recipe = captureRecipe
        recipe.outputAspect = outputAspect == .original ? nil : outputAspect
        return recipe
    }

    private var captureRecipe: MobileCameraRecipe {
        MobileCameraRecipe(filmID: film?.id, metering: metering, diffusion: diffusion,
                           exposureCompensationEV: exposure,
                           halationEnabled: halationEnabled, halationAmount: halationAmount,
                           grainEnabled: grainEnabled, grainMultiplier: grainMultiplier,
                           diffusionStrength: diffusionStrength, halationMode: halationMode,
                           halationScatter: halationScatter, halationHeadroom: halationHeadroom,
                           grainSublayers: grainSublayers, grainSize: grainSize,
                           grainSoftness: grainSoftness, diffusionSpread: diffusionSpread, filmSize: currentFilmSize)
    }

#if SILVERPHASE_APP
    private var cameraContext: MobileCameraRecipe {
        var context = stillRecipe.withoutExposureCompensation
        context.prefersRAW = prefersRAW
        context.prefers12MP = prefers12MP
        context.preferredFlash = preferredFlash
        return context
    }

    private var lookRequest: MobileCameraRecipe? {
        guard !isLayoutCheck, showsFilmPreview, canRunCamera, !shotInProgress, !writes.restrictOverlap, recoveryHasHeadroom, film != nil else { return nil }
        return previewRecipe.withoutExposureCompensation
    }

    private var followsQuickFilmPreview: Bool { quickFilmWheelMounted && previewMode == .approximate }

    private var previewRecipe: MobileCameraRecipe {
        var recipe = captureRecipe.viewfinderRecipe(native: previewMode == .native)
        if followsQuickFilmPreview, let id = filmPreviewSelection.browsingID { recipe.filmID = id }
        return recipe
    }

    private var lookTaskRequest: MobileCameraRecipe? {
        guard var request = lookRequest else { return nil }
        // The approximate renderer can change its colour table in place.
        // Do not restart its loop or clear the previous frame at each detent.
        if followsQuickFilmPreview { request.filmID = nil }
        return request
    }

    private var displayedLookFrame: MobileCameraLookResult? {
        guard let frame = lookFrame, !lookUnavailable, frame.previewAngle == previewAngle,
              let request = lookRequest else { return nil }
        var rendered = frame.recipe.withoutExposureCompensation
        if rendered == request { return frame }
        guard followsQuickFilmPreview, frame.sourceGeneration == camera.lookFrames.currentGeneration() else { return nil }
        rendered.filmID = nil
        return rendered == lookTaskRequest ? frame : nil
    }

    private var shotInProgress: Bool { capturing || finderPrint != nil || reveal != nil }
    private var cameraRecoveryBudget: CameraRecoveryOverlapBudget? {
#if DEBUG && targetEnvironment(simulator)
        if isCameraResumeCheck { return simulatedRecoveryBudget }
#endif
        return documentRecoveryBudget
    }
    private var cameraRecoveryInProgress: Bool { cameraRecoveryBudget != nil }
    private var recoveryHasHeadroom: Bool {
        guard let recovery = cameraRecoveryBudget else { return true }
        return restrictedRecoveryID != recovery.id && recovery.permits(available: memoryHeadroom, overlap: overlapReserve)
    }
    private var captureQueueHasCapacity: Bool {
        writes.hasCapacity && recoveryHasHeadroom && (!cameraRecoveryInProgress || writes.count == 0)
    }
    private var libraryBusy: Bool { shotInProgress || writes.count > 0 || cameraRecoveryInProgress }
    private var overlapReserve: Double {
        let format = updatedCaptureFormat ?? configuration?.format
        let raw = format.map { $0 == .proRAW || $0 == .bayer } ?? prefersRAW
        let mp = updatedCaptureMegapixels ?? configuration?.photoMegapixels ?? (prefers12MP ? 12 : 48)
        return CameraOverlapMemory.captureReserve(megapixels: mp, raw: raw) + CameraOverlapMemory.liveReserve(previewMode)
    }
    private var memoryHeadroom: Double {
#if DEBUG && targetEnvironment(simulator)
        if isCameraResumeCheck { return 10e9 }
#endif
        return Double(os_proc_available_memory())
    }
#else
    private var shotInProgress: Bool { capturing }
    private var libraryBusy: Bool { capturing }
#endif
    private var isLayoutCheck: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--camera-layout-check")
#else
        false
#endif
    }

#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
    @State private var toolbarShot = ""
    private var isToolbarShutterCheck: Bool {
        isLayoutCheck && ProcessInfo.processInfo.arguments.contains("--camera-toolbar-shutter-check")
    }
    private var isApertureLayoutCheck: Bool {
        isToolbarShutterCheck && ProcessInfo.processInfo.arguments.contains("--camera-aperture-layout-check")
    }
    @State private var simulatedAperture: Float?
    private var isMemoryPressureCheck: Bool {
        isLayoutCheck && ProcessInfo.processInfo.arguments.contains("--camera-memory-pressure-check")
    }
    private var isCameraResumeCheck: Bool {
        isLayoutCheck && ProcessInfo.processInfo.arguments.contains("--camera-resume-check")
    }
    @State private var simulatedRecoveryBudget: CameraRecoveryOverlapBudget?
#endif

    // Only the simulator's explicit UI test fixture can substitute sample
    // stops. Release and real devices always take capability from AVFoundation.
    private var cameraApertureStops: [Float] {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isApertureLayoutCheck { return [1.4, 2, 2.8, 4] }
#endif
        return configuration?.apertureStops ?? []
    }

    private var selectedCameraAperture: Float? {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isApertureLayoutCheck { return simulatedAperture }
#endif
        return configuration?.aperture
    }

    private var observedCameraAperture: Float? {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isApertureLayoutCheck { return 1.8 }
#endif
        return automaticAperture
    }

    private var canRunCamera: Bool {
#if SILVERPHASE_APP
        scenePhase == .active && !isReviewingPhoto
#else
        true
#endif
    }
    private var ready: Bool { cameraAvailable && !updatingAperture }
    private var cameraAvailable: Bool {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isMemoryPressureCheck { return !shotInProgress && canRunCamera && captureQueueHasCapacity }
        if isCameraResumeCheck {
            return !shotInProgress && canRunCamera && captureQueueHasCapacity &&
                !nativeScenePausedCapture && !nativeSceneInterrupted
        }
        if isToolbarShutterCheck { return !shotInProgress && canRunCamera }
#endif
#if SILVERPHASE_APP
        guard captureQueueHasCapacity, !nativeSceneInterrupted && !nativeScenePausedCapture && !nativeResumeAwaitingStart,
              camera.session.isRunning, !camera.session.isInterrupted else { return false }
#else
        guard !sessionInterrupted else { return false }
#endif
        return configuration != nil && previewing && !switching && !updatingCaptureMode && switchFrame == nil && !shotInProgress && canRunCamera
    }

#if SILVERPHASE_APP
    @State private var phoneHeaderBottom: CGFloat?
    @State private var phoneCaptureTop: CGFloat?
    private var centersStandardPhoneFinder: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !usesInnerCameraLayout &&
            !rearSelfieOnHostDisplay && effectiveHingeClosed == nil
    }
    private var fillsPanel: Bool { effectiveHingeClosed == true }
    private var usesFullOuterAperture: Bool {
        MobileCameraViewfinderGeometry.usesFullOuterAperture(
            isInner: usesInnerCameraLayout, hingeClosed: fillsPanel, rearSelfie: rearSelfieOnHostDisplay
        )
    }
    private var revealRotation: Double {
        // Finder pixels already include the preview connection's rotation and mirror.
        finderPrint == nil ? shutterPresentation.rotation(in: interfaceQuarterTurn) : 0
    }
    private var revealSwapsAxes: Bool { abs(revealRotation.remainder(dividingBy: 180)) == 90 }

#else
    private var fillsPanel: Bool { lockedHingeClosed != false }
    @State private var sessionInterrupted = false
    @State private var contentionRecoveryPending = false
    @State private var attemptedContentionRecovery = false
    @State private var attemptedStartupRecovery = false
    @State private var hasShownPreview = false
    @State private var hasMountedViewfinder = false
    @State private var lockedDevelopment: MobileDevelopmentAssets?
    @State private var lockedCaptureConfirmation = 0
    private var waitingForCamera: Bool { (sessionInterrupted || !previewing || configuration == nil) && issue == nil }
#endif

    @ViewBuilder private func cameraLayout(safeInsets: EdgeInsets) -> some View {
#if SILVERPHASE_APP
        // The live preview stays at the same SwiftUI identity even when
        // UIKit temporarily takes the scene off one display and onto another.
        sceneCameraLayout(safeInsets: safeInsets)
#else
        standardCameraLayout
#endif
    }

    private var standardCameraLayout: some View {
        ZStack {
            viewfinder(fillsPanel: fillsPanel)
                .ignoresSafeArea(.container, edges: fillsPanel ? .all : [])
            standardCameraControls()
        }
    }

    private static let dockContentWidth: CGFloat = 420
    private static let dockHorizontalInset: CGFloat = 12
    private static let controlDiameter = MobileCameraDockMetrics.controlDiameter
    private static let controlRadius = MobileCameraDockMetrics.controlDiameter / 2
    private static let shutterDiameter = MobileCameraDockMetrics.shutterDiameter

    // This is the one source of control order, spacing and control sizes,
    // including the lens row. The flat and tabletop grips re-use it as a unit.
    private func captureControls(compactBottomBank: Bool = false) -> some View {
        VStack(spacing: 8) {
            if let configuration {
                finderControls(configuration, compactBottomBank: compactBottomBank)
            }
            captureDock(compactBottomBank: compactBottomBank)
        }
    }

    private var cameraHeader: some View { topControls() }

    private func standardCameraControls(headerLeading: CGFloat = 0, headerTrailing: CGFloat = 0) -> some View {
        VStack(spacing: 8) {
            cameraHeader
                .padding(.leading, headerLeading).padding(.trailing, headerTrailing)
#if SILVERPHASE_APP
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                    if centersStandardPhoneFinder { phoneHeaderBottom = $0 }
                }
#endif
            Spacer(minLength: 0)
            captureControls()
#if SILVERPHASE_APP
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                    if centersStandardPhoneFinder { phoneCaptureTop = $0 }
                }
#endif
        }
#if SILVERPHASE_APP
        .onChange(of: centersStandardPhoneFinder) { _, active in
            if !active { phoneHeaderBottom = nil; phoneCaptureTop = nil }
        }
#endif
    }

#if SILVERPHASE_APP
    private func waistGeometry(_ geometry: GeometryProxy) -> MobileWaistCameraGeometry? {
        guard usesInnerCameraLayout else { return nil }
        return MobileWaistCameraGeometry(viewport: geometry.size, divisionFrames: duoDivisions(geometry))
    }

    private func activeCameraPanel(_ geometry: GeometryProxy) -> CGRect {
        waistGeometry(geometry)?.lower ?? CGRect(origin: .zero, size: geometry.size)
    }

    private func sceneCameraLayout(safeInsets: EdgeInsets) -> some View {
        GeometryReader { geometry in
            let waist = waistGeometry(geometry)
            let divisions = duoDivisions(geometry)
            let panel = waist?.lower ?? CGRect(origin: .zero, size: geometry.size)
            let previewSize = MobileCameraViewfinderGeometry.previewCanvas(
                panel: panel.size, bottomSafeArea: safeInsets.bottom, isInner: usesInnerCameraLayout, isTabletop: waist != nil
            )
            let outer = usesFullOuterAperture ? MobileCameraViewfinderGeometry.outerViewport(
                safeSize: panel.size, top: safeInsets.top, leading: safeInsets.leading,
                bottom: safeInsets.bottom, trailing: safeInsets.trailing
            ) : nil
            let landscape = usesInnerCameraLayout && waist == nil && divisions.isEmpty && film != nil
                ? MobileDuoLandscapeCameraLayout(panel: panel, viewport: MobileCameraViewfinderGeometry.outerViewport(
                    safeSize: panel.size, top: safeInsets.top, leading: safeInsets.leading,
                    bottom: safeInsets.bottom, trailing: safeInsets.trailing
                )) : nil
            let bottomCaptureFrame = MobileCameraViewfinderGeometry.unfoldedCaptureBankFrame(
                panel: panel, landscapeFinder: landscape?.finder, isInner: usesInnerCameraLayout,
                hasDivision: waist != nil || !divisions.isEmpty)
            let phoneOffset = centersStandardPhoneFinder
                ? MobileCameraViewfinderGeometry.standardPhoneVerticalOffset(
                    previewCenter: geometry.frame(in: .global).minY + previewSize.height / 2,
                    headerBottom: phoneHeaderBottom, captureTop: phoneCaptureTop)
                : 0
            let rail = waist?.upperWheelFrame(leading: safeInsets.leading, trailing: safeInsets.trailing) ?? landscape?.rail
            ZStack {
                cameraPanelContent(panel.size, previewSize: previewSize, outer: outer, tabletop: waist != nil,
                                   landscapeFinder: landscape?.finder, landscapeChrome: landscape?.chrome,
                                   landscapeStatusInset: landscape?.statusTrailingInset ?? 0, phoneOffset: phoneOffset, bottomCaptureFrame: bottomCaptureFrame)
                    .position(x: panel.midX, y: panel.midY)

                if let rail, film != nil {
                    // The wallet and capture bank stay independent of the optical canvas.
                    let isLandscapeRail = landscape != nil
                    quickFilmWheel(expandedDepth: isLandscapeRail, restingAxis: landscape?.wheelAxis)
                        .id(isLandscapeRail)
                        .frame(width: rail.width, height: rail.height)
                        .position(x: rail.midX, y: rail.midY)
                }
            }
            .onChange(of: rail != nil && film != nil, initial: true) { _, mounted in
                quickFilmWheelMounted = mounted
                if !mounted { filmPreviewSelection.reset() }
            }
            .onChange(of: landscape != nil) { _, _ in filmPreviewSelection.reset() }
            .onChange(of: previewMode) { _, _ in filmPreviewSelection.reset() }
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private func cameraPanelContent(_ size: CGSize, previewSize: CGSize, outer: CGRect?, tabletop: Bool,
                                    landscapeFinder: CGRect?, landscapeChrome: CGRect?, landscapeStatusInset: CGFloat,
                                    phoneOffset: CGFloat, bottomCaptureFrame: CGRect?) -> some View {
        // Reposition the existing preview rather than remounting its layer.
        // In the right lane preserve aspect-fit unless it leaves only narrow horizontal strips.
        let fillsRightLane = landscapeFinder.map {
            MobileCameraViewfinderGeometry.rightLaneCanFillVerticalGap(canvas: $0.size, aspect: viewfinderImageAspect)
        } ?? false
        return viewfinder(fillsPanel: outer != nil || (fillsPanel && !followsInterface), tabletop: tabletop,
                          fillsRightLane: fillsRightLane)
            .ignoresSafeArea(.container, edges: outer == nil && !usesInnerCameraLayout && fillsPanel ? .all : [])
            .frame(width: (landscapeFinder ?? outer)?.width ?? previewSize.width,
                   height: (landscapeFinder ?? outer)?.height ?? previewSize.height)
            .offset(x: (landscapeFinder ?? outer).map { $0.midX - size.width / 2 } ?? 0,
                    y: landscapeFinder?.minY ?? outer.map { $0.midY - size.height / 2 } ?? phoneOffset)
            // Pin the photographic canvas to the same top edge so it can
            // extend behind the bottom system area without moving the chrome.
            .frame(width: size.width, height: size.height, alignment: outer == nil ? .top : .center)
#if DEBUG
            .onGeometryChange(for: CGRect.self) { geometry in
                let panel = geometry.frame(in: .global)
                return landscapeFinder.map { $0.offsetBy(dx: panel.minX, dy: panel.minY) } ?? panel
            } action: {
                if isLayoutCheck { cameraFinderTestBounds = $0 }
            }
#endif
            .overlay(alignment: .top) {
                if pinsFoldedControls {
                    // Request portrait, but compensate the chrome even if the
                    // outer host temporarily ignores the orientation mask.
                    // The finder stays in its actual scene and keeps its
                    // display-aware AVFoundation connection.
                    let pose = MobileCameraCapturePose(quarterTurn: sceneQuarterTurn)
                    let chrome = (!pose.isLandscape ? outer : nil).map {
                        CGRect(x: $0.minX, y: 0, width: $0.width, height: size.height)
                    } ?? CGRect(origin: .zero, size: size)
                    let leading = max(0, -chrome.minX)
                    let trailing = max(0, chrome.maxX - size.width)
                    let layout = MobileCameraCanvasGeometry(viewport: chrome.size, interfaceQuarterTurn: sceneQuarterTurn)
                    standardCameraControls(headerLeading: pose == .portraitUpsideDown ? trailing : leading,
                                           headerTrailing: pose == .portraitUpsideDown ? leading : trailing)
                        .frame(width: layout.contentSize.width, height: layout.contentSize.height)
                        .rotationEffect(.degrees(layout.rotation))
                        .position(x: chrome.midX, y: chrome.midY)
                } else if !usesInnerCameraLayout {
                    standardCameraControls()
                } else if let landscapeChrome {
                    // Mirror the full-width finder layout horizontally; the
                    // overlay's original top edge and gesture padding stay put.
                    topControls(statusTrailingInset: landscapeStatusInset)
                        .frame(width: landscapeChrome.width)
                        .offset(x: landscapeChrome.midX - size.width / 2)
                } else if !tabletop {
                    cameraHeader
                }
            }
            .overlay(alignment: .trailing) {
                if usesInnerCameraLayout && bottomCaptureFrame == nil {
                    let span = min(size.height, Self.dockContentWidth + 2 * Self.dockHorizontalInset)
                    if tabletop {
                        // The short lower panel brings the first grip buttons
                        // up to header height. Keep the header's setting strip
                        // left of the measured grip instead of laying two
                        // independent, overlapping toolbars on top of the finder.
                        HStack(spacing: 8) {
                            VStack(spacing: 0) {
                                cameraHeader
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            innerCameraGrip(span: span)
                        }
                    } else {
                        innerCameraGrip(span: span)
                    }
                }
            }
            .overlay {
                if let bottomCaptureFrame {
                    unfoldedCameraGrip(in: bottomCaptureFrame)
                }
            }
    }

    private func unfoldedCameraGrip(in frame: CGRect) -> some View {
        // No side-grip transform or rotation compensation here: the open
        // inner interface already presents upright UIKit coordinates.
        // Reuse the original bank as a unit, including its lens and shutter rows.
        captureControls(compactBottomBank: frame.width < 308)
            .frame(width: frame.width)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.bottom-grip")
#if DEBUG
            .accessibilityValue(isLayoutCheck ? [cameraFinderTestBounds.minX, cameraFinderTestBounds.minY,
                                                cameraFinderTestBounds.width, cameraFinderTestBounds.height]
                .map { String(Double($0)) }.joined(separator: ",") : "")
#endif
            .frame(height: frame.height, alignment: .bottom)
            .position(x: frame.midX, y: frame.midY)
    }

    private func innerCameraGrip(span: CGFloat) -> some View {
        SidewaysCaptureBank(span: span) {
            captureControls()
                .environment(\.captureBankQuarterTurn, 90)
                .rotationEffect(.degrees(-90))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.side-grip")
#if DEBUG
        .accessibilityValue(isLayoutCheck ? [cameraFinderTestBounds.minX, cameraFinderTestBounds.minY,
                                            cameraFinderTestBounds.width, cameraFinderTestBounds.height]
            .map { String(Double($0)) }.joined(separator: ",") : "")
#endif
    }

    private func duoDivisions(_ geometry: GeometryProxy) -> [CGRect] {
        if isWaistLayoutCheck {
            return [CGRect(x: 0, y: geometry.size.height / 2 - 6, width: geometry.size.width, height: 12)]
        }
        if #available(iOS 27.1, *) {
            return geometry.reservedRegions(kind: .division).map(\.frame)
        }
        return []
    }

    @ViewBuilder private func quickFilmWheel(expandedDepth: Bool, restingAxis: CGFloat?) -> some View {
        if let film, !films.isEmpty {
            let generation = filmPreviewSelection.generation
            MobileWaistFilmWheel(stocks: films, selectedID: film.id, enabled: !shotInProgress && !showingCameraModal,
                                 presentation: .wallet, expandedDepth: expandedDepth, restingAxis: restingAxis,
                                 previewGeneration: generation, preview: { id in
                guard followsQuickFilmPreview, !shotInProgress, !showingCameraModal else { return }
                filmPreviewSelection.browse(id, from: generation)
            }) { id in
                guard !shotInProgress, !showingCameraModal, filmPreviewSelection.accepts(generation),
                      id != self.film?.id else { return }
                filmID = id
            }
        }
    }
#endif

    var body: some View {
#if SILVERPHASE_APP
        MobileCameraCanvas(followsInterface: followsInterface, interfaceChanged: { sceneQuarterTurn = $0 }) { insets in
            cameraBody(safeInsets: insets)
        }
        .allowsHitTesting(!pickerUsesSceneCoordinates || !showingCameraModal)
        .accessibilityHidden(pickerUsesSceneCoordinates && showingCameraModal)
        .overlay {
            // Size the catalogue in the scene, then orient it the same way
            // as the camera controls rather than inheriting the canvas transform.
            if pickerUsesSceneCoordinates { cameraModalOverlay(useScenePanel: true) }
        }
#if DEBUG && targetEnvironment(simulator)
        // Give the actual camera modal entry a simulated folded safe rail.
        // Both camera modal destinations must reclaim this rail.
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if isFoldedModalLayoutCheck { Color.clear.frame(width: 72).accessibilityHidden(true) }
        }
#endif
#else
        MobileCameraCanvas(interfaceChanged: { sceneQuarterTurn = $0 }) { _ in cameraBody(safeInsets: EdgeInsets()) }
            .allowsHitTesting(!showingCameraModal)
            .accessibilityHidden(showingCameraModal)
            .overlay { cameraModalOverlay(useScenePanel: true) }
#endif
    }

    private func cameraBody(safeInsets: EdgeInsets) -> some View {
        cameraLayout(safeInsets: safeInsets)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
#if SILVERPHASE_APP
        .background {
            MobileCameraOrientationObserver(followsInterface: followsInterface && !pinsFoldedControls)
                .allowsHitTesting(false)
            if #available(iOS 27.1, *), UIDevice.current.userInterfaceIdiom == .phone {
                ProcessBarGeometryProbe(hingeChanged: { closed in
                    // UIKit sends nil when a view leaves a display
                    // hierarchy; nil does not mean the hardware changed.
                    guard let closed else { return }
                    hingeClosed = closed
                    hasObservedHinge = true
                })
                    .allowsHitTesting(false)
            }
        }
        .overlayPreferenceValue(CameraPhotoBounds.self) { anchors in
            GeometryReader { geometry in
                if let print = finderPrint ?? reveal?.image, landingPhoto,
                   let from = anchors[.fullPreview] ?? anchors[.preview], let to = anchors[.thumbnail] {
                    let rect = geometry[photoAtThumbnail ? to : from]
                    let swapsAxes = !photoAtThumbnail && revealSwapsAxes
                    Image(decorative: print, scale: 1).resizable().scaledToFill()
                        .frame(width: swapsAxes ? rect.height : rect.width,
                               height: swapsAxes ? rect.width : rect.height)
                        .clipShape(.rect(cornerRadius: photoAtThumbnail ? rect.width / 2 : (anchors[.fullPreview] != nil || usesFullOuterAperture) ? 0 : 20))
                        .rotationEffect(.degrees(revealRotation))
                        .position(x: rect.midX, y: rect.midY)
                        .accessibilityHidden(true)
                }
            }.allowsHitTesting(false)
        }
#endif
        .background(MobileStyle.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
#if SILVERPHASE_APP
        .interactiveDismissDisabled(libraryBusy || showingCameraModal)
        // Disable the mounted camera surface, not the modal layered above it.
        .allowsHitTesting(!showingCameraModal)
        .accessibilityHidden(showingCameraModal)
        .overlay {
            if !pickerUsesSceneCoordinates { cameraModalOverlay(useScenePanel: false) }
        }
#endif
#if !SILVERPHASE_APP
        .task(id: waitingForCamera ? retry : nil) {
            guard waitingForCamera else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard waitingForCamera else { return }
            // startRunning can still be in progress or waiting on a system
            // interruption. Leave it alone unless the user explicitly retries.
            issue = T("The camera is not ready yet. Try again.", "相机尚未准备好，请重试。", "相機尚未準備好，請重試。")
        }
        .task(id: contentionRecoveryPending) {
            guard contentionRecoveryPending else { return }
            // Let AVFoundation resume after the competing client releases the
            // camera. Restart once only if the session or preview stays stuck.
            do { try await Task.sleep(for: .milliseconds(2800)) } catch { return }
            contentionRecoveryPending = false
            guard sessionInterrupted || !camera.session.isRunning || !previewing || configuration == nil else { return }
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                .notice("Restarting capture after camera contention")
            retryCamera()
        }
        .task(id: previewing && !sessionInterrupted && !contentionRecoveryPending) {
            guard previewing, !sessionInterrupted, !contentionRecoveryPending else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            attemptedContentionRecovery = false
        }
        .onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .global)
        } action: { frame in
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                .notice("Camera layout: \(String(describing: frame), privacy: .public)")
        }
        .onChange(of: deviceQuarterTurn) { _, _ in lockedDevelopment = nil }
        .sensoryFeedback(.success, trigger: lockedCaptureConfirmation)
        .onChange(of: previewing) { _, visible in
            if visible, !sessionInterrupted {
                if !hasShownPreview {
                    Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                        .notice("First camera preview frame")
                }
                hasShownPreview = true
                issue = nil
            }
        }
#endif
#if SILVERPHASE_APP
        .task(id: canRunCamera && recordsLocation) {
            if !isLayoutCheck { MobileCameraLocation.shared.setCameraActive(canRunCamera, enabled: recordsLocation) }
        }
        .onChange(of: cameraContext, initial: true) { _, context in
            guard !isLayoutCheck else { return }
            CameraContextWriter.shared.submit(context)
        }
        .task(id: writes.count > 0) {
            while writes.count > 0 && !Task.isCancelled {
                writes.sample(available: memoryHeadroom, overlap: overlapReserve)
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
        .task(id: cameraRecoveryBudget?.id) {
            guard let recovery = cameraRecoveryBudget else { return }
            while !Task.isCancelled {
                if !recovery.permits(available: memoryHeadroom, overlap: overlapReserve) {
                    restrictedRecoveryID = recovery.id
                    return
                }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
        .task(id: MobileCameraLookTaskID(request: lookTaskRequest, cameraRetry: retry, mode: previewMode)) {
            lookEngine.workGate.setActive(false)
            fastLookEngine.workGate.setActive(false)
            lookUnavailable = false
            guard let request = lookTaskRequest else {
                lookFrame = nil
                await lookEngine.close()
                await fastLookEngine.close(keepingColorTables: shotInProgress && canRunCamera)
                return
            }
            if displayedLookFrame == nil { lookFrame = nil }
            let mode = previewMode
            if mode == .approximate {
                await lookEngine.close()
                guard !Task.isCancelled else { return }
                fastLookEngine.workGate.setActive(true)
            } else {
                await fastLookEngine.close()
                guard !Task.isCancelled else { return }
                lookEngine.workGate.setActive(true)
            }
            var previousSerial: UInt64?
            var previousRecipe: MobileCameraRecipe?
            var failedFilmLook: MobileCameraRecipe?
            do {
                while !Task.isCancelled, lookTaskRequest == request {
                    // One render at a time: skip detents already passed instead of queuing them.
                    let recipe = previewRecipe
                    let requestedFilmLook = recipe.withoutExposureCompensation
                    if let failure = failedFilmLook {
                        if requestedFilmLook == failure {
                            try await Task.sleep(for: .milliseconds(30))
                            continue
                        }
                        failedFilmLook = nil
                        lookUnavailable = false
                    }
                    guard previewing, !changingPhysicalLens,
                          let frame = camera.lookFrames.latest(),
                          frame.serial != previousSerial || recipe != previousRecipe else {
                        try await Task.sleep(for: .milliseconds(30))
                        continue
                    }
                    let started = ProcessInfo.processInfo.systemUptime
                    let reduced = ProcessInfo.processInfo.isLowPowerModeEnabled ||
                        ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                    let budget = MobileCameraLookBudget(reducedPower: reduced)
                    let geometry = camera.lookGeometry()
                    var result: MobileCameraLookResult
                    do {
                        if mode == .approximate {
                            result = try await fastLookEngine.render(frame, angle: geometry.angle, mirrored: geometry.mirrored,
                                                                    recipe: recipe, longEdge: reduced ? 640 : 960)
                        } else {
                            result = try await lookEngine.render(frame, angle: geometry.angle, mirrored: geometry.mirrored,
                                                                recipe: recipe, longEdge: budget.longEdge)
                        }
                    } catch {
                        try Task.checkCancellation()
                        // A failed cold table for a detent already passed must
                        // not shut down the preview for the next stock.
                        if lookTaskRequest == request, requestedFilmLook != lookRequest { continue }
                        if mode == .approximate, followsQuickFilmPreview, lookTaskRequest == request {
                            failedFilmLook = requestedFilmLook
                            lookUnavailable = true
                            Logger(subsystem: "com.silverphase.editor", category: "CameraLook")
                                .error("Film choice preview unavailable: \(error.localizedDescription, privacy: .public)")
                            continue
                        }
                        throw error
                    }
                    try Task.checkCancellation()
                    guard lookTaskRequest == request, previewMode == mode else { return }
                    guard requestedFilmLook == lookRequest else { continue }
                    guard result.sourceGeneration == camera.lookFrames.currentGeneration() else { continue }
                    // Discard in-flight look frames made for the previous display angle.
                    // The native preview stays underneath during the transition.
                    guard camera.lookGeometry().angle == geometry.angle else { continue }
                    result.previewAngle = geometry.angle
                    lookFrame = result
                    previousSerial = frame.serial
                    previousRecipe = recipe
                    let pause = max(0.001, (mode == .approximate ? (reduced ? 1.0 / 20 : 1.0 / 30) : budget.interval) - (ProcessInfo.processInfo.systemUptime - started))
                    try await Task.sleep(for: .seconds(pause))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, lookTaskRequest == request, previewMode == mode else { return }
                lookUnavailable = true; lookFrame = nil
                Logger(subsystem: "com.silverphase.editor", category: "CameraLook")
                    .error("Film preview unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
        .task(id: retry) { if canRunCamera && !isLayoutCheck { await startCamera() } }
#else
        .task {
            defer { loadedCameraContext = true }
            let initial = stillRecipe
            let initialFlash = preferredFlash
            do {
                guard let saved = try await SilverphaseCameraCaptureIntent.appContext,
                      stillRecipe == initial, preferredFlash == initialFlash, !shotInProgress else { return }
                // Do not overwrite a choice made while context was loading.
                if let id = saved.filmID, films.contains(where: { $0.id == id }) { filmID = id }
                metering = saved.metering; diffusion = saved.diffusion
                if let size = saved.filmSize {
                    filmFrameID = FilmFrame.all.contains(where: { $0.id == size.frameID }) ? size.frameID : "135"
                    filmSide = FilmSide(rawValue: size.side) ?? .short
                    filmCustomLengthMM = size.resolvedLengthMM
                    filmSizeUnit = size.unit
                }
                halationEnabled = saved.halationEnabled ?? true
                halationAmount = saved.resolvedHalation
                halationMode = saved.halationMode.flatMap { $0 == .off ? nil : $0 } ?? .profile
                if saved.halationMode == .off { halationEnabled = false }
                halationScatter = saved.resolvedHalationScatter
                halationHeadroom = saved.resolvedHalationHeadroom
                grainSublayers = saved.grainSublayers ?? true
                grainSize = saved.resolvedGrainSize
                grainSoftness = saved.resolvedGrainSoftness
                diffusionSpread = saved.resolvedDiffusionSpread
                grainEnabled = saved.grainEnabled ?? true
                grainMultiplier = saved.resolvedGrain
                diffusionStrength = saved.resolvedDiffusion
                outputAspect = saved.outputAspect ?? .original
                prefersRAW = saved.prefersRAW ?? MobileCameraRecipe.defaultPrefersRAW
                prefers12MP = saved.prefers12MP ?? MobileCameraRecipe.defaultPrefers12MP
                preferredFlash = saved.preferredFlash ?? .off
            } catch {
                Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                    .notice("Using default camera preferences; app context unavailable")
            }
        }
        .task(id: hasMountedViewfinder && loadedCameraContext ? retry : nil) {
            if hasMountedViewfinder && loadedCameraContext && !isLayoutCheck { await startCamera() }
        }
#endif
        .task(id: configuration?.apertureSession) {
            if !isLayoutCheck { await observeFlashAvailability() }
        }
        .task(id: configuration?.apertureSession) {
            if !isLayoutCheck { await observeLensAperture() }
        }
        .task(id: canRunCamera) {
            if canRunCamera && !isLayoutCheck { await trackDeviceOrientation() }
        }
        .onChange(of: controlRotationTarget, initial: true) { _, target in
            controlRotation += (target - controlRotation).remainder(dividingBy: 360)
        }
#if SILVERPHASE_APP
        // Drive the cheap finder reveal from the camera lifetime rather
        // than a replaceable viewfinder subtree (which can disappear mid-shot).
        .task(id: finderPrint == nil ? nil : revealLifetime.captureID) {
            guard finderPrint != nil, !landingPhoto, let captureID = revealLifetime.captureID else { return }
#if DEBUG
            let elapsed = ProcessInfo.processInfo.systemUptime - shutterStartedAt
            Logger(subsystem: "com.silverphase.editor", category: "CameraLatency")
                .debug("Shutter to finder animation start \(elapsed, format: .fixed(precision: 3)) s")
#endif
            withAnimation(.easeOut(duration: 0.68)) { finderProgress = 1 }
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard !Task.isCancelled else { return }
            landReveal(captureID)
        }
        .task(id: landingPhoto ? revealLifetime.captureID : nil) {
            guard landingPhoto, let captureID = revealLifetime.captureID else { return }
            // Allow the flying image to appear at the preview anchor before moving it.
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            guard !Task.isCancelled, revealLifetime.permits(captureID),
                  let print = finderPrint ?? reveal?.image else { return }
            withAnimation(.easeInOut(duration: 0.28), completionCriteria: .logicallyComplete) {
                photoAtThumbnail = true
            } completion: {
                guard photoAtThumbnail, revealLifetime.permits(captureID) else { return }
                thumbnail.land(print, captureID: captureID)
                finishReveal(captureID)
            }
        }
#endif
        .task(id: previewing && switchFrame != nil) {
            guard previewing, switchFrame != nil else { return }
            while !Task.isCancelled {
                if await camera.hasSettledPreview() {
#if SILVERPHASE_APP
                    guard MobileCameraPreviewTransition.canReveal(mode: previewMode, unavailable: lookUnavailable || writes.restrictOverlap || !recoveryHasHeadroom,
                        result: lookFrame, recipe: previewRecipe, frozenGeneration: frozenSwitchGeneration,
                        currentGeneration: camera.lookFrames.currentGeneration()) else {
                        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                        continue
                    }
#endif
                    // Give the preview layer time to present the newly delivered frames.
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, previewing else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { switchFrame = nil }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
#if SILVERPHASE_APP
        .onChange(of: reduceMotion) { _, reduced in if reduced { cancelReveal() } }
        .onChange(of: previewing) { _, visible in
            if visible { _ = settleNativeResume() }
            else { cancelReveal() }
        }
        .onChange(of: isReviewingPhoto) { _, reviewing in
            if reviewing {
                nativeResumePending = false
                nativeResumeAwaitingStart = false
                stopCamera()
            } else if canRunCamera {
                requestNativeResume(startImmediately: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                measuredCapturePose = nil
                nativeResumePending = false
                nativeResumeAwaitingStart = false
                cancelReveal()
            }
            if phase == .active {
                let wasPaused = nativeScenePausedCapture
                // Scene state is independent of the picker/full-screen photo
                // cover. A foreground photo review must clear the pause too,
                // without starting the sensor until the review is dismissed.
                nativeScenePausedCapture = false
                nativeResumeFailed = false
                if canRunCamera {
                    // A queued stop may not have reached AVFoundation yet.
                    // Enqueue a start after a real background transition.
                    if wasPaused || !settleNativeResume() {
                        requestNativeResume(startImmediately: wasPaused || configuration == nil || !camera.session.isRunning)
                    }
                }
            } else if phase == .background {
                // Pause the capture graph, but keep the preview layer bound on
                // Duo. This is independent of the persisted Photos writer.
                nativeScenePausedCapture = true
                stopCamera(keepingPreview: followsInterface)
            }
        }
        .task(id: nativeResumePending && canRunCamera ? nativeResumeGeneration : nil) {
            guard nativeResumePending, canRunCamera else { return }
            // Normal foreground interruptions end by themselves. Try a single
            // explicit restart if AVFoundation stays stuck after the grace period.
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard nativeResumePending, canRunCamera, !settleNativeResume() else { return }
            stopCamera(keepingPreview: followsInterface)
            nativeResumeStartRequested = true
            nativeResumeAwaitingStart = true
            retry += 1
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard nativeResumePending, canRunCamera, !settleNativeResume() else { return }
            nativeResumePending = false
            nativeResumeFailed = true
            nativeResumeAwaitingStart = false
            issue = nativeResumeError ?? T("The camera is not ready yet. Try again.", "相机尚未准备好，请重试。", "相機尚未準備好，請重試。")
        }
#endif
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && panel.usesFinder { panel = .closed }
        }
        .onChange(of: issue) { _, error in
            if error != nil && panel.usesFinder { panel = .closed }
        }
        .onDisappear { stopCamera() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification, object: camera.session).receive(on: DispatchQueue.main)) { notification in
#if SILVERPHASE_APP
            // A delayed background interruption can arrive after the session
            // has already resumed. Prefer current graph state to the old event.
            if canRunCamera, settleNativeResume() { return }
            cancelReveal()
            nativeSceneInterrupted = true
            previewing = false
            if canRunCamera { requestNativeResume() }
#else
            sessionInterrupted = true
            let reason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue ?? -1
            if reason == AVCaptureSession.InterruptionReason.videoDeviceInUseByAnotherClient.rawValue,
               !attemptedContentionRecovery {
                attemptedContentionRecovery = true
                contentionRecoveryPending = true
            }
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera").notice("Capture interrupted, reason: \(reason)")
#endif
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.interruptionEndedNotification, object: camera.session).receive(on: DispatchQueue.main)) { _ in
#if SILVERPHASE_APP
            nativeSceneInterrupted = false
            nativeResumeFailed = false
            if canRunCamera, !settleNativeResume() {
                requestNativeResume(startImmediately: configuration == nil || !camera.session.isRunning)
            }
#else
            sessionInterrupted = false
            issue = nil
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                .notice("Capture interruption ended, running: \(camera.session.isRunning), configured: \(configuration != nil)")
            if !contentionRecoveryPending, configuration == nil || !camera.session.isRunning { retry += 1 }
#endif
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.runtimeErrorNotification, object: camera.session).receive(on: DispatchQueue.main)) { notification in
#if SILVERPHASE_APP
            cancelReveal()
            nativeSceneInterrupted = true
            previewing = false
            if canRunCamera { requestNativeResume(startImmediately: !nativeResumePending) }
#else
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                .notice("Capture runtime error: \(error?.code ?? 0)")
            if error?.domain == AVFoundationErrorDomain,
               error?.code == AVError.Code.mediaServicesWereReset.rawValue,
               recoverLockedCameraOnce() { return }
            configuration = nil
            previewing = false
            issue = T("The camera stopped. Try again.", "相机运行中断，请重试", "相機執行中斷，請重試")
#endif
        }
        .alert(T("Camera", "相机", "相機"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(T("OK", "好", "好")) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var finderToolOrientation: CameraControlOrientation {
        CameraControlOrientation(rotation: finderToolRotation, animated: !reduceMotion)
    }

    private var controlOrientation: CameraControlOrientation {
        CameraControlOrientation(rotation: controlRotation, animated: !reduceMotion)
    }

    private func topControls(statusTrailingInset: CGFloat = 0) -> some View {
        HStack(spacing: EditorDesign.unit * 2) {
            Button(action: returnFromCamera) {
                Image(systemName: "chevron.left")
                    .foregroundStyle(.white)
                    .modifier(controlOrientation)
                    .frame(width: Self.controlDiameter, height: Self.controlDiameter)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Back to Library", "返回图库", "返回圖庫"))
            .accessibilityIdentifier("camera.back")
            .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
            .fixedSize(horizontal: true, vertical: true)
            .layoutPriority(1)
            .disabled(libraryBusy)
            CameraStatusStrip(items: cameraStatusItems, rotation: controlRotation, animated: !reduceMotion) {
                presentPanel($0)
            }
            .padding(.trailing, statusTrailingInset)
        }
        // The header consumes the entire existing panel proposal. The
        // fixed back button takes its actual width; the status strip receives
        // every remaining point after any actual right-side system reserve.
        // Only the fully unfolded landscape caller supplies that reserve.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.dockHorizontalInset)
        .padding(.top, 4)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var flashIcon: String {
        effectiveFlash == .off ? "bolt.slash" : effectiveFlash == .auto ? "bolt.badge.automatic" : "bolt.fill"
    }

    private var effectiveFlash: AVCaptureDevice.FlashMode {
        preferredFlash.effective(supported: supportedFlashModes.map(MobileCameraFlashPreference.init),
                                 hardwareAvailable: liveFlashAvailable).captureMode
    }

    private var aspectStatus: String {
        outputAspect == .original ? nativeAspectLabel : outputAspect.rawValue
    }

    private var cameraStatusItems: [CameraStatusItem] {
        var items: [CameraStatusItem] = []
        let editable = !shotInProgress && !showingCameraModal
        // A capture-state status is not a comprehensive settings list.
        // Grain, guides and film metering remain in the quick-controls panel.
        // Halation is intentionally useful for a film photographer, both
        // when following the stock and when explicitly changed.
        if diffusion != .off {
            items.append(.init(destination: .diffusion, identifier: "camera.status.diffusion",
                               title: diffusionTitle, value: diffusion.title,
                               glyph: .symbol("camera.filters"), active: true, enabled: editable, priority: .creative))
        }
        if cameraApertureStops.count >= 2 {
            let manual = selectedCameraAperture != nil
            let number = (selectedCameraAperture ?? observedCameraAperture).map(apertureTitle)
            let auto = T("Auto", "自动", "自動")
            let glyph: CameraStatusItem.Glyph = number.map { .text($0) } ?? .symbol("camera.aperture")
            items.append(.init(destination: .aperture, identifier: "camera.status.aperture",
                               title: T("Aperture", "光圈", "光圈"),
                               value: manual ? (number ?? auto) : auto + (number.map { " · " + $0 } ?? ""),
                               glyph: glyph, detail: manual ? nil : auto, active: manual,
                               enabled: editable && cameraAvailable && !focusLocked, priority: .aperture))
        }
        if film != nil {
            let mode = selectedHalation
            let customized = mode != .profile || abs(halationAmount - 1) > 0.0001 ||
                abs(halationScatter - 1) > 0.0001 ||
                (film?.id == "cinestill_800t" && abs(halationHeadroom - 4) > 0.0001)
            let shortMode = mode == .profile ? T("Film", "胶片", "膠片") :
                mode == .weak ? T("Med.", "中", "中") : mode.title
            items.append(.init(destination: .halation, identifier: "camera.status.halation",
                               title: halationTitle, value: mode.title,
                               glyph: .halation(enabled: halationEnabled), detail: shortMode,
                               active: customized, enabled: editable,
                               priority: customized ? .halationAdjusted : .halationDefault))
        }
        if exposure != 0 {
            // Retain hundredths only when the fine ruler actually set them.
            // A nonzero chip can never display as zero.
            let ev = exposure.formatted(.number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(1...2)))
            items.append(.init(destination: .exposure, identifier: "camera.status.exposure",
                               title: exposureTitle, value: ev + " EV",
                               glyph: .text(ev), detail: "EV", active: true, enabled: editable, priority: .exposure))
        }
#if SILVERPHASE_APP
        if let preview = previewAttentionItem(editable: editable) { items.append(preview) }
#endif
        // Show only an armed/automatic, supported flash. "Off" is not an
        // active exposure condition and need not permanently take a slot.
        let mode = effectiveFlash
        if supportedFlashModes.count >= 2 && mode != .off {
            items.append(.init(destination: .flash, identifier: "camera.status.flash",
                               title: T("Flash", "闪光灯", "閃光燈"), value: flashTitle(mode),
                               glyph: .symbol(mode == .auto ? "bolt.badge.automatic" : "bolt.fill"),
                               active: true, enabled: editable && ready, priority: .flash))
        } else if flashTemporarilyUnavailable && preferredFlash != .off {
            // Genuine degradation of a selected flash mode matters before
            // the next exposure. The user can explicitly turn it off here.
            items.append(.init(destination: .flash, identifier: "camera.status.flash",
                               title: T("Flash", "闪光灯", "閃光燈"),
                               value: T("Temporarily unavailable", "暂时不可用", "暫時不可用"),
                               glyph: .symbol("bolt.slash"), active: true, enabled: editable && ready, priority: .flash))
        }
        let ratioValue = outputAspect == .original
            ? T("Original ratio", "原始比例", "原始比例") + " · " + aspectStatus : aspectStatus
        items.append(.init(destination: .aspect, identifier: "camera.status.aspect",
                           title: T("Output aspect ratio", "直出比例", "直出比例"), value: ratioValue,
                           glyph: .text(aspectStatus), active: outputAspect != .original,
                           enabled: editable, priority: .aspect))
        if let format = updatedCaptureFormat ?? quickFormat {
            // The actual session format wins over the requested preference,
            // e.g. portrait/unsupported RAW capability or memory fallback.
            let raw = format == .proRAW || format == .bayer
            let fallback = prefersRAW && !raw
            let mp = updatedCaptureMegapixels ?? configuration?.photoMegapixels
            let resolution = mp.flatMap { $0.isFinite && $0 > 0 ? String(Int($0.rounded())) + "MP" : nil }
            let summary = format.rawValue + (resolution.map { " · " + $0 } ?? "")
                + (fallback ? " · " + T("RAW unavailable", "RAW 不可用", "RAW 不可用") : "")
                + (updatingCaptureMode ? " · " + T("Updating", "正在切换", "正在切換") : "")
            items.append(.init(destination: .format, identifier: "camera.status.format",
                               title: T("Capture format", "拍摄格式", "拍攝格式"), value: summary,
                               glyph: .text(format.rawValue), detail: updatingCaptureMode ? "…" : resolution,
                               active: fallback, enabled: editable && !captureFormatChangesBlocked, priority: .format))
        }
        return items
    }

#if SILVERPHASE_APP
    private func previewAttentionItem(editable: Bool) -> CameraStatusItem? {
        // A selected normal preview (or deliberately disabled preview) is
        // not a permanent status. Only degradation after the camera has
        // become usable matters; do not surface routine startup/capture.
        guard showsFilmPreview, canRunCamera, configuration != nil, previewing,
              !switching, !updatingCaptureMode, switchFrame == nil, !shotInProgress else { return nil }
        let title = T("Live film preview", "实时胶片取景", "即時膠片取景")
        if lookUnavailable {
            return .init(destination: .preview, identifier: "camera.look-status", title: title,
                         value: T("Raw viewfinder · preview unavailable", "原始取景 · 预览不可用", "原始取景 · 預覽不可用"),
                         glyph: .symbol("exclamationmark.triangle"), active: true,
                         enabled: editable, priority: .previewFailure)
        }
        if writes.restrictOverlap || !recoveryHasHeadroom {
            return .init(destination: .preview, identifier: "camera.look-status", title: title,
                         value: T("Film preview paused", "胶片预览暂停", "膠片預覽暫停"),
                         glyph: .symbol("pause.circle"), enabled: editable, priority: .previewPaused)
        }
        return nil
    }
#endif

    private var quickButton: some View {
        Button { presentPanel(.grid) } label: {
            // Six dots on the same horizontal axis as the shutter.
            VStack(spacing: 4) {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 5, height: 5) }
                    }
                }
            }
            .foregroundStyle(.white)
            .modifier(controlOrientation)
            .frame(width: Self.controlDiameter, height: Self.controlDiameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
        .fixedSize(horizontal: true, vertical: true)
        .layoutPriority(1)
        .disabled(shotInProgress)
        .accessibilityLabel(controlsTitle)
        .accessibilityIdentifier("camera.options")
    }

    private func presentPanel(_ destination: CameraPanel) {
        guard !shotInProgress, !showingFilms else { return }
        setCameraPanel(destination)
    }

    private func setCameraPanel(_ destination: CameraPanel) {
#if SILVERPHASE_APP
        if destination != panel && (destination == .films || showingFilms ||
                                     destination.usesFinder && !showingCameraModal) {
            filmPreviewSelection.reset()
        }
#endif
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
            if destination != panel { detailContentHeight = 0 }
            panel = destination
        }
    }

    @State private var detailContentHeight: CGFloat = 0
    @State private var quickHeaderHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .subheadline) private var quickTileMinimumWidth: CGFloat = 98

    private func quickPanel(columns: Int) -> some View {
        VStack(spacing: 0) {
            // Match the film picker's own heading and close button layout.
            HStack(spacing: EditorDesign.unit * 2) {
                if panel != .grid {
                    Button { setCameraPanel(.grid) } label: {
                        HStack(spacing: EditorDesign.unit * 2) {
                            Image(systemName: "chevron.left").font(EditorDesign.sectionTitle)
                            Text(cameraPanelTitle).font(EditorDesign.panelTitle).lineLimit(1)
                        }
                        .frame(minWidth: EditorDesign.hitSize, minHeight: EditorDesign.hitSize, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(controlsTitle)
                    .accessibilityValue(cameraPanelTitle)
                    .accessibilityIdentifier("camera.quick.back")
                } else {
                    Text(cameraPanelTitle)
                        .font(EditorDesign.panelTitle).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: EditorDesign.unit)
                Button { setCameraPanel(.closed) } label: {
                    Image(systemName: "xmark").font(EditorDesign.sectionTitle)
                        .frame(width: EditorDesign.hitSize, height: EditorDesign.hitSize, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(T("Close", "关闭", "關閉"))
                .accessibilityIdentifier("camera.quick.close")
            }
            .padding(.horizontal, EditorDesign.contentInset)
            .padding(.top, EditorDesign.unit * 2)
            .padding(.bottom, EditorDesign.unit * 2)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { quickHeaderHeight = $0 }
            ScrollView {
                Group {
                    if panel == .grid { AnyView(quickGrid(columns: columns)) }
                    else { AnyView(adjustmentPanel) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, EditorDesign.contentInset)
                .padding(.bottom, panel == .grid ? EditorDesign.contentInset : EditorDesign.gutter)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    if panel.usesFinder && panel != .grid { detailContentHeight = $0 }
                }
            }
            .scrollIndicators(.automatic)
            .accessibilityIdentifier("camera.quick.scroll")
            .id(panel)
        }
        .buttonStyle(.plain)
        .tint(MobileStyle.accent)
        .foregroundStyle(.white)
        .disabled(shotInProgress)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.quick.sheet")
    }

    private var cameraPanelTitle: String {
        switch panel {
        case .aperture: T("Aperture", "光圈", "光圈")
        case .halation: halationTitle
        case .grain: grainTitle
        case .diffusion: diffusionTitle
        case .exposure: exposureTitle
        case .flash: T("Flash", "闪光灯", "閃光燈")
        case .aspect: T("Output aspect ratio", "直出比例", "直出比例")
        case .format: T("Capture format", "拍摄格式", "拍攝格式")
        case .filmSize: filmSizeTitle
        case .metering: T("Metering", "测光", "測光")
        case .composition: T("Composition aids", "构图辅助", "構圖輔助")
        case .preview: T("Live film preview", "实时胶片取景", "即時膠片取景")
        default: controlsTitle
        }
    }
    private var controlsTitle: String { T("Camera controls", "拍摄控制", "拍攝控制") }
    private var halationTitle: String { T("Film Halation", "胶片光晕", "膠片光暈") }
    private var filmSizeTitle: String { T("Film Format", "胶片规格", "膠片規格") }
    private var selectedFilmFrame: FilmFrame {
        FilmFrame.all.first { $0.id == filmFrameID } ?? FilmFrame.named("135")
    }
    private func filmFrameTitle(_ frame: FilmFrame) -> String {
        frame.id == FilmFrame.custom.id ? T("Custom", "自定", "自定") : frame.id
    }
    private var currentFilmSize: MobileCameraFilmSize {
        let frame = selectedFilmFrame
        return MobileCameraFilmSize(frameID: frame.id, side: filmSide.rawValue,
            lengthMM: frame.id == FilmFrame.custom.id ? filmCustomLengthMM : frame.side(filmSide), unit: filmSizeUnit)
    }
    private func selectFilmFrame(_ frame: FilmFrame) {
        if frame.id == FilmFrame.custom.id && selectedFilmFrame.id != FilmFrame.custom.id {
            filmCustomLengthMM = selectedFilmFrame.side(filmSide)
        }
        filmFrameID = frame.id
    }
    private var grainTitle: String { T("Grain", "颗粒", "顆粒") }
    private var diffusionTitle: String { T("Diffusion", "柔光镜", "柔光鏡") }
    private var exposureTitle: String { T("Film Exposure · EV", "胶片曝光 · EV", "膠片曝光 · EV") }
    private var selectedHalation: MobileHalationMode { halationEnabled ? halationMode : .off }
    private func selectHalation(_ mode: MobileHalationMode) {
        halationEnabled = mode != .off
        if mode != .off { halationMode = mode }
    }
    private var filmDefault: String { T("Follow film", "跟随胶片", "跟隨膠片") }
    private var resetTitle: String { T("Reset", "重置", "重設") }

    private func amountTitle(_ enabled: Bool, _ amount: Double) -> String {
        if !enabled { return T("Off", "关闭", "關閉") }
        return amount == 1 ? filmDefault : amount.formatted(.number.precision(.fractionLength(1))) + "×"
    }

    private var quickFormat: MobileCaptureFormat? {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isCameraResumeCheck || isToolbarShutterCheck { return prefersRAW ? .proRAW : .jpeg }
#endif
        return configuration?.format
    }

    private func quickGrid(columns: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: EditorDesign.unit * 2,
                                                   alignment: .top), count: columns), spacing: 22) {
            // Capture settings first, then the creative controls. Use the
            // same tile and circle hierarchy across all supported features.
            AnyView(flashMenu)
            AnyView(outputAspectMenu)
            if let format = quickFormat { AnyView(formatMenu(format)) }
            if cameraApertureStops.count >= 2 { AnyView(apertureButton) }
            AnyView(meteringMenu)
            effectButton(.exposure, id: "camera.exposure", icon: "plusminus", title: T("Film EV", "胶片曝光", "膠片曝光"),
                         value: exposure.formatted(.number.precision(.fractionLength(1...2))), active: exposure != 0)
            AnyView(compositionMenu)
            effectButton(.filmSize, id: "camera.filmSize", icon: "ruler", title: filmSizeTitle,
                         value: filmFrameTitle(selectedFilmFrame), active: selectedFilmFrame.id != "135" || filmSide != .short)
            effectButton(.halation, id: "camera.halation", icon: "", title: halationTitle,
                         value: selectedHalation.title, active: halationEnabled)
            effectButton(.grain, id: "camera.grain", icon: "aqi.medium", title: grainTitle,
                         value: amountTitle(grainEnabled, grainMultiplier), active: grainEnabled)
            effectButton(.diffusion, id: "camera.diffusion", icon: "camera.filters", title: diffusionTitle,
                         value: diffusion.title, active: diffusion != .off)
#if SILVERPHASE_APP
            AnyView(previewMenu)
#endif
        }
    }

    private func effectButton(_ target: CameraPanel, id: String, icon: String, title: String,
                              value: String, active: Bool) -> some View {
        Button { presentPanel(target) } label: {
            CameraQuickTile(icon: icon, title: title, value: value, active: active,
                            halation: target == .halation ? halationEnabled : nil)
        }
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    private func effectRuler(_ title: String, id: String, value: Binding<Double>,
                             range: ClosedRange<Double>, step: Double, baseline: Double = 1,
                             digits: Int = 2) -> some View {
        RulerParameterRow(title: title, value: value, range: range, defaultValue: baseline,
                          fractionDigits: digits, step: step, onInteraction: { _ in },
                          identifier: id + ".ruler", bottomSpacing: 0, onReset: { value.wrappedValue = baseline })
    }

    private func choice<T: Hashable>(_ choices: [T], selection: T,
                                     title: @escaping (T) -> String,
                                     spokenTitle: ((T) -> String)? = nil,
                                     select: @escaping (T) -> Void) -> some View {
        CameraSegmentStrip(options: choices) { option in
            CameraSegmentChoice(title: title(option), spokenTitle: spokenTitle?(option), selected: selection == option) {
                select(option)
            }
        }
    }

    private func meterLabel(_ mode: MobileMeteringMode) -> String {
        switch mode {
        case .sourceBrightness: T("Original", "原片亮度", "原片亮度")
        case .custom: T("Manual", "关闭自动测光", "關閉自動測光")
        case .protect_highlights: T("Highlights", "保护高光", "保護高光")
        case .protect_shadows: T("Shadows", "保护阴影", "保護陰影")
        default: mode.title
        }
    }

    private var aspectRail: some View {
        CameraSegmentStrip(options: MobileCameraAspect.allCases) { aspect in
            let title = aspect == .original ? T("Original", "原始", "原始") : aspect == .xpan ? "XPan 65:24" : aspect.rawValue
            let spoken = aspect == .original ? T("Original ratio", "原始比例", "原始比例") : aspect == .xpan ? "XPan · 65:24" : aspect.rawValue
            CameraRatioSegment(title: title, spokenTitle: spoken, ratio: aspect.ratio(for: viewfinderImageAspect),
                               selected: aspect == outputAspect) { outputAspect = aspect }
        }
        .accessibilityIdentifier("camera.aspect.rail")
    }

    // Match the inspector's documented group rhythm without changing the
    // shared heading or ruler. The enclosing stack provides the first 8pt
    // of a subsequent section's 24pt gap.
    private func detailSection<Content: View>(_ title: String, separated: Bool = true,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: EditorDesign.sectionAfter) {
            ToolSectionTitle(title: title, compact: true, cameraGroup: true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, separated ? EditorDesign.sectionBefore - EditorDesign.parameterSpacing : 0)
    }

    private func detailHelp(_ title: String) -> some View {
        Text(title).font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // The same editor controls, typography and values are used in each
    // detail page, rather than an assortment of transient system menus.
    private var adjustmentPanel: some View {
        VStack(alignment: .leading, spacing: EditorDesign.parameterSpacing) {
            switch panel {
            case .filmSize:
                choice(FilmFrame.all, selection: selectedFilmFrame, title: filmFrameTitle, select: selectFilmFrame)
                    .accessibilityIdentifier("camera.filmSize.frame")
                detailSection(T("Size Basis", "尺寸基准", "尺寸基準")) {
                    choice(FilmSide.allCases, selection: filmSide, title: {
                        $0 == .short ? T("Short", "短边", "短邊") : T("Long", "长边", "長邊")
                    }) { filmSide = $0 }
                        .accessibilityIdentifier("camera.filmSize.side")
                }
                detailSection(T("Length Unit", "长度单位", "長度單位")) {
                    choice(MobileCameraFilmSize.Unit.allCases, selection: filmSizeUnit, title: { $0.rawValue }) {
                        filmSizeUnit = $0
                    }.accessibilityIdentifier("camera.filmSize.unit")
                }
                let factor = filmSizeUnit.factor
                let digits = filmSizeUnit == .inch ? 3 : 1
                let title = T("Reference Size · ", "基准尺寸 · ", "基準尺寸 · ") + filmSizeUnit.rawValue
                if selectedFilmFrame.id == FilmFrame.custom.id {
                    effectRuler(title, id: "camera.filmSize.length",
                        value: Binding(get: { currentFilmSize.resolvedLengthMM / factor },
                                       set: { filmCustomLengthMM = $0 * factor }),
                        range: (4 / factor)...(200 / factor),
                        step: (filmSizeUnit == .inch ? 0.001 : 0.1),
                        baseline: 24 / factor, digits: digits)
                } else {
                    HStack {
                        Text(title).font(EditorDesign.parameter).foregroundStyle(MobileStyle.secondaryText)
                        Spacer()
                        Text((currentFilmSize.resolvedLengthMM / factor).formatted(.number.precision(.fractionLength(digits))))
                            .font(EditorDesign.numericValue).monospacedDigit()
                    }.frame(minHeight: EditorDesign.hitSize)
                }
                detailHelp(T("Controls the physical scale of film effects, not the output aspect ratio.",
                       "控制胶片效果的物理尺度，不改变直出比例。", "控制膠片效果的物理尺度，不改變直出比例。"))
            case .halation:
                choice(MobileHalationMode.allCases, selection: selectedHalation, title: { $0.title }, select: selectHalation)
                if halationEnabled {
                    effectRuler(T("Halation Amount", "光晕强度", "光暈強度"), id: "camera.halation",
                                value: $halationAmount, range: MobileCameraRecipe.halationRange, step: 0.1)
                    if film?.id == "cinestill_800t", selectedHalation == .profile, halationAmount > 0 {
                        effectRuler(T("Highlight Headroom · EV", "高光余量 · EV", "高光餘量 · EV"), id: "camera.halation.headroom",
                                    value: $halationHeadroom, range: 0...8, step: 0.1, baseline: 4)
                    }
                    effectRuler(T("Scatter", "扩散", "擴散"), id: "camera.halation.scatter",
                                value: $halationScatter, range: 0...1, step: 0.1)
                    detailHelp(T("Only native film preview shows halation.", "只有原生引擎预览显示光晕。", "只有原生引擎預覽顯示光暈。"))
                }
            case .grain:
                choice([true, false], selection: grainEnabled, title: {
                    $0 ? T("On", "开启", "開啟") : T("Off", "关闭", "關閉")
                }) { grainEnabled = $0 }
                .accessibilityIdentifier("camera.grain.mode")
                if grainEnabled {
                    if MobileCameraRecipe.supportsGrainSublayers(StockCatalog.canonicalID(film?.id ?? "")) {
                        ParameterFlagRow(title: T("Sub-layers", "分层颗粒", "分層顆粒"), value: $grainSublayers)
                    }
                    effectRuler(T("Grain Amount · ×", "颗粒强度 · 倍率", "顆粒強度 · 倍率"), id: "camera.grain",
                                value: $grainMultiplier, range: MobileCameraRecipe.grainRange, step: 0.1)
                    effectRuler(T("Grain Size · ×", "颗粒大小 · 倍率", "顆粒大小 · 倍率"), id: "camera.grain.size",
                                value: $grainSize, range: 0.5...2, step: 0.1)
                    effectRuler(T("Grain Softness · ×", "颗粒柔化 · 倍率", "顆粒柔化 · 倍率"), id: "camera.grain.softness",
                                value: $grainSoftness, range: 0...2, step: 0.1)
                    detailHelp(T("Grain appears after development.", "颗粒在显影后可见。", "顆粒在顯影後可見。"))
                }
            case .diffusion:
                choice(MobileDiffusionFilter.allCases, selection: diffusion, title: { $0.title }) { diffusion = $0 }
                    .accessibilityIdentifier("camera.diffusion.family")
                if diffusion != .off {
                    effectRuler(T("Diffusion Strength", "柔光强度", "柔光強度"), id: "camera.diffusion",
                                value: $diffusionStrength, range: MobileCameraRecipe.diffusionRange, step: 0.125, baseline: 0.5)
                    effectRuler(T("Diffusion Spread", "扩散范围", "擴散範圍"), id: "camera.diffusion.spread",
                                value: $diffusionSpread, range: 0.5...2, step: 0.1)
                }
            case .aperture:
                if cameraApertureStops.count >= 2 {
                    HStack {
                        CameraSegmentChoice(title: T("Auto", "自动", "自動"), selected: selectedCameraAperture == nil) {
                            selectAperture(nil)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("camera.aperture.auto")
                        Spacer()
                        Text((selectedCameraAperture ?? observedCameraAperture).map(apertureTitle) ?? "—")
                            .font(EditorDesign.numericValue)
                    }
                    apertureRuler(cameraApertureStops)
                        .accessibilityLabel(T("Aperture", "光圈", "光圈"))
                        .accessibilityValue(selectedCameraAperture.map(apertureTitle) ?? T("Auto", "自动", "自動"))
                        .accessibilityIdentifier("camera.aperture.ruler")
                }
            case .exposure:
                effectRuler(T("Compensation · EV", "补偿 · EV", "補償 · EV"), id: "camera.exposure",
                            value: Binding(get: { exposure }, set: {
                                exposure = MobileCameraExposureControl.fine($0, range: MobileCameraRecipe.exposureCompensationRange)
                            }), range: MobileCameraRecipe.exposureCompensationRange, step: 1.0 / 3, baseline: 0)
            case .flash:
                choice([AVCaptureDevice.FlashMode.auto, .on, .off].filter { availableFlashModes.contains($0) },
                       selection: effectiveFlash, title: flashTitle) { mode in
                    if ready && availableFlashModes.contains(mode) { preferredFlash = MobileCameraFlashPreference(mode) }
                }.disabled(!ready)
                if flashTemporarilyUnavailable {
                    detailHelp(T("The flash is temporarily unavailable. Your preferred mode returns when it is ready.",
                           "闪光灯暂时不可用，恢复后将自动使用上次选择的模式。",
                           "閃光燈暫時不可用，恢復後將自動使用上次選擇的模式。"))
                }
            case .aspect:
                aspectRail
            case .format:
                choice([true, false], selection: prefersRAW, title: {
                    $0 ? T("Prefer RAW", "优先 RAW", "優先 RAW") : T("Standard", "标准照片", "標準照片")
                }, spokenTitle: {
                    $0 ? T("Prefer RAW capture", "优先拍摄 RAW", "優先拍攝 RAW") : T("Standard capture", "标准照片", "標準照片")
                }) { updateCapturePreferences(raw: $0, lowResolution: prefers12MP) }
                    .disabled(captureFormatChangesBlocked)
                detailSection(T("Capture resolution", "拍摄分辨率", "拍攝解析度")) {
                    choice([false, true], selection: prefers12MP, title: {
                        $0 ? "12 MP" : T("Highest available", "最高可用", "最高可用")
                    }) { updateCapturePreferences(raw: prefersRAW, lowResolution: $0) }
                        .disabled(captureFormatChangesBlocked)
                }
            case .metering:
                detailSection(T("Exposure Reference", "曝光基准", "曝光基準"), separated: false) {
                    choice([MobileMeteringMode.sourceBrightness, .custom], selection: metering,
                           title: meterLabel, spokenTitle: { $0.title }) { metering = $0 }
                }
                detailSection(T("Automatic Film Metering", "胶片自动测光", "膠片自動測光")) {
                    choice(MobileMeteringMode.allCases.filter(\.usesFilmMeter), selection: metering,
                           title: meterLabel, spokenTitle: { $0.title }) { metering = $0 }
                }
                if !metering.usesFilmMeter {
                    Button { showsFilmExposureHelp = true } label: {
                        Label(T("About the Exposure Reference", "关于曝光基准", "關於曝光基準"), systemImage: "info.circle")
                            .font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
                    }
                    .accessibilityIdentifier("camera.exposure-reference-help")
                }
            case .composition:
                ParameterFlagRow(title: T("Composition grid", "构图网格", "構圖網格"), value: $showsGoldenGrid)
                if showsGoldenGrid {
                    detailSection(T("Grid style", "网格样式", "網格樣式"), separated: false) {
                        choice([false, true], selection: usesGoldenRatio, title: {
                            $0 ? T("Golden ratio", "黄金分割", "黃金分割") : T("Rule of thirds", "三分网格", "三分網格")
                        }) { usesGoldenRatio = $0 }
                    }
                }
                ParameterFlagRow(title: T("Level", "水平仪", "水平儀"), value: $showsLevel)
#if SILVERPHASE_APP
            case .preview:
                choice(MobileCameraPreviewMode.allCases, selection: previewMode, title: { mode in
                    switch mode {
                    case .system: T("System", "系统取景", "系統取景")
                    case .approximate: T("Approximate", "近似预览", "近似預覽")
                    case .native: T("Native", "原生引擎", "原生引擎")
                    }
                }, spokenTitle: { $0.title }) {
                    if canRunCamera { previewMode = $0 }
                }.disabled(!canRunCamera)
                if previewMode == .native {
                    detailHelp(T("Experimental", "实验功能", "實驗功能"))
                } else if previewMode == .system {
                    detailHelp(T("No film effects in viewfinder.", "取景不显示胶片效果。", "取景不顯示膠片效果。"))
                }
#endif
            default: EmptyView()
            }
        }
        .alert(T("Film Exposure", "胶片曝光", "膠片曝光"), isPresented: $showsFilmExposureHelp) {
            Button(T("OK", "好", "好"), role: .cancel) {}
        } message: {
            if metering == .sourceBrightness {
                Text(T("After capture, RAW uses the brightness of its standard rendering as a reference. Other formats keep their input exposure.",
                       "拍摄后，RAW 以标准解码的原片亮度为基准；其他格式沿用原片曝光。",
                       "拍攝後，RAW 以標準解碼的原片亮度為基準；其他格式沿用原片曝光。"))
            } else {
                Text(T("Keeps the input exposure; the system video viewfinder and the RAW-finished photo may differ in brightness.", "保留输入曝光；系统视频取景与 RAW 成片的亮度可能不同。", "保留輸入曝光；系統影片取景與 RAW 成片的亮度可能不同。"))
            }
        }
    }

    private func formatMenu(_ format: MobileCaptureFormat) -> some View {
        let actual = updatedCaptureFormat ?? format
        let status = updatingCaptureMode ? pendingCaptureFormatStatus : actual.rawValue
        return effectButton(.format, id: "camera.format", icon: "photo", title: T("Capture format", "拍摄格式", "拍攝格式"),
                            value: status, active: actual == .proRAW || actual == .bayer)
            .disabled(captureFormatChangesBlocked)
    }

    private var captureFormatChangesBlocked: Bool {
#if SILVERPHASE_APP
        if writes.restrictOverlap || !recoveryHasHeadroom { return true }
#endif
        return !canRunCamera || switching || switchFrame != nil || updatingCaptureMode || updatingAperture ||
            shotInProgress || portraitMode || (!isLayoutCheck && !cameraAvailable)
    }

    private var pendingCaptureFormatStatus: String {
        if prefersRAW { return T("Prefer RAW", "优先 RAW", "優先 RAW") }
        return prefers12MP ? "12 MP" : T("Highest available", "最高可用", "最高可用")
    }

    private var meteringMenu: some View {
        effectButton(.metering, id: "camera.metering", icon: "camera.metering.center.weighted",
                     title: T("Metering", "测光", "測光"), value: metering.title, active: metering.usesFilmMeter)
    }
    private var outputAspectMenu: some View {
        effectButton(.aspect, id: "camera.outputAspect", icon: "aspectratio",
                     title: T("Aspect ratio", "比例", "比例"), value: outputAspect == .original ? T("Original ratio", "原始比例", "原始比例") : outputAspect.rawValue, active: outputAspect != .original)
    }

    private var nativeAspectLabel: String {
        let aspect = max(viewfinderImageAspect, 1 / viewfinderImageAspect)
        if abs(aspect - 4 / 3) < 0.01 { return "4:3" }
        if abs(aspect - 1) < 0.01 { return "1:1" }
        if abs(aspect - 16 / 9) < 0.01 { return "16:9" }
        return "AUTO"
    }

    private var compositionMenu: some View {
        effectButton(.composition, id: "camera.composition", icon: "grid",
                     title: T("Composition aids", "构图辅助", "構圖輔助"), value: "", active: showsGoldenGrid || showsLevel)
    }
#if SILVERPHASE_APP
    private var previewMenu: some View {
        effectButton(.preview, id: "camera.preview", icon: "viewfinder",
                     title: T("Live film preview", "实时胶片取景", "即時膠片取景"), value: previewMode.title, active: showsFilmPreview)
    }
#endif
    private func returnFromCamera() {
#if SILVERPHASE_APP
        dismiss()
#else
        openLibrary()
#endif
    }

    private func captureDock(compactBottomBank: Bool = false) -> some View {
        CameraCaptureDockLayout(preferredGap: compactBottomBank ? 4 : 12) {
            galleryButton.fixedSize(horizontal: true, vertical: true)
            shutterButton
            filmControls(compact: compactBottomBank).fixedSize(horizontal: true, vertical: true)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: Self.dockContentWidth)
        .padding(.horizontal, compactBottomBank ? 4 : Self.dockHorizontalInset)
        .padding(.bottom, 8)
    }

    private func filmControls(compact: Bool) -> some View {
        HStack(alignment: .center, spacing: compact ? MobileCameraDockMetrics.compactGroupSpacing : MobileCameraDockMetrics.standardGroupSpacing) {
#if SILVERPHASE_APP
            filmButton
#endif
            quickButton
        }
        .disabled(shotInProgress)
    }

    private func finderControls(_ configuration: MobileCameraConfiguration,
                                compactBottomBank: Bool = false) -> some View {
        HStack(spacing: 4) {
            flipButton(configuration)
            Spacer(minLength: 0)
            if compactBottomBank || portraitMode {
                // A short right lane must not squash or overrun its fixed-size
                // endpoint buttons if a device exposes additional focal lengths.
                ViewThatFits(in: .horizontal) {
                    lensControls(configuration).fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal) {
                        lensControls(configuration).fixedSize(horizontal: true, vertical: false)
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: Self.controlDiameter)
                }
            } else {
                lensControls(configuration)
            }
            Spacer(minLength: 0)
            if configuration.hasPortraitCamera || portraitMode {
                portraitButton
            } else {
                Color.clear.frame(width: Self.controlDiameter, height: Self.controlDiameter)
            }
        }
        .padding(.horizontal, compactBottomBank ? 4 : 12)
    }

    private var portraitButton: some View {
        Button { setPortraitMode(!portraitMode) } label: {
            Image(systemName: "f.cursive")
                .font(.body.weight(.semibold))
                .foregroundStyle(portraitMode ? MobileStyle.accent : .white)
                .modifier(controlOrientation)
                .frame(width: Self.controlDiameter, height: Self.controlDiameter)
        }
        .buttonStyle(.plain)
        .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
        .fixedSize(horizontal: true, vertical: true)
        .layoutPriority(1)
        .disabled(!ready || focusLocked)
        .accessibilityLabel(T("Portrait mode", "人像模式", "人像模式"))
        .accessibilityAddTraits(portraitMode ? .isSelected : [])
        .accessibilityIdentifier("camera.portrait")
    }

#if SILVERPHASE_APP
    private var reviewPhotoID: UUID? {
        if let latestPhotoID = thumbnail.latestPhotoID, containsPhoto(latestPhotoID) { return latestPhotoID }
        return libraryPhotoID
    }

    private var gallerySaveProgress: String? {
        if originalInFlight || thumbnail.landedPreview != nil {
            return T("Saving the original…", "保存原片…", "儲存原片…")
        }
        if writes.count > 0 || cameraRecoveryInProgress {
            return T("Saving to Photos…", "保存到相册…", "儲存到相簿…")
        }
        return nil
    }

    private var galleryButton: some View {
        Button {
            panel = .closed
            if let id = reviewPhotoID { reviewPhoto(id) }
            else { dismiss() }
        } label: { latestThumbnail }
        .buttonStyle(.plain)
        .accessibilityLabel(reviewPhotoID == nil ? T("Back to Library", "返回图库", "返回圖庫")
                           : T("Review Photo", "查看照片", "檢視照片"))
        .accessibilityIdentifier("camera.latest")
        .accessibilityValue(gallerySaveProgress ?? "")
        .disabled(libraryBusy)
        .overlay(alignment: .bottomTrailing) {
            if gallerySaveProgress != nil {
                ProgressView().controlSize(.mini).tint(.white)
                    .padding(3).background(.black.opacity(0.65), in: Circle())
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .anchorPreference(key: CameraPhotoBounds.self, value: .bounds) { [.thumbnail: $0] }
    }

#else
    private var galleryButton: some View {
        Button(action: openLibrary) {
            Image(systemName: "photo.on.rectangle")
                .foregroundStyle(.white)
                .modifier(controlOrientation)
                .frame(width: Self.controlDiameter, height: Self.controlDiameter)
                .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(T("Unlock and open the library", "解锁并打开图库", "解鎖並開啟圖庫"))
        .accessibilityIdentifier("camera.latest")
        .disabled(shotInProgress)
    }
#endif
    private var shutterButton: some View {
        Button(action: takePhoto) {
            Circle().strokeBorder(.white.opacity(0.75), lineWidth: 1.5)
                .overlay { Circle().fill(.white).padding(5) }
                .overlay {
                    if capturing {
                        ProgressView().tint(.black)
                    }
                }
                .frame(width: Self.shutterDiameter, height: Self.shutterDiameter)
        }
        .buttonStyle(.plain)
        .modifier(ChromeSurface(radius: Self.shutterDiameter / 2, interactive: true))
        .disabled(!ready)
        .opacity(cameraAvailable || capturing ? 1 : 0.45)
        .accessibilityLabel(T("Take Photo", "拍照", "拍照"))
        .accessibilityIdentifier("camera.shutter")
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        .accessibilityValue(toolbarShot)
#endif
    }

#if SILVERPHASE_APP
    private var pickerUsesSceneCoordinates: Bool { !usesInnerCameraLayout }
#endif

    private var pickerSceneRotation: Double {
        // iPad's landscape scene can lay out the catalogue natively. Phones
        // may keep the scene portrait while their camera glyphs follow roll.
        guard UIDevice.current.userInterfaceIdiom != .pad else { return 0 }
#if DEBUG
        if isLayoutCheck,
           let hint = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--camera-picker-test-angle=") }),
           let degrees = Double(hint.split(separator: "=").last ?? "") {
            return degrees
        }
#endif
#if SILVERPHASE_APP
        return controlRotation + (followsInterface && !pinsFoldedControls ? 0 : sceneQuarterTurn)
#else
        return controlRotation + sceneQuarterTurn
#endif
    }

    private func fillsFoldedModalWidth(useScenePanel: Bool) -> Bool {
#if SILVERPHASE_APP
        MobileCameraModalGeometry.fillsFoldedPortraitWidth(folded: fillsPanel,
            inner: usesInnerCameraLayout, rearSelfie: rearSelfieOnHostDisplay,
            scenePanel: useScenePanel,
            sceneTurn: sceneQuarterTurn, pickerTurn: pickerSceneRotation)
#else
        false
#endif
    }

#if SILVERPHASE_APP
    private func foldedPanelTopOcclusions(_ geometry: GeometryProxy) -> [CGRect] {
#if DEBUG && targetEnvironment(simulator)
        if isFoldedModalLayoutCheck {
            // Emulate the occupied upper portion of the folded status rail,
            // not the full-height excluded safe-area strip.
            return [CGRect(x: max(0, geometry.size.width - 72), y: 0,
                           width: 72, height: geometry.size.height * 0.30)]
        }
#endif
        return workspaceExclusions(geometry)
    }
#endif

    // The original film picker is the one presentation system for both panels.
    // Keep the same scene-vs-inner selection, rotation, clipping and hinge bounds.
    private func cameraModalOverlay(useScenePanel: Bool) -> some View {
        let fillsFoldedWidth = fillsFoldedModalWidth(useScenePanel: useScenePanel)
        return ZStack {
            if showingCameraModal {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { setCameraPanel(.closed) }
                    .accessibilityHidden(true)
                    .ignoresSafeArea(.container)
                    .transition(.identity)
            }
            GeometryReader { geometry in
#if SILVERPHASE_APP
                let panel = useScenePanel ? CGRect(origin: .zero, size: geometry.size) : activeCameraPanel(geometry)
#else
                let panel = CGRect(origin: .zero, size: geometry.size)
#endif
                let layout = MobileCameraCanvasGeometry(viewport: panel.size,
                    interfaceQuarterTurn: useScenePanel ? pickerSceneRotation : 0)
                let columns = MobileCameraModalGeometry.quickControlColumns(
                    usableWidth: layout.contentSize.width - 2 * (Self.modalHorizontalInset + EditorDesign.contentInset),
                    adaptive: fillsFoldedWidth, minimumTileWidth: max(98, quickTileMinimumWidth),
                    gap: EditorDesign.unit * 2)
#if SILVERPHASE_APP
                let statusOcclusions = fillsFoldedWidth ? foldedPanelTopOcclusions(geometry) : []
#else
                let statusOcclusions: [CGRect] = []
#endif
                ZStack(alignment: .bottom) {
                    if showingCameraModal {
                        cameraModalSurface(viewport: layout.contentSize, fillsFoldedWidth: fillsFoldedWidth,
                                           topOcclusions: statusOcclusions) {
#if SILVERPHASE_APP
                            if showingFilms { AnyView(filmPicker) }
                            else { AnyView(quickPanel(columns: columns)) }
#else
                            AnyView(quickPanel(columns: columns))
#endif
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(width: layout.contentSize.width, height: layout.contentSize.height, alignment: .bottom)
                .clipped()
                .rotationEffect(.degrees(layout.rotation))
                .position(x: panel.midX, y: panel.midY)
            }
            .ignoresSafeArea(.container, edges: fillsFoldedWidth || (!useScenePanel && fillsPanel) ? .horizontal : [])
        }
        // During dismissal the visual transition may remain briefly, but
        // neither the old picker nor its backdrop should accept touches.
        .allowsHitTesting(showingCameraModal)
    }

    private static let modalHorizontalInset = EditorDesign.unit * 2

    // Both camera modal destinations use the same glass, motion, maximum
    // height and side-rail policy. Detail pages retain their fitted height.
    private func cameraModalSurface<Content: View>(viewport: CGSize, fillsFoldedWidth: Bool,
                                                    topOcclusions: [CGRect],
                                                    @ViewBuilder content: () -> Content) -> some View {
        let maximum = MobileCameraModalGeometry.maximumHeight(in: viewport,
            fillsFoldedWidth: fillsFoldedWidth, topOcclusions: topOcclusions)
        let measured = detailContentHeight + quickHeaderHeight
        let fitted = panel.usesFinder && panel != .grid && measured > quickHeaderHeight && quickHeaderHeight > 0
            ? min(maximum, measured) : maximum
        return content()
            .frame(maxWidth: fillsFoldedWidth ? .infinity : 470)
            .frame(height: fitted)
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: fitted)
            .background {
                Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture {}
                    .accessibilityHidden(true)
            }
            .modifier(ChromeSurface(radius: 30, containsGlass: true))
            .padding(.horizontal, Self.modalHorizontalInset)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { setCameraPanel(.closed) }
    }

#if SILVERPHASE_APP
    private func setFilmPicker(_ visible: Bool) {
        setCameraPanel(visible ? .films : .closed)
    }

    private var filmPicker: some View {
        MobileFilmPickerGrid(stocks: films, selectedID: film?.id, cancel: { setFilmPicker(false) }, select: { stock in
            filmID = stock.id
            setFilmPicker(false)
        }, identifier: "camera.film-picker")
    }

    private var filmButton: some View {
        Button { setFilmPicker(true) } label: { filmButtonLabel }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: true)
        .layoutPriority(1)
        .disabled(shotInProgress || films.isEmpty)
        .accessibilityLabel(T("Choose Film", "选择胶片", "選擇膠片"))
        .accessibilityValue(film?.name ?? "")
        .accessibilityIdentifier("camera.film")
    }

    private var filmButtonLabel: some View {
        Image(systemName: "film")
            .font(.title3)
            .foregroundStyle(.white)
            .modifier(controlOrientation)
            .frame(width: Self.controlDiameter, height: Self.controlDiameter)
            .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
    }

    private var latestThumbnail: some View {
        Group {
            if let provisional = thumbnail.landedPreview {
                Image(decorative: provisional, scale: 1)
                    .resizable().scaledToFill()
            } else if let latestPhotoID = thumbnail.latestPhotoID, containsPhoto(latestPhotoID),
                      let latestPreview = thumbnail.latestPreview {
                Image(decorative: latestPreview, scale: 1)
                    .resizable().scaledToFill()
            } else if writes.count == 0, !capturing, let id = reviewPhotoID, let thumbnail = thumbnailForPhoto(id) {
                FilmstripThumbnail(url: thumbnail, fillsFrame: true)
            } else {
                Image(systemName: "photo.on.rectangle").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.12))
            }
        }
        .frame(width: Self.controlDiameter, height: Self.controlDiameter)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1) }
        .modifier(controlOrientation)
        .opacity(reveal == nil && finderPrint == nil ? 1 : 0)
    }

#endif
    private var previewHardwareShutterEnabled: Bool {
#if SILVERPHASE_APP
        // Keep the hardware interaction installed while the iris moves.
        // takePhoto still checks ready before it starts a capture.
        cameraAvailable && !showingFilms
#else
        // Register on the live viewfinder, including while its first frame arrives.
        true
#endif
    }

    private func rearSelfieChanged(_ value: Bool) {
#if SILVERPHASE_APP
        rearSelfieOnHostDisplay = value
#endif
    }

    private var viewfinderImageAspect: CGFloat {
        let captureAspect = (followsInterface ? configuration?.photoAspect : configuration?.aspect) ?? 4.0 / 3.0
        return configuration?.frontFraming?.aspect
            ?? MobileCameraViewfinderGeometry.orientedAspect(captureAspect, angle: previewAngle)
    }

    private func viewfinder(fillsPanel: Bool, tabletop: Bool = false, fillsRightLane: Bool = false) -> some View {
        GeometryReader { proxy in
            let tableauFill = tabletop && MobileCameraViewfinderGeometry.tabletopCanFill(
                canvas: proxy.size, aspect: viewfinderImageAspect
            )
            let fill = fillsRightLane || ((fillsPanel || tableauFill) && configuration?.frontFraming == nil)
            // Preserve each device's panel and control layout. Only the optical
            // aperture changes. Aspect-fill crops the live, frozen and switch
            // images together, including the preview layer's focus coordinates.
            let imageSize = MobileCameraViewfinderGeometry.imageSize(in: proxy.size, aspect: viewfinderImageAspect,
                                                                     fillsPanel: fill, outputAspect: outputAspect)
            ZStack {
#if SILVERPHASE_APP
                let previewDevice = preparingUltraWidePreview ?? configuration?.device
                let canMountPreview = !changingPhysicalLens || preparingUltraWidePreview != nil
#else
                // Mount the preview layer and hardware interaction before starting the session.
                let previewDevice = configuration?.device ?? lens.physicalLens.findDevice()
                let canMountPreview = !changingPhysicalLens
#endif
                if let previewDevice {
                    let width = imageSize.width, height = imageSize.height
                    ZStack {
                        MobileStyle.canvas
                        if canMountPreview {
                            MobileCameraPreview(camera: camera, device: previewDevice,
                                                previewAngle: $previewAngle, previewing: $previewing,
                                                mirrored: lens == .front && mirrorsFrontCamera,
                                                hardwareShutterEnabled: previewHardwareShutterEnabled, shutter: takePhoto,
                                                canAdjustExposure: ready && focusPoint != nil && !focusLocked,
                                                exposureRotation: focusRotation,
                                                rearSelfieChanged: rearSelfieChanged,
                                                focusDevicePoint: focusDevicePoint,
                                                focusProjection: updateFocusProjection,
                                                focus: focus, adjustExposure: dragExposure)
                                .id(previewDevice.uniqueID)
#if SILVERPHASE_APP
                                .overlay {
                                    if let lookFrame = displayedLookFrame {
                                        Image(decorative: lookFrame.image, scale: 1).resizable().scaledToFill()
                                            .frame(width: width, height: height).clipped()
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
#endif
#if !SILVERPHASE_APP
                                .onAppear { hasMountedViewfinder = true }
#else
                                .opacity(previewing || switchFrame != nil ? 1 : 0)
#endif
                                .accessibilityHidden(true)
                        }
#if SILVERPHASE_APP
                        let showsLensPlaceholder = changingPhysicalLens || !previewing
#else
                        let showsLensPlaceholder = changingPhysicalLens
#endif
                        if showsLensPlaceholder && switchFrame == nil {
                            Text(lens.title).font(.headline).foregroundStyle(.secondary)
                                .modifier(AdjustmentNumberTransition(value: nil, label: lens.title))
                                .modifier(finderToolOrientation)
                        }
                    }
                    .frame(width: width, height: height)
                    .overlay {
                        if let switchFrame {
                            Image(decorative: switchFrame, scale: 1).resizable().scaledToFill()
                                .frame(width: width, height: height)
                                .transition(.opacity)
                                .accessibilityHidden(true)
                                .allowsHitTesting(false)
                        }
                    }
                    .clipped()
                    .overlay {
                        if previewing && !changingPhysicalLens {
                            compositionGuides
                            focusIndicator
                        }
                    }
#if SILVERPHASE_APP
                    .overlay {
                        if let finderPrint {
                            finderDevelopment(finderPrint, size: imageSize,
                                              full: usesFullOuterAperture || fillsRightLane || (tabletop && fill))
                        } else if usesFullOuterAperture, let reveal {
                            developedPrint(reveal, in: imageSize, sharedAperture: true, cover: true,
                                           squareCorners: true, fullPreviewAnchor: true)
                        }
                    }
#endif
#if !SILVERPHASE_APP
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                            .notice("Viewfinder layout: \(String(describing: frame), privacy: .public)")
                    }
                    .overlay {
                        if let development = lockedDevelopment {
                            let scale = max(width / CGFloat(development.print.width),
                                            height / CGFloat(development.print.height))
                            MobileDevelopmentView(assets: development, running: true, playbackRate: 1.2) {
                                if lockedDevelopment?.id == development.id { lockedDevelopment = nil }
                            }
                            .id(development.id)
                            .frame(width: CGFloat(development.print.width) * scale,
                                   height: CGFloat(development.print.height) * scale)
                            .frame(width: width, height: height)
                            .clipped()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
#endif
#if SILVERPHASE_APP
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: previewing)
#endif
                }
                if let issue {
                    VStack(spacing: 12) {
                        Text(issue).multilineTextAlignment(.center)
                        Button(T("Retry", "重试", "重試"), action: retryCamera).buttonStyle(.bordered)
                    }.padding().background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                } else if configuration == nil {
                    if !shotInProgress && !isLayoutCheck {
                        ProgressView(T("Opening the camera", "正在打开相机", "正在開啟相機")).modifier(finderToolOrientation)
                    }
                }
#if SILVERPHASE_APP
                if !usesFullOuterAperture, let reveal {
                    let shared = tabletop || fillsRightLane || outputAspect != .original
                    developedPrint(reveal, in: shared ? imageSize : proxy.size, sharedAperture: shared,
                                   cover: outputAspect != .original || fillsRightLane || (tabletop ? fill : fillsPanel),
                                   squareCorners: fillsPanel || fillsRightLane || (tabletop && fill),
                                   fullPreviewAnchor: (tabletop && fill) || fillsRightLane)
                }
#endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

#if SILVERPHASE_APP
    // Animate the already oriented, display-referred finder. This surface
    // never enters the document, the RAW brightness fit or the Photos writer.
    private func finderDevelopment(_ frame: CGImage, size: CGSize, full: Bool) -> some View {
        let captureID = revealLifetime.captureID
        return Image(decorative: frame, scale: 1).resizable().scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
            .saturation(finderProgress)
            .contrast(0.12 + 0.88 * finderProgress)
            .brightness(0.41 * (1 - finderProgress))
            .opacity(landingPhoto ? 0 : 1)
            .anchorPreference(key: CameraPhotoBounds.self, value: .bounds) {
                [full ? .fullPreview : .preview: $0]
            }
            .allowsHitTesting(false)
            .accessibilityLabel(T("Development preview", "显影预览", "顯影預覽"))
            .onDisappear {
                if let captureID { finishReveal(captureID) }
            }
    }

    /// Pixels and the landing transition use the anchor produced here. For the
    /// outer display this is attached to the actual viewfinder, not the panel.
    private func developedPrint(_ reveal: MobileCameraDevelopment, in envelope: CGSize, sharedAperture: Bool,
                                cover: Bool, squareCorners: Bool, fullPreviewAnchor: Bool) -> some View {
        let ratio = CGFloat(reveal.image.width) / CGFloat(reveal.image.height)
        let captureID = revealLifetime.captureID
        return MobileCameraPrintSurface(envelope: envelope, aspect: ratio, rotation: revealRotation,
                                      sharedAperture: sharedAperture, cover: cover, squareCorners: squareCorners) {
            if landingPhoto {
                Color.clear
            } else if let animation = reveal.animation {
                MobileDevelopmentView(assets: animation, running: true, playbackRate: 2.4) {
                    if let captureID { landReveal(captureID) }
                }
                    .padding(-1 / max(1, displayScale))
            } else {
                Image(decorative: reveal.image, scale: 1).resizable()
                    .opacity(revealOpacity)
                    .background(MobileStyle.canvas)
                    .task {
                        withAnimation(.easeOut(duration: 0.15)) { revealOpacity = 1 }
                        do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                        if let captureID { landReveal(captureID) }
                    }
            }
        }
        .onDisappear {
            if let captureID { finishReveal(captureID) }
        }
        .anchorPreference(key: CameraPhotoBounds.self, value: .bounds) {
            [fullPreviewAnchor ? .fullPreview : .preview: $0]
        }
        .accessibilityLabel(T("Development preview", "显影预览", "顯影預覽"))
    }
#endif

    private func lensControls(_ configuration: MobileCameraConfiguration) -> some View {
        HStack(spacing: 2) {
            if lens == .front {
                let title = portraitMode ? T("Portrait", "人像", "人像") : T("Front", "前置", "前置")
                if let framing = configuration.frontFraming, configuration.availableFrontFramings.count > 1 {
                    ForEach(configuration.availableFrontFramings, id: \.self) { option in
                        let selected = option == framing
                        Button {
                            selectFrontFraming(option)
                        } label: {
                            Text(option.rawValue)
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .modifier(controlOrientation)
                                .frame(minWidth: Self.controlDiameter, minHeight: Self.controlDiameter)
                                .contentShape(Rectangle())
                                .foregroundStyle(selected ? MobileStyle.accent : .white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("camera.front-framing." + option.rawValue)
                    }
                } else {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .modifier(AdjustmentNumberTransition(value: nil, label: title))
                        .foregroundStyle(MobileStyle.accent)
                        .modifier(controlOrientation)
                        .padding(.horizontal, 14).frame(minHeight: Self.controlDiameter)
                }
            } else {
                ForEach(configuration.rearLenses) { option in
                    let alternate = configuration.alternateLenses[option]
                    let usesAlternate = alternate == lens
                    let selected = option == lens || usesAlternate
                    let title = usesAlternate ? lens.title : configuration.lensTitles[option] ?? option.title
                    Button {
                        selectLens(option == lens ? alternate ?? option : option)
                    } label: {
                        VStack(spacing: 2) {
                            Text(title)
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .modifier(AdjustmentNumberTransition(
                                    value: alternate == nil ? nil : (usesAlternate ? alternate?.transitionValue : option.transitionValue),
                                    fractionDigits: 0
                                ))
                            if alternate != nil {
                                focalLengthIndicator(selected: selected, usesAlternate: usesAlternate)
                            }
                        }
                        .modifier(controlOrientation)
                        .frame(minWidth: Self.controlDiameter, minHeight: Self.controlDiameter)
                        .contentShape(Rectangle())
                        .foregroundStyle(selected ? MobileStyle.accent : .white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("camera.lens." + option.rawValue)
                }
            }
        }
        .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
        .disabled(!ready || (portraitMode && focusLocked))
    }

    private func focalLengthIndicator(selected: Bool, usesAlternate: Bool) -> some View {
        Capsule()
            .fill(.white.opacity(0.20))
            .frame(width: 14, height: 3)
            .overlay {
                Capsule()
                    .fill(MobileStyle.accent)
                    .frame(width: 7, height: 3)
                    .offset(x: usesAlternate ? 3.5 : -3.5)
            }
            .opacity(selected ? 1 : 0.55)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: usesAlternate)
            .accessibilityHidden(true)
    }

    private func flipButton(_ configuration: MobileCameraConfiguration) -> some View {
        Button {
            selectLens(lens == .front ? rearLens : .front)
        } label: {
            Image(systemName: "camera.rotate")
                .modifier(controlOrientation)
                .frame(width: Self.controlDiameter, height: Self.controlDiameter)
        }
        .buttonStyle(.plain)
        .modifier(ChromeSurface(radius: Self.controlRadius, interactive: true))
        .fixedSize(horizontal: true, vertical: true)
        .layoutPriority(1)
        .accessibilityLabel(lens == .front ? T("Switch to the rear camera", "切换到后置相机", "切換到後置相機") : T("Switch to the front camera", "切换到前置相机", "切換到前置相機"))
        .accessibilityIdentifier("camera.flip")
        .disabled(!ready || portraitMode || !configuration.hasFrontCamera)
    }

    private func setPortraitMode(_ enabled: Bool) {
        guard ready, !focusLocked, portraitMode != enabled else { return }
        let saved = MobileCameraLens(rawValue: portraitRearLensRaw)
        let preferred = saved == .front ? nil : saved
        let option = lens == .front ? .front : (enabled ? preferred ?? lens : rearLens)
        switchCamera(to: option, portrait: enabled, changesInput: true)
    }

    private func levelPresentation(for roll: Double) -> MobileCameraLevelPresentation {
#if SILVERPHASE_APP
        if followsInterface && !usesFullOuterAperture {
            return .legacy(roll: roll, toolRotation: finderToolRotation)
        }
#endif
        return .finder(roll: roll, deviceQuarterTurn: deviceQuarterTurn, finderRotation: focusRotation)
    }

    private var compositionGuides: some View {
        ZStack {
            if showsGoldenGrid {
                Canvas { context, size in
                    var lines = Path()
                    let division = usesGoldenRatio ? (3 - sqrt(5.0)) / 2 : 1.0 / 3
                    for fraction in [division, 1 - division] {
                        let x = size.width * fraction
                        let y = size.height * fraction
                        lines.move(to: CGPoint(x: x, y: 0))
                        lines.addLine(to: CGPoint(x: x, y: size.height))
                        lines.move(to: CGPoint(x: 0, y: y))
                        lines.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(lines, with: .color(.black.opacity(0.28)), lineWidth: 2)
                    context.stroke(lines, with: .color(.white.opacity(0.35)), lineWidth: 1)
                }
            }
            if showsLevel, let levelRoll {
                let pose = levelPresentation(for: levelRoll)
                HStack(spacing: 4) {
                    Capsule().fill(.white.opacity(0.60)).frame(width: 18, height: 2)
                    Capsule().fill(pose.aligned ? MobileStyle.accent : .white)
                        .frame(width: 38, height: 2)
                        .rotationEffect(.degrees(pose.aligned ? 0 : pose.needleRotation))
                    Capsule().fill(.white.opacity(0.60)).frame(width: 18, height: 2)
                }
                .modifier(CameraControlOrientation(rotation: pose.baseRotation, animated: !reduceMotion))
                .shadow(color: .black.opacity(0.7), radius: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func trackDeviceOrientation() async {
        measuredCapturePose = nil
        let motion = CMMotionManager()
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates()
        defer { motion.stopDeviceMotionUpdates() }
        while !Task.isCancelled {
            if let gravity = motion.deviceMotion?.gravity, hypot(gravity.x, gravity.y) > 0.2 {
                let roll = atan2(gravity.x, -gravity.y) * 180 / .pi
                // Hysteresis keeps the controls steady near the diagonal.
                if abs((roll - deviceQuarterTurn).remainder(dividingBy: 360)) > 52 {
                    deviceQuarterTurn = (roll / 90).rounded() * 90
                }
                measuredCapturePose = MobileCameraCapturePose(quarterTurn: deviceQuarterTurn)
                if showsLevel { levelRoll = (roll * 2).rounded() / 2 }
            } else {
                levelRoll = nil
            }
            do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
        }
    }

    private var apertureButton: some View {
        Button {
            guard cameraAvailable, !focusLocked else { return }
            presentPanel(.aperture)
        } label: {
            CameraQuickTile(icon: "camera.aperture", title: T("Aperture", "光圈", "光圈"),
                            value: selectedCameraAperture.map(apertureTitle) ?? T("Auto", "自动", "自動"),
                            active: selectedCameraAperture != nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(T("Aperture", "光圈", "光圈"))
        .accessibilityValue(selectedCameraAperture.map(apertureTitle) ?? T("Auto", "自动", "自動"))
        .accessibilityIdentifier("camera.aperture")
        .disabled(!cameraAvailable || focusLocked || showingFilms)
    }

    private func apertureTitle(_ stop: Float) -> String {
        "ƒ/" + stop.formatted(.number.precision(.fractionLength(1...2)))
    }

    private func apertureRuler(_ stops: [Float]) -> some View {
        let low = stops[0], high = stops[stops.count - 1]
        // Interpolate logarithmically between nominal full stops. Using a single
        // sqrt(2) ratio would put the pointer at f/2.83 instead of f/2.8.
        func position(_ number: Float) -> Double {
            let n = Double(min(high, max(low, number)))
            let octave = floor(log2(n))
            let base = exp2(octave)
            let middle = Double(Float(1.4)) * base
            if n < middle {
                return 2 * octave + log(n / base) / log(middle / base)
            }
            return 2 * octave + 1 + log(n / middle) / log(2 * base / middle)
        }
        func apply(_ position: Double) {
            let octave = floor(position / 2)
            let base = exp2(octave)
            let middle = Double(Float(1.4)) * base
            let offset = position - 2 * octave
            let n = offset < 1 ? base * pow(middle / base, offset)
                               : middle * pow(2 * base / middle, offset - 1)
            selectAperture(min(high, max(low, Float(n))))
        }
        let binding = Binding<Double>(get: {
            position(selectedCameraAperture ?? observedCameraAperture ?? low)
        }, set: apply)

        return ToolTickRuler(value: binding, range: position(low)...position(high), keyMarks: [],
                             anchor: 0, marksBounds: false, height: 44, step: 0.25, resolution: 0.00001,
                             onPreview: apply, onDragging: { _ in }, onEnd: {},
                             onReset: { selectAperture(nil) })
            // Center the bottom-aligned 22 pt pointer without moving the 44 pt gesture area.
            .visualEffect { content, proxy in
                content.offset(y: (22 - proxy.size.height) / 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAdjustableAction { direction in
                let number = selectedCameraAperture ?? observedCameraAperture ?? low
                switch direction {
                case .increment: selectAperture(min(high, number + 0.01))
                case .decrement: selectAperture(max(low, number - 0.01))
                @unknown default: break
                }
            }
    }

    @MainActor private func observeLensAperture() async {
        guard let current = configuration, current.apertureStops.count >= 2 else { return }
        // Apple's lensAperture is KVO-observable. Keep one session-scoped
        // observer for both the status strip and the existing detail ruler.
        for await number in current.device.publisher(for: \.lensAperture, options: [.initial, .new]).values {
            guard !Task.isCancelled, configuration?.apertureSession == current.apertureSession else { return }
            guard number.isFinite, number > 0 else { continue }
            let rounded = (number * 100).rounded() / 100
            if automaticAperture != rounded { automaticAperture = rounded }
        }
    }

    private func selectAperture(_ stop: Float?) {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isApertureLayoutCheck { simulatedAperture = stop; return }
#endif
        guard cameraAvailable, !focusLocked, let current = configuration, current.aperture != stop else { return }
        // Update the indicator immediately. Keep one hardware request in flight
        // and read only the newest target when its first frame has arrived.
        configuration?.aperture = stop
        guard !updatingAperture else { return }
        updatingAperture = true
        let selectedLens = lens
        Task {
            defer { updatingAperture = false }
            var confirmed = current.aperture
            while let target = configuration, target.apertureSession == current.apertureSession,
                  target.aperture != confirmed {
                let applied = await camera.setAperture(target.aperture, lens: selectedLens)
                guard configuration?.apertureSession == current.apertureSession else { return }
                guard applied else {
                    configuration?.aperture = confirmed
                    failure = T("Could not change the aperture. Try again.", "无法调整光圈，请重试。", "無法調整光圈，請重試。")
                    return
                }
                confirmed = target.aperture
            }
        }
    }

    private var supportedFlashModes: [AVCaptureDevice.FlashMode] {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isToolbarShutterCheck { return [.off, .auto, .on] }
#endif
        return configuration?.flashModes ?? [.off]
    }

    private var liveFlashAvailable: Bool {
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isToolbarShutterCheck { return true }
#endif
        // The observation invalidates the UI; read the actual device again
        // at use time so a thermal change just before shutter is not stale.
        let current = configuration?.device.isFlashAvailable ?? false
        return observedFlashAvailable == current ? observedFlashAvailable : current
    }

    private var availableFlashModes: [AVCaptureDevice.FlashMode] {
        liveFlashAvailable ? supportedFlashModes : [.off]
    }

    private var flashTemporarilyUnavailable: Bool {
        supportedFlashModes.count >= 2 && !liveFlashAvailable
    }

    @MainActor private func observeFlashAvailability() async {
        guard let configuration else { observedFlashAvailable = false; return }
        let session = configuration.apertureSession
        // AVFoundation documents flashAvailable as KVO-observable. Thermal
        // availability can change without the session's supported modes.
        for await available in configuration.device.publisher(for: \.isFlashAvailable, options: [.initial, .new]).values {
            guard !Task.isCancelled, self.configuration?.apertureSession == session else { return }
            observedFlashAvailable = available
        }
    }

    private var flashMenu: some View {
        effectButton(.flash, id: "camera.flash", icon: flashIcon, title: T("Flash", "闪光灯", "閃光燈"),
                     value: flashTemporarilyUnavailable ? T("Temporarily unavailable", "暂时不可用", "暫時不可用") : flashTitle(effectiveFlash),
                     active: effectiveFlash != .off || (flashTemporarilyUnavailable && preferredFlash != .off))
            .disabled(!ready || supportedFlashModes.count < 2)
    }

    private func flashTitle(_ mode: AVCaptureDevice.FlashMode) -> String {
        switch mode {
        case .off: T("Off", "关闭", "關閉")
        case .auto: T("Auto", "自动", "自動")
        case .on: T("On", "开启", "開啟")
        @unknown default: T("Flash", "闪光灯", "閃光燈")
        }
    }

#if SILVERPHASE_APP
    // A menu binding can outlive its enabled state. Recheck actual recovery
    // headroom and the *requested* capture reserve before the ISP preallocation.
    private func canChangeCaptureFormat(raw: Bool, lowResolution: Bool) -> Bool {
        let reserve = max(overlapReserve, CameraOverlapMemory.captureReserve(megapixels: lowResolution ? 12 : 48, raw: raw)
            + CameraOverlapMemory.liveReserve(previewMode))
        return canRunCamera && !writes.restrictOverlap && recoveryHasHeadroom &&
            (cameraRecoveryBudget?.permits(available: memoryHeadroom, overlap: reserve) ?? true) &&
            recoveryAdmitsCapture(memoryHeadroom, reserve, 0)
    }
#endif

    private func updateCapturePreferences(raw: Bool, lowResolution: Bool) {
#if SILVERPHASE_APP
        guard canChangeCaptureFormat(raw: raw, lowResolution: lowResolution) else { return }
#endif
        guard !captureFormatChangesBlocked,
              raw != prefersRAW || lowResolution != prefers12MP else { return }
        let session = configuration?.apertureSession
        updatingCaptureMode = true
        Task {
            defer { updatingCaptureMode = false }
            guard canRunCamera, configuration?.apertureSession == session, !shotInProgress,
                  isLayoutCheck || (previewing && camera.session.isRunning && !camera.session.isInterrupted) else { return }
#if SILVERPHASE_APP
            // A foreground recovery may have been announced since the menu
            // action; don't commit preferences or prewarm the format if so.
            guard canChangeCaptureFormat(raw: raw, lowResolution: lowResolution) else { return }
#endif
            if prefersRAW != raw { prefersRAW = raw }
            if prefers12MP != lowResolution { prefers12MP = lowResolution }
            let updated = await camera.updateCapturePreferences(prefersRAW: raw, prefers12MP: lowResolution)
            guard canRunCamera, configuration?.apertureSession == session else { return }
            updatedCaptureFormat = updated?.format
            updatedCaptureMegapixels = updated?.megapixels
            if let updated { configuration?.flashModes = updated.flashModes }
        }
    }

    private func selectFrontFraming(_ framing: MobileFrontFraming) {
        guard ready, lens == .front, configuration?.frontFraming != framing else { return }
        frontFraming = framing
        panel = .closed
        switching = true
        clearFocus()
        retry += 1
    }

    private func selectLens(_ option: MobileCameraLens) {
        guard ready, lens != option else { return }
        if portraitMode {
            guard !focusLocked, lens != .front, option != .front,
                  configuration?.rearLenses.contains(option) == true else { return }
            // Zoom requests stay in the same rear depth-capable virtual input.
            switchCamera(to: option, portrait: true, changesInput: false)
        } else {
            switchCamera(to: option, portrait: false, changesInput: lens.physicalLens != option.physicalLens)
        }
    }

    private func switchCamera(to option: MobileCameraLens, portrait: Bool, changesInput: Bool) {
#if SILVERPHASE_APP
        // Capture the composed, processed image synchronously before switch
        // state or task cancellation can hide/replace it. Includes portrait.
        let displayedFrame = displayedLookFrame?.image
        let oldGeneration = camera.lookFrames.currentGeneration()
#endif
        panel = .closed
        switching = true
        clearFocus()
        Task {
            if changesInput {
#if SILVERPHASE_APP
                let frozen: CGImage?
                if let displayedFrame { frozen = displayedFrame }
                else { frozen = await camera.freezePreview() }
#else
                let frozen = await camera.freezePreview()
#endif
                guard let frame = frozen else {
                    switching = false
                    failure = T("The viewfinder is not ready yet. Try switching lenses again.", "取景画面尚未准备好，请重试切换镜头。", "取景畫面尚未準備好，請重試切換鏡頭。")
                    return
                }
                guard canRunCamera, configuration != nil else { switching = false; return }
                switchFrame = frame
#if SILVERPHASE_APP
                frozenSwitchGeneration = oldGeneration
#endif
                // Publish the frozen image before disconnecting the live layer.
                try? await Task.sleep(for: .milliseconds(40))
                guard canRunCamera, configuration != nil else { switching = false; return }
                camera.detachPreview()
                previewing = false
                changingPhysicalLens = true
            }
            lens = option
            if option != .front && !portrait { rearLens = option }
            else if option == .front && changesInput { frontFraming = .portrait }
            portraitMode = portrait
            retry += 1
        }
    }

    private var focusRotation: Double {
#if SILVERPHASE_APP
        MobileCameraFocusOrientation.rotation(chrome: controlRotation, pinnedChromeMount: pinsFoldedControls ? sceneQuarterTurn : 0)
#else
        controlRotation
#endif
    }

    private var focusIndicator: some View {
        let orientation = CameraControlOrientation(rotation: focusRotation, animated: !reduceMotion)
        return GeometryReader { geometry in
            let size = geometry.size
            Color.clear.keyframeAnimator(initialValue: CGFloat(1), trigger: focusFeedbackID) { content, scale in
                content.overlay {
                    if let focusPoint {
                        let insetX = min(76, size.width / 2)
                        let insetY = min(76, size.height / 2)
                        let x = focusPoint.x * size.width
                        let y = focusPoint.y * size.height
                        let safeX = min(max(x, insetX), size.width - insetX)
                        let safeY = min(max(y, insetY), size.height - insetY)
                        // The square marks the true sensor point. Only the
                        // accessory controls are inset to stay readable.
                        ZStack {
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(MobileStyle.accent, lineWidth: 1.5)
                                .frame(width: 56, height: 56)
                                .modifier(orientation)
                            ZStack {
                                if !focusLocked {
                                    let range = MobileCameraRecipe.exposureCompensationRange
                                    let travel = exposure >= 0 ? range.upperBound : -range.lowerBound
                                    let offset = travel > 0 ? -CGFloat(exposure / travel) * 22 : 0
                                    ZStack {
                                        if draggingExposure {
                                            Capsule().fill(.white.opacity(0.5)).frame(width: 1, height: 44)
                                        }
                                        Image(systemName: "sun.max.fill")
                                            .font(.caption)
                                            .offset(y: offset)
                                    }
                                    .offset(x: 62)
                                }
                                if focusLocked {
                                    Label(T("AE/AF lock", "自动曝光／自动对焦锁定", "自動曝光／自動對焦鎖定"), systemImage: "lock.fill")
                                        .font(.caption2.weight(.semibold))
                                        .fixedSize()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(.black.opacity(0.60), in: Capsule())
                                        .offset(y: -42)
                                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                                } else if draggingExposure {
                                    Text(exposure.formatted(.number.sign(strategy: .always(includingZero: false))
                                        .precision(.fractionLength(1))) + " EV")
                                        .font(.caption2.weight(.semibold))
                                        .modifier(AdjustmentNumberTransition(value: Double(exposure), fractionDigits: 1))
                                        .fixedSize()
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(.black.opacity(0.60), in: Capsule())
                                        .offset(y: -62)
                                        .transition(.opacity)
                                }
                            }
                            .modifier(orientation)
                            .offset(x: safeX - x, y: safeY - y)
                        }
                        .foregroundStyle(MobileStyle.accent)
                        .scaleEffect(reduceMotion ? 1 : scale)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focusLocked)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: draggingExposure)
                        .position(x: x, y: y)
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(1.28)
                SpringKeyframe(1, duration: 0.24)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func clearFocus() {
        focusDevicePoint = nil
        focusPoint = nil
        focusLocked = false
        exposureDrag = nil
    }

    private func updateFocusProjection(devicePoint: CGPoint, projected: CGPoint?) {
        guard focusDevicePoint == devicePoint, focusPoint != projected else { return }
        focusPoint = projected
        if projected == nil { exposureDrag = nil }
    }

    private func focus(at point: CGPoint, devicePoint: CGPoint, lock: Bool) {
        guard ready, !showingCameraModal else { return }
        focusDevicePoint = devicePoint
        focusPoint = point
        if lock || panel.usesFinder { panel = .closed }
        focusLocked = lock
        focusFeedbackID += 1
        camera.focus(at: devicePoint, lens: lens, lock: lock)
    }

    private func dragExposure(_ movement: CGFloat?) {
        guard let movement, ready, !showingFilms, !panel.usesFinder,
              focusPoint != nil, !focusLocked else {
            exposureDrag = nil
            return
        }
        var drag = exposureDrag ?? MobileCameraExposureControl.Drag(exposure: exposure)
        let value = drag.advance(movement: movement, range: MobileCameraRecipe.exposureCompensationRange)
        exposureDrag = drag
        if value != exposure { exposure = value }
    }

#if SILVERPHASE_APP
    /// Recovery belongs to the capture graph, never to the Photos queue.
    /// Live/usable means the attached layer is presenting the running session,
    /// not merely that startRunning returned or a save completed.
    @discardableResult private func settleNativeResume() -> Bool {
        guard canRunCamera, !nativeScenePausedCapture, !nativeResumeAwaitingStart, configuration != nil,
              camera.session.isRunning, !camera.session.isInterrupted, camera.hasLivePreview else { return false }
        nativeSceneInterrupted = false
        previewing = true
        if nativeResumePending { nativeResumePending = false; nativeResumeError = nil }
        nativeResumeFailed = false
        issue = nil
        return true
    }

    private func requestNativeResume(startImmediately: Bool = false) {
        guard canRunCamera, !isLayoutCheck, !nativeResumeFailed else { return }
        issue = nil
        if !nativeResumePending {
            nativeResumeError = nil
            nativeResumePending = true
            nativeResumeStartRequested = false
            nativeResumeGeneration += 1
        }
        if startImmediately, !nativeResumeStartRequested {
            nativeResumeStartRequested = true
            nativeResumeAwaitingStart = true
            retry += 1
        }
    }
#endif

    private func retryCamera() {
#if SILVERPHASE_APP
        nativeResumePending = false
        nativeResumeFailed = false
        nativeResumeAwaitingStart = false
        nativeScenePausedCapture = false
#endif
#if !SILVERPHASE_APP
        sessionInterrupted = false
        contentionRecoveryPending = false
#endif
        stopCamera()
        retry += 1
    }

#if !SILVERPHASE_APP
    private func recoverLockedCameraOnce() -> Bool {
        guard !hasShownPreview, !attemptedStartupRecovery else { return false }
        attemptedStartupRecovery = true
        retryCamera()
        return true
    }
#endif

    private func startCamera() async {
        issue = nil
        defer {
            if !Task.isCancelled {
#if SILVERPHASE_APP
                preparingUltraWidePreview = nil
#endif
                switching = false
                changingPhysicalLens = false
            }
        }
        let authorized: Bool
#if SILVERPHASE_APP
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .video)
        default: authorized = false
        }
#else
        Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
            .notice("Starting camera, attempt \(retry)")
        authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
#endif
        guard !Task.isCancelled, canRunCamera else { return }
        guard authorized else {
            configuration = nil
#if SILVERPHASE_APP
            nativeResumePending = false
            nativeResumeAwaitingStart = false
            nativeResumeFailed = true
#endif
            issue = T("Allow Silverphase to use the camera in System Settings.", "请在系统设置中允许 Silverphase 使用相机。", "請在系統設定中允許 Silverphase 使用相機。")
            return
        }
        do {
#if SILVERPHASE_APP
            preparingUltraWidePreview = nil
            if followsInterface, lens == .ultraWide, !portraitMode,
               let device = lens.physicalLens.findDevice() {
                // On Duo, attaching a preview to an already running ultra-wide
                // session can make AVFoundation deliver Bayer data with an invalid
                // edge. Use the same finder, but bind it before starting the graph.
                preparingUltraWidePreview = device
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(1)
                while !camera.hasAttachedPreview(for: device), clock.now < deadline {
                    try await Task.sleep(for: .milliseconds(16))
                }
                guard !Task.isCancelled, canRunCamera else { return }
                guard camera.hasAttachedPreview(for: device) else {
                    throw MobileFailure.message(T("The viewfinder is not ready yet. Try switching lenses again.",
                        "取景画面尚未准备好，请重试切换镜头。", "取景畫面尚未準備好，請重試切換鏡頭。"))
                }
            }
#endif
            let available = try await camera.start(lens: lens, portrait: portraitMode, prefersRAW: prefersRAW, prefers12MP: prefers12MP, frontFraming: frontFraming)
            guard !Task.isCancelled, canRunCamera else { return }
            if panel == .aperture { panel = .closed }
            automaticAperture = nil
            // The depth device may have selected a supported fallback when
            // entering portrait, restoring the session, or changing formats.
            // Keep shutter/focus identity in sync with the actual selection.
            lens = available.selectedLens
            if portraitMode && lens != .front { portraitRearLensRaw = lens.rawValue }
            configuration = available
            updatedCaptureFormat = nil
            updatedCaptureMegapixels = nil
#if SILVERPHASE_APP
            nativeResumeAwaitingStart = false
            if !camera.session.isInterrupted { nativeSceneInterrupted = false }
            _ = settleNativeResume()
#else
            if previewing, !sessionInterrupted { issue = nil }
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                .notice("Capture configuration ready")
#endif
        } catch {
            guard !Task.isCancelled, canRunCamera else { return }
#if SILVERPHASE_APP
            switchFrame = nil
            nativeResumeAwaitingStart = false
            if nativeResumePending || (camera.session.isInterrupted && !nativeResumeFailed) {
                configuration = nil
                requestNativeResume()
                nativeResumeError = error.localizedDescription
                return
            }
#endif
#if !SILVERPHASE_APP
            let cameraError = error as NSError
            Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                .notice("Capture start error: \(cameraError.domain, privacy: .public) \(cameraError.code)")
            if camera.session.isInterrupted || sessionInterrupted {
                sessionInterrupted = true
                return
            }
            if !camera.session.isRunning, recoverLockedCameraOnce() { return }
#endif
            if portraitMode {
                if lens != .front { lens = rearLens }
                portraitMode = false
                failure = error.localizedDescription
                retry += 1
                return
            }
            configuration = nil
            issue = error.localizedDescription
        }
    }

    private func stopCamera(keepingPreview: Bool = false) {
        measuredCapturePose = nil
#if SILVERPHASE_APP
        cancelReveal()
        if !isLayoutCheck { MobileCameraLocation.shared.setCameraActive(false, enabled: recordsLocation) }
        lookEngine.workGate.setActive(false)
        lookFrame = nil
        fastLookEngine.workGate.setActive(false)
        let renderer = lookEngine, fastRenderer = fastLookEngine
        Task { await renderer.close(); await fastRenderer.close() }
#endif
        clearFocus()
        switchFrame = nil
#if SILVERPHASE_APP
        nativeSceneInterrupted = false
        if !keepingPreview {
            preparingUltraWidePreview = nil
            camera.detachPreview()
        }
#else
        lockedDevelopment = nil
#endif
        if !keepingPreview { configuration = nil }
        previewing = false
        camera.stop()
    }

#if SILVERPHASE_APP
    private func landReveal(_ captureID: UUID) {
        guard revealLifetime.permits(captureID), finderPrint != nil || reveal != nil, !landingPhoto else { return }
        if reduceMotion { finishReveal(captureID) }
        else { landingPhoto = true }
    }

    private func drainOverlapForSave() async {
        guard writes.restrictOverlap else { return }
        // Stop new preview work synchronously, then await the engine actors
        // releasing their buffers before asking the exporter to allocate.
        lookEngine.workGate.setActive(false)
        fastLookEngine.workGate.setActive(false)
        lookFrame = nil
        await lookEngine.close()
        await fastLookEngine.close()
        // A second shutter may have been admitted before pressure rose.
        // Its original is allowed to finish, but no new one is admitted.
        while originalInFlight {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    private func finishCapture(_ captured: MobilePhoto, captureID: UUID, fallback: Bool, warnings initialWarnings: [String],
                               shutterUptime: TimeInterval, importedAt: TimeInterval, lease: CameraSaveBackgroundLease) async {
        var photo = captured
        var warnings = initialWarnings
        let requirement = saveMemoryRequirement(captured)
        writes.constrainForStart(available: memoryHeadroom, export: requirement, overlap: overlapReserve)
        await drainOverlapForSave()
#if DEBUG
        let timing = Logger(subsystem: "com.silverphase.editor", category: "CameraLatency")
#endif
        do {
            guard UIApplication.shared.applicationState == .active else { throw CameraSaveDeferred() }
            let developed = try await developPhoto(photo, fallback && revealLifetime.permits(captureID) && !reduceMotion)
            // Retain the solved capture snapshot for the encoder and
            // any post-background retry, even if library state changes.
            photo = developed.photo
            let result = developed.presentation
            thumbnail.developed(result.image, photoID: captured.id)
#if DEBUG
            let previewAt = ProcessInfo.processInfo.systemUptime
            timing.debug("Shutter to print ready \(previewAt - shutterUptime, format: .fixed(precision: 3)) s, queue + development \(previewAt - importedAt, format: .fixed(precision: 3)) s")
#endif
            if fallback, revealLifetime.permits(captureID), !reduceMotion,
               UIApplication.shared.applicationState == .active {
                revealOpacity = 0
                reveal = result
            } else if fallback {
                finishReveal(captureID)
            }
        } catch {
            // No developed result: do not present a live finder frame as a
            // completed print. The saved original remains in the library.
            thumbnail.developed(nil, photoID: captured.id)
            if fallback { finishReveal(captureID) }
            if !(error is CameraSaveDeferred) && !(error is CancellationError) {
                warnings.append(T("The development preview failed: \(error.localizedDescription)", "显影预览生成失败：\(error.localizedDescription)", "顯影預覽生成失敗：\(error.localizedDescription)"))
            }
        }
        var retry = CameraSaveRetryBudget()
        while true {
            do {
                writes.constrainForStart(available: memoryHeadroom, export: requirement, overlap: overlapReserve)
                await drainOverlapForSave()
                try await savePhoto(photo, lease)
#if DEBUG
                let savedAt = ProcessInfo.processInfo.systemUptime
                timing.debug("Shutter to Photos save \(savedAt - shutterUptime, format: .fixed(precision: 3)) s")
#endif
                break
            } catch is CameraSaveDeferred {
                // Do not hold a view-owned task or a background assertion
                // open while waiting. The document owns the persisted job.
                break
            } catch {
                if UIApplication.shared.applicationState != .active && !(error is MobileCameraPhotosSubmissionError) {
                    break
                }
                if let delay = retry.delay(after: error) {
                    writes.constrain()
                    await drainOverlapForSave()
                    if delay > .zero { try? await Task.sleep(for: delay) }
                    if UIApplication.shared.applicationState != .active { break }
                    continue
                }
                saveFailed(photo.id)
                if error is MobileExportMemoryError || (error as? MobileFailure)?.isOutOfMemory == true {
                    warnings.append(T("Not enough memory to save at the captured resolution. Try 12 MP or manually export the original at a smaller size.",
                                      "内存不足，无法按拍摄分辨率保存。可尝试 12 MP，或从原片手动导出较小尺寸。",
                                      "記憶體不足，無法按拍攝解析度儲存。可嘗試 12 MP，或從原片手動匯出較小尺寸。"))
                } else {
                    warnings.append(T("Could not save to Photos: \(error.localizedDescription)", "未能存到系统相册：\(error.localizedDescription)", "未能存到系統相簿：\(error.localizedDescription)"))
                }
                break
            }
        }
        if !warnings.isEmpty {
            failure = ([T("The original is saved in Silverphase.", "原片已保存在 Silverphase。", "原片已儲存在 Silverphase。")] + warnings).joined(separator: "\n")
        }
    }

    private func cancelReveal() {
        if let captureID = revealLifetime.captureID { finishReveal(captureID) }
    }

    private func finishReveal(_ captureID: UUID) {
        guard revealLifetime.end(captureID) else { return }
        reveal = nil
        landingPhoto = false
        photoAtThumbnail = false
        finderPrint = nil
    }

#endif
    private func takePhoto() {
#if SILVERPHASE_APP
        writes.sample(available: memoryHeadroom, overlap: overlapReserve)
        guard recoveryAdmitsCapture(memoryHeadroom, overlapReserve, writes.count) else { return }
#endif
        guard ready, !showingFilms else { return }
        if panel.usesFinder { setCameraPanel(.closed) }
#if SILVERPHASE_APP
        // If the shutter interrupts browsing, use the last film actually
        // shown, not a detent whose colour table has not finished rendering.
        if followsQuickFilmPreview, filmPreviewSelection.browsingID != nil {
            if let visibleID = displayedLookFrame?.recipe.filmID { filmID = visibleID }
            filmPreviewSelection.reset()
        }
#endif
        let intent = stillRecipe
#if DEBUG && SILVERPHASE_APP && targetEnvironment(simulator)
        if isCameraResumeCheck {
            // Drive the actual camera view/foreground handlers without a
            // sensor. The document worker has its own transaction tests.
            let low = ProcessInfo.processInfo.arguments.contains("--camera-resume-low")
            if simulatedRecoveryBudget == nil {
                let budget = CameraRecoveryOverlapBudget(availableAtStart: low ? 1e9 : 10e9, required: 1e9)
                simulatedRecoveryBudget = budget
                // A format menu opened before pressure rose may still deliver
                // a setter. Exercise the same production action directly.
                if low { updateCapturePreferences(raw: !prefersRAW, lowResolution: false) }
                Task {
                    try? await Task.sleep(for: .seconds(15))
                    if simulatedRecoveryBudget?.id == budget.id { simulatedRecoveryBudget = nil }
                }
            }
            return
        }
        if isMemoryPressureCheck {
            // Test the real queue-pressure UI without a capture or a Photos
            // transaction. This fixture is unavailable in Release and devices.
            _ = writes.enqueue(requiredMemory: 2e9, available: 2.1e9, overlap: 1e9) {
                try? await Task.sleep(for: .seconds(3))
            }
            return
        }
        if isToolbarShutterCheck {
            // Exercise the exact production toolbar disable/re-enable path
            // without requesting sensor capture or inserting a fake photo.
            if let data = try? JSONEncoder().encode(intent) {
                toolbarShot = String(decoding: data, as: UTF8.self)
            }
            capturing = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                capturing = false
            }
            return
        }
#endif
#if SILVERPHASE_APP
        let selectedFilm = film
        let shutterTurn = followsInterface ? interfaceQuarterTurn
            : (shutterPose.map { Double($0.rawValue) } ?? deviceQuarterTurn)
        let shutterUptime = ProcessInfo.processInfo.systemUptime
#if DEBUG
        shutterStartedAt = shutterUptime
#endif
        let captureID = UUID()
        thumbnail.begin(captureID)
        revealLifetime.begin(captureID, animated: !reduceMotion)
        // The selection and orientation are latched before any awaits, just
        // like the still recipe. This is a display-only crop of the finder.
        let selectedAspect = outputAspect
        let selectedFinderAspect = viewfinderImageAspect
        let finder = (displayedLookFrame?.image).flatMap {
            CameraFinderSnapshot.cropped($0, aspect: selectedAspect, finderAspect: selectedFinderAspect)
        }
        if let finder, revealLifetime.permits(captureID) {
            finderProgress = 0
            finderPrint = finder
        }
#else
        lockedDevelopment = nil
#endif
#if SILVERPHASE_APP
        let selectedLocation = MobileCameraLocation.shared.snapshot(enabled: recordsLocation)
#else
        let selectedLocation: MobileCaptureLocation? = nil
#endif
#if DEBUG && SILVERPHASE_APP
        let exposureFrame = camera.lookFrames.latest()
        let exposureGeometry = camera.lookGeometry()
#endif
        let finderAngle = previewAngle
        // For Duo, latch AVFoundation's display-aware capture angle before
        // freezing the finder. For the ordinary and locked cameras, retain
        // the pose-based path and its existing fallback.
        let selectedPose = shutterPose
        let captureAngle = followsInterface ? camera.horizonCaptureAngle : nil
#if SILVERPHASE_APP
        // Freeze the actual finder connection, not the later UI state. This
        // also covers the ordinary fold-closed camera (not just rear selfies).
        let outerFinder = usesFullOuterAperture ? camera.lookGeometry() : nil
#endif
        let selectedFlash = effectiveFlash
        let selectedLens = lens
        let usesDepth = portraitMode
        let mirrored = lens == .front && mirrorsFrontCamera
        capturing = true
#if SILVERPHASE_APP
        originalInFlight = true
        // Acquire before the capture request, not in a late background callback.
        let lease = beginCapture()
        let settings = cameraSaveSettings()
#endif
        Task {
#if SILVERPHASE_APP
            var writerOwnsLease = false
            defer { if !writerOwnsLease { endCapture(lease) } }
#endif
#if !SILVERPHASE_APP
            var writingCapture = false
            // The secure extension stages the original and sidecar. Its
            // video snapshot cannot be a still RAW brightness reference or
            // the developed photo. Leave the real rendering to the app.
            let finderFrame = reduceMotion || intent.metering == .sourceBrightness ? nil : await camera.snapshotPreview()
#else
            // Latch the pre-shutter buffer, but let Core Image rasterize it
            // alongside AVFoundation's capture instead of delaying the shutter.
            let frame = finder == nil ? await camera.snapshotPreview() : nil
            let freezeTask = frame.map { image in
                Task { () -> CGImage? in
                    let rendered = await camera.renderFreeze(image)
                    let frozen = rendered.flatMap {
                        CameraFinderSnapshot.cropped($0, aspect: selectedAspect, finderAspect: selectedFinderAspect)
                    }
                    guard !Task.isCancelled, thumbnail.pendingCaptureID == captureID else { return nil }
                    if revealLifetime.permits(captureID), !reduceMotion,
                       UIApplication.shared.applicationState == .active, let frozen {
                        finderProgress = 0
                        finderPrint = frozen
                    }
                    return frozen
                }
            }
            defer { freezeTask?.cancel() }
#endif
            defer {
                capturing = false
#if SILVERPHASE_APP
                originalInFlight = false
#endif
            }
            do {
                let shot = try await camera.capture(lens: selectedLens, flash: selectedFlash, portrait: usesDepth,
                                                              mirrored: mirrored, pose: selectedPose,
                                                              displayCaptureAngle: captureAngle, location: selectedLocation)
                let (data, format) = (shot.data, shot.format)
                let selectedRecipe: MobileCameraRecipe = {
                    var recipe = intent
                    if recipe.outputAspect != nil {
                        let delta = MobileCameraViewfinderGeometry.developmentRotation(capture: shot.angle, preview: finderAngle)
                        recipe.squareSourceSwapsAxes = abs(delta.remainder(dividingBy: 180)) > 45
                    }
                    return recipe
                }()
#if SILVERPHASE_APP
                shutterPresentation = MobileCameraShutterPresentation(shutterTurn: shutterTurn,
                    outerFinderAngle: outerFinder?.angle, captureAngle: shot.angle, mirrored: outerFinder?.mirrored == true)
#endif
#if DEBUG && SILVERPHASE_APP
                if selectedRecipe.metering == .custom, selectedFlash == .off, !usesDepth,
                   format == .proRAW || format == .bayer, let exposureFrame {
                    let localContrast = MobilePreferences().values.rawDecodeLocalContrast
                    Task.detached(priority: .utility) {
                        MobileCameraExposureProbe.record(rawData: data, frame: exposureFrame,
                            angle: exposureGeometry.angle, mirrored: exposureGeometry.mirrored,
                            shutterUptime: shutterUptime, recipe: selectedRecipe, useSystemLocalContrast: localContrast)
                    }
                }
#endif
                var warnings: [String] = []
#if SILVERPHASE_APP
                let photo = try await importPhoto(data, format, selectedFilm, selectedRecipe, settings, usesDepth)
                if photo.cameraSaveIntent?.portraitFallback == true {
                    warnings.append(T("Portrait blur could not be applied this time; the camera's original was kept.", "本次未能应用人像虚化，已保留相机原片。", "本次未能應用人像虛化，已保留相機原片。"))
                }
                originalInFlight = false
                let importedAt = ProcessInfo.processInfo.systemUptime
#if DEBUG
                let timing = Logger(subsystem: "com.silverphase.editor", category: "CameraLatency")
                timing.debug("Shutter to library \(importedAt - shutterUptime, format: .fixed(precision: 3)) s")
#endif
                let snapshot = UIApplication.shared.applicationState == .active ? await freezeTask?.value ?? finder : finder
                thumbnail.imported(photo.id, captureID: captureID, snapshot: snapshot)
                // Serialize full-resolution work, never the finder animation.
                // Only a missing video frame needs the still-based fallback.
                let fallback = snapshot == nil && !reduceMotion && revealLifetime.permits(captureID)
                writerOwnsLease = true
                let writer = writes.enqueue(requiredMemory: saveMemoryRequirement(photo),
                    available: memoryHeadroom, overlap: overlapReserve) {
                    defer { endCapture(lease) }
                    // Persist the new original immediately, but never run a
                    // second development/export alongside the recovery writer.
                    guard await waitForCameraRecovery() else { return }
                    await finishCapture(photo, captureID: captureID, fallback: fallback, warnings: warnings,
                                        shutterUptime: shutterUptime, importedAt: importedAt, lease: lease)
                }
                if fallback { await writer.value }
#else
                let portraitImage = usesDepth ? await Task.detached(priority: .userInitiated) {
                    MobilePortraitCapture.render(data, format: format)
                }.value : nil
                if usesDepth && portraitImage == nil {
                    warnings.append(T("Portrait blur could not be applied this time; the camera's original was kept.", "本次未能应用人像虚化，已保留相机原片。", "本次未能應用人像虛化，已保留相機原片。"))
                }
                let imageData = portraitImage ?? data
                writingCapture = true
                try await storeCapture(imageData, format, selectedRecipe)
                lockedCaptureConfirmation &+= 1
                Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                    .notice("Original persisted: \(imageData.count) bytes")
                if let finderFrame, !reduceMotion {
                    lockedDevelopment = await makeLockedDevelopment(finderFrame)
                }
                if !warnings.isEmpty { failure = warnings.joined(separator: "\n") }
#endif
            } catch {
#if !SILVERPHASE_APP
                let cameraError = error as NSError
                Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                    .notice("Shot failed while writing: \(writingCapture), error: \(cameraError.domain, privacy: .public) \(cameraError.code)")
                let action = writingCapture ? T("Saving the original failed", "保存原片失败", "儲存原片失敗") : T("Capture failed", "拍摄失败", "拍攝失敗")
                failure = "\(action)：\(error.localizedDescription)"
#else
                thumbnail.captureFailed(captureID)
                finishReveal(captureID)
                failure = error.localizedDescription
#endif
            }
        }
    }

#if !SILVERPHASE_APP
    private func makeLockedDevelopment(_ frame: CIImage) async -> MobileDevelopmentAssets? {
        await Task.detached(priority: .userInitiated) {
            let scale = min(1, 1280 / max(frame.extent.width, frame.extent.height))
            let image = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let context = CIContext(options: [.cacheIntermediates: false])
            guard let photo = context.createCGImage(image, from: image.extent) else { return nil }
            do { return try MobileDevelopmentAssets(photo: photo) }
            catch {
                let code = (error as NSError).code
                Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
                    .notice("Development presentation unavailable: \(code)")
                return nil
            }
        }.value
    }
#endif
}

// A screw-in optical filter: the outer ring surrounds the glass and its reflections.
private struct CameraDiffusionFilterGlyph: View {
    var body: some View {
        ZStack {
            Circle().strokeBorder(lineWidth: 1.5)
            Circle().strokeBorder(lineWidth: 1).padding(3)
            Path { path in
                path.move(to: CGPoint(x: 7, y: 13))
                path.addLine(to: CGPoint(x: 13, y: 7))
                path.move(to: CGPoint(x: 11, y: 16))
                path.addLine(to: CGPoint(x: 16, y: 11))
            }
            .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        .frame(width: 23, height: 23)
        .accessibilityHidden(true)
    }
}

#if SILVERPHASE_APP
/// All covers share one floating-point slot coordinate. The selected integer
/// slot is on the aperture's midpoint, not on a scroll proxy's center.
private struct MobileWaistFilmWheel: View {
    enum Presentation { case rack, wallet }

    let stocks: [Stock]
    let selectedID: String
    let enabled: Bool
    let select: (String) -> Void
    let presentation: Presentation
    let expandedDepth: Bool
    let restingAxis: CGFloat?
    let previewGeneration: UInt64
    let preview: (String?) -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var tracking = false
    @State private var browsingFilmPreview = false
    @State private var previewingTappedFilm = false
    @State private var restingSlot: Int
    @State private var grab: MobileWaistFilmTrack.Grab?
    @State private var grabBegan: TimeInterval?
    @State private var fingerPosition: CGFloat?
    @State private var motion: MobileWaistFilmTrack.Settle?
    @State private var fold: MobileWaistFilmTrack.Fold?
    @State private var lastDetent: Int?
    @State private var lastTickTime: TimeInterval = -.infinity
    @State private var detentHaptic = UIImpactFeedbackGenerator(style: .medium)
    @State private var settleHaptic = UIImpactFeedbackGenerator(style: .rigid)

    private var accessibilityPrefix: String { expandedDepth ? "camera.landscape-film" : "camera.waist-film" }

    private var track: MobileWaistFilmTrack { MobileWaistFilmTrack(count: stocks.count) }
    private var committedStock: Stock { stocks.first { $0.id == selectedID } ?? stocks[track.index(at: restingSlot)] }

    init(stocks: [Stock], selectedID: String, enabled: Bool, presentation: Presentation = .rack,
         expandedDepth: Bool = false, restingAxis: CGFloat? = nil, previewGeneration: UInt64 = 0,
         preview: @escaping (String?) -> Void = { _ in }, select: @escaping (String) -> Void) {
        self.stocks = stocks
        self.selectedID = selectedID
        self.enabled = enabled
        self.select = select
        self.presentation = presentation
        self.expandedDepth = expandedDepth
        self.restingAxis = restingAxis
        self.previewGeneration = previewGeneration
        self.preview = preview
        _restingSlot = State(initialValue: stocks.firstIndex(where: { $0.id == selectedID }) ?? 0)
    }

    var body: some View {
        GeometryReader { geometry in
            let aperture = MobileWaistFilmTrack.Aperture(size: geometry.size)
            TimelineView(.animation(paused: motion == nil && fold == nil)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let position = currentPosition(at: now)
                let phase = foldAmount(at: now)
                if presentation == .wallet {
                    let previewID = browsingFilmPreview ? stocks[track.index(at: track.nearestSlot(to: position))].id : nil
                    wallet(MobileWaistFilmTrack.Wallet(size: geometry.size, expandedDepth: expandedDepth,
                                                      restingAxis: restingAxis, count: stocks.count),
                           coordinate: position, reveal: 1 - phase)
                        .onChange(of: previewID) { _, id in
                            if browsingFilmPreview, let id { preview(id) }
                        }
                } else {
                    strip(aperture, coordinate: position, fold: phase)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(T("Film wheel", "胶片轮盘", "膠片輪盤"))
        .accessibilityValue(committedStock.displayName)
        .accessibilityAdjustableAction { direction in
            let from = track.nearestSlot(to: currentPosition(at: ProcessInfo.processInfo.systemUptime))
            switch direction {
            case .increment: presentation == .wallet ? moveWallet(to: from + 1) : snap(to: from + 1)
            case .decrement: presentation == .wallet ? moveWallet(to: from - 1) : snap(to: from - 1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("\(accessibilityPrefix)-wheel")
        .disabled(!enabled)
        .task(id: motion) { @MainActor in
            guard let sample = motion else { return }
            try? await Task.sleep(for: .seconds(sample.duration))
            guard !Task.isCancelled, motion == sample else { return }
            settle(at: sample.destination)
        }
        .task(id: fold) { @MainActor in
            guard let transition = fold, transition.destination == 0 else { return }
            try? await Task.sleep(for: .seconds(transition.duration))
            guard !Task.isCancelled, fold == transition else { return }
            fold = nil
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { fold = nil }
        }
        .onChange(of: previewGeneration) { _, _ in synchronizeSelection(force: true) }
        .onChange(of: selectedID) { _, _ in synchronizeSelection() }
        .onChange(of: enabled) { _, active in
            if !active {
                endBrowsingFilmPreview()
                grab = nil
                grabBegan = nil
                fingerPosition = nil
                motion = nil
                fold = nil
            }
            synchronizeSelection()
        }
        .onChange(of: tracking) { _, active in
            // SwiftUI may cancel a gesture on a system rotation or modal
            // handoff without calling onEnded. Return to the committed stock.
            guard !active, let interrupted = grabBegan else { return }
            Task { @MainActor in
                // GestureState can reset before SwiftUI dispatches onEnded.
                // Only recover a genuinely abandoned, unchanged drag.
                try? await Task.sleep(for: .milliseconds(100))
                guard !tracking, grabBegan == interrupted else { return }
                endBrowsingFilmPreview()
                snap(to: restingSlot)
            }
        }
    }

    private func strip(_ aperture: MobileWaistFilmTrack.Aperture, coordinate: CGFloat, fold: CGFloat) -> some View {
        let focused = track.nearestSlot(to: coordinate)
        let slots = stocks.count == 1 ? focused...focused : aperture.slots(around: focused, fold: fold)
        return VStack(spacing: 8) {
            ZStack {
                ForEach(slots, id: \.self) { slot in
                    let stock = stocks[track.index(at: slot)]
                    let relative = slot - focused
                    let distance = CGFloat(slot) - coordinate
                    let coverPlacement = aperture.cover(of: slot, at: coordinate, reduceMotion: reduceMotion, fold: fold)
                    let pose = coverPlacement.pose
                    Button { snap(to: slot) } label: {
                        cover(stock, width: aperture.width, height: aperture.height)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(stock.displayName)
                    .accessibilityAddTraits(relative == 0 && slot == restingSlot && motion == nil ? .isSelected : [])
                    .accessibilityIdentifier("camera.waist-film.\(relative)")
                    .accessibilityHidden(abs(relative) > 2)
                    .projectionEffect(pose.transform(width: aperture.width, height: aperture.height))
                    .opacity(pose.opacity)
                    .position(x: coverPlacement.centerX, y: aperture.laneHeight / 2)
                    .zIndex(4 - Double(abs(distance)))
                }
            }
            .frame(width: aperture.size.width, height: aperture.laneHeight)
            .clipped()
            .overlay {
                // The visible buttons retain AX actions; a single hit surface
                // owns finger taps and pans to avoid competing recognizers.
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .gesture(wheelTouch(vertical: false, pitch: aperture.dragPitch(reduceMotion: reduceMotion)) {
                        tapCover(at: $0, in: aperture)
                    })
                    .accessibilityHidden(true)
            }
            Text(stocks[track.index(at: focused)].displayName)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .accessibilityHidden(true)
        }
        .frame(width: aperture.size.width, height: aperture.size.height)
        .transaction { $0.animation = nil }
    }

    private func wallet(_ layout: MobileWaistFilmTrack.Wallet, coordinate: CGFloat, reveal: CGFloat) -> some View {
        let focused = track.nearestSlot(to: coordinate)
        let slots = layout.slots(at: coordinate, count: stocks.count)
        let artworkPixels = layout.artworkPixelLimit(displayScale: displayScale)
        return VStack(spacing: 0) {
            ZStack {
                ForEach(slots, id: \.self) { slot in
                    let stock = stocks[track.index(at: slot)]
                    let relative = CGFloat(slot) - coordinate
                    let card = layout.card(at: relative, reveal: reveal, reduceMotion: reduceMotion)
                    let chosen = slot == restingSlot && motion == nil && fingerPosition == nil
                    Button { moveWallet(to: slot) } label: {
                        cover(stock, width: card.frame.width, height: card.frame.height,
                              artworkPixels: (-5.5...1.25).contains(relative) ? artworkPixels : nil)
                            .background(.black, in: MobileWaistFilmTrack.CoverPose.outline)
                            .overlay {
                                MobileWaistFilmTrack.CoverPose.outline
                                    .fill(.black.opacity(card.shade))
                                    .allowsHitTesting(false)
                                if chosen {
                                    MobileWaistFilmTrack.CoverPose.outline
                                        .strokeBorder(MobileStyle.accent.opacity(reveal), lineWidth: 2)
                                }
                            }
                            .materialSourceBadge(for: stock)
                            .overlay(alignment: .topLeading) {
                                Label {
                                    Text(stock.materialCardTitle)
                                } icon: {
                                    if chosen { Image(systemName: "checkmark").foregroundStyle(MobileStyle.accent) }
                                }
                                    .font(.caption2.weight(chosen ? .bold : .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.72), in: Capsule())
                                    .padding(.leading, 9)
                                    .padding(.top, 5)
                                    .accessibilityHidden(true)
                            }
                            .shadow(color: .black.opacity(chosen ? 0.48 : 0.31),
                                    radius: chosen ? 8 : 4, y: chosen ? 5 : 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(stock.displayName + stock.accessibilitySourceSuffix)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("\(accessibilityPrefix).\(slot - focused)")
                    .accessibilityHidden(card.opacity < 0.45)
                    .rotationEffect(.radians(Double(card.angle)), anchor: .bottomTrailing)
                    .opacity(card.opacity)
                    .position(x: card.frame.midX, y: card.frame.midY)
                    .zIndex(Double(slot - focused))
                }
            }
            .frame(width: layout.size.width, height: layout.laneHeight)
            .clipped()
            .overlay {
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(wheelTouch(vertical: true, pitch: layout.pitch) { point in
                        tapWallet(at: point, in: layout)
                    })
                    .accessibilityHidden(true)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .transaction { $0.animation = nil }
    }

    private func moveWallet(to slot: Int) {
        guard enabled else { return }
        browsingFilmPreview = false
        previewingTappedFilm = true
        preview(stocks[track.index(at: slot)].id)
        let now = ProcessInfo.processInfo.systemUptime
        let position = currentPosition(at: now)
        if abs(CGFloat(slot) - position) > 0.001 { setFold(1, at: now) }
        snap(to: slot, from: position)
    }

    private func tapWallet(at point: CGPoint, in layout: MobileWaistFilmTrack.Wallet) {
        let now = ProcessInfo.processInfo.systemUptime
        let position = currentPosition(at: now)
        let reveal = 1 - foldAmount(at: now)
        for slot in layout.slots(at: position, count: stocks.count).reversed() {
            let card = layout.card(at: CGFloat(slot) - position, reveal: reveal, reduceMotion: reduceMotion)
            let outline = MobileWaistFilmTrack.CoverPose.outline.path(in: CGRect(origin: .zero, size: card.frame.size))
            if card.opacity >= 0.35, card.contains(point, outline: outline.cgPath) {
                moveWallet(to: slot)
                return
            }
        }
    }

    private func cover(_ stock: Stock, width: CGFloat, height: CGFloat, artworkPixels: Int? = nil) -> some View {
        let outline = MobileWaistFilmTrack.CoverPose.outline
        return Group {
            if let artwork = stock.packagingArtworkURL {
                FilmstripThumbnail(url: artwork, fillsFrame: true, artworkPixels: artworkPixels)
            } else {
                Image(systemName: "film")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.white.opacity(0.08))
            }
        }
        .frame(width: width, height: height)
        .clipShape(outline)
        .overlay {
            outline
                .strokeBorder(stock.id == selectedID ? MobileStyle.accent.opacity(0.82) : .white.opacity(0.15), lineWidth: 1)
        }
        .contentShape(outline)
    }

    private func currentPosition(at now: TimeInterval) -> CGFloat {
        fingerPosition ?? motion?.position(at: now) ?? CGFloat(restingSlot)
    }

    private func foldAmount(at now: TimeInterval) -> CGFloat {
        reduceMotion ? 0 : fold?.amount(at: now) ?? 0
    }

    private func setFold(_ destination: CGFloat, at now: TimeInterval) {
        guard !reduceMotion else { fold = nil; return }
        let current = foldAmount(at: now)
        guard fold?.destination != destination else { return }
        if current == destination && destination == 0 {
            fold = nil
            return
        }
        fold = MobileWaistFilmTrack.Fold(origin: current, destination: destination, began: now,
                                        duration: destination == 0 ? 0.24 : 0.11)
    }

    private func wheelTouch(vertical: Bool, pitch: CGFloat, tap: @escaping (CGPoint) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($tracking) { _, active, _ in active = true }
            .onChanged { event in
                guard enabled, stocks.count > 1 else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let travel = vertical ? event.translation.height : event.translation.width
                let cross = vertical ? event.translation.width : event.translation.height
                if grab == nil {
                    guard abs(travel) >= 6, abs(travel) > abs(cross) else { return }
                    let current = currentPosition(at: now)
                    let takeover = motion != nil || fold?.destination == 0
                    grab = MobileWaistFilmTrack.Grab(position: current, translation: takeover ? travel : 0, pitch: pitch)
                    grabBegan = now
                    previewingTappedFilm = false
                    browsingFilmPreview = presentation == .wallet
                    lastDetent = track.nearestSlot(to: current)
                    lastTickTime = -.infinity
                    motion = nil
                    setFold(1, at: now)
                    detentHaptic.prepare()
                    settleHaptic.prepare()
                }
                guard let grab else { return }
                let coordinate = grab.position(at: travel)
                fingerPosition = coordinate
                let detent = track.nearestSlot(to: coordinate)
                if detent != lastDetent {
                    lastDetent = detent
                    if now - lastTickTime >= 0.070 {
                        detentHaptic.impactOccurred(intensity: 0.85)
                        detentHaptic.prepare()
                        lastTickTime = now
                    }
                }
            }
            .onEnded { event in
                guard enabled else { return }
                guard let grab else {
                    if hypot(event.translation.width, event.translation.height) < 6 {
                        tap(event.location)
                    }
                    return
                }
                let travel = vertical ? event.translation.height : event.translation.width
                let position = grab.position(at: travel)
                if reduceMotion {
                    snap(to: track.nearestSlot(to: position), from: position)
                } else {
                    let velocity = -(vertical ? event.velocity.height : event.velocity.width) / grab.pitch
                    let release = track.release(from: position, velocity: velocity,
                                                startedAt: ProcessInfo.processInfo.systemUptime,
                                                coastGain: MobileWaistFilmTrack.compactCoastGain(for: velocity))
                    snap(to: release.destination, from: position, release: release)
                }
            }
    }

    private func tapCover(at point: CGPoint, in aperture: MobileWaistFilmTrack.Aperture) {
        let now = ProcessInfo.processInfo.systemUptime
        let coordinate = currentPosition(at: now)
        let fold = foldAmount(at: now)
        let focused = track.nearestSlot(to: coordinate)
        let slots = stocks.count == 1 ? [focused] : Array(aperture.slots(around: focused, fold: fold))
        // Check front-to-back, the same order used to render the cards.
        for slot in slots.sorted(by: { abs(CGFloat($0) - coordinate) < abs(CGFloat($1) - coordinate) }) {
            let cover = aperture.cover(of: slot, at: coordinate, reduceMotion: reduceMotion, fold: fold)
            let local = CGPoint(x: point.x - cover.centerX, y: point.y - aperture.laneHeight / 2)
            if cover.pose.contains(local, width: aperture.width, height: aperture.height) {
                snap(to: slot, from: coordinate)
                return
            }
        }
    }

    private func snap(to slot: Int, from explicitPosition: CGFloat? = nil, release: MobileWaistFilmTrack.Settle? = nil) {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let position = explicitPosition ?? currentPosition(at: now)
        grab = nil
        grabBegan = nil
        fingerPosition = nil
        guard !reduceMotion, abs(position - CGFloat(slot)) > 0.001 || abs(release?.velocity ?? 0) > 0.001 else {
            settle(at: slot)
            return
        }
        settleHaptic.prepare()
        motion = release ?? MobileWaistFilmTrack.Settle(origin: position, destination: slot, velocity: 0, startedAt: now)
    }

    private func settle(at slot: Int) {
        let changed = track.index(at: restingSlot) != track.index(at: slot)
        restingSlot = slot
        motion = nil
        setFold(0, at: ProcessInfo.processInfo.systemUptime)
        guard enabled else { return }
        let id = stocks[track.index(at: slot)].id
        if changed { settleHaptic.impactOccurred() }
        if id != selectedID { select(id) }
        endBrowsingFilmPreview()
    }

    private func endBrowsingFilmPreview() {
        guard browsingFilmPreview || previewingTappedFilm else { return }
        browsingFilmPreview = false
        previewingTappedFilm = false
        preview(nil)
    }

    private func synchronizeSelection(force: Bool = false) {
        guard let index = stocks.firstIndex(where: { $0.id == selectedID }),
              force || track.index(at: restingSlot) != index else { return }
        endBrowsingFilmPreview()
        guard enabled else {
            restingSlot = track.closestSlot(of: index, to: restingSlot)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let current = currentPosition(at: now)
        let nearest = track.closestSlot(of: index, to: track.nearestSlot(to: current))
        // Picker changes use the same folded track and reveal as a swipe.
        // Index selection stays committed to the picker; only presentation moves.
        if abs(current - CGFloat(nearest)) > 0.001 { setFold(1, at: now) }
        snap(to: nearest, from: current)
    }
}

extension MobileWaistFilmTrack.CoverPose {
    static var outline: RoundedRectangle { RoundedRectangle(cornerRadius: 8) }

    func contains(_ point: CGPoint, width: CGFloat, height: CGFloat) -> Bool {
        guard let source = unproject(point) else { return false }
        let bounds = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        return Self.outline.path(in: bounds).contains(source)
    }

    func transform(width: CGFloat, height: CGFloat) -> ProjectionTransform {
        // The model projects in card-centered coordinates. SwiftUI takes
        // a homogeneous transform in the card's top-leading coordinates.
        let x = width / 2, y = height / 2
        let w = 1 - perspective * x
        var result = ProjectionTransform()
        result.m11 = horizontalScale + x * perspective
        result.m12 = y * perspective
        result.m13 = perspective
        result.m22 = verticalScale
        result.m31 = x * (w - horizontalScale)
        result.m32 = y * (w - verticalScale)
        result.m33 = w
        return result
    }
}
#endif

// A transformed View still advertises its unrotated bounds to its parent.
// Measure the real folded bank with its ordinary horizontal proposal, then
// advertise its transposed footprint so its overlay stays aligned with the
// physical edge of the finder without affecting the finder size.
private struct SidewaysCaptureBank: Layout {
    let span: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let bank = subviews.first else { return .zero }
        let size = bank.sizeThatFits(ProposedViewSize(width: span, height: nil))
        return CGSize(width: size.height, height: span)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(width: span, height: nil))
    }
}

private extension EnvironmentValues {
    @Entry var captureBankQuarterTurn: Double = 0
}

struct CameraControlOrientation: ViewModifier {
    @Environment(\.captureBankQuarterTurn) private var mountRotation
    let rotation: Double
    let animated: Bool
    let anchor: UnitPoint

    init(rotation: Double, animated: Bool, anchor: UnitPoint = .center) {
        self.rotation = rotation
        self.animated = animated
        self.anchor = anchor
    }

    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(rotation + mountRotation), anchor: anchor)
            .animation(animated ? .easeInOut(duration: 0.22) : nil, value: rotation)
    }
}

enum MobilePortraitCapture {
    static func render(_ data: Data, format: MobileCaptureFormat) -> Data? {
        autoreleasepool {
            let context = CIContext()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let input = CIImage(data: data),
                  let image = context.depthBlurEffectFilter(forImageData: data, options: nil)?.outputImage,
                  let space = input.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let rendered = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
            else { return nil }
            var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
            if let orientation = image.properties[kCGImagePropertyOrientation as String] {
                properties[kCGImagePropertyOrientation as String] = orientation
            }
            properties[kCGImageDestinationLossyCompressionQuality as String] = 0.96
            let bytes = NSMutableData()
            let type = format == .heic ? UTType.heic : UTType.jpeg
            guard let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, rendered, properties as CFDictionary)
            return CGImageDestinationFinalize(destination) ? bytes as Data : nil
        }
    }
}
