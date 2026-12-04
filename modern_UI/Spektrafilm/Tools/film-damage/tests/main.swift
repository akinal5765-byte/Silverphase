import Foundation

let atlas = try JSONDecoder().decode(DamageAtlasCatalog.self,
    from: Data(contentsOf: URL(filePath: CommandLine.arguments[1])))
precondition(atlas.valid())
let masks = Dictionary(uniqueKeysWithValues: atlas.stamps.map {
    (SIMD2($0.pixels[0], $0.pixels[1]), $0)
})

struct MarkSignature: Hashable {
    let shape, optics, atlas, scan: SIMD4<Float>
    init(_ m: FilmDamagePlan.Mark) {
        shape=m.shape; optics=m.optics; atlas=m.atlas; scan=m.scan
    }
    var category: String {
        masks[SIMD2(Int((atlas.x * Float(catalogWidth)).rounded()),
                    Int((atlas.y * Float(catalogHeight)).rounded()))]!.category
    }
}
let catalogWidth = atlas.width, catalogHeight = atlas.height

func layout(_ frame: FilmFrame, _ seed: UInt32, _ trial: Int?, _ aspect: Double,
            cleanliness: FilmDamageSettings.Cleanliness? = nil) -> Set<MarkSignature> {
    let v = FilmDamagePlan(settings: .init(dust: true, scratches: true, seed: seed, densityTrial: trial, scanCleanliness: cleanliness),
        format: frame.id, longMM: frame.long, uprightAspect: frame.short / frame.long,
        scanned135: .colorNegative, observedSuper8Fibers: true)
    return Set(v.grid(aspect: aspect, atlas: atlas).marks.map(MarkSignature.init))
}

let legacyJSON = Data(#"{"dust":true,"scratches":true,"seed":125,"direction":0}"#.utf8)
let legacy = try JSONDecoder().decode(FilmDamageSettings.self, from: legacyJSON)
precondition(legacy.scanCleanliness == nil && legacy.effectiveDensityTrial == 0 && legacy.seed == 125 && legacy.dust)
let edit = FilmDamageSettings(dust: true, scratches: true, seed: 812, densityTrial: 2, scanCleanliness: .clean)
let decoded = try JSONDecoder().decode(FilmDamageSettings.self, from: JSONEncoder().encode(edit))
precondition(decoded == edit)

var cases = 0
let extraGates: [FilmFrame] = [
    .init(id: "Custom", short: 0.2, long: 0.2, isCine: false),
    .init(id: "Custom", short: 20, long: 200, isCine: false),
    .init(id: "120", short: 56, long: 69, isCine: false),
    .init(id: "120", short: 56, long: 84, isCine: false)
]
for frame in FilmFrame.all + extraGates {
    for seed in UInt32(114)..<UInt32(146) {
        let base = layout(frame, seed, nil, 1.5)
        let sparse = layout(frame, seed, 1, 1)
        let medium = layout(frame, seed, 2, 2.3)
        precondition(sparse.isSubset(of: medium) && medium.isSubset(of: base))
        let baseCount = base.filter { $0.category == "dust" }.count
        if frame.id == "135" {
            precondition(baseCount == 420)
            precondition(sparse.filter { $0.category == "dust" }.count == 84)
            precondition(medium.filter { $0.category == "dust" }.count == 168)
        } else { precondition(sparse == base && medium == base) }
        let rest = base.filter { $0.category != "dust" }
        precondition(sparse.filter { $0.category != "dust" } == rest)
        precondition(medium.filter { $0.category != "dust" } == rest)
        let clean = layout(frame, seed, 2, 1, cleanliness: .clean)
        let standard = layout(frame, seed, 1, 2.3, cleanliness: .standard)
        let more = layout(frame, seed, 1, 1.5, cleanliness: .moreTraces)
        precondition(clean.isStrictSubset(of: standard) && standard.isStrictSubset(of: more) && more == base)
        if frame.id == "135" {
            precondition(clean.filter { $0.category == "hair-fiber" }.count == 2)
            precondition(standard.filter { $0.category == "hair-fiber" }.count == 4)
        }
        let scratches = base.filter { $0.category == "scratch" }
        let fibers = base.filter { $0.category == "hair-fiber" }
        for (level, marks) in [(FilmDamageSettings.Cleanliness.clean, clean), (.standard, standard)] {
            precondition(marks.filter { $0.category == "dust" }.count == level.dustLimit(baseCount))
            precondition(marks.filter { $0.category == "hair-fiber" }.count == level.fiberLimit(fibers.count))
            precondition(marks.filter { $0.category == "scratch" } == scratches)
        }
        cases += 1
    }
}
print("PASS: \(cases) seeded layouts; nested 135 counts, legacy sidecars, non-dust equality; nested cleanliness for all built-in gates and extra custom/120 sizes, unchanged scratches.")
