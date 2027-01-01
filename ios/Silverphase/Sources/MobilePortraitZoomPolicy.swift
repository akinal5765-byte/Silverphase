// The depth-capable virtual device advertises its native field-of-view
// switch-over factors and the *current* format's valid depth zoom intervals.
// No interpolation, clamping into a gap, or assumptions about physical locking.
import Foundation

enum MobilePortraitZoomPolicy {
    struct Choice<Lens: Hashable>: Equatable {
        let lens: Lens
        let factor: CGFloat
    }

    static func supports(_ factor: CGFloat, minimum: CGFloat, maximum: CGFloat,
                         depthRanges: [ClosedRange<CGFloat>]) -> Bool {
        factor.isFinite && factor > 0 &&
            minimum.isFinite && maximum.isFinite &&
            minimum <= factor && factor <= maximum &&
            depthRanges.contains { $0.contains(factor) }
    }

    static func choices<Lens: Hashable>(
        native: [Choice<Lens>], wide: Lens, wideCrop: Lens,
        minimum: CGFloat, maximum: CGFloat, depthRanges: [ClosedRange<CGFloat>]
    ) -> [Choice<Lens>] {
        guard native.allSatisfy({ $0.factor.isFinite && $0.factor > 0 }),
              Set(native.map(\.lens)).count == native.count,
              zip(native, native.dropFirst()).allSatisfy({ $0.factor < $1.factor }) else {
            return []
        }
        var candidates = native
        // A 2× main-camera field of view is optional. It is a zoom choice,
        // not a promise of a physical lens or native-resolution crop. Do not
        // duplicate or move past the next native constituent's field of view.
        if let base = candidates.first(where: { $0.lens == wide }) {
            let factor = base.factor * 2
            if !candidates.contains(where: { $0.lens == wideCrop || ($0.factor > base.factor && $0.factor <= factor) }) {
                candidates.append(Choice(lens: wideCrop, factor: factor))
            }
        }
        return candidates.filter {
            supports($0.factor, minimum: minimum, maximum: maximum, depthRanges: depthRanges)
        }.sorted { $0.factor < $1.factor }
    }

    static func resolve<Lens: Hashable>(_ requested: Lens, preferred: Lens,
                                        choices: [Choice<Lens>]) -> Choice<Lens>? {
        choices.first { $0.lens == requested } ??
            choices.first { $0.lens == preferred } ??
            choices.first
    }
}
