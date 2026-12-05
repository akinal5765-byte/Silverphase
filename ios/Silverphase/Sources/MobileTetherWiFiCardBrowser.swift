#if SILVERPHASE_APP && DEBUG
import ImageIO
import Network
import Observation
import SwiftUI

/// Debug-only camera catalogue. The Sony lab uses explicit system accessory authorization.
@MainActor
struct MobileTetherWiFiCardBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var host = ""
    @State private var card = MobileTetherWiFiCardState()
    let canImport: Bool
    let onFile: @MainActor (URL, String) async -> Bool

    init(canImport: Bool, onFile: @escaping @MainActor (URL, String) async -> Bool) {
        self.canImport = canImport
        self.onFile = onFile
    }

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        NavigationStack {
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
                    if MobileSonyCameraLink.enabled {
                        HStack {
                            Label(T("Select Photos", "选照片", "選擇相片"), systemImage: "photo.on.rectangle")
                                .font(.headline)
                            Spacer()
                            Text(T("Slot 1", "卡槽 1", "插槽 1")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal).padding(.vertical, 10)
                    }
                    if let error = card.error {
                        Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal).padding(.top, 8)
                    }
                    if let progress = card.batchProgress {
                        ProgressView(value: Double(progress.finished), total: Double(progress.total)) {
                            Text(T("Imported \(progress.succeeded) of \(progress.total)",
                                   "已导入 \(progress.succeeded)／\(progress.total) 张",
                                   "已匯入 \(progress.succeeded)／\(progress.total) 張"))
                        }.padding()
                    }
                    if card.photos.isEmpty, !card.hasMore, !card.loadingPage {
                        ContentUnavailableView(T("No Supported Photos", "没有可导入的照片", "沒有可匯入的照片"),
                                               systemImage: "photo.on.rectangle.angled")
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(card.photos) { photo in tile(photo) }
                            }
                            .padding(.horizontal)
                            if card.loadingPage {
                                ProgressView(T("Reading Camera Card…", "正在读取相机卡…", "正在讀取相機記憶卡…")).padding()
                            } else if card.hasMore {
                                Button(T("Load More", "载入更多", "載入更多")) { card.loadMore() }
                                    .disabled(card.importing)
                                    .padding()
                                    .accessibilityIdentifier("tether.wifi-load-more")
                            }
                        }
                        .accessibilityIdentifier("tether.wifi-card-grid")
                    }
                }
            }
            .navigationTitle(T("Wi-Fi Camera Card", "Wi-Fi 相机卡", "Wi-Fi 相機記憶卡"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(T("Done", "完成", "完成")) {
                        card.disconnect()
                        dismiss()
                    }
                    .disabled(card.savingCurrentFile)
                }
                if card.connected {
                    ToolbarItemGroup(placement: .confirmationAction) {
                        Button(T("Disconnect", "断开", "中斷連線"), systemImage: "wifi.slash") { card.disconnect() }
                            .labelStyle(.iconOnly)
                            .disabled(card.savingCurrentFile)
                        Button(T("Import (\(card.selected.count))", "导入（\(card.selected.count)）", "匯入（\(card.selected.count)）")) {
                            card.importSelection(onFile)
                        }
                        .disabled(!canImport || card.selected.isEmpty || card.importing || card.loadingPage)
                        .accessibilityIdentifier("tether.wifi-card-import")
                    }
                }
            }
        }
        .interactiveDismissDisabled(card.importing || card.savingCurrentFile)
        .onDisappear { card.disconnect() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { card.disconnect() }
        }
    }

    private func tile(_ photo: MobileTetherWiFiPhoto) -> some View {
        let selected = card.selected.contains(photo.id)
        let imported = card.imported.contains(photo.id)
        return Button {
            card.toggle(photo.id)
        } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(.quaternary)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let thumbnail = card.thumbnails[photo.id] {
                            Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 9))
                    .overlay(alignment: .topTrailing) {
                        if selected || imported {
                            Image(systemName: imported ? "checkmark.circle" : "checkmark.circle.fill")
                                .font(.title3.bold())
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(4)
                                .background(.black.opacity(0.65), in: .circle)
                                .padding(4)
                        }
                    }
                Text(photo.name).font(.caption).lineLimit(1).truncationMode(.middle)
            }
        }
        .buttonStyle(.plain)
        .disabled(imported || card.importing)
        .accessibilityLabel(photo.name)
        .accessibilityValue(imported ? T("Imported", "已导入", "已匯入") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onAppear { card.showThumbnail(photo) }
        .onDisappear { card.hideThumbnail(photo.id) }
    }
}

@MainActor
@Observable
private final class MobileTetherWiFiCardState {
    private(set) var connecting = false
    private(set) var connectionStage: String?
    @ObservationIgnored private lazy var sony = MobileSonyCameraLink()
    private(set) var connected = false
    private(set) var loadingPage = false
    private(set) var hasMore = true
    private(set) var importing = false
    private(set) var savingCurrentFile = false
    private(set) var photos: [MobileTetherWiFiPhoto] = []
    private(set) var thumbnails: [UInt64: CGImage] = [:]
    private(set) var selected: Set<UInt64> = []
    private(set) var imported: Set<UInt64> = []
    private(set) var error: String?
    private(set) var batchProgress: BatchProgress?
    struct BatchProgress { var finished = 0; var succeeded = 0; var total: Int }
    private struct Batch {
        let photos: [MobileTetherWiFiPhoto]
        let save: @MainActor (URL, String) async -> Bool
    }

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var session: MobileTetherWiFiSession?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var known: Set<UInt64> = []
    @ObservationIgnored private var visible: [MobileTetherWiFiPhoto] = []
    @ObservationIgnored private var thumbnailOrder: [UInt64] = []
    @ObservationIgnored private var unavailableThumbnails: Set<UInt64> = []
    @ObservationIgnored private var wantsPage = false
    @ObservationIgnored private var pendingBatch: Batch?

    func connectSony(reuse: Bool) {
        guard !connecting, !connected, !savingCurrentFile else { return }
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
        guard !connecting, !connected, !savingCurrentFile else { return }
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
        generation = UUID()
        worker?.cancel()
        worker = nil
        if MobileSonyCameraLink.enabled { sony.disconnect() }
        else if let session { Task { await session.close() } }
        connectionStage = nil
        session = nil
        connected = false; connecting = false; importing = false; loadingPage = false
        pendingBatch = nil; wantsPage = false; hasMore = true; batchProgress = nil
        error = nil; photos = []; known = []; selected = []; imported = []
        thumbnails = [:]; visible = []; thumbnailOrder = []; unavailableThumbnails = []
        // A file already handed to the library retains its staging directory
        // and prevents reconnect until the non-cancelable import returns.
    }

    func loadMore() {
        guard connected, hasMore, !loadingPage, !importing else { return }
        error = nil; loadingPage = true; wantsPage = true
        pump()
    }

    func toggle(_ id: UInt64) {
        guard connected, !importing, known.contains(id), !imported.contains(id) else { return }
        if selected.remove(id) == nil { selected.insert(id) }
    }

    func importSelection(_ save: @escaping @MainActor (URL, String) async -> Bool) {
        guard connected, !importing, !loadingPage else { return }
        let targets = photos.filter { selected.contains($0.id) }
        guard !targets.isEmpty else { return }
        error = nil; importing = true
        batchProgress = BatchProgress(total: targets.count)
        pendingBatch = Batch(photos: targets, save: save)
        pump()
    }

    func showThumbnail(_ photo: MobileTetherWiFiPhoto) {
        guard connected, known.contains(photo.id), !visible.contains(where: { $0.id == photo.id }) else { return }
        visible.append(photo)
        pump()
    }

    func hideThumbnail(_ id: UInt64) {
        visible.removeAll { $0.id == id }
        trimThumbnails()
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
                    await self.run(batch, session: session, id: id)
                } else if self.wantsPage {
                    self.wantsPage = false
                    do {
                        let page = try await session.nextPage()
                        guard self.isCurrent(id) else { return }
                        self.hasMore = !page.isEmpty
                        self.photos += page.filter { self.known.insert($0.id).inserted }
                        if MobileSonyCameraLink.enabled {
                            MobileSonyCameraTrace.record("card page read; images=\(page.count)")
                        }
                    } catch {
                        guard self.isCurrent(id) else { return }
                        if MobileSonyCameraLink.enabled {
                            MobileSonyCameraTrace.record("card read failed", error: error)
                            self.disconnect() // This transport has already closed; a page retry cannot succeed.
                        }
                        self.error = T("Couldn't read the camera card. Reconnect to try again.",
                                       "无法读取相机卡。请重新连接。",
                                       "無法讀取相機記憶卡。請重新連線。") + "\n" + error.localizedDescription
                    }
                    self.loadingPage = false
                } else if let photo = self.visible.first(where: {
                    self.thumbnails[$0.id] == nil && !self.unavailableThumbnails.contains($0.id)
                }) {
                    let data = try? await session.thumbnail(photo)
                    guard self.isCurrent(id) else { return }
                    let image = data.flatMap(Self.decodeThumbnail)
                    if let image {
                        self.thumbnails[photo.id] = image
                        self.thumbnailOrder.append(photo.id)
                        self.trimThumbnails()
                    } else {
                        self.unavailableThumbnails.insert(photo.id)
                    }
                } else { return }
            }
        }
    }

    private func run(_ batch: Batch, session: MobileTetherWiFiSession, id: UUID) async {
        var lastFailed: String?
        for photo in batch.photos {
            guard isCurrent(id) else { return }
            let lastComponent = URL(fileURLWithPath: photo.name).lastPathComponent
            let succeeded = await importPhoto(photo, name: lastComponent, save: batch.save, session: session, id: id)
            guard isCurrent(id) else { return }
            batchProgress?.finished += 1
            if MobileSonyCameraLink.enabled { MobileSonyCameraTrace.record(succeeded ? "selected original imported" : "selected original import failed") }
            if succeeded {
                batchProgress?.succeeded += 1
                selected.remove(photo.id)
                imported.insert(photo.id)
            } else { lastFailed = lastComponent }
        }
        importing = false
        if let lastFailed {
            error = T("Some originals couldn't be imported. Last failure: \(lastFailed). Failed items are still selected.",
                      "部分原片未能导入，最近失败：\(lastFailed)。失败的项目仍保持选中。",
                      "部分原檔未能匯入，最近失敗：\(lastFailed)。失敗的項目仍保持選取。")
        }
    }

    private func importPhoto(_ photo: MobileTetherWiFiPhoto, name: String,
                             save: @MainActor (URL, String) async -> Bool,
                             session: MobileTetherWiFiSession, id: UUID) async -> Bool {
        let pathExtension = URL(fileURLWithPath: name).pathExtension
        guard !pathExtension.isEmpty, photo.byteCount > 0 else { return false }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("silverphase-wifi-\(UUID())", isDirectory: true)
        let url = folder.appendingPathComponent("original").appendingPathExtension(pathExtension)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: folder) }
            try await session.download(photo, to: url)
            guard isCurrent(id) else { return false }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false,
                  info.fileSize == photo.byteCount else { return false }
            savingCurrentFile = true
            defer { savingCurrentFile = false }
            return await save(url, name)
        } catch { return false }
    }

    private func trimThumbnails() {
        guard thumbnailOrder.count > 96 else { return }
        let visibleIDs = Set(visible.map(\.id))
        while thumbnailOrder.count > 96,
              let index = thumbnailOrder.firstIndex(where: { !visibleIDs.contains($0) }) {
            thumbnails[thumbnailOrder.remove(at: index)] = nil
        }
    }

    private static func decodeThumbnail(_ data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= 4 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func isCameraAddress(_ address: IPv4Address) -> Bool {
        let octets = Array(address.rawValue)
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254)
    }
}
#endif
