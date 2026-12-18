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
                        fields: Self.fields, undo: { document.undo() }, selectionContent: { available, selected in
            let offered = Set(available.compactMap(MobileClipboardItem.init(rawValue:)))
            let items = selected.clipboardItems(MobileClipboardItem.self)
            return Group {
                HStack {
                    Spacer()
                    MobileClipboardSelectionActions(offered: offered, items: items)
                }
                MobileClipboardSelectionRows(offered: offered, items: items)
            }
            .tint(.primary)
        }) { preset, fields in
            document.applyPreset(preset, fields: fields, to: request.targets)
        }
        // Photo Detail deliberately tints its monochrome chrome with .primary.
        // The preset panel owns a separate action tint so that cannot turn the
        // prominent Apply action into white text on a white background.
        .tint(MobileStyle.accent)
    }

    private static var fields: [EditPresetField] {
        MobileClipboardGroup.pickerRoots.flatMap { root in
            root.pickerItems.filter(\.retainedByPreset).map { item in
                EditPresetField(id: item.rawValue, section: root.title)
            }
        }
    }
}
