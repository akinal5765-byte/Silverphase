#if SILVERPHASE_APP && DEBUG
import SwiftUI
import UIKit

/// The camera never becomes a local library item merely by browsing.
@MainActor
struct MobileTetherPhotoDetail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let card: MobileTetherWiFiCardState
    let format: MobileTetherPhotoFormat
    let canImport: Bool
    let onBrowse: (UInt64) -> Void
    let save: @MainActor (URL, String) async -> Bool
    @State private var current: UInt64
    @State private var chrome = true
    @State private var info = false

    init(card: MobileTetherWiFiCardState, initialID: UInt64, format: MobileTetherPhotoFormat,
         canImport: Bool, onBrowse: @escaping (UInt64) -> Void,
         save: @escaping @MainActor (URL, String) async -> Bool) {
        self.card = card
        self.format = format
        self.canImport = canImport
        self.onBrowse = onBrowse
        self.save = save
        self._current = State(initialValue: initialID)
    }

    private var photos: [MobileTetherWiFiPhoto] { card.photos.filter { format.matches($0.name) } }
    private var photo: MobileTetherWiFiPhoto? { photos.first(where: { $0.id == current }) }
    private var showsChrome: Bool { chrome || voiceOver || card.importing }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let photo {
                ZStack(alignment: .bottom) {
                    if let image = displayImage(for: photo) {
                        CameraCardZoomImage(id: photo.id, name: photo.name, image: image,
                                            onTap: { setChrome(!chrome) },
                                            onZoomChrome: { setChrome($0) },
                                            onPage: selectNeighbor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .ignoresSafeArea()
                            .accessibilityIdentifier("tether.detail-image")
                    } else {
                        ZStack {
                            Color.black
                            if card.previewFailed == photo.id {
                                ContentUnavailableView(T("Preview Unavailable", "无法预览", "無法預覽"),
                                    systemImage: "photo", description: Text(T("You can still import the original.",
                                                                             "仍可导入原片。", "仍可匯入原檔。")))
                            } else {
                                ProgressView(T("Reading Preview…", "正在读取预览…", "正在讀取預覽…"))
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .gesture(DragGesture(minimumDistance: 22).onEnded { drag in
                            if abs(drag.translation.width) > abs(drag.translation.height) {
                                selectNeighbor(drag.translation.width < 0 ? 1 : -1)
                            }
                        })
                    }
                    if showsChrome {
                        filmstrip(photos)
                            .transition(.opacity)
                    }
                }
            } else {
                ContentUnavailableView(T("Camera Disconnected", "相机已断开", "相機已中斷連線"), systemImage: "wifi.slash")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(photo?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(showsChrome ? .visible : .hidden, for: .navigationBar)
        .toolbar(showsChrome ? .visible : .hidden, for: .bottomBar)
        .navigationBarBackButtonHidden(card.importing)
        .toolbar {
            if let photo, showsChrome {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(T("Photo Info", "照片信息", "相片資訊"), systemImage: "info.circle") { info = true }
                        .accessibilityIdentifier("tether.detail-info")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if card.importing { ProgressView() }
                    if let error = card.error { Text(error).font(.caption).lineLimit(2) }
                    Spacer()
                    Button(card.imported.contains(photo.id) ? T("Imported", "已导入", "已匯入") :
                            T("Import Original", "导入原片", "匯入原檔")) {
                        card.importOne(photo, save: save)
                    }
                    .tint(MobileStyle.accent)
                    .disabled(!canImport || card.importing || card.imported.contains(photo.id))
                    .accessibilityIdentifier("tether.detail-import")
                }
            }
        }
        .sheet(isPresented: $info) {
            if let photo {
                NavigationStack {
                    Form {
                        LabeledContent(T("Filename", "文件名", "檔案名稱"), value: photo.name)
                        LabeledContent(T("Original Format", "原片格式", "原檔格式"),
                                       value: MobileTetherPhotoFormat.fromFilename(photo.name).badge ??
                                           (photo.name as NSString).pathExtension.uppercased())
                        LabeledContent(T("File Size", "文件大小", "檔案大小"),
                                       value: ByteCountFormatter.string(fromByteCount: Int64(photo.byteCount), countStyle: .file))
                    }
                    .navigationTitle(T("Photo Info", "照片信息", "相片資訊"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(T("Done", "完成", "完成")) { info = false } } }
                }
                .presentationDetents([.medium, .large])
            }
        }
        .task(id: current) {
            onBrowse(current)
            card.requestPreview(photo)
            if let photo { card.showThumbnail(photo) }
            if let index = photos.firstIndex(where: { $0.id == current }), index >= photos.count - 4 { card.loadMore() }
        }
        .onDisappear { card.requestPreview(nil) }
    }

    private func displayImage(for photo: MobileTetherWiFiPhoto) -> CGImage? {
        if let preview = card.preview, preview.id == photo.id { return preview.image }
        return card.thumbnails[photo.id]
    }

    private func setChrome(_ visible: Bool) {
        guard visible != chrome else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { chrome = visible }
    }

    private func selectNeighbor(_ step: Int) {
        guard !card.importing, let index = photos.firstIndex(where: { $0.id == current }) else { return }
        let destination = index + step
        guard photos.indices.contains(destination) else {
            if step > 0 { card.loadMore() }
            return
        }
        choose(photos[destination].id)
    }

    private func choose(_ id: UInt64) {
        guard !card.importing else { return }
        current = id
        setChrome(true)
    }

    private func filmstrip(_ photos: [MobileTetherWiFiPhoto]) -> some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 2) {
                        ForEach(photos) { item in
                            Button { choose(item.id) } label: {
                                Color.white.opacity(0.12)
                                    .frame(width: 36, height: 54)
                                    .overlay {
                                        if let image = card.thumbnails[item.id] {
                                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                                        }
                                    }
                                    .clipped()
                                    .clipShape(.rect(cornerRadius: 4))
                                    .overlay {
                                        if current == item.id { RoundedRectangle(cornerRadius: 4).strokeBorder(.white, lineWidth: 1.5) }
                                    }
                                    .opacity(current == item.id ? 1 : 0.76)
                            }
                            .buttonStyle(.plain)
                            .disabled(card.importing)
                            .accessibilityLabel(item.name)
                            .accessibilityAddTraits(current == item.id ? .isSelected : [])
                            .id(item.id)
                            .onAppear { card.showThumbnail(item) }
                            .onDisappear { card.hideThumbnail(item.id) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, max(0, (geometry.size.width - 36) / 2), for: .scrollContent)
                .accessibilityIdentifier("tether.detail-filmstrip")
                .onAppear { proxy.scrollTo(current, anchor: .center) }
                .onChange(of: current) { _, value in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo(value, anchor: .center) }
                }
            }
        }
        .frame(height: 64)
    }
}

/// UIKit owns fit/pinch/pan, as it does in the local photo viewer. Camera
/// previews may replace thumbnails without resetting a user's zoom.
private struct CameraCardZoomImage: UIViewRepresentable {
    let id: UInt64
    let name: String
    let image: CGImage
    let onTap: () -> Void
    let onZoomChrome: (Bool) -> Void
    let onPage: (Int) -> Void

    func makeUIView(context: Context) -> Canvas { Canvas() }

    func updateUIView(_ view: Canvas, context: Context) {
        view.tap = onTap
        view.zoomChrome = onZoomChrome
        view.page = onPage
        view.bind(id: id, name: name, image: image)
    }

    final class Canvas: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private let surface = UIImageView()
        private var id: UInt64?
        private var raster: CGImage?
        private var viewport: CGSize = .zero
        private var refit = false
        private var lateral: UIPanGestureRecognizer!
        var tap: (() -> Void)?
        var zoomChrome: ((Bool) -> Void)?
        var page: ((Int) -> Void)?

        init() {
            super.init(frame: .zero)
            delegate = self
            minimumZoomScale = 1
            maximumZoomScale = 6
            bouncesZoom = true
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            backgroundColor = .black
            surface.contentMode = .scaleAspectFit
            addSubview(surface)
            isAccessibilityElement = true
            accessibilityTraits = [.image]
            let single = UITapGestureRecognizer(target: self, action: #selector(singleTap))
            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
            double.numberOfTapsRequired = 2
            single.require(toFail: double)
            addGestureRecognizer(single)
            addGestureRecognizer(double)
            lateral = UIPanGestureRecognizer(target: self, action: #selector(pagePan(_:)))
            lateral.maximumNumberOfTouches = 1
            lateral.delegate = self
            addGestureRecognizer(lateral)
            panGestureRecognizer.require(toFail: lateral)
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: T("Zoom in or out", "切换缩放", "切換縮放")) { [weak self] _ in
                    guard let self else { return false }
                    self.zoomAt(.init(x: self.surface.bounds.midX, y: self.surface.bounds.midY))
                    return true
                }
            ]
        }

        required init?(coder: NSCoder) { nil }

        func bind(id: UInt64, name: String, image: CGImage) {
            accessibilityLabel = name
            if self.id != id {
                self.id = id
                refit = true
            }
            guard raster !== image || refit else { return }
            if raster == nil { refit = true }
            raster = image
            surface.image = UIImage(cgImage: image)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let raster, bounds.width > 0, bounds.height > 0 else { return }
            if refit || viewport != bounds.size {
                refit = false
                viewport = bounds.size
                setZoomScale(1, animated: false)
                let scale = min(viewport.width / CGFloat(raster.width), viewport.height / CGFloat(raster.height))
                let fitted = CGSize(width: CGFloat(raster.width) * scale, height: CGFloat(raster.height) * scale)
                surface.frame = .init(origin: .zero, size: fitted)
                contentSize = fitted
            }
            centerImage()
        }

        private func centerImage() {
            let x = max((bounds.width - contentSize.width) / 2, 0)
            let y = max((bounds.height - contentSize.height) / 2, 0)
            surface.center = .init(x: contentSize.width / 2 + x, y: contentSize.height / 2 + y)
        }

        private var fitted: Bool { zoomScale <= minimumZoomScale + 0.015 }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { surface }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            zoomChrome?(false)
        }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            zoomChrome?(fitted)
        }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            if !fitted { zoomChrome?(false) }
        }

        @objc private func singleTap() { tap?() }
        @objc private func doubleTap(_ recognizer: UITapGestureRecognizer) {
            zoomAt(recognizer.location(in: surface))
        }

        private func zoomAt(_ point: CGPoint) {
            if !fitted {
                setZoomScale(1, animated: true)
                zoomChrome?(true)
            } else {
                let scale: CGFloat = 2.5
                let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
                zoomChrome?(false)
                zoom(to: .init(x: point.x - size.width / 2, y: point.y - size.height / 2,
                               width: size.width, height: size.height), animated: true)
            }
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === lateral else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
            let speed = lateral.velocity(in: self)
            return fitted && abs(speed.x) > abs(speed.y)
        }

        @objc private func pagePan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .changed:
                // Keep the current photo under the finger while fitted; zoomed
                // drags are handled by the native scroll view instead.
                let dx = gesture.translation(in: self).x
                surface.transform = .init(translationX: dx * 0.75, y: 0)
            case .ended:
                let dx = gesture.translation(in: self).x
                let velocity = gesture.velocity(in: self).x
                surface.transform = .identity
                if abs(dx) > 46 || (abs(dx) > 14 && abs(velocity) > 380) { page?(dx < 0 ? 1 : -1) }
            case .cancelled, .failed:
                surface.transform = .identity
            default: break
            }
        }
    }
}
#endif
