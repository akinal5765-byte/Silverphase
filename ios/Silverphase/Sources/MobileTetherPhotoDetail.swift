#if SILVERPHASE_APP && (DEBUG || SILVERPHASE_SONY_CAMERA_CANDIDATE)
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
    let onBrowse: (UInt64) -> Void
    let onDismiss: () -> Void
    let save: @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool
    let initialID: UInt64

    @State private var importPlan: MobileCameraImportPlan?
    @State private var current: UInt64
    @State private var chrome = true
    @State private var phoneWindowSize: CGSize = .zero
    @State private var hingeClosed: Bool?
    @State private var pulling = false
    @State private var info = false
    @State private var entryCurtain: Bool
    @State private var backCommand = 0
    @State private var pendingForward: UInt64?
    @State private var unusedLocalCache = LibraryThumbnailCache()

    init(card: MobileTetherWiFiCardState, initialID: UInt64, filter: MobileTetherCatalogueFilter,
         canImport: Bool, gridFrames: [UInt64: CGRect], gridBackdrop: UIImage?, entryImage: CGImage?,
         onBrowse: @escaping (UInt64) -> Void, onDismiss: @escaping () -> Void,
         save: @escaping @MainActor (URL, String, MobileImportedPhotoMarks) async -> Bool) {
        self.card = card
        self.initialID = initialID
        self.filter = filter
        self.canImport = canImport
        self.gridFrames = gridFrames
        self.gridBackdrop = gridBackdrop
        self.entryImage = entryImage
        self.onBrowse = onBrowse
        self.onDismiss = onDismiss
        self.save = save
        self._current = State(initialValue: initialID)
        self._entryCurtain = State(initialValue: gridBackdrop != nil && entryImage != nil)
    }

    private var photos: [MobileTetherWiFiPhoto] { card.catalogue(for: filter.day).filter(filter.includes) }
    private var photo: MobileTetherWiFiPhoto? { photos.first(where: { $0.id == current }) }
    private var showsChrome: Bool { (chrome && !pulling && !entryCurtain) || voiceOver || card.importing }

    var body: some View {
        NavigationStack {
            ZStack {
                if let photo {
                    canvas(photo).ignoresSafeArea(.container, edges: .all).allowsHitTesting(!card.importing)
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if showsChrome { filmstrip.frame(height: 58).transition(.opacity) }
                    }
                    .padding(.bottom, usesSideToolbar ? EditorDesign.contentInset : 0)
                    .ignoresSafeArea(.container, edges: usesSideToolbar ? .bottom : [])
                    .allowsHitTesting(showsChrome)
                    .accessibilityHidden(!showsChrome)
                    if entryCurtain, let gridBackdrop {
                        Image(uiImage: gridBackdrop).resizable().scaledToFill()
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .background(Color.black.ignoresSafeArea())
            .background {
                ProcessBarGeometryProbe(windowSizeChanged: { phoneWindowSize = $0 },
                                        hingeChanged: { hingeClosed = $0 })
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                if let photo, showsChrome {
                    selectionHeader(photo)
                        .padding(.leading, 16)
                        .padding(.trailing, 56)
                        .padding(.top, 8)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if pendingForward != nil, showsChrome {
                    ProgressView().padding(.leading, 16).padding(.bottom, 66)
                        .accessibilityLabel(T("Reading Camera Card", "正在读取相机卡", "正在讀取相機記憶卡"))
                }
            }
            .overlay {
                MobileCameraTransferNotice(card: card, isCovered: info || importPlan != nil)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(showsChrome ? .visible : .hidden, for: .navigationBar)
            .toolbar(showsChrome ? .visible : .hidden, for: .bottomBar)
            .toolbarBackground(.hidden, for: .navigationBar, .bottomBar)
            .modifier(DetailToolbarAxis(usesTop: UIDevice.current.userInterfaceIdiom == .pad))
            .toolbar {
                if let photo, showsChrome { actions(photo) }
            }
        }
        .cameraImportChoice(card: card, plan: $importPlan, save: save)
        .onChange(of: card.connected) { _, connected in if !connected { importPlan = nil } }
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
        .onChange(of: card.pageRevision) { _, _ in advancePending() }
        .onChange(of: card.loadingPage) { _, loading in if !loading { advancePending() } }
        .onDisappear {
            card.requestPreview(nil)
            card.setDetailThumbnailWindow([])
        }
    }

    @ToolbarContentBuilder private func actions(_ photo: MobileTetherWiFiPhoto) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(T("Back", "返回", "返回"), systemImage: "chevron.left") {
                if displayImage(photo) == nil || reduceMotion { onDismiss() }
                else { backCommand += 1 }
            }
            .labelStyle(.iconOnly)
            .disabled(card.importing)
            .accessibilityIdentifier("tether.detail-back")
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
                card.prepareImport(choose: { importPlan = $0 }, save: save)
            }
        }
    }

    private var usesSideToolbar: Bool {
        libraryUsesSystemSideToolbar(window: phoneWindowSize, hingeClosed: hingeClosed)
    }

    private func selectionHeader(_ photo: MobileTetherWiFiPhoto) -> some View {
        let checked = card.selected.contains(photo.id)
        let imported = card.imported.contains(photo.id)
        return VStack(alignment: .leading, spacing: 4) {
            Text(photo.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.68), in: Capsule())
                .accessibilityIdentifier("tether.detail-filename")
            Button {
                card.toggle(photo.id)
            } label: {
                LibraryPhotoSelectionGlyph(state: imported ? .imported : checked ? .selected : .unselected)
                    .id(photo.id)
                    .frame(width: LibraryPhotoSelectionIndicator.diameter, height: LibraryPhotoSelectionIndicator.diameter)
                    .frame(width: 44, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(T("Select Photo", "勾选照片", "勾選相片"))
            .accessibilityValue(imported ? T("Imported", "已导入", "已匯入") :
                (checked ? T("Selected", "已选择", "已選擇") : T("Not selected", "未选择", "未選擇")))
            .accessibilityAddTraits(checked ? .isSelected : [])
            .disabled(card.importing || imported)
            .accessibilityIdentifier("tether.detail-select")
        }
    }

    private func canvas(_ photo: MobileTetherWiFiPhoto) -> some View {
        let ready = displayImage(photo)
        return ZStack {
            DetailZoomCanvas(photoID: key(photo.id), name: photo.name, image: ready,
                             reduceMotion: reduceMotion, developed: false, tile: nil,
                             comparisonTile: nil,
                             nativeOutput: ready.map { CGSize(width: $0.width, height: $0.height) } ?? .zero,
                             originalNativeOutput: .zero,
                             nativeZoomCommand: 0, fitZoomCommand: 0, comparisonImage: nil,
                             onCompare: { _ in }, onDemand: { _ in },
                             prefersCoverFill: false, neighbors: neighbors,
                             gridBackdrop: gridBackdrop, gridTarget: gridFrames[current], entryTarget: gridFrames[initialID],
                             entryImage: entryImage, entryRadius: 0, backCommand: backCommand,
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
                             })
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
#endif
