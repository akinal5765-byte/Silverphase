import Foundation

// Host test: verifies values passed to AVFoundation without pretending that
// simulator devices expose camera capabilities or actual depth data.
@main enum PortraitZoomPolicyChecks {
    enum Lens: Hashable { case ultra, wide, crop, tele, missing }
    typealias Choice = MobilePortraitZoomPolicy.Choice<Lens>
    private static var assertions = 0

    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        precondition(value(), message)
        assertions += 1
    }

    static func main() {
        let triple: [Choice] = [
            .init(lens: .ultra, factor: 1), .init(lens: .wide, factor: 2),
            .init(lens: .tele, factor: 10)
        ]
        func choices(_ ranges: [ClosedRange<CGFloat>], native: [Choice] = triple,
                     min: CGFloat = 1, max: CGFloat = 20) -> [Choice] {
            MobilePortraitZoomPolicy.choices(native: native, wide: .wide, wideCrop: .crop,
                minimum: min, maximum: max, depthRanges: ranges)
        }
        let discrete = choices([2...2, 4...4, 10...10])
        check(discrete.map(\.lens) == [.wide, .crop, .tele], "discrete native and 2×")
        check(discrete.map(\.factor) == [2, 4, 10], "no ramp through unsupported interval")
        check(choices([2...2, 10...10]).map(\.factor) == [2, 10], "no fictional crop")
        check(choices([1...10]).map(\.factor) == [1, 2, 4, 10], "continuous depth")
        check(choices([1...10], min: 2, max: 4).map(\.factor) == [2, 4], "intersect device limits")
        check(choices([1...10], min: 9, max: 8).isEmpty, "invalid bounds")
        check(choices([1.1...1.9, 3...3]).isEmpty, "don't invent focal choices")
        check(choices([]).isEmpty, "empty depth format")
        let dual: [Choice] = [.init(lens: .wide, factor: 1), .init(lens: .tele, factor: 2)]
        check(choices([1...5], native: dual).map(\.lens) == [.wide, .tele], "2× native tele not duplicate crop")
        let narrowTele: [Choice] = [.init(lens: .wide, factor: 1), .init(lens: .tele, factor: 1.8)]
        check(choices([1...5], native: narrowTele).map(\.lens) == [.wide, .tele], "don't label tele crop as main crop")
        check(choices([1...10], native: [.init(lens: .wide, factor: 1), .init(lens: .wide, factor: 2)]).isEmpty, "duplicate identity")
        check(choices([1...10], native: [.init(lens: .wide, factor: 2), .init(lens: .tele, factor: 1)]).isEmpty, "invalid native ordering")
        check(choices([1...10], native: [.init(lens: .wide, factor: .nan)]).isEmpty, "nonfinite candidate")
        check(MobilePortraitZoomPolicy.resolve(.tele, preferred: .wide, choices: discrete)?.factor == 10, "requested selection resumes")
        check(MobilePortraitZoomPolicy.resolve(.ultra, preferred: .wide, choices: discrete)?.factor == 2, "unsupported request falls back to main")
        check(MobilePortraitZoomPolicy.resolve(.wide, preferred: .wide, choices: choices([10...10]))?.factor == 10, "single supported native choice")
        check(MobilePortraitZoomPolicy.resolve(.wide, preferred: .wide, choices: [Choice]()) == nil, "no unsafe fallback")
        let allowed: [ClosedRange<CGFloat>] = [2...2, 4...4]
        for (value, expected) in [(CGFloat(2), true), (4, true), (2.00001, false), (3, false), (.nan, false), (.infinity, false), (0, false), (-1, false)] {
            check(MobilePortraitZoomPolicy.supports(value, minimum: 1, maximum: 10, depthRanges: allowed) == expected,
                  "exact supported depth factor \(value)")
        }
        check(!MobilePortraitZoomPolicy.supports(2, minimum: 3, maximum: 5, depthRanges: allowed), "native factor outside hardware limits")
        print("Portrait zoom policy: \(assertions) checks passed")
    }
}
