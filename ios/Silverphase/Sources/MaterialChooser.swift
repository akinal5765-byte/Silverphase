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
    @State private var paper = false
    @State private var query = ""
    @State private var searching = false
    @State private var filter = MobileMaterialFilter.all
    @State private var favorites: Set<String> = []
    @State private var recent: [String] = []
    private let catalog = StockCatalog.shared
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
        VStack(spacing: EditorDesign.browserGap) {
            HStack(spacing: 4) {
                if !locksMaterialKind {
                    tab(T("Film", "胶片", "膠片"), selected: !paper) { paper = false; filter = .all }
                    tab(T("Paper", "相纸", "相紙"), selected: paper) { paper = true; filter = .all }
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
                    if vertical {
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 8) { materialItems }
                                .padding(.horizontal, EditorDesign.contentInset).padding(.bottom, EditorDesign.cardInset)
                        }.accessibilityIdentifier("materials.vertical-list")
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 8) { materialItems }.padding(.horizontal, EditorDesign.cardInset)
                        }.frame(height: EditorDesign.cardHeight)
                    }
                }.clipped()
                .onChange(of: paper) { _, _ in reveal(proxy) }
                .onChange(of: filter) { _, _ in reveal(proxy) }
                .onAppear { reveal(proxy) }
            }
        }
        .padding(.vertical, EditorDesign.cardInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(document.current == nil || document.delivering)
        .onAppear { paper = startsWithPaper }
        .onChange(of: startsWithPaper) { _, value in paper = value; filter = .all }
    }
    @ViewBuilder private var materialItems: some View {
        if !paper && showsNoFilmColour {
            specialCard(MobileFilmColourChoice.title, subtitle: MobileFilmColourChoice.detail,
                        symbol: MobileFilmColourChoice.symbol,
                        selected: document.value("film_colour_active")?.boolValue == false) { document.setFilm(nil) }
                .id(MobileFilmColourChoice.id)
                .accessibilityIdentifier("materials.stock.no-film-colour")
                .accessibilityAddTraits(document.value("film_colour_active")?.boolValue == false ? .isSelected : [])
        }
        if paper && filter == .all && query.isEmpty {
            specialCard(T("No Print Profile", "不使用相纸", "不使用相紙"), subtitle: T("Scan film directly", "直接扫描胶片", "直接掃描膠片"), symbol: "film", selected: document.value("scan_film")?.boolValue == true) { document.setPaper(nil) }
            specialCard(T("Digital Intermediate", "数字中间片", "數位中間片"), subtitle: "Cineon Log", symbol: "film.stack", selected: document.value("digital_intermediate")?.boolValue == true && document.value("scan_film")?.boolValue != true) {
                document.setValues(["scan_film": .bool(false), "digital_intermediate": .bool(true)])
            }
        }
        ForEach(stocks) { stock in
            Button {
                if paper { document.setPaper(stock) } else { document.setFilm(stock) }
                recent.removeAll { $0 == stock.id }; recent.insert(stock.id, at: 0)
            } label: {
                if vertical {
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
                FilmstripThumbnail(url: url, fillsFrame: true).frame(maxWidth: .infinity, maxHeight: .infinity)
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
        return document.value(paper ? "print_stock" : "film_stock")?.stringValue == stock.id && (!paper || (document.value("scan_film")?.boolValue != true && document.value("digital_intermediate")?.boolValue != true))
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
    private func specialCard(_ title: String, subtitle: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if vertical {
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
        paper && (positive || document.value("scan_film")?.boolValue == true || document.value("digital_intermediate")?.boolValue == true)
    }
    private var name: String {
        if noColour { return MobileFilmColourChoice.title }
        if paper && positive { return T("Positive film, direct scan", "正片直接扫描", "正片直接掃描") }
        if paper && document.value("scan_film")?.boolValue == true { return T("No Print Profile", "不使用相纸", "不使用相紙") }
        if paper && document.value("digital_intermediate")?.boolValue == true { return T("Digital Intermediate", "数字中间片", "數位中間片") }
        return stock?.displayName ?? (paper ? T("Choose Paper", "选择相纸", "選擇相紙") : T("Choose Film", "选择胶片", "選擇膠片"))
    }
    private var subtitle: String {
        if noColour { return MobileFilmColourChoice.detail }
        if bypassesPaper { return T("Scan film directly", "直接扫描胶片", "直接掃描膠片") }
        guard let stock else { return paper ? T("Print material", "印相材料", "印相材料") : T("Light-sensitive material", "感光材料", "感光材料") }
        let kind = stock.isMonochrome ? T("B&W", "黑白", "黑白") : stock.isPaper ? T("Paper", "相纸", "相紙") : stock.isPositive ? T("Positive", "正片", "正片") : T("Negative", "负片", "負片")
        return [kind, stock.speedLabel].compactMap { $0 }.joined(separator: " · ")
    }
    @ViewBuilder var body: some View {
        if paper {
            entry
        } else {
            filmEntry
        }
    }

    private var films: [Stock] { StockCatalog.shared.filmsForPicker }
    private var filmIndex: Int {
        guard !noColour, let stock else { return -1 }
        return films.firstIndex(where: { $0.id == stock.id }) ?? -1
    }
    private var swipeHint: String {
        T("Swipe left or right to switch films.", "左右滑动切换胶片。", "左右滑動切換膠片。")
    }

    private var filmEntry: some View {
        Button {
            document.endParameterInteraction()
            choose()
        } label: {
            VStack(spacing: 4) {
                GeometryReader { geometry in
                    filmDeck(width: geometry.size.width, height: geometry.size.height)
                        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84), value: snapRevision)
                        .gesture(PhoneFilmSwipeGesture { delta, velocity, finished in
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
        .accessibilityLabel(T("Film, ", "胶片，", "膠片，") + name
                            + (!noColour && stock?.isFotufilm == true ? ", Fotufilm" : "")
                            + T(", change", "，更换", "，更換"))
        .accessibilityIdentifier("editor.change-film")
        .accessibilityHint(swipeHint)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: settleFilm(by: 1)
            case .decrement: settleFilm(by: -1)
            @unknown default: break
            }
        }
        .disabled(!controlsAvailable)
        .onChange(of: document.selection) { _, _ in drag = 0 }
    }

    private func coverWidth(for width: CGFloat) -> CGFloat { min(160, width * 0.47) }

    private func filmDeck(width: CGFloat, height: CGFloat) -> some View {
        let cardWidth = coverWidth(for: width)
        let cursor = CGFloat(filmIndex) + drag
        let lower = max(-1, Int(floor(cursor)) - 3)
        let upper = min(films.count - 1, Int(ceil(cursor)) + 3)
        return ZStack {
            ForEach(lower...max(lower, upper), id: \.self) { index in
                let position = CGFloat(index) - cursor
                let material = films.indices.contains(index) ? films[index] : nil
                let distance = abs(position)
                Group {
                    if let artwork = material?.packagingArtworkURL {
                        FilmstripThumbnail(url: artwork, fillsFrame: true)
                    } else {
                        Image(systemName: material == nil ? MobileFilmColourChoice.symbol : "film")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.background)
                    }
                }
                .frame(width: cardWidth, height: cardWidth / EditorDesign.materialArtworkAspect)
                .clipped().fotufilmBadge(for: material)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(.white.opacity(Double(max(0, 1 - distance)) * 0.25 + 0.1))
                }
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                .modifier(PhoneFilmCoverPose(position: position, coverWidth: cardWidth, reduceMotion: reduceMotion))
                .zIndex(-Double(distance))
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    private func moveDeck(delta: CGFloat, velocity: CGFloat, width: CGFloat, finished: Bool) {
        guard controlsAvailable else { drag = 0; return }
        let pitch = max(1, coverWidth(for: width) * 0.89)
        let shift = -delta / pitch
        if finished {
            guard abs(delta) >= 16 else { settleFilm(by: 0); return }
            let momentum = max(-0.65, min(0.65, -velocity * 0.13 / pitch))
            let projected = shift + momentum
            guard abs(projected) >= 0.28 else { settleFilm(by: 0); return }
            let steps = abs(projected) > 1.6 && abs(shift) >= 0.8 ? 2 : 1
            settleFilm(by: shift < 0 ? -steps : steps)
        } else {
            let bounded = min(CGFloat(films.count - 1 - filmIndex), max(CGFloat(-1 - filmIndex), shift))
            drag = max(-2, min(2, bounded + (shift - bounded) * 0.16))
        }
    }

    private func settleFilm(by steps: Int) {
        guard controlsAvailable else { return }
        let oldIndex = filmIndex
        let next = min(films.count - 1, max(-1, oldIndex + steps))
        if next != oldIndex { document.setFilm(films.indices.contains(next) ? films[next] : nil) }
        drag = 0
        snapRevision &+= 1
    }

    private var entry: some View {
        Button {
            document.endParameterInteraction()
            choose()
        } label: {
            HStack(spacing: 12) {
                Group {
                    if !noColour, !bypassesPaper, let url = stock?.packagingArtworkURL {
                        FilmstripThumbnail(url: url, fillsFrame: true)
                    } else {
                        Image(systemName: noColour ? MobileFilmColourChoice.symbol : (paper ? "photo" : "film"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(MobileStyle.well)
                    }
                }
                .frame(width: 64, height: 64 / EditorDesign.materialArtworkAspect).clipped()
                .fotufilmBadge(for: noColour ? nil : stock)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(paper ? T("Current paper", "当前相纸", "目前相紙") : T("Current film", "当前胶片", "目前膠片"))
                    }.font(EditorDesign.help).foregroundStyle(.secondary)
                    Text(name).font(EditorDesign.selectedValue).foregroundStyle(.primary).lineLimit(2)
                    Text(subtitle).font(EditorDesign.help).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !(paper && positive) {
                    HStack(spacing: 4) {
                        Text(T("Change", "更换", "更換"))
                        Image(systemName: "chevron.right")
                    }.font(EditorDesign.parameter).foregroundStyle(MobileStyle.accent).fixedSize()
                }
            }
            .padding(12).background(MobileStyle.well, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel((paper ? T("Paper, ", "相纸，", "相紙，") : T("Film, ", "胶片，", "膠片，"))
                            + name + (!noColour && stock?.isFotufilm == true ? ", Fotufilm" : "")
                            + (paper && positive ? "" : T(", change", "，更换", "，更換")))
        .accessibilityIdentifier(paper ? "editor.change-paper" : "editor.change-film")
        .disabled(!controlsAvailable || (paper && positive))
    }
}


// The former Duo tabletop cover flow projected rectangular covers from a common
// eye. Retain that geometry here so cards recede continuously as they move,
// without vertically stretching a cover or changing size on touch-down.
private struct PhoneFilmCoverPose: AnimatableModifier {
    var position: CGFloat
    let coverWidth: CGFloat
    let reduceMotion: Bool

    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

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
private struct PhoneFilmSwipeGesture: UIGestureRecognizerRepresentable {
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
