import SwiftUI
import UIKit
import Darwin
import CoreImage
import UniformTypeIdentifiers
import OSLog

typealias WireValue = ParamValue

enum MobileExportDestination { case share, photos }

enum MobileExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case jpeg = "JPEG", heif = "HEIF", png = "PNG", tiff = "TIFF 16-bit", di = "数字中间片"
    var id: String { rawValue }
    var hasLossyQuality: Bool { self == .jpeg || self == .heif }
    var isEightBit: Bool { hasLossyQuality || self == .png }
    var type: UTType { switch self { case .jpeg: .jpeg; case .heif: .heic; case .png: .png; case .tiff, .di: .tiff } }
    var fileExtension: String { switch self { case .jpeg: "jpg"; case .heif: "heic"; case .png: "png"; case .tiff, .di: "tif" } }

    /// What the format is called. The `rawValue` is persisted in saved export
    /// presets, so it stays as it is even where it reads as Chinese; only
    /// Digital Intermediate has a name to translate, the rest are format names
    /// that stay in English everywhere.
    @MainActor var title: String {
        switch self {
        case .di: "Cineon Log TIFF"
        default: rawValue
        }
    }
}

/// Persisted separately from editing intent. Old photos simply have no record.
enum MobileCameraPhotosState: String, Codable {
    case pending, submitting, notSaved, unconfirmed, saved

    var canSubmit: Bool { self == .pending }
    var recoveredAfterInterruption: Self {
        switch self { case .submitting: .unconfirmed; default: self }
    }
}

/// A foreground assertion only protects finite file/Photos work. Metal and
/// the sensor retain their existing foreground-only lifecycle gates.
@MainActor final class CameraSaveBackgroundLease {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private let endTask: (UIBackgroundTaskIdentifier) -> Void
    private(set) var expired = false

    init(begin: (@escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier = {
             UIApplication.shared.beginBackgroundTask(withName: "Silverphase camera save", expirationHandler: $0)
         }, end: @escaping (UIBackgroundTaskIdentifier) -> Void = { UIApplication.shared.endBackgroundTask($0) }) {
        endTask = end
        identifier = begin { [weak self] in self?.expire() }
        // Defend against a refused/synchronously expired assertion.
        if expired { finish() }
    }

    var canContinueInBackground: Bool { !expired && identifier != .invalid }
    private func expire() {
        expired = true
        finish()
    }
    func finish() {
        guard identifier != .invalid else { return }
        let old = identifier
        identifier = .invalid
        endTask(old)
    }
}

/// Safe interruption before the Photos transaction starts. Leave the durable
/// pending row alone; the app-level worker will resume it on activation.
struct CameraSaveDeferred: Error {}

struct CameraSaveSettings: Codable, Equatable {
    let options: MobileExportRecipe
    let pairedRAW: Bool
    let diBlue: Bool
    let cropRecalc: Bool
    let rawSharpening: Bool
    let rawLocalContrast: Bool
}

struct CameraSaveIntent: Codable {
    let recipe: [String: WireValue]
    let geometry: MobileGeometry
    let settings: CameraSaveSettings
    var portraitFallback: Bool? = nil
    func snapshot(_ stored: MobilePhoto) -> MobilePhoto {
        var photo = stored
        photo.recipe = recipe
        photo.geometry = geometry
        return photo
    }
}

/// Tiny write-ahead record for the gap between delivery of sensor bytes and
/// publication of the library manifest. The original is written only once;
/// a killed process can finish enrolling it without repeating the capture.
struct CameraCaptureJournal: Codable {
    var photo: MobilePhoto
    let captureRecipe: MobileCameraRecipe
    let settings: CameraSaveSettings
    var portraitRequested: Bool
    var portraitApplied: Bool? = nil
}

/// After crossing the PhotoKit boundary even CancellationError is ambiguous.
/// Never present this as a pre-write error or let the automatic retry resend it.
struct MobileCameraPhotosSubmissionError: LocalizedError {
    var diagnosticCode: Int? = nil
    var errorDescription: String? {
        let hint = TDetached("The Photos save result could not be confirmed. Check Photos before exporting again; look in Photo Info for the retained finished photo.",
                  "无法确认系统相册保存结果。重新导出前请先检查系统相册；可在照片信息中查找保留的成片。",
                  "無法確認系統相簿儲存結果。重新匯出前請先檢查系統相簿；可在照片資訊中查找保留的成片。")
        return diagnosticCode.map { hint + " (\($0))" } ?? hint
    }
}

struct MobilePhoto: Codable, Identifiable {
    var id = UUID()
    var name: String
    var filename: String
    var recipe: [String: WireValue] = [:]
    var geometry = MobileGeometry()
    var rating = 0
    var flag = "none"
    // Optional in the on-disk schema so pre-lock libraries remain readable.
    var protectedFromDeletion: Bool?
    var isProtectedFromDeletion: Bool { protectedFromDeletion == true }
    var exifSummary = ""
    var sourceMegapixels = 0.0
    var sourceAspect = 1.5
    var sourceTypeIdentifier: String?
    var libraryDay: Int?
    var libraryDate: Date?
    var cameraPhotosState: MobileCameraPhotosState?
    var cameraSaveIntent: CameraSaveIntent?

    var isRAWSource: Bool {
        (sourceTypeIdentifier.flatMap(UTType.init) ?? UTType(filenameExtension: URL(fileURLWithPath: filename).pathExtension))?
            .conforms(to: .rawImage) == true
    }
    // Manual edits take priority offscreen. Empty recipes and RAWs with
    // only import metering still render the default film in the viewer.
    var hasLibraryEdit: Bool {
        if !geometry.value.isIdentity { return true }
        if recipe.isEmpty { return false }
        var input = recipe
        for key in MobileCameraPrep.resultKeys { input[key] = nil }
        return input != [MobileCameraPrep.match: .bool(true), "auto_exposure": .bool(false)]
    }

    var needsCameraBrightnessMatch: Bool { MobileCameraPrep.needsMatch(recipe) }
}

/// Only this batch's private copies may be handed to share extensions.
final class MobileOriginalExport: Identifiable, Sendable {
    let id = UUID()
    let urls: [URL]
    private let folder: URL

    fileprivate init(folder: URL, urls: [URL]) {
        self.folder = folder
        self.urls = urls
    }

    deinit {
        let directory = folder
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // The library stores UUID filenames. Use the import name, but respect
    // extensions corrected by the RAW importer and never accept path components.
    static func filename(_ name: String, source: URL, used: inout Set<String>) -> String {
        let leaf = (name as NSString).lastPathComponent
        let ext = source.pathExtension
        let original = (leaf as NSString).pathExtension
        let suffix = ext.isEmpty || ext.lowercased() == original.lowercased() ? original : ext
        var stem = (leaf as NSString).deletingPathExtension
        if stem.isEmpty || stem.hasPrefix(".") || stem == "/" { stem = "Original" }
        let ending = suffix.isEmpty ? "" : "." + suffix
        var index = 1
        while true {
            let tail = (index == 1 ? "" : "-\(index)") + ending
            while !stem.isEmpty && stem.utf8.count + tail.utf8.count > 255 { stem.removeLast() }
            let candidate = stem + tail
            if used.insert(candidate.lowercased()).inserted { return candidate }
            index += 1
        }
    }
}

@MainActor @Observable final class MobileDocument {
    let preferences = MobilePreferences()
    var exportRecipe = UserDefaults.standard.data(forKey: "mobile.export.current").flatMap { try? JSONDecoder().decode(MobileExportRecipe.self, from: $0) } ?? MobileExportRecipe() {
        didSet { if let data = try? JSONEncoder().encode(exportRecipe) { UserDefaults.standard.set(data, forKey: "mobile.export.current") } }
    }
    var exportPresets = UserDefaults.standard.data(forKey: "mobile.export.presets").flatMap { try? JSONDecoder().decode([MobileExportRecipe].self, from: $0) } ?? [] {
        didSet { if let data = try? JSONEncoder().encode(exportPresets) { UserDefaults.standard.set(data, forKey: "mobile.export.presets") } }
    }
    var exportFolder: URL?
    var exportStatus = ""
    var exportedFiles: [URL] = []
    var photos: [MobilePhoto] = [] {
        didSet { libraryPhotosRevision &+= 1 }
    }
    @ObservationIgnored private(set) var libraryPhotosRevision: UInt64 = 0
    @ObservationIgnored private var libraryPositions: [UUID: Int] = [:]
    @ObservationIgnored private var libraryPositionsRevision: UInt64?
    // Keyed by photo and edit, never keep gallery pixels alive for this estimate.
    @ObservationIgnored private let galleryBorderSizes = NSCache<NSURL, NSValue>()
    @ObservationIgnored private let libraryPreviewKeys = NSCache<NSUUID, LibraryPreviewKeyEntry>()
    private(set) var libraryPreviewVersions: [UUID: Int] = [:]
    private(set) var libraryPreviewRevision: UInt64 = 0
    private(set) var gridPreviewRevision: UInt64 = 0
    // Committed edits drive the queue. Brightness calibration can update
    // photos during a job and must not cancel its own render.
    private(set) var thumbnailWorkRevision: UInt64 = 0
    @ObservationIgnored private var pendingThumbnails: Set<UUID> = []
    @ObservationIgnored private var indexedRendering: LibraryPreviewRendering?
    @ObservationIgnored private var gridRenderer: MobileEngine?
    @ObservationIgnored private var failedGridWrites: [UUID: (key: URL, edge: Int)] = [:]
    @ObservationIgnored private var pendingGridCalibrationSave = false
    @ObservationIgnored private let thumbnailAttempts: NSCache<NSURL, NSNumber> = {
        let attempts = NSCache<NSURL, NSNumber>()
        attempts.countLimit = 1024
        return attempts
    }()

    private func queueThumbnails(_ ids: some Sequence<UUID>) {
        pendingThumbnails.formUnion(ids)
        thumbnailWorkRevision &+= 1
    }

    private func indexGridThumbnails() {
        guard indexedRendering != libraryPreviewRendering else { return }
        indexedRendering = libraryPreviewRendering
        pendingThumbnails.formUnion(photos.lazy.map(\.id))
    }

#if DEBUG
    var pendingGridThumbnailCount: Int { pendingThumbnails.count }
    private(set) var manifestWriteCount = 0
    private(set) var gridWriteFailureCount = 0
    @ObservationIgnored var afterGridThumbnailWriteForTesting: ((MobileLibraryPreview.WriteResult) -> Void)?
#endif
    var selection: UUID? { didSet { if oldValue != selection { canvasState.reset(); pendingDefaultValues = [:] } } }
    private var pendingDefaultValues: [String: WireValue] = [:]
    let canvasState = MobileCanvasState()
    var image: CGImage?
    var original: CGImage?
    var cropSourceImage: CGImage?
    var cropEditing = false { didSet { if oldValue != cropEditing { cropSourceImage = nil; schedule() } } }
    var resolved: [String: WireValue] = [:]
    var latitude: MobileLatitude?
    var busy = false { didSet { if oldValue && !busy { queueDetailReconciliation() } } }
    private(set) var operation: MobileOperationProgress? {
        didSet {
            if let operation, oldValue?.id != operation.id { notification = nil }
            if oldValue != nil && operation == nil { queueDetailReconciliation() }
        }
    }
    private(set) var notification: MobileNotification?
    var currentNotification: MobileNotification? { operation.map(MobileNotification.operation) ?? notification }
    @discardableResult
    func postNotification(_ title: String, detail: String = "", style: MobileNotification.Style = .information,
                          fraction: Double? = nil, duration: Duration? = nil) -> UUID {
        let message = MobileNotification(style: style, title: title, detail: detail, fraction: fraction, duration: duration)
        notification = message
        return message.id
    }
    // Future progress producers retain this token. Stale producers cannot update
    // or dismiss a newer notification; updates never replay the entry animation.
    func updateNotification(_ id: UUID, detail: String, fraction: Double? = nil) {
        guard notification?.id == id else { return }
        notification?.detail = detail
        notification?.fraction = fraction
    }
    func dismissNotification(_ id: UUID) {
        guard notification?.id == id else { return }
        notification = nil
        error = nil
    }
    var isInteractionLocked: Bool { operation != nil || cameraRecoveryInProgress }
    var isImporting: Bool { operation?.kind == .importing }
    private var importWasIdleDisabled: Bool?
    private var importCancelledPreview = false
    var error: String? {
        didSet {
            if let error { postNotification(T("Processing did not finish", "处理未完成", "處理未完成"), detail: error, style: .failure) }
            else if notification?.style == .failure { notification = nil }
        }
    }
    var exported: URL?
    var delivering = false
    var notice: String? {
        get { notification?.style == .failure ? nil : notification?.title }
        set {
            if let newValue { postNotification(newValue, style: .success) }
            else { notification = nil }
        }
    }
    var active = true
    var showOriginal = false { didSet { if oldValue && !showOriginal { cancelOriginalDetail(clear: false); queueDetailReconciliation() } } }
    var pickingNeutral = false { didSet { if oldValue && !pickingNeutral { queueDetailReconciliation() } } }
    var neutralPreview: CGImage?
    var revision = 0
    private var undoStack: [MobileEditTransaction] = []
    private var redoStack: [MobileEditTransaction] = []
    private let engine = MobileEngine()
    private let detailRenderer = MobileDetailRenderer()
    var detailTile: MobileDetailTile?
    var detailBusy = false
    private let originalDetailEngine = MobileEngine()
    private var originalDetailWork: Task<Void, Never>?
    private var originalDetailGeneration = 0
    private var originalViewport: MobileViewport?
    private(set) var originalDetailTile: MobileDetailTile?
    private(set) var originalDetailBusy = false
    var originalNativeOutputSize: CGSize {
        if let size = originalDetailTile?.nativeSize { return size }
        if MobileFilmGate.presents(current?.recipe ?? [:]), let current, let original, lastFinalSourceMP > 0 {
            let ratio = sqrt(current.sourceMegapixels / lastFinalSourceMP)
            return CGSize(width: Double(original.width) * ratio, height: Double(original.height) * ratio)
        }
        return current?.geometry.outputSize(for: geometrySourceSize) ?? .zero
    }
    var previewStatus = ""

    /// The transient status line is cleared by asking what it currently says,
    /// and it says something in the user's language — so the two tests below
    /// have to compare against the same copy rather than against the literal
    /// the line used to hold. Getting this wrong is invisible in Chinese and
    /// leaves a stale status in the other two languages.
    private static var detailStatusPrefix: String { T("Detail", "细节", "細節") }
    private static var originalDetailStatusPrefix: String {
        T("Original detail", "原图细节", "原圖細節")
    }
    private(set) var development: MobileDevelopmentAssets? { didSet { if oldValue != nil && development == nil { queueDetailReconciliation() } } }
    private(set) var developmentRunning = false
    private var photosOfferedDevelopment: Set<UUID> = []
    func printNegative() { if development != nil { developmentRunning = true } }
    func finishDevelopment(_ id: UUID? = nil) {
        guard id == nil || development?.id == id else { return }
        development = nil; developmentRunning = false
    }
    var canvasZoomRequest = 0
    var canvasWantsNative = false
    private var fitPreviewEdge = 1920
    private var lastFinalRequestedEdge = 0
    private var lastCompletedPreviewRevision = -1
    private var previewDecoder: (id: UUID, version: String)?
    private var detailRetryAfter = 0.0
    private var lastMemoryWarning = -Double.infinity
    private var memoryWarningBurst = 0
    private var memoryRecoveryTask: Task<Void, Never>?
    private var nativeCanvasSize = CGSize.zero
    private var nativeCanvasSizeIsExact = false
    var nativeOutputSize: CGSize { nativeCanvasSize == .zero ? current?.geometry.outputSize(for: geometrySourceSize) ?? .zero : nativeCanvasSize }
    func zoomToNative() { canvasState.reset(native: true); canvasWantsNative = true; canvasZoomRequest += 1 }
    func zoomToFit() { canvasState.reset(); canvasWantsNative = false; canvasZoomRequest += 1 }
    private var finalPreviewEdge: Int {
#if DEBUG
        if let previewEdgeOverride { return previewEdgeOverride }
#endif
        let wanted = max(fitPreviewEdge, min(3840, Int(viewport?.pixelLongEdge ?? 0)))
        return preferences.values.lowerPreviewInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled ? min(1920, wanted) : wanted
    }
    private func simulationWorkingSize(_ photo: MobilePhoto) -> CGSize? {
        try? MobileSimulationSize.workingSize(in: photo.recipe, geometry: photo.geometry, aspect: photo.sourceAspect)
    }

    private func previewMegapixels(_ photo: MobilePhoto, edge: Int) -> Double {
        let native = nativeOutputSize
        return MobilePreviewPolicy.fitInputMegapixels(edge: edge, sourceAspect: photo.sourceAspect,
            sourceMP: photo.sourceMegapixels, outputLongEdge: max(native.width, native.height),
            simulationSize: simulationWorkingSize(photo), simulationEdge: MobileSimulationSize.edge(in: photo.recipe))
    }
    private var viewport: MobileViewport?
    private var detailTask: Task<Void, Never>?
    private var detailCleanupTask: Task<Void, Never>?
    private var detailReconciliationTask: Task<Void, Never>?
    private var detailGeneration = 0
    private var interactionStart: MobilePhoto?
    // The active row draws its own value. Let the render loop sample the latest
    // recipe without invalidating every observer of the library on each pan.
    @ObservationIgnored private var interactionRecipe: [String: WireValue]?
    // Unlike the processed preview, the crop canvas follows geometry directly.
    private var interactionGeometry: MobileGeometry?
    private var interactionTask: Task<Void, Never>?
    private var interactionGeneration = 0
    @ObservationIgnored private var displayedInteractionEdit: MobileEditSnapshot?
    private var interactionEdge = 1600
    private var activeInteractionEdge = 1600
    private var lastFinalSourceMP = 0.0
    private var activeInteractionSourceMP = 0.0
#if DEBUG
    private(set) var interactionFrames = 0
    private(set) var interactionSeconds: [Double] = []
    private(set) var interactionCachedFrames = 0
    var previewEdgeOverride: Int?
    func detailAudit() async -> [String: Int] { await detailRenderer.audit() }
    func viewportAudit() -> [String: Double] { ["requestedEdge": viewport?.pixelLongEdge ?? 0, "nativeEdge": max(nativeOutputSize.width, nativeOutputSize.height), "nativeExact": nativeCanvasSizeIsExact ? 1 : 0, "canvasWidthPixels": Double(viewport?.pixelSize.width ?? 0), "canvasHeightPixels": Double(viewport?.pixelSize.height ?? 0)] }
    func requestedViewportAudit() -> MobileViewport? { viewport }
    func originalViewportAudit() -> [String: Double] {
        ["widthPixels": Double(originalViewport?.pixelSize.width ?? 0), "heightPixels": Double(originalViewport?.pixelSize.height ?? 0)]
    }
    func detailRecipeAudit() async -> [String: WireValue] { await detailRenderer.auditRecipe() }
    func waitForPreviewCleanup() async { await detailCleanupTask?.value; await previewCleanupTask?.value }
#endif
    private let exportEngine = MobileEngine()
    // Camera capture renders through lifecycle-managed engines: backgrounding
    // cancels the Metal session via the work gate instead of letting a capture
    // task submit GPU work while the app is in the background. Develop previews
    // get their own engine; saving to Photos reuses the export engine so it
    // obeys the same background protection as the normal export path.
    private let cameraEngine = MobileEngine()
#if DEBUG
    private(set) var captureBrightnessFitAttempts = 0
    func meterCacheHits() async -> (reference: Int, linear: Int) {
        (await engine.meterReferenceHits, await engine.meterLinearHits)
    }
#endif
    private var previewAfterExport = false
    private var exportInterruptedByBackground = false
    private var renderTask: Task<Void, Never>?
    private var previewCleanupTask: Task<Void, Never>?
    private let directory: URL
    private var libraryWritable = false
    private(set) var interruptedCameraSaves = 0
    private var cameraPhotosInFlight: Set<UUID> = []
    private var cameraCaptureLeases: Set<ObjectIdentifier> = []
    private var cameraRecoveryEnabled = false
    private var cameraRecoveryRequested = false
    private var cameraRecoveryPerform: ((MobilePhoto, CameraSaveBackgroundLease) async throws -> Void)?
    private(set) var cameraRecoveryBudget: CameraRecoveryOverlapBudget?
    var cameraRecoveryInProgress: Bool { cameraRecoveryBudget != nil }
    private(set) var libraryReadError: String?
    var editorVisible = true
    private var editorPhotoIDs: Set<UUID>?
    var current: MobilePhoto? {
        guard let selection, var photo = libraryPhoto(withID: selection) else { return nil }
        if interactionStart?.id == selection {
            if let interactionRecipe { photo.recipe = interactionRecipe }
            if let interactionGeometry { photo.geometry = interactionGeometry }
        }
        return photo
    }
    var canUndo: Bool { !isInteractionLocked && !undoStack.isEmpty }
    var canRedo: Bool { !isInteractionLocked && !redoStack.isEmpty }

    init(directory: URL? = nil) {
        // Every diagnostic launch is isolated from the user's durable library.
        let arguments = ProcessInfo.processInfo.arguments
        let diagnostic = arguments.contains { $0.hasSuffix("regression") || $0 == "--smoke-test" || $0 == "--device-audit" }
        var diagnosticDirectory = URL.temporaryDirectory.appendingPathComponent("Silverphase-Diagnostics-" + UUID().uuidString, isDirectory: true)
        let presetDefaults: UserDefaults
#if DEBUG && targetEnvironment(simulator)
        if arguments.contains("--library-ui-regression") {
            // Unlike the standard app domain this belongs only to simulator
            // fixtures. A subsequent launch without reset sees the same presets.
            let suite = "com.silverphase.editor.tests.library-fixture"
            guard let defaults = UserDefaults(suiteName: suite) else {
                preconditionFailure("Cannot open isolated preset fixture defaults")
            }
            if arguments.contains("--reset-library-fixture") {
                defaults.removeObject(forKey: EditPresetStore.key)
            }
            presetDefaults = defaults
        } else {
            presetDefaults = .standard
        }
#else
        presetDefaults = .standard
#endif
        editPresets = EditPresetStore(defaults: presetDefaults)
#if DEBUG
        if arguments.contains("--library-ui-regression") {
            diagnosticDirectory = URL.temporaryDirectory.appendingPathComponent("Silverphase-Library-UI-Fixture", isDirectory: true)
            if arguments.contains("--reset-library-fixture") { try? FileManager.default.removeItem(at: diagnosticDirectory) }
        }
#endif
        self.directory = directory ?? (diagnostic
            ? diagnosticDirectory
            : URL.applicationSupportDirectory.appendingPathComponent("Silverphase", isDirectory: true))
        do {
            let snapshot = try MobileLibraryStore(directory: self.directory).load()
            photos = snapshot.photos
            selection = snapshot.selection.flatMap { id in photos.contains { $0.id == id } ? id : nil }
            libraryWritable = true
            reconcileCameraCaptureJournal()
            if !photos.isEmpty, let index = MobileLibraryPreview.LaunchIndex.load(from: gridIndexURL) {
                gridIndex = index
                gridDecoderHints = index.decoders ?? [:]
                for tile in index.tiles where gridDecoderHints[tile.id] == nil { gridDecoderHints[tile.id] = tile.decoder }
                gridThumbnails.preheat(index, photos: photos, settings: libraryPreviewRendering)
            }
            // A killed process cannot know whether an in-flight PhotoKit
            // transaction committed. Surface it, never resubmit blindly.
            let interrupted = photos.filter {
                $0.cameraPhotosState == .submitting ||
                ($0.cameraPhotosState == .pending && $0.cameraSaveIntent == nil)
            }
            if !interrupted.isEmpty {
                interruptedCameraSaves = interrupted.count
                var repaired = photos
                for index in repaired.indices {
                    if repaired[index].cameraPhotosState == .pending && repaired[index].cameraSaveIntent == nil {
                        // Old builds did not freeze output preferences; don't
                        // guess how their interrupted originals should be exported.
                        repaired[index].cameraPhotosState = .notSaved
                    } else {
                        repaired[index].cameraPhotosState = repaired[index].cameraPhotosState?.recoveredAfterInterruption
                    }
                }
                do {
                    try MobileLibraryStore(directory: self.directory).write(.init(photos: repaired, selection: selection))
                    photos = repaired
                } catch {
                    // Keep the original pending/submitting values if the
                    // repair cannot persist. Never rewrite them as saved.
                    Self.cameraSaveLog.error("Could not record interrupted camera saves: \((error as NSError).code)")
                }
            }
        } catch { libraryReadError = T("Could not read the library: \(error.localizedDescription)", "读取图库失败：\(error.localizedDescription)", "讀取圖庫失敗：\(error.localizedDescription)"); self.error = libraryReadError }
    }

    func openEditor(_ id: UUID, ids: [UUID]? = nil) {
        editorPhotoIDs = ids.map(Set.init)
        editorVisible = true
        if selection == id { schedule() } else { select(id) }
    }
    func closeEditor() {
        endParameterInteraction(); save(); finishDevelopment(); showOriginal = false
        editorVisible = false; editorPhotoIDs = nil; cropEditing = false; cancelDetail(); viewport = nil
        pickingNeutral = false; neutralPreview = nil
        revision += 1; renderTask?.cancel(); engine.workGate.cancel()
        image = nil; original = nil; cropSourceImage = nil; busy = false
        queuePreviewClose()
    }

    private final class LibraryPreviewKeyEntry {
        let recipe: [String: WireValue]
        let geometry: MobileGeometry
        let cropRemapsEffects: Bool
        let diBlueCompensation: Bool
        let rawDecodeSharpening: Bool
        let rawDecodeLocalContrast: Bool
        let decoderVersion: String
        let url: URL

        init(photo: MobilePhoto, cropRemapsEffects: Bool, diBlueCompensation: Bool,
             rawDecodeSharpening: Bool, rawDecodeLocalContrast: Bool, decoderVersion: String) {
            self.decoderVersion = decoderVersion
            recipe = photo.recipe
            geometry = photo.geometry
            self.cropRemapsEffects = cropRemapsEffects
            self.diBlueCompensation = diBlueCompensation
            self.rawDecodeSharpening = rawDecodeSharpening
            self.rawDecodeLocalContrast = rawDecodeLocalContrast
            url = MobileLibraryPreview.url(photo: photo, cropRemapsEffects: cropRemapsEffects, diBlueCompensation: diBlueCompensation,
                                           rawDecodeSharpening: rawDecodeSharpening, rawDecodeLocalContrast: rawDecodeLocalContrast,
                                           decoderVersion: decoderVersion)
        }
    }

    func libraryPhoto(withID id: UUID) -> MobilePhoto? {
        guard let index = libraryIndex(for: id) else { return nil }
        return photos[index]
    }

    private func libraryIndex(for id: UUID) -> Int? {
        let records = photos
        if let index = libraryPositions[id], records.indices.contains(index), records[index].id == id {
            return index
        }
        guard libraryPositionsRevision != libraryPhotosRevision else { return nil }
        // An edit to a recipe does not change positions. Rebuild only when a
        // lookup detects that the index no longer describes the collection.
        libraryPositions = records.enumerated().reduce(into: [:]) { $0[$1.element.id] = $1.offset }
        libraryPositionsRevision = libraryPhotosRevision
        return libraryPositions[id]
    }

    struct LibraryPreviewRendering: Equatable {
        let cropRemapsEffects: Bool
        let diBlueCompensation: Bool
        let rawDecodeSharpening: Bool
        let rawDecodeLocalContrast: Bool
    }

    var libraryPreviewRendering: LibraryPreviewRendering {
        let values = preferences.values
        return LibraryPreviewRendering(cropRemapsEffects: values.cropRemapsEffects,
                                       diBlueCompensation: values.diBlueCompensation,
                                       rawDecodeSharpening: values.rawDecodeSharpening,
                                       rawDecodeLocalContrast: values.rawDecodeLocalContrast)
    }

    // Scrolling a cold gallery must not open CIRAWFilter on the main thread.
    private static let probeQueue = DispatchQueue(label: "Silverphase.RAWVersion", qos: .utility)
    @ObservationIgnored private var probedSources: Set<URL> = []

    // Only a hint for locating a previous launch's grid JPEG. Never pin a
    // decoder, calibrate exposure or render from it. A real probe wins.
    @ObservationIgnored private var gridDecoderHints: [UUID: String] = [:]
    @ObservationIgnored let gridThumbnails = LibraryThumbnailCache()
    @ObservationIgnored private var gridIndex: MobileLibraryPreview.LaunchIndex?
    @ObservationIgnored private var hintSave: Task<Void, Never>?
    private var gridIndexURL: URL {
        URL.cachesDirectory.appendingPathComponent("Grid-" + directory.lastPathComponent + ".json")
    }

    func rememberGridStart(_ requests: [LibraryThumbnailRequest]) {
        let tiles = requests.prefix(MobileLibraryPreview.LaunchIndex.limit).compactMap { request -> MobileLibraryPreview.LaunchTile? in
            guard let id = request.rawSourceID else { return nil }
            return .init(id: id, decoder: RAWDecoder.knownVersion(for: request.original) ?? gridDecoderHints[id])
        }
        let index = MobileLibraryPreview.LaunchIndex(system: ProcessInfo.processInfo.operatingSystemVersionString, tiles: tiles)
        guard gridIndex?.tiles != tiles else { return }
        gridIndex = index
        saveGridIndex()
    }

    private func saveGridIndex() {
        hintSave?.cancel()
        let url = gridIndexURL
        hintSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self else { return }
            let index = MobileLibraryPreview.LaunchIndex(system: ProcessInfo.processInfo.operatingSystemVersionString,
                tiles: gridIndex?.tiles ?? [], decoders: gridDecoderHints)
            await Task.detached(priority: .utility) {
                try? JSONEncoder().encode(index).write(to: url, options: .atomic)
            }.value
        }
    }

    func gridPreviewURL(_ photo: MobilePhoto) -> URL {
        guard photo.isRAWSource else { return libraryPreviewURL(photo) }
        // Preserve the exact recipe key across launches. Only the grid can
        // consult a hint while the real decoder probe is pending.
        let version = previewVersion(photo)
        let hint = version == "unavailable" ? gridDecoderHints[photo.id] : nil
        return libraryPreviewURL(photo, version: hint ?? version)
    }

    private func previewVersion(_ photo: MobilePhoto) -> String {
        guard photo.isRAWSource else { return "" }
        let source = url(for: photo)
        if let version = RAWDecoder.knownVersion(for: source) { return version }
        if probedSources.insert(source).inserted {
            let id = photo.id
            Self.probeQueue.async { [weak self] in
                let version = RAWDecoder.version(for: source)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // A probe changes the URL when necessary. It never writes
                    // pixels, so do not evict a warm cell by bumping its version.
                    let prior = gridDecoderHints[id] ?? "unavailable"
                    if prior != version, libraryPhoto(withID: id) != nil {
                        gridDecoderHints[id] = version == "unavailable" ? nil : version
                        saveGridIndex()
                        gridPreviewRevision &+= 1
                    }
                    if version != "unavailable" { libraryPreviewRevision &+= 1 }
                }
            }
        }
        return "unavailable"
    }

    private func decodeStamp(_ version: String, settings: CameraSaveSettings? = nil) -> String {
        RAWDecoder.cacheStamp(version: version, useSystemLocalContrast: settings?.rawLocalContrast ?? preferences.values.rawDecodeLocalContrast,
                              sharpening: settings?.rawSharpening ?? preferences.values.rawDecodeSharpening)
    }

    func needsCameraBrightnessMatch(_ photo: MobilePhoto) -> Bool {
        guard photo.isRAWSource, MobileCameraPrep.enabled(photo.recipe) else { return false }
        var candidate = photo
        MobileCameraPrep.invalidateDecode(decodeStamp(previewVersion(photo)), in: &candidate.recipe)
        return candidate.needsCameraBrightnessMatch
    }

    func libraryPreviewURL(_ photo: MobilePhoto) -> URL {
        libraryPreviewURL(photo, version: previewVersion(photo))
    }

    private func libraryPreviewURL(_ photo: MobilePhoto, version: String) -> URL {
        let rendering = libraryPreviewRendering
        let crop = rendering.cropRemapsEffects
        let blue = rendering.diBlueCompensation
        let sharp = photo.isRAWSource && rendering.rawDecodeSharpening
        let contrast = photo.isRAWSource && rendering.rawDecodeLocalContrast
        let key = photo.id as NSUUID
        if let cached = libraryPreviewKeys.object(forKey: key), cached.cropRemapsEffects == crop,
           cached.diBlueCompensation == blue, cached.rawDecodeSharpening == sharp,
           cached.rawDecodeLocalContrast == contrast, cached.decoderVersion == version,
           cached.recipe == photo.recipe, cached.geometry == photo.geometry {
            return cached.url
        }
        let entry = LibraryPreviewKeyEntry(photo: photo, cropRemapsEffects: crop, diBlueCompensation: blue,
                                           rawDecodeSharpening: sharp, rawDecodeLocalContrast: contrast, decoderVersion: version)
        libraryPreviewKeys.countLimit = 256
        libraryPreviewKeys.setObject(entry, forKey: key)
        return entry.url
    }
    func libraryRenderRequestKey(_ photo: MobilePhoto) -> URL {
        var input = photo
        // Camera matching writes result metadata during the same fit job.
        // That is not a new user edit. Cache files still use the full recipe.
        for field in MobileCameraPrep.resultKeys {
            input.recipe[field] = nil
        }
        // A late fallback changes the fit backing a zoomed tile. Observe the
        // notification, but keep ordinary writes of the same version idempotent.
        if photo.isRAWSource { _ = libraryPreviewRevision }
        return MobileLibraryPreview.url(photo: input, cropRemapsEffects: preferences.values.cropRemapsEffects,
                                        diBlueCompensation: preferences.values.diBlueCompensation,
                                        rawDecodeSharpening: preferences.values.rawDecodeSharpening,
                                        rawDecodeLocalContrast: preferences.values.rawDecodeLocalContrast,
                                        decoderVersion: previewVersion(photo))
    }
    private func cameraRenderRecipe(_ photo: MobilePhoto, settings: CameraSaveSettings? = nil,
                                    holdingFrom start: MobilePhoto? = nil) -> [String: WireValue] {
        var recipe = photo.recipe
        recipe["_diBlue"] = .bool(settings?.diBlue ?? preferences.values.diBlueCompensation)
        recipe["_cropRecalc"] = .bool(settings?.cropRecalc ?? preferences.values.cropRemapsEffects)
        if photo.isRAWSource {
            let version = RAWDecoder.knownVersion(for: url(for: photo))
            MobileCameraPrep.invalidateDecode(decodeStamp(version ?? "unavailable", settings: settings), in: &recipe,
                                              holdingFrom: start?.id == photo.id ? start?.recipe : nil)
            recipe[MobileInputColor.rawVersionKey] = version.map { .string($0) }
            recipe[MobileInputColor.rawDecodeSharpeningKey] = .bool(settings?.rawSharpening ?? preferences.values.rawDecodeSharpening)
            recipe[MobileInputColor.rawDecodeLocalContrastKey] = .bool(settings?.rawLocalContrast ?? preferences.values.rawDecodeLocalContrast)
        }
        return recipe
    }

    func developCameraPhoto(_ captured: MobilePhoto, animate: Bool) async throws
        -> (photo: MobilePhoto, presentation: MobileCameraDevelopment) {
        return try await withPreparedPhoto(captured, using: cameraEngine, captured: true) { photo in
            let key = libraryPreviewURL(photo)
            let preview = try await cameraEngine.cameraDevelopment(url: url(for: photo), recipe: cameraRenderRecipe(photo),
                                                                  geometry: photo.geometry, animate: animate)
            if key == libraryPreviewURL(photo) { cacheLibraryPreview(preview.libraryImage, photo: photo, key: key) }
            // The in-app shutter normally ran the reveal from its finder
            // snapshot. Avoid replaying it when that photo opens in the editor.
            if preview.animation != nil || (!animate && !UIAccessibility.isReduceMotionEnabled) {
                photosOfferedDevelopment.insert(photo.id)
            }
            return (photo, preview)
        }
    }

    /// Render the current edit independently of the editor's Metal session.
    /// The library's 384px thumbnail remains a fast first frame, never the
    /// final rendition. Use a fit-tier size, bounded for older iPhones.
    func renderLibraryDetail(_ photo: MobilePhoto, fitEdge: Int, using renderer: MobileEngine) async throws -> (image: CGImage, cacheKey: URL) {
        let trace = GalleryRenderTrace("fit")
        trace.mark("brightness calibration start; baseline=\(photo.recipe[MobileCameraPrep.baseline] != nil)")
        return try await withPreparedPhoto(photo, using: renderer) { resolvedPhoto in
            trace.mark("brightness calibration end; recipe updated=\(resolvedPhoto.recipe != photo.recipe)")
            let edge = preferences.values.lowerPreviewInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled
                ? min(1600, fitEdge) : fitEdge
            let aspect = photo.sourceAspect.isFinite && photo.sourceAspect > 0 ? photo.sourceAspect : 1
            let sourceMP = photo.sourceMegapixels > 0 ? photo.sourceMegapixels : MobilePreviewPolicy.megapixels(edge: edge, aspect: aspect)
            let height = sqrt(sourceMP * 1_000_000 / aspect)
            let source = CGSize(width: height * aspect, height: height)
            let simulation = simulationWorkingSize(resolvedPhoto)
            let input = simulation ?? source
            let output = galleryPictureSize(resolvedPhoto, input: input)
            let requested = MobilePreviewPolicy.fitInputMegapixels(edge: edge, sourceAspect: aspect,
                sourceMP: sourceMP, outputLongEdge: max(output.width, output.height), simulationSize: simulation,
                simulationEdge: MobileSimulationSize.edge(in: resolvedPhoto.recipe))
            let target = GalleryPreviewSizing.fitMP(requested: requested, inputSize: input, pictureSize: output,
                                                    availableBytes: Double(os_proc_available_memory()))
            try Task.checkCancellation()
            let key = libraryPreviewURL(resolvedPhoto)
            let image = try await renderer.renderGalleryFrame(url: url(for: resolvedPhoto), recipe: cameraRenderRecipe(resolvedPhoto),
                                                              geometry: resolvedPhoto.geometry, megapixels: target, trace: trace)
            try Task.checkCancellation()
            // A preference change while rendering invalidates both the raster
            // write and the measured canvas for this cache identity.
            if key == libraryPreviewURL(resolvedPhoto) {
                if resolvedPhoto.recipe["overscan_active"]?.boolValue == true {
                    let native = GalleryPreviewSizing.nativeCanvas(fit: CGSize(width: image.width, height: image.height),
                        inputMP: target, nativeMP: simulation.map(MobileSimulationSize.megapixels) ?? sourceMP)
                    galleryBorderSizes.countLimit = 64
                    galleryBorderSizes.setObject(NSValue(cgSize: native), forKey: key as NSURL)
                }
                cacheLibraryPreview(image, photo: resolvedPhoto, key: key, longerEdgeOnly: true)
            }
            return (image, key)
        }
    }

    // Process one item at a time, resolving the record again after every
    // suspension. A later paste, undo, preference change or deletion wins.
    func maintainGridThumbnails(visible: [(UUID, Int)]) async {
        indexGridThumbnails()
        let visibleIDs = Set(visible.map { $0.0 })
        let revision = thumbnailWorkRevision
        let rendering = libraryPreviewRendering
        func allowed() -> Bool {
            active && !Task.isCancelled && !editorVisible && !isInteractionLocked && !delivering &&
            !ProcessInfo.processInfo.isLowPowerModeEnabled &&
            revision == thumbnailWorkRevision && rendering == libraryPreviewRendering
        }
        guard allowed() else { return }
        let renderer = gridRenderer ?? MobileEngine()
        gridRenderer = renderer
        // Only derived fits are coalesced. User edits and scene transitions
        // still synchronously save the current full snapshot. A killed pass
        // can at worst need to regenerate fits, never lose a committed edit.
        func flushFits() { if pendingGridCalibrationSave { save() } }
        defer { flushFits() }
        var retryIDs: [UUID] = []
        func process(_ id: UUID, edge requested: Int) async {
            guard let photo = libraryPhoto(withID: id) else { return }
            // A warm offscreen hit needs no RAW probe. Visible requests
            // independently verify the hint before any rendering.
            let visible = visibleIDs.contains(id)
            let key: URL
            if !visible, photo.isRAWSource, let hint = gridDecoderHints[id] {
                key = libraryPreviewURL(photo, version: RAWDecoder.knownVersion(for: url(for: photo)) ?? hint)
            } else {
                key = gridPreviewURL(photo)
            }
            let previousFailure = failedGridWrites[id]
            let retryEdge = previousFailure?.key == key ? previousFailure?.edge : nil
            let edge = max(requested, retryEdge ?? 0)
            let old = await Task.detached(priority: .utility) { MobileLibraryPreview.pixelEdge(at: key) }.value
            guard allowed() else { return }
            // Tiny originals or aggressive crops may never reach the requested tier.
            let attempted = thumbnailAttempts.object(forKey: key as NSURL)?.intValue ?? 0
            if let old, (!visible && retryEdge == nil) || old * 6 / 5 >= edge || attempted >= edge {
                failedGridWrites[id] = nil
                pendingThumbnails.remove(id)
                return
            }
            do {
                try await withTaskCancellationHandler {
                    try await withPreparedPhoto(photo, using: renderer, cacheFitFailure: false, batchGridFit: true) { ready in
                        try Task.checkCancellation()
                        let url = libraryPreviewURL(ready)
                        guard allowed(), let current = libraryPhoto(withID: id), libraryPreviewURL(current) == url else {
                            throw CancellationError()
                        }
                        if key != url, let existing = await Task.detached(priority: .utility, operation: {
                            MobileLibraryPreview.pixelEdge(at: url)
                        }).value, (!visible && retryEdge == nil) || existing * 6 / 5 >= edge {
                            return
                        }
                        try Task.checkCancellation()
                        let source = self.url(for: ready)
                        let mp = thumbnailMegapixels(ready, edge: max(448, edge))
                        let image = try await renderer.renderGalleryFrame(url: source, recipe: cameraRenderRecipe(ready),
                                                                         geometry: ready.geometry, megapixels: mp)
                        guard allowed(), let current = libraryPhoto(withID: id), libraryPreviewURL(current) == url else {
                            throw CancellationError()
                        }
                        let result = await Task.detached(priority: .utility) {
                            MobileLibraryPreview.writeResult(image, to: url, source: source, longerEdgeOnly: true)
                        }.value
#if DEBUG
                        afterGridThumbnailWriteForTesting?(result)
#endif
                        // The atomic file write may have completed just as a
                        // scroll cancelled this pass. Publish that durable
                        // raster if its identity is still current; otherwise
                        // a later cache hit can skip notification forever.
                        guard let current = libraryPhoto(withID: id), libraryPreviewURL(current) == url else {
                            throw CancellationError()
                        }
                        if result == .written { libraryPreviewDidWrite(id) }
                        guard allowed() else { throw CancellationError() }
                        switch result {
                        case .written, .alreadySufficient: break
                        case .failed:
#if DEBUG
                            gridWriteFailureCount += 1
#endif
                            pendingThumbnails.insert(id)
                            failedGridWrites[id] = (url, edge)
                            retryIDs.append(id)
                            throw GridCacheWriteFailure()
                        }
                        thumbnailAttempts.setObject(NSNumber(value: edge), forKey: url as NSURL)
                    }
                } onCancel: { renderer.workGate.cancel() }
                if allowed() { pendingThumbnails.remove(id); failedGridWrites[id] = nil }
            } catch {
                // Best effort. Keep failed or interrupted work for the next
                // idle window, without changing the editor's error state.
            }
        }
        for (id, edge) in visible {
            guard allowed() else { break }
            await process(id, edge: edge)
        }
        if allowed(), !pendingThumbnails.isEmpty {
            // Snapshot only IDs. An idle brightness fit may change the record
            // while this pass is running. Keep the default pass in library order.
            var edited: [UUID] = [], defaults: [UUID] = []
            for photo in photos where pendingThumbnails.contains(photo.id) && !visibleIDs.contains(photo.id) {
                if photo.hasLibraryEdit { edited.append(photo.id) }
                else { defaults.append(photo.id) }
            }
            for id in edited + defaults {
                guard allowed(), ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { break }
                await process(id, edge: 448)
                await Task.yield()
            }
        }
        flushFits()
        // Retry I/O failures, not failed decodes or cancelled edits. Cap the
        // retries per idle window, keeping unresolved items for the next one.
        for delay in [1, 3] {
            guard allowed(), !retryIDs.isEmpty else { break }
            let ids = retryIDs
            retryIDs.removeAll(keepingCapacity: true)
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            for id in ids {
                guard allowed(), ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { break }
                if let failed = failedGridWrites[id] { await process(id, edge: failed.edge) }
            }
        }
        await renderer.close()
    }

    private struct GridCacheWriteFailure: Error {}

    private func thumbnailMegapixels(_ photo: MobilePhoto, edge: Int) -> Double {
        let aspect = LibraryThumbnailSizePolicy.normalized(photo.sourceAspect)
        let estimated = MobilePreviewPolicy.megapixels(edge: edge, aspect: aspect)
        let sourceMP = photo.sourceMegapixels > 0 ? photo.sourceMegapixels : estimated
        let height = sqrt(sourceMP * 1_000_000 / aspect)
        let source = CGSize(width: height * aspect, height: height)
        let simulation = simulationWorkingSize(photo)
        let output = galleryPictureSize(photo, input: simulation ?? source)
        return MobilePreviewPolicy.fitInputMegapixels(edge: edge, sourceAspect: aspect, sourceMP: sourceMP,
            outputLongEdge: max(output.width, output.height), simulationSize: simulation,
            simulationEdge: MobileSimulationSize.edge(in: photo.recipe))
    }

    func renderLibraryDraft(_ photo: MobilePhoto, using renderer: MobileEngine) async throws -> CGImage {
        let aspect = photo.sourceAspect.isFinite && photo.sourceAspect > 0 ? photo.sourceAspect : 1
        let estimated = MobilePreviewPolicy.megapixels(edge: 800, aspect: aspect)
        return try await renderer.renderGalleryFrame(url: url(for: photo), recipe: cameraRenderRecipe(photo),
                                                    geometry: photo.geometry, megapixels: estimated, draft: true,
                                                    trace: GalleryRenderTrace("draft"))
    }

    private func galleryPictureSize(_ photo: MobilePhoto, input: CGSize) -> CGSize {
        let picture = photo.geometry.outputSize(for: input)
        guard let aspect = MobileFilmGate.aspect(for: picture, recipe: photo.recipe) else { return picture }
        return GalleryPreviewSizing.gateRect(in: CGRect(origin: .zero, size: picture), aspect: aspect).size
    }

    func galleryNativeOutput(_ photo: MobilePhoto, original: Bool) -> CGSize {
        let aspect = photo.sourceAspect
        guard aspect.isFinite, aspect > 0, photo.sourceMegapixels.isFinite, photo.sourceMegapixels > 0 else { return .zero }
        let height = sqrt(photo.sourceMegapixels * 1_000_000 / aspect)
        let source = CGSize(width: height * aspect, height: height)
        if !original, photo.recipe["overscan_active"]?.boolValue == true,
           let measured = galleryBorderSizes.object(forKey: libraryPreviewURL(photo) as NSURL) {
            return measured.cgSizeValue
        }
        return galleryPictureSize(photo, input: original ? source : simulationWorkingSize(photo) ?? source)
    }

    // A native tile can be the first request that rejects RAW 9. The original
    // path uses displayRAW directly and can switch without throwing. Never
    // publish either kind of tile on top of a different decoder's preview.
    func checkedDetail(_ photo: MobilePhoto,
                       render: @MainActor ([String: WireValue]) async throws -> MobileDetailTile) async throws -> MobileDetailTile {
        let settings = cameraRenderRecipe(photo)
        guard photo.isRAWSource else { return try await render(settings) }
        let source = url(for: photo)
        let requested = settings[MobileInputColor.rawVersionKey]?.stringValue
        let result: Result<MobileDetailTile, Error>
        do { result = .success(try await render(settings)) }
        catch { result = .failure(error) }
        // Even a cancelled comparison may have pinned the stock decoder.
        if RAWDecoder.knownVersion(for: source) != requested {
            libraryPreviewDidWrite(photo.id)
            if editorVisible, selection == photo.id { queueDetailReconciliation() }
            try Task.checkCancellation()
            throw MobileInputColor.DecoderChanged()
        }
        try Task.checkCancellation()
        return try result.get()
    }

    func renderLibraryOriginalTile(_ photo: MobilePhoto, viewport: MobileViewport,
                                   using renderer: MobileEngine) async throws -> MobileDetailTile {
        try await checkedDetail(photo) { recipe in
            try await renderer.originalDetail(url: url(for: photo), recipe: recipe,
                                              geometry: photo.geometry, viewport: viewport.rect,
                                              pixelLongEdge: viewport.pixelLongEdge, gallery: true)
        }
    }

    func renderLibraryTile(_ photo: MobilePhoto, viewport: MobileViewport,
                           using renderer: MobileDetailRenderer) async throws -> MobileDetailTile {
        let native = galleryNativeOutput(photo, original: false)
        return try await checkedDetail(photo) { recipe in
            try await renderer.tile(url: url(for: photo), recipe: recipe,
                                    geometry: photo.geometry, viewport: viewport.rect, pixelLongEdge: viewport.pixelLongEdge,
                                    galleryFitEdge: viewport.previewLongEdge,
                                    galleryNativeEdge: max(native.width, native.height), trace: GalleryRenderTrace("detail"))
        }
    }

#if DEBUG
    private func galleryBenchmarkJPEGCandidate() -> MobilePhoto? {
        photos.first {
            abs($0.sourceMegapixels - 43.228848) < 0.008 &&
                ($0.sourceTypeIdentifier.flatMap(UTType.init)?.conforms(to: .jpeg) == true
                 || UTType(filenameExtension: url(for: $0).pathExtension)?.conforms(to: .jpeg) == true)
        }
    }

    func runGalleryNativeComparison() async {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".galleryqa") == true else { return }
        let output = URL.documentsDirectory.appendingPathComponent("gallery-native-comparison.json")
        func save(_ content: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output, options: .atomic)
            }
        }
        guard let photo = galleryBenchmarkJPEGCandidate() else {
            save(["status": "matching test dimensions not found"]); return
        }
        save(["status": "running"])
        var results: [[String: Any]] = []
        for original in [true, false] {
            let dimensions = galleryNativeOutput(photo, original: original)
            let edge = Double(max(dimensions.width, dimensions.height))
            let viewport = MobileViewport(rect: CGRect(x: 0.27, y: 0.25, width: 0.43, height: 0.30),
                                          zoom: 4, pixelLongEdge: edge, previewLongEdge: 1920)
            let start = ProcessInfo.processInfo.systemUptime
            let mode = original ? "original" : "film"
            do {
                let tile: MobileDetailTile
                if original {
                    tile = try await renderLibraryOriginalTile(photo, viewport: viewport, using: MobileEngine())
                } else {
                    let renderer = MobileDetailRenderer()
                    tile = try await renderLibraryTile(photo, viewport: viewport, using: renderer)
                    await renderer.clear()
                }
                let actual = max(Double(tile.image.width) / tile.rect.width, Double(tile.image.height) / tile.rect.height)
                results.append(["mode": mode, "native": tile.nativeSize != nil, "expectedEdge": Int(edge.rounded()),
                                "equivalentEdge": Int(actual.rounded()), "ms": Int((ProcessInfo.processInfo.systemUptime - start) * 1000)])
            } catch {
                results.append(["mode": mode, "native": false, "error": String(describing: type(of: error))])
            }
            save(["status": "running", "sourceMP": photo.sourceMegapixels, "samples": results])
        }
        save(["status": "complete", "sourceMP": photo.sourceMegapixels, "samples": results])
    }

    /// QA-only device benchmark. Reuse the already on-device asset by its
    /// measured dimensions without copying pixels or recording its identity.
    func runGalleryJPEGComparison() async {
        let output = URL.documentsDirectory.appendingPathComponent("gallery-jpeg-comparison.json")
        func save(_ report: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output, options: .atomic)
            }
        }
        guard Bundle.main.bundleIdentifier?.hasSuffix(".galleryqa") == true else { return }
        guard let photo = galleryBenchmarkJPEGCandidate() else {
            save(["status": "matching test dimensions not found"]); return
        }
        let url = url(for: photo)
        let size = photo.geometry.outputSize(for: CGSize(width: photo.sourceAspect * 10000, height: 10000))
        let originalLong = sqrt(photo.sourceMegapixels * 1_000_000 * max(photo.sourceAspect, 1 / photo.sourceAspect))
        let outputLong = originalLong * max(size.width, size.height) / max(photo.sourceAspect * 10000, 10000)
        let mp = min(3.3, MobilePreviewPolicy.fitInputMegapixels(edge: 1920, sourceAspect: photo.sourceAspect,
                                    sourceMP: photo.sourceMegapixels, outputLongEdge: outputLong))
        let recipe = cameraRenderRecipe(photo)
        var rows: [[String: Any]] = []
        for mode in ["previous-gallery", "imageio-gallery", "editor-reference", "imageio-gallery", "previous-gallery"] {
            let engine = MobileEngine()
            let trace = GalleryRenderTrace("benchmark " + mode)
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let image: CGImage
                if mode == "editor-reference" {
                    let result = try await engine.render(url: url, recipe: recipe, megapixels: mp,
                                                         geometry: photo.geometry, galleryTrace: trace)
                    image = try await engine.presentationImage(result, recipe: recipe, geometry: photo.geometry)
                } else {
                    var settings = recipe
                    if mode == "previous-gallery" { settings["_galleryLegacyJPEG"] = .bool(true) }
                    image = try await engine.renderGalleryFrame(url: url, recipe: settings, geometry: photo.geometry,
                                                                megapixels: mp, trace: trace)
                }
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                rows.append(["mode": mode, "ms": ms, "width": image.width, "height": image.height])
            } catch {
                rows.append(["mode": mode, "error": String(describing: type(of: error))])
            }
            await engine.close()
            save(["status": "running", "sourceMP": photo.sourceMegapixels, "samples": rows])
        }
        save(["status": "complete", "sourceMP": photo.sourceMegapixels, "samples": rows])
    }
#endif

    private static let cameraSaveLog = Logger(subsystem: "com.silverphase.editor", category: "CameraPhotos")

    private var cameraJournalDirectory: URL { directory.appendingPathComponent("CameraInbox", isDirectory: true) }
    private func cameraJournalURL(_ id: UUID) -> URL {
        cameraJournalDirectory.appendingPathComponent(id.uuidString + ".json")
    }
    private func writeCameraJournal(_ record: CameraCaptureJournal) throws {
        try FileManager.default.createDirectory(at: cameraJournalDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: cameraJournalURL(record.photo.id), options: .atomic)
    }
    private func removeCameraJournal(_ id: UUID) {
        try? FileManager.default.removeItem(at: cameraJournalURL(id))
    }
    private func finishCameraJournal(_ record: CameraCaptureJournal, metadata: MobileImageMetadata) throws -> MobilePhoto {
        var photo = record.photo
        let ext = URL(fileURLWithPath: photo.filename).pathExtension
        if UTType(filenameExtension: ext)?.conforms(to: .rawImage) == true && !metadata.isRaw {
            throw MobileFailure.message(T("The file is marked RAW but could not be read as a RAW original.", "文件标为 RAW，但无法识别为 RAW 原片。", "檔案標為 RAW，但無法識別為 RAW 原片。"))
        }
        photo.geometry = record.captureRecipe.captureGeometry(sourceAspect: metadata.aspect)
        photo.sourceTypeIdentifier = metadata.typeIdentifier
        Self.applyOriginalBrightnessIfNeeded(raw: metadata.isRaw, capture: record.captureRecipe,
                                             legacyFilmOnly: false, to: &photo.recipe)
        photo.exifSummary = metadata.exifSummary
        let date = metadata.captureDate ?? metadata.captureDay.flatMap(MobileImageMetadata.date(forDay:)) ?? .now
        photo.libraryDate = date
        photo.libraryDay = metadata.captureDay ?? MobileImageMetadata.day(containing: date)
        photo.sourceMegapixels = metadata.megapixels
        photo.sourceAspect = metadata.aspect
        photo.cameraPhotosState = .pending
        photo.cameraSaveIntent = .init(recipe: photo.recipe, geometry: photo.geometry, settings: record.settings,
                                       portraitFallback: record.portraitRequested && record.portraitApplied != true ? true : nil)
        return photo
    }
    private func reconcileCameraCaptureJournal() {
        let entries = (try? FileManager.default.contentsOfDirectory(at: cameraJournalDirectory,
            includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for file in entries where file.pathExtension == "json" {
            do {
                let record = try JSONDecoder().decode(CameraCaptureJournal.self, from: Data(contentsOf: file))
                guard file == cameraJournalURL(record.photo.id),
                      record.photo.filename == URL(fileURLWithPath: record.photo.filename).lastPathComponent,
                      !record.photo.filename.isEmpty, !record.photo.filename.contains("\\"),
                      ![".", "..", "library.json"].contains(record.photo.filename) else { continue }
                if photos.contains(where: { $0.id == record.photo.id }) {
                    removeCameraJournal(record.photo.id)
                    continue
                }
                let source = url(for: record.photo)
                // A sidecar alone cannot recreate undelivered sensor bytes.
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                let photo = try finishCameraJournal(record, metadata: MobileImageMetadata.read(source))
                let next = photos + [photo]
                try MobileLibraryStore(directory: directory).write(.init(photos: next, selection: selection ?? photo.id))
                photos = next
                if selection == nil { selection = photo.id }
                removeCameraJournal(photo.id)
                Self.cameraSaveLog.notice("Recovered a camera original interrupted before library enrollment")
            } catch {
                Self.cameraSaveLog.error("Could not enroll a captured original: \((error as NSError).code)")
            }
        }
    }

    private func cameraRecoveryDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent("CameraRecovery", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func cameraRecoveryFile(_ id: UUID) -> URL? {
        let folder = cameraRecoveryDirectory(id)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)) ?? []
        let candidates = files.filter {
            ["jpg", "jpeg", "heic", "heif"].contains($0.pathExtension.lowercased())
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private func setCameraPhotosState(_ state: MobileCameraPhotosState, for id: UUID) throws {
        guard let index = libraryIndex(for: id), libraryWritable else { throw CocoaError(.fileNoSuchFile) }
        var next = photos
        next[index].cameraPhotosState = state
        if state == .saved { next[index].cameraSaveIntent = nil }
        // Commit before crossing Photos. A failed manifest write must not
        // be mistaken for permission to submit or resubmit an asset.
        try MobileLibraryStore(directory: directory).write(.init(photos: next, selection: selection))
        photos[index].cameraPhotosState = state
        if state == .saved { photos[index].cameraSaveIntent = nil }
    }

    func markCameraPhotosFailure(_ id: UUID) {
        guard !cameraPhotosInFlight.contains(id), libraryPhoto(withID: id)?.cameraPhotosState == .pending else { return }
        do { try setCameraPhotosState(.notSaved, for: id) }
        catch { Self.cameraSaveLog.error("Could not persist pre-write failure: \((error as NSError).code)") }
    }

    func cameraSaveSettings() -> CameraSaveSettings {
        CameraSaveSettings(options: cameraExportOptions(),
            pairedRAW: preferences.values.cameraSavePolicy == .rawAndFinishedPhoto,
            diBlue: preferences.values.diBlueCompensation, cropRecalc: preferences.values.cropRemapsEffects,
            rawSharpening: preferences.values.rawDecodeSharpening, rawLocalContrast: preferences.values.rawDecodeLocalContrast)
    }

    func beginCameraCapture() -> CameraSaveBackgroundLease {
        let lease = CameraSaveBackgroundLease()
        cameraCaptureLeases.insert(ObjectIdentifier(lease))
        return lease
    }
    func endCameraCapture(_ lease: CameraSaveBackgroundLease) {
        lease.finish()
        guard cameraCaptureLeases.remove(ObjectIdentifier(lease)) != nil else { return }
        resumeCameraSavesIfNeeded()
    }

    func enableCameraSaveRecovery(perform: ((MobilePhoto, CameraSaveBackgroundLease) async throws -> Void)? = nil) {
        // Production uses the Photos writer. Diagnostics can pause the same
        // worker at its transaction boundary without touching the photo library.
        cameraRecoveryPerform = perform
        cameraRecoveryEnabled = true
        resumeCameraSavesIfNeeded()
    }

    /// Document-owned, so returning to the library, closing the camera, or
    /// relaunching after suspension does not strand the original task.
    private func resumeCameraSavesIfNeeded() {
        guard cameraRecoveryEnabled, active else { return }
        if cameraRecoveryInProgress { cameraRecoveryRequested = true; return }
        guard cameraCaptureLeases.isEmpty, cameraPhotosInFlight.isEmpty else { return }
        let pending = photos.filter { $0.cameraPhotosState == .pending && $0.cameraSaveIntent != nil }
        guard !pending.isEmpty else { return }
        // Snapshot jobs before admitting a new shutter. Newly journaled
        // originals belong to their own queued writer, not this recovery pass.
        let ids = pending.map(\.id)
        let requirement = pending.map { cameraRecoveryFile($0.id) == nil ? cameraSaveMemoryRequirement($0) : 0 }.max() ?? 0
        cameraRecoveryBudget = .init(availableAtStart: Double(os_proc_available_memory()), required: requirement)
        cameraRecoveryRequested = false
        Task {
            // Wait for an existing user operation rather than racing its export
            // engine. No new interactions can start once recovery is announced.
            while active && (operation != nil || delivering || !cameraPhotosInFlight.isEmpty) {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
            }
            defer {
                cameraRecoveryBudget = nil
                if active {
                    schedule()
                    if cameraRecoveryRequested { resumeCameraSavesIfNeeded() }
                }
            }
            guard active, operation == nil, !delivering else { return }
            // Release any editor preview allocated by activation before
            // allocating a full-size recovered export.
            renderTask?.cancel()
            engine.workGate.cancel()
            cancelDetail()
            await queuePreviewClose().value
            guard active else { return }
            let lease = CameraSaveBackgroundLease()
            defer { lease.finish() }
            await recoverCameraSaves(lease: lease, ids: ids) { photo, lease in
                if let perform = self.cameraRecoveryPerform { try await perform(photo, lease) }
                else { try await self.saveCameraPhotoToPhotos(photo, lease: lease) }
            }
        }
    }

    /// Recovery owns one writer slot. The original in-app capture may use the
    /// other slot, provided the full-size estimate and real headroom allow it.
    func cameraRecoveryAdmitsCapture(available: Double, overlap: Double, queued: Int) -> Bool {
        guard let budget = cameraRecoveryBudget else { return true }
        return queued == 0 && operation == nil && !delivering && budget.permits(available: available, overlap: overlap)
    }

    func waitForCameraRecovery() async -> Bool {
        while cameraRecoveryInProgress {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return !Task.isCancelled
    }

    // The app and the deterministic lifecycle regression run this same ordered
    // worker. Neither a missing result nor a failed manifest becomes a second
    // PhotoKit transaction.
    func recoverCameraSaves(lease: CameraSaveBackgroundLease, ids: [UUID]? = nil,
                            perform: (MobilePhoto, CameraSaveBackgroundLease) async throws -> Void) async {
        let ids = ids ?? photos.filter { $0.cameraPhotosState == .pending && $0.cameraSaveIntent != nil }.map(\.id)
        for id in ids {
            guard active, let photo = libraryPhoto(withID: id) else { return }
            var budget = CameraSaveRetryBudget()
            while true {
                do {
                    try await perform(photo, lease)
                    if photo.cameraSaveIntent?.portraitFallback == true {
                        self.error = T("Portrait blur could not be applied this time; the camera's original was kept.", "本次未能应用人像虚化，已保留相机原片。", "本次未能應用人像虛化，已保留相機原片。")
                    }
                    break
                } catch is CameraSaveDeferred {
                    return
                } catch {
                    if !active && !(error is MobileCameraPhotosSubmissionError) { return }
                    if active, let delay = budget.delay(after: error) {
                        if delay > .zero { try? await Task.sleep(for: delay) }
                        if !active { return }
                        continue
                    }
                    markCameraPhotosFailure(id)
                    self.error = error.localizedDescription
                    break
                }
            }
        }
    }

    private func cameraExportOptions() -> MobileExportRecipe {
        var options = MobileExportRecipe()
        options.sizeMode = "original"
        if preferences.values.cameraUsesHEIF {
            options.format = .heif
            // ImageIO's HEIF and JPEG quality scales behave differently.
            options.quality = 0.85
        }
        return options
    }

    func cameraSaveMemoryRequirement(_ photo: MobilePhoto) -> Double {
        let snapshot = photo.cameraSaveIntent?.snapshot(photo) ?? photo
        let settings = photo.cameraSaveIntent?.settings ?? cameraSaveSettings()
        let recipe = cameraRenderRecipe(snapshot, settings: settings)
        let options = settings.options
        let simulation = try? MobileSimulationSize.workingSize(in: recipe, geometry: snapshot.geometry, aspect: snapshot.sourceAspect)
        let mp = simulation.map(MobileSimulationSize.megapixels)
            ?? options.megapixels(sourceMP: snapshot.sourceMegapixels, aspect: snapshot.sourceAspect, geometry: snapshot.geometry)
        return MobileExportMemory.requiredBytes(megapixels: mp, format: options.format, recipe: recipe,
                                              aspect: photo.sourceAspect, isRaw: photo.isRAWSource)
    }

    // Test seams use the same production state transitions and recovery file;
    // real Photos remains the default and no mock path is exposed in the UI.
    func saveCameraPhotoToPhotos(_ photo: MobilePhoto, lease: CameraSaveBackgroundLease? = nil,
                                 authorize: (() async throws -> Void)? = nil,
                                 render: ((MobilePhoto) async throws -> URL)? = nil,
                                 submit: (URL, URL?) async throws -> Void = { try await PhotoLibraryWriter.saveAuthorized($0, pairedRAW: $1) }) async throws {
        guard let stored = libraryPhoto(withID: photo.id) else { throw CocoaError(.fileNoSuchFile) }
        if stored.cameraPhotosState == .saved { return }
        if stored.cameraPhotosState == .notSaved {
            throw MobileFailure.message(T("The interrupted photo can be exported manually.", "中断的照片可手动导出。", "中斷的照片可手動匯出。"))
        }
        if let state = stored.cameraPhotosState, !state.canSubmit { throw MobileCameraPhotosSubmissionError() }
        guard cameraPhotosInFlight.insert(photo.id).inserted else {
            throw MobileFailure.message(T("This photo is already being saved.", "此照片正在保存。", "此照片正在儲存。"))
        }
        defer { cameraPhotosInFlight.remove(photo.id) }
        if stored.cameraPhotosState != .pending { try setCameraPhotosState(.pending, for: photo.id) }

        let log = Self.cameraSaveLog
        let settings = stored.cameraSaveIntent?.settings ?? cameraSaveSettings()
        let snapshot = stored.cameraSaveIntent?.snapshot(stored) ?? photo
        let source = url(for: snapshot)
        let pairedRAW = settings.pairedRAW && snapshot.isRAWSource ? source : nil
        let options = settings.options
        let memory = cameraSaveMemoryRequirement(photo)
        log.notice("Preparing automatic Photos save: MP \(photo.sourceMegapixels), raw \(photo.isRAWSource), format \(options.format.rawValue, privacy: .public), paired \(pairedRAW != nil), headroom \(os_proc_available_memory()), estimate \(memory)")
        let ready: URL
        do {
            // Never start a background render or show a permission prompt.
            // Only an already-encoded file can cross Photos while inactive.
            guard active || (lease?.canContinueInBackground == true && cameraRecoveryFile(photo.id) != nil) else {
                throw CameraSaveDeferred()
            }
            if let authorize { try await authorize() }
            else { try await PhotoLibraryWriter.authorize(allowPrompt: active) }
            try Task.checkCancellation()
            if let existing = cameraRecoveryFile(photo.id) {
                // A complete file was staged before a previous pre-write
                // interruption. Its capture intent is already frozen.
                ready = existing
            } else {
                guard active else { throw CameraSaveDeferred() }
                let finished: URL
                if let render { finished = try await render(snapshot) }
                else { finished = try await renderFinishedCameraPhoto(snapshot, settings: settings) }
                defer { try? FileManager.default.removeItem(at: finished.deletingLastPathComponent()) }
                let folder = cameraRecoveryDirectory(photo.id)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(finished.lastPathComponent)
                try FileManager.default.moveItem(at: finished, to: destination)
                ready = destination
            }
            try Task.checkCancellation()
            guard active || lease?.canContinueInBackground == true else { throw CameraSaveDeferred() }
            try setCameraPhotosState(.submitting, for: photo.id)
        } catch {
            if !active && error is CancellationError { throw CameraSaveDeferred() }
            let errorInfo = error as NSError
            if let memoryError = error as? MobileExportMemoryError {
                log.error("Pre-write memory check rejected: available \(memoryError.available), required \(memoryError.required)")
            } else {
                log.error("Pre-write save failed: \(errorInfo.domain, privacy: .public) \(errorInfo.code)")
            }
            throw error
        }

        do {
            // No cancellation/retry handling around this boundary. An
            // interrupted callback may follow an already committed asset.
            log.notice("Submitting automatic Photos transaction")
            try await submit(ready, pairedRAW)
            try setCameraPhotosState(.saved, for: photo.id)
            try? FileManager.default.removeItem(at: cameraRecoveryDirectory(photo.id))
            log.notice("Automatic Photos transaction confirmed")
        } catch {
            let errorInfo = error as NSError
            log.error("Unconfirmed Photos result: \(errorInfo.domain, privacy: .public) \(errorInfo.code)")
            do { try setCameraPhotosState(.unconfirmed, for: photo.id) }
            catch { /* .submitting is already durable; also forbids retries. */ }
            throw MobileCameraPhotosSubmissionError(diagnosticCode: errorInfo.code)
        }
    }

    /// Shared by the in-app shutter and the unlocked handoff. The handoff
    /// may not have produced any film preview before the Photos write.
    func renderFinishedCameraPhoto(_ captured: MobilePhoto, settings: CameraSaveSettings? = nil) async throws -> URL {
        let renderer = exportEngine
        let settings = settings ?? captured.cameraSaveIntent?.settings ?? cameraSaveSettings()
        return try await withPreparedPhoto(captured, using: renderer, captured: true, cameraSettings: settings) { photo in
            let stem = URL(fileURLWithPath: photo.name).deletingPathExtension().lastPathComponent
            let options = settings.options
            let files = try await renderer.exportFiles(url: url(for: photo), recipe: cameraRenderRecipe(photo, settings: settings),
                                                       geometry: photo.geometry, options: options, stem: stem, rating: photo.rating)
            guard let finished = files.first else { throw MobileFailure.message(T("No finished photo was produced", "未生成成片", "未生成成片")) }
            return finished
        }
    }

    private func resolveCapturedBrightness(_ captured: MobilePhoto, using renderer: MobileEngine, settings: CameraSaveSettings? = nil) async throws -> MobilePhoto {
        guard MobileCameraPrep.enabled(captured.recipe) else { return captured }
        var candidate = captured
        MobileCameraPrep.invalidateDecode(decodeStamp(previewVersion(captured), settings: settings), in: &candidate.recipe)
        if !candidate.needsCameraBrightnessMatch { return candidate }
        // The shutter retains its original MobilePhoto through development
        // and background save retry. Adopt ONLY the fit from the library if
        // it is for that same intent; never silently substitute later edits.
        let fitKeys = Set(MobileCameraPrep.resultKeys)
        if let stored = libraryPhoto(withID: captured.id),
           stored.recipe.filter({ !fitKeys.contains($0.key) }) == captured.recipe.filter({ !fitKeys.contains($0.key) }) {
            var snapshot = captured
            for key in fitKeys { snapshot.recipe[key] = stored.recipe[key] }
            return try await resolveCameraBrightness(snapshot, using: renderer, cameraSettings: settings)
        }
        return try await resolveCameraBrightness(captured, using: renderer, cameraSettings: settings)
    }

    private func cacheLibraryPreview(_ image: CGImage, photo: MobilePhoto, key: URL, longerEdgeOnly: Bool = false) {
        let previewURL = key
        let source = url(for: photo)
        Task.detached(priority: .utility) { [weak self] in
            if MobileLibraryPreview.write(image, to: previewURL, source: source, longerEdgeOnly: longerEdgeOnly) {
                await self?.libraryPreviewDidWrite(photo.id)
            }
        }
    }
    private func libraryPreviewDidWrite(_ photoID: UUID) {
        if let photo = libraryPhoto(withID: photoID), photo.isRAWSource,
           let version = RAWDecoder.knownVersion(for: url(for: photo)), gridDecoderHints[photoID] != version {
            gridDecoderHints[photoID] = version
            saveGridIndex()
        }
        libraryPreviewVersions[photoID, default: 0] += 1
        gridPreviewRevision &+= 1
        libraryPreviewRevision &+= 1
    }
    func url(for photo: MobilePhoto) -> URL { directory.appendingPathComponent(photo.filename) }
    func select(_ id: UUID) {
        guard !isInteractionLocked, id != selection else { return }
        endParameterInteraction(); cancelDetail(); viewport = nil; nativeCanvasSize = .zero; nativeCanvasSizeIsExact = false; lastFinalRequestedEdge = 0
        selection = id; save(); image = nil; original = nil; cropSourceImage = nil; resolved = [:]; latitude = nil; neutralPreview = nil; pickingNeutral = false
        showOriginal = false
        schedule()
    }
    @discardableResult func beginPhotoImport(total: Int) -> Bool {
        guard libraryWritable, !isInteractionLocked, !delivering else { return false }
        beginImport(stage: .receiving, total: total)
        return true
    }
    func photoImportProgress(index: Int, total: Int, name: String) {
        guard isImporting, operation?.stage == .receiving else { return }
        operation?.index = index; operation?.total = total; operation?.filename = name
    }
    func finishPhotoImportWithoutFiles() {
        guard isImporting, operation?.stage == .receiving, let id = operation?.id else { return }
        finishImport(id: id, resumePrevious: true)
    }
    private func beginImport(stage: MobileOperationProgress.Stage, total: Int) {
        finishDevelopment()
        showOriginal = false
        endParameterInteraction(); cancelDetail(); viewport = nil
        importCancelledPreview = busy
        revision += 1; renderTask?.cancel(); renderTask = nil; engine.workGate.cancel()
        pickingNeutral = false; neutralPreview = nil
        operation = MobileOperationProgress(kind: .importing, stage: stage, total: total)
        error = nil; busy = true
        importWasIdleDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
    }
    private func finishImport(id: UUID?, resumePrevious: Bool = false) {
        guard let id, isImporting, operation?.id == id else { return }
        let resume = resumePrevious && importCancelledPreview
        operation = nil; busy = false; importCancelledPreview = false
        if let previous = importWasIdleDisabled { UIApplication.shared.isIdleTimerDisabled = previous }
        importWasIdleDisabled = nil
        if resume, active, current != nil { schedule() }
    }
    private struct ImportSource: Sendable {
        enum Original: Sendable {
            case file(URL)
            case camera(Data)
        }
        let original: Original
        let name: String
        let fileExtension: String
        let recipe: MobileCameraRecipe?
        var cameraSettings: CameraSaveSettings? = nil
        var cameraPortrait = false
        var validatesExternalRAW = false

        func store(at destination: URL) throws -> MobileImageMetadata {
            switch original {
            case .camera(let bytes):
                // The shutter already owns the bytes. Publish once, atomically,
                // directly at the unique library URL.
                try bytes.write(to: destination, options: .atomic)
            case .file(let source):
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
                    do { try FileManager.default.copyItem(at: readable, to: destination) }
                    catch { copyError = error }
                }
                if let error = coordinationError ?? copyError as NSError? { throw error }
            }
            return try validatesExternalRAW
                ? MobileImageMetadata.readExternalImport(destination)
                : MobileImageMetadata.read(destination)
        }
    }

    func importCameraPhoto(_ data: Data, format: MobileCaptureFormat, film: Stock?, recipe: MobileCameraRecipe,
                           settings: CameraSaveSettings? = nil, portrait: Bool = false) async throws -> MobilePhoto {
        let previous = selection
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeSeparator(.omitted))
        let source = ImportSource(original: .camera(data), name: "Silverphase-" + stamp + "." + format.fileExtension,
                                  fileExtension: format.fileExtension, recipe: recipe, cameraSettings: settings ?? cameraSaveSettings(), cameraPortrait: portrait)
        await importSources([source], capturedFilm: film, announceSuccess: false).value
        guard let photo = current, photo.id != previous else {
            throw MobileFailure.message(error ?? T("The captured photo could not be saved", "无法保存拍摄的照片", "無法儲存拍攝的照片"))
        }
        return photo
    }

    @discardableResult func importFiles(_ urls: [URL], displayNames: [URL: String] = [:], removeSourcesAfterImport: Bool = false,
                                        continuingPhotoSelection: Bool = false, capturedFilm: Stock? = nil,
                                        capturedRecipes: [URL: MobileCameraRecipe] = [:],
                                        announceSuccess: Bool = true, lockedCaptureHandoff: Bool = false,
                                        pickerSkipped: Int = 0, pickerErrors: [String] = []) -> Task<Void, Never> {
        let sources = urls.map { ImportSource(original: .file($0), name: displayNames[$0] ?? $0.lastPathComponent,
                                               fileExtension: $0.pathExtension, recipe: capturedRecipes[$0],
                                               validatesExternalRAW: !lockedCaptureHandoff) }
        return importSources(sources, removeSourcesAfterImport: removeSourcesAfterImport,
                             continuingPhotoSelection: continuingPhotoSelection, capturedFilm: capturedFilm,
                             announceSuccess: announceSuccess, pickerSkipped: pickerSkipped, pickerErrors: pickerErrors)
    }

    private func reportImportIssues(imported: Int, skipped: Int, failures: [String]) {
        guard skipped > 0 || !failures.isEmpty else { return }
        let detail = failures.joined(separator: "\n")
        if !failures.isEmpty { error = detail }
        var counts = [T("Imported \(imported) photos", "已导入 \(imported) 张照片", "已導入 \(imported) 張照片")]
        if skipped > 0 { counts.append(T("Skipped \(skipped)", "已跳过 \(skipped) 张", "已跳過 \(skipped) 張")) }
        if !failures.isEmpty { counts.append(T("Failed \(failures.count)", "失败 \(failures.count) 张", "失敗 \(failures.count) 張")) }
        postNotification(counts.joined(separator: " · "), detail: detail,
                         style: imported == 0 && !failures.isEmpty ? .failure : .warning, duration: .seconds(8))
    }

    private func importSources(_ sources: [ImportSource], removeSourcesAfterImport: Bool = false,
                               continuingPhotoSelection: Bool = false, capturedFilm: Stock?, announceSuccess: Bool,
                               pickerSkipped: Int = 0, pickerErrors: [String] = []) -> Task<Void, Never> {
        let adoptingPicker = continuingPhotoSelection && isImporting && operation?.stage == .receiving
        // A shutter admitted before or during recovery must be able to
        // persist its sensor bytes immediately, even if pressure changes.
        // Do not release the interaction lock for ordinary imports/edits.
        let admittedCameraCapture = cameraRecoveryInProgress && operation == nil && !editorVisible &&
            !cameraCaptureLeases.isEmpty && !sources.isEmpty && sources.allSatisfy {
                if case .camera = $0.original { return true }
                return false
            }
        guard libraryWritable, !delivering, !isInteractionLocked || adoptingPicker || admittedCameraCapture else { return Task {} }
        if !adoptingPicker { beginImport(stage: .copying, total: sources.count) }
        guard let importID = operation?.id else { return Task {} }
        operation?.announcesImportSuccess = announceSuccess
        operation?.stage = .copying; operation?.total = sources.count; operation?.index = 1
        return Task {
            var imported: [MobilePhoto] = []
            var failures = pickerErrors
            for (index, source) in sources.enumerated() {
                operation?.index = index + 1
                operation?.filename = source.name
                var photo = MobilePhoto(name: source.name,
                                        filename: UUID().uuidString + "." + source.fileExtension)
                let destination = url(for: photo)
                do {
                    // Validate the captured film before copying/renaming its
                    // original. An obsolete extension recipe must not leave an
                    // untracked RAW copy behind on each handoff retry.
                    if let capturedFilm { Self.applyFilm(capturedFilm, to: &photo.recipe) }
                    if let capturedRecipe = source.recipe {
                        try Self.applyCapturedRecipe(capturedRecipe, to: &photo.recipe)
                    }
                    if case .camera(let bytes) = source.original,
                       let captureRecipe = source.recipe, let settings = source.cameraSettings {
                        // Publish the sidecar and sensor bytes before any
                        // optional portrait processing or metadata inspection.
                        var record = CameraCaptureJournal(photo: photo, captureRecipe: captureRecipe,
                            settings: settings, portraitRequested: source.cameraPortrait)
                        try writeCameraJournal(record)
                        try await Task.detached(priority: .userInitiated) {
                            try bytes.write(to: destination, options: .atomic)
                        }.value
                        if source.cameraPortrait && active {
                            // Portrait rendering is optional; the unmodified
                            // original is already durable if the app suspends.
                            let portrait = await Task.detached(priority: .userInitiated) {
                                MobilePortraitCapture.render(bytes, format: source.fileExtension == "heic" ? .heic : .jpeg)
                            }.value
                            if active, let portrait {
                                try await Task.detached(priority: .userInitiated) {
                                    try portrait.write(to: destination, options: .atomic)
                                }.value
                                record.portraitApplied = true
                                try writeCameraJournal(record)
                            }
                        }
                        let metadata = await Task.detached(priority: .userInitiated) { MobileImageMetadata.read(destination) }.value
                        imported.append(try finishCameraJournal(record, metadata: metadata))
                        continue
                    }
                    let metadata = try await Task.detached(priority: .userInitiated) {
                        try source.store(at: destination)
                    }.value
                    if let recipe = source.recipe {
                        photo.geometry = recipe.captureGeometry(sourceAspect: metadata.aspect)
                    }
                    if UTType(filenameExtension: source.fileExtension)?.conforms(to: .rawImage) == true && !metadata.isRaw {
                        throw MobileFailure.message(T("The file is marked RAW but could not be read as a RAW original.", "文件标为 RAW，但无法识别为 RAW 原片。", "檔案標為 RAW，但無法識別為 RAW 原片。"))
                    }
                    photo.sourceTypeIdentifier = metadata.typeIdentifier
                    Self.applyOriginalBrightnessIfNeeded(raw: metadata.isRaw, capture: source.recipe,
                                                         legacyFilmOnly: capturedFilm != nil, to: &photo.recipe)
                    photo.exifSummary = metadata.exifSummary
                    let date = metadata.captureDate ?? metadata.captureDay.flatMap(MobileImageMetadata.date(forDay:)) ?? .now
                    photo.libraryDate = date
                    photo.libraryDay = metadata.captureDay ?? MobileImageMetadata.day(containing: date)
                    photo.sourceMegapixels = metadata.megapixels
                    photo.sourceAspect = metadata.aspect
                    if let ext = metadata.fileExtension, metadata.isRaw, destination.pathExtension.lowercased() != ext.lowercased() {
                        let corrected = destination.deletingPathExtension().appendingPathExtension(ext)
                        try FileManager.default.moveItem(at: destination, to: corrected)
                        photo.filename = corrected.lastPathComponent
                    }
                    imported.append(photo)
                } catch {
                    if case .camera = source.original {
                        // If sensor bytes reached disk, the journal is still
                        // authoritative even if metadata/manifest enrollment fails.
                    } else { try? FileManager.default.removeItem(at: destination) }
                    failures.append(T("Could not import \(photo.name): \(error.localizedDescription)", "导入 \(photo.name) 失败：\(error.localizedDescription)", "導入 \(photo.name) 失敗：\(error.localizedDescription)"))
                }
                if removeSourcesAfterImport, case .file(let url) = source.original { try? FileManager.default.removeItem(at: url) }
            }
            // Persist the new rows and selection in a single library write.
            photos += imported
            queueThumbnails(imported.lazy.map(\.id))
            reportImportIssues(imported: imported.count, skipped: pickerSkipped, failures: failures)
            if let first = imported.first {
                // Keep the same operation through the first usable preview.
                selection = first.id
                if save() { for photo in imported where photo.cameraSaveIntent != nil { removeCameraJournal(photo.id) } }
                image = nil; original = nil; cropSourceImage = nil; resolved = [:]; latitude = nil
                nativeCanvasSize = .zero; nativeCanvasSizeIsExact = false; lastFinalRequestedEdge = 0
                undoStack = []; redoStack = []; showOriginal = false
                operation?.stage = .preview; operation?.filename = first.name
                operation?.index = 1; operation?.total = imported.count
                if editorVisible { scheduleRender(importID: importID) }
                else {
                    busy = false; finishImport(id: importID, resumePrevious: false)
                    if announceSuccess, notification == nil { postNotification(T("Imported \(imported.count) photos", "已导入 \(imported.count) 张照片", "已導入 \(imported.count) 張照片"), style: .success) }
                }
            } else { finishImport(id: importID, resumePrevious: true) }
        }
    }
    func beginNeutralPick() {
        guard !isInteractionLocked else { return }
        finishDevelopment()
        if pickingNeutral { pickingNeutral = false; neutralPreview = nil; return }
        guard let photo = current else { return }
        revision += 1
        let generation = revision
        renderTask?.cancel(); engine.workGate.cancel(); busy = true
        let url = url(for: photo)
        var sampling = cameraRenderRecipe(photo)
        sampling["_wideEnabled"] = .bool(false)
        sampling["overscan_active"] = .bool(false); sampling["date_imprint_active"] = .bool(false)
        renderTask = Task {
            do {
                let result = try await engine.render(url: url, recipe: sampling, megapixels: 2)
                guard generation == revision, selection == photo.id else { return }
                neutralPreview = result.original; pickingNeutral = true; busy = false
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription; busy = false }
        }
    }
    func pickNeutral(_ point: CGPoint) {
        guard !isInteractionLocked, pickingNeutral, let photo = current else { return }
        let url = url(for: photo)
        renderTask = Task {
            do {
                let pair = try await engine.neutralPoint(url: url, point: point, useSystemLocalContrast: preferences.values.rawDecodeLocalContrast)
                guard selection == photo.id, pickingNeutral else { return }
                pickingNeutral = false; neutralPreview = nil
                setValues(["_temperature": .double(pair.0), "_tint": .double(pair.1), "_whiteBalancePreset": .string("custom")])
            } catch { self.error = error.localizedDescription }
        }
    }
    func defaultNumber(_ key: String) -> Double? {
        if key == "_temperature" { return resolved["_asShotTemperature"]?.doubleValue }
        if key == "_tint" { return resolved["_asShotTint"]?.doubleValue }
        if key == "_placementHighlight" || key == "_placementShadow" { return 0 }
        if key == "_sideLengthMM", let frame = MobileProcessContract.frames.first(where: { $0.id == value("_filmFrame")?.stringValue }) {
            return value("_filmSide")?.stringValue == "long" ? frame.long : frame.short
        }
        return MobileProcessContract.clientDefaults[key]?.doubleValue ?? MobileProcessContract.defaults[key]?.doubleValue
    }
    var canMatchCameraBrightness: Bool {
        guard let current, current.recipe["digital_intermediate"]?.boolValue != true else { return false }
        return current.sourceTypeIdentifier.flatMap(UTType.init)?.conforms(to: .rawImage) == true
            || resolved["_raw"]?.boolValue == true
    }

    var cameraBrightnessStatus: String? {
        guard canMatchCameraBrightness, let recipe = current?.recipe, MobileCameraPrep.enabled(recipe) else { return nil }
        guard recipe[MobileCameraPrep.baseline] == nil else { return nil }
        switch recipe[MobileCameraPrep.failure]?.stringValue {
        case CameraBrightnessFit.Failure.reference.rawValue:
            return T("Original image unavailable.", "原图不可用。", "原圖不可用。")
        case CameraBrightnessFit.Failure.midtones.rawValue:
            return T("Too few midtones in the original.", "原图中可用的中间调太少。", "原圖中可用的中間調太少。")
        case CameraBrightnessFit.Failure.range.rawValue:
            return T("The match is outside ±3 EV.", "亮度差超出 ±3 EV。", "亮度差超出 ±3 EV。")
        case nil: return nil
        default:
            return T("Could not match the original.", "无法匹配原图亮度。", "無法比對原圖亮度。")
        }
    }

    // Await the result before preview or export. The caller's cancellation and
    // the original recipe guard keep late results from overwriting edits.
    /// A filter can advertise RAW 9 yet fail to produce pixels. Retry once after
    /// RAWDecoder records the successful stock version, including for exports.
    private func withPreparedPhoto<T>(_ input: MobilePhoto, using renderer: MobileEngine, captured: Bool = false,
                                      cacheFitFailure: Bool = true, batchGridFit: Bool = false, cameraSettings: CameraSaveSettings? = nil,
                                      _ operation: @MainActor (MobilePhoto) async throws -> T) async throws -> T {
        var photo = input
        if photo.isRAWSource {
            let source = url(for: photo)
            if RAWDecoder.knownVersion(for: source) == nil {
                _ = await Task.detached(priority: .userInitiated) { RAWDecoder.version(for: source) }.value
            }
        }
        for attempt in 0...1 {
            try Task.checkCancellation()
            do {
                let version = photo.isRAWSource ? RAWDecoder.knownVersion(for: url(for: photo)) : nil
                if captured {
                    photo = try await resolveCapturedBrightness(photo, using: renderer, settings: cameraSettings)
                } else {
                    photo = try await resolveCameraBrightness(photo, using: renderer, cacheFitFailure: cacheFitFailure, batchGridFit: batchGridFit)
                }
                try Task.checkCancellation()
                // A different worker may pin stock while the main actor is
                // suspended. Never build a new-version recipe with a lost fit.
                if photo.isRAWSource, version != RAWDecoder.knownVersion(for: url(for: photo)) {
                    throw MobileInputColor.DecoderChanged()
                }
                return try await operation(photo)
            } catch is MobileInputColor.DecoderChanged where attempt == 0 {
                libraryPreviewDidWrite(photo.id)
            }
        }
        throw MobileInputColor.DecoderChanged()
    }

    private func resolveCameraBrightness(_ photo: MobilePhoto, using renderer: MobileEngine,
                                         cacheFitFailure: Bool = true, batchGridFit: Bool = false, cameraSettings: CameraSaveSettings? = nil) async throws -> MobilePhoto {
        guard MobileCameraPrep.enabled(photo.recipe),
              photo.isRAWSource || (photo.id == selection && resolved["_raw"]?.boolValue == true) else { return photo }
        let source = url(for: photo)
        let version = RAWDecoder.knownVersion(for: source) ?? "unavailable"
        let stamp = decodeStamp(version, settings: cameraSettings)
        var matched = photo
        MobileCameraPrep.invalidateDecode(stamp, in: &matched.recipe)
        guard matched.needsCameraBrightnessMatch else { return matched }
#if DEBUG
        captureBrightnessFitAttempts += 1
#endif
        do {
            let fit = try await renderer.matchCameraBrightness(url: source, recipe: cameraRenderRecipe(matched, settings: cameraSettings))
            matched.recipe[MobileCameraPrep.baseline] = .double(fit.exposure)
            matched.recipe[MobileCameraPrep.limited] = fit.highlightLimited ? .bool(true) : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch is MobileInputColor.DecoderChanged {
            throw MobileInputColor.DecoderChanged()
        } catch {
            // The viewer renders with zero baseline when the source has no
            // usable midtones. Allow that preview without recording a failed
            // match in the library during speculative work.
            if !cacheFitFailure, let failure = error as? CameraBrightnessFit.Failure,
               failure == .midtones || failure == .range {
                return photo
            }
            guard cacheFitFailure else { throw error }
            matched.recipe[MobileCameraPrep.failure] = .string((error as? CameraBrightnessFit.Failure ?? .render).rawValue)
        }
        try Task.checkCancellation()
        guard stamp == decodeStamp(version, settings: cameraSettings) else { throw CancellationError() }
        guard version == (RAWDecoder.knownVersion(for: source) ?? "unavailable") else {
            throw MobileInputColor.DecoderChanged()
        }
        // Only the rendered sum is clamped. Keep the manual EV exactly as saved.
        matched.recipe[MobileCameraPrep.decodeStamp] = .string(MobileRAWInput.matchStamp(stamp, recipe: matched.recipe))
        if (cameraSettings == nil || stamp == decodeStamp(version)),
           let index = libraryIndex(for: photo.id), photos[index].recipe == photo.recipe {
            photos[index].recipe = matched.recipe
            if batchGridFit { pendingGridCalibrationSave = true } else { save() }
        }
        return matched
    }

    var darkroomRoute: DarkroomRoute {
        let recipe = current?.recipe ?? [:]
        let stock = recipe["film_stock"]?.stringValue ?? MobileProcessContract.defaults["film_stock"]?.stringValue
        return DarkroomRoute.resolve(direct: stock.flatMap { StockCatalog.shared.stock($0) }?.isPositive == true ||
                                        recipe["scan_film"]?.boolValue == true,
                                     cineon: recipe["digital_intermediate"]?.boolValue == true,
                                     digital: recipe["digital_scan"]?.boolValue == true)
    }

    func value(_ key: String) -> WireValue? {
        func raw(_ key: String) -> WireValue? { current?.recipe[key] ?? pendingDefaultValues[key] ?? resolved[key] ?? MobileProcessContract.clientDefaults[key] ?? MobileProcessContract.defaults[key] }
        if key.hasPrefix("hsl_") || key.hasPrefix("grade_") {
            return current?.recipe[key] ?? MobileProcessContract.defaults[key]
        }
        if key == "film_colour_active" || key == "film_strength" {
            return current?.recipe[key] ?? pendingDefaultValues[key] ?? MobileProcessContract.clientDefaults[key]
        }
        if key == "_wideEnabled" { return .bool(MobileProcessContract.wideEnabled(current?.recipe ?? [:])) }
        if ["overscan_wide_light", "overscan_mode", "overscan_carrier", "overscan_gate"].contains(key) {
            return current?.recipe[key] ?? MobileProcessContract.clientDefaults[key]
        }
        if key == MobileCameraPrep.exposure { return .double(MobileCameraPrep.totalExposure(current?.recipe ?? [:])) }
        if key == MobileCameraPrep.match { return .bool(MobileCameraPrep.enabled(current?.recipe ?? [:])) }
        if DigitalScan.keys.contains(key) || key == "digital_scan" {
            return current?.recipe[key] ?? MobileProcessContract.defaults[key]
        }
        if key == "_darkroom" { return .string(darkroomRoute.rawValue) }
        if key == "_meter" {
            let recipe = current?.recipe ?? [:]
            if MobileCameraPrep.enabled(recipe) { return .string(recipe["auto_exposure"]?.boolValue == false ? EditorMeter.original : EditorMeter.legacy) }
            return .string(recipe["auto_exposure"]?.boolValue == false ? EditorMeter.manual :
                recipe["auto_exposure_method"]?.stringValue ?? "center_weighted")
        }
        if key == "_halation" { return .string(raw("halation_active")?.boolValue == false ? "off" : raw("antihalation_mode")?.stringValue ?? "profile") }
        for prefix in ["camera", "enlarger"] where key == "_" + prefix + "Diffusion" {
            return .string(raw(prefix + "_diffusion_active")?.boolValue == true ? raw(prefix + "_diffusion_family")?.stringValue ?? "black_pro_mist" : "off")
        }
        if key == "_scannerActive" { return .bool(MobileProcessContract.scanSharpeningEnabled(current?.recipe ?? [:])) }
#if SILVERPHASE_FILM_DAMAGE_LAB
        if let fallback = MobileFilmDamageRecipe.defaults[key] {
            return current?.recipe[key] ?? fallback
        }
#endif
        return raw(key)
    }
    func set(_ key: String, _ value: WireValue) {
        edit { photo in
            if key == MobileCameraPrep.match {
                MobileCameraPrep.setEnabled(value.boolValue == true, in: &photo.recipe)
                return
            }
            if key == MobileCameraPrep.exposure, let total = value.doubleValue {
                let offset = total.clamped(to: MobileCameraPrep.range) - MobileCameraPrep.startingExposure(photo.recipe)
                photo.recipe[key] = abs(offset) < 1e-9 ? nil : .double(offset)
                return
            }
            if key == "overscan_active" || key == "overscan_format", photo.recipe["_wideEnabled"] == nil, photo.recipe["overscan_wide_light"] != nil {
                photo.recipe["_wideEnabled"] = .bool(MobileProcessContract.wideEnabled(photo.recipe))
            }
            if key == "_darkroom", let id = value.stringValue, let route = DarkroomRoute(rawValue: id) {
                photo.recipe["_directScanBeforeReversal"] = nil
                photo.recipe["scan_film"] = .bool(route == .direct)
                photo.recipe["digital_intermediate"] = .bool(route == .cineon)
                photo.recipe["digital_scan"] = .bool(route == .digital)
                return
            }
            if key == "_meter", let method = value.stringValue {
                MobileCameraPrep.selectMeter(method, in: &photo.recipe)
                return
            }
            if key == "_halation", let mode = value.stringValue {
                photo.recipe["halation_active"] = .bool(mode != "off")
                if mode != "off" { photo.recipe["antihalation_mode"] = .string(mode) }
                return
            }
            for prefix in ["camera", "enlarger"] where key == "_" + prefix + "Diffusion" {
                let family = value.stringValue ?? "off"
                photo.recipe[prefix + "_diffusion_active"] = .bool(family != "off")
                if family != "off" { photo.recipe[prefix + "_diffusion_family"] = .string(family) }
                return
            }
            if key == "_whiteBalancePreset", let preset = value.stringValue {
                if preset == "asShot" { photo.recipe.removeValue(forKey: "_temperature"); photo.recipe.removeValue(forKey: "_tint") }
                else if let temperature = ["daylight": 5500.0, "cloudy": 6500.0, "shade": 7500.0, "tungsten": 3200.0, "fluorescent": 4000.0][preset] {
                    photo.recipe["_temperature"] = .double(temperature); photo.recipe["_tint"] = .double(0)
                }
            }
            if key == "_temperature" || key == "_tint" { photo.recipe["_whiteBalancePreset"] = .string("custom") }
#if SILVERPHASE_FILM_DAMAGE_LAB
            if (key == MobileFilmDamageRecipe.dust || key == MobileFilmDamageRecipe.scratches),
               photo.recipe[MobileFilmDamageRecipe.atlasVersion] == nil {
                photo.recipe[MobileFilmDamageRecipe.atlasVersion] = .string(MobileFilmDamageRecipe.version(photo.recipe).rawValue)
            }
#endif
            photo.recipe[key] = value
            if key == "_filmFrame" || key == "_filmSide" {
                let name = photo.recipe["_filmFrame"]?.stringValue ?? "135"
                if let frame = MobileProcessContract.frames.first(where: { $0.id == name }), name != "Custom" {
                    photo.recipe["_sideLengthMM"] = .double(photo.recipe["_filmSide"]?.stringValue == "long" ? frame.long : frame.short)
                }
            }
        }
    }
    func setDiscrete(_ key: String, _ value: WireValue) {
        // A menu/button is a completed edit, even if a ruler's drag was
        // cancelled by the menu before receiving onEnded.
        endParameterInteraction()
        set(key, value)
    }
    func setFilm(_ film: Stock?) {
        endParameterInteraction()
        edit { Self.applyFilmSelection(film, to: &$0.recipe) }
    }
    func setLibraryFilm(_ film: Stock?, for id: UUID) {
        guard film?.isFilm != false, !isInteractionLocked, !editorVisible,
              let index = photos.firstIndex(where: { $0.id == id }) else { return }
        let before = photos[index]
        var after = before
        Self.applyFilmSelection(film, to: &after.recipe)
        MobileCameraPrep.invalidateMatch(from: before.recipe, in: &after.recipe)
        guard before.recipe != after.recipe else { return }
        photos[index] = after
        if !save() { photos[index] = before; return }
        queueThumbnails([id])
        undoStack.append([id: MobileEditSnapshot(before)])
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
    }

    nonisolated static func applyFilmSelection(_ film: Stock?, to recipe: inout [String: WireValue]) {
        guard let film else {
            // Retain the stock and paper for physical effects and restoration.
            recipe["film_colour_active"] = .bool(false)
            return
        }
        let oldID = recipe["film_stock"]?.stringValue
            ?? MobileProcessContract.defaults["film_stock"]?.stringValue
        guard film.isFilm else { return }
        if oldID.map(StockCatalog.canonicalID) != film.id {
            let wasPositive = oldID.flatMap { StockCatalog.shared.stock($0) }?.isPositive == true
            applyFilm(film, to: &recipe, wasPositive: wasPositive, initializesCapture: false)
        }
        if recipe["film_colour_active"]?.boolValue == false {
            recipe["film_colour_active"] = .bool(true)
        }
    }

    /// Decide only after reading the actual file, never from the requested
    /// capture format (portrait/compatibility fallbacks may produce HEIF).
    nonisolated static func applyOriginalBrightnessIfNeeded(raw: Bool, capture: MobileCameraRecipe?,
                                                            legacyFilmOnly: Bool, to values: inout [String: WireValue]) {
        guard raw, capture?.metering == .sourceBrightness || (capture == nil && !legacyFilmOnly) else { return }
        MobileCameraPrep.selectMeter(EditorMeter.original, in: &values)
    }

    nonisolated static func applyCapturedRecipe(_ captured: MobileCameraRecipe, to recipe: inout [String: WireValue]) throws {
        if let id = captured.filmID {
            guard let stock = StockCatalog.shared.stock(id), stock.isFilm else {
                throw MobileFailure.message(TDetached("Could not read the film chosen for the lock-screen capture: ", "无法读取锁屏拍摄所选胶片：", "無法讀取鎖屏拍攝所選膠片：") + id)
            }
            applyFilm(stock, to: &recipe)
        }
        recipe.merge(captured.values) { _, new in new }
    }

    nonisolated private static func applyFilm(
        _ film: Stock, to recipe: inout [String: WireValue], wasPositive: Bool = false, initializesCapture: Bool = true
    ) {
        recipe["film_stock"] = .string(film.id)
        if let updated = DarkroomRoute.stockPolarityChange(
            wasPositive: wasPositive, isPositive: film.isPositive,
            direct: recipe["scan_film"]?.boolValue == true,
            directBeforeReversal: recipe["_directScanBeforeReversal"]?.boolValue == true
        ) {
            recipe["scan_film"] = .bool(updated.direct)
            recipe["_directScanBeforeReversal"] = updated.directBeforeReversal ? .bool(true) : nil
        }
        if initializesCapture { recipe["digital_intermediate"] = .bool(false) }
        if let paper = StockCatalog.shared.defaultPaper(for: film) { recipe["print_stock"] = .string(paper.id) }
    }
    func setPaper(_ paper: Stock?) {
        endParameterInteraction()
        edit {
            $0.recipe["digital_scan"] = .bool(false)
            if $0.recipe["film_stock"]?.stringValue.flatMap({ StockCatalog.shared.stock($0) })?.isPositive != true {
                $0.recipe["_directScanBeforeReversal"] = nil
            }
            $0.recipe["scan_film"] = .bool(paper == nil)
            $0.recipe["digital_intermediate"] = .bool(false)
            $0.recipe.removeValue(forKey: "_paperGrade")
            $0.recipe.removeValue(forKey: "c_filter_neutral")
            $0.recipe.removeValue(forKey: "m_filter_neutral")
            $0.recipe.removeValue(forKey: "y_filter_neutral")
            if let paper { $0.recipe["print_stock"] = .string(paper.id) }
        }
    }
    var geometrySourceSize: CGSize {
        let aspect = current?.sourceAspect ?? 1.5
        let area = max(1, (current?.sourceMegapixels ?? 1) * 1_000_000)
        return CGSize(width: sqrt(area * aspect), height: sqrt(area / aspect))
    }
    func setGeometry(_ value: Geometry) {
        let fitted = value.fitted(in: geometrySourceSize)
        edit { $0.geometry = MobileGeometry(value: fitted) }
    }
    func rotate() { guard let g = current?.geometry.value else { return }; setGeometry(g.turned(by: 1)) }
    func aspect(_ aspect: Double) {
        guard var g = current?.geometry.value else { return }
        g.aspect = CropAspect.pickerCases.flatMap { [$0, $0.transposed] }.first { abs(($0.fixedRatio ?? 0) - aspect) < 1e-6 } ?? .free
        setGeometry(g.constrained(in: geometrySourceSize))
    }
    func resetStage(_ stage: MobileStage) {
        let keys: [String]
        switch stage {
        case .camera:
            keys = ["auto_exposure", "auto_exposure_method", "exposure_compensation_ev", "_temperature", "_tint", "_whiteBalancePreset", "_lens", "camera_filter", "camera_diffusion_active", "camera_diffusion_family", "camera_diffusion_strength", "camera_diffusion_range", "_placementHighlight", "_placementShadow"] + MobileProcessContract.cameraToneKeys
        case .film: keys = ["film_colour_active", "film_concentration", "film_strength", MobileSimulationSize.key, "film_format_mm", "_filmFrame", "_filmSide", "_sideLengthMM", "_sideUnit", "grain_active", "grain_sublayers_active", "_grainAmount", "grain_amount", "grain_size_scale", "_grainSoftness", "grain_softness", "halation_active", "antihalation_mode", "halation_headroom_ev", "halation_amount", "halation_scatter_amount"] + MobileProcessContract.emulsionKeys
        case .print:
            let scan = MobileProcessContract.developmentKeys + ["_scannerActive", "_scannerStrength", "scanner_sharpening_amount"]
            let route = value("_darkroom")?.stringValue
            if route == "digital" { keys = scan + DigitalScan.keys }
            else if route == "paper" { keys = scan + ["glare_active", "glare_amount", "extended_dynamic_range", "_printBrightnessStops", "print_exposure", "print_contrast", "_paperGrade", "y_filter_shift", "m_filter_shift", "preflash_exposure", "_printEffects", "enlarger_diffusion_active", "enlarger_diffusion_family", "enlarger_diffusion_strength", "enlarger_diffusion_range"]
            } else { keys = scan }
        case .grading: keys = MobileProcessContract.gradingKeys
        case .filmEdge:
            keys = MobileProcessContract.clientDefaults.keys.filter {
                $0.hasPrefix("overscan_")
            } + ["overscan_active", "_fullScan", "_wideEnabled"] + Array(MobileClipboardItem.dateBack.keys)
        case .geometry: edit { $0.geometry = MobileGeometry() }; return
        }
        edit { photo in
            for key in keys { photo.recipe.removeValue(forKey: key) }
            if stage == .camera {
                MobileCameraPrep.selectMeter(photo.isRAWSource ? EditorMeter.original : "balanced", in: &photo.recipe)
            }
            if stage == .filmEdge {
#if SILVERPHASE_FILM_DAMAGE_LAB
                // Keep the same atlas when switches are re-enabled after reset.
                if photo.recipe[MobileFilmDamageRecipe.dust] != nil || photo.recipe[MobileFilmDamageRecipe.scratches] != nil {
                    photo.recipe[MobileFilmDamageRecipe.atlasVersion] = .string(MobileFilmDamageRecipe.version(photo.recipe).rawValue)
                }
                // Reset the effect switches without changing their saved setup.
                photo.recipe.removeValue(forKey: MobileFilmDamageRecipe.dust)
                photo.recipe.removeValue(forKey: MobileFilmDamageRecipe.scratches)
#endif
            }
        }
    }
    func clearMeteringAndExposure() {
        edit {
            MobileCameraPrep.selectMeter(EditorMeter.manual, in: &$0.recipe)
            $0.recipe["basic_exposure_ev"] = .double(0)
            $0.recipe["exposure_compensation_ev"] = .double(0)
        }
    }

    func reset() {
        edit {
            $0.recipe = [:]
            if $0.isRAWSource { MobileCameraPrep.selectMeter(EditorMeter.original, in: &$0.recipe) }
            $0.geometry = MobileGeometry()
        }
    }
    private func invalidateNativeGeometry(from before: MobilePhoto, to after: MobilePhoto) {
        if MobileRAWInput.adjustments.contains(where: { before.recipe[$0] != after.recipe[$0] }) {
            showOriginal = false
            original = nil
            cropSourceImage = nil
        }
        if before.geometry != after.geometry || [MobileSimulationSize.key, "overscan_active", "overscan_format", "overscan_mode", "_fullScan", "overscan_gate", "overscan_carrier", "overscan_camera_seed", "date_imprint_active", "_lens"].contains(where: { before.recipe[$0] != after.recipe[$0] }) {
            nativeCanvasSize = .zero; nativeCanvasSizeIsExact = false
        }
    }
    private func edit(_ change: (inout MobilePhoto) -> Void) {
        guard !isInteractionLocked, let before = current else { return }
        var after = before
        change(&after)
        // A latched original comparison otherwise hides even a completed edit.
        if showOriginal, (MobileProcessContract.gradingKeys + MobileRAWInput.adjustments)
            .contains(where: { before.recipe[$0] != after.recipe[$0] }) {
            showOriginal = false
        }
        if pickingNeutral { pickingNeutral = false }
        if neutralPreview != nil { neutralPreview = nil }
        if interactionStart?.id == before.id {
            let moved = before.geometry != after.geometry
            guard moved || before.recipe != after.recipe else { return }
            interactionRecipe = after.recipe
            if moved { interactionGeometry = after.geometry }
            // Straightening transforms the existing crop source. A processed
            // frame would be hidden behind it until the interaction ends.
            if moved && cropEditing && cropSourceImage != nil { return }
            scheduleInteraction()
            return
        }
        guard let index = libraryIndex(for: before.id) else { return }
        MobileCameraPrep.invalidateMatch(from: before.recipe, in: &after.recipe)
        photos[index] = after
        invalidateNativeGeometry(from: before, to: after)
        undoStack.append([before.id: MobileEditSnapshot(before)])
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []; save(); queueThumbnails([before.id]); schedule()
    }
    private func restore(_ transaction: MobileEditTransaction) -> MobileEditTransaction {
        var inverse: MobileEditTransaction = [:]
        for index in photos.indices {
            guard let state = transaction[photos[index].id] else { continue }
            let before = photos[index]
            inverse[before.id] = MobileEditSnapshot(before)
            photos[index] = state.applied(to: before)
            if before.id == selection { invalidateNativeGeometry(from: before, to: photos[index]) }
        }
        save()
        queueThumbnails(inverse.keys)
        if let selection, inverse[selection] != nil {
            pendingDefaultValues = [:]; resolved = [:]; pickingNeutral = false; neutralPreview = nil
            schedule()
        }
        return inverse
    }
    func undo() {
        guard !isInteractionLocked else { return }
        endParameterInteraction()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(restore(previous))
    }
    func redo() {
        guard !isInteractionLocked else { return }
        endParameterInteraction()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(restore(next))
    }
    @discardableResult func save() -> Bool {
        guard libraryWritable else { return false }
        do {
            try MobileLibraryStore(directory: directory).write(.init(photos: photos, selection: selection))
            pendingGridCalibrationSave = false
#if DEBUG
            manifestWriteCount += 1
#endif
            return true
        } catch { self.error = T("Could not save the library: \(error.localizedDescription)", "保存图库失败：\(error.localizedDescription)", "儲存圖庫失敗：\(error.localizedDescription)"); return false }
    }
    let editPresets: EditPresetStore
    private(set) var settingsClipboard: MobileSettingsClip?
    private(set) var copyItems = MobileClipboardItem.defaults
    private(set) var isSelectingPhotos = false
    private(set) var selectedPhotoIDs: Set<UUID> = []

    func beginPhotoSelection(_ id: UUID? = nil) {
        guard !isInteractionLocked else { return }
        endParameterInteraction()
        isSelectingPhotos = true
        selectedPhotoIDs = id.flatMap { id in libraryPhoto(withID: id) != nil ? Set([id]) : nil } ?? []
    }
    func endPhotoSelection() {
        guard !isInteractionLocked else { return }
        isSelectingPhotos = false; selectedPhotoIDs = []
    }
    func togglePhotoSelection(_ id: UUID) {
        guard !isInteractionLocked, isSelectingPhotos, libraryPhoto(withID: id) != nil else { return }
        if selectedPhotoIDs.contains(id) { selectedPhotoIDs.remove(id) } else { selectedPhotoIDs.insert(id) }
    }
    func selectAllPhotos(_ ids: [UUID]) {
        guard !isInteractionLocked, isSelectingPhotos else { return }
        selectedPhotoIDs = Set(ids).intersection(photos.map(\.id))
    }
    func restrictPhotoSelection(to ids: [UUID]) {
        guard !isInteractionLocked else { return }
        selectedPhotoIDs.formIntersection(ids)
    }
    func clearPhotoSelection() {
        guard !isInteractionLocked else { return }
        selectedPhotoIDs = []
    }
    func copySettings(_ photo: MobilePhoto, groups: Set<MobileClipboardGroup> = MobileClipboardGroup.defaults) {
        confirmCopy(photo, items: Set(groups.flatMap(\.items)), remembered: Set(groups.flatMap(\.items)))
    }

    func copySettings(_ request: MobileSettingsCopyRequest, items: Set<MobileClipboardItem>) {
        let selected = items.intersection(request.offered)
        confirmCopy(request.source, items: selected, remembered: selected.union(copyItems.subtracting(request.offered)))
    }

    private func confirmCopy(_ photo: MobilePhoto, items: Set<MobileClipboardItem>, remembered: Set<MobileClipboardItem>) {
        guard !isInteractionLocked, !items.isEmpty else { return }
        endParameterInteraction()
        copyItems = remembered
        settingsClipboard = MobileSettingsClip(source: photo, items: items)
        postNotification(T("Parameters copied", "已复制参数", "已複製參數"), detail: settingsClipboard?.summary ?? "", style: .success)
    }
    @discardableResult func pasteSettings(to ids: Set<UUID>? = nil) -> Int {
        guard let clip = settingsClipboard else { return 0 }
        let targets = ids ?? (isSelectingPhotos ? selectedPhotoIDs : Set(selection.map { [$0] } ?? []))
        let (result, processed) = applyEditClip(clip, to: targets)
        // save() already posted the failure. A partial compatibility warning must not replace it.
        guard result.failed == 0 else { return 0 }
        if result.changed > 0 || result.skipped > 0 {
            postNotification(result.title, detail: result.detail, style: result.skipped > 0 ? .warning : .success)
        }
        return processed
    }

    func applyPreset(_ preset: EditPreset, to targets: Set<UUID>) -> EditPresetResult {
        guard let clip = MobileSettingsClip(preset: preset) else { return EditPresetResult() }
        return applyEditClip(clip, to: targets).result
    }

    // Ordinary paste counts existing targets, including identical edits. Presets report changes.
    private func applyEditClip(_ clip: MobileSettingsClip, to targets: Set<UUID>) -> (result: EditPresetResult, processed: Int) {
        guard !isInteractionLocked, libraryWritable else { return (EditPresetResult(), 0) }
        var processed = 0
        endParameterInteraction()
        let initial = photos
        var transaction: MobileEditTransaction = [:]
        var result = EditPresetResult()
#if SILVERPHASE_FILM_DAMAGE_LAB
        var damageSeeds = clip.damagePasteSeeds(for: photos.filter { targets.contains($0.id) })
#endif
        for index in photos.indices where targets.contains(photos[index].id) {
            let before = photos[index]
            processed += 1
            if clip.applicableItems(to: before) != clip.items { result.skipped += 1 }
#if SILVERPHASE_FILM_DAMAGE_LAB
            let after = clip.applied(to: before, damageSeeds: &damageSeeds)
#else
            let after = clip.applied(to: before)
#endif
            guard !MobileEditSnapshot(before).matches(after) else { continue }
            transaction[before.id] = MobileEditSnapshot(before)
            photos[index] = after
            if before.id == selection { invalidateNativeGeometry(from: before, to: after) }
        }
        if !transaction.isEmpty {
            guard save() else {
                photos = initial
                result.failed = transaction.count
                return (result, 0)
            }
            queueThumbnails(transaction.keys)
            result.changed = transaction.count
            undoStack.append(transaction)
            if undoStack.count > 100 { undoStack.removeFirst() }
            redoStack = []
            if let selection, transaction[selection] != nil {
                pendingDefaultValues = [:]; resolved = [:]; pickingNeutral = false; neutralPreview = nil
                schedule()
            }
        }
        return (result, processed)
    }
    func mark(_ id: UUID, rating: Int? = nil, flag: String? = nil) { markPhotos([id], rating: rating, flag: flag) }
    func markPhotos(_ ids: Set<UUID>, rating: Int? = nil, flag: String? = nil) {
        guard !isInteractionLocked else { return }
        for index in photos.indices where ids.contains(photos[index].id) {
            if let rating { photos[index].rating = min(5, max(0, rating)) }
            if let flag { photos[index].flag = flag }
        }
        save()
    }
    func remove(_ id: UUID) { removePhotos([id]) }
    /// This is also the UI's preview; recompute at the mutation boundary so a
    /// selection captured before a protection change cannot bypass the guard.
    func deletionPlan(for ids: Set<UUID>) -> (deletable: Set<UUID>, locked: Int) {
        var deletable: Set<UUID> = []
        var locked = 0
        for photo in photos where ids.contains(photo.id) {
            if photo.isProtectedFromDeletion { locked += 1 }
            else { deletable.insert(photo.id) }
        }
        return (deletable, locked)
    }

    func setPhotoProtection(_ locked: Bool, for targets: Set<UUID>) {
        guard !isInteractionLocked, !delivering, libraryWritable else { return }
        var next = photos
        var changed = false
        for index in next.indices where targets.contains(next[index].id) && next[index].isProtectedFromDeletion != locked {
            next[index].protectedFromDeletion = locked ? true : nil
            changed = true
        }
        guard changed else { return }
        do {
            try MobileLibraryStore(directory: directory).write(.init(photos: next, selection: selection))
            photos = next
        } catch { self.error = T("Could not save photo protection: \(error.localizedDescription)",
                                 "无法保存照片锁定状态：\(error.localizedDescription)", "無法儲存相片鎖定狀態：\(error.localizedDescription)") }
    }

    @discardableResult func removePhotos(_ requested: Set<UUID>) -> Int {
        guard !isInteractionLocked, !delivering else { return 0 }
        endParameterInteraction()
        let plan = deletionPlan(for: requested)
        let ids = plan.deletable
        guard !ids.isEmpty else {
            if plan.locked > 0 {
                postNotification(T("Locked photos kept", "已保留锁定的照片", "已保留鎖定的相片"),
                                 detail: T("Unlock them to delete them.", "解锁后才能删除。", "解鎖後才能刪除。"), style: .information)
            }
            return 0
        }
        let removed = photos.filter { ids.contains($0.id) }
        let remaining = photos.filter { !ids.contains($0.id) }
        let next = selection.flatMap { ids.contains($0) ? nil : $0 }
        guard libraryWritable else { return 0 }
        do { try MobileLibraryStore(directory: directory).write(.init(photos: remaining, selection: next)) }
        catch { self.error = T("The deletion did not finish: \(error.localizedDescription)", "删除未完成：\(error.localizedDescription)", "刪除未完成：\(error.localizedDescription)"); return 0 }
        photos = remaining; selectedPhotoIDs.subtract(ids)
        undoStack = undoStack.compactMap { let kept = $0.filter { !ids.contains($0.key) }; return kept.isEmpty ? nil : kept }
        redoStack = redoStack.compactMap { let kept = $0.filter { !ids.contains($0.key) }; return kept.isEmpty ? nil : kept }
        if let selection, ids.contains(selection) {
            finishDevelopment(); cancelDetail(); viewport = nil
            nativeCanvasSize = .zero; nativeCanvasSizeIsExact = false
            revision += 1; renderTask?.cancel(); engine.workGate.cancel()
            self.selection = nil; image = nil; original = nil; resolved = [:]; latitude = nil
            busy = false; queuePreviewClose()
            if editorVisible, let next = photos.first(where: { editorPhotoIDs?.contains($0.id) ?? true }) { select(next.id) }
        }
        for photo in removed {
            try? FileManager.default.removeItem(at: cameraRecoveryDirectory(photo.id))
            removeCameraJournal(photo.id)
            do { if FileManager.default.fileExists(atPath: url(for: photo).path) { try FileManager.default.removeItem(at: url(for: photo)) } }
            catch { self.error = T("The photo left the library, but cleaning up the original failed: \(error.localizedDescription)", "照片已从图库移除，但清理原文件失败：\(error.localizedDescription)", "照片已從圖庫移除，但清理原檔案失敗：\(error.localizedDescription)") }
        }
        for id in ids { failedGridWrites[id] = nil }
        pendingThumbnails.subtract(ids)
        for id in ids { gridDecoderHints[id] = nil }
        if let index = gridIndex {
            gridIndex = .init(system: index.system, tiles: index.tiles.filter { !ids.contains($0.id) })
        }
        saveGridIndex()
        MobileLibraryPreview.remove(ids)
        if plan.locked > 0 {
            postNotification(T("Deleted \(removed.count) · Kept \(plan.locked) locked",
                               "已删除 \(removed.count) 张，保留 \(plan.locked) 张锁定照片",
                               "已刪除 \(removed.count) 張，保留 \(plan.locked) 張鎖定相片"), style: .information)
        }
        return removed.count
    }
    func resetKeys(_ keys: [String]) {
        guard !isInteractionLocked, current != nil else { return }
        for key in keys {
            if let number = defaultNumber(key) { pendingDefaultValues[key] = .double(number) }
        }
        edit { photo in
            keys.forEach { photo.recipe.removeValue(forKey: $0) }
            if keys.contains("_temperature") || keys.contains("_tint"), photo.recipe["_temperature"] == nil, photo.recipe["_tint"] == nil { photo.recipe["_whiteBalancePreset"] = .string("asShot") }
        }
    }
    func setWheel(_ zone: GradeZone, hue: Double, saturation: Double) {
        edit { photo in
            photo.recipe[zone.key(.hue)] = .double(hue)
            photo.recipe[zone.key(.saturation)] = .double(saturation)
        }
    }
    func setValues(_ values: [String: WireValue]) { endParameterInteraction(); edit { $0.recipe.merge(values) { _, new in new } } }
    func beginParameterInteraction() {
        guard !isInteractionLocked, interactionStart == nil, let photo = current else { return }
        finishDevelopment()
        interactionStart = photo; interactionGeneration += 1
        activeInteractionEdge = min(interactionEdge, max(fitPreviewEdge, min(3840, Int(viewport?.pixelLongEdge ?? 0))))
        activeInteractionSourceMP = lastFinalSourceMP
        if image != nil, lastCompletedPreviewRevision == revision {
            displayedInteractionEdit = MobileEditSnapshot(photo)
        }
        if preferences.values.lowerPreviewInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled { activeInteractionEdge = min(1920, activeInteractionEdge) }
#if DEBUG
        interactionFrames = 0; interactionSeconds = []; interactionCachedFrames = 0
#endif
        renderTask?.cancel(); renderTask = nil; revision += 1
        engine.workGate.cancel(); cancelDetail()
    }
    func parameterInteraction(_ dragging: Bool) {
        if dragging { beginParameterInteraction() } else { endParameterInteraction() }
    }
    func endParameterInteraction() {
        guard let start = interactionStart else { return }
        let latest = current
        interactionRecipe = nil
        interactionGeometry = nil
        displayedInteractionEdit = nil
        interactionStart = nil; interactionGeneration += 1
        interactionTask?.cancel(); interactionTask = nil; engine.workGate.cancel()
        if var photo = latest, photo.id == start.id, photo.recipe != start.recipe || photo.geometry != start.geometry,
           let index = libraryIndex(for: start.id) {
            // Hold the matched exposure through a white balance drag. Refit only
            // the committed change, never a transient move back to the start.
            MobileCameraPrep.invalidateMatch(from: start.recipe, in: &photo.recipe)
            // current overlays only edits on the latest record, preserving marks
            // and protection changes made while the ruler was down.
            photos[index] = photo
            invalidateNativeGeometry(from: start, to: photo)
            undoStack.append([start.id: MobileEditSnapshot(start)]); if undoStack.count > 100 { undoStack.removeFirst() }
            redoStack = []; save(); queueThumbnails([photo.id])
        }
        // The gesture itself coalesced the input. Do not debounce it again.
        if editorVisible, !isImporting, !cameraRecoveryInProgress { scheduleRender(afterGesture: true) }
    }
    private func scheduleInteraction() {
        guard interactionTask == nil, active, !delivering, !isImporting else { return }
        let token = interactionGeneration
        let cleanup = detailCleanupTask
        let previewCleanup = previewCleanupTask
        busy = true; previewStatus = T("Live preview", "交互预览", "互動預覽")
        interactionTask = Task {
            defer { if token == interactionGeneration { interactionTask = nil; busy = false } }
            do {
                try await Task.sleep(for: .milliseconds(16))
                await cleanup?.value
                await previewCleanup?.value
                try Task.checkCancellation()
                while let photo = current, interactionStart?.id == photo.id, token == interactionGeneration {
                    // A → B → A may happen during the initial delay or while A
                    // renders. Compare the actual edit, not a touch counter.
                    if displayedInteractionEdit?.matches(photo) == true { break }
                    var settings = cameraRenderRecipe(photo, holdingFrom: interactionStart)
                    // A gesture can interrupt a first fit, a paste or a decoder
                    // fallback. Keep the last good image instead of flashing 0 EV.
                    if photo.isRAWSource && MobileCameraPrep.needsMatch(settings) { break }
                    settings["_interactivePreview"] = .bool(true)
                    let changesDecode = photo.isRAWSource && MobileRAWInput.adjustments.contains {
                        photo.recipe[$0] != interactionStart?.recipe[$0]
                    }
                    if changesDecode {
                        activeInteractionEdge = MobileRAWInput.interactionEdge(activeInteractionEdge,
                            lowPower: preferences.values.lowerPreviewInLowPower && ProcessInfo.processInfo.isLowPowerModeEnabled)
                    }
                    settings["_interactiveEdge"] = .double(Double(max(800, activeInteractionEdge)))
                    if changesDecode || activeInteractionSourceMP <= 0 {
                        let requested = MobilePreviewPolicy.megapixels(edge: activeInteractionEdge, aspect: photo.sourceAspect)
                        // Stay within the engine's session-reopen budget for the
                        // entire drag, even when moving back to the initial WB.
                        activeInteractionSourceMP = changesDecode ? min(requested, MobileEngine.liveReopenLimitMP) : requested
                    }
                    let inputMP = activeInteractionSourceMP
                    let began = ContinuousClock.now
                    let result = try await engine.render(url: url(for: photo), recipe: settings,
                        megapixels: inputMP, geometry: photo.geometry)
                    try Task.checkCancellation()
                    let working = try await engine.presentationImage(result, recipe: photo.recipe, geometry: photo.geometry)
                    try Task.checkCancellation()
                    guard active, token == interactionGeneration, let latest = current, latest.id == photo.id,
                          settings[MobileInputColor.rawVersionKey]?.stringValue == (photo.isRAWSource ?
                              RAWDecoder.knownVersion(for: url(for: photo)) : nil) else { return }
                    // A → B → A while B was in flight must not flash B. During
                    // continuous movement allow progress and sample only the
                    // newest pending value on the next iteration.
                    if displayedInteractionEdit?.matches(latest) == true { break }
                    displayedInteractionEdit = MobileEditSnapshot(photo)
                    image = working; resolved = result.resolved
                    if let latitude = result.latitude { self.latitude = latitude }
                    let elapsed = began.duration(to: .now)
                    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
#if DEBUG
                    interactionFrames += 1; interactionSeconds.append(seconds)
                    if result.negativeWasCached { interactionCachedFrames += 1 }
#endif
                    if !changesDecode {
                        interactionEdge = MobilePreviewPolicy.nextInteractionEdge(activeInteractionEdge, seconds: seconds)
                    }
                    // Re-read only the latest edit before starting another frame.
                }
            } catch is CancellationError { }
            catch { if token == interactionGeneration { previewStatus = T("Full preview updates when you let go", "松手后更新完整预览", "鬆手後更新完整預覽") } }
        }
    }
    private func cancelDetail() {
        cancelOriginalDetail(clear: true)
        let originalWork = originalDetailWork
        let previousCleanup = detailCleanupTask
        let previousWork = detailTask
        detailGeneration += 1; detailTask?.cancel(); detailTask = nil
        detailRenderer.engine.workGate.cancel(); detailTile = nil; detailBusy = false
        if previewStatus.hasPrefix(Self.detailStatusPrefix) { previewStatus = "" }
        let token = detailGeneration
        detailCleanupTask = Task {
            await previousCleanup?.value
            await previousWork?.value
            await originalWork?.value
            await detailRenderer.clear()
            if token == detailGeneration { detailCleanupTask = nil }
        }
    }
    @discardableResult private func queuePreviewClose() -> Task<Void, Never> {
        let prior = previewCleanupTask
        let detailCleanup = detailCleanupTask
        let previousWork = renderTask
        let task = Task {
            await prior?.value
            await detailCleanup?.value
            await previousWork?.value
            await engine.close()
        }
        previewCleanupTask = task
        return task
    }
    func requestDetail(_ requested: MobileViewport) {
        guard !showOriginal else { return } // a brief comparison must not discard native detail
        // Store the user's screen-space demand unchanged. A temporary low-res
        // frame (or native estimate) must never overwrite the requested zoom.
        viewport = requested
        fitPreviewEdge = MobilePreviewPolicy.fitEdge(pixels: requested.pixelLongEdge / max(0.01, requested.zoom))
        reconcileDetail()
    }
    private func cancelOriginalDetail(clear: Bool) {
        originalDetailGeneration += 1; originalDetailWork?.cancel(); originalDetailBusy = false
        if previewStatus.hasPrefix(Self.originalDetailStatusPrefix) { previewStatus = "" }
        if clear { originalDetailTile = nil; originalViewport = nil }
    }
    func requestOriginalDetail(_ request: MobileViewport) {
        guard showOriginal, active, !isInteractionLocked, let photo = current else { return }
        originalViewport = request
        guard ProcessInfo.processInfo.systemUptime >= detailRetryAfter else { return }
        guard request.needsDetail else { return }
        if let tile = originalDetailTile, originalSatisfies(tile, request) { return }
        guard !originalDetailBusy else { return }
        let previous = originalDetailWork
        let processedWork = detailTask
        let previewWork = renderTask
        let token = originalDetailGeneration
        originalDetailBusy = true
        originalDetailWork = Task {
            defer { if token == originalDetailGeneration { originalDetailBusy = false } }
            await previous?.value
            await processedWork?.value
            await previewWork?.value
            do {
                try Task.checkCancellation()
                while let requested = originalViewport, showOriginal {
                    let tile = try await checkedDetail(photo) { recipe in
                        try await originalDetailEngine.originalDetail(url: url(for: photo), recipe: recipe,
                            geometry: photo.geometry, viewport: requested.rect, pixelLongEdge: requested.pixelLongEdge)
                    }
                    try Task.checkCancellation()
                    guard token == originalDetailGeneration, selection == photo.id, showOriginal else { return }
                    if let latest = originalViewport, originalSatisfies(tile, latest) {
                        originalDetailTile = tile
                        break
                    }
                }
            } catch is CancellationError { }
            catch is MobileInputColor.DecoderChanged {
                if token == originalDetailGeneration { refreshDetailPreviewIfNeeded(photo) }
            }
            catch { if token == originalDetailGeneration { previewStatus = T("Original detail is unavailable", "原图细节暂不可用", "原圖細節暫不可用") } }
        }
    }
    private func originalSatisfies(_ tile: MobileDetailTile, _ request: MobileViewport) -> Bool {
        let edge = max(Double(tile.image.width) / tile.rect.width, Double(tile.image.height) / tile.rect.height)
        return request.isCovered(by: tile.rect) && (tile.nativeSize != nil || edge >= request.pixelLongEdge * 0.999)
    }
    private var currentDetailDemand: MobileViewport? {
        guard var request = viewport else { return nil }
        request.previewLongEdge = image.map { max($0.width, $0.height) } ?? request.previewLongEdge
        request.pixelLongEdge = min(request.pixelLongEdge, max(nativeOutputSize.width, nativeOutputSize.height))
        return request
    }
    private func satisfies(_ tile: MobileDetailTile, _ request: MobileViewport) -> Bool {
        guard request.isCovered(by: tile.rect) else { return false }
        let nativeEdge = max(nativeOutputSize.width, nativeOutputSize.height)
        if request.pixelLongEdge >= nativeEdge * 0.995 { return tile.nativeSize != nil }
        let edge = max(Double(tile.image.width) / tile.rect.width, Double(tile.image.height) / tile.rect.height)
        return tile.nativeSize != nil || edge >= request.pixelLongEdge * 0.999
    }
    private func queueDetailReconciliation() {
        guard detailReconciliationTask == nil else { return }
        // Let the whole state transition settle first (image, busy, import
        // lock, comparison). A stationary viewport sends no second event.
        detailReconciliationTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            detailReconciliationTask = nil
            reconcileDetail()
        }
    }
    // Invalidate the base, not just the failed tile. scheduleRender runs
    // brightness matching again and reconciles the latest stationary viewport.
    @discardableResult
    private func refreshDetailPreviewIfNeeded(_ photo: MobilePhoto) -> Bool {
        guard active, editorVisible, selection == photo.id, !busy, !isInteractionLocked, interactionStart == nil,
              let previewDecoder, previewDecoder.id == photo.id,
              let actual = RAWDecoder.knownVersion(for: url(for: photo)), actual != previewDecoder.version else { return false }
        let held = showOriginal ? originalViewport : nil
        // Consume this mismatch once. A failed refresh must not schedule itself.
        self.previewDecoder = nil
        cropSourceImage = nil
        scheduleRender()
        if let held { requestOriginalDetail(held) }
        return true
    }

    private func reconcileDetail() {
        guard !showOriginal, development == nil else { return }
        // A comparison can be released while its decoder is falling back.
        if let photo = current, refreshDetailPreviewIfNeeded(photo) { return }
        guard let request = currentDetailDemand else { return }
        guard ProcessInfo.processInfo.systemUptime >= detailRetryAfter else { return }
        if request.zoom <= 1.05, lastFinalRequestedEdge < finalPreviewEdge, !busy, !isInteractionLocked, interactionStart == nil {
            schedule(); return
        }
        guard request.needsDetail, !showOriginal, !pickingNeutral, !cropEditing else {
            if detailTask != nil || detailTile != nil { cancelDetail() }
            return
        }
        guard editorVisible, active, !busy, !isInteractionLocked, interactionStart == nil, let photo = current else { return }
        if let tile = detailTile, satisfies(tile, request) { return }
        guard detailTask == nil else { return }
        let token = detailGeneration
        let cleanup = detailCleanupTask
        let previewCleanup = previewCleanupTask
        let originalWork = originalDetailWork
        detailBusy = true
        detailTask = Task {
            var reconcileOnCompletion = true
            defer {
                if token == detailGeneration {
                    detailTask = nil; detailBusy = false
                    if reconcileOnCompletion { queueDetailReconciliation() }
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
                await cleanup?.value
                await previewCleanup?.value
                await originalWork?.value
                try Task.checkCancellation()
                await engine.close() // release the preview arena before growing detail
                try Task.checkCancellation()
                var failures = 0
                while let requested = currentDetailDemand, requested.needsDetail {
                    do {
                        let tile = try await checkedDetail(photo) { recipe in
                            try await detailRenderer.tile(url: url(for: photo), recipe: recipe, geometry: photo.geometry,
                                                          viewport: requested.rect, pixelLongEdge: requested.pixelLongEdge)
                        }
                        try Task.checkCancellation()
                        guard active, token == detailGeneration, selection == photo.id else { return }
                        // Zoom/pan may have changed while the GPU was running.
                        // Publish only if this tile fulfils the CURRENT demand.
                        if let latest = currentDetailDemand, latest.needsDetail, satisfies(tile, latest) {
                            detailTile = tile; previewStatus = ""
                            if let native = tile.nativeSize { nativeCanvasSize = native; nativeCanvasSizeIsExact = true }
                            break
                        }
                    } catch is MobileInputColor.DecoderChanged {
                        guard !Task.isCancelled, token == detailGeneration else { return }
                        reconcileOnCompletion = false
                        refreshDetailPreviewIfNeeded(photo)
                        return
                    } catch {
                        guard !Task.isCancelled, active, token == detailGeneration, failures < 2 else { throw error }
                        failures += 1
                        await detailRenderer.clear()
                        try await Task.sleep(for: .milliseconds(250 * failures))
                    }
                }
            } catch is CancellationError { }
            catch {
                reconcileOnCompletion = false // bounded retries; no hot failure loop
                if token == detailGeneration { previewStatus = T("Detail is unavailable; keeping the current preview", "细节暂不可用，保留现有预览", "細節暫不可用，保留現有預覽") }
            }
        }
    }
    func settingsDidChange(from old: MobilePreferences.Values) {
        if current?.isRAWSource == true,
           old.rawDecodeSharpening != preferences.values.rawDecodeSharpening ||
           old.rawDecodeLocalContrast != preferences.values.rawDecodeLocalContrast {
            cancelOriginalDetail(clear: true)
            showOriginal = false
            cropSourceImage = nil
        }
        schedule()
    }
    func schedule() {
        // endParameterInteraction schedules the full preview with the final edit.
        guard editorVisible, !isImporting, !cameraRecoveryInProgress, interactionStart == nil else { return }
        scheduleRender()
    }
    func compareCanvas(_ held: Bool) {
        guard held else { showOriginal = false; return }
        guard active, !isInteractionLocked, !pickingNeutral, !cropEditing, original != nil,
              interactionStart == nil else { return }
        finishDevelopment()
        showOriginal = true
    }
    private func scheduleRender(importID: UUID? = nil, retryingCancellation: Bool = false, afterGesture: Bool = false) {
        finishDevelopment()
        cancelDetail()
        guard !delivering else { previewAfterExport = true; return }
        revision += 1
        let generation = revision
        renderTask?.cancel()
        engine.workGate.cancel()
        guard active, let photo = current else { return }
        let url = url(for: photo)
        let targetEdge = finalPreviewEdge
        let targetMP = previewMegapixels(photo, edge: targetEdge)
        let cleanup = detailCleanupTask
        let previewCleanup = previewCleanupTask
        busy = true
        renderTask = Task {
            do {
                if !photo.isRAWSource { try await Task.sleep(for: .milliseconds(180)) }
                else if !afterGesture && importID == nil { try await Task.sleep(for: .milliseconds(45)) }
                await cleanup?.value
                await previewCleanup?.value
                try Task.checkCancellation()
                let (photo, settings, previewKey, result) = try await withPreparedPhoto(photo, using: engine) { ready in
                    let settings = cameraRenderRecipe(ready)
                    if ready.isRAWSource && MobileCameraPrep.needsMatch(settings) {
                        throw MobileInputColor.DecoderChanged()
                    }
                    let key = libraryPreviewURL(ready)
                    let result = try await engine.render(url: url, recipe: settings, megapixels: targetMP, geometry: ready.geometry)
                    return (ready, settings, key, result)
                }
                guard !Task.isCancelled, generation == revision, active else { return }
                let working = try await engine.presentationImage(result, recipe: photo.recipe, geometry: photo.geometry)
                let before = try MobileFilmGate.presents(photo.recipe) ? result.original : photo.geometry.apply(to: result.original)
                let cropDisplay: CGImage?
                if !cropEditing { cropDisplay = nil }
                else if MobileFilmGate.presents(photo.recipe) {
                    if let source = cropSourceImage { cropDisplay = source }
                    else { cropDisplay = try await engine.cropCanvasImage(url: url, recipe: settings, megapixels: targetMP) }
                } else { cropDisplay = photo.geometry.value.isIdentity ? working : result.image }
                guard !Task.isCancelled, generation == revision, active else { return }
                let alreadyOffered = preferences.values.printAnimationFrequency == .perPhoto
                    ? photosOfferedDevelopment.contains(photo.id) : !photosOfferedDevelopment.isEmpty
                let shouldDevelop = !alreadyOffered && !UIAccessibility.isReduceMotionEnabled && result.resolved["scan_film"]?.boolValue != true
                let developmentAssets = shouldDevelop ? try? await engine.developmentAssets(print: working, geometry: photo.geometry,
                    framed: MobileFilmGate.presents(photo.recipe), scanStyle: result.resolved["digital_intermediate"]?.boolValue == true || result.resolved["digital_scan"]?.boolValue == true) : nil
                guard !Task.isCancelled, generation == revision, active else { return }
                // Compare with the current record after *all* suspensions. A
                // late RAW fallback can also originate in a gallery worker.
                guard let latest = current, latest.id == photo.id, previewKey == libraryPreviewURL(latest),
                      result.resolved["_draft"]?.boolValue != true else { throw CancellationError() }
                if developmentAssets != nil { photosOfferedDevelopment.insert(photo.id) }
                image = working; original = before; cropSourceImage = cropDisplay
                cacheLibraryPreview(working, photo: photo, key: previewKey)
                development = developmentAssets; developmentRunning = false
                if let size = simulationWorkingSize(photo) {
                    let nativeMP = MobileSimulationSize.megapixels(size)
                    let scale = sqrt(nativeMP / min(nativeMP, targetMP))
                    nativeCanvasSize = CGSize(width: Double(working.width) * scale, height: Double(working.height) * scale)
                    nativeCanvasSizeIsExact = scale == 1
                } else if !nativeCanvasSizeIsExact, !MobileFilmGate.presents(photo.recipe) {
                    nativeCanvasSize = photo.geometry.outputSize(for: geometrySourceSize)
                } else if nativeCanvasSize == .zero {
                    let nativeScale = sqrt(photo.sourceMegapixels / max(0.001, min(photo.sourceMegapixels, targetMP)))
                    nativeCanvasSize = CGSize(width: Double(working.width) * nativeScale, height: Double(working.height) * nativeScale)
                }
                lastFinalRequestedEdge = targetEdge
                lastFinalSourceMP = targetMP
                previewDecoder = settings[MobileInputColor.rawVersionKey]?.stringValue.map { (id: photo.id, version: $0) }
                lastCompletedPreviewRevision = generation
                resolved = result.resolved
                pendingDefaultValues = [:]
                latitude = result.latitude
                busy = false
                previewStatus = ""
                if let importID, operation?.id == importID {
                    let count = operation?.total ?? 0
                    let announceSuccess = operation?.announcesImportSuccess == true
                    finishImport(id: importID)
                    if announceSuccess, notification == nil { postNotification(T("Imported \(count) photos", "已导入 \(count) 张照片", "已導入 \(count) 張照片"), style: .success) }
                }
                reconcileDetail()
            } catch is CancellationError {
                // A replaced render belongs to an earlier revision. A native
                // cancellation of the current render still owns the spinner.
                guard !Task.isCancelled, generation == revision, active else { return }
                if !retryingCancellation, image == nil || photo.isRAWSource {
                    queuePreviewClose()
                    scheduleRender(importID: importID, retryingCancellation: true)
                } else {
                    busy = false
                    previewStatus = ""
                    if image == nil { error = T("The preview was interrupted. Open the photo again.", "预览已中断，请重新打开照片。", "預覽已中斷，請重新開啟照片。") }
                    finishImport(id: importID)
                }
            }
            catch {
                guard generation == revision else { return }
                self.error = error.localizedDescription; busy = false
                finishImport(id: importID)
            }
        }
    }
    func releaseMemory() {
        gridRenderer?.workGate.cancel()
        thumbnailWorkRevision &+= 1
        let originalDemand = originalViewport
        let baseIsCurrent = image != nil && lastCompletedPreviewRevision == revision && interactionStart == nil
        let now = ProcessInfo.processInfo.systemUptime
        memoryWarningBurst = now - lastMemoryWarning < 12 ? min(5, memoryWarningBurst + 1) : 0
        lastMemoryWarning = now
        let retryDelay = min(6, 0.35 * pow(2, Double(memoryWarningBurst)))
        detailRetryAfter = now + retryDelay
        memoryRecoveryTask?.cancel()
        finishDevelopment()
        endParameterInteraction()
        cancelDetail()
        if isImporting {
            renderTask?.cancel(); engine.workGate.cancel(); busy = true
            let id = operation?.id
            let close = queuePreviewClose()
            Task {
                await close.value
                if active, isImporting, operation?.id == id, operation?.stage == .preview { scheduleRender(importID: id) }
            }
            return
        }
        if delivering {
            // A memory warning trims preview resources; it must not cancel the
            // separately budgeted user export or change its generation.
            original = nil; previewAfterExport = true
            engine.workGate.cancel()
            queuePreviewClose()
            return
        }
        revision += 1; renderTask?.cancel(); busy = false
        if baseIsCurrent { lastCompletedPreviewRevision = revision }
        engine.workGate.cancel()
        let close = queuePreviewClose()
        let generation = revision
        memoryRecoveryTask = Task {
            await close.value
            do { try await Task.sleep(for: .seconds(retryDelay)) } catch { return }
            guard active, revision == generation, !busy, !detailBusy, !isInteractionLocked, current != nil else { return }
            if baseIsCurrent {
                if showOriginal, let demand = originalViewport ?? originalDemand { requestOriginalDetail(demand) }
                else { reconcileDetail() }
            } else { schedule() }
        }
    }
    func setActive(_ active: Bool, background: Bool = true) {
        if !active { finishDevelopment() }
        if !active { showOriginal = false }
        if !active { endParameterInteraction(); save(); cancelDetail() }
        detailRenderer.engine.workGate.setActive(active)
        self.active = active
        engine.workGate.setActive(active)
        if !active && background {
            exportInterruptedByBackground = true
            exportEngine.workGate.setActive(false)
            cameraEngine.workGate.setActive(false)
        } else if active {
            if !delivering { exportEngine.workGate.setActive(true) }
            cameraEngine.workGate.setActive(true)
        }
        if active {
            resumeCameraSavesIfNeeded()
            if isImporting {
                if operation?.stage == .preview { scheduleRender(importID: operation?.id) }
            } else { schedule() }
        }
        else {
            renderTask?.cancel()
            if !delivering { revision += 1; busy = isImporting }
            queuePreviewClose()
        }
    }
    func prepareOriginalExport(ids: [UUID]) async throws -> MobileOriginalExport? {
        guard active, !isInteractionLocked, !delivering, !ids.isEmpty else { return nil }
        let selected = Set(ids)
        let targets = photos.filter { selected.contains($0.id) }
        guard targets.count == selected.count else { throw CocoaError(.fileNoSuchFile) }

        operation = MobileOperationProgress(kind: .exporting, stage: .writing, total: targets.count)
        defer { operation = nil }
        let folder = URL.temporaryDirectory.appendingPathComponent("Originals-" + UUID().uuidString, isDirectory: true)
        var used = Set<String>()
        var urls = [URL]()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for (index, photo) in targets.enumerated() {
                try Task.checkCancellation()
                let source = url(for: photo)
                let name = MobileOriginalExport.filename(photo.name, source: source, used: &used)
                let destination = folder.appendingPathComponent(name)
                operation?.index = index + 1
                operation?.filename = name
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.copyItem(at: source, to: destination)
                }.value
                urls.append(destination)
            }
            try Task.checkCancellation()
            return MobileOriginalExport(folder: folder, urls: urls)
        } catch {
            await Task.detached {
                try? FileManager.default.removeItem(at: folder)
            }.value
            throw error
        }
    }

    func export(_ format: MobileExportFormat, destination: MobileExportDestination = .share, ids: [UUID]? = nil) {
        guard active, !isInteractionLocked, !delivering, !busy || interactionStart != nil else { return }
        // Snapshot the committed edit, never a held interaction baseline.
        endParameterInteraction()
        finishDevelopment()
        showOriginal = false
        cancelDetail()
        let detailCleanup = detailCleanupTask
        let previewCleanup = previewCleanupTask
        let targets = ids.map { requested in
            let selected = Set(requested)
            return photos.filter { selected.contains($0.id) }
        } ?? current.map { [$0] } ?? []
        guard !targets.isEmpty else { return }
        var options = exportRecipe; options.format = format
        if destination == .photos && format == .di { error = T("Save Cineon Log TIFF to a file as it cannot be saved to Photos as a finished photo.", "Cineon Log TIFF 请导出到文件，不能作为成片存入照片图库。", "Cineon Log TIFF 請匯出到檔案，不能作為成片存入照片圖庫。"); return }
        busy = true; delivering = true; notice = nil; error = nil
        operation = MobileOperationProgress(kind: .exporting, stage: .preparing, total: targets.count)
        let operationID = operation!.id
        let previewEdgeForAudit = image.map { max($0.width, $0.height) } ?? lastFinalRequestedEdge
        renderTask?.cancel(); renderTask = nil; engine.workGate.cancel()
        // Keep a lightweight view while a full-resolution user export owns the
        // budget. Release both large before/after images before entering it.
        if let shown = image, max(shown.width, shown.height) > 1280 {
            image = autoreleasepool {
                let scale = 1280 / Double(max(shown.width, shown.height))
                let small = CIImage(cgImage: shown).transformed(by: .init(scaleX: scale, y: scale))
                return CIContext(options: [.cacheIntermediates: false]).createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: shown.colorSpace)
            }
        }
        original = nil; cropSourceImage = nil; neutralPreview = nil; previewAfterExport = editorVisible
        exportInterruptedByBackground = false
        exportEngine.workGate.setActive(true)
        let generation = revision
        let folder = exportFolder
        MobileExportJournal.shared.begin(options: options, count: targets.count, previewEdge: previewEdgeForAudit,
                                         destination: destination == .photos ? "photos" : folder == nil ? "share" : "folder")
        let exportSampler = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                MobileExportJournal.shared.sample()
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        let wasIdleDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer { UIApplication.shared.isIdleTimerDisabled = wasIdleDisabled; exportSampler.cancel() }
            var staged: [URL] = []
            var folders: Set<URL> = []
            var delivered = 0, skipped = 0
            let shareDirectory = URL.temporaryDirectory.appendingPathComponent("Export-Share-" + UUID().uuidString, isDirectory: true)
            let scoped = folder?.startAccessingSecurityScopedResource() ?? false
            defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
            do {
                if destination == .photos { try await PhotoLibraryWriter.authorize() }
                await detailCleanup?.value
                await previewCleanup?.value
                await detailRenderer.clear()
                await engine.close() // preview cache never competes with export
                for (index, photo) in targets.enumerated() {
                    try Task.checkCancellation()
                    guard !exportInterruptedByBackground else { throw CancellationError() }
                    MobileExportJournal.shared.record("photo.begin", detail: ["index": index + 1, "name": photo.name,
                        "recipe": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(photo.recipe))) ?? [:]])
                    operation?.index = index + 1; operation?.filename = photo.name; operation?.stage = .preparing
                    let fileIndex = index + 1
                    await exportEngine.setProgressHandler { [weak self] phase in
                        Task { @MainActor [weak self] in
                            guard let self, self.operation?.id == operationID, self.operation?.index == fileIndex,
                                  let stage = MobileOperationProgress.exportStage(phase),
                                  stage.outputOrder >= (self.operation?.stage.outputOrder ?? 0) else { return }
                            self.operation?.stage = stage
                        }
                    }
                    exportStatus = T("Exporting \(index + 1) / \(targets.count) · \(photo.name)", "正在导出 \(index + 1) / \(targets.count) · \(photo.name)", "正在匯出 \(index + 1) / \(targets.count) · \(photo.name)")
                    let files = try await withPreparedPhoto(photo, using: exportEngine) { photo in
                        let recipe = cameraRenderRecipe(photo)
                        let film = recipe["film_stock"]?.stringValue ?? MobileProcessContract.defaults["film_stock"]?.stringValue ?? "film"
                        let paper = recipe["print_stock"]?.stringValue ?? MobileProcessContract.defaults["print_stock"]?.stringValue ?? "paper"
                        let stem = options.stem(original: photo.name, film: film, paper: paper, counter: index + 1)
                        return try await exportEngine.exportFiles(url: url(for: photo), recipe: recipe, geometry: photo.geometry, options: options, stem: stem, rating: photo.rating)
                    }
                    files.forEach { folders.insert($0.deletingLastPathComponent()) }
                    if destination == .photos {
                        operation?.stage = .photos
                        MobileExportJournal.shared.record("photos.begin")
                        try await PhotoLibraryWriter.save(files[0]); delivered += 1
                        MobileExportJournal.shared.record("photos.saved")
                        try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent())
                    } else if let folder {
                        var wrotePhoto = false
                        for file in files {
                            var target = folder.appendingPathComponent(file.lastPathComponent)
                            if FileManager.default.fileExists(atPath: target.path) {
                                if options.existing == "skip" || file.pathExtension == "cube" { skipped += 1; continue }
                                if options.existing == "overwrite" {
                                    let partial = folder.appendingPathComponent("." + UUID().uuidString + ".partial")
                                    try FileManager.default.copyItem(at: file, to: partial)
                                    _ = try FileManager.default.replaceItemAt(target, withItemAt: partial)
                                    if file == files[0] { wrotePhoto = true }
                                    continue
                                }
                                var counter = 1
                                while FileManager.default.fileExists(atPath: target.path) {
                                    target = folder.appendingPathComponent(file.deletingPathExtension().lastPathComponent + "-\(counter)").appendingPathExtension(file.pathExtension)
                                    counter += 1
                                }
                            }
                            try FileManager.default.copyItem(at: file, to: target)
                            if file == files[0] { wrotePhoto = true }
                        }
                        if wrotePhoto { delivered += 1 }
                        try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent())
                    } else {
                        try FileManager.default.createDirectory(at: shareDirectory, withIntermediateDirectories: true)
                        folders.insert(shareDirectory)
                        for file in files {
                            var target = shareDirectory.appendingPathComponent(file.lastPathComponent)
                            if file.pathExtension == "cube", FileManager.default.fileExists(atPath: target.path) { continue }
                            var counter = 1
                            while FileManager.default.fileExists(atPath: target.path) {
                                target = shareDirectory.appendingPathComponent(file.deletingPathExtension().lastPathComponent + "-\(counter)").appendingPathExtension(file.pathExtension)
                                counter += 1
                            }
                            try FileManager.default.moveItem(at: file, to: target); staged.append(target)
                        }
                        try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent())
                        delivered += 1
                    }
                }
                if !staged.isEmpty { exportedFiles = staged; exported = staged.first }
                notice = T("Exported \(delivered)", "已导出 \(delivered) 张", "已匯出 \(delivered) 張") + (skipped > 0 ? T(", skipped \(skipped) existing files", "，跳过 \(skipped) 个已有文件", "，跳過 \(skipped) 個已有檔案") : "")
                exportStatus = notice ?? ""
                MobileExportJournal.shared.finish()
            } catch {
                for folder in folders { try? FileManager.default.removeItem(at: folder) }
                MobileExportJournal.shared.finish(error: error.localizedDescription)
                self.error = error is CancellationError ? T("Export stopped because the app went to the background. Keep it in the foreground and try again.", "导出因应用进入后台而停止，请保持应用在前台后重试。", "匯出因應用進入後台而停止，請保持應用在前臺後重試。") : error.localizedDescription
                exportStatus = T("Export incomplete · \(delivered) / \(targets.count) processed", "导出未全部完成 · 已处理 \(delivered) / \(targets.count)", "匯出未全部完成 · 已處理 \(delivered) / \(targets.count)")
            }
            await exportEngine.setProgressHandler(nil)
            await exportEngine.close()
            if operation?.id == operationID { operation = nil }
            delivering = false
            if generation == revision { busy = false }
            if active && previewAfterExport {
                previewAfterExport = false
                schedule()
            }
        }
    }

    func clearExport() {
        for folder in Set(exportedFiles.map { $0.deletingLastPathComponent() }) { try? FileManager.default.removeItem(at: folder) }
        if let exported, exportedFiles.isEmpty { try? FileManager.default.removeItem(at: exported) }
        exported = nil; exportedFiles = []
    }
}
