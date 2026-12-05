#if SILVERPHASE_APP && DEBUG
import ImageIO
import Network
import Observation
import SwiftUI

/// One shared notification surface for the card grid and its photo viewer.
struct MobileCameraTransferNotice: View {
    let card: MobileTetherWiFiCardState
    var isCovered = false

    var body: some View {
        MobileNotificationCenter(notification: message, isCovered: isCovered, dismiss: card.dismissBatchProgress)
    }

    private var message: MobileNotification? {
        guard let batch = card.batchProgress else { return nil }
        let total = batch.total, succeeded = batch.succeeded, finished = batch.finished
        if batch.completed {
            let failed = total - succeeded
            let imported = T("Imported \(succeeded) of \(total) photos",
                             "已导入 \(succeeded)／\(total) 张照片", "已匯入 \(succeeded)／\(total) 張相片")
            guard failed > 0 else { return .init(id: batch.resultID, style: .success, title: imported) }
            let detail = T("\(failed) failed and remain selected for retry.",
                           "\(failed) 张未导入，仍保留勾选，可重试。", "\(failed) 張未匯入，仍保留勾選，可重試。")
            return .init(id: batch.resultID, style: succeeded == 0 ? .failure : .warning, title: imported, detail: detail)
        }
        let stage: MobileOperationProgress.Stage = card.savingCurrentFile ? .copying : .receiving
        let scope = batch.supportsBackground
            ? T("Can continue in background", "可在后台继续", "可在背景繼續")
            : T("Keep app open", "请保持应用在前台", "請保持 App 在前景")
        let detail = [scope, stage.title, "\(min(total, finished + 1)) / \(total)", batch.filename]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return .init(id: batch.id, style: .progress,
            title: T("Importing from Camera", "正在从相机导入", "正在從相機匯入"),
            detail: detail, fraction: Double(finished) / Double(max(1, total)))
    }
}

struct MobileCameraImportButton: View {
    let card: MobileTetherWiFiCardState
    let canImport: Bool
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(T("Import Selected", "导入所选", "匯入已選"), systemImage: "square.and.arrow.down", action: action)
            .tint(.primary)
            .disabled(!canImport || card.importing || card.selected.isEmpty)
            .accessibilityValue(T("\(card.selected.count) selected", "已选 \(card.selected.count) 张", "已選 \(card.selected.count) 張"))
            .accessibilityIdentifier(identifier)
    }
}

/// The grid and detail use the same confirmation and batch snapshot.
private struct MobileCameraImportChoice: ViewModifier {
    let card: MobileTetherWiFiCardState
    @Binding var plan: MobileCameraImportPlan?
    let save: @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool

    func body(content: Content) -> some View {
        content.alert(T("Choose Import Format", "选择导入格式", "選擇匯入格式"),
            isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }), presenting: plan
        ) { batch in
            Button(T("RAW Preferred", "RAW 优先", "RAW 優先")) { card.importSelection(batch, preference: .raw, save) }
                .keyboardShortcut(.defaultAction)
            Button(T("Camera JPEG or HEIF Preferred", "相机直出优先", "相機直出優先")) {
                card.importSelection(batch, preference: .cameraRendered, save)
            }
            Button(T("Cancel", "取消", "取消"), role: .cancel) {}
        } message: { batch in
            let raw = counts(batch, .raw), rendered = counts(batch, .cameraRendered)
            let rawLine = T("RAW preferred: \(raw)", "RAW 优先：\(raw)", "RAW 優先：\(raw)")
            let renderedLine = T("Camera original preferred: \(rendered)", "相机直出优先：\(rendered)", "相機直出優先：\(rendered)")
            let note = T("Single-format photos keep their original format.", "单格式照片按原格式导入。", "單格式相片依原格式匯入。")
            Text([rawLine, renderedLine, note].joined(separator: "\n"))
        }
    }

    private func counts(_ batch: MobileCameraImportPlan, _ preference: MobileCameraImportPreference) -> String {
        let formats = batch.targets(preference).map { MobileTetherPhotoFormat.fromFilename($0.photo.name) }
        return [MobileTetherPhotoFormat.raw, .jpeg, .heif, .other].compactMap { format in
            let count = formats.count { $0 == format }
            guard count > 0 else { return nil }
            let label = format.badge ?? T("Other", "其他", "其他")
            return "\(count.formatted()) \(label)"
        }.joined(separator: " · ")
    }
}

extension View {
    @MainActor func cameraImportChoice(card: MobileTetherWiFiCardState, plan: Binding<MobileCameraImportPlan?>,
                            save: @escaping @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool) -> some View {
        modifier(MobileCameraImportChoice(card: card, plan: plan, save: save))
    }
}

/// Debug-only camera catalogue. The Sony lab uses explicit system accessory authorization.
@MainActor
struct MobileTetherWiFiCardBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var filter = MobileTetherCatalogueFilter()
    @AppStorage("mobile.cameraLibrary.squareThumbnails") private var squareThumbnails = true
    @AppStorage("mobile.cameraLibrary.thumbnailSize") private var thumbnailSize = LibraryThumbnailSize.medium
    @State private var filterDate = Date()
    @State private var choosingDate = false
    @State private var importPlan: MobileCameraImportPlan?
    @Environment(\.displayScale) private var displayScale
    @State private var nativeGrid = NativeLibraryGridStore()
    @State private var unusedLocalCache = LibraryThumbnailCache()
    @State private var phoneWindowSize: CGSize = .zero
    @State private var hingeClosed: Bool?
    @State private var film: String
    @State private var selecting = false
    @State private var detail: CameraCardDetailRoute?
    @State private var detailReturnID: UInt64?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct CameraCardDetailRoute: Identifiable {
        let id: UInt64
        let frames: [UInt64: CGRect]
        let backdrop: UIImage?
        let seed: CGImage?
    }
    @State private var host = ""
    @State private var card = MobileTetherWiFiCardState()
    let canImport: Bool
    let onFile: @MainActor (URL, String, String, MobileImportedPhotoMarks) async -> Bool

    init(canImport: Bool, initialFilm: String = MobileCameraRecipe.defaultFilmID,
         onFile: @escaping @MainActor (URL, String, String, MobileImportedPhotoMarks) async -> Bool) {
        self.canImport = canImport
        self._film = State(initialValue: initialFilm)
        self.onFile = onFile
    }

    private var displayed: [MobileTetherWiFiPhoto] { card.catalogue(for: filter.day).filter(filter.includes) }
    private var displayedSelection: Set<UInt64> { Set(displayed.map(\.id)).intersection(card.selected) }
    private var hiddenSelectionCount: Int { card.selected.count - displayedSelection.count }
    private var selectableDisplayedIDs: Set<UInt64> {
        Set(displayed.lazy.map(\.id)).subtracting(card.imported)
    }

    private var visibleDetailFrames: [UInt64: CGRect] {
        Dictionary(uniqueKeysWithValues: nativeGrid.visibleFrames().map { (Self.recordID($0.key), $0.value) })
    }

    var body: some View {
            VStack(spacing: 0) {
                if !card.connected {
                    Form {
                        Section {
                            if MobileSonyCameraLink.enabled {
                                Button(T("Add Sony Camera", "添加索尼相机", "加入 Sony 相機")) { card.connectSony(reuse: false) }
                                    .disabled(card.connecting || scenePhase != .active)
                                    .accessibilityIdentifier("tether.sony-add")
                                Button(T("Reconnect Sony Camera", "重连索尼相机", "重新連線 Sony 相機")) { card.connectSony(reuse: true) }
                                    .disabled(card.connecting || scenePhase != .active)
                                    .accessibilityIdentifier("tether.sony-reconnect")
                            } else {
                            TextField(T("Camera IPv4 address", "相机 IPv4 地址", "相機 IPv4 位址"), text: $host)
                                .keyboardType(.numbersAndPunctuation)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .disabled(card.connecting)
                                .accessibilityIdentifier("tether.wifi-host")
                            Button(T("Connect", "连接", "連線")) { card.connect(host) }
                                .disabled(card.connecting || scenePhase != .active || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .accessibilityIdentifier("tether.wifi-connect")
                            }
                            if card.connecting {
                                ProgressView(card.connectionStage ?? T("Connecting…", "正在连接…", "正在連線…"))
                            }
                        } header: {
                            Text(T("Experimental Wi-Fi Direct", "试验性 Wi-Fi 直连", "實驗性 Wi-Fi 直連"))
                        } footer: {
                            if MobileSonyCameraLink.enabled {
                                Text(T("On the camera, open Smartphone Connection. Choose your camera in the iOS picker, then allow Wi-Fi and Local Network access. This reads photos from slot 1 and does not change or delete any files.",
                                       "在相机上打开「智能手机连接」。在 iOS 弹窗选择相机，然后允许加入 Wi-Fi 和访问本地网络。只读取卡槽 1 的照片，不修改或删除文件。",
                                       "在相機開啟「智慧型手機連線」，在 iOS 視窗選擇相機，再允許加入 Wi-Fi 與存取區域網路。只讀取插槽 1 的相片，不修改或刪除檔案。"))
                            } else {
                            Text(T("Join the camera’s Wi-Fi in iOS Settings, then enter its IP address. Allow Local Network access when asked. This reads photos only; it does not change the camera or its card.",
                                   "先在 iOS 设置中加入相机的 Wi-Fi，再输入相机 IP。出现提示时允许「本地网络」权限。此功能只读取照片，不修改相机或存储卡。",
                                   "先在 iOS 設定中加入相機的 Wi-Fi，再輸入相機 IP。出現提示時允許「區域網路」權限。這項功能只讀取照片，不修改相機或記憶卡。"))
                            }
                        }
                        if MobileSonyCameraLink.enabled {
                            Section {
                                Label(T("Photos will appear here after the card is read.",
                                        "读卡成功后，就可以在这里选照片。", "讀取記憶卡後，就可以在這裡選相片。"),
                                      systemImage: "photo.on.rectangle")
                                    .foregroundStyle(.secondary)
                            } header: {
                                Text(T("Select Photos", "选照片", "選擇相片"))
                            }
                        }
                        if let error = card.error { Text(error).foregroundStyle(.red) }
                    }
                } else {
                    photoBrowser
                }
            }
            .background(MobileStyle.canvas.ignoresSafeArea())
            .background {
                ProcessBarGeometryProbe(windowSizeChanged: { phoneWindowSize = $0 },
                                        hingeChanged: { hingeClosed = $0 })
                    .allowsHitTesting(false)
            }
            .navigationTitle(selecting ? T("\(card.selected.count) selected", "已选 \(card.selected.count) 张", "已選 \(card.selected.count) 張") :
                T("Camera Library", "相机图库", "相機圖庫"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(card.importing || card.savingCurrentFile)
            .toolbar {
                if card.connected {
                    MobileLibraryToolbarItem(vertical: usesSideToolbar) {
                        LibrarySelectionModeButton(selecting: selecting, canSelect: !displayed.isEmpty) {
                            selecting.toggle()
                        }
                        .disabled(card.importing)
                        .accessibilityIdentifier("tether.wifi-selection-mode")
                    }
                    if selecting {
                        MobileLibraryToolbarItem(vertical: usesSideToolbar) { selectVisibleButton }
                    } else {
                        MobileLibraryToolbarItem(vertical: usesSideToolbar) { libraryMenu }
                    }
                    if #available(iOS 26, *), !usesSideToolbar {
                        ToolbarSpacer(.flexible, placement: .bottomBar)
                    }
                    LibraryTransferToolbarItem(id: "camera.native-import", vertical: usesSideToolbar) {
                        MobileCameraImportButton(card: card, canImport: canImport,
                                                 identifier: "tether.wifi-card-import") {
                            card.prepareImport(choose: { importPlan = $0 }, save: saveSelection)
                        }
                    }
                }
            }
        .overlay {
            if detail == nil { MobileCameraTransferNotice(card: card, isCovered: choosingDate || importPlan != nil) }
        }
        // Same presentation choreography as MobileLibrary: suppress the
        // system's cover animation and let the shared detail canvas do it.
        .fullScreenCover(item: $detail, onDismiss: {
            if let id = detailReturnID,
               let index = gridItems(displayed).firstIndex(where: { $0.id == id }) {
                nativeGrid.revealIfOutsideViewport(index, animated: !reduceMotion)
            }
        }) { route in
            MobileTetherPhotoDetail(card: card, initialID: route.id, filter: filter,
                                    canImport: canImport, gridFrames: route.frames,
                                    gridBackdrop: route.backdrop, entryImage: route.seed,
                                    onBrowse: { detailReturnID = $0 },
                                    onDismiss: { closeDetail() }) { url, name, marks in
                await onFile(url, name, film, marks)
            }
            .interactiveDismissDisabled()
        }
#if targetEnvironment(simulator)
        .task {
            if ProcessInfo.processInfo.arguments.contains("--camera-shared-gallery-fixture") {
                card.installSimulatorFixture()
            }
        }
#endif
        .onChange(of: card.connected) { _, connected in
            if !connected { importPlan = nil; filter = .init(); closeDetail(); selecting = false }
        }
        .sheet(isPresented: $choosingDate) { datePicker }
        .cameraImportChoice(card: card, plan: $importPlan, save: saveSelection)
        .onChange(of: filter.day) { _, day in card.selectDate(day) }
        .onChange(of: filter) {
            card.cancelPageSearch(unless: filter)
            Task { @MainActor in nativeGrid.reveal(0) }
        }
        .onDisappear { if detail == nil { card.disconnect() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { card.enterBackground() }
            else if phase == .active { card.enterForeground() }
        }
    }

    private func saveSelection(_ url: URL, _ name: String, _ marks: MobileImportedPhotoMarks) async -> Bool {
        await onFile(url, name, film, marks)
    }

    private var usesSideToolbar: Bool {
        libraryUsesSystemSideToolbar(window: phoneWindowSize, hingeClosed: hingeClosed)
    }

    private var selectVisibleButton: some View {
        let all = !selectableDisplayedIDs.isEmpty && selectableDisplayedIDs.isSubset(of: card.selected)
        return LibrarySelectionScopeButton(allSelected: all,
            canSelect: !card.importing && !selectableDisplayedIDs.isEmpty,
            selectLabel: T("Select loaded photos", "全选已加载照片", "全選已載入相片"),
            clearLabel: T("Clear visible selection", "清除当前选择", "清除目前選擇")) {
            card.toggleVisibleSelection(selectableDisplayedIDs)
        }
        .accessibilityIdentifier("tether.wifi-select-visible")
    }

    private var photoBrowser: some View {
        let candidates = displayed
        let items = gridItems(candidates)
        let waitingForShape = items.count < candidates.count
        let geometryWork = waitingForShape
            ? candidates.dropFirst(items.count).prefix(24).map(\.id) : []
        return VStack(spacing: 0) {
            browserStatus
            if let day = filter.day, card.dateLoading {
                ProgressView(T("Reading photos for \(day.formatted(date: .abbreviated, time: .omitted))…",
                               "正在读取 \(day.formatted(date: .abbreviated, time: .omitted)) 的照片…",
                               "正在讀取 \(day.formatted(date: .abbreviated, time: .omitted)) 的相片…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let day = filter.day, let failure = card.dateError {
                ContentUnavailableView {
                    Label(T("Couldn’t Read This Date", "无法读取该日期", "無法讀取該日期"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button(T("Retry", "重试", "重試")) { card.selectDate(day) }
                }
            } else if let error = card.error, items.isEmpty {
                ContentUnavailableView(error, systemImage: "wifi.exclamationmark")
            } else if items.isEmpty, waitingForShape || card.hasMore(for: filter.day) {
                ProgressView(waitingForShape
                    ? T("Preparing original ratios…", "正在读取照片比例…", "正在讀取相片比例…")
                    : T("Reading Camera Card…", "正在读取相机卡…", "正在讀取相機記憶卡…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: card.pageRevision) {
                        if !waitingForShape && detail == nil { card.loadMore(matching: filter) }
                    }
            } else if items.isEmpty {
                ContentUnavailableView(
                    filter.isActive ? T("No Matching Photos", "没有符合筛选的照片", "沒有符合篩選的相片") :
                        T("No Supported Photos", "没有可导入的照片", "沒有可匯入的相片"),
                    systemImage: "photo.on.rectangle.angled")
            } else {
                GeometryReader { proxy in
                    cameraGrid(items, bounds: proxy.frame(in: .global), waitingForShape: waitingForShape)
                }
            }
        }
        .task(id: geometryWork) { card.prepareGridGeometry(geometryWork) }
        .accessibilityIdentifier("tether.wifi-card-grid")
    }

    @ViewBuilder private var browserStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if MobileSonyCameraLink.enabled { Text(T("Slot 1", "卡槽 1", "插槽 1")) }
                if filter.format != .all { Text(formatTitle(filter.format)) }
                if let day = filter.day { Text(day.formatted(date: .abbreviated, time: .omitted)) }
            }
            if hiddenSelectionCount > 0 {
                Text(T("\(hiddenSelectionCount) selected outside this filter. Import includes them.",
                       "另有 \(hiddenSelectionCount) 项选中内容不在当前筛选里，导入时也会包含。",
                       "另有 \(hiddenSelectionCount) 個已選項目不在目前篩選內，匯入時也會包含。"))
            }
            if let error = card.error { Text(error).foregroundStyle(.red) }
        }
        .font(.footnote).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gridItems(_ items: [MobileTetherWiFiPhoto]) -> [MobileTetherWiFiPhoto] {
        // Do not insert tiles then give them a different geometry as their
        // previews arrive. Newly discovered ratios unblock the next prefix;
        // no previously laid-out tile changes size during thumbnail loading.
        squareThumbnails ? items : Array(items.prefix { card.knowsGridAspect($0.id) })
    }

    private func cameraGrid(_ items: [MobileTetherWiFiPhoto], bounds: CGRect, waitingForShape: Bool) -> some View {
        let ids = items.map { Self.tileID($0.id) }
        let display = card.thumbnailRevision
        return NativeLibraryGrid(ids: ids, layoutKey: AnyHashable(ids), square: squareThumbnails,
            contentBounds: bounds, minimumWidth: thumbnailSize.minimumWidth(regular: horizontalSizeClass == .regular),
            store: nativeGrid, thumbnails: unusedLocalCache, previewRevision: display, previewRendering: nil,
            selectionEnabled: selecting && !card.importing && detail == nil,
            selected: Set(card.selected.map(Self.tileID)), displayScale: displayScale,
            headerBottom: nil, bottomControls: 0, onVisibleDay: { _ in },
            plan: { width, minimum in
                LibraryMasonryPlan(width: width, minimumWidth: minimum,
                    photos: items.map { (Self.tileID($0.id), card.thumbnailAspects[$0.id] ?? 1) },
                    square: squareThumbnails)
            },
            request: { _, _ in nil }, tileContent: { AnyView(tileControls(items[$0])) },
            tileMenu: { _ in nil },
            badges: { index in
                let photo = items[index], marks = photo.importMarks
                return .init(format: photo.formatBadge,
                             rating: marks.rating ?? 0, locked: marks.isProtected == true)
            },
            remoteRaster: { card.thumbnails[items[$0].id] },
            remoteWindow: { ids in card.setGridThumbnailWindow(ids.map(Self.recordID)) },
            rangeSelectionIDs: selecting ? ids.filter { !card.imported.contains(Self.recordID($0)) } : nil,
            allowAppendedItems: true, isImported: { card.imported.contains(items[$0].id) },
            onMoving: { _ in },
            onRest: { viewport, _ in
                guard detail == nil, !waitingForShape, card.hasMore(for: filter.day) else { return }
                if let height = nativeGrid.view?.contentSize.height, viewport.top + viewport.height + 600 >= height {
                    card.loadMore(matching: filter)
                }
            },
            commitSelection: { card.replaceSelection(Set($0.map(Self.recordID))) })
    }

    private var libraryMenu: some View {
        Menu {
            Section {
                LibraryThumbnailDisplayOptions(square: $squareThumbnails, size: $thumbnailSize)
            }
            Section {
                Menu(T("Format", "格式", "格式"), systemImage: "doc") {
                    Picker(T("Format", "格式", "格式"), selection: $filter.format) {
                        ForEach(MobileTetherPhotoFormat.allCases) { option in
                            Text(formatTitle(option)).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                }
                .accessibilityIdentifier("tether.wifi-format")
                Menu(T("Capture Date", "拍摄日期", "拍攝日期"), systemImage: "calendar") {
                    Button(T("All Dates", "所有日期", "所有日期")) { filter.day = nil }
                        .accessibilityIdentifier("tether.wifi-all-dates")
                    Button(T("Choose Date…", "选择日期…", "選擇日期…")) {
                        filterDate = filter.day ?? displayed.compactMap(\.filterDate).first ?? Date()
                        choosingDate = true
                    }
                    .accessibilityIdentifier("tether.wifi-choose-date")
                }
                .accessibilityIdentifier("tether.wifi-date")
                LibraryMarkFilterMenus(rating: $filter.rating, protection: $filter.protection, prefix: "tether.wifi")
                if filter.isActive {
                    Button(T("Clear filters", "清除筛选", "清除篩選"), systemImage: "arrow.counterclockwise") {
                        filter = .init()
                    }
                }
            }
            if !card.selected.isEmpty {
                Button(T("Clear selection", "清空选择", "清空選擇"), systemImage: "xmark.square") {
                    card.clearSelectionOutside([])
                }
            }
            if hiddenSelectionCount > 0 {
                Button(T("Clear hidden selection", "清除筛选外的选择", "清除篩選外的選擇"), systemImage: "xmark.circle") {
                    card.clearSelectionOutside(displayedSelection)
                }
            }
            Menu(T("Film for imports", "导入时套用的胶片", "匯入時套用的膠片"), systemImage: "film") {
                Picker(T("Film", "胶片", "膠片"), selection: $film) {
                    ForEach(StockCatalog.shared.filmsForPicker) { Text($0.displayName).tag($0.id) }
                }
            }
            Button(T("Disconnect", "断开相机", "中斷相機連線"), systemImage: "wifi.slash") { card.disconnect() }
                .disabled(card.importing || card.savingCurrentFile)
        } label: {
            Label(T("Options", "选项", "選項"), systemImage: filter.isActive ? "ellipsis.circle.fill" : "ellipsis.circle")
        }
        .tint(.primary)
        .accessibilityIdentifier("tether.wifi-options")
        .disabled(card.importing)
    }

    private var datePicker: some View {
        NavigationStack {
            Form {
                DatePicker(T("Capture Date", "拍摄日期", "拍攝日期"),
                           selection: $filterDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .accessibilityIdentifier("tether.wifi-date-picker")
            }
            .navigationTitle(T("Capture Date", "拍摄日期", "拍攝日期"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(T("Cancel", "取消", "取消")) { choosingDate = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Apply", "应用", "套用")) {
                        filter.day = Calendar.current.startOfDay(for: filterDate)
                        choosingDate = false
                    }
                    .accessibilityIdentifier("tether.wifi-apply-date")
                }
            }
        }
    }

    private func formatTitle(_ option: MobileTetherPhotoFormat) -> String {
        switch option {
        case .all: T("All Formats", "所有格式", "所有格式")
        case .other: T("Other", "其他", "其他")
        case .paired: T("Dual Format", "双格式", "雙格式")
        case .raw: T("Includes RAW", "含 RAW", "含 RAW")
        case .jpeg: T("Includes JPEG", "含 JPEG", "含 JPEG")
        case .heif: T("Includes HEIF", "含 HEIF", "含 HEIF")
        }
    }

    private func tileControls(_ photo: MobileTetherWiFiPhoto) -> some View {
        let selected = card.selected.contains(photo.id)
        let imported = card.imported.contains(photo.id)
        return Button {
            if selecting { card.toggle(photo.id) }
            else {
                detailReturnID = photo.id
                let route = CameraCardDetailRoute(id: photo.id, frames: visibleDetailFrames,
                    backdrop: LibraryDetailTransition.captureBackdrop(reduceMotion: reduceMotion),
                    seed: card.thumbnails[photo.id])
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { detail = route }
            }
        } label: {
            Color.clear
                .overlay(alignment: .topTrailing) {
                    if selecting || imported || selected {
                        Image(systemName: imported || selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? MobileStyle.accent : .white)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(6)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled((selecting && imported) || card.importing)
        .accessibilityLabel(photo.name)
        .accessibilityHint([
            photo.companion == nil ? nil : photo.formatBadge,
            photo.importMarks.isProtected == true ? T("Locked on camera", "相机内已锁定", "相機上已鎖定") : nil
        ].compactMap { $0 }.joined(separator: " · "))
        .accessibilityValue(imported ? T("Imported", "已导入", "已匯入") :
                            (selected ? T("Selected", "已选择", "已選擇") : T("Not selected", "未选择", "未選擇")))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func closeDetail() {
        guard detail != nil else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { detail = nil }
    }

    // Reuse the library's range-selection gesture. Sony content IDs are
    // losslessly mapped into the UUID key space for this view only.
    nonisolated static func tileID(_ id: UInt64) -> UUID {
        let bytes = withUnsafeBytes(of: id.bigEndian) { Array($0) }
        return UUID(uuid: (0x53, 0x50, 0, 0, 0, 0, 0, 0,
                           bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7]))
    }

    nonisolated static func recordID(_ id: UUID) -> UInt64 {
        withUnsafeBytes(of: id.uuid) { $0.dropFirst(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
    }
}

@MainActor
@Observable
final class MobileTetherWiFiCardState {
    @ObservationIgnored private let importLease: any MobileCameraImportLease
    @ObservationIgnored private var backgrounded = false
    init(importLease: (any MobileCameraImportLease)? = nil) {
        self.importLease = importLease ?? mobileCameraImportLease()
    }
    func enterForeground() { backgrounded = false }
    func enterBackground() {
        backgrounded = true
        guard importing, importLease.active else {
            if importing { stopImportForBackground() } else { disconnect() }
            return
        }
        // The worker may finish an already-in-flight read, but must never start
        // catalogue, thumbnail or discovery work once the selected batch ends.
    }
    private func stopImportForBackground() {
        disconnect()
        error = T("Camera import stopped. Photos already saved remain in your library.",
                  "相机导入已停止，已保存的照片仍在图库中。", "相機匯入已停止，已儲存的相片仍在圖庫中。")
    }

    private(set) var connecting = false
    private(set) var connectionStage: String?
    @ObservationIgnored private lazy var sony = MobileSonyCameraLink()
    private(set) var connected = false
    private(set) var loadingPage = false
    private(set) var pageRevision = 0
    private(set) var hasMore = true
    private(set) var importing = false
    private(set) var savingCurrentFile = false
    private(set) var photos: [MobileTetherWiFiPhoto] = []
    private(set) var selectedDate: Date?
    private(set) var dateLoading = false
    private(set) var dateError: String?
    private var dateResult: [MobileTetherWiFiPhoto]?
    @ObservationIgnored private var extraPhotos: [UInt64: MobileTetherWiFiPhoto] = [:]
    @ObservationIgnored private var wantedDate: Date?

    func catalogue(for day: Date?) -> [MobileTetherWiFiPhoto] {
        guard let day, day == selectedDate else { return photos }
        if let dateResult { return dateResult }
        return dateLoading || dateError != nil ? [] : photos
    }

    func hasMore(for day: Date?) -> Bool {
        if let day, day == selectedDate, (dateResult != nil || dateLoading || dateError != nil) { return false }
        return hasMore
    }

    func selectDate(_ day: Date?) {
        selectedDate = day
        dateResult = nil
        dateError = nil
        guard let day, session != nil else {
            wantedDate = nil
            dateLoading = false
            return
        }
        wantedDate = day
        dateLoading = true
        pump()
    }
    private(set) var thumbnails: [UInt64: CGImage] = [:]
    private(set) var thumbnailAspects: [UInt64: CGFloat] = [:]
    private(set) var thumbnailRevision: UInt64 = 0
    @ObservationIgnored private var detailThumbnailRequests: [MobileTetherWiFiPhoto] = []
    private(set) var preview: (id: UInt64, image: CGImage)?
    private(set) var previewFailed: UInt64?
    @ObservationIgnored private var wantedPreview: MobileTetherWiFiPhoto?

    private(set) var selected: Set<UInt64> = []
    private(set) var imported: Set<UInt64> = []
    private(set) var error: String?
    private(set) var batchProgress: BatchProgress?
    struct BatchProgress {
        let id = UUID()
        let resultID = UUID()
        var finished = 0
        var succeeded = 0
        var filename = ""
        var completed = false
        var supportsBackground = false
        let total: Int
    }

    func dismissBatchProgress(_ id: UUID) {
        guard let progress = batchProgress, progress.completed, progress.resultID == id else { return }
        batchProgress = nil
    }
    private struct Batch {
        let targets: [MobileCameraImportTarget]
        let save: @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool
    }

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var usesSonyLink = false
    @ObservationIgnored private var session: MobileTetherWiFiSession?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var known: Set<UInt64> = []
    @ObservationIgnored private var listedIDs: Set<UInt64> = []
    @ObservationIgnored private var visible: [MobileTetherWiFiPhoto] = []
    @ObservationIgnored private var thumbnailOrder: [UInt64] = []
    @ObservationIgnored private var diagnosedPhotos = Set<UInt64>()
    private static let diagnoseThumbnails = ProcessInfo.processInfo.arguments.contains("--camera-thumbnail-diagnostics")
    private var unavailableThumbnails: Set<UInt64> = []
    @ObservationIgnored private var geometryRequests: [MobileTetherWiFiPhoto] = []
    @ObservationIgnored private var pageSearch: MobileTetherCatalogueFilter?
    @ObservationIgnored private var wantsPage = false
    @ObservationIgnored private var pendingBatch: Batch?

#if targetEnvironment(simulator)
    @ObservationIgnored private var simulatorFixture = false

    func installSimulatorFixture() {
        guard !connected else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120), format: format).jpegData(withCompressionQuality: 0.95) { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 7, width: 160, height: 106))
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 24, y: 28, width: 112, height: 64))
        }
        guard let small = Self.decodeThumbnail(jpeg) else { return }
        let asset = MobileSonyGridRaster.normalize(small, width: 9504, height: 6336)
        if Self.diagnoseThumbnails {
            print("[CameraGridFixture] decoded=\(small.width)x\(small.height) shown=\(asset.width)x\(asset.height)")
        }
        photos = (1...36).map { number in
            .init(id: UInt64(number), name: "Fixture-\(number).\(number.isMultiple(of: 3) ? "JPG" : "ARW")", byteCount: 23_456,
                  capturedAt: Date(timeIntervalSince1970: number < 13 ? 1_750_000_000 : 1_749_700_000))
        }
        if ProcessInfo.processInfo.arguments.contains("--camera-mark-filter-fixture") {
            for index in photos.indices {
                // Item 1 deliberately has unknown marks (not an explicit zero).
                guard index > 0 else { continue }
                photos[index].cameraRatingRaw = UInt32(index % 6)
                photos[index].cameraProtectRaw = index.isMultiple(of: 2) ? 1 : 0
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--camera-paired-format-fixture") {
            photos[0].companion = .init(id: 101, name: "Fixture-1.JPG", size: 8, pixelWidth: 9504, pixelHeight: 6336)
            photos[1].companion = .init(id: 102, name: "Fixture-2.HIF", size: 8, pixelWidth: 9504, pixelHeight: 6336)
        }
        known = Set(photos.map(\.id))
        listedIDs = known
        thumbnails = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, asset) })
        thumbnailAspects = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, CGFloat(asset.width) / CGFloat(asset.height)) })
        thumbnailRevision += 1
        hasMore = false
        simulatorFixture = true
        connected = true
    }
#endif

    func connectSony(reuse: Bool) {
        guard !connecting, !connected, !savingCurrentFile, !backgrounded else { return }
        usesSonyLink = true
        connecting = true
        error = nil
        let id = generation
        worker = Task { [weak self] in
            guard let self else { return }
            do {
                let link = self.sony
                let candidate = try await link.connect(reuse: reuse, progress: { stage in
                    if self.isCurrent(id) { self.connectionStage = stage }
                }, onLoss: { [weak self] in
                    guard let self, self.isCurrent(id) else { return }
                    self.disconnect()
                    self.error = T("The camera disconnected.", "相机连接已断开。", "相機已中斷連線。")
                })
                guard self.isCurrent(id) else { await candidate.close(); return }
                self.session = candidate
                self.connecting = false
                self.connected = true
                self.connectionStage = nil
                self.loadingPage = true
                self.wantsPage = true
                self.worker = nil
                self.pump()
            } catch {
                guard self.isCurrent(id) else { return }
                self.connecting = false
                self.worker = nil
                MobileSonyCameraTrace.record("connection stage failed", error: error)
                self.error = [self.connectionStage, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
                self.connectionStage = nil
            }
        }
    }

    func connect(_ input: String) {
        guard !connecting, !connected, !savingCurrentFile, !backgrounded else { return }
        usesSonyLink = false
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = IPv4Address(trimmed), Self.isCameraAddress(address) else {
            error = T("Enter the camera's private or link-local IPv4 address.",
                      "请输入相机的私有或链路本地 IPv4 地址。",
                      "請輸入相機的私人或鏈路本機 IPv4 位址。")
            return
        }
        error = nil
        connecting = true
        let id = generation
        worker = Task { [weak self] in
            do {
                let candidate = try await MobileTetherWiFiSession.connect(host: trimmed)
                guard let self, self.isCurrent(id) else { await candidate.close(); return }
                self.session = candidate
                self.connecting = false
                self.connected = true
                self.loadingPage = true
                self.wantsPage = true
                self.worker = nil
                self.pump()
            } catch {
                guard let self, self.isCurrent(id) else { return }
                self.worker = nil
                self.connecting = false
                self.error = T("Couldn't connect. Check the camera IP, Wi-Fi, and Local Network permission.",
                               "无法连接。请检查相机 IP、Wi-Fi 和「本地网络」权限。",
                               "無法連線。請檢查相機 IP、Wi-Fi 和「區域網路」權限。")
                    + "\n" + error.localizedDescription
            }
        }
    }

    func disconnect() {
        importLease.finish(success: false)
        generation = UUID()
#if targetEnvironment(simulator)
        simulatorFixture = false
#endif
        worker?.cancel()
        worker = nil
        if usesSonyLink { sony.disconnect() }
        else if let session { Task { await session.close() } }
        connectionStage = nil
        pageRevision = 0
        session = nil
        connected = false; connecting = false; importing = false; loadingPage = false
        pendingBatch = nil; pageSearch = nil; wantsPage = false; hasMore = true; batchProgress = nil
        error = nil; photos = []; known = []; listedIDs = []; selected = []; imported = []
        selectedDate = nil; wantedDate = nil; dateResult = nil; dateError = nil
        dateLoading = false; extraPhotos = [:]
        diagnosedPhotos.removeAll()
        thumbnails = [:]; thumbnailAspects = [:]; visible = []; thumbnailOrder = []; unavailableThumbnails = []
        wantedPreview = nil; preview = nil; previewFailed = nil; detailThumbnailRequests = []; geometryRequests = []
        thumbnailRevision &+= 1
        // A file already handed to the library retains its staging directory
        // and prevents reconnect until the non-cancelable import returns.
    }

    func cancelPageSearch(unless filter: MobileTetherCatalogueFilter) {
        if pageSearch != filter { pageSearch = nil }
    }

    /// A sparse filter must not require a new scroll gesture after each
    /// nonmatching page. Stop at the first new match, EOF, or a changed query.
    func loadMore(matching filter: MobileTetherCatalogueFilter? = nil) {
        guard connected, hasMore(for: filter?.day), !importing, !backgrounded else { return }
        pageSearch = filter?.isActive == true ? filter : nil
        guard !loadingPage else { return }
        error = nil; loadingPage = true; wantsPage = true
        pump()
    }

    func toggle(_ id: UInt64) {
        guard connected, !importing, known.contains(id), !imported.contains(id) else { return }
        if selected.remove(id) == nil { selected.insert(id) }
    }

    func replaceSelection(_ replacement: Set<UInt64>) {
        guard connected, !importing else { return }
        selected = replacement.intersection(known).subtracting(imported)
    }

    func requestPreview(_ photo: MobileTetherWiFiPhoto?) {
        guard connected else { return }
        if wantedPreview?.id != photo?.id {
            wantedPreview = photo
            previewFailed = nil
            if let rating = photo?.cameraRatingRaw, let protect = photo?.cameraProtectRaw {
                MobileSonyCameraTrace.record("photo metadata candidates: rating=\(rating <= 5 ? String(rating) : "other") protect=\(protect <= 1 ? String(protect) : "other")")
            }
        }
        pump()
    }

    func setDetailThumbnailWindow(_ ids: [UInt64]) {
        let lookup = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        detailThumbnailRequests = ids.compactMap { extraPhotos[$0] ?? lookup[$0] }
        trimThumbnails()
        pump()
    }

    func toggleVisibleSelection(_ visible: Set<UInt64>) {
        guard connected, !importing else { return }
        let eligible = visible.intersection(known).subtracting(imported)
        if eligible.isSubset(of: selected) { selected.subtract(eligible) }
        else { selected.formUnion(eligible) }
    }

    func clearSelectionOutside(_ visible: Set<UInt64>) {
        guard connected, !importing else { return }
        selected.formIntersection(visible)
    }

    func prepareImport(choose: (MobileCameraImportPlan) -> Void,
                       save: @escaping @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool) {
        guard let plan = selectionPlan() else { return }
        if plan.requiresChoice { choose(plan) }
        else { importSelection(plan, preference: .raw, save) }
    }

    func selectionPlan() -> MobileCameraImportPlan? {
        guard connected, !importing, !backgrounded else { return nil }
        var targets = photos.filter { selected.contains($0.id) }
        let listed = Set(targets.map(\.id))
        targets += selected.subtracting(listed).sorted().compactMap { extraPhotos[$0] }
        guard !targets.isEmpty else { return nil }
        return .init(photos: targets)
    }

    func importSelection(_ plan: MobileCameraImportPlan, preference: MobileCameraImportPreference,
                         _ save: @escaping @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool) {
        guard connected, !importing, !backgrounded, Set(plan.photos.map(\.id)) == selected else { return }
        let targets = plan.targets(preference)
        guard !targets.isEmpty else { return }
        error = nil; importing = true
        batchProgress = BatchProgress(total: targets.count)
        let id = generation
        importLease.begin(total: targets.count, granted: { [weak self] in
            guard let self, self.generation == id, self.importing else { return }
            self.batchProgress?.supportsBackground = true
        }, foregroundOnly: { [weak self] in
            guard let self, self.generation == id, self.importing else { return }
            self.batchProgress?.supportsBackground = false
        }) { [weak self] in
            guard let self, self.generation == id, self.importing else { return }
            self.stopImportForBackground()
        }
        let batch = Batch(targets: targets, save: save)
#if targetEnvironment(simulator)
        if simulatorFixture, session == nil {
            worker = Task { [weak self] in
                guard let self else { return }
                defer { if self.generation == id { self.worker = nil } }
                await self.run(batch, id: id) { _, _ in
                    do { try await Task.sleep(for: .seconds(5)); return true }
                    catch { return false }
                }
            }
            return
        }
#endif
        pendingBatch = batch
        pump()
    }

    func knowsGridAspect(_ id: UInt64) -> Bool {
        thumbnailAspects[id] != nil || unavailableThumbnails.contains(id)
    }

    func prepareGridGeometry(_ ids: [UInt64]) {
        let byID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        geometryRequests = ids.compactMap { extraPhotos[$0] ?? byID[$0] }
        pump()
    }

    func setGridThumbnailWindow(_ ids: [UInt64]) {
        let byID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        visible = ids.compactMap { extraPhotos[$0] ?? byID[$0] }
        trimThumbnails()
        pump()
    }

    private func isCurrent(_ id: UUID) -> Bool { generation == id && !Task.isCancelled }

    /// At most one protocol operation in flight. A new import jumps ahead
    /// of queued thumbnails, but must wait for the current request to finish.
    private func pump() {
        guard worker == nil, let session else { return }
        let id = generation
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == id { self.worker = nil } }
            while self.isCurrent(id) {
                if let batch = self.pendingBatch {
                    self.pendingBatch = nil
                    await self.run(batch, id: id) { photo, name in
                        await self.importPhoto(photo, name: name, save: batch.save, session: session, id: id)
                    }
                } else if self.backgrounded { return }
                else if let day = self.wantedDate {
                    self.wantedDate = nil
                    do {
                        let result = try await session.photos(on: day)
                        guard self.isCurrent(id) else { return }
                        guard self.selectedDate == day, self.wantedDate == nil else { continue }
                        self.dateResult = result
                        for photo in result ?? [] {
                            self.extraPhotos[photo.id] = photo
                            self.known.insert(photo.id)
                        }
                    } catch {
                        guard self.isCurrent(id) else { return }
                        guard self.selectedDate == day, self.wantedDate == nil else { continue }
                        self.dateError = error.localizedDescription
                    }
                    self.dateLoading = false
                    self.pageRevision += 1
                } else if let target = self.wantedPreview,
                          self.preview?.id != target.id, self.previewFailed != target.id {
                    let data = try? await session.preview(target)
                    guard self.isCurrent(id) else { return }
                    guard self.wantedPreview?.id == target.id else { continue }
                    if let data, let decoded = Self.decodeThumbnail(data, maxPixel: 2048, maxBytes: 8 * 1024 * 1024) {
                        self.preview = (target.id, decoded)
                    } else {
                        self.previewFailed = target.id
                    }
                } else if self.wantsPage {
                    self.wantsPage = false
                    do {
                        let page = try await session.nextPage()
                        guard self.isCurrent(id) else { return }
                        self.hasMore = !page.isEmpty
                        self.known.formUnion(page.map(\.id))
                        let appended = page.filter { self.listedIDs.insert($0.id).inserted }
                        self.photos += appended
                        if self.hasMore, let query = self.pageSearch, !appended.contains(where: query.includes) {
                            self.wantsPage = true
                        } else { self.pageSearch = nil }
                        for photo in page { self.extraPhotos[photo.id] = nil }
                        if MobileSonyCameraLink.enabled {
                            MobileSonyCameraTrace.record("card page read; images=\(page.count)")
                        }
                    } catch {
                        guard self.isCurrent(id) else { return }
                        self.hasMore = false; self.pageSearch = nil
                        if MobileSonyCameraLink.enabled {
                            MobileSonyCameraTrace.record("card read failed", error: error)
                            self.disconnect() // This transport has already closed; a page retry cannot succeed.
                        }
                        self.error = T("Couldn't read the camera card. Reconnect to try again.",
                                       "无法读取相机卡。请重新连接。",
                                       "無法讀取相機記憶卡。請重新連線。") + "\n" + error.localizedDescription
                    }
                    self.loadingPage = self.wantsPage
                    self.pageRevision += 1
                } else if let photo = (self.detailThumbnailRequests + self.visible + self.geometryRequests).first(where: {
                    self.thumbnails[$0.id] == nil && !self.unavailableThumbnails.contains($0.id)
                }) {
                    let data = try? await session.thumbnail(photo)
                    guard self.isCurrent(id) else { return }
                    if let data, let raw = Self.decodeThumbnail(data) {
                        let image = MobileSonyGridRaster.normalize(raw, width: photo.pixelWidth, height: photo.pixelHeight)
                        if Self.diagnoseThumbnails, self.diagnosedPhotos.count < 24,
                           self.diagnosedPhotos.insert(photo.id).inserted {
                            // Only numeric dimensions and raw camera status. Never IDs, filenames or pixels.
                            MobileSonyCameraTrace.record("grid geometry: source=\(photo.pixelWidth)x\(photo.pixelHeight) thumb=\(raw.width)x\(raw.height) shown=\(image.width)x\(image.height) rating=\(photo.cameraRatingRaw.map(String.init) ?? "-") protect=\(photo.cameraProtectRaw.map(String.init) ?? "-")")
                        }
                        self.thumbnails[photo.id] = image
                        if self.thumbnailAspects[photo.id] == nil {
                            let ratio = CGFloat(image.width) / CGFloat(image.height)
                            self.thumbnailAspects[photo.id] = (0.08...16).contains(ratio) ? ratio : 1
                        }
                        self.thumbnailRevision &+= 1
                        self.thumbnailOrder.append(photo.id)
                        self.trimThumbnails()
                    } else {
                        self.unavailableThumbnails.insert(photo.id)
                    }
                } else { return }
            }
        }
    }

    private func run(_ batch: Batch, id: UUID,
                     transfer: @MainActor (MobileTetherWiFiPhoto, String) async -> Bool) async {
        for target in batch.targets {
            guard isCurrent(id) else { return }
            let photo = target.photo
            let name = URL(fileURLWithPath: photo.name).lastPathComponent
            batchProgress?.filename = name
            let succeeded = await transfer(photo, name)
            guard isCurrent(id) else { return }
            batchProgress?.finished += 1
            if MobileSonyCameraLink.enabled { MobileSonyCameraTrace.record(succeeded ? "selected original imported" : "selected original import failed") }
            if succeeded {
                batchProgress?.succeeded += 1
                selected.remove(target.selectionID)
                imported.insert(target.selectionID)
            }
            if let progress = batchProgress {
                importLease.update(units: Int64(progress.finished) * 1000, saved: progress.succeeded)
            }
            if !succeeded && backgrounded {
                stopImportForBackground(); return
            }
        }
        batchProgress?.completed = true
        importing = false
        importLease.finish(success: batchProgress?.succeeded == batch.targets.count)
        if backgrounded {
            let result = batchProgress
            disconnect()
            batchProgress = result
        }
    }

    private func importPhoto(_ photo: MobileTetherWiFiPhoto, name: String,
                             save: @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool,
                             session: MobileTetherWiFiSession, id: UUID) async -> Bool {
        let pathExtension = URL(fileURLWithPath: name).pathExtension
        guard !pathExtension.isEmpty, photo.byteCount > 0 else { return false }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("silverphase-wifi-\(UUID())", isDirectory: true)
        let url = folder.appendingPathComponent("original").appendingPathExtension(pathExtension)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: folder) }
            let marks = try await session.download(photo, to: url) { [weak self] bytes in
                // A fully received original still needs an integrity check and
                // local-library commit. Reserve the last unit for that commit.
                guard let self, self.isCurrent(id), let p = self.batchProgress else { return }
                let received = Int64(min(photo.byteCount, max(0, bytes))) * 999 / Int64(photo.byteCount)
                self.importLease.update(units: Int64(p.finished) * 1000 + received, saved: p.succeeded)
            }
            guard isCurrent(id) else { return false }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  info.fileSize == photo.byteCount else { return false }
            savingCurrentFile = true
            defer { savingCurrentFile = false }
            return await save(url, name, marks)
        } catch {
            if await session.closed, isCurrent(id) {
                disconnect()
                self.error = T("Camera connection lost. Photos already saved remain in your library.",
                          "相机连接已断开，已保存的照片仍在图库中。", "相機已中斷連線，已儲存的相片仍在圖庫中。")
            }
            return false
        }
    }

    private func trimThumbnails() {
        guard thumbnailOrder.count > 96 else { return }
        let visibleIDs = Set((detailThumbnailRequests + visible + geometryRequests).map(\.id))
        while thumbnailOrder.count > 96,
              let index = thumbnailOrder.firstIndex(where: { !visibleIDs.contains($0) }) {
            thumbnails[thumbnailOrder.remove(at: index)] = nil
        }
    }

    private static func decodeThumbnail(_ data: Data, maxPixel: Int = 320, maxBytes: Int = 4 * 1024 * 1024) -> CGImage? {
        guard !data.isEmpty, data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func isCameraAddress(_ address: IPv4Address) -> Bool {
        let octets = Array(address.rawValue)
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254)
    }
}
/// DCF small thumbnails can be a 160×120 carrier around a differently shaped photo.
/// Normalize only the display raster, and only when independent camera geometry AND
/// both black margins agree. Never infer the picture crop from darkness alone.
nonisolated enum MobileSonyGridRaster {
    static func normalize(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let w = image.width, h = image.height
        guard (w == 160 && h == 120) || (w == 120 && h == 160),
              width > 0, height > 0 else { return image }
        let aspect = Double(width) / Double(height)
        let carrier = Double(w) / Double(h)
        guard aspect.isFinite, (0.08...16).contains(aspect) else { return image }
        // A catalogue can report the sensor's unrotated dimensions. ImageIO has
        // already honored any EXIF orientation. Consider both orientations, but
        // only one may match the measured *opposing* margins.
        let aspects = [aspect, 1/aspect]
        // A real 4:3 photo stays untouched (even an intentional letterboxed composition).
        guard !aspects.contains(where: { abs($0 / carrier - 1) < 0.02 }) else { return image }
        var pixels = [UInt8](repeating: 0, count: w*h*4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: w*4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return image }
        func matches(horizontal: Bool, depth: Int) -> Bool {
            let n = horizontal ? h : w, span = horizontal ? w : h
            guard depth >= 2, n - 2*depth >= 8 else { return false }
            func darkCount(_ line: Int, allowChroma: Bool) -> Int {
                var count = 0
                for t in 0..<span {
                    let i = 4 * (horizontal ? line*w + t : t*w + line)
                    let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2])
                    let peak = max(r, max(g, b))
                    if allowChroma {
                        // Luma stays near black when 4:2:0 JPEG reconstructs
                        // a colored edge slightly into neutral padding.
                        if peak <= 80 && 54*r + 183*g + 19*b <= 16*256 { count += 1 }
                    } else if peak <= 16 {
                        count += 1
                    }
                }
                return count
            }
            // Every row of both predicted borders must be black over nearly
            // the full span. Require neutral outer cores and tolerate low-luma
            // decoder chroma only on the last two rows before the actual photo.
            // Require non-dark image content beyond both junctions as well.
            let neutralDepth = max(1, depth-2)
#if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--camera-thumbnail-diagnostics"),
               ProcessInfo.processInfo.arguments.contains("--camera-shared-gallery-fixture") {
                func summary(_ lines: [Int], allowChroma: Bool) -> String {
                    lines.map { String(darkCount($0, allowChroma: allowChroma)) }.joined(separator: ",")
                }
                let leading = Array(0..<depth+2), trailing = leading.map { n-1-$0 }
                print("[CameraGridFixture] horizontal=\(horizontal) depth=\(depth) span=\(span) neutral=\(summary(leading, allowChroma: false))/\(summary(trailing, allowChroma: false)) dark=\(summary(leading, allowChroma: true))/\(summary(trailing, allowChroma: true))")
            }
#endif
            for i in 0..<depth {
                let allowChroma = i >= neutralDepth
                guard darkCount(i, allowChroma: allowChroma)*100 >= span*97,
                      darkCount(n-1-i, allowChroma: allowChroma)*100 >= span*97 else { return false }
            }
            return darkCount(depth+1, allowChroma: true)*100 < span*90
                && darkCount(n-depth-2, allowChroma: true)*100 < span*90
        }
        for target in aspects {
            let horizontal = target > carrier
            let remaining = horizontal ? Double(w)/target : Double(h)*target
            let extent = horizontal ? h : w
            let depth = Int(((Double(extent)-remaining)/2).rounded())
            guard matches(horizontal: horizontal, depth: depth) else { continue }
            let crop = horizontal ? CGRect(x: 0, y: depth, width: w, height: h-2*depth)
                                  : CGRect(x: depth, y: 0, width: w-2*depth, height: h)
            return image.cropping(to: crop) ?? image
        }
        return image
    }
}
#endif
