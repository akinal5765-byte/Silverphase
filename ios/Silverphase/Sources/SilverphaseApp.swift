import SwiftUI
import UniformTypeIdentifiers
import UIKit
import ImageIO
import PhotosUI
import LockedCameraCapture
import OSLog

@main struct SilverphaseMobileApp: App {
    @UIApplicationDelegateAdaptor(MobileDeviceLayout.self) private var deviceLayout
    @State private var document: MobileDocument = {
        let document = MobileDocument()
        document.editorVisible = ProcessInfo.processInfo.arguments.contains { !$0.hasPrefix("--library") && $0.hasPrefix("--") && ($0.contains("regression") || $0.contains("audit") || $0 == "--smoke-test") }
        return document
    }()
    @AppStorage("mobile.onboarding.completed.v1") private var completedIntroduction = false
    @State private var showsIntroduction = false
    @State private var importingLockedSessions: Set<URL> = []
    @State private var pendingPhotoLibrarySaves: Set<UUID> = []
    @State private var showsCameraSaveRecovery = false
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene { WindowGroup { rootView } }

    @ViewBuilder private var editorRoot: some View {
        if document.editorVisible && isDiagnosticEditorLaunch {
            MobileEditor(document: document)
        } else {
            MobileLibrary(document: document)
        }
    }
    private var isDiagnosticEditorLaunch: Bool {
        ProcessInfo.processInfo.arguments.contains {
            !$0.hasPrefix("--library") && $0.hasPrefix("--") &&
            ($0.contains("regression") || $0.contains("audit") || $0 == "--smoke-test")
        }
    }
    /// Regression, audit and capture launches pass their own `--` switches;
    /// the introduction must never cover an automated run.
    private var runsUnattended: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--") }
    }
    private var rootView: some View {
        editorRoot
            .fullScreenCover(isPresented: $showsIntroduction) {
                MobileIntroduction {
                    showsIntroduction = false
                    completedIntroduction = true
                }
            }
            .task {
                // Presenting during the first frame races the navigation stack
                // and the cover is silently dropped, so let the window settle.
                guard !completedIntroduction, !isDiagnosticEditorLaunch, !runsUnattended else { return }
                try? await Task.sleep(for: .milliseconds(80))
                showsIntroduction = true
            }
            .background(MobileOrientationObserver().allowsHitTesting(false))
            .preferredColorScheme(.dark)
            .tint(.primary)
            .task {
                if !runsUnattended && document.interruptedCameraSaves > 0 { showsCameraSaveRecovery = true }
                if !runsUnattended { document.enableCameraSaveRecovery() }
                await prepareLaunch()
            }
            .alert(T("Interrupted Photos saves", "系统相册保存中断", "系統相簿儲存中斷"), isPresented: $showsCameraSaveRecovery) {
                Button(T("OK", "好", "好"), role: .cancel) {}
            } message: {
                Text(T("One or more camera saves were interrupted. The originals are in Silverphase. Check Photos and Photo Info before exporting again.",
                       "部分自动保存曾中断。原片仍在 Silverphase；重新导出前请检查系统相册和照片信息。",
                       "部分自動儲存曾中斷。原片仍在 Silverphase；重新匯出前請檢查系統相簿和照片資訊。"))
            }
            .task { await receiveLockedCameraPhotos() }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                // A normal Home Screen launch can overlap the system moving
                // files out of the lock-screen extension.
                for delay in [0, 250, 750, 1500, 3000] {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    for directory in LockedCameraCaptureManager.shared.sessionContentURLs {
                        await importLockedCameraSession(directory)
                    }
                }
                // Photos writes that a previous backgrounding interrupted.
                await flushPhotoLibrarySaves()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in document.releaseMemory() }
            .onChange(of: scenePhase, initial: true) { _, phase in
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ipad-chrome-regression") || ProcessInfo.processInfo.arguments.contains("--compact-editor-ui-regression") { return }
#endif
                document.setActive(phase == .active, background: phase == .background)
            }
    }
    private func receiveLockedCameraPhotos() async {
        let manager = LockedCameraCaptureManager.shared
        for await update in manager.sessionContentUpdates {
            switch update {
            case .initial(let urls):
                for url in urls { await importLockedCameraSession(url) }
            case .added(let url):
                await importLockedCameraSession(url)
            case .removed: continue
            @unknown default: continue
            }
        }
    }

    private func importLockedCameraSession(_ directory: URL) async {
        let manager = LockedCameraCaptureManager.shared
        let log = Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
        do {
            while !document.active || document.isInteractionLocked || document.delivering {
                try await Task.sleep(for: .milliseconds(250))
            }
            try Task.checkCancellation()
            guard importingLockedSessions.insert(directory).inserted else { return }
            defer { importingLockedSessions.remove(directory) }

            let scoped = directory.startAccessingSecurityScopedResource()
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            func publishedFiles() throws -> [URL] {
                try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                            options: .skipsHiddenFiles)
                    .filter { !$0.lastPathComponent.hasSuffix(".camera.json") }
            }
            let files = try publishedFiles()
            // An empty session is not an acknowledgement. The system may
            // still be handing off the original after the app becomes active.
            guard !files.isEmpty else { return }
            let filenames = Set(files.map(\.lastPathComponent))
            func copiedNames() -> Set<String> {
                Set(document.photos.compactMap { photo in
                    filenames.contains(photo.name) && FileManager.default.fileExists(atPath: document.url(for: photo).path)
                        ? photo.name : nil
                })
            }
            let existing = copiedNames()
            let pendingNames = Set(files.map(\.lastPathComponent)).subtracting(existing)
            let pending = files.filter { pendingNames.contains($0.lastPathComponent) }
            var recipes: [URL: MobileCameraRecipe] = [:]
            for original in pending {
                let sidecar = MobileCameraRecipe.sidecar(for: original)
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    recipes[original] = try JSONDecoder().decode(MobileCameraRecipe.self, from: Data(contentsOf: sidecar))
                }
            }
            if !pending.isEmpty {
                await document.importFiles(pending, capturedRecipes: recipes, announceSuccess: false).value
            }
            let importedNames = copiedNames()
            guard importedNames == filenames, document.save() else {
                log.error("Locked session retained; verified \(importedNames.count) of \(files.count) file(s)")
                return
            }
            guard Set(try publishedFiles().map(\.lastPathComponent)) == filenames else { return }
            try await manager.invalidateSessionContent(at: directory)
            log.notice("Imported and acknowledged \(files.count) file(s)")
            // The extension cannot write while the phone is locked, so the
            // capture reaches Photos only after the app imports it. Mirror the
            // in-app camera: write the developed print once it is in the library.
            await saveToPhotoLibrary(document.photos.filter { pendingNames.contains($0.name) })
        } catch is CancellationError {
            return
        } catch {
            let importError = error as NSError
            // A queued notification can refer to a session already drained by
            // the foreground scan.
            if importError.domain == NSCocoaErrorDomain, importError.code == NSFileReadNoSuchFileError { return }
            log.error("Locked session import error: \(importError.domain, privacy: .public) \(importError.code)")
            document.error = T("Could not read the lock-screen capture: \(error.localizedDescription)", "读取锁屏拍摄原片失败：\(error.localizedDescription)", "讀取鎖屏拍攝原片失敗：\(error.localizedDescription)")
        }
    }

    /// Writes lock-screen captures to the system album. The extension stages
    /// originals while the phone is locked; PhotoKit needs an unlocked device and
    /// the app's add-only authorization, so the print is rendered here.
    private func saveToPhotoLibrary(_ photos: [MobilePhoto]) async {
        guard !photos.isEmpty else { return }
        let log = Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
        for photo in photos {
            // Same gate the import uses: a backgrounding app cannot render.
            guard document.active, !document.isInteractionLocked, !document.delivering else {
                pendingPhotoLibrarySaves.insert(photo.id)
                continue
            }
            do {
                try await document.saveCameraPhotoToPhotos(photo)
                log.notice("Lock-screen capture saved to Photos")
            } catch let error where error is CancellationError || error is CameraSaveDeferred {
                // Backgrounded mid-render; retry on the next activation.
                pendingPhotoLibrarySaves.insert(photo.id)
            } catch {
                log.error("Photos save failed: \((error as NSError).code)")
                document.markCameraPhotosFailure(photo.id)
                document.error = T("The lock-screen capture could not be saved to Photos: \(error.localizedDescription)", "锁屏拍摄的照片未能存入系统相册：\(error.localizedDescription)", "鎖屏拍攝的照片未能存入系統相簿：\(error.localizedDescription)")
            }
        }
    }

    private func flushPhotoLibrarySaves() async {
        guard !pendingPhotoLibrarySaves.isEmpty else { return }
        // Drop anything deleted from the library while the save was pending.
        let pending = document.photos.filter { pendingPhotoLibrarySaves.contains($0.id) }
        pendingPhotoLibrarySaves.removeAll()
        await saveToPhotoLibrary(pending)
    }

    private func prepareLaunch() async {
#if DEBUG
#if SILVERPHASE_FILM_DAMAGE_LAB
        if ProcessInfo.processInfo.arguments.contains("--film-damage-regression") {
            await MobileFilmDamageChecks.run()
            return
        }
#endif
        if ProcessInfo.processInfo.arguments.contains("--gallery-native-comparison") {
            await document.runGalleryNativeComparison()
        } else if ProcessInfo.processInfo.arguments.contains("--gallery-jpeg-comparison") {
            await document.runGalleryJPEGComparison()
        } else if ProcessInfo.processInfo.arguments.contains("--neutral-close-regression") {
            MobileLibraryChecks.neutralPickerLifecycle()
        } else if ProcessInfo.processInfo.arguments.contains("--compact-editor-ui-regression") {
            MobileSmokeChecks.prepareCompactPhoneUI(document)
        } else if ProcessInfo.processInfo.arguments.contains("--thumbnail-cancellation-regression") {
            await MobileLibraryChecks.thumbnailCancellation()
        } else if ProcessInfo.processInfo.arguments.contains("--library-regression") {
            MobileLibraryChecks.run()
            await MobileLibraryChecks.exportBatch()
        } else if ProcessInfo.processInfo.arguments.contains("--library-ui-regression") {
            MobileLibraryChecks.prepareUI(document)
        } else if ProcessInfo.processInfo.arguments.contains("--ipad-chrome-regression") {
            MobileSmokeChecks.prepareIPadChromeUI(document)
        } else if ProcessInfo.processInfo.arguments.contains("--clipboard-ui-regression") {
            MobileSmokeChecks.prepareClipboardUI(document)
        } else if ProcessInfo.processInfo.arguments.contains("--clipboard-regression") {
            MobileSmokeChecks.clipboardRegression()
        } else if ProcessInfo.processInfo.arguments.contains("--interaction-ui-regression") {
            UIApplication.shared.isIdleTimerDisabled = true
            document.importFiles([URL.documentsDirectory.appendingPathComponent("DeviceAuditInput.ARW")])
        } else if ProcessInfo.processInfo.arguments.contains("--device-audit") {
            await MobileDeviceAudit.run(document: document)
        } else if ProcessInfo.processInfo.arguments.contains("--clear-flat-import-regression") {
            let report = URL.documentsDirectory.appendingPathComponent("flat-import-report.json")
            do {
                if FileManager.default.fileExists(atPath: report.path) { try FileManager.default.removeItem(at: report) }
            } catch { document.error = error.localizedDescription }
        } else if ProcessInfo.processInfo.arguments.contains("--locked-camera-regression") {
            await MobileLockedCameraChecks.run()
        } else if ProcessInfo.processInfo.arguments.contains("--camera-location-regression") {
            await MobileCameraLocationChecks.run()
        } else if ProcessInfo.processInfo.arguments.contains("--camera-exposure-regression") {
            MobileCameraExposureProbe.runChecks()
        } else if ProcessInfo.processInfo.arguments.contains("--camera-save-recovery-regression") {
            await MobileCameraLookChecks.runCameraSaveRecovery()
        } else if ProcessInfo.processInfo.arguments.contains("--capture-brightness-regression") {
            await MobileCameraLookChecks.runCaptureBrightness()
        } else if ProcessInfo.processInfo.arguments.contains("--camera-look-regression") {
            await MobileCameraLookChecks.run()
        } else if ProcessInfo.processInfo.arguments.contains("--material-artwork-cache-regression") {
            await MobileSmokeChecks.materialArtworkCacheRegression()
        } else if ProcessInfo.processInfo.arguments.contains("--flat-import-regression") {
            await MobileSmokeChecks.flatImportRegression()
        } else if ProcessInfo.processInfo.arguments.contains("--raw-import-regression") {
            await MobileSmokeChecks.rawImportRegression()
        } else if ProcessInfo.processInfo.arguments.contains("--grading-regression") || ProcessInfo.processInfo.arguments.contains("--smoke-test") || ProcessInfo.processInfo.arguments.contains("--cinestill-regression") || ProcessInfo.processInfo.arguments.contains("--camera-prep-regression") {
            do { document.importFiles([try await MobileSmokeChecks.run()]) }
            catch { document.error = error.localizedDescription }
        }
#endif
    }

}

enum MobileStage: String, CaseIterable, Identifiable {
    case camera = "拍摄", film = "胶片", print = "彩色放大", grading = "调色", filmEdge = "片边", geometry = "构图"

    /// The stage's name, for the toolbar and for the clipboard's group headers.
    ///
    /// The `rawValue` is left as it was: it is an identifier that has been in
    /// the tree since the first build, and two places compare stages by it.
    /// What the interface draws comes from here, so translating a stage does
    /// not silently rename it in anything that compares strings.
    @MainActor var title: String { title(in: MobileLocalization.shared.resolved) }

    func title(in language: MobileLanguage) -> String {
        switch self {
        case .camera: T("Capture", "拍摄", "拍攝", in: language)
        case .film: T("Film", "胶片", "膠片", in: language)
        case .print: T("Darkroom", "暗房", "暗房", in: language)
        case .geometry: T("Crop", "构图", "構圖", in: language)
        case .grading: T("Grading", "调色", "調色", in: language)
        case .filmEdge: T("Film Appearance", "胶片外观", "膠片外觀", in: language)
        }
    }

    /// The same stage in the width a seven-segment control has. Only the two
    /// long names differ.
    @MainActor var shortTitle: String { shortTitle(in: MobileLocalization.shared.resolved) }

    func shortTitle(in language: MobileLanguage) -> String {
        switch self {
        case .filmEdge: T("Appearance", "外观", "外觀", in: language)
        case .print: T("Darkroom", "暗房", "暗房", in: language)
        default: title(in: language)
        }
    }

    var id: String {
        switch self {
        case .camera: "camera"
        case .film: "film"
        case .print: "print"
        case .geometry: "geometry"
        case .grading: "grading"
        case .filmEdge: "filmEdge"
        }
    }
    var symbol: String {
        switch self {
        case .camera: "camera"
        case .film: "film"
        case .print: "flask"
        case .geometry: "crop"
        case .grading: "slider.horizontal.3"
        case .filmEdge: "photo.artframe"
        }
    }
}

struct MobileEditor: View {
    @Bindable var document: MobileDocument
    var batchIDs: [UUID]? = nil
    var returnToLibrary: (@MainActor @Sendable () -> Void)? = nil
    @State private var batchCopyRequest: MobileSettingsCopyRequest?
    private var showsPhotoStrip: Bool { returnToLibrary == nil || batchIDs != nil }
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var minimumRating = 0
    @State private var flagFilter = "all"
    @State private var overlays = MobileOverlays()
    @State private var stage = MobileStage.camera
    @State private var inspector = true
    @State private var materials = false
    @State private var importing = false
    @State private var pickingPhotos = false
    @State private var exporting = false
    @State private var format = MobileExportFormat.jpeg
    @State private var dockFraction = 0.42
    @State private var systemBarFrame: CGRect?
    @State private var panelDragStart: Double?
    @GestureState private var panelDragging = false
    @State private var phoneHingeClosed: Bool?

    @State private var phoneWindowSize = CGSize.zero
    private var compactPhoneEditor: Bool {
        if ordinaryPhone { return true }
        return systemProcessToolbar && phoneHingeClosed == false && phoneWindowSize.height > phoneWindowSize.width
    }

    private var verticalSystemBar: Bool {
        guard systemProcessToolbar, let frame = systemBarFrame else { return false }
        return frame.height > frame.width
    }

    private var ordinaryPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && phoneHingeClosed == nil
    }

    private var usesIPadToolbar: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var darkroomPaperUnavailable: Bool {
        stage == .print && !document.darkroomRoute.usesPaper
    }

    // Wide layouts may restore their existing strip when Optical Print
    // returns. The compact picker is an explicit modal panel, never reopened.
    private var showsMaterialBrowser: Bool { materials && !darkroomPaperUnavailable }

    private var systemProcessToolbar: Bool {
        if #available(iOS 27.1, *) { UIDevice.current.userInterfaceIdiom == .phone && phoneHingeClosed != nil }
        else { false }
    }
    var body: some View {
        NavigationStack {
            GeometryReader { chrome in
            Group {
            if compactPhoneEditor { compactWorkspace }
            else {
            ProcessNavigation(document: document, stage: $stage, inspector: $inspector,
                              materials: $materials, exporting: $exporting, enabled: systemProcessToolbar) {
            GeometryReader { geometry in
                let sideFrame = verticalSystemBar ? systemBarFrame?.offsetBy(dx: -geometry.frame(in: .global).minX, dy: -geometry.frame(in: .global).minY) : nil
                let alignsToSideTabs = phoneHingeClosed == false && phoneWindowSize.width > phoneWindowSize.height
                let panelBottom = alignsToSideTabs ? sideFrame.map { min($0.maxY, geometry.size.height + geometry.safeAreaInsets.bottom) } : nil
                let plan = WorkspaceLayout(size: geometry.size, safe: EdgeInsets(),
                                           exclusions: workspaceExclusions(geometry),
                                           showsMedia: showsMaterialBrowser || (showsPhotoStrip && !document.photos.isEmpty),
                                           systemBars: systemProcessToolbar || usesIPadToolbar,
                                           systemBarFrame: sideFrame, panelBottom: panelBottom,
                                           showInspector: inspector && document.current != nil,
                                           materialBrowser: showsMaterialBrowser, dockFraction: dockFraction)
                let showsPanel = inspector && document.current != nil
                let fit = plan.imageInsets(showInspector: showsPanel)
                let bleed = geometry.safeAreaInsets
                // Fit reserves controls; pixel zoom uses the full screen.
                let canvasFit = EdgeInsets(top: fit.top + bleed.top, leading: fit.leading + bleed.leading,
                                           bottom: fit.bottom + bleed.bottom, trailing: fit.trailing + bleed.trailing)
                ZStack(alignment: .topLeading) {
                    if stage == .geometry, let source = document.cropSourceImage, let photo = document.current {
                        MobileCropCanvas(image: source, geometry: photo.geometry.value, sourceSize: document.geometrySourceSize,
                                         insets: canvasFit, commit: document.setGeometry)
                            .id(document.selection)
                            .ignoresSafeArea(.container, edges: .all)
                    } else {
                    PhotoCanvas(canvas: document.canvasState, image: document.neutralPreview ?? document.image,
                                originalImage: document.original,
                                fitInsets: canvasFit,
                                prefersDuoFill: systemProcessToolbar,
                                detail: document.pickingNeutral ? nil : (document.showOriginal ? document.originalDetailTile : document.detailTile),
                                onViewport: document.requestDetail,
                                onOriginalViewport: document.requestOriginalDetail,
                                nativeSize: document.nativeOutputSize,
                                zoomRequest: document.canvasZoomRequest, wantsNative: document.canvasWantsNative,
                                comparison: document.showOriginal, onCompare: document.compareCanvas,
                                development: document.development, developmentRunning: document.developmentRunning,
                                onPrintNegative: document.printNegative, onDevelopmentFinished: document.finishDevelopment,
                                onNeutral: document.pickingNeutral ? { document.pickNeutral($0) } : nil)
                        .id(document.selection)
                            .ignoresSafeArea(.container, edges: .all)
                    }
                    if document.current == nil {
                        emptyEditor.frame(width: geometry.size.width, height: geometry.size.height)
                    }
                    if !systemProcessToolbar && !usesIPadToolbar {
                    editorBar(twoRows: plan.usesTwoNavigationRows, sideStages: systemProcessToolbar)
                        .padding(.leading, plan.navigationContent.minX)
                        .padding(.trailing, geometry.size.width - plan.navigationContent.maxX)
                        .frame(width: plan.navigation.width, height: plan.navigation.height)
                        .modifier(ChromeSurface(topBar: true))
                        .position(x: plan.navigation.midX, y: plan.navigation.midY)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("editor.primary-navigation")
                    }
                    if showsPanel {
                        processPanel(side: plan.usesSidebar)
                            .frame(width: plan.inspector.width, height: plan.inspector.height)
                            .modifier(ChromeSurface())
                            .auditEditorBounds("panel.inspector")
                            .position(x: plan.inspector.midX, y: plan.inspector.midY)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("editor.parameters")
                            .transition(.move(edge: plan.usesSidebar ? .trailing : .bottom).combined(with: .opacity))
                    }
                    if plan.media.height > 0 {
                        Group {
                            if showsMaterialBrowser {
                                MaterialChooser(document: document, startsWithPaper: stage == .print)
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("editor.material-browser")
                            }
                            else { filmstrip }
                        }
                        .frame(width: plan.media.width, height: plan.media.height)
                        .modifier(ChromeSurface())
                        .auditEditorBounds("panel.browser")
                        .position(x: plan.media.midX, y: plan.media.midY)
                    }
                    if usesIPadToolbar, document.current != nil {
                        let infoLeft = plan.photoInsets.leading + EditorDesign.contentInset
                        let infoWidth = max(1, geometry.size.width - plan.imageInsets(showInspector: showsPanel).trailing - EditorDesign.contentInset - infoLeft)
                        canvasStatus
                        .frame(width: infoWidth, alignment: .leading)
                        .position(x: infoLeft + infoWidth / 2,
                                  y: plan.navigation.maxY + EditorDesign.canvasInfoInset)
                        .accessibilityElement(children: .combine).accessibilityIdentifier("editor.photo-info")
                        .allowsHitTesting(false)
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: inspector)
                .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: showsMaterialBrowser)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: stage)
                .modifier(WorkspaceGlassGroup())
            }
            .auditEditorBounds("viewport")
            .auditEditorBounds("safeViewport")
            .background(MobileStyle.canvas.ignoresSafeArea())
            }
            .modifier(ProcessToolbar(stage: stage, document: document, inspector: $inspector,
                                     materials: $materials, exporting: $exporting,
                                     importing: $importing, pickingPhotos: $pickingPhotos, enabled: systemProcessToolbar))
            }
            }
            .frame(width: chrome.size.width, height: chrome.size.height)
            .overlay(alignment: .topLeading) {
                if UIDevice.current.userInterfaceIdiom == .phone, document.current != nil {
                    canvasStatus.padding(.leading, EditorDesign.contentInset).padding(.top, EditorDesign.gutter)
                        .accessibilityElement(children: .combine).accessibilityIdentifier("editor.photo-info")
                        .allowsHitTesting(false)
                }
            }
            }
            .background {
                if UIDevice.current.userInterfaceIdiom == .phone {
                    ProcessBarGeometryProbe(update: { frame in
                        systemBarFrame = frame
                    }, windowSizeChanged: { size in
                        phoneWindowSize = size
                    }, hingeChanged: { closed in
                        phoneHingeClosed = closed
                    })
                    .allowsHitTesting(false)
                }
            }
            .environment(\.returnToLibrary, returnToLibrary)
            .sheet(item: $batchCopyRequest) { request in
                MobileCopySettingsSheet(document: document, request: request, applyIDs: Set(batchIDs ?? []))
            }
            .environment(overlays)
            .overlay { ChoiceOverlay(overlays: overlays) }
            .sheet(isPresented: $pickingPhotos) {
                LibraryPhotoPicker(isPresented: $pickingPhotos,
                                   onStart: { document.beginPhotoImport(total: $0) },
                                   onProgress: { document.photoImportProgress(index: $0, total: $1, name: $2) }) { files, skipped, errors in
                    Task {
                        if !files.isEmpty {
                            let names = Dictionary(uniqueKeysWithValues: files.map { ($0.url, $0.name) })
                            await document.importFiles(files.map(\.url), displayNames: names, removeSourcesAfterImport: true, continuingPhotoSelection: true).value
                        } else { document.finishPhotoImportWithoutFiles() }
                        if skipped > 0 { document.postNotification(T("Skipped \(skipped) unsupported or unreadable photos", "已跳过 \(skipped) 张不支持或无法读取的照片", "已跳過 \(skipped) 張不支援或無法讀取的照片"), style: .warning) }
                        if !errors.isEmpty { document.error = errors.joined(separator: "\n") }
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .rawImage], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): document.importFiles(urls)
                case .failure(let error): document.error = error.localizedDescription
                }
            }
            .sheet(isPresented: Binding(get: { document.exported != nil }, set: { if !$0 { document.clearExport() } })) {
                if let url = document.exported { ActivitySheet(urls: document.exportedFiles.isEmpty ? [url] : document.exportedFiles) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in document.schedule() }
            .onChange(of: document.preferences.values) { old, _ in document.settingsDidChange(from: old) }
            .onChange(of: stage) { _, stage in document.cropEditing = stage == .geometry }
            .onChange(of: document.selection) { _, id in if id == nil { returnToLibrary?() } }
            .onAppear {
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--show-grading") { inspector = true; stage = .grading }
                if ProcessInfo.processInfo.arguments.contains("--show-parameters") { inspector = true }
                if ProcessInfo.processInfo.arguments.contains("--show-materials") { materials = true; inspector = true; stage = .film }
#endif
            }
        }
        .onChange(of: document.isInteractionLocked) { _, locked in
            if locked {
                overlays.choice = nil
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .disabled(document.isInteractionLocked)
        .accessibilityHidden(document.isInteractionLocked)
        .allowsHitTesting(!document.isInteractionLocked)
        .overlay {
            MobileNotificationCenter(notification: document.currentNotification,
                                     excludedFrame: verticalSystemBar ? systemBarFrame : nil,
                                     isCovered: document.exported != nil || pickingPhotos || importing,
                                     dismiss: document.dismissNotification)
        }
    }

    private var canvasStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let photo = document.current {
                Text(photo.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    if photo.sourceMegapixels > 0 {
                        let size = document.geometrySourceSize
                        Text("\(Int(size.width.rounded())) × \(Int(size.height.rounded())) px")
                            .monospacedDigit()
                            .fixedSize()
                    }
                    Text(canvasStatusText)
                        .foregroundStyle(document.busy ? MobileStyle.accent : .white.opacity(0.75))
                }
                .lineLimit(1)
            }
        }
        .font(EditorDesign.caption)
        .foregroundStyle(.white.opacity(0.75))
        .padding(.trailing, EditorDesign.contentInset)
    }
    private var canvasStatusText: String {
        if document.busy { return T("Processing…", "处理中…", "處理中…") }
        if document.showOriginal && document.originalDetailBusy { return T("Loading original detail…", "载入原图细节…", "載入原圖細節…") }
        if document.showOriginal && document.originalDetailTile?.nativeSize != nil { return T("Original · native pixels", "原图 · 原始像素", "原圖 · 原始像素") }
        if document.development != nil { return document.developmentRunning ? T("Developing…", "显影中…", "顯影中…") : T("Tap the photo to make a print", "轻点照片开始印相", "輕點照片開始印相") }
        if document.detailBusy { return T("Loading detail…", "载入细节…", "載入細節…") }
        if !document.previewStatus.isEmpty { return document.previewStatus }
        if let tile = document.detailTile, !document.showOriginal, !document.pickingNeutral {
            return tile.nativeSize != nil ? T("Native pixels", "原始像素", "原始像素") : T("Detail preview", "细节预览", "細節預覽")
        }
        return document.image != nil ? T("Fit-to-window preview", "适屏预览", "適屏預覽") : T("Waiting for a photo", "等待照片", "等待照片")
    }

    private var compactWorkspace: some View {
        GeometryReader { geometry in
            let photos = showsPhotoStrip && document.photos.count > 1
            let plan = CompactPhoneLayout(size: geometry.size, fraction: dockFraction, showsPhotos: photos)
            let fit = plan.imageInsets(size: geometry.size, showInspector: inspector && document.current != nil)
            let bleed = geometry.safeAreaInsets
            let canvasFit = EdgeInsets(top: fit.top + bleed.top, leading: fit.leading + bleed.leading,
                                       bottom: fit.bottom + bleed.bottom, trailing: fit.trailing + bleed.trailing)
            ZStack(alignment: .topLeading) {
                if stage == .geometry, let source = document.cropSourceImage, let photo = document.current {
                    MobileCropCanvas(image: source, geometry: photo.geometry.value, sourceSize: document.geometrySourceSize,
                                     insets: EdgeInsets(), commit: document.setGeometry).id(document.selection)
                        .ignoresSafeArea(.container, edges: [.top, .bottom])
                } else {
                    PhotoCanvas(canvas: document.canvasState,
                                image: document.neutralPreview ?? document.image,
                                originalImage: document.original,
                                fitInsets: canvasFit,
                                prefersDuoFill: systemProcessToolbar,
                                detail: document.pickingNeutral ? nil : (document.showOriginal ? document.originalDetailTile : document.detailTile),
                                onViewport: document.requestDetail, onOriginalViewport: document.requestOriginalDetail,
                                nativeSize: document.nativeOutputSize,
                                zoomRequest: document.canvasZoomRequest, wantsNative: document.canvasWantsNative,
                                comparison: document.showOriginal, onCompare: document.compareCanvas,
                                development: document.development, developmentRunning: document.developmentRunning,
                                onPrintNegative: document.printNegative, onDevelopmentFinished: document.finishDevelopment,
                                onNeutral: document.pickingNeutral ? { document.pickNeutral($0) } : nil)
                        .id(document.selection)
                        .ignoresSafeArea(.container, edges: .all)
                }
                if document.current == nil { emptyEditor.frame(maxWidth: .infinity, maxHeight: .infinity) }
                if inspector, document.current != nil {
                    processPanel(side: false, heightBasis: geometry.size.height)
                        .frame(width: plan.inspector.width, height: plan.inspector.height)
                        .modifier(ChromeSurface(radius: 24))
                        .position(x: plan.inspector.midX, y: plan.inspector.midY)
                        .accessibilityElement(children: .contain).accessibilityIdentifier("editor.parameters")
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if photos {
                    filmstrip.frame(width: plan.media.width, height: plan.media.height).modifier(ChromeSurface())
                        .position(x: plan.media.midX, y: plan.media.midY)
                }
                CompactProcessTabs(stage: stage, enabled: document.current != nil && !document.isInteractionLocked && !document.delivering) { item in
                    document.endParameterInteraction()
                    stage = item; inspector = true; exporting = false
                    // This layout can show materials OR controls. Open Darkroom on its method, not paper stocks.
                    materials = !ordinaryPhone && item == .film
                }
                .frame(width: plan.tabs.width, height: plan.tabs.height)
                .position(x: plan.tabs.midX, y: plan.tabs.midY)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: inspector)
            .background(MobileStyle.canvas.ignoresSafeArea())
        }
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if let returnToLibrary {
                    Button(T("Back", "返回", "返回"), systemImage: "chevron.left") { returnToLibrary() }.accessibilityIdentifier("editor.library")
                }
            }.compactHorizontalAxis()
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(T("Export", "导出", "匯出"), systemImage: "square.and.arrow.up") {
                    exporting = true; inspector = true; materials = false
                }.disabled(document.current == nil || document.isInteractionLocked || document.delivering).accessibilityIdentifier("editor.export")
                NativeEditorMenu(document: document, inspector: $inspector, materials: $materials,
                                 exporting: $exporting,
                                 importing: $importing, pickingPhotos: $pickingPhotos)
            }.compactHorizontalAxis()
        }
    }

    private func editorBar(twoRows: Bool, sideStages: Bool) -> some View {
        Group {
            if sideStages {
                HStack(spacing: 0) { fileActions; Spacer(minLength: 8); viewActions }.frame(height: 44)
            } else if twoRows {
                VStack(spacing: 4) {
                    HStack(spacing: 0) {
                        fileActions
                        Spacer(minLength: 4)
                        viewActions
                    }.frame(height: 44)
                    ScrollView(.horizontal, showsIndicators: false) { stageNavigation(expands: false) }.frame(height: 44).clipped()
                }
            } else {
                HStack(spacing: 4) {
                    fileActions
                    Rectangle().fill(MobileStyle.rule).frame(width: 1, height: 20)
                    stageNavigation(expands: false)
                    Spacer(minLength: 0)
                    viewActions
                }
            }
        }.padding(.horizontal, 8)
    }
    private var fileActions: some View {
        HStack(spacing: 0) {
            if let returnToLibrary {
                ChromeButton(title: T("Back", "返回", "返回"), symbol: "chevron.left") { returnToLibrary() }.accessibilityIdentifier("editor.library")
            }
            if returnToLibrary == nil {
                ChromeButton(title: T("Open Photo", "打开照片", "開啟照片"), symbol: "plus") { openImport() }.accessibilityIdentifier("import.menu")
                    .contextMenu {
                        Button(T("Reset This Photo", "重置当前照片", "重設目前照片"), systemImage: "arrow.counterclockwise") { document.reset() }.disabled(document.current == nil)
                    }
            }
            ChromeButton(title: T("Undo", "撤销", "還原"), symbol: "arrow.uturn.backward", enabled: document.canUndo) { document.undo() }.accessibilityIdentifier("editor.undo")
            ChromeButton(title: T("Redo", "重做", "重做"), symbol: "arrow.uturn.forward", enabled: document.canRedo) { document.redo() }.accessibilityIdentifier("editor.redo")
        }.auditEditorBounds("top.leading-actions")
    }
    private var viewActions: some View {
        HStack(spacing: 0) {
            ChromeButton(title: T("Compare Original", "原图对比", "原圖對比"), symbol: "rectangle.lefthalf.filled", selected: document.showOriginal, enabled: document.image != nil) { document.showOriginal.toggle() }
                .contextMenu {
                    Button(T("Zoom to Fit", "适合窗口", "適合視窗")) { document.zoomToFit() }.disabled(document.cropEditing)
                    Button(T("1:1 native pixels", "1:1 原始像素", "1:1 原始像素")) { document.zoomToNative() }.disabled(document.cropEditing)
                }
            ChromeButton(title: T("Export", "导出", "匯出"), symbol: "square.and.arrow.up", selected: exporting, enabled: document.image != nil && !document.delivering) {
                exporting.toggle(); inspector = true; materials = false
            }
            NativeEditorMenu(document: document, inspector: $inspector, materials: $materials,
                             exporting: $exporting,
                             importing: $importing, pickingPhotos: $pickingPhotos)
                .labelStyle(.iconOnly).frame(width: EditorDesign.hitSize, height: EditorDesign.hitSize)
        }.auditEditorBounds("top.trailing-actions")
    }
    private func stageNavigation(expands: Bool, vertical: Bool = false) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(MobileStage.allCases) { item in
                Button {
                    stage = item; inspector = true; exporting = false
                    materials = document.current != nil && (item == .film || item == .print)
                } label: {
                    ToolbarGlyph(symbol: item.symbol)
                        .foregroundStyle(document.current != nil && stage == item && inspector && !exporting ? MobileStyle.accent : .white.opacity(0.75))
                        .frame(minWidth: 44, maxWidth: expands ? .infinity : nil, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(document.current == nil || document.delivering)
                .accessibilityLabel(item.title).accessibilityIdentifier("stage." + item.id)
                .contextMenu {
                    Button(T("Open ", "打开", "開啟") + item.title, systemImage: item.symbol) {
                        stage = item; inspector = true; exporting = false
                        materials = item == .film || item == .print
                    }
                }
            }
        }
    }
    private func openImport() {
        overlays.choice = MobileChoice(title: T("Import Photos", "导入照片", "導入照片"), options: [
            MobileOption(id: "photos", title: T("Import from Photos", "从照片导入", "從照片導入"), symbol: "photo.on.rectangle", accessibilityID: "import.photos"),
            MobileOption(id: "files", title: T("Import from Files", "从文件导入", "從檔案導入"), symbol: "folder", accessibilityID: "import.files")
        ]) { id in if id == "photos" { pickingPhotos = true } else { importing = true } }
    }
    private var emptyEditor: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 27, weight: .light)).foregroundStyle(.secondary)
            Text(T("Open a photo to start editing", "打开照片开始编辑", "開啟照片開始編輯")).font(EditorDesign.panelTitle)
            Text(T("Film · Development · Print", "胶片 · 显影 · 印相", "膠片 · 顯影 · 印相")).font(EditorDesign.caption).foregroundStyle(.secondary)
            SmallAction(title: T("Open Photo", "打开照片", "開啟照片"), symbol: "plus", prominent: true) { pickingPhotos = true }.frame(width: 144)
        }
    }
    private var processPanelTitle: String {
        if exporting { return T("Export Photos", "导出成片", "匯出成片") }
        if compactPhoneEditor && showsMaterialBrowser {
            return ordinaryPhone ? (stage == .print ? T("Choose Paper", "选择相纸", "選擇相紙") : T("Choose Film", "选择胶片", "選擇膠片")) : T("Film & Paper", "胶片与相纸", "膠片與相紙")
        }
        return stage.title
    }
    private func panelResizeGesture(heightBasis: CGFloat?) -> some Gesture {
        DragGesture(coordinateSpace: .global)
            .updating($panelDragging) { _, state, _ in state = true }
            .onChanged { value in
                if let heightBasis {
                    if panelDragStart == nil { panelDragStart = dockFraction }
                    dockFraction = min(0.72, max(0.25, (panelDragStart ?? dockFraction) - value.translation.height / max(1, heightBasis)))
                } else {
                    dockFraction = min(0.65, max(0.25, dockFraction - value.translation.height / 5000))
                }
            }
            .onEnded { _ in panelDragStart = nil }
    }
    private func processPanel(side: Bool, heightBasis: CGFloat? = nil) -> some View {
        VStack(spacing: 0) {
            if !side {
                Capsule().fill(Color.white.opacity(0.25)).frame(width: 28, height: 3)
                    .padding(.top, heightBasis == nil ? 6 : 0).padding(.bottom, heightBasis == nil ? 2 : 0)
                    .frame(maxWidth: .infinity).frame(height: heightBasis == nil ? nil : 14).contentShape(Rectangle())
                    .accessibilityIdentifier("editor.panel-resize")
                    .gesture(panelResizeGesture(heightBasis: heightBasis))
            }
            HStack(spacing: EditorDesign.unit) {
                HStack(spacing: EditorDesign.unit * 2) {
                    Text(processPanelTitle)
                        .font(EditorDesign.panelTitle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                        .layoutPriority(1)
                        .accessibilityIdentifier("inspector.title")
                    if !exporting && !ordinaryPhone {
                        Text(document.value("film_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0)?.name.replacingOccurrences(of: "Kodak ", with: "") } ?? "")
                            .font(EditorDesign.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: EditorDesign.panelHeader)
                .contentShape(Rectangle())
                .gesture(panelResizeGesture(heightBasis: heightBasis), including: side ? .none : .all)
                if let batchIDs, batchIDs.count > 1, !exporting, !(ordinaryPhone && showsMaterialBrowser) {
                    Button {
                        document.endParameterInteraction()
                        if let photo = document.current { batchCopyRequest = MobileSettingsCopyRequest(source: photo, items: document.copyItems) }
                    } label: { Image(systemName: "rectangle.stack.badge.plus") }
                    .frame(width: 44, height: 44).accessibilityLabel(T("Apply edits to \(batchIDs.count) photos in this batch", "应用编辑项到本批 \(batchIDs.count) 张", "應用編輯項到本批 \(batchIDs.count) 張"))
                    .accessibilityIdentifier("editor.apply-batch")
                }
                if compactPhoneEditor && !ordinaryPhone && !exporting && !darkroomPaperUnavailable && (stage == .film || stage == .print) {
                    ChromeButton(title: materials ? T("View process parameters", "查看工艺参数", "查看工藝參數") : T("Choose film and paper", "选择胶片与相纸", "選擇膠片與相紙"),
                                 symbol: materials ? "slider.horizontal.3" : "rectangle.stack") {
                        materials.toggle()
                    }.accessibilityIdentifier("editor.material-toggle")
                }
                if ordinaryPhone && showsMaterialBrowser && !exporting {
                    Button(T("Done", "完成", "完成")) { materials = false }
                        .font(EditorDesign.parameter).tint(MobileStyle.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("editor.material-done")
                }
                if !exporting && !(ordinaryPhone && showsMaterialBrowser) {
                    Menu {
                        if stage == .camera {
                            let legacyEV = document.current?.recipe["exposure_compensation_ev"]?.doubleValue ?? 0
                            let hasExposure = legacyEV != 0 || (document.current?.recipe["basic_exposure_ev"]?.doubleValue ?? 0) != 0
                            Button(T("Reset Exposure", "重置曝光", "重設曝光")) {
                                document.resetKeys(["basic_exposure_ev", "exposure_compensation_ev"])
                            }.disabled(!hasExposure)
                            if legacyEV != 0 {
                                Button(T("Clear Film Exposure Offset", "清除胶片曝光补偿", "清除膠片曝光補償")) {
                                    document.resetKeys(["exposure_compensation_ev"])
                                }
                            }
                            Button(T("Turn Off Metering and Set 0 EV", "关闭测光并归零", "關閉測光並歸零")) {
                                document.clearMeteringAndExposure()
                            }
                            .disabled(document.current == nil || (document.value("_meter")?.stringValue == EditorMeter.manual && !hasExposure))
                        }
                        if stage == .film, document.current?.recipe[MobileSimulationSize.key] != nil {
                            Button(T("Restore Original Simulation Size", "恢复原始模拟尺寸", "恢復原始模擬尺寸"),
                                   systemImage: "arrow.counterclockwise") {
                                document.endParameterInteraction()
                                document.resetKeys([MobileSimulationSize.key])
                            }
                            .accessibilityIdentifier("editor.reset-simulation-size")
                        }
                        Button(T("Reset This Stage", "重置本工艺", "重設本工藝"), systemImage: "arrow.counterclockwise") {
                            document.resetStage(stage)
                        }
                    } label: {
                        ToolbarGlyph(symbol: "ellipsis")
                    }.tint(.primary).accessibilityLabel(T("Process actions", "工艺操作", "工藝操作"))
                }
                ChromeButton(title: T("Collapse panel", "收起面板", "收起面板"), symbol: "chevron.down") { inspector = false; exporting = false; materials = false }
                    .accessibilityIdentifier("editor.panel-collapse")
            }.padding(.leading, EditorDesign.contentInset).padding(.trailing, EditorDesign.unit).frame(height: EditorDesign.panelHeader)
            Rectangle().fill(MobileStyle.rule).frame(height: 1)
            if compactPhoneEditor && showsMaterialBrowser && !exporting {
                if ordinaryPhone && stage == .film {
                    let noColour = document.value("film_colour_active")?.boolValue == false
                    let selected = document.value("film_stock")?.stringValue.map(StockCatalog.canonicalID)
                    MobileFilmPickerGrid(stocks: StockCatalog.shared.filmsForPicker,
                                         selectedID: noColour ? nil : selected,
                                         cancel: { materials = false }, select: { document.setFilm($0) },
                                         identifier: "editor.film-picker",
                                         noFilmColourSelected: noColour,
                                         selectNoFilmColour: { document.setFilm(nil) },
                                         embeddedInEditor: true)
                        .disabled(document.current == nil || document.delivering || document.isInteractionLocked)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                } else {
                    MaterialChooser(document: document, startsWithPaper: stage == .print, vertical: ordinaryPhone,
                                    locksMaterialKind: ordinaryPhone, grid: ordinaryPhone && stage == .print)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("editor.material-browser")
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                }
            }
            else if exporting { ScrollView { exportPanel }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped() }
            else {
                ScrollView {
                    VStack(spacing: 0) {
                        if ordinaryPhone && (stage == .film || stage == .print) {
                            PhoneMaterialModule(document: document, paper: stage == .print) { materials = true }
                                .id(stage).padding(.top, 8).padding(.bottom, 4)
                        }
                        ProcessControls(document: document, stage: stage).id(document.selection)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, EditorDesign.contentInset).padding(.vertical, 8)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    .id(stage).transition(.opacity)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: darkroomPaperUnavailable) { _, unavailable in
                if unavailable && compactPhoneEditor { materials = false }
            }
            .onChange(of: panelDragging) { _, dragging in if !dragging { panelDragStart = nil } }
    }
    private var exportPanel: some View {
        MobileExportPanel(document: document, filteredIDs: filteredPhotos.map(\.id), fixedIDs: batchIDs ?? (returnToLibrary == nil ? nil : document.selection.map { [$0] }))
    }
    private var filteredPhotos: [MobilePhoto] {
        document.photos.filter { (batchIDs?.contains($0.id) ?? true) && $0.rating >= minimumRating && (flagFilter == "all" || $0.flag == flagFilter) }
    }
    private var filmstrip: some View {
        MobileFilmstrip(document: document, photos: filteredPhotos, allowsSelection: batchIDs == nil, minimumRating: $minimumRating, flagFilter: $flagFilter)
    }

}

@MainActor @Observable final class MobileCanvasState {
    var scale: CGFloat = 1
    var nativeMode = false
    var pixelScale: CGFloat?
    var offset = CGSize.zero
    private(set) var isCoasting = false
    @ObservationIgnored private var panLink: CADisplayLink?
    @ObservationIgnored private var dragOrigin: CGSize?
    private(set) var isDragging = false

    func reset(native: Bool = false) {
        stopPan()
        endDrag()
        scale = 1; nativeMode = native; pixelScale = nil; offset = .zero
    }

    func stopPan() {
        guard let panLink else { return }
        panLink.invalidate()
        self.panLink = nil
        isCoasting = false
    }

    func updateDrag(translation: CGSize, limits: CGSize) {
        if dragOrigin == nil {
            stopPan()
            dragOrigin = offset
            isDragging = true
        }
        guard let dragOrigin else { return }
        offset = MobilePhotoPan.dragOffset(origin: dragOrigin, translation: translation, limits: limits)
    }

    func endDrag() {
        dragOrigin = nil
        isDragging = false
    }

    func releaseDrag(translation: CGSize, velocity: CGSize, limits: CGSize, reduceMotion: Bool) {
        guard let dragOrigin else { return }
        let end = MobilePhotoPan.dragOffset(origin: dragOrigin, translation: translation, limits: limits)
        endDrag()
        finishPan(at: end, velocity: velocity, limits: limits, reduceMotion: reduceMotion)
    }

    func finishPan(at end: CGSize, velocity: CGSize, limits: CGSize, reduceMotion: Bool) {
        stopPan()
        offset = MobilePhotoPan.clamped(end, to: limits)
        guard !reduceMotion, velocity.width.isFinite, velocity.height.isFinite else { return }
        let coast = MobilePhotoPan.Coast(start: offset, velocity: velocity, limits: limits,
                                         rate: MobilePhotoPan.decelerationRate.rawValue)
        guard !coast.sample(0).finished else { return }
        let driver = PanFrameDriver(canvas: self, coast: coast)
        let link = CADisplayLink(target: driver, selector: #selector(PanFrameDriver.tick(_:)))
        panLink = link
        isCoasting = true
        link.add(to: .main, forMode: .common)
    }

    @MainActor private final class PanFrameDriver: NSObject {
        private weak var canvas: MobileCanvasState?
        private let coast: MobilePhotoPan.Coast
        private let start = CACurrentMediaTime()

        init(canvas: MobileCanvasState, coast: MobilePhotoPan.Coast) {
            self.canvas = canvas
            self.coast = coast
        }

        @objc func tick(_ link: CADisplayLink) {
            guard let canvas else { link.invalidate(); return }
            let frame = coast.sample(link.targetTimestamp - start)
            canvas.offset = frame.offset
            if frame.finished { canvas.stopPan() }
        }
    }
}

private enum PhotoCanvasDemand: Equatable {
    case processed(MobileViewport), original(MobileViewport)
}

struct PhotoCanvas: View {
    @Bindable var canvas: MobileCanvasState
    let image: CGImage?
    var originalImage: CGImage?
    var fitInsets = EdgeInsets()
    var prefersDuoFill = false
    var detail: MobileDetailTile?
    var onViewport: ((MobileViewport) -> Void)?
    var onOriginalViewport: ((MobileViewport) -> Void)?
    var nativeSize = CGSize.zero
    var zoomRequest = 0
    var wantsNative = false
    var comparison = false
    var onCompare: ((Bool) -> Void)?
    var development: MobileDevelopmentAssets?
    var developmentRunning = false
    var onPrintNegative: (() -> Void)?
    var onDevelopmentFinished: ((UUID?) -> Void)?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onNeutral: ((CGPoint) -> Void)? = nil
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var dragActive = false
    @State private var motionNativeSize: CGSize?
    @GestureState private var comparing = false
    private func canvasAccessibilityValue(pixelLongEdge: Double) -> String {
        let transform = "\(canvas.nativeMode ? "native" : "manual");\(canvas.scale);\(canvas.offset.width);\(canvas.offset.height)"
#if DEBUG
        if (ProcessInfo.processInfo.arguments.contains("--interaction-ui-regression") || ProcessInfo.processInfo.arguments.contains("--compact-editor-ui-regression")), let image {
            return transform + ";image:" + String(describing: ObjectIdentifier(image)) + String(format: ";pixels:%.2f", pixelLongEdge) + (canvas.isCoasting ? ";coasting" : ";settled")
        }
#endif
        return transform
    }
    var body: some View {
        GeometryReader { geometry in
            if let image {
                let windowFit = !canvas.nativeMode && canvas.pixelScale == nil && canvas.scale <= 1
                let viewportInsets = onNeutral != nil || windowFit ? fitInsets : EdgeInsets()
                let w = max(1, geometry.size.width - viewportInsets.leading - viewportInsets.trailing)
                let h = max(1, geometry.size.height - viewportInsets.top - viewportInsets.bottom)
                let reference = motionNativeSize ?? nativeSize
                let logicalSize = onNeutral == nil && reference.width > 0 && reference.height > 0 ? reference : CGSize(width: image.width, height: image.height)
                let displayedImage = comparison ? originalImage ?? image : image
                let factor = MobilePhotoFit.scale(image: logicalSize, available: CGSize(width: w, height: h),
                                                  duo: prefersDuoFill && onNeutral == nil && !windowFit)
                let iw = logicalSize.width * factor, ih = logicalSize.height * factor
                let nativeScale = CGFloat(MobilePreviewPolicy.nativeZoom(nativeLongEdge: Double(max(reference.width, reference.height)),
                    fitLongEdgePoints: Double(max(iw, ih)), displayScale: Double(displayScale)))
                // Native mode is a constraint, not an asynchronously copied
                // canvas.scale value. Swapping preview tiers must preserve 1:1.
                let currentScale = canvas.nativeMode ? nativeScale : canvas.pixelScale.map { $0 * nativeScale } ?? canvas.scale
                let baseScale = currentScale
                let totalScale = baseScale * magnification
                let viewportSize = CGSize(width: w, height: h)
                let fittedSize = CGSize(width: iw, height: ih)
                let restingLimits = MobilePhotoPan.limits(image: fittedSize, viewport: viewportSize, scale: baseScale)
                let liveLimits = MobilePhotoPan.limits(image: fittedSize, viewport: viewportSize, scale: totalScale)
                let offset = MobilePhotoPan.clamped(canvas.offset, to: liveLimits)
                let dx = offset.width, dy = offset.height
                // One position/scale for the editing surface across press, release,
                // and tile publication. Compare a differently shaped original
                // without stretching it or refitting the editing plane.
                // A higher-quality original tile must not resize the base
                // image during an active compare; its fit raster defines the
                // original plane consistently for every detail tier.
                let originalSize = CGSize(width: displayedImage.width, height: displayedImage.height)
                let plane = comparison
                    ? MobilePhotoFit.comparisonPlane(original: originalSize, in: fittedSize)
                    : fittedSize
                let displayed = CGRect(x: viewportInsets.leading + w / 2 + dx - plane.width * totalScale / 2,
                                       y: viewportInsets.top + h / 2 + dy - plane.height * totalScale / 2,
                                       width: plane.width * totalScale, height: plane.height * totalScale)
                // Hit-testing, render demand and placement share the same clip.
                let clip = windowFit && magnification == 1
                    ? CGRect(x: viewportInsets.leading, y: viewportInsets.top, width: w, height: h)
                    : CGRect(origin: .zero, size: geometry.size)
                let visible = MobileViewport.visibleRect(displayed: displayed, clip: clip)
                let requested = MobileViewport(rect: visible,
                    zoom: Double(totalScale), pixelLongEdge: Double(max(plane.width, plane.height) * totalScale * displayScale),
                    previewLongEdge: max(displayedImage.width, displayedImage.height),
                    pixelSize: CGSize(width: plane.width * totalScale * displayScale, height: plane.height * totalScale * displayScale))
                // As in the gallery, move the display immediately but only
                // ask the renderer for a new viewport once motion settles.
                let demand: PhotoCanvasDemand? = !dragActive && !canvas.isDragging && !canvas.isCoasting && magnification == 1
                    ? (comparison ? .original(requested) : .processed(requested)) : nil
                ZStack {
                    // Do not alpha-blend two independent resamplings.
                    Group {
                        if let detail, requested.isCovered(by: detail.rect), !windowFit {
                            Image(decorative: detail.image, scale: 1).resizable()
                                .frame(width: plane.width * detail.rect.width, height: plane.height * detail.rect.height)
                                .position(x: (w - plane.width) / 2 + plane.width * detail.rect.midX,
                                          y: (h - plane.height) / 2 + plane.height * detail.rect.midY)
                        } else {
                            Image(decorative: displayedImage, scale: 1).resizable()
                                .frame(width: plane.width, height: plane.height)
                                .position(x: w / 2, y: h / 2)
                        }
                    }
                    .frame(width: w, height: h)
                    .transaction { transaction in
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                    if let development, !comparison, onNeutral == nil {
                        MobileDevelopmentView(assets: development, running: developmentRunning) { onDevelopmentFinished?(development.id) }
                            .id(development.id).frame(width: iw, height: ih).allowsHitTesting(false)
                    }
                }
                    .frame(width: w, height: h).contentShape(Rectangle())
                    .scaleEffect(totalScale)
                    .offset(x: dx, y: dy)
                    .position(x: viewportInsets.leading + w / 2, y: viewportInsets.top + h / 2)
                    .gesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
                        .onChanged { _ in
                            if motionNativeSize == nil { motionNativeSize = reference }
                            canvas.stopPan(); canvas.endDrag()
                            if canvas.nativeMode { canvas.scale = baseScale; canvas.pixelScale = 1; canvas.nativeMode = false }
                        }
                        .onEnded { value in
                            if windowFit && onNeutral == nil {
                                let full = geometry.size
                                let fullFactor = MobilePhotoFit.scale(image: logicalSize, available: full, duo: prefersDuoFill)
                                let requestedFullScale = factor * value.magnification / max(1e-6, fullFactor)
                                // Transfer the same screen-point zoom to the
                                // full canvas, keeping the center where bounds allow.
                                guard requestedFullScale > 1 else {
                                    if !comparison && !comparing { motionNativeSize = nil }
                                    return
                                }
                                let fullFitted = CGSize(width: logicalSize.width * fullFactor, height: logicalSize.height * fullFactor)
                                let fullNative = CGFloat(MobilePreviewPolicy.nativeZoom(nativeLongEdge: Double(max(reference.width, reference.height)),
                                    fitLongEdgePoints: Double(max(fullFitted.width, fullFitted.height)), displayScale: Double(displayScale)))
                                canvas.scale = min(max(8, fullNative), requestedFullScale)
                                canvas.pixelScale = canvas.scale / fullNative
                                canvas.offset = MobilePhotoPan.clamped(
                                    CGSize(width: viewportInsets.leading + w / 2 - full.width / 2,
                                           height: viewportInsets.top + h / 2 - full.height / 2),
                                    to: MobilePhotoPan.limits(image: fullFitted, viewport: full, scale: canvas.scale))
                                canvas.nativeMode = false
                                if !comparison && !comparing { motionNativeSize = nil }
                                return
                            }
                            canvas.scale = min(max(8, nativeScale), max(min(1, nativeScale), baseScale * value.magnification))
                            canvas.pixelScale = canvas.scale / nativeScale; canvas.nativeMode = false
                            if canvas.scale <= 1 { canvas.offset = .zero; if nativeScale > 1 { canvas.pixelScale = nil } }
                            if !comparison && !comparing { motionNativeSize = nil }
                        })
                    .simultaneousGesture(DragGesture(coordinateSpace: .named("photoCanvas"))
                        .updating($dragActive) { _, state, _ in state = true }
                        .onChanged { value in
                            guard baseScale > 1, magnification == 1 else { return }
                            if motionNativeSize == nil { motionNativeSize = reference }
                            canvas.updateDrag(translation: value.translation, limits: restingLimits)
                        }
                        .onEnded { value in
                            canvas.releaseDrag(translation: value.translation, velocity: value.velocity,
                                               limits: restingLimits, reduceMotion: reduceMotion || comparing || magnification != 1)
                            if !canvas.isCoasting && !comparison { motionNativeSize = nil }
                        })
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.25, maximumDistance: 8)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .updating($comparing) { value, state, _ in
                            if case .second(true, _) = value { state = true }
                        })
                    .onChange(of: comparing) { _, held in
                        guard !held || onNeutral == nil else { return }
                        if held {
                            if motionNativeSize == nil { motionNativeSize = reference }
                            canvas.stopPan()
                        } else if !comparison && !canvas.isDragging && !canvas.isCoasting && magnification == 1 {
                            motionNativeSize = nil
                        }
                        onCompare?(held)
                    }
                    .onDisappear { canvas.stopPan(); canvas.endDrag(); onCompare?(false) }
                    .accessibilityAction(named: comparison ? T("End original comparison", "结束原图对比", "結束原圖對比") : T("View original", "查看原图", "查看原圖")) { onCompare?(!comparison) }
                    .accessibilityHint(T("Hold the canvas to see the original and release to return to the processed result; double-tap switches between fit and native pixels", "按住画布查看原图，松开恢复处理结果；双击切换适屏和原始像素", "按住畫布查看原圖，鬆開恢復處理結果；按兩下切換適屏和原始像素"))
                    .accessibilityIdentifier("editor.canvas")
                    .accessibilityValue(canvasAccessibilityValue(pixelLongEdge: requested.pixelLongEdge))
                    .accessibilityAction(named: T("Make Print", "开始印相", "開始印相")) { onPrintNegative?() }
                    .simultaneousGesture(SpatialTapGesture(count: 2, coordinateSpace: .named("photoCanvas"))
                        .exclusively(before: SpatialTapGesture(count: 1, coordinateSpace: .named("photoCanvas")))
                        .onEnded { event in
                        if case .first = event { canvas.reset(native: windowFit); return }
                        guard case .second(let tap) = event else { return }
                        let point = tap.location
                        if development != nil, onNeutral == nil { onPrintNegative?(); return }
                        guard let onNeutral else { return }
                        guard displayed.contains(point) else { return }
                        onNeutral(CGPoint(x: (point.x - displayed.minX) / displayed.width,
                                          y: (point.y - displayed.minY) / displayed.height))
                    })
                    .onChange(of: onNeutral != nil) { _, _ in canvas.reset(); motionNativeSize = nil }
                    .onChange(of: magnification) { _, value in
                        if value == 1 && !comparison && !comparing && !canvas.isDragging && !canvas.isCoasting {
                            motionNativeSize = nil
                        }
                    }
                    .onChange(of: comparison) { _, held in
                        if held {
                            if motionNativeSize == nil { motionNativeSize = reference }
                            canvas.stopPan()
                        } else if !canvas.isDragging && !canvas.isCoasting { motionNativeSize = nil }
                    }
                    .onChange(of: canvas.isCoasting) { _, coasting in
                        if !coasting && !canvas.isDragging && !comparison && !comparing { motionNativeSize = nil }
                    }
                    .onChange(of: dragActive) { _, active in
                        guard !active else { return }
                        // A cancelled gesture need not deliver onEnded. After
                        // the current turn, keep its last presented offset.
                        Task { @MainActor in
                            guard !dragActive, canvas.isDragging else { return }
                            canvas.endDrag()
                            if !comparison && !canvas.isCoasting { motionNativeSize = nil }
                        }
                    }
                    .onChange(of: reduceMotion) { _, reduced in if reduced { canvas.stopPan() } }
                    .onChange(of: restingLimits) { _, limits in
                        canvas.stopPan()
                        canvas.offset = MobilePhotoPan.clamped(canvas.offset, to: limits)
                    }
                    .onChange(of: demand, initial: true) { _, demand in
                        switch demand {
                        case .processed(let request): onViewport?(request)
                        case .original(let request): onOriginalViewport?(request)
                        case nil: break
                        }
                    }
            }
        }.coordinateSpace(name: "photoCanvas").clipped()
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let urls: [URL]
    var originals: MobileOriginalExport? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let originals {
            // Hold the temporary copies through delivery, even if the sheet
            // starts dismissing before the selected activity finishes.
            controller.completionWithItemsHandler = { _, _, _, _ in
                withExtendedLifetime(originals) {}
            }
            return controller
        }
        MobileExportJournal.shared.delivery("share.presenting")
        controller.completionWithItemsHandler = { _, completed, _, error in
            MobileExportJournal.shared.delivery(error != nil ? "share.failed" : completed ? "share.completed" : "share.cancelled")
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

struct MobileAbout: View {
    let folded: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var copiedMaterialFingerprint = false

    var body: some View {
        NavigationStack {
            Form {
                MobileRelatedAppSection(compact: true)
                Section {
                    NavigationLink(T("Open-source Licences & Credits", "开源许可与署名", "開源授權與署名")) {
                        licenceDetails
                    }
                    NavigationLink(T("Version History", "版本记录", "版本記錄")) {
                        releaseNotes
                    }
                    .accessibilityIdentifier("about.version-history")
                    NavigationLink(T("Support & Privacy", "支持与隐私", "支援與隱私")) {
                        Form { MobileSupportSection() }
                            .mobilePageBackground()
                            .navigationTitle(T("Support & Privacy", "支持与隐私", "支援與隱私"))
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    Link(destination: URL(string: "https://github.com/akinal5765-byte/Silverphase")!) {
                        HStack {
                            Text(T("Source Code on GitHub", "GitHub 源代码", "GitHub 原始碼"))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    if let fingerprint = StockCatalog.materialPackFingerprint {
                        Button(T("Copy Current Material Fingerprint", "复制当前材料指纹", "複製目前材料指紋"), systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = fingerprint
                            copiedMaterialFingerprint = true
                        }
                        .accessibilityIdentifier("about.copy-material-fingerprint")
                        if copiedMaterialFingerprint {
                            Text(T("Material fingerprint copied", "已复制材料指纹", "已複製材料指紋"))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("about.material-fingerprint-copied")
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let version {
                            Text(T("Version \(version)", "版本 \(version)", "版本 \(version)"))
                                .accessibilityIdentifier("about.version")
                        }
                        if StockCatalog.materialPackFingerprint != nil {
                            Text(T("For support: identifies the installed material data, not the materials used in an older edit.",
                                   "供排查使用：只标识当前安装的材料数据，不代表旧编辑使用的材料。",
                                   "供排查使用：只標識目前安裝的材料資料，不代表舊編輯使用的材料。"))
                        }
                        Text(T("An independent derivative of Hanze Qiu’s SpektraLab and Andrea Volpato’s spektrafilm.", "基于 Hanze Qiu 的 SpektraLab 与 Andrea Volpato 的 spektrafilm 的独立衍生项目。", "基於 Hanze Qiu 的 SpektraLab 與 Andrea Volpato 的 spektrafilm 的獨立衍生專案。"))
                    }
                }
            }
            .mobilePageBackground()
            .navigationTitle(T("About Silverphase", "关于 Silverphase", "關於 Silverphase"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                MobilePageClose(folded: folded, title: T("Close about", "关闭关于", "關閉關於"),
                                identifier: "about.close") { dismiss() }
            }
        }
    }
    private var version: String? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    private var releaseNotes: some View {
        Form {
            ForEach(releaseHistory) { release in
                Section {
                    ForEach(release.notes.indices, id: \.self) { index in
                        Text(release.notes[index])
                    }
                } header: {
                    let number = release.version
                    Text(T("Version \(number)", "版本 \(number)", "版本 \(number)"))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("release-history.version." + number)
                }
            }
        }
        .mobilePageBackground()
        .navigationTitle(T("Version History", "版本记录", "版本記錄"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct ReleaseEntry: Identifiable {
        let version: String
        let notes: [String]
        var id: String { version }
    }

    // New versions belong at the top. Keep earlier release notes as history.
    private var releaseHistory: [ReleaseEntry] {
        [
            ReleaseEntry(version: "1.5.4", notes: [
                T("Redesigned camera controls and interactive capture status, with remembered flash settings.",
                  "重新设计拍摄控制与可交互的拍摄状态栏，支持记忆闪光灯设置。",
                  "重新設計拍攝控制與可互動的拍攝狀態列，支援記憶閃光燈設定。"),
                T("Refined iPhone Duo camera layouts, rear portrait focal length selection, and hardware aperture controls.",
                  "优化 iPhone Duo 相机布局、后置人像焦段选择及硬件光圈控制。",
                  "最佳化 iPhone Duo 相機佈局、後置人像焦段選擇與硬體光圈控制。"),
                T("Added five experimental Negs cinema print stocks under Optical Print.",
                  "光学印放新增五款 Negs 实验电影印片。",
                  "光學印放新增五款 Negs 實驗電影印片。"),
                T("Improved RAW white-balance previews and camera-preview brightness matching.",
                  "优化 RAW 白平衡预览及相机原片亮度匹配。",
                  "最佳化 RAW 白平衡預覽及相機原片亮度匹配。"),
                T("Refined the iPhone library toolbar and camera stability.",
                  "调整 iPhone 图库标题栏并改善相机稳定性。",
                  "調整 iPhone 圖庫標題列並改善相機穩定性。")
            ]),
            ReleaseEntry(version: "1.5.3", notes: [
                T("Improved camera auto-save and memory management for more reliable capture.",
                  "优化相机自动保存与内存调度，提高拍摄稳定性。",
                  "改善相機自動儲存與記憶體調度，提升拍攝穩定性。"),
                T("Improved camera recovery when returning to the app and recovery of interrupted saves.",
                  "改善切回前台时的相机恢复，并优化中断保存的恢复。",
                  "改善切回前景時的相機恢復，並最佳化中斷儲存的恢復。")
            ]),
            ReleaseEntry(version: "1.5.2", notes: [
                T("Added 23 Negs film stocks in the Experimental category.",
                  "实验分类新增 23 款 Negs 胶片。",
                  "實驗分類新增 23 款 Negs 底片。"),
                T("Fixed a launch crash on older iOS versions and improved camera stability.",
                  "修复旧版 iOS 启动闪退，并提升相机稳定性。",
                  "修正舊版 iOS 啟動時閃退的問題，並提升相機穩定性。")
            ]),
            ReleaseEntry(version: "1.5.1", notes: [
                T("Choose the new Iris app icon in Settings or switch back to the default icon.",
                  "可在设置中选择新的光圈图标，也可以随时切回默认图标。",
                  "可在設定中選擇新的光圈圖像，也可以隨時切回預設圖像。")
            ]),
            ReleaseEntry(version: "1.5.0", notes: [
                T("Choose Optical Print, experimental Digital Scan, or Direct Film Scan in the darkroom.",
                  "暗房支持光学印放、实验性数字冲扫和胶片直扫。",
                  "暗房支援光學印放、實驗性數位沖掃與底片直掃。"),
                T("Fine-tune colour with the eight-band HSL mixer, three-way colour wheels, and global vibrance and saturation.",
                  "新增八色带 HSL 色彩混合器、三向色轮以及全局自然饱和度和饱和度。",
                  "新增八色帶 HSL 色彩混合器、三向色輪以及全域自然飽和度與飽和度。"),
                T("Save reusable editing presets and choose which adjustments to apply.",
                  "保存可重复使用的编辑预设，并选择要应用的调整项目。",
                  "儲存可重複使用的編輯預設，並選擇要套用的調整項目。"),
                T("On iOS and iPadOS 27, supported RAW files can use Apple RAW 9, with automatic fallback when needed.",
                  "iOS 和 iPadOS 27 支持的 RAW 文件优先使用 Apple RAW 9，必要时自动回退。",
                  "iOS 與 iPadOS 27 支援的 RAW 檔案優先使用 Apple RAW 9，必要時自動回退。"),
                T("Refined ruler gestures, preview updates, and editing performance.",
                  "改进滑尺操作、预览更新及编辑性能。",
                  "改進滑尺操作、預覽更新及編輯效能。"),
            ]),
            ReleaseEntry(version: "1.4.6", notes: [
                T("Browse the library with square thumbnails or each photo’s original aspect ratio.",
                  "图库可在正方形和原始比例缩略图之间切换。",
                  "圖庫可在正方形與原始比例縮圖之間切換。"),
                T("Fixed a black edge that could appear in ultra-wide photos on iPhone Duo.",
                  "修复 iPhone Duo 超广角照片可能出现黑边的问题。",
                  "修正 iPhone Duo 超廣角照片可能出現黑邊的問題。"),
            ]),
            ReleaseEntry(version: "1.4.5", notes: [
                T("The app is now available in eight languages.",
                  "应用现已支持八种语言。",
                  "App 現已支援八種語言。"),
                T("Choose exactly which edit settings to copy to another photo.",
                  "可以按项目选择要复制到其他照片的编辑设置。",
                  "可逐項選擇要複製到其他照片的編輯設定。"),
                T("On standard iPhones, swipe to switch films and papers, or tap to browse the full selection.",
                  "普通 iPhone 可左右滑动切换胶片和相纸，也可点按浏览全部选项。",
                  "一般 iPhone 可左右滑動切換膠片與相紙，也可點一下瀏覽所有選項。"),
                T("Turn off film colour while keeping grain, halation and film borders.",
                  "可关闭胶片色彩，单独保留颗粒、光晕和片边。",
                  "可關閉膠片色彩，單獨保留顆粒、光暈與片邊。"),
            ]),
            ReleaseEntry(version: "1.4.0", notes: [
                T("Browse and compare photos in the library before opening the editor. Filter by file format and browse large collections more smoothly.",
                  "在图库直接浏览照片、对比原片，需要时再打开编辑器。支持按文件格式筛选，浏览大型图库更流畅。",
                  "在圖庫直接瀏覽照片、比對原片，需要時再開啟編輯器。支援依檔案格式篩選，瀏覽大型圖庫更流暢。"),
                T("On iPhone Duo, swipe through film stocks and see the preview update as you go in waist-level mode. Unfolded landscape has its own film browser.",
                  "iPhone Duo 腰平取景时可滑动选片并实时查看预览。展开横屏时有独立的选片区域。",
                  "iPhone Duo 腰平取景時可滑動選片並即時查看預覽。展開橫向時有獨立的選片區域。"),
                T("Supported iPhones can use higher ProMotion refresh rates when needed.",
                  "支持 ProMotion 的 iPhone 可按需使用更高刷新率。",
                  "支援 ProMotion 的 iPhone 可視需要使用更高更新率。"),
            ]),
            ReleaseEntry(version: "1.3.1", notes: [
                T("Metering and manual film exposure are grouped under Film. The 29 Fotufilm profiles have covers and source badges.",
                  "测光和手动胶片曝光统一放在「胶片」中。29 款 Fotufilm 配置均有封面和来源角标。",
                  "測光和手動膠片曝光統一放在「膠片」中。29 款 Fotufilm 設定檔都有封面和來源標記。"),
            ]),
            ReleaseEntry(version: "1.3.0", notes: [
                T("Adjust tone, detail and colour before exposure. Supported RAWs can use the camera preview to match their starting brightness.",
                  "在胶片曝光前调整影调、细节和色彩。受支持的 RAW 可按相机预览匹配起始亮度。",
                  "在膠片曝光前調整影調、細節和色彩。支援的 RAW 可按相機預覽比對起始亮度。"),
                T("Experimental includes 29 Fotufilm profiles adapted by Noah Haasis’s Negs under CC BY-SA 4.0. The shared engine also updates colour separation, grain softness and neutral print filtration.",
                  "「实验」包含由 Noah Haasis 的 Negs 转换的 29 款 Fotufilm 配置，采用 CC BY-SA 4.0 授权。共享引擎同时更新色彩分离、颗粒柔化和中性印相滤色。",
                  "「實驗」包含由 Noah Haasis 的 Negs 轉換的 29 款 Fotufilm 設定檔，採用 CC BY-SA 4.0 授權。共用引擎同時更新色彩分離、顆粒柔化和中性印相濾色。"),
                T("JPEG, PNG and TIFF exports include the library star rating.",
                  "JPEG、PNG 和 TIFF 导出包含图库星级。",
                  "JPEG、PNG 和 TIFF 匯出包含圖庫星級。"),
            ]),
        ]
    }

    private var licenceDetails: some View {
        Form {
            ForEach(licenseURLs, id: \.self) { url in
                NavigationLink(url.lastPathComponent) {
                    ScrollView {
                        Text((try? String(contentsOf: url, encoding: .utf8)) ?? T("The licence file could not be read", "无法读取许可文件", "無法讀取授權檔案"))
                            .font(.caption).textSelection(.enabled).padding()
                    }
                    .mobilePageBackground()
                    .navigationTitle(url.lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .mobilePageBackground()
        .navigationTitle(T("Licences & Credits", "许可与署名", "授權與署名"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var licenseURLs: [URL] {
        guard let folder = Bundle.main.url(forResource: "Licenses", withExtension: nil, subdirectory: StockCatalog.resourceDirectory) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

private actor MobileThumbnailLoader {
    static let shared = MobileThumbnailLoader()
    private let cache = NSCache<NSString, CGImage>()
    private let artworkCache = NSCache<NSString, CGImage>()

    init() {
        cache.totalCostLimit = 16 * 1024 * 1024
        artworkCache.totalCostLimit = 24 * 1024 * 1024
    }

    func thumbnail(at url: URL, key: String, artworkPixels: Int? = nil) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let cache = artworkPixels == nil ? cache : artworkCache
        let cacheKey = key as NSString
        if let image = cache.object(forKey: cacheKey) { return image }
        guard let image = Self.decode(url, artworkPixels: artworkPixels) else { return nil }
        cache.setObject(image, forKey: cacheKey, cost: image.bytesPerRow * image.height)
        return image
    }

    func materialCover(at url: URL) -> CGImage? {
        Self.decode(url, artworkPixels: 512, eager: true)
    }

    private nonisolated static func decode(_ url: URL, artworkPixels: Int?, eager: Bool = false) -> CGImage? {
        autoreleasepool {
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                return nil
            }
            var options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: artworkPixels ?? 192,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            let embedded: CGImage?
            if artworkPixels != nil {
                // Decode from the bundled cover, not a small embedded preview.
                options[kCGImageSourceCreateThumbnailFromImageAlways] = true
                if eager { options[kCGImageSourceShouldCacheImmediately] = true }
                embedded = nil
            } else {
                embedded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            }
            guard !Task.isCancelled else { return nil }
            return embedded ?? CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

/// Bundled covers are immutable for a process. A synchronous lookup lets
/// newly constructed SwiftUI cards draw a warm cover in their first frame.
@MainActor
final class MobileMaterialArtworkCache {
    static let shared = MobileMaterialArtworkCache()
    private let images = NSCache<NSURL, CGImage>()
    private let decoder = MobileThumbnailLoader()
    private var inFlight: [URL: Task<CGImage?, Never>] = [:]

    init() { images.totalCostLimit = 24 * 1024 * 1024 }

    func cached(_ url: URL) -> CGImage? { images.object(forKey: url as NSURL) }

    @discardableResult
    func load(_ url: URL) async -> CGImage? {
        if let existing = cached(url) { return existing }
        if let task = inFlight[url] { return await task.value }
        // An unstructured task can finish and populate the cache even when a
        // swipe or closing the picker cancels the requesting view's task.
        let task = Task(priority: .utility) {
            let image = await decoder.materialCover(at: url)
            if let image {
                images.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            }
            inFlight[url] = nil
            return image
        }
        inFlight[url] = task
        return await task.value
    }
}

struct MobileMaterialArtwork: View {
    let url: URL
    @State private var loaded: (url: URL, image: CGImage)?

    var body: some View {
        let image = loaded.flatMap { $0.url == url ? $0.image : nil } ?? MobileMaterialArtworkCache.shared.cached(url)
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                // Only a genuinely cold or unreadable asset shows a placeholder.
                Image(systemName: "photo").foregroundStyle(.secondary)
                    .task(id: url, priority: .utility) {
                        if let image = await MobileMaterialArtworkCache.shared.load(url), !Task.isCancelled {
                            loaded = (url, image)
                        }
                    }
            }
        }
    }
}

struct FilmstripThumbnail: View {
    let url: URL
    var fillsFrame = false
    var version = 0
    var artworkPixels: Int? = nil
    @State private var image: CGImage?
    private var thumbnailKey: String { "\(url.absoluteString)#\(version)#\(artworkPixels ?? 0)" }
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: fillsFrame ? .fill : .fit) }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }.task(id: thumbnailKey, priority: .utility) {
            let result = await MobileThumbnailLoader.shared.thumbnail(at: url, key: thumbnailKey, artworkPixels: artworkPixels)
            if !Task.isCancelled { image = result }
        }
    }
}
