// Adapted from the user-owned Lumina-HDR ToolTickRuler.swift (2026-10-26).
// Retains moving ticks, haptics and Reduce Motion. Precision release
// deliberately has no velocity projection or spring overshoot.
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
    var commitsWhileDragging = false
    var onPreview: (Double) -> Void
    var onDragging: (Bool) -> Void
    var onEnd: () -> Void
    var onReset: () -> Void

    var body: some View {
        AnimatedToolRuler(value: $value, range: range, anchor: anchor, marksBounds: marksBounds, keyMarks: keyMarks, orientation: orientation, height: height, commitsWhileDragging: commitsWhileDragging, tickStep: step, scalesToWidth: scalesToWidth, resolution: resolution, referenceValue: referenceValue,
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
    @State private var motionID = UUID()
    @State private var interactionValue: Double?
    private var displayedValue: Double { interactionValue ?? value }
    @State private var dragStart: Double?
    @State private var dragPosition: Double?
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
        ToolRulerMarks(value: dragPosition ?? displayedValue, range: range, spacing: spacing, unitsPerTick: unitsPerTick,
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
            .gesture(RulerPanGesture(orientation: orientation, onChanged: dragChanged,
                                     onEnded: dragEnded, onCancelled: resetInteraction))
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                resetInteraction()
                onEnd()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    onReset()
                }
                haptics().impactOccurred(intensity: 0.4)
            })
            .onGeometryChange(for: Double.self) { proxy in
                scalesToWidth ? Double(proxy.size.width) : 0
            } action: { rulerWidth = $0 }
            .onChange(of: range) { _, _ in resetInteraction() }
            .onChange(of: anchor) { _, _ in resetInteraction() }
            .onDisappear { resetInteraction() }
    }

    private func haptics() -> UIImpactFeedbackGenerator {
        if let feedback { return feedback }
        let generator = UIImpactFeedbackGenerator(style: .light)
        feedback = generator
        return generator
    }

    private func dragChanged(_ translation: CGSize) {
        let unitsPerTick = self.unitsPerTick
        if dragStart == nil {
            motionID = UUID()
            dragStart = value
            onDragging(true)
            lastStep = Int((value / unitsPerTick).rounded())
            lastFeedback = -Double.infinity
            haptics().prepare()
        }
        let displacement = orientation == .horizontal ? translation.width : translation.height
        let proposed = (dragStart ?? value) + ToolRulerScale.dragDelta(displacement, spacing: spacing, step: unitsPerTick, fitted: scalesToWidth)
        // Move continuously even when a whole 12 pt tick is one numeric step.
        // Only motion outside the bounds should feel rubber-banded.
        let bounded = min(range.upperBound, max(range.lowerBound, proposed))
        let excess = proposed - bounded
        let position = bounded + excess / (1 + abs(excess) / (unitsPerTick * 2)) * 0.2
        let previous = dragPosition ?? displayedValue
        if abs(position - previous) > 0.0001 {
            highlightDirection = position > previous ? 1 : -1
            highlightStrength = 1
        }
        dragPosition = position
        let clamped = ToolRulerScale.quantized(bounded, in: range, resolution: resolution)
        guard clamped != interactionValue else { return }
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

    private func dragEnded() {
        guard dragStart != nil else { return }
        // Release at the finger's value. No velocity projection:
        // fast swipes must not turn into a different adjustment.
        let target = displayedValue
        dragStart = nil
        let completedMotion = motionID
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
            if !commitsWhileDragging { value = target }
            interactionValue = nil
            dragPosition = nil
        } completion: {
            guard motionID == completedMotion, dragStart == nil else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                highlightStrength = 0
            }
        }
        onDragging(false)
        onEnd()
        feedback?.impactOccurred(intensity: 0.4)
        lastStep = nil
    }

    private func resetInteraction() {
        let wasDragging = dragStart != nil
        motionID = UUID()
        highlightStrength = 0
        dragStart = nil
        interactionValue = nil
        dragPosition = nil
        lastStep = nil
        if wasDragging {
            onDragging(false)
            onEnd()
        }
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
    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(value, highlightStrength) }
        set {
            value = newValue.first
            highlightStrength = newValue.second
        }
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
    let onChanged: (CGSize) -> Void
    let onEnded: () -> Void
    let onCancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(orientation: orientation)
    }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.orientation = orientation
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed:
            let translation = pan.translation(in: pan.view)
            onChanged(CGSize(width: translation.x, height: translation.y))
        case .ended: onEnded()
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
