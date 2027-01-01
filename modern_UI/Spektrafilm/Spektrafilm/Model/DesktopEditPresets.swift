import Foundation

extension ClipboardItem {
    static let optical: Set<Self> = [.paper, .paperGrade, .printExposure, .printYellow,
                                      .printMagenta, .preflash, .printContrast, .enlargerDiffusion, .hdr, .glare]
    static let darkroom: Set<Self> = optical.union(scanTuning).union([.method, .developmentContrast, .colourSeparation, .scannerSharpening])

    /// Same item IDs as copy; intentionally omit per-frame masks and date text.
    var retainedByPreset: Bool { self != .masks && self != .dateBack && self != .scenePlacement && self != .matchCameraPreview }

    var presetPaths: [String] {
        switch self {
        case .filmMetering: return paths + ["params.cameraTone.matchesCameraBrightness"]
        case .filmFormat: return paths.filter { $0 != "params.filmFormatMM" }
        default: return paths
        }
    }

    static func supported(in params: FilmParams) -> Set<Self> {
        var supported = offered
        let film = StockCatalog.shared.stock(params.filmStock)
        let paper = StockCatalog.shared.stock(params.printStock)
        let route = film?.isPositive == true ? DarkroomRoute.direct : params.darkroomRoute
        if !params.rendersFilmColour { return supported.subtracting(darkroom) }
        if route != .paper || paper?.isPaper != true {
            supported.subtract(optical)
        } else if paper?.id == "ilford_multigrade_iv_rc" {
            supported.subtract([.printYellow, .printMagenta, .hdr])
        } else {
            supported.remove(.paperGrade)
            if paper?.supportsHighlightExpansion == false { supported.remove(.hdr) }
        }
        if route != .digital { supported.subtract(scanTuning) }
        if route == .cineon { supported.subtract([.scannerSharpening, .hsl, .wheels, .globalColour]) }
        if film?.isPositive == true { supported.remove(.method) }
        if film?.isMonochrome == true { supported.subtract([.colourSeparation, .scanWarmth, .scanTint]) }
        return supported
    }
}

extension SettingsClip {
    func applicableItems(to target: Sidecar, supportsCameraMatch: Bool) -> Set<ClipboardItem> {
        var applicable = items
        var resulting = target.params
        if items.contains(.filmStock) {
            if let film = StockCatalog.shared.stock(settings.params.filmStock), film.isFilm {
                let wasPositive = StockCatalog.shared.stock(resulting.filmStock)?.isPositive == true
                resulting.filmStock = film.id
                resulting.applyStockPolarity(wasPositive: wasPositive, isPositive: film.isPositive)
            } else { applicable.remove(.filmStock) }
        }
        if items.contains(.filmColour) {
            resulting.filmColourActive = settings.params.filmColourActive
            resulting.filmStrength = settings.params.filmStrength
        }
        if items.contains(.method), StockCatalog.shared.stock(resulting.filmStock)?.isPositive != true {
            resulting.darkroomRoute = settings.params.darkroomRoute
        }
        if items.contains(.paper) { resulting.printStock = settings.params.printStock }
        applicable.subtract(ClipboardItem.darkroom.union([.hsl, .wheels, .globalColour]).subtracting(ClipboardItem.supported(in: resulting)))
        if !supportsCameraMatch {
            applicable.remove(.whiteBalance)
            if settings.params.cameraTone.matchesCameraBrightness == true {
                applicable.subtract([.filmMetering, .matchCameraPreview])
            }
        }
        return applicable
    }

    /// Encode only leaf paths explicitly owned by clipboard items, never a Sidecar.
    static func capturePreset(_ request: SettingsCopyRequest) -> [String: Data] {
        guard let source = json(request.settings) else { return [:] }
        var fields: [String: Data] = [:]
        for item in request.offered where item.retainedByPreset {
            if item == .cropRatio {
                fields[item.rawValue] = request.sourceSize.flatMap { request.settings.geometry.clipboardCropRatio(in: $0) }
                    .flatMap { try? JSONEncoder().encode($0) }
                continue
            }
            if item == .method, request.settings.params.darkroomRoute == .cineon { continue }
            var values: [String: Any] = [:]
            for path in item.presetPaths {
                // As Shot carries the mode, not Kelvin/tint derived from the source.
                if item == .whiteBalance && request.settings.decode.whiteBalance == .asShot && path != "decode.whiteBalance" {
                    values[path] = path == "decode.temperature" ? DecodeSettings().temperature : DecodeSettings().tint
                } else {
                    values[path] = value(at: path, in: source) ?? NSNull()
                }
            }
            fields[item.rawValue] = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        }
        return fields
    }

    static func presetMaterials(_ preset: EditPreset) -> EditPresetMaterials {
        func savedID(_ item: ClipboardItem) -> String? {
            guard let data = preset.fields[item.rawValue], let key = item.presetPaths.first,
                  let values = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
            return values[key]
        }
        return EditPresetMaterials(filmID: savedID(.filmStock), paperID: savedID(.paper))
    }

    init?(preset: EditPreset) {
        guard var baseline = Self.json(Sidecar()) else { return nil }
        var items: Set<ClipboardItem> = []
        var ratio: Double?
        for (id, payload) in preset.fields {
            guard let item = ClipboardItem(rawValue: id), item.retainedByPreset, ClipboardItem.offered.contains(item) else { continue }
            if item == .cropRatio {
                guard let restored = try? JSONDecoder().decode(Double.self, from: payload),
                      restored.isFinite, restored >= 1 else { continue }
                ratio = restored
            } else {
                guard let values = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
                      Set(values.keys) == Set(item.presetPaths) else { continue }
                for path in item.presetPaths {
                    Self.write(values[path], at: path.split(separator: ".")[...], in: &baseline)
                }
            }
            items.insert(item)
        }
        guard !items.isEmpty, let data = try? JSONSerialization.data(withJSONObject: baseline),
              let source = try? JSONDecoder().decode(Sidecar.self, from: data) else { return nil }
        self.init(items: items, settings: source, sourceName: preset.name, cropRatio: ratio)
    }

    private static func json(_ source: Sidecar) -> [String: Any]? {
        guard let encoded = try? JSONEncoder().encode(source) else { return nil }
        return (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any]
    }

    private static func value(at path: String, in root: [String: Any]) -> Any? {
        path.split(separator: ".").reduce(root as Any?) { parent, key in
            (parent as? [String: Any])?[String(key)]
        }
    }

    private static func write(_ value: Any?, at path: ArraySlice<Substring>, in root: inout [String: Any]) {
        guard let head = path.first.map(String.init) else { return }
        if path.count == 1 { root[head] = value }
        else {
            var child = root[head] as? [String: Any] ?? [:]
            write(value, at: path.dropFirst(), in: &child)
            root[head] = child
        }
    }
}
