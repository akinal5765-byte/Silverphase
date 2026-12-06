#if SILVERPHASE_FILM_DAMAGE_LAB
import Foundation
import Metal

enum FilmDamageAtlasVersion: String, Codable, Equatable, Sendable {
    case legacy = "FilmDamageV06"
    case screened = "FilmDamageScreened"
    case unified = "FilmDamageUnified"
}

/// One allocator per Paste Settings operation, shared by every destination.
/// Placement is photo-local: never reuse the copied seed, the destination's
/// previous seed, or a seed already issued by this batch.
struct FilmDamagePasteSeeds {
    private var used: Set<UInt32>

    init(excluding seeds: [UInt32] = []) {
        used = Set(seeds)
    }

    mutating func next(avoiding oldSeed: UInt32) -> UInt32 {
        var seed = UInt32.random(in: 1...UInt32.max)
        while seed == oldSeed || !used.insert(seed).inserted {
            seed = seed == .max ? 1 : seed + 1
        }
        return seed
    }
}

struct FilmDamageSettings: Equatable, Codable, Sendable {
    var dust = false
    var scratches = false
    var seed: UInt32 = 125
    var direction = 0
    // Optional on disk so pre-trial recipes decode without changing their look.
    var densityTrial: Int? = nil
    enum Cleanliness: Int, Codable, CaseIterable, Sendable {
        case clean, standard, moreTraces

        func dustLimit(_ total: Int) -> Int {
            switch self {
            case .clean: max(1, total / 5)
            case .standard: max(1, total * 2 / 5)
            case .moreTraces: total
            }
        }

        func fiberLimit(_ total: Int) -> Int {
            switch self {
            case .clean: max(1, total * 2 / 5)
            case .standard: max(1, total * 7 / 10)
            case .moreTraces: total
            }
        }
    }
    // Fresh edits use Standard, not the legacy full-density look.
    // A missing field in an older sidecar still decodes as nil.
    var scanCleanliness: Cleanliness? = .standard
    var atlasVersion: FilmDamageAtlasVersion? = nil
    // Both layers share a placement seed. Editing a dormant layer must not
    // move the other one; applying an active layer asks for a new pattern.
    func requiresNewPlacement(pastesDustSettings: Bool, pastesScratchSettings: Bool) -> Bool {
        (dust && pastesDustSettings) || (scratches && pastesScratchSettings)
    }

    var effectiveAtlasVersion: FilmDamageAtlasVersion { atlasVersion ?? .legacy }
    var effectiveDensityTrial: Int { min(2, max(0, densityTrial ?? 0)) }
}

struct DamageAtlasCatalog: Decodable {
    struct Stamp: Decodable {
        let id: String
        let category: String
        let pixels: [Int]
        let visible: Int
        let core: Double
        let opticalCorePixels: Double?
        let coverageP90: Double?
        let roundCore: Double?
        let trackCoreMedian: Double?
        let trackCoreP90: Double?
        var emphaticBrightTrack: Bool {
            guard let mid = trackCoreMedian, let high = trackCoreP90, high > 0 else { return false }
            return mid >= 0.68 || (mid >= 0.52 && high >= 0.60 && mid/high >= 0.81)
        }
    }
    let width: Int
    let height: Int
    let stamps: [Stamp]

    func valid(for version: FilmDamageAtlasVersion = .legacy) -> Bool {
        let expected: [String: Int] = switch version {
        case .legacy: ["dust": 168, "hair-fiber": 125, "scratch": 81]
        case .screened: ["dust": 85, "hair-fiber": 142, "scratch": 66]
        case .unified: ["dust": 90, "hair-fiber": 144, "scratch": 90]
        }
        return (1...8192).contains(width) && (1...8192).contains(height)
        && Dictionary(grouping: stamps, by: \.category).mapValues { $0.count } == expected
        && Set(stamps.map(\.id)).count == stamps.count
        && Set(stamps.map(\.category)) == ["dust","hair-fiber","scratch"]
        && stamps.allSatisfy { s in
            let p=s.pixels
            guard p.count == 4, p[0] >= 0, p[1] >= 0, p[2] > 0, p[3] > 0,
                  p[2] <= width, p[3] <= height else { return false }
            return p[0] <= width-p[2] && p[1] <= height-p[3] && s.visible > 0
        }
    }
}

// Experimental positive-scan tuning in physical millimetres. A darker or
// larger particle is not a new stock property. Keep the accepted conservative
// 135 sampling as the shared baseline; optically detectable polygons in heavily
// damaged scans include halos and do not set a default particle density.
enum FilmDamageSize {
    static func dustMM(gaussian: Float, bright: Bool) -> Float {
        let sample = min(0.12, max(0.009, 0.028 * exp(0.62 * gaussian)))
        let knee: Float = 0.035
        guard sample > knee else { return sample }
        let span: Float = (bright ? 0.065 : 0.085) - knee
        return knee + span * (1 - exp(-(sample - knee) / span))
    }

    static func fiberMM(unit: Float, rare: Bool) -> Float {
        0.055 + ((rare ? 0.30 : 0.20) - 0.055) * unit
    }

    static func scratchLengthMM(unit: Float) -> Float {
        // Long tracks are uncommon. A track can clip the frame; it does not
        // get shortened/reseeded when the editor crop or output size changes.
        unit < 0.90 ? 0.32 + 1.28 * (unit / 0.90)
                    : 1.60 + 2.50 * ((unit - 0.90) / 0.10)
    }

    static func scratchCoreMM(unit: Float) -> Float {
        0.0055 + 0.0085 * unit
    }
}

struct FilmDamagePlan: Equatable {
    let settings: FilmDamageSettings
    let format: String
    let longMM: Double
    var uprightAspect: Double? = nil // original orientation, before editor crop/rotation
    var restrained135 = true // debug comparison can temporarily leave highlights unchanged
    var scanned135: ScanPolarity? = nil
    var observedSuper8Fibers = false
    var revisedDustCalibration = true
    var super8DustLook: Super8DustLook = .baseline
    var selectModulatedBrightTracks = false
    // An opt-in soft shoulder for bright Super 8 scratch scatter only.
    // This is a working-space response, not a hard limit on output codes.
    var super8BrightTrackShoulder: Float = 0
    var super8ShadowDebrisMix: Float = 0
    // Optional only for a known colour-positive scan. Geometry is sampled first.
    var super8ReversalBrightDustFraction: Float? = nil
    // Shared accepted scan response. The desktop proof harness can still
    // override these knobs for comparisons; ordinary lab renders share them.
    static let calibratedSuper8TrackShoulder: Float = 0.12
    static let calibratedSuper8ShadowDebrisMix: Float = 0.68
    static let calibratedSuper8ReversalBrightDustFraction: Float = 0.34
    enum Super8DustLook: String { case baseline, shape, shapeAndOptics }

    enum ScanPolarity: Equatable { case colorNegative, colorReversal }

    // Thresholded FILM-R compact marks, equal-frame quartile aggregation.
    // The values constrain this test, not population frequencies of all marks.
    static func scanAnchors(_ polarity: ScanPolarity, bright: Bool) -> SIMD3<Float> {
        switch (polarity,bright) {
        case (.colorNegative,true): .init(0.185,0.406,0.735)
        case (.colorNegative,false): .init(0.4695,0.561,0.6485)
        case (.colorReversal,true): .init(0.077,0.144,0.370)
        case (.colorReversal,false): .init(0.442,0.567,0.666)
        }
    }
    static func scanCore(_ quantile: Float, _ t: SIMD3<Float>) -> Float {
        if quantile < 0.25 { return t.x*(0.50+2*quantile) }
        if quantile < 0.50 { return t.x+(t.y-t.x)*(quantile-0.25)*4 }
        if quantile < 0.75 { return t.y+(t.z-t.y)*(quantile-0.50)*4 }
        return t.z+(min(0.90,t.z+0.18)-t.z)*(quantile-0.75)*4
    }

    private static let super8DustReservoir = 125
    private static let regular16DustReservoir = 215
    private static var super8AreaMM2: Float {
        let f = FilmFrame.named("Super 8")
        return Float(f.short * f.long)
    }

    static func customDustBudget(areaMM2: Float, reservoir: Int) -> Int {
        // A very small physical Custom gate samples less of the dust field.
        // Anchor to the existing Super 8 / regular 16 reservoirs, not display
        // pixels, so rotating or resizing output cannot create marks.
        let regular16 = FilmFrame.named("16mm")
        let super8Area = Self.super8AreaMM2
        let regular16Area = Float(regular16.short * regular16.long)
        guard areaMM2 < regular16Area else { return reservoir }
        let small = Float(super8DustReservoir), medium = Float(regular16DustReservoir)
        let budget: Float
        if areaMM2 <= super8Area {
            budget = small * areaMM2 / super8Area
        } else {
            budget = small + (medium-small) * (areaMM2-super8Area) / (regular16Area-super8Area)
        }
        return min(reservoir, max(5, Int(budget.rounded())))
    }

    static func customBrightTrackShoulder(areaMM2: Float, minimum: Float) -> Float {
        // Only a sub-Super-8 Custom aperture needs the same highlight safeguard
        // as Super 8. It reached conspicuous solid lines in whole-frame testing.
        // 16 mm² is the square at the UI's 4 mm minimum long edge. Fade to a
        // knee beyond an entire display range, then turn the safeguard off.
        let anchor = Self.super8AreaMM2
        guard minimum > 0, areaMM2 < anchor else { return 0 }
        let a = max(0, (areaMM2-16) / (anchor-16))
        return minimum + (4-minimum) * a*a*a
    }

    static func foldClusterCoordinate(_ value: Float) -> Float {
        // The bounded jitter spans less than the inset interval width.
        // Fold only the out-of-bounds portion, consuming no new random values.
        let lower: Float = 0.009, upper: Float = 0.991
        if value < lower { return lower + (lower - value) }
        if value > upper { return upper - (value - upper) }
        return value
    }

    struct Mark {
        var shape: SIMD4<Float>  // center and local half-extents, all in mm
        var optics: SIMD4<Float> // target, opacity, edge response, angle
        var atlas: SIMD4<Float> = .zero // normalized top/left and extent
        var scan: SIMD4<Float> = .zero // footprint (x), focal slope (y), bright-track shoulder (z), shadow debris mix (w)
    }
    struct Spec {
        var gate = SIMD2<Float>(1, 1)
        var enabled: UInt32 = 0
        var pad: UInt32 = 0
    }
    struct Grid {
        let spec: Spec
        let marks: [Mark]
        let cells: [SIMD2<UInt32>]
    }
    private struct Random {
        var n: UInt32
        mutating func unit() -> Float {
            n &+= 0x9e3779b9
            var x = n
            x = (x ^ (x >> 16)) &* 0x85ebca6b
            x = (x ^ (x >> 13)) &* 0xc2b2ae35
            return Float((x ^ (x >> 16)) >> 8) / 16_777_216
        }
        mutating func gaussian() -> Float {
            sqrt(-2 * log(max(1e-6,unit()))) * cos(2 * .pi * unit())
        }
        mutating func shuffle(_ array: inout [Int]) {
            guard array.count > 1 else { return }
            for i in stride(from:array.count-1,through:1,by:-1) {
                array.swapAt(i,min(i,Int(unit()*Float(i+1))))
            }
        }
    }

    func grid(aspect: Double, atlas: DamageAtlasCatalog) -> Grid {
        let a = max(0.1,min(10,uprightAspect ?? aspect))
        let mm = max(0.2,min(200,longMM))
        let w = Float(mm * min(1,a)), h = Float(mm / max(1,a)), short=min(w,h)
        var marks:[Mark]=[]
        let key = format.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        var dust=Random(n:settings.seed ^ key ^ 0x3982ABC2)
        var fibers=Random(n:settings.seed ^ key ^ 0xE3073112)
        var scratch=Random(n:settings.seed ^ key ^ 0x058714EC)
        let s8=format=="Super 8"
        let small=s8 || short < 10
        let density=s8 ? Self.super8DustReservoir : short < 10 ? Self.regular16DustReservoir : short < 27 ? 420 : short < 49 ? 520 : 570
        // Only an explicit tier opts a legacy Custom recipe into the area
        // budget. The underlying RNG reservoir is unchanged, so each
        // retained particle keeps its original shape, position and strength.
        let dustBudget = format == "Custom" ? Self.customDustBudget(areaMM2: w*h, reservoir: density) : density
        let useScreened = settings.effectiveAtlasVersion != .legacy
        // Expanding the library adds variety, not more dust per photograph.
        let cappedBudget = useScreened ? min(dustBudget, 85, atlas.stamps.lazy.filter { $0.category == "dust" }.count) : dustBudget
        let candidateLimit = settings.scanCleanliness?.dustLimit(cappedBudget) ??
            (format=="135" ? [density, density/5, density*2/5][settings.effectiveDensityTrial] : density)
        let fiberCount=s8 ? 4 : short < 10 ? 5 : short < 27 ? 6 : 7
        let fiberLimit = settings.scanCleanliness?.fiberLimit(fiberCount) ?? fiberCount
        // Stable independent ranks preserve all surviving geometry and optics.
        func selected(_ total: Int, _ count: Int, salt: UInt32) -> Set<Int> {
            var order = Array(0..<total)
            if count < total {
                var rng = Random(n:settings.seed ^ key ^ salt)
                rng.shuffle(&order)
            }
            return Set(order.prefix(count))
        }
        let visibleCandidates = selected(density, useScreened ? min(candidateLimit, cappedBudget) : candidateLimit, salt: 0x3DE7B469)
        let visibleFibers = selected(fiberCount, fiberLimit, salt: 0x6A10EB59)
        var scanResponse = Random(n:settings.seed ^ key ^ 0x2B66E588)
        var fiberResponse = Random(n:settings.seed ^ key ^ 0x798DE157)
        let wAtlas=Float(atlas.width),hAtlas=Float(atlas.height)
        func place(_ stamp:DamageAtlasCatalog.Stamp,_ u:Float,_ v:Float,_ extent:Float,
                   _ angle:Float,_ alpha:Float,_ target:Float,_ rim:Float,_ coreMM:Float?=nil, scanRadiusMM: Float=0, focalSlope: Float=0, brightTrackShoulder: Float=0, shadowDebrisMix: Float=0) {
            let r=stamp.pixels
            let scale=extent/Float(stamp.visible)
            // Every scratch mask is packed along x. Its y scale comes from
            // measured mask line core, not the along-track span or its padding.
            let crossScale = coreMM.map { $0 / max(1, Float(stamp.core)) } ?? scale
            marks.append(.init(shape:.init(u*w,v*h,Float(r[2])*scale*0.5,Float(r[3])*crossScale*0.5),
                  optics:.init(target,alpha,rim,angle),
                  atlas:.init(Float(r[0])/wAtlas,Float(r[1])/hAtlas,Float(r[2])/wAtlas,Float(r[3])/hAtlas),scan:.init(scanRadiusMM,focalSlope,brightTrackShoulder,shadowDebrisMix)))
        }
        if settings.dust {
            let specks=atlas.stamps.filter{$0.category=="dust"}
            var order=Array(specks.indices);dust.shuffle(&order)
            var screenedAssignments: [Int: Int] = [:]
            if useScreened {
                let positions = selected(density, cappedBudget, salt: 0x3DE7B469).sorted()
                screenedAssignments = Dictionary(uniqueKeysWithValues: zip(positions, order))
            }
            // A small pool of compact but non-circular contours from the same
            // local atlas. Sort order is fixed; selection never consumes dust RNG.
            let irregular = s8 && super8DustLook != .baseline ? specks.filter {
                let round = $0.roundCore ?? 0
                return round >= 0.17 && round <= 0.43 && $0.pixels[2] > 5 && $0.pixels[3] > 5
            } : []
            let groups=(0..<6).map { _ in SIMD2<Float>(dust.unit(),dust.unit()) }
            for i in 0..<density {
                if i>0 && i%order.count==0 { dust.shuffle(&order) }
                var u=dust.unit(),v=dust.unit()
                let clusterDraw = dust.unit()
                if clusterDraw < 0.68 {
                    let c=groups[min(groups.count-1,Int(dust.unit()*Float(groups.count)))]
                    let du = dust.gaussian(), dv = dust.gaussian()
                    if format == "135" && revisedDustCalibration {
                        // Keep irregular clusters, but spread their weighted
                        // tails and return some candidates to ambient dust.
                        // Always consume the old draws so stamp identity,
                        // all other mark properties and other layers are stable.
                        if clusterDraw < 0.52 {
                            u=Self.foldClusterCoordinate(c.x+0.125*du)
                            v=Self.foldClusterCoordinate(c.y+0.175*dv)
                        }
                    } else {
                        u=Self.foldClusterCoordinate(c.x+0.11*du)
                        v=Self.foldClusterCoordinate(c.y+0.16*dv)
                    }
                }
                let sizePick=dust.gaussian()
                let polarityRank = dust.unit()
                let bright = polarityRank < 0.74 // canonical sizing/shape, independent of rendering
                let dim=FilmDamageSize.dustMM(gaussian:sizePick,bright:bright)
                var opacity=0.24+0.76*dust.unit()*(0.7+0.3*dust.unit())
                if small && bright && dim/w>0.006 { opacity*=0.8 }
                if format=="135" && restrained135 && bright && dim>0.035 {
                    // Spare small flecks and dark dust. Largest bright specks
                    // taper gently to at most 20% lower opacity.
                    opacity *= 1 - 0.20 * min(1, (dim - 0.035) / 0.026)
                }
                let stamp=specks[screenedAssignments[i] ?? order[i%order.count]]
                var target: Float=bright ? 0.96 : 0
                if format=="135", let observed=scanned135, let coverage=stamp.coverageP90 {
                    // New polarity/contrast draws are isolated. Existing positions,
                    // physical sizes, shapes and angle RNG never change.
                    let raised=scanResponse.unit() < (observed == .colorNegative ? 0.8829 : 0.0717)
                    let core=Self.scanCore(scanResponse.unit(),Self.scanAnchors(observed,bright:raised))
                    opacity=min(0.95,core/max(0.12,Float(coverage))*min(1,opacity/0.48))
                    target=raised ? 0.96 : 0
                }
                let angle=dust.unit()*2 * .pi
                let rim: Float=dust.unit()<0.22 ? (dust.unit()<0.5 ? 1 : -1) : 0
                var fittedExtent = dim
                var dustRadius: Float = 0
                var chosenStamp = stamp
                var focalSlope: Float = 0
                if s8 && revisedDustCalibration && bright, let roundCore = stamp.roundCore {
                    // Only the large, bright and round core tail. Preserve
                    // wispy/irregular debris, dark particles and hard cores
                    // on other stamps. This does not delete any candidates.
                    let rounded = min(1, max(0, (Float(roundCore) - 0.37) / 0.45))
                    let large = min(1, max(0, (dim - 0.026) / 0.027))
                    let weight = rounded * large
                    opacity *= 1 - 0.46 * weight
                    fittedExtent *= 1 - 0.12 * weight
                    dustRadius = 0.0028 * weight
                    if !useScreened, super8DustLook != .baseline, roundCore >= 0.49, dim >= 0.032,
                       let coverage = stamp.coverageP90, !irregular.isEmpty {
                        // Match the response of the core before substituting
                        // its perimeter. Keep size, center, orientation, alpha
                        // and RNG trajectory independent from this shape choice.
                        let candidates = irregular.sorted { l, r in
                            let dl=abs((l.coverageP90 ?? 0) - coverage)
                            let dr=abs((r.coverageP90 ?? 0) - coverage)
                            return dl == dr ? l.id < r.id : dl < dr
                        }
                        var morphology = Random(n:settings.seed ^ key ^ (UInt32(i) &* 0x9E3779B9) ^ 0xAEC2F4CC)
                        let pool = min(6,candidates.count)
                        chosenStamp = candidates[min(pool-1,Int(morphology.unit()*Float(pool)))]
                        if super8DustLook == .shapeAndOptics {
                            let sign: Float = morphology.unit() < 0.5 ? -1 : 1
                            focalSlope = sign * (0.48 + 0.40 * morphology.unit())
                            dustRadius = max(dustRadius,0.0027 + 0.0015 * weight)
                        }
                    }
                }
                if visibleCandidates.contains(i) {
                    // Larger bright debris is the tail that reads as clean white
                    // material on deep shadows. Keep fine dust, dark marks and
                    // fibers independent; the rest of the roll is unchanged.
                    let sizeWeight = min(1, max(0, (dim - 0.012) / 0.026))
                    var renderedBright = bright
                    if s8, let fraction = super8ReversalBrightDustFraction, bright,
                       polarityRank >= fraction {
                        // A direct-positive scan can resolve dust as attenuation.
                        // Keep this a mixed population; neither all-dark nor all-bright.
                        // Converted footprints stay the same, and attenuation is
                        // independent of the pre-existing strongest dark debris.
                        renderedBright = false
                        target = 0
                        opacity *= 0.76
                    }
                    let mix = s8 && renderedBright ? super8ShadowDebrisMix * sizeWeight : 0
                    place(chosenStamp,u,v,fittedExtent,angle,opacity,target,rim,
                          scanRadiusMM:dustRadius,focalSlope:focalSlope,shadowDebrisMix:mix)
                }
            }
            let hair=atlas.stamps.filter{$0.category=="hair-fiber"}
            var fiberOrder=Array(hair.indices);fibers.shuffle(&fiberOrder)
            for i in 0..<fiberCount {
                let u=fibers.unit(),v=fibers.unit(),rare=fibers.unit()<0.09
                let len=FilmDamageSize.fiberMM(unit:fibers.unit(),rare:rare)
                let rim:Float = fibers.unit()<0.22 ? 1 : 0
                let angle=fibers.unit()*2 * .pi
                let strength=0.24+0.55*fibers.unit()
                let bright=fibers.unit()<0.65
                let taper: Float = format=="135" && restrained135 && bright
                    ? 1 - 0.14 * min(1, max(0, (len - 0.11) / 0.11)) : 1
                let stamp=hair[fiberOrder[i]]
                var radius: Float=0
                if s8 && observedSuper8Fibers, let corePixels=stamp.opticalCorePixels {
                    let widths: [Float]=[0.01410,0.01794,0.01935,0.02378,0.03157]
                    let measured=widths[min(widths.count-1,Int(fiberResponse.unit()*Float(widths.count)))]
                    let current=len*Float(corePixels)/Float(stamp.visible)
                    let sigma=min(0.0045,0.36*sqrt(max(0,measured*measured-current*current))/2.355)
                    radius=sigma*sqrt(2)
                }
                if visibleFibers.contains(i) {
                    place(stamp,u,v,len,angle,bright ? 0.75*strength*taper : strength,bright ? 0.96 : 0,rim,
                          scanRadiusMM:radius)
                }
            }
        }
        if settings.scratches {
            let pool=atlas.stamps.filter{$0.category=="scratch"}
            let q=scratch.unit(),count=q<0.17 ? 0 : q<0.58 ? 1 : q<0.91 ? 2 : 3
            // 135 full-frame still transport follows the long axis of the upright
            // original: turn the camera for a portrait and the axis turns too.
            // Geometry mapping handles subsequent crop/rotation, never reseed here.
            let autoVertical = format=="135" ? a < 0.999 : FilmFrame.named(format).isCine
            let vertical=settings.direction==2 || (settings.direction==0 && autoVertical)
            let angle:Float=vertical ? .pi/2 : 0
            var used=Set<String>()
            var chosen: [(stamp:DamageAtlasCatalog.Stamp,u:Float,v:Float,length:Float,core:Float,
                          bright:Bool,alpha:Float,rim:Float)] = []
            func ratioError(_ stamp: DamageAtlasCatalog.Stamp, _ target: Float) -> Float {
                abs(log((Float(stamp.visible)/max(1,Float(stamp.core))) / target))
            }
            for _ in 0..<count {
                let u=0.035+0.93*scratch.unit(),v=0.095+0.81*scratch.unit()
                let len=FilmDamageSize.scratchLengthMM(unit:scratch.unit())
                let core=FilmDamageSize.scratchCoreMM(unit:scratch.unit())
                let bright=scratch.unit()>=0.65
                let target = len/core
                var ranked: [(stamp: DamageAtlasCatalog.Stamp, error: Float)] = []
                for candidate in pool where !used.contains(candidate.id) {
                    ranked.append((candidate,ratioError(candidate,target)))
                }
                ranked.sort { l,r in
                    if l.error == r.error { return l.stamp.id < r.stamp.id }
                    return l.error < r.error
                }
                let j=min(5,Int(scratch.unit()*6)), z=ranked[j].stamp
                used.insert(z.id)
                let alpha=(0.56+0.38*scratch.unit())*(bright ? (s8 ? 0.50 : small ? 0.58 : 0.67) : 0.85)
                let rim:Float=scratch.unit()<0.12 ? 1 : 0
                chosen.append((z,u,v,len,core,bright,alpha,rim))
            }
            let brightTrackShoulder = s8 ? super8BrightTrackShoulder :
                (format == "Custom" && settings.scanCleanliness != nil
                 ? Self.customBrightTrackShoulder(areaMM2: w*h, minimum: super8BrightTrackShoulder) : 0)
            for mark in chosen {
                var stamp=mark.stamp
                if selectModulatedBrightTracks && s8 && mark.bright && stamp.emphaticBrightTrack {
                    // Keep geometry and optical response from the original draw.
                    // Match another real mask from the same procedural atlas;
                    // it must have a less uniformly bright core along the track.
                    // Reserving original selections keeps every other mark stable.
                    let target = mark.length/mark.core
                    let maxError = max(0.26, min(0.42, ratioError(stamp,target)+0.12))
                    let candidates = pool.compactMap { candidate -> (DamageAtlasCatalog.Stamp, Double)? in
                        guard !used.contains(candidate.id), let mid=candidate.trackCoreMedian,
                              let high=candidate.trackCoreP90, high > 0, mid >= 0.24 && mid <= 0.50,
                              high <= 0.75, mid/high <= 0.84 else { return nil }
                        let error=ratioError(candidate,target)
                        guard error<=maxError else { return nil }
                        let score=Double(error) + 0.6*abs(mid-0.41) + 0.20*abs(mid/high-0.68)
                        return (candidate,score)
                    }
                    if let ranked=candidates.min(by: {
                        $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1
                    }) {
                        stamp=ranked.0
                        used.insert(stamp.id)
                    }
                }
                let shoulder = mark.bright ? brightTrackShoulder : 0
                place(stamp,mark.u,mark.v,mark.length,angle,mark.alpha,mark.bright ? 0.96 : 0,mark.rim,mark.core,
                      brightTrackShoulder: shoulder)
            }
        }
        var tiled=[[Mark]](repeating:[],count:256)
        for m in marks {
            let c=abs(cos(m.optics.w)), s=abs(sin(m.optics.w))
            let rx=c*m.shape.z+s*m.shape.w+0.003+m.scan.x
            let ry=s*m.shape.z+c*m.shape.w+0.003+m.scan.x
            func e(_ c:Float,_ side:Float,_ reach:Float)->ClosedRange<Int> {
                let q=Float(16)/side
                return max(0,min(15,Int(floor((c-reach)*q))-1))...max(0,min(15,Int(floor((c+reach)*q))+1))
            }
            for j in e(m.shape.y,h,ry) { for i in e(m.shape.x,w,rx) { tiled[j*16+i].append(m) } }
        }
        var flat:[Mark]=[];var cells:[SIMD2<UInt32>]=[]
        for b in tiled { cells.append(.init(UInt32(flat.count),UInt32(b.count)));flat.append(contentsOf:b) }
        return .init(spec:.init(gate:.init(w,h),enabled:flat.isEmpty ? 0 : 1),marks:flat,cells:cells)
    }
}
#endif
