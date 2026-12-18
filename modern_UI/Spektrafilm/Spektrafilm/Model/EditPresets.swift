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

struct EditPresetField: Identifiable {
    let id: String
    let section: String
}

extension Binding where Value == Set<String> {
    func clipboardItems<Item: RawRepresentable>(_ type: Item.Type) -> Binding<Set<Item>>
        where Item: Hashable, Item.RawValue == String {
        Binding<Set<Item>>(get: {
            Set(wrappedValue.compactMap(Item.init(rawValue:)))
        }, set: { items in
            wrappedValue = Set(items.map(\.rawValue))
        })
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

struct EditPresetPanel<SelectionContent: View>: View {
    let store: EditPresetStore
    let canCapture: Bool
    let capture: () -> [String: Data]?
    let targetCount: Int
    let fields: [EditPresetField]
    let undo: () -> Void
    let selectionContent: (Set<String>, Binding<Set<String>>) -> SelectionContent
    let apply: (EditPreset, Set<String>) -> EditPresetResult

    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var scopes: [UUID: Set<String>] = [:]
    @State private var managing = false
    @State private var scopeRow: UUID?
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
    private func fields(in row: EditPreset) -> [EditPresetField] {
        fields.filter { row.fields[$0.id] != nil }
    }

    private func includes(in row: EditPreset) -> Set<String> {
        scopes[row.id] ?? Set(fields(in: row).map(\.id))
    }

    private func scopeTitle(for row: EditPreset) -> String {
        guard let chosen = scopes[row.id], chosen.count != fields(in: row).count else {
            return T("All Edits", "全部项目", "全部項目")
        }
        return T("\(chosen.count) edits selected", "已选 \(chosen.count) 项", "已選 \(chosen.count) 項")
    }

    private var applyTitle: String {
        targetCount == 1 ? T("Apply to Photo", "应用到照片", "套用到照片")
            : T("Apply to \(targetCount) Photos", "应用到所选 \(targetCount) 张", "套用到已選的 \(targetCount) 張")
    }

    var body: some View {
#if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text(EditPresetCopy.title).font(.headline)
                Spacer()
                Button(T("Done", "完成", "完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            contents
        }
        .frame(width: 490, height: min(535, max(scopeRow == nil ? 340 : 470, 260 + CGFloat(store.presets.count) * 50))
            + (report == nil ? 0 : 24))
#else
        NavigationStack {
            contents
                .navigationTitle(EditPresetCopy.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(T("Done", "完成", "完成")) { dismiss() }
                    }
                }
        }
        .presentationCompactAdaptation(.sheet)
#endif
    }

    private var contents: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if !store.readable || visiblePresets.isEmpty {
                Text(emptyMessage)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(18)
            } else {
                List {
                    ForEach(visiblePresets) { row in
                        presetRow(row)
                        if scopeRow == row.id, !managing {
                            selectionContent(Set(fields(in: row).map(\.id)), Binding(get: {
                                includes(in: row)
                            }, set: { choices in
                                scopes[row.id] = choices
                                report = nil
                            }))
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }

            Divider()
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
                    scopes.removeValue(forKey: row.id)
                    if scopeRow == row.id { scopeRow = nil }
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
                        .accessibilityLabel(T("Clear Search", "清除搜索", "清除搜尋"))
                        .accessibilityIdentifier("presets.clear-search")
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))

            Button(managing ? T("Finish Managing", "完成管理", "完成管理") : T("Manage", "管理", "管理")) {
                managing.toggle()
            }
            .disabled(store.presets.isEmpty)
            .accessibilityIdentifier("presets.manage")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func presetRow(_ row: EditPreset) -> some View {
        HStack(spacing: 12) {
            Button { select(row) } label: {
                HStack(spacing: 10) {
                    Image(systemName: row.id == selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(row.id == selected ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.name).font(.body.weight(.medium)).lineLimit(2)
                        Text(summary(row)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(row.id == selected ? .isSelected : [])
            .accessibilityIdentifier("presets.row")

            if managing {
                Button(T("Rename…", "重命名…", "重新命名⋯")) {
                    renaming = row
                    name = row.name
                    naming = true
                }
                Button(T("Delete", "删除", "刪除"), role: .destructive) { deleting = row }
            } else {
                rowScope(row)
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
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
                applyButton.buttonStyle(.borderedProminent)
#endif
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var applyButton: some View {
        Button {
            guard let preset else { return }
            let chosen = includes(in: preset)
            guard !chosen.isEmpty else { return }
            report = apply(preset, chosen)
        } label: {
#if os(macOS)
            Text(applyTitle)
#else
            Text(applyTitle).foregroundStyle(.black)
#endif
        }
        .disabled((preset.map { includes(in: $0).isEmpty } ?? true) || targetCount == 0 || managing)
        .accessibilityIdentifier("presets.apply")
    }

    private func rowScope(_ row: EditPreset) -> some View {
        Button {
            select(row)
            scopeRow = scopeRow == row.id ? nil : row.id
        } label: {
            Image(systemName: scopeRow == row.id ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
#if os(macOS)
                .frame(width: 30, height: 30)
#else
                .frame(width: 44, height: 44)
#endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(T("Choose Edits to Apply", "选择要应用的编辑项", "選擇要套用的編輯項"))
        .accessibilityLabel(T("Choose Edits to Apply", "选择要应用的编辑项", "選擇要套用的編輯項"))
        .accessibilityValue(scopeTitle(for: row))
        .accessibilityIdentifier("presets.scope")
        .disabled(fields(in: row).isEmpty)
    }

    private func select(_ row: EditPreset) {
        selected = row.id
        report = nil
        searchFocused = false
    }

    private func summary(_ row: EditPreset) -> String {
        var seen = Set<String>()
        return fields(in: row).map(\.section).filter { seen.insert($0).inserted }.joined(separator: " · ")
    }
}
