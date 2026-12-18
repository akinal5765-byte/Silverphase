import SwiftUI

struct MobileFilmstrip: View {
    @Bindable var document: MobileDocument
    let photos: [MobilePhoto]
    var allowsSelection = true
    @Binding var minimumRating: Int
    @Binding var flagFilter: String
    @State private var deleting: UUID?
    @State private var presetRequest: EditPresetRequest<UUID>?
    @State private var copyRequest: MobileSettingsCopyRequest?

    private var isSelectingPhotos: Bool { allowsSelection && document.isSelectingPhotos }

    var body: some View {
        VStack(spacing: EditorDesign.browserGap) {
            Group {
                if isSelectingPhotos { selectionToolbar }
                else { photoToolbar }
            }
            .padding(.leading, 12).padding(.trailing, 4).frame(height: 44)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(photos) { photo in
                        Button {
                            if isSelectingPhotos { document.togglePhotoSelection(photo.id) }
                            else { document.select(photo.id) }
                        } label: {
                            BrowserCard(title: nil,
                                        subtitle: (photo.rating > 0 ? String(repeating: "★", count: photo.rating) : T("Unrated", "未评分", "未評分")) + (photo.flag == "pick" ? T(" · Pick", " · 保留", " · 保留") : photo.flag == "reject" ? T(" · Reject", " · 淘汰", " · 淘汰") : ""),
                                        width: 80, selected: photo.id == document.selection, kind: .photo) {
                                FilmstripThumbnail(url: document.url(for: photo))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.15))
                            }
                            .overlay(alignment: .topTrailing) {
                                if isSelectingPhotos {
                                    Image(systemName: document.selectedPhotoIDs.contains(photo.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 21, weight: .semibold))
                                        .foregroundStyle(document.selectedPhotoIDs.contains(photo.id) ? MobileStyle.accent : .white)
                                        .background(.black.opacity(0.65), in: Circle())
                                        .padding(5)
                                }
                            }
                        }
                        .buttonStyle(.plain).accessibilityLabel(photo.name)
                        .accessibilityIdentifier("filmstrip.photo." + photo.name)
                        .accessibilityValue(isSelectingPhotos ? (document.selectedPhotoIDs.contains(photo.id) ? T("Selected", "已选择", "已選擇") : T("Not selected", "未选择", "未選擇")) : (photo.id == document.selection ? T("Previewing", "正在预览", "正在預覽") : ""))
                        .contextMenu {
                            if isSelectingPhotos {
                                Button(T("Paste to \(document.selectedPhotoIDs.count) selected", "粘贴到所选 \(document.selectedPhotoIDs.count) 张", "貼到所選 \(document.selectedPhotoIDs.count) 張"), systemImage: "doc.on.clipboard") { document.pasteSettings() }
                                    .disabled(document.settingsClipboard == nil || document.selectedPhotoIDs.isEmpty)
                                Button(EditPresetCopy.menu, systemImage: "slider.horizontal.3") { openPresetsForSelection() }
                                    .disabled(document.selectedPhotoIDs.isEmpty)
                                Button(T("Deselect", "取消选择", "取消選擇"), systemImage: "xmark") { document.endPhotoSelection() }
                            } else {
                                if allowsSelection {
                                    Button(T("Select multiple", "选择多张", "選擇多張"), systemImage: "checkmark.circle") { document.beginPhotoSelection(photo.id) }
                                }
                                Menu(T("Rating", "评分", "評分"), systemImage: "star") {
                                    ForEach(0...5, id: \.self) { rating in Button(rating == 0 ? T("Clear rating", "清除评分", "清除評分") : T("\(rating) stars", "\(rating) 星", "\(rating) 星")) { document.mark(photo.id, rating: rating) } }
                                }
                                Button(T("Pick", "保留", "保留"), systemImage: "flag.fill") { document.mark(photo.id, flag: "pick") }
                                Button(T("Reject", "淘汰", "淘汰"), systemImage: "flag.slash") { document.mark(photo.id, flag: "reject") }
                                Button(T("Clear flag", "清除旗标", "清除旗標")) { document.mark(photo.id, flag: "none") }
                                Divider()
                                Button(T("Copy Parameters", "复制参数", "複製參數"), systemImage: "doc.on.doc") { requestCopy(photo) }
                                Button(T("Paste Parameters", "粘贴参数", "貼上參數"), systemImage: "doc.on.clipboard") { document.pasteSettings(to: [photo.id]) }
                                    .disabled(document.settingsClipboard == nil)
                                Button(EditPresetCopy.menu, systemImage: "slider.horizontal.3") {
                                    presetRequest = document.presetRequest(for: [photo.id], source: photo)
                                }
                                Button {
                                    document.setPhotoProtection(!photo.isProtectedFromDeletion, for: [photo.id])
                                } label: {
                                    Label { Text(photo.isProtectedFromDeletion ? T("Unlock Photo", "解锁照片", "解鎖相片") : T("Lock Photo", "锁定照片", "鎖定相片")) } icon: {
                                        Image(uiImage: MobileLibraryMarkBadges.protectionActionIcon)
                                    }
                                }
                                Button(T("Remove from Library", "从图库删除", "從圖庫刪除"), systemImage: "trash", role: .destructive) { deleting = photo.id }
                                    .disabled(photo.isProtectedFromDeletion)
                            }
                        }
                    }
                    if photos.isEmpty { Text(T("No photos match these filters", "没有符合筛选条件的照片", "沒有符合篩選條件的照片")).font(EditorDesign.label).foregroundStyle(.secondary).padding() }
                }.padding(.horizontal, EditorDesign.cardInset)
            }.frame(height: EditorDesign.cardHeight).clipped()
        }
        .padding(.vertical, EditorDesign.cardInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: photos.map(\.id)) { _, ids in
            if allowsSelection { document.restrictPhotoSelection(to: ids) }
        }
        .alert(T("Remove from Library?", "从图库删除照片？", "從圖庫刪除照片？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { id in
            Button(T("Cancel", "取消", "取消"), role: .cancel) { deleting = nil }
            Button(T("Delete", "删除", "刪除"), role: .destructive) { document.remove(id); deleting = nil }
        } message: { _ in
            Text(T("This deletes the in-app originals and edit records. It cannot be undone; Photos and the sources you imported from are not affected.", "将删除应用内原文件和编辑记录。此操作无法撤销，系统相册和导入来源不受影响。", "將刪除應用內原檔案和編輯記錄。此操作無法還原，系統相簿和導入來源不受影響。"))
        }
        .popover(item: $presetRequest) { MobileEditPresets(document: document, request: $0).frame(idealWidth: 460, idealHeight: 520) }
        .sheet(item: $copyRequest) { request in MobileCopySettingsSheet(document: document, request: request) }
    }

    private func openPresetsForSelection() {
        let ids = document.selectedPhotoIDs
        let source = ids.count == 1 ? photos.first(where: { ids.contains($0.id) }) : nil
        presetRequest = document.presetRequest(for: ids, source: source)
    }

    private func requestCopy(_ photo: MobilePhoto) {
        document.endParameterInteraction()
        // Capture now. Cancel leaves the previous clipboard untouched.
        copyRequest = MobileSettingsCopyRequest(source: photo, items: document.copyItems)
    }

    private var photoToolbar: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(document.current?.name ?? T("Photo", "照片", "照片")).font(EditorDesign.caption).lineLimit(1).truncationMode(.middle)
                if let summary = document.current?.exifSummary, !summary.isEmpty {
                    Text(summary).font(EditorDesign.instrument).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button(T("All ratings", "全部星级", "全部星級")) { minimumRating = 0 }
                ForEach(1...5, id: \.self) { rating in Button(T("At least \(rating) stars", "至少 \(rating) 星", "至少 \(rating) 星")) { minimumRating = rating } }
            } label: {
                ToolbarGlyph(symbol: "star.fill", size: EditorDesign.filmstripGlyphSize)
                    .foregroundStyle(minimumRating > 0 ? MobileStyle.accent : .white.opacity(0.75))
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .bottomTrailing) {
                        if minimumRating > 0 {
                            Text("\(minimumRating)").font(EditorDesign.badge)
                                .foregroundStyle(MobileStyle.accent)
                                .padding(.trailing, 5).padding(.bottom, 3)
                        }
                    }
            }.accessibilityLabel(T("Filter by rating", "按星级筛选", "按星級篩選"))
                .accessibilityValue(minimumRating == 0 ? T("All ratings", "全部星级", "全部星級") : T("At least \(minimumRating) stars", "至少 \(minimumRating) 星", "至少 \(minimumRating) 星"))
                .accessibilityIdentifier("filmstrip.rating-filter")
            Menu {
                Button(T("All flags", "全部旗标", "全部旗標")) { flagFilter = "all" }
                Button(T("Unflagged", "无旗标", "無旗標")) { flagFilter = "none" }
                Button(T("Pick", "保留", "保留")) { flagFilter = "pick" }
                Button(T("Reject", "淘汰", "淘汰")) { flagFilter = "reject" }
            } label: {
                ToolbarGlyph(symbol: flagFilter == "pick" ? "flag.fill" : flagFilter == "reject" ? "flag.slash.fill" : "flag", size: EditorDesign.filmstripGlyphSize)
                    .foregroundStyle(flagFilter != "all" ? MobileStyle.accent : .white.opacity(0.75))
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .bottomTrailing) {
                        if flagFilter == "none" {
                            Text(T("None", "无", "無")).font(EditorDesign.badge).foregroundStyle(MobileStyle.accent)
                                .padding(.trailing, 3).padding(.bottom, 3)
                        }
                    }
            }.accessibilityLabel(T("Filter by flag", "按旗标筛选", "按旗標篩選"))
                .accessibilityValue(flagFilter == "all" ? T("All flags", "全部旗标", "全部旗標") : flagFilter == "pick" ? T("Pick", "保留", "保留") : flagFilter == "reject" ? T("Reject", "淘汰", "淘汰") : T("Unflagged", "无旗标", "無旗標"))
                .accessibilityIdentifier("filmstrip.flag-filter")
            ChromeButton(title: T("Copy Parameters", "复制参数", "複製參數"), symbol: "doc.on.doc", enabled: document.current != nil, glyphSize: EditorDesign.filmstripGlyphSize) {
                if let photo = document.current { requestCopy(photo) }
            }.accessibilityIdentifier("clipboard.copy")
            ChromeButton(title: T("Paste Parameters", "粘贴参数", "貼上參數"), symbol: "doc.on.clipboard", enabled: document.settingsClipboard != nil && document.current != nil, glyphSize: EditorDesign.filmstripGlyphSize) {
                if let id = document.selection { document.pasteSettings(to: [id]) }
            }.accessibilityIdentifier("clipboard.paste")
            ChromeButton(title: EditPresetCopy.menu, symbol: "slider.horizontal.3", enabled: document.current != nil, glyphSize: EditorDesign.filmstripGlyphSize) {
                if let photo = document.current { presetRequest = document.presetRequest(for: [photo.id], source: photo) }
            }.accessibilityIdentifier("presets.open")
            if allowsSelection {
                ChromeButton(title: T("Select photos", "选择多张照片", "選擇多張照片"), symbol: "checkmark.circle", enabled: !photos.isEmpty, glyphSize: EditorDesign.filmstripGlyphSize) {
                    document.beginPhotoSelection()
                }.accessibilityIdentifier("filmstrip.select")
            }
        }
    }

    private var selectionToolbar: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(T("\(document.selectedPhotoIDs.count) selected", "已选 \(document.selectedPhotoIDs.count) 张", "已選 \(document.selectedPhotoIDs.count) 張")).font(EditorDesign.label)
                if let clip = document.settingsClipboard {
                    Text(clip.summary).font(EditorDesign.instrument).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine).accessibilityIdentifier("filmstrip.selection-count")
            Button(document.selectedPhotoIDs.count == photos.count && !photos.isEmpty ? T("Clear", "清除", "清除") : T("Select all", "全选", "全選")) {
                if document.selectedPhotoIDs.count == photos.count { document.clearPhotoSelection() }
                else { document.selectAllPhotos(photos.map(\.id)) }
            }.font(EditorDesign.label).frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("filmstrip.select-all")
            Button(T("Paste to \(document.selectedPhotoIDs.count)", "粘贴到 \(document.selectedPhotoIDs.count) 张", "貼到 \(document.selectedPhotoIDs.count) 張")) { document.pasteSettings() }
                .font(EditorDesign.label).frame(minHeight: 44)
                .disabled(document.settingsClipboard == nil || document.selectedPhotoIDs.isEmpty)
                .accessibilityIdentifier("clipboard.paste-selected")
            ChromeButton(title: EditPresetCopy.menu, symbol: "slider.horizontal.3", enabled: !document.selectedPhotoIDs.isEmpty, glyphSize: EditorDesign.filmstripGlyphSize) {
                openPresetsForSelection()
            }.accessibilityIdentifier("presets.open-selected")
            Button(T("Done", "完成", "完成")) { document.endPhotoSelection() }
                .font(EditorDesign.label).frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("filmstrip.done")
        }
    }
}

struct MobileCopySettingsSheet: View {
    @Bindable var document: MobileDocument
    let request: MobileSettingsCopyRequest
    let applyIDs: Set<UUID>?
    @State private var items: Set<MobileClipboardItem>
    @Environment(\.dismiss) private var dismiss

    init(document: MobileDocument, request: MobileSettingsCopyRequest, applyIDs: Set<UUID>? = nil) {
        self.document = document; self.request = request; self.applyIDs = applyIDs
        _items = State(initialValue: request.items.intersection(request.offered))
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    overview
                }
                Section {
                    MobileClipboardSelectionRows(offered: request.offered, items: $items)
                }
            }
            .listSectionSpacing(.compact)
            .mobilePageBackground()
            .navigationTitle(applyIDs == nil ? T("Copy Edits", "复制编辑项", "複製編輯項") : T("Apply Edits to Batch", "批量应用编辑项", "批量應用編輯項")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(T("Cancel", "取消", "取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(applyIDs == nil ? T("Copy", "复制", "複製") : T("Apply", "应用", "應用")) {
                        document.copySettings(request, items: items)
                        if let applyIDs { document.pasteSettings(to: applyIDs) }
                        dismiss()
                    }
                        .disabled(items.isEmpty || document.isInteractionLocked)
                        .accessibilityIdentifier("clipboard.confirm-copy")
                }
            }
        }.tint(.primary).presentationDetents([.large]).presentationBackground(MobileStyle.canvas).preferredColorScheme(.dark)
    }

    private let copyRowInsets = EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16)

    private var overview: some View {
        HStack(alignment: .top, spacing: 8) {
            sourceName.frame(maxWidth: .infinity, alignment: .leading)
            MobileClipboardSelectionActions(offered: request.offered, items: $items).layoutPriority(1)
        }
        .listRowInsets(copyRowInsets)
    }

    private var sourceName: some View {
        VStack(alignment: .leading, spacing: 0) {
            filename.frame(minHeight: 44)
            if let applyIDs {
                Text(T("\(applyIDs.count) photos selected", "已选 \(applyIDs.count) 张照片", "已選 \(applyIDs.count) 張照片"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHint(applyIDs.map {
            T("Applies the selected edits from \(request.source.name) to \($0.count) photos in this batch.", "从 \(request.source.name) 应用所选编辑项到本批 \($0.count) 张照片。", "從 \(request.source.name) 應用所選編輯項到本批 \($0.count) 張照片。")
        } ?? T("Copies the selected parameters from \(request.source.name). Pasting changes only those settings.", "从 \(request.source.name) 复制所选参数。粘贴时只改动这些设置。", "從 \(request.source.name) 複製所選參數。貼上時只會更改這些設定。"))
    }

    private var filename: some View {
        let name = request.source.name
        // Truncate the stem only. Long RAW filenames must not lose their suffix.
        let dot = name.lastIndex(of: ".")
        let suffix = dot.map { String(name[$0...]) } ?? ""
        let keepsSuffix = dot != name.startIndex && (2...12).contains(suffix.count)
        let stem = keepsSuffix ? String(name[..<(dot ?? name.endIndex)]) : name
        return HStack(spacing: 0) {
            Text(stem)
                .lineLimit(1)
                .truncationMode(.tail)
            if keepsSuffix {
                Text(suffix).lineLimit(1).fixedSize().layoutPriority(1)
            }
        }
        .font(.subheadline.weight(.medium))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityIdentifier("clipboard.source-name")
    }
}

/// Shared by the transient copy sheet and the in-place preset scope list.
struct MobileClipboardSelectionActions: View {
    let offered: Set<MobileClipboardItem>
    @Binding var items: Set<MobileClipboardItem>
    var body: some View {
        HStack(spacing: 12) {
            Button(T("Select all", "全选", "全選")) { items = offered }
                .frame(minWidth: 44, minHeight: 44)
            Button(T("Clear", "清除", "清除")) { items = [] }
                .frame(minWidth: 44, minHeight: 44)
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct MobileClipboardSelectionRows: View {
    let offered: Set<MobileClipboardItem>
    @Binding var items: Set<MobileClipboardItem>
    @State private var expanded: Set<MobileClipboardGroup> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ForEach(pickerRows) { row in
            switch row {
            case let .group(group, members, depth):
                groupRow(group, members: members, depth: depth).listRowInsets(copyRowInsets)
            case let .item(item, depth):
                itemRow(item, depth: depth).listRowInsets(copyRowInsets)
            }
        }
    }

    private enum PickerRow: Identifiable {
        case group(MobileClipboardGroup, Set<MobileClipboardItem>, Int)
        case item(MobileClipboardItem, Int)

        var id: String {
            switch self {
            case let .group(group, _, _): "group." + group.id
            case let .item(item, _): "item." + item.id
            }
        }
    }

    private var pickerRows: [PickerRow] {
        var rows: [PickerRow] = []
        func append(_ group: MobileClipboardGroup, depth: Int) {
            let members = Set(group.pickerItems).intersection(offered)
            guard !members.isEmpty else { return }
            // In a nested one-control group, expose the actual editable leaf.
            // “Development Contrast” belongs next to paper contrast, not at
            // the typography level of the top-level Darkroom group.
            if depth > 0, group.pickerChildren.isEmpty, members.count == 1, let item = members.first {
                rows.append(.item(item, depth)); return
            }
            rows.append(.group(group, members, depth))
            guard expanded.contains(group) else { return }
            for item in group.items where offered.contains(item) {
                rows.append(.item(item, depth + 1))
            }
            for child in group.pickerChildren { append(child, depth: depth + 1) }
        }
        for root in MobileClipboardGroup.pickerRoots { append(root, depth: 0) }
        return rows
    }

    private let copyRowInsets = EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16)
    private let copyDisclosureWidth: CGFloat = 44
    private let copyDisclosureSpacing: CGFloat = 4

    private func childTitleInset(_ depth: Int) -> CGFloat {
        56 + CGFloat(depth - 1) * 16
    }

    private func groupRow(_ group: MobileClipboardGroup, members: Set<MobileClipboardItem>, depth: Int) -> some View {
        let checked = members.isSubset(of: items)
        let partial = !checked && !members.isDisjoint(with: items)
        // Align a subgroup title with the surrounding direct child settings.
        let leading = depth == 0 ? 0 : childTitleInset(depth) - copyDisclosureWidth - copyDisclosureSpacing
        return HStack(spacing: 0) {
            if members.count > 1 || !group.pickerChildren.isEmpty {
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.87)) {
                        if expanded.contains(group) { expanded.remove(group) } else { expanded.insert(group) }
                    }
                } label: {
                    HStack(spacing: copyDisclosureSpacing) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(expanded.contains(group) ? 90 : 0))
                            .frame(width: copyDisclosureWidth, height: 44)
                            .accessibilityHidden(true)
                        choiceTitle(group.title, isGroup: depth == 0)
                        Spacer(minLength: 8)
                        Text(verbatim: "\(members.intersection(items).count)/\(members.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(T("Options for \(group.title)", "\(group.title)的细项", "\(group.title)的細項"))
                .accessibilityIdentifier("clipboard.expand." + group.id)
                .padding(.leading, leading)
            } else {
                HStack(spacing: copyDisclosureSpacing) {
                    Color.clear.frame(width: copyDisclosureWidth, height: 1)
                    choiceTitle(group.title, isGroup: depth == 0)
                    Spacer(minLength: 0)
                }
                .padding(.leading, leading)
                .accessibilityHidden(true)
            }
            checkButton(title: group.title, hint: group.detail,
                        state: checked ? .checked : (partial ? .mixed : .empty),
                        identifier: "clipboard.group." + group.id) {
                if checked { items.subtract(members) } else { items.formUnion(members) }
            }
        }
    }

    private func itemRow(_ item: MobileClipboardItem, depth: Int) -> some View {
        let checked = items.contains(item)
        let state: CheckState = checked ? .checked : .empty
        return Button {
            if checked { items.remove(item) } else { items.insert(item) }
        } label: {
            HStack(spacing: 8) {
                choiceTitle(item.title, isGroup: false)
                Spacer(minLength: 0)
                Image(systemName: state.symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(checked ? MobileStyle.accent : Color.secondary)
                    .padding(.trailing, 3)
            }
            .padding(.leading, childTitleInset(depth))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityValue(state.accessibilityValue)
        .accessibilityAddTraits(checked ? [.isSelected] : [])
        .accessibilityIdentifier("clipboard.item." + item.id)
    }

    private func choiceTitle(_ title: String, isGroup: Bool) -> some View {
        Text(title)
            .font(isGroup ? .body : .subheadline)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
    }

    private enum CheckState {
        case empty, mixed, checked

        var symbol: String {
            switch self {
            case .empty: "square"
            case .mixed: "minus.square.fill"
            case .checked: "checkmark.square.fill"
            }
        }

        @MainActor var accessibilityValue: String {
            switch self {
            case .empty: T("Not selected", "未选择", "未選擇")
            case .mixed: T("Partially selected", "部分选中", "部分選取")
            case .checked: T("Selected", "已选择", "已選擇")
            }
        }
    }

    private func checkButton(title: String, hint: String? = nil, state: CheckState,
                             identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: state.symbol)
                .font(.system(size: 22))
                .foregroundStyle(state == .empty ? Color.secondary : MobileStyle.accent)
                .frame(width: 48, height: 44, alignment: .trailing)
                .padding(.trailing, 3)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .accessibilityValue(state.accessibilityValue)
        .accessibilityHint(hint ?? "")
        .accessibilityAddTraits(state == .checked ? [.isSelected] : [])
        .accessibilityIdentifier(identifier)
    }
}
