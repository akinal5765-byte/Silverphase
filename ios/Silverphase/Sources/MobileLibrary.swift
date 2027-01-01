import SwiftUI
import UniformTypeIdentifiers
import UIKit
import ImageIO

struct MobileLibrary: View {
    @Bindable var document: MobileDocument
    @Environment(\.accessibilityReduceMotion) private var reducePhotoTransitionMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @FocusState private var searchFocused: Bool
    @AppStorage("mobile.library.squareThumbnails") private var squareThumbnails = true
    @AppStorage("mobile.library.thumbnailSize") private var thumbnailSize = LibraryThumbnailSize.medium
    @AppStorage("mobile.library.newestFirst") private var newestFirst = false
    @State private var phoneWindowSize = CGSize.zero
    @State private var phoneHingeClosed: Bool?
    @State private var showingSearch = false
    @State private var rawOnly = false
    @State private var formatFilter: String?
    @State private var detail: LibraryPhotoDetailRequest?
    @State private var detailID = UUID()
    @State private var detailIDs: [UUID] = []
    @State private var detailGridBackdrop: UIImage?
    private var thumbnails: LibraryThumbnailCache { document.gridThumbnails }
    @State private var gridIsMoving = false
    @State private var thumbnailPowerRevision: UInt64 = 0
    @State private var capturedGridTiles: [UUID: CGRect] = [:]
    @State private var detailEditor: LibraryEditorRequest?
    @State private var detailCopy: MobileSettingsCopyRequest?
    @State private var detailOriginalIDs: [UUID] = []
    @State private var originalIDs: [UUID] = []
    @State private var detailExport: LibraryExportRequest?
    @State private var detailInfo: MobilePhoto?
    @State private var detailDelete: MobilePhoto?
    @State private var photoInfo: MobilePhoto?
    @State private var minimumRating = 0
    @State private var flagFilter = "all"
    @State private var search = ""
    @State private var pickingPhotos = false
    @State private var importing = false
    @State private var showingCamera = false
    @State private var cameraDetail: LibraryPhotoDetailRequest?
    @State private var visiblePhotoID: UUID?
    @State private var nativeGrid = NativeLibraryGridStore()
    @State private var liveHeading = LibraryLiveHeading()
    @State private var nativeHeaderBottom: CGFloat = 0
    @State private var gridViewport = LibraryMasonryViewport()
    @State private var masonryCache = LibraryMasonryCache()
    @State private var legacyPhotoDates: [UUID: (date: Date?, day: Int?)] = [:]
    @State private var pendingLegacyDates: [UUID: (date: Date?, day: Int?)] = [:]
    @State private var settings: MobilePagePresentation?
    @State private var about: MobilePagePresentation?
    @State private var editor: LibraryEditorRequest?
    @State private var exportRequest: LibraryExportRequest?
    @State private var presetRequest: EditPresetRequest<UUID>?
    @State private var copyRequest: MobileSettingsCopyRequest?
    @State private var deleting: Set<UUID> = []
    @State private var gridCache = LibraryGridCache()
    @State private var legacyDatesRevision: UInt64 = 0

    private var gridSnapshot: LibraryGridCache.Snapshot {
        // Read the array to subscribe to record mutations even on cache hits.
        let records = document.photos
        let key = LibraryGridCache.Key(documentID: ObjectIdentifier(document), photosRevision: document.libraryPhotosRevision, dateRevision: legacyDatesRevision,
                                       newestFirst: newestFirst, minimumRating: minimumRating, flag: flagFilter,
                                       rawOnly: rawOnly, format: formatFilter, search: search)
        return gridCache.snapshot(records: records, key: key, date: {
            $0.libraryDate ?? legacyPhotoDates[$0.id]?.date ?? .distantPast
        }, format: Self.format(of:), isRAW: isRAW)
    }
    private var filtered: [MobilePhoto] { gridSnapshot.photos }
    private var selected: [MobilePhoto] {
        let ids = document.selectedPhotoIDs
        guard !ids.isEmpty else { return [] }
        return document.photos.filter { ids.contains($0.id) }
    }
    private var legacyPhotoIDs: [UUID] { gridSnapshot.legacyDateIDs }
    private var canHandleCameraShortcut: Bool {
        MobileCameraLaunch.shared.pending && scenePhase == .active && !document.isInteractionLocked &&
            document.libraryReadError == nil && (editor != nil || !document.editorVisible) &&
            !pickingPhotos && !importing && settings == nil && about == nil && exportRequest == nil &&
            copyRequest == nil && photoInfo == nil && detail == nil && deleting.isEmpty
    }
    private var newestPhoto: MobilePhoto? { gridSnapshot.newestPhoto }

    private func cameraThumbnail(for photo: MobilePhoto) -> URL {
        let preview = document.libraryPreviewURL(photo)
        return FileManager.default.fileExists(atPath: preview.path) ? preview : document.url(for: photo)
    }

    private var libraryGrid: some View {
        let snapshot = gridSnapshot
        let hasGrid = document.libraryReadError == nil && !snapshot.photos.isEmpty
        return NavigationStack {
            Group {
                if hasGrid {
                    GeometryReader { content in
                        nativeGridView(snapshot, contentBounds: content.frame(in: .global))
                            .ignoresSafeArea(.container)
                    }
                } else {
                    emptyLibrary
                }
            }
            .modifier(LibraryHeaderBar {
                libraryTopBar(hasPhotos: hasGrid)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom in
                        if hasGrid && nativeHeaderBottom != bottom { nativeHeaderBottom = bottom }
                    }
            })
            .task(id: qualityWindow(snapshot)) { await improveIdleThumbnails(snapshot) }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                thumbnailPowerRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                thumbnailPowerRevision &+= 1
            }
            .background(MobileStyle.canvas.ignoresSafeArea())
            .navigationTitle(document.isSelectingPhotos ? T("\(selected.count) selected", "已选 \(selected.count) 张", "已選 \(selected.count) 張") : "")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if usesProminentCamera && !document.isSelectingPhotos && !searchFocused {
                    cameraButton(prominent: true).padding(.vertical, EditorDesign.gutter)
                }
            }
            .toolbar { libraryToolbar }
            .disabled(document.isInteractionLocked)
        }
        .background {
            if UIDevice.current.userInterfaceIdiom == .phone {
                ProcessBarGeometryProbe(windowSizeChanged: { phoneWindowSize = $0 }, hingeChanged: { phoneHingeClosed = $0 })
                    .allowsHitTesting(false)
            }
        }
        .tint(.primary)
        .background(MobileStyle.canvas.ignoresSafeArea())
        .task(id: legacyPhotoIDs) { await loadLegacyPhotoDates() }
        .task(id: canHandleCameraShortcut) {
            guard canHandleCameraShortcut else { return }
            if editor != nil {
                editor = nil
            } else {
                MobileCameraLaunch.shared.pending = false
                document.endPhotoSelection()
                searchFocused = false
                showingCamera = true
            }
        }
        .onChange(of: snapshot.ids) { _, ids in document.restrictPhotoSelection(to: ids) }
    }

    private var emptyLibrary: some View {
        ScrollView {
                if let issue = document.libraryReadError {
                    ContentUnavailableView(T("The library cannot be read right now", "图库暂时无法读取", "圖庫暫時無法讀取"), systemImage: "externaldrive.badge.exclamationmark", description: Text(issue + T("\nOriginals and records are safe. Restart and try again.",
                                                          "\n原文件与记录已保留，请稍后重启重试。",
                                                          "\n原檔案與記錄已保留，請稍後重新啟動再試。")))
                        .padding(.top, 80)
                } else if document.photos.isEmpty {
                    ContentUnavailableView {
                        Label(T("Library", "图库", "圖庫"), systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text(T("Imported photos and edits are saved on this device — come back to them any time.", "导入照片与编辑会自动保存在此设备，随时回来继续。", "導入照片與編輯會自動儲存在此設備，隨時回來繼續。"))
                    } actions: {
                        Button(T("Import from Photos", "从照片导入", "從照片導入"), systemImage: "plus") { pickingPhotos = true }
                    }.padding(.top, 80)
                } else if search.isEmpty {
                    ContentUnavailableView(T("No photos match these filters", "没有符合筛选条件的照片", "沒有符合篩選條件的照片"), systemImage: "line.3.horizontal.decrease.circle")
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
            .modifier(LibraryBottomEdgeTreatment())
    }

    var body: some View {
        let presentations = libraryGrid
        .fullScreenCover(isPresented: $showingCamera) {
            MobileCameraView(initialHingeClosed: phoneHingeClosed, thumbnailForPhoto: { id in
                                 document.libraryPhoto(withID: id).map(cameraThumbnail(for:))
                             }, libraryPhotoID: newestPhoto?.id, isReviewingPhoto: cameraDetail != nil,
                             containsPhoto: { id in document.libraryPhoto(withID: id) != nil },
                             mirrorsFrontCamera: document.preferences.values.mirrorsFrontCamera,
                             prefersRAW: Binding(get: { document.preferences.values.prefersRAW },
                                                 set: { document.preferences.values.prefersRAW = $0 }),
                             prefers12MP: Binding(get: { document.preferences.values.prefers12MP },
                                                  set: { document.preferences.values.prefers12MP = $0 }),
                             documentRecoveryBudget: document.cameraRecoveryBudget,
                             recoveryAdmitsCapture: { available, overlap, queued in
                                 document.cameraRecoveryAdmitsCapture(available: available, overlap: overlap, queued: queued)
                             }, waitForCameraRecovery: { await document.waitForCameraRecovery() },
                             cameraSaveSettings: { document.cameraSaveSettings() },
                             beginCapture: { document.beginCameraCapture() },
                             endCapture: { document.endCameraCapture($0) },
                             importPhoto: { data, format, film, recipe, settings, portrait in
                try await document.importCameraPhoto(data, format: format, film: film, recipe: recipe, settings: settings, portrait: portrait)
            }, developPhoto: { photo, animate in
                try await document.developCameraPhoto(photo, animate: animate)
            }, savePhoto: { photo, lease in
                try await document.saveCameraPhotoToPhotos(photo, lease: lease)
            }, saveMemoryRequirement: { photo in
                document.cameraSaveMemoryRequirement(photo)
            }, saveFailed: { id in
                document.markCameraPhotosFailure(id)
            }, reviewPhoto: { id in
                let ids = document.photos.reversed().sorted {
                    ($0.libraryDate ?? legacyPhotoDates[$0.id]?.date ?? .distantPast) >
                    ($1.libraryDate ?? legacyPhotoDates[$1.id]?.date ?? .distantPast)
                }.map(\.id)
                guard ids.contains(id) else { return }
                detailID = id
                detailIDs = ids
                cameraDetail = LibraryPhotoDetailRequest(id: id)
            })
#if DEBUG && targetEnvironment(simulator)
            .modifier(CameraPreferenceFixture())
#endif
            .fullScreenCover(item: $cameraDetail) { request in
                detailPage(request, fromCamera: true).interactiveDismissDisabled()
            }
        }
        .fullScreenCover(item: $editor, onDismiss: { document.closeEditor() }) { request in
            MobileEditor(document: document, batchIDs: request.ids, returnToLibrary: { editor = nil })
                .task {
                    document.openEditor(request.firstID, ids: request.ids ?? [request.firstID])
                }
        }
        .modifier(OriginalFileSharing(document: document, ids: $originalIDs))
        .popover(item: $presetRequest) { MobileEditPresets(document: document, request: $0).frame(idealWidth: 460, idealHeight: 520) }
        .sheet(item: $copyRequest) { MobileCopySettingsSheet(document: document, request: $0) }
        .sheet(item: $exportRequest) { request in
            exportPage(request) { exportRequest = nil }
        }
        .fullScreenCover(item: $detail, onDismiss: returnToDetailPhoto, content: detailPresentation)
        .onChange(of: availableFormats) { _, formats in
            if let formatFilter, !formats.contains(formatFilter) { self.formatFilter = nil }
        }
        return presentations
#if DEBUG
        .task(id: document.photos.isEmpty) {
            if ProcessInfo.processInfo.arguments.contains("--photo-detail-ui-regression"),
               detail == nil, let first = filtered.first { showDetail(first) }
        }
#endif
        .sheet(isPresented: $pickingPhotos) {
            LibraryPhotoPicker(isPresented: $pickingPhotos,
                onStart: { document.beginPhotoImport(total: $0) },
                onProgress: { document.photoImportProgress(index: $0, total: $1, name: $2) }) { files, skipped, errors in
                Task {
                    if !files.isEmpty {
                        await document.importFiles(files.map(\.url), displayNames: Dictionary(uniqueKeysWithValues: files.map { ($0.url, $0.name) }),
                                                   removeSourcesAfterImport: true, continuingPhotoSelection: true).value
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
        .mobileInformationPages(document: document, settings: $settings, about: $about)
        .sheet(item: $photoInfo) { photo in infoPage(photo) }
        .alert(T("Remove from Library?", "从图库删除照片？", "從圖庫刪除照片？"), isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
               presenting: deleting.isEmpty ? nil : deleting) { ids in
            Button(T("Cancel", "取消", "取消"), role: .cancel) { deleting = [] }
            Button(T("Delete", "删除", "刪除"), role: .destructive) { document.removePhotos(ids); deleting = [] }
        } message: { ids in
            let plan = document.deletionPlan(for: ids)
            let count = plan.deletable.count
            Text(plan.locked == 0
                 ? T("This deletes the in-app originals and edit records for \(count) photos. It cannot be undone; Photos and the sources you imported from are not affected.", "将删除 \(count) 张照片的应用内原文件和编辑记录。此操作无法撤销，系统相册和导入来源不受影响。", "將刪除 \(count) 張相片的應用內原檔案和編輯記錄。此操作無法還原，系統相簿和匯入來源不受影響。")
                 : T("Delete \(count) from the library and keep \(plan.locked) locked. Deletion cannot be undone.", "将删除图库中的 \(count) 张照片，保留 \(plan.locked) 张锁定照片。删除无法撤销。", "將刪除圖庫中的 \(count) 張相片，保留 \(plan.locked) 張鎖定相片。刪除無法還原。"))
        }
        .overlay { notification(covered: showingCamera || detail != nil || editor != nil || exportRequest != nil || pickingPhotos || importing || settings != nil || about != nil || copyRequest != nil || photoInfo != nil) }
    }
    private static func format(of photo: MobilePhoto) -> String? {
        let stored = URL(fileURLWithPath: photo.filename).pathExtension.lowercased()
        let named = URL(fileURLWithPath: photo.name).pathExtension.lowercased()
        let preferred = photo.sourceTypeIdentifier.flatMap(UTType.init)?.preferredFilenameExtension
        let suffix = !stored.isEmpty ? stored : preferred ?? named
        guard !suffix.isEmpty else { return nil }
        switch suffix { case "jpeg", "jpe": return "JPG"; case "tif": return "TIFF"; default: return suffix.uppercased() }
    }

    private var availableFormats: [String] {
        gridSnapshot.formats
    }

    private func showDetail(_ photo: MobilePhoto) {
        guard !document.isInteractionLocked else { return }
        searchFocused = false
        detailID = photo.id
        thumbnails.setScrolling(false)
        capturedGridTiles = currentGridTransitionFrames()
        // Keep a single, screen-sized image of the live grid in memory for
        // photo-only pull-down. Never write these photos to disk or a log.
        if !reducePhotoTransitionMotion,
           let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow {
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(1.25, window.traitCollection.displayScale)
            format.opaque = true
            detailGridBackdrop = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
        }
        let ids = gridSnapshot.ids
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            detailIDs = ids.contains(photo.id) ? ids : [photo.id]
            detail = LibraryPhotoDetailRequest(id: photo.id,
                entryImage: thumbnails.transitionImage(for: document.url(for: photo)),
                entryRadius: squareThumbnails ? 0 : LibraryMasonryPlan.radius)
        }
    }

    private func returnToDetailPhoto() {
        let id = detailID
        detailGridBackdrop = nil
        capturedGridTiles = [:]
        // The cover (or its drag-down snapshot) must be gone before scrolling.
        // Keep the old visible grid on the first frame of the dismissal.
        Task { @MainActor in
            guard detail == nil, detailID == id, let index = gridSnapshot.indexes[id] else { return }
            nativeGrid.revealIfOutsideViewport(index, animated: !reducePhotoTransitionMotion)
        }
    }

    private func closeDetail() { detail = nil }

    private func finishPhotoPull() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { closeDetail() }
    }

    @ViewBuilder
    private func detailPresentation(_ request: LibraryPhotoDetailRequest) -> some View {
        // SwiftUI's zoom applies to the whole cover and installs its own
        // pan-to-dismiss recognizer. The canvas owns pull-down instead.
        detailPage(request).interactiveDismissDisabled()
    }

    private func detailPage(_ request: LibraryPhotoDetailRequest, fromCamera: Bool = false) -> some View {
        let dismissDetail: () -> Void = {
            if fromCamera { cameraDetail = nil }
            else { finishPhotoPull() }
        }
        return MobilePhotoDetail(document: document, photoIDs: $detailIDs, initialHingeClosed: phoneHingeClosed,
                          initialWindowSize: phoneWindowSize, photoID: $detailID,
                          gridBackdrop: fromCamera ? nil : detailGridBackdrop,
                          gridTarget: fromCamera ? nil : capturedGridTiles[detailID],
                          entryTarget: fromCamera ? nil : capturedGridTiles[request.id], entryPhotoID: request.id,
                          entryImage: fromCamera ? nil : request.entryImage, entryRadius: request.entryRadius,
                          thumbnails: thumbnails, backLabel: fromCamera ? T("Back to Camera", "返回相机", "返回相機")
                                               : T("Back to Library", "返回图库", "返回圖庫"),
                          onPullDismiss: dismissDetail,
                          onEdit: { detailEditor = LibraryEditorRequest(firstID: $0.id, ids: nil) },
                          onExport: { detailExport = LibraryExportRequest(ids: [$0.id]) },
                          onExportOriginal: { detailOriginalIDs = [$0.id] },
                          onInfo: { detailInfo = $0 },
                          onCopy: { detailCopy = MobileSettingsCopyRequest(source: $0, items: document.copyItems) },
                          onDelete: { detailDelete = $0 })
        .disabled(document.isInteractionLocked)
        .fullScreenCover(item: $detailEditor, onDismiss: { document.closeEditor() }) { editor in
            MobileEditor(document: document, batchIDs: nil, returnToLibrary: { detailEditor = nil })
                .task { document.openEditor(editor.firstID, ids: [editor.firstID]) }
        }
        .modifier(OriginalFileSharing(document: document, ids: $detailOriginalIDs))
        .sheet(item: $detailInfo) { photo in infoPage(photo) }
        .sheet(item: $detailExport) { export in exportPage(export) { detailExport = nil } }
        .sheet(item: $detailCopy) { MobileCopySettingsSheet(document: document, request: $0) }
        .alert(T("Remove from Library?", "从图库删除照片？", "從圖庫刪除照片？"),
               isPresented: Binding(get: { detailDelete != nil }, set: { if !$0 { detailDelete = nil } }),
               presenting: detailDelete) { photo in
            Button(T("Cancel", "取消", "取消"), role: .cancel) { detailDelete = nil }
            Button(T("Delete", "删除", "刪除"), role: .destructive) {
                detailDelete = nil
                guard document.removePhotos([photo.id]) > 0 else { return }
                // The old grid snapshot contains the deleted photo. Do not
                // animate back onto it after the grid has reflowed.
                detailGridBackdrop = nil
                capturedGridTiles = [:]
                if let next = Self.afterDeletion(photo.id, in: detailIDs, viewing: detailID) {
                    detailIDs = next.ids
                    detailID = next.selection
                } else {
                    dismissDetail()
                }
            }
        } message: { _ in
            Text(T("This deletes the in-app original and edits, not the source you imported from.",
                   "只删除图库里的原片副本和编辑，不影响导入来源。", "只刪除圖庫裡的原檔副本和編輯，不影響匯入來源。"))
        }
        .overlay { notification(covered: detailEditor != nil || detailInfo != nil || detailExport != nil || detailCopy != nil || detailDelete != nil) }
    }

    // Preserve the order and filter captured at entry, including camera review.
    static func afterDeletion(_ removed: UUID, in ids: [UUID], viewing current: UUID) -> (ids: [UUID], selection: UUID)? {
        guard let index = ids.firstIndex(of: removed) else { return ids.isEmpty ? nil : (ids, current) }
        var remaining = ids
        remaining.remove(at: index)
        guard !remaining.isEmpty else { return nil }
        let next = current == removed ? remaining[min(index, remaining.count - 1)] : current
        return (remaining, next)
    }

    private func exportPage(_ request: LibraryExportRequest, onDone: @escaping () -> Void) -> some View {
        NavigationStack {
            ScrollView { MobileExportPanel(document: document, filteredIDs: request.ids, fixedIDs: request.ids) }
                .mobilePageBackground()
                .navigationTitle(T("Export Photos", "导出成片", "匯出成片")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(T("Cancel", "取消", "取消"), action: onDone).disabled(document.isInteractionLocked).accessibilityIdentifier("library.export-done") } }
                .disabled(document.isInteractionLocked)
                .overlay { notification(covered: document.exported != nil) }
                .sheet(isPresented: shareBinding) { shareSheet }
        }
        .presentationBackground(MobileStyle.canvas)
        .interactiveDismissDisabled(document.isInteractionLocked)
    }

    private func infoPage(_ photo: MobilePhoto) -> some View {
        MobilePhotoInfoPage(photo: photo, originalURL: document.url(for: photo),
                            thumbnailURL: cameraThumbnail(for: photo),
                            cameraRecoveryURL: document.cameraRecoveryFile(photo.id))
    }

    @ViewBuilder private func libraryTopBar(hasPhotos: Bool) -> some View {
        if !document.isSelectingPhotos && (!usesInlineLibraryHeading || showingSearch) {
            VStack(alignment: .leading, spacing: EditorDesign.unit) {
                if !usesInlineLibraryHeading {
                    LibraryHeaderTitle(hasPhoto: hasPhotos, live: liveHeading)
                }
                if showingSearch { searchBar }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func libraryDay(_ photo: MobilePhoto) -> Int? {
        legacyPhotoDates[photo.id]?.day ?? photo.libraryDay ?? photo.libraryDate.map(MobileImageMetadata.day(containing:))
    }

    private func loadLegacyPhotoDates() async {
        let originals = document.photos
            .filter { $0.libraryDate == nil && legacyPhotoDates[$0.id] == nil }
            .map { (id: $0.id, url: document.url(for: $0), day: $0.libraryDay) }
        guard !originals.isEmpty else { return }
        let reader = Task.detached(priority: .utility) {
            var dates: [UUID: (date: Date?, day: Int?)] = [:]
            for original in originals {
                guard !Task.isCancelled else { break }
                let result = autoreleasepool { MobileImageMetadata.libraryDate(forOriginal: original.url) }
                dates[original.id] = (result.date ?? original.day.flatMap(MobileImageMetadata.date(forDay:)),
                                      result.day ?? original.day)
            }
            return dates
        }
        let dates = await withTaskCancellationHandler {
            await reader.value
        } onCancel: {
            reader.cancel()
        }
        guard !Task.isCancelled else { return }
        if gridIsMoving {
            pendingLegacyDates.merge(dates, uniquingKeysWith: { _, new in new })
        } else {
            applyLegacyDates(dates)
        }
    }

    private func applyLegacyDates(_ dates: [UUID: (date: Date?, day: Int?)]) {
        guard !dates.isEmpty else { return }
        legacyPhotoDates.merge(dates, uniquingKeysWith: { _, new in new })
        legacyDatesRevision &+= 1
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(T("Search file names", "搜索文件名", "搜尋檔案名"), text: $search)
                .focused($searchFocused)
                .submitLabel(.search)
            ChromeButton(title: T("Close search", "关闭搜索", "關閉搜尋"), symbol: "xmark") {
                search = ""
                showingSearch = false
            }
        }
        .padding(.leading, EditorDesign.contentInset)
        .onAppear { searchFocused = true }
    }

    private var shareBinding: Binding<Bool> {
        Binding(get: { document.exported != nil }, set: { if !$0 { document.clearExport() } })
    }
    @ViewBuilder private var shareSheet: some View {
        if let url = document.exported { ActivitySheet(urls: document.exportedFiles.isEmpty ? [url] : document.exportedFiles) }
    }
    private func notification(covered: Bool) -> some View {
        MobileNotificationCenter(notification: document.currentNotification, isCovered: covered, dismiss: document.dismissNotification)
    }
    private func open(_ photos: [MobilePhoto]) {
        guard !document.isInteractionLocked, let first = photos.first else { return }
        editor = LibraryEditorRequest(firstID: first.id, ids: photos.count > 1 ? photos.map(\.id) : nil)
    }
    private func requestCopy(_ photo: MobilePhoto) {
        document.endParameterInteraction()
        copyRequest = MobileSettingsCopyRequest(source: photo, items: document.copyItems)
    }
    private struct QualityWindow: Equatable {
        let generation: UInt64
        let powerRevision: UInt64
        let rendering: MobileDocument.LibraryPreviewRendering
        let first: UUID?
        let height: CGFloat
        let anchor: UUID?
        let modeSquare: Bool
        let tier: LibraryThumbnailSize
        let width: CGFloat
        let scale: CGFloat
    }

    private func qualityWindow(_ snapshot: LibraryGridCache.Snapshot) -> QualityWindow? {
        guard !gridIsMoving, scenePhase == .active, document.active, !document.delivering, !document.isInteractionLocked,
              !document.editorVisible, detail == nil,
              !showingCamera, !pickingPhotos, !importing, gridViewport.width > 0,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
        return QualityWindow(generation: document.thumbnailWorkRevision, powerRevision: thumbnailPowerRevision,
            rendering: document.libraryPreviewRendering,
            first: snapshot.ids.first, height: gridViewport.height, anchor: visiblePhotoID,
            modeSquare: squareThumbnails, tier: thumbnailSize, width: gridViewport.width, scale: displayScale)
    }

    private func improveIdleThumbnails(_ snapshot: LibraryGridCache.Snapshot) async {
        guard let request = qualityWindow(snapshot) else { return }
        // A rapid flick should only decode the existing files. Start a single
        // preview renderer after the grid has had time to stop.
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        guard qualityWindow(gridSnapshot) == request, !Task.isCancelled else { return }
        guard let plan = nativeGrid.layout?.plan else { return }
        let range = gridViewport.top...(gridViewport.top + gridViewport.height + LibraryMasonryViewport.scrollStep)
        let choices = plan.tiles(in: range).compactMap { tile -> (UUID, Int)? in
            guard let photo = document.libraryPhoto(withID: tile.id) else { return nil }
            let thumb = thumbnailRequest(photo, size: tile.frame.size, square: request.modeSquare)
            return (tile.id, thumb.pixelEdge)
        }
        await document.maintainGridThumbnails(visible: choices)
    }

    private func currentGridTransitionFrames() -> [UUID: CGRect] {
        nativeGrid.visibleFrames()
    }

    private func thumbnailRequest(_ photo: MobilePhoto, size: CGSize, square: Bool) -> LibraryThumbnailRequest {
        let sourceAspect = LibraryThumbnailSizePolicy.normalized(photo.sourceAspect)
        let source = CGSize(width: sourceAspect * 1000, height: 1000)
        let output = photo.geometry.outputSize(for: source)
        let aspect = LibraryThumbnailSizePolicy.normalized(output.width / max(1, output.height))
        return LibraryThumbnailRequest(original: document.url(for: photo), preview: document.gridPreviewURL(photo),
            version: document.libraryPreviewVersions[photo.id, default: 0],
            pixelEdge: LibraryThumbnailSizePolicy.pixelEdge(size: size, scale: displayScale, squareAspect: square ? aspect : nil))
    }

    private func setGridMoving(_ moving: Bool) {
        guard gridIsMoving != moving else { return }
        gridIsMoving = moving
        thumbnails.setScrolling(moving)
        if !moving && !pendingLegacyDates.isEmpty {
            let dates = pendingLegacyDates
            pendingLegacyDates = [:]
            applyLegacyDates(dates)
        }
    }

    private func nativeGridView(_ snapshot: LibraryGridCache.Snapshot, contentBounds: CGRect) -> some View {
        NativeLibraryGrid(snapshot: snapshot, square: squareThumbnails, contentBounds: contentBounds,
            minimumWidth: thumbnailSize.minimumWidth(regular: horizontalSizeClass == .regular),
            store: nativeGrid, thumbnails: thumbnails, previewRevision: document.gridPreviewRevision,
            previewRendering: document.libraryPreviewRendering,
            selectionEnabled: document.isSelectingPhotos && !document.isInteractionLocked,
            selected: document.selectedPhotoIDs, displayScale: displayScale,
            headerBottom: document.isSelectingPhotos || (usesInlineLibraryHeading && !showingSearch)
                ? nil : nativeHeaderBottom,
            bottomControls: usesProminentCamera && !document.isSelectingPhotos && !searchFocused
                ? 64 + 2 * EditorDesign.gutter : (document.isSelectingPhotos && !document.selectedPhotoIDs.isEmpty && !verticalToolbar ? 50 : 0),
            onVisibleDay: { photo in
                let day = libraryDay(photo)
                if liveHeading.day != day { liveHeading.day = day }
            },
            plan: { width, minimum in masonryCache.plan(snapshot: snapshot, width: width, minimumWidth: minimum, square: squareThumbnails) },
            request: { photo, size in
                var request = thumbnailRequest(photo, size: size, square: squareThumbnails)
                request.rawSourceID = photo.isRAWSource ? photo.id : nil
                return request
            },
            rememberStart: { requests in
                guard search.isEmpty, !rawOnly, formatFilter == nil, minimumRating == 0, flagFilter == "all" else { return }
                document.rememberGridStart(requests)
            },
            tileContent: { photo in AnyView(photoCell(photo)) },
            tileMenu: { photo in galleryTileMenu(photo) },
            onMoving: { setGridMoving($0) },
            onRest: { viewport, id in
                if gridViewport != viewport { gridViewport = viewport }
                if visiblePhotoID != id { visiblePhotoID = id }
            },
            commitSelection: { document.selectAllPhotos(Array($0)) })
    }

    private func photoCell(_ photo: MobilePhoto) -> some View {
        Button {
            if document.isSelectingPhotos { document.togglePhotoSelection(photo.id) }
            else { showDetail(photo) }
        } label: {
            // The hosted view owns taps and selection only; the native card owns artwork.
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if document.isSelectingPhotos {
                        let isSelected = document.selectedPhotoIDs.contains(photo.id)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(isSelected ? MobileStyle.accent : .white)
                            .background(.black.opacity(0.65), in: Circle()).padding(6)
                    }
                }
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.name)
        .accessibilityHint(photo.isProtectedFromDeletion ? T("Locked", "已锁定", "已鎖定") : "")
        .accessibilityValue(document.selectedPhotoIDs.contains(photo.id) ? T("Selected", "已选择", "已選擇") : T("Not selected", "未选择", "未選擇"))
        .accessibilityIdentifier("library.photo." + photo.name)
    }

    private func galleryTileMenu(_ photo: MobilePhoto) -> UIMenu {
        func action(_ title: String, _ icon: String? = nil, attributes: UIMenuElement.Attributes = [],
                    _ handler: @escaping () -> Void) -> UIAction {
            UIAction(title: title, image: icon.flatMap { UIImage(systemName: $0) }, attributes: attributes) { _ in handler() }
        }
        let rating = UIMenu(title: T("Rating", "评分", "評分"), image: UIImage(systemName: "star"), children: (0...5).map { score in
            action(score == 0 ? T("Clear rating", "清除评分", "清除評分") : T("\(score) stars", "\(score) 星", "\(score) 星")) {
                document.markPhotos([photo.id], rating: score)
            }
        })
        return UIMenu(children: [
            action(T("Photo Info", "照片信息", "照片資訊"), "info.circle") { photoInfo = photo },
            action(T("Edit", "编辑", "編輯"), "slider.horizontal.3") { open([photo]) },
            action(T("Select multiple", "选择多张", "選擇多張"), "checkmark.circle") { document.beginPhotoSelection(photo.id) },
            action(T("Copy edits", "复制编辑项", "複製編輯項"), "doc.on.doc") { requestCopy(photo) },
            action(T("Paste edits", "粘贴编辑项", "貼上編輯項"), "doc.on.clipboard",
                   attributes: document.settingsClipboard == nil ? [.disabled] : []) { document.pasteSettings(to: [photo.id]) },
            action(EditPresetCopy.menu, "slider.horizontal.3") {
                presetRequest = document.presetRequest(for: [photo.id], source: photo)
            },
            action(T("Export", "导出", "匯出"), "square.and.arrow.up") { exportRequest = LibraryExportRequest(ids: [photo.id]) },
            action(T("Export Originals", "导出原始文件", "匯出原始檔案"), "square.and.arrow.up.on.square") { originalIDs = [photo.id] },
            rating,
            action(T("Pick", "保留", "保留"), "flag.fill") { document.markPhotos([photo.id], flag: "pick") },
            action(T("Reject", "淘汰", "淘汰"), "flag.slash") { document.markPhotos([photo.id], flag: "reject") },
            action(T("Clear flag", "清除旗标", "清除旗標")) { document.markPhotos([photo.id], flag: "none") },
            UIAction(title: photo.isProtectedFromDeletion ? T("Unlock Photo", "解锁照片", "解鎖相片") : T("Lock Photo", "锁定照片", "鎖定相片"),
                     image: MobileLibraryMarkBadges.protectionActionIcon) { _ in
                document.setPhotoProtection(!photo.isProtectedFromDeletion, for: [photo.id])
            },
            action(T("Remove from Library", "从图库删除", "從圖庫刪除"), "trash",
                   attributes: photo.isProtectedFromDeletion ? [.destructive, .disabled] : [.destructive]) { requestDeletion([photo.id]) }
        ])
    }

    private func requestDeletion(_ ids: Set<UUID>) {
        let plan = document.deletionPlan(for: ids)
        if !plan.deletable.isEmpty { deleting = ids }
        // All locked: ask the guarded mutation to announce why nothing changes.
        else if plan.locked > 0 { document.removePhotos(ids) }
    }

    private var usesProminentCamera: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && phoneHingeClosed != true &&
            phoneWindowSize.height >= phoneWindowSize.width
    }

    // Ordinary iPhones have a horizontal navigation bar with room for a
    // compact two-line heading. Preserve Duo's established shared-rail and
    // expanded layouts, as well as iPad, using the actual hinge signal.
    private var usesInlineLibraryHeading: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && phoneHingeClosed == nil
    }

    private var verticalToolbar: Bool {
        if #available(iOS 27.1, *) { UIDevice.current.userInterfaceIdiom == .phone && !usesProminentCamera }
        else { false }
    }

    private func cameraButton(prominent: Bool = false) -> some View {
        Button(T("Take Photo", "拍照", "拍照"), systemImage: "camera") { showingCamera = true }
            .labelStyle(.iconOnly)
            .buttonStyle(LibraryCameraButtonStyle(prominent: prominent))
            .accessibilityIdentifier("library.camera")
            .disabled(document.libraryReadError != nil)
    }

    private func isRAW(_ photo: MobilePhoto) -> Bool {
        let type = photo.sourceTypeIdentifier.flatMap(UTType.init)
            ?? UTType(filenameExtension: URL(fileURLWithPath: photo.filename).pathExtension)
        return type?.conforms(to: .rawImage) == true
    }

    private var hasFilters: Bool { formatFilter != nil || rawOnly || minimumRating > 0 || flagFilter != "all" }

    @ToolbarContentBuilder private var libraryToolbar: some ToolbarContent {
        if !document.isSelectingPhotos {
            MobileLibraryToolbarItem(placement: .topBarLeading, vertical: verticalToolbar) {
                Menu {
                    Button(T("Import from Photos", "从照片导入", "從照片導入"), systemImage: "photo.on.rectangle") { pickingPhotos = true }
                    Button(T("Import from Files", "从文件导入", "從檔案導入"), systemImage: "folder") { importing = true }
                } label: {
                    Label(T("Import", "导入", "導入"), systemImage: "plus")
                }
                .accessibilityIdentifier("library.import")
                .disabled(document.libraryReadError != nil)
            }
            if usesInlineLibraryHeading {
                if #available(iOS 26.0, *) {
                    inlineLibraryHeading.sharedBackgroundVisibility(.hidden)
                } else {
                    inlineLibraryHeading
                }
            }
        }
        MobileLibraryToolbarItem(vertical: verticalToolbar) {
            Button {
                if document.isSelectingPhotos { document.endPhotoSelection() }
                else { document.beginPhotoSelection() }
            } label: {
                Label(document.isSelectingPhotos ? T("Done", "完成", "完成") : T("Select", "选择", "選擇"),
                      systemImage: document.isSelectingPhotos ? "checkmark" : "checkmark.circle")
            }
            .disabled(!document.isSelectingPhotos && filtered.isEmpty)
            .accessibilityIdentifier("library.select")
        }
        if document.isSelectingPhotos {
            MobileLibraryToolbarItem(vertical: verticalToolbar) {
                let all = selected.count == filtered.count && !filtered.isEmpty
                Button {
                    if all { document.clearPhotoSelection() }
                    else { document.selectAllPhotos(gridSnapshot.ids) }
                } label: {
                    Label(all ? T("Clear selection", "清空选择", "清空選擇") : T("Select all", "全选", "全選"), systemImage: all ? "xmark.square" : "checkmark.rectangle.stack")
                }
                .disabled(filtered.isEmpty).accessibilityIdentifier("library.select-all")
            }
            if !selected.isEmpty {
                ToolbarItemGroup(placement: .bottomBar) { selectionActions }
            }
        } else {
            MobileLibraryToolbarItem(vertical: verticalToolbar) {
                Menu {
                    Section {
                        Menu(T("Sort by capture date", "拍摄时间排序", "拍攝時間排序"), systemImage: "arrow.up.arrow.down") {
                            filterOption(T("Oldest first", "正序（最早在前）", "正序（最早在前）"), selected: !newestFirst) { newestFirst = false }
                            filterOption(T("Newest first", "倒序（最新在前）", "倒序（最新在前）"), selected: newestFirst) { newestFirst = true }
                        }
                        .accessibilityIdentifier("library.sort-order")
                        Menu(T("Photo shape", "照片比例", "照片比例"), systemImage: "aspectratio") {
                            filterOption(T("Square", "正方形", "正方形"), selected: squareThumbnails) { squareThumbnails = true }
                            filterOption(T("Original ratio", "原始比例", "原始比例"), selected: !squareThumbnails) { squareThumbnails = false }
                        }
                        Menu(T("Thumbnail size", "缩略图大小", "縮略圖大小"), systemImage: "square.grid.3x3") {
                            ForEach(LibraryThumbnailSize.allCases, id: \.self) { size in
                                filterOption(size.title, selected: thumbnailSize == size) { thumbnailSize = size }
                            }
                        }
                    }
                    Section {
                        Button(T("Search file names", "搜索文件名", "搜尋檔案名"), systemImage: "magnifyingglass") {
                            if showingSearch { searchFocused = true }
                            else { showingSearch = true }
                        }
                        Toggle(T("RAW only", "仅显示 RAW", "僅顯示 RAW"), isOn: Binding(
                            get: { rawOnly }, set: { rawOnly = $0; if $0 { formatFilter = nil } }))
                        Menu(T("Format", "格式", "格式"), systemImage: "doc") {
                            filterOption(T("All formats", "所有格式", "所有格式"), selected: formatFilter == nil && !rawOnly) { formatFilter = nil; rawOnly = false }
                            ForEach(availableFormats, id: \.self) { format in
                                filterOption(format, selected: formatFilter == format) { formatFilter = format; rawOnly = false }
                            }
                        }.accessibilityIdentifier("library.format-filter").disabled(availableFormats.isEmpty)
                        Menu(T("Rating", "星级", "星級"), systemImage: "star") {
                            ForEach(0...5, id: \.self) { rating in
                                filterOption(rating == 0 ? T("All ratings", "全部星级", "全部星級") : T("At least \(rating) stars", "至少 \(rating) 星", "至少 \(rating) 星"), selected: minimumRating == rating) {
                                    minimumRating = rating
                                }
                            }
                        }.accessibilityIdentifier("library.rating-filter")
                        Menu(T("Flag", "旗标", "旗標"), systemImage: "flag") {
                            filterOption(T("All flags", "全部旗标", "全部旗標"), selected: flagFilter == "all") { flagFilter = "all" }
                            filterOption(T("Unflagged", "无旗标", "無旗標"), selected: flagFilter == "none") { flagFilter = "none" }
                            filterOption(T("Pick", "保留", "保留"), selected: flagFilter == "pick") { flagFilter = "pick" }
                            filterOption(T("Reject", "淘汰", "淘汰"), selected: flagFilter == "reject") { flagFilter = "reject" }
                        }.accessibilityIdentifier("library.flag-filter")
                        if hasFilters {
                            Button(T("Clear filters", "清除筛选", "清除篩選"), systemImage: "arrow.counterclockwise") {
                                rawOnly = false; formatFilter = nil; minimumRating = 0; flagFilter = "all"
                            }
                        }
                    }
                    Section {
                        Button(T("Settings", "设置", "設定"), systemImage: "gearshape") { settings = .init(folded: phoneHingeClosed == true) }
                        Button(T("About Silverphase", "关于 Silverphase", "關於 Silverphase"), systemImage: "info.circle") { about = .init(folded: phoneHingeClosed == true) }
                            .accessibilityIdentifier("library.about")
                    }
                } label: {
                    Label(T("Library menu", "图库菜单", "圖庫選單"), systemImage: hasFilters ? "ellipsis.circle.fill" : "ellipsis.circle")
                }
                .accessibilityValue(hasFilters ? T("Filtered", "已筛选", "已篩選") : "")
                .accessibilityIdentifier("library.menu")
            }
            if #available(iOS 27.1, *), verticalToolbar {
                ToolbarItem(placement: .bottomBar) { cameraButton() }
                    .axisBehavior(.verticalPreferred)
                    .sharedBackgroundVisibility(.hidden)
            } else if !usesProminentCamera {
                if #available(iOS 26, *) {
                    ToolbarItem(placement: .bottomBar) { cameraButton() }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .bottomBar) { cameraButton() }
                }
            }
        }
    }

    private var inlineLibraryHeading: ToolbarItem<String, some View> {
        ToolbarItem(id: "library.inline-heading", placement: .topBarLeading) {
            LibraryHeaderTitle(hasPhoto: document.libraryReadError == nil && !filtered.isEmpty,
                               live: liveHeading, compact: true)
        }
    }

    private func filterOption(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    @ViewBuilder private var selectionActions: some View {
        Button(T("Edit", "编辑", "編輯"), systemImage: "slider.horizontal.3") { open(selected) }
            .accessibilityIdentifier("library.edit-selected")
        Button(T("Export", "导出", "匯出"), systemImage: "square.and.arrow.up") {
            exportRequest = LibraryExportRequest(ids: selected.map(\.id))
        }.accessibilityIdentifier("library.export-selected")
        Menu {
            Button(T("Copy edits", "复制编辑项", "複製編輯項"), systemImage: "doc.on.doc") {
                if let photo = selected.first { requestCopy(photo) }
            }.disabled(selected.count != 1)
            Button(T("Paste to \(selected.count) selected", "粘贴到所选 \(selected.count) 张", "貼到所選 \(selected.count) 張"), systemImage: "doc.on.doc") { document.pasteSettings() }
                .disabled(document.settingsClipboard == nil)
            Button(EditPresetCopy.menu, systemImage: "slider.horizontal.3") {
                presetRequest = document.presetRequest(for: document.selectedPhotoIDs, source: selected.count == 1 ? selected.first : nil)
            }.accessibilityIdentifier("presets.library-selected")
            Button(T("Export Originals", "导出原始文件", "匯出原始檔案"), systemImage: "square.and.arrow.up.on.square") {
                originalIDs = selected.map(\.id)
            }.accessibilityIdentifier("library.export-originals")
            ratingMenu(ids: document.selectedPhotoIDs)
            Button(T("Remove from Library", "从图库删除", "從圖庫刪除"), systemImage: "trash", role: .destructive) { requestDeletion(document.selectedPhotoIDs) }
        } label: {
            Label(T("More batch actions", "更多批量操作", "更多批量操作"), systemImage: "ellipsis")
        }
        .accessibilityIdentifier("library.selection-menu")
    }

    private func ratingMenu(ids: Set<UUID>) -> some View {
        Group {
            Menu(T("Rating", "评分", "評分"), systemImage: "star") {
                ForEach(0...5, id: \.self) { rating in
                    Button(rating == 0 ? T("Clear rating", "清除评分", "清除評分") : T("\(rating) stars", "\(rating) 星", "\(rating) 星")) { document.markPhotos(ids, rating: rating) }
                }
            }
            Button(T("Pick", "保留", "保留"), systemImage: "flag.fill") { document.markPhotos(ids, flag: "pick") }
            Button(T("Reject", "淘汰", "淘汰"), systemImage: "flag.slash") { document.markPhotos(ids, flag: "reject") }
            Button(T("Clear flag", "清除旗标", "清除旗標")) { document.markPhotos(ids, flag: "none") }
        }
    }
}


private struct LibraryPhotoDetailRequest: Identifiable {
    let id: UUID
    var entryImage: CGImage? = nil
    var entryRadius: CGFloat = 0
}
private enum LibraryThumbnailSize: String, CaseIterable {
    case small = "小", medium = "中", large = "大"

    /// The stored `rawValue` stays as it was — it is what `@AppStorage` already
    /// holds for anybody who chose a size — so the menu asks for a title rather
    /// than drawing the raw value.
    @MainActor var title: String {
        switch self {
        case .small: T("Small", "小", "小")
        case .medium: T("Medium", "中", "中")
        case .large: T("Large", "大", "大")
        }
    }

    func minimumWidth(regular: Bool) -> CGFloat {
        switch self {
        case .small: regular ? 105 : 72
        case .medium: regular ? 138 : 96
        case .large: regular ? 190 : 146
        }
    }
}

private struct LibraryEditorRequest: Identifiable {
    let id = UUID()
    let firstID: UUID
    let ids: [UUID]?
}
// Each presentation owns its sheet, including the camera's full-screen review.
private struct OriginalFileSharing: ViewModifier {
    let document: MobileDocument
    @Binding var ids: [UUID]
    @State private var batch: MobileOriginalExport?

    func body(content: Content) -> some View {
        content
            .task(id: ids) {
                guard !ids.isEmpty else { return }
                defer { ids = [] }
                do {
                    batch = try await document.prepareOriginalExport(ids: ids)
                } catch is CancellationError {
                    return
                } catch {
                    document.error = error.localizedDescription
                }
            }
            .sheet(item: $batch) { files in
                ActivitySheet(urls: files.urls, originals: files)
            }
    }
}

private struct LibraryExportRequest: Identifiable { let id = UUID(); let ids: [UUID] }

/// Duo's shared rail owns vertical placement; iPad and older phones use the
/// same browsing and selection controls in their navigation toolbar.
private struct LibraryHeaderBar<Header: View>: ViewModifier {
    @ViewBuilder var header: () -> Header

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .scrollEdgeEffectStyle(.automatic, for: .top)
                .safeAreaBar(edge: .top, spacing: 0, content: header)
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) {
                header().background(.ultraThinMaterial)
            }
        }
    }
}

private struct LibraryCameraButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var prominent: Bool

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let diameter: CGFloat = prominent ? 64 : 48
        let orange = LinearGradient(
            colors: [Color(red: 1, green: 0.29, blue: 0.02),
                     Color(red: 0.95, green: 0.55, blue: 0.17)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        let label = configuration.label
            .font(.system(size: prominent ? 27 : 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .opacity(isEnabled ? 1 : 0.45)
            .background(orange, in: Circle())
            .overlay {
                Circle().strokeBorder(LinearGradient(
                    colors: [Color(red: 1, green: 0.88, blue: 0.56).opacity(0.55),
                             .clear,
                             Color(red: 1, green: 0.81, blue: 0.42).opacity(0.45)],
                    startPoint: .top, endPoint: .bottom
                ), lineWidth: 1)
                .allowsHitTesting(false)
            }
            .contentShape(Circle())

        if #available(iOS 26, *) {
            label.glassEffect(.regular.interactive(isEnabled), in: .circle)
        } else {
            label
                .brightness(configuration.isPressed ? -0.08 : 0)
        }
    }
}

private struct MobileLibraryToolbarItem<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .topBarTrailing
    var vertical: Bool
    @ViewBuilder var content: () -> Content
    @ToolbarContentBuilder var body: some ToolbarContent {
        if #available(iOS 27.1, *), vertical {
            ToolbarItem(placement: .topBarLeading) { content().labelStyle(.iconOnly) }
                .axisBehavior(.verticalPreferred)
        } else {
            ToolbarItem(placement: placement) { content().labelStyle(.iconOnly) }
        }
    }
}

private struct LibraryFormatBadge: View {
    let identifier: String?
    let original: URL
    @State private var detectedIdentifier: String?

    var body: some View {
        LabeledContent(T("Original format", "原片格式", "原片格式"), value: MobileImageMetadata.formatBadge(for: identifier ?? detectedIdentifier) ?? T("Unknown", "未知", "未知"))
            .task(id: original) {
                guard identifier == nil else { return }
                detectedIdentifier = await Task.detached(priority: .utility) {
                    MobileImageMetadata.storedTypeIdentifier(original)
                }.value
            }
    }
}


/// Stores collection work outside SwiftUI's layout updates. A new filter can
/// reuse the chronological ordering, while a frame/selection change needs neither.
@MainActor final class LibraryGridCache {
    struct Key: Equatable {
        let documentID: ObjectIdentifier
        let photosRevision: UInt64
        let dateRevision: UInt64
        let newestFirst: Bool
        let minimumRating: Int
        let flag: String
        let rawOnly: Bool
        let format: String?
        let search: String

        fileprivate var order: Order {
            Order(documentID: documentID, photosRevision: photosRevision, dateRevision: dateRevision, newestFirst: newestFirst)
        }
    }

    fileprivate struct Order: Equatable {
        let documentID: ObjectIdentifier
        let photosRevision: UInt64
        let dateRevision: UInt64
        let newestFirst: Bool
    }

    struct Snapshot {
        let key: Key
        let photos: [MobilePhoto]
        let formats: [String]
        let legacyDateIDs: [UUID]
        let newestPhoto: MobilePhoto?
        let ids: [UUID]
        let indexes: [UUID: Int]
    }

    private var ordering: Order?
    private var ordered: [MobilePhoto] = []
    private var formatList: [String] = []
    private var legacyDateIDs: [UUID] = []
    private var newest: MobilePhoto?
    private var formatsKey: (documentID: ObjectIdentifier, revision: UInt64)?
    private var last: (key: Key, value: Snapshot)?

    func snapshot(records: [MobilePhoto], key: Key, date: (MobilePhoto) -> Date,
                  format: (MobilePhoto) -> String?, isRAW: (MobilePhoto) -> Bool) -> Snapshot {
        if let last, last.key == key { return last.value }
        if formatsKey?.documentID != key.documentID || formatsKey?.revision != key.photosRevision {
            formatList = Set(records.compactMap(format)).sorted()
            legacyDateIDs = records.filter { $0.libraryDate == nil }.map(\.id)
            formatsKey = (key.documentID, key.photosRevision)
        }
        if ordering != key.order {
            let dated = records.map { ($0, date($0)) }
            ordered = dated.sorted { lhs, rhs in
                key.newestFirst ? lhs.1 > rhs.1 : lhs.1 < rhs.1
            }.map { $0.0 }
            newest = dated.reversed().max(by: { $0.1 < $1.1 })?.0
            ordering = key.order
        }
        let photos = ordered.filter { photo in
            photo.rating >= key.minimumRating && (key.flag == "all" || photo.flag == key.flag) &&
                (!key.rawOnly || isRAW(photo)) && (key.format == nil || format(photo) == key.format) &&
                (key.search.isEmpty || photo.name.localizedStandardContains(key.search))
        }
        let ids = photos.map(\.id)
        let indexes = ids.enumerated().reduce(into: [UUID: Int]()) { $0[$1.element] = $1.offset }
        let value = Snapshot(key: key, photos: photos, formats: formatList, legacyDateIDs: legacyDateIDs,
                             newestPhoto: newest, ids: ids, indexes: indexes)
        last = (key, value)
        return value
    }
}

struct LibraryMasonryViewport: Equatable {
    static let scrollStep: CGFloat = 128
    var width: CGFloat = 0
    var top: CGFloat = 0
    var height: CGFloat = 0

    init() {}

    init(_ geometry: ScrollGeometry) {
        width = geometry.containerSize.width
        // Quantize scrolling updates; the overscan keeps cells mounted well
        // before they enter the screen, including during fast momentum scrolling.
        top = (max(0, geometry.visibleRect.minY) / Self.scrollStep).rounded(.down) * Self.scrollStep
        height = geometry.visibleRect.height
    }

    var mountRange: ClosedRange<CGFloat> {
        let margin = max(140, height * 0.35)
        return max(0, top - margin)...(top + height + margin + Self.scrollStep)
    }

    var prefetchRange: ClosedRange<CGFloat> {
        let margin = max(480, height * 1.5)
        return max(0, top - margin)...(top + height + margin + Self.scrollStep)
    }
}

/// Value-only layout: place each photo on the shortest column (left wins ties),
/// in the already-filtered capture order. Reserve every frame up front, but
/// instantiate only nearby views, so decoding cannot shift the layout.
struct LibraryMasonryPlan {
    static let inset: CGFloat = 6
    static let gap: CGFloat = 4
    static let radius: CGFloat = 4

    struct Tile: Identifiable {
        let id: UUID
        let index: Int
        let frame: CGRect
    }

    let width: CGFloat
    let height: CGFloat
    let columnCount: Int
    let tiles: [Tile]
    private let columns: [[Tile]]

    init(width: CGFloat, minimumWidth: CGFloat, photos: [(id: UUID, aspect: CGFloat)], square: Bool = false) {
        self.width = max(0, width)
        let inset = square ? Self.gap : Self.inset
        let available = max(1, width - 2 * inset)
        let count = max(1, Int((available + Self.gap) / (minimumWidth + Self.gap)))
        columnCount = count
        let tileWidth = (available - CGFloat(count - 1) * Self.gap) / CGFloat(count)
        var bottom = Array(repeating: CGFloat.zero, count: count)
        var columns = Array(repeating: [Tile](), count: count)
        var ordered: [Tile] = []
        ordered.reserveCapacity(photos.count)
        for (index, photo) in photos.enumerated() {
            var column = square ? index % count : 0
            if !square {
                for candidate in bottom.indices where bottom[candidate] < bottom[column] { column = candidate }
            }
            let aspect = !square && (0.000001...1_000_000).contains(photo.aspect) ? photo.aspect : 1
            let frame = CGRect(x: inset + CGFloat(column) * (tileWidth + Self.gap),
                               y: bottom[column], width: tileWidth, height: tileWidth / aspect)
            let tile = Tile(id: photo.id, index: index, frame: frame)
            ordered.append(tile)
            columns[column].append(tile)
            bottom[column] = frame.maxY + Self.gap
        }
        self.columns = columns
        tiles = ordered
        height = max(0, (bottom.max() ?? 0) - Self.gap)
    }

    func tiles(in range: ClosedRange<CGFloat>) -> [Tile] {
        var result: [Tile] = []
        for column in columns {
            let start = Self.firstIndex(count: column.count) { column[$0].frame.maxY >= range.lowerBound }
            let end = Self.firstIndex(count: column.count) { column[$0].frame.minY > range.upperBound }
            if start < end { result.append(contentsOf: column[start..<end]) }
        }
        // Preserve capture order for accessibility and deterministic identity.
        return result.sorted { $0.index < $1.index }
    }

    func prioritizedTiles(near viewport: LibraryMasonryViewport) -> [Tile] {
        let top = viewport.top
        let bottom = top + viewport.height + LibraryMasonryViewport.scrollStep
        func distance(_ tile: Tile) -> CGFloat {
            max(0, top - tile.frame.maxY, tile.frame.minY - bottom)
        }
        return tiles(in: viewport.prefetchRange).sorted {
            let a = distance($0), b = distance($1)
            return a == b ? $0.index < $1.index : a < b
        }
    }

    func firstVisibleIndex(at y: CGFloat) -> Int? {
        guard !tiles.isEmpty else { return nil }
        if let hit = tiles(in: y...y).max(by: {
            if $0.frame.minY == $1.frame.minY { return $0.index > $1.index }
            return $0.frame.minY < $1.frame.minY
        }) {
            return hit.index
        }
        let anchor = Self.firstIndex(count: tiles.count) { tiles[$0].frame.minY >= y }
        if anchor < tiles.count { return anchor }
        return tiles.indices.last
    }

    private static func firstIndex(count: Int, where predicate: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = low + (high - low) / 2
            if predicate(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

@MainActor private final class LibraryMasonryCache {
    private struct Cached {
        let key: LibraryGridCache.Key
        let width: CGFloat
        let minimumWidth: CGFloat
        let plan: LibraryMasonryPlan
    }
    private var recent: [Bool: Cached] = [:]

    func plan(snapshot: LibraryGridCache.Snapshot, width: CGFloat, minimumWidth: CGFloat, square: Bool) -> LibraryMasonryPlan {
        guard width > LibraryMasonryPlan.inset * 2 else {
            return LibraryMasonryPlan(width: width, minimumWidth: minimumWidth, photos: [])
        }
        if let last = recent[square], last.key == snapshot.key,
           last.width == width, last.minimumWidth == minimumWidth {
            return last.plan
        }
        let photos = snapshot.photos.map { photo in
            let source = photo.sourceAspect.isFinite && photo.sourceAspect > 0 ? photo.sourceAspect : 1
            let size = photo.geometry.outputSize(for: CGSize(width: source * 1000, height: 1000))
            return (id: photo.id, aspect: size.width / max(1, size.height))
        }
        let plan = LibraryMasonryPlan(width: width, minimumWidth: minimumWidth, photos: photos, square: square)
        recent[square] = Cached(key: snapshot.key, width: width, minimumWidth: minimumWidth, plan: plan)
        return plan
    }
}



struct LibraryThumbnailRequest: Hashable, Sendable {
    let original: URL
    let preview: URL
    let version: Int
    var pixelEdge: Int = 224
    var rawSourceID: UUID?

    var cacheKey: NSString { "\(original.absoluteString)\n\(preview.absoluteString)\n\(version)\n\(pixelEdge)" as NSString }
}

@MainActor @Observable final class LibraryThumbnailEntry {
    var image: CGImage?
    @ObservationIgnored var hasResult = false

    init(fallback: CGImage?) { self.image = fallback }
}

private actor LibraryThumbnailDecoder {
    func decode(_ request: LibraryThumbnailRequest) -> CGImage? {
        autoreleasepool {
            guard !Task.isCancelled else { return nil }
            if let preview = Self.decode(request.preview, edge: request.pixelEdge, embeddedFirst: false) { return preview }
            guard !Task.isCancelled else { return nil }
            guard let id = request.rawSourceID else {
                return Self.decode(request.original, edge: request.pixelEdge, embeddedFirst: true)
            }
            if let cached = Self.decode(MobileLibraryPreview.sourceThumbnail(id), edge: request.pixelEdge, embeddedFirst: false) {
                return cached
            }
            // Extract once at the grid ceiling, even on a small grid. An
            // embedded preview may itself be smaller; keep that fast path.
            guard !Task.isCancelled,
                  let image = Self.decode(request.original, edge: LibraryThumbnailSizePolicy.maximumEdge, embeddedFirst: true),
                  !Task.isCancelled else { return nil }
            MobileLibraryPreview.enqueueSourceThumbnail(image, id: id, original: request.original)
            return image
        }
    }

    static func decode(_ url: URL, edge: Int, embeddedFirst: Bool) -> CGImage? {
        let source = embeddedFirst
            ? CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            : MobileLibraryPreview.cachedImageSource(at: url)
        guard let source else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        let embedded = embeddedFirst ? CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) : nil
        if let embedded, max(embedded.width, embedded.height) >= edge * 9 / 10 { return embedded }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        // Keep an embedded RAW preview even if it is smaller than the display
        // tier; only files without a preview take the slower fallback.
        if embeddedFirst, let embedded, let type = CGImageSourceGetType(source),
           UTType(type as String)?.conforms(to: .rawImage) == true { return embedded }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) ?? embedded
    }
}

/// The grid reads decoded pixels synchronously, but file probing and ImageIO
/// work stay off the main actor. An edit keeps the same photo's last good
/// bitmap until its new preview is ready; no other photo can supply a fallback.
@MainActor final class LibraryThumbnailCache {
    // Max 48 small, temporary first frames while the normal display tier
    // decodes. Keep the first row resident even with a wide prefetch window.
    private final class LaunchRasters: @unchecked Sendable {
        // NSCache supports concurrent access; keys and images are immutable.
        let images = NSCache<NSURL, CGImage>()
        init() { images.totalCostLimit = 16 * 1024 * 1024 }
    }
    private let launch = LaunchRasters()

    @discardableResult
    func preheat(_ index: MobileLibraryPreview.LaunchIndex, photos: [MobilePhoto],
                 settings: MobileDocument.LibraryPreviewRendering) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) { [launch] in
            guard !index.tiles.isEmpty else { return }
            let ids = Set(index.tiles.map(\.id))
            var records: [UUID: MobilePhoto] = [:]
            for photo in photos where ids.contains(photo.id) {
                records[photo.id] = photo
                if records.count == ids.count { break }
            }
            for tile in index.tiles {
                guard let photo = records[tile.id] else { continue }
                autoreleasepool {
                    let key = MobileLibraryPreview.url(photo: photo, cropRemapsEffects: settings.cropRemapsEffects,
                        diBlueCompensation: settings.diBlueCompensation, rawDecodeSharpening: settings.rawDecodeSharpening,
                        rawDecodeLocalContrast: settings.rawDecodeLocalContrast, decoderVersion: index.decoders?[tile.id] ?? tile.decoder ?? "unavailable")
                    let image = LibraryThumbnailDecoder.decode(key, edge: 224, embeddedFirst: false)
                        ?? LibraryThumbnailDecoder.decode(MobileLibraryPreview.sourceThumbnail(tile.id), edge: 224, embeddedFirst: false)
                    if let image {
                        launch.images.setObject(image, forKey: key as NSURL, cost: image.bytesPerRow * image.height)
                    }
                }
            }
        }
    }

    private let decoded = NSCache<NSString, LibraryThumbnailEntry>()
    private let previous = NSCache<NSURL, CGImage>()
    private let lastPreviewBySource = NSCache<NSURL, NSURL>()
    private final class EntryReference {
        weak var value: LibraryThumbnailEntry?
        init(_ value: LibraryThumbnailEntry) { self.value = value }
    }
    private final class PreparedRequest {
        let value: LibraryThumbnailRequest
        init(_ value: LibraryThumbnailRequest) { self.value = value }
    }
    private var liveEntries: [NSString: EntryReference] = [:]
    private let prepared = NSCache<NSURL, PreparedRequest>()
    private let decoders = [LibraryThumbnailDecoder(), LibraryThumbnailDecoder()]
#if DEBUG
    private var testDecode: (@Sendable (LibraryThumbnailRequest) async -> CGImage?)?
#endif
    private final class PendingLoad {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: Set<UUID> = []
        init(token: UUID, task: Task<Void, Never>) { self.token = token; self.task = task }
    }
    private var pending: [LibraryThumbnailRequest: PendingLoad] = [:]
    private var nextLane = 0
    private var scrolling = false
    private struct Refinement {
        let request: LibraryThumbnailRequest
        let entry: LibraryThumbnailEntry
        let raster: CGImage
    }
    private var deferred: [Refinement] = []

    func setScrolling(_ active: Bool) {
        guard scrolling != active else { return }
        scrolling = active
        if !active {
            let ready = deferred
            deferred.removeAll(keepingCapacity: true)
            for item in ready { publish(item) }
        }
    }

    private func accept(_ item: Refinement) {
        // A first usable image may appear immediately. Do not replace an
        // existing preview with another framing while the finger is moving.
        guard scrolling, item.entry.image != nil else { publish(item); return }
        if deferred.count == 8 { deferred.removeFirst().entry.hasResult = false }
        deferred.append(item)
    }

    private func publish(_ item: Refinement) {
        let cost = item.raster.bytesPerRow * item.raster.height
        let preview = item.request.preview as NSURL
        launch.images.removeObject(forKey: preview)
        item.entry.image = item.raster
        if latest.object(forKey: item.request.original as NSURL) == item.request.cacheKey {
            previous.setObject(item.raster, forKey: preview, cost: cost)
            lastPreviewBySource.setObject(preview, forKey: item.request.original as NSURL)
        }
        let prior = prepared.object(forKey: preview)?.value
        if prior == nil || prior?.version != item.request.version || (prior?.pixelEdge ?? 0) <= item.request.pixelEdge {
            prepared.setObject(PreparedRequest(item.request), forKey: preview)
        }
        decoded.setObject(item.entry, forKey: item.request.cacheKey, cost: cost)
    }

    init() {
        decoded.totalCostLimit = 64 * 1024 * 1024
        decoded.countLimit = 1024
        latest.countLimit = 1024
        lastPreviewBySource.countLimit = 1024
        prepared.countLimit = 1024
        previous.totalCostLimit = 16 * 1024 * 1024
    }

    #if DEBUG
    // Hold completions independently of machine speed, then release them
    // after cancellation. This exercises exactly the production pending-map
    // and waiter code (only ImageIO itself is replaced by a controlled fixture).
    private actor CancellationProbe {
        private var blocked = true
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var finished: Set<Int> = []

        func decode(_ request: LibraryThumbnailRequest) async -> CGImage? {
            if blocked { await withCheckedContinuation { continuations.append($0) } }
            guard !Task.isCancelled else { return nil }
            finished.insert(request.version)
            return CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }

        func release() {
            blocked = false
            let ready = continuations; continuations.removeAll()
            for continuation in ready { continuation.resume() }
        }

        func completed() -> Set<Int> { finished }
    }

    static func cancellationCheck() async -> Bool {
        let probe = CancellationProbe(), cache = LibraryThumbnailCache()
        cache.testDecode = { await probe.decode($0) }
        func request(_ index: Int) -> LibraryThumbnailRequest {
            let url = URL.temporaryDirectory.appendingPathComponent("thumbnail-cancel-\(index)")
            return LibraryThumbnailRequest(original: url, preview: url, version: index)
        }
        func waitFor(_ ready: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !ready(), ContinuousClock.now < deadline { await Task.yield() }
            return ready()
        }
        // Two subscribers share one decode. Abandoning one cannot evict the
        // thumbnail still needed by its onscreen cell.
        var all: [Task<Void, Never>] = []
        let source = request(0)
        let first = Task { await cache.load(source) }
        let second = Task { await cache.load(source) }
        all += [first, second]
        var valid = await waitFor { cache.pending[source]?.waiters.count == 2 }
        first.cancel()
        if valid { valid = await waitFor { cache.pending[source]?.waiters.count == 1 } }
        // Twenty windows discarded before completion; pending work is bounded
        // by the current window instead of accumulating with distance.
        for window in 0..<20 where valid {
            let requests = (1...12).map { request(window * 12 + $0) }
            let jobs = requests.map { item in Task { await cache.load(item) } }
            all += jobs
            valid = await waitFor { cache.pending.count == 13 }
            jobs.forEach { $0.cancel() }
            if valid { valid = await waitFor { cache.pending.count == 1 } }
        }
        let latest = request(241)
        let final = Task { await cache.load(latest) }; all.append(final)
        if valid { valid = await waitFor { cache.pending.count == 2 } }
        // Discard 240 obsolete requests. Only the surviving shared request
        // and the destination may publish when the decoder is unblocked.
        await probe.release()
        for job in all { await job.value }
        let completed = await probe.completed()
        return valid && cache.pending.isEmpty && completed == [0, 241]
            && cache.entry(for: source).image != nil && cache.entry(for: latest).image != nil
            && (1...240).allSatisfy { cache.entry(for: request($0)).image == nil }
    }

    static func scrollingHandoffCheck() -> Bool {
        func raster(_ width: Int, _ height: Int) -> CGImage? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let preview = raster(8, 12), let refined = raster(32, 44) else { return false }
        let original = URL.temporaryDirectory.appendingPathComponent("handoff-source")
        let request = LibraryThumbnailRequest(original: original, preview: original, version: 1)
        let cache = LibraryThumbnailCache()
        let entry = cache.entry(for: request)

        cache.setScrolling(true)
        cache.accept(Refinement(request: request, entry: entry, raster: preview))
        guard entry.image === preview else { return false }
        cache.accept(Refinement(request: request, entry: entry, raster: refined))
        guard entry.image === preview else { return false }
        cache.decoded.removeAllObjects()
        guard cache.entry(for: request) === entry else { return false }
        cache.setScrolling(false)
        return entry.image === refined && NativeLibraryGrid.rasterHandoffCheck(request, cache: cache)
    }
    #endif

    func transitionImage(for original: URL) -> CGImage? {
        lastPreviewBySource.object(forKey: original as NSURL).flatMap { previous.object(forKey: $0) }
    }

    func preparedRequest(matching request: LibraryThumbnailRequest) -> LibraryThumbnailRequest? {
        guard let candidate = prepared.object(forKey: request.preview as NSURL)?.value,
              candidate.original == request.original, candidate.version == request.version,
              candidate.pixelEdge >= request.pixelEdge,
              decoded.object(forKey: candidate.cacheKey)?.image != nil ||
                liveEntries[candidate.cacheKey]?.value?.image != nil else { return nil }
        return candidate
    }

    func entry(for request: LibraryThumbnailRequest) -> LibraryThumbnailEntry {
        let key = request.cacheKey
        if let entry = decoded.object(forKey: key) ?? liveEntries[key]?.value { return entry }
        let preview = request.preview as NSURL
        let seed = request.version == 0 ? launch.images.object(forKey: preview) : nil
        let fallback = previous.object(forKey: preview) ?? seed
        let entry = LibraryThumbnailEntry(fallback: fallback)
        // Cache eviction must not disconnect a visible SwiftUI tile from the
        // async decoder's completion. Keep one identity while it's observed.
        if liveEntries.count >= 2048 { liveEntries = liveEntries.filter { $0.value.value != nil } }
        liveEntries[key] = EntryReference(entry)
        decoded.setObject(entry, forKey: key, cost: fallback.map { $0.bytesPerRow * $0.height } ?? 0)
        return entry
    }

    func loadVisible(_ request: LibraryThumbnailRequest, entry: LibraryThumbnailEntry) async {
        for attempt in 0..<3 {
            guard !Task.isCancelled, !entry.hasResult else { return }
            if attempt > 0 {
                do { try await Task.sleep(for: .milliseconds(150 * attempt)) } catch { return }
            }
            await load(request)
            if entry.image != nil { return }
        }
    }

    func load(_ request: LibraryThumbnailRequest) async {
        guard !Task.isCancelled else { return }
        let entry = entry(for: request)
        guard !entry.hasResult else { return }
        let job: PendingLoad
        if let current = pending[request] {
            job = current
        } else {
            let lane = decoders[nextLane]
            nextLane = (nextLane + 1) % decoders.count
            let token = UUID()
#if DEBUG
            let testDecode = self.testDecode
#endif
            let task = Task(priority: .userInitiated) { [weak self] in
                let raster: CGImage?
#if DEBUG
                if let testDecode { raster = await testDecode(request) }
                else { raster = await lane.decode(request) }
#else
                raster = await lane.decode(request)
#endif
                guard let self, pending[request]?.token == token else { return }
                defer { pending[request] = nil }
                guard !Task.isCancelled, let raster else { return }
                entry.hasResult = true
                accept(Refinement(request: request, entry: entry, raster: raster))
            }
            job = PendingLoad(token: token, task: task)
            pending[request] = job
            latest.setObject(request.cacheKey, forKey: request.original as NSURL)
        }
        let waiter = UUID()
        job.waiters.insert(waiter)
        let token = job.token
        let task = job.task
        // Visible cells and prefetch can share a decode. Cancel only when
        // *all* have abandoned it, so reused cells cannot leave thousands
        // of obsolete requests waiting ahead of the current viewport.
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in self?.releaseWaiter(waiter, request: request, token: token) }
        }
        releaseWaiter(waiter, request: request, token: token)
    }

    private func releaseWaiter(_ waiter: UUID, request: LibraryThumbnailRequest, token: UUID) {
        guard let job = pending[request], job.token == token else { return }
        job.waiters.remove(waiter)
        if job.waiters.isEmpty {
            pending[request] = nil
            job.task.cancel()
        }
    }

    private let latest = NSCache<NSURL, NSString>()

    func prepare(_ requests: [LibraryThumbnailRequest]) async {
        await withTaskGroup(of: Void.self) { group in
            var remaining = requests.makeIterator()
            for _ in decoders.indices {
                guard let next = remaining.next() else { break }
                group.addTask { await self.load(next) }
            }
            for await _ in group {
                guard !Task.isCancelled, let next = remaining.next() else {
                    group.cancelAll()
                    break
                }
                group.addTask { await self.load(next) }
            }
        }
    }
}

enum LibraryThumbnailSizePolicy {
    static let maximumEdge = 768

    static func normalized(_ aspect: CGFloat) -> CGFloat {
        aspect.isFinite && aspect >= 0.000001 && aspect <= 1_000_000 ? aspect : 1
    }

    static func pixelEdge(size: CGSize, scale: CGFloat, squareAspect: CGFloat?) -> Int {
        let points = max(size.width, size.height)
        let aspect = normalized(squareAspect ?? 1)
        let crop = squareAspect == nil ? 1 : max(aspect, 1 / aspect)
        let wanted = points * max(1, scale) * crop
        guard wanted.isFinite, wanted > 0 else { return 224 }
        return [224, 320, 448, 576, maximumEdge].first { CGFloat($0) >= wanted } ?? maximumEdge
    }
}

enum LibraryEntryTilePolicy {
    static func canAnimate(_ tile: CGRect, within bounds: CGRect) -> Bool {
        let visible = tile.intersection(bounds)
        return !visible.isNull && visible.width >= 8 && visible.height >= 8
    }
}

/// Access to live UIKit coordinates without publishing a SwiftUI update per frame.
@MainActor private final class NativeLibraryGridStore {
    weak var view: UICollectionView?
    var layout: NativeLibraryLayout? { view?.collectionViewLayout as? NativeLibraryLayout }

    func visibleFrames() -> [UUID: CGRect] {
        guard let view, let window = view.window, let plan = layout?.plan else { return [:] }
        return Dictionary(uniqueKeysWithValues: view.indexPathsForVisibleItems.compactMap { indexPath in
            guard plan.tiles.indices.contains(indexPath.item), let cell = view.cellForItem(at: indexPath) else { return nil }
            return (plan.tiles[indexPath.item].id, cell.convert(cell.bounds, to: window))
        })
    }

    func revealIfOutsideViewport(_ index: Int, animated: Bool) {
        guard let view, let plan = layout?.plan, plan.tiles.indices.contains(index) else { return }
        let frame = plan.tiles[index].frame
        let insets = view.adjustedContentInset
        let viewportTop = view.contentOffset.y + insets.top
        let viewportHeight = max(0, view.bounds.height - insets.top - insets.bottom)
        let viewportBottom = viewportTop + viewportHeight
        let overlap = min(viewportBottom, frame.maxY) - max(viewportTop, frame.minY)
        guard overlap < 8 else { return }
        let y: CGFloat
        if frame.minY < viewportTop || frame.height >= viewportHeight {
            y = frame.minY - insets.top
        } else {
            y = frame.maxY - view.bounds.height + insets.bottom
        }
        scroll(to: y, in: view, animated: animated)
    }

    func reveal(_ index: Int) {
        guard let view, let plan = layout?.plan, plan.tiles.indices.contains(index) else { return }
        scroll(to: plan.tiles[index].frame.minY - view.adjustedContentInset.top, in: view, animated: false)
    }

    private func scroll(to offsetY: CGFloat, in view: UICollectionView, animated: Bool) {
        let inset = view.adjustedContentInset
        let top = -inset.top
        let bottom = max(top, view.contentSize.height + inset.bottom - view.bounds.height)
        let y = min(bottom, max(top, offsetY))
        guard abs(view.contentOffset.y - y) > 0.5 else { return }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: animated)
    }
}

@MainActor private final class NativeLibraryLayout: UICollectionViewLayout {
    var builder: ((CGFloat) -> LibraryMasonryPlan)?
    private(set) var plan: LibraryMasonryPlan?
    private var horizontalMargins = UIEdgeInsets.zero

    func updateHorizontalMargins(left: CGFloat, right: CGFloat) {
        guard left != horizontalMargins.left || right != horizontalMargins.right else { return }
        horizontalMargins.left = left
        horizontalMargins.right = right
        invalidateLayout()
    }

    override func prepare() {
        super.prepare()
        guard let bounds = collectionView?.bounds else { return }
        let width = max(0, bounds.width - horizontalMargins.left - horizontalMargins.right)
        guard width > 0 else { return }
        if plan?.width != width { plan = builder?(width) }
    }

    func update(_ builder: @escaping (CGFloat) -> LibraryMasonryPlan) {
        self.builder = builder
        plan = nil
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: plan?.height ?? 0)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        // Content offset changes the viewport, not the waterfall layout.
        collectionView?.bounds.width != newBounds.width
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let plan, !rect.isEmpty else { return [] }
        return plan.tiles(in: rect.minY...rect.maxY).map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let plan, plan.tiles.indices.contains(indexPath.item) else { return nil }
        return attributes(plan.tiles[indexPath.item])
    }

    private func attributes(_ tile: LibraryMasonryPlan.Tile) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: tile.index, section: 0))
        attributes.frame = tile.frame.offsetBy(dx: horizontalMargins.left, dy: 0)
        return attributes
    }
}

/// UIKit owns vertical momentum, viewport and cell reuse. SwiftUI is used only
/// inside a visible cell and for the existing surrounding toolbar.
private struct NativeLibraryGrid: UIViewControllerRepresentable {
    let snapshot: LibraryGridCache.Snapshot
    let square: Bool
    let contentBounds: CGRect
    let minimumWidth: CGFloat
    let store: NativeLibraryGridStore
    let thumbnails: LibraryThumbnailCache
    let previewRevision: UInt64
    let previewRendering: MobileDocument.LibraryPreviewRendering
    let selectionEnabled: Bool
    let selected: Set<UUID>
    let displayScale: CGFloat
    let headerBottom: CGFloat?
    let bottomControls: CGFloat
    let onVisibleDay: (MobilePhoto) -> Void
    let plan: (CGFloat, CGFloat) -> LibraryMasonryPlan
    let request: (MobilePhoto, CGSize) -> LibraryThumbnailRequest
    let rememberStart: ([LibraryThumbnailRequest]) -> Void
    let tileContent: (MobilePhoto) -> AnyView
    let tileMenu: (MobilePhoto) -> UIMenu
    let onMoving: (Bool) -> Void
    let onRest: (LibraryMasonryViewport, UUID?) -> Void
    let commitSelection: (Set<UUID>) -> Void

    static let reuseID = "library-native-thumbnail"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> NativeLibraryGridController {
        let layout = NativeLibraryLayout()
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.allowsSelection = false
        view.selfSizingInvalidation = .disabled
        view.accessibilityIdentifier = "library.native-grid"
        view.automaticallyAdjustsScrollIndicatorInsets = false
        view.register(TileCell.self, forCellWithReuseIdentifier: Self.reuseID)
        let coordinator = context.coordinator
        coordinator.view = view
        view.dataSource = coordinator
        view.delegate = coordinator
        view.addSubview(coordinator.selectionProbe)
        store.view = view
        return NativeLibraryGridController(collection: view)
    }

    func updateUIViewController(_ controller: NativeLibraryGridController, context: Context) {
        controller.collection.accessibilityValue = square ? "square" : "original"
        controller.updateInsets(contentBounds: contentBounds, headerBottom: headerBottom, bottomControls: bottomControls)
        context.coordinator.update(self)
    }

    static func dismantleUIViewController(_ controller: NativeLibraryGridController, coordinator: Coordinator) {
        coordinator.stop()
        controller.detachScrollEdge()
        if coordinator.parent.store.view === controller.collection {
            coordinator.parent.store.view = nil
        }
    }

#if DEBUG
    static func rasterHandoffCheck(_ request: LibraryThumbnailRequest, cache: LibraryThumbnailCache) -> Bool {
        let cell = TileCell(frame: .zero)
        cell.bindRaster(request, cache: cache, cornerRadius: 0)
        cell.key = CellKey(request: request, selectionEnabled: false, selected: false, raw: true,
                           rating: 0, flag: "none", locked: false, size: .zero, square: true)
        guard let view = cell.backgroundView as? UIImageView, let initial = view.image else { return false }
        let next = LibraryThumbnailRequest(original: request.original, preview: request.preview, version: 2)
        cell.bindRaster(next, cache: cache, cornerRadius: 0)
        guard view.image === initial else { return false }
        let other = LibraryThumbnailRequest(original: request.original.appendingPathExtension("other"),
                                            preview: request.preview.appendingPathExtension("other"), version: 0)
        cell.bindRaster(other, cache: cache, cornerRadius: 0)
        defer { cell.prepareForReuse() }
        return view.image == nil
    }
#endif

    private struct CellKey: Equatable {
        let request: LibraryThumbnailRequest
        let selectionEnabled: Bool
        let selected: Bool
        let raw: Bool
        let rating: Int
        let flag: String
        let locked: Bool
        let size: CGSize
        let square: Bool
    }
    private final class TileCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
        fileprivate var key: CellKey?
        fileprivate var menuProvider: (() -> UIMenu?)?
        private let rasterView = UIImageView()
        private let markBadges = MobileLibraryMarkBadges()
        private var rasterEntry: LibraryThumbnailEntry?
        private var loadingRaster: Task<Void, Never>?

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            contentView.clipsToBounds = true
            rasterView.contentMode = .scaleAspectFill
            rasterView.clipsToBounds = true
            rasterView.layer.cornerCurve = .continuous
            rasterView.isUserInteractionEnabled = false
            rasterView.accessibilityElementsHidden = true
            backgroundView = rasterView
            rasterView.addSubview(markBadges)
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The actual UICollectionView frame is the only owner of image
            // edges. SwiftUI owns controls, never raster position or scale.
            rasterView.frame = bounds
            markBadges.frame = rasterView.bounds
        }

        func bindBadges(raw: Bool, rating: Int, flag: String, locked: Bool) {
            markBadges.bind(format: raw ? "RAW" : nil, rating: rating, flag: flag, locked: locked)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let key, let menu = menuProvider?() else { return nil }
            return UIContextMenuConfiguration(identifier: key.request.original.absoluteString as NSString,
                                              previewProvider: nil) { _ in menu }
        }

        private func cardPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            guard let key, let id = configuration.identifier as? String,
                  id == key.request.original.absoluteString, rasterView.window != nil else { return nil }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(roundedRect: rasterView.bounds, cornerRadius: rasterView.layer.cornerRadius)
            return UITargetedPreview(view: rasterView, parameters: parameters)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            cardPreview(for: configuration)
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
            cardPreview(for: configuration)
        }

        func bindRaster(_ request: LibraryThumbnailRequest, cache: LibraryThumbnailCache, cornerRadius: CGFloat) {
            rasterView.layer.cornerRadius = cornerRadius
            let entry = cache.entry(for: request)
            guard rasterEntry !== entry else { return }
            // A decoder probe can re-key a visible photo while its new
            // JPEG is still on disk. Never clear that view between the two
            // rasters. A different photo must start with its own pixels.
            let samePhoto = key?.request.original == request.original
            loadingRaster?.cancel()
            rasterEntry = entry
            observeRaster(entry, keepDisplayed: samePhoto)
            loadingRaster = Task(priority: .userInitiated) {
                await cache.loadVisible(request, entry: entry)
            }
        }

        private func observeRaster(_ entry: LibraryThumbnailEntry, keepDisplayed: Bool = false) {
            let raster = withObservationTracking { entry.image } onChange: { [weak self, weak entry] in
                Task { @MainActor in
                    guard let self, let entry, self.rasterEntry === entry else { return }
                    self.observeRaster(entry)
                }
            }
            if keepDisplayed && raster == nil { return }
            guard rasterView.image?.cgImage !== raster else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rasterView.image = raster.map { UIImage(cgImage: $0) }
            CATransaction.commit()
        }

        override func preferredLayoutAttributesFitting(
            _ layoutAttributes: UICollectionViewLayoutAttributes
        ) -> UICollectionViewLayoutAttributes {
            // The waterfall plan owns the frame, not the hosted raster or badges.
            layoutAttributes
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            key = nil
            menuProvider = nil
            loadingRaster?.cancel()
            loadingRaster = nil
            rasterEntry = nil
            rasterView.image = nil
            markBadges.clear()
            contentConfiguration = nil
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        fileprivate var parent: NativeLibraryGrid
        weak var view: UICollectionView?
        let selectionProbe = LibrarySelectionGesture.Probe()
        private var initialized = false
        private var warmTask: Task<Void, Never>?
        private var restTask: Task<Void, Never>?
        private var headingTask: Task<Void, Never>?
        private var lastWarmBand: CGFloat?
        private var lastWarmWidth: CGFloat?
        private var lastBoundWidth: CGFloat?
        private var touching = false
        private var lastDateSample: CFTimeInterval = 0
        private var lastDateID: UUID?

        init(_ parent: NativeLibraryGrid) { self.parent = parent }

        func stop() {
            warmTask?.cancel()
            restTask?.cancel()
            headingTask?.cancel()
            selectionProbe.detach()
        }

        func update(_ next: NativeLibraryGrid) {
            guard let view, let layout = view.collectionViewLayout as? NativeLibraryLayout else { return }
            let shapeChanged = initialized && next.square != parent.square
            let anchor = shapeChanged ? layout.plan.flatMap { $0.firstVisibleIndex(at: viewport(view).top) } : nil
            let change = !initialized || next.snapshot.key != parent.snapshot.key ||
                next.minimumWidth != parent.minimumWidth || shapeChanged
            let orderChanged = !initialized || next.snapshot.ids != parent.snapshot.ids
            let widthChanged = view.bounds.width != lastBoundWidth || next.contentBounds.width != parent.contentBounds.width
            lastBoundWidth = view.bounds.width
            let refresh = change || widthChanged || next.previewRevision != parent.previewRevision || next.selected != parent.selected
                || next.selectionEnabled != parent.selectionEnabled || next.displayScale != parent.displayScale
                || next.previewRendering != parent.previewRendering
            parent = next; initialized = true
            if change {
                layout.update { [weak self] width in
                    guard let self else { return LibraryMasonryPlan(width: width, minimumWidth: 96, photos: []) }
                    return parent.plan(width, parent.minimumWidth)
                }
            }
            if orderChanged { view.reloadData() }
            if refresh {
                view.layoutIfNeeded()
                if let anchor { parent.store.reveal(anchor) }
                for path in view.indexPathsForVisibleItems {
                    configure(view.cellForItem(at: path), at: path)
                }
                lastWarmBand = nil
                lastDateID = nil
                warmAroundViewport()
                scheduleRest()
            }
            selectionProbe.configuration = LibrarySelectionGesture(enabled: parent.selectionEnabled, ids: parent.snapshot.ids,
                frames: [:], framesProvider: { [weak self] in self?.selectionFrames() ?? [:] },
                selection: parent.selected, commit: parent.commitSelection)
            selectionProbe.attach()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.snapshot.photos.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NativeLibraryGrid.reuseID, for: indexPath)
            configure(cell, at: indexPath)
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
            configure(cell, at: indexPath)
            warmAroundViewport()
            if !touching { scheduleRest() }
        }

        private func configure(_ cell: UICollectionViewCell?, at indexPath: IndexPath) {
            guard let cell = cell as? TileCell, let plan = parent.store.layout?.plan,
                  plan.tiles.indices.contains(indexPath.item), parent.snapshot.photos.indices.contains(indexPath.item) else { return }
            let frame = plan.tiles[indexPath.item].frame
            let photo = parent.snapshot.photos[indexPath.item]
            let request = parent.request(photo, frame.size)
            cell.bindRaster(request, cache: parent.thumbnails, cornerRadius: parent.square ? 0 : LibraryMasonryPlan.radius)
            let id = photo.id
            cell.menuProvider = { [weak self] in
                guard let self, self.parent.snapshot.photos.indices.contains(indexPath.item) else { return nil }
                let current = self.parent.snapshot.photos[indexPath.item]
                return current.id == id ? self.parent.tileMenu(current) : nil
            }
            let key = CellKey(request: request, selectionEnabled: parent.selectionEnabled,
                selected: parent.selected.contains(photo.id), raw: photo.isRAWSource,
                rating: photo.rating, flag: photo.flag, locked: photo.isProtectedFromDeletion, size: frame.size, square: parent.square)
            guard key != cell.key else { return }
            cell.key = key
            cell.bindBadges(raw: key.raw, rating: key.rating, flag: key.flag, locked: key.locked)
            let tileContent = parent.tileContent(photo)
            UIView.performWithoutAnimation {
                cell.contentConfiguration = UIHostingConfiguration { tileContent }.margins(.all, 0)
            }
        }

        private func selectionFrames() -> [UUID: CGRect] {
            guard let view, let plan = parent.store.layout?.plan else { return [:] }
            return Dictionary(uniqueKeysWithValues: view.indexPathsForVisibleItems.compactMap { path in
                guard plan.tiles.indices.contains(path.item), let cell = view.cellForItem(at: path) else { return nil }
                return (plan.tiles[path.item].id, cell.convert(cell.bounds, to: selectionProbe))
            })
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            touching = true; restTask?.cancel(); parent.onMoving(true)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            warmAroundViewport()
            updateHeading()
        }

        private func updateHeading(force: Bool = false) {
            let time = CACurrentMediaTime()
            // Only the date label observes this; UIKit cells and the parent
            // SwiftUI gallery never redraw to reflect the date while scrolling.
            guard force || time - lastDateSample >= 1.0 / 20 else { return }
            lastDateSample = time
            guard let view, let plan = parent.store.layout?.plan,
                  let index = plan.firstVisibleIndex(at: viewport(view).top),
                  parent.snapshot.photos.indices.contains(index) else { return }
            let photo = parent.snapshot.photos[index]
            guard force || lastDateID != photo.id else { return }
            lastDateID = photo.id
            headingTask?.cancel()
            // Programmatic offsets can call this during UIKit layout. Do not
            // invalidate the SwiftUI header while that layout is on the stack.
            headingTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                parent.onVisibleDay(photo)
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { endScroll() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { endScroll() }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { endScroll() }

        private func endScroll() {
            touching = false; parent.onMoving(false); scheduleRest()
        }

        private func viewport(_ view: UICollectionView) -> LibraryMasonryViewport {
            var result = LibraryMasonryViewport()
            let inset = view.adjustedContentInset
            result.width = parent.store.layout?.plan?.width ?? 0
            result.top = max(0, view.contentOffset.y + inset.top)
            result.height = max(0, view.bounds.height - inset.top - inset.bottom)
            return result
        }

        private func warmAroundViewport() {
            guard let view, let plan = parent.store.layout?.plan, view.bounds.width > 0 else { return }
            let window = viewport(view)
            let warmStep = LibraryMasonryViewport.scrollStep * 2
            let band = (window.top / warmStep).rounded(.down)
            guard lastWarmBand != band || lastWarmWidth != window.width else { return }
            lastWarmBand = band; lastWarmWidth = window.width
            warmTask?.cancel()
            warmTask = Task(priority: .userInitiated) { [weak self] in
                guard let self, !Task.isCancelled else { return }
                // Coalesce scroll callbacks and avoid hashing photos inside
                // UIScrollViewDelegate while UIKit commits a frame.
                await Task.yield()
                guard !Task.isCancelled else { return }
                let requests = plan.prioritizedTiles(near: window).compactMap { tile in
                    guard parent.snapshot.photos.indices.contains(tile.index),
                          parent.snapshot.photos[tile.index].id == tile.id else { return nil }
                    return parent.request(parent.snapshot.photos[tile.index], tile.frame.size)
                } as [LibraryThumbnailRequest]
                if band == 0 { parent.rememberStart(requests) }
                await parent.thumbnails.prepare(requests)
            }
        }

        private func scheduleRest() {
            guard !touching, let view, view.window != nil else { return }
            restTask?.cancel()
            restTask = Task { [weak self, weak view] in
                guard let self, let view, !Task.isCancelled, !touching,
                      let plan = parent.store.layout?.plan else { return }
                let window = viewport(view)
                let id = plan.firstVisibleIndex(at: window.top).map { plan.tiles[$0].id }
                updateHeading(force: true)
                parent.onRest(window, id)
            }
        }
    }
}

@MainActor @Observable private final class LibraryLiveHeading {
    var day: Int?
}

private struct LibraryHeaderTitle: View {
    let hasPhoto: Bool
    let live: LibraryLiveHeading
    var compact = false

    var body: some View {
        let day = live.day
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            Text(verbatim: "Silverphase")
                .font(compact ? .headline : .title2.bold())
                .lineLimit(1)
                .accessibilityIdentifier("library.brand")
                .accessibilityAddTraits(.isHeader)
            if hasPhoto {
                Text(dateText(day))
                    .font(compact ? EditorDesign.caption : .subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .modifier(AdjustmentNumberTransition(value: day.map(Double.init), fractionDigits: 0))
                    .accessibilityIdentifier("library.visible-date")
            }
        }
        .padding(.horizontal, compact ? 0 : EditorDesign.contentInset)
        .padding(.vertical, compact ? 0 : EditorDesign.unit)
        .fixedSize(horizontal: compact, vertical: false)
    }

    private func dateText(_ day: Int?) -> String {
        guard let day else { return T("Date unknown", "日期未知", "日期未知") }
        return T("\(day / 10000)-\(day / 100 % 100)-\(day % 100)",
                 "\(day / 10000)年\(day / 100 % 100)月\(day % 100)日",
                 "\(day / 10000)年\(day / 100 % 100)月\(day % 100)日")
    }
}

/// The collection owns scrolling; the original SwiftUI safeAreaBar owns
/// the heading and its system scroll-edge treatment in both layout modes.
@MainActor private final class NativeLibraryGridController: UIViewController {
    let collection: UICollectionView
    private var contentBounds = CGRect.zero
    private var headerBottom: CGFloat?
    private var bottomControls: CGFloat = 0
    private weak var scrollObserver: UIViewController?
    private struct SafeGeometry: Equatable {
        let top: CGFloat
        let bottom: CGFloat
        let left: CGFloat
        let right: CGFloat
    }
    private var lastGeometry: SafeGeometry?
    private var safeGeometryTask: Task<Void, Never>?

    init(collection: UICollectionView) {
        self.collection = collection
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = collection
        collection.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            collection.topEdgeEffect.style = .automatic
            collection.bottomEdgeEffect.isHidden = true
        }
    }

    func updateInsets(contentBounds: CGRect, headerBottom: CGFloat?, bottomControls: CGFloat) {
        guard contentBounds != self.contentBounds || headerBottom != self.headerBottom || bottomControls != self.bottomControls else { return }
        self.contentBounds = contentBounds
        self.headerBottom = headerBottom
        self.bottomControls = bottomControls
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Reserve scroll room, not a fixed backdrop. The first row starts
        // below the real heading but can scroll under it and the status area.
        let origin = view.convert(view.bounds.origin, to: view.window)
        let scale = max(1, view.traitCollection.displayScale)
        func pixelInset(_ x: CGFloat) -> CGFloat { (max(0, x) * scale).rounded() / scale }
        let top = pixelInset((headerBottom ?? contentBounds.minY) - origin.y)
        let left = pixelInset(contentBounds.minX - origin.x)
        let right = pixelInset(origin.x + view.bounds.width - contentBounds.maxX)
        let bottom = pixelInset((view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom) + bottomControls)
        let geometry = SafeGeometry(top: top, bottom: bottom, left: left, right: right)
        let host = navigationController?.topViewController ?? parent
        guard geometry != lastGeometry || (host !== self && scrollObserver !== host) else { return }
        lastGeometry = geometry
        safeGeometryTask?.cancel()
        // Insets, scroll indicators, navigation observation and content
        // offsets all invalidate UIKit margins. Never update them from the
        // layout callback that reads those margins.
        safeGeometryTask = Task { [weak self, weak host] in
            guard let self, !Task.isCancelled else { return }
            // The Duo rail settles after the first layout. Commit the new
            // column count here so cached cells don't fly across the grid.
            UIView.performWithoutAnimation {
                applySafeGeometry(geometry, host: host)
                collection.layoutIfNeeded()
            }
        }
    }

    private func applySafeGeometry(_ geometry: SafeGeometry, host: UIViewController?) {
        (collection.collectionViewLayout as? NativeLibraryLayout)?
            .updateHorizontalMargins(left: geometry.left, right: geometry.right)
        let insets = UIEdgeInsets(top: geometry.top, left: 0, bottom: geometry.bottom, right: 0)
        if collection.contentInset != insets {
            let atTop = collection.contentOffset.y <= -collection.adjustedContentInset.top + 1
            collection.contentInset = insets
            collection.verticalScrollIndicatorInsets = insets
            let target = -collection.adjustedContentInset.top
            if atTop, !collection.isTracking, !collection.isDragging, !collection.isDecelerating,
               abs(collection.contentOffset.y - target) > 0.5 {
                collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: target), animated: false)
            }
        }
        if let host, host !== self, scrollObserver !== host {
            if let previous = scrollObserver, previous.contentScrollView(for: .top) === collection {
                previous.setContentScrollView(nil, for: .top)
            }
            host.setContentScrollView(collection, for: .top)
            scrollObserver = host
        }
    }

    func detachScrollEdge() {
        safeGeometryTask?.cancel()
        if let host = scrollObserver, host.contentScrollView(for: .top) === collection {
            host.setContentScrollView(nil, for: .top)
        }
        scrollObserver = nil
    }
}

private struct LibraryBottomEdgeTreatment: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.scrollEdgeEffectHidden(true, for: .bottom) }
        else { content }
    }
}


#if DEBUG && targetEnvironment(simulator)
/// A UI test keeps this private store for both launches. A distinct run
/// gets an empty suite, while the installed app's camera choices stay intact.
private struct CameraPreferenceFixture: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if let raw = ProcessInfo.processInfo.environment["SILVERPHASE_TEST_CAMERA_PREFERENCES"],
           let token = UUID(uuidString: raw),
           let defaults = UserDefaults(suiteName: "Silverphase.CameraPreferences.QA.\(token.uuidString)") {
            content.defaultAppStorage(defaults)
        } else {
            content
        }
    }
}
#endif
