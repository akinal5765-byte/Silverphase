// Adapted from the user-owned Lumina-HDR ToolTickRuler.swift (2026-10-26).
// Moving or fitted ticks, bounded kinetic release, haptics and Reduce Motion.
// Silverphase: compact height, semantic ticks and exact default markers,
// vertical-scroll cooperation and cancellation when a control disappears.
import SwiftUI
import UIKit

struct ToolTickRuler: View {
    enum Orientation { case horizontal, vertical }
    @Binding var value: Double
    let range: ClosedRange<Double>
    let keyMarks: [Double]
    let anchor: Double
    var marksBounds = true
    var orientation: Orientation = .horizontal
    var height: CGFloat = 44
    var step: Double? = nil
    var scalesToWidth = false
    var resolution = 0.01
    var referenceValue: Double? = nil
    var glide: EditorRulerGlide?
    var commitsWhileDragging = false
    var onPreview: (Double) -> Void
    var onDragging: (Bool) -> Void
    var onEnd: () -> Void
    var onReset: () -> Void

    var body: some View {
        AnimatedToolRuler(value: $value, range: range, anchor: anchor, marksBounds: marksBounds, keyMarks: keyMarks, orientation: orientation, height: height, glide: glide, commitsWhileDragging: commitsWhileDragging, tickStep: step, scalesToWidth: scalesToWidth, resolution: resolution, referenceValue: referenceValue,
                          onPreview: onPreview, onDragging: onDragging, onEnd: onEnd, onReset: onReset)
    }
}

/// Shared horizontal and vertical interaction and rendering.
private struct AnimatedToolRuler: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let anchor: Double
    var marksBounds = true
    let keyMarks: [Double]
    var orientation: ToolTickRuler.Orientation = .horizontal
    var height: CGFloat = 44
    let glide: EditorRulerGlide?
    let commitsWhileDragging: Bool
    var tickStep: Double? = nil
    var scalesToWidth = false
    var resolution = 0.01
    var referenceValue: Double? = nil
    var onPreview: (Double) -> Void = { _ in }
    var onDragging: (Bool) -> Void = { _ in }
    var onEnd: () -> Void = { }
    var onReset: () -> Void = { }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var highlightDirection = 0.0
    @State private var highlightStrength = 0.0
    @State private var owner = UUID()
    @State private var interactionValue: Double?
    private var displayedValue: Double { interactionValue ?? value }
    @State private var ignoreContact = false
    @State private var dragStart: Double?
    @State private var lastStep: Int?
    @State private var lastFeedback = -Double.infinity
    @State private var feedback: UIImpactFeedbackGenerator?
    @State private var rulerWidth = 0.0
    private var spacing: Double {
        guard scalesToWidth, rulerWidth > 0 else { return ToolRulerScale.spacing }
        return ToolRulerScale.fittedSpacing(width: rulerWidth, step: unitsPerTick, range: range)
    }
    private var unitsPerTick: Double { tickStep ?? ToolRulerScale.step(in: range) }

    var body: some View {
        ToolRulerMarks(value: displayedValue, range: range, spacing: spacing, unitsPerTick: unitsPerTick,
                            anchor: anchor, marksBounds: marksBounds, keyMarks: keyMarks, referenceValue: referenceValue,
                            highlightDirection: highlightDirection, highlightStrength: highlightStrength,
                            orientation: orientation, fitted: scalesToWidth)
            .frame(width: orientation == .vertical ? 26 : nil,
                   height: orientation == .horizontal ? height : nil)
            .overlay(alignment: orientation == .horizontal ? .bottom : .trailing) {
                if !scalesToWidth {
                    Capsule()
                        .fill(MobileStyle.accent)
                        .frame(width: orientation == .horizontal ? 3 : 22,
                               height: orientation == .horizontal ? 22 : 3)
                        .shadow(color: MobileStyle.accent.opacity(0.3), radius: 4)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(RulerPanGesture(orientation: orientation, onTouchDown: catchGlide,
                                     onChanged: dragChanged, onEnded: dragEnded,
                                     onCancelled: cancelInteraction))
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                finishInteraction()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    onReset()
                }
                haptics().impactOccurred(intensity: 0.4)
            })
            .onGeometryChange(for: Double.self) { proxy in
                scalesToWidth ? Double(proxy.size.width) : 0
            } action: { rulerWidth = $0 }
            .onChange(of: range) { _, _ in cancelInteraction() }
            .onChange(of: anchor) { _, _ in cancelInteraction() }
            .onDisappear { cancelInteraction() }
    }

    private func haptics() -> UIImpactFeedbackGenerator {
        if let feedback { return feedback }
        let generator = UIImpactFeedbackGenerator(style: .light)
        feedback = generator
        return generator
    }

    // Re-grabbing the same control freezes it on touch-down, before UIKit's
    // pan threshold. Keep the current undo group alive until the last release.
    private func catchGlide() -> Bool {
        ignoreContact = false
        guard let glide else { return false }
        if glide.pause(owner) { return true }
        glide.finish()
        return false
    }

    private func dragChanged(_ translation: CGSize) {
        guard !ignoreContact else { return }
        if dragStart == nil {
            let origin = displayedValue
            if interactionValue == nil {
                onDragging(true)
                glide?.own(owner, settled: finishInteraction)
                lastFeedback = -Double.infinity
                haptics().prepare()
            }
            dragStart = origin
            lastStep = Int((origin / unitsPerTick).rounded())
        }
        let displacement = orientation == .horizontal ? translation.width : translation.height
        let origin = dragStart ?? displayedValue
        let proposed = origin + delta(displacement)
        let bounded = min(range.upperBound, max(range.lowerBound, proposed))
        // Consume overtravel while still under the finger so reversing away
        // from an end stop moves immediately, without a hidden dead zone.
        if proposed != bounded { dragStart = origin + (bounded - proposed) }
        update(bounded)
    }

    private func delta(_ points: Double) -> Double {
        ToolRulerScale.dragDelta(points, spacing: spacing, step: unitsPerTick, fitted: scalesToWidth)
    }

    private func update(_ proposed: Double) {
        // One bounded, precision-correct position drives the ticks, label,
        // live recipe and commit. Do not draw a second rubber-banded value.
        let clamped = ToolRulerScale.quantized(proposed, in: range, resolution: resolution)
        let previous = displayedValue
        guard clamped != interactionValue else { return }
        if clamped != previous {
            highlightDirection = clamped > previous ? 1 : -1
            highlightStrength = 1
        }
        interactionValue = clamped
        if commitsWhileDragging { value = clamped }
        onPreview(clamped)
        let step = Int((clamped / unitsPerTick).rounded())
        let timestamp = ProcessInfo.processInfo.systemUptime
        if step != lastStep, timestamp - lastFeedback >= 0.065 {
            let tickValue = (clamped / unitsPerTick).rounded() * unitsPerTick
            let majorUnit = ToolRulerScale.majorStep(minor: unitsPerTick)
            let major = abs(clamped - anchor) < resolution / 2 || abs(tickValue / majorUnit - (tickValue / majorUnit).rounded()) < 1e-7
            feedback?.impactOccurred(intensity: major ? 1.0 : 0.6)
            feedback?.prepare()
            lastFeedback = timestamp
        }
        lastStep = step
    }

    private func dragEnded(_ translation: CGSize, _ speed: Double, _ idle: Double) {
        guard dragStart != nil else { return }
        // UIKit's ended event can contain travel newer than the last changed.
        dragChanged(translation)
        dragStart = nil
        let start = displayedValue
        guard !reduceMotion, let glide,
              let motion = ToolRulerScale.Release(speed: speed, idle: idle) else {
            finishInteraction(); return
        }
        let travel = delta(motion.distance)
        let target = ToolRulerScale.quantized(start + travel, in: range, resolution: resolution)
        guard target != start else { finishInteraction(); return }
        glide.play(owner, duration: motion.duration, tick: { progress in
            update(start + travel * motion.fraction(at: progress))
            return displayedValue != target
        }, settled: finishInteraction)
    }

    private func cancelInteraction() {
        // Non-editor tools defer their write to a successful release.
        if !commitsWhileDragging { interactionValue = nil }
        finishInteraction()
    }

    private func finishInteraction() {
        glide?.clear(owner)
        if dragStart != nil { ignoreContact = true }
        guard interactionValue != nil || dragStart != nil else { return }
        // Commit the same last shown value before exposing the model binding.
        // Never interpolate the transition from transient to committed state.
        if !commitsWhileDragging, let interactionValue { value = interactionValue }
        onDragging(false)
        onEnd()
        interactionValue = nil
        dragStart = nil
        lastStep = nil
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { highlightStrength = 0 }
    }
}

/// Per-editor ownership. A new tool, undo, selection change or ruler can
/// synchronously settle this edit before it reads or changes the document.
@MainActor final class EditorRulerGlide: NSObject {
    private var link: CADisplayLink?
    private var owner: UUID?
    private var started = 0.0, duration = 0.0
    private var tick: ((Double) -> Bool)?
    private var settled: (() -> Void)?

    func own(_ id: UUID, settled: @escaping () -> Void) {
        if owner != id { finish() }
        clear(id)
        owner = id; self.settled = settled
    }

    func play(_ id: UUID, duration: Double, tick: @escaping (Double) -> Bool, settled: @escaping () -> Void) {
        own(id, settled: settled)
        self.tick = tick
        started = CACurrentMediaTime(); self.duration = duration
        let display = CADisplayLink(target: self, selector: #selector(frame))
        link = display
        display.add(to: .main, forMode: .common)
    }

    func pause(_ id: UUID) -> Bool {
        guard id == owner else { return false }
        link?.invalidate(); link = nil; tick = nil
        return true
    }

    func clear(_ id: UUID) {
        guard id == owner else { return }
        link?.invalidate(); link = nil; tick = nil; settled = nil; owner = nil
    }

    func finish() {
        guard let owner else { return }
        let action = settled
        clear(owner)
        action?()
    }

    @objc private func frame() {
        guard let tick else { return }
        let t = min(1, max(0, (CACurrentMediaTime() - started) / duration))
        if !tick(t) || t >= 1 { finish() }
    }
}

private struct ToolRulerMarks: View, Animatable {
    var value: Double
    let range: ClosedRange<Double>
    let spacing: Double
    let unitsPerTick: Double
    let anchor: Double
    var marksBounds = true
    let keyMarks: [Double]
    let referenceValue: Double?
    let highlightDirection: Double
    var highlightStrength: Double
    let orientation: ToolTickRuler.Orientation
    var fitted = false
    // Only the trail fades; a parent animation must never replay the scale.
    nonisolated var animatableData: Double {
        get { highlightStrength }
        set { highlightStrength = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let length = orientation == .horizontal ? size.width : size.height
            let center = length / 2
            let half = (Double(length) / (2 * spacing) + 1) * unitsPerTick
            func xPosition(_ v: Double) -> Double {
                fitted ? (v - range.lowerBound) / (range.upperBound - range.lowerBound) * length
                       : center + (v - value) / unitsPerTick * spacing
            }
            let cursor = xPosition(value)
            let ticks = ToolRulerScale.ticks(in: fitted ? range : (value - half)...(value + half), range: range, step: unitsPerTick, anchor: anchor, keyMarks: keyMarks, marksBounds: marksBounds)
            // Only the ticks next to the pointer need individual opacity.
            var minorMarks = Path()
            var majorMarks = Path()
            for tick in ticks {
                let x = xPosition(tick.value)
                let major = tick.major
                // Only ticks that have crossed the pointer receive a trailing highlight.
                let distancePastPointer = (cursor - x) * highlightDirection
                let proximity = distancePastPointer >= 0
                    ? max(0, 1 - distancePastPointer / (spacing * 1.25)) : 0
                let highlight = proximity * proximity * (3 - 2 * proximity) * highlightStrength
                let baseHeight: CGFloat = major ? 20 : 12
                let baseWidth: CGFloat = major ? 1.8 : 1.2
                let height = baseHeight + (22 - baseHeight) * highlight
                let width = baseWidth + (3 - baseWidth) * highlight
                let rect = orientation == .horizontal
                    ? CGRect(x: x - width / 2, y: size.height - height, width: width, height: height)
                    : CGRect(x: size.width - height, y: x - width / 2, width: height, height: width)
                if highlight > 0 {
                    let path = Path(roundedRect: rect, cornerRadius: width / 2)
                    context.fill(path, with: .color(.primary.opacity((major ? 0.6 : 0.3) * (1 - highlight))))
                    context.fill(path, with: .color(MobileStyle.accent.opacity(highlight)))
                } else {
                    let radius = CGSize(width: width / 2, height: width / 2)
                    if major { majorMarks.addRoundedRect(in: rect, cornerSize: radius) }
                    else { minorMarks.addRoundedRect(in: rect, cornerSize: radius) }
                }
            }
            context.fill(minorMarks, with: .color(.primary.opacity(0.3)))
            context.fill(majorMarks, with: .color(.primary.opacity(0.6)))
            if let referenceValue {
                let position = xPosition(referenceValue)
                let rect = orientation == .horizontal
                    ? CGRect(x: position - 1, y: size.height - 30, width: 2, height: 6)
                    : CGRect(x: size.width - 30, y: position - 1, width: 6, height: 2)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(MobileStyle.accent))
            }
            if fitted {
                let x = min(max(cursor, 1.5), length - 1.5)
                context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: size.height - 22, width: 3, height: 22), cornerRadius: 1.5),
                             with: .color(MobileStyle.accent))
            }
        }
        .mask(LinearGradient(stops: [
            .init(color: fitted ? .black : .clear, location: 0),
            .init(color: .black, location: 0.18),
            .init(color: .black, location: 0.82),
            .init(color: fitted ? .black : .clear, location: 1)
        ], startPoint: orientation == .horizontal ? .leading : .top,
           endPoint: orientation == .horizontal ? .trailing : .bottom))
        .clipped()
    }
}


/// Fail vertical motion before recognizing a horizontal ruler drag, so the
/// enclosing scroll view can take the same touch sequence.
private struct RulerPanGesture: UIGestureRecognizerRepresentable {
    let orientation: ToolTickRuler.Orientation
    let onTouchDown: () -> Bool
    let onChanged: (CGSize) -> Void
    let onEnded: (CGSize, Double, Double) -> Void
    let onCancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(orientation: orientation)
    }
    func makeUIGestureRecognizer(context: Context) -> RulerPan {
        let pan = RulerPan()
        pan.orientation = orientation
        pan.takeOver = onTouchDown
        pan.finishCatch = onCancelled
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ recognizer: RulerPan, context: Context) {
        recognizer.orientation = orientation
        recognizer.takeOver = onTouchDown
        recognizer.finishCatch = onCancelled
        context.coordinator.orientation = orientation
    }
    func handleUIGestureRecognizerAction(_ pan: RulerPan, context: Context) {
        switch pan.state {
        case .began, .changed:
            pan.caughtWithoutPan = false
            let translation = pan.translation(in: pan.view)
            onChanged(CGSize(width: translation.x, height: translation.y))
        case .ended:
            let t = pan.translation(in: pan.view)
            let v = pan.velocity(in: pan.view)
            let speed = orientation == .horizontal ? v.x : v.y
            onEnded(CGSize(width: t.x, height: t.y), speed * pan.lastDirection > 0 ? speed : 0, pan.idle)
        case .cancelled, .failed: onCancelled()
        default: break
        }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var orientation: ToolTickRuler.Orientation
        init(orientation: ToolTickRuler.Orientation) { self.orientation = orientation }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: pan.view)
            return orientation == .horizontal ? abs(delta.x) > abs(delta.y) : abs(delta.y) > abs(delta.x)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Give the ruler the direction decision first. A vertical drag
            // immediately fails above and releases the parent scroll view.
            otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIScrollView
        }
    }
}

private final class RulerPan: UIPanGestureRecognizer {
    var takeOver: (() -> Bool)?
    var finishCatch: (() -> Void)?
    var caughtWithoutPan = false
    var orientation: ToolTickRuler.Orientation = .horizontal
    private var previous = 0.0, lastMove = 0.0, lastEvent = 0.0
    private(set) var lastDirection = 0.0
    var idle: Double { max(0, lastEvent - lastMove) }

    private func record(_ touches: Set<UITouch>, first: Bool = false) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: view)
        let position = orientation == .horizontal ? point.x : point.y
        lastEvent = touch.timestamp
        if first {
            previous = position; lastMove = lastEvent; lastDirection = 0
        } else if abs(position - previous) >= 0.5 {
            lastDirection = position > previous ? 1 : -1
            previous = position; lastMove = lastEvent
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        record(touches)
        super.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        // UIKit can report the last nonzero velocity even after the finger
        // parked for half a second. Use touch timestamps, not render time.
        record(touches)
        super.touchesEnded(touches, with: event)
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        record(touches, first: true)
        caughtWithoutPan = takeOver?() ?? false
        super.touchesBegan(touches, with: event)
    }
    override func reset() {
        if caughtWithoutPan { caughtWithoutPan = false; finishCatch?() }
        super.reset()
    }
}
