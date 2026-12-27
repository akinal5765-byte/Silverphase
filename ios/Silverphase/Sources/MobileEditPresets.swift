import SwiftUI

extension MobileDocument {
    func presetRequest(for targets: Set<UUID>, source: MobilePhoto?) -> EditPresetRequest<UUID> {
        endParameterInteraction()
        return EditPresetRequest(targets: targets, source: source?.id)
    }
}

struct MobileEditPresets: View {
    let document: MobileDocument
    let request: EditPresetRequest<UUID>

    var body: some View {
        EditPresetPanel(store: document.editPresets, canCapture: request.source != nil, capture: {
            document.photos.first { $0.id == request.source }.map(MobileSettingsClip.capturePreset)
        }, targetCount: request.targets.count,
                        materials: { MobileSettingsClip.presetMaterials($0) }, undo: { document.undo() }) { preset in
            document.applyPreset(preset, to: request.targets)
        }
        // Photo Detail deliberately tints its monochrome chrome with .primary.
        // The preset panel owns a separate action tint so that cannot turn the
        // prominent Apply action into white text on a white background.
        .tint(MobileStyle.accent)
    }

}

struct EditPresetFilmCover: View {
    let stock: Stock

    var body: some View {
        let width: CGFloat = 92
        Group {
            if let url = stock.packagingArtworkURL {
                MobileMaterialArtwork(url: url)
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: width / EditorDesign.materialArtworkAspect)
        .background(MobileStyle.well)
        .clipShape(RoundedRectangle(cornerRadius: EditorDesign.artworkRadius, style: .continuous))
        .materialSourceBadge(for: stock)
        .accessibilityHidden(true)
    }
}
