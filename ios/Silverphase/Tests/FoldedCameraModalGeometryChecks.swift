import CoreGraphics
import Foundation

@main enum FoldedCameraModalGeometryChecks {
    static func main() {
        func fills(_ folded: Bool = true, _ inner: Bool = false, _ selfie: Bool = false,
                   _ scene: Bool = true,
                   _ sceneTurn: Double = 0, _ pickerTurn: Double = 0) -> Bool {
            MobileCameraModalGeometry.fillsFoldedPortraitWidth(folded: folded, inner: inner,
                rearSelfie: selfie, scenePanel: scene,
                sceneTurn: sceneTurn, pickerTurn: pickerTurn)
        }
        precondition(fills())
        precondition(!fills(false)) // ordinary phone
        precondition(!fills(true, true)) // Duo open
        precondition(!fills(true, false, true)) // rear selfie
        // No destination-specific parameter: film and control panels use the
        // same safe-area policy and maximum height, including dismissal.
        precondition(!fills(true, false, false, false)) // inner/waist
        precondition(!fills(true, false, false, true, 90))
        precondition(!fills(true, false, false, true, 0, -90))
        precondition(!fills(true, false, false, true, 180, 180))
        precondition(!fills(true, false, false, true, .nan))
        precondition(fills(true, false, false, true, 360, -360))

        // From the reported 1398 x 2034 screenshot at 3x. The safe
        // bottom is ~643 pt; the top occupied side area ends at ~183 pt.
        let folded = CGSize(width: 466, height: 643)
        let status = CGRect(x: 390, y: 15, width: 56, height: 168)
        let rail = CGRect(x: 380, y: 0, width: 86, height: 643)
        func height(_ viewport: CGSize, _ expand: Bool, _ occlusions: [CGRect]) -> CGFloat {
            MobileCameraModalGeometry.maximumHeight(in: viewport, fillsFoldedWidth: expand,
                                                    topOcclusions: occlusions)
        }
        let actual = height(folded, true, [status, rail])
        precondition(actual > 390 && actual < 430)
        precondition(folded.height - 6 - actual > status.maxY + 12)
        precondition(height(folded, true, [rail]) == height(folded, true, []))
        let taller = CGRect(x: 390, y: 0, width: 56, height: 340)
        precondition(height(folded, true, [taller]) == folded.height - 6 - 12 - taller.maxY)
        precondition(height(folded, true, [.null, .infinite, .zero]) == actual)
        precondition(height(folded, false, [status]) == folded.height * 0.8)
        let landscape = CGSize(width: 643, height: 466)
        precondition(height(landscape, true, [status]) == height(landscape, false, []))
        let compact = CGSize(width: 180, height: 260)
        precondition(height(compact, true, []) == compact.height * 0.65)
        precondition(height(CGSize(width: 0, height: 0), true, []) == 0)
        func columns(_ usableWidth: CGFloat, _ expanded: Bool = true, _ minimum: CGFloat = 98) -> Int {
            MobileCameraModalGeometry.quickControlColumns(usableWidth: usableWidth,
                adaptive: expanded, minimumTileWidth: minimum, gap: 8)
        }
        precondition(columns(folded.width - 16 - 32) == 4) // 466pt real fold: 98.5pt tiles
        precondition(columns(416) == 4)
        precondition(columns(415.99) == 3)
        precondition(columns(354) == 3) // narrow simulator fixture / rail not reclaimed
        precondition(columns(418, false) == 3) // existing other device layouts
        precondition(columns(418, true, 110) == 3) // larger Dynamic Type
        precondition(columns(.nan) == 3)
        precondition(columns(800) == 4) // never introduce fifth column
        print("PASS 27 folded modal checks: common width/height, status clearance, adaptive 3/4 columns and unchanged other modes")
    }
}
