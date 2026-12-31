import CryptoKit
import CoreImage
import Foundation
import ImageIO
import Metal
import XCTest

/// Selected private photographs are external fixtures, never bundled or renamed
/// as the historical Nikon/A7 III oracle. Missing opt-in skips; a wrong file,
/// checksum, timeout or render is a failure once this gate is requested.
@MainActor
final class RealPhotoValidationTests: XCTestCase {
    private struct Manifest: Decodable { var fixtures: [Fixture] }
    private struct Fixture: Decodable {
        var role: String
        var relative_path: String
        var sha256: String
        var width: Int
        var height: Int
    }
    private func digest(_ url: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let bytes = try input.read(upToCount: 1024 * 1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private func fixture(_ role: String) throws -> (source: URL, copy: URL, record: Fixture) {
        guard let root = ProcessInfo.processInfo.environment["SILVERPHASE_VALIDATION_PHOTOS"] else {
            throw XCTSkip("Set SILVERPHASE_VALIDATION_PHOTOS to run the selected real-photo gate")
        }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let selectedManifest = ProcessInfo.processInfo.environment["SILVERPHASE_VALIDATION_MANIFEST"]
            .map { URL(fileURLWithPath: $0) } ?? repo.appending(path: "modern_UI/Spektrafilm/SpektrafilmTests/Fixtures/validation-manifest.json")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: selectedManifest))
        let record = try XCTUnwrap(manifest.fixtures.first { $0.role == role })
        let source = URL(fileURLWithPath: root).appending(path: record.relative_path)
        XCTAssertEqual(try digest(source), record.sha256, "fixture changed; update the reviewed manifest explicitly")
        let properties = try XCTUnwrap(CGImageSourceCreateWithURL(source as CFURL, nil))
        let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(properties, 0, nil) as? [CFString: Any])
        XCTAssertEqual(metadata[kCGImagePropertyPixelWidth] as? Int, record.width)
        XCTAssertEqual(metadata[kCGImagePropertyPixelHeight] as? Int, record.height)
        let directory = FileManager.default.temporaryDirectory.appending(path: "silverphase-real-validation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        print("real-photo fixture: \(role), \(record.width)x\(record.height), \(record.sha256)")
        return (source, copy, record)
    }
    private func wait(_ what: String, diagnostics: () -> String = { "" }, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(180)
        while !predicate() {
            guard Date() < deadline else { XCTFail("timed out: \(what) \(diagnostics())"); throw CocoaError(.coderInvalidValue) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    private func develop(_ role: String) async throws -> (Session, URL, URL, Fixture) {
        let (source, copy, record) = try fixture(role)
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport() // export owns the full render; no competing canvas job
        session.open(urls: [copy])
        try await wait("decode and engine warmup") { session.decoded != nil && session.serviceReady }
        var parameters = session.params
        parameters.grainActive = false
        parameters.glareActive = false
        session.params = parameters
        session.requestPrint()
        try await wait("first print", diagnostics: { "status=\(session.status), error=\(session.lastError ?? "none"), busy=\(session.busy), pending=\(session.scheduler.pending), session=\(session.serviceSessionIDForExport ?? "none"), live=\(session.renderer.live != nil)" }) {
            !session.busy && !session.scheduler.pending && session.frameStates[copy] == .processed && session.renderer.live != nil
        }
        XCTAssertEqual(session.renderCore, "native-metal")
        return (session, source, copy, record)
    }
    private func pixels(_ texture: MTLTexture, session: Session) throws -> [UInt16] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm,
            width: texture.width, height: texture.height, mipmapped: false)
        descriptor.storageMode = .shared
        let destination = try XCTUnwrap(session.renderer.device.makeTexture(descriptor: descriptor))
        let command = try XCTUnwrap(session.renderer.queue.makeCommandBuffer())
        let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        blit.copy(from: texture, to: destination)
        blit.endEncoding(); command.commit(); command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        var values = [UInt16](repeating: 0, count: texture.width * texture.height * 4)
        values.withUnsafeMutableBytes {
            destination.getBytes($0.baseAddress!, bytesPerRow: texture.width * 8,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return values
    }
    /// Pair with the iOS simulator's --grading-regression --grading-pixel-audit.
    /// Supply its Synthetic.tif and GradingPixelAudit folder, on the same Mac GPU.
    func testGradingMatchesMobileWorkingCanvas() async throws {
        guard let root = ProcessInfo.processInfo.environment["SILVERPHASE_GRADING_AUDIT"] else {
            throw XCTSkip("Set SILVERPHASE_GRADING_AUDIT to the simulator’s synthetic fixture directory")
        }
        let source = URL(fileURLWithPath: root).appending(path: "Synthetic.tif")
        let audit = source.deletingLastPathComponent().appending(path: "GradingPixelAudit")
        let session = Session()
        let decoded = try ImageDecoder.decode(source, settings: DecodeSettings())
        let frame = try ImageDecoder.engineFrame(from: decoded, device: session.renderer.device)
        for name in ["original", "blue commit", "wheel", "vibrance", "saturation"] {
            let json = try Data(contentsOf: audit.appending(path: name + ".json"))
            var wire = try JSONDecoder().decode([String: ParamValue].self, from: json)
            wire["input_color_space"] = .string("ProPhoto RGB")
            wire["input_cctf_decoding"] = .bool(false)
            wire["output_color_space"] = .string("ProPhoto RGB")
            wire["output_cctf_encoding"] = .bool(true)
            wire["product_defaults"] = .bool(true)
            let opened = try await session.client.open(frame, paramsDelta: wire)
            let result = try await session.client.render(.reprint, RenderRequest(sessionID: opened.sessionID, tier: "full"))
            let mac = try pixels(XCTUnwrap(result.texture), session: session)
            let raw = try Data(contentsOf: audit.appending(path: name + ".rgba16"))
            let mobile = raw.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
            guard mac.count == mobile.count else { return XCTFail("Different canvas sizes for " + name) }
            let diffs = mac.indices.filter { $0 % 4 != 3 }.map { abs(Int(mac[$0]) - Int(mobile[$0])) }.sorted()
            let maxError = try XCTUnwrap(diffs.last)
            print("grading parity [\(name)] RGB16 count=\(diffs.count) mean=\(Double(diffs.reduce(0,+))/Double(diffs.count)) p99=\(diffs[diffs.count*99/100]) max=\(maxError)")
            XCTAssertLessThanOrEqual(maxError, 2, name + ": same-host 16-bit working canvas")
        }
    }

    private func export(_ session: Session, source: URL, format: ExportFormat) async throws -> URL {
        var recipe = ExportRecipe()
        recipe.format = format
        recipe.folder = .fixed(path: source.deletingLastPathComponent().appending(path: "exports").path)
        recipe.subfolder = ""
        let size = try XCTUnwrap(session.decoded?.pixelSize)
        let context = NamingRule.Context(originalName: source.deletingPathExtension().lastPathComponent,
            filmStock: session.params.filmStock, printStock: session.params.printStock,
            pixelSize: size, counter: 1, date: Date())
        let result = try await Exporter.export(session: session, recipe: recipe, context: context,
            sessionID: try XCTUnwrap(session.serviceSessionIDForExport))
        guard case .wrote(let files, _, _) = result else { throw CocoaError(.fileWriteUnknown) }
        return try XCTUnwrap(files.first)
    }
    private func validate(_ role: String, exportFiles: Bool) async throws {
        let (session, original, copy, record) = try await develop(role)
        // The canvas owns the active print. An evictable cache may refuse it under
        // memory pressure, so cache retention is not the completion contract.
        let before = try pixels(XCTUnwrap(session.renderer.live), session: session)
        let prior = session.renderer.live
        var changed = session.params
        changed.printBrightnessStops += 0.7
        session.params = changed
        try await wait("exposure edit") { session.renderer.live !== prior && !session.busy && !session.scheduler.pending }
        let edited = try pixels(XCTUnwrap(session.renderer.live), session: session)
        XCTAssertFalse(before.elementsEqual(edited), "an exposure edit must reach the actual pixels")
        let next = session.renderer.live
        changed.printBrightnessStops -= 0.7
        session.params = changed
        try await wait("exposure reset") { session.renderer.live !== next && !session.busy && !session.scheduler.pending }
        let reset = try pixels(XCTUnwrap(session.renderer.live), session: session)
        XCTAssertTrue(before.elementsEqual(reset), "deterministic reset must recover the original render")
        if exportFiles {
            for format in [ExportFormat.tiff, .jpeg] {
                let file = try await export(session, source: copy, format: format)
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                let size = try XCTUnwrap(session.decoded?.pixelSize)
                XCTAssertEqual(image.width, Int(size.width))
                XCTAssertEqual(image.height, Int(size.height))
                XCTAssertEqual(image.bitsPerComponent, format == .tiff ? 16 : 8)
                let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
                XCTAssertNotNil(properties[kCGImagePropertyProfileName], "finished RGB export must have an ICC profile")
                XCTAssertGreaterThan(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 0)
            }
        }
        XCTAssertEqual(try digest(original), record.sha256, "validation must never edit the source photo")
    }
    /// Avoid identity recovery from a prior test's now-absent temporary
    /// copy. These tests distinguish a genuinely new RAW from restored edits.
    private func isolateCameraMatchSidecars() throws {
        let previous = Sidecar.storeDirectory
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "silverphase-camera-match-sidecars-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Sidecar.useStore(at: directory)
        addTeardownBlock {
            Sidecar.useStore(at: previous)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func brightnessCode(_ texture: MTLTexture, session: Session) throws -> Double {
        let values = try pixels(texture, session: session)
        let samples = stride(from: 0, to: values.count, by: 4 * 97).map { i in
            0.2126 * Double(values[i]) + 0.7152 * Double(values[i+1]) + 0.0722 * Double(values[i+2])
        }.sorted()
        return samples[samples.count / 2] / 65535
    }

    /// Exercise the real editor's open and camera-meter selection, not a
    /// synthetic fit oracle. The release-case manifest supplies two RAWs.
    /// Compare the old independent camera samples and the shared native
    /// materialization with the exact same Apple RAW settings, on two real
    /// orientations/scenes. The primary frame remains native Float32.
    func testSharedNativeRAWMeterSamplesAndFinalPrintMatchLegacy() async throws {
        let session = Session()
        let device = session.renderer.device
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func relative(_ a: EngineFrame, _ b: EngineFrame) -> Double {
            XCTAssertEqual(a.width, b.width); XCTAssertEqual(a.height, b.height)
            let count = min(a.width*a.height*4, b.width*b.height*4)
            let x = a.buffer.contents().bindMemory(to: Float.self, capacity: count)
            let y = b.buffer.contents().bindMemory(to: Float.self, capacity: count)
            var error = 0.0, signal = 0.0
            for i in stride(from: 0, to: count, by: 4*29) {
                for k in 0..<3 { error += Double(abs(x[i+k] - y[i+k])); signal += Double(abs(y[i+k])) }
            }
            return error / max(1e-6, signal)
        }
        func textureError(_ a: MTLTexture, _ b: MTLTexture) throws -> (mean: Double, p99: Double) {
            XCTAssertEqual(a.width, b.width); XCTAssertEqual(a.height, b.height)
            let x = try pixels(a, session: session), y = try pixels(b, session: session)
            let diffs = stride(from: 0, to: min(x.count,y.count), by: 4*29).flatMap { i in
                (0..<3).map { Double(abs(Int(x[i+$0]) - Int(y[i+$0]))) / 65535.0 }
            }.sorted()
            return (diffs.reduce(0,+)/Double(diffs.count), diffs[diffs.count*99/100])
        }
        let cases = [("roof-sky-portrait", 3400.0, -12.0), ("train-clouds-portrait", 7300.0, 28.0), ("white-bird", 5600.0, 0.0)]
        for (role,temp,tint) in cases {
            let (original, copy, record) = try fixture(role)
            var settings = DecodeSettings()
            settings.whiteBalance = .custom
            settings.temperature = temp
            settings.tint = tint
            let old = try ImageDecoder.decode(copy, settings: settings)
            let oldOriginal = try XCTUnwrap(ImageDecoder.makePreviewTexture(old, device: device, maxEdge: 1080, storageMode: .shared))
            let oldReference = try CameraBrightnessFit.reference(display: old.display, context: ImageDecoder.context, space: space)
            let oldMeter = try ImageDecoder.engineFrame(from: old.linear, device: device, maxEdge: CameraBrightnessFit.edge)
            let oldNativeHash: String = try autoreleasepool {
                let frame = try ImageDecoder.engineFrame(from: old, device: device)
                let bytes = Data(bytesNoCopy: frame.buffer.contents(), count: frame.width*frame.height*16, deallocator: .none)
                return withExtendedLifetime(frame.buffer) { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
            }
            let fresh = try ImageDecoder.decode(copy, settings: settings)
            XCTAssertFalse(old.lifetime === fresh.lifetime)
            XCTAssertNil(fresh.lifetime.meterReference); XCTAssertNil(fresh.lifetime.meterLinear)
            XCTAssertEqual(old.pixelSize, fresh.pixelSize)
            let newOriginal = try XCTUnwrap(ImageDecoder.makePreparedPreviewTexture(fresh, device: device, maxEdge: 1080,
                prepareMeter: true, storageMode: .shared))
            let newReference = try XCTUnwrap(fresh.lifetime.meterReference)
            let native = try ImageDecoder.engineFrame(from: fresh, device: device)
            let newNativeHash: String = autoreleasepool {
                let bytes = Data(bytesNoCopy: native.buffer.contents(), count: native.width*native.height*16, deallocator: .none)
                return withExtendedLifetime(native.buffer) { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
            }
            XCTAssertEqual(newNativeHash, oldNativeHash, "The shared meter path must not modify native float pixels or geometry")
            let newMeter = try ImageDecoder.meterFrame(from: native, device: device)
            fresh.lifetime.keepMeterLinear(newMeter)
            XCTAssertTrue(fresh.lifetime.meterLinear?.buffer === newMeter.buffer)
            let refDelta = zip(oldReference.quantiles,newReference.quantiles).map { abs($0-$1) }.max() ?? 0
            let nearWhiteDelta = abs(oldReference.nearWhite-newReference.nearWhite)
            let meterDiff = relative(newMeter, oldMeter)
            let originalDiff = try textureError(oldOriginal,newOriginal)
            XCTAssertLessThan(refDelta, 0.006)
            XCTAssertLessThan(nearWhiteDelta, 0.005)
            XCTAssertLessThan(meterDiff, 0.025)
            XCTAssertLessThan(originalDiff.mean, 0.003)
            XCTAssertLessThan(originalDiff.p99, 0.02)
            var p = FilmParams.initial(for: copy)
            p.grainActive = false; p.glareActive = false
            let delta = CameraBrightnessMatch.renderInputs(for: p)
            func fit(_ reference: CameraBrightnessFit.Sample, _ frame: EngineFrame) async -> Result<CameraBrightnessMatch.Fit, Error> {
                do { return .success(try await CameraBrightnessMatch.exposure(reference: reference, frame: frame, params: delta, device: device)) }
                catch { return .failure(error) }
            }
            let oldFit = await fit(oldReference,oldMeter)
            let newFit = await fit(newReference,newMeter)
            switch (oldFit,newFit) {
            case (.success(let a),.success(let b)):
                XCTAssertEqual(a.highlightLimited,b.highlightLimited)
                XCTAssertEqual(a.exposure,b.exposure,accuracy: 0.03)
                func printAt(_ ev: Double) async throws -> MTLTexture {
                    var sidecar = Sidecar()
                    var printParams = p
                    printParams.cameraTone.matchedCameraExposure = ev
                    sidecar.params = printParams
                    let opened = try await session.client.open(native, paramsDelta: Session.openDelta(sidecar: sidecar, previewLongEdge: 1080))
                    let result = try await session.client.render(.reprint, RenderRequest(sessionID: opened.sessionID))
                    return try XCTUnwrap(result.texture)
                }
                let aPrint = try await printAt(a.exposure), bPrint = try await printAt(b.exposure)
                let finalDiff = try textureError(aPrint,bPrint)
                print("WB-SHARED role=\(role) rawBytesEqual=\(newNativeHash == oldNativeHash) referenceDelta=\(refDelta) nearWhiteDelta=\(nearWhiteDelta) meterRelative=\(meterDiff) originalMean=\(originalDiff.mean) oldEV=\(a.exposure) newEV=\(b.exposure) finalMean=\(finalDiff.mean) finalP99=\(finalDiff.p99) highlightLimited=\(b.highlightLimited)")
                XCTAssertLessThan(finalDiff.mean,0.015)
                XCTAssertLessThan(finalDiff.p99,0.04)
            case (.failure(let a),.failure(let b)):
                XCTAssertEqual(String(describing:a),String(describing:b))
                print("WB-SHARED role=\(role) both fits refused \(a), referenceDelta=\(refDelta), meterRelative=\(meterDiff)")
            default:
                XCTFail("The shared meter path changed whether the original can be matched: \(role)")
            }
            await session.client.stop()
            XCTAssertEqual(try digest(original), record.sha256)
        }
    }

    func testSharedRawMeterLifetimeWithResizeDigitalScanAndExport() async throws {
        try isolateCameraMatchSidecars()
        let (original, copy, record) = try fixture("train-clouds-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        defer { session.flushSave(); session.endBatchExport() }
        session.open(urls: [copy])
        try await wait("initial match") { session.renderer.live != nil && !session.busy && !session.scheduler.pending }
        let old = try XCTUnwrap(session.decoded)
        let originalFit = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
        XCTAssertNotNil(old.lifetime.meterReference); XCTAssertNotNil(old.lifetime.meterLinear)
        session.selectDigitalScan()
        _ = await session.ensureDeveloped()
        var p = session.params
        p.filmStrength = 50
        // Resized/partial-strength input cannot share its geometry with
        // the unclipped RAW meter. A replaced decode must not inherit the
        // old identity's sample; it may defer metering until it is needed.
        p.filmImageLongEdge = 1600
        session.params = p
        _ = await session.ensureDeveloped()
        try await wait("digital/mixed resized render") {
            session.serviceSessionIDForExport != nil && !session.busy && !session.scheduler.pending
        }
        let current = try XCTUnwrap(session.decoded)
        if current.lifetime === old.lifetime {
            XCTAssertNotNil(current.lifetime.meterLinear)
        } else {
            XCTAssertNil(current.lifetime.meterLinear, "a digital/mixed decode without a new fit must not inherit the old sample")
        }
        let file = try await export(session, source: copy, format: .jpeg)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertNotNil((CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyProfileName])
        XCTAssertEqual(max(image.width,image.height),1600)
        XCTAssertEqual(try digest(original), record.sha256)
        XCTAssertNotNil(session.params.cameraTone.matchedCameraExposure)
        session.setEditorMeter(EditorMeter.original)
        _ = await session.ensureDeveloped()
        XCTAssertNotNil(session.params.cameraTone.matchedCameraExposure)
        XCTAssertNotNil(session.decoded?.lifetime.meterLinear)
        print("WB-SHARED export digital mixed 1600px; initial EV \(originalFit), final \(String(describing:session.params.cameraTone.matchedCameraExposure))")
    }

    func testReusableRAWPreviewMatchesFreshDecodeAndFreezesPriorSamples() async throws {
        let (_, frame, _) = try fixture("roof-sky-portrait")
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let key = InteractiveRAWDecoder.Key(url: frame, edge: 1080, lensCorrection: false,
                                             sharpening: false, localContrast: false)
        let decoder = InteractiveRAWDecoder(key: key, device: device, parallelPreparation: true)
        func sample(_ d: DecodedImage) throws -> [Float] {
            let f = try ImageDecoder.engineFrame(from: d, device: device)
            let values = f.buffer.contents().bindMemory(to: Float.self, capacity: f.width * f.height * 4)
            return stride(from: 0, to: f.width * f.height * 4, by: 4 * 97)
                .flatMap { [values[$0], values[$0+1], values[$0+2]] }
        }
        func error(_ a: [Float], _ b: [Float]) -> Double {
            let sum = zip(a, b).reduce(0.0) { $0 + Double(abs($1.0 - $1.1)) }
            let signal = b.reduce(0.0) { $0 + Double(abs($1)) }
            return sum / max(1e-6, signal)
        }
        var first: DecodedImage?
        var firstSample: [Float] = []
        var last: [Float] = []
        for (temperature, tint) in [(4500.0, 0.0), (6500, 20), (3500, -20)] {
            var settings = DecodeSettings()
            settings.whiteBalance = .custom
            settings.temperature = temperature
            settings.tint = tint
            let t0 = ProcessInfo.processInfo.systemUptime
            let reused = try decoder.decode(settings: settings, checkpoint: {})
            let reuseMs = Int((ProcessInfo.processInfo.systemUptime - t0)*1000)
            let fresh = try ImageDecoder.decode(frame, settings: settings, rawPreviewEdge: 1080)
            XCTAssertEqual(reused.pixelSize, fresh.pixelSize)
            XCTAssertEqual(reused.linear.extent, fresh.linear.extent)
            XCTAssertEqual(reused.display.extent, fresh.display.extent)
            XCTAssertEqual(reused.decoderVersion, fresh.decoderVersion)
            XCTAssertEqual(reused.asShotTemperature, fresh.asShotTemperature)
            XCTAssertEqual(reused.asShotTint, fresh.asShotTint)
            let current = try sample(reused)
            let expected = try sample(fresh)
            let linearError = error(current, expected)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let refA = try CameraBrightnessFit.reference(display: reused.display, context: ImageDecoder.context, space: space)
            let refB = try CameraBrightnessFit.reference(display: fresh.display, context: ImageDecoder.context, space: space)
            let lumaDiff = zip(refA.quantiles, refB.quantiles).map { abs($0-$1) }.max() ?? 0
            print("WB-REUSABLE temp=\(temperature) tint=\(tint) reuseMs=\(reuseMs) linearRelativeError=\(linearError) referenceMaxDelta=\(lumaDiff)")
            // The eager preview uses CI's existing half-float working format;
            // any added quantization must be far below a visible WB change.
            XCTAssertLessThan(linearError, 0.005)
            XCTAssertLessThan(lumaDiff, 0.01)
            if let first {
                XCTAssertEqual(try sample(first), firstSample, "a subsequent filter mutation changed the previous published snapshot")
                XCTAssertGreaterThan(error(current, last), 0.02, "the WB tick did not change actual pixels")
            } else {
                first = reused
                firstSample = current
            }
            last = current
        }
    }

    /// Measure the actual hover/drag/release entry points. A predictive
    /// warmup is measured separately from pointer-down response, not hidden
    /// from the report. No fixed timing assertion depends on this Mac's load.
    func testWBHoverAndFastReleaseProbe() async throws {
        try isolateCameraMatchSidecars()
        let (_, frame, _) = try fixture("train-clouds-portrait")
        let (_, second, _) = try fixture("roof-sky-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        // Match the previous PR's timing harness: no independent native
        // canvas render competing with the settled live print.
        session.beginBatchExport()
        defer { session.setWhiteBalanceHover(false); session.renderer.needsDraw = nil; session.flushSave(); session.endBatchExport() }
        session.open(urls: [frame, second])
        try await wait("initial preview") {
            session.renderer.live != nil && !session.busy && !session.scheduler.pending && !session.fullPending &&
            session.frameStates[frame] == .processed
        }
        session.renderer.viewport.fit()
        for mode in ["regular", "cold-single", "cold-temperature", "cold-tint", "warm-temperature", "warm-tint", "cold-short"] {
            var warmMs: Int? = nil
            if mode.hasPrefix("warm") {
                session.endBatchExport()
                let warmStart = ProcessInfo.processInfo.systemUptime
                session.setWhiteBalanceHover(true)
                try await wait("hover prepared RAW pair") { session.whiteBalancePreviewWarmed }
                warmMs = Int((ProcessInfo.processInfo.systemUptime - warmStart)*1000)
                session.beginBatchExport()
            }
            var previous = session.renderer.live
            var releaseAt: Double? = nil
            var events: [String] = []
            let start = ProcessInfo.processInfo.systemUptime
            session.renderer.needsDraw = { [weak session] in
                guard let session, let tex = session.renderer.live, tex !== previous else { return }
                previous = tex
                XCTAssertNotNil(session.scheduler.sent.cameraTone.matchedCameraExposure)
                XCTAssertEqual(session.scheduler.sent.cameraTone.matchedCameraDecode, session.params.cameraTone.matchedCameraDecode)
                if releaseAt != nil { XCTAssertNil(session.decoded?.rawPreviewEdge) }
                events.append("\(Int((ProcessInfo.processInfo.systemUptime-start)*1000))ms temp=\(Int(session.sidecar.decode.temperature)) tint=\(Int(session.sidecar.decode.tint)) edge=\(String(describing:session.decoded?.rawPreviewEdge)) released=\(releaseAt != nil)")
            }
            session.parameterInteraction(true)
            if mode == "cold-short" {
                session.setTemperature(4400)
                try await Task.sleep(for: .milliseconds(100))
            } else if mode == "cold-single" {
                session.setTemperature(3400)
                try await Task.sleep(for: .milliseconds(2200))
            } else {
                for i in 0..<30 {
                    if mode == "regular" {
                        var p = session.params
                        p.printBrightnessStops = Double(i+1)/30
                        session.params = p
                    } else if mode.contains("tint") { session.setTint(Double(-30+i*2)) }
                    else { session.setTemperature(Double(4400+i*100)) }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            releaseAt = ProcessInfo.processInfo.systemUptime-start
            session.parameterInteraction(false)
            session.setWhiteBalanceHover(false)
            _ = await session.ensureDeveloped()
            try await wait("final WB with exact native RAW") {
                session.decoded?.rawPreviewEdge == nil && session.serviceSessionIDForExport != nil &&
                !session.busy && !session.scheduler.pending && !events.isEmpty
            }
            XCTAssertEqual(session.sidecar.decode, session.decode)
            XCTAssertNotNil(session.params.cameraTone.matchedCameraExposure)
            XCTAssertEqual(session.params.cameraTone.matchedCameraDecode, session.scheduler.sent.cameraTone.matchedCameraDecode)
            if mode == "cold-short" { XCTAssertEqual(session.decode.temperature, 4400) }
            else if mode == "cold-single" { XCTAssertEqual(session.decode.temperature, 3400) }
            else if mode.contains("tint") { XCTAssertEqual(session.decode.tint, 28) }
            else if mode != "regular" { XCTAssertEqual(session.decode.temperature, 7300) }
            if mode.hasPrefix("warm") {
                XCTAssertTrue(events.contains { $0.hasSuffix("released=false") }, "a warmed drag must present a live frame")
            }
            let done = Int((ProcessInfo.processInfo.systemUptime-start)*1000)
            print("WB-HOVER mode=\(mode) warmMs=\(String(describing:warmMs)) releaseMs=\(Int(releaseAt!*1000)) settleMs=\(done) events=\(events)")
            session.renderer.needsDraw = nil
        }
        // A warmup in flight must not attach itself to a different photo.
        session.endBatchExport()
        session.setWhiteBalanceHover(true)
        try await Task.sleep(for: .milliseconds(250))
        session.click(second)
        session.setWhiteBalanceHover(false)
        try await wait("next photo after canceled hover") {
            session.selection == second && session.renderer.live != nil && !session.busy &&
            !session.scheduler.pending && session.frameStates[second] == .processed
        }
        XCTAssertFalse(session.whiteBalancePreviewWarmed)
        XCTAssertEqual(session.decoded?.sourceURL, second)
        XCTAssertEqual(session.decode.whiteBalance, .asShot)
    }

    func testWBLatencyProbe() async throws {
        try isolateCameraMatchSidecars()
        let (_, frame, _) = try fixture("train-clouds-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        defer { session.renderer.needsDraw = nil; session.flushSave(); session.endBatchExport() }
        session.open(urls: [frame])
        try await wait("initial print") {
            session.renderer.live != nil && !session.busy && !session.scheduler.pending &&
            session.frameStates[frame] == .processed
        }
        for mode in ["regular", "match-wb-single", "match-wb-sweep", "match-tint-sweep", "balanced-wb-single", "balanced-wb-sweep", "balanced-tint-sweep"] {
            if mode == "balanced-wb-single" {
                session.setEditorMeter("balanced")
                _ = await session.ensureDeveloped()
                try await wait("balanced settled") { !session.busy && !session.scheduler.pending }
            }
            var last = session.renderer.live
            var events: [String] = []
            let t0 = ProcessInfo.processInfo.systemUptime
            var releaseAt: Double? = nil
            let count = session.decodeCount
            session.renderer.needsDraw = { [weak session] in
                guard let session, let tex = session.renderer.live, tex !== last else { return }
                last = tex
                let dt = Int((ProcessInfo.processInfo.systemUptime - t0)*1000)
                events.append("\(dt)ms temp=\(Int(session.sidecar.decode.temperature)) tint=\(Int(session.sidecar.decode.tint)) edge=\(String(describing: session.decoded?.rawPreviewEdge)) match=\(String(describing: session.scheduler.sent.cameraTone.matchedCameraExposure)) released=\(releaseAt != nil)")
            }
            session.parameterInteraction(true)
            if mode == "regular" {
                for i in 0..<30 {
                    var p = session.params
                    p.printBrightnessStops = Double(i+1)/30
                    session.params = p
                    try await Task.sleep(for: .milliseconds(100))
                }
            } else if mode.hasSuffix("-single") {
                session.setTemperature(mode.hasPrefix("match") ? 3400 : 4200)
                try await Task.sleep(for: .milliseconds(2200))
            } else {
                for i in 0..<30 {
                    if mode.contains("tint") { session.setTint(Double(-30 + i * 2)) }
                    else { session.setTemperature(Double(4400 + i*100)) }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            releaseAt = ProcessInfo.processInfo.systemUptime - t0
            session.parameterInteraction(false)
            _ = await session.ensureDeveloped()
            try await wait("settled \(mode)") {
                !session.busy && !session.scheduler.pending &&
                session.decoded?.rawPreviewEdge == nil &&
                session.serviceSessionIDForExport != nil
            }
            let done = ProcessInfo.processInfo.systemUptime - t0
            XCTAssertEqual(session.sidecar.decode, session.decode)
            if mode.hasPrefix("match") {
                XCTAssertNotNil(session.params.cameraTone.matchedCameraExposure)
                XCTAssertEqual(session.params.cameraTone.matchedCameraDecode, session.scheduler.sent.cameraTone.matchedCameraDecode)
                XCTAssertFalse(events.contains { $0.contains("match=nil") }, "Never publish an unresolved camera fit")
            }
            if mode != "regular" {
                for event in events where event.hasSuffix("released=true") {
                    XCTAssertTrue(event.contains("edge=nil"), "Never publish a draft-tier frame after release")
                    XCTAssertTrue(event.contains("temp=\(Int(session.decode.temperature)) tint=\(Int(session.decode.tint))"))
                }
            }
            print("WB-LATENCY mode=\(mode) releaseMs=\(Int(releaseAt!*1000)) settleMs=\(Int(done*1000)) decodes=\(session.decodeCount-count) events=\(events)")
        }
    }

    func testFailedNativeWBStopsAndExplicitRetryRecovers() async throws {
        try isolateCameraMatchSidecars()
        let (session, source, copy, record) = try await develop("train-clouds-portrait")
        defer { session.flushSave(); session.endBatchExport() }
        let initial = try XCTUnwrap(session.renderer.live)
        session.parameterInteraction(true)
        session.setTemperature(3400)
        try await wait("matched WB draft") {
            session.decoded?.rawPreviewEdge != nil && session.renderer.live !== initial &&
                !session.busy && !session.scheduler.pending
        }
        let draft = try XCTUnwrap(session.renderer.live)
        let beforeRelease = session.decodeCount
        // Only take the disposable working copy offline. A decode failure
        // after a successful draft used to start an unbounded reopen loop.
        let offline = copy.appendingPathExtension("offline")
        try FileManager.default.moveItem(at: copy, to: offline)
        var completed = false
        let export = Task {
            session.parameterInteraction(false)
            let id = await session.ensureDeveloped()
            XCTAssertNil(id)
            completed = true
        }
        defer { export.cancel() }
        try await wait("export sees the failed native reopen") { completed }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(session.decodeCount, beforeRelease + 1)
        XCTAssertNil(session.decoded)
        XCTAssertNil(session.serviceSessionIDForExport)
        XCTAssertTrue(session.renderer.live === draft)
        XCTAssertNotNil(session.lastError)
        XCTAssertEqual(session.decode.temperature, 3400)

        try FileManager.default.moveItem(at: offline, to: copy)
        let retried = await session.ensureDeveloped()
        XCTAssertNotNil(retried)
        XCTAssertEqual(retried, session.serviceSessionIDForExport)
        XCTAssertNil(session.decoded?.rawPreviewEdge)
        XCTAssertTrue(session.renderer.live !== draft)
        XCTAssertEqual(session.sidecar.decode.temperature, 3400)
        XCTAssertEqual(try digest(source), record.sha256)
    }

    /// Force a new WB tick at the handoff to the engine, instead of relying
    /// on mouse speed or a fixed GPU timing threshold. Both matching modes
    /// must present a completed in-order draft while dragging and settle at
    /// the exact current value afterwards.
    func testProgressiveWBPreviewWithNewerTickQueued() async throws {
        try isolateCameraMatchSidecars()
        let (_, frame, _) = try fixture("train-clouds-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        defer { session.renderer.needsDraw = nil; session.afterOpenDeltaForTesting = nil; session.flushSave(); session.endBatchExport() }
        session.open(urls: [frame])
        try await wait("initial native RAW") {
            session.renderer.live != nil && !session.busy && !session.scheduler.pending &&
            session.frameStates[frame] == .processed
        }
        for meter in [EditorMeter.original, "balanced"] {
            session.setEditorMeter(meter)
            _ = await session.ensureDeveloped()
            try await wait("meter settles") { !session.busy && !session.scheduler.pending }
            let firstTemp = meter == EditorMeter.original ? 4500.0 : 5100.0
            let latestTemp = meter == EditorMeter.original ? 6500.0 : 7100.0
            let firstTint = meter == EditorMeter.original ? -15.0 : -25.0
            let latestTint = meter == EditorMeter.original ? 20.0 : 30.0
            let firstPixels = try pixels(XCTUnwrap(session.renderer.live), session: session)
            var last = session.renderer.live
            var updated = false
            var released = false
            var intermediates: [Double] = []
            var afterRelease: [(Double, Double, Int?)] = []
            session.afterOpenDeltaForTesting = { [weak session] in
                guard let session, session.decoded?.rawPreviewEdge != nil, !updated else { return }
                updated = true
                session.setTemperature(latestTemp)
                session.setTint(latestTint)
            }
            session.renderer.needsDraw = { [weak session] in
                guard let session, let tex = session.renderer.live, tex !== last else { return }
                last = tex
                if meter == EditorMeter.original {
                    XCTAssertNotNil(session.scheduler.sent.cameraTone.matchedCameraExposure)
                    XCTAssertEqual(session.scheduler.sent.cameraTone.matchedCameraDecode, session.params.cameraTone.matchedCameraDecode)
                }
                if released {
                    afterRelease.append((session.sidecar.decode.temperature, session.sidecar.decode.tint, session.decoded?.rawPreviewEdge))
                } else if session.decoded?.rawPreviewEdge != nil {
                    intermediates.append(session.sidecar.decode.temperature)
                }
            }
            session.parameterInteraction(true)
            session.setTemperature(firstTemp)
            session.setTint(firstTint)
            try await wait("progressive WB preview with a queued tick") { updated && intermediates.contains(firstTemp) }
            XCTAssertEqual(session.decode.temperature, latestTemp)
            XCTAssertFalse(firstPixels.elementsEqual(try pixels(XCTUnwrap(session.renderer.live), session: session)))
            released = true
            session.parameterInteraction(false)
            _ = await session.ensureDeveloped()
            try await wait("final native WB") {
                !session.busy && !session.scheduler.pending && session.decoded?.rawPreviewEdge == nil &&
                session.serviceSessionIDForExport != nil && !afterRelease.isEmpty
            }
            XCTAssertTrue(afterRelease.allSatisfy { $0.0 == latestTemp && $0.1 == latestTint && $0.2 == nil })
            XCTAssertEqual(session.sidecar.decode.temperature, latestTemp)
            XCTAssertEqual(session.sidecar.decode.tint, latestTint)
            session.renderer.needsDraw = nil
            session.afterOpenDeltaForTesting = nil
            if meter == EditorMeter.original {
                let match = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
                let settled = try brightnessCode(XCTUnwrap(session.renderer.live), session: session)
                session.setEditorMeter(meter)
                _ = await session.ensureDeveloped()
                XCTAssertEqual(try XCTUnwrap(session.params.cameraTone.matchedCameraExposure), match, accuracy: 0.03)
                XCTAssertEqual(try brightnessCode(XCTUnwrap(session.renderer.live), session: session), settled, accuracy: 0.025)
            }
        }
    }

    func testCameraMatchFreshOpenAndManualReselect() async throws {
        try isolateCameraMatchSidecars()
        let (_, copy, _) = try fixture("roof-sky-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        defer { session.renderer.needsDraw = nil; session.flushSave(); session.endBatchExport() }
        var sent: [(Double?, Bool?)] = []
        var previousTexture: MTLTexture?
        session.renderer.needsDraw = { [weak session] in
            guard let session, let texture = session.renderer.live,
                  previousTexture !== texture else { return }
            previousTexture = texture
            let tone = session.scheduler.sent.cameraTone
            sent.append((tone.matchedCameraExposure, tone.cameraBrightnessMatchFailed))
        }
        session.open(urls: [copy])
        try await wait("fresh RAW preview without a second meter click", diagnostics: { session.status }) {
            session.selection == copy && session.renderer.live != nil && !session.busy &&
                !session.scheduler.pending && session.frameStates[copy] == .processed
        }
        XCTAssertEqual(session.params.editorMeter, EditorMeter.original)
        XCTAssertEqual(session.params.filmStock, FilmParams.default.filmStock)
        XCTAssertEqual(session.decode.whiteBalance, .asShot)
        XCTAssertEqual(session.renderCore, "native-metal")
        let first = session.params.cameraTone.matchedCameraExposure
        print("camera-match initial EV=\(String(describing: first)), failure=\(session.cameraBrightnessMessage), frames=\(sent)")
        XCTAssertNotNil(first)
        XCTAssertTrue(sent.allSatisfy { $0.0 != nil || $0.1 == true })
        let initialBrightness = try brightnessCode(XCTUnwrap(session.renderer.live), session: session)
        session.setEditorMeter(EditorMeter.original)
        _ = await session.ensureDeveloped()
        try await wait("manual reselect settles") { !session.busy && !session.scheduler.pending }
        let repeated = session.params.cameraTone.matchedCameraExposure
        let repeatedBrightness = try brightnessCode(XCTUnwrap(session.renderer.live), session: session)
        print("camera-match reselect EV=\(String(describing: repeated)) median encoded preview luma=\(initialBrightness) -> \(repeatedBrightness)")
        if let first, let repeated { XCTAssertEqual(first, repeated, accuracy: 0.03) }
        XCTAssertEqual(initialBrightness, repeatedBrightness, accuracy: 0.025)
    }

    func testCameraMatchRapidWBAndFilmChangeNeverPublishesUnfittedPreview() async throws {
        try isolateCameraMatchSidecars()
        let (_, copy, _) = try fixture("train-clouds-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        defer { session.renderer.needsDraw = nil; session.flushSave(); session.endBatchExport() }
        var sent: [(Double?, Bool?, String, Double, Int?, Bool)] = []
        var released = false
        var traces: [MTLTexture] = []
        var previousTexture: MTLTexture?
        session.renderer.needsDraw = { [weak session] in
            guard let session, let texture = session.renderer.live, previousTexture !== texture else { return }
            previousTexture = texture
            let p = session.scheduler.sent
            if p.editorMeter == EditorMeter.original {
                sent.append((p.cameraTone.matchedCameraExposure, p.cameraTone.cameraBrightnessMatchFailed,
                             p.filmStock, session.sidecar.decode.temperature, session.decoded?.rawPreviewEdge, released))
                if traces.count < 8 { traces.append(texture) }
            }
        }
        session.open(urls: [copy])
        try await wait("initial match") {
            session.renderer.live != nil && !session.busy && !session.scheduler.pending &&
                session.frameStates[copy] == .processed
        }
        print("camera-match WB initial EV=\(String(describing: session.params.cameraTone.matchedCameraExposure))")
        XCTAssertNotNil(session.params.cameraTone.matchedCameraExposure)
        session.parameterInteraction(true)
        session.setTemperature(3200)
        try await Task.sleep(for: .milliseconds(250))
        session.setTemperature(7600)
        session.setTint(12)
        var p = session.params
        p.filmStock = "kodak_gold_200"
        session.params = p
        released = true
        session.parameterInteraction(false)
        _ = await session.ensureDeveloped()
        try await wait("WB and stock fit") {
            !session.busy && !session.scheduler.pending && session.decoded?.rawPreviewEdge == nil &&
            session.decode.temperature == 7600 && session.params.cameraTone.matchedCameraExposure != nil
        }
        let invalid = sent.filter { $0.0 == nil && $0.1 != true }
        let brightness = try traces.map { try brightnessCode($0, session: session) }
        print("camera-match WB transitions=\(sent), invalid=\(invalid.count), median encoded preview luma=\(brightness)")
        XCTAssertTrue(invalid.isEmpty, "an unmatched intermediate image reached the canvas")
        let afterRelease = sent.filter { $0.5 }
        XCTAssertFalse(afterRelease.isEmpty)
        XCTAssertTrue(afterRelease.allSatisfy { $0.3 == 7600 && $0.4 == nil },
                      "an outdated or preview-tier RAW flashed after release")
        XCTAssertEqual(session.params.cameraTone.matchedCameraDecode, session.scheduler.sent.cameraTone.matchedCameraDecode)
        let baseline = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
        session.setEditorMeter(EditorMeter.original)
        _ = await session.ensureDeveloped()
        XCTAssertEqual(try XCTUnwrap(session.params.cameraTone.matchedCameraExposure), baseline, accuracy: 0.03)
    }

    func testCameraMatchCopyPasteDuringColdOpenAndDigitalScan() async throws {
        try isolateCameraMatchSidecars()
        let (_, source, _) = try fixture("roof-sky-portrait")
        let (_, target, _) = try fixture("train-clouds-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        let defaults = UserDefaults.standard
        let previousClipboard = defaults.object(forKey: Session.clipboardGroupsKey)
        defer {
            if let previousClipboard { defaults.set(previousClipboard, forKey: Session.clipboardGroupsKey) }
            else { defaults.removeObject(forKey: Session.clipboardGroupsKey) }
            session.renderer.needsDraw = nil
            session.flushSave()
            session.endBatchExport()
        }
        session.open(urls: [source, target])
        try await wait("source ready") {
            session.renderer.live != nil && !session.busy && !session.scheduler.pending &&
                session.frameStates[source] == .processed
        }
        session.setWhiteBalance(.daylight)
        var edited = session.params
        edited.filmStock = "kodak_gold_200"
        edited.darkroomRoute = .digital
        session.params = edited
        _ = await session.ensureDeveloped()
        try await wait("edited source ready") {
            !session.busy && !session.scheduler.pending && session.params.cameraTone.matchedCameraExposure != nil
        }
        session.requestCopySettings()
        let copyRequest = try XCTUnwrap(session.copySettingsRequest)
        session.confirmCopySettings(requestID: copyRequest.id, items: [.whiteBalance, .filmMetering, .filmStock, .method])
        XCTAssertNotNil(session.clipboard)
        var pasted = false
        var rendered: [FilmParams] = []
        var textures: [MTLTexture] = []
        var last: MTLTexture?
        session.renderer.needsDraw = { [weak session] in
            guard let session, session.selection == target, pasted,
                  let texture = session.renderer.live, last !== texture else { return }
            last = texture
            rendered.append(session.scheduler.sent)
            if textures.count < 8 { textures.append(texture) }
        }
        // Paste at the exact handoff between the old open delta and the
        // engine call. This forces the race independently of Mac speed.
        session.afterOpenDeltaForTesting = { [weak session] in
            guard let session, session.selection == target else { return }
            session.afterOpenDeltaForTesting = nil
            pasted = true
            session.pasteSettings()
        }
        session.click(target)
        try await wait("paste replaced cold open", diagnostics: { session.status }) {
            pasted && session.selection == target && session.renderer.live != nil &&
                !session.busy && !session.scheduler.pending && session.frameStates[target] == .processed &&
                session.params.filmStock == "kodak_gold_200" && session.params.darkroomRoute == .digital &&
                session.params.cameraTone.matchedCameraExposure != nil
        }
        XCTAssertEqual(session.decode.whiteBalance, .daylight)
        XCTAssertEqual(session.scheduler.sent.cameraTone.matchedCameraDecode, session.params.cameraTone.matchedCameraDecode)
        XCTAssertFalse(rendered.isEmpty)
        XCTAssertTrue(rendered.allSatisfy { $0.filmStock == "kodak_gold_200" &&
            $0.darkroomRoute == .digital && $0.cameraTone.matchedCameraExposure != nil })
        print("camera-match paste previews=\(rendered.map { $0.cameraTone.matchedCameraExposure }), median encoded preview luma=\(try textures.map { try brightnessCode($0, session: session) })")
        let baseline = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
        session.setEditorMeter(EditorMeter.original)
        _ = await session.ensureDeveloped()
        XCTAssertEqual(try XCTUnwrap(session.params.cameraTone.matchedCameraExposure), baseline, accuracy: 0.03)
    }

    func testCameraFitFromSupersededRAWDoesNotLandOnNextFrame() async throws {
        try isolateCameraMatchSidecars()
        let (_, first, _) = try fixture("roof-sky-portrait")
        let (_, second, _) = try fixture("train-clouds-portrait")
        let session = Session()
        session.renderer.reduceMotion = { true }
        session.beginBatchExport()
        defer { session.flushSave(); session.renderer.needsDraw = nil; session.endBatchExport() }
        session.open(urls: [first, second])
        try await wait("first RAW decoded, fit not yet published") { session.decoded?.sourceURL == first }
        session.click(second)
        try await wait("next frame settles") {
            session.selection == second && session.decoded?.sourceURL == second &&
                session.renderer.live != nil && !session.busy && !session.scheduler.pending &&
                session.frameStates[second] == .processed &&
                session.params.cameraTone.matchedCameraExposure != nil
        }
        let next = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
        session.setEditorMeter(EditorMeter.original)
        _ = await session.ensureDeveloped()
        XCTAssertEqual(try XCTUnwrap(session.params.cameraTone.matchedCameraExposure), next, accuracy: 0.03)
        XCTAssertEqual(session.decoded?.sourceURL, second)
    }

    func testNewRAWMatchesDisplayOnceBeforeManualCompensation() async throws {
        let (session, original, _, record) = try await develop("raw-high-resolution")
        defer { session.endBatchExport() }
        XCTAssertEqual(session.params.editorMeter, EditorMeter.original)
        XCTAssertFalse(session.params.autoExposure)
        let start = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
        print("Original match baseline \(start) EV")
        var p = session.params
        p.exposureCompensationEV = 0.5
        session.params = p
        XCTAssertEqual(session.params.cameraTone.cameraExposureBaseline, start)
        session.setEditorMeter(EditorMeter.manual)
        XCTAssertEqual(session.params.prepEV, 0)
        XCTAssertEqual(session.params.exposureCompensationEV, 0.5)
        XCTAssertEqual(try digest(original), record.sha256)
    }

    func testDigitalScanRAWExportAndStrength() async throws {
        let (session, original, copy, record) = try await develop("raw-high-resolution")
        defer { session.endBatchExport() }
        session.selectDigitalScan()
        _ = await session.ensureDeveloped()
        let baseline = try XCTUnwrap(session.params.cameraTone.matchedCameraExposure)
        print("Digital scan matched exposure", baseline)
        for strength in [100.0, 50.0, 0.0, 100.0] {
            var p = session.params
            p.filmStrength = strength
            p.digitalScan.exposure = 0.25
            session.params = p
            let opened = await session.ensureDeveloped()
            XCTAssertNotNil(opened)
            XCTAssertEqual(session.params.cameraTone.matchedCameraExposure, baseline)
            XCTAssertEqual(session.params.scansDigitally, strength > 0)
            if strength == 50 {
                let url = try await export(session, source: copy, format: .tiff)
                let result = try XCTUnwrap(CIImage(contentsOf: url, options: [.applyOrientationProperty: true]))
                XCTAssertEqual(result.extent.size, session.decoded?.pixelSize)
            }
        }
        XCTAssertEqual(try digest(original), record.sha256)
    }

    func testNeutralRAWExportMatchesDisplay() async throws {
        try await checkNeutralExport(exposure: 0)
    }

    func testBasicExposureAtZeroStrengthMatchesReferenceTIFF() async throws {
        try await checkNeutralExport(exposure: -1)
    }

    func testDigitalScanZeroStrengthExportsOriginalWithFilmEffectsSelected() async throws {
        try await checkNeutralExport(exposure: 0, digital: true)
    }

    private func checkNeutralExport(exposure: Double, digital: Bool = false) async throws {
        let (session, original, copy, record) = try await develop("raw-high-resolution")
        defer { session.endBatchExport() }
        var params = session.params
        if digital {
            session.selectDigitalScan()
            _ = await session.ensureDeveloped()
            params = session.params
            XCTAssertNotNil(params.cameraTone.matchedCameraExposure)
            params.grainActive = true
            params.halationActive = true
            params.digitalScan.exposure = 1
            params.filmStrength = 0
        } else {
            params.halationActive = false
            params.filmColourActive = exposure != 0
            params.filmStrength = exposure == 0 ? 100 : 0
        }
        params.basicTone.exposure = exposure
        session.params = params
        // Export immediately to exercise the pending source change.
        let sid = await session.ensureDeveloped()
        XCTAssertNotNil(sid)
        let decoded = try XCTUnwrap(session.decoded)
        let output = try await export(session, source: copy, format: .tiff)
        let file = try XCTUnwrap(CIImage(contentsOf: output, options: [.applyOrientationProperty: true]))
        XCTAssertEqual(file.extent.size, decoded.pixelSize)
        let ctx = CIContext()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        func sample(_ image: CIImage) -> [UInt8] {
            let scale = 256 / max(image.extent.width, image.extent.height)
            let small = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
                .transformed(by: .init(scaleX: scale, y: scale))
            let bounds = CGRect(x: 0, y: 0, width: floor(small.extent.width), height: floor(small.extent.height))
            var bytes = [UInt8](repeating: 0, count: Int(bounds.width * bounds.height) * 4)
            bytes.withUnsafeMutableBytes {
                ctx.render(small, toBitmap: $0.baseAddress!, rowBytes: Int(bounds.width) * 4,
                           bounds: bounds, format: .RGBA8, colorSpace: space)
            }
            return bytes
        }
        let actual = sample(file)
        func distance(_ image: CIImage) -> Double {
            let expected = sample(image)
            guard expected.count == actual.count else { return .infinity }
            var sum = 0
            for i in actual.indices where i % 4 != 3 { sum += abs(Int(actual[i]) - Int(expected[i])) }
            return Double(sum) / (Double(actual.count / 4) * 3)
        }
        let reference = decoded.display.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure])
        let error = distance(reference)
        if exposure != 0 { XCTAssertGreaterThan(distance(decoded.display), error + 2) }
        print("Neutral TIFF mean RGB error in Display P3 (8-bit): \(error), linear reference: \(distance(decoded.linear))")
        XCTAssertLessThan(error, 3)
        XCTAssertEqual(try digest(original), record.sha256)
    }

    func testStandardRAWReprintsAndExportsFullSizeTIFFAndJPEG() async throws {
        try await validate("raw-standard", exportFiles: true)
    }
    func testHighResolutionRAWReprintsAndResetsExactly() async throws {
        try await validate("raw-high-resolution", exportFiles: false)
    }
    func testEncodedJPEGReprintsAndResetsExactly() async throws {
        try await validate("encoded-jpeg", exportFiles: false)
    }
    func testEncodedTIFFReprintsAndResetsExactly() async throws {
        try await validate("encoded-tiff", exportFiles: false)
    }
}
