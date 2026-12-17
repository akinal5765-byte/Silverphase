#if SILVERPHASE_APP && DEBUG
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Only the source and the available actions differ from the local viewer.
@MainActor
struct MobileTetherPhotoDetail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let card: MobileTetherWiFiCardState
    let filter: MobileTetherCatalogueFilter
    let canImport: Bool
    let gridFrames: [UInt64: CGRect]
    let gridBackdrop: UIImage?
    let entryImage: CGImage?
    let entryRadius: CGFloat
    let initialWindowSize: CGSize
    let initialHingeClosed: Bool?
    let onBrowse: (UInt64) -> Void
    let onDismiss: () -> Void
    let save: @MainActor (URL, String) async -> Bool
    let initialID: UInt64

    @State private var current: UInt64
    @State private var chrome = true
    @State private var phoneWindowSize: CGSize = .zero
    private enum HingeReading { case pending, measured(Bool?) }
    @State private var hinge: HingeReading = .pending
    @State private var pulling = false
    @State private var info = false
    @State private var entryCurtain: Bool
    @State private var entryPending: Bool
    @State private var filenameFrame: CGRect?
    @State private var backCommand = 0
    @State private var pendingForward: UInt64?
    @State private var unusedLocalCache = LibraryThumbnailCache()

    init(card: MobileTetherWiFiCardState, initialID: UInt64, filter: MobileTetherCatalogueFilter,
         canImport: Bool, gridFrames: [UInt64: CGRect], gridBackdrop: UIImage?, entryImage: CGImage?,
         entryRadius: CGFloat, initialWindowSize: CGSize, initialHingeClosed: Bool?,
         onBrowse: @escaping (UInt64) -> Void, onDismiss: @escaping () -> Void,
         save: @escaping @MainActor (URL, String) async -> Bool) {
        self.card = card
        self.initialID = initialID
        self.filter = filter
        self.canImport = canImport
        self.gridFrames = gridFrames
        self.gridBackdrop = gridBackdrop
        self.entryImage = entryImage
        self.entryRadius = entryRadius
        self.initialWindowSize = initialWindowSize
        self.initialHingeClosed = initialHingeClosed
        self.onBrowse = onBrowse
        self.onDismiss = onDismiss
        self.save = save
        self._current = State(initialValue: initialID)
        let hasEntrySeed = gridFrames[initialID] != nil && entryImage != nil
        self._entryCurtain = State(initialValue: gridBackdrop != nil && hasEntrySeed)
        self._entryPending = State(initialValue: hasEntrySeed)
    }

    private var photos: [MobileTetherWiFiPhoto] { card.catalogue(for: filter.day).filter(filter.includes) }
    private var photo: MobileTetherWiFiPhoto? { photos.first(where: { $0.id == current }) }
    private var showsChrome: Bool { (chrome && !pulling) || voiceOver || card.importing }

    var body: some View {
        NavigationStack {
            Group {
                if let photo {
                    LibraryDetailCanvasLayout(showsControls: showsChrome, usesSideToolbar: usesSideToolbar) {
                        canvas(photo).allowsHitTesting(!card.importing)
                    } filmstrip: {
                        self.filmstrip
                    }
                } else {
                    // Still reachable if the cover outlives the camera catalogue.
                    Button(T("Back", "返回", "返回"), systemImage: "chevron.left", action: onDismiss)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("tether.detail-back")
                }
            }
            .background(MobileStyle.canvas.ignoresSafeArea())
            .overlay(alignment: .topLeading) { if let photo, showsChrome { selectionBelowFilename(photo) } }
            .overlay(alignment: .bottomLeading) {
                if pendingForward != nil, showsChrome {
                    ProgressView().padding(.leading, 16).padding(.bottom, 66)
                        .accessibilityLabel(T("Reading Camera Card", "正在读取相机卡", "正在讀取相機記憶卡"))
                }
            }
            .overlay {
                MobileCameraTransferNotice(card: card, isCovered: info)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(showsChrome ? .visible : .hidden, for: .navigationBar)
            .toolbar(showsChrome ? .visible : .hidden, for: .bottomBar)
            .toolbarBackground(.hidden, for: .navigationBar, .bottomBar)
            .modifier(DetailNoScrollMask())
            .modifier(DetailToolbarAxis(usesTop: placement == .iPad || placement == .duoPortrait))
            .toolbar {
                if let photo, showsChrome { actions(photo) }
            }
        }
        .tint(.primary)
        .modifier(LibraryDetailEntryBackdrop(image: gridBackdrop, visible: entryCurtain && !reduceMotion))
        .background {
            ProcessBarGeometryProbe(windowSizeChanged: { phoneWindowSize = $0 },
                                    hingeChanged: { hinge = .measured($0) })
                .allowsHitTesting(false)
        }
        .sheet(isPresented: $info) {
            if let photo {
                MobilePhotoInfoPage(photo: nil, originalURL: nil, thumbnailURL: nil,
                    remoteName: photo.name, remoteThumbnail: displayImage(photo),
                    remoteMetadata: .init(typeIdentifier: UTType(filenameExtension: (photo.name as NSString).pathExtension)?.identifier,
                                          bytes: Int64(photo.byteCount), capturedAt: photo.capturedAt))
            }
        }
        .task(id: current) {
            guard let photo else { return }
            onBrowse(current)
            card.requestPreview(photo)
            if card.hasMore(for: filter.day), let index = photos.firstIndex(where: { $0.id == current }),
               index >= photos.count - 4 { card.loadMore(matching: filter) }
        }
        .onChange(of: card.connected, initial: true) { _, connected in
            if !connected { onDismiss() }
        }
        .onChange(of: card.pageRevision) { _, _ in advancePending() }
        .onChange(of: card.loadingPage) { _, loading in if !loading { advancePending() } }
        .onDisappear {
            card.requestPreview(nil)
            card.setDetailThumbnailWindow([])
        }
    }

    @ToolbarContentBuilder private func actions(_ photo: MobileTetherWiFiPhoto) -> some ToolbarContent {
        MobileLibraryToolbarItem(placement: .topBarLeading, vertical: usesSideToolbar) {
            Button(T("Back", "返回", "返回"), systemImage: "chevron.left") {
                if displayImage(photo) == nil || reduceMotion { onDismiss() }
                else { backCommand += 1 }
            }
            .labelStyle(.iconOnly)
            .disabled(card.importing)
            .accessibilityIdentifier("tether.detail-back")
        }
        if #available(iOS 27.1, *) {
            filenameItem(photo).axisBehavior(.horizontalOnly)
                .visibilityPriority(.init(higherThan: .high))
                .sharedBackgroundVisibility(.hidden)
        } else if #available(iOS 26, *) {
            filenameItem(photo).sharedBackgroundVisibility(.hidden)
        } else {
            filenameItem(photo)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button(T("Photo Info", "照片信息", "相片資訊"), systemImage: "info.circle") { info = true }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("tether.detail-info")
        }
        if #available(iOS 26, *), !usesSideToolbar {
            ToolbarSpacer(.flexible, placement: .bottomBar)
        }
        LibraryTransferToolbarItem(id: "camera.detail.native-import", vertical: usesSideToolbar) {
            MobileCameraImportButton(card: card, canImport: canImport, identifier: "tether.detail-import-selection") {
                card.importSelection(save)
            }
        }
    }

    private var usesSideToolbar: Bool {
        placement == .systemSide
    }

    private var hingeClosed: Bool? {
        switch hinge {
        case .pending: initialHingeClosed
        case .measured(let value): value
        }
    }

    private var placement: LibraryDetailToolbarPlacement {
        .resolve(window: phoneWindowSize == .zero ? initialWindowSize : phoneWindowSize, hingeClosed: hingeClosed)
    }

    private func filenameItem(_ photo: MobileTetherWiFiPhoto) -> ToolbarItem<String, some View> {
        ToolbarItem(id: "camera.detail.native-filename", placement: .topBarLeading) {
            LibraryDetailFilename(name: photo.name)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("tether.detail-filename")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if !frame.isEmpty && filenameFrame != frame { filenameFrame = frame }
                }
        }
    }

    private func selectionBelowFilename(_ photo: MobileTetherWiFiPhoto) -> some View {
        GeometryReader { geometry in
            if let filenameFrame {
                let content = geometry.frame(in: .global)
                selectionButton(photo)
                    .padding(.leading, max(0, filenameFrame.minX - content.minX))
                    .padding(.top, max(0, filenameFrame.maxY + EditorDesign.unit - content.minY))
            }
        }
    }

    private func selectionButton(_ photo: MobileTetherWiFiPhoto) -> some View {
        let checked = card.selected.contains(photo.id)
        let imported = card.imported.contains(photo.id)
        return Button {
            card.toggle(photo.id)
        } label: {
            CameraDetailSelectionGlyph(checked: checked, imported: imported, reduceMotion: reduceMotion)
                .frame(width: 44, height: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(CameraDetailSelectionPressStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(T("Select Photo", "勾选照片", "勾選相片"))
        .accessibilityValue(imported ? T("Imported", "已导入", "已匯入") :
            (checked ? T("Selected", "已选择", "已選擇") : T("Not selected", "未选择", "未選擇")))
        .accessibilityAddTraits(checked ? .isSelected : [])
        .disabled(card.importing || imported)
        .accessibilityIdentifier("tether.detail-select")
    }

    private func canvas(_ photo: MobileTetherWiFiPhoto) -> some View {
        // A fast Wi-Fi preview may arrive before the opening zoom ends.
        // Keep the photographed tile's fit stable through the hand-off.
        let ready = entryPending && photo.id == initialID ? entryImage ?? displayImage(photo) : displayImage(photo)
        return ZStack {
            DetailZoomCanvas(photoID: key(photo.id), name: photo.name, image: ready,
                             reduceMotion: reduceMotion, developed: false, tile: nil,
                             comparisonTile: nil,
                             nativeOutput: ready.map { CGSize(width: $0.width, height: $0.height) } ?? .zero,
                             originalNativeOutput: .zero,
                             nativeZoomCommand: 0, fitZoomCommand: 0, comparisonImage: nil,
                             onCompare: { _ in }, onDemand: { _ in },
                             prefersCoverFill: hingeClosed != nil, neighbors: neighbors,
                             gridBackdrop: gridBackdrop, gridTarget: gridFrames[current], entryTarget: gridFrames[initialID],
                             entryImage: entryImage, entryRadius: entryRadius, backCommand: backCommand,
                             onEntryStarted: { entryCurtain = false }, onPage: page,
                             onPull: { pulling = card.importing ? false : $0 },
                             onDismiss: { if !card.importing { onDismiss() } },
                             onTap: { if !voiceOver { setChrome(!chrome) } },
                             onZoomChrome: { id, visible in
                                if !voiceOver, id == key(current) { setChrome(visible) }
                             }, onUnloadedPage: { step in
                                if step > 0, card.hasMore(for: filter.day), !card.importing {
                                    pendingForward = current
                                    advancePending()
                                }
                             }, onEntryFinished: { entryPending = false })
            if ready == nil {
                if card.previewFailed == photo.id {
                    Label(T("Preview unavailable", "无法显示预览", "無法顯示預覽"), systemImage: "photo")
                        .foregroundStyle(.secondary).allowsHitTesting(false)
                } else { ProgressView().allowsHitTesting(false).accessibilityHidden(true) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private var neighbors: [Int: DetailPageNeighbor] {
        guard let index = photos.firstIndex(where: { $0.id == current }) else { return [:] }
        return [-1, 1].reduce(into: [:]) { values, step in
            let target = index + step
            if photos.indices.contains(target) {
                let item = photos[target]
                values[step] = DetailPageNeighbor(id: key(item.id), image: displayImage(item))
            }
        }
    }

    private var filmstrip: some View {
        let lookup = Dictionary(uniqueKeysWithValues: photos.map { (key($0.id), $0) })
        return DetailFilmstrip(photoIDs: photos.map { key($0.id) },
            contentRevision: .init(records: UInt64(card.pageRevision), previews: card.thumbnailRevision,
                cropRemapsEffects: false, diBlueCompensation: false, rawDecodeSharpening: false),
            thumbnails: unusedLocalCache, item: { _ in nil }, selection: key(current),
            reduceMotion: reduceMotion, onScrubbing: { _ in },
            onSelect: { id, _ in if let item = lookup[id] { choose(item.id) } },
            remoteItem: { id in lookup[id].map { ($0.name, card.thumbnails[$0.id]) } },
            remoteWindow: { ids in card.setDetailThumbnailWindow(ids.map(MobileTetherWiFiCardBrowser.recordID)) })
            .modifier(LibraryDetailFilmstripChrome())
            .allowsHitTesting(!card.importing)
    }

    private func key(_ id: UInt64) -> UUID { MobileTetherWiFiCardBrowser.tileID(id) }

    private func displayImage(_ photo: MobileTetherWiFiPhoto) -> CGImage? {
        if let preview = card.preview, preview.id == photo.id { return preview.image }
        return card.thumbnails[photo.id] ?? (photo.id == initialID ? entryImage : nil)
    }

    private func setChrome(_ visible: Bool) {
        guard visible != chrome else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { chrome = visible }
    }

    private func page(_ step: Int) {
        guard !card.importing, let index = photos.firstIndex(where: { $0.id == current }) else { return }
        let destination = index + step
        if photos.indices.contains(destination) { choose(photos[destination].id) }
    }

    private func choose(_ id: UInt64) {
        guard !card.importing else { return }
        pendingForward = nil
        current = id
    }

    private func advancePending() {
        guard let anchor = pendingForward, anchor == current,
              let index = photos.firstIndex(where: { $0.id == anchor }) else { return }
        if photos.indices.contains(index + 1) { choose(photos[index + 1].id) }
        else if card.hasMore(for: filter.day) { card.loadMore(matching: filter) }
        else { pendingForward = nil }
    }
}

private struct CameraDetailSelectionGlyph: View {
    let checked: Bool
    let imported: Bool
    let reduceMotion: Bool
    private var marked: Bool { checked || imported }

    var body: some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 1.5)
                .shadow(color: .black.opacity(0.6), radius: 1, y: 0.5)
            Circle().fill(imported ? .white : MobileStyle.accent)
                .scaleEffect(marked ? 1 : 0)
            CheckStroke().trim(from: 0, to: marked ? 1 : 0)
                .stroke(imported ? .black : .white,
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .padding(5)
        }
        .frame(width: 22, height: 22)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: marked)
        .accessibilityHidden(true)
    }

    private struct CheckStroke: Shape {
        func path(in rect: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: rect.minX + rect.width * 0.10, y: rect.minY + rect.height * 0.52))
                p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.40, y: rect.minY + rect.height * 0.81))
                p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.92, y: rect.minY + rect.height * 0.20))
            }
        }
    }
}

private struct CameraDetailSelectionPressStyle: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.91 : 1, anchor: .leading)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
#endif
