import SwiftUI
import UIKit

enum MobileMaterialFilter: String, CaseIterable, Identifiable {
    case all = "全部", positive = "正片", negative = "负片", monochrome = "黑白", experimental = "实验", favorites = "收藏", recent = "最近"
    var id: String { rawValue }

    /// The chip's label. The `rawValue` is the chip's identity — it is what
    /// `id` returns and what the accessibility identifier is built from — so it
    /// stays as it was, and what the chip draws comes from here.
    @MainActor var title: String {
        switch self {
        case .all: T("All", "全部", "全部")
        case .positive: T("Positive", "正片", "正片")
        case .negative: T("Negative", "负片", "負片")
        case .monochrome: T("B&W", "黑白", "黑白")
        case .experimental: T("Experimental", "实验", "實驗")
        case .favorites: T("Favorites", "收藏", "收藏")
        case .recent: T("Recent", "最近", "最近")
        }
    }
    func includes(_ stock: Stock, favorites: Set<String>, recent: [String]) -> Bool {
        return switch self {
        case .all: true
        case .positive: stock.isPositive && !stock.isExperimental
        case .negative: stock.isFilm && !stock.isPositive && !stock.isExperimental
        case .monochrome: stock.isMonochrome
        case .experimental: stock.isExperimental
        case .favorites: favorites.contains(stock.id)
        case .recent: recent.contains(stock.id)
        }
    }
}

struct MaterialChooser: View {
    @Bindable var document: MobileDocument
    var startsWithPaper = false
    var vertical = false
    var locksMaterialKind = false
    var grid = false
    @State private var wantsPaper = false
    private var paperUnavailable: Bool { document.value("_darkroom")?.stringValue == DarkroomRoute.digital.rawValue }
    private var paper: Bool { wantsPaper && !paperUnavailable }
    @State private var query = ""
    @State private var searching = false
    @State private var filter = MobileMaterialFilter.all
    @State private var favorites: Set<String> = []
    @State private var recent: [String] = []
    private let catalog = StockCatalog.shared

    init(document: MobileDocument, startsWithPaper: Bool = false, vertical: Bool = false,
         locksMaterialKind: Bool = false, grid: Bool = false) {
        self.document = document
        self.startsWithPaper = startsWithPaper
        self.vertical = vertical
        self.locksMaterialKind = locksMaterialKind
        self.grid = grid
        // Mount the right list before the scroll view reveals its selection.
        // Mounting Film and switching to Paper in onAppear can lose the
        // selected paper's scroll target on a narrow Duo return transition.
        _wantsPaper = State(initialValue: startsWithPaper)
    }

    private var stocks: [Stock] {
        let choices = (paper ? catalog.papers : catalog.filmsForPicker).filter {
            (query.isEmpty || $0.name.localizedStandardContains(query)) && filter.includes($0, favorites: favorites, recent: recent)
        }
        return filter == .recent ? choices.sorted { (recent.firstIndex(of: $0.id) ?? 999) < (recent.firstIndex(of: $1.id) ?? 999) } : choices
    }
    private var filters: [MobileMaterialFilter] {
        paper ? [.all, .monochrome, .favorites, .recent] : MobileMaterialFilter.allCases.filter {
            $0 != .experimental || catalog.films.contains(where: \.isExperimental)
        }
    }
    var body: some View {
        if grid {
            GeometryReader { geometry in
                let gap = EditorDesign.unit * 2
                let usableWidth = max(1, geometry.size.width - 2 * EditorDesign.contentInset)
                let columns = min(4, max(2, Int((usableWidth + gap) / (98 + gap))))
                let cardWidth = max(1, (usableWidth - CGFloat(columns - 1) * gap) / CGFloat(columns))
                chooserBody(columns: columns, cardWidth: cardWidth, gap: gap)
            }
        } else {
            chooserBody(columns: 0, cardWidth: nil, gap: 0)
        }
    }
    private func chooserBody(columns: Int, cardWidth: CGFloat?, gap: CGFloat) -> some View {
        VStack(spacing: EditorDesign.browserGap) {
            HStack(spacing: 4) {
                if !locksMaterialKind {
                    tab(T("Film", "胶片", "膠片"), selected: !paper) { wantsPaper = false; filter = .all }
                    if !paperUnavailable {
                        tab(T("Paper", "相纸", "相紙"), selected: paper) { wantsPaper = true; filter = .all }
                    }
                    Rectangle().fill(MobileStyle.rule).frame(width: 1, height: 20)
                }
                if searching {
                    TextField(T("Search materials", "搜索材料", "搜尋材料"), text: $query).font(EditorDesign.label).textFieldStyle(.plain)
                        .frame(minWidth: 0, maxWidth: .infinity).accessibilityIdentifier("materials.search")
                    ChromeButton(title: T("End search", "结束搜索", "結束搜尋"), symbol: "xmark") { searching = false; query = "" }
                } else if vertical {
                    Menu {
                        ForEach(filters) { item in
                            Button { filter = item } label: {
                                if filter == item { Label(item.title, systemImage: "checkmark") }
                                else { Text(item.title) }
                            }.accessibilityIdentifier("materials.filter." + String(describing: item))
                        }
                    } label: {
                        HStack { Text(filter.title); Image(systemName: "chevron.down") }
                            .font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
                    }.accessibilityLabel(T("Material category", "材料分类", "材料分類")).accessibilityIdentifier("materials.category")
                    Spacer(minLength: 0)
                    ChromeButton(title: T("Search materials", "搜索材料", "搜尋材料"), symbol: "magnifyingglass") { searching = true }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(filters) { item in
                                tab(item.title, selected: filter == item) { filter = item }
                                    .accessibilityIdentifier("materials.filter." + String(describing: item))
                            }
                        }
                    }.frame(minWidth: 0, maxWidth: .infinity).clipped()
                    ChromeButton(title: T("Search materials", "搜索材料", "搜尋材料"), symbol: "magnifyingglass") { searching = true }
                }
            }.frame(height: EditorDesign.panelHeader).padding(.horizontal, EditorDesign.cardInset)
            ScrollViewReader { proxy in
                Group {
                    if let cardWidth {
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth), spacing: gap), count: columns), spacing: gap) {
                                materialItems(cardWidth: cardWidth)
                            }
                            .padding(.bottom, EditorDesign.cardInset)
                            .frame(maxWidth: .infinity)
                        }.scrollDismissesKeyboard(.interactively)
                            .accessibilityIdentifier("materials.paper-grid")
                    } else if vertical {
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 8) { materialItems() }
                                .padding(.horizontal, EditorDesign.contentInset).padding(.bottom, EditorDesign.cardInset)
                        }.accessibilityIdentifier("materials.vertical-list")
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 8) { materialItems() }.padding(.horizontal, EditorDesign.cardInset)
                        }.frame(height: EditorDesign.cardHeight)
                    }
                }.clipped()
                .accessibilityIdentifier("materials.stock-scroll")
                .onChange(of: paper) { _, _ in reveal(proxy) }
                .onChange(of: filter) { _, _ in reveal(proxy) }
                .onAppear { reveal(proxy) }
            }
        }
        .padding(.vertical, EditorDesign.cardInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(document.current == nil || document.delivering)
        .onChange(of: startsWithPaper) { _, value in wantsPaper = value; filter = .all }
        .onChange(of: paperUnavailable) { _, unavailable in
            // Do not erase the tab intent as the hidden shelf animates out.
            // Repeated Digital → Optical restores Paper, not Film.
            if unavailable && wantsPaper { filter = .all; searching = false; query = "" }
        }
    }
    @ViewBuilder private func materialItems(cardWidth: CGFloat? = nil) -> some View {
        if !paper && showsNoFilmColour {
            specialCard(MobileFilmColourChoice.title, subtitle: MobileFilmColourChoice.detail,
                        symbol: MobileFilmColourChoice.symbol,
                        selected: document.value("film_colour_active")?.boolValue == false) { document.setFilm(nil) }
                .id(MobileFilmColourChoice.id)
                .accessibilityIdentifier("materials.stock.no-film-colour")
                .accessibilityAddTraits(document.value("film_colour_active")?.boolValue == false ? .isSelected : [])
        }
        if paper && filter == .all && query.isEmpty && DarkroomRoute.offersDigitalScan && !selectedFilmIsPositive {
            specialCard(T("Digital Scan (Beta)", "数字冲扫（实验）", "數位沖掃（實驗）"), subtitle: T("Negative to positive", "负片转正", "負片轉正"), symbol: "film.circle", selected: document.value("_darkroom")?.stringValue == "digital", cardWidth: cardWidth) {
                document.setDiscrete("_darkroom", .string("digital"))
            }.id("digital-scan").accessibilityIdentifier("materials.stock.digital-scan")
        }
        ForEach(stocks) { stock in
            Button {
                if paper { document.setPaper(stock) } else { document.setFilm(stock) }
                recent.removeAll { $0 == stock.id }; recent.insert(stock.id, at: 0)
            } label: {
                if let cardWidth {
                    BrowserCard(title: stock.displayName, subtitle: subtitle(stock), width: cardWidth,
                                selected: isSelected(stock), kind: .material, stock: stock, compact: true) { artwork(stock) }
                } else if vertical {
                    materialRow(stock.displayName, subtitle: subtitle(stock), selected: isSelected(stock), stock: stock) { artwork(stock) }
                } else {
                    BrowserCard(title: shortName(stock.displayName), subtitle: subtitle(stock), width: EditorDesign.materialCardWidth, selected: isSelected(stock), kind: .material, stock: stock) { artwork(stock) }
                }
            }.buttonStyle(.plain).id(stock.id)
            .accessibilityLabel(stock.name + ", " + subtitle(stock))
            .accessibilityIdentifier("materials.stock." + stock.id)
            .accessibilityValue(isSelected(stock) ? T("Selected", "已选中", "已選取") : T("Not selected", "未选中", "未選取"))
            .contextMenu {
                Button(favorites.contains(stock.id) ? T("Remove from Favorites", "取消收藏", "取消收藏") : T("Add to Favorites", "收藏", "收藏"), systemImage: "star") {
                    if favorites.contains(stock.id) { favorites.remove(stock.id) } else { favorites.insert(stock.id) }
                }
            }.disabled(paper && selectedFilmIsPositive)
        }
        if stocks.isEmpty { Text(T("No materials match these filters", "没有符合筛选条件的材料", "沒有符合篩選條件的材料")).font(EditorDesign.label).foregroundStyle(.secondary).padding(12) }
    }
    private func artwork(_ stock: Stock) -> some View {
        ZStack(alignment: .topTrailing) {
            if let url = stock.packagingArtworkURL {
                if grid {
                    MobileMaterialArtwork(url: url).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    FilmstripThumbnail(url: url, fillsFrame: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Image(systemName: paper ? "photo" : "film").font(.system(size: EditorDesign.glyphSize)).frame(maxWidth: .infinity, maxHeight: .infinity).background(MobileStyle.well)
            }
            if favorites.contains(stock.id) { Image(systemName: "star.fill").font(.system(size: 12)).foregroundStyle(MobileStyle.accent).padding(6).shadow(radius: 2) }
        }
    }
    private func materialRow<Artwork: View>(_ title: String, subtitle: String, selected: Bool, stock: Stock? = nil, @ViewBuilder artwork: () -> Artwork) -> some View {
        HStack(spacing: 12) {
            artwork().frame(width: 72, height: 72 / EditorDesign.materialArtworkAspect).clipped().clipShape(RoundedRectangle(cornerRadius: 6))
                .fotufilmBadge(for: stock)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(EditorDesign.selectedValue).foregroundStyle(.primary).lineLimit(2)
                Text(subtitle).font(EditorDesign.help).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MobileStyle.accent).opacity(selected ? 1 : 0).frame(width: 20)
        }.padding(12).frame(minHeight: 64).modifier(BrowserSelection(selected: selected))
    }
    private var selectedFilmIsPositive: Bool {
        document.value("film_stock")?.stringValue.flatMap { catalog.stock($0) }?.isPositive == true
    }
    private var showsNoFilmColour: Bool {
        filter == .all && MobileFilmColourChoice.matches(query)
    }
    private func isSelected(_ stock: Stock) -> Bool {
        guard paper || document.value("film_colour_active")?.boolValue != false else { return false }
        return document.value(paper ? "print_stock" : "film_stock")?.stringValue == stock.id && (!paper || document.value("_darkroom")?.stringValue == "paper")
    }
    private func shortName(_ name: String) -> String {
        for prefix in ["Kodak Professional ", "Kodak ", "Fujifilm ", "Fuji ", "Ilford ", "CineStill "] where name.hasPrefix(prefix) { return String(name.dropFirst(prefix.count)) }
        return name
    }
    private func subtitle(_ stock: Stock) -> String {
        let kind = stock.isMonochrome ? T("B&W", "黑白", "黑白") : stock.isPaper ? T("Paper", "相纸", "相紙") : stock.isPositive ? T("Positive", "正片", "正片") : T("Negative", "负片", "負片")
        return [kind, stock.speedLabel].compactMap { $0 }.joined(separator: " · ")
    }
    private func reveal(_ proxy: ScrollViewProxy) {
        if !paper, showsNoFilmColour, document.value("film_colour_active")?.boolValue == false {
            proxy.scrollTo(MobileFilmColourChoice.id, anchor: vertical ? .top : .leading)
            return
        }
        if grid && paper && filter == .all && query.isEmpty {
            if document.value("_darkroom")?.stringValue == "digital" { proxy.scrollTo("digital-scan", anchor: .top); return }
        }
        let id = document.value(paper ? "print_stock" : "film_stock")?.stringValue
        if let id, stocks.contains(where: { $0.id == id }) { proxy.scrollTo(id, anchor: .center) }
        else if let first = stocks.first { proxy.scrollTo(first.id, anchor: vertical ? .top : .leading) }
    }
    private func tab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(selected ? MobileStyle.accent : .secondary)
                .frame(minWidth: EditorDesign.hitSize, minHeight: EditorDesign.hitSize).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    private func specialCard(_ title: String, subtitle: String, symbol: String, selected: Bool, cardWidth: CGFloat? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let cardWidth {
                BrowserCard(title: title, subtitle: subtitle, width: cardWidth, selected: selected, kind: .material, compact: true) {
                    Image(systemName: symbol).font(.system(size: EditorDesign.glyphSize))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(MobileStyle.well)
                }
            } else if vertical {
                materialRow(title, subtitle: subtitle, selected: selected) {
                    Image(systemName: symbol).font(.system(size: EditorDesign.glyphSize)).frame(maxWidth: .infinity, maxHeight: .infinity).background(MobileStyle.well)
                }
            } else {
                BrowserCard(title: title, subtitle: subtitle, width: EditorDesign.materialCardWidth, selected: selected, kind: .material) {
                    Image(systemName: symbol).font(.system(size: EditorDesign.glyphSize)).frame(maxWidth: .infinity, maxHeight: .infinity).background(MobileStyle.well)
                }
            }
        }.buttonStyle(.plain)
    }
}


/// An explicit material entry lives alongside the phone's process parameters.
struct PhoneMaterialModule: View {
    @Bindable var document: MobileDocument
    let paper: Bool
    let choose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: CGFloat = 0
    @State private var snapRevision = 0

    private var noColour: Bool { !paper && document.value("film_colour_active")?.boolValue == false }
    private var digitalBypassesPaper: Bool { paper && document.value("_darkroom")?.stringValue == DarkroomRoute.digital.rawValue }
    private var controlsAvailable: Bool {
        document.current != nil && !document.delivering && !document.isInteractionLocked
    }

    private var stock: Stock? {
        document.value(paper ? "print_stock" : "film_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0) }
    }
    private var positive: Bool {
        document.value("film_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0) }?.isPositive == true
    }
    private var bypassesPaper: Bool {
        paper && (positive || document.value("_darkroom")?.stringValue != "paper")
    }
    private var name: String {
        if noColour { return MobileFilmColourChoice.title }
        if paper && document.value("_darkroom")?.stringValue == "digital" { return T("Digital Scan (Beta)", "数字冲扫（实验）", "數位沖掃（實驗）") }
        if paper && positive { return T("Positive film, direct scan", "正片直接扫描", "正片直接掃描") }
        if paper && document.value("scan_film")?.boolValue == true { return T("No Print Profile", "不使用相纸", "不使用相紙") }
        if paper && document.value("digital_intermediate")?.boolValue == true { return "Cineon Log" }
        return stock?.displayName ?? (paper ? T("Choose Paper", "选择相纸", "選擇相紙") : T("Choose Film", "选择胶片", "選擇膠片"))
    }
    private var subtitle: String {
        if noColour { return MobileFilmColourChoice.detail }
        if paper && document.value("_darkroom")?.stringValue == "digital" { return T("Negative to positive", "负片转正", "負片轉正") }
        if bypassesPaper { return T("Scan film directly", "直接扫描胶片", "直接掃描膠片") }
        guard let stock else { return paper ? T("Print material", "印相材料", "印相材料") : T("Light-sensitive material", "感光材料", "感光材料") }
        let kind = stock.isMonochrome ? T("B&W", "黑白", "黑白") : stock.isPaper ? T("Paper", "相纸", "相紙") : stock.isPositive ? T("Positive", "正片", "正片") : T("Negative", "负片", "負片")
        return [kind, stock.speedLabel].compactMap { $0 }.joined(separator: " · ")
    }
    @ViewBuilder var body: some View {
        if digitalBypassesPaper {
            Button {} label: { inactivePaperEntry(title: T("No Print Profile", "不使用相纸", "不使用相紙"), detail: name) }
                .buttonStyle(.plain)
                .disabled(true)
                .accessibilityIdentifier(entryID)
        } else if paper && positive {
            inactivePaperEntry(title: name, detail: subtitle)
        } else {
            deckEntry
        }
    }

    private var choices: [PhoneMaterialChoice] {
        if paper {
            let route = DarkroomRoute(rawValue: document.value("_darkroom")?.stringValue ?? "") ?? .paper
            var extras: [PhoneMaterialChoice] = []
            if route == .direct { extras.append(.noPaper) }
            if route == .cineon { extras.append(.digitalIntermediate) }
            if DarkroomRoute.offersDigitalScan || route == .digital { extras.append(.digitalScan) }
            return extras + StockCatalog.shared.papers.map(PhoneMaterialChoice.stock)
        }
        return [.noColour] + StockCatalog.shared.filmsForPicker.map(PhoneMaterialChoice.stock)
    }
    private var selectedIndex: Int {
        if noColour { return 0 }
        if bypassesPaper { return 0 }
        return choices.firstIndex(where: { $0.material?.id != nil && $0.material?.id == stock?.id }) ?? 0
    }
    private var swipeHint: String {
        if paper { return T("Swipe left or right to switch papers.", "左右滑动切换相纸。", "左右滑動切換相紙。") }
        return T("Swipe left or right to switch films.", "左右滑动切换胶片。", "左右滑動切換膠片。")
    }
    private var entryID: String { paper ? "editor.change-paper" : "editor.change-film" }

    private var deckEntry: some View {
        Button {
            document.endParameterInteraction()
            choose()
        } label: {
            VStack(spacing: 4) {
                GeometryReader { geometry in
                    PhoneMaterialDeck(cursor: CGFloat(selectedIndex) + drag, choices: choices, size: geometry.size,
                                      reduceMotion: reduceMotion)
                        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84), value: snapRevision)
                        .gesture(PhoneMaterialSwipeGesture { delta, velocity, finished in
                            moveDeck(delta: delta, velocity: velocity, width: geometry.size.width, finished: finished)
                        })
                }
                .frame(height: 100)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                            .font(EditorDesign.selectedValue).foregroundStyle(.primary).lineLimit(1)
                        Label(swipeHint, systemImage: "arrow.left.and.right")
                            .font(EditorDesign.help).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        Text(T("Change", "更换", "更換"))
                        Image(systemName: "chevron.right")
                    }
                    .font(EditorDesign.parameter).foregroundStyle(MobileStyle.accent).fixedSize()
                    .frame(minHeight: EditorDesign.hitSize)
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            .background(MobileStyle.well, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel((paper ? T("Paper, ", "相纸，", "相紙，") : T("Film, ", "胶片，", "膠片，")) + name
                            + (!noColour && !bypassesPaper && stock?.isFotufilm == true ? ", Fotufilm" : "")
                            + T(", change", "，更换", "，更換"))
        .accessibilityIdentifier(entryID)
        .accessibilityHint(swipeHint)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: settleDeck(by: 1)
            case .decrement: settleDeck(by: -1)
            @unknown default: break
            }
        }
        .disabled(!controlsAvailable)
        .onChange(of: document.selection) { _, _ in drag = 0 }
        .task(id: selectedIndex, priority: .utility) {
            let materials = choices
            let selected = selectedIndex
            // The visible deck extends only a few cards either way; warm the
            // next ones too so a fast fling rarely exposes a cold cover.
            for distance in [0, 1, -1, 2, -2, 3, -3, 4, -4] {
                guard !Task.isCancelled else { return }
                let index = selected + distance
                if materials.indices.contains(index), let url = materials[index].material?.packagingArtworkURL {
                    await MobileMaterialArtworkCache.shared.load(url)
                }
            }
        }
    }

    private func moveDeck(delta: CGFloat, velocity: CGFloat, width: CGFloat, finished: Bool) {
        guard controlsAvailable, !digitalBypassesPaper else { drag = 0; return }
        let pitch = max(1, PhoneMaterialDeck.coverWidth(for: width) * 0.89)
        let shift = -delta / pitch
        if finished {
            guard abs(delta) >= 16 else { settleDeck(by: 0); return }
            let momentum = max(-0.65, min(0.65, -velocity * 0.13 / pitch))
            let projected = shift + momentum
            guard abs(projected) >= 0.28 else { settleDeck(by: 0); return }
            let steps = abs(projected) > 1.6 && abs(shift) >= 0.8 ? 2 : 1
            settleDeck(by: shift < 0 ? -steps : steps)
        } else {
            let bounded = min(CGFloat(choices.count - 1 - selectedIndex), max(CGFloat(-selectedIndex), shift))
            drag = max(-2, min(2, bounded + (shift - bounded) * 0.16))
        }
    }

    private func settleDeck(by steps: Int) {
        guard controlsAvailable, !digitalBypassesPaper, !(paper && positive) else { drag = 0; return }
        let oldIndex = selectedIndex
        let available = choices
        let next = min(available.count - 1, max(0, oldIndex + steps))
        if next != oldIndex {
            switch available[next] {
            case .noColour: document.setFilm(nil)
            case .noPaper: document.setPaper(nil)
            case .digitalScan: document.setDiscrete("_darkroom", .string("digital"))
            case .digitalIntermediate:
                document.setDiscrete("_darkroom", .string("cineon"))
            case .stock(let material):
                if paper { document.setPaper(material) } else { document.setFilm(material) }
            }
        }
        drag = 0
        snapRevision &+= 1
    }

    private func inactivePaperEntry(title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "film")
                .frame(width: 64, height: 64 / EditorDesign.materialArtworkAspect)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(EditorDesign.selectedValue).foregroundStyle(.primary)
                Text(detail).font(EditorDesign.help).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12).background(MobileStyle.well, in: RoundedRectangle(cornerRadius: 12))
    }
}

private enum PhoneMaterialChoice {
    case stock(Stock), noColour, noPaper, digitalIntermediate, digitalScan

    var material: Stock? {
        if case .stock(let stock) = self { return stock }
        return nil
    }
    var symbol: String {
        switch self {
        case .noColour: "film"
        case .noPaper: "scanner"
        case .digitalScan: "film.circle"
        case .digitalIntermediate: "film.stack"
        case .stock(let stock): stock.isPaper ? "photo" : "film"
        }
    }
    @MainActor var fallbackTitle: String {
        switch self {
        case .noColour: MobileFilmColourChoice.shortTitle
        case .noPaper: T("No Print Profile", "不使用相纸", "不使用相紙")
        case .digitalScan: T("Digital Scan (Beta)", "数字冲扫（实验）", "數位沖掃（實驗）")
        case .digitalIntermediate: "Cineon Log"
        case .stock(let stock): stock.displayName
        }
    }
}

// One animated coordinate drives both positioning and stacking order, so that
// the end card and its neighbours cannot settle at different positions.
private struct PhoneMaterialDeck: View, Animatable {
    var cursor: CGFloat
    let choices: [PhoneMaterialChoice]
    let size: CGSize
    let reduceMotion: Bool

    nonisolated var animatableData: CGFloat {
        get { cursor }
        set { cursor = newValue }
    }

    static func coverWidth(for width: CGFloat) -> CGFloat { min(160, width * 0.47) }

    var body: some View {
        let cardWidth = Self.coverWidth(for: size.width)
        let lower = max(0, Int(floor(cursor)) - 3)
        let upper = min(choices.count - 1, Int(ceil(cursor)) + 3)
        ZStack {
            ForEach(lower...max(lower, upper), id: \.self) { index in
                let position = CGFloat(index) - cursor
                let choice = choices[index]
                let distance = abs(position)
                MobileStyle.well
                    .frame(width: cardWidth, height: cardWidth / EditorDesign.materialArtworkAspect)
                    .overlay {
                        if let artwork = choice.material?.packagingArtworkURL {
                            MobileMaterialArtwork(url: artwork)
                        } else {
                            VStack(spacing: 5) {
                                Image(systemName: choice.symbol).font(.system(size: 20, weight: .medium))
                                Text(choice.fallbackTitle).font(EditorDesign.help).lineLimit(1).padding(.horizontal, 6)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .clipped().fotufilmBadge(for: choice.material)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(.white.opacity(Double(max(0, 1 - distance)) * 0.25 + 0.1))
                    }
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                    .modifier(PhoneMaterialCoverPose(position: position, coverWidth: cardWidth, reduceMotion: reduceMotion))
                    .zIndex(-Double(distance))
            }
        }
        // The deck interpolates the cursor, not its individual transforms.
        .transaction { $0.animation = nil }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

// The former Duo tabletop cover flow projected rectangular covers from a common
// eye. Retain that geometry here so cards recede continuously as they move,
// without vertically stretching a cover or changing size on touch-down.
private struct PhoneMaterialCoverPose: ViewModifier {
    var position: CGFloat
    let coverWidth: CGFloat
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let distance = abs(position)
        let squared = distance * distance
        let depth = 1 + 0.59 * squared / (1 + 0.42 * squared)
        let pitch = coverWidth * 0.89
        let x = position * pitch
        let focalLength = max(1, pitch * 1.65)
        let yaw = reduceMotion ? 0 : -atan(x / focalLength) * 0.66
        let slope = sin(yaw) / focalLength
        let perspective = slope / depth
        let horizontalScale = (cos(yaw) - x * slope) / depth
        let verticalScale = 1 / depth
        // Convert the card-centered projection into SwiftUI’s top-leading space.
        let cx = coverWidth / 2
        let cy = cx / EditorDesign.materialArtworkAspect
        let w = 1 - perspective * cx
        var transform = ProjectionTransform()
        transform.m11 = horizontalScale + cx * perspective
        transform.m12 = cy * perspective
        transform.m13 = perspective
        transform.m22 = verticalScale
        transform.m31 = cx * (w - horizontalScale)
        transform.m32 = cy * (w - verticalScale)
        transform.m33 = w
        return content
            .projectionEffect(transform)
            .offset(x: x)
            .opacity(Double(max(0, min(1, 1 - distance * 0.16 - max(0, distance - 2) * 0.65))))
    }
}

// A vertical drag belongs to the inspector’s scroll view. A recognised
// horizontal drag takes the touch from the button instead of also opening it.
private struct PhoneMaterialSwipeGesture: UIGestureRecognizerRepresentable {
    let move: (CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: move(x, 0, false)
        case .ended: move(x, pan.velocity(in: pan.view).x, true)
        case .failed, .cancelled: move(0, 0, true)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: pan.view)
            return abs(delta.x) > 1.4 * abs(delta.y)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
