// Material browser UI state; the shared catalogue is in StockCatalogCore.swift.
import Foundation
import Observation

// MARK: - Material browser preferences (UI state, outside render parameters)

/// Catalogue IDs, never card positions: favourites survive filtering and sorting.
@MainActor @Observable
final class MaterialBrowserLibrary {
    private let defaults: UserDefaults
    private(set) var favorites: Set<String>
    private(set) var recent: [String]
    private static let favoritesKey = "ui2.materialBrowser.favorites"
    private static let recentKey = "ui2.materialBrowser.recent"
    private static let recentLimit = 20

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Set((defaults.stringArray(forKey: Self.favoritesKey) ?? []).map(StockCatalog.canonicalID))
        recent = []
        for id in (defaults.stringArray(forKey: Self.recentKey) ?? []).map(StockCatalog.canonicalID) where !recent.contains(id) { recent.append(id) }
    }

    func toggleFavorite(_ id: String) {
        let id = StockCatalog.canonicalID(id)
        if !favorites.insert(id).inserted { favorites.remove(id) }
        defaults.set(favorites.sorted(), forKey: Self.favoritesKey)
    }

    func recordUse(_ id: String) {
        let id = StockCatalog.canonicalID(id)
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(Self.recentLimit))
        defaults.set(recent, forKey: Self.recentKey)
    }
}

enum MaterialBrowserTab: String { case film, paper }
enum MaterialBrowserFilter: CaseIterable {
    case all, positive, negative, blackwhite, experimental, favorites, recent
    static let filmTabs: [Self] = [.all, .positive, .negative, .blackwhite]
        + (StockCatalog.shared.films.contains(where: \.isExperimental) ? [.experimental] : [])
}

@MainActor struct MaterialBrowserChoice: Identifiable {
    static let scanID = "__scan_film__"
    static let digitalScanID = "__digital_scan__"
    static let diID = "__digital_intermediate__"
    let id: String
    let stock: Stock?

    static func choices(catalog: StockCatalog, tab: MaterialBrowserTab,
                        filter: MaterialBrowserFilter, query: String,
                        favorites: Set<String>, recent: [String]) -> [Self] {
        var choices = tab == .film
            ? catalog.filmsInMaterialOrder.map { Self(id: $0.id, stock: $0) }
            : (DarkroomRoute.offersDigitalScanInMaterialBrowser ? [Self(id: digitalScanID, stock: nil)] : [])
                + catalog.papersInMaterialOrder.map { Self(id: $0.id, stock: $0) }
        switch filter {
        case .all: break
        case .negative: choices = choices.filter { $0.stock?.isFilm == true && $0.stock?.isPositive == false && $0.stock?.isExperimental == false }
        case .positive: choices = choices.filter { $0.stock?.isPositive == true && $0.stock?.isExperimental == false }
        case .experimental: choices = choices.filter { $0.stock?.isExperimental == true }
        case .blackwhite:
            choices = choices.filter { $0.stock?.isMonochrome == true }
        case .favorites: choices = choices.filter { favorites.contains($0.id) }
        case .recent:
            let byID = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0) })
            choices = recent.compactMap { byID[$0] }
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            choices = choices.filter {
                $0.stock?.matchesMaterialSearch(query, subtitle: $0.subtitle)
                    ?? [$0.title, $0.subtitle, $0.id].contains { $0.localizedStandardContains(query) }
            }
        }
        return choices
    }

    var title: String {
        if let stock {
            return stock.displayName
        }
        if id == Self.digitalScanID { return T("Digital Scan (Beta)", "数字冲扫（实验）", "數位沖掃（實驗）") }
        return id == Self.scanID ? L(.printNone) : "Cineon Log"
    }
    /// Entity packaging and virtual workflow labels share the same renderer.
    var artworkURL: URL? {
        if let stock { return stock.packagingArtworkURL }
        let filename: String
        switch id {
        case Self.scanID: filename = "workflow_film_scan-v1"
        case Self.diID: filename = "workflow_digital_intermediate-v1"
        default: return nil
        }
        return StockCatalog.bundle.url(forResource: filename, withExtension: "png", subdirectory: "Resources/FilmCovers")
    }

    /// Compact display name; the canonical catalog name remains unchanged.
    var cardTitle: String {
        stock?.materialCardTitle ?? title
    }

    var subtitle: String {
        guard let stock else {
            if id == Self.digitalScanID { return T("Negative to Positive", "负片转正", "負片轉正") }
            return id == Self.scanID ? T("Film scan", "原片扫描", "原片掃描") : "Cineon Log"
        }
        return stock.localizedMaterialSubtitle
    }
}

extension Stock {
    @MainActor var localizedMaterialSubtitle: String {
        let kind: String
        switch materialKind {
        case .positive: kind = T("Positive", "正片", "正片")
        case .negative: kind = T("Negative", "负片", "負片")
        case .blackWhitePositive: kind = T("B&W positive", "黑白正片", "黑白正片")
        case .blackWhiteNegative: kind = T("B&W negative", "黑白负片", "黑白負片")
        case .printFilm: kind = T("Print film", "印片", "印片")
        case .paper: kind = T("Paper", "相纸", "相紙")
        case .blackWhitePaper: kind = T("B&W paper", "黑白相纸", "黑白相紙")
        }
        return materialSubtitle(kind: kind, motionPicture: T("Motion picture", "电影", "電影"))
    }
}
