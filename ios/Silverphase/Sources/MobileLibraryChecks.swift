#if DEBUG
import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

@MainActor enum MobileLibraryChecks {
    static func thumbnailCancellation() async {
        let report = URL.documentsDirectory.appendingPathComponent("thumbnail-cancellation-report.json")
        let cancellation = await LibraryThumbnailCache.cancellationCheck()
        let coldGrid = await thumbnailRestore()
        let automatic = await automaticThumbnails()
        let raw = await maintenanceRAWChecks()
        let writes = await maintenanceWriteRecovery()
        let result: [String: Any] = ["passed": cancellation && coldGrid && automatic == "passed" && raw == "passed" && writes == "passed",
                                     "maintenanceRAW": raw, "maintenanceWrites": writes, "coldGrid": coldGrid,
                                     "automatic": automatic,
                                     "cancellation": cancellation, "obsoleteRequests": 240, "checks": [
            "default film and batch edits develop without a viewer, survive cold restore and follow edit/undo",
            "cold grid seeds source and edited thumbnails separately, rejects stale edits and repairs corrupt JPEGs",
            "two subscribers share an active decode; canceling one retains the other",
            "twenty abandoned windows never retain more pending requests than current demand",
            "obsolete completions do not publish; only surviving and latest requests receive rasters",
            "stale RAW fit with film off produces a finished grid image under the effective decoder key",
            "concurrent real film edit wins; subsequent RAW fits write one manifest and survive reopening",
            "a blocked thumbnail destination stays pending; retries recover offscreen and a committed write publishes on cancellation but not after an edit"
        ]]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: report, options: .atomic)
        }
    }

    private static func maintenanceRAWChecks() async -> String {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let doc = MobileDocument(directory: root)
        doc.editorVisible = false
        var shots = (0..<5).map { MobilePhoto(name: "RAW", filename: "fixture-\($0).dng",
            recipe: [MobileCameraPrep.match: .bool(true), "auto_exposure": .bool(false),
                     "film_stock": .string("kodak_portra_400")],
            sourceMegapixels: 0.098, sourceAspect: 1.5, sourceTypeIdentifier: UTType.rawImage.identifier) }
        shots[0].recipe["film_colour_active"] = .bool(false)
        shots[0].recipe[MobileCameraPrep.baseline] = .double(1)
        shots[0].recipe[MobileCameraPrep.decodeStamp] = .string("previous-decoder")
        defer {
            MobileLibraryPreview.remove(Set(shots.map(\.id)))
            try? FileManager.default.removeItem(at: root)
        }
        let raw = MobileCameraLookChecks.syntheticBayerDNG()
        for shot in shots {
            do { try raw.write(to: doc.url(for: shot)) } catch { return "DNG fixture" }
        }
        doc.photos = shots
        guard doc.save() else { return "seed manifest" }
        let run = Task { await doc.maintainGridThumbnails(visible: [(shots[0].id, 320), (shots[1].id, 320)]) }
        // The fit counter increments just before the renderer suspension.
        let deadline = ContinuousClock.now + .seconds(60)
        while doc.captureBrightnessFitAttempts == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        guard doc.captureBrightnessFitAttempts > 0 else { run.cancel(); await run.value; return "no RAW fit" }
        let staleKey = doc.libraryPreviewURL(shots[1])
        doc.setLibraryFilm(nil, for: shots[1].id)
        doc.mark(shots[0].id, rating: 4)
        await run.value
        guard MobileLibraryPreview.pixelEdge(at: doc.libraryPreviewURL(shots[0])) != nil else { return "stale inactive fit" }
        guard let changed = doc.libraryPhoto(withID: shots[1].id),
              changed.recipe["film_colour_active"] == .bool(false),
              changed.recipe[MobileCameraPrep.baseline] == nil,
              doc.libraryPreviewURL(changed) != staleKey,
              MobileLibraryPreview.pixelEdge(at: staleKey) == nil else { return "superseded film edit" }
        let before = doc.manifestWriteCount
        await doc.maintainGridThumbnails(visible: [])
        guard doc.manifestWriteCount == before + 1 else { return "writes for three fits: \(doc.manifestWriteCount - before)" }
        let reopened = MobileDocument(directory: root)
        guard reopened.photos.count == shots.count, reopened.photos[0].rating == 4,
              reopened.photos[1].recipe == changed.recipe,
              reopened.photos.dropFirst(2).allSatisfy({ $0.recipe[MobileCameraPrep.baseline] != nil &&
                  MobileLibraryPreview.pixelEdge(at: doc.libraryPreviewURL($0)) != nil }) else { return "durable batch" }
        return "passed"
    }

    private static func maintenanceWriteRecovery() async -> String {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let doc = MobileDocument(directory: root)
        doc.editorVisible = false
        let shot = MobilePhoto(name: "offscreen", filename: "sample.jpg")
        defer { MobileLibraryPreview.remove(shot.id); try? FileManager.default.removeItem(at: root) }
        doc.photos = [shot]
        let frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        guard let image = CIContext().createCGImage(CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: frame), from: frame),
              let out = CGImageDestinationCreateWithURL(doc.url(for: shot) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return "source" }
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { return "JPEG" }
        let key = doc.libraryPreviewURL(shot)
        do {
            try FileManager.default.createDirectory(at: key, withIntermediateDirectories: true)
            try Data([1]).write(to: key.appendingPathComponent("block"))
            await doc.maintainGridThumbnails(visible: [])
            guard doc.gridWriteFailureCount == 3, doc.pendingGridThumbnailCount == 1,
                  MobileLibraryPreview.pixelEdge(at: key) == nil else { return "failed write acknowledged or retried without bound" }
            try FileManager.default.removeItem(at: key)
            let priorVersion = doc.libraryPreviewVersions[shot.id, default: 0]
            let interrupted = Task { await doc.maintainGridThumbnails(visible: []) }
            doc.afterGridThumbnailWriteForTesting = { result in
                if result == .written { interrupted.cancel() }
            }
            await interrupted.value
            doc.afterGridThumbnailWriteForTesting = nil
            guard interrupted.isCancelled, doc.pendingGridThumbnailCount == 1,
                  doc.libraryPreviewVersions[shot.id, default: 0] == priorVersion + 1,
                  MobileLibraryPreview.pixelEdge(at: key) != nil else { return "committed JPEG not published on cancellation" }
            await doc.maintainGridThumbnails(visible: [])
            guard doc.libraryPreviewVersions[shot.id, default: 0] == priorVersion + 1 else {
                return "cache hit republished"
            }
            let bytes = try Data(contentsOf: key)
            guard doc.pendingGridThumbnailCount == 0, let cached = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let rendered = CGImageSourceCreateImageAtIndex(cached, 0, nil) else {
                return "offscreen recovery: pending \(doc.pendingGridThumbnailCount), writes \(doc.libraryPreviewVersions[shot.id] ?? 0), failures \(doc.gridWriteFailureCount), JPEG bytes \(bytes.count)"
            }
            let cache = LibraryThumbnailCache()
            let request = LibraryThumbnailRequest(original: root.appendingPathComponent("no-fallback.jpg"),
                preview: key, version: 1)
            await cache.load(request)
            guard cache.entry(for: request).image != nil else { return "grid could not display repaired JPEG" }
            // Compare the actual finished raster, not the uncropped camera input.
            guard MobileLibraryPreview.writeResult(rendered, to: key, source: doc.url(for: shot),
                longerEdgeOnly: true) == .alreadySufficient else { return "equal cached edge rewritten" }
            try FileManager.default.removeItem(at: key)
            // The same boundary with an actual edit must not publish the
            // obsolete recipe's pixels to the current cell.
            doc.afterGridThumbnailWriteForTesting = { result in
                if result == .written { doc.setLibraryFilm(nil, for: shot.id) }
            }
            await doc.maintainGridThumbnails(visible: [(shot.id, 448)])
            doc.afterGridThumbnailWriteForTesting = nil
            guard let edited = doc.libraryPhoto(withID: shot.id), doc.libraryPreviewURL(edited) != key,
                  doc.libraryPreviewVersions[shot.id, default: 0] == priorVersion + 1,
                  doc.pendingGridThumbnailCount == 1 else { return "obsolete committed JPEG published" }
        } catch { return "filesystem: \(error)" }
        return "passed"
    }

    private static func automaticThumbnails() async -> String {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let doc = MobileDocument(directory: directory)
        doc.editorVisible = false
        let first = MobilePhoto(name: "Visible", filename: "01.jpg")
        let second = MobilePhoto(name: "Offscreen", filename: "02.jpg")
        let untouched = MobilePhoto(name: "Default film", filename: "03.jpg")
        var imported = MobilePhoto(name: "Import meter", filename: "04.jpg")
        MobileDocument.applyOriginalBrightnessIfNeeded(raw: true, capture: nil, legacyFilmOnly: false, to: &imported.recipe)
        defer {
            MobileLibraryPreview.remove([first.id, second.id, untouched.id, imported.id])
            try? FileManager.default.removeItem(at: directory)
        }
        let rect = CGRect(x: 0, y: 0, width: 720, height: 480)
        guard let image = CIContext().createCGImage(CIImage(color: CIColor(red: 0.25, green: 0.42, blue: 0.6))
                .cropped(to: rect), from: rect) else { return "fixture" }
        for item in [first, second, untouched, imported] {
            guard let writer = CGImageDestinationCreateWithURL(doc.url(for: item) as CFURL,
                UTType.jpeg.identifier as CFString, 1, nil) else { return "writer" }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { return "jpeg" }
        }
        doc.photos = [first, second, untouched, imported]
        doc.selection = first.id
        var source = first
        source.recipe["exposure_compensation_ev"] = .double(-1)
        source.recipe["film_stock"] = .string("kodak_gold_200")
        source.recipe["grain_active"] = .bool(false)
        source.recipe["glare_active"] = .bool(false)
        doc.copySettings(source, groups: [.camera, .film, .output])
        guard doc.pasteSettings(to: [first.id, second.id]) == 2,
              doc.photos[1].recipe["exposure_compensation_ev"] == .double(-1) else { return "paste" }
        let keys = doc.photos.map { doc.libraryPreviewURL($0) }
        await doc.maintainGridThumbnails(visible: [(first.id, 320), (untouched.id, 224)])
        guard let before = try? Data(contentsOf: keys[0]),
              MobileLibraryPreview.pixelEdge(at: keys[1]) != nil,
              MobileLibraryPreview.pixelEdge(at: keys[2]) != nil,
              MobileLibraryPreview.pixelEdge(at: keys[3]) != nil,
              doc.image == nil, doc.pendingGridThumbnailCount == 0 else { return "visible/offscreen" }
        let reopened = MobileDocument(directory: directory)
        reopened.editorVisible = false
        guard reopened.photos.map({ reopened.libraryPreviewURL($0) }) == keys else { return "restore" }
        try? FileManager.default.removeItem(at: keys[3])
        await reopened.maintainGridThumbnails(visible: [])
        guard reopened.pendingGridThumbnailCount == 0, MobileLibraryPreview.pixelEdge(at: keys[3]) != nil,
              reopened.libraryPreviewVersions[untouched.id] == nil else { return "unresolved" }
        reopened.setDiscrete("exposure_compensation_ev", .double(1))
        let updated = reopened.libraryPreviewURL(reopened.photos[0])
        await reopened.maintainGridThumbnails(visible: [])
        guard updated != keys[0], let after = try? Data(contentsOf: updated), before != after else { return "edit" }
        reopened.undo()
        guard reopened.libraryPreviewURL(reopened.photos[0]) == keys[0] else { return "undo" }
        try? FileManager.default.removeItem(at: keys[0])
        await reopened.maintainGridThumbnails(visible: [])
        guard MobileLibraryPreview.pixelEdge(at: keys[0]) != nil else { return "regenerate" }
        return "passed"
    }

    private static func thumbnailRestore() async -> Bool {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let doc = MobileDocument(directory: directory)
        let photo = MobilePhoto(name: "Grid", filename: "sample.jpg", sourceTypeIdentifier: UTType.rawImage.identifier)
        defer { MobileLibraryPreview.remove(photo.id) }
        let original = doc.url(for: photo)
        let source = MobileLibraryPreview.sourceThumbnail(photo.id)
        let settings = doc.libraryPreviewRendering
        func request(_ photo: MobilePhoto) -> LibraryThumbnailRequest {
            let key = MobileLibraryPreview.url(photo: photo, cropRemapsEffects: settings.cropRemapsEffects,
                diBlueCompensation: settings.diBlueCompensation, rawDecodeSharpening: settings.rawDecodeSharpening,
                rawDecodeLocalContrast: settings.rawDecodeLocalContrast, decoderVersion: "8.dng")
            return LibraryThumbnailRequest(original: original, preview: key, version: 0, rawSourceID: photo.id)
        }
        let initial = request(photo)
        let index = MobileLibraryPreview.LaunchIndex(system: ProcessInfo.processInfo.operatingSystemVersionString,
                                                   tiles: [.init(id: photo.id, decoder: "8.dng")])
        let context = CIContext()
        func raster(_ width: CGFloat, _ height: CGFloat) -> CGImage? {
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            return context.createCGImage(CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: rect), from: rect)
        }
        guard let landscape = raster(96, 48), let portrait = raster(48, 96),
              let writer = CGImageDestinationCreateWithURL(original as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(writer, landscape, nil)
        guard CGImageDestinationFinalize(writer) else { return false }
        try? FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("invalid".utf8).write(to: source)
        await LibraryThumbnailCache().load(initial)
        await MobileLibraryPreview.finishSourceWrites()
        guard MobileLibraryPreview.pixelEdge(at: source) == 96, MobileLibraryPreview.pixelEdge(at: initial.preview) == nil else { return false }
        let cold = LibraryThumbnailCache()
        await cold.preheat(index, photos: [photo], settings: settings).value
        guard let first = cold.entry(for: initial).image, first.width > first.height,
              MobileLibraryPreview.write(portrait, to: initial.preview, source: original) else { return false }
        let edited = LibraryThumbnailCache()
        await edited.preheat(index, photos: [photo], settings: settings).value
        var other = photo
        other.recipe["exposure_compensation_ev"] = .double(1)
        guard let next = edited.entry(for: initial).image, next.height > next.width,
              edited.entry(for: request(other)).image == nil else { return false }
        await edited.load(request(other))
        guard let fallback = edited.entry(for: request(other)).image, fallback.width > fallback.height else { return false }
        MobileLibraryPreview.remove(photo.id)
        return !FileManager.default.fileExists(atPath: source.path) && !FileManager.default.fileExists(atPath: initial.preview.path)
    }

    static func neutralPickerLifecycle() {
        let report = URL.documentsDirectory.appendingPathComponent("neutral-close-report.json")
        let directory = URL.temporaryDirectory.appendingPathComponent("Neutral-Close-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var checks: [String] = []
        do {
            func require(_ condition: Bool, _ label: String) throws {
                guard condition else { throw MobileFailure.message(label) }; checks.append(label)
            }
            let document = MobileDocument(directory: directory); document.active = false
            let photo = MobilePhoto(name: "Neutral lifecycle", filename: "neutral.tif")
            document.photos = [photo]; document.openEditor(photo.id)
            let input = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            guard let sampling = CIContext().createCGImage(input, from: input.extent) else { throw MobileFailure.message("sampling fixture unavailable") }
            document.pickingNeutral = true; document.neutralPreview = sampling
            document.closeEditor()
            try require(!document.pickingNeutral && document.neutralPreview == nil, "closing clears neutral picking and sampling preview")
            try require(!document.editorVisible && document.selection == photo.id, "closing preserves the selected library photo")
            document.openEditor(photo.id)
            try require(document.editorVisible && document.selection == photo.id && !document.pickingNeutral && document.neutralPreview == nil, "same-photo reopening cannot resume neutral picking")
            let rendered = CIContext().createCGImage(input, from: input.extent)!
            document.image = rendered
            try require((document.neutralPreview ?? document.image) === rendered, "reopened canvas resolves the rendered image")
            let recipe = document.current?.recipe
            document.pickNeutral(CGPoint(x: 0.5, y: 0.5))
            try require(document.current?.recipe == recipe && !document.pickingNeutral, "canvas taps after reopening do not sample white balance")
            document.closeEditor(); document.openEditor(photo.id)
            try require(!document.pickingNeutral && document.neutralPreview == nil, "repeated close and reopen stays out of sampling mode")
            try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "checks": checks, "error": error.localizedDescription], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }

    private static func galleryRasterEdgesMatchInterior() -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        let size = CGSize(width: 501, height: 800)
        let pixels = Data((0..<(501 * 800)).flatMap { _ -> [UInt8] in [80, 100, 140, 255] })
        let portrait = CIImage(bitmapData: pixels, bytesPerRow: 501 * 4, size: size, format: .RGBA8, colorSpace: space)
        let context = CIContext(options: [.cacheIntermediates: false])
        for source in [portrait, portrait.oriented(.right)] {
            for edge in [384.0, 799.0] {
                let frame = MobileSimulationSize.resizeForPreview(source, scale: edge / 800)
                guard let raster = context.createCGImage(frame, from: frame.extent, format: .RGBA8, colorSpace: space),
                      let data = raster.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
                      raster.bitsPerPixel == 32, CFDataGetLength(data) >= raster.bytesPerRow * raster.height,
                      max(raster.width, raster.height) == Int(edge) else { return false }
                func matchesCentre(x: Int, y: Int) -> Bool {
                    let offset = y * raster.bytesPerRow + x * 4
                    let centre = raster.height / 2 * raster.bytesPerRow + raster.width / 2 * 4
                    return (0..<4).allSatisfy { abs(Int(bytes[offset + $0]) - Int(bytes[centre + $0])) <= 1 }
                }
                guard matchesCentre(x: 0, y: raster.height / 2),
                      matchesCentre(x: raster.width - 1, y: raster.height / 2),
                      matchesCentre(x: raster.width / 2, y: 0),
                      matchesCentre(x: raster.width / 2, y: raster.height - 1) else { return false }
            }
        }
        return true
    }

    private static func photoPreviewAlphaEdgesAreRepaired() -> Bool {
        let full = SIMD4<Float>(0.35, 0.55, 0.7, 1)
        let darkEdge = SIMD4<Float>(0.03, 0.08, 0.12, 0.35)
        let opaqueDetail = SIMD4<Float>(0.05, 0.15, 0.25, 1)
        for (width, height) in [(5, 7), (7, 5)] {
            var pixels = Array(repeating: full, count: width * height)
            let right = 2 * width + width - 1, top = 2, inner = width + 2
            pixels[right] = darkEdge
            pixels[top] = darkEdge
            pixels[inner] = SIMD4<Float>(0.4, 0.6, 0.8, 1.073) // possible Lanczos ringing
            pixels[0] = opaqueDetail
            pixels[inner + 1] = darkEdge // never touch interior samples
            let repaired = pixels.withUnsafeMutableBytes {
                MobileEngine.repairPhotoPreviewEdges($0.baseAddress!, width: width, height: height)
            }
            if repaired != 2 || pixels[right] != full || pixels[top] != full
                || pixels[0] != opaqueDetail || pixels[inner + 1] != darkEdge { return false }
        }
        return true
    }

    private static func scaledRAWPreviewReplicatesOnlyTheGuardBand() -> Bool {
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
        for (w, h) in [(63, 97), (97, 63)] {
            let original: [SIMD4<Float>] = (0..<(w * h)).map { i in
                let x = i % w, y = i / w
                if x < 2 || y < 2 || x >= w - 2 || y >= h - 2 {
                    // Include dim and nonuniform fringes, not just bright opaque stripes.
                    return SIMD4<Float>(Float((x+y) % 5), 0.09, 0.22, 1)
                }
                return SIMD4<Float>(Float(x) / Float(w), Float(y) / Float(h), 0.25, 1)
            }
            let data = original.withUnsafeBytes { Data($0) }
            let size = CGSize(width: w, height: h)
            let image = CIImage(bitmapData: data, bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: space)
            let output = MobileEngine.stabilizeScaledRAWPreview(image)
            guard output.extent == image.extent else { return false }
            var raster = Array(repeating: SIMD4<Float>.zero, count: w * h)
            raster.withUnsafeMutableBytes {
                context.render(output, toBitmap: $0.baseAddress!, rowBytes: w * 16,
                               bounds: output.extent, format: .RGBAf, colorSpace: space)
            }
            for y in 0..<h {
                for x in 0..<w {
                    let nearest = min(max(y, 2), h - 3) * w + min(max(x, 2), w - 3)
                    let delta = raster[y * w + x] - original[nearest]
                    guard (0..<4).allSatisfy({ abs(delta[$0]) < 0.002 }) else { return false }
                }
            }
        }
        return true
    }

    private static func largeGridSnapshotIsCached(_ doc: MobileDocument) -> Bool {
        let cache = LibraryGridCache()
        let records = (0..<8_000).map { index in
            let ext = index.isMultiple(of: 2) ? "dng" : "jpg"
            return MobilePhoto(name: "Frame \(index)", filename: "frame-\(index).\(ext)",
                               rating: index % 6, libraryDate: Date(timeIntervalSince1970: Double(index / 3)))
        }
        func key(_ revision: UInt64 = 0, dateRevision: UInt64 = 0, newestFirst: Bool = false,
                 rawOnly: Bool = false, rating: Int = 0) -> LibraryGridCache.Key {
            .init(documentID: ObjectIdentifier(doc), photosRevision: revision, dateRevision: dateRevision,
                  newestFirst: newestFirst, minimumRating: rating, flag: "all", rawOnly: rawOnly, format: nil, search: "")
        }
        var dateReads = 0, formatReads = 0
        func resolve(_ key: LibraryGridCache.Key, records changedRecords: [MobilePhoto]? = nil) -> LibraryGridCache.Snapshot {
            cache.snapshot(records: changedRecords ?? records, key: key, date: { dateReads += 1; return $0.libraryDate ?? .distantPast },
                           format: { formatReads += 1; return URL(fileURLWithPath: $0.filename).pathExtension },
                           isRAW: { $0.filename.hasSuffix(".dng") })
        }
        let initial = resolve(key())
        guard initial.ids == records.map(\.id), initial.indexes[records[7_999].id] == 7_999,
              initial.formats == ["dng", "jpg"], dateReads == records.count, formatReads == records.count else { return false }
        for _ in 0..<200 { guard resolve(key()).ids.count == records.count else { return false } }
        let filtered = resolve(key(rawOnly: true, rating: 3))
        guard filtered.ids == records.filter({ $0.filename.hasSuffix(".dng") && $0.rating >= 3 }).map(\.id),
              dateReads == records.count, formatReads == records.count else { return false }
        let descending = resolve(key(newestFirst: true))
        guard descending.ids == records.sorted(by: { $0.libraryDate! > $1.libraryDate! }).map(\.id) else { return false }
        var edited = records
        edited[7_999].libraryDate = Date(timeIntervalSince1970: -1)
        guard resolve(key(dateRevision: 1), records: edited).ids.first == edited[7_999].id else { return false }
        edited[0].rating = 5
        guard resolve(key(1, dateRevision: 1, rawOnly: true, rating: 5), records: edited).ids == [edited[0].id] else {
            return false
        }
        return true
    }

    private static func masonryGeometryAndPrefetch() -> Bool {
        let aspects: [CGFloat] = [1.5, 2.0 / 3, 1, 3, 0.5, .nan, 0, 4.0 / 3]
        let photos = (0..<8_000).map { (id: UUID(), aspect: aspects[$0 % aspects.count]) }
        let width: CGFloat = 402
        func plan(_ minimum: CGFloat) -> LibraryMasonryPlan {
            LibraryMasonryPlan(width: width, minimumWidth: minimum, photos: photos)
        }
        let small = plan(72), medium = plan(96), large = plan(146)
        guard small.columnCount > medium.columnCount, medium.columnCount > large.columnCount,
              medium.tiles.map(\.id) == photos.map(\.id), medium.firstVisibleIndex(at: 0) == 0,
              LibraryMasonryPlan(width: 0, minimumWidth: 96, photos: []).height == 0 else { return false }
        let gap = LibraryMasonryPlan.gap
        let grouped = Dictionary(grouping: medium.tiles) { $0.frame.minX }.sorted { $0.key < $1.key }
        func equals(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.00001 }
        for tile in medium.tiles {
            let aspect = photos[tile.index].aspect
            let expected = aspect.isFinite && aspect > 0 ? aspect : 1
            guard equals(tile.frame.width / tile.frame.height, expected),
                  equals(tile.frame.width, medium.tiles[0].frame.width) else { return false }
        }
        for (_, column) in grouped {
            guard column.first?.frame.minY == 0 else { return false }
            for (first, second) in zip(column, column.dropFirst()) {
                guard equals(second.frame.minY - first.frame.maxY, gap) else { return false }
            }
        }
        for ((_, left), (_, right)) in zip(grouped, grouped.dropFirst()) {
            guard let l = left.first, let r = right.first,
                  equals(r.frame.minX - l.frame.maxX, gap) else { return false }
        }
        for index in [0, 423, 4_000, 7_980] {
            let y = medium.tiles[index].frame.minY
            let range = max(0, y - 650)...(y + 1_300)
            let visible = medium.tiles(in: range)
            let expected = medium.tiles.filter { $0.frame.minY <= range.upperBound && $0.frame.maxY >= range.lowerBound }
            guard visible.count < 150, visible.map(\.id) == expected.map(\.id),
                  visible.contains(where: { $0.index == index }),
                  medium.firstVisibleIndex(at: y) != nil else { return false }
            var window = LibraryMasonryViewport()
            window.width = width; window.top = y; window.height = 650
            let mounted = Set(medium.tiles(in: window.mountRange).map(\.id))
            let warmed = medium.prioritizedTiles(near: window)
            let horizon = y + window.height + LibraryMasonryViewport.scrollStep
            let onscreen = Set(medium.tiles(in: y...horizon).map(\.id))
            guard mounted.isSubset(of: Set(warmed.map(\.id))),
                  Set(warmed.prefix(onscreen.count).map(\.id)) == onscreen,
                  warmed.count < 150 else { return false }
        }
        return true
    }

    private static func galleryThumbnailAndEntryPolicy() -> Bool {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        let cropped = CGRect(x: 80, y: 804, width: 160, height: 130)
        let offscreen = CGRect(x: 80, y: 904, width: 160, height: 130)
        let sliver = CGRect(x: 80, y: 870, width: 160, height: 130)
        return LibraryEntryTilePolicy.canAnimate(cropped, within: window)
            && !LibraryEntryTilePolicy.canAnimate(offscreen, within: window)
            && !LibraryEntryTilePolicy.canAnimate(sliver, within: window)
            && !LibraryEntryTilePolicy.canAnimate(.zero, within: window)
            && LibraryThumbnailSizePolicy.pixelEdge(size: CGSize(width: 90, height: 100), scale: 2, squareAspect: nil) == 224
            && LibraryThumbnailSizePolicy.pixelEdge(size: CGSize(width: 180, height: 180), scale: 3, squareAspect: nil) == 576
            && LibraryThumbnailSizePolicy.pixelEdge(size: CGSize(width: 180, height: 180), scale: 3, squareAspect: 1.5) == 768
            && LibraryThumbnailSizePolicy.pixelEdge(size: CGSize(width: 500, height: 300), scale: 3, squareAspect: nil) == 768
    }

    private static func checkWhiteBalance(_ directory: URL, require: (Bool, String) throws -> Void) throws {
        let doc = MobileDocument(directory: directory); doc.active = false; doc.editorVisible = false
        var raw = MobilePhoto(name: "WB", filename: "example.arw")
        MobileCameraPrep.selectMeter(EditorMeter.original, in: &raw.recipe)
        try require(raw.needsCameraBrightnessMatch, "a fresh original-brightness edit requires a fit before a film draft")
        raw.recipe[MobileCameraPrep.baseline] = .double(1.25)
        raw.recipe["_temperature"] = .double(5200)
        raw.recipe["_tint"] = .double(5)
        raw.recipe["_whiteBalancePreset"] = .string("custom")
        doc.photos = [raw]; doc.selection = raw.id
        for (key, value) in [("_temperature", 6200.0), ("_tint", 18.0)] {
            doc.beginParameterInteraction()
            doc.set(key, .double(value))
            try require(doc.current?.recipe[MobileCameraPrep.baseline] == .double(1.25),
                        "live white balance retains the matched exposure for " + key)
            doc.endParameterInteraction()
            try require(doc.current?.needsCameraBrightnessMatch == true && doc.current?.recipe[key] == .double(value),
                        "committed white balance requests a new fit for " + key)
            doc.undo()
            try require(doc.current?.recipe == raw.recipe, "undo restores the previous matched exposure for " + key)
        }
        doc.beginParameterInteraction()
        doc.set("_tint", .double(15))
        doc.set("_tint", .double(5))
        doc.endParameterInteraction()
        try require(doc.current?.recipe == raw.recipe, "return to the original tint preserves the calibrated exposure")
    }

    private static func checkProtectedDeletion(_ directory: URL, require: (Bool, String) throws -> Void) throws {
        let doc = MobileDocument(directory: directory); doc.active = false; doc.editorVisible = false
        let legacy = MobilePhoto(name: "Legacy", filename: "legacy.jpg")
        let local = MobilePhoto(name: "Local lock", filename: "local.jpg")
        var imported = MobilePhoto(name: "Imported lock", filename: "imported.jpg", rating: 4, flag: "pick")
        imported.protectedFromDeletion = true
        let order = [imported.id, legacy.id, local.id]
        let next = MobileLibrary.afterDeletion(legacy.id, in: order, viewing: legacy.id)
        try require(next?.selection == local.id && next?.ids == [imported.id, local.id],
                    "deleting in detail keeps the next photo in the captured order and removes the strip item")
        let previous = MobileLibrary.afterDeletion(local.id, in: next?.ids ?? [], viewing: local.id)
        try require(previous?.selection == imported.id && previous?.ids == [imported.id],
                    "deleting the last position selects the previous photo")
        try require(MobileLibrary.afterDeletion(legacy.id, in: [legacy.id], viewing: legacy.id) == nil,
                    "only an exhausted detail scope dismisses the viewer")
        let originals = Data([1, 2, 3, 4])
        doc.photos = [legacy, local, imported]
        for photo in doc.photos { try originals.write(to: doc.url(for: photo)) }
        doc.setPhotoProtection(true, for: [local.id])
        let reopened = MobileDocument(directory: directory); reopened.active = false; reopened.editorVisible = false
        try require(reopened.photos.first?.protectedFromDeletion == nil &&
                    reopened.photos.filter(\.isProtectedFromDeletion).count == 2, "old records default unlocked and two locked photos survive reopen")
        reopened.beginPhotoSelection()
        reopened.selectAllPhotos(reopened.photos.map(\.id))
        let plan = reopened.deletionPlan(for: reopened.selectedPhotoIDs)
        try require(plan.deletable == [legacy.id] && plan.locked == 2, "select-all confirmation counts unlocked and locked separately")
        let removed = reopened.removePhotos(reopened.selectedPhotoIDs)
        try require(removed == 1 && reopened.selectedPhotoIDs == [local.id, imported.id] && reopened.photos.count == 2 &&
                    !FileManager.default.fileExists(atPath: reopened.url(for: legacy).path), "select-all deletes only unlocked and keeps locked selection")
        let beforeSingle = reopened.removePhotos([imported.id])
        let beforeBulk = reopened.removePhotos(reopened.selectedPhotoIDs)
        try require(beforeSingle == 0 && beforeBulk == 0 && reopened.photos.count == 2, "single and all-locked deletion never remove protected originals")
        let lockedBytes = try Data(contentsOf: reopened.url(for: imported))
        try require(lockedBytes == originals && reopened.photos.last?.rating == 4 && reopened.photos.last?.flag == "pick", "protection is independent of ratings and flags and does not modify originals")
        reopened.setPhotoProtection(false, for: [imported.id])
        let again = MobileDocument(directory: directory); again.active = false; again.editorVisible = false
        try require(again.deletionPlan(for: [local.id, imported.id]).deletable == [imported.id], "an explicit unlock persists and enables deletion")
        try require(again.removePhotos([local.id, imported.id]) == 1 && again.photos.map(\.id) == [local.id] &&
                    FileManager.default.fileExists(atPath: again.url(for: local).path), "only the explicitly unlocked photo is removed after reopening")
    }

    static func run() {
        let directory = URL.temporaryDirectory.appendingPathComponent("Library-Checks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var checks: [String] = []
        let report = URL.documentsDirectory.appendingPathComponent("library-report.json")
        do {
            func require(_ value: Bool, _ label: String) throws {
                guard value else { throw MobileFailure.message(label) }; checks.append(label)
            }
            try require(LibraryThumbnailCache.scrollingHandoffCheck(), "first thumbnail displays during motion; replacing a displayed raster waits until scrolling ends")
            try require(galleryThumbnailAndEntryPolicy(), "entry accepts a partially visible tile; thumbnail tiers use screen pixels, crop and a capped maximum")
            try require(masonryGeometryAndPrefetch(), "original-ratio layout keeps photo proportions, equal gaps and a bounded viewport in an 8,000-photo library")
            try require(galleryRasterEdgesMatchInterior(), "thumbnail and draft resampling preserve portrait and landscape edge pixels")
            try require(photoPreviewAlphaEdgesAreRepaired(), "preview raster repairs only outer partial-alpha samples before film inversion")
            try require(scaledRAWPreviewReplicatesOnlyTheGuardBand(), "scaled RAW preview preserves extent and interior without brightness thresholds")
            let doc = MobileDocument(directory: directory); doc.active = false; doc.editorVisible = false
            try checkWhiteBalance(directory.appendingPathComponent("WhiteBalance"), require: require)
            try checkProtectedDeletion(directory.appendingPathComponent("Protected"), require: require)
            try require(MobileLibraryMarkBadges.layoutRegression(),
                        "file format stays top-left; all rating/flag/key combinations fit bottom-left on 72/84/128-point cards; the key keeps its Sony playback silhouette")
            try require(largeGridSnapshotIsCached(doc),
                        "8,000-photo grid reuses order and format work across 200 layout updates and reuses order when filtering")
            var portrait = MobilePhoto(name: "Portrait", filename: "portrait.jpg")
            portrait.sourceAspect = 2.0 / 3; portrait.sourceMegapixels = 12
            portrait.geometry.value.aspect = .r3x4
            portrait.geometry.value = portrait.geometry.value.constrained(in: CGSize(width: 2000, height: 3000))
            portrait.geometry.value.angle = 12; portrait.geometry.value.flipV = true
            var landscape = MobilePhoto(name: "Landscape", filename: "landscape.jpg")
            landscape.sourceAspect = 1.5; landscape.sourceMegapixels = 24
            landscape.geometry.value.crop = CropRect(x: 0.15, y: 0.2, width: 0.5, height: 0.5)
            landscape.geometry.value.angle = -7; landscape.geometry.value.flipH = true
            let original = Data("original bytes".utf8)
            for photo in [portrait, landscape] { try original.write(to: doc.url(for: photo)) }
            // Reproduce an upgrade with a cache entry from the old RAW raster.
            let legacyPreview = MobileLibraryPreview.url(photo: portrait,
                cropRemapsEffects: doc.preferences.values.cropRemapsEffects,
                diBlueCompensation: doc.preferences.values.diBlueCompensation, rasterVersion: 2)
            let currentPreview = doc.libraryPreviewURL(portrait)
            var differentEdit = portrait
            differentEdit.recipe["exposure_compensation_ev"] = .double(2)
            try require(doc.libraryPreviewURL(differentEdit) != currentPreview && doc.libraryPreviewURL(portrait) == currentPreview,
                        "thumbnail key memoization retains exact recipe identity")
            doc.photos = [portrait, landscape]
            try require(doc.libraryPhoto(withID: landscape.id)?.name == landscape.name, "indexed gallery lookup locates the photo")
            doc.photos = [landscape, portrait]
            try require(doc.libraryPhoto(withID: landscape.id)?.name == landscape.name, "indexed lookup repairs reordered positions")
            doc.photos = [portrait]
            try require(doc.libraryPhoto(withID: landscape.id) == nil, "indexed lookup does not return deleted records")

            defer { MobileLibraryPreview.remove(portrait.id) }
            try FileManager.default.createDirectory(at: legacyPreview.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old raster".utf8).write(to: legacyPreview)
            try require(currentPreview != legacyPreview && !FileManager.default.fileExists(atPath: currentPreview.path),
                        "legacy RAW raster cache cannot seed the detail or grid")
            let fixture = CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 16))
            guard let raster = CIContext().createCGImage(fixture, from: fixture.extent) else {
                throw MobileFailure.message("library thumbnail fixture unavailable")
            }
            try require(MobileLibraryPreview.write(raster, to: currentPreview, source: doc.url(for: portrait))
                        && CGImageSourceCreateWithURL(currentPreview as CFURL, nil) != nil
                        && !FileManager.default.fileExists(atPath: legacyPreview.path),
                        "new RAW raster thumbnail replaces the old entry and is ready for a warm launch")
            doc.photos = [portrait, landscape]; doc.selection = landscape.id
            doc.mark(landscape.id, rating: 4, flag: "pick")
            doc.copySettings(portrait, groups: [.geometry]); doc.pasteSettings(to: [landscape.id])
            let pasted = doc.photos[1].geometry.value
            try require(abs(pasted.crop.width * landscape.sourceAspect / pasted.crop.height - 4.0 / 3) < 1e-8, "portrait 3:4 becomes landscape 4:3")
            try require(pasted.centre == landscape.geometry.value.centre && pasted.angle == -7 && pasted.flipH && !pasted.flipV && pasted.quarterTurns == 0, "ratio paste preserves target centre straighten flips and rotation")
            let loaded = MobileDocument(directory: directory); loaded.active = false; loaded.editorVisible = false
            try require(loaded.photos.count == 2 && loaded.selection == landscape.id && loaded.photos[1].geometry == doc.photos[1].geometry, "cold document restores identity selection and crop")
            try require(loaded.photos[1].rating == 4 && loaded.photos[1].flag == "pick", "ratings and flags survive cold load")
            try require(try Data(contentsOf: loaded.url(for: landscape)) == original, "original bytes survive cold load")
            doc.undo(); try require(doc.photos[1].geometry == landscape.geometry, "ratio paste undo restores target crop")
            doc.redo(); try require(doc.photos[1].geometry.value == pasted, "ratio paste redo restores adapted ratio")
            var turned = landscape; turned.geometry.value.quarterTurns = 1
            let result = MobileSettingsClip(source: portrait, groups: [.geometry]).applied(to: turned)
            let size = result.geometry.outputSize(for: CGSize(width: 6000, height: 4000))
            try require(abs(size.width / size.height - 0.75) < 0.001 && result.geometry.value.quarterTurns == 1, "turned target stays portrait without copying source rotation")
            var free = portrait; free.geometry.value = Geometry(); free.sourceAspect = 0.61
            let custom = MobileSettingsClip(source: free, groups: [.geometry]).applied(to: landscape)
            try require(abs(custom.geometry.value.crop.width * 1.5 / custom.geometry.value.crop.height - 1 / 0.61) < 1e-8, "free and original ratios copy actual numeric proportion")
            let reverse = MobileSettingsClip(source: landscape, groups: [.geometry]).applied(to: portrait)
            try require(abs(reverse.geometry.value.crop.width * portrait.sourceAspect / reverse.geometry.value.crop.height - 2.0 / 3) < 1e-8, "landscape ratio adapts to portrait target")
            var square = landscape; square.geometry.value.aspect = .square
            square.geometry.value = square.geometry.value.constrained(in: CGSize(width: 6000, height: 4000))
            let squarePaste = MobileSettingsClip(source: square, groups: [.geometry]).applied(to: portrait)
            try require(abs(squarePaste.geometry.value.crop.width * portrait.sourceAspect / squarePaste.geometry.value.crop.height - 1) < 1e-8, "square stays square")
            loaded.beginPhotoSelection(portrait.id); loaded.togglePhotoSelection(landscape.id)
            loaded.copySettings(portrait, groups: [.geometry]); loaded.pasteSettings()
            try require(loaded.selectedPhotoIDs.count == 2, "library batch paste retains selection")
            let other = MobilePhoto(name: "Untouched", filename: "untouched.jpg")
            let otherPreview = loaded.libraryPreviewURL(other)
            let landscapePreview = loaded.libraryPreviewURL(landscape)
            defer { MobileLibraryPreview.remove([other.id, landscape.id]) }
            for url in [legacyPreview, currentPreview, landscapePreview, otherPreview] {
                try Data("fixture".utf8).write(to: url)
            }
            loaded.removePhotos([portrait.id, landscape.id])
            try require([legacyPreview, currentPreview, landscapePreview].allSatisfy {
                !FileManager.default.fileExists(atPath: $0.path)
            } && FileManager.default.fileExists(atPath: otherPreview.path),
                        "batch cleanup removes every version for deleted IDs and preserves unrelated previews")
            let empty = MobileDocument(directory: directory)
            try require(empty.photos.isEmpty && !FileManager.default.fileExists(atPath: loaded.url(for: landscape).path), "batch delete persists and removes owned originals")
            let scoped = MobileDocument(directory: directory.appendingPathComponent("scoped"))
            scoped.active = false; scoped.photos = [portrait, landscape]
            scoped.openEditor(landscape.id, ids: [landscape.id]); scoped.remove(landscape.id)
            try require(scoped.selection == nil && scoped.photos.map(\.id) == [portrait.id], "deleting last workspace photo never opens an unrelated library photo")
            let manifest = directory.appendingPathComponent("library.json")
            let bad = Data("broken manifest".utf8); try bad.write(to: manifest)
            let broken = MobileDocument(directory: directory)
            try require(broken.error != nil && !broken.save(), "corrupt library fails visibly and refuses overwrite")
            try require(try Data(contentsOf: manifest) == bad, "corrupt manifest is preserved")
            var invalid = landscape; invalid.filename = "../outside.jpg"
            do {
                try MobileLibraryStore(directory: directory).write(.init(photos: [invalid]))
                throw MobileFailure.message("unsafe path was accepted")
            } catch {
                try require(try Data(contentsOf: manifest) == bad, "unsafe relative paths cannot replace manifest")
            }
            try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "checks": checks, "error": error.localizedDescription], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }
    static func exportBatch() async {
        let directory = URL.temporaryDirectory.appendingPathComponent("Library-Export-Checks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let report = URL.documentsDirectory.appendingPathComponent("library-export-report.json")
        do {
            let doc = MobileDocument(directory: directory); doc.editorVisible = false
            prepareUI(doc); doc.active = true
            // No editor is open and there is no preview selection. Only IDs
            // chosen in the library may determine the export range.
            doc.selection = nil
            let output = directory.appendingPathComponent("output", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            doc.exportFolder = output
            let ids = Array(doc.photos.suffix(2).map(\.id))
            doc.export(.jpeg, ids: ids)
            guard doc.delivering else { throw MobileFailure.message("library export did not start without a current photo") }
            while doc.delivering { try await Task.sleep(for: .milliseconds(100)) }
            if let error = doc.error { throw MobileFailure.message(error) }
            guard doc.image == nil else { throw MobileFailure.message("library export unexpectedly prepared an editor preview") }
            let files = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            guard files.count == 2 else { throw MobileFailure.message("batch export did not produce exactly two files") }
            for file in files {
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > 0, image.height > 0 else {
                    throw MobileFailure.message("batch output could not be decoded")
                }
            }
            try JSONSerialization.data(withJSONObject: ["passed": true, "count": files.count, "checks": ["selected IDs export without opening editor", "two JPEG files decode", "library preview stays unloaded"]], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "error": error.localizedDescription], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }
    private static func prepareScrollFixture(_ document: MobileDocument) {
        let context = CIContext()
        let sizes: [CGSize] = [.init(width: 720, height: 480), .init(width: 480, height: 720),
                              .init(width: 640, height: 640), .init(width: 720, height: 320)]
        let encoded: [Data] = sizes.enumerated().compactMap { index, size in
            let input = CIImage(color: CIColor(red: Double(index + 1) * 0.14, green: 0.43, blue: 0.62))
                .cropped(to: CGRect(origin: .zero, size: size))
            guard let image = context.createCGImage(input, from: input.extent) else { return nil }
            let data = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(writer, image, nil)
            return CGImageDestinationFinalize(writer) ? data as Data : nil
        }
        guard encoded.count == sizes.count else { return }
        let mismatchedThumbnailSize = ProcessInfo.processInfo.arguments.contains("--gallery-raster-mismatch")
        let testMarks = ProcessInfo.processInfo.arguments.contains("--gallery-mark-badge-fixture")
        let testRenderingPreference = ProcessInfo.processInfo.arguments.contains("--gallery-rendering-pref-fixture")
        if testRenderingPreference {
            document.preferences.values.rawDecodeSharpening = false
            document.preferences.values.rawDecodeLocalContrast = false
        }
        let base = Date(timeIntervalSince1970: 1_600_000_000)
        document.photos = (0..<(testRenderingPreference ? 4 : 240)).compactMap { index in
            let variant = index % sizes.count
            let size = sizes[variant]
            let name = String(format: "Frame %03d", index)
            let date = base.addingTimeInterval(Double(index) * 86_400)
            var photo = MobilePhoto(name: name, filename: "scroll-fixture-\(index).jpg",
                                    libraryDay: MobileImageMetadata.day(containing: date), libraryDate: date)
            // Test the RAW metadata badge with a reproducible, solid-color raster.
            if testRenderingPreference || ProcessInfo.processInfo.arguments.contains("--gallery-raw-badge-fixture") {
                photo.sourceTypeIdentifier = UTType.rawImage.identifier
            }
            if testMarks {
                // All sixteen combinations recur through reuse. Alternate pick
                // and reject so their different symbol widths are exercised.
                if index & 1 != 0 { photo.sourceTypeIdentifier = UTType.rawImage.identifier }
                photo.rating = index & 2 != 0 ? index % 5 + 1 : 0
                photo.flag = index & 4 == 0 ? "none" : (index.isMultiple(of: 2) ? "pick" : "reject")
                if index & 8 != 0 { photo.protectedFromDeletion = true }
            }
            photo.sourceAspect = size.width / size.height * (mismatchedThumbnailSize ? 0.82 : 1)
            photo.sourceMegapixels = size.width * size.height / 1_000_000
            do {
                let source = document.url(for: photo)
                try encoded[variant].write(to: source)
                if testRenderingPreference {
                    // Distinct pixels for each cache key make a wrong or stale binding visible.
                    for (sharpen, contrast, color) in [(false, false, 0), (true, false, 3), (true, true, 0)] {
                        let values = document.preferences.values
                        let preview = MobileLibraryPreview.url(photo: photo, cropRemapsEffects: values.cropRemapsEffects,
                            diBlueCompensation: values.diBlueCompensation, rawDecodeSharpening: sharpen, rawDecodeLocalContrast: contrast)
                        try FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try encoded[color].write(to: preview)
                    }
                }
            } catch { return nil }
            return photo
        }
        document.save()
    }

    static func prepareUI(_ document: MobileDocument) {
        document.active = false; document.editorVisible = false
        guard document.photos.isEmpty else { return }
        if ProcessInfo.processInfo.arguments.contains("--library-scroll-fixture") {
            prepareScrollFixture(document)
            return
        }
        let documentation = ProcessInfo.processInfo.arguments.contains("--documentation-captures")
        let tileFixture = ProcessInfo.processInfo.arguments.contains("--gallery-tile-audit")
            || ProcessInfo.processInfo.arguments.contains("--gallery-compare-audit")
            || ProcessInfo.processInfo.arguments.contains("--gallery-native-audit")
        let size = tileFixture ? CGSize(width: 2080, height: 3120)
            : documentation ? CGSize(width: 384, height: 576) : CGSize(width: 96, height: 64)
        let input: CIImage
        if documentation || tileFixture {
            input = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: size.width, y: size.height),
                "inputColor0": CIColor(red: 0.12, green: 0.22, blue: 0.30),
                "inputColor1": CIColor(red: 0.80, green: 0.65, blue: 0.40)
            ])!.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
        } else {
            input = CIImage(color: CIColor(red: 0.75, green: 0.3, blue: 0.1)).cropped(to: CGRect(origin: .zero, size: size))
        }
        guard let image = CIContext().createCGImage(input, from: input.extent) else { return }
        let mixFormats = ProcessInfo.processInfo.arguments.contains("--library-format-fixture")
        document.photos = ["来源", "目标 A", "目标 B"].enumerated().map { index, name in
            let format: UTType = mixFormats ? [.jpeg, .png, .tiff][index] : .jpeg
            let ext = format.preferredFilenameExtension ?? "jpg"
            var photo = MobilePhoto(name: name, filename: "fixture-\(index).\(ext)")
            if index == 0, ProcessInfo.processInfo.arguments.contains("--library-protection-fixture") { photo.protectedFromDeletion = true }
            photo.sourceMegapixels = size.width * size.height / 1_000_000; photo.sourceAspect = size.width / size.height
            photo.recipe["exposure_compensation_ev"] = .double(documentation ? 0 : index == 0 ? 1 : -Double(index))
            if index == 0, ProcessInfo.processInfo.arguments.contains("--paper-route-fixture") {
                photo.recipe["print_stock"] = .string("kodak_portra_endura")
            }
            if ProcessInfo.processInfo.arguments.contains("--edit-preset-material-fixture"), index < 2 {
                photo.recipe["film_stock"] = .string(index == 0 ? "cinestill_400d_fotufilm" : "kodak_portra_400")
                photo.recipe["print_stock"] = .string(index == 0 ? "kodak_ultra_endura" : "kodak_portra_endura")
            }
            if ProcessInfo.processInfo.arguments.contains("--paper-method-paste-fixture"), index < 2 {
                // The UI test copies from a digital source onto an optical target.
                // Make accidental paper or scan-slider writes distinguishable.
                photo.recipe["digital_scan"] = .bool(index == 0)
                photo.recipe["print_stock"] = .string(index == 0 ? "kodak_supra_endura" : "kodak_portra_endura")
                for (i, key) in DigitalScan.keys.enumerated() {
                    photo.recipe[key] = .double((index == 0 ? 1 : -1) * Double(i + 1) / 10)
                }
            }
            if index == 1, ProcessInfo.processInfo.arguments.contains("--legacy-simulation-fixture") {
                photo.recipe[MobileSimulationSize.key] = .double(600)
            }
            if let writer = CGImageDestinationCreateWithURL(document.url(for: photo) as CFURL, format.identifier as CFString, 1, nil) {
                var properties: [CFString: Any] = [:]
                if index == 0, ProcessInfo.processInfo.arguments.contains("--library-photo-info-fixture") {
                    properties[kCGImagePropertyTIFFDictionary] = [
                        kCGImagePropertyTIFFMake: "Example Camera Co.", kCGImagePropertyTIFFModel: "Example Camera Co. M1"
                    ]
                    properties[kCGImagePropertyExifDictionary] = [
                        kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.008,
                        kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFocalLength: 35,
                        kCGImagePropertyExifLensModel: "Example 35 mm",
                        kCGImagePropertyExifDateTimeOriginal: "2026:10:12 10:12:00"
                    ]
                }
                CGImageDestinationAddImage(writer, image, properties as CFDictionary)
                CGImageDestinationFinalize(writer)
            }
            return photo
        }
        document.save()
    }
}
#endif
