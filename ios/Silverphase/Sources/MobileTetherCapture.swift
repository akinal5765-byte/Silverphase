#if SILVERPHASE_APP && DEBUG
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One field workflow for live arrivals and manually selected originals.
/// Original files go through the existing library transaction;
/// the film recipe is part of the new edit rather than baked into the file.
struct MobileTetherCaptureView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var document: MobileDocument
    let openEditor: (MobilePhoto) -> Void

    @State private var receiver = MobileTetherReceiver()
    @State private var ftp: SilverphaseFTPReceiver?
    @State private var ftpHost: String?
    @State private var ftpInbox: URL?
    @State private var ftpGeneration = UUID()
    @State private var filmID = MobileCameraRecipe.defaultFilmID
    @State private var browsingUSB = false
    @State private var browsingWiFi = false
    @State private var choosingPhotos = false
    @State private var choosingFiles = false
    @State private var latest: MobilePhoto?
    @State private var preview: CGImage?
    @State private var receiving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(T("Film for imports", "导入时套用的胶片", "匯入時套用的膠片")) {
                    Picker(T("Film", "胶片", "膠片"), selection: $filmID) {
                        ForEach(StockCatalog.shared.filmsForPicker) { Text($0.displayName).tag($0.id) }
                    }
                    .disabled(receiver.isRunning || ftp != nil || receiving || document.isInteractionLocked)
                    .accessibilityIdentifier("tether.film")
                }
                Section {
                    if receiver.isRunning {
                        Button(T("Stop USB Receive", "停止 USB 接收", "停止 USB 接收")) { receiver.stop() }
                    } else {
                        Button(T("Start USB Receive", "开始 USB 接收", "開始 USB 接收"), systemImage: "cable.connector") {
                            let film = filmID
                            error = nil
                            receiver.start { url, name in
                                await receive([url], names: [url: name], film: film)
                            }
                        }
                        .disabled(ftp != nil || receiving || document.isInteractionLocked)
                        .accessibilityIdentifier("tether.usb-start")
                    }
                    Button(T("Browse Camera Card", "浏览相机卡", "瀏覽相機記憶卡"), systemImage: "rectangle.grid.2x2") {
                        error = nil
                        browsingUSB = true
                    }
                    .disabled(receiver.isRunning || ftp != nil || receiving || document.isInteractionLocked)
                    .accessibilityIdentifier("tether.usb-browse")
                    Text(receiver.status).foregroundStyle(.secondary)
                } header: {
                    Text(T("USB connection", "USB 有线连接", "USB 有線連線"))
                } footer: {
                    Text(T("Connect a compatible camera in photo-transfer mode. Browse stored photos, or start live receive and shoot on the camera.",
                           "以照片传输模式连接兼容相机。可浏览卡内照片，也可开启实时接收后在相机上拍摄。",
                           "以照片傳輸模式連接相容的相機。可瀏覽記憶卡照片，也可開啟即時接收後在相機上拍攝。"))
                }
                Section {
                    if let ftp, let ftpHost {
                        LabeledContent(T("IPv4 address", "IPv4 地址", "IPv4 位址"), value: ftpHost)
                        LabeledContent(T("Port", "端口", "連接埠"), value: "2121")
                        LabeledContent(T("Username", "用户名", "使用者名稱"), value: "silverphase")
                        LabeledContent(T("Session password", "本次密码", "本次密碼"), value: ftp.password)
                        Button(T("Stop FTP Receive", "停止 FTP 接收", "停止 FTP 接收")) { stopFTP() }
                    } else {
                        Button(T("Start FTP Receive", "开始 FTP 接收", "開始 FTP 接收"), systemImage: "wifi") {
                            startFTP()
                        }
                        .disabled(receiver.isRunning || receiving || document.isInteractionLocked || scenePhase != .active)
                        .accessibilityIdentifier("tether.ftp-start")
                    }
                } header: {
                    Text(T("Wi-Fi FTP receive · Sony ARW", "Wi-Fi FTP 接收 · Sony ARW", "Wi-Fi FTP 接收 · Sony ARW"))
                } footer: {
                    Text(T("Use passive FTP on the same trusted Wi-Fi network. Choose files on the camera, or enable automatic RAW upload. FTP is not encrypted. Keep this screen open and update the camera password on each start.",
                           "相机和手机连接同一个可信 Wi-Fi，打开相机的被动 FTP。可在相机上选图发送，或启用 RAW 自动传输。FTP 不加密，请保持此页面在前台，每次启动后在相机里更新密码。",
                           "相機與手機連到同一個可信 Wi-Fi，開啟相機的被動 FTP。可在相機上選取照片後傳送，或啟用 RAW 自動傳輸。FTP 不加密，請讓此頁面保持在前景，每次啟動後在相機裡更新密碼。"))
                }
                Section {
                    Button(T("Browse Camera over Wi-Fi", "通过 Wi-Fi 浏览相机", "透過 Wi-Fi 瀏覽相機"),
                           systemImage: "wifi") {
                        error = nil
                        browsingWiFi = true
                    }
                    .disabled(receiver.isRunning || ftp != nil || receiving || document.isInteractionLocked)
                    .accessibilityIdentifier("tether.wifi-browse")
                } header: {
                    Text(T("Wi-Fi card browser · Experimental", "Wi-Fi 选图 · 实验功能", "Wi-Fi 選圖 · 實驗功能"))
                } footer: {
                    if MobileSonyCameraLink.enabled {
                        Text(T("Add or reconnect your Sony camera here. Select originals once the card opens.",
                               "在这里添加或重连索尼相机，读卡后就可以选择原片。",
                               "在這裡加入或重新連線 Sony 相機，讀取記憶卡後即可選擇原檔。"))
                    } else {
                    Text(T("Join the camera’s Wi-Fi in Settings. On compatible cameras, select originals from the card without a vendor app.",
                           "先在系统设置里连上相机 Wi-Fi。兼容相机可直接从卡中选原片，无需厂商 App。",
                           "先在系統設定中連上相機 Wi-Fi。相容相機可直接從記憶卡選取原檔，不需廠商 App。"))
                    }
                }
                Section {
                    Button(T("Choose from Photos", "从照片选择", "從照片選擇"), systemImage: "photo") { choosingPhotos = true }
                        .accessibilityIdentifier("tether.photos")
                    Button(T("Choose from Files", "从文件选择", "從檔案選擇"), systemImage: "folder") { choosingFiles = true }
                        .accessibilityIdentifier("tether.files")
                } header: {
                    Text(T("Photos and Files", "照片与文件", "照片與檔案"))
                } footer: {
                    Text(T("Choose originals from a card reader or compatible storage in Files, or photo files transferred by another app.",
                           "在「文件」中可从读卡器或兼容存储设备选入原片，也可选入其他应用已传到手机的照片。",
                           "可在「檔案」中從讀卡機或相容儲存裝置選取原檔，也可選取其他 App 已傳至手機的照片。"))
                }
                .disabled(receiver.isRunning || ftp != nil || receiving || document.isInteractionLocked)
                if receiving { ProgressView(T("Importing original…", "正在导入原片…", "正在匯入原檔…")) }
                if let latest {
                    Section(T("Latest result", "最新成片", "最新成片")) {
                        if let preview {
                            Image(decorative: preview, scale: 1).resizable().scaledToFit()
                                .accessibilityLabel(T("Developed film preview", "胶片显影预览", "膠片顯影預覽"))
                        }
                        Button(T("Open in Editor", "在编辑器中打开", "在編輯器中開啟")) {
                            receiver.stop(); stopFTP()
                            openEditor(latest)
                            dismiss()
                        }.disabled(receiving || document.isInteractionLocked)
                        Text(latest.name).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(T("Camera Import", "从相机导入", "從相機匯入"))
            .navigationDestination(isPresented: $browsingWiFi) {
                MobileTetherWiFiCardBrowser(canImport: !document.isInteractionLocked, initialFilm: filmID) { url, name, film, marks in
                    guard scenePhase != .background else { return false }
                    return await receive([url], names: [url: name], film: film, initialMarks: [url: marks])
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Done", "完成", "完成")) { receiver.stop(); stopFTP(); dismiss() }
                        .disabled(receiving || document.isInteractionLocked)
                }
            }
        }
        .interactiveDismissDisabled(receiving || document.isInteractionLocked)
        .onDisappear { receiver.stop(); stopFTP() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { receiver.stop(); stopFTP() } }
        .task(id: ftpGeneration) { await drainFTP() }
        .task(id: browsingUSB || browsingWiFi ? nil : latest?.id) {
            preview = nil
            guard !browsingUSB, !browsingWiFi, let photo = latest else { return }
            do {
                let result = try await document.developCameraPhoto(photo, animate: false)
                guard !Task.isCancelled, latest?.id == photo.id else { return }
                preview = result.image
            } catch {
                guard !Task.isCancelled, latest?.id == photo.id else { return }
                self.error = T("Original saved, but preview failed: ", "原片已保存，但预览失败：", "原檔已儲存，但預覽失敗：") + error.localizedDescription
            }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.rawImage, .image], allowsMultipleSelection: true) { result in
            let film = filmID
            switch result {
            case .success(let urls): Task { await receive(urls, film: film) }
            case .failure(let error): self.error = error.localizedDescription
            }
        }
        .sheet(isPresented: $browsingUSB, onDismiss: { receiver.stop() }) {
            let film = filmID
            MobileTetherCardBrowser(receiver: receiver, error: error, receiving: receiving,
                                    canImport: !document.isInteractionLocked) {
                error = nil
                receiver.start(mode: .browse) { url, name in
                    await receive([url], names: [url: name], film: film)
                }
            }
        }
        .sheet(isPresented: $choosingPhotos) {
            LibraryPhotoPicker(isPresented: $choosingPhotos,
                onStart: { document.beginPhotoImport(total: $0) },
                onProgress: { document.photoImportProgress(index: $0, total: $1, name: $2) }) { files, skipped, errors in
                let film = filmID
                Task {
                    if files.isEmpty { document.finishPhotoImportWithoutFiles() }
                    else {
                        await receive(files.map(\.url), names: Dictionary(uniqueKeysWithValues: files.map { ($0.url, $0.name) }),
                                      film: film, picker: true)
                    }
                    if !errors.isEmpty { self.error = errors.joined(separator: "\n") }
                    else if skipped > 0 {
                        self.error = T("Skipped \(skipped) unavailable or unsupported items.", "跳过 \(skipped) 个不可读取或不支持的项目。", "略過 \(skipped) 個無法讀取或不支援的項目。")
                    }
                }
            }
        }
    }

    @MainActor private func startFTP() {
        error = nil
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            var inbox = base.appendingPathComponent("TetherFTP", isDirectory: true)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var settings = URLResourceValues()
            settings.isExcludedFromBackup = true
            try inbox.setResourceValues(settings)
            let candidate = SilverphaseFTPReceiver(directory: inbox, film: filmID)
            guard let host = candidate.start() else {
                error = T("FTP could not start. Connect to a private Wi-Fi network and check port 2121.",
                          "FTP 无法启动。请连接私有 Wi-Fi，并确认 2121 端口未被占用。",
                          "FTP 無法啟動。請連線至私人 Wi-Fi，並確認 2121 連接埠未被使用。")
                return
            }
            ftpInbox = inbox; ftpHost = host; ftp = candidate; ftpGeneration = UUID()
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor private func stopFTP() {
        ftp?.stop(); ftp = nil; ftpHost = nil
    }

    private struct FTPArrival: Decodable {
        let name: String
        let film: String
    }

    @MainActor private func drainFTP() async {
        guard let active = ftp, let inbox = ftpInbox else { return }
        let fm = FileManager.default
        var attempted: Set<URL> = []
        while !Task.isCancelled, ftp === active {
            if active.publicationError != nil {
                stopFTP()
                error = T("FTP stopped. Check Local Network access in Settings, then start again.",
                          "FTP 已停止。请在设置中检查「本地网络」权限，再重新启动。",
                          "FTP 已停止。請在設定中檢查「區域網路」權限，再重新啟動。")
                return
            }
            if scenePhase == .active, !receiving, !document.isInteractionLocked {
                let files = (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.creationDateKey])) ?? []
                let arrivals = files.filter { $0.pathExtension == "ARW" && !attempted.contains($0) }
                    .map { url in (url, (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
                    .sorted { $0.1 < $1.1 }
                for (file, _) in arrivals {
                    guard !Task.isCancelled, ftp === active, scenePhase == .active,
                          !receiving, !document.isInteractionLocked else { break }
                    attempted.insert(file)
                    let record = file.appendingPathExtension("json")
                    let receipt = file.appendingPathExtension("done")
                    guard !fm.fileExists(atPath: receipt.path) else { continue }
                    guard let payload = try? Data(contentsOf: record),
                          let arrival = try? JSONDecoder().decode(FTPArrival.self, from: payload) else {
                        error = T("A staged RAW is retained, but its import record could not be read.",
                                  "一张 RAW 已保留，但无法读取它的导入记录。",
                                  "一張 RAW 已保留，但無法讀取其匯入記錄。")
                        continue
                    }
                    if await receive([file], names: [file: arrival.name], film: arrival.film) {
                        guard document.save() else {
                            error = document.error
                            document.error = nil
                            break
                        }
                        do {
                            // Write the receipt before removing the staged RAW. A retransmit
                            // always finds the photo or its receipt, never a hole between them.
                            try fm.moveItem(at: record, to: receipt)
                            try fm.removeItem(at: file)
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    // Give the newest image's preview a chance to start before another import.
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    @discardableResult @MainActor private func receive(_ urls: [URL], names: [URL: String] = [:], film: String, picker: Bool = false,
                                                                 initialMarks marks: [URL: MobileImportedPhotoMarks] = [:]) async -> Bool {
        guard !urls.isEmpty else { return false }
        guard let stock = StockCatalog.shared.stock(film), stock.isFilm else {
            if picker {
                document.finishPhotoImportWithoutFiles()
                for url in urls { try? FileManager.default.removeItem(at: url) }
            }
            error = T("The chosen film is unavailable.", "所选胶片已不可用。", "所選膠片已無法使用。")
            return false
        }
        let previous = document.photos.count
        receiving = true; error = nil
        defer { receiving = false }
        document.error = nil
        await document.importFiles(urls, displayNames: names, removeSourcesAfterImport: picker,
                                   continuingPhotoSelection: picker, capturedFilm: stock, announceSuccess: false,
                                   requireLibraryCommit: !marks.isEmpty, initialMarks: marks).value
        if document.photos.count > previous { latest = document.photos.last }
        if let problem = document.error { error = problem; document.error = nil }
        else if document.photos.count == previous {
            error = T("The original was not added to the library.", "原片没有加入图库。", "原檔沒有加入圖庫。")
        }
        return document.photos.count > previous
    }
}

private struct MobileTetherCardBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let receiver: MobileTetherReceiver
    let error: String?
    let receiving: Bool
    let canImport: Bool
    let start: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Text(receiver.status).font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("tether.card-status")
                    if receiver.isImportingSelection {
                        ProgressView(value: Double(receiver.batchFinished), total: Double(receiver.batchTotal))
                    }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity)
                .padding()

                if !receiver.isRunning {
                    ContentUnavailableView {
                        Label(T("Connect a Camera", "连接相机", "連接相機"), systemImage: "cable.connector")
                    } actions: {
                        Button(T("Start USB Connection", "连接 USB 相机", "連接 USB 相機"), action: start)
                            .disabled(scenePhase != .active || receiving || !canImport)
                    }
                } else if !receiver.catalogReady {
                    ContentUnavailableView {
                        Label(T("Waiting for Camera", "等待相机", "等待相機"), systemImage: "camera")
                    } description: {
                        Text(T("Connect a data cable and choose the camera’s photo-transfer mode.",
                               "请连接数据线，并在相机上选择照片传输模式。",
                               "請接上傳輸線，並在相機上選擇照片傳輸模式。"))
                    }
                } else if receiver.cardPhotos.isEmpty {
                    ContentUnavailableView(T("No Supported Photos", "没有可导入的照片", "沒有可匯入的照片"),
                                           systemImage: "photo.on.rectangle.angled")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(receiver.cardPhotos) { photo in
                                tile(photo)
                            }
                        }
                        .padding(.horizontal)
                    }
                    .accessibilityIdentifier("tether.card-grid")
                }
            }
            .navigationTitle(T("Camera Card", "相机卡", "相機記憶卡"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(receiver.isImportingSelection
                           ? T("Stop", "停止", "停止")
                           : T("Done", "完成", "完成")) {
                        receiver.stop()
                        dismiss()
                    }
                    .disabled(receiving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(T("Import (\(receiver.selected.count))",
                             "导入（\(receiver.selected.count)）",
                             "匯入（\(receiver.selected.count)）")) {
                        receiver.importSelection()
                    }
                    .disabled(receiver.selected.isEmpty || receiver.isImportingSelection || receiving || !canImport)
                    .accessibilityIdentifier("tether.card-import")
                }
            }
        }
        .interactiveDismissDisabled(receiving || receiver.isImportingSelection)
        .task { if scenePhase == .active, canImport, !receiver.isRunning { start() } }
    }

    private func tile(_ photo: MobileTetherReceiver.CardPhoto) -> some View {
        let selected = receiver.selected.contains(photo.id)
        let imported = receiver.imported.contains(photo.id)
        return Button {
            receiver.toggleSelection(photo.id)
        } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(.quaternary)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let image = receiver.thumbnails[photo.id] {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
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
                                .padding(5)
                                .background(.black.opacity(0.65), in: .circle)
                                .padding(4)
                        }
                    }
                Text(photo.name).font(.caption).lineLimit(1).truncationMode(.middle)
            }
        }
        .buttonStyle(.plain)
        .disabled(imported || receiver.isImportingSelection)
        .accessibilityLabel(photo.name)
        .accessibilityValue(imported ? T("Imported", "已导入", "已匯入") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onAppear { receiver.showThumbnail(photo.id) }
        .onDisappear { receiver.hideThumbnail(photo.id) }
    }
}
#endif
