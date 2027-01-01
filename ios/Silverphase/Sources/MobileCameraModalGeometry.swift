import CoreGraphics
import Foundation

/// Both camera modal destinations share the same folded portrait bottom-safe
/// geometry: reclaim the rail horizontally below its upper occupied region,
/// without changing other device/rotation presentations.
enum MobileCameraModalGeometry {
    static func fillsFoldedPortraitWidth(folded: Bool, inner: Bool, rearSelfie: Bool,
                                         scenePanel: Bool, sceneTurn: Double,
                                         pickerTurn: Double) -> Bool {
        folded && !inner && !rearSelfie && scenePanel &&
            sceneTurn.isFinite && pickerTurn.isFinite &&
            (sceneTurn / 90).rounded().truncatingRemainder(dividingBy: 4) == 0 &&
            (pickerTurn / 90).rounded().truncatingRemainder(dividingBy: 4) == 0
    }

    /// The existing film picker has a 98pt material-card minimum. At the
    /// same effective content width, the folded camera controls can add a
    /// fourth column without shrinking the 62pt glyph wells or 44pt targets.
    /// Larger Dynamic Type increases the supplied minimum; other layouts
    /// keep their existing three-column rhythm.
    static func quickControlColumns(usableWidth: CGFloat, adaptive: Bool,
                                    minimumTileWidth: CGFloat, gap: CGFloat) -> Int {
        guard adaptive, usableWidth.isFinite, minimumTileWidth.isFinite,
              minimumTileWidth > 0, gap.isFinite, gap >= 0 else { return 3 }
        return usableWidth >= 4 * minimumTileWidth + 3 * gap ? 4 : 3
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
