import SwiftUI

/// Select at copy time; paste always applies the last confirmed clipboard.
struct CopySettingsDialog: View {
    @Bindable var session: Session
    let request: SettingsCopyRequest
    @State private var items: Set<ClipboardItem>
    @Environment(\.dismiss) private var dismiss

    init(session: Session, request: SettingsCopyRequest) {
        self.session = session
        self.request = request
        _items = State(initialValue: request.items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metric.space20) {
            VStack(alignment: .leading, spacing: Theme.Metric.space4) {
                Text(T("Copy Settings", "复制设置", "複製設定"))
                    .font(Theme.Font.railTitle).foregroundStyle(Theme.Ink.primary)
                Text(T("Copy the following settings from \(request.sourceName).",
                       "从 \(request.sourceName) 复制以下设置。", "從 \(request.sourceName) 複製以下設定。")).font(Theme.Font.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ClipboardSelectionGrid(offered: request.offered, items: $items)
            Rectangle().fill(Theme.ruleSoft).frame(height: Theme.Metric.rule)
            HStack(spacing: Theme.Metric.space12) {
                Text(T("\(items.count) selected", "已选 \(items.count) 项", "已選 \(items.count) 項"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.Ink.tertiary)
                Spacer()
                Button(T("Cancel", "取消", "取消")) { dismiss() }
                    .buttonStyle(.surface)
                    .keyboardShortcut(.cancelAction)
                Button(L(.clipCopy)) {
                    session.confirmCopySettings(requestID: request.id, items: items)
                }
                .buttonStyle(.primarySurface)
                .keyboardShortcut(.defaultAction)
                .disabled(items.isEmpty || session.batchExporting)
            }
        }
        .padding(Theme.Metric.space20)
        .frame(width: Theme.Metric.copySettingsDialogWidth)
    }
}

/// The clipboard and named presets edit exactly the same selection surface.
struct ClipboardSelectionGrid: View {
    let offered: Set<ClipboardItem>
    @Binding var items: Set<ClipboardItem>
    @State private var expanded: ClipboardGroup?
    @State private var expandedSubgroup: ClipboardGroup?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metric.space12) {
            HStack(spacing: Theme.Metric.space12) {
                Text(T("Select Settings", "选择设置", "選擇設定"))
                    .font(Theme.Font.modernSectionTitle).foregroundStyle(Theme.Ink.primary)
                Spacer()
                Button(T("Select All", "全选", "全選")) { items = offered }
                    .buttonStyle(.plain).font(Theme.Font.label).foregroundStyle(Theme.accent)
                Rectangle().fill(Theme.ruleSoft)
                    .frame(width: Theme.Metric.rule, height: Theme.Metric.gridControl)
                Button(T("Clear", "清除", "清除")) { items.removeAll() }
                    .buttonStyle(.plain).font(Theme.Font.label).foregroundStyle(Theme.Ink.secondary)
            }
            Rectangle().fill(Theme.ruleSoft).frame(height: Theme.Metric.rule)
            HStack(alignment: .top, spacing: Theme.Metric.space20) {
                let groups = ClipboardGroup.topLevel.filter { !offered.isDisjoint(with: $0.selectionItems) }
                groupColumn(groups.indices.filter { $0.isMultiple(of: 2) }.map { groups[$0] })
                groupColumn(groups.indices.filter { !$0.isMultiple(of: 2) }.map { groups[$0] })
            }
        }
    }

    private func groupColumn(_ groups: [ClipboardGroup]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Metric.space8) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: Theme.Metric.space4) {
                    let children = group.items.filter(offered.contains)
                    let subgroups = group.presentedSubgroups.filter { !offered.isDisjoint(with: $0.selectionItems) }
                    option(group,
                           members: Set(group.selectionItems).intersection(offered),
                           canExpand: children.count + subgroups.count > 1,
                           isExpanded: expanded == group) {
                        expanded = expanded == group ? nil : group
                    }
                    if expanded == group {
                        let rowCount = children.count + subgroups.count +
                            (subgroups.first { $0 == expandedSubgroup }?.items.filter(offered.contains).count ?? 0)
                        ScrollView {
                            VStack(alignment: .leading, spacing: Theme.Metric.space4) {
                                ForEach(children) { item in itemRow(item) }
                                ForEach(subgroups) { subgroup in subgroupRows(subgroup) }
                            }
                            .padding(.leading, Theme.Metric.space8)
                        }
                        .frame(height: min(CGFloat(rowCount) *
                            (Theme.Metric.rowHeight + Theme.Metric.space8), 220))
                        .accessibilityLabel(group.title)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func subgroupRows(_ subgroup: ClipboardGroup) -> some View {
        let children = subgroup.items.filter(offered.contains)
        return VStack(alignment: .leading, spacing: Theme.Metric.space4) {
            option(subgroup, members: Set(children), canExpand: children.count > 1,
                   isExpanded: expandedSubgroup == subgroup, isSubgroup: true) {
                expandedSubgroup = expandedSubgroup == subgroup ? nil : subgroup
            }
            if expandedSubgroup == subgroup {
                VStack(alignment: .leading, spacing: Theme.Metric.space4) {
                    ForEach(children) { item in itemRow(item) }
                }
                .padding(.leading, Theme.Metric.space8)
            }
        }
    }

    private func option(_ group: ClipboardGroup, members: Set<ClipboardItem>, canExpand: Bool,
                        isExpanded: Bool, isSubgroup: Bool = false,
                        toggleExpansion: @escaping () -> Void) -> some View {
        let checked = members.isSubset(of: items)
        let mixed = !checked && !members.isDisjoint(with: items)
        return HStack(spacing: isSubgroup ? Theme.Metric.space8 : Theme.Metric.space4) {
            CheckBox(isOn: Binding(get: { checked }, set: { on in
                if on { items.formUnion(members) } else { items.subtract(members) }
            }), isMixed: mixed)
            .accessibilityLabel(group.title)
            Button {
                if checked { items.subtract(members) } else { items.formUnion(members) }
            } label: {
                Text(group.title).font(Theme.Font.label).foregroundStyle(Theme.Ink.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            if canExpand {
                Button(action: toggleExpansion) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(Theme.Font.caption)
                        .frame(width: Theme.Metric.gridControl, height: Theme.Metric.gridControl)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.Ink.secondary)
                .accessibilityLabel(Text(T("Options for \(group.title)", "\(group.title)的细项", "\(group.title)的細項")))
            }
        }
        .frame(height: Theme.Metric.rowHeight)
        .help(group.help)
    }

    private func itemRow(_ item: ClipboardItem) -> some View {
        let checked = items.contains(item)
        return HStack(spacing: Theme.Metric.space8) {
            CheckBox(isOn: Binding(get: { checked }, set: { on in
                if on { items.insert(item) } else { items.remove(item) }
            }))
            .accessibilityLabel(item.title)
            Button {
                if checked { items.remove(item) } else { items.insert(item) }
            } label: {
                Text(item.title)
                    .font(Theme.Font.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .frame(minHeight: Theme.Metric.rowHeight)
    }
}
