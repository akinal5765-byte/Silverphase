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
        rawLabel.text = "RAW"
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
        // Keep each status on its own backplate. The rating's glyph and
        // count are a single value, not two peers of the flag.
        badges.spacing = spacing
        badges.alignment = .fill
        badges.accessibilityElementsHidden = true
        for badge in [rawBadge, ratingBadge, flagBadge] {
            badge.alignment = .center
            badge.isLayoutMarginsRelativeArrangement = true
            badge.insetsLayoutMarginsFromSafeArea = false
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.7)
            badge.layer.cornerRadius = spacing
            badge.layer.cornerCurve = .continuous
            badges.addArrangedSubview(badge)
        }
        badges.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badges)
        // The badge moves with the image as one tile. In particular, do
        // not let the hosting view's window safe area pin it during scroll.
        NSLayoutConstraint.activate([
            badges.leftAnchor.constraint(equalTo: leftAnchor, constant: spacing),
            badges.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -spacing)
        ])
        badges.isHidden = true

        // A fourth mark should never crowd RAW/stars/flag on narrow tiles.
        // Keep the key on the raster, opposite the selection checkmark.
        let key = UIImageView(image: UIImage(systemName: "key.fill", withConfiguration: symbol))
        key.tintColor = .white
        keyBadge.addArrangedSubview(key)
        keyBadge.isLayoutMarginsRelativeArrangement = true
        keyBadge.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 3, leading: 5, bottom: 3, trailing: 5)
        keyBadge.insetsLayoutMarginsFromSafeArea = false
        keyBadge.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        keyBadge.layer.cornerRadius = spacing
        keyBadge.layer.cornerCurve = .continuous
        keyBadge.isHidden = true
        keyBadge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keyBadge)
        NSLayoutConstraint.activate([
            keyBadge.leftAnchor.constraint(equalTo: leftAnchor, constant: spacing),
            keyBadge.topAnchor.constraint(equalTo: topAnchor, constant: spacing)
        ])
    }

    func bind(format: String?, rating: Int, flag: String, locked: Bool) {
        keyBadge.isHidden = !locked
        rawLabel.text = format
        rawBadge.isHidden = format == nil
        ratingBadge.isHidden = rating <= 0
        ratingLabel.text = rating > 0 ? String(rating) : nil
        flagBadge.isHidden = flag == "none"
        flagGlyph.image = flag == "none" ? nil : UIImage(systemName: flag == "pick" ? "flag.fill" : "flag.slash")
        badges.isHidden = format == nil && rating <= 0 && flag == "none"
        badgeLayoutWidth = nil
        layoutBadgeSpacing()
    }

    /// Small phone tiles can be only 72 pt wide. Give the actual glyphs
    /// priority over decorative padding without shrinking text or artwork.
    private func layoutBadgeSpacing() {
        guard bounds.width > 0, badgeLayoutWidth != bounds.width else { return }
        badgeLayoutWidth = bounds.width
        let chips = [rawBadge, ratingBadge, flagBadge].filter { !$0.isHidden }
        guard !chips.isEmpty else { return }
        let unit = EditorDesign.unit
        let ink = chips.reduce(CGFloat.zero) { total, chip in
            total + chip.arrangedSubviews.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width }
                + CGFloat(max(0, chip.arrangedSubviews.count - 1)) * chip.spacing
        }
        let available = bounds.width - 2 * unit - CGFloat(chips.count - 1) * badges.spacing - ink
        let inset = min(5, max(0, available / CGFloat(2 * chips.count)))
        let margins = NSDirectionalEdgeInsets(top: 3, leading: inset, bottom: 3, trailing: inset)
        for chip in chips where chip.directionalLayoutMargins != margins {
            chip.directionalLayoutMargins = margins
        }
    }

}
