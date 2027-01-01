#if DEBUG
import Foundation
import CoreGraphics
import simd

/// Both buffers are delivered in native, unmirrored sensor coordinates, with
/// stabilization off. Intrinsics are for these actual sample buffers (not
/// nominal focal lengths). Project at infinity: translation/near parallax is
/// intentionally not "fixed" by guessing scene depth.
enum OutsideFrameGeometry {
    static func corners(auxSize: CGSize, mainSize: CGSize, auxK: simd_float3x3,
                        mainK: simd_float3x3, auxToMain: simd_float3x3) -> [CGPoint]? {
        let w = Float(auxSize.width), h = Float(auxSize.height)
        guard min(w, h, Float(mainSize.width), Float(mainSize.height)) > 0,
              auxK[0].x > 0, auxK[1].y > 0, mainK[0].x > 0, mainK[1].y > 0,
              abs(simd_determinant(auxToMain) - 1) < 0.02 else { return nil }
        let homography = mainK * auxToMain * simd_inverse(auxK)
        var projected: [CGPoint] = []
        for xy in [SIMD2<Float>(0,0), SIMD2(w,0), SIMD2(w,h), SIMD2(0,h)] {
            let v = homography * SIMD3(xy.x, xy.y, 1)
            guard v.z > 0.001 else { return nil }
            let x = CGFloat(v.x / v.z), y = CGFloat(v.y / v.z)
            guard x.isFinite, y.isFinite, abs(x) <= 8 * mainSize.width,
                  abs(y) <= 8 * mainSize.height else { return nil }
            // AV calibration uses top-left coordinates; Core Image uses bottom-left.
            projected.append(CGPoint(x: x, y: mainSize.height - y))
        }
        // Reject a crossed/flipped or narrower-than-main quad. Do not invent
        // missing pixels to fill the outside margins.
        let mainCorners = [CGPoint.zero, CGPoint(x: mainSize.width, y: 0),
                           CGPoint(x: mainSize.width, y: mainSize.height), CGPoint(x: 0, y: mainSize.height)]
        for i in projected.indices {
            let a = projected[i], b = projected[(i + 1) % 4]
            guard mainCorners.allSatisfy({ p in
                (b.x-a.x)*(p.y-a.y) - (b.y-a.y)*(p.x-a.x) < 0
            }) else { return nil }
        }
        return projected
    }

    static func withinBudget(hardware: Float, pressure: Float) -> Bool {
        hardware.isFinite && pressure.isFinite && (0...1).contains(hardware) && (0...1).contains(pressure)
    }
}
/// Preview acceptance must not depend on still capabilities. These rules
/// also keep a single stalled sensor or stale pair from masquerading as dual
/// synchronized live preview.
enum OutsideFrameProbePolicy {
    static let candidateFrameRates: [Int32] = [15, 24, 30, 12, 25]

    static func advanced(main: Int, auxiliary: Int, sinceMain: Int, sinceAuxiliary: Int) -> Bool {
        main > sinceMain && auxiliary > sinceAuxiliary
    }

    static func alignedTimestamps(_ main: Double, _ auxiliary: Double) -> Bool {
        main.isFinite && auxiliary.isFinite && abs(main - auxiliary) <= 1.0 / 24
    }
}

/// Capabilities advertised by the main still output after running each graph.
/// This is a veto against silent downgrade, not a claim of optical parity.
struct OutsideFrameStillRequirements {
    let raw: Set<UInt32>
    let codecs: Set<String>
    let width: Int32
    let height: Int32
    let flash: Set<Int>
    func preserves(_ baseline: Self) -> Bool {
        width > 0 && height > 0 && width == baseline.width && height == baseline.height &&
        baseline.raw.isSubset(of: raw) && !baseline.codecs.isEmpty &&
        baseline.codecs.isSubset(of: codecs) && baseline.flash.isSubset(of: flash)
    }
}
#endif
