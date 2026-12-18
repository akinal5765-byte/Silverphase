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
                        fields: Self.fields, undo: { document.undo() }) { preset, fields in
            document.applyPreset(preset, fields: fields, to: request.targets)
        }
    }

    private static var fields: [EditPresetField] {
        MobileClipboardGroup.pickerRoots.flatMap { root in
            root.pickerItems.filter(\.retainedByPreset).map { item in
                EditPresetField(id: item.rawValue, section: item.group.title, title: item.title)
            }
        }
    }
}
