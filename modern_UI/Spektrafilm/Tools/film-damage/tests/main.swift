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
    var stamp: DamageAtlasCatalog.Stamp {
        masks[SIMD2(Int((atlas.x * Float(catalogWidth)).rounded()),
                    Int((atlas.y * Float(catalogHeight)).rounded()))]!
    }
    var category: String { stamp.category }
    var center: SIMD2<Float> { .init(shape.x, shape.y) }


}
let catalogWidth = atlas.width, catalogHeight = atlas.height

func layout(_ frame: FilmFrame, _ seed: UInt32, _ trial: Int?, _ aspect: Double,
            cleanliness: FilmDamageSettings.Cleanliness? = nil,
            revised: Bool = true, super8Look: FilmDamagePlan.Super8DustLook = .baseline,
            scratchSelection: Bool = false, shoulder: Float = 0, shadowDebrisMix: Float = 0,
            reversalBrightFraction: Float? = nil, uprightAspect: Double? = nil) -> Set<MarkSignature> {
    let v = FilmDamagePlan(settings: .init(dust: true, scratches: true, seed: seed, densityTrial: trial, scanCleanliness: cleanliness),
        format: frame.id, longMM: frame.long, uprightAspect: uprightAspect ?? frame.short / frame.long,
        scanned135: .colorNegative, observedSuper8Fibers: true, revisedDustCalibration: revised, super8DustLook: super8Look,
        selectModulatedBrightTracks: scratchSelection, super8BrightTrackShoulder: shoulder,
        super8ShadowDebrisMix: shadowDebrisMix, super8ReversalBrightDustFraction: reversalBrightFraction)
    return Set(v.grid(aspect: aspect, atlas: atlas).marks.map(MarkSignature.init))
}

let legacyJSON = Data(#"{"dust":true,"scratches":true,"seed":125,"direction":0}"#.utf8)
let legacy = try JSONDecoder().decode(FilmDamageSettings.self, from: legacyJSON)
precondition(FilmDamageSettings().scanCleanliness == .standard)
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
        precondition(clean.isStrictSubset(of: standard) && standard.isStrictSubset(of: more))
        if frame.id == "Custom" {
            precondition(more.isSubset(of: base))
        } else {
            precondition(more == base)
        }
        if frame.id == "135" {
            precondition(clean.filter { $0.category == "hair-fiber" }.count == 2)
            precondition(standard.filter { $0.category == "hair-fiber" }.count == 4)
        }
        let scratches = base.filter { $0.category == "scratch" }
        let fibers = base.filter { $0.category == "hair-fiber" }
        for (level, marks) in [(FilmDamageSettings.Cleanliness.clean, clean), (.standard, standard)] {
            precondition(marks.filter { $0.category == "dust" }.count == level.dustLimit(
                frame.id == "Custom" ? more.filter { $0.category == "dust" }.count : baseCount))
            precondition(marks.filter { $0.category == "hair-fiber" }.count == level.fiberLimit(fibers.count))
            precondition(marks.filter { $0.category == "scratch" } == scratches)
        }
        cases += 1
    }
}
print("PASS: \(cases) seeded layouts; nested 135 counts, legacy sidecars, non-dust equality; nested cleanliness for all built-in gates and extra custom/120 sizes, unchanged scratches.")


func measure(_ marks: Set<MarkSignature>) -> (Float, Int) {
    // Normalize each axis independently like the same-scale real-scan audit.
    let xy = marks.filter { $0.category == "dust" }.map { $0.center / SIMD2<Float>(24,36) }
    var nearest: [Float] = []
    var localCounts: [Int] = []
    for (i,p) in xy.enumerated() {
        var d2 = Float.infinity
        var nearby = 0
        for (j,q) in xy.enumerated() where i != j {
            let v = p-q, ds = v.x*v.x+v.y*v.y
            d2 = min(d2, ds)
            if ds < 0.05*0.05 { nearby += 1 }
        }
        nearest.append(sqrt(d2))
        localCounts.append(nearby)
    }
    return (nearest.sorted()[nearest.count/2], localCounts.sorted()[localCounts.count*95/100])
}

let hasRoundCore = atlas.stamps.contains { ($0.roundCore ?? 0) > 0.6 }
var oldNeighbours: [Float] = [], revisedNeighbours: [Float] = []
var oldOccupancy: [Int] = [], revisedOccupancy: [Int] = []
var roundSoftened = 0
for seed in UInt32(100)..<UInt32(164) {
    for id in ["135", "Super 8", "16mm", "120"] {
        let frame = FilmFrame.named(id)
        let old = layout(frame, seed, nil, 1.5, cleanliness: .standard, revised: false)
        let current = layout(frame, seed, nil, 1.5, cleanliness: .standard)
        precondition(old.count == current.count)
        precondition(old.filter { $0.category != "dust" } == current.filter { $0.category != "dust" })
        if id == "135" {
            let o = measure(old), n = measure(current)
            oldNeighbours.append(o.0); revisedNeighbours.append(n.0)
            oldOccupancy.append(o.1); revisedOccupancy.append(n.1)
            // Moving an existing dust stamp cannot change its physical size,
            // orientation, contrast, or mask. Compare keys without their center.
            func profile(_ m: MarkSignature) -> [Float] {
                [m.shape.z,m.shape.w,m.optics.x,m.optics.y,m.optics.z,m.optics.w,
                 m.atlas.x,m.atlas.y,m.atlas.z,m.atlas.w,m.scan.x]
            }
            precondition(Set(old.filter {$0.category=="dust"}.map(profile))
                      == Set(current.filter {$0.category=="dust"}.map(profile)))
        } else if id == "Super 8" {
            let before = Dictionary(uniqueKeysWithValues: old.filter { $0.category == "dust" }.map { ($0.center, $0) })
            for n in current where n.category == "dust" {
                let o = before[n.center]!
                precondition(o.atlas == n.atlas && o.optics.x == n.optics.x && o.optics.w == n.optics.w)
                if o != n {
                    precondition(n.optics.x > 0 && (n.stamp.roundCore ?? 0) > 0.37)
                    precondition(n.optics.y < o.optics.y && n.shape.z <= o.shape.z && n.scan.x > 0)
                    roundSoftened += 1
                }
            }
        } else {
            precondition(old == current)
        }
    }
}
let oldNN = oldNeighbours.sorted()[32], revisedNN = revisedNeighbours.sorted()[32]
let oldLocal = oldOccupancy.reduce(0,+), revisedLocal = revisedOccupancy.reduce(0,+)
precondition(revisedNN > oldNN && revisedLocal < oldLocal)
precondition(hasRoundCore ? roundSoftened > 0 : roundSoftened == 0)
print("PASS: 64 seeds; 135 normalized nearest median \(oldNN) -> \(revisedNN), summed per-frame P95 local neighbors \(oldLocal) -> \(revisedLocal); Super 8 softened \(roundSoftened)/3200 dust candidates (large bright round cores only).")

var swapped = 0, gradients = 0
for id in FilmFrame.all.map(\.id) {
    let frame = FilmFrame.named(id)
    for seed in UInt32(163)..<UInt32(227) {
        let old = layout(frame, seed, nil, 1.5, cleanliness: .standard)
        let shape = layout(frame, seed, nil, 1.5, cleanliness: .standard, super8Look: .shape)
        let optical = layout(frame, seed, nil, 1.5, cleanliness: .standard, super8Look: .shapeAndOptics)
        if id != "Super 8" { precondition(old == shape && shape == optical); continue }
        let nonDust = old.filter {$0.category != "dust"}
        precondition(nonDust == shape.filter {$0.category != "dust"})
        precondition(nonDust == optical.filter {$0.category != "dust"})
        precondition(old.count == shape.count && shape.count == optical.count)
        for (before, contour, focus) in zip(
                old.filter {$0.category == "dust"}.sorted(by: {$0.shape.x < $1.shape.x}),
                zip(shape.filter {$0.category == "dust"}.sorted(by: {$0.shape.x < $1.shape.x}),
                    optical.filter {$0.category == "dust"}.sorted(by: {$0.shape.x < $1.shape.x})))
                .map({($0.0,$0.1.0,$0.1.1)}) {
            precondition(before.center == contour.center && contour.center == focus.center)
            precondition(before.optics == contour.optics && contour.optics == focus.optics)
            precondition(contour.atlas == focus.atlas)
            precondition(contour.shape == focus.shape && contour.scan.y == 0)
            func physical(_ m: MarkSignature) -> Float {
                2*m.shape.z*Float(m.stamp.visible)/Float(m.stamp.pixels[2])
            }
            precondition(abs(physical(before) - physical(contour)) < 0.0000001)
            if before.atlas != contour.atlas {
                precondition(before.optics.x > 0 && (before.stamp.roundCore ?? 0) >= 0.49)
                precondition((contour.stamp.roundCore ?? 0) <= 0.43)
                swapped += 1
            }
            if focus.scan.y != 0 { precondition(before.atlas != contour.atlas); gradients += 1 }
        }
    }
}
precondition(hasRoundCore ? (swapped > 0 && swapped == gradients) : swapped == 0)
print("PASS: 640 format/seed cases; Super 8 only, \(swapped)/3200 contours and \(gradients) optional focal gradients; all counts, physical scale, positions, alpha, scratches and fibres preserved.")

let hasTrackProfiles = atlas.stamps.contains { $0.emphaticBrightTrack }
var sourceChanges = 0
for f in FilmFrame.all {
    for seed in UInt32(112)..<UInt32(240) {
        let prior = layout(f, seed, nil, 1.5, cleanliness: .standard, super8Look: .shapeAndOptics)
        let revised = layout(f, seed, nil, 1.5, cleanliness: .standard, super8Look: .shapeAndOptics, scratchSelection: true)
        if f.id != "Super 8" { precondition(prior == revised); continue }
        precondition(prior.count == revised.count)
        precondition(prior.filter {$0.category != "scratch"} == revised.filter {$0.category != "scratch"})
        let old = Dictionary(uniqueKeysWithValues: prior.filter{$0.category == "scratch"}.map {($0.center,$0)})
        let new = revised.filter{$0.category == "scratch"}
        precondition(Set(new.map{$0.stamp.id}).count == new.count)
        for b in new {
            let a = old[b.center]!
            precondition(a.optics == b.optics && a.scan == b.scan)
            if a == b { continue }
            precondition(a.optics.x > 0 && a.stamp.emphaticBrightTrack && !b.stamp.emphaticBrightTrack)
            precondition((b.stamp.trackCoreMedian ?? 1) <= 0.50)
            func size(_ m: MarkSignature) -> SIMD2<Float> {
                return 2 * SIMD2(m.shape.z * Float(m.stamp.visible) / Float(m.stamp.pixels[2]),
                                m.shape.w * Float(m.stamp.core) / Float(m.stamp.pixels[3]))
            }
            let delta=size(a)-size(b)
            precondition(abs(delta.x) < 0.00001 && abs(delta.y) < 0.00001)
            sourceChanges += 1
        }
        if seed == 143 && hasTrackProfiles {
            precondition(old.values.contains{$0.stamp.id == "scratch-532"})
            precondition(!new.contains{$0.stamp.id == "scratch-532"})
        }
    }
}
precondition(hasTrackProfiles ? sourceChanges > 0 : sourceChanges == 0)
print("PASS: 1280 seeded format comparisons; \(sourceChanges) bright Super 8 source substitutions only; physical dimensions, angle, opacity and other marks unchanged.")

var shouldered = 0
for f in FilmFrame.all {
    for seed in UInt32(112)..<UInt32(176) {
        let a = layout(f, seed, nil, 1.5, cleanliness: .standard, scratchSelection: true)
        let b = layout(f, seed, nil, 1.5, cleanliness: .standard, scratchSelection: true, shoulder: 0.12)
        if f.id != "Super 8" { precondition(a == b); continue }
        precondition(a.count == b.count)
        precondition(a.filter{$0.category != "scratch"} == b.filter{$0.category != "scratch"})
        let baseline = Dictionary(uniqueKeysWithValues:a.filter{$0.category=="scratch"}.map{($0.center,$0)})
        for m in b where m.category=="scratch" {
            let p=baseline[m.center]!
            precondition(m.optics == p.optics && m.shape == p.shape && m.atlas == p.atlas)
            if m.optics.x > 0 {
                precondition(m.scan.z == 0.12 && p.scan.z == 0)
                shouldered += 1
            } else { precondition(m == p) }
        }
    }
}
precondition(shouldered > 0)
print("PASS: 640 gauge/seed comparisons; only \(shouldered) bright Super 8 scratch marks receive a shoulder; geometry and other marks match.")

var debrisWithResponse = 0
for f in FilmFrame.all {
    for seed in UInt32(112)..<UInt32(176) {
        for tier in FilmDamageSettings.Cleanliness.allCases {
            let a = layout(f, seed, nil, 1.5, cleanliness: tier, shadowDebrisMix: 0)
            let b = layout(f, seed, nil, 1.5, cleanliness: tier, shadowDebrisMix: 0.68)
            if f.id != "Super 8" { precondition(a == b); continue }
            precondition(a.count == b.count)
            let previous = Dictionary(uniqueKeysWithValues: a.map { ($0.center, $0) })
            for m in b {
                let p = previous[m.center]!
                precondition(m.shape == p.shape && m.optics == p.optics && m.atlas == p.atlas)
                precondition(m.scan.x == p.scan.x && m.scan.y == p.scan.y && m.scan.z == p.scan.z)
                if m.scan.w > 0 {
                    precondition(m.category == "dust" && m.optics.x > 0 && m.scan.w <= 0.68)
                    debrisWithResponse += 1
                } else { precondition(m == p) }
            }
        }
    }
}
precondition(debrisWithResponse > 0)
print("PASS: 1920 format/tier/seed comparisons; only selected bright Super 8 debris has the scene response.")

// In a positive scan, changing the mix of light absorption and scatter must
// not restamp or reseed the film. Check all supported physical gate IDs.
var reversalChanged = 0
var reversalLayouts = 0
for frame in FilmFrame.all + extraGates {
    for seed in UInt32(106)..<UInt32(138) {
        for c in FilmDamageSettings.Cleanliness.allCases {
            let before = layout(frame, seed, nil, 1.4, cleanliness: c,
                                super8Look: .shapeAndOptics, shoulder: 0.12, shadowDebrisMix: 0.68)
            let after = layout(frame, seed, nil, 1.4, cleanliness: c,
                               super8Look: .shapeAndOptics, shoulder: 0.12, shadowDebrisMix: 0.68,
                               reversalBrightFraction: 0.34)
            if frame.id != "Super 8" {
                precondition(before == after)
                continue
            }
            let dustBefore = before.filter { $0.category == "dust" }
            let dustAfter = after.filter { $0.category == "dust" }
            precondition(before.subtracting(dustBefore) == after.subtracting(dustAfter))
            let corresponding = Dictionary(uniqueKeysWithValues: dustAfter.map { ($0.center, $0) })
            precondition(dustBefore.count == dustAfter.count)
            for orig in dustBefore {
                let new = corresponding[orig.center]!
                precondition(orig.shape == new.shape && orig.atlas == new.atlas)
                precondition(orig.scan.x == new.scan.x && orig.scan.y == new.scan.y &&
                             orig.scan.z == new.scan.z && orig.optics.z == new.optics.z &&
                             orig.optics.w == new.optics.w)
                if orig != new {
                    reversalChanged += 1
                    precondition(orig.optics.x > 0 && new.optics.x == 0)
                    precondition(new.optics.y == orig.optics.y * 0.76 && new.scan.w == 0)
                }
            }
            reversalLayouts += 1
        }
    }
}
precondition(reversalChanged > 0)
print("PASS: \(reversalLayouts) Super 8 reversal layouts retain exact material, shape and position; \(reversalChanged) dust marks switch polarity; all other gates, fibers and tracks unchanged.")


// Gate area, not the short-side bucket or landscape orientation, determines
// how much of the unchanged small-gate dust reservoir Custom can see.
precondition(FilmDamagePlan.customDustBudget(areaMM2: 4 * (4.0 / 3), reservoir: 215) == 29)
precondition(FilmDamagePlan.customDustBudget(areaMM2: 16, reservoir: 215) == 86)
precondition(FilmDamagePlan.customDustBudget(areaMM2: 77, reservoir: 215) == 215)
precondition(FilmDamagePlan.customDustBudget(areaMM2: 864, reservoir: 520) == 520)
for (w,h) in [(4.0,4.0), (4.0,4.0/3), (4.0/3,4.0), (24.0,36.0), (200.0,50.0)] {
    let frame = FilmFrame(id:"Custom", short:min(w,h), long:max(w,h), isCine:false)
    for seed in [UInt32(172), UInt32(327), UInt32(604)] {
        let old = layout(frame, seed, nil, w/h, uprightAspect: w/h)
        let new = layout(frame, seed, nil, w/h, cleanliness: .moreTraces, uprightAspect: w/h)
        precondition(new.isSubset(of: old))
        precondition(new.filter { $0.category != "dust" } == old.filter { $0.category != "dust" })
        let reservoir = old.filter { $0.category == "dust" }.count
        let expected = FilmDamagePlan.customDustBudget(areaMM2: Float(w*h), reservoir: reservoir)
        precondition(new.filter { $0.category == "dust" }.count == expected)
    }
}
print("PASS: Custom area budgeting keeps exact retained dust, exact fibres/tracks and rotates independently of the tier; fresh defaults are Standard and missing legacy tier stays nil.")

precondition(FilmDamagePlan.customBrightTrackShoulder(areaMM2: 16, minimum: 0.12) == 0.12)
precondition(FilmDamagePlan.customBrightTrackShoulder(areaMM2: 20, minimum: 0.12) > 0.12)
precondition(FilmDamagePlan.customBrightTrackShoulder(areaMM2: 24, minimum: 0.12) == 0)
var tinyBrightTracks = 0
let tinyFrame = FilmFrame(id:"Custom", short:4.0/3, long:4, isCine:false)
for seed in UInt32(170)...UInt32(202) {
    let a = layout(tinyFrame, seed, nil, 3, cleanliness: .standard, uprightAspect: 3)
    let b = layout(tinyFrame, seed, nil, 3, cleanliness: .standard, shoulder: 0.12, uprightAspect: 3)
    let c = layout(tinyFrame, seed, nil, 3, shoulder: 0.12, uprightAspect: 3)
    let orig = Dictionary(uniqueKeysWithValues:a.map { ($0.center, $0) })
    precondition(b.count == a.count)
    for mark in b {
        let p = orig[mark.center]!
        if mark == p { continue }
        precondition(mark.category == "scratch" && p.optics.x > 0 && mark.scan.z == 0.12)
        precondition(mark.shape == p.shape && mark.optics == p.optics && mark.atlas == p.atlas)
        tinyBrightTracks += 1
    }
    precondition(c.allSatisfy { $0.scan.z == 0 })
}
precondition(tinyBrightTracks > 0)
print("PASS: \(tinyBrightTracks) sub-Super-8 Custom bright tracks share the existing optical roll-off, without changing media, geometry or legacy sidecars.")
