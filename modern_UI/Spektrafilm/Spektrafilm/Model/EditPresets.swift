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
    let title: String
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
    static var menu: String { T("Edit Presets…", "编辑预设…", "編輯預設⋯") }
    static var title: String { T("Edit Presets", "编辑预设", "編輯預設") }
}

struct EditPresetPanel: View {
    let store: EditPresetStore
    let canCapture: Bool
    let capture: () -> [String: Data]?
    let targetCount: Int
    let fields: [EditPresetField]
    let undo: () -> Void
    let apply: (EditPreset, Set<String>) -> EditPresetResult
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var subsets = false
    @State private var includes: Set<String> = []
    @State private var name = ""
    @State private var naming = false
    @State private var capturedSource: [String: Data]?
    @State private var renaming: EditPreset?
    @State private var deleting: EditPreset?
    @State private var report: EditPresetResult?

    private var preset: EditPreset? { store.presets.first { $0.id == selected } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var selectedFields: [EditPresetField] {
        guard let preset else { return [] }
        return fields.filter { preset.fields[$0.id] != nil }
    }

    private var sections: [String] {
        var seen = Set<String>()
        return selectedFields.map(\.section).filter { seen.insert($0).inserted }
    }

    var body: some View {
#if os(macOS)
        VStack(spacing: 12) {
            HStack {
                Text(EditPresetCopy.title).font(.headline)
                Spacer()
                Button(T("Done", "完成", "完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }.padding([.top, .horizontal], 18)
            contents
        }
        .frame(width: 480, height: 520)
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
        List {
            Section {
                Button {
                    guard let fields = capture(), !fields.isEmpty else { return }
                    capturedSource = fields
                    renaming = nil
                    name = ""
                    naming = true
                } label: {
                    Label(T("New from Current Photo…", "从当前照片新建…", "從目前照片新增⋯"), systemImage: "plus")
                }
                .disabled(!canCapture || !store.readable)
                .accessibilityIdentifier("presets.new")
                if !store.readable {
                    Text(T("Stored presets could not be read.", "未能读取已保存的预设。", "無法讀取已儲存的預設。"))
                } else if store.presets.isEmpty {
                    Text(T("Save the reusable edits from a photo to apply them again later.", "保存一张照片上的可复用编辑，之后就能应用到其他照片。", "儲存照片上可重複使用的編輯，之後就能套用到其他照片。"))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(store.presets) { row in
                HStack(alignment: .center) {
                    Button {
                        selected = row.id
                        subsets = false
                        includes = Set(row.fields.keys)
                        report = nil
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: row.id == selected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(row.id == selected ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.name).lineLimit(2)
                                Text(summary(row)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(row.id == selected ? .isSelected : [])
                    .accessibilityIdentifier("presets.row")
                    Menu {
                        Button(T("Rename…", "重命名…", "重新命名⋯")) {
                            renaming = row
                            name = row.name
                            naming = true
                        }
                        Button(T("Delete", "删除", "刪除"), role: .destructive) { deleting = row }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(T("Preset actions", "预设操作", "預設動作"))
                }
                .padding(.vertical, 3)
            }
            if preset != nil {
                Section {
                    DisclosureGroup(isExpanded: $subsets) {
                        HStack {
                            Button(T("Select All", "全选", "全選")) { includes = Set(selectedFields.map(\.id)) }
                            Spacer()
                            Button(T("Clear Selection", "清除选择", "清除選取")) { includes = [] }
                        }.buttonStyle(.borderless)
                        ForEach(sections, id: \.self) { group in
                            let members = selectedFields.filter { $0.section == group }
                            DisclosureGroup(group) {
                                ForEach(members) { field in
                                    Toggle(field.title, isOn: Binding(get: { includes.contains(field.id) }, set: { enabled in
                                        if enabled { includes.insert(field.id) } else { includes.remove(field.id) }
                                    }))
                                    .accessibilityIdentifier("presets.field." + field.id)
                                }
                            }
                        }
                    } label: {
                        Text(T("Choose Edits to Apply", "选择要应用的编辑项", "選擇要套用的編輯項"))
                    }
                    .accessibilityIdentifier("presets.subset")
                }
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if let report {
                    Text(report.title).font(.callout.weight(.semibold))
                    if !report.detail.isEmpty {
                        Text(report.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    if report.changed > 0 {
                        Button(T("Undo Application", "撤销本次应用", "復原此套用")) {
                            undo()
                            self.report = nil
                        }.accessibilityIdentifier("presets.undo")
                    }
                }
                Button {
                    guard let preset else { return }
                    report = apply(preset, includes)
                } label: {
                    Text(targetCount == 1 ? T("Apply to Photo", "应用到照片", "套用到照片")
                         : T("Apply to \(targetCount) Photos", "应用到所选 \(targetCount) 张", "套用到已選的 \(targetCount) 張"))
#if os(iOS)
                    .foregroundStyle(.black)
#endif
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(preset == nil || includes.isEmpty || targetCount == 0)
                .accessibilityIdentifier("presets.apply")
            }
            .padding(12)
            .background(.regularMaterial)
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
                        selected = row.id
                        includes = Set(row.fields.keys)
                        subsets = false
                        report = nil
                    }
                }
            }
            .disabled(trimmedName.isEmpty || trimmedName.count > 100)
        }
        .confirmationDialog(T("Delete this preset?", "删除这个预设？", "刪除這個預設？"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { row in
            Button(T("Delete", "删除", "刪除"), role: .destructive) {
                if store.remove(row.id), selected == row.id { selected = nil; report = nil }
            }
        } message: { row in Text(row.name) }
    }

    private func summary(_ row: EditPreset) -> String {
        let matched = fields.filter { row.fields[$0.id] != nil }
        let materials = matched.filter { ["filmStock", "paper", "paperStock", "method"].contains($0.id) }
        let other = matched.filter { !["filmStock", "paper", "paperStock", "method"].contains($0.id) }.map(\.section)
        var seen = Set<String>()
        return (materials.map(\.title) + other).filter { seen.insert($0).inserted }.joined(separator: " · ")
    }
}
