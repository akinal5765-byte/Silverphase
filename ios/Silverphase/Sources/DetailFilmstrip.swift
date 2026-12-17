import SwiftUI
import UIKit

/// Gallery thumbnail navigation: native momentum, a fixed center target, and
/// visual emphasis that never changes the collection's layout geometry.
struct DetailFilmstrip: UIViewRepresentable {
    struct Item: Equatable {
        let id: UUID
        let name: String
        let previewURL: URL
        let sourceURL: URL
        let version: Int
        var request: LibraryThumbnailRequest {
            LibraryThumbnailRequest(original: sourceURL, preview: previewURL, version: version)
        }
    }

    struct ContentRevision: Equatable {
        let records: UInt64
        let previews: UInt64
        let cropRemapsEffects: Bool
        let diBlueCompensation: Bool
        let rawDecodeSharpening: Bool
    }

    let photoIDs: [UUID]
    let contentRevision: ContentRevision
    let thumbnails: LibraryThumbnailCache
    let item: (UUID) -> Item?
    let selection: UUID
    let reduceMotion: Bool
    let onScrubbing: (Bool) -> Void
    let onSelect: (UUID, CGImage?) -> Void
    // The same native strip accepts a read-only camera thumbnail source.
    var remoteItem: ((UUID) -> (name: String, image: CGImage?)?)? = nil
    var remoteWindow: (([UUID]) -> Void)? = nil

    private static let itemWidth: CGFloat = 26
    private static let expandedWidth: CGFloat = 36
    private static let itemHeight: CGFloat = 54
    private static let spacing: CGFloat = 2
    private static let cellIdentifier = "gallery-filmstrip"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: Self.itemWidth, height: Self.itemHeight)
        layout.minimumLineSpacing = Self.spacing
        layout.minimumInteritemSpacing = 0

        let view = StripCollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.decelerationRate = .normal
        view.scrollsToTop = false
        view.alwaysBounceHorizontal = photoIDs.count > 1
        if #available(iOS 26.0, *) {
            view.topEdgeEffect.isHidden = true
            view.bottomEdgeEffect.isHidden = true
        }
        view.register(ThumbnailCell.self, forCellWithReuseIdentifier: Self.cellIdentifier)
        view.allowsSelection = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapThumbnail(_:)))
        tap.require(toFail: view.panGestureRecognizer)
        view.addGestureRecognizer(tap)
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "photo-detail.filmstrip"
        view.isAccessibilityElement = false

        let coordinator = context.coordinator
        coordinator.view = view
        view.onViewportChange = { [weak coordinator] in coordinator?.viewportChanged() }
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.update(photoIDs: photoIDs, contentRevision: contentRevision, thumbnails: thumbnails, item: item,
                                   selection: selection, reduceMotion: reduceMotion,
                                   onScrubbing: onScrubbing, onSelect: onSelect,
                                   remoteItem: remoteItem, remoteWindow: remoteWindow)
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        weak var view: UICollectionView?
        private var photoIDs: [UUID] = []
        private var item: ((UUID) -> Item?)?
        private var contentRevision: ContentRevision?
        private var thumbnails: LibraryThumbnailCache?
        private var warming: Task<Void, Never>?
        private var warmAnchor: Int?
        private var warmRadius = 0
        private var remoteItem: ((UUID) -> (name: String, image: CGImage?)?)?
        private var remoteWindow: (([UUID]) -> Void)?
        private var remoteIDs: [UUID] = []
        private var itemIndexes: [UUID: Int] = [:]
        private var selected: UUID?
        private var onSelect: ((UUID, CGImage?) -> Void)?
        private var onScrubbing: ((Bool) -> Void)?
        private var isScrubbing = false
        private var lastBinding: UUID?
        private var reduceMotion = false
        private var programmatic = false
        private var layoutUpdate = false

        func update(photoIDs newIDs: [UUID], contentRevision: ContentRevision, thumbnails: LibraryThumbnailCache,
                    item: @escaping (UUID) -> Item?,
                    selection: UUID, reduceMotion: Bool,
                    onScrubbing: @escaping (Bool) -> Void, onSelect: @escaping (UUID, CGImage?) -> Void,
                    remoteItem: ((UUID) -> (name: String, image: CGImage?)?)?, remoteWindow: (([UUID]) -> Void)?) {
            guard let view else { return }
            let contentChanged = self.contentRevision != contentRevision || self.thumbnails !== thumbnails
            self.thumbnails = thumbnails
            if contentChanged || photoIDs != newIDs { warmAnchor = nil }
            self.contentRevision = contentRevision
            self.onSelect = onSelect
            self.remoteItem = remoteItem
            self.remoteWindow = remoteWindow
            self.onScrubbing = onScrubbing
            self.item = item
            view.alwaysBounceHorizontal = newIDs.count > 1
            self.reduceMotion = reduceMotion
            if photoIDs != newIDs {
                let old = layoutUpdate
                layoutUpdate = true
                photoIDs = newIDs
                itemIndexes = newIDs.enumerated().reduce(into: [:]) { $0[$1.element] = $1.offset }
                selected = selection
                programmatic = false
                view.reloadData()
                viewportChanged()
                layoutUpdate = old
                if isScrubbing { finishScrubbing() }
            } else if contentChanged {
                // Recipe hashes and file URLs are only materialized for the
                // cells UIKit displays, not the thousands of offscreen items.
                for index in view.indexPathsForVisibleItems {
                    configure(view.cellForItem(at: index) as? ThumbnailCell, at: index)
                }
            }
            // User-driven scrubbing is the source of truth until UIKit
            // settles. A representable update can contain an older binding
            // while the pan delegate is still in the same run-loop turn.
            if selection != lastBinding {
                lastBinding = selection
                if !isScrubbing, selection != selected {
                    selected = selection
                    align(selection, animated: true)
                }
            }
            if remoteItem != nil { warmNearby() }
            updateVisibleEffects()
            warmNearby()
        }

        func viewportChanged() {
            guard let view, view.bounds.width > 0 else { return }
            let old = layoutUpdate
            layoutUpdate = true
            defer { layoutUpdate = old }
            let padding = max(0, (view.bounds.width - DetailFilmstrip.itemWidth) / 2)
            let insets = UIEdgeInsets(top: 0, left: padding, bottom: 0, right: padding)
            if view.contentInset != insets { view.contentInset = insets }
            view.layoutIfNeeded()
            if !view.isTracking, !view.isDragging, !view.isDecelerating, let selected {
                // A resize can interrupt the snap animation before its end
                // callback. This branch is already outside an active pan.
                programmatic = false
                align(selected, animated: false)
                if isScrubbing { finishScrubbing() }
            }
            updateVisibleEffects()
            warmNearby()
        }

        private func indexNearest(to center: CGFloat) -> Int? {
            guard let view, !photoIDs.isEmpty else { return nil }
            let radius = DetailFilmstrip.itemWidth * 2
            let region = CGRect(x: center - radius, y: 0, width: radius * 2, height: view.bounds.height)
            return view.collectionViewLayout.layoutAttributesForElements(in: region)?
                .filter { $0.representedElementCategory == .cell }
                .min { abs($0.center.x - center) < abs($1.center.x - center) }?
                .indexPath.item
        }

        private func offset(for index: Int) -> CGFloat? {
            guard let view, let center = view.collectionViewLayout
                .layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.center.x else { return nil }
            let minimum = -view.adjustedContentInset.left
            let maximum = max(minimum, view.contentSize.width - view.bounds.width + view.adjustedContentInset.right)
            return min(maximum, max(minimum, center - view.bounds.width / 2))
        }

        private func align(_ id: UUID, animated: Bool) {
            guard let view, let index = itemIndexes[id], let x = offset(for: index) else { return }
            guard abs(view.contentOffset.x - x) > 0.5 else {
                updateVisibleEffects()
                return
            }
            programmatic = animated && !reduceMotion && view.window != nil
            updateVisibleEffects(animated: programmatic)
            view.setContentOffset(CGPoint(x: x, y: view.contentOffset.y), animated: programmatic)
            updateVisibleEffects()
        }

        private func select(_ id: UUID) {
            guard selected != id else { return }
            selected = id
            lastBinding = id
            let index = itemIndexes[id].map { IndexPath(item: $0, section: 0) }
            let cell = index.flatMap { view?.cellForItem(at: $0) as? ThumbnailCell }
            onSelect?(id, cell?.preview ?? (item?(id)).flatMap { item in
                guard let thumbnails else { return nil }
                return thumbnails.entry(for: thumbnails.preparedRequest(matching: item.request) ?? item.request).image
            })
            warmNearby()
        }

        private func choose(_ id: UUID) {
            select(id)
            align(id, animated: true)
            updateVisibleEffects()
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { photoIDs.count }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: DetailFilmstrip.cellIdentifier, for: indexPath)
            configure(cell as? ThumbnailCell, at: indexPath)
            return cell
        }

        private func configure(_ cell: ThumbnailCell?, at indexPath: IndexPath) {
            guard let cell, photoIDs.indices.contains(indexPath.item) else { return }
            let id = photoIDs[indexPath.item]
            if let remoteItem {
                guard let remote = remoteItem(id) else { return }
                cell.configureRemote(id: id, name: remote.name, image: remote.image)
            } else {
                guard let item = item?(id), let thumbnails else { return }
                cell.configure(item, thumbnails: thumbnails)
            }
            cell.activate = { [weak self] in self?.choose(id) }
            applyEffects(to: cell, at: indexPath)
        }

        private func warmNearby() {
            guard let view, view.bounds.width > 0, let selected, let center = itemIndexes[selected] else { return }
            if remoteItem != nil {
                let radius = min(18, Int(ceil(view.bounds.width / (DetailFilmstrip.itemWidth + DetailFilmstrip.spacing))) + 2)
                let ids = ([center] + (1...radius).flatMap { [center - $0, center + $0] })
                    .filter { photoIDs.indices.contains($0) }.map { photoIDs[$0] }
                guard ids != remoteIDs else { return }
                remoteIDs = ids
                Task { @MainActor [weak self] in
                    guard let self, self.remoteIDs == ids else { return }
                    self.remoteWindow?(ids)
                }
                return
            }
            guard let item, let thumbnails else { return }
            // First warm the onscreen window, then enough on either side to
            // stay ahead of normal scrolling. Coalesce center changes during
            // scrubbing instead of rebuilding the queue for every selection.
            let pitch = DetailFilmstrip.itemWidth + DetailFilmstrip.spacing
            let radius = min(32, Int(ceil(view.bounds.width / pitch)) + 4)
            if let warmAnchor, warmRadius == radius, abs(center - warmAnchor) < max(3, radius / 3) { return }
            warming?.cancel()
            warmAnchor = center
            warmRadius = radius
            let indexes = [center] + (1...radius).flatMap { [center - $0, center + $0] }
            let requests = indexes.compactMap { index -> LibraryThumbnailRequest? in
                guard photoIDs.indices.contains(index), let request = item(photoIDs[index])?.request else { return nil }
                return thumbnails.preparedRequest(matching: request) == nil ? request : nil
            }
            warming = Task(priority: .utility) {
                await thumbnails.prepare(requests)
            }
        }

        @objc func tapThumbnail(_ tap: UITapGestureRecognizer) {
            guard let view, tap.state == .ended else { return }
            let point = tap.location(in: view)
            for case let cell as ThumbnailCell in view.visibleCells {
                let art = cell.convert(cell.artworkFrame, to: view)
                guard art.insetBy(dx: -DetailFilmstrip.spacing / 2, dy: -4).contains(point),
                      let index = view.indexPath(for: cell), photoIDs.indices.contains(index.item) else { continue }
                choose(photoIDs[index.item])
                break
            }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            programmatic = false
            if !isScrubbing {
                isScrubbing = true
                onScrubbing?(true)
            }
            updateVisibleEffects(animated: true)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !layoutUpdate else { return }
            if isScrubbing, !programmatic {
                let center = scrollView.contentOffset.x + scrollView.bounds.width / 2
                if let index = indexNearest(to: center), photoIDs.indices.contains(index) { select(photoIDs[index]) }
            }
            updateVisibleEffects()
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let center = targetContentOffset.pointee.x + scrollView.bounds.width / 2
            if let index = indexNearest(to: center), let x = offset(for: index) {
                targetContentOffset.pointee.x = x
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle(scrollView) }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settle(scrollView) }
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            guard programmatic, !scrollView.isDragging else { return }
            programmatic = false
            finishScrubbing()
        }

        private func settle(_ scrollView: UIScrollView) {
            if let index = indexNearest(to: scrollView.contentOffset.x + scrollView.bounds.width / 2),
               photoIDs.indices.contains(index) {
                let id = photoIDs[index]
                select(id)
                align(id, animated: true)
            }
            if !programmatic { finishScrubbing() }
        }

        private func finishScrubbing() {
            if isScrubbing {
                isScrubbing = false
                onScrubbing?(false)
            }
            updateVisibleEffects(animated: true)
        }

        private func updateVisibleEffects(animated: Bool = false) {
            guard let view else { return }
            for cell in view.visibleCells {
                if let cell = cell as? ThumbnailCell, let index = view.indexPath(for: cell) {
                    applyEffects(to: cell, at: index, animated: animated)
                }
            }
        }

        private func applyEffects(to cell: ThumbnailCell, at index: IndexPath, animated: Bool = false) {
            guard photoIDs.indices.contains(index.item) else { return }
            let anchor = selected.flatMap { itemIndexes[$0] }
            let isSelected = index.item == anchor
            let moving = isScrubbing || programmatic
            // Keep UIKit's scroll geometry fixed. At rest the chosen picture
            // widens around its center; neighbors make room without overlap.
            let extra = DetailFilmstrip.expandedWidth - DetailFilmstrip.itemWidth
            let offset: CGFloat
            if !moving, let anchor, index.item != anchor {
                offset = (index.item < anchor ? -1 : 1) * extra / 2
            } else {
                offset = 0
            }
            cell.apply(width: DetailFilmstrip.itemWidth + (isSelected && !moving ? extra : 0),
                       offset: offset, selected: isSelected, animated: animated && !reduceMotion)
        }
    }

    private final class StripCollectionView: UICollectionView {
        var onViewportChange: (() -> Void)?
        private var viewport = CGSize.zero
        private var viewportUpdateQueued = false

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != viewport, bounds.width > 0 else { return }
            viewport = bounds.size
            // The callback adjusts scroll insets and aligns the selection.
            // Apply the newest size after UIKit has left its layout stack.
            guard !viewportUpdateQueued else { return }
            viewportUpdateQueued = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.viewportUpdateQueued = false
                self.onViewportChange?()
            }
        }
    }

    private final class ThumbnailCell: UICollectionViewCell {
        private let artwork = UIView()
        private let selectionMark = UIView()
        private var artWidth = DetailFilmstrip.itemWidth
        private var artOffset: CGFloat = 0
        var artworkFrame: CGRect {
            // Use the visible frame while an expansion is still in flight.
            let frame = artwork.layer.presentation()?.frame ?? artwork.frame
            return contentView.convert(frame, to: self)
        }
        private let imageView = UIImageView()
        private var item: Item?
        private weak var thumbnails: LibraryThumbnailCache?
        private var displayEntry: LibraryThumbnailEntry?
        private var load: Task<Void, Never>?
        var activate: (() -> Void)?
        var preview: CGImage? { imageView.image?.cgImage }

        private func show(_ image: CGImage?) {
            guard preview !== image else { return }
            imageView.image = image.map { UIImage(cgImage: $0) }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            artwork.backgroundColor = .tertiarySystemFill
            artwork.layer.cornerRadius = 5
            artwork.layer.cornerCurve = .continuous
            artwork.clipsToBounds = true
            imageView.contentMode = .scaleAspectFill
            artwork.addSubview(imageView)
            contentView.addSubview(artwork)
            selectionMark.backgroundColor = .systemOrange
            selectionMark.layer.cornerRadius = 1
            selectionMark.isUserInteractionEnabled = false
            selectionMark.isHidden = true
            contentView.addSubview(selectionMark)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            layoutArtwork()
            selectionMark.frame = CGRect(x: contentView.bounds.midX - 6, y: contentView.bounds.maxY - 3,
                                         width: 12, height: 2)
        }

        private func layoutArtwork() {
            artwork.frame = CGRect(x: contentView.bounds.midX + artOffset - artWidth / 2, y: 1,
                                   width: artWidth, height: max(0, contentView.bounds.height - 8))
            imageView.frame = artwork.bounds
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            load?.cancel()
            load = nil
            item = nil
            thumbnails = nil
            displayEntry = nil
            activate = nil
            imageView.image = nil
            artwork.layer.removeAllAnimations()
            imageView.layer.removeAllAnimations()
            artWidth = DetailFilmstrip.itemWidth
            artOffset = 0
            layoutArtwork()
            selectionMark.isHidden = true
        }

        func configureRemote(id: UUID, name: String, image: CGImage?) {
            accessibilityLabel = name
            accessibilityIdentifier = "photo-detail.thumb.\(id)"
            displayEntry = nil
            load?.cancel()
            load = nil
            show(image)
        }

        func configure(_ item: Item, thumbnails: LibraryThumbnailCache) {
            accessibilityLabel = item.name
            accessibilityIdentifier = "photo-detail.thumb.\(item.id)"
            let prepared = thumbnails.preparedRequest(matching: item.request)
            let entry = thumbnails.entry(for: prepared ?? item.request)
            guard item != self.item || self.thumbnails !== thumbnails || displayEntry !== entry else { return }
            let samePhoto = item.id == self.item?.id
            self.item = item
            self.thumbnails = thumbnails
            displayEntry = entry
            load?.cancel()
            load = nil
            if !samePhoto, entry.image == nil { show(nil) }
            observe(entry)
            guard prepared == nil, !entry.hasResult else { return }
            load = Task(priority: .userInitiated) {
                await thumbnails.loadVisible(item.request, entry: entry)
            }
        }

        private func observe(_ entry: LibraryThumbnailEntry) {
            // Keep listening after the bounded foreground attempts finish:
            // a later prefetch of this exact entry can still fill this cell.
            let image = withObservationTracking { entry.image } onChange: { [weak self, weak entry] in
                Task { @MainActor in
                    guard let self, let entry, self.displayEntry === entry else { return }
                    self.observe(entry)
                }
            }
            if let image { show(image) }
        }

        func apply(width: CGFloat, offset: CGFloat, selected: Bool, animated: Bool) {
            if artWidth != width || artOffset != offset {
                artWidth = width
                artOffset = offset
                if animated && window != nil {
                    UIView.animate(withDuration: 0.17, delay: 0,
                                   options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                        self.layoutArtwork()
                    }
                } else {
                    layoutArtwork()
                }
            }
            selectionMark.isHidden = !selected
            let traits: UIAccessibilityTraits = selected ? [.button, .selected] : .button
            if traits != accessibilityTraits { accessibilityTraits = traits }
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--photo-detail-strip-audit") {
                let value = "\(Int(width))pt"
                if accessibilityValue != value { accessibilityValue = value }
            }
#endif
        }

        override func accessibilityActivate() -> Bool {
            guard let activate else { return false }
            activate()
            return true
        }
    }
}


struct LibraryDetailFilmstripChrome: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .frame(height: 56)
            .frame(maxWidth: 560)
            .mask {
                if reduceTransparency {
                    Rectangle()
                } else {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 12)
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 12)
                    }
                }
            }
            .padding(.horizontal, EditorDesign.gutter)
    }
}
