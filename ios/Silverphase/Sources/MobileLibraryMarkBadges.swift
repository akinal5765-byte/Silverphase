import UIKit

/// Raster-owned card chips; identical for main-gallery and camera tiles.
@MainActor final class MobileLibraryMarkBadges: UIView {
    private let badges = UIStackView()
    private let rawBadge = UIStackView()
    private let rawLabel = UILabel()
    private let ratingBadge = UIStackView()
    private let ratingLabel = UILabel()
    private let flagBadge = UIStackView()
    private let flagGlyph = UIImageView()
    private let keyBadge = UIStackView()
    private var badgeLayoutWidth: CGFloat?

    private var photoMarks: [UIStackView] { [ratingBadge, flagBadge, keyBadge] }

    // Sony α7R V playback Protect reference: a hollow circular head on the
    // left, a horizontal shaft, and two downward teeth. Draw our own simple
    // scalable glyph; no Sony artwork is included in the bundle.
    static let protectionIcon = drawProtectionKey(width: 13)
    static let protectionActionIcon = drawProtectionKey(width: 18)
    private static func drawProtectionKey(width: CGFloat) -> UIImage {
        let size = CGSize(width: width, height: width * 7 / 13)
        return UIGraphicsImageRenderer(size: size).image { drawing in
            let ctx = drawing.cgContext
            let scale = width / 13
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(UIColor.white.cgColor)
            let head = CGMutablePath()
            head.addEllipse(in: CGRect(x: 0.25, y: 0.45, width: 6.10, height: 6.10))
            head.addEllipse(in: CGRect(x: 1.55, y: 1.75, width: 3.50, height: 3.50))
            ctx.addPath(head)
            ctx.fillPath(using: .evenOdd)
            ctx.fill(CGRect(x: 5.60, y: 2.85, width: 7.0, height: 1.30))
            ctx.fill(CGRect(x: 8.15, y: 4.05, width: 1.25, height: 1.65))
            ctx.fill(CGRect(x: 11.30, y: 4.05, width: 1.30, height: 1.65))
        }.withRenderingMode(.alwaysTemplate)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        configureBadges()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutBadgeSpacing()
    }

    func clear() { bind(format: nil, rating: 0, flag: "none", locked: false) }

    private func configureBadges() {
        let spacing = EditorDesign.unit
        let font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        let symbol = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        let accent = UIColor(MobileStyle.accent)
        rawLabel.font = font
        rawLabel.textColor = .white
        rawBadge.addArrangedSubview(rawLabel)
        ratingLabel.font = font
        ratingLabel.textColor = accent
        let star = UIImageView(image: UIImage(systemName: "star.fill", withConfiguration: symbol))
        star.tintColor = accent
        ratingBadge.spacing = spacing / 2
        ratingBadge.addArrangedSubview(star)
        ratingBadge.addArrangedSubview(ratingLabel)
        flagGlyph.preferredSymbolConfiguration = symbol
        flagGlyph.tintColor = .white
        flagBadge.addArrangedSubview(flagGlyph)
        let key = UIImageView(image: Self.protectionIcon)
        key.tintColor = .white
        keyBadge.addArrangedSubview(key)
        for badge in [rawBadge] + photoMarks {
            badge.alignment = .center
            badge.isLayoutMarginsRelativeArrangement = true
            badge.insetsLayoutMarginsFromSafeArea = false
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.7)
            badge.layer.cornerRadius = spacing
            badge.layer.cornerCurve = .continuous
            // The key is shorter than the other glyphs but its own backplate
            // still matches the normal type height when it is the only mark.
            badge.heightAnchor.constraint(greaterThanOrEqualToConstant: font.lineHeight + 6).isActive = true
        }

        badges.spacing = spacing
        badges.alignment = .fill
        photoMarks.forEach { badges.addArrangedSubview($0) }
        badges.translatesAutoresizingMaskIntoConstraints = false
        rawBadge.translatesAutoresizingMaskIntoConstraints = false
        rawBadge.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 3, leading: 5, bottom: 3, trailing: 5)
        addSubview(badges)
        addSubview(rawBadge)
        // Format and photo marks are anchored to the raster, not the
        // hosted view's safe area. The selection checkmark stays top-right.
        NSLayoutConstraint.activate([
            rawBadge.leftAnchor.constraint(equalTo: leftAnchor, constant: spacing),
            rawBadge.topAnchor.constraint(equalTo: topAnchor, constant: spacing),
            badges.leftAnchor.constraint(equalTo: leftAnchor, constant: spacing),
            badges.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -spacing)
        ])
        clear()
    }

    func bind(format: String?, rating: Int, flag: String, locked: Bool) {
        rawLabel.text = format
        rawBadge.isHidden = format == nil
        ratingBadge.isHidden = rating <= 0
        ratingLabel.text = rating > 0 ? String(rating) : nil
        flagBadge.isHidden = flag == "none"
        flagGlyph.image = flag == "none" ? nil : UIImage(systemName: flag == "pick" ? "flag.fill" : "flag.slash")
        keyBadge.isHidden = !locked
        badges.isHidden = rating <= 0 && flag == "none" && !locked
        badgeLayoutWidth = nil
        layoutBadgeSpacing()
    }

    private func layoutBadgeSpacing() {
        guard bounds.width > 0, badgeLayoutWidth != bounds.width else { return }
        badgeLayoutWidth = bounds.width
        let chips = photoMarks.filter { !$0.isHidden }
        guard !chips.isEmpty else { return }
        let spacing = EditorDesign.unit
        let ink = chips.reduce(CGFloat.zero) { total, chip in
            total + chip.arrangedSubviews.reduce(CGFloat.zero) { $0 + max(0, $1.intrinsicContentSize.width) }
                + CGFloat(max(0, chip.arrangedSubviews.count - 1)) * chip.spacing
        }
        let room = bounds.width - 2 * spacing - CGFloat(chips.count - 1) * badges.spacing - ink
        let inset = min(5, max(0, room / CGFloat(2 * chips.count)))
        let margins = NSDirectionalEdgeInsets(top: 3, leading: inset, bottom: 3, trailing: inset)
        for chip in chips where chip.directionalLayoutMargins != margins {
            chip.directionalLayoutMargins = margins
        }
    }

#if DEBUG
    static func layoutRegression() -> Bool {
        let view = Self(frame: CGRect(x: 0, y: 0, width: 72, height: 80))
        let unit = EditorDesign.unit
        for width in [72.0, 84.0, 128.0] {
            view.frame.size.width = width
            for markBits in 0..<16 {
                let marks = [0, 1, 2, 3].filter { markBits & (1 << $0) != 0 }
                view.bind(format: markBits & 1 != 0 ? "RAW" : nil, rating: markBits & 2 != 0 ? 5 : 0,
                          flag: markBits & 4 != 0 ? "pick" : "none", locked: markBits & 8 != 0)
                view.setNeedsLayout()
                view.layoutIfNeeded()
                view.layoutIfNeeded()
                let visibleChips = ([view.rawBadge] + view.photoMarks).enumerated()
                    .filter { !$0.element.isHidden }
                guard visibleChips.map(\.offset) == marks else { return false }
                let bounds = view.bounds.insetBy(dx: unit - 0.5, dy: unit - 0.5)
                let frames = visibleChips.map { $0.element.convert($0.element.bounds, to: view) }
                guard frames.allSatisfy({ !$0.isEmpty && bounds.contains($0) }),
                      frames.enumerated().allSatisfy({ index, chip in
                          !frames.dropFirst(index + 1).contains(where: { $0.intersects(chip) })
                      }) else { return false }
                for ((mark, _), frame) in zip(visibleChips, frames) {
                    if mark == 0 {
                        guard abs(frame.minY - unit) < 0.5 && abs(frame.minX - unit) < 0.5 else { return false }
                    } else {
                        guard abs(frame.maxY - (view.bounds.maxY - unit)) < 0.5 else { return false }
                    }
                }
            }
        }
        // Rendered template geometry: hollow head at left, right-facing
        // shaft, and two separate downward teeth. The app uses no bitmap from Sony.
        guard let image = protectionIcon.cgImage else { return false }
        let w = image.width, h = image.height
        let data = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 4)
        defer { data.deallocate() }
        guard let ctx = CGContext(data: data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
            data[(Int(y * CGFloat(h) / 7) * w + Int(x * CGFloat(w) / 13)) * 4 + 3]
        }
        return alpha(3.3, 3.5) < 20 && alpha(3.3, 1.0) > 125 && alpha(7.5, 3.5) > 125 &&
            alpha(8.7, 4.8) > 125 && alpha(10.2, 4.8) < 20 && alpha(11.9, 4.8) > 125
    }
#endif
}
