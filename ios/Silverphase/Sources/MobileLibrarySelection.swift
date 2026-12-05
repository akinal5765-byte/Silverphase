import SwiftUI
import UIKit

/// One fixed-size glyph for reused grid cells and the detail button. Its ring
/// never changes size; the accent fill and drawn check are the only motion.
final class LibraryPhotoSelectionIndicator: UIView {
    enum State: Equatable { case hidden, unselected, selected, imported }
    enum Motion: Equatable { case none, tap, range }
    static let diameter: CGFloat = 22

    private let fill = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let check = CAShapeLayer()
    private var state: State = .hidden

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isHidden = true
        ring.fillColor = nil
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 1.5
        ring.shadowColor = UIColor.black.cgColor
        ring.shadowOpacity = 0.6
        ring.shadowRadius = 1
        ring.shadowOffset = CGSize(width: 0, height: 0.5)
        check.fillColor = nil
        check.lineWidth = 1.8
        check.lineCap = .round
        check.lineJoin = .round
        [fill, ring, check].forEach(layer.addSublayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = CGRect(origin: .zero, size: bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Use bounds and position so layout never overwrites the fill scale.
        for item in [fill, ring, check] {
            item.bounds = rect
            item.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        fill.path = UIBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75)).cgPath
        ring.path = fill.path
        let tick = UIBezierPath()
        tick.move(to: CGPoint(x: rect.width * 0.29, y: rect.height * 0.51))
        tick.addLine(to: CGPoint(x: rect.width * 0.44, y: rect.height * 0.66))
        tick.addLine(to: CGPoint(x: rect.width * 0.72, y: rect.height * 0.34))
        check.path = tick.cgPath
        CATransaction.commit()
    }

    func show(_ next: State, motion: Motion, reduceMotion: Bool = false) {
        let reduce = reduceMotion || UIAccessibility.isReduceMotionEnabled
        guard state != next else {
            if reduce { fill.removeAllAnimations(); check.removeAllAnimations() }
            return
        }
        let before = state
        state = next
        let newScale: CGFloat = next == .selected || next == .imported ? 1 : 0.001
        let newStroke: CGFloat = next == .selected || next == .imported ? 1 : 0
        let oldScale = (fill.presentation() ?? fill).transform.m11
        let oldStroke = (check.presentation() ?? check).strokeEnd
        fill.removeAllAnimations()
        check.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = next == .hidden
        fill.fillColor = (next == .imported ? UIColor.white : UIColor(MobileStyle.accent)).cgColor
        check.strokeColor = (next == .imported ? UIColor.black : UIColor.white).cgColor
        fill.transform = CATransform3DMakeScale(newScale, newScale, 1)
        check.strokeEnd = newStroke
        CATransaction.commit()

        let changedSelection = before == .selected && next == .unselected || before == .unselected && next == .selected
        guard !reduce, window != nil, changedSelection, motion != .none else { return }
        let duration: CFTimeInterval = motion == .range ? 0.10 : 0.15
        animate(fill, keyPath: "transform.scale", from: oldScale, to: newScale, duration: duration)
        animate(check, keyPath: "strokeEnd", from: oldStroke, to: newStroke, duration: duration)
    }

    private func animate(_ target: CALayer, keyPath: String, from: CGFloat, to: CGFloat, duration: CFTimeInterval) {
        guard abs(from - to) > 0.001 else { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        target.add(animation, forKey: keyPath)
    }
}

struct LibraryPhotoSelectionGlyph: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: LibraryPhotoSelectionIndicator.State

    func makeUIView(context: Context) -> LibraryPhotoSelectionIndicator {
        let indicator = LibraryPhotoSelectionIndicator()
        indicator.show(state, motion: .none, reduceMotion: reduceMotion)
        return indicator
    }

    func updateUIView(_ view: LibraryPhotoSelectionIndicator, context: Context) {
        view.show(state, motion: .tap, reduceMotion: reduceMotion)
    }
}

struct LibraryCellFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}

/// Horizontal motion starts range selection; ordinary vertical motion scrolls.
/// Once started, the same stroke can cross rows and scroll at either edge.
struct LibrarySelectionGesture: UIViewRepresentable {
    var enabled: Bool
    var ids: [UUID]
    var frames: [UUID: CGRect]
    var framesProvider: (() -> [UUID: CGRect])? = nil
    var selection: Set<UUID>
    var commit: (Set<UUID>) -> Void
    var allowAppendedItems = false

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.configuration = self; view.attach() }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var configuration: LibrarySelectionGesture?
        private weak var scroll: UIScrollView?
        private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
        private var displayLink: CADisplayLink?
        private var baseline: Set<UUID> = []
        private var anchor: Int?
        private var adding = true
        private var fingerInWindow = CGPoint.zero
        private var orderedIDs: [UUID] = []
        var isSelectingRange: Bool { anchor != nil }
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); attach() }
        override func didMoveToSuperview() { super.didMoveToSuperview(); attach() }
        func attach() {
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard let found = parent as? UIScrollView else { return }
            if scroll !== found {
                detach(); scroll = found; pan.delegate = self; pan.cancelsTouchesInView = true
                found.addGestureRecognizer(pan)
                found.panGestureRecognizer.require(toFail: pan)
            }
            pan.isEnabled = configuration?.enabled == true
            if !pan.isEnabled { finish() }
        }
        func detach() { finish(); scroll?.removeGestureRecognizer(pan); scroll = nil }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let configuration, configuration.enabled, let scroll else { return false }
            let velocity = pan.velocity(in: scroll)
            guard abs(velocity.x) > abs(velocity.y) else { return false }
            let start = pan.location(in: self) - pan.translation(in: self)
            return (configuration.framesProvider?() ?? configuration.frames).values.contains { $0.contains(start) }
        }
        @objc private func moved() {
            guard let configuration, configuration.enabled else { finish(); return }
            fingerInWindow = pan.location(in: window)
            switch pan.state {
            case .began:
                let start = pan.location(in: self) - pan.translation(in: self)
                orderedIDs = configuration.ids
                guard let id = (configuration.framesProvider?() ?? configuration.frames).first(where: { $0.value.contains(start) })?.key,
                      let index = orderedIDs.firstIndex(of: id) else { return }
                baseline = configuration.selection; anchor = index; adding = !baseline.contains(id)
                displayLink = CADisplayLink(target: self, selector: #selector(tick))
                displayLink?.add(to: .main, forMode: .common)
                apply(at: pan.location(in: self))
            case .changed: apply(at: pan.location(in: self))
            default: finish()
            }
        }
        private func apply(at point: CGPoint) {
            guard let configuration, let anchor else { return }
            if configuration.ids != orderedIDs {
                // Camera cards paginate during a drag. The same anchor is valid
                // only for append-only updates; changing filters/reordering ends it.
                guard configuration.allowAppendedItems, configuration.ids.starts(with: orderedIDs) else {
                    finish(); return
                }
                orderedIDs = configuration.ids
            }
            // Gaps between cards still map to their nearest visible neighbour.
            guard let id = (configuration.framesProvider?() ?? configuration.frames).min(by: { distance(point, $0.value) < distance(point, $1.value) })?.key,
                  let index = orderedIDs.firstIndex(of: id) else { return }
            let range = Set(orderedIDs[min(anchor, index)...max(anchor, index)])
            let result = adding ? baseline.union(range) : baseline.subtracting(range)
            if result != configuration.selection { configuration.commit(result) }
        }
        @objc private func tick(_ link: CADisplayLink) {
            guard let configuration, configuration.enabled, let scroll, anchor != nil else { finish(); return }
            let finger = scroll.convert(fingerInWindow, from: window)
            let top = scroll.bounds.minY + scroll.adjustedContentInset.top
            let bottom = scroll.bounds.maxY - scroll.adjustedContentInset.bottom
            let edge: CGFloat = 56
            let velocity: CGFloat = finger.y < top + edge ? -min(1, max(0, (top + edge - finger.y) / edge)) : finger.y > bottom - edge ? min(1, max(0, (finger.y - bottom + edge) / edge)) : 0
            let minimum = -scroll.adjustedContentInset.top
            let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let next = min(maximum, max(minimum, scroll.contentOffset.y + velocity * 420 * CGFloat(link.targetTimestamp - link.timestamp)))
            if next != scroll.contentOffset.y {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
                apply(at: convert(fingerInWindow, from: window))
            }
        }
        private func finish() { displayLink?.invalidate(); displayLink = nil; anchor = nil; baseline = []; orderedIDs = [] }
        private func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return dx * dx + dy * dy
        }
    }
}

private func - (lhs: CGPoint, rhs: CGPoint) -> CGPoint { CGPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
