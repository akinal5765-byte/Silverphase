import Foundation
import CoreGraphics
import simd

@main enum OutsideFrameGeometryChecks {
    static func main() {
        let aux = CGSize(width: 640, height: 480), main = CGSize(width: 1280, height: 960)
        func k(_ f: Float, _ x: Float, _ y: Float) -> simd_float3x3 {
            simd_float3x3(columns: (.init(f,0,0), .init(0,f,0), .init(x,y,1)))
        }
        let m = k(1200, 640, 480), a = k(300, 320, 240)
        let identity = matrix_identity_float3x3
        func corners(_ auxK: simd_float3x3, _ rotation: simd_float3x3) -> [CGPoint]? {
            OutsideFrameGeometry.corners(auxSize: aux, mainSize: main, auxK: auxK, mainK: m, auxToMain: rotation)
        }
        let p = corners(a, identity)!
        for (point, expected) in zip(p, [CGPoint(x:-640,y:1440),CGPoint(x:1920,y:1440),
                                        CGPoint(x:1920,y:-480),CGPoint(x:-640,y:-480)]) {
            precondition(hypot(point.x-expected.x, point.y-expected.y) < 0.001)
        }
        let angle: Float = 0.05
        let yaw = simd_float3x3(columns: (.init(cos(angle),0,-sin(angle)), .init(0,1,0), .init(sin(angle),0,cos(angle))))
        let yawed = corners(a,yaw)!
        precondition(yawed[0].x > p[0].x && yawed[1].x > p[1].x)
        precondition(corners(k(600,320,240),identity) == nil) // no exterior
        precondition(corners(k(1000,320,240),identity) == nil) // narrower sensor
        precondition(corners(k(0,320,240),identity) == nil)
        precondition(corners(k(300,.nan,240),identity) == nil)
        precondition(corners(a,simd_float3x3(diagonal: .init(-1,1,1))) == nil)
        precondition(corners(a,simd_float3x3(diagonal: .init(-1,1,-1))) == nil)
        for (hw, pressure, ok): (Float,Float,Bool) in [(0.9,0.8,true),(1,1,true),
             (1.001,0.7,false),(0.6,1.01,false),(-1,0.2,false),(0.9,.nan,false)] {
            precondition(OutsideFrameGeometry.withinBudget(hardware: hw, pressure: pressure) == ok)
        }
        func sig(_ raw: Set<UInt32> = [1,2], _ codecs: Set<String> = ["hevc", "jpeg"],
                 _ width: Int32 = 8064, _ flash: Set<Int> = [0,1,2]) -> OutsideFrameStillRequirements {
            .init(raw: raw, codecs: codecs, width: width, height: 6048, flash: flash)
        }
        let baseline = sig()
        precondition(baseline.preserves(baseline))
        precondition(sig([1,2,3]).preserves(baseline))
        precondition(!sig([1]).preserves(baseline))
        precondition(!sig([1,2], ["jpeg"]).preserves(baseline))
        precondition(!sig([1,2], ["hevc","jpeg"], 4032).preserves(baseline))
        precondition(!sig([1,2], ["hevc","jpeg"], 8064, [0]).preserves(baseline))
        precondition(!sig([],[],0,[]).preserves(sig([],[],0,[])))
        precondition(OutsideFrameProbePolicy.advanced(main: 2, auxiliary: 3, sinceMain: 1, sinceAuxiliary: 2))
        precondition(!OutsideFrameProbePolicy.advanced(main: 2, auxiliary: 2, sinceMain: 1, sinceAuxiliary: 2))
        precondition(!OutsideFrameProbePolicy.advanced(main: 1, auxiliary: 3, sinceMain: 1, sinceAuxiliary: 2))
        precondition(!OutsideFrameProbePolicy.advanced(main: 0, auxiliary: 0, sinceMain: 0, sinceAuxiliary: 0))
        precondition(OutsideFrameProbePolicy.alignedTimestamps(5, 5.039))
        precondition(!OutsideFrameProbePolicy.alignedTimestamps(5, 5.045))
        precondition(!OutsideFrameProbePolicy.alignedTimestamps(.infinity, 5))
        precondition(!OutsideFrameProbePolicy.alignedTimestamps(5, .nan))
        precondition(OutsideFrameProbePolicy.candidateFrameRates.first == 15)
        print("PASS independent-feed progress and timestamp gates")
        print("PASS still capability gates (RAW, codecs, dimensions and flash)")
        print("PASS calibrated projection/corner ordering, FOV coverage, rotation, invalid calibration and budget boundaries")
    }
}
