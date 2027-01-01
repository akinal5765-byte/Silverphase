import Foundation
import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers
import Darwin

struct MobileRender: @unchecked Sendable {
    let image: CGImage
    let original: CGImage
    let resolved: [String: WireValue]
    let latitude: MobileLatitude?
    let negativeWasCached: Bool
}

struct MobileLatitude: Sendable {
    var bins: [Double] = []
    var shadow = 0.0
    var highlight = 0.0
    var minimumHighlight = 0.0
    var minimumShadow = 0.0
    var suggestedHighlight = 0.0
    var suggestedShadow = 0.0
    var suggestionValid = false
    var loEV = -8.0
    var hiEV = 8.0
    var rampEV: [Double] = []
    var rampY: [Double] = []
    var yWhite = 1.0
    var centres: [Double] { bins.indices.map { loEV + (Double($0) + 0.5) * (hiEV - loEV) / Double(max(1, bins.count)) } }
    var below: Double { zip(centres, bins).filter { $0.0 < shadow }.map(\.1).reduce(0, +) }
    var above: Double { zip(centres, bins).filter { $0.0 > highlight }.map(\.1).reduce(0, +) }
    var within: Double { max(0, bins.reduce(0, +) - below - above) }
    var separation: [(Double, Double)] {
        func lightness(_ y: Double) -> Double {
            let t = max(y, 0) / max(yWhite, 1e-9)
            return t > 0.008856 ? 116 * pow(t, 1 / 3.0) - 16 : 903.3 * t
        }
        let count = min(rampY.count, rampEV.count)
        guard count > 1 else { return [] }
        let slopes = (0..<(count - 1)).map { i in
            ((rampEV[i] + rampEV[i + 1]) / 2, max(0, (lightness(rampY[i + 1]) - lightness(rampY[i])) / max(1e-9, rampEV[i + 1] - rampEV[i])))
        }
        let peak = max(slopes.map(\.1).max() ?? 0, 1e-9)
        return slopes.map { ($0.0, $0.1 / peak) }
    }
}

// Serialized off the main actor. The engine session keeps the negative while
// editing; backgrounding closes it, and reopening reconstructs it from the recipe.
final class MobileWorkGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var session: OpaquePointer?
    func setActive(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        active = value
        if !value, let session { spk_cancel(session, nil) }
    }
    func register(_ session: OpaquePointer?) {
        lock.lock(); defer { lock.unlock() }
        self.session = session
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        if let session { spk_cancel(session, nil) }
    }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if !active { throw CancellationError() }
    }
}

/// Shared file/video input boundary; keep the same ColorSync conversion and
/// calibrated linear ProPhoto primaries rather than interpreting video as RAW.
enum MobileInputColor {
    struct DecoderChanged: Error {}
    static let rawVersionKey = MobileRAWInput.versionKey
    static let rawDecodeLocalContrastKey = MobileRAWInput.contrastKey
    static let rawDecodeSharpeningKey = MobileRAWInput.sharpeningKey
    static func applyRAWDecodeSharpening(_ raw: CIRAWFilter, recipe: [String: WireValue]) {
        RAWDecodeSharpening.apply(to: raw, useSystemDefault: recipe[rawDecodeSharpeningKey]?.boolValue == true)
    }
    static func displayRAW(_ url: URL, recipe: [String: WireValue], maxEdge: CGFloat? = nil) -> CIImage? {
        RAWDecoder.decode(url, useSystemLocalContrast: recipe[rawDecodeLocalContrastKey]?.boolValue == true) { raw in
            applyRAWDecodeSharpening(raw, recipe: recipe)
            let edge = max(1, max(raw.nativeSize.width, raw.nativeSize.height))
            let scale = maxEdge.map { min(1, $0 / edge) } ?? 1
            raw.isDraftModeEnabled = false
            raw.isLensCorrectionEnabled = recipe["_lens"]?.boolValue ?? false
            if let t = recipe["_temperature"]?.doubleValue { raw.neutralTemperature = Float(t) }
            if let t = recipe["_tint"]?.doubleValue { raw.neutralTint = Float(t) }
            return RAWDecoder.output(raw, scale: scale)
        }
    }
    static func prepareSceneLinearRAW(_ raw: CIRAWFilter) {
        raw.boostAmount = 0; raw.boostShadowAmount = 0
        raw.isGamutMappingEnabled = false
        raw.localToneMapAmount = 0; raw.extendedDynamicRangeAmount = 0
    }
    static func context(device: MTLDevice) -> CIContext {
        CIContext(mtlDevice: device, options: [.cacheIntermediates: false,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
            .workingFormat: CIFormat.RGBAh, .highQualityDownsample: true])
    }
    static func linearProPhoto() -> CGColorSpace? {
        var wp: [CGFloat] = [0.9642, 1, 0.8249], bp: [CGFloat] = [0, 0, 0], gamma: [CGFloat] = [1, 1, 1]
        var matrix: [CGFloat] = [0.7976749, 0.2880402, 0, 0.1351917, 0.7118741, 0, 0.0313534, 0.0000857, 0.8252100]
        return CGColorSpace(calibratedRGBWhitePoint: &wp, blackPoint: &bp, gamma: &gamma, matrix: &matrix)
    }
}

/// One working-set estimate for the export safety gate and camera admission.
enum MobileExportMemory {
    static func requiredBytes(megapixels mp: Double, format: MobileExportFormat, recipe: [String: WireValue],
                              aspect: Double, isRaw: Bool) -> Double {
        // Incremental working-set allowance, not total physical RAM. The
        // decoder now drains before film rendering; retaining its old peak
        // estimate would reject every later batch frame despite ample room.
        let bytesPerPixel = format == .jpeg ? 70.0 : format == .di ? 140.0 : 90.0
        var additionalBytes = 0.0
#if SILVERPHASE_FILM_DAMAGE_LAB
        // The strip textures are bounded, but the host keeps one additional
        // packed 16-bit output. Reserve for its provider at phone export scale.
        let damageSettings = MobileFilmDamageRecipe.settings(recipe)
        if format != .di, MobileFilmDamageSource.source(for: damageSettings.effectiveAtlasVersion) != nil, damageSettings.dust || damageSettings.scratches,
           let wire = try? MobileProcessContract.wire(recipe, aspect: aspect),
           MobileFilmDamageRecipe.eligible(recipe: recipe, wire: wire,
               stock: wire["film_stock"]?.stringValue.flatMap { StockCatalog.shared.stock($0) }) {
            additionalBytes = 16 * mp * 1_000_000 + 16 * 1_024 * 1_024
        }
#endif
        if MobileProcessContract.mixesFilm(recipe) {
            // Second linear RGB result plus RAW display buffer during decode.
            additionalBytes += (isRaw ? 28.0 : 12.0) * mp * 1_000_000
        }
        return (mp * bytesPerPixel + 600) * 1_000_000 + additionalBytes
    }
}

struct MobileExportMemoryError: LocalizedError {
    let required: Double
    let available: Double
    let simulationSize: Bool

    var errorDescription: String? {
        if simulationSize {
            return TDetached("There is not enough memory for this simulation size. Restore the original simulation size from the Film stage menu.", "当前可用内存不足，请在胶片菜单中恢复原始模拟尺寸。", "目前可用記憶體不足，請在膠片選單中恢復原始模擬尺寸。")
        }
        return TDetached("There is not enough memory to export at this size safely. Lower the pixel limit or the output long edge.", "当前可用内存不足以安全导出此尺寸，请降低像素上限或输出长边。", "目前可用記憶體不足以安全匯出此尺寸，請降低像素上限或輸出長邊。")
    }
}

actor MobileEngine {
    nonisolated static let liveReopenLimitMP = 3.0
#if SILVERPHASE_FILM_DAMAGE_LAB
    private var damageRenderer: MobileFilmDamageRenderer?
    private var damageRendererVersion: FilmDamageAtlasVersion?
#endif

    nonisolated let workGate = MobileWorkGate()
    private var engine: OpaquePointer?
    private var session: OpaquePointer?
    private var sourceURL: URL?
    private var original: CGImage?
    private var openedMP = 0.0
    private var decodeInfo: [String: WireValue] = [:]
    private var appliedGeometry = MobileGeometry()
    private var appliedPurpose = RenderPurpose.standard
    private var appliedRecipe: [String: WireValue] = [:]
    private var appliedWire: [String: WireValue] = [:]
    private let device = MTLCreateSystemDefaultDevice()
    // Actor-confined. Only synchronous render(toBitmap:) consumes the draft
    // graph. No lazy CIImage can escape a tick and observe a later mutation.
    private struct LiveRAW {
        let key: MobileRAWInput.LiveKey
        let filter: CIRAWFilter
        let extent: CGRect
        let info: [String: WireValue]
    }
    private var liveRAW: LiveRAW?
    private var liveRAWContext: CIContext?

    // One 256px unframed scene-linear input plus the display quantiles.
    // spk_open_device borrows its buffer synchronously and never mutates it.
    private struct Meter {
        let key: MobileRAWInput
        let reference: CameraBrightnessFit.Sample
        var linear: (buffer: MTLBuffer, width: Int, height: Int, info: [String: WireValue])?
    }
    private var meter: Meter?
#if DEBUG
    private(set) var meterReferenceHits = 0
    private(set) var meterLinearHits = 0
    private(set) var liveFilterHits = 0
    private(set) var liveReplacements = 0
#endif
    private var outputPipeline: MobileColorPipeline?
    private var progressHandler: (@Sendable (String) -> Void)?
    // Metadata includes native dimensions and therefore follows decoder changes.
    private var metadataVersion: String?
    private var metadataURL: URL?
    private var metadataCache: MobileImageMetadata?
    private var captureURL: URL?
    private var captureCache: [String: (date: String, data: String, aperture: Double)] = [:]
    func setProgressHandler(_ handler: (@Sendable (String) -> Void)?) { progressHandler = handler }

    private func traceExport(_ phase: String) {
        progressHandler?(phase)
        MobileExportJournal.shared.record(phase)
#if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--audit-large-jpeg") else { return }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        let url = URL.documentsDirectory.appendingPathComponent("large-jpeg-phases.json")
        var rows = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        rows.append(["phase": phase, "uptime": ProcessInfo.processInfo.systemUptime, "footprint": status == KERN_SUCCESS ? info.phys_footprint : 0, "available": os_proc_available_memory(), "engine": engine.map { String(cString: spk_memory_report($0)) } ?? "closed"])
        if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: url, options: .atomic) }
#endif
    }
    private func releaseSession() {
        workGate.register(nil)
        if let session { spk_session_release(session) }
        session = nil; sourceURL = nil; original = nil; openedMP = 0; appliedRecipe = [:]; appliedWire = [:]
    }
    private func discardDraft() {
        liveRAW = nil
        liveRAWContext?.clearCaches()
        liveRAWContext = nil
    }

    private func resetEngine() {
        releaseSession()
        discardDraft()
        if let engine { spk_engine_destroy(engine) }
        engine = nil
    }

    func close() {
        resetEngine()
        meter = nil
    }

    private func cachedMetadata(_ url: URL) -> MobileImageMetadata? {
        guard metadataURL == url, let metadataCache,
              !metadataCache.isRaw || metadataVersion == RAWDecoder.knownVersion(for: url) else { return nil }
        return metadataCache
    }

    private func checkDecoder(_ url: URL, recipe: [String: WireValue]) throws {
        try Task.checkCancellation()
        try workGate.check()
        if let requested = recipe[MobileInputColor.rawVersionKey]?.stringValue,
           RAWDecoder.knownVersion(for: url) != requested { throw MobileInputColor.DecoderChanged() }
    }

    private func cameraReference(_ url: URL, recipe: [String: WireValue], space: CGColorSpace) throws -> CameraBrightnessFit.Sample {
        try checkDecoder(url, recipe: recipe)
        let key = MobileRAWInput(url: url, recipe: recipe, knownVersion: RAWDecoder.knownVersion(for: url))
        if let meter, meter.key == key {
#if DEBUG
            meterReferenceHits += 1
#endif
            return meter.reference
        }
        meter = nil
        // Drain the display graph before materializing the linear probe. Never
        // retain a full RAW or evaluate both looks in parallel on a phone.
        let reference = try autoreleasepool {
            guard let device, let image = MobileInputColor.displayRAW(url, recipe: recipe, maxEdge: 1024) else {
                throw CameraBrightnessFit.Failure.reference
            }
            try checkDecoder(url, recipe: recipe)
            let context = MobileInputColor.context(device: device)
            defer { context.clearCaches() }
            return try CameraBrightnessFit.reference(display: image, context: context, space: space)
        }
        try checkDecoder(url, recipe: recipe)
        if let key { meter = Meter(key: key, reference: reference) }
        return reference
    }

    func matchCameraBrightness(url: URL, recipe: [String: WireValue]) async throws -> CameraBrightnessFit.Fit {
        try checkDecoder(url, recipe: recipe)
        discardDraft()
        // Release a large editor arena before checking native DNG headroom.
        if sourceURL != url || openedMP > Self.liveReopenLimitMP { resetEngine() }
        let metadata = cachedMetadata(url) ?? MobileImageMetadata.read(url)
        guard metadata.isRaw, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CameraBrightnessFit.Failure.reference
        }
        let reference = try cameraReference(url, recipe: recipe, space: space)
        var neutral = recipe.filter { key, _ in
            !MobileProcessContract.cameraToneKeys.contains(key) &&
                ![MobileCameraPrep.match, MobileSimulationSize.key, "_printBrightnessStops", "print_exposure",
                  "_placementHighlight", "_placementShadow", "scene_latitude_active"].contains(key)
        }
        for key in ["overscan_active", "date_imprint_active", "grain_active", "glare_active", "extended_dynamic_range"] {
            neutral[key] = .bool(false)
        }
        for key in DigitalScan.keys { neutral[key] = nil }
        neutral["_wideEnabled"] = .bool(false)
        neutral["exposure_compensation_ev"] = .double(0)
        neutral["film_strength"] = .double(100)
        neutral["film_concentration"] = .double(100)
        let settings = neutral
        let mp = MobilePreviewPolicy.megapixels(edge: CameraBrightnessFit.edge, aspect: metadata.aspect)
        let fit = try await CameraBrightnessFit.fit(reference) { ev in
            try self.checkDecoder(url, recipe: settings)
            var trial = settings
            trial[MobileCameraPrep.exposure] = .double(ev)
            let result = try self.render(url: url, recipe: trial, megapixels: mp, inputMetadata: metadata, purpose: .brightnessProbe)
            return try CameraBrightnessFit.Sample(result.image, space: space)
        }
        try checkDecoder(url, recipe: recipe)
        return fit
    }

    // These consumers never display a before/after comparison. Do not use
    // the gallery or draft paths: they also change how source pixels decode.
    enum RenderPurpose { case standard, brightnessProbe, cameraPreview }

    func render(url: URL, recipe: [String: WireValue], megapixels: Double = 2, geometry: MobileGeometry = MobileGeometry(), inputMetadata: MobileImageMetadata? = nil, purpose: RenderPurpose = .standard,
                galleryTrace: GalleryRenderTrace? = nil) throws -> MobileRender {
        try autoreleasepool {
            try checkDecoder(url, recipe: recipe)
            if meter?.key.url != url { meter = nil }
            if recipe["_interactivePreview"]?.boolValue != true { discardDraft() }
            let brightnessProbe = purpose == .brightnessProbe
            var suppliedMetadata = inputMetadata
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--audit-export-legacy-work") { suppliedMetadata = nil }
#endif
            let metadata: MobileImageMetadata
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--audit-export-legacy-work") {
                metadata = MobileImageMetadata.read(url)
            } else {
                metadata = suppliedMetadata ?? cachedMetadata(url) ?? MobileImageMetadata.read(url)
            }
#else
            metadata = suppliedMetadata ?? cachedMetadata(url) ?? MobileImageMetadata.read(url)
#endif
            metadataURL = url; metadataCache = metadata
            metadataVersion = metadata.isRaw ? RAWDecoder.knownVersion(for: url) : nil
            galleryTrace?.mark("metadata ready; RAW=\(metadata.isRaw)")
            let aspect = sourceURL == url ? decodeInfo["_sourceAspect"]?.doubleValue ?? metadata.aspect : metadata.aspect
            var delta = try processWire(recipe, aspect: aspect, orientedAspect: metadata.aspect, geometry: geometry)
            if recipe["_interactivePreview"]?.boolValue == true { delta["preview_long_edge"] = .double(max(800, recipe["_interactiveEdge"]?.doubleValue ?? 1600)) }
            if recipe["_exporting"]?.boolValue == true {
                delta["striped"] = .bool(true)
                // Engine default 0 still means whole-plane. The mobile export
                // policy explicitly requests bounded bands; no look changes.
                delta["strip_rows"] = .double(256)
#if DEBUG
                if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--audit-strip-rows=") }),
                   let rows = Double(argument.dropFirst(19)), [256.0, 512, 1024].contains(rows) {
                    delta["strip_rows"] = .double(rows)
                }
#endif
            }
            let presentation = MobileFilmGate.presents(recipe)
            if recipe["overscan_active"]?.boolValue == true {
                delta["film_format_mm"] = .double(MobileFilmGate.size(recipe["overscan_format"]?.stringValue ?? "135").0)
            }
            // A normal camera print and its brightness probes have no
            // rebate or date back. Avoid reopening the original for EXIF.
            func captureText() -> (date: String, data: String, aperture: Double) {
                if captureURL != url { captureCache = [:]; captureURL = url }
                let order = recipe["_dateOrder"]?.stringValue ?? "japan"
                if let cached = captureCache[order] { return cached }
                let capture = MobileCaptureText.read(url, order: order)
                captureCache[order] = capture
                return capture
            }
            if delta["overscan_active"]?.boolValue == true {
                delta["overscan_edge_text"] = .string(StockCatalog.shared.stock(delta["film_stock"]?.stringValue ?? "")?.name ?? "")
                delta["overscan_f_number"] = .double(captureText().aperture)
            }
            if recipe["date_imprint_active"]?.boolValue == true {
                let format = delta["overscan_format"]?.stringValue ?? "135"
                let face = delta["date_imprint_style"]?.stringValue ?? "lcd"
                let edge = delta["overscan_active"]?.boolValue == true
                let panoramic = ["135_full_67", "135_xpan", "120_6x12", "120_6x17"].contains(format)
                let needsEdge = format.hasPrefix("120_") || face == "data" || delta["date_imprint_placement"]?.stringValue == "rebate"
                delta["date_imprint_active"] = .bool(!panoramic && (!needsEdge || edge))
                let custom = recipe["date_imprint_text"]?.stringValue ?? ""
                delta["date_imprint_text"] = .string(custom.isEmpty ? (face == "data" ? captureText().data : captureText().date) : custom)
                delta["date_imprint_data_text"] = .string(edge && face != "data" && recipe["_dateWithData"]?.boolValue == true ? captureText().data : "")
                if format == "135_half", face == "data" { delta["date_imprint_size"] = .double(min(1, delta["date_imprint_size"]?.doubleValue ?? 1)) }
            }
            // Decoding is done once at the input boundary, including encoded RGB.
            delta["input_color_space"] = .string("ProPhoto RGB")
            delta["input_cctf_decoding"] = .bool(false)
            delta["output_color_space"] = .string(brightnessProbe ? "sRGB" : "ProPhoto RGB")
            delta["output_cctf_encoding"] = .bool(true)
            // Removing an override (reset/undo) must restore profile defaults;
            // merely sending a smaller delta would leave the old value live.
            let removedOverride = appliedRecipe.keys.contains { key in
#if SILVERPHASE_FILM_DAMAGE_LAB
                if MobileFilmDamageRecipe.defaults[key] != nil { return false }
#endif
                // Grading is fully materialised in every wire, including resets.
                // Removing a band or a bypass only needs a cached reprint.
                guard recipe[key] == nil, !["_interactivePreview", "_interactiveEdge"].contains(key) else { return false }
                return !MobileProcessContract.gradingKeys.contains(key)
            }
            let filmChanged = appliedRecipe["film_stock"] != recipe["film_stock"]
            let decodeChanged = MobileProcessContract.mixesFilm(appliedRecipe) != MobileProcessContract.mixesFilm(recipe) || MobileProcessContract.rendersFilmColour(appliedRecipe) != MobileProcessContract.rendersFilmColour(recipe) || [MobileInputColor.rawVersionKey, MobileInputColor.rawDecodeSharpeningKey, MobileInputColor.rawDecodeLocalContrastKey, "_temperature", "_tint", "_lens", "overscan_active", "overscan_format", "date_imprint_active", "date_imprint_style", "date_imprint_placement", MobileSimulationSize.key].contains { appliedRecipe[$0] != recipe[$0] } || (decodeInfo["_draft"]?.boolValue == true && recipe["_interactivePreview"]?.boolValue != true)
            if appliedPurpose != purpose || sourceURL != url || openedMP != megapixels || session == nil || removedOverride || filmChanged || decodeChanged || ((presentation || recipe[MobileSimulationSize.key] != nil) && appliedGeometry != geometry) {
                let sameLiveTier = recipe["_interactivePreview"]?.boolValue == true && sourceURL == url
                    && openedMP == megapixels && megapixels <= Self.liveReopenLimitMP
                // Only the source changes. The native streaming API invalidates
                // all negative/meter state, retaining the material setup.
                let replaceFrame = sameLiveTier && purpose == .standard && appliedPurpose == purpose
                    && metadata.isRaw && decodeInfo["_draft"]?.boolValue == true
                    && !MobileProcessContract.mixesFilm(recipe) && delta == appliedWire
                    && appliedGeometry == geometry && !removedOverride && !filmChanged
                    && appliedRecipe["_lens"] == recipe["_lens"]
                    && (appliedRecipe["_temperature"] != recipe["_temperature"] || appliedRecipe["_tint"] != recipe["_tint"])
                let probeTransition = sourceURL == url && recipe["_exporting"]?.boolValue != true &&
                    (appliedPurpose == .brightnessProbe || (brightnessProbe && openedMP <= Self.liveReopenLimitMP))
                let keepKernels = probeTransition || sameLiveTier || recipe["_galleryPreview"]?.boolValue == true
                if !keepKernels { resetEngine() } else if !replaceFrame { releaseSession() }
                // A cancelled decode may already have updated decodeInfo. Never
                // leave the previous source paired with the next frame's info.
                var installed = false
                defer { if !installed { releaseSession(); discardDraft() } }
                guard let device,
                      let resources = Bundle.main.url(forResource: "engine", withExtension: nil, subdirectory: StockCatalog.resourceDirectory) else {
                    throw MobileFailure.message(TDetached("No Metal device, or the bundled engine resources are missing", "缺少 Metal 设备或随包引擎资源", "缺少 Metal 設備或隨包引擎資源"))
                }
                if engine == nil {
                    galleryTrace?.mark("create engine start")
                    engine = spk_engine_create(resources.path, Unmanaged.passUnretained(device as AnyObject).toOpaque())
                    galleryTrace?.mark("create engine end")
                } else { galleryTrace?.mark("reuse engine") }
                guard let engine else { throw failure() }
                try Task.checkCancellation()
                traceExport("before-decode")
                galleryTrace?.mark("decode start")
                let decoded = try sessionInput(url: url, megapixels: megapixels, device: device, recipe: recipe,
                                               geometry: geometry, metadata: metadata, purpose: purpose, galleryTrace: galleryTrace)
                galleryTrace?.mark("decode end \(decoded.width)x\(decoded.height)")
                traceExport("decoded")
                try checkDecoder(url, recipe: recipe)
                // Decode can refine the sensor aspect. Only the uncropped auto
                // format depends on it. The crop override uses the oriented aspect.
                if let sensorAspect = decodeInfo["_sourceAspect"]?.doubleValue, sensorAspect != aspect,
                   recipe["overscan_active"]?.boolValue != true,
                   !recalculatesCropFormat(recipe, geometry: geometry),
                   recipe["film_format_mm"] == nil || recipe["_filmFrame"] != nil || recipe["_filmSide"] != nil {
                    delta["film_format_mm"] = MobileProcessContract.filmFormatMM(recipe, aspect: sensorAspect)
                }
                var input = spk_device_image(buffer: Unmanaged.passUnretained(decoded.buffer as AnyObject).toOpaque(),
                                             width: UInt32(decoded.width), height: UInt32(decoded.height), channels: 4)
                if replaceFrame, let session, decoded.neutral == nil, delta == appliedWire,
                   withExtendedLifetime(decoded.buffer, { spk_replace_device_frame(session, &input) }) == SPK_OK {
#if DEBUG
                    liveReplacements += 1
#endif
                } else {
                    if replaceFrame { releaseSession() } // e.g. decoder changed the dimensions
                    var openingDelta = delta
                    openingDelta["product_defaults"] = .bool(true)
                    let openingJSON = String(decoding: try JSONEncoder().encode(openingDelta), as: UTF8.self)
                    galleryTrace?.mark("open session start")
                    session = withExtendedLifetime(decoded.buffer) { spk_open_device(engine, &input, openingJSON, nil) }
                    galleryTrace?.mark("open session end")
                }
                guard session != nil else { close(); throw MobileFailure.message(TDetached("The image engine session could not be opened", "无法打开图像引擎会话", "無法開啟影像引擎會話")) }
                if let base = decoded.neutral {
                    input.buffer = Unmanaged.passUnretained(base as AnyObject).toOpaque()
                    guard withExtendedLifetime(base, { spk_set_neutral_source(session, &input) }) == SPK_OK else {
                        let error = failure()
                        close()
                        throw error
                    }
                }
                workGate.register(session)
                sourceURL = url; openedMP = megapixels; original = decoded.original
                installed = true
            } else if let session {
                let changed = delta.filter { appliedWire[$0.key] != $0.value }
                if !changed.isEmpty {
                    let json = String(decoding: try JSONEncoder().encode(changed), as: UTF8.self)
                    let status = spk_set_params(session, json, nil)
                    guard status == SPK_OK else { throw failure() }
                }
            }
            guard let session, let original else { throw failure() }
            // Opening or updating the native session commits these values even
            // if the preview is cancelled. Diff the next edit against that state
            // so dragging back to the last displayed value still sends a reset.
            appliedRecipe = recipe
            appliedWire = delta
            appliedGeometry = geometry
            appliedPurpose = purpose
            traceExport("session-ready")
            try workGate.check()
            try Task.checkCancellation()
            var latitude: MobileLatitude?
            var latitudeReply: UnsafeMutablePointer<CChar>?
            let h = recipe["_placementHighlight"]?.doubleValue ?? 0
            let sh = recipe["_placementShadow"]?.doubleValue ?? 0
            var needsLatitude = (purpose == .standard && recipe["_exporting"]?.boolValue != true
                && recipe["_interactivePreview"]?.boolValue != true && recipe["_galleryPreview"]?.boolValue != true) || h > 0 || sh > 0
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--audit-export-legacy-work") { needsLatitude = true }
#endif
            if needsLatitude && delta["digital_scan"]?.boolValue != true && MobileProcessContract.rendersFilmColour(recipe) {
            galleryTrace?.mark("scene latitude start")
            defer { galleryTrace?.mark("scene latitude end") }
            let request = String(decoding: try JSONEncoder().encode(["highlight_pull_back": h, "shadow_pull_back": sh]), as: UTF8.self)
            if spk_scene_latitude(session, request, &latitudeReply) == SPK_OK, let latitudeReply {
                defer { spk_string_free(latitudeReply) }
                let object = try JSONSerialization.jsonObject(with: Data(String(cString: latitudeReply).utf8)) as? [String: Any] ?? [:]
                let medium = object["medium"] as? [String: Any] ?? [:]
                let scene = object["scene"] as? [String: Any] ?? [:]
                let histogram = scene["histogram"] as? [String: Any] ?? [:]
                let fit = object["fit"] as? [String: Any] ?? [:]
                let highlight = fit["highlight"] as? [String: Any] ?? [:]
                let shadow = fit["shadow"] as? [String: Any] ?? [:]
                let suggested = object["suggested"] as? [String: Any] ?? [:]
                latitude = MobileLatitude(bins: histogram["placed_fractions"] as? [Double] ?? histogram["fractions"] as? [Double] ?? [],
                    shadow: medium["shadow_ev"] as? Double ?? 0, highlight: medium["highlight_ev"] as? Double ?? 0,
                    minimumHighlight: highlight["minimum_pull_back"] as? Double ?? 0,
                    minimumShadow: shadow["minimum_pull_back"] as? Double ?? 0,
                    suggestedHighlight: suggested["highlight_pull_back"] as? Double ?? 0,
                    suggestedShadow: suggested["shadow_pull_back"] as? Double ?? 0,
                    suggestionValid: suggested["valid"] as? Bool ?? false,
                    loEV: histogram["lo_ev"] as? Double ?? -8, hiEV: histogram["hi_ev"] as? Double ?? 8,
                    rampEV: medium["ramp_ev"] as? [Double] ?? [], rampY: medium["ramp_y"] as? [Double] ?? [],
                    yWhite: medium["y_white"] as? Double ?? 1)
                if (h > 0 || sh > 0) && delta["digital_intermediate"]?.boolValue != true {
                    guard fit["valid"] as? Bool == true, let values = fit["params_delta"] else {
                        let issues = fit["issues"] as? [[String: Any]]
                        if let detail = issues?.first?["message"] as? String { MobileFailure.logEngineDetail(detail) }
                        throw MobileFailure.message(TDetached("The scene placement is outside the usable range", "当前场景置位超出可用范围", "目前場景置位超出可用範圍"))
                    }
                    let fitJSON = String(decoding: try JSONSerialization.data(withJSONObject: values), as: UTF8.self)
                    guard spk_set_params(session, fitJSON, nil) == SPK_OK else { throw failure() }
                } else if recipe["_placementHighlight"] != nil || recipe["_placementShadow"] != nil || delta["digital_intermediate"]?.boolValue == true {
                    guard spk_set_params(session, "{\"scene_latitude_active\":false}", nil) == SPK_OK else { throw failure() }
                }
            } else {
                MobileFailure.logEngineDetail(String(cString: spk_last_error(engine)))
                if let latitudeReply { spk_string_free(latitudeReply) }
            }
            } else if recipe["_placementHighlight"] != nil || recipe["_placementShadow"] != nil || delta["digital_intermediate"]?.boolValue == true {
                guard spk_set_params(session, "{\"scene_latitude_active\":false}", nil) == SPK_OK else { throw failure() }
            }
            var result = spk_result()
            // set_params invalidates the negative for shoot edits. Reprint safely
            // reuses it for paper/output edits, preserving grain and avoiding
            // a forced film render on every slider commit.
            traceExport("before-render")
            galleryTrace?.mark("film render start")
            try Task.checkCancellation()
            let status = spk_reprint(session, recipe["_interactivePreview"]?.boolValue == true ? "live" : "full", &result)
            galleryTrace?.mark("film render end; status=\(status)")
            traceExport("rendered")
            defer { spk_result_free(&result) }
            try Task.checkCancellation()
            if status == SPK_ERR_CANCELLED { throw CancellationError() }
            guard status == SPK_OK, let pixels = result.rgba16 else { throw failure() }
            // Exposure fitting only samples the rendered image at each trial EV.
            var resolved: [String: WireValue] = [:]
            if !brightnessProbe {
                var reply: UnsafeMutablePointer<CChar>?
                guard spk_get_params(session, &reply) == SPK_OK, let reply else { throw failure() }
                defer { spk_string_free(reply) }
                resolved = try JSONDecoder().decode([String: WireValue].self, from: Data(bytes: reply, count: strlen(reply)))
            }
            if recipe["_exporting"]?.boolValue == true, recipe["_keepExportSession"]?.boolValue != true, let engine {
                let target = recipe["_exportTargetSpace"]?.stringValue.flatMap(MobileOutputSpace.init(rawValue:)) ?? .p3
                try colorPipeline().prepareOutput(engine: engine, target: target)
                // spk_result owns the output texture independently of the
                // session/engine. Drop source/negative/pool BEFORE its host copy.
                close()
                traceExport("engine-released")
            }
            // Copy before releasing spk_result; CGImage must never borrow freed
            // engine memory. ROMM tags match the encoded ProPhoto output.
            let data = Data(bytes: pixels, count: Int(result.row_stride_px * result.height) * 8)
            traceExport("host-copy")
            guard let provider = CGDataProvider(data: data as CFData),
                  let space = CGColorSpace(name: brightnessProbe ? CGColorSpace.sRGB : CGColorSpace.rommrgb),
                  let image = CGImage(width: Int(result.width), height: Int(result.height),
                                      bitsPerComponent: 16, bitsPerPixel: 64,
                                      bytesPerRow: Int(result.row_stride_px) * 8, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
                                        .union(.byteOrder16Little), provider: provider,
                                      decode: nil, shouldInterpolate: true, intent: .relativeColorimetric) else {
                throw MobileFailure.message(TDetached("The colour-managed image could not be created", "无法创建带颜色配置的图像", "無法創建帶顏色設定檔的影像"))
            }
            try checkDecoder(url, recipe: recipe)
            resolved.merge(decodeInfo) { _, new in new }
            let viewed = delta["digital_intermediate"]?.boolValue == true ? try colorPipeline().cineonView(image) : image
            return MobileRender(image: viewed, original: original, resolved: resolved, latitude: latitude, negativeWasCached: result.negative_was_cached != 0)
        }
    }

    private func recalculatesCropFormat(_ recipe: [String: WireValue], geometry: MobileGeometry) -> Bool {
        recipe["_cropRecalc"]?.boolValue == true && !geometry.value.isIdentity && recipe["overscan_active"]?.boolValue != true
    }

    private func processWire(_ recipe: [String: WireValue], aspect: Double, orientedAspect: Double, geometry: MobileGeometry) throws -> [String: WireValue] {
        var wire = try MobileProcessContract.wire(recipe, aspect: aspect)
        if recalculatesCropFormat(recipe, geometry: geometry) {
            let source = CGSize(width: orientedAspect * 10000, height: 10000)
            let output = geometry.outputSize(for: source)
            let w = output.width, h = output.height
            let originalLong = max(source.width, source.height)
            let side = recipe["_filmSide"]?.stringValue ?? "short"
            let length = recipe["_sideLengthMM"]?.doubleValue ?? 24
            let long = side == "long" ? length : length * max(w / h, h / w)
            wire["film_format_mm"] = .double(min(200, max(4, long * originalLong / max(w, h))))
        }
        return wire
    }

    private func colorPipeline() throws -> MobileColorPipeline {
        if let outputPipeline { return outputPipeline }
        guard let device else { throw MobileFailure.message(TDetached("No Metal device", "缺少 Metal 设备", "缺少 Metal 設備")) }
        let pipeline = try MobileColorPipeline(device: device)
        outputPipeline = pipeline
        return pipeline
    }

    /// Camera preview intentionally matches its LUT/Photos output. The normal
    /// editor instead presents the already-tagged ROMM image, as the Mac does.
    func cameraDisplayP3(_ working: CGImage) throws -> CGImage {
        try colorPipeline().convert(working, engine: engine, target: .p3)
    }

    /// Presentation only: compare/original taps and camera brightness analysis
    /// must keep the unaltered pixels. Export calls the same effect *after* its
    /// final resize instead of shrinking a baked effect.
    func presentationImage(_ rendered: MobileRender, recipe: [String: WireValue], geometry: MobileGeometry) throws -> CGImage {
        let cropped = try MobileFilmGate.presents(recipe) ? rendered.image : geometry.apply(to: rendered.image)
#if SILVERPHASE_FILM_DAMAGE_LAB
        let size = CGSize(width: rendered.image.width, height: rendered.image.height)
        return try finishFilmDamage(cropped, recipe: recipe, wire: rendered.resolved, sourceSize: size, geometry: geometry)
#else
        return cropped
#endif
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    private func finishFilmDamage(_ input: CGImage, recipe: [String: WireValue], wire: [String: WireValue],
                                  sourceSize: CGSize, geometry: MobileGeometry, stripRows: Int = 256) throws -> CGImage {
        let stock = wire["film_stock"]?.stringValue.flatMap { StockCatalog.shared.stock($0) }
        let aspect = wire["_filmDamageUprightAspect"]?.doubleValue ?? Double(sourceSize.width / sourceSize.height)
        guard let plan = MobileFilmDamageRecipe.plan(recipe: recipe, wire: wire, uprightAspect: aspect, stock: stock) else { return input }
        let version = plan.settings.effectiveAtlasVersion
        guard let source = MobileFilmDamageSource.source(for: version) else { return input }
        if damageRenderer == nil || damageRendererVersion != version {
            guard let device, let url = Bundle.main.url(forResource: "SilverphaseUI", withExtension: "metallib",
                                                       subdirectory: StockCatalog.resourceDirectory) else { throw failure() }
            let library = try device.makeLibrary(URL: url)
            damageRenderer = try MobileFilmDamageRenderer(device: device, library: library, source: source)
            damageRendererVersion = version
        }
        guard let damageRenderer else { throw failure() }
        try workGate.check()
        let image = try damageRenderer.apply(plan, to: input, originalSize: sourceSize, geometry: geometry, maximumStripRows: stripRows)
        try workGate.check()
        return image
    }

#if DEBUG
    /// Test the same resolved recipe and GPU strips as previews and exports,
    /// without requiring a simulator to pass a real phone's export memory gate.
    func filmDamageForChecks(_ input: CGImage, recipe: [String: WireValue], wire: [String: WireValue],
                             originalSize: CGSize, geometry: MobileGeometry, stripRows: Int) throws -> CGImage {
        try finishFilmDamage(input, recipe: recipe, wire: wire, sourceSize: originalSize,
                             geometry: geometry, stripRows: stripRows)
    }
#endif
#endif

    /// Gallery frames reuse the engine, but never
    /// retain a previous photo's decoded RAW or working session.
    func renderGalleryFrame(url: URL, recipe: [String: WireValue], geometry: MobileGeometry,
                            megapixels: Double, draft: Bool = false, trace: GalleryRenderTrace? = nil) throws -> CGImage {
        defer { releaseSession() }
        var settings = recipe
        settings["_galleryPreview"] = .bool(true)
        if draft {
            settings["_interactivePreview"] = .bool(true)
            settings["_interactiveEdge"] = .double(800)
        }
        let result = try render(url: url, recipe: settings, megapixels: megapixels, geometry: geometry, galleryTrace: trace)
        try Task.checkCancellation()
        trace?.mark("prepare working-space gallery frame")
        let working = try presentationImage(result, recipe: recipe, geometry: geometry)
        trace?.mark("working-space gallery frame ready \(working.width)x\(working.height)")
        try Task.checkCancellation()
        return working
    }

    func cameraDevelopment(url: URL, recipe: [String: WireValue], geometry: MobileGeometry = MobileGeometry(),
                           animate: Bool, megapixels: Double = 1) throws -> MobileCameraDevelopment {
        defer { close() }
        var settings = recipe
        settings["_repairPhotoPreviewEdges"] = .bool(true)
        let result = try render(url: url, recipe: settings, megapixels: megapixels, geometry: geometry,
                                purpose: .cameraPreview)
        let framed = MobileFilmGate.presents(recipe)
        let print = try presentationImage(result, recipe: settings, geometry: geometry)
        let display = try cameraDisplayP3(print)
        let animation = animate && result.resolved["scan_film"]?.boolValue != true
            ? try? developmentAssets(print: print, geometry: geometry, framed: framed, scanStyle: false, cameraP3: true)
            : nil
        return MobileCameraDevelopment(image: display, libraryImage: print, animation: animation)
    }

    func developmentAssets(print: CGImage, geometry: MobileGeometry, framed: Bool, scanStyle: Bool, cameraP3: Bool = false) throws -> MobileDevelopmentAssets {
        try Task.checkCancellation()
        guard let session else { throw MobileFailure.message(TDetached("The development session is not prepared", "未准备显影会话", "未準備顯影會話")) }
        var result = spk_result()
        let status = spk_preview_scan(session, "live", &result)
        defer { spk_result_free(&result) }
        guard status == SPK_OK, let pixels = result.rgba16,
              let space = CGColorSpace(name: CGColorSpace.rommrgb) else { throw failure() }
        try Task.checkCancellation()
        let data = Data(bytes: pixels, count: Int(result.row_stride_px * result.height) * 8)
        guard let provider = CGDataProvider(data: data as CFData),
              let scan = CGImage(width: Int(result.width), height: Int(result.height), bitsPerComponent: 16, bitsPerPixel: 64,
                bytesPerRow: Int(result.row_stride_px) * 8, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder16Little),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric) else { throw MobileFailure.message(TDetached("The film scan preview could not be created", "无法创建胶片扫描预览", "無法創建膠片掃描預覽")) }
        return try colorPipeline().developmentAssets(print: print, scan: framed ? scan : geometry.apply(to: scan), engine: engine, scanStyle: scanStyle, cameraP3: cameraP3)
    }
    func cropCanvasImage(url: URL, recipe: [String: WireValue], megapixels: Double) throws -> CGImage {
        guard let device else { throw MobileFailure.message(TDetached("No Metal device", "缺少 Metal 设备", "缺少 Metal 設備")) }
        var unframed = recipe
        unframed[MobileSimulationSize.key] = nil
        unframed["_wideEnabled"] = .bool(false); unframed["overscan_wide_light"] = .double(0)
        unframed["overscan_active"] = .bool(false); unframed["date_imprint_active"] = .bool(false)
        let input = try decode(url: url, megapixels: megapixels, device: device, recipe: unframed, geometry: MobileGeometry())
        return input.original
    }
    /// Camera-rendered before image, using the same RAW display defaults/WB
    /// as decode(). Only materialise the visible native pixels: no film render,
    /// full float upload or second full-resolution host comparison image.
    func originalDetail(url: URL, recipe: [String: WireValue], geometry: MobileGeometry,
                        viewport: CGRect, pixelLongEdge: Double, gallery: Bool = false) throws -> MobileDetailTile {
        try autoreleasepool {
            try Task.checkCancellation()
            guard let device else { throw MobileFailure.message(TDetached("No Metal device", "缺少 Metal 设备", "缺少 Metal 設備")) }
            let metadata = MobileImageMetadata.read(url)
            var image: CIImage
            if metadata.isRaw {
                guard let output = MobileInputColor.displayRAW(url, recipe: recipe) else {
                    throw MobileFailure.message(TDetached("The original detail could not be read", "无法读取原图细节", "無法讀取原圖細節"))
                }
                image = output
            } else {
                guard let input = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw MobileFailure.message(TDetached("The original could not be read", "无法读取原图", "無法讀取原圖")) }
                image = input
            }
            image = geometry.apply(to: image)
            if let aspect = MobileFilmGate.aspect(for: image.extent.size, recipe: recipe) {
                image = crop(image, aspect: aspect)
            }
            let native = image.extent.integral.size
            let scale = min(1, pixelLongEdge / max(native.width, native.height))
            image = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
                .transformed(by: .init(scaleX: scale, y: scale))
            let extent = image.extent.integral
            let rect = viewport.insetBy(dx: -viewport.width * 0.15, dy: -viewport.height * 0.15)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let pixels = CGRect(x: rect.minX * extent.width, y: (1 - rect.maxY) * extent.height,
                                width: rect.width * extent.width, height: rect.height * extent.height).integral.intersection(extent)
            let available = Double(os_proc_available_memory())
#if DEBUG && targetEnvironment(simulator)
            let budget = gallery && available == 0 && ProcessInfo.processInfo.arguments.contains("--gallery-native-audit")
                ? 1_500_000_000 : available
#else
            let budget = available
#endif
            guard !pixels.isEmpty, budget > metadata.megapixels * 28e6 + 350e6 else {
                throw MobileFailure.message(TDetached("Not enough memory to read the original detail", "当前内存不足以读取原图细节", "目前記憶體不足以讀取原圖細節"))
            }
            let context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false,
                .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, .workingFormat: CIFormat.RGBAh, .highQualityDownsample: true])
            defer { context.clearCaches(); close() }
            guard let working = CGColorSpace(name: CGColorSpace.rommrgb),
                  let tile = context.createCGImage(image, from: pixels, format: .RGBA16, colorSpace: working) else { throw MobileFailure.message(TDetached("The original detail could not be created", "无法创建原图细节", "無法創建原圖細節")) }
            try Task.checkCancellation()
            return MobileDetailTile(image: tile, rect: CGRect(x: pixels.minX / extent.width, y: 1 - pixels.maxY / extent.height,
                width: pixels.width / extent.width, height: pixels.height / extent.height), nativeSize: scale >= 0.9999 ? native : nil)
        }
    }

    func neutralPoint(url: URL, point: CGPoint, useSystemLocalContrast: Bool = false) throws -> (Double, Double) {
        guard let neutral = RAWDecoder.neutral(at: point, in: url, useSystemLocalContrast: useSystemLocalContrast) else {
            throw MobileFailure.message(TDetached("White balance cannot be sampled from this RAW", "当前 RAW 无法取样白平衡", "目前 RAW 無法取樣白平衡"))
        }
        return neutral
    }

    func export(url: URL, recipe: [String: WireValue], geometry: MobileGeometry,
                format: MobileExportFormat) throws -> URL {
        var options = MobileExportRecipe(); options.format = format
        return try exportFiles(url: url, recipe: recipe, geometry: geometry, options: options, stem: "Silverphase")[0]
    }

    func exportFiles(url: URL, recipe: [String: WireValue], geometry: MobileGeometry,
                     options: MobileExportRecipe, stem: String, rating: Int? = nil) throws -> [URL] {
        try autoreleasepool {
        defer { close() }
        traceExport("export.prepare")
        if options.format == .di {
            let positive = recipe["film_stock"]?.stringValue.flatMap { StockCatalog.shared.stock($0) }?.isPositive == true
            guard MobileProcessContract.rendersFilmColour(recipe), !positive else {
                throw MobileFailure.message(TDetached("Digital Intermediate needs a simulated negative. Use TIFF or JPEG for the current image.",
                    "数字中间片需要模拟负片。请用 TIFF 或 JPEG 导出当前画面。",
                    "數位中間片需要模擬負片。請用 TIFF 或 JPEG 匯出目前畫面。"))
            }
        }
        try checkDecoder(url, recipe: recipe)
        let metadata = MobileImageMetadata.read(url)
        try checkDecoder(url, recipe: recipe)
        if metadata.isRaw, let version = recipe[MobileInputColor.rawVersionKey]?.stringValue {
            var checked = recipe
            let stamp = RAWDecoder.cacheStamp(version: version,
                useSystemLocalContrast: recipe[MobileInputColor.rawDecodeLocalContrastKey]?.boolValue == true,
                sharpening: recipe[MobileInputColor.rawDecodeSharpeningKey]?.boolValue == true)
            MobileCameraPrep.invalidateDecode(stamp, in: &checked)
            guard !MobileCameraPrep.needsMatch(checked) else { throw MobileInputColor.DecoderChanged() }
        }
        let simulationSize = try MobileSimulationSize.workingSize(in: recipe, geometry: geometry, aspect: metadata.aspect)
        let mp = simulationSize.map(MobileSimulationSize.megapixels)
            ?? options.megapixels(sourceMP: metadata.megapixels, aspect: metadata.aspect, geometry: geometry)
        close() // Release the preview arena before budgeting a large export.
        let allowance = MobileExportMemory.requiredBytes(megapixels: mp, format: options.format, recipe: recipe,
                                                        aspect: metadata.aspect, isRaw: metadata.isRaw)
        // CoreSimulator reports zero process headroom on some Mac hosts.
        // Only the generated, sub-0.1 MP diagnostic input can reach the real
        // export encoder there; the gate for devices and other files is unchanged.
        let available = Double(os_proc_available_memory())
        var allowed = available > allowance
#if DEBUG && targetEnvironment(simulator)
        if !allowed, ProcessInfo.processInfo.arguments.contains("--capture-brightness-regression"),
           url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent.hasPrefix("Capture-Brightness-"),
           simulationSize == nil, mp <= 0.1, metadata.megapixels <= 0.1,
           options.format == .jpeg {
            allowed = true
        }
#endif
        guard allowed else {
            throw MobileExportMemoryError(required: allowance, available: available, simulationSize: simulationSize != nil)
        }
        let folder = URL.temporaryDirectory.appendingPathComponent("Export-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var exportRecipe = recipe
            for key in ["_interactivePreview", "_galleryPreview", "_repairPhotoPreviewEdges", "_interactiveEdge"] {
                exportRecipe[key] = nil
            }
            exportRecipe["_exporting"] = .bool(true)
            exportRecipe["_keepExportSession"] = .bool(options.format == .di)
            exportRecipe["_exportTargetSpace"] = .string(options.colorSpace.rawValue)
            var rendered: MobileRender? = try render(url: url, recipe: exportRecipe, megapixels: mp, geometry: geometry, inputMetadata: metadata)
            let output = folder.appendingPathComponent(stem).appendingPathExtension(options.format.fileExtension)
            if options.format == .di {
                rendered = nil
                guard let session else { throw failure() }
                var result = spk_result()
                guard spk_render_digital_intermediate(session, &result, nil) == SPK_OK, let pixels = result.rgba16 else { throw failure() }
                var ownsResult = true
                defer { if ownsResult { spk_result_free(&result) } }
                let bytes = Data(bytes: pixels, count: Int(result.row_stride_px * result.height) * 8)
                guard let provider = CGDataProvider(data: bytes as CFData),
                      let master = CGImage(width: Int(result.width), height: Int(result.height), bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: Int(result.row_stride_px) * 8, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder16Little), provider: provider, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric) else { throw MobileFailure.message(TDetached("The Digital Intermediate could not be created", "无法创建数字中间片", "無法創建數位中間片")) }
                spk_result_free(&result); ownsResult = false
                let colors = try colorPipeline()
                close()
                let cropped = try simulationSize != nil && !MobileFilmGate.presents(recipe) ? geometry.apply(to: master) : master
                let preview = try colors.cineonView(cropped)
                try writeExport(cropped, source: url, output: output, options: options, diPreview: preview)
                var files = [output]
                for name in ["SpektraLab DI view, Cineon to ProPhoto RGB", "SpektraLab DI view, Cineon to Rec709"] {
                    guard let lut = Bundle.main.url(forResource: name, withExtension: "cube", subdirectory: StockCatalog.resourceDirectory + "/DI") else { throw MobileFailure.message(TDetached("The Digital Intermediate view LUT is missing", "缺少数字中间片视图 LUT", "缺少數位中間片視圖 LUT")) }
                    let destination = folder.appendingPathComponent(name + ".cube")
                    try FileManager.default.copyItem(at: lut, to: destination); files.append(destination)
                }
                try checkDecoder(url, recipe: recipe)
                return files
            }
            guard let renderedImage = rendered?.image else { throw MobileFailure.message(TDetached("No image was exported", "没有导出图像", "沒有匯出影像")) }
            let cropped = try MobileFilmGate.presents(recipe) ? renderedImage : geometry.apply(to: renderedImage)
            let wire = rendered?.resolved ?? [:]
            let sourceSize = CGSize(width: renderedImage.width, height: renderedImage.height)
            rendered = nil
            try writeStandardOutput(cropped, source: url, output: output, options: options, rating: rating,
                                    recipe: recipe, wire: wire, sourceSize: sourceSize, geometry: geometry)
            try checkDecoder(url, recipe: recipe)
            return [output]
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        }
    }

    private func writeStandardOutput(
        _ input: CGImage, source url: URL, output: URL, options: MobileExportRecipe, rating: Int?,
        recipe: [String: WireValue], wire: [String: WireValue], sourceSize: CGSize, geometry: MobileGeometry
    ) throws {
        var cropped = input
        let resize: Double
        if options.sizeMode == "longEdge" { resize = min(1, Double(options.longEdge) / Double(max(cropped.width, cropped.height))) }
        else if options.sizeMode == "megapixels" { resize = min(1, sqrt(options.maximumMegapixels * 1_000_000 / Double(cropped.width * cropped.height))) }
        else { resize = 1 }
        if resize < 1 {
            let ci = CIImage(cgImage: cropped)
#if SILVERPHASE_FILM_DAMAGE_LAB
            // Match the desktop output raster: round both sides, then
            // resample to those whole pixels. Taking .integral on a scaled
            // extent always rounds the partial edge outwards.
            let outputSize = CGSize(width: max(1, (Double(cropped.width) * resize).rounded()),
                                    height: max(1, (Double(cropped.height) * resize).rounded()))
            let resized = ci.transformed(by: .init(scaleX: outputSize.width / ci.extent.width,
                                                   y: outputSize.height / ci.extent.height))
            let bounds = CGRect(origin: .zero, size: outputSize)
#else
            let resized = ci.transformed(by: .init(scaleX: resize, y: resize))
            let bounds = resized.extent.integral
#endif
            guard let image = CIContext(options: [.cacheIntermediates: false]).createCGImage(resized, from: bounds, format: .RGBA16, colorSpace: cropped.colorSpace) else { throw MobileFailure.message(TDetached("The output size could not be scaled", "无法缩放输出尺寸", "無法縮放輸出尺寸")) }
            cropped = image
        }
        let colors = try colorPipeline()
        // Fetch/copy the desktop transform's setup, then release the large
        // engine arena before allocating conversion and encoding buffers.
        if let engine { try colors.prepareOutput(engine: engine, target: options.colorSpace) }
        close()
#if SILVERPHASE_FILM_DAMAGE_LAB
        cropped = try finishFilmDamage(cropped, recipe: recipe, wire: wire,
                                       sourceSize: sourceSize, geometry: geometry)
#endif
        traceExport("before-output-conversion")
        let converted = try colors.convert(cropped, engine: nil, target: options.colorSpace)
        traceExport("after-output-conversion")
        traceExport("before-jpeg-write")
        try writeExport(converted, source: url, output: output, options: options, rating: rating)
        traceExport("file-ready")
    }

#if DEBUG && SILVERPHASE_FILM_DAMAGE_LAB
    // Simulator memory reporting is often unavailable. Exercise the same
    // final-size rendering and writing on bounded diagnostics without
    // overriding the device's actual request and memory checks.
    func writeFilmDamageFixture(url: URL, recipe: [String: WireValue], geometry: MobileGeometry,
                                options: MobileExportRecipe, output: URL) throws {
        let metadata = MobileImageMetadata.read(url)
        let orientedRAWFixture = metadata.isRaw && metadata.megapixels <= 16
            && url == URL.documentsDirectory.appendingPathComponent("FilmDamagePortraitFixture.dng")
        guard (metadata.megapixels <= 1 || orientedRAWFixture), options.format != .di,
              options.sizeMode == "longEdge", (1...640).contains(options.longEdge) else {
            throw MobileFailure.message("Lab export fixture exceeds its diagnostic limit.")
        }
        let rendered = try render(url: url, recipe: recipe, megapixels: 1, geometry: geometry, inputMetadata: metadata)
        let cropped = try geometry.apply(to: rendered.image)
        try writeStandardOutput(cropped, source: url, output: output, options: options, rating: nil,
                                recipe: recipe, wire: rendered.resolved,
                                sourceSize: CGSize(width: rendered.image.width, height: rendered.image.height), geometry: geometry)
    }
#endif

#if DEBUG
    // Exercise the real encoder/metadata boundary on an already rendered tiny
    // image, without claiming the large-export memory gate passed on a simulator.
    func writeExportForChecks(_ image: CGImage, source: URL, output: URL, options: MobileExportRecipe, rating: Int? = nil) throws {
        try writeExport(image, source: source, output: output, options: options, rating: rating)
    }
#endif

    private func writeExport(_ image: CGImage, source: URL, output: URL, options: MobileExportRecipe, diPreview: CGImage? = nil, rating: Int? = nil) throws {
        var written = image
        let context = CIContext(options: [.cacheIntermediates: false])
        if options.format.isEightBit {
            guard let eight = context.createCGImage(CIImage(cgImage: image), from: CGRect(x: 0, y: 0, width: image.width, height: image.height), format: .RGBA8, colorSpace: image.colorSpace) else { throw MobileFailure.message(TDetached("The 8-bit image could not be written", "无法写入8位图像", "無法寫入8位影像")) }
            written = eight
        }
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if options.metadata, let input = CGImageSourceCreateWithURL(source as CFURL, nil), let metadata = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyTIFFDictionary] { properties[key] = metadata[key] }
            if options.location { properties[kCGImagePropertyGPSDictionary] = metadata[kCGImagePropertyGPSDictionary] }
        }
        var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif.removeValue(forKey: kCGImagePropertyExifMakerNote)
        exif[kCGImagePropertyExifColorSpace] = image.colorSpace?.name == CGColorSpace.sRGB ? 1 : 0xFFFF
        exif[kCGImagePropertyExifPixelXDimension] = image.width; exif[kCGImagePropertyExifPixelYDimension] = image.height
        properties[kCGImagePropertyExifDictionary] = exif
        let sourceTIFF = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var tiff: [CFString: Any] = [:]
        for key in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFImageDescription] { tiff[key] = sourceTIFF[key] }
        tiff[kCGImagePropertyTIFFSoftware] = "Silverphase"
        tiff[kCGImagePropertyTIFFOrientation] = 1
        if options.format == .tiff || options.format == .di { tiff[kCGImagePropertyTIFFCompression] = 1 }
        properties[kCGImagePropertyTIFFDictionary] = tiff
        if options.format.hasLossyQuality { properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0.1, options.quality)) }
        let preview = (options.format == .tiff && options.embedsPreview) || diPreview != nil
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, options.format.type.identifier as CFString, preview ? 2 : 1, nil) else { throw MobileFailure.message(TDetached("The export file could not be created", "无法创建导出文件", "無法創建匯出檔案")) }
        if let rating, [.jpeg, .png, .tiff].contains(options.format) {
            let metadata = CGImageMetadataCreateMutable()
            if let auxiliary = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] {
                for (key, value) in auxiliary {
                    CGImageMetadataSetValueMatchingImageProperty(metadata, kCGImagePropertyExifAuxDictionary,
                                                                  key, value as CFTypeRef)
                }
            }
            guard CGImageMetadataSetValueWithPath(metadata, nil, "xmp:Rating" as CFString,
                                                  NSNumber(value: rating.clamped(to: 0...5))) else {
                throw MobileFailure.message(TDetached("The export rating could not be written", "无法写入导出星级", "無法寫入匯出星級"))
            }
            CGImageDestinationAddImageAndMetadata(destination, written, metadata, properties as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, written, properties as CFDictionary)
        }
        if preview {
            let previewImage = diPreview ?? image
            let factor = min(1, 1024 / Double(max(previewImage.width, previewImage.height)))
            let small = CIImage(cgImage: previewImage).transformed(by: .init(scaleX: factor, y: factor))
            guard let page = context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: previewImage.colorSpace) else { throw MobileFailure.message(TDetached("The TIFF preview page could not be written", "无法写入 TIFF 预览页", "無法寫入 TIFF 預覽頁")) }
            CGImageDestinationAddImage(destination, page, nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw MobileFailure.message(TDetached("The export file was not written completely", "导出文件写入未完成", "匯出檔案寫入未完成")) }
    }

    private func failure() -> MobileFailure {
        MobileFailure.engine(String(cString: spk_last_error(engine)))
    }

    private func crop(_ image: CIImage, aspect: Double) -> CIImage {
        let rect = GalleryPreviewSizing.gateRect(in: image.extent, aspect: aspect)
        return image.cropped(to: rect).transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
    }
    private func captureDate(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let stamp = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String else { return nil }
        let date = stamp.prefix(10).split(separator: ":")
        guard date.count == 3 else { return nil }
        return "'" + date[0].suffix(2) + " " + date[1] + " " + date[2]
    }

    /// Internal placeholder for the non-optional MobileRender payload.
    /// Gallery comparisons are on demand. Interactive RAW frames only replace
    /// the processed canvas; the editor retains the last full comparison.
    private static let unusedComparison: CGImage? = {
        guard let space = CGColorSpace(name: CGColorSpace.rommrgb),
              let provider = CGDataProvider(data: Data([0, 0, 0, 0, 0, 0, 255, 255]) as CFData) else { return nil }
        return CGImage(width: 1, height: 1, bitsPerComponent: 16, bitsPerPixel: 64,
                       bytesPerRow: 8, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue).union(.byteOrder16Little),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric)
    }()

    /// Decode ordinary SDR JPEG at its working pixel size before sending it
    /// through the shared ICC/linear-ProPhoto conversion. Do not use this path
    /// for RAW, gain maps, high-bit-depth files, or multi-image containers.
    private static func galleryJPEGPreview(_ url: URL, metadata: MobileImageMetadata, megapixels: Double) -> CGImage? {
        guard metadata.typeIdentifier.flatMap(UTType.init)?.conforms(to: .jpeg) == true,
              metadata.megapixels > megapixels * 1.05,
              metadata.aspect.isFinite, metadata.aspect > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL,
                  [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (properties[kCGImagePropertyDepth] as? NSNumber)?.intValue == 8,
              CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) == nil,
              CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) == nil else { return nil }
        let aspect = max(metadata.aspect, 1 / metadata.aspect)
        let edge = Int((sqrt(megapixels * 1_000_000 * aspect)).rounded(.down))
        guard edge > 0, edge <= 16384,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
              ] as CFDictionary),
              image.bitsPerComponent == 8, let color = image.colorSpace, color.model == .rgb else { return nil }
        return image
    }

    private typealias Input = (buffer: MTLBuffer, width: Int, height: Int, original: CGImage, neutral: MTLBuffer?)

    private func sessionInput(url: URL, megapixels: Double, device: MTLDevice, recipe: [String: WireValue],
                              geometry: MobileGeometry, metadata: MobileImageMetadata, purpose: RenderPurpose,
                              galleryTrace: GalleryRenderTrace?) throws -> Input {
        let probe = purpose == .brightnessProbe && metadata.isRaw && geometry.value.isIdentity &&
            megapixels == MobilePreviewPolicy.megapixels(edge: CameraBrightnessFit.edge, aspect: metadata.aspect) &&
            recipe[MobileSimulationSize.key] == nil && !MobileFilmGate.presents(recipe) &&
            !MobileProcessContract.mixesFilm(recipe) && MobileProcessContract.rendersFilmColour(recipe) &&
            recipe["_interactivePreview"] == nil && recipe["_galleryPreview"] == nil && recipe["_exporting"] == nil
        let key = probe ? MobileRAWInput(url: url, recipe: recipe, knownVersion: RAWDecoder.knownVersion(for: url)) : nil
        if let key, meter?.key == key, let linear = meter?.linear,
           let original = Self.unusedComparison {
            // Reuse only when the non-optional render payload is valid.
            // A missing placeholder follows the normal decode/error path.
            decodeInfo = linear.info
#if DEBUG
            meterLinearHits += 1
#endif
            return (linear.buffer, linear.width, linear.height, original, nil)
        }
        let input = try decode(url: url, megapixels: megapixels, device: device, recipe: recipe,
                               geometry: geometry, metadata: metadata, purpose: purpose, galleryTrace: galleryTrace)
        try checkDecoder(url, recipe: recipe)
        if let key, meter?.key == key, input.neutral == nil, input.buffer.length <= 1_100_000 {
            meter?.linear = (input.buffer, input.width, input.height, decodeInfo)
        }
        return input
    }

    private typealias RAWImages = (CIImage, CIImage?, [String: WireValue])

    private func draftImage(key: MobileRAWInput.LiveKey?, recipe: [String: WireValue]) -> RAWImages? {
        guard let key, let liveRAW, liveRAW.key == key,
              liveRAW.filter.decoderVersion.rawValue == key.version else { return nil }
        let raw = liveRAW.filter
        // The key includes which axes are explicit. Clearing either axis
        // requires a fresh as-shot filter, never the last tick's neutral.
        if let t = recipe["_temperature"]?.doubleValue { raw.neutralTemperature = Float(t) }
        if let t = recipe["_tint"]?.doubleValue { raw.neutralTint = Float(t) }
        guard let image = raw.outputImage, image.extent == liveRAW.extent else { return nil }
#if DEBUG
        liveFilterHits += 1
#endif
        return (image, nil, liveRAW.info)
    }

    private func decode(url: URL, megapixels: Double, device: MTLDevice, recipe: [String: WireValue], geometry: MobileGeometry, metadata: MobileImageMetadata? = nil, purpose: RenderPurpose = .standard, galleryTrace: GalleryRenderTrace? = nil) throws -> Input {
        try autoreleasepool {
        var image: CIImage
        var comparison: CIImage?
        var suppliedMetadata = metadata
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--audit-export-legacy-work") { suppliedMetadata = nil }
#endif
        let inputMetadata = suppliedMetadata ?? MobileImageMetadata.read(url)
        let simulationSize = try MobileSimulationSize.workingSize(in: recipe, geometry: geometry, aspect: inputMetadata.aspect)
        let inputMP = min(megapixels, simulationSize.map(MobileSimulationSize.megapixels) ?? megapixels)
        let isRaw = inputMetadata.isRaw
        let gallery = recipe["_galleryPreview"]?.boolValue == true
        let liveRAW = isRaw && !gallery && recipe["_interactivePreview"]?.boolValue == true
        let skipComparison = gallery || liveRAW || purpose != .standard
        let preview = gallery || recipe["_repairPhotoPreviewEdges"]?.boolValue == true
        let type = inputMetadata.typeIdentifier.flatMap(UTType.init)
        let opaquePhoto = isRaw || type?.conforms(to: .jpeg) == true
            || type?.conforms(to: .heic) == true || type?.conforms(to: .heif) == true
        if isRaw {
            galleryTrace?.mark("RAW filter open start")
            let localContrast = recipe[MobileInputColor.rawDecodeLocalContrastKey]?.boolValue == true
            let useFilm = MobileProcessContract.rendersFilmColour(recipe)
            let allowDraft = liveRAW && purpose == .standard && useFilm && !MobileProcessContract.mixesFilm(recipe)
                && recipe["_exporting"] == nil && recipe["_lens"]?.boolValue != true
                && (recipe["_temperature"] != nil || recipe["_tint"] != nil)
            let key = allowDraft ? MobileRAWInput(url: url, recipe: recipe, knownVersion: RAWDecoder.knownVersion(for: url))?
                .liveKey(megapixels: inputMP, nativeMP: inputMetadata.megapixels,
                         availableBytes: Double(os_proc_available_memory()),
                         lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                         isDNG: type?.preferredFilenameExtension?.lowercased() == "dng") : nil
            let reused = draftImage(key: key, recipe: recipe)
            if reused == nil { self.liveRAW = nil }
            let decoded: RAWImages? = try reused ?? RAWDecoder.decode(url, useSystemLocalContrast: localContrast) { raw -> RAWImages? in
                try Task.checkCancellation()
                guard raw.nativeSize.width > 0, raw.nativeSize.height > 0 else { return nil }
                galleryTrace?.mark("RAW filter open end decoder=\(raw.decoderVersion.rawValue)")
                var comparison: CIImage?
                MobileInputColor.applyRAWDecodeSharpening(raw, recipe: recipe)
                // Some decoders change nativeSize after scaleFactor or outputImage.
                let native = raw.nativeSize
                let scale = min(1, sqrt(inputMP * 1_000_000 / (native.width * native.height)))
                raw.isDraftModeEnabled = useFilm && liveRAW && raw.decoderVersion.rawValue != "9.dng"
                let info: [String: WireValue] = [
                    "_temperature": .double(Double(raw.neutralTemperature)), "_tint": .double(Double(raw.neutralTint)),
                    "_asShotTemperature": .double(Double(raw.neutralTemperature)), "_asShotTint": .double(Double(raw.neutralTint)),
                    MobileInputColor.rawVersionKey: .string(raw.decoderVersion.rawValue),
                    "_draft": .bool(recipe["_interactivePreview"]?.boolValue == true),
                    "_raw": .bool(true), "_lensSupported": .bool(raw.isLensCorrectionSupported),
                    "_sourceAspect": .double(native.width / native.height)
                ]
                raw.isLensCorrectionEnabled = recipe["_lens"]?.boolValue ?? false
                if let temperature = recipe["_temperature"]?.doubleValue { raw.neutralTemperature = Float(temperature) }
                if let tint = recipe["_tint"]?.doubleValue { raw.neutralTint = Float(tint) }
                if MobileProcessContract.mixesFilm(recipe) || useFilm && !skipComparison && recipe["_exporting"]?.boolValue != true && recipe["_interactivePreview"]?.boolValue != true {
                    guard let display = RAWDecoder.companion(url, matching: raw, useSystemLocalContrast: localContrast) else { return nil }
                    MobileInputColor.applyRAWDecodeSharpening(display, recipe: recipe)
                    display.isDraftModeEnabled = false
                    display.isLensCorrectionEnabled = raw.isLensCorrectionEnabled
                    if let temperature = recipe["_temperature"]?.doubleValue { display.neutralTemperature = Float(temperature) }
                    if let tint = recipe["_tint"]?.doubleValue { display.neutralTint = Float(tint) }
                    guard let base = RAWDecoder.output(display, scale: scale) else { return nil }
                    comparison = preview && scale < 1 ? Self.stabilizeScaledRAWPreview(base) : base
                }
                if useFilm { MobileInputColor.prepareSceneLinearRAW(raw) }
                guard let output = RAWDecoder.output(raw, scale: scale) else { return nil }
                if let key, key.version == raw.decoderVersion.rawValue, scale < 1,
                   RAWDecoder.fitsNativeDNGBudget(native, availableBytes: Double(os_proc_available_memory())) {
                    self.liveRAW = LiveRAW(key: key, filter: raw, extent: output.extent, info: info)
                }
                // Repair scaled preview edges only, never touch export.
                let image = preview && scale < 1 ? Self.stabilizeScaledRAWPreview(output) : output
                return (image, comparison, info)
            }
            guard let decoded else {
                throw MobileFailure.message(TDetached("RAW decoding produced no output", "RAW 解码没有输出", "RAW 解碼沒有輸出"))
            }
            if let requested = recipe[MobileInputColor.rawVersionKey]?.stringValue,
               requested != decoded.2[MobileInputColor.rawVersionKey]?.stringValue {
                // The stock retry succeeded. Rebuild the exposure and cache key before rendering.
                throw MobileInputColor.DecoderChanged()
            }
            (image, comparison, decodeInfo) = decoded
        } else {
            decodeInfo = ["_raw": .bool(false), "_lensSupported": .bool(false)]
            let badge = MobileImageMetadata.formatBadge(for: inputMetadata.typeIdentifier) ?? "unknown"
            galleryTrace?.mark("encoded input open start; format=\(badge)")
            let input: CIImage
            if gallery, recipe["_galleryLegacyJPEG"]?.boolValue != true,
               let thumb = Self.galleryJPEGPreview(url, metadata: inputMetadata, megapixels: inputMP),
               let color = thumb.colorSpace {
                try Task.checkCancellation()
                input = CIImage(cgImage: thumb, options: [.colorSpace: color])
                galleryTrace?.mark("ImageIO JPEG working image \(thumb.width)x\(thumb.height)")
            } else {
                guard let full = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                    throw MobileFailure.message(TDetached("The image could not be read", "无法读取图像", "無法讀取影像"))
                }
                input = full
            }
            galleryTrace?.mark("encoded input open end")
            let scale = min(1, sqrt(inputMP * 1_000_000 / (input.extent.width * input.extent.height)))
            image = (gallery || (preview && opaquePhoto)) ? MobileSimulationSize.resizeForPreview(input, scale: scale)
                : input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let targetSize = simulationSize.map { size in
            let scale = min(1, sqrt(inputMP / MobileSimulationSize.megapixels(size)))
            return CGSize(width: max(1, (size.width * scale).rounded()),
                          height: max(1, (size.height * scale).rounded()))
        }
        func prepared(_ input: CIImage) -> CIImage {
            var output = targetSize.map { MobileSimulationSize.resize(input, to: $0) } ?? input
            if MobileFilmGate.presents(recipe) {
                output = geometry.apply(to: output)
                if let aspect = MobileFilmGate.aspect(for: output.extent.size, recipe: recipe) {
                    output = crop(output, aspect: aspect)
                }
            }
            return output
        }
        if !skipComparison || MobileProcessContract.mixesFilm(recipe) { comparison = prepared(comparison ?? image) }
        image = prepared(image)
#if SILVERPHASE_FILM_DAMAGE_LAB
        if !MobileFilmGate.presents(recipe),
           let upright = MobileFilmDamageRecipe.uprightAspect(raster: image.extent.size,
                        metadata: inputMetadata.aspect, sensor: decodeInfo["_sourceAspect"]?.doubleValue) {
            decodeInfo["_filmDamageUprightAspect"] = .double(upright)
        }
#endif
        galleryTrace?.mark("input geometry ready")
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, height > 0, width <= 16384, height <= 16384,
              width * height <= max(256, Int(megapixels * 1_000_000 * 1.05)),
              let buffer = device.makeBuffer(length: width * height * 16, options: .storageModeShared) else {
            throw MobileFailure.message(TDetached("This image is larger than the memory budget on this phone allows", "图像尺寸超出当前移动端内存预算", "影像尺寸超出目前移動端記憶體預算"))
        }
        let placed = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        try Task.checkCancellation()
        galleryTrace?.mark("CI context start")
        let context: CIContext
        if liveRAW {
            context = liveRAWContext ?? MobileInputColor.context(device: device)
            liveRAWContext = context
        } else {
            context = MobileInputColor.context(device: device)
        }
        galleryTrace?.mark("CI context end")
        defer { if !liveRAW { context.clearCaches() } }
        let originalScale = recipe["_exporting"]?.boolValue == true || recipe["_interactivePreview"]?.boolValue == true
            || recipe["_galleryPreview"]?.boolValue == true ? min(1, 256 / Double(max(width, height))) : 1
        guard let linear = MobileInputColor.linearProPhoto() else {
            throw MobileFailure.message(TDetached("The input colour space could not be created", "无法创建输入颜色空间", "無法建立輸入色彩空間"))
        }
        let original: CGImage?
        if skipComparison {
            original = Self.unusedComparison
            galleryTrace?.mark("skipped unused comparison decode")
        } else {
            galleryTrace?.mark("comparison decode start")
            if let working = CGColorSpace(name: CGColorSpace.rommrgb), let display = comparison {
                original = context.createCGImage(display.transformed(by: .init(translationX: -display.extent.minX, y: -display.extent.minY))
                    .transformed(by: .init(scaleX: originalScale, y: originalScale)),
                    from: CGRect(x: 0, y: 0, width: Double(width) * originalScale, height: Double(height) * originalScale).integral,
                    format: .RGBA16, colorSpace: working)
            } else { original = nil }
            galleryTrace?.mark("comparison decode end")
        }
        guard let original else {
            throw MobileFailure.message(TDetached("The input colour space could not be created", "无法创建输入颜色空间", "無法建立輸入色彩空間"))
        }
        galleryTrace?.mark("RAW/CI working pixel render start \(width)x\(height)")
        try Task.checkCancellation()
        context.render(placed, toBitmap: buffer.contents(), rowBytes: width * 16,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: linear)
        if preview && opaquePhoto {
            let count = Self.repairPhotoPreviewEdges(buffer.contents(), width: width, height: height)
            if count > 0 { galleryTrace?.mark("repaired \(count) partially transparent perimeter samples") }
        }
        galleryTrace?.mark("RAW/CI working pixel render end")
        try Task.checkCancellation()
        var neutral: MTLBuffer?
        if isRaw && MobileProcessContract.mixesFilm(recipe), let base = comparison {
            guard let other = device.makeBuffer(length: buffer.length, options: .storageModeShared) else {
                throw MobileFailure.message(TDetached("Insufficient memory for the RAW blend", "内存不足，无法混合 RAW", "記憶體不足，無法混合 RAW"))
            }
            context.render(base.transformed(by: .init(translationX: -base.extent.minX, y: -base.extent.minY)),
                           toBitmap: other.contents(), rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: linear)
            if preview { _ = Self.repairPhotoPreviewEdges(other.contents(), width: width, height: height) }
            neutral = other
        }
        return (buffer, width, height, original, neutral)
        }
    }

    // The film engine consumes RGB and ignores alpha. A clipped RAW/HEIC
    // perimeter sample can therefore become a bright line after inversion.
    // Repair only an outer sample when its immediate interior is fully opaque;
    // never crop, touch the interior, or apply this to an exported render.
    nonisolated static func repairPhotoPreviewEdges(_ bytes: UnsafeMutableRawPointer, width: Int, height: Int) -> Int {
        guard width >= 3, height >= 3 else { return 0 }
        let pixels = bytes.assumingMemoryBound(to: SIMD4<Float>.self)
        var repairs = 0
        func repair(_ outer: Int, _ inner: Int, _ deeper: Int) {
            guard pixels[outer].w < 0.99 else { return }
            let donor = abs(pixels[inner].w - 1) < 0.002 ? inner : deeper
            guard abs(pixels[donor].w - 1) < 0.002 else { return }
            pixels[outer] = pixels[donor]
            repairs += 1
        }
        for x in 0..<width {
            let interiorX = min(max(1, x), width - 2)
            repair(x, width + interiorX, min(2, height - 2) * width + interiorX)
            repair((height - 1) * width + x, (height - 2) * width + interiorX,
                   max(1, height - 3) * width + interiorX)
        }
        for y in 1..<(height - 1) {
            repair(y * width, y * width + 1, y * width + min(2, width - 2))
            repair(y * width + width - 1, y * width + width - 2, y * width + max(1, width - 3))
        }
        return repairs
    }


    /// Keep the exact raster extent and color values of the interior.
    /// The decoder's two-sample guard band, rather than the subject's
    /// brightness or alpha, determines which samples to rebuild.
    nonisolated static func stabilizeScaledRAWPreview(_ image: CIImage) -> CIImage {
        let raster = image.extent.integral
        guard !raster.isNull, !raster.isInfinite, raster.width > 8, raster.height > 8 else { return image }
        let valid = raster.insetBy(dx: 2, dy: 2)
        return image.cropped(to: valid).clampedToExtent().cropped(to: raster)
    }

}

#if DEBUG
extension MobileEngine {
    func auditInput(_ url: URL) throws -> [Double] {
        guard let device else { throw MobileFailure.message(TDetached("No Metal device", "没有 Metal 设备", "沒有 Metal 設備")) }
        let frame = try decode(url: url, megapixels: 2, device: device, recipe: [:], geometry: MobileGeometry())
        let pixels = frame.buffer.contents().assumingMemoryBound(to: Float.self)
        var samples: [Double] = []
        for y in 0..<24 { for x in 0..<16 {
            let sx = min(frame.width - 1, (2 * x + 1) * frame.width / 32)
            let sy = min(frame.height - 1, (2 * y + 1) * frame.height / 48)
            for c in 0..<3 { samples.append(Double(pixels[(sy * frame.width + sx) * 4 + c])) }
        } }
        return samples
    }
    func auditMemory() -> String { engine.map { String(cString: spk_memory_report($0)) } ?? "{}" }
}
#endif
