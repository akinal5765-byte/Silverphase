import SwiftUI

enum MobileStyle {
    // Current desktop Theme tokens, kept explicit until Theme's AppKit types
    // can be isolated. Layout follows EditorWindow.modernLayout, not legacy rails.
    static let accent = Color(uiColor: .systemOrange)
    static let canvas = Color(.sRGB, white: 0x18 / 255.0, opacity: 1)
    static let gutter: CGFloat = 8
    static let panel: CGFloat = 288
    static let radius: CGFloat = 16
    static let row: CGFloat = EditorDesign.hitSize
    static let well = Color.white.opacity(0.09)
    static let rule = Color.white.opacity(0.09)
    // Explicit semantic colour: hierarchical .secondary can disappear inside
    // a ScrollView over regularMaterial on iOS 18. Keep text independent of
    // material vibrancy, while retaining dark/light/accessibility adaptation.
    static let secondaryText = Color(uiColor: .secondaryLabel)
    static let muted = Color.white.opacity(0.28)
}

struct ChromeSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var radius: CGFloat = MobileStyle.radius
    var topBar = false
    var interactive = false
    // Only the two camera bottom panels contain the native effect in its
    // own rounded boundary. Other editor chrome retains normal glass depth.
    var containsGlass = false
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let shape = Self.boundary(radius: radius, topBar: topBar)
            if reduceTransparency {
                content.clipShape(shape).background(MobileStyle.canvas, in: shape)
            } else if containsGlass {
                // The native effect has no public shadow toggle. Contain its
                // result in the existing glass boundary instead of clipping
                // the cast shadow against the much larger camera viewport.
                content.glassEffect(.regular.interactive(interactive), in: shape)
                    .clipShape(shape)
            } else {
                // No backing plate: the glass already carries the system's own
                // scrim. A second dark layer is what made a tool panel read
                // thicker — and blurrier — than the system's own controls.
                content.clipShape(shape)
                    .glassEffect(.regular.interactive(interactive), in: shape)
            }
        } else {
            content.clipShape(RoundedRectangle(cornerRadius: topBar ? 0 : radius)).background(.regularMaterial, in: RoundedRectangle(cornerRadius: topBar ? 0 : radius))
        }
    }
    @available(iOS 26.0, *)
    static func boundary(radius: CGFloat = MobileStyle.radius, topBar: Bool) -> ConcentricRectangle {
        ConcentricRectangle(
            topLeadingCorner: .concentric(minimum: .fixed(radius)),
            topTrailingCorner: .concentric(minimum: .fixed(radius)),
            bottomLeadingCorner: topBar ? .fixed(0) : .concentric(minimum: .fixed(radius)),
            bottomTrailingCorner: topBar ? .fixed(0) : .concentric(minimum: .fixed(radius)))
    }

}

// Adapted from Lumina-HDR/SharedUIUtils.swift. Scale the animation's comparison
// value to retain the same rolling transition for fractional photographic units.
struct AdjustmentNumberTransition: ViewModifier {
    let value: Double?
    var fractionDigits = 2
    var label: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var animatedValue: Double? { value.map { ($0 * pow(10, Double(fractionDigits))).rounded() } }
    func body(content: Content) -> some View {
        content.monospacedDigit()
            .contentTransition(animatedValue.map { .numericText(value: $0) }
                ?? (label == nil ? .identity : .numericText(countsDown: false)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: animatedValue)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: label)
    }
}

/// A single destination keeps the film picker, aperture bank and finder
/// adjustments mutually exclusive, including hardware-shutter transitions.
enum CameraPanel: Hashable {
    case closed, films, aperture, grid, halation, grain, diffusion, exposure, flash, aspect, format, filmSize, metering, composition, preview

    var usesFinder: Bool {
        switch self {
        case .closed, .films: false
        case .grid, .aperture, .halation, .grain, .diffusion, .exposure, .flash, .aspect, .format, .filmSize, .metering, .composition, .preview: true
        }
    }
}

/// A bright highlight bleeding into the surrounding emulsion. A displaced,
/// soft glow is distinct from a reticle, the sun, or a white-balance symbol.
struct CameraHalationGlyph: View {
    let size: CGFloat
    var enabled = true

    var body: some View {
        ZStack {
            Ellipse().fill(.foreground)
                .frame(width: size * 0.88, height: size * 0.79)
                .rotationEffect(.degrees(32))
                .offset(x: size * 0.08, y: size * 0.08)
                .blur(radius: size * 0.07)
                .opacity(0.40)
            Ellipse().fill(.foreground)
                .frame(width: size * 0.61, height: size * 0.53)
                .rotationEffect(.degrees(32))
                .offset(x: size * 0.035, y: size * 0.035)
                .blur(radius: size * 0.035)
                .opacity(0.45)
            Circle().fill(.foreground)
                .frame(width: size * 0.45, height: size * 0.45)
                .offset(x: -size * 0.09, y: -size * 0.09)
            if !enabled {
                Capsule().fill().frame(width: size * 0.93, height: max(1.5, size * 0.08))
                    .rotationEffect(.degrees(-45))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Camera status is a projection of the current capture state, not a
/// second editor. Every item opens the same existing detail destination.
struct CameraStatusItem: Identifiable {
    enum Glyph {
        case symbol(String, slash: Bool = false)
        case text(String)
        case halation(enabled: Bool)
    }

    // Rank by the chance that missing the state changes the user's next
    // capture. Keep the optional development effects below camera-native
    // settings and genuine preview failure, irrespective of visual order.
    enum Priority: Int {
        case creative = 40, aperture = 50, previewPaused = 60, halationDefault = 65
        case exposure = 70, halationAdjusted = 75, flash = 80, previewFailure = 90, aspect = 95, format = 100
    }

    let destination: CameraPanel
    let identifier: String
    let title: String
    let value: String
    let glyph: Glyph
    var detail: String? = nil
    var active = false
    var enabled = true
    var priority: Priority = .creative
    var id: CameraPanel { destination }

    // The input order establishes the stable left-to-right sequence. Rank
    // first to decide eligibility, then retain that sequence for display.
    static func visible(_ candidates: [Self], limit: Int) -> [Self] {
        let ranked = candidates.enumerated().sorted {
            if $0.element.priority != $1.element.priority {
                return $0.element.priority.rawValue > $1.element.priority.rawValue
            }
            return $0.offset < $1.offset
        }
        let chosen = Set(ranked.prefix(max(0, limit)).map(\.offset))
        return candidates.enumerated().filter { chosen.contains($0.offset) }.map(\.element)
    }
}

struct CameraStatusStrip: View {
    let items: [CameraStatusItem]
    let rotation: Double
    let animated: Bool
    let select: (CameraPanel) -> Void

    private func row(_ limit: Int) -> some View {
        HStack(spacing: EditorDesign.unit) {
            ForEach(CameraStatusItem.visible(items, limit: limit)) { item in
                Button { select(item.destination) } label: {
                    VStack(spacing: 2) {
                        switch item.glyph {
                        case let .symbol(name, slash):
                            EditorSymbolGlyph(symbol: name, size: EditorDesign.filmstripGlyphSize)
                                .symbolVariant(slash ? .slash : .none)
                        case let .text(text):
                            Text(text).font(.caption.monospaced().weight(.semibold))
                        case let .halation(enabled):
                            CameraHalationGlyph(size: 18, enabled: enabled)
                        }
                        if let detail = item.detail {
                            Text(detail).font(EditorDesign.caption.monospacedDigit())
                        }
                    }
                    .foregroundStyle(item.active ? MobileStyle.accent : Color.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
                    .modifier(CameraControlOrientation(rotation: rotation, animated: animated))
                    .frame(minWidth: MobileCameraDockMetrics.controlDiameter, minHeight: MobileCameraDockMetrics.controlDiameter)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.enabled)
                .opacity(item.enabled ? 1 : 0.65)
                .accessibilityLabel(item.title)
                .accessibilityValue(item.value)
                .accessibilityIdentifier(item.identifier)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        // Measure the real intrinsic row with each priority cutoff. Never
        // reduce type size, squeeze touch targets, wrap, or scroll the status
        // strip. If even its highest-ranked item cannot fit, the six-dot
        // controls remain the complete entry point.
        ViewThatFits(in: .horizontal) {
            // Try every meaningful candidate first, not a fixed count.
            // The actual proposed width decides which priority cutoff fits.
            ForEach(Array(stride(from: items.count, through: 1, by: -1)), id: \.self) { count in
                row(count)
            }
            Color.clear.frame(width: 0, height: MobileCameraDockMetrics.controlDiameter)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: MobileCameraDockMetrics.controlDiameter)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.status.strip")
        // This is a camera-positioned physical right rail, not text flow.
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct CameraQuickTile: View {
    let icon: String
    let title: String
    var value: String = ""
    var glyphText: String? = nil
    var active = false
    var halation: Bool? = nil

    var body: some View {
        VStack(spacing: 8) {
            Group {
                if let halation {
                    CameraHalationGlyph(size: EditorDesign.glyphSize + EditorDesign.unit, enabled: halation)
                } else if let glyphText {
                    Text(glyphText)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                        .padding(.horizontal, 5)
                } else {
                    EditorSymbolGlyph(symbol: icon, size: EditorDesign.glyphSize + EditorDesign.unit)
                }
            }
            .frame(width: 62, height: 62)
            // The shared modal already supplies Liquid Glass. Keep the
            // inner controls translucent instead of layering a dark plate.
            .background(MobileStyle.well, in: Circle())
            .foregroundStyle(active ? MobileStyle.accent : .white)
            VStack(spacing: 2) {
                Text(title).font(.subheadline).lineLimit(2)
                if !value.isEmpty {
                    Text(value).font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                }
            }
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.75)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 98, alignment: .top)
        .contentShape(Rectangle())
    }
}

/// Leading and trailing controls use the same visual rails as the finder
/// row. The shutter is centered independently of the unequal wing widths.
struct CameraCaptureDockLayout: Layout {
    var preferredGap: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let required = sizes.map(\.width).reduce(0, +)
        let width = max(required, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? required)
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        guard sizes.count == 3 else { return }
        let positions = MobileCameraDockMetrics.origins(width: bounds.width, gallery: sizes[0].width,
            shutter: sizes[1].width, rightGroup: sizes[2].width, preferredGap: preferredGap)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + positions[index], y: bounds.midY),
                       anchor: .leading, proposal: ProposedViewSize(sizes[index]))
        }
    }
}

/// Camera choices use the existing 4pt design grid: intrinsic chip widths,
/// 8pt gaps and a minimum 44pt target. Long groups wrap at the actual
/// available panel width, rather than spreading short labels or hiding
/// options in a second scroll direction.
struct CameraSegmentLayout: Layout {
    private let gap = EditorDesign.unit * 2

    private func plan(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (size: CGSize, cells: [CGRect]) {
        let natural = subviews.map { $0.sizeThatFits(.unspecified) }
        let required = natural.map { max(EditorDesign.hitSize, $0.width) }.reduce(0, +)
            + gap * CGFloat(max(0, natural.count - 1))
        let width = max(EditorDesign.hitSize, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? required)
        var cells: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (view, ideal) in zip(subviews, natural) {
            let cellWidth = min(width, max(EditorDesign.hitSize, ideal.width))
            let measured = view.sizeThatFits(ProposedViewSize(width: cellWidth, height: nil))
            let cellHeight = max(EditorDesign.hitSize, measured.height)
            if x > 0 && x + cellWidth > width + 0.01 {
                x = 0
                y += rowHeight + gap
                rowHeight = 0
            }
            cells.append(CGRect(x: x, y: y, width: cellWidth, height: cellHeight))
            x += cellWidth + gap
            rowHeight = max(rowHeight, cellHeight)
        }
        return (CGSize(width: width, height: y + rowHeight), cells)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        plan(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = plan(ProposedViewSize(width: bounds.width, height: nil), subviews)
        for (view, cell) in zip(subviews, plan.cells) {
            view.place(at: CGPoint(x: bounds.minX + cell.minX, y: bounds.minY + cell.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(cell.size))
        }
    }
}

/// The same leading-aligned, wrapping choice layout is used for mode groups
/// and ratio outlines. No equal-width tabs or hidden horizontal scrollers.
struct CameraSegmentStrip<Option: Hashable, Cell: View>: View {
    let options: [Option]
    @ViewBuilder var cell: (Option) -> Cell

    var body: some View {
        CameraSegmentLayout {
            ForEach(options, id: \.self) { option in cell(option).id(option) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Both choice geometries share the existing inspector's inset stroke
/// treatment. Selection retains its orange fill, while the inactive
/// appearance stays distinct from the disabled interaction state.
private struct CameraChoiceSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let selected: Bool

    func body(content: Content) -> some View {
        content
            .background(selected ? MobileStyle.accent.opacity(0.14) : .clear, in: shape)
            .overlay {
                shape.strokeBorder(selected ? MobileStyle.accent : MobileStyle.muted, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct CameraSegmentChoice: View {
    @Environment(\.isEnabled) private var enabled
    let title: String
    var spokenTitle: String? = nil
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(EditorDesign.selectedValue)
                .foregroundStyle(selected ? Color.white : MobileStyle.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, EditorDesign.unit * 2)
                .padding(.vertical, EditorDesign.unit)
                // The selected fill follows the same intrinsic width as
                // every chip; only the 44pt interaction height is larger.
                .frame(minWidth: EditorDesign.hitSize, minHeight: EditorDesign.unit * 8)
                .modifier(CameraChoiceSurface(shape: Capsule(), selected: selected))
                .frame(minHeight: EditorDesign.hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(spokenTitle ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CameraRatioSegment: View {
    let title: String
    let spokenTitle: String
    let ratio: Double
    let selected: Bool
    var action: () -> Void

    var body: some View {
        let safeRatio = ratio.isFinite && ratio > 0 ? max(ratio, 1 / ratio) : 1
        let width = min(40.0, 26.0 * safeRatio)
        let height = width / safeRatio
        let tint = selected ? MobileStyle.accent : MobileStyle.secondaryText
        Button(action: action) {
            VStack(spacing: EditorDesign.unit * 2) {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(tint, lineWidth: selected ? 2 : 1.25)
                    .frame(width: width, height: height)
                    .frame(width: EditorDesign.hitSize, height: EditorDesign.unit * 7)
                Text(title)
                    .font(EditorDesign.caption)
                    .foregroundStyle(selected ? Color.white : MobileStyle.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, EditorDesign.unit * 2)
            .padding(.vertical, EditorDesign.unit)
            .frame(minWidth: EditorDesign.hitSize + EditorDesign.unit * 4, minHeight: EditorDesign.unit * 16)
            .modifier(CameraChoiceSurface(shape: RoundedRectangle(cornerRadius: EditorDesign.gutter), selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
