#if DEBUG
import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import SwiftUI
import UIKit
import Darwin

// Explicit launch-only diagnostics. Synthetic input is generated inside the
// app container; no personal photos are copied into the repository or bundle.
enum MobileSmokeChecks {
    @MainActor static func materialArtworkCacheRegression() async {
        let catalog = StockCatalog.shared
        let targets = [catalog.filmsForPicker, catalog.papers]
        let cache = MobileMaterialArtworkCache()
        var passed = true
        for materials in targets {
            guard let cover = materials.compactMap(\.packagingArtworkURL).first, cache.cached(cover) == nil else {
                passed = false
                continue
            }
            async let first = cache.load(cover)
            async let concurrent = cache.load(cover)
            let (a, b) = await (first, concurrent)
            guard let a, let b, a === b, cache.cached(cover) === a,
                  max(a.width, a.height) <= 512, await cache.load(cover) === a else {
                passed = false
                continue
            }
        }
        let report = URL.documentsDirectory.appendingPathComponent("material-artwork-cache-report.txt")
        try? (passed ? "PASS" : "FAIL").write(to: report, atomically: true, encoding: .utf8)
    }

    @MainActor static func flatImportRegression() async {
        let report = URL.documentsDirectory.appendingPathComponent("flat-import-report.json")
        let workspace = URL.temporaryDirectory.appendingPathComponent("Flat-Regression-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        var checks: [String] = []
        var exportsValidated = true
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let scannerModes: [([String: WireValue], Double)] = [
                ([:], 0), (["_scannerActive": .bool(true)], 0.7),
                (["_scannerActive": .bool(false), "_scannerStrength": .double(2)], 0),
                (["scanner_sharpening_amount": .double(0.35)], 0.35),
            ]
            for (recipe, amount) in scannerModes {
                let wire = try MobileProcessContract.wire(recipe, aspect: 1.5)
                guard wire["scanner_sharpening_amount"]?.doubleValue == amount else {
                    throw MobileFailure.message("Unexpected scanner sharpening default or override")
                }
            }
            checks.append("scanner sharpening: default off, enabled at 1×, explicit off, and legacy wire amount")
            let engine = MobileEngine()
            let base: [String: WireValue] = ["auto_exposure": .bool(false), "grain_active": .bool(false), "glare_active": .bool(false)]
            var cases: [(UTType, CFString, Int, Int)] = [(.jpeg, CGColorSpace.sRGB, 96, 64), (.jpeg, CGColorSpace.displayP3, 96, 64),
                (.jpeg, CGColorSpace.adobeRGB1998, 96, 64), (.heic, CGColorSpace.displayP3, 96, 64), (.png, CGColorSpace.sRGB, 96, 64), (.tiff, CGColorSpace.sRGB, 96, 64)]
            if ProcessInfo.processInfo.arguments.contains("--flat-import-large") {
                cases += [(.jpeg, CGColorSpace.sRGB, 4032, 3024), (.heic, CGColorSpace.displayP3, 4032, 3024)]
            }
            for (index, item) in cases.enumerated() {
                let (type, spaceName, width, height) = item
                let space = CGColorSpace(name: spaceName)!
                // Neutral mid-grey must decode near 0.216, rather than stay
                // encoded at 0.502 or be decoded twice to roughly 0.038.
                let bytes = Data(repeating: 128, count: width * height * 3)
                let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                    bytesPerRow: width * 3, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                    provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
                let source = workspace.appendingPathComponent("source-\(index)." + type.preferredFilenameExtension!)
                guard let writer = CGImageDestinationCreateWithURL(source as CFURL, type.identifier as CFString, 1, nil) else {
                    throw MobileFailure.message("无法创建输入测试图片")
                }
                CGImageDestinationAddImage(writer, image, [kCGImagePropertyOrientation: 6,
                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6],
                    kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
                guard CGImageDestinationFinalize(writer) else { throw MobileFailure.message("输入测试图片写入失败") }
                let provider = NSItemProvider()
                provider.suggestedName = "Photo-\(index)." + type.preferredFilenameExtension!
                provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
                    completion(source, false, nil); return nil
                }
                guard let loaded = try await LibraryPhotoPicker.Coordinator.load(provider) else {
                    throw MobileFailure.message("普通照片被相册入口跳过：\(type.identifier)")
                }
                defer { try? FileManager.default.removeItem(at: loaded.url) }
                guard loaded.name == provider.suggestedName, MobileImageMetadata.read(loaded.url).typeIdentifier == type.identifier,
                      try Data(contentsOf: loaded.url) == Data(contentsOf: source) else {
                    throw MobileFailure.message("输入名称或格式未保留")
                }
                let samples = try await engine.auditInput(loaded.url)
                let expected = spaceName == CGColorSpace.adobeRGB1998 ? 0.2195 : 0.2159
                guard samples.allSatisfy({ $0.isFinite && abs($0 - expected) < 0.012 }) else {
                    throw MobileFailure.message("输入灰阶线性化错误：\(spaceName)")
                }
                let result = try await engine.render(url: loaded.url, recipe: base, megapixels: Double(width * height) / 1e6)
                guard result.resolved["_raw"]?.boolValue == false, result.resolved["_lensSupported"]?.boolValue == false,
                      result.resolved["_asShotTemperature"] == nil, result.image.width == height, result.image.height == width else {
                    throw MobileFailure.message("普通照片类型或 EXIF 方向错误：\(result.image.width)x\(result.image.height), raw=\(String(describing: result.resolved["_raw"])), lens=\(String(describing: result.resolved["_lensSupported"])), asShot=\(String(describing: result.resolved["_asShotTemperature"]))")
                }
                var canCheckExport = true
#if targetEnvironment(simulator)
                // Some simulator runtimes report an insufficient process budget
                // even for tiny fixtures. Keep the production guard and report this
                // missing export check explicitly, rather than bypassing it.
                canCheckExport = Double(os_proc_available_memory()) > 607_000_000
#endif
                if canCheckExport {
                    let output = try await engine.export(url: loaded.url, recipe: base, geometry: MobileGeometry(), format: .jpeg)
                    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
                    guard let reader = CGImageSourceCreateWithURL(output as CFURL, nil),
                          let exported = CGImageSourceCreateImageAtIndex(reader, 0, nil),
                          exported.width == height, exported.height == width, exported.bitsPerComponent == 8,
                          CGImageSourceCopyPropertiesAtIndex(reader, 0, nil).flatMap { ($0 as NSDictionary)[kCGImagePropertyProfileName] } != nil else { throw MobileFailure.message("普通照片导出尺寸或 ICC 错误") }
                } else {
                    exportsValidated = false
                }
                if index == 0 {
                    let document = MobileDocument(directory: workspace.appendingPathComponent("session"))
                    await document.importFiles([loaded.url], displayNames: [loaded.url: loaded.name]).value
                    for _ in 0..<600 {
                        if !document.isInteractionLocked { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    guard document.current?.name == loaded.name, document.value("_raw")?.boolValue == false,
                          !document.isInteractionLocked, document.error == nil else {
                        throw MobileFailure.message("JPG 编辑器导入或首次预览失败")
                    }
                    document.setActive(false)
                    await document.waitForPreviewCleanup()
                }
                checks.append("\(type.identifier) / \(spaceName) / \(width)x\(height): picker, original bytes/name, linear grey, orientation, render" + (canCheckExport ? ", JPEG export ICC" : "; export unavailable: simulator memory budget"))
            }
            let invalid = workspace.appendingPathComponent("invalid.jpg")
            try Data("not an image".utf8).write(to: invalid)
            let provider = NSItemProvider()
            provider.registerFileRepresentation(forTypeIdentifier: UTType.jpeg.identifier, fileOptions: [], visibility: .all) { completion in
                completion(invalid, false, nil); return nil
            }
            guard try await LibraryPhotoPicker.Coordinator.load(provider) == nil else { throw MobileFailure.message("损坏文件被接收") }
            checks.append("invalid image rejected")
            let rawProvider = NSItemProvider()
            rawProvider.registerFileRepresentation(forTypeIdentifier: UTType.rawImage.identifier, fileOptions: [], visibility: .all) { completion in
                completion(workspace.appendingPathComponent("source-0").appendingPathExtension(UTType.jpeg.preferredFilenameExtension!), false, nil); return nil
            }
            rawProvider.registerFileRepresentation(forTypeIdentifier: UTType.jpeg.identifier, fileOptions: [], visibility: .all) { completion in
                completion(nil, false, MobileFailure.message("错误请求了 RAW 的 JPEG 预览")); return nil
            }
            guard try await LibraryPhotoPicker.Coordinator.load(rawProvider) == nil else {
                throw MobileFailure.message("RAW 请求被静默替换成 JPEG")
            }
            checks.append("RAW representation preferred; rendered substitute rejected")
            await engine.close()
            try JSONSerialization.data(withJSONObject: ["passed": true, "exportsValidated": exportsValidated, "checks": checks], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "checks": checks, "error": error.localizedDescription], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }

    @MainActor static func rawImportRegression() async {
        let source = URL.documentsDirectory.appendingPathComponent("raw-import-regression.jpeg")
        let report = URL.documentsDirectory.appendingPathComponent("raw-import-report.json")
        let workspace = URL.temporaryDirectory.appendingPathComponent("RAW-Regression-" + UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: workspace)
        }
        do {
            let metadata = MobileImageMetadata.read(source)
            guard metadata.isRaw, !metadata.exifSummary.isEmpty else { throw MobileFailure.message("RAW 内容识别或 EXIF 回归失败") }
            let provider = NSItemProvider()
            provider.suggestedName = "RAW-Import-Regression.ARW"
            provider.registerFileRepresentation(forTypeIdentifier: metadata.typeIdentifier!, fileOptions: [], visibility: .all) { completion in
                completion(source, false, nil); return nil
            }
            // The picker may offer both RAW and a rendered preview. The loader
            // must choose the RAW representation and retain its suggested name.
            provider.registerFileRepresentation(forTypeIdentifier: UTType.jpeg.identifier, fileOptions: [], visibility: .all) { completion in
                completion(nil, false, MobileFailure.message("错误请求了 JPEG 预览")); return nil
            }
            guard let loaded = try await LibraryPhotoPicker.Coordinator.load(provider) else { throw MobileFailure.message("RAW 被误跳过") }
            defer { try? FileManager.default.removeItem(at: loaded.url) }
            let document = MobileDocument(directory: workspace)
            await document.importFiles([loaded.url], displayNames: [loaded.url: loaded.name]).value
            for _ in 0..<300 {
                if !document.isInteractionLocked { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let photo = document.current, photo.name == "RAW-Import-Regression.ARW",
                  !photo.exifSummary.isEmpty, document.url(for: photo).pathExtension.lowercased() == "arw",
                  MobileImageMetadata.formatBadge(for: photo.sourceTypeIdentifier) == "RAW" else {
                throw MobileFailure.message("原始名称、EXIF 或 RAW 存储后缀未保留")
            }
            let engine = MobileEngine()
            let result = try await engine.render(url: document.url(for: photo), recipe: ["auto_exposure": .bool(false), "grain_active": .bool(false), "glare_active": .bool(false)])
            guard result.resolved["_raw"]?.boolValue == true, result.image.width > 0, result.image.height > 0 else {
                throw MobileFailure.message("RAW 未到达真实 RAW 解码和出图路径")
            }
            let outputSize = [result.image.width, result.image.height]
            document.setActive(false)
            await engine.close()
            let png = workspace.appendingPathComponent("non-raw.png")
            let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            try CIContext().writePNGRepresentation(of: image, to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let nonRawProvider = NSItemProvider()
            nonRawProvider.suggestedName = "Non-RAW.png"
            nonRawProvider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { completion in
                completion(png, false, nil); return nil
            }
            guard let flat = try await LibraryPhotoPicker.Coordinator.load(nonRawProvider) else { throw MobileFailure.message("普通照片被误跳过") }
            defer { try? FileManager.default.removeItem(at: flat.url) }
            let values: [String: Any] = ["passed": true, "rawType": metadata.typeIdentifier ?? "", "exifPresent": true,
                                        "displayNamePreserved": true, "correctedStorageExtension": true,
                                        "flatImageAccepted": true, "rawPreferredOverJPEGPreview": true, "rawDecoded": true, "outputSize": outputSize]
            try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            let values: [String: Any] = ["passed": false, "error": error.localizedDescription]
            try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }

    /// Optional public RAF controls are staged by the test driver in Documents,
    /// not bundled or committed. The synthetic Bayer/flat and invalid inputs
    /// exercise the actual library import entry point on every run.
    @MainActor static func rawImportPreflightRegression() async {
        let report = URL.documentsDirectory.appendingPathComponent("raw-import-preflight-report.json")
        let fixtures = URL.documentsDirectory.appendingPathComponent("raw-import-preflight-fixtures", isDirectory: true)
        let workspace = URL.temporaryDirectory.appendingPathComponent("RAW-Preflight-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        var checks: [String] = []
        var realRAWControls = false
        do {
            func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
                guard condition() else { throw MobileFailure.message(message) }
            }
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let good = workspace.appendingPathComponent("Synthetic.dng")
            let damaged = workspace.appendingPathComponent("Broken.dng")
            let png = workspace.appendingPathComponent("Flat.png")
            let rawBytes = MobileCameraLookChecks.syntheticBayerDNG()
            try rawBytes.write(to: good)
            try Data("this is not a RAW file".utf8).write(to: damaged)
            let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 12))
            try CIContext().writePNGRepresentation(of: image, to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let library = workspace.appendingPathComponent("library", isDirectory: true)
            let document = MobileDocument(directory: library)
            document.editorVisible = false
            await document.importFiles([good]).value
            try require(document.photos.count == 1 && document.current?.isRAWSource == true &&
                        document.current!.sourceMegapixels > 0 && document.error == nil &&
                        document.notification?.style == .success, "Valid Bayer DNG import did not succeed")
            let first = document.photos[0]
            let firstBytes = try Data(contentsOf: document.url(for: first))
            try require(firstBytes == rawBytes, "Valid RAW bytes changed")
            checks.append("valid Bayer DNG preserved original and native dimensions")

            await document.importFiles([damaged]).value
            try require(document.photos.map(\.id) == [first.id] && document.selection == first.id &&
                        document.notification?.style == .failure && document.error != nil &&
                        !document.isInteractionLocked, "Invalid RAW was enrolled or acknowledged as successful")
            let remaining = try FileManager.default.contentsOfDirectory(atPath: library.path)
            try require(remaining.filter { $0.hasSuffix(".dng") } == [first.filename],
                        "Rejected import left an orphan RAW")
            checks.append("corrupt RAW rejected, source/selection and lock preserved")

            let supported = fixtures.appendingPathComponent("Uncompressed.raf")
            let unsupported = fixtures.appendingPathComponent("Lossless.raf")
            let haveSupported = FileManager.default.fileExists(atPath: supported.path)
            let haveUnsupported = FileManager.default.fileExists(atPath: unsupported.path)
            try require(haveSupported == haveUnsupported, "Stage both public RAF controls or neither")
            if haveSupported, haveUnsupported {
                try require(MobileImageMetadata.read(supported).isRaw && MobileImageMetadata.read(unsupported).isRaw,
                            "Public controls were not identified as RAW")
                let unsupportedSize = RAWDecoder.externalImportSize(unsupported)
                if unsupportedSize == nil {
                    let before = document.photos.map(\.id)
                    await document.importFiles([unsupported]).value
                    try require(document.photos.map(\.id) == before &&
                                document.notification?.style == .failure && document.error?.contains("RAW") == true,
                                "Thumbnail-only lossless RAW was enrolled")
                    checks.append("real lossless RAF: recognised type but no native decoder; rejected")
                } else {
                    // The actual system capability is authoritative, not a
                    // blacklist of a particular camera/compression mode.
                    checks.append("real lossless RAF: this runtime has a working decoder; expect acceptance")
                }

                let provider = NSItemProvider()
                provider.suggestedName = "Uncompressed.raf"
                provider.registerFileRepresentation(forTypeIdentifier: MobileImageMetadata.read(supported).typeIdentifier!,
                                                    fileOptions: [], visibility: .all) { completion in
                    completion(supported, false, nil); return nil
                }
                guard let loaded = try await LibraryPhotoPicker.Coordinator.load(provider) else {
                    throw MobileFailure.message("Valid public RAW was not loaded by the Photos provider")
                }
                try require(document.beginPhotoImport(total: 4), "Could not start mixed picker import")
                await document.importFiles([loaded.url], displayNames: [loaded.url: loaded.name],
                                           removeSourcesAfterImport: true, continuingPhotoSelection: true,
                                           pickerSkipped: 1, pickerErrors: ["Synthetic picker error"]).value
                try require(document.photos.count == 2 && document.current?.isRAWSource == true &&
                            abs(document.current!.sourceMegapixels - 24) < 0.1 &&
                            document.notification?.style == .warning &&
                            document.notification?.detail.contains("Synthetic picker error") == true &&
                            !document.isInteractionLocked, "Valid public RAF or combined picker result was lost")
                let bytes = try Data(contentsOf: document.url(for: document.photos[1]))
                let expectedBytes = try Data(contentsOf: supported)
                try require(bytes == expectedBytes, "Public RAW bytes changed")
                checks.append("real uncompressed RAF: Photos-provider path, 24 MP original, mixed picker warning")
                realRAWControls = true
                let before = document.photos.count
                await document.importFiles([unsupported, png, damaged]).value
                let expected = unsupportedSize == nil ? 1 : 2
                try require(document.photos.count == before + expected &&
                            document.notification?.style == .warning &&
                            document.error?.contains("Broken.dng") == true && !document.isInteractionLocked,
                            "Mixed public RAW/flat/error batch counts are wrong")
                checks.append("real mixed RAW/flat batch admits only decodable sources")
            } else {
                await document.importFiles([good, png, damaged]).value
                try require(document.photos.count == 3 &&
                            document.notification?.style == .warning &&
                            document.error?.contains("Broken.dng") == true && !document.isInteractionLocked,
                            "Mixed synthetic RAW/flat/error batch counts are wrong")
                checks.append("mixed synthetic RAW/flat/error batch; public RAF controls not staged")
            }

            try require(document.beginPhotoImport(total: 1), "Could not start all-skipped picker import")
            let beforeSkipped = document.photos.count
            await document.importFiles([], continuingPhotoSelection: true, pickerSkipped: 1).value
            try require(document.photos.count == beforeSkipped && document.notification?.style == .warning &&
                        !document.isInteractionLocked, "All-skipped picker import was not reported or unlocked")
            checks.append("all-skipped picker batch unlocks and reports warning")
            let recipe = MobileCameraRecipe(filmID: "kodak_portra_400", metering: .sourceBrightness)
            let captured = try await document.importCameraPhoto(rawBytes, format: .bayer, film: nil, recipe: recipe)
            let capturedBytes = try Data(contentsOf: document.url(for: captured))
            try require(capturedBytes == rawBytes && captured.isRAWSource,
                        "Camera capture persistence regressed")
            await document.importFiles([good], capturedRecipes: [good: recipe],
                                       announceSuccess: false, lockedCaptureHandoff: true).value
            try require(document.current?.isRAWSource == true && document.error == nil &&
                        !document.isInteractionLocked, "Locked-camera handoff regressed")
            checks.append("camera persistence and locked-camera handoff still accept native RAW")
            let onDisk = try MobileLibraryStore(directory: library).load()
            try require(onDisk.photos.map(\.id) == document.photos.map(\.id) &&
                        onDisk.photos.allSatisfy { FileManager.default.fileExists(atPath: document.url(for: $0).path) },
                        "Durable library records and original files diverged")
            try require(FileManager.default.fileExists(atPath: good.path) &&
                        FileManager.default.fileExists(atPath: damaged.path), "External source removed")
            checks.append("durable records and source files preserved")
            try JSONSerialization.data(withJSONObject: ["passed": true, "realRAWControls": realRAWControls, "checks": checks],
                                       options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "realRAWControls": realRAWControls,
                                                         "checks": checks, "error": error.localizedDescription],
                                        options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }

    @MainActor static func clipboardRegression() {
        let report = URL.documentsDirectory.appendingPathComponent("clipboard-report.json")
        let directory = URL.temporaryDirectory.appendingPathComponent("Clipboard-Regression-" + UUID().uuidString)
        let document = MobileDocument(directory: directory)
        document.active = false
        defer { try? FileManager.default.removeItem(at: directory) }
        var checks: [String] = []
        do {
            func require(_ condition: Bool, _ message: String) throws {
                guard condition else { throw MobileFailure.message(message) }
                checks.append(message)
            }
            var prepSource = MobilePhoto(name: "Legacy Prep", filename: "legacy.arw")
            MobileCameraPrep.selectMeter(EditorMeter.original, in: &prepSource.recipe)
            prepSource.recipe[MobileCameraPrep.baseline] = .double(0.75)
            prepSource.recipe["camera_prep_detail"] = .double(12)
            var prepTarget = MobilePhoto(name: "Legacy Target", filename: "target.arw")
            MobileCameraPrep.selectMeter(EditorMeter.original, in: &prepTarget.recipe)
            prepTarget.recipe[MobileCameraPrep.baseline] = .double(-1.25)
            prepTarget.recipe[MobileCameraPrep.exposure] = .double(0.25)
            for offset: Double? in [nil, 0, -0.5, 0.5] {
                prepSource.recipe[MobileCameraPrep.exposure] = offset.map { .double($0) }
                let offered = MobileClipboardItem.offered(for: prepSource)
                let copiesOffset = (offset ?? 0) != 0
                try require(offered.contains(.prepExposure) == copiesOffset
                            && !offered.contains(.matchCameraPreview),
                            "offer nonzero manual prep offset, not automatic matching")
                let items = offered.intersection([.prepExposure, .metering, .matchCameraPreview])
                let result = MobileSettingsClip(source: prepSource, items: items).applied(to: prepTarget)
                try require(result.recipe[MobileCameraPrep.exposure]?.doubleValue == (copiesOffset ? offset : 0.25)
                            && result.recipe[MobileCameraPrep.baseline] == .double(-1.25)
                            && MobileCameraPrep.enabled(result.recipe),
                            "manual prep paste keeps the target fit and meter")
            }
            var source = MobilePhoto(name: "Source", filename: "source.tif")
            source.recipe = ["exposure_compensation_ev": .double(1), "film_stock": .string("kodak_gold_200"),
                             "_placementHighlight": .double(2), "camera_tone_highlights": .double(-30), "_whiteBalancePreset": .string("asShot"),
                             "_temperature": .double(8000), "_lens": .bool(true)]
            source.geometry = MobileGeometry(quarterTurns: 1, aspect: 1)
            var first = MobilePhoto(name: "Target A", filename: "a.tif")
            first.recipe = ["exposure_compensation_ev": .double(-1), "density_curve_gamma": .double(1.2),
                            "_temperature": .double(3200), "_tint": .double(25), "_whiteBalancePreset": .string("custom"),
                            "_lens": .bool(false), "_raw": .bool(true), "camera_filter": .string("w25")]
            var second = MobilePhoto(name: "Target B", filename: "b.tif")
            second.sourceAspect = 1.5 // Different from the source square crop.
            second.recipe = ["exposure_compensation_ev": .double(-2), "film_stock": .string("kodak_portra_400")]
            let untouched = MobilePhoto(name: "Unselected", filename: "c.tif")
            do {
                let root = directory.appendingPathComponent("blocked-paste")
                let blocked = MobileDocument(directory: root)
                blocked.active = false
                blocked.photos = [first, second]
                blocked.copySettings(source, groups: [.camera])
                let ids: Set<UUID> = [first.id, second.id]
                try require(blocked.beginPhotoImport(total: 1), "lock clipboard fixture for import")
                let lockedCount = blocked.pasteSettings(to: ids)
                blocked.finishPhotoImportWithoutFiles()
                try require(lockedCount == 0 && !blocked.canUndo, "locked paste processes no targets")
                // Make the atomic manifest write fail after a successful library load.
                try FileManager.default.createDirectory(at: root.appendingPathComponent("library.json"),
                                                        withIntermediateDirectories: false)
                let failedCount = blocked.pasteSettings(to: ids)
                try require(failedCount == 0 && blocked.notification?.style == .failure
                            && blocked.photos.map(\.recipe) == [first.recipe, second.recipe] && !blocked.canUndo,
                            "failed paste rolls back both targets and preserves the save failure")
            }
            document.photos = [source, first, second, untouched]; document.selection = first.id
            document.copySettings(source); document.pasteSettings()
            try require(document.current?.geometry == first.geometry, "default clipboard preserves target geometry")
            document.undo()
            try require(document.current?.recipe == first.recipe, "single paste undo restores sparse overrides")
            let filmPaste = MobileSettingsClip(source: source, groups: [.film]).applied(to: first)
            try require(filmPaste.recipe["film_stock"] == source.recipe["film_stock"]
                        && filmPaste.recipe["exposure_compensation_ev"] == first.recipe["exposure_compensation_ev"]
                        && filmPaste.recipe["_temperature"] == first.recipe["_temperature"],
                        "the Film group copies stock, not Capture exposure or white balance")
            let stockCatalog = StockCatalog.shared
            guard let sameFilm = stockCatalog.stock("kodak_portra_400"),
                  let nextFilm = stockCatalog.stock("fujifilm_pro_400h"),
                  let monochrome = stockCatalog.stock("ilford_hp5_plus_400"),
                  let reversal = stockCatalog.stock("fujifilm_velvia_100") else {
                throw MobileFailure.message("Material pairing fixtures are missing")
            }
            func route(_ recipe: [String: WireValue]) -> DarkroomRoute {
                DarkroomRoute.resolve(direct: recipe["scan_film"]?.boolValue == true,
                                      cineon: recipe["digital_intermediate"]?.boolValue == true,
                                      digital: recipe["digital_scan"]?.boolValue == true)
            }
            for method in DarkroomRoute.allCases {
                var recipe: [String: WireValue] = [
                    "film_stock": .string(sameFilm.id), "print_stock": .string("kodak_supra_endura"),
                    "scan_film": .bool(method == .direct), "digital_scan": .bool(method == .digital),
                    "digital_intermediate": .bool(method == .cineon),
                ]
                let before = recipe
                MobileDocument.applyFilmSelection(sameFilm, to: &recipe)
                try require(recipe == before, "\(method.rawValue): reselect keeps explicit paper unchanged")
                MobileDocument.applyFilmSelection(nextFilm, to: &recipe)
                try require(recipe["print_stock"] == .string("fujifilm_crystal_archive_typeii") && route(recipe) == method,
                            "\(method.rawValue): new negative updates only the default paper pairing, not the method")
                MobileDocument.applyFilmSelection(reversal, to: &recipe)
                try require(recipe["print_stock"] == .string("fujifilm_crystal_archive_typeii") && route(recipe) == .direct,
                            "\(method.rawValue): reversal is forced direct and doesn't choose a paper")
                MobileDocument.applyFilmSelection(monochrome, to: &recipe)
                try require(recipe["print_stock"] == .string("ilford_multigrade_iv_rc") && route(recipe) == method,
                            "\(method.rawValue): monochrome chooses a neutral paper and restores the negative method")
            }
            var materialSource = source, materialTarget = first
            materialSource.recipe["film_stock"] = .string(nextFilm.id)
            materialSource.recipe["print_stock"] = .string("kodak_ultra_endura")
            materialTarget.recipe["print_stock"] = .string("kodak_supra_endura")
            let pastedFilm = MobileSettingsClip(source: materialSource, items: [.filmStock]).applied(to: materialTarget)
            let pastedPair = MobileSettingsClip(source: materialSource, items: [.filmStock, .paper]).applied(to: materialTarget)
            try require(pastedFilm.recipe["print_stock"] == materialTarget.recipe["print_stock"]
                        && pastedPair.recipe["print_stock"] == materialSource.recipe["print_stock"],
                        "Clipboard keeps the target paper or the explicitly copied paper, never substitutes a default")
            materialSource.recipe["hsl_green_saturation"] = .double(-36)
            materialSource.recipe["grade_shadows_hue"] = .double(215)
            materialSource.recipe["grade_shadows_saturation"] = .double(23)
            materialSource.recipe["_wheelsEnabled"] = .bool(false)
            materialSource.recipe["grade_vibrance"] = .double(40)
            for width in [245.0, 320, 568] {
                let range = -100.0...100.0
                let step = MobileProcessContract.steps["hsl_blue_hue"] ?? ToolRulerScale.step(in: range)
                let spacing = ToolRulerScale.fittedSpacing(width: width, step: step, range: range)
                try require(ToolRulerScale.quantized(width / 4 / spacing * step, in: range, resolution: 1) == 50,
                            "HSL quarter-width displacement matches desktop")
            }
            let gradedWire = try MobileProcessContract.wire(materialSource.recipe, aspect: 1)
            try require(gradedWire["grade_shadows_saturation"] == .double(0) &&
                        gradedWire["grade_vibrance"] == .double(40) &&
                        gradedWire["hsl_green_saturation"] == .double(-36), "independent grading bypass and HSL wire")
            let wheels = MobileSettingsClip(source: materialSource, items: [.wheels]).applied(to: materialTarget)
            try require(wheels.recipe["grade_shadows_hue"] == .double(215) &&
                        wheels.recipe["_wheelsEnabled"] == .bool(false) &&
                        wheels.recipe["grade_vibrance"] == materialTarget.recipe["grade_vibrance"], "wheel-only copy includes bypass")
            let fields = MobileSettingsClip.capturePreset(materialSource)
            let preset = EditPreset(name: "Material test", fields: fields)
            try require(fields["paper"] != nil && fields["method"] != nil && fields["filmStock"] != nil,
                        "preset saves film, paper and method independently")
            try require(fields["dateBack"] == nil && fields["legacyPlacement"] == nil,
                        "preset excludes photo-specific properties")
            var digital = second
            digital.recipe["digital_scan"] = .bool(true)
            digital.recipe["scan_tint"] = .double(4)
            digital.recipe["hsl_red_hue"] = .double(14)
            let legacy = EditPreset(name: "Before HSL", fields: fields.filter { $0.key != "hsl" })
            try require(MobileSettingsClip(preset: legacy)?.applied(to: digital).recipe["hsl_red_hue"] == .double(14),
                        "older presets preserve the target's HSL edits")
            var graded = digital.recipe
            graded["hsl_red_hue"] = nil
            graded["hsl_green_saturation"] = .double(-36)
            let mixer = MobileSettingsClip(source: materialSource, items: [.hsl])
            try require(mixer.applied(to: digital).recipe == graded, "copying HSL only changes the mixer")
            graded["_hslEnabled"] = .bool(false)
            let bypassed = try MobileProcessContract.wire(graded, aspect: 1)
            try require(bypassed["hsl_green_saturation"] == .double(0), "HSL bypass sends neutral controls")
            let paperClip = MobileSettingsClip(preset: EditPreset(name: "Paper test", fields: fields.filter { $0.key == "paper" }))
            let copyPaper = MobileSettingsClip(source: materialSource, items: [.paper])
            try require(paperClip?.applied(to: digital).recipe == digital.recipe && copyPaper.applied(to: digital).recipe == digital.recipe,
                        "paper-only preset and clipboard both leave Digital Scan alone")
            let optical = MobileSettingsClip(preset: preset)?.applied(to: digital)
            try require(optical?.recipe["print_stock"] == .string("kodak_ultra_endura")
                        && optical?.recipe["digital_scan"] == nil && optical?.recipe["scan_tint"] == .double(4),
                        "explicit method plus paper applies both while preserving unselected tuning")
            let before = document.photos
            try require(document.applyPreset(preset, to: [first.id, second.id]).changed == 2,
                        "named preset applies the compatible fields to two photos")
            try require(document.photos[1].recipe["film_stock"] == .string(nextFilm.id)
                        && document.photos[1].recipe["print_stock"] == .string("kodak_ultra_endura"),
                        "full preset applies both stored materials")
            try require(document.photos[1...2].allSatisfy { $0.recipe["hsl_green_saturation"] == .double(-36) },
                        "full preset applies HSL to both photos")
            try require(document.photos[1...2].allSatisfy {
                $0.recipe["_wheelsEnabled"] == .bool(false) && $0.recipe["grade_vibrance"] == .double(40)
            }, "preset keeps bypassed wheels and global colour")
            document.undo()
            try require(document.photos.map(\.recipe) == before.map(\.recipe), "one undo restores the whole preset batch")
            document.copySettings(source, groups: [.camera])
            document.photos[0].recipe["camera_tone_highlights"] = .double(-10)
            document.photos[0].recipe["exposure_compensation_ev"] = .double(3)
            document.photos[0].name = "Renamed Source"
            document.beginPhotoSelection(first.id); document.togglePhotoSelection(second.id)
            let preview = document.selection
            try require(document.selectedPhotoIDs == [first.id, second.id] && document.selection == preview, "multi-selection does not change preview")
            let count = document.pasteSettings()
            try require(count == 2 && document.selectedPhotoIDs.count == 2 && document.isSelectingPhotos, "paste targets selected photos and retains selection")
            try require(document.photos[1].recipe["exposure_compensation_ev"] == source.recipe["exposure_compensation_ev"] && document.photos[2].recipe["exposure_compensation_ev"] == source.recipe["exposure_compensation_ev"], "the Capture group pastes the captured exposure offset, not a later source edit")
            try require(document.settingsClipboard?.sourceName == "Source" && document.settingsClipboard?.groups == [.camera], "clipboard retains source label and confirmed groups")
            try require(document.photos[1].recipe["density_curve_gamma"]?.doubleValue == 1.2 && document.photos[2].recipe["film_stock"] == second.recipe["film_stock"], "unselected parameter groups remain intact")
            try require(document.photos[1].recipe["camera_filter"] == nil && document.photos[1].recipe["_temperature"] == nil && document.photos[1].recipe["_tint"] == nil, "source defaults remove old overrides and As Shot uses target camera")
            try require(document.photos[1].recipe["_lens"] == .bool(false) && document.photos[1].recipe["_raw"] == .bool(true), "lens calibration and decode metadata are not pasted")
            try require(document.photos[1].recipe["camera_tone_highlights"] == .double(-30) && document.photos[2].recipe["camera_tone_highlights"] == .double(-30), "prep clipboard carries the copy-time tone across targets")
            try require(document.photos[1].recipe["_placementHighlight"] == .double(2) && document.photos[1].recipe["scene_latitude_highlight_knee"] == nil, "scene placement copies intent rather than fitted curve")
            try require(document.photos[3].recipe == untouched.recipe && document.photos[0].recipe["exposure_compensation_ev"] == .double(3), "unselected source and photo remain unchanged")
            document.mark(first.id, rating: 5, flag: "pick")
            document.select(untouched.id)
            document.undo()
            try require(document.photos[1].recipe == first.recipe && document.photos[2].recipe == second.recipe, "one undo restores the entire batch after switching preview")
            try require(document.photos[1].rating == 5 && document.photos[1].flag == "pick", "undo preserves later ratings and flags")
            document.redo()
            try require(document.photos[1].recipe["camera_tone_highlights"] == .double(-30) && document.photos[2].recipe["camera_tone_highlights"] == .double(-30), "one redo reapplies the entire batch")
            try require(document.pasteSettings(to: [first.id, second.id, UUID()]) == 2,
                        "identical paste counts existing targets and ignores missing IDs")
            document.undo()
            try require(document.photos[1].recipe == first.recipe && document.photos[2].recipe == second.recipe, "repeating an identical paste adds no empty undo step")
            document.redo()
            document.restrictPhotoSelection(to: [second.id, untouched.id])
            try require(document.selectedPhotoIDs == [second.id], "filter changes remove hidden paste targets")
            document.selectAllPhotos([second.id, untouched.id, UUID()])
            try require(document.selectedPhotoIDs == [second.id, untouched.id], "select all uses supplied visible existing photos only")
            document.clearPhotoSelection()
            try require(document.pasteSettings() == 0, "empty multi-selection never falls back to current photo")
            document.endPhotoSelection()
            try require(!document.isSelectingPhotos && document.selectedPhotoIDs.isEmpty, "done exits and clears multi-selection")
            let clip = document.settingsClipboard
            document.copySettings(source, groups: [])
            try require(document.settingsClipboard?.summary == clip?.summary, "empty copy leaves confirmed clipboard untouched")
            let beforeCrop = document.photos[2]
            document.copySettings(source, groups: [.geometry])
            document.pasteSettings(to: [second.id])
            try require(document.photos[2].geometry != beforeCrop.geometry && document.photos[2].recipe == beforeCrop.recipe,
                        "geometry is opt-in and does not replace any current recipe field")
            document.undo()
            try require(document.photos[2].geometry == second.geometry, "geometry paste is undoable")
            var manual = source
            manual.name = "Manual WB"
            manual.recipe = ["_whiteBalancePreset": .string("custom"), "_temperature": .double(5100)]
            document.copySettings(manual, groups: [.camera]); document.pasteSettings(to: [first.id])
            try require(document.photos[1].recipe["_temperature"] == .double(5100) && document.photos[1].recipe["_tint"] == nil, "custom white balance copies only explicit axes")
            var matchedSource = source
            matchedSource.recipe[MobileCameraPrep.match] = .bool(true)
            matchedSource.recipe[MobileCameraPrep.baseline] = .double(1.25)
            matchedSource.recipe[MobileCameraPrep.exposure] = .double(0.5)
            matchedSource.recipe["camera_prep_detail"] = .double(20)
            matchedSource.recipe[MobileSimulationSize.key] = .double(2500)
            first.recipe[MobileSimulationSize.key] = .double(4200)
            let matchedClip = MobileSettingsClip(source: matchedSource, groups: [.camera, .film])
            let pending = matchedClip.applied(to: first)
            try require(MobileCameraPrep.enabled(pending.recipe) && pending.recipe[MobileCameraPrep.baseline] == nil
                        && pending.recipe[MobileCameraPrep.exposure] == .double(0.5), "paste transfers explicit exposure and leaves the target to fit")
            try require(pending.recipe["camera_prep_detail"] == .double(20)
                        && pending.recipe[MobileSimulationSize.key] == .double(4200), "prep controls transfer and simulation stays photo-local")
            var matchedTarget = pending
            matchedTarget.recipe[MobileCameraPrep.baseline] = .double(-1)
            matchedTarget.recipe[MobileCameraPrep.exposure] = .double(0.25)
            let pasted = matchedClip.applied(to: matchedTarget)
            let wire = try MobileProcessContract.wire(pasted.recipe, aspect: 1.5)
            try require(wire[MobileCameraPrep.exposure] == .double(-0.5)
                        && wire[MobileCameraPrep.baseline] == nil, "the target fit and offset reach the engine as one exposure")
            first.recipe[MobileSimulationSize.key] = nil
            let detailOnly = MobileSettingsClip(source: matchedSource, items: [.midtones]).applied(to: matchedTarget)
            try require(detailOnly.recipe["camera_prep_detail"] == .double(20)
                        && detailOnly.recipe[MobileCameraPrep.exposure] == matchedTarget.recipe[MobileCameraPrep.exposure]
                        && detailOnly.recipe[MobileCameraPrep.baseline] == matchedTarget.recipe[MobileCameraPrep.baseline],
                        "individual detail selection leaves manual exposure and fitted baseline alone")
            let matchOnly = MobileSettingsClip(source: matchedSource, items: [.matchCameraPreview]).applied(to: first)
            try require(MobileCameraPrep.enabled(matchOnly.recipe) && matchOnly.recipe[MobileCameraPrep.baseline] == nil
                        && matchOnly.recipe[MobileCameraPrep.exposure] == first.recipe[MobileCameraPrep.exposure],
                        "match switch transfers without changing manual exposure or copying the fit")
            let colourSource = MobilePhoto(name: "Colour Off", filename: "colour.tif",
                                          recipe: ["film_colour_active": .bool(false), "film_stock": .string("kodak_gold_200")])
            let colourOnly = MobileSettingsClip(source: colourSource, items: [.filmColour]).applied(to: second)
            try require(colourOnly.recipe["film_colour_active"] == .bool(false)
                        && colourOnly.recipe["film_stock"] == second.recipe["film_stock"]
                        && colourOnly.geometry == second.geometry, "film colour is independent of stock and framing")
            try require(!MobileClipboardItem.offered(for: second).contains(.whiteBalance)
                        && !MobileClipboardItem.offered(for: second).contains(.matchCameraPreview),
                        "flat sources do not show RAW-only choices")
            try require(MobileClipboardItem.edgeFormat.group == .filmEdge &&
                        MobileClipboardItem.wideLeak.group == .filmEdge && MobileClipboardItem.dateBack.group == .filmEdge,
                        "appearance owns format and full-frame leaks")
            var routeSource = source
            routeSource.recipe = ["digital_scan": .bool(true), "scan_warmth": .double(13), "scan_contrast": .double(8)]
            var routeTarget = first
            routeTarget.recipe = ["scan_warmth": .double(-6), "scan_contrast": .double(-3), "print_stock": .string("private-test-paper")]
            let offered = MobileClipboardItem.offered(for: routeSource)
            try require(offered.isSuperset(of: [.method, .scanWarmth, .scanContrast]) && offered.isDisjoint(with: [.paper, .paperGrade, .preflash]), "A digital negative offers only active scan controls")
            let pasteRoute = MobileSettingsClip(source: routeSource, items: [.method, .scanContrast]).applied(to: routeTarget)
            try require(pasteRoute.recipe["digital_scan"] == .bool(true) && pasteRoute.recipe["scan_contrast"] == .double(8) && pasteRoute.recipe["scan_warmth"] == .double(-6) && pasteRoute.recipe["print_stock"] == .string("private-test-paper"), "Pasting method/contrast must not copy warmth or paper")
            // Method alone must not import dormant paper or any of the five
            // scan sliders. Start with distinct non-defaults on both photos.
            routeSource.recipe["print_stock"] = .string("kodak_supra_endura")
            routeTarget.recipe["print_stock"] = .string("kodak_portra_endura")
            for (i, key) in DigitalScan.keys.enumerated() {
                routeSource.recipe[key] = .double(Double(i + 1) / 10)
                routeTarget.recipe[key] = .double(-Double(i + 1) / 10)
            }
            let methodOnly = MobileSettingsClip(source: routeSource, items: [.method]).applied(to: routeTarget)
            var expected = routeTarget.recipe
            expected["digital_scan"] = .bool(true)
            try require(methodOnly.recipe == expected, "Method alone changes only the target route, not its paper or scan settings")
            routeSource.recipe["film_stock"] = .string("ilford_hp5_plus_400")
            try require(MobileClipboardItem.offered(for: routeSource).isDisjoint(with: [.scanWarmth, .scanTint]), "No chromatic scan controls for B&W")
            routeSource.recipe = ["print_stock": .string("ilford_multigrade_iv_rc")]
            let gradeOptions = MobileClipboardItem.offered(for: routeSource)
            try require(gradeOptions.contains(.paperGrade) && gradeOptions.isDisjoint(with: [.yellow, .magenta]), "Paper grade and manual filtration must not be offered together")
            routeSource.recipe = ["film_stock": .string("kodak_ektachrome_100")]
            try require(MobileClipboardItem.offered(for: routeSource).isDisjoint(with: [.method, .paper, .scanWarmth]), "A forced reversal route is not an elective method")
            routeSource.recipe = ["digital_intermediate": .bool(true)]
            try require(MobileClipboardItem.offered(for: routeSource).isDisjoint(with: [.paper, .scannerStrength, .scanContrast]), "Cineon must not offer print/scan controls")
            var edgeSource = source
            edgeSource.recipe = ["overscan_active": .bool(true), "overscan_gate": .string("rounded"),
                                 "overscan_holes": .string("white"), "scanner_sharpening_amount": .double(0.7)]
            var edgeTarget = first
            edgeTarget.recipe = ["overscan_active": .bool(false), "overscan_gate": .string("square"),
                                 "overscan_holes": .string("black"), "_scannerStrength": .double(0.4)]
            let edgeOnly = MobileSettingsClip(source: edgeSource, items: [.filmEdge]).applied(to: edgeTarget)
            try require(edgeOnly.recipe["overscan_active"] == .bool(true)
                        && edgeOnly.recipe["overscan_gate"] == .string("square")
                        && edgeOnly.recipe["overscan_holes"] == .string("black"),
                        "edge visibility never copies gate or perforations")
            let strengthOnly = MobileSettingsClip(source: edgeSource, items: [.scannerStrength]).applied(to: edgeTarget)
            try require(strengthOnly.recipe["_scannerStrength"] == .double(1)
                        && !MobileProcessContract.scanSharpeningEnabled(strengthOnly.recipe),
                        "strength imports legacy value without enabling sharpen")
            let switchOnly = MobileSettingsClip(source: edgeSource, items: [.scannerSharpening]).applied(to: edgeTarget)
            try require(MobileProcessContract.scanSharpeningEnabled(switchOnly.recipe)
                        && switchOnly.recipe["_scannerStrength"] == .double(0.4),
                        "legacy sharpen enable never overwrites target strength")
            let allKeys = MobileClipboardItem.allCases.flatMap { Array($0.keys) }
            try require(Set(allKeys).count == allKeys.count, "clipboard parameter groups have unique ownership")
            let lockedRecipe = document.photos[1].recipe
            _ = document.beginPhotoImport(total: 1)
            document.beginPhotoSelection(first.id); document.copySettings(source); document.pasteSettings(to: [first.id]); document.undo()
            try require(document.photos[1].recipe == lockedRecipe && document.settingsClipboard?.sourceName == manual.name && !document.isSelectingPhotos, "import lock blocks copy selection paste and history mutations")
            document.finishPhotoImportWithoutFiles()
            document.undo() // undo last camera paste, revealing the preceding batch history
            document.remove(second.id)
            while document.canUndo { document.undo() }
            try require(!document.photos.contains { $0.id == second.id }, "history never resurrects a removed target")
            document.select(first.id)
            document.setValues(["basic_exposure_ev": .double(1.25), "basic_highlights": .double(-60),
                                "exposure_compensation_ev": .double(-0.5)])
            document.resetKeys(MobileProcessContract.basicToneKeys)
            try require(document.current?.recipe["basic_highlights"] == nil &&
                        document.current?.recipe["basic_exposure_ev"] == .double(1.25) &&
                        document.current?.recipe["exposure_compensation_ev"] == .double(-0.5), "tone reset leaves both exposure offsets intact")
            document.clearMeteringAndExposure()
            try require(document.current?.recipe["basic_exposure_ev"] == .double(0) &&
                        document.current?.recipe["exposure_compensation_ev"] == .double(0), "manual zero clears both offsets")
            let beforeDrag = document.current?.recipe
            let revisionBeforeDrag = document.libraryPhotosRevision
            document.beginParameterInteraction()
            document.set("exposure_compensation_ev", .double(0.33))
            document.set("exposure_compensation_ev", .double(0.66))
            try require(document.value("exposure_compensation_ev") == .double(0.66)
                        && document.libraryPhoto(withID: first.id)?.recipe == beforeDrag
                        && document.libraryPhotosRevision == revisionBeforeDrag,
                        "the editor sees the latest ruler value without publishing library changes per touch")
            document.setDiscrete("camera_filter", .string("w8"))
            document.undo()
            try require(document.current?.recipe["camera_filter"] == beforeDrag?["camera_filter"] && document.current?.recipe["exposure_compensation_ev"] == .double(0.66), "discrete edit after a ruler drag has its own undo step")
            document.undo()
            try require(document.current?.recipe == beforeDrag, "continuous ruler edits still undo as one transaction")
            document.redo()
            try require(document.current?.recipe["exposure_compensation_ev"] == .double(0.66), "continuous ruler edits still redo as one transaction")
            let revisionBeforeReturn = document.libraryPhotosRevision
            document.beginParameterInteraction()
            document.set("exposure_compensation_ev", .double(0.33))
            document.set("exposure_compensation_ev", .double(0.66))
            document.endParameterInteraction()
            try require(document.libraryPhotosRevision == revisionBeforeReturn && document.canRedo,
                        "returning to the starting value leaves the library and redo stack untouched")
            document.beginParameterInteraction()
            document.set("exposure_compensation_ev", .double(0.5))
            document.mark(first.id, rating: 3)
            let revisionAfterMark = document.libraryPhotosRevision
            document.endParameterInteraction()
            try require(document.libraryPhotosRevision == revisionAfterMark + 1
                        && document.libraryPhoto(withID: first.id)?.recipe["exposure_compensation_ev"] == .double(0.5)
                        && document.current?.rating == 3, "release commits once and preserves a concurrent rating")
#if SILVERPHASE_FILM_DAMAGE_LAB
            checks.append(contentsOf: try damageClipboardRegression())
#endif
            let result: [String: Any] = ["passed": true, "checks": checks]
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "checks": checks, "error": error.localizedDescription], options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
        }
    }

#if SILVERPHASE_FILM_DAMAGE_LAB
    @MainActor private static func damageClipboardRegression() throws -> [String] {
        let directory = URL.temporaryDirectory.appendingPathComponent("Damage-Clipboard-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = MobileDocument(directory: directory)
        document.active = false
        typealias Damage = MobileFilmDamageRecipe
        let source = MobilePhoto(name: "Damage source", filename: "source.tif", recipe: [
            Damage.dust: .bool(true), Damage.cleanliness: .string("moreTraces"),
            Damage.scratches: .bool(true), Damage.transport: .string("vertical"),
            Damage.seed: .double(333), Damage.atlasVersion: .string(FilmDamageAtlasVersion.screened.rawValue),
        ])
        let first = MobilePhoto(name: "First", filename: "first.tif", recipe: [
            Damage.dust: .bool(true), Damage.cleanliness: .string("clean"),
            Damage.scratches: .bool(false), Damage.transport: .string("horizontal"),
            Damage.seed: .double(111), Damage.atlasVersion: .string(FilmDamageAtlasVersion.screened.rawValue),
        ])
        let second = MobilePhoto(name: "Second", filename: "second.tif", recipe: [
            Damage.seed: .double(222),
        ])
        let third = MobilePhoto(name: "Not selected", filename: "third.tif", recipe: [
            Damage.dust: .bool(true), Damage.seed: .double(444),
        ])
        document.photos = [source, first, second, third]
        document.selection = first.id
        var checks: [String] = []
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw MobileFailure.message(message) }
            checks.append(message)
        }
        let selected = Set(MobileClipboardGroup.filmDamage.items)
        let request = MobileSettingsCopyRequest(source: source, items: selected)
        try require(selected == [.damageDust, .damageCleanliness, .damageScratches, .damageAdvance]
            && selected.isSubset(of: request.offered)
            && !MobileClipboardGroup.filmDamage.keys.contains(Damage.seed)
            && !MobileClipboardGroup.filmDamage.keys.contains(Damage.atlasVersion),
            "film damage offers four editor controls, not seed or atlas")
        let scanAndDamage = MobileSettingsClip(source: source, items: Set(MobileClipboardGroup.filmEdge.pickerItems))
        try require(scanAndDamage.summary == MobileClipboardGroup.filmEdge.title,
            "clipboard notifications summarize Appearance and its damage children as one group")
        document.copySettings(request, items: selected)
        document.beginPhotoSelection(first.id)
        document.togglePhotoSelection(second.id)
        try require(document.pasteSettings() == 2, "film damage uses the actual multi-photo paste action")
        let one = Damage.settings(document.photos[1].recipe)
        let two = Damage.settings(document.photos[2].recipe)
        try require([one, two].allSatisfy {
            $0.dust && $0.scratches && $0.scanCleanliness == .moreTraces && $0.direction == 2
                && $0.effectiveAtlasVersion == .unified && ![0, 111, 222, 333].contains($0.seed)
        } && one.seed != two.seed, "active paste copies only intent to the current atlas with unique target seeds")
        try require(document.photos[0].recipe == source.recipe && document.photos[3].recipe == third.recipe,
            "batch paste preserves source and unselected photos")
        let saved = try MobileLibraryStore(directory: directory).load()
        let after = document.photos.map(\.recipe)
        try require(saved.photos.map(\.recipe) == after, "the new patterns persist in each photo recipe")
        document.undo()
        try require(document.photos[1].recipe == first.recipe && document.photos[2].recipe == second.recipe,
            "undo restores the prior seed, atlas and options for the whole paste")
        document.redo()
        try require(document.photos.map(\.recipe) == after, "redo restores exactly the newly assigned patterns")
        let beforeRepaste = Damage.settings(document.photos[1].recipe).seed
        document.endPhotoSelection()
        document.pasteSettings()
        try require(Damage.settings(document.photos[1].recipe).seed != beforeRepaste
            && document.photos[2].recipe == after[2], "single active repaste assigns a fresh pattern only to the target")
        document.undo()
        document.undo()

        document.copySettings(request, items: [.damageCleanliness])
        document.pasteSettings(to: [first.id])
        let cleaned = Damage.settings(document.photos[1].recipe)
        try require(cleaned.scanCleanliness == .moreTraces && cleaned.seed != 111
            && !cleaned.scratches && cleaned.direction == 1, "individual active cleanliness does not transfer scratch settings")
        document.undo()

        document.copySettings(request, items: [.damageAdvance])
        document.pasteSettings(to: [first.id])
        let dormant = Damage.settings(document.photos[1].recipe)
        try require(dormant.direction == 2 && !dormant.scratches && dormant.seed == 111
            && dormant.effectiveAtlasVersion == .screened, "copying a dormant option does not regenerate the active effect")
        document.undo()

        let off = MobileSettingsCopyRequest(
            source: MobilePhoto(name: "Default", filename: "default.tif"), items: [.damageDust])
        document.copySettings(off, items: [.damageDust])
        document.pasteSettings(to: [first.id])
        let turnedOff = Damage.settings(document.photos[1].recipe)
        try require(!turnedOff.dust && turnedOff.seed == 111 && turnedOff.scanCleanliness == .clean
            && turnedOff.effectiveAtlasVersion == .screened, "copying an off switch preserves target setup and previous seed")
        document.undo()

        document.copySettings(source, groups: [.output])
        document.pasteSettings(to: [first.id, third.id])
        try require(document.photos[1].recipe == first.recipe && document.photos[3].recipe == third.recipe,
            "copying other output settings keeps checked and legacy film damage layouts unchanged")
        return checks
    }
#endif

    @MainActor static func prepareCompactPhoneUI(_ document: MobileDocument) {
        document.setActive(false, background: false)
        let input = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 192, y: 288),
            "inputColor0": CIColor(red: 0.12, green: 0.22, blue: 0.30),
            "inputColor1": CIColor(red: 0.80, green: 0.65, blue: 0.40)
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 192, height: 288))
        guard let image = CIContext().createCGImage(input, from: input.extent) else { return }
        var photo = MobilePhoto(name: "Compact layout fixture", filename: "compact-layout-fixture.tif")
        photo.sourceMegapixels = 0.055296; photo.sourceAspect = 2.0 / 3
        if ProcessInfo.processInfo.arguments.contains("--show-grading") {
            photo.recipe["hsl_red_hue"] = .double(18)
            document.resolved = MobileProcessContract.defaults
        }
        document.photos = [photo]; document.selection = photo.id
        document.image = image; document.original = image
        document.canvasState.reset()
    }

    @MainActor static func prepareIPadChromeUI(_ document: MobileDocument) {
        document.active = false
#if SILVERPHASE_FILM_DAMAGE_LAB
        let damageInspector = ProcessInfo.processInfo.arguments.contains("--film-damage-inspector-ui")
#else
        let damageInspector = false
#endif
        let color = CIImage(color: damageInspector
            ? CIColor(red: 0.25, green: 0.25, blue: 0.25)
            : CIColor(red: 1, green: 0.25, blue: 0.05)).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128))
        guard let image = CIContext().createCGImage(color, from: color.extent) else { return }
        var photo = MobilePhoto(name: damageInspector ? "Film damage inspector fixture" : "Chrome boundary fixture",
                                filename: "chrome-fixture.tif")
        photo.sourceMegapixels = 0.016384; photo.sourceAspect = 1
        if ProcessInfo.processInfo.arguments.contains("--parameter-label-regression") {
            document.resolved = MobileProcessContract.defaults
        }
        document.photos = [photo]; document.selection = photo.id
        document.image = image; document.original = image
        document.canvasState.scale = 12
    }

    @MainActor static func prepareClipboardUI(_ document: MobileDocument) {
        document.active = false
        let sourceName = ProcessInfo.processInfo.arguments.contains("--clipboard-long-filename")
            ? "DSC09285_very_long_camera_original_filename_2026-11-30.DNG" : "来源"
        document.photos = [sourceName, "目标 A", "目标 B"].enumerated().map { index, name in
            var photo = MobilePhoto(name: name, filename: "clipboard-ui-\(index).tif")
            photo.recipe["exposure_compensation_ev"] = .double(index == 0 ? 1 : -Double(index))
            return photo
        }
        document.selection = document.photos.first?.id
    }

    @MainActor private static func checkOriginalExport() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = MobileDocument(directory: root)
        var raw = MobilePhoto(name: "DSC001.ARW", filename: "a.arw")
        raw.recipe["exposure_compensation_ev"] = .double(2)
        let duplicate = MobilePhoto(name: "dsc001.arw", filename: "b.arw")
        let flat = MobilePhoto(name: "../image.HEIC", filename: "c.heic")
        let missing = MobilePhoto(name: "missing.jpg", filename: "missing.jpg")
        document.photos = [raw, duplicate, flat, missing]
        // Deliberately undecodable bytes catch any path through the renderer.
        for (index, photo) in [raw, duplicate, flat].enumerated() {
            try Data([0, UInt8(index), 255]).write(to: document.url(for: photo))
        }
        guard let batch = try await document.prepareOriginalExport(ids: [raw.id, duplicate.id, flat.id]),
              batch.urls.map(\.lastPathComponent) == ["DSC001.ARW", "dsc001-2.arw", "image.HEIC"],
              document.exported == nil, !document.isInteractionLocked else {
            throw MobileFailure.message("原始文件导出命名或状态错误")
        }
        for (index, file) in batch.urls.enumerated() {
            guard file.deletingLastPathComponent() == batch.urls[0].deletingLastPathComponent(),
                  try Data(contentsOf: file) == Data([0, UInt8(index), 255]) else {
                throw MobileFailure.message("原始文件副本内容不一致")
            }
        }
        do {
            _ = try await document.prepareOriginalExport(ids: [raw.id, missing.id])
            throw MobileFailure.message("原始文件缺失时不应分享部分结果")
        } catch is CocoaError {}
        guard !document.isInteractionLocked, try Data(contentsOf: document.url(for: raw)) == Data([0, 0, 255]) else {
            throw MobileFailure.message("导出失败后状态或原件异常")
        }
    }

    @MainActor static func run() async throws -> URL {
        try await checkOriginalExport()
        let saved = MobilePreferences.Values()
        let bytes = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(MobilePreferences.Values.self, from: bytes)
        var enabled = saved
        enabled.rawDecodeSharpening = true
        enabled.rawDecodeLocalContrast = true
        let restoredEnabled = try JSONDecoder().decode(MobilePreferences.Values.self, from: JSONEncoder().encode(enabled))
        let id = UUID()
        let raw = MobilePhoto(id: id, name: "test.dng", filename: "test.dng")
        let flat = MobilePhoto(id: id, name: "test.jpg", filename: "test.jpg")
        func key(_ photo: MobilePhoto, _ enabled: Bool, _ contrast: Bool = false, _ version: String = "8") -> URL {
            MobileLibraryPreview.url(photo: photo, cropRemapsEffects: false, diBlueCompensation: false,
                                     rawDecodeSharpening: enabled, rawDecodeLocalContrast: contrast, decoderVersion: version)
        }
        guard !restored.rawDecodeSharpening, restoredEnabled.rawDecodeSharpening,
              !restored.rawDecodeLocalContrast, restoredEnabled.rawDecodeLocalContrast,
              Set([key(raw, false), key(raw, true), key(raw, false, true), key(raw, true, true)]).count == 4,
              Set(["8", "9", "9DNG"].map { key(raw, false, false, $0) }).count == 3,
              key(flat, false) == key(flat, true, true, "9"),
              key(flat, false) == key(flat, true), key(flat, false) == key(flat, false, true) else {
            throw MobileFailure.message("RAW preferences or preview cache identity drifted")
        }

        let previousIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdle }
        let directory = URL.documentsDirectory
        let cineStillOnly = ProcessInfo.processInfo.arguments.contains("--cinestill-regression")
        let gradingOnly = ProcessInfo.processInfo.arguments.contains("--grading-regression")
        let prepOnly = ProcessInfo.processInfo.arguments.contains("--camera-prep-regression")
        let reportURL = directory.appendingPathComponent(gradingOnly ? "grading-report.json" : cineStillOnly ? "cinestill-report.json" : prepOnly ? "camera-prep-report.json" : "smoke-report.json")
        try? FileManager.default.removeItem(at: reportURL)
        var checks: [String] = []
        do {
            func require(_ condition: Bool, _ message: String) throws {
                guard condition else { throw MobileFailure.message(message) }
            }
            let panLimits = MobilePhotoPan.limits(image: CGSize(width: 160, height: 120),
                                                 viewport: CGSize(width: 200, height: 150), scale: 2)
            try require(panLimits == CGSize(width: 60, height: 45)
                        && MobilePhotoPan.limits(image: CGSize(width: 210, height: 150),
                                                 viewport: CGSize(width: 200, height: 150), scale: 1) == .zero,
                        "Editor pan clamps each oversized axis and does not move the fitted Duo crop")
            let coast = MobilePhotoPan.Coast(start: .zero, velocity: CGSize(width: 1000, height: -100),
                                             limits: panLimits, rate: MobilePhotoPan.decelerationRate.rawValue)
            let firstFrame = coast.sample(1 / 120)
            let laterFrame = coast.sample(1 / 60)
            let stopFrame = coast.sample(10)
            try require(!firstFrame.finished && firstFrame.offset.width > 0
                        && laterFrame.offset.width > firstFrame.offset.width
                        && stopFrame.finished && stopFrame.offset == CGSize(width: 60, height: -45),
                        "Editor pan coasts from release velocity and settles at the image bounds")
            let singleAxis = MobilePhotoPan.Coast(start: .zero, velocity: CGSize(width: 0, height: 55),
                                                   limits: CGSize(width: 0, height: 200),
                                                   rate: MobilePhotoPan.decelerationRate.rawValue)
            try require(singleAxis.sample(0).offset == .zero && singleAxis.sample(10).finished
                        && (25...30).contains(singleAxis.sample(10).offset.height),
                        "An unclamped coast settles without a fixed-duration jump")
            try require(MobilePhotoPan.Coast(start: .zero, velocity: .zero, limits: panLimits,
                                             rate: MobilePhotoPan.decelerationRate.rawValue).sample(0).finished,
                        "A drag that stops before release does not start momentum")
            checks.append("shared-editor-pan-bounds-and-coast")
            let dragOrigin = CGSize(width: 20, height: -10)
            let dragEnd = MobilePhotoPan.dragOffset(origin: dragOrigin, translation: CGSize(width: 100, height: 25), limits: panLimits)
            let lastDragFrame = MobilePhotoPan.dragOffset(origin: dragOrigin, translation: CGSize(width: 100, height: 25), limits: panLimits)
            try require(dragEnd == lastDragFrame && dragEnd == CGSize(width: 60, height: 15),
                        "Drag release and last live frame share the exact same clamped transform")
            let reference = CGSize(width: 300, height: 400)
            try require(MobilePhotoFit.comparisonPlane(original: CGSize(width: 3024, height: 4032), in: reference) == reference
                        && MobilePhotoFit.comparisonPlane(original: CGSize(width: 400, height: 200), in: reference) == CGSize(width: 300, height: 150),
                        "Original comparison preserves the editor transform and does not stretch a different crop")
            let transitionTile = CGRect(x: 0, y: 0, width: 0.75, height: 1)
            let covered = MobileViewport(rect: CGRect(x: 0.49, y: 0, width: 0.25, height: 1),
                zoom: 2, pixelLongEdge: 2400, previewLongEdge: 1200)
            var uncovered = covered
            uncovered.rect.origin.x = 0.51
            try require(covered.isCovered(by: transitionTile) && !uncovered.isCovered(by: transitionTile),
                        "Editor chooses one whole raster and never displays a partial tile")
            checks.append("editor-stable-drag-compare-and-overscan-handoff")

            let pickerSize = CGSize(width: 350, height: 56)
            let processPicker = ProcessSegmentsHost(size: pickerSize, vertical: false)
            var previousLabelPixels: Data?
            // Assert the current Capture-stage copy explicitly, independently of the localized implementation.
            for (language, expectedTitle) in [(MobileLanguage.simplifiedChinese, "拍摄"),
                                               (.english, "Capture"), (.traditionalChinese, "拍攝")] {
                processPicker.configure(size: pickerSize, vertical: false, stage: .camera, enabled: true, language: language)
                let label = processPicker.control.imageForSegment(at: 0)
                try require(label?.accessibilityLabel == expectedTitle, "Process picker retained an old accessibility label")
                let pixels = label?.pngData()
                try require(pixels != nil && pixels != previousLabelPixels, "Process picker retained old title pixels")
                previousLabelPixels = pixels
            }
            checks.append("native process picker refreshes title pixels and accessibility labels across all three languages")
            try MobileGeometryChecks.run()
            checks.append("desktop crop mapping: 16 turn/flip combinations, off-centre crop, straighten, ratio lock and drag bounds")
            let source = directory.appendingPathComponent("Synthetic.tif")
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let image = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 192, y: 128),
                "inputColor0": CIColor(red: 0.06, green: 0.15, blue: 0.4),
                "inputColor1": CIColor(red: 0.8, green: 0.5, blue: 0.2)
            ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 192, height: 128))
            try CIContext().writeTIFFRepresentation(of: image, to: source, format: .RGBA16, colorSpace: space)
            let base: [String: WireValue] = ["auto_exposure": .bool(false), "grain_active": .bool(false), "glare_active": .bool(false)]
            let engine = MobileEngine()
            let first = try await engine.render(url: source, recipe: base)
            try require(first.image.width == 192 && first.image.height == 128, "输入尺寸未保留")
            try require(first.image.colorSpace?.name == CGColorSpace.rommrgb, "预览未标记 ProPhoto")
            checks.append("encoded TIFF input and tagged ProPhoto preview")
            if gradingOnly || (!prepOnly && !cineStillOnly) {
                try await checkGrading(source: source, base: base)
                checks.append("ProPhoto live/committed HSL, bypass, tint reset scope and undo, vibrance/saturation, full-resolution strip consistency")
                if gradingOnly {
                    try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks])
                        .write(to: reportURL, options: .atomic)
                    return source
                }
            }
            let prepChecks = try await checkCameraPrep(source: source, base: base, original: first.image)
            checks += prepChecks
            if prepOnly {
                try JSONSerialization.data(withJSONObject: ["passed": true, "checks": prepChecks], options: [.prettyPrinted, .sortedKeys])
                    .write(to: reportURL, options: .atomic)
                return source
            }
            guard let cineStill = StockCatalog.shared.stock("cinestill_800t") else {
                throw MobileFailure.message("800T 未进入共享目录")
            }
            try require(cineStill.speedLabel == "ISO 800" && cineStill.isFilm && !cineStill.isCine,
                        "800T 的感光度或材料分类错误")
            let publicStocks = StockCatalog.shared.stocks.filter { !$0.isLocalExperimental }
            try require(publicStocks.count == 91 && publicStocks.filter { $0.isFilm && $0.isNegs }.count == 23 &&
                        StockCatalog.shared.papers.filter { MobileMaterialFilter.experimental.includes($0, favorites: [], recent: []) }.count == 5, "公开材料目录缺少条目")
            var stockCovers = Set<URL>()
            for stock in publicStocks {
                if stock.isNegs {
                    try require(stock.sourceBadgeTitle == "Negs" && stock.isExperimental &&
                                (stock.isFilm
                                    ? stock.speedUnit == (stock.isCine ? "EI" : "ISO") && stock.speedSource != nil
                                    : stock.isPrintFilm && stock.isCine && stock.speedLabel == nil && stock.targetPrint == nil), stock.id)
                }
                guard let cover = stock.packagingArtworkURL,
                      let image = CGImageSourceCreateWithURL(cover as CFURL, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      width == 1440, height == 810, width * 9 == height * 16
                else { throw MobileFailure.message("材料封面未打包或尺寸不是 16:9：\(stock.id)") }
                stockCovers.insert(cover)
            }
            try require(stockCovers.count == 85, "材料封面的公共别名不正确")
            checks.append("91 stocks resolve to 85 exact 16:9 covers, including 23 Negs camera films and 5 cine prints")
            var cineRecipe = base
            cineRecipe["film_stock"] = .string("cinestill_800t")
            let cine = try await engine.render(url: source, recipe: cineRecipe)
            try require(cine.resolved["film_stock"]?.stringValue == "cinestill_800t" && cine.resolved["halation_headroom_ev"]?.doubleValue == 4,
                        "800T 默认高光余量没有到达引擎")
            cineRecipe["halation_headroom_ev"] = .double(0)
            cineRecipe["antihalation_mode"] = .string("strong")
            let cineOverride = try await engine.render(url: source, recipe: cineRecipe)
            let freshCineEngine = MobileEngine()
            let freshCine = try await freshCineEngine.render(url: source, recipe: cineRecipe)
            try require(cineOverride.image.dataProvider!.data! as Data == freshCine.image.dataProvider!.data! as Data,
                        "800T 晕光覆盖复用了错误的引擎状态")
            await freshCineEngine.close()
            _ = try await engine.render(url: source, recipe: base)
            checks.append("CineStill 800T shared catalogue, ISO, cover, default headroom and warm/fresh preset agreement")
            if cineStillOnly {
                await engine.close()
                try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks], options: [.prettyPrinted, .sortedKeys]).write(to: reportURL)
                return source
            }
            var printOutputs = Set<Data>()
            for stock in StockCatalog.shared.papers.filter(\.isNegs) {
                var recipe = base
                recipe["film_stock"] = .string("kodak_vision3_250d")
                recipe["print_stock"] = .string(stock.id)
                recipe["extended_dynamic_range"] = .bool(true)
                recipe["halation_active"] = .bool(false)
                let result = try await engine.render(url: source, recipe: recipe)
                try require(result.resolved["print_stock"]?.stringValue == stock.id &&
                            result.resolved["extended_dynamic_range"]?.boolValue == false, stock.id)
                printOutputs.insert(result.image.dataProvider!.data! as Data)
            }
            try require(printOutputs.count == 5, "电影印片输出重复")
            checks.append("Five distinct Negs optical prints without uncalibrated highlight expansion")
            var menuRecipe = base
            menuRecipe["halation_amount"] = .double(4)
            menuRecipe["antihalation_mode"] = .string("profile")
            var previousMenu = try await engine.render(url: source, recipe: menuRecipe)
            for mode in ["none", "weak", "strong", "none", "profile"] {
                menuRecipe["antihalation_mode"] = .string(mode)
                let warm = try await engine.render(url: source, recipe: menuRecipe)
                let fresh = MobileEngine()
                let reference = try await fresh.render(url: source, recipe: menuRecipe)
                try require(warm.resolved["antihalation_mode"]?.stringValue == mode && warm.resolved["halation_amount"]?.doubleValue == 4,
                            "晕光菜单未提交完整最新设置")
                try require(warm.image.dataProvider!.data! as Data == reference.image.dataProvider!.data! as Data,
                            "晕光模式切换后复用了错误的引擎状态")
                try require(warm.image.dataProvider!.data! as Data != previousMenu.image.dataProvider!.data! as Data,
                            "晕光4.0切换模式没有改变图像：" + mode)
                previousMenu = warm
                await fresh.close()
            }
            _ = try await engine.render(url: source, recipe: base)
            checks.append("halation 4.0 profile/high/medium/low transitions refresh pixels and match fresh rendering")
            var familyRecipe = base
            for patch: [String: WireValue] in [
                ["camera_diffusion_active": .bool(true), "camera_diffusion_family": .string("black_pro_mist"), "camera_diffusion_strength": .double(1)],
                ["camera_diffusion_family": .string("glimmerglass")],
                ["camera_diffusion_active": .bool(false)],
                ["enlarger_diffusion_active": .bool(true), "enlarger_diffusion_family": .string("cinebloom"), "enlarger_diffusion_strength": .double(1)],
                ["enlarger_diffusion_family": .string("pro_mist")],
                ["enlarger_diffusion_active": .bool(false)],
                ["camera_filter": .string("w25")], ["camera_filter": .string("")]
            ] {
                familyRecipe.merge(patch) { _, new in new }
                let warm = try await engine.render(url: source, recipe: familyRecipe)
                let fresh = MobileEngine()
                let reference = try await fresh.render(url: source, recipe: familyRecipe)
                try require(warm.image.dataProvider!.data! as Data == reference.image.dataProvider!.data! as Data, "柔化/滤镜菜单增量更新与新建渲染不一致")
                await fresh.close()
            }
            _ = try await engine.render(url: source, recipe: base)
            checks.append("camera/enlarger diffusion families, enable/disable and spectral filter menus match fresh rendering")
            let expectedPrint = first.image
            let beforeDetail = MobileEngine()
            let beforeReference = first.original
            let beforeTile = try await beforeDetail.originalDetail(url: source, recipe: base, geometry: MobileGeometry(),
                viewport: CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.4), pixelLongEdge: 192)
            let beforeSize = beforeTile.nativeSize ?? .zero
            let beforeRect = CGRect(x: (beforeTile.rect.minX * beforeSize.width).rounded(), y: (beforeTile.rect.minY * beforeSize.height).rounded(),
                width: CGFloat(beforeTile.image.width), height: CGFloat(beforeTile.image.height))
            let beforeExpected = try MobileDetailRenderer.copy(beforeReference, rect: beforeRect)
            try require(beforeSize == CGSize(width: 192, height: 128) && beforeTile.image.dataProvider!.data! as Data == beforeExpected.dataProvider!.data! as Data,
                        "原图细节坐标/色彩与正常原图不一致")
            await beforeDetail.close()
            checks.append("native original viewport pixels match full camera-rendered before image, including top-left coordinates and tagged working-space output")
            let expectedPrintBytes = expectedPrint.dataProvider!.data! as Data
            for scanStyle in [false, true] {
                let assets = try await engine.developmentAssets(print: first.image, geometry: MobileGeometry(), framed: false, scanStyle: scanStyle)
                let negative = try assets.auditFrame(0), middle = try assets.auditFrame(0.45), finished = try assets.auditFrame(1)
                try require(finished == expectedPrintBytes, "显影动画末帧与正常工作空间输出不一致")
                try require(negative != finished && middle != negative && middle != finished, "胶片/相纸显影动画未使用真实中间画面")
                try require(assets.duration == (scanStyle ? 0.35 : 2.2), "桌面显影动画节奏不一致")
            }
            let afterScan = try await engine.render(url: source, recipe: base)
            try require(afterScan.image.dataProvider!.data! as Data == first.image.dataProvider!.data! as Data, "胶片扫描动画改变了当前印相配方/输出")
            checks.append("desktop developPaper shader, paper/scan timing, exact ProPhoto endpoint and unchanged engine recipe")
            let tile = try MobileDetailRenderer.copy(first.image, rect: CGRect(x: 20, y: 15, width: 80, height: 60))
            let originalPixels = first.image.dataProvider!.data! as Data
            let tilePixels = tile.dataProvider!.data! as Data
            for row in 0..<60 {
                let start = (row + 15) * first.image.bytesPerRow + 20 * 8
                try require(tilePixels[(row * 80 * 8)..<((row + 1) * 80 * 8)] == originalPixels[start..<(start + 80 * 8)], "细节块坐标/像素发生变化")
            }
            try require(!MobileViewport(rect: .zero, zoom: 8, pixelLongEdge: 12000, previewLongEdge: 3840).needsDetail &&
                MobilePreviewPolicy.nextInteractionEdge(1600, seconds: 0.3) < 1600 &&
                MobilePreviewPolicy.nextInteractionEdge(800, seconds: 0.3) == 800, "动态预览策略或空视口错误")
            try require(MobilePreviewPolicy.fitEdge(pixels: 1800) == 1920 &&
                abs(MobilePreviewPolicy.nativeZoom(nativeLongEdge: 9504, fitLongEdgePoints: 600, displayScale: 3) * 1800 - 9504) < 1e-8 &&
                MobilePreviewPolicy.nativeZoom(nativeLongEdge: 600, fitLongEdgePoints: 400, displayScale: 3) == 0.5,
                "自动适屏/1:1未按实际屏幕像素计算")
            checks.append("viewport detail tiles preserve exact pixels and adaptive interaction policy respects bounds")

            let fullCanvas = CGRect(x: 0, y: 0, width: 1_000, height: 700)
            let inspectorFit = CGRect(x: 0, y: 50, width: 650, height: 550)
            let zoomedPhoto = CGRect(x: -200, y: -300, width: 1_400, height: 1_400)
            let clipped = MobileViewport.visibleRect(displayed: zoomedPhoto, clip: fullCanvas)
            let previous = MobileViewport.visibleRect(displayed: zoomedPhoto, clip: inspectorFit)
            let demand = MobileViewport(rect: clipped, zoom: 4, pixelLongEdge: 6_336, previewLongEdge: 1_600)
            let formerTile = previous.insetBy(dx: -previous.width * 0.15, dy: -previous.height * 0.15)
            try require(clipped.contains(previous) && clipped.width > previous.width && clipped.height > previous.height
                        && !demand.isCovered(by: formerTile) && demand.isCovered(by: clipped),
                        "detail covers the full bleed under the inspector; a stale fit-only tile cannot create a seam")
            let padded = clipped.insetBy(dx: -clipped.width * 0.15, dy: -clipped.height * 0.15)
            var panned = demand
            panned.rect = MobileViewport.visibleRect(displayed: zoomedPhoto.offsetBy(dx: -20, dy: 0), clip: fullCanvas)
            try require(panned.isCovered(by: padded), "short pans retain the native tile inside its overscan")
            panned.rect = MobileViewport.visibleRect(displayed: zoomedPhoto.offsetBy(dx: -250, dy: 0), clip: fullCanvas)
            try require(!panned.isCovered(by: padded), "long pans fall back to an entire fit image instead of showing both tiers")
            let noPhoto = MobileViewport.visibleRect(displayed: zoomedPhoto.offsetBy(dx: -2_000, dy: 0), clip: fullCanvas)
            try require(noPhoto == .zero, "no full-resolution tile is requested for an off-canvas image")
            let stripedEngine = MobileEngine()
            for grain in [false, true] {
                var settings = base; settings["grain_active"] = .bool(grain)
                let plain = try await engine.render(url: source, recipe: settings)
                settings["striped"] = .bool(true)
                settings["strip_rows"] = .double(7) // non-dividing strips, not the whole-plane default
                let striped = try await stripedEngine.render(url: source, recipe: settings)
                try require(plain.image.dataProvider!.data! as Data == striped.image.dataProvider!.data! as Data, "条带渲染改变了像素")
            }
            await stripedEngine.close()
            _ = try await engine.render(url: source, recipe: base)
            checks.append("striped and whole-frame output are bit-identical with and without grain")
            for grain in [false, true] {
                let referenceEngine = MobileEngine(), exportEngine = MobileEngine()
                var settings = base; settings["grain_active"] = .bool(grain)
                let reference = try await referenceEngine.render(url: source, recipe: settings)
                settings["_exporting"] = .bool(true); settings["_keepExportSession"] = .bool(true)
                let exported = try await exportEngine.render(url: source, recipe: settings)
                try require(reference.image.dataProvider!.data! as Data == exported.image.dataProvider!.data! as Data, "跳过导出分析改变了图像像素")
                await referenceEngine.close(); await exportEngine.close()
            }
            checks.append("export without unused latitude analysis preserves every pixel, grain on and off")
            try require(first.resolved["print_stock"]?.stringValue == "kodak_supra_endura" && first.resolved["extended_dynamic_range"]?.boolValue == true, "新照片未使用桌面默认相纸/高光扩展")
            try require(abs((first.resolved["m_filter_neutral"]?.doubleValue ?? 0) - 50.73008094647558) < 1e-6, "彩色相纸校准表未保留")
            let canvas = first.image
            try require(canvas.colorSpace?.name == CGColorSpace.rommrgb, "引擎工作图像未标记 ProPhoto")
            let bw = try MobileProcessContract.wire(["film_stock": .string("kodak_tri_x_400")], aspect: 1.5)
            try require(bw["grain_amount"]?.doubleValue == 1.7 && bw["grain_sublayers_active"]?.boolValue == false, "黑白胶片默认颗粒倍率/分层与桌面不符")
            var stable = base; stable["exposure_compensation_ev"] = .double(0)
            let grainReference = try await engine.render(url: source, recipe: stable)
            var printOnly = stable; printOnly["print_exposure"] = .double(0.8)
            let reprinted = try await engine.render(url: source, recipe: printOnly)
            try require(reprinted.negativeWasCached, "印相编辑未复用负片")
            printOnly["print_exposure"] = .double(1)
            let restoredPrint = try await engine.render(url: source, recipe: printOnly)
            let referenceBytes = grainReference.image.dataProvider!.data! as Data
            let restoredBytes = restoredPrint.image.dataProvider!.data! as Data
            try require(restoredPrint.negativeWasCached && referenceBytes == restoredBytes, "印相来回调整改变了同一负片")
            checks.append("desktop defaults, full calibration database, tagged working space, B&W grain defaults and cached-negative reprint")
            try require(!(first.latitude?.bins.isEmpty ?? true), "场景宽容度与直方图未接入")
            var controls = base
            controls["camera_diffusion_active"] = .bool(true)
            controls["camera_diffusion_family"] = .string("glimmerglass")
            controls["camera_diffusion_strength"] = .double(0.5)
            controls["enlarger_diffusion_active"] = .bool(true)
            controls["enlarger_diffusion_family"] = .string("cinebloom")
            controls["grain_sublayers_active"] = .bool(true)
            controls["extended_dynamic_range"] = .bool(true)
            controls["_placementHighlight"] = .double(0)
            controls["_placementShadow"] = .double(0)
            let connected = try await engine.render(url: source, recipe: controls)
            try require(connected.resolved["camera_diffusion_family"]?.stringValue == "glimmerglass" && connected.resolved["enlarger_diffusion_active"]?.boolValue == true, "新工艺控件未到达引擎")
            checks.append("scene latitude histogram, capture/enlarger diffusion and client-only recipe fields")
            var edgeRecipe = base
            edgeRecipe["overscan_active"] = .bool(true)
            edgeRecipe["overscan_format"] = .string("120_6x6")
            edgeRecipe["overscan_mode"] = .string("strip")
            edgeRecipe["overscan_fog"] = .double(1)
            let edgeResult = try await engine.render(url: source, recipe: edgeRecipe)
            var bandedEdgeRecipe = edgeRecipe
            bandedEdgeRecipe["_exporting"] = .bool(true)
            let bandedEdge = try await engine.render(url: source, recipe: bandedEdgeRecipe)
            try require(edgeResult.image.width == bandedEdge.image.width && edgeResult.image.height == bandedEdge.image.height &&
                        edgeResult.image.dataProvider!.data! as Data == bandedEdge.image.dataProvider!.data! as Data,
                        "片边分条处理改变了画布尺寸/像素")
            checks.append("overscan expanded canvas survives the mobile export/detail striped path without changing pixels")
            try require(edgeResult.original.width == edgeResult.original.height, "片边开启后没有按 6×6 片门准备输入")
            try require(edgeResult.image.width != edgeResult.original.width || edgeResult.image.height != edgeResult.original.height, "片边没有扩大实际渲染画布")
            let cropSource = try await engine.cropCanvasImage(url: source, recipe: edgeRecipe, megapixels: 2)
            try require(cropSource.width == 192 && cropSource.height == 128, "片边开启时裁切未使用完整原始画面")
            let edgeReset = try await engine.render(url: source, recipe: base)
            try require(edgeReset.image.width == first.image.width && edgeReset.image.height == first.image.height, "关闭片边未恢复原画幅")
            checks.append("6x6 film gate crops source before exposure, edge expands rendered canvas and disabling restores frame")
            for format in ["135", "135_half", "120_645", "135_xpan", "135_full_67"] {
                edgeRecipe["overscan_format"] = .string(format)
                let turnedEdge = try await engine.render(url: source, recipe: edgeRecipe, geometry: MobileGeometry(quarterTurns: 1, aspect: 0))
                try require(turnedEdge.original.height > turnedEdge.original.width, "片门没有保留旋转后的纵向输入")
            }
            checks.append("135, half-frame, 645 and XPan gates accept correctly prepared portrait input")
            if let latitude = first.latitude {
                try require(abs(latitude.below + latitude.within + latitude.above - 1) < 0.001 && !latitude.separation.isEmpty, "宽容度占比或层次带没有接入")
            }
            let rulerRanges: [(String, ClosedRange<Double>)] = [
                ("exposure_compensation_ev", -4...4), ("camera_diffusion_strength", 0.125...2), ("camera_diffusion_range", 0.5...2),
                ("enlarger_diffusion_strength", 0.125...2), ("enlarger_diffusion_range", 0.5...2),
                ("_grainAmount", 0...2), ("grain_size_scale", 0.5...2), ("_grainSoftness", 0...2),
                ("halation_amount", 0...4), ("halation_scatter_amount", 0...1), ("density_curve_gamma", 0.5...1.5),
                ("dir_couplers_amount", 0...1.4), ("print_contrast", 0.7...1.3), ("y_filter_shift", -50...50), ("m_filter_shift", -50...50),
                ("preflash_exposure", 0...0.05), ("_scannerStrength", 0...2), ("glare_amount", 0...4),
                ("overscan_frame_number", 0...99), ("overscan_fog", 0...4), ("overscan_leaks", 0...4),
                ("date_imprint_ev", -2...8), ("date_imprint_size", 0.4...3), ("date_imprint_inset_x", 0...30), ("date_imprint_inset_y", 0...30)
            ]
            var rulerCases: [MobileRulerChecks.Case] = []
            for (key, range) in rulerRanges {
                guard let baseline = MobileProcessContract.clientDefaults[key]?.doubleValue ?? MobileProcessContract.defaults[key]?.doubleValue else { throw MobileFailure.message("缺少刻度尺默认值：" + key) }
                rulerCases.append(.init(name: key, range: range, baseline: baseline, step: MobileProcessContract.steps[key], resolution: key == "overscan_frame_number" ? 1 : key == "preflash_exposure" ? 0.001 : 0.01))
            }
            rulerCases += [
                .init(name: "RAW as-shot temperature", range: 2000...12000, baseline: 4041, step: 100, resolution: 1),
                .init(name: "RAW as-shot tint", range: -150...150, baseline: 17.3, step: 5),
                .init(name: "frame millimetres", range: 4...200, baseline: 24, resolution: 0.1),
                .init(name: "frame centimetres", range: 0.4...20, baseline: 2.4, resolution: 0.1),
                .init(name: "frame inches", range: (4 / 25.4)...(200 / 25.4), baseline: 24 / 25.4, resolution: 0.001),
                .init(name: "print brightness", range: -3...3, baseline: 0, step: 0.25),
                .init(name: "placement", range: 0...12, baseline: 0, step: 0.25),
                .init(name: "straighten", range: -45...45, baseline: 0, step: 0.1, resolution: 0.1),
                .init(name: "JPEG quality", range: 10...100, baseline: 95, step: 1, resolution: 1),
                .init(name: "export long edge", range: 256...12000, baseline: 4000, step: 100, resolution: 1)
            ]
            try MobileRulerChecks.run(rulerCases)
            checks.append("all 35 ruler configurations: visual defaults, independent numeric precision, unchanged release value and fine accessibility steps; 0.85 never jumps to 1")
            let mono = catalogForFilters()
            try require(mono, "材料分类没有按目录语义筛选")
            checks.append("ruler snapping across signed/fractional ranges, latitude shares/separation and material filters")
            let layout = WorkspaceLayout(size: CGSize(width: 951, height: 669), safe: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 46), exclusions: [CGRect(x: 905, y: 120, width: 46, height: 300)], showsMedia: true, showInspector: true, materialBrowser: false, dockFraction: 0.42)
            try require(layout.inspector.maxX < 905 && layout.inspector.maxY >= 650 && layout.inspector.minY < 80, "参数列没有左移避让并保留完整高度")
            try require(layout.media.maxX < layout.inspector.minX && layout.navigation.minX == 0 && layout.navigation.width == 951, "主面板与底部条布局错误")
            checks.append("full-width navigation, full-height inspector beside reserved sidebar and independent filmstrip")
            for size in [CGSize(width: 895, height: 669), CGSize(width: 613, height: 951)] {
                // The native bar's reserved width has already been removed
                // from the content proposal; do not reserve a second sidebar.
                let duo = WorkspaceLayout(size: size, safe: EdgeInsets(), exclusions: [], showsMedia: true, systemBars: true, showInspector: true, materialBrowser: true, dockFraction: 0.42)
                try require(!duo.usesTwoNavigationRows && duo.navigation.height == 0, "Duo 仍为自绘顶栏保留空间")
                try require(duo.usesSidebar && duo.media.minX == EditorDesign.gutter && duo.media.maxX < duo.inspector.minX && duo.inspector.maxX < size.width, "内容区重复增加侧栏或超出系统安全区")
            }
            let bar = CGRect(x: 879, y: 280, width: 48, height: 365)
            let aligned = WorkspaceLayout(size: CGSize(width: 951, height: 669), safe: EdgeInsets(), exclusions: [], showsMedia: true, systemBars: true, systemBarFrame: bar, showInspector: true, materialBrowser: false, dockFraction: 0.42)
            try require(aligned.inspector.maxY == 669 - EditorDesign.gutter && aligned.media.maxY == 669 - EditorDesign.gutter, "工艺栏位置不应截短工作区高度")
            let pinned = WorkspaceLayout(size: CGSize(width: 951, height: 669), safe: EdgeInsets(), exclusions: [], showsMedia: true, systemBars: true, systemBarFrame: CGRect(x: 879, y: 160, width: 48, height: 308), showInspector: true, materialBrowser: false, dockFraction: 0.42)
            try require(pinned.inspector == aligned.inspector && pinned.media == aligned.media, "工艺栏上下移动改变了面板与照片条的可用空间")
            try require(bar.minX - aligned.inspector.maxX == EditorDesign.gutter && aligned.inspector.minX - aligned.media.maxX == EditorDesign.gutter, "系统栏间距与面板间距不一致")
            let bottomAligned = WorkspaceLayout(size: CGSize(width: 951, height: 669), safe: EdgeInsets(), exclusions: [], showsMedia: true, systemBars: true, systemBarFrame: bar, panelBottom: bar.maxY, showInspector: true, materialBrowser: true, dockFraction: 0.42)
            try require(bottomAligned.inspector.maxY == bar.maxY && bottomAligned.media.maxY == bar.maxY, "展开横屏的面板与浏览条未对齐侧栏底边")
            try require(bottomAligned.inspector.minY == aligned.inspector.minY, "底部对齐改变了工具面板顶部")
            let tablet = WorkspaceLayout(size: CGSize(width: 1194, height: 834), safe: EdgeInsets(), exclusions: [], showsMedia: true, systemBars: true, showInspector: true, materialBrowser: true, dockFraction: 0.42)
            try require(tablet.navigation.height == 0 && !tablet.usesTwoNavigationRows && tablet.usesSidebar, "iPad 原生工艺栏下方重复预留了自绘顶栏或丢失右侧面板")
            checks.append("native-bar-sized Duo content has no custom stage rail and preserves iPad horizontal navigation")
            let cameraRegion = CGRect(x: 790, y: 0, width: 161, height: 100)
            let cameraLayout = WorkspaceLayout(size: CGSize(width: 951, height: 669), safe: EdgeInsets(), exclusions: [cameraRegion], showsMedia: true, systemBars: true, showInspector: true, materialBrowser: false, dockFraction: 0.42)
            try require(!cameraLayout.navigationContent.intersects(cameraRegion) && cameraLayout.navigationContent.maxX <= cameraRegion.minX - EditorDesign.gutter, "顶部动作仍位于相机预留区域内")
            checks.append("top action band avoids active camera exclusions independently of native safe-area insets")
            var changed = base; changed["exposure_compensation_ev"] = .double(1)
            let edited = try await engine.render(url: source, recipe: changed)
            let firstData = first.image.dataProvider!.data! as Data
            try require(firstData != edited.image.dataProvider!.data! as Data, "曝光没有改变输出")
            checks.append("live film exposure changes pixels")
            let reset = try await engine.render(url: source, recipe: base)
            try require(reset.resolved["exposure_compensation_ev"]?.doubleValue == first.resolved["exposure_compensation_ev"]?.doubleValue,
                        "移除覆盖后曝光未恢复默认值")
            try require(firstData == reset.image.dataProvider!.data! as Data, "移除覆盖未恢复原始输出")
            checks.append("removed override restores defaults and exact deterministic output")
            await engine.close()
            let reopened = try await engine.render(url: source, recipe: base)
            try require(firstData == reopened.image.dataProvider!.data! as Data, "重新打开后的配方输出改变")
            checks.append("session teardown and reopen preserve pixels")
            let catalog = StockCatalog.shared
            try require(!catalog.films.isEmpty && !catalog.papers.isEmpty, "随包胶片目录为空")
            for id in ["ilford_hp5_plus_400", "fujifilm_provia_100f"] {
                // Use real catalogue identities; changing stock must not retain
                // a previous material's resolved defaults.
                guard let film = catalog.stock(id) else { throw MobileFailure.message("随包目录缺少 \(id)") }
                var recipe = base
                recipe["film_stock"] = .string(film.id)
                recipe["scan_film"] = .bool(film.isPositive)
                if let paper = film.targetPrint { recipe["print_stock"] = .string(paper) }
                let stockResult = try await engine.render(url: source, recipe: recipe)
                try require(stockResult.resolved["film_stock"]?.stringValue == film.id, "胶片切换没有生效")
            }
            checks.append("bundled catalogue, monochrome product profile and reversal-film switching")
            let geometry = MobileGeometry(quarterTurns: 1, aspect: 1)
            let cropped = try geometry.apply(to: first.image)
            try require(cropped.width == cropped.height, "旋转裁切比例错误")
            checks.append("rotation and aspect crop")
            for format in MobileExportFormat.allCases where format != .di {
                let file = try await engine.export(url: source, recipe: base, geometry: geometry, format: format)
                guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let output = CGImageSourceCreateImageAtIndex(input, 0, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [String: Any] else {
                    throw MobileFailure.message("无法读回导出文件")
                }
                try require(output.width == cropped.width && output.height == cropped.height, "导出裁切与预览不一致")
                try require(properties[kCGImagePropertyProfileName as String] != nil, "导出缺少颜色配置")
                if format == .tiff { try require(output.bitsPerComponent == 16, "TIFF 未保留 16-bit") }
                checks.append("\(format.rawValue) export decode, geometry and ICC")
                try FileManager.default.removeItem(at: file)
            }
            var options = MobileExportRecipe(); options.format = .tiff; options.embedsPreview = true
            let previewFiles = try await engine.exportFiles(url: source, recipe: base, geometry: MobileGeometry(), options: options, stem: "preview-test")
            let previewSource = CGImageSourceCreateWithURL(previewFiles[0] as CFURL, nil)!
            try require(CGImageSourceGetCount(previewSource) == 2, "TIFF 预览页没有写入")
            try? FileManager.default.removeItem(at: previewFiles[0].deletingLastPathComponent())
            options.format = .di; options.embedsPreview = false
            let diFiles = try await engine.exportFiles(url: source, recipe: base, geometry: MobileGeometry(), options: options, stem: "DI-test")
            let diSource = CGImageSourceCreateWithURL(diFiles[0] as CFURL, nil)!
            let diProps = CGImageSourceCopyPropertiesAtIndex(diSource, 0, nil) as? [String: Any] ?? [:]
            try require(diFiles.count == 3 && diFiles.dropFirst().allSatisfy { $0.pathExtension == "cube" } && CGImageSourceGetCount(diSource) == 2, "数字中间片主文件、视图 LUT 或预览缺失")
            try require((diProps[kCGImagePropertyDepth as String] as? Int) == 16 && diProps[kCGImagePropertyProfileName as String] == nil, "Cineon 主文件必须为16位且不嵌入 ICC")
            try? FileManager.default.removeItem(at: diFiles[0].deletingLastPathComponent())
            checks.append("TIFF opt-in preview page and untagged 16-bit Cineon master with two view LUTs")
            let unavailable = directory.appendingPathComponent("missing.raw")
            do {
                _ = try await engine.render(url: unavailable, recipe: base)
                throw MobileFailure.message("缺失输入没有报错")
            } catch let error as MobileFailure {
                try require(error.localizedDescription != "缺失输入没有报错", error.localizedDescription)
            }
            await engine.close()
            checks.append("missing input reports an error")
            try await importInteractionCheck(source: source)
            checks.append("import excludes selection and editing until first preview completes")
            try await documentChecks(source: source)
            checks.append("per-photo edits, preview setting persistence, batch JPG share/folder collision policy and fresh session cleanup")
            engine.workGate.setActive(false)
            do {
                _ = try await engine.render(url: source, recipe: base)
                throw MobileFailure.message("后台状态仍允许启动渲染")
            } catch is CancellationError { }
            checks.append("inactive scene rejects new GPU work")
            try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks], options: [.prettyPrinted, .sortedKeys]).write(to: reportURL, options: .atomic)
            return source
        } catch {
            try? JSONSerialization.data(withJSONObject: ["passed": false, "checks": checks, "error": error.localizedDescription], options: [.prettyPrinted, .sortedKeys]).write(to: reportURL, options: .atomic)
            throw error
        }
    }
    @MainActor private static func checkGrading(source: URL, base: [String: WireValue]) async throws {
        // Exercise the document used by the actual sliders, not only their labels.
        let directory = URL.temporaryDirectory.appendingPathComponent("Grading-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = MobileDocument(directory: directory)
        var photo = MobilePhoto(name: "Gradient", filename: "gradient.tif")
        photo.recipe = base
        photo.sourceAspect = 1.5
        photo.sourceMegapixels = 0.024576
        try FileManager.default.copyItem(at: source, to: document.url(for: photo))
        document.photos = [photo]
        document.selection = photo.id
        func canvas(_ phase: String, live: Bool = false) async throws -> Data {
            for _ in 0..<500 {
                if let error = document.error { throw MobileFailure.message(error) }
                if !document.busy, let image = document.image, let pixels = image.dataProvider?.data,
                   !live || document.resolved["hsl_blue_saturation"] == .double(-100) {
                    guard image.colorSpace?.name == CGColorSpace.rommrgb, image.bitsPerComponent == 16 else {
                        throw MobileFailure.message("The editor must present the tagged 16-bit working canvas")
                    }
                    if ["original", "blue commit", "wheel", "vibrance", "saturation"].contains(phase),
                       ProcessInfo.processInfo.arguments.contains("--grading-pixel-audit") {
                        // Opt-in synthetic fixture shared with the Mac grading test. Skip row padding.
                        let out = source.deletingLastPathComponent().appendingPathComponent("GradingPixelAudit")
                        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                        let data = pixels as Data
                        var packed = Data(capacity: image.width * image.height * 8)
                        for y in 0..<image.height {
                            let offset = y * image.bytesPerRow
                            packed.append(data[offset..<(offset + image.width * 8)])
                        }
                        try packed.write(to: out.appendingPathComponent(phase + ".rgba16"))
                        let wire = try MobileProcessContract.wire(document.current?.recipe ?? base, aspect: 1.5)
                        try JSONEncoder().encode(wire).write(to: out.appendingPathComponent(phase + ".json"))
                    }
                    return pixels as Data
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw MobileFailure.message("Grading preview timeout: " + phase)
        }
        document.schedule()
        let original = try await canvas("original")
        document.showOriginal = true
        document.beginParameterInteraction()
        document.set("hsl_blue_saturation", .double(-100))
        let live = try await canvas("blue drag", live: true)
        document.endParameterInteraction()
        let graded = try await canvas("blue commit")
        guard !document.showOriginal, original != live, original != graded,
              document.resolved["hsl_blue_saturation"] == .double(-100) else {
            throw MobileFailure.message("Blue slider did not change both live and committed ProPhoto pixels")
        }
        document.setDiscrete("_hslEnabled", .bool(false))
        let bypass = try await canvas("bypass")
        document.setDiscrete("_hslEnabled", .bool(true))
        let restored = try await canvas("restore")
        document.resetKeys(MixerBand.blue.keys)
        let reset = try await canvas("reset")
        guard original == bypass, restored == graded, original == reset else {
            throw MobileFailure.message("Mixer bypass or reset left stale pixels")
        }
        document.beginParameterInteraction()
        document.setWheel(.midtones, hue: 190, saturation: 20)
        document.setWheel(.midtones, hue: 210, saturation: 70)
        document.endParameterInteraction()
        let tinted = try await canvas("wheel")
        document.undo()
        let undone = try await canvas("wheel undo")
        guard tinted != original, undone == original else { throw MobileFailure.message("Wheel drag/undo mismatch") }
        // The knob resets only its two tint coordinates; keep brightness, other
        // wheels, globals and the whole compound undo intact at the image level.
        let keep: [String: WireValue] = ["grade_midtones_lightness": .double(17),
            "grade_shadows_hue": .double(40), "grade_shadows_saturation": .double(25),
            "grade_balance": .double(-18), "grade_blending": .double(10)]
        document.setValues(keep)
        let kept = try await canvas("before knob tint")
        document.setWheel(.midtones, hue: 210, saturation: 70)
        let mixed = try await canvas("before knob reset")
        document.resetKeys(GradeZone.midtones.tintKeys)
        let recentered = try await canvas("after knob reset")
        guard mixed != kept, recentered == kept,
              keep.allSatisfy({ document.value($0.key) == $0.value }) else {
            throw MobileFailure.message("Knob reset changed unrelated grades or left a tint")
        }
        document.undo()
        let restoredTint = try await canvas("undo knob reset")
        guard restoredTint == mixed else { throw MobileFailure.message("One undo must restore both tint coordinates") }
        document.resetKeys(GradeControl.allKeys)
        let neutral = try await canvas("zero all wheel edits")
        document.setDiscrete("grade_vibrance", .double(75))
        let vibrant = try await canvas("vibrance")
        document.setValues(["grade_vibrance": .double(0), "grade_saturation": .double(-85)])
        let muted = try await canvas("saturation")
        guard neutral == original, vibrant != original, muted != original, vibrant != muted else {
            throw MobileFailure.message("Vibrance and saturation did not independently affect the displayed pixels")
        }
        let renderer = MobileEngine()
        var recipe = base
        recipe["_exporting"] = .bool(true)
        recipe["_keepExportSession"] = .bool(true)
        recipe["hsl_blue_saturation"] = .double(-100)
        let exported = try await renderer.render(url: source, recipe: recipe)
        if ProcessInfo.processInfo.arguments.contains("--grading-pixel-audit") {
            // Convert BOTH renditions to the same reference display before comparing; raw
            // P3 and ProPhoto triplets alone are not comparable.
            let out = source.deletingLastPathComponent().appendingPathComponent("GradingPixelAudit")
            let former = try await renderer.cameraDisplayP3(exported.image)
            for (name, input) in [("previous-p3", former), ("working-on-p3", exported.image)] {
                guard let cs = CGColorSpace(name: CGColorSpace.displayP3),
                      let ctx = CGContext(data: nil, width: input.width, height: input.height,
                        bitsPerComponent: 16, bytesPerRow: input.width * 8, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                      let storage = ctx.data else { throw MobileFailure.message("Could not prepare the reference display") }
                ctx.draw(input, in: CGRect(x: 0, y: 0, width: input.width, height: input.height))
                try Data(bytes: storage, count: ctx.bytesPerRow * ctx.height).write(to: out.appendingPathComponent(name + ".rgba16"))
            }
        }
        await renderer.close()
        guard let pixels = exported.image.dataProvider?.data, (pixels as Data) == graded else {
            throw MobileFailure.message("Full-resolution strip render and committed ProPhoto canvas pixels differ")
        }
    }

    private static func checkCameraPrep(source: URL, base: [String: WireValue], original: CGImage) async throws -> [String] {
        let engine = MobileEngine()
        var checks: [String] = []
        func require(_ condition: Bool, _ message: String) throws {
            guard condition else { throw MobileFailure.message(message) }
            checks.append(message)
        }
        // Cancel only the live render, after the session accepted the edit.
        // No sleep or GPU timing assumption is needed to hit the rollback window.
        var zero = base
        for key in MobileProcessContract.basicToneKeys { zero[key] = .double(0) }
        let baseline = try await engine.render(url: source, recipe: zero)
        let pixels = baseline.image.dataProvider!.data! as Data
        for key in MobileProcessContract.basicToneKeys {
            var drag = zero
            drag["_interactivePreview"] = .bool(true)
            drag[key] = .double(90)
            await engine.setProgressHandler { phase in
                if phase == "before-render" { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let preview = Task { try await engine.render(url: source, recipe: drag) }
            let result = await preview.result
            await engine.setProgressHandler(nil)
            guard case .failure(is CancellationError) = result else {
                throw MobileFailure.message("Expected cancellation before rendering \(key)")
            }
            let reset = try await engine.render(url: source, recipe: zero)
            try require(reset.resolved[key] == .double(0) && reset.image.dataProvider!.data! as Data == pixels,
                        "Cancelled \(key) preview restores the requested zero and original pixels")
        }
        var toneRecipe = base
        for key in MobileProcessContract.cameraToneKeys {
            toneRecipe[key] = .double((key == MobileCameraPrep.exposure || key == "basic_exposure_ev") ? -1.25 : -30)
        }
        let toned = try await engine.render(url: source, recipe: toneRecipe)
        try require(!toned.negativeWasCached && MobileProcessContract.cameraToneKeys.allSatisfy {
            toned.resolved[$0] == toneRecipe[$0]
        }, "相机影调应传到引擎并重新生成负片")
        var simulation = base
        simulation[MobileSimulationSize.key] = .double(612)
        let geometry = MobileGeometry(quarterTurns: 1, aspect: 1)
        let metadata = MobileImageMetadata.read(source)
        guard let simulationSize = try MobileSimulationSize.workingSize(in: simulation, geometry: geometry, aspect: metadata.aspect)
        else { throw MobileFailure.message("Missing simulation size") }
        let simulated = try await engine.render(url: source, recipe: simulation,
            megapixels: MobileSimulationSize.megapixels(simulationSize), geometry: geometry)
        let cropped = try geometry.apply(to: simulated.image)
        try require(abs(max(cropped.width, cropped.height) - 612) <= 1, "simulation edge follows the rotated crop")
        let thumbnail = try await engine.render(url: source, recipe: simulation, megapixels: 0.05, geometry: geometry)
        try require(thumbnail.image.width * thumbnail.image.height < simulated.image.width * simulated.image.height,
                    "simulation respects the preview pixel budget")
        var framed = simulation
        framed["overscan_active"] = .bool(true)
        framed["overscan_format"] = .string("135_half")
        guard let gateSize = try MobileSimulationSize.workingSize(in: framed, geometry: geometry, aspect: metadata.aspect)
        else { throw MobileFailure.message("Missing gate simulation size") }
        let gated = try await engine.render(url: source, recipe: framed,
            megapixels: MobileSimulationSize.megapixels(gateSize), geometry: geometry)
        try require(abs(max(gated.original.width, gated.original.height) - 612) <= 1,
                    "simulation targets the exposed picture inside the film gate")
        for format: MobileExportFormat in [.jpeg, .png, .tiff] {
            var options = MobileExportRecipe()
            options.format = format
            options.metadata = false
            let output = source.deletingLastPathComponent().appendingPathComponent("rating-check." + format.fileExtension)
            defer { try? FileManager.default.removeItem(at: output) }
            try await engine.writeExportForChecks(original, source: source, output: output, options: options, rating: 4)
            let input = CGImageSourceCreateWithURL(output as CFURL, nil)
            let xmp = input.flatMap { CGImageSourceCopyMetadataAtIndex($0, 0, nil) }
            let rating = xmp.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "xmp:Rating" as CFString) as String? }
            try require(rating == "4", "\(format.rawValue) writes rating with source metadata disabled")
        }
        await engine.close()
        return checks
    }

    private static func catalogForFilters() -> Bool {
        let stocks = StockCatalog.shared.films
        return stocks.filter { MobileMaterialFilter.positive.includes($0, favorites: [], recent: []) }.allSatisfy(\.isPositive) &&
            stocks.filter { MobileMaterialFilter.monochrome.includes($0, favorites: [], recent: []) }.allSatisfy(\.isMonochrome) &&
            !stocks.isEmpty && stocks.filter { MobileMaterialFilter.experimental.includes($0, favorites: [], recent: []) }.allSatisfy(\.isExperimental) &&
            stocks.allSatisfy { MobileMaterialFilter.all.includes($0, favorites: [], recent: []) }
    }
    @MainActor private static func importInteractionCheck(source: URL) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("DocumentSmoke-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = MobileDocument(directory: folder)
        await document.importFiles([source, source]).value
        for _ in 0..<200 {
            if !document.busy && !document.resolved.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let selected = document.selection, let other = document.photos.last?.id else { throw MobileFailure.message("导入互斥测试缺少输入") }
        let previous = document.current?.recipe
        guard document.beginPhotoImport(total: 2), document.isInteractionLocked,
              document.operation?.kind == .importing, document.operation?.stage == .receiving else { throw MobileFailure.message("图库读取阶段没有立即锁定界面") }
        document.photoImportProgress(index: 2, total: 2, name: "Second.RAW")
        guard document.operation?.filename == "Second.RAW", document.operation?.index == 2 else { throw MobileFailure.message("图库读取进度未更新") }
        document.finishPhotoImportWithoutFiles()
        guard !document.isInteractionLocked, !document.busy else { throw MobileFailure.message("图库无有效结果未解除锁定") }
        document.setActive(false)
        let pending = document.importFiles([source])
        let duplicate = document.importFiles([source])
        guard document.isInteractionLocked, document.operation?.stage == .copying else { throw MobileFailure.message("文件导入没有立即锁定界面") }
        document.select(other)
        document.set("exposure_compensation_ev", .double(2))
        let excluded = document.selection == selected && document.current?.recipe == previous
        await pending.value; await duplicate.value
        guard document.isInteractionLocked, document.operation?.stage == .preview,
              document.photos.count == 3 else { throw MobileFailure.message("首张预览前提前解锁，或重复导入未被拒绝") }
        document.setActive(true)
        for _ in 0..<200 {
            if !document.busy { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !document.isInteractionLocked, document.image != nil else { throw MobileFailure.message("预览完成后未解除锁定") }
        let selection = document.selection
        await document.importFiles([folder.appendingPathComponent("Missing.RAW")]).value
        guard !document.isInteractionLocked, !document.busy, document.selection == selection, document.error != nil else { throw MobileFailure.message("导入失败未正确解除锁定") }
        document.setActive(false)
        guard excluded else { throw MobileFailure.message("导入期间仍允许切换照片或修改参数") }
    }

    @MainActor private static func documentChecks(source: URL) async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent("DocumentSmoke-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = UserDefaults.standard
        let preferenceData = defaults.data(forKey: "mobile.preferences.v1")
        let exportData = defaults.data(forKey: "mobile.export.current")
        defer {
            if let preferenceData { defaults.set(preferenceData, forKey: "mobile.preferences.v1") } else { defaults.removeObject(forKey: "mobile.preferences.v1") }
            if let exportData { defaults.set(exportData, forKey: "mobile.export.current") } else { defaults.removeObject(forKey: "mobile.export.current") }
        }
        let preferences = MobilePreferences()
        preferences.values.previewEdge = 1080
        preferences.values.lowerPreviewInLowPower = false
        preferences.values.printAnimationFrequency = .perLaunch
        let restoredPreferences = MobilePreferences()
        guard restoredPreferences.values.previewEdge == 1080, abs(restoredPreferences.megapixels(aspect: 1.5) - 0.7776) < 1e-8 else { throw MobileFailure.message("预览设置未保存或未计算实际渲染尺寸") }
        let document = MobileDocument(directory: directory)
        document.setActive(false)
        await document.importFiles([source, source]).value
        document.setActive(true)
        for _ in 0..<200 {
            if !document.busy && !document.isInteractionLocked { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !document.isInteractionLocked else { throw MobileFailure.message("导入未完成预览") }
        if !UIAccessibility.isReduceMotionEnabled {
            guard let assets = document.development, !document.developmentRunning else { throw MobileFailure.message("首次印相未等待胶片") }
            document.printNegative()
            guard document.developmentRunning else { throw MobileFailure.message("轻点画布未开始印相") }
            document.finishDevelopment(UUID())
            guard document.development?.id == assets.id else { throw MobileFailure.message("过期动画回调清除了当前画面") }
            document.finishDevelopment(assets.id)
            document.schedule()
            for _ in 0..<200 { if !document.busy { break }; try await Task.sleep(for: .milliseconds(50)) }
            guard document.development == nil else { throw MobileFailure.message("后续预览重复播放首次印相") }
        }
        document.beginParameterInteraction()
        document.set("halation_amount", .double(4))
        document.setDiscrete("_halation", .string("none"))
        for _ in 0..<200 { if !document.busy { break }; try await Task.sleep(for: .milliseconds(50)) }
        guard document.resolved["antihalation_mode"]?.stringValue == "none", document.resolved["halation_amount"]?.doubleValue == 4,
              document.resolved["_draft"]?.boolValue != true else { throw MobileFailure.message("菜单没有结束被取消的刻度尺交互并更新完整预览") }
        document.undo()
        guard document.current?.recipe["halation_amount"]?.doubleValue == 4, document.current?.recipe["antihalation_mode"] == nil else { throw MobileFailure.message("菜单与刻度尺被错误合并为一次撤销") }
        document.undo()
        guard document.current?.recipe["halation_amount"] == nil else { throw MobileFailure.message("刻度尺交互没有正确结束") }
        document.set("exposure_compensation_ev", .double(0.7))
        for _ in 0..<200 { if !document.busy { break }; try await Task.sleep(for: .milliseconds(50)) }
        document.set("exposure_compensation_ev", .double(1.2))
        document.resetKeys(["exposure_compensation_ev"])
        guard document.value("exposure_compensation_ev")?.doubleValue == document.defaultNumber("exposure_compensation_ev") else { throw MobileFailure.message("重置先显示上一次值而不是默认值") }
        if let shown = document.image {
            document.detailTile = MobileDetailTile(image: shown, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
            document.compareCanvas(true)
            guard document.showOriginal else { throw MobileFailure.message("画布按住未显示原图") }
            document.requestDetail(MobileViewport(rect: CGRect(x: 0, y: 0, width: 1, height: 1), zoom: 1, pixelLongEdge: 192, previewLongEdge: 192))
            guard document.detailTile != nil else { throw MobileFailure.message("短暂对比丢弃了细节缓存") }
            document.compareCanvas(false)
            guard !document.showOriginal else { throw MobileFailure.message("画布松开未恢复处理图") }
            document.detailTile = nil
        }
        guard document.photos.count == 2, let first = document.photos.first, let second = document.photos.last else {
            throw MobileFailure.message("多张照片导入失败")
        }
        if !UIAccessibility.isReduceMotionEnabled {
            document.preferences.values.printAnimationFrequency = .perPhoto
            document.select(second.id)
            for _ in 0..<200 { if !document.busy { break }; try await Task.sleep(for: .milliseconds(50)) }
            guard document.development != nil else { throw MobileFailure.message("逐张印相未在第二张照片显示") }
            document.finishDevelopment()
            document.schedule()
            for _ in 0..<200 { if !document.busy { break }; try await Task.sleep(for: .milliseconds(50)) }
            guard document.development == nil else { throw MobileFailure.message("同一张照片重复显示印相动画") }
        }
        document.select(first.id)
        let interactionBefore = document.current?.recipe
        document.beginParameterInteraction()
        for index in 0..<40 { document.set("_grainAmount", .double(Double(index) / 100)) }
        for _ in 0..<200 {
            if document.interactionFrames > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard document.interactionFrames > 0, document.interactionFrames < 40 else { throw MobileFailure.message("交互预览未合并连续输入") }
        let displayedFrames = document.interactionFrames
        // Return to the displayed edit before the next coalesced render starts.
        document.set("_grainAmount", .double(0.38))
        document.set("_grainAmount", .double(0.39))
        for _ in 0..<200 {
            if !document.busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !document.busy, document.interactionFrames == displayedFrames else {
            throw MobileFailure.message("拖回已显示的参数时重复渲染了相同预览")
        }
        document.endParameterInteraction()
        for _ in 0..<200 { if !document.busy { break }; try await Task.sleep(for: .milliseconds(50)) }
        guard document.current?.recipe["_grainAmount"]?.doubleValue == 0.39 else { throw MobileFailure.message("交互预览丢失最后一个值") }
        document.undo()
        guard document.current?.recipe == interactionBefore else { throw MobileFailure.message("一次拖动未合并为一次撤销") }
        var crop = Geometry(); crop.crop = CropRect(x: 0.2, y: 0.1, width: 0.6, height: 0.7)
        document.setGeometry(crop)
        guard let appliedCrop = document.current?.geometry.value,
              abs(appliedCrop.crop.x - 0.2) < 1e-9, abs(appliedCrop.crop.y - 0.1) < 1e-9,
              abs(appliedCrop.crop.width - 0.6) < 1e-9, abs(appliedCrop.crop.height - 0.7) < 1e-9 else { throw MobileFailure.message("裁切未写入当前照片") }
        document.undo()
        guard document.current?.geometry.value.isIdentity == true else { throw MobileFailure.message("裁切撤销未恢复完整画面") }
        document.redo()
        guard document.current?.geometry.value == appliedCrop else { throw MobileFailure.message("裁切重做丢失框选") }
        document.resetStage(.geometry)
        document.set("exposure_compensation_ev", .double(1))
        document.undo()
        guard document.current?.recipe["exposure_compensation_ev"] == nil else { throw MobileFailure.message("撤销未移除参数") }
        document.redo()
        document.select(second.id)
        guard document.current?.recipe["exposure_compensation_ev"] == nil else { throw MobileFailure.message("参数泄漏到另一张照片") }
        document.mark(first.id, rating: 4, flag: "pick")
        guard document.photos.first?.rating == 4 && document.photos.first?.flag == "pick" else { throw MobileFailure.message("评分旗标未生效") }
        document.copySettings(document.photos[0]); document.pasteSettings()
        guard document.current?.recipe["exposure_compensation_ev"]?.doubleValue == 1 else { throw MobileFailure.message("设置粘贴失败") }
        document.setActive(true)
        for _ in 0..<200 {
            if !document.busy && !document.resolved.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !document.busy && !document.resolved.isEmpty else { throw MobileFailure.message("JPG批量测试预览未完成") }
        document.exportRecipe = MobileExportRecipe()
        document.exportRecipe.naming = "same-name"
        document.export(.jpeg, ids: document.photos.map(\.id))
        let exportRevision = document.revision
        let exportOperation = document.operation?.id
        guard document.operation?.kind == .exporting, document.isInteractionLocked, document.operation?.total == 2 else { throw MobileFailure.message("导出未复用统一进度/锁定状态") }
        document.compareCanvas(true)
        guard !document.showOriginal else { throw MobileFailure.message("导出锁定期间仍可触发画布对比") }
        let selected = document.selection
        let beforeExport = document.current?.recipe
        document.select(first.id); document.set("exposure_compensation_ev", .double(2))
        guard document.selection == selected, document.current?.recipe == beforeExport else { throw MobileFailure.message("导出仍允许切换或编辑") }
        document.releaseMemory() // system warning while a user export is queued
        document.schedule() // foreground/settings refresh must not replace export
        document.setActive(false, background: false) // permission sheet, not background
        document.setActive(true, background: false)
        guard document.busy, document.revision == exportRevision, document.operation?.id == exportOperation else { throw MobileFailure.message("预览回收抢占了导出任务状态") }
        for _ in 0..<200 {
            if !document.delivering { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !document.delivering, !document.isInteractionLocked, document.exportedFiles.count == 2, Set(document.exportedFiles.map(\.lastPathComponent)).count == 2,
              document.exportedFiles.allSatisfy({ CGImageSourceCreateWithURL($0 as CFURL, nil) != nil }) else { throw MobileFailure.message("批量JPG分享、同名处理或文件写入失败：" + (document.error ?? "未知")) }
        document.clearExport()
        for _ in 0..<200 {
            if !document.busy { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let outputDirectory = directory.appendingPathComponent("Output")
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        document.exportFolder = outputDirectory
        document.exportRecipe.existing = "skip"
        document.export(.jpeg, ids: document.photos.map(\.id))
        for _ in 0..<200 {
            if !document.delivering { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !document.delivering, !document.isInteractionLocked, try FileManager.default.contentsOfDirectory(atPath: outputDirectory.path).count == 1,
              document.notice?.contains("已导出 1 张") == true else { throw MobileFailure.message("JPG文件夹同名跳过或计数失败") }
        for _ in 0..<200 {
            if !document.busy { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        document.exportFolder = source // a file cannot be an output directory
        document.export(.jpeg, ids: [first.id])
        for _ in 0..<200 {
            if !document.delivering { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard !document.delivering, !document.isInteractionLocked, document.error != nil else { throw MobileFailure.message("导出失败没有解除统一进度锁定") }
        document.setActive(false)
        let firstCopy = document.url(for: first)
        let reopened = MobileDocument(directory: directory)
        reopened.setActive(false)
        guard reopened.photos.isEmpty && reopened.selection == nil && !FileManager.default.fileExists(atPath: firstCopy.path) else { throw MobileFailure.message("新启动未清空临时照片") }
        guard FileManager.default.fileExists(atPath: source.path) else { throw MobileFailure.message("误删原始输入") }
    }

}
#endif
