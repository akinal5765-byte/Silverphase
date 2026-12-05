#if SILVERPHASE_FILM_DAMAGE_LAB
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// iOS stores these choices alongside the existing per-photo recipe and undo
/// snapshot. Underscore keys are host-only and never cross the engine ABI.
enum MobileFilmDamageRecipe {
    static let dust = "_filmDamageDust"
    static let scratches = "_filmDamageScratches"
    static let cleanliness = "_filmDamageCleanliness"
    static let transport = "_filmDamageTransport"
    static let seed = "_filmDamageSeed"
    static let atlasVersion = "_filmDamageAtlasVersion"
    static func version(_ recipe: [String: WireValue]) -> FilmDamageAtlasVersion {
        if let raw = recipe[atlasVersion]?.stringValue,
           let version = FilmDamageAtlasVersion(rawValue: raw) { return version }
        return [dust, scratches, cleanliness, transport, seed].contains { recipe[$0] != nil } ? .legacy : .unified
    }

    static let defaults: [String: WireValue] = [
        dust: .bool(false), scratches: .bool(false), cleanliness: .string("standard"),
        transport: .string("automatic"), seed: .double(125),
        atlasVersion: .string(FilmDamageAtlasVersion.unified.rawValue),
    ]

    static func settings(_ recipe: [String: WireValue]) -> FilmDamageSettings {
        let seedValue = recipe[seed]?.doubleValue ?? 125
        let safeSeed = seedValue.isFinite && seedValue >= 1 && seedValue <= Double(UInt32.max)
            ? UInt32(seedValue) : 125
        let tier: FilmDamageSettings.Cleanliness
        switch recipe[cleanliness]?.stringValue {
        case "clean": tier = .clean
        case "moreTraces": tier = .moreTraces
        default: tier = .standard
        }
        let direction: Int
        switch recipe[transport]?.stringValue {
        case "horizontal": direction = 1
        case "vertical": direction = 2
        default: direction = 0
        }
        return FilmDamageSettings(dust: recipe[dust]?.boolValue == true,
                                  scratches: recipe[scratches]?.boolValue == true,
                                  seed: safeSeed, direction: direction, scanCleanliness: tier, atlasVersion: version(recipe))
    }

    static func eligible(recipe: [String: WireValue], wire: [String: WireValue],
                         stock: Stock?) -> Bool {
        !MobileFilmGate.presents(recipe)
            && wire["digital_intermediate"]?.boolValue != true
            && (wire["scan_film"]?.boolValue != true || stock?.isPositive == true)
    }

    /// The damage grid works in the upright, uncropped raster's axes.
    /// RAW nativeSize can still be in sensor axes even when outputImage has
    /// already applied EXIF orientation. Match full-resolution dimensions
    /// to the actual raster before using them to remove rounding jitter.
    static func uprightAspect(raster: CGSize, metadata: Double, sensor: Double?) -> Double? {
        guard raster.width.isFinite, raster.height.isFinite,
              raster.width > 0, raster.height > 0 else { return nil }
        let measured = Double(raster.width / raster.height)
        let candidates = [sensor, sensor.map { 1 / $0 }, metadata].compactMap { $0 }
            .filter { $0.isFinite && $0 > 0 && ($0 < 1) == (measured < 1) }
        func relativeError(_ aspect: Double) -> Double {
            abs(log(aspect / measured))
        }
        // A scaled CI raster is rounded to whole pixels. Permit only that
        // scale of discrepancy, not a differently cropped or oriented source.
        let tolerance = 1.25 / Double(min(raster.width, raster.height))
        if let nearest = candidates.min(by: { relativeError($0) < relativeError($1) }),
           relativeError(nearest) <= tolerance {
            return nearest
        }
        return measured
    }

    static func plan(recipe: [String: WireValue], wire: [String: WireValue],
                     uprightAspect: Double, stock: Stock?) -> FilmDamagePlan? {
        let settings = settings(recipe)
        guard settings.dust || settings.scratches, eligible(recipe: recipe, wire: wire, stock: stock),
              uprightAspect.isFinite, uprightAspect > 0 else { return nil }
        let format = recipe["_filmFrame"]?.stringValue ?? "135"
        // A regular process can opt to rescale the grain to a crop. Damage
        // belongs to the original exposed gate and must not grow/reseed.
        let length = recipe["_sideLengthMM"]?.doubleValue ?? 24
        let ratio = recipe["_filmSide"]?.stringValue == "long" ? 1 : max(uprightAspect, 1 / uprightAspect)
        let explicitLong = (recipe["_filmFrame"] == nil && recipe["_filmSide"] == nil)
            ? recipe["film_format_mm"]?.doubleValue : nil
        let long = explicitLong ?? length * ratio
        guard long.isFinite, long > 0 else { return nil }
        let calibratedColour = wire["film_colour_active"]?.boolValue != false
            && stock != nil && stock?.isMonochrome == false
        let isPositive = stock?.isPositive == true
        return FilmDamagePlan(
            settings: settings, format: format, longMM: min(200, max(4, long)), uprightAspect: uprightAspect,
            scanned135: calibratedColour && format == "135" ? (isPositive ? .colorReversal : .colorNegative) : nil,
            observedSuper8Fibers: format == "Super 8", super8DustLook: .shapeAndOptics,
            selectModulatedBrightTracks: true,
            super8BrightTrackShoulder: FilmDamagePlan.calibratedSuper8TrackShoulder,
            super8ShadowDebrisMix: FilmDamagePlan.calibratedSuper8ShadowDebrisMix,
            super8ReversalBrightDustFraction: calibratedColour && isPositive && format == "Super 8"
                ? FilmDamagePlan.calibratedSuper8ReversalBrightDustFraction : nil
        )
    }
}

/// Validate the bundled atlas manifest and byte length before advertising
/// controls. Load pixels lazily
/// on the render actor, not while building the inspector's view hierarchy.
struct MobileFilmDamageSource: Sendable {
    static let bundled = bundledSource(.unified)
    private static let legacy = bundledSource(.legacy)
    private static let screened = bundledSource(.screened)
    static func source(for version: FilmDamageAtlasVersion) -> MobileFilmDamageSource? {
        switch version {
        case .legacy: legacy
        case .screened: screened
        case .unified: bundled
        }
    }

    private static func bundledSource(_ version: FilmDamageAtlasVersion) -> MobileFilmDamageSource? {
        guard let root = Bundle.main.resourceURL?
            .appendingPathComponent(StockCatalog.resourceDirectory)
            .appendingPathComponent(version.rawValue) else { return nil }
        return load(root, version: version)
    }
    let catalogData: Data
    let bytes: URL
    static func load(_ root: URL, version: FilmDamageAtlasVersion = .legacy) -> MobileFilmDamageSource? {
        let bytes = root.appendingPathComponent("atlas.u8")
        guard let data = try? Data(contentsOf: root.appendingPathComponent("atlas.json")),
              let catalog = try? JSONDecoder().decode(DamageAtlasCatalog.self, from: data),
              catalog.valid(for: version),
              let size = try? bytes.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size == catalog.width * catalog.height else { return nil }
        return .init(catalogData: data, bytes: bytes)
    }
}


/// Kept inside MobileEngine's actor. It owns only a small atlas, the current
/// sparse grid, and two reusable row textures; there is never a second
/// full-size GPU image allocating alongside the film renderer.
final class MobileFilmDamageRenderer {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
#if DEBUG
    private let desktopReferencePipeline: MTLComputePipelineState?
#endif
    private let catalog: DamageAtlasCatalog
    private let atlas: MTLTexture
    private struct Binding {
        let plan: FilmDamagePlan
        let aspect: Double
        let spec: FilmDamagePlan.Spec
        let marks: MTLBuffer
        let cells: MTLBuffer
    }
    private var binding: Binding?

    init(device: MTLDevice, library: MTLLibrary, source: MobileFilmDamageSource) throws {
        self.device = device
        let catalog = try JSONDecoder().decode(DamageAtlasCatalog.self, from: source.catalogData)
        self.catalog = catalog
        let data = try Data(contentsOf: source.bytes, options: .mappedIfSafe)
        guard let queue = device.makeCommandQueue(), let function = library.makeFunction(name: "mobileFilmDamageStrip"),
              data.count == catalog.width * catalog.height else { throw Self.failure() }
        self.queue = queue
        pipeline = try device.makeComputePipelineState(function: function)
#if DEBUG
        desktopReferencePipeline = library.makeFunction(name: "filmDamageOutput")
            .flatMap { try? device.makeComputePipelineState(function: $0) }
#endif
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: catalog.width,
                                                                   height: catalog.height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let atlas = device.makeTexture(descriptor: descriptor) else { throw Self.failure() }
        data.withUnsafeBytes { raw in
            if let bytes = raw.baseAddress {
                atlas.replace(region: MTLRegionMake2D(0, 0, catalog.width, catalog.height), mipmapLevel: 0,
                              withBytes: bytes, bytesPerRow: catalog.width)
            }
        }
        self.atlas = atlas
    }

    func apply(_ plan: FilmDamagePlan, to source: CGImage, originalSize: CGSize,
               geometry: MobileGeometry, maximumStripRows: Int = 256,
               useDesktopKernelForChecks: Bool = false) throws -> CGImage {
        try autoreleasepool {
            try Task.checkCancellation()
            let width = source.width, height = source.height
            guard width > 0, height > 0, source.bitsPerComponent == 16, source.bitsPerPixel == 64,
                  source.bytesPerRow >= width * 8, let sourceSpace = source.colorSpace,
                  let bytes = source.dataProvider?.data, let input = CFDataGetBytePtr(bytes),
                  CFDataGetLength(bytes) >= source.bytesPerRow * height else { throw Self.failure() }
            let rowBytes = width * 8
            // Limit each reusable texture to 8 MiB in addition to the row cap.
            var rows = max(1, min(height, max(1, maximumStripRows), (8 * 1_024 * 1_024) / rowBytes))
            var activePipeline = pipeline
#if DEBUG
            if useDesktopKernelForChecks {
                guard rowBytes * height <= 8 * 1_024 * 1_024, let desktopReferencePipeline else { throw Self.failure() }
                activePipeline = desktopReferencePipeline
                rows = height
            }
#endif
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: width,
                                                                       height: rows, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .shared
            guard let inputStrip = device.makeTexture(descriptor: descriptor),
                  let outputStrip = device.makeTexture(descriptor: descriptor) else { throw Self.failure() }
            let aspect = plan.uprightAspect ?? Double(originalSize.width / originalSize.height)
            let binding = try buffers(for: plan, aspect: aspect)
            var geometryUniform = geometry.value.uniform(for: originalSize)
            var spec = binding.spec
            var result = Data(count: rowBytes * height)
            try result.withUnsafeMutableBytes { output in
                guard let destination = output.baseAddress else { throw Self.failure() }
                let w = activePipeline.threadExecutionWidth
                let h = max(1, min(8, activePipeline.maxTotalThreadsPerThreadgroup / w))
                for y in stride(from: 0, to: height, by: rows) {
                    try Task.checkCancellation()
                    let count = min(rows, height - y)
                    let region = MTLRegionMake2D(0, 0, width, count)
                    inputStrip.replace(region: region, mipmapLevel: 0,
                                       withBytes: input.advanced(by: y * source.bytesPerRow), bytesPerRow: source.bytesPerRow)
                    guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { throw Self.failure() }
                    encoder.setComputePipelineState(activePipeline)
                    encoder.setTexture(inputStrip, index: 0)
                    encoder.setTexture(outputStrip, index: 1)
                    encoder.setTexture(atlas, index: 2)
                    encoder.setBytes(&geometryUniform, length: MemoryLayout<Geometry.Uniform>.stride, index: 0)
                    encoder.setBytes(&spec, length: MemoryLayout<FilmDamagePlan.Spec>.stride, index: 1)
                    encoder.setBuffer(binding.marks, offset: 0, index: 2)
                    encoder.setBuffer(binding.cells, offset: 0, index: 3)
                    var viewport = SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(y), UInt32(count))
                    if !useDesktopKernelForChecks {
                        encoder.setBytes(&viewport, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 4)
                    }
                    encoder.dispatchThreads(.init(width: width, height: count, depth: 1),
                                            threadsPerThreadgroup: .init(width: w, height: h, depth: 1))
                    encoder.endEncoding()
                    command.commit()
                    command.waitUntilCompleted()
                    if let error = command.error { throw error }
                    outputStrip.getBytes(destination.advanced(by: y * rowBytes), bytesPerRow: rowBytes, from: region, mipmapLevel: 0)
                }
            }
            guard let provider = CGDataProvider(data: result as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                      bytesPerRow: rowBytes, space: sourceSpace, bitmapInfo: source.bitmapInfo,
                                      provider: provider, decode: nil, shouldInterpolate: source.shouldInterpolate,
                                      intent: source.renderingIntent) else { throw Self.failure() }
            return image
        }
    }

    private func buffers(for plan: FilmDamagePlan, aspect: Double) throws -> Binding {
        if let binding, binding.plan == plan, binding.aspect == aspect { return binding }
        let grid = plan.grid(aspect: aspect, atlas: catalog)
        let records = grid.marks.isEmpty ? [FilmDamagePlan.Mark(shape: .zero, optics: .zero)] : grid.marks
        guard let marks = records.withUnsafeBytes({ input in
            input.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: input.count, options: .storageModeShared) }
        }), let cells = grid.cells.withUnsafeBytes({ input in
            input.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: input.count, options: .storageModeShared) }
        }) else { throw Self.failure() }
        let result = Binding(plan: plan, aspect: aspect, spec: grid.spec, marks: marks, cells: cells)
        binding = result
        return result
    }

    private static func failure() -> MobileFailure {
        MobileFailure.message(TDetached("Film damage could not be rendered", "无法渲染胶片瑕疵", "無法算繪膠片瑕疵"))
    }
}


#if DEBUG
enum MobileFilmDamageChecks {
    static func run() async {
        let report = URL.documentsDirectory.appendingPathComponent("film-damage-report.json")
        let folder = URL.temporaryDirectory.appendingPathComponent("FilmDamageCheck-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var result: [String: Any] = ["passed": false]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try require(MobileFilmDamageSource.bundled != nil && MobileFilmDamageSource.source(for: .legacy) != nil,
                        "Both local lab atlases are required.")
            try require(MobileFilmDamageRecipe.version([:]) == .unified &&
                        MobileFilmDamageRecipe.version([MobileFilmDamageRecipe.atlasVersion: .string(FilmDamageAtlasVersion.screened.rawValue)]) == .screened &&
                        MobileFilmDamageRecipe.version([MobileFilmDamageRecipe.dust: .bool(true)]) == .legacy,
                        "Fresh and legacy recipe atlases must remain distinct.")
            let url = folder.appendingPathComponent("fixture.png")
            let baseWhite = CGColorSpace(name: CGColorSpace.rommrgb)!
            let portrait = CGSize(width: 960, height: 640)
            let img = try plate(width: 960, height: 640, space: baseWhite)
            guard let written = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw MobileFailure.message("Could not open diagnostic fixture.")
            }
            CGImageDestinationAddImage(written, img, nil)
            try require(CGImageDestinationFinalize(written), "Could not save diagnostic fixture.")
            let engine = MobileEngine()
            let oldSensorAspect = 4.0 / 3.0
            for size in [CGSize(width: 3024, height: 4032), .init(width: 1210, height: 1613), .init(width: 515, height: 686)] {
                let upright = MobileFilmDamageRecipe.uprightAspect(raster: size, metadata: 0.75, sensor: oldSensorAspect)
                try require(upright == 0.75, "An EXIF-rotated RAW cannot inherit its landscape sensor's aspect.")
            }
            try require(MobileFilmDamageRecipe.uprightAspect(raster: .init(width: 1613, height: 1210),
                             metadata: 0.75, sensor: oldSensorAspect) == oldSensorAspect,
                         "A landscape raster must not inherit portrait metadata.")
            try require(MobileFilmDamageRecipe.uprightAspect(raster: .init(width: 400, height: 900),
                             metadata: 0.75, sensor: oldSensorAspect) == 400.0 / 900.0,
                         "A genuinely different footprint must not inherit aspect from metadata.")
            let initial: [String: WireValue] = ["_filmFrame": .string("Super 8"), "_filmSide": .string("long"),
                "_sideLengthMM": .double(5.79), "film_stock": .string("kodak_ektachrome_100"),
                "auto_exposure": .bool(false), "grain_active": .bool(true)]
            var on = initial
            on[MobileFilmDamageRecipe.atlasVersion] = .string(FilmDamageAtlasVersion.unified.rawValue)
            on[MobileFilmDamageRecipe.dust] = .bool(true); on[MobileFilmDamageRecipe.scratches] = .bool(true)
            on[MobileFilmDamageRecipe.seed] = .double(172)
            let frames = FilmFrame.all
            var physicalChecks: [String] = []
            for frame in frames {
                var recipe = on
                recipe["_filmFrame"] = .string(frame.id); recipe["_sideLengthMM"] = .double(frame.long)
                let wire = try MobileProcessContract.wire(recipe, aspect: 1.5)
                let stock = wire["film_stock"]?.stringValue.flatMap { StockCatalog.shared.stock($0) }
                let plan = MobileFilmDamageRecipe.plan(recipe: recipe, wire: wire, uprightAspect: 1.5, stock: stock)
                try require(plan?.format == frame.id && plan?.longMM == frame.long && plan?.settings.scanCleanliness == .standard,
                            "Physical gate mismatch: " + frame.id)
                physicalChecks.append(frame.id)
            }
            let wire = try MobileProcessContract.wire(on, aspect: 1.5)
            let def = MobileGeometry()
            let base = try await engine.filmDamageForChecks(img, recipe: initial, wire: wire,
                originalSize: portrait, geometry: def, stripRows: 128)
            try require(base === img, "Disabled pipeline must return the same image without processing it.")
            let effect = try await engine.filmDamageForChecks(img, recipe: on, wire: wire,
                originalSize: portrait, geometry: def, stripRows: 128)
            let replay = try await engine.filmDamageForChecks(img, recipe: on, wire: wire,
                originalSize: portrait, geometry: def, stripRows: 37)
            let effectBytes = try pixels(effect)
            try require(effectBytes != pixels(img) && effectBytes == pixels(replay),
                        "The same seed changed at a strip boundary or was not applied.")
            var regenerated = on
            regenerated[MobileFilmDamageRecipe.seed] = .double(191)
            let new = try await engine.filmDamageForChecks(img, recipe: regenerated, wire: wire,
                originalSize: portrait, geometry: def, stripRows: 128)
            try require(effectBytes != pixels(new), "Regenerate did not change the pattern.")

            let cropRect = CGRect(x: 240, y: 160, width: 480, height: 320)
            var g = Geometry()
            g.crop = .init(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            let crop = MobileGeometry(value: g)
            // Pack these exact pixels ourselves; cropped CGImage providers may
            // retain the parent image's layout to support lazy display.
            let cropInput = try tightlyCropped(img, cropRect)
            let expected = try tightlyCropped(effect, cropRect)
            let cropped = try await engine.filmDamageForChecks(cropInput, recipe: on, wire: wire,
                originalSize: portrait, geometry: crop, stripRows: 29)
            let cropPeak = try peakDifference(pixels(expected), pixels(cropped))
            // Full-frame versus cropped floating UV arithmetic may round
            // differently; four 16-bit levels are under 0.007% luminance.
            try require(cropPeak <= 4, "Integer crop shifted the damage: difference \(cropPeak)")
            let rotatedGeometry = MobileGeometry(value: g.turned(by: 1))
            let rotatedInput = try rotatedGeometry.apply(to: img)
            let rotated = try await engine.filmDamageForChecks(rotatedInput, recipe: on, wire: wire,
                originalSize: portrait, geometry: rotatedGeometry, stripRows: 39)
            let rotatedReplay = try await engine.filmDamageForChecks(rotatedInput, recipe: on, wire: wire,
                originalSize: portrait, geometry: rotatedGeometry, stripRows: 113)
            try require(rotated.width == 320 && rotated.height == 480 && pixels(rotated) == pixels(rotatedReplay),
                        "Quarter turn, crop, or replay changed the output geometry.")
            var di = wire; di["digital_intermediate"] = .bool(true)
            let diOut = try await engine.filmDamageForChecks(img, recipe: on, wire: di,
                originalSize: portrait, geometry: def, stripRows: 32)
            try require(diOut === img, "Digital Intermediate must bypass damage.")
            var framed = on; framed["overscan_active"] = .bool(true)
            let edge = try await engine.filmDamageForChecks(img, recipe: framed, wire: wire,
                originalSize: portrait, geometry: def, stripRows: 32)
            try require(edge === img, "Film edge must bypass damage.")

            let render = try await engine.render(url: url, recipe: on, megapixels: 1, geometry: crop)
            let previewBase = try crop.apply(to: render.image)
            let preview = try await engine.presentationImage(render, recipe: on, geometry: crop)
            let original = try crop.apply(to: render.original)
            let origDisplay = try await engine.canvasImage(original)
            let offRender = try await engine.render(url: url, recipe: initial, megapixels: 1, geometry: crop)
            let comparisonReference = try crop.apply(to: offRender.original)
            let origReference = try await engine.canvasImage(comparisonReference)
            try require(pixels(preview) != pixels(previewBase) && pixels(origDisplay) == pixels(origReference),
                        "Presentation must not add damage to compare/original.")

            let budget = Double(os_proc_available_memory())
            var exports: [String] = []
            var options = MobileExportRecipe()
            options.sizeMode = "longEdge"; options.longEdge = 384
            options.colorSpace = .p3; options.metadata = false
            for format: MobileExportFormat in [.png, .tiff, .jpeg, .heif] {
                options.format = format
                let ext = format.fileExtension
                let off: URL, damaged: URL
                if budget > 720_000_000 {
                    // Exercises the actual export request and device guard.
                    off = try await engine.exportFiles(url: url, recipe: initial, geometry: crop, options: options, stem: "off")[0]
                    damaged = try await engine.exportFiles(url: url, recipe: on, geometry: crop, options: options, stem: "on")[0]
                } else {
                    // The simulator does not provide the real device quota.
                    // Only the bounded fixture calls the same output stages.
                    off = folder.appendingPathComponent("off." + ext)
                    damaged = folder.appendingPathComponent("on." + ext)
                    try await engine.writeFilmDamageFixture(url: url, recipe: initial, geometry: crop, options: options, output: off)
                    try await engine.writeFilmDamageFixture(url: url, recipe: on, geometry: crop, options: options, output: damaged)
                }
                defer {
                    if budget > 720_000_000 {
                        for file in [off, damaged] { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                    }
                }
                let a = try exportedImage(off); let b = try exportedImage(damaged)
                try require(max(b.width, b.height) == 384 && a.width == b.width && a.height == b.height
                            && a.colorSpace?.name == b.colorSpace?.name && pixels(a) != pixels(b),
                            "Final-size, colour-managed export missing damage: " + format.rawValue)
                exports.append(format.rawValue)
            }
            // The two platforms bind the same physical plan at the same
            // output dimensions. Use the actual Mac export Metal entry point
            // as the oracle, not a second rendering of the iOS shader.
            guard let metalDevice = MTLCreateSystemDefaultDevice(),
                  let metalURL = Bundle.main.url(forResource: "SilverphaseUI", withExtension: "metallib",
                                                   subdirectory: StockCatalog.resourceDirectory),
                  let atlas = MobileFilmDamageSource.bundled else { throw MobileFailure.message("No desktop reference kernel.") }
            let comparator = try MobileFilmDamageRenderer(device: metalDevice,
                library: metalDevice.makeLibrary(URL: metalURL), source: atlas)
            let sampleSizes = [CGSize(width: 576, height: 432), .init(width: 432, height: 576),
                               .init(width: 288, height: 216), .init(width: 216, height: 288)]
            var desktopParityMax = 0
            var desktopParityChecks = 0
            for size in sampleSizes {
                let sourcePlate = try plate(width: Int(size.width), height: Int(size.height), space: baseWhite)
                let aspect = Double(size.width / size.height)
                var turned = Geometry()
                turned.quarterTurns = 1
                turned.angle = 6
                turned.flipH = true
                turned.crop = .init(x: 0.12, y: 0.17, width: 0.67, height: 0.63)
                turned = turned.fitted(in: size)
                for geometry in [def, MobileGeometry(value: turned)] {
                    let fixture = try geometry.apply(to: sourcePlate)
                    for frame in frames {
                        var recipe = on
                        recipe["_filmFrame"] = .string(frame.id)
                        recipe["_sideLengthMM"] = .double(frame.long)
                        let w = try MobileProcessContract.wire(recipe, aspect: aspect)
                        let stock = w["film_stock"]?.stringValue.flatMap { StockCatalog.shared.stock($0) }
                        guard let plan = MobileFilmDamageRecipe.plan(recipe: recipe, wire: w, uprightAspect: aspect, stock: stock)
                        else { throw MobileFailure.message("No matched physical film plan.") }
                        let ios = try comparator.apply(plan, to: fixture, originalSize: size,
                                                       geometry: geometry, maximumStripRows: 37)
                        let mac = try comparator.apply(plan, to: fixture, originalSize: size,
                                                       geometry: geometry, useDesktopKernelForChecks: true)
                        let peak = try peakDifference(pixels(ios), pixels(mac))
                        desktopParityMax = max(desktopParityMax, peak)
                        try require(peak <= 3, "Mac/iOS damage geometry or sampling diverged: " + frame.id)
                        desktopParityChecks += 1
                    }
                }
            }
            // Optional local fixture, never bundled: a 4:3 sensor DNG whose
            // EXIF orientation yields a portrait 3:4 raster like Duo captures.
            let raw = URL.documentsDirectory.appendingPathComponent("FilmDamagePortraitFixture.dng")
            var portraitRAW: [String: Any] = ["provided": false]
            if FileManager.default.fileExists(atPath: raw.path) {
                var sizes: [String] = []
                var rawRecipe = on
                rawRecipe["_filmFrame"] = .string("135"); rawRecipe["_filmSide"] = .string("short")
                rawRecipe["_sideLengthMM"] = .double(24); rawRecipe["grain_active"] = .bool(false)
                for mp in [0.25, 1.0] {
                    let rawRender = try await engine.render(url: raw, recipe: rawRecipe, megapixels: mp, geometry: def)
                    let rw = rawRender.image.width, rh = rawRender.image.height
                    try require(rw < rh && rawRender.resolved["_filmDamageUprightAspect"]?.doubleValue == 0.75,
                                "Portrait RAW after decode must use the Mac's 3:4 gate at each render size.")
                    var referenceWire = rawRender.resolved
                    referenceWire["_filmDamageUprightAspect"] = .double(0.75)
                    let ref = try await engine.filmDamageForChecks(rawRender.image, recipe: rawRecipe,
                        wire: referenceWire, originalSize: CGSize(width: rw, height: rh), geometry: def, stripRows: 71)
                    let actual = try await engine.presentationImage(rawRender, recipe: rawRecipe, geometry: def)
                    referenceWire["_filmDamageUprightAspect"] = .double(oldSensorAspect)
                    let old = try await engine.filmDamageForChecks(rawRender.image, recipe: rawRecipe,
                        wire: referenceWire, originalSize: CGSize(width: rw, height: rh), geometry: def, stripRows: 71)
                    try require(pixels(ref) == pixels(actual) && pixels(old) != pixels(actual),
                                "Preview must match the upright reference, not the old landscape gate.")
                    sizes.append("\(rw)x\(rh)")
                }
                var offRecipe = rawRecipe
                offRecipe[MobileFilmDamageRecipe.dust] = .bool(false)
                offRecipe[MobileFilmDamageRecipe.scratches] = .bool(false)
                options.format = .png
                var outputSizes: [String] = []
                for edge in [384, 640] {
                    options.longEdge = edge
                    let offURL = folder.appendingPathComponent("portrait-off-\(edge).png")
                    let onURL = folder.appendingPathComponent("portrait-on-\(edge).png")
                    try await engine.writeFilmDamageFixture(url: raw, recipe: offRecipe, geometry: def, options: options, output: offURL)
                    try await engine.writeFilmDamageFixture(url: raw, recipe: rawRecipe, geometry: def, options: options, output: onURL)
                    let a = try exportedImage(offURL); let b = try exportedImage(onURL)
                    try require(a.width == b.width && a.height == b.height && b.height == edge
                                && b.width == edge * 3 / 4 && pixels(a) != pixels(b),
                                "Portrait RAW exported damage must use the upright portrait raster.")
                    outputSizes.append("\(b.width)x\(b.height)")
                }
                portraitRAW = ["provided": true, "aspect": 0.75, "renderSizes": sizes, "exportSizes": outputSizes]
            }
            result = ["passed": true, "physicalGates": physicalChecks, "stripSizes": [37, 128],
                      "uprightGeometryChecks": true, "portraitRAW": portraitRAW,
                      "desktopKernelParityChecks": desktopParityChecks, "desktopKernelParityPeak16bit": desktopParityMax,
                      "integerCropPeak16bit": cropPeak, "quarterTurn": true, "defaultAndDIBypass": true,
                      "filmEdgeBypass": true, "originalUnaffected": true, "nativePreview": true,
                      "fileFormats": exports, "deviceExportRequestExercised": budget > 720_000_000,
                      "availableMemory": budget]
        } catch {
            result["error"] = error.localizedDescription
        }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: report, options: .atomic)
        }
    }

    private static func require(_ value: @autoclosure () throws -> Bool, _ why: String) throws {
        guard try value() else { throw MobileFailure.message(why) }
    }

    private static func plate(width: Int, height: Int, space: CGColorSpace) throws -> CGImage {
        let bytes = (0..<(width * height)).flatMap { i -> [UInt16] in
            let x = i % width, y = i / width
            return [UInt16(7000 + x * 22), UInt16(10000 + y * 19), UInt16(14000 + (x + y) * 7), UInt16.max]
        }.withUnsafeBytes { Data($0) }
        return try makeImage(width, height, bytes: bytes, space: space)
    }

    private static func makeImage(_ width: Int, _ height: Int, bytes: Data, space: CGColorSpace) throws -> CGImage {
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
                                  bytesPerRow: width * 8, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder16Little),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric) else {
            throw MobileFailure.message("Invalid diagnostic RGBA16 image.")
        }
        return image
    }

    private static func tightlyCropped(_ image: CGImage, _ rect: CGRect) throws -> CGImage {
        let source = try pixels(image)
        let x = Int(rect.minX), y = Int(rect.minY), width = Int(rect.width), height = Int(rect.height)
        var packed = Data()
        packed.reserveCapacity(width * height * 8)
        for row in y..<(y+height) {
            let i = row * image.bytesPerRow + x * 8
            packed.append(source[i..<(i+width*8)])
        }
        return try makeImage(width, height, bytes: packed, space: image.colorSpace!)
    }

    private static func pixels(_ image: CGImage) throws -> Data {
        guard let data = image.dataProvider?.data else { throw MobileFailure.message("Missing diagnostic pixels.") }
        return data as Data
    }

    private static func peakDifference(_ a: Data, _ b: Data) throws -> Int {
        try require(a.count == b.count, "Mismatched crop size.")
        return a.withUnsafeBytes { pa in
            b.withUnsafeBytes { pb in
                zip(pa.bindMemory(to: UInt16.self), pb.bindMemory(to: UInt16.self))
                    .map { abs(Int($0) - Int($1)) }.max() ?? 0
            }
        }
    }

    private static func exportedImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.colorSpace?.name != nil else { throw MobileFailure.message("Missing exported image or ICC profile.") }
        return image
    }
}
#endif
#endif
