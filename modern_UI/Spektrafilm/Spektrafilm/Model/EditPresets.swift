import SwiftUI

/// App-local, versioned clipboard values, not photo records or export recipes.
struct EditPreset: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var fields: [String: Data]
}

@MainActor @Observable
final class EditPresetStore {
    private struct Archive: Codable {
        var version = 1
        var presets: [EditPreset]
    }

    static let key = "edit-presets.v1"
    private let defaults: UserDefaults
    private(set) var presets: [EditPreset]
    private(set) var readable: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            let archive = try? JSONDecoder().decode(Archive.self, from: data)
            let valid = archive?.version == 1
            readable = valid
            presets = valid ? (archive?.presets ?? []) : []
        } else {
            presets = []
            readable = true
        }
    }

    @discardableResult func save(_ preset: EditPreset) -> Bool {
        var next = presets
        if let index = next.firstIndex(where: { $0.id == preset.id }) {
            next[index] = preset
        } else {
            next.insert(preset, at: 0)
        }
        return replace(with: next)
    }

    @discardableResult func remove(_ id: UUID) -> Bool {
        replace(with: presets.filter { $0.id != id })
    }

    private func replace(with next: [EditPreset]) -> Bool {
        guard readable, let data = try? JSONEncoder().encode(Archive(presets: next)) else { return false }
        defaults.set(data, forKey: Self.key)
        presets = next
        return true
    }
}

struct EditPresetMaterials {
    let film: Stock?
    let paper: Stock?

    init(filmID: String?, paperID: String?, catalog: StockCatalog = .shared) {
        let film = filmID.flatMap(catalog.stock)
        let paper = paperID.flatMap(catalog.stock)
        self.film = film?.isFilm == true ? film : nil
        self.paper = paper?.isPaper == true ? paper : nil
    }

    var subtitle: String {
        [film?.displayName, paper?.displayName].compactMap { $0 }.joined(separator: " · ")
    }
}

struct EditPresetRequest<Target: Hashable>: Identifiable {
    let id = UUID()
    let targets: Set<Target>
    let source: Target?
}

struct EditPresetResult {
    var changed = 0
    var skipped = 0
    var failed = 0

    @MainActor var title: String {
        if changed == 0 { return T("No photos changed", "没有照片发生变化", "沒有照片發生變化") }
        return T("Applied to \(changed) photos", "已应用到 \(changed) 张照片", "已套用到 \(changed) 張照片")
    }
    @MainActor var detail: String {
        var notes: [String] = []
        if skipped > 0 {
            notes.append(T("Incompatible settings skipped on \(skipped) photos", "已在 \(skipped) 张照片上跳过不兼容项目", "已在 \(skipped) 張照片略過不相容項目"))
        }
        if failed > 0 {
            notes.append(T("Could not save \(failed) photos", "\(failed) 张照片未能保存", "\(failed) 張照片未能儲存"))
        }
        return notes.joined(separator: " · ")
    }
}

@MainActor
enum EditPresetCopy {
    static var menu: String { T("Presets…", "预设…", "預設⋯") }
    static var title: String { T("Edit Presets", "编辑预设", "編輯預設") }
}

#if os(macOS)
enum EditPresetDesktopLayout {
    static let width: CGFloat = 490
    static let coverWidth: CGFloat = 96
    static let rowInset: CGFloat = 4
    static let visibleRowCount: CGFloat = 4
    // Allow for title/actions, the footer and dividers, independent of catalogue size.
    static let frameChrome: CGFloat = 168
    static var rowPitch: CGFloat { coverWidth / Theme.Metric.browserCoverAspectRatio + 2 * rowInset + 1 }

    static func height(visibleScreen: CGFloat, reporting: Bool) -> CGFloat {
        let standard = frameChrome + visibleRowCount * rowPitch + (reporting ? 44 : 0)
        return min(standard, visibleScreen * 0.85)
    }
}
#endif

struct EditPresetPanel: View {
    let store: EditPresetStore
    let canCapture: Bool
    let capture: () -> [String: Data]?
    let targetCount: Int
    let materials: (EditPreset) -> EditPresetMaterials
    let undo: () -> Void
    let apply: (EditPreset) -> EditPresetResult

    @Environment(\.dismiss) private var dismiss
#if os(iOS)
    @Environment(\.colorScheme) private var colorScheme
#endif
    @State private var selected: UUID?
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var managing = false
    @State private var name = ""
    @State private var naming = false
    @State private var capturedSource: [String: Data]?
    @State private var renaming: EditPreset?
    @State private var deleting: EditPreset?
    @State private var report: EditPresetResult?

    private var visiblePresets: [EditPreset] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return filter.isEmpty ? store.presets : store.presets.filter { $0.name.localizedStandardContains(filter) }
    }
    private var preset: EditPreset? { visiblePresets.first { $0.id == selected } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var applyTitle: String {
        targetCount == 1 ? T("Apply to Photo", "应用到照片", "套用到照片")
            : T("Apply to \(targetCount) Photos", "应用到所选 \(targetCount) 张", "套用到已選的 \(targetCount) 張")
    }

    // A single guide for the title/actions, row artwork, dividers and default button.
    private let inset: CGFloat = 18

    var body: some View {
#if os(macOS)
        let screen = NSApp.keyWindow?.sheetParent?.screen ?? NSApp.keyWindow?.screen ?? NSScreen.main
        contents
            .frame(width: EditPresetDesktopLayout.width,
                   height: EditPresetDesktopLayout.height(visibleScreen: screen?.visibleFrame.height ?? 720,
                                                          reporting: report != nil))
#else
        contents
            // The panel must be opaque on both the adapted sheet and the
            // regular popover; do not let the photograph behind it tint text.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(EditPresetMobileAppearance.panel(colorScheme))
            .presentationBackground(EditPresetMobileAppearance.panel(colorScheme))
            .presentationCompactAdaptation(.sheet)
            .presentationDetents([.medium, .large])
#endif
    }

    private var contents: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Text(EditPresetCopy.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
#if os(macOS)
                    doneButton.keyboardShortcut(.cancelAction)
#else
                    doneButton
#endif
                }
                controls
            }
            .padding(.horizontal, inset)
            .padding(.top, 14)
            .padding(.bottom, 12)
            Divider().padding(.horizontal, inset)
            if !store.readable || visiblePresets.isEmpty {
                Text(emptyMessage)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(inset)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visiblePresets) { row in
                            if row.id != visiblePresets.first?.id { Divider() }
                            presetRow(row)
                        }
                    }
                    .padding(.horizontal, inset)
                    .padding(.vertical, 4)
                }
            }

            Divider().padding(.horizontal, inset)
            footer
        }
        .alert(renaming == nil ? T("Name Preset", "为预设命名", "為預設命名") : T("Rename Preset", "重命名预设", "重新命名預設"),
               isPresented: $naming) {
            TextField(T("Preset name", "预设名称", "預設名稱"), text: $name)
            Button(T("Cancel", "取消", "取消"), role: .cancel) {}
            Button(T("Save", "保存", "儲存")) {
                if var row = renaming {
                    row.name = trimmedName
                    store.save(row)
                } else if let capturedSource, !capturedSource.isEmpty {
                    let row = EditPreset(name: trimmedName, fields: capturedSource)
                    if store.save(row) {
                        query = ""
                        select(row)
                    }
                }
            }
            .disabled(trimmedName.isEmpty || trimmedName.count > 100)
        }
        .confirmationDialog(T("Delete this preset?", "删除这个预设？", "刪除這個預設？"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { row in
            Button(T("Delete", "删除", "刪除"), role: .destructive) {
                if store.remove(row.id) {
                    if selected == row.id { selected = nil; report = nil }
                    if store.presets.isEmpty { managing = false }
                }
            }
        } message: { row in Text(row.name) }
    }

    private var emptyMessage: String {
        if !store.readable { return T("Stored presets could not be read.", "未能读取已保存的预设。", "無法讀取已儲存的預設。") }
        if !store.presets.isEmpty { return T("No matching presets", "没有匹配的预设", "沒有符合的預設") }
        return T("Save the reusable edits from a photo to apply them again later.", "保存一张照片上的可复用编辑，之后就能应用到其他照片。", "儲存照片上可重複使用的編輯，之後就能套用到其他照片。")
    }

    private var doneButton: some View {
        secondaryAction(identifier: "presets.done", title: T("Done", "完成", "完成")) { dismiss() }
    }

    private func secondaryAction(identifier: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(1).minimumScaleFactor(0.75)
        }
#if os(macOS)
        .buttonStyle(.surface)
#else
        .buttonStyle(EditPresetMobileButtonStyle())
#endif
        .accessibilityIdentifier(identifier)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                guard let edits = capture(), !edits.isEmpty else { return }
                capturedSource = edits
                renaming = nil
                name = ""
                naming = true
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.medium))
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!canCapture || !store.readable)
            .help(T("New from Current Photo…", "从当前照片新建…", "從目前照片新增⋯"))
            .accessibilityLabel(T("New from Current Photo…", "从当前照片新建…", "從目前照片新增⋯"))
            .accessibilityIdentifier("presets.new")

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(T("Search Presets", "搜索预设", "搜尋預設"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }
                    .accessibilityIdentifier("presets.search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(T("Clear Search", "清除搜索", "清除搜尋"))
                        .accessibilityIdentifier("presets.clear-search")
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
#if os(macOS)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
#else
            .background(EditPresetMobileAppearance.surface(colorScheme), in: RoundedRectangle(cornerRadius: 8))
#endif

            secondaryAction(identifier: "presets.manage", title: managing
                ? T("Finish Managing", "完成管理", "完成管理") : T("Manage", "管理", "管理")) {
                managing.toggle()
            }
            .disabled(store.presets.isEmpty)
        }
    }

    private func presetRow(_ row: EditPreset) -> some View {
        let pair = materials(row)
        let isSelected = row.id == selected
        return HStack(spacing: 10) {
#if os(macOS)
            // Match the clipboard sheet's actual control, including its pointer target.
            // A click selects this preset; it never toggles several presets on.
            CheckBox(isOn: Binding(get: { isSelected }, set: { _ in select(row) }))
                .accessibilityLabel([row.name, pair.subtitle, pair.film?.isFotufilm == true ? "Fotufilm" : ""]
                    .filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityIdentifier("presets.row")
#endif
            Button { select(row) } label: {
                HStack(spacing: 10) {
#if !os(macOS)
                    MobileClipboardCheckmark(state: isSelected ? .checked : .empty)
                        .frame(width: 28, height: 44)
#endif
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.name).font(.body.weight(.medium)).lineLimit(2)
                        if !pair.subtitle.isEmpty {
                            Text(pair.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 6)
                    if let film = pair.film, !managing {
                        EditPresetFilmCover(stock: film)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
#if os(macOS)
            .accessibilityHidden(true) // Expose the adjacent native-size checkbox only.
#else
            .accessibilityValue(pair.film?.isFotufilm == true ? "Fotufilm" : "")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("presets.row")
#endif

            if managing {
                Button(T("Rename…", "重命名…", "重新命名⋯")) {
                    renaming = row
                    name = row.name
                    naming = true
                }
                Button(T("Delete", "删除", "刪除"), role: .destructive) { deleting = row }
            }
        }
        .buttonStyle(.borderless)
#if os(macOS)
        .padding(.vertical, EditPresetDesktopLayout.rowInset)
#else
        .padding(.vertical, 4)
#endif
    }

    private var footer: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let report {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(report.title).font(.callout.weight(.semibold))
                        if !report.detail.isEmpty { Text(report.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if report.changed > 0 {
                        Button(T("Undo Application", "撤销本次应用", "復原此套用")) {
                            undo()
                            self.report = nil
                        }.accessibilityIdentifier("presets.undo")
                    }
                }
            }
            HStack {
                Spacer(minLength: 0)
#if os(macOS)
                applyButton
                    .buttonStyle(.primarySurface)
                    .keyboardShortcut(.defaultAction)
#else
                applyButton.buttonStyle(EditPresetMobileButtonStyle(prominent: true))
#endif
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 12)
    }

    private var applyButton: some View {
        Button {
            guard let preset, !preset.fields.isEmpty else { return }
            report = apply(preset)
        } label: {
#if os(macOS)
            Text(applyTitle)
#else
            Text(applyTitle).lineLimit(1).minimumScaleFactor(0.75)
#endif
        }
        .disabled(preset?.fields.isEmpty != false || targetCount == 0 || managing)
        .accessibilityIdentifier("presets.apply")
    }

    private func select(_ row: EditPreset) {
        selected = row.id
        report = nil
        searchFocused = false
    }
}

#if os(iOS)
/// Opaque surfaces for this panel only; the rest of the camera and editor
/// can keep their own system/material chrome.
private enum EditPresetMobileAppearance {
    static func panel(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? MobileStyle.canvas : Color(uiColor: .systemBackground)
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        Color(.sRGB, white: Double(scheme == .dark ? 0x32 : 0xE9) / 255, opacity: 1)
    }

    static func disabledText(_ scheme: ColorScheme) -> Color {
        Color(.sRGB, white: Double(scheme == .dark ? 0xB8 : 0x65) / 255, opacity: 1)
    }
}

private struct EditPresetMobileButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let activePrimary = prominent && isEnabled
        let fill = activePrimary ? MobileStyle.accent : EditPresetMobileAppearance.surface(colorScheme)
        // Use real foreground/background colors, not tint-derived glass or a
        // system disabled opacity that can erase otherwise legible labels.
        let ink: Color = isEnabled ? (activePrimary ? .black : .primary)
                                   : EditPresetMobileAppearance.disabledText(colorScheme)
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(fill, in: Capsule())
            .overlay {
                Capsule().fill(Color.black.opacity(configuration.isPressed && isEnabled ? 0.12 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
    }
}
#endif
