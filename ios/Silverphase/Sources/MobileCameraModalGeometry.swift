import CoreGraphics
import Foundation

/// The folded portrait *control* panel has its own bottom-safe geometry:
/// reclaim the rail horizontally below its upper busy region, while keeping
/// the native film picker and other device/rotation presentations unchanged.
enum MobileCameraModalGeometry {
    static func fillsFoldedPortraitWidth(folded: Bool, inner: Bool, rearSelfie: Bool,
                                         finderControls: Bool, scenePanel: Bool, sceneTurn: Double,
                                         pickerTurn: Double) -> Bool {
        folded && !inner && !rearSelfie && finderControls && scenePanel &&
            sceneTurn.isFinite && pickerTurn.isFinite &&
            (sceneTurn / 90).rounded().truncatingRemainder(dividingBy: 4) == 0 &&
            (pickerTurn / 90).rounded().truncatingRemainder(dividingBy: 4) == 0
    }

    static func maximumHeight(in viewport: CGSize, fillsFoldedWidth: Bool,
                              topOcclusions: [CGRect]) -> CGFloat {
        let height = viewport.height
        guard height.isFinite, height > 0 else { return 0 }
        let legacy = min(max(0, height - 12), max(300, height * 0.80))
        guard fillsFoldedWidth, viewport.width.isFinite, viewport.width > 0,
              viewport.width < height else { return legacy }
        // The rail's safe-area rectangle can span the entire display, but
        // only its upper occupied status region needs vertical avoidance.
        // Reserve the upper third even when no useful occlusion is reported.
        let statusBottom = topOcclusions.compactMap { rect -> CGFloat? in
            guard !rect.isNull, !rect.isInfinite, !rect.isEmpty,
                  rect.maxX > 0, rect.minX < viewport.width,
                  rect.minY <= height * 0.35, rect.maxY > 0,
                  rect.maxY < height - 12, rect.height < height * 0.85 else { return nil }
            return rect.maxY
        }.max() ?? 0
        let clearBelow = max(0, height - 6 - 12 - statusBottom)
        return min(legacy, height * 0.65, clearBelow)
    }
}
