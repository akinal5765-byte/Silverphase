import Foundation

enum ToolRulerScale {
    static let spacing = 12.0

    /// Match the desktop parameter bar: a drag across the width spans
    /// the parameter range, regardless of the distance between minor ticks.
    static func fittedSpacing(width: Double, step: Double, range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0, width > 0, step > 0 else { return spacing }
        return width * step / span
    }

    // A grading bar moves its thumb; other tools move the scale under a fixed pointer.
    static func dragDelta(_ points: Double, spacing: Double, step: Double, fitted: Bool) -> Double {
        (fitted ? points : -points) / spacing * step
    }

    /// A flick coasts for at most 140 ms / 18 pt, in the same direction.
    /// Ignore precision releases; displacement has zero speed at the end.
    struct Release {
        let duration: Double, distance: Double
        init?(speed: Double, idle: Double = 0) {
            guard idle <= 0.085, speed.isFinite, abs(speed) > 120 else { return nil }
            let v = min(700, abs(speed) - 120)
            duration = min(0.140, 0.075 + v / 10_000)
            distance = (speed < 0 ? -1 : 1) * min(18, v * duration / 3)
        }
        func fraction(at t: Double) -> Double {
            let remaining = 1 - min(1, max(0, t))
            return 1 - remaining * remaining * remaining
        }
    }

    static func step(in range: ClosedRange<Double>) -> Double {
        let raw = max(0.0001, (range.upperBound - range.lowerBound) / 40)
        let scale = pow(10, floor(log10(raw)))
        return ([1.0, 2, 2.5, 5, 10].first { $0 * scale >= raw - 1e-10 } ?? 10) * scale
    }

    /// Display ticks describe the scale, never the permitted parameter values.
    /// Quantise only to the numeric label's precision; landmarks exert no pull.
    static func quantized(_ value: Double, in range: ClosedRange<Double>, resolution: Double) -> Double {
        if value <= range.lowerBound { return range.lowerBound }
        if value >= range.upperBound { return range.upperBound }
        let rounded = (value / resolution).rounded() * resolution
        return min(range.upperBound, max(range.lowerBound, rounded))
    }
    static func advanced(_ value: Double, forward: Bool, range: ClosedRange<Double>, resolution: Double) -> Double {
        quantized(value + (forward ? resolution : -resolution), in: range, resolution: resolution)
    }
    static func majorStep(minor: Double) -> Double {
        if abs(minor - 1.0 / 3) < 1e-8 { return 1 }
        let raw = minor * 4
        let scale = pow(10, floor(log10(raw)))
        return ([1.0, 2, 5, 10].first { $0 * scale >= raw - 1e-10 } ?? 10) * scale
    }
    struct Tick { let value: Double; let major: Bool }
    static func ticks(in visible: ClosedRange<Double>, range: ClosedRange<Double>, step: Double,
                      anchor: Double, keyMarks: [Double], marksBounds: Bool = true) -> [Tick] {
        let bounds = marksBounds ? [range.lowerBound, range.upperBound] : []
        let marks = Array(Set((bounds + [anchor] + keyMarks).filter { range.contains($0) }))
        let first = Int(ceil(max(range.lowerBound, visible.lowerBound) / step - 1e-9))
        let last = Int(floor(min(range.upperBound, visible.upperBound) / step + 1e-9))
        let major = majorStep(minor: step)
        var result: [Tick] = []
        if first <= last {
            for index in first...last {
                let value = Double(index) * step
                // Replace a nearby minor line with the exact default marker.
                if marks.contains(where: { abs($0 - value) < step * 0.45 }) { continue }
                result.append(Tick(value: value, major: abs(value / major - (value / major).rounded()) < 1e-7))
            }
        }
        result += marks.filter { visible.contains($0) }.map { Tick(value: $0, major: true) }
        return result.sorted { $0.value < $1.value }
    }
}
