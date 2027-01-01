#if DEBUG
import Foundation
import CoreImage
import Metal
import ImageIO
import UniformTypeIdentifiers
import UIKit

/// Compare actual video-preview rendering against the independent file/develop
/// path, rather than checking only an approximation's internal consistency.
enum MobileCameraLookChecks {
    /// Exercise the real admission and durable Photos transaction boundary
    /// using injected render/PhotoKit callbacks, never personal photos.
    @MainActor static func runCameraSaveRecovery() async {
        let temp = URL.temporaryDirectory.appendingPathComponent("Camera-Save-Recovery-" + UUID().uuidString)
        let report = URL.documentsDirectory.appendingPathComponent("camera-save-recovery-report.json")
        defer { try? FileManager.default.removeItem(at: temp) }
        var checks: [String] = []
        do {
            func require(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
                guard condition() else { throw MobileFailure.message(reason) }
            }
            let jpeg12 = MobileExportMemory.requiredBytes(megapixels: 12, format: .jpeg, recipe: [:], aspect: 4/3, isRaw: true)
            let heif48 = MobileExportMemory.requiredBytes(megapixels: 48, format: .heif, recipe: [:], aspect: 4/3, isRaw: true)
            try require(jpeg12 == 1_440_000_000 && heif48 == 4_920_000_000, "Changed full-resolution export safety envelope")
            let overlap12 = CameraOverlapMemory.captureReserve(megapixels: 12, raw: true) + CameraOverlapMemory.liveReserve(.approximate)
            let overlap48 = CameraOverlapMemory.captureReserve(megapixels: 48, raw: true) + CameraOverlapMemory.liveReserve(.native)
            try require(overlap48 > overlap12 && overlap12 > CameraOverlapMemory.captureReserve(megapixels: 12, raw: false),
                        "Capture reserve does not vary by format, resolution or live preview")
            try require(CameraOverlapMemory.permitsStart(available: 6e9, export: jpeg12, overlap: overlap12),
                        "Healthy device should retain responsiveness")
            try require(!CameraOverlapMemory.permitsStart(available: 5e9, export: heif48, overlap: overlap48),
                        "Foreground full-size shot should suppress competing work before export")
            let queue = CameraWriteQueue()
            let first = queue.enqueue(requiredMemory: jpeg12, available: 6e9, overlap: overlap12) {
                await Task.yield()
            }
            try require(queue.hasCapacity && !queue.restrictOverlap, "Adequate headroom should permit next capture")
            queue.sample(available: overlap12 - 1, overlap: overlap12)
            try require(!queue.hasCapacity && queue.restrictOverlap, "Falling headroom should block next capture and preview")
            queue.sample(available: 6e9, overlap: overlap12)
            try require(queue.restrictOverlap, "Pressure must not flap during a save")
            await first.value
            try require(queue.hasCapacity && !queue.restrictOverlap && queue.count == 0, "Pressure must clear after queue drains")
            let low = queue.enqueue(requiredMemory: heif48, available: 5e9, overlap: overlap48) {}
            try require(queue.restrictOverlap && !queue.hasCapacity, "Low-headroom single shot must protect export")
            await low.value
            checks.append("shared full-size memory gate; initial and dynamic pressure; high-headroom second capture")

            var budget = CameraSaveRetryBudget()
            let memory = MobileExportMemoryError(required: heif48, available: jpeg12, simulationSize: false)
            try require(budget.delay(after: memory) != nil && budget.delay(after: memory) != nil && budget.delay(after: memory) == nil,
                        "Memory preflight retry must be bounded")
            try require(budget.delay(after: CancellationError()) != nil && budget.delay(after: CancellationError()) == nil,
                        "Foreground pre-write retry must be bounded")
            var oomBudget = CameraSaveRetryBudget()
            try require(oomBudget.delay(after: MobileFailure.outOfMemory("GPU fixture")) != nil &&
                        oomBudget.delay(after: MobileFailure.outOfMemory("GPU fixture")) != nil &&
                        oomBudget.delay(after: MobileFailure.outOfMemory("GPU fixture")) == nil,
                        "Explicit GPU out-of-memory must also have a bounded pre-write retry")
            try require(budget.delay(after: MobileCameraPhotosSubmissionError()) == nil,
                        "Unknown Photos completion must never be retried")
            checks.append("bounded pre-write memory/cancellation retries; no ambiguous retry")

            let location = temp.appendingPathComponent("library")
            let document = MobileDocument(directory: location)
            document.editorVisible = false
            document.setActive(true)
            let recipe = MobileCameraRecipe(filmID: "kodak_portra_400", metering: .sourceBrightness)
            let original = syntheticBayerDNG()
            func capture() async throws -> MobilePhoto {
                let snapped = try await document.importCameraPhoto(original, format: .bayer, film: nil, recipe: recipe)
                try require(document.libraryPhoto(withID: snapped.id)?.cameraPhotosState == .pending,
                            "Original import must durably register pending save")
                return snapped
            }
            let encoded = Data("camera-save-recovery-fixture".utf8)
            func fakeRender(_ photo: MobilePhoto) throws -> URL {
                let output = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let file = output.appendingPathComponent("capture.jpg")
                try encoded.write(to: file)
                return file
            }
            let success = try await capture()
            var submissions = 0
            try await document.saveCameraPhotoToPhotos(success, authorize: {}, render: { try fakeRender($0) },
                submit: { file, _ in
                    let disk = try MobileLibraryStore(directory: location).load()
                    try require(disk.photos.first(where: { $0.id == success.id })?.cameraPhotosState == .submitting,
                                "Must persist submission marker before calling Photos")
                    let data = try Data(contentsOf: file)
                    try require(data == encoded, "Submission path lost encoded bytes")
                    submissions += 1
                })
            try await document.saveCameraPhotoToPhotos(success, authorize: {}, render: { try fakeRender($0) },
                submit: { _, _ in submissions += 1 })
            try require(submissions == 1 && document.libraryPhoto(withID: success.id)?.cameraPhotosState == .saved,
                        "Successful result was resubmitted or never confirmed")
            try require(document.cameraRecoveryFile(success.id) == nil, "Successful output was retained unnecessarily")
            checks.append("foreground capture registers pending before Photos, confirms once, removes recovery file")

            let retry = try await capture()
            var renders = 0
            var attempts = 0
            var retryBudget = CameraSaveRetryBudget()
            while true {
                do {
                    try await document.saveCameraPhotoToPhotos(retry, authorize: {}, render: { photo in
                        renders += 1
                        if renders == 1 { throw memory }
                        return try fakeRender(photo)
                    }, submit: { _, _ in attempts += 1 })
                    break
                } catch {
                    try require(retryBudget.delay(after: error) != nil, "Expected safe preflight retry")
                    try require(attempts == 0 && document.libraryPhoto(withID: retry.id)?.cameraPhotosState == .pending,
                                "Preflight failure must not invoke Photos or mark submitted")
                }
            }
            try require(renders == 2 && attempts == 1, "Safe preflight retry failed to submit exactly once")
            checks.append("foreground memory denial and successful identical-resolution retry")

            let unknown = try await capture()
            var uncertainSubmissions = 0
            do {
                try await document.saveCameraPhotoToPhotos(unknown, authorize: {}, render: { try fakeRender($0) },
                    submit: { _, _ in uncertainSubmissions += 1; throw CancellationError() })
                throw MobileFailure.message("Expected unknown submission")
            } catch is MobileCameraPhotosSubmissionError {}
            try require(document.libraryPhoto(withID: unknown.id)?.cameraPhotosState == .unconfirmed,
                        "Unknown callback must be durable")
            guard let retained = document.cameraRecoveryFile(unknown.id) else {
                throw MobileFailure.message("Unknown Photos result lost encoded file")
            }
            let retainedBytes = try Data(contentsOf: retained)
            let sourceBytes = try Data(contentsOf: document.url(for: unknown))
            try require(retainedBytes == encoded && sourceBytes == original, "Recovery changed source or encoded bytes")
            do {
                try await document.saveCameraPhotoToPhotos(unknown, authorize: {}, render: { try fakeRender($0) },
                    submit: { _, _ in uncertainSubmissions += 1 })
                throw MobileFailure.message("Expected already-uncertain save to be rejected")
            } catch is MobileCameraPhotosSubmissionError {}
            try require(uncertainSubmissions == 1, "Ambiguous Photos callback was submitted twice")

            // Real lease bookkeeping with a deterministic system assertion.
            var expiry: (@MainActor @Sendable () -> Void)?
            var ended: [UIBackgroundTaskIdentifier] = []
            let token = UIBackgroundTaskIdentifier(rawValue: 41)
            func newLease() -> CameraSaveBackgroundLease {
                CameraSaveBackgroundLease(begin: { handler in expiry = handler; return token },
                                          end: { ended.append($0) })
            }
            let firstLease = newLease()
            try require(firstLease.canContinueInBackground, "No usable assertion after foreground begin")
            firstLease.finish(); firstLease.finish()
            try require(ended == [token] && !firstLease.canContinueInBackground, "Completion must end assertion exactly once")
            let expiredLease = newLease()
            expiry?(); expiry?(); expiredLease.finish()
            try require(expiredLease.expired && ended == [token, token] && !expiredLease.canContinueInBackground,
                        "Expiration must end assertion exactly once and prohibit new background work")
            let refused = CameraSaveBackgroundLease(begin: { _ in .invalid }, end: { ended.append($0) })
            refused.finish()
            try require(!refused.canContinueInBackground && ended.count == 2, "Invalid assertion must not be ended")
            checks.append("foreground assertion success, expiration and refusal; idempotent end")

            // Already-delivered source must survive even if enrollment was
            // interrupted before the main library manifest.
            let journalSource = MobilePhoto(name: "journal-fixture.dng", filename: UUID().uuidString + ".dng")
            let frozen = document.cameraSaveSettings()
            let journal = CameraCaptureJournal(photo: journalSource, captureRecipe: recipe,
                                               settings: frozen, portraitRequested: false)
            let inbox = location.appendingPathComponent("CameraInbox")
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try JSONEncoder().encode(journal).write(to: inbox.appendingPathComponent(journalSource.id.uuidString + ".json"), options: .atomic)
            try original.write(to: document.url(for: journalSource), options: .atomic)

            // Background before encoding: don't invoke render or PhotoKit.
            let pending = try await capture()
            let deferredLease = newLease()
            document.setActive(false)
            do {
                try await document.saveCameraPhotoToPhotos(pending, lease: deferredLease, authorize: {},
                    render: { _ in throw MobileFailure.message("Background attempted to render") },
                    submit: { _, _ in throw MobileFailure.message("Background attempted to submit unencoded data") })
                throw MobileFailure.message("Expected pre-encoding deferral")
            } catch is CameraSaveDeferred {}
            try require(document.libraryPhoto(withID: pending.id)?.cameraPhotosState == .pending, "Deferral lost pending job")
            deferredLease.finish()
            document.setActive(true)

            // Encoding completes at the foreground/background boundary: the
            // already-rendered bytes can safely enter Photos during the lease.
            let finishInBackground = try await capture()
            let validLease = newLease()
            var backgroundSubmissions = 0
            try await document.saveCameraPhotoToPhotos(finishInBackground, lease: validLease, authorize: {},
                render: { photo in
                    let ready = try fakeRender(photo)
                    document.setActive(false)
                    return ready
                }, submit: { _, _ in
                    try require(!document.active && validLease.canContinueInBackground,
                                "Expected finite background file/Photos work")
                    backgroundSubmissions += 1
                })
            try require(backgroundSubmissions == 1 && document.libraryPhoto(withID: finishInBackground.id)?.cameraPhotosState == .saved,
                        "Encoded background finish was not recorded")
            validLease.finish()
            document.setActive(true)

            // Expiration after encoding but before submission leaves the
            // exact staged output, not a guessed PhotoKit retry.
            let staged = try await capture()
            let finishingLease = newLease()
            do {
                try await document.saveCameraPhotoToPhotos(staged, lease: finishingLease, authorize: {},
                    render: { photo in
                        let file = try fakeRender(photo)
                        document.setActive(false)
                        expiry?()
                        return file
                    }, submit: { _, _ in throw MobileFailure.message("Expired assertion submitted to Photos") })
                throw MobileFailure.message("Expected pre-submit expiration")
            } catch is CameraSaveDeferred {}
            try require(document.libraryPhoto(withID: staged.id)?.cameraPhotosState == .pending &&
                        document.cameraRecoveryFile(staged.id) != nil, "Expired save lost its finished file")
            document.setActive(true)

            let legacyPending = try await capture()
            let interrupted = try await capture()
            var snapshot = try MobileLibraryStore(directory: location).load()
            guard let index = snapshot.photos.firstIndex(where: { $0.id == interrupted.id }),
                  let old = snapshot.photos.firstIndex(where: { $0.id == legacyPending.id }),
                  let changed = snapshot.photos.firstIndex(where: { $0.id == pending.id }) else { throw CocoaError(.fileNoSuchFile) }
            snapshot.photos[index].cameraPhotosState = .submitting
            snapshot.photos[old].cameraSaveIntent = nil
            // A later editor edit must not replace the frozen shutter recipe.
            snapshot.photos[changed].recipe["exposure"] = .double(2)
            try MobileLibraryStore(directory: location).write(snapshot)
            let reopened = MobileDocument(directory: location)
            reopened.editorVisible = false
            try require(reopened.interruptedCameraSaves == 2 &&
                        reopened.libraryPhoto(withID: pending.id)?.cameraPhotosState == .pending &&
                        reopened.libraryPhoto(withID: staged.id)?.cameraPhotosState == .pending &&
                        reopened.libraryPhoto(withID: legacyPending.id)?.cameraPhotosState == .notSaved &&
                        reopened.libraryPhoto(withID: interrupted.id)?.cameraPhotosState == .unconfirmed &&
                        reopened.cameraRecoveryFile(unknown.id) == retained &&
                        reopened.libraryPhoto(withID: journalSource.id)?.cameraPhotosState == .pending,
                        "Restart failed to reconcile original journal, pending, submitted, or legacy jobs")
            let reopenedAgain = MobileDocument(directory: location)
            try require(reopenedAgain.photos.filter { $0.id == journalSource.id }.count == 1,
                        "Journal replay duplicated original")
            checks.append("background before render defers; encoded work finishes with lease; expiration retains exact bytes; restart reconciles source journal and pending vs uncertain jobs")

            // Same app-level serial recovery worker, two deferred shots +
            // one source journal, no background work or duplicate submission.
            let recoveryLease = newLease()
            var recovered: [UUID] = []
            var rendered: [UUID] = []
            let expected = reopened.photos.filter { $0.cameraPhotosState == .pending }.map(\.id)
            reopened.setActive(true)
            await reopened.recoverCameraSaves(lease: recoveryLease) { photo, lease in
                try await reopened.saveCameraPhotoToPhotos(photo, lease: lease, authorize: {}, render: { intent in
                    if intent.id == pending.id {
                        try require(intent.recipe == pending.recipe && intent.geometry == pending.geometry,
                                    "Recovery used edited rather than shutter-time recipe")
                    }
                    rendered.append(intent.id)
                    return try fakeRender(intent)
                }, submit: { file, _ in
                    let bytes = try Data(contentsOf: file)
                    try require(bytes == encoded, "Recovery changed staged bytes")
                    recovered.append(photo.id)
                })
            }
            await reopened.recoverCameraSaves(lease: recoveryLease) { _, _ in
                throw MobileFailure.message("Already saved recovery submitted twice")
            }
            recoveryLease.finish()
            try require(recovered == expected && !rendered.contains(staged.id) &&
                        recovered.allSatisfy { reopened.libraryPhoto(withID: $0)?.cameraPhotosState == .saved },
                        "Foreground worker did not drain pending jobs exactly once or reused wrong data")
            checks.append("serial relaunch recovery freezes shutter-time recipe, reuses staged output, drains all pending jobs exactly once")

            // Resume an interrupted save, admit a new sensor original, then
            // prove that the recovery transaction never owns that new shot.
            let highRecovery = CameraRecoveryOverlapBudget(availableAtStart: 6e9, required: jpeg12)
            let lowRecovery = CameraRecoveryOverlapBudget(availableAtStart: 5e9, required: heif48)
            try require(highRecovery.permits(available: 2e9, overlap: overlap12) &&
                        !highRecovery.permits(available: overlap12 - 1, overlap: overlap12) &&
                        !lowRecovery.permits(available: 6e9, overlap: overlap48),
                        "Recovery admission must reserve the full render once, then track real remaining headroom")
            let overlapDocument = MobileDocument(directory: temp.appendingPathComponent("overlap"))
            overlapDocument.editorVisible = false
            overlapDocument.setActive(true)
            let oldShot = try await overlapDocument.importCameraPhoto(original, format: .bayer, film: nil, recipe: recipe)
            var recoveryEntered = false
            var releaseRecovery = false
            var submitted: [UUID] = []
            overlapDocument.enableCameraSaveRecovery { photo, lease in
                recoveryEntered = true
                while !releaseRecovery { try await Task.sleep(for: .milliseconds(20)) }
                try await overlapDocument.saveCameraPhotoToPhotos(photo, lease: lease, authorize: {},
                    render: { try fakeRender($0) }, submit: { _, _ in submitted.append(photo.id) })
            }
            for _ in 0..<100 where !recoveryEntered { try await Task.sleep(for: .milliseconds(20)) }
            try require(recoveryEntered && overlapDocument.cameraRecoveryInProgress && overlapDocument.isInteractionLocked,
                        "The production recovery worker must retain the ordinary library lock")
            try require(!overlapDocument.cameraRecoveryAdmitsCapture(available: 10e9, overlap: 1, queued: 1) &&
                        !overlapDocument.cameraRecoveryAdmitsCapture(available: 0, overlap: overlap12, queued: 0),
                        "Never admit a third writer slot or a low-headroom shutter")
            let newShotLease = overlapDocument.beginCameraCapture()
            defer { releaseRecovery = true; overlapDocument.endCameraCapture(newShotLease) }
            let newShot = try await overlapDocument.importCameraPhoto(original, format: .bayer, film: nil, recipe: recipe)
            try require(newShot.id != oldShot.id && overlapDocument.libraryPhoto(withID: newShot.id)?.cameraPhotosState == .pending,
                        "An admitted camera original must be journaled immediately during a recovery save")
            var writerReleased = false
            let newWriter = Task { @MainActor in
                writerReleased = await overlapDocument.waitForCameraRecovery()
            }
            try await Task.sleep(for: .milliseconds(100))
            try require(!writerReleased && submitted.isEmpty, "A new writer must not overlap recovery export")
            releaseRecovery = true
            for _ in 0..<200 where !writerReleased { try await Task.sleep(for: .milliseconds(20)) }
            try require(writerReleased && submitted == [oldShot.id] &&
                        overlapDocument.libraryPhoto(withID: newShot.id)?.cameraPhotosState == .pending,
                        "Recovery claimed the new shutter or failed to release its writer slot")
            await newWriter.value
            try await overlapDocument.saveCameraPhotoToPhotos(newShot, lease: newShotLease, authorize: {},
                render: { try fakeRender($0) }, submit: { _, _ in submitted.append(newShot.id) })
            try require(submitted == [oldShot.id, newShot.id], "Recovery and newly queued write did not serialize exactly once")
            checks.append("foreground recovery reserves a writer slot, permits high-headroom shutter, journals new original immediately and serializes new export")
            let data = try JSONSerialization.data(withJSONObject: ["passed": true, "checks": checks], options: [.prettyPrinted])
            try data.write(to: report, options: .atomic)
        } catch {
            let data = try? JSONSerialization.data(withJSONObject: ["passed": false, "checks": checks, "error": error.localizedDescription], options: [.prettyPrinted])
            try? data?.write(to: report, options: .atomic)
        }
    }

    /// Exercise the actual post-shutter import, animation and automatic
    /// Photos encoder without a sensor, personal photos or a PhotoKit write.
    @MainActor static func runCaptureBrightness() async {
        let temp = URL.temporaryDirectory.appendingPathComponent("Capture-Brightness-" + UUID().uuidString)
        let report = URL.documentsDirectory.appendingPathComponent("capture-brightness-report.json")
        defer { try? FileManager.default.removeItem(at: temp) }
        var evidence: [String: Any] = [:]
        do {
            func require(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
                guard condition() else { throw MobileFailure.message(reason) }
            }
            let writes = CameraWriteQueue()
            var order: [Int] = []
            let first = writes.enqueue {
                order.append(1)
                await Task.yield()
                order.append(2)
            }
            try require(writes.hasCapacity && writes.count == 1, "The first write must leave room for another shutter")
            let second = writes.enqueue { order.append(3) }
            try require(!writes.hasCapacity && writes.count == 2, "Both camera write slots must be occupied")
            await second.value
            await first.value
            try require(order == [1, 2, 3] && writes.count == 0 && writes.hasCapacity, "Camera writes overlapped or never drained")
            evidence["cameraWriteOrder"] = order
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            let source = temp.appendingPathComponent("synthetic-capture.dng")
            let rawBytes = syntheticBayerDNG()
            try rawBytes.write(to: source)
            let document = MobileDocument(directory: temp.appendingPathComponent("library"))
            document.editorVisible = false
            document.setActive(true)
            let selected = MobileCameraRecipe(filmID: "kodak_portra_400", metering: .sourceBrightness)
            func importShot(_ source: URL, recipe: MobileCameraRecipe) async throws -> MobilePhoto {
                await document.importFiles([source], capturedRecipes: [source: recipe], announceSuccess: false).value
                guard let photo = document.current, document.error == nil else {
                    throw MobileFailure.message(document.error ?? "Could not import synthetic shutter sample")
                }
                return photo
            }
            guard let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { throw CameraBrightnessFit.Failure.render }
            func midpoint(_ image: CGImage) throws -> Double {
                let sample = try CameraBrightnessFit.Sample(image, space: rgb)
                return sample.quantiles[sample.quantiles.count / 2]
            }
            func midpoint(_ file: URL) throws -> Double {
                guard let src = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                    throw MobileFailure.message("Cannot read the actual finished camera export")
                }
                return try midpoint(image)
            }

            let shutterSnapshot = try await document.importCameraPhoto(rawBytes, format: .bayer, film: nil, recipe: selected)
            try require(shutterSnapshot.isRAWSource && MobileCameraPrep.enabled(shutterSnapshot.recipe), "Actual captured-file classification must arm RAW matching")
            try require(shutterSnapshot.recipe[MobileCameraPrep.baseline] == nil, "Preparation was not deferred like a real shutter")
            let before = try await MobileEngine().cameraDevelopment(url: document.url(for: shutterSnapshot), recipe: shutterSnapshot.recipe,
                                                                    geometry: shutterSnapshot.geometry, animate: true)
            let missed = try midpoint(before.image)
            let developed = try await document.developCameraPhoto(shutterSnapshot, animate: true)
            let matched = developed.presentation
            guard let animation = matched.animation, let finishedPrint = matched.image.dataProvider?.data else {
                throw MobileFailure.message("This negative must produce the actual darkroom animation assets")
            }
            let endpoint = try animation.auditFrame(1)
            try require(endpoint == finishedPrint as Data, "The actual Metal animation endpoint differs from the fitted P3 print")
            evidence["animationEndpoint"] = "byte-identical to the fitted P3 reveal"
            guard let fit = document.libraryPhoto(withID: shutterSnapshot.id)?.recipe[MobileCameraPrep.baseline]?.doubleValue else {
                let cause = document.current?.recipe[MobileCameraPrep.failure]?.stringValue ?? "not attempted"
                throw MobileFailure.message("Post-shutter animation did not resolve a brightness fit: " + cause)
            }
            let after = try midpoint(matched.image)
            let recordedBaseline = document.libraryPhoto(withID: shutterSnapshot.id)?.recipe[MobileCameraPrep.baseline]
            evidence["fitEV"] = fit
            evidence["beforeMedian"] = missed
            evidence["matchedMedian"] = after
            func evDifference(_ a: Double, _ b: Double) -> Double { abs(log2(max(1e-6, a) / max(1e-6, b))) }
            try require(abs(fit) >= 0.10 && evDifference(after, missed) >= 0.15, "Synthetic input must visibly distinguish applied fit from zero fit")
            try require(document.captureBrightnessFitAttempts == 1, "Animated preparation must fit exactly once")

            // The real camera view now receives a resolved snapshot. A later
            // edit or another capture must not change this shot's auto-save.
            if let index = document.photos.firstIndex(where: { $0.id == shutterSnapshot.id }) {
                document.photos[index].recipe["basic_exposure_ev"] = .double(-2)
            }
            var previousChoice = selected
            previousChoice.metering = .center_weighted
            let nextShot = try await importShot(source, recipe: previousChoice)
            let saved = try await document.renderFinishedCameraPhoto(developed.photo)
            defer { try? FileManager.default.removeItem(at: saved.deletingLastPathComponent()) }
            let savedMedian = try midpoint(saved)
            evidence["encodedMedian"] = savedMedian
            try require(evDifference(savedMedian, after) < 0.13 && evDifference(savedMedian, missed) >= 0.15, "Real encoder used a different exposure than the reveal")
            try require(document.captureBrightnessFitAttempts == 1 && document.libraryPhoto(withID: shutterSnapshot.id)?.recipe[MobileCameraPrep.baseline] == recordedBaseline, "Automatic export refit the already prepared shot")
            let localOriginal = try Data(contentsOf: document.url(for: shutterSnapshot))
            try require(localOriginal == rawBytes, "Capturing/exporting changed the source DNG")

            let locked = try await importShot(source, recipe: selected)
            let handedOffFile = try await document.renderFinishedCameraPhoto(locked)
            defer { try? FileManager.default.removeItem(at: handedOffFile.deletingLastPathComponent()) }
            let handedOffMedian = try midpoint(handedOffFile)
            try require(document.captureBrightnessFitAttempts == 2 && evDifference(handedOffMedian, savedMedian) < 0.06, "Export-only secure handoff failed to prepare the same RAW fit")

            let explicit = nextShot
            _ = try await document.developCameraPhoto(explicit, animate: false)
            let explicitFile = try await document.renderFinishedCameraPhoto(explicit)
            defer { try? FileManager.default.removeItem(at: explicitFile.deletingLastPathComponent()) }
            try require(document.captureBrightnessFitAttempts == 2 && document.libraryPhoto(withID: explicit.id)?.recipe["auto_exposure_method"]?.stringValue == "center_weighted",
                        "An explicit center-weighted selection was overwritten or fitted")

            // Simulate a processed camera capture, which has no independent
            // RAW rendering to fit. Reuse a disposable processed still.
            var panoramic = selected
            panoramic.outputAspect = .xpan
            let processed = try await document.importCameraPhoto(Data(contentsOf: saved), format: .jpeg, film: nil, recipe: panoramic)
            try require(!processed.isRAWSource && !MobileCameraPrep.enabled(processed.recipe), "Processed capture should keep its input exposure")
            let framed = try await document.developCameraPhoto(processed, animate: false).presentation
            let processedFile = try await document.renderFinishedCameraPhoto(processed)
            defer { try? FileManager.default.removeItem(at: processedFile.deletingLastPathComponent()) }
            let encoded = MobileImageMetadata.read(processedFile)
            let previewRatio = Double(framed.image.width) / Double(framed.image.height)
            try require(abs(encoded.aspect - 65.0 / 24) < 0.02 && abs(previewRatio - encoded.aspect) < 0.02,
                        "The camera preview and finished file must share the XPan crop")
            let originalBytes = try Data(contentsOf: document.url(for: processed))
            let inputBytes = try Data(contentsOf: saved)
            try require(originalBytes == inputBytes, "Output crop rewrote the camera original")
            evidence["xpanAspect"] = encoded.aspect
            try require(document.captureBrightnessFitAttempts == 2 && document.current?.recipe["auto_exposure"]?.boolValue == false,
                        "Processed still was fitted or exposed a second time")
            // A legacy fit and a failure from a different decoder each need one
            // new fit. Re-export with the same decoder must reuse that fit.
            var old = try await importShot(source, recipe: selected)
            guard let index = document.photos.firstIndex(where: { $0.id == old.id }) else {
                throw MobileFailure.message("Missing RAW migration fixture")
            }
            old.recipe[MobileCameraPrep.exposure] = .double(2.75)
            old.recipe[MobileCameraPrep.baseline] = .double(-2)
            document.photos[index] = old
            let migrated = try await document.developCameraPhoto(old, animate: false).photo
            try require(document.captureBrightnessFitAttempts == 3 &&
                        migrated.recipe[MobileCameraPrep.decodeStamp] != nil &&
                        migrated.recipe[MobileCameraPrep.exposure] == .double(2.75),
                        "Legacy RAW fit was reused or manual EV was changed")
            var failed = migrated
            failed.recipe[MobileCameraPrep.baseline] = nil
            failed.recipe[MobileCameraPrep.failure] = .string(CameraBrightnessFit.Failure.range.rawValue)
            failed.recipe[MobileCameraPrep.decodeStamp] = .string("previous-decoder")
            document.photos[index] = failed
            let retried = try await document.developCameraPhoto(failed, animate: false).photo
            try require(document.captureBrightnessFitAttempts == 4 &&
                        retried.recipe[MobileCameraPrep.failure] == nil &&
                        retried.recipe[MobileCameraPrep.baseline] != nil &&
                        retried.recipe[MobileCameraPrep.exposure] == .double(2.75),
                        "Stale RAW failure blocked recalibration")
            let reused = try await document.renderFinishedCameraPhoto(retried)
            defer { try? FileManager.default.removeItem(at: reused.deletingLastPathComponent()) }
            try require(document.captureBrightnessFitAttempts == 4, "Unchanged RAW export fitted twice")

            // Reproduce a stationary zoom where the original silently switches
            // decoder or the film tile throws. Neither old request may publish.
            for film in [false, true] {
                var zoom = try await importShot(source, recipe: selected)
                let url = document.url(for: zoom)
                let version = "synthetic-preview"
                RAWDecoder.seedPreviewVersionForTesting(version, for: url)
                let preferences = document.preferences.values
                zoom.recipe[MobileCameraPrep.decodeStamp] = .string(RAWDecoder.cacheStamp(version: version,
                    useSystemLocalContrast: preferences.rawDecodeLocalContrast, sharpening: preferences.rawDecodeSharpening))
                zoom.recipe[MobileCameraPrep.baseline] = .double(-2)
                zoom.recipe[MobileCameraPrep.exposure] = .double(0.25)
                guard let slot = document.photos.firstIndex(where: { $0.id == zoom.id }) else {
                    throw MobileFailure.message("Missing detail fixture")
                }
                document.photos[slot] = zoom
                let request = document.libraryRenderRequestKey(zoom)
                let revision = document.libraryPreviewVersions[zoom.id, default: 0]
                let attempts = document.captureBrightnessFitAttempts
                let tile = MobileDetailTile(image: matched.image, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
                do {
                    _ = try await document.checkedDetail(zoom) { settings in
                        try require(settings[MobileInputColor.rawVersionKey] == .string(version), "Missing zoom version")
                        let actual = RAWDecoder.decode(url) { $0.decoderVersion }
                        guard actual != nil else {
                            throw MobileFailure.message("Synthetic DNG could not be decoded")
                        }
                        if film { throw MobileInputColor.DecoderChanged() }
                        return tile
                    }
                    throw MobileFailure.message("Published a stale native tile")
                } catch is MobileInputColor.DecoderChanged {}
                try require(document.libraryPreviewVersions[zoom.id, default: 0] > revision &&
                            document.libraryRenderRequestKey(zoom) != request && document.needsCameraBrightnessMatch(zoom),
                            "Zoom fallback did not refresh the preview request")
                let refreshed = try await document.renderLibraryDetail(zoom, fitEdge: 384, using: MobileEngine())
                guard let ready = document.libraryPhoto(withID: zoom.id) else { throw MobileFailure.message("Missing zoom edit") }
                try require(document.captureBrightnessFitAttempts == attempts + 1 &&
                            ready.recipe[MobileCameraPrep.exposure] == .double(0.25) &&
                            ready.recipe[MobileCameraPrep.baseline] != nil &&
                            !document.needsCameraBrightnessMatch(ready) && document.libraryPreviewURL(ready) == refreshed.cacheKey,
                            "Zoom fallback did not rebuild the fit once with manual EV intact")
                _ = try await document.checkedDetail(ready) { _ in tile }
            }
            evidence["editor"] = try await checkEditorBrightness(source: source, directory: temp.appendingPathComponent("editor"))
            evidence["passed"] = true
        } catch {
            evidence["passed"] = false
            evidence["error"] = error.localizedDescription
        }
        evidence["scope"] = "synthetic Bayer DNG, Metal reveal assets, finished file via actual Photos encoder, no physical sensor, PhotoKit write or personal data"
        try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]).write(to: report, options: .atomic)
    }

    /// Drive the editor through its file import, meter menu, ruler, clipboard,
    /// history and share export entry points. No PhotoKit writes.
    @MainActor private static func checkEditorBrightness(source: URL, directory: URL) async throws -> [String: Any] {
        let editor = MobileDocument(directory: directory)
        defer { editor.clearExport(); editor.closeEditor() }
        func require(_ condition: Bool, _ reason: String) throws {
            guard condition else { throw MobileFailure.message(reason) }
        }
        func settled(_ stage: String) async throws -> MobilePhoto {
            let deadline = ContinuousClock.now + .seconds(20)
            while editor.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard !editor.busy, editor.error == nil, editor.image != nil, let photo = editor.current,
                  editor.resolved["_draft"]?.boolValue != true, !editor.needsCameraBrightnessMatch(photo) else {
                throw MobileFailure.message("Unsettled editor at \(stage): \(editor.error ?? editor.previewStatus)")
            }
            return photo
        }
        await editor.importFiles([source, source], announceSuccess: false).value
        let first = try await settled("import")
        guard let baseline = first.recipe[MobileCameraPrep.baseline], let second = editor.photos.last,
              second.id != first.id else { throw MobileFailure.message("Missing fresh editor match or second import") }
        editor.setValues(["grain_active": .bool(false), "glare_active": .bool(false)])
        _ = try await settled("disable stochastic effects")
        guard let pixels = editor.image?.dataProvider?.data else { throw MobileFailure.message("Missing matched print") }
        editor.setDiscrete("_meter", .string(EditorMeter.original))
        let repeated = try await settled("reselect")
        let hits = await editor.meterCacheHits()
        try require(repeated.recipe[MobileCameraPrep.baseline] == baseline && hits.reference > 0 && hits.linear > 0,
                    "Re-selecting Original did not refit the same prepared inputs")

        guard let repeatedPixels = editor.image?.dataProvider?.data, (pixels as Data) == (repeatedPixels as Data) else {
            throw MobileFailure.message("Re-selecting Original changed the deterministic print")
        }
        let fits = editor.captureBrightnessFitAttempts
        editor.compareCanvas(true)
        try require(editor.showOriginal, "Comparison did not latch before WB")
        editor.beginParameterInteraction()
        for index in 0..<20 {
            editor.set("_temperature", .double(5410 + Double(index) * 10))
            try await Task.sleep(for: .milliseconds(8))
        }
        try require(!editor.showOriginal && editor.captureBrightnessFitAttempts == fits,
                    "WB invoked a transient fit or retained an obsolete comparison")
        editor.endParameterInteraction()
        let edited = try await settled("WB release")
        try require(editor.captureBrightnessFitAttempts == fits + 1 && edited.recipe["_temperature"] == .double(5600)
                    && edited.recipe[MobileCameraPrep.baseline] != nil && editor.original != nil,
                    "WB release must resolve exactly one final fit and comparison")
        editor.undo()
        let undone = try await settled("undo")
        try require(undone.recipe == repeated.recipe, "Undo did not restore the photo-local baseline")
        editor.redo()
        let restored = try await settled("redo")
        try require(restored.recipe == edited.recipe, "Redo changed the settled WB fit")

        editor.copySettings(edited, groups: [.camera])
        editor.select(second.id)
        try require(editor.pasteSettings() == 1, "Could not paste WB during a selection change")
        try require(editor.current?.recipe[MobileCameraPrep.baseline] == nil, "Paste transferred the source fit")
        editor.select(first.id)
        editor.select(second.id)
        let pasted = try await settled("rapid selection")
        try require(pasted.id == second.id && pasted.recipe["_temperature"] == .double(5600)
                    && pasted.recipe[MobileCameraPrep.baseline] == edited.recipe[MobileCameraPrep.baseline],
                    "Paste or rapid selection published another recipe")
        editor.setDiscrete("_meter", .string(EditorMeter.manual))
        let manualFits = editor.captureBrightnessFitAttempts
        editor.beginParameterInteraction()
        editor.set("_tint", .double(2))
        editor.endParameterInteraction()
        let manual = try await settled("manual WB")
        try require(manual.recipe[MobileCameraPrep.baseline] == nil && editor.captureBrightnessFitAttempts == manualFits,
                    "Manual metering unexpectedly fitted a WB edit")
        editor.setDiscrete("_meter", .string(EditorMeter.original))
        _ = try await settled("restore original meter")
        editor.beginParameterInteraction()
        editor.set("_tint", .double(3))
        editor.export(.jpeg)
        let exported = try await settled("export during gesture")
        guard exported.recipe["_tint"] == .double(3), exported.recipe[MobileCameraPrep.baseline] != nil,
              let output = editor.exportedFiles.first, let file = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceCreateImageAtIndex(file, 0, nil) != nil else {
            throw MobileFailure.message("Export lost the final WB edit or did not produce a JPEG")
        }
        return ["referenceHits": hits.reference, "linearHits": hits.linear,
                "decoder": editor.resolved[MobileInputColor.rawVersionKey]?.stringValue ?? "unknown",
                "fitAttempts": editor.captureBrightnessFitAttempts]
    }

    /// A 384×256 Bayer mosaic with a deliberate baseline-exposure offset.
    /// TIFF/DNG tags and samples are generated in process, not a camera file.
    static func syntheticBayerDNG() -> Data {
        let width = 384, height = 256
        typealias Tag = (kind: UInt16, count: UInt32, value: Data)
        var tags: [UInt16: Tag] = [:]
        func bytes<T: FixedWidthInteger>(_ x: T) -> Data {
            withUnsafeBytes(of: x.littleEndian) { Data($0) }
        }
        func long(_ tag: UInt16, _ v: UInt32) { tags[tag] = (4, 1, bytes(v)) }
        func shorts(_ tag: UInt16, _ v: UInt16...) {
            tags[tag] = (3, UInt32(v.count), v.reduce(into: Data()) { $0.append(bytes($1)) })
        }
        func octets(_ tag: UInt16, _ v: UInt8...) { tags[tag] = (1, UInt32(v.count), Data(v)) }
        func text(_ tag: UInt16, _ v: String) {
            let s = Data(v.utf8) + Data([0]); tags[tag] = (2, UInt32(s.count), s)
        }
        func rationals(_ tag: UInt16, signed: Bool = false, _ v: Int32...) {
            tags[tag] = (signed ? 10 : 5, UInt32(v.count / 2), v.reduce(into: Data()) { $0.append(bytes($1)) })
        }
        long(254, 0); long(256, UInt32(width)); long(257, UInt32(height))
        shorts(258, 16); shorts(259, 1); shorts(262, 32803)
        text(271, "Silverphase"); text(272, "Synthetic RGGB")
        long(273, 0); shorts(274, 1); shorts(277, 1)
        long(278, UInt32(height)); long(279, UInt32(width * height * 2)); shorts(284, 1)
        shorts(33421, 2, 2); octets(33422, 0, 1, 1, 2)
        octets(50706, 1, 4, 0, 0); octets(50707, 1, 1, 0, 0); text(50708, "Silverphase Synthetic RGGB")
        octets(50710, 0, 1, 2); shorts(50711, 1); long(50717, 16383)
        rationals(50721, signed: true, 6780,10000, -1400,10000, -850,10000, -2980,10000, 9930,10000, 1120,10000, -570,10000, 1850,10000, 5320,10000)
        rationals(50728, 1,2, 1,1, 2,3); rationals(50730, signed: true, 2,1); shorts(50778, 21)

        let extrasBase = 8 + 2 + tags.count * 12 + 4
        let firstStrip = extrasBase + tags.values.reduce(0) { $0 + ($1.value.count > 4 ? $1.value.count : 0) }
        long(273, UInt32(firstStrip))
        var result = Data([0x49,0x49,42,0,8,0,0,0]) + bytes(UInt16(tags.count))
        var extras = Data()
        for (tag, entry) in tags.sorted(by: { $0.key < $1.key }) {
            result += bytes(tag) + bytes(entry.kind) + bytes(entry.count)
            if entry.value.count <= 4 { result += entry.value + Data(count: 4 - entry.value.count) }
            else {
                result += bytes(UInt32(extrasBase + extras.count)); extras += entry.value
            }
        }
        result += bytes(UInt32(0)) + extras
        let gains = [2,4,4,3]
        for y in 0..<height {
            for x in 0..<width {
                let signal = 520 + Int((pow(Double(x) / Double(width - 1), 1.35) * 720).rounded())
                    + Int((Double(y) / Double(height - 1) * 240).rounded())
                result += bytes(UInt16(signal * gains[(y % 2) * 2 + x % 2] / 4))
            }
        }
        return result
    }

    @MainActor static func run() async {
        let folder = URL.temporaryDirectory.appendingPathComponent("Camera-Look-Checks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = URL.documentsDirectory.appendingPathComponent("camera-look-report.json")
        var checks: [String] = []
        var maximumReferenceDifference = 0
        var diffusionDifferences: [String: Int] = [:]
        var timings: [String: [Double]] = [:]
        var environment: [String: Any] = ["os": ProcessInfo.processInfo.operatingSystemVersionString,
            "thermalStateAtStart": ProcessInfo.processInfo.thermalState.rawValue,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled]
        do {
            func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
                if !condition() { throw MobileFailure.message(message) }
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let inputLevels = (1...100).map { Double($0) / 125 }
            let videoSummary = try MobileCameraExposureSummary.make(inputLevels, aspect: 4.0 / 3)
            let halfRaw = try MobileCameraExposureSummary.make(inputLevels.map { $0 * 0.5 }, aspect: 3.0 / 4)
            let uniform = MobileCameraExposureSummary.compare(raw: halfRaw, video: videoSummary)
            try require(abs((uniform["medianEV"] as? Double ?? 10) + 1) < 0.000001 &&
                        uniform["consistentWithUniformGain"] as? Bool == true, "Exposure probe lost the direction of a one-stop input difference")
            let curvedRaw = try MobileCameraExposureSummary.make(inputLevels.map { pow($0, 1.8) }, aspect: 4.0 / 3)
            try require(MobileCameraExposureSummary.compare(raw: curvedRaw, video: videoSummary)["consistentWithUniformGain"] as? Bool == false,
                        "Exposure probe called a tone-curve difference a constant gain")
            let wrongAspect = try MobileCameraExposureSummary.make(inputLevels, aspect: 16.0 / 9)
            try require(MobileCameraExposureSummary.compare(raw: wrongAspect, video: videoSummary)["status"] as? String == "different_field_of_view", "Mismatched frame coverage accepted")
            let black = try MobileCameraExposureSummary.make([0, 0, 0], aspect: 4.0 / 3)
            try require(MobileCameraExposureSummary.compare(raw: black, video: black)["status"] as? String == "insufficient_midtones", "Black input produced a calibration")
            checks.append("input exposure diagnostic distinguishes signed scalar EV from tone curves, rejects field-of-view mismatch and unusable black frames; applies no correction")

            let sampleMixing = try checkColorSampleContract()
            checks.append("colour sample layout/permutation invariance for negative/B&W/slide/CineStill; old photo-render lattice mixing reproduced (max16bit=\(sampleMixing)); saved params/results preserved")

            try checkReplacementContract()
            checks.append("native replacement rejects invalid inputs transactionally, copies borrowed pixels and retains old results")
            let small = try makeFrame(width: 48, height: 32, serial: 1)
            let mailbox = MobileCameraLookFrames()
            for _ in 0..<20 { mailbox.store(small.buffer, rotation: 0) }
            let held = mailbox.latest()!
            mailbox.clear()
            try require(held.serial == 20 && mailbox.latest() == nil, "Frame mailbox is not latest-only")
            try require(CVPixelBufferGetWidth(held.buffer) == 48, "Acquired video frame was released early")
            checks.append("latest-only video mailbox and acquired-frame lifetime after clear")

            let firstGeneration = mailbox.beginConfiguration()
            try require(mailbox.latest() == nil && mailbox.currentGeneration() == firstGeneration, "Input change retained an old video frame")
            mailbox.store(small.buffer, rotation: 0)
            try require(mailbox.latest()?.generation == firstGeneration && held.generation == 0,
                        "Input generations do not preserve acquired-frame identity")
            checks.append("physical/portrait input configuration clears queued frame and advances generation; acquired old frame identity stays immutable")

            let source = folder.appendingPathComponent("source.tiff")
            try writeFrame(small, to: source)
            let preview = MobileCameraLookEngine(), reference = MobileEngine()
            let films = ["kodak_portra_400", "ilford_hp5_plus_400", "kodak_ektachrome_100"]
            var kept: MobileCameraLookResult?
            var keptBytes: Data?
            var comparisons = 0
            for film in films {
                var modeOutputs = Set<Data>()
                for meter in MobileMeteringMode.allCases {
                    let recipe = MobileCameraRecipe(filmID: film, metering: meter, diffusion: .off)
                    let live = try await preview.render(small, angle: 0, mirrored: false, recipe: recipe, longEdge: 640)
                    let intent = try MobileCameraLookEngine.intent(recipe)
                    let developed = try await reference.render(url: source, recipe: intent, megapixels: 0.01)
                    let expected = try await reference.cameraDisplayP3(developed.image)
                    try require(live.image.width == expected.width && live.image.height == expected.height, "Video/file dimensions differ")
                    let difference = maxDifference(live.image, expected)
                    maximumReferenceDifference = max(maximumReferenceDifference, difference)
                    try require(difference <= 1, "Video/file colour mismatch for \(film)/\(meter.rawValue): \(difference) counts")
                    modeOutputs.insert(pixelData(live.image))
                    if kept == nil { kept = live; keptBytes = pixelData(live.image) }
                    comparisons += 1
                }
                try require(modeOutputs.count >= 3, "Metering modes did not affect the actual native preview")
            }
            try require(comparisons == films.count * MobileMeteringMode.allCases.count, "Missing colour/meter reference comparisons")
            checks.append("21 native preview vs file/develop comparisons: negative/B&W/slide and all seven metering modes")

            // Same-size, same-recipe consecutive frames must re-meter and
            // invalidate the tier source/negative, not silently reuse either.
            let changed = try makeFrame(width: 48, height: 32, serial: 3, highlight: true)
            let changedSource = folder.appendingPathComponent("changed.tiff")
            try writeFrame(changed, to: changedSource)
            for meter in MobileMeteringMode.allCases {
                let recipe = MobileCameraRecipe(filmID: films[0], metering: meter, diffusion: .glimmerglass)
                for (frame, file) in [(small, source), (changed, changedSource), (small, source)] {
                    let live = try await preview.render(frame, angle: 0, mirrored: false, recipe: recipe, longEdge: 640)
                    let developed = try await reference.render(url: file, recipe: MobileCameraLookEngine.intent(recipe), megapixels: 0.01)
                    let expected = try await reference.cameraDisplayP3(developed.image)
                    let difference = maxDifference(live.image, expected)
                    maximumReferenceDifference = max(maximumReferenceDifference, difference)
                    try require(difference <= 1, "Stream replacement retained old pixels/meter for \(meter.rawValue): \(difference)")
                }
            }
            checks.append("21 alternating source replacements vs file/develop: all seven exposure choices, diffusion, return to original frame")

            // An asymmetric frame catches a row flip and front mirroring while
            // using the same full-frame preparation as production.
            let rotated = try await preview.render(small, angle: 90, mirrored: false,
                recipe: MobileCameraRecipe(filmID: films[0], metering: .custom), longEdge: 640)
            try require(rotated.image.width == 32 && rotated.image.height == 48, "Video preview quarter-turn dimensions")
            let ordinary = try await preview.render(small, angle: 0, mirrored: false,
                recipe: MobileCameraRecipe(filmID: films[0], metering: .custom), longEdge: 640)
            let mirrored = try await preview.render(small, angle: 0, mirrored: true,
                recipe: MobileCameraRecipe(filmID: films[0], metering: .custom), longEdge: 640)
            try require(pixelData(ordinary.image) != pixelData(mirrored.image), "Front mirror was ignored")
            checks.append("actual native video render quarter-turn and front-mirror preparation")

            let brightScene = try makeFrame(width: 640, height: 480, serial: 2, highlight: true)
            for reduced in [false, true] {
                let budget = MobileCameraLookBudget(reducedPower: reduced)
                let offRecipe = MobileCameraRecipe(filmID: films[0], metering: .custom, diffusion: .off)
                let off = try await preview.render(brightScene, angle: 0, mirrored: false, recipe: offRecipe, longEdge: budget.longEdge)
                for family in MobileDiffusionFilter.allCases where family != .off {
                    let recipe = MobileCameraRecipe(filmID: films[0], metering: .custom, diffusion: family)
                    let on = try await preview.render(brightScene, angle: 0, mirrored: false, recipe: recipe, longEdge: budget.longEdge)
                    let difference = maxDifference(off.image, on.image)
                    diffusionDifferences[family.rawValue + (reduced ? "-reduced" : "-normal")] = difference
                    try require(difference > 16, "Native diffusion did not visibly affect preview: \(family.rawValue), reduced=\(reduced)")
                }
            }
            checks.append("all four actual native diffusion families remain active at normal and reduced-power resolutions")

            // Interleaved old/new paths use the same recipe, resolution and
            // warm engine setup. Timings are observations, never a flaky gate.
            let baseline = MobileCameraLookEngine(reusesSession: false)
            let benchmarkRecipe = MobileCameraRecipe(filmID: films[0], metering: .custom, diffusion: .glimmerglass)
            for edge in [640, 480] {
                for iteration in 0..<8 {
                    let arms: [(String, MobileCameraLookEngine)] = iteration.isMultiple(of: 2)
                        ? [("open", baseline), ("stream", preview)] : [("stream", preview), ("open", baseline)]
                    var outputs: [CGImage] = []
                    for (name, renderer) in arms {
                        let start = ProcessInfo.processInfo.systemUptime
                        let result = try await renderer.render(brightScene, angle: 0, mirrored: false,
                                                              recipe: benchmarkRecipe, longEdge: edge)
                        if iteration >= 2 {
                            timings["\(name)-\(edge)", default: []].append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                        }
                        outputs.append(result.image)
                    }
                    try require(maxDifference(outputs[0], outputs[1]) == 0, "Streaming optimization changed pixels at \(edge)px")
                }
            }
            await baseline.close()
            checks.append("interleaved reopened/streaming warm renders at 640/480px retain identical pixels")

            // Hold the metering source fixed while changing display tiers.
            // Include a strong halation stock and changing highlight scenes;
            // compare a fresh session against the streamed session at each tier.
            let detailed = try makeFrame(width: 1280, height: 960, serial: 7, highlight: true)
            let changedDetailed = try makeFrame(width: 1280, height: 960, serial: 8)
            let fresh = MobileCameraLookEngine(reusesSession: false)
            for film in ["kodak_portra_400", "cinestill_800t"] {
                let recipe = MobileCameraRecipe(filmID: film, metering: .center_weighted)
                for source in [detailed, changedDetailed, detailed] {
                    let large = try await preview.render(source, angle: 0, mirrored: false, recipe: recipe, longEdge: 640)
                    let reduced = try await preview.render(source, angle: 0, mirrored: false, recipe: recipe, longEdge: 480)
                    try require(large.image.width == 640 && reduced.image.width == 480, "Native display resolution was reduced unexpectedly")
                    try require(large.exposureEV != nil && large.exposureEV == reduced.exposureEV, "Native exposure changed with display resolution")
                    let independent = try await fresh.render(source, angle: 0, mirrored: false, recipe: recipe, longEdge: 480)
                    try require(maxDifference(reduced.image, independent.image) == 0, "Streamed halation/exposure differs from a fresh session")
                }
            }
            await fresh.close()
            checks.append("640/480 display tiers share unchanged metering on 1280px inputs; Portra/CineStill highlight scenes match fresh-session halation and exposure")

            let unusedMeterControl = MobileCameraLookEngine(forcesUnusedMeter: true)
            let manualRecipe = MobileCameraRecipe(filmID: films[0], metering: .custom)
            for iteration in 0..<8 {
                let arms: [(String, MobileCameraLookEngine)] = iteration.isMultiple(of: 2)
                    ? [("manual-unused-meter-640", unusedMeterControl), ("manual-skip-meter-640", preview)]
                    : [("manual-skip-meter-640", preview), ("manual-unused-meter-640", unusedMeterControl)]
                var results: [MobileCameraLookResult] = []
                for (name, renderer) in arms {
                    let start = ProcessInfo.processInfo.systemUptime
                    let result = try await renderer.render(changedDetailed, angle: 0, mirrored: false, recipe: manualRecipe, longEdge: 640)
                    if iteration >= 2 { timings[name, default: []].append((ProcessInfo.processInfo.systemUptime - start) * 1000) }
                    try require(result.exposureEV == nil, "Auto exposure off applied a meter correction")
                    results.append(result)
                }
                try require(maxDifference(results[0].image, results[1].image) == 0, "Skipping unused metering changed manual-exposure pixels")
            }
            await unusedMeterControl.close()
            checks.append("manual exposure skips unused 1280px meter analysis without changing pixels or applying an exposure correction; interleaved timing control")

            // SDR highlight energy is not a RAW scene estimate. Reproduce the
            // previous +4 EV input reconstruction as a control, with identical
            // film/PSF/meter/output settings; quantify the halo outside the light.
            let restoredHeadroom = MobileCameraLookEngine(headroomForChecks: 4)
            for mode in [MobileMeteringMode.custom, .balanced] {
                let recipe = MobileCameraRecipe(filmID: "cinestill_800t", metering: mode)
                let recorded = try await preview.render(brightScene, angle: 0, mirrored: false, recipe: recipe, longEdge: 640)
                let boosted = try await restoredHeadroom.render(brightScene, angle: 0, mirrored: false, recipe: recipe, longEdge: 640)
                try require(recorded.exposureEV == boosted.exposureEV, "SDR headroom policy changed the actual meter")
                try require(maxDifference(recorded.image, boosted.image) > 16, "CineStill headroom control did not exercise highlight amplification")
                try require(haloRed(recorded.image) < haloRed(boosted.image), "SDR policy did not reduce amplified red halo outside the source")
                let still = try MobileProcessContract.wire(recipe.values.merging(["film_stock": .string("cinestill_800t")]) { _, new in new }, aspect: 4.0 / 3)
                try require(recipe.values["halation_headroom_ev"] == nil && still["halation_headroom_ev"]?.doubleValue == 4,
                            "Video policy leaked into saved camera recipe")
                try require(still["halation_active"]?.boolValue == true && still["halation_amount"]?.doubleValue == 1,
                            "Video fix modified physical halation capability")
            }
            await restoredHeadroom.close()
            checks.append("CineStill SDR input policy reduces reconstructed red halo in manual/balanced modes with identical meter EV, preserving captured recipe and still headroom/halation")

            let defaultsName = "Camera-Look-Preferences-" + UUID().uuidString
            let defaults = UserDefaults(suiteName: defaultsName)!
            defer { defaults.removePersistentDomain(forName: defaultsName) }
            try require(MobileCameraPreviewMode.initial(in: defaults) == .approximate, "Default is not fluent approximate preview")
            defaults.set(false, forKey: "mobile.camera.filmPreview")
            try require(MobileCameraPreviewMode.initial(in: defaults) == .system, "Old disabled preview was lost")
            defaults.set(MobileCameraPreviewMode.native.rawValue, forKey: MobileCameraPreviewMode.key)
            try require(MobileCameraPreviewMode.initial(in: defaults) == .native, "Explicit native preference was lost")
            let migrationName = "Camera-Look-Migration-" + UUID().uuidString
            let migration = UserDefaults(suiteName: migrationName)!
            defer { migration.removePersistentDomain(forName: migrationName) }
            migration.set(MobileCameraPreviewMode.native.rawValue, forKey: MobileCameraPreviewMode.key)
            try require(MobileCameraPreviewMode.initial(in: migration) == .approximate &&
                        migration.string(forKey: MobileCameraPreviewMode.key) == MobileCameraPreviewMode.approximate.rawValue,
                        "Existing experimental native choice did not migrate to accepted approximate default")
            migration.set(MobileCameraPreviewMode.native.rawValue, forKey: MobileCameraPreviewMode.key)
            try require(MobileCameraPreviewMode.initial(in: migration) == .native, "Default migration overwrites later explicit choice")
            migration.removePersistentDomain(forName: migrationName)
            migration.set(MobileCameraPreviewMode.system.rawValue, forKey: MobileCameraPreviewMode.key)
            try require(MobileCameraPreviewMode.initial(in: migration) == .system, "Default migration overrides explicit preview off")
            checks.append("default approximate mode, legacy off migration and explicit native preference use an isolated defaults suite")

            let fast = MobileCameraFastLookEngine()
            for i in 0...128 {
                let coordinate = Float(i) / 128
                let value = MobileCameraLookDomain.value(coordinate)
                try require(abs(MobileCameraLookDomain.coordinate(value) - coordinate) < 0.00001, "Linear HDR shaper does not round-trip")
            }
            let hdr = try makeHDRFrame()
            var maximumApproximateRMSE = 0.0
            for film in films + ["cinestill_800t"] {
                let recipe = MobileCameraRecipe(filmID: film, metering: .custom)
                for fixture in [small, hdr] {
                    let approximate = try await fast.render(fixture, angle: 0, mirrored: false, recipe: recipe, longEdge: 960)
                    let direct = try await fast.directColorReference(fixture, recipe: recipe)
                    let error = colorRMSE(approximate.image, direct)
                    maximumApproximateRMSE = max(maximumApproximateRMSE, error)
                    try require(error < 0.005, "Approximate LUT colour differs from direct pointwise engine: \(film), RMSE=\(error)")
                }
            }
            let hdrRecipe = MobileCameraRecipe(filmID: films[0], metering: .custom)
            let hdrApproximation = try await fast.render(hdr, angle: 0, mirrored: false, recipe: hdrRecipe, longEdge: 960)
            let hdrDirect = try await fast.directColorReference(hdr, recipe: hdrRecipe)
            let hdrClipped = try await fast.directColorReference(hdr, recipe: hdrRecipe, clampAtWhite: true)
            try require(colorRMSE(hdrApproximation.image, hdrDirect) < colorRMSE(hdrClipped, hdrDirect),
                        "HDR table does not improve over clipping exposed light at SDR white")
            checks.append("linear 49-cubed HDR table vs direct native colour samples for four film families, shadow/HDR shaper round-trip and no premature white clipping; max RGB RMSE=\(maximumApproximateRMSE)")

            var changedInput = small
            changedInput.generation = 7
            let processedInput = try await fast.render(changedInput, angle: 0, mirrored: false, recipe: hdrRecipe, longEdge: 960)
            let nativeInput = try await preview.render(changedInput, angle: 0, mirrored: false, recipe: hdrRecipe, longEdge: 640)
            try require(processedInput.sourceGeneration == 7 && nativeInput.sourceGeneration == 7,
                        "Processed preview discarded input generation")
            let oldInput = MobileCameraLookResult(image: processedInput.image, recipe: hdrRecipe, sourceSerial: 999, sourceGeneration: 6)
            try require(!MobileCameraPreviewTransition.canReveal(mode: .approximate, unavailable: false, result: oldInput,
                        recipe: hdrRecipe, frozenGeneration: 6, currentGeneration: 7), "Transition revealed stale input with a newer serial")
            try require(!MobileCameraPreviewTransition.canReveal(mode: .approximate, unavailable: false, result: nil,
                        recipe: hdrRecipe, frozenGeneration: 6, currentGeneration: 7), "Transition revealed unprocessed raw preview")
            try require(MobileCameraPreviewTransition.canReveal(mode: .approximate, unavailable: false, result: processedInput,
                        recipe: hdrRecipe, frozenGeneration: 6, currentGeneration: 7), "Transition cannot reveal processed new camera input")
            try require(!MobileCameraPreviewTransition.canReveal(mode: .native, unavailable: false, result: processedInput,
                        recipe: MobileCameraRecipe(filmID: films[1]), frozenGeneration: 6, currentGeneration: 7), "Transition accepted old recipe")
            try require(MobileCameraPreviewTransition.canReveal(mode: .system, unavailable: false, result: nil,
                        recipe: hdrRecipe, frozenGeneration: 6, currentGeneration: 7), "System preview transition waits for film processing")
            checks.append("lens/portrait transition releases only matching processed new-generation frames; stale, missing and wrong-recipe images cannot reveal raw video")
            // Restore the HDR frame used by the cache ownership comparison.
            _ = try await fast.render(hdr, angle: 0, mirrored: false, recipe: hdrRecipe, longEdge: 960)
            let warmCount = await fast.tableBuildCount
            let warmPixels = pixelData(hdrApproximation.image)
            await fast.close(keepingColorTables: true)
            let resumedFast = try await fast.render(hdr, angle: 0, mirrored: false, recipe: hdrRecipe, longEdge: 960)
            let resumedBuildCount = await fast.tableBuildCount
            try require(resumedBuildCount == warmCount && pixelData(resumedFast.image) == warmPixels,
                        "Returning from capture rebuilt or changed a retained colour table")
            // Cache two films and revisit the first without rebaking, then
            // confirm the third evicts only the least recently used film.
            for film in [films[1], films[0], films[2], films[0]] {
                _ = try await fast.render(small, angle: 0, mirrored: false,
                    recipe: MobileCameraRecipe(filmID: film, metering: .custom), longEdge: 960)
            }
            let afterLRU = await fast.tableBuildCount
            try require(afterLRU == resumedBuildCount + 2, "Colour table cache does not preserve the recently used film")
            checks.append("capture suspension releases engine/work buffers while retaining immutable tables; two-film LRU avoids rebuilds and preserves pixels")

            let fastOff = try await fast.render(brightScene, angle: 0, mirrored: false,
                recipe: MobileCameraRecipe(filmID: films[0], metering: .custom), longEdge: 640)
            let frozenFast = pixelData(fastOff.image)
            for reduced in [false, true] {
                for family in MobileDiffusionFilter.allCases where family != .off {
                    let off = try await fast.render(brightScene, angle: 0, mirrored: false,
                        recipe: MobileCameraRecipe(filmID: films[0], metering: .custom), longEdge: reduced ? 400 : 640)
                    let on = try await fast.render(brightScene, angle: 0, mirrored: false,
                        recipe: MobileCameraRecipe(filmID: films[0], metering: .custom, diffusion: family), longEdge: reduced ? 400 : 640)
                    try require(maxDifference(off.image, on.image) > 16, "Approximate diffusion inactive: \(family)")
                }
            }
            // Strength affects both renderers. The fast path applies bloom
            // before lookup, so changing it must not bake another table.
            let lowStrength = MobileCameraRecipe(filmID: films[0], metering: .custom, diffusion: .black_pro_mist,
                                          diffusionStrength: 0.125)
            var highStrength = lowStrength
            highStrength.diffusionStrength = 1.5
            let fastLow = try await fast.render(brightScene, angle: 0, mirrored: false, recipe: lowStrength, longEdge: 480)
            let tableCount = await fast.tableBuildCount
            let fastHigh = try await fast.render(brightScene, angle: 0, mirrored: false, recipe: highStrength, longEdge: 480)
            let afterStrength = await fast.tableBuildCount
            try require(maxDifference(fastLow.image, fastHigh.image) > 16 && tableCount == afterStrength,
                        "Approximate diffusion strength was ignored or rebuilt the film table")
            let nativeLow = try await preview.render(brightScene, angle: 0, mirrored: false, recipe: lowStrength, longEdge: 480)
            let nativeHigh = try await preview.render(brightScene, angle: 0, mirrored: false, recipe: highStrength, longEdge: 480)
            try require(maxDifference(nativeLow.image, nativeHigh.image) > 16, "Native diffusion strength was ignored")
            checks.append("diffusion strength changes native and approximate pixels without rebaking colour")
            var meterOutputs = Set<Data>()
            for mode in MobileMeteringMode.allCases {
                let output = try await fast.render(small, angle: 0, mirrored: false,
                    recipe: MobileCameraRecipe(filmID: films[0], metering: mode), longEdge: 640)
                meterOutputs.insert(pixelData(output.image))
            }
            try require(meterOutputs.count >= 3, "Approximate metering selections ignored")
            let fastRecipe = MobileCameraRecipe(filmID: films[0], metering: .custom, diffusion: .glimmerglass)
            for i in 0..<10 {
                let start = ProcessInfo.processInfo.systemUptime
                _ = try await fast.render(brightScene, angle: 0, mirrored: false, recipe: fastRecipe, longEdge: 960)
                if i >= 2 { timings["approximate-960", default: []].append((ProcessInfo.processInfo.systemUptime - start) * 1000) }
            }
            for film in films.dropFirst() {
                _ = try await fast.render(small, angle: 90, mirrored: true,
                    recipe: MobileCameraRecipe(filmID: film), longEdge: 960)
            }
            await fast.close()
            try require(pixelData(fastOff.image) == frozenFast, "Approximate freeze changed after renders/shutdown")
            fast.workGate.setActive(false)
            var fastCancelled = false
            do { _ = try await fast.render(small, angle: 0, mirrored: false, recipe: fastRecipe, longEdge: 960) }
            catch is CancellationError { fastCancelled = true }
            try require(fastCancelled, "Inactive approximate preview submitted work")
            checks.append("approximate GPU preview: film families, seven exposure choices, four bloom families at both budgets, freeze lifetime, cancellation and warm timings")

            guard let kept, let keptBytes else { throw MobileFailure.message("No retained preview frame") }
            let frozen = kept.snapshot(for: kept.recipe)
            try require(frozen != nil && pixelData(frozen!) == keptBytes, "Shutter snapshot is not the processed frame")
            try require(kept.snapshot(for: MobileCameraRecipe(filmID: films[1])) == nil, "Shutter accepted a stale film recipe")
            await preview.close(); await reference.close()
            try require(pixelData(frozen!) == keptBytes, "Later renders or renderer shutdown mutated the frozen frame")
            checks.append("processed shutter freeze retains identical owned pixels across later renders/shutdown; stale recipes reject")

            preview.workGate.setActive(false)
            var cancelled = false
            do { _ = try await preview.render(small, angle: 0, mirrored: false, recipe: kept.recipe, longEdge: 640) }
            catch is CancellationError { cancelled = true }
            try require(cancelled, "Inactive preview submitted a frame")
            preview.workGate.setActive(true)
            let resumed = try await preview.render(small, angle: 0, mirrored: false, recipe: kept.recipe, longEdge: 640)
            try require(pixelData(resumed.image) == keptBytes, "Preview restart changed the look")
            await preview.close()
            checks.append("inactive cancellation and restart preserve the same native look")
            environment["thermalStateAtEnd"] = ProcessInfo.processInfo.thermalState.rawValue
            try writeReport(report, passed: true, checks: checks, referenceDifference: maximumReferenceDifference,
                            diffusionDifferences: diffusionDifferences, timings: timings, environment: environment, error: nil)
        } catch {
            try? writeReport(report, passed: false, checks: checks, referenceDifference: maximumReferenceDifference,
                             diffusionDifferences: diffusionDifferences, timings: timings, environment: environment, error: error.localizedDescription)
        }
    }
    private static func checkColorSampleContract() throws -> Int {
        guard let device = MTLCreateSystemDefaultDevice(),
              let resources = Bundle.main.url(forResource: "engine", withExtension: nil, subdirectory: StockCatalog.resourceDirectory),
              let engine = spk_engine_create(resources.path, Unmanaged.passUnretained(device as AnyObject).toOpaque()) else {
            throw MobileFailure.message("Cannot create independent colour-sample engine")
        }
        defer { spk_engine_destroy(engine) }
        func require(_ value: Bool, _ message: String) throws { if !value { throw MobileFailure.message(message) } }
        let count = 63
        let palette: [[Float]] = (0..<count).map { i in
            [Float(i * 37 % count) / 62, Float((i * 19 + 3) % count) / 62, Float((i * 11 + 7) % count) / 62]
        }
        let permutation = (0..<count).map { $0 * 17 % count }
        func open(_ order: [Int], width: Int, json: String) throws -> OpaquePointer {
            let samples = order.flatMap { palette[$0] }
            let session = samples.withUnsafeBufferPointer { p -> OpaquePointer? in
                var image = spk_image(data: p.baseAddress, width: UInt32(width), height: UInt32(count / width), channels: 3)
                return spk_open(engine, &image, json, nil)
            }
            guard let session else { throw MobileFailure.message(String(cString: spk_last_error(engine))) }
            return session
        }
        func pixels(_ result: spk_result) -> [[UInt16]] {
            (0..<count).map { i in
                let p = result.rgba16! + (i / Int(result.width) * Int(result.row_stride_px) + i % Int(result.width)) * 4
                return [p[0], p[1], p[2], p[3]]
            }
        }
        func params(_ session: OpaquePointer) throws -> String {
            var reply: UnsafeMutablePointer<CChar>?
            guard spk_get_params(session, &reply) == SPK_OK, let reply else { throw MobileFailure.message("Cannot read sample parameters") }
            defer { spk_string_free(reply) }
            return String(cString: reply)
        }
        var legacyDifference = 0
        for film in ["kodak_portra_400", "ilford_hp5_plus_400", "kodak_ektachrome_100", "cinestill_800t"] {
            var values = try MobileCameraFastLookEngine.colorIntent(filmID: film)
            // The helper must enforce independence even with normal camera
            // metering, spatial filtering and geometry in the source session.
            values["auto_exposure"] = .bool(true)
            values["camera_diffusion_active"] = .bool(true)
            values["geometry_rotation_deg"] = .double(8)
            let json = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
            let original = try open(Array(0..<count), width: 7, json: json)
            let reordered = try open(permutation, width: 7, json: json)
            let reshaped = try open(Array(0..<count), width: 63, json: json)
            defer { spk_session_release(original); spk_session_release(reordered); spk_session_release(reshaped) }
            var documentBefore = spk_result(), documentAfter = spk_result()
            defer { spk_result_free(&documentBefore); spk_result_free(&documentAfter) }
            func ownedPixels(_ result: spk_result) -> [UInt16] {
                var value: [UInt16] = []
                for y in 0..<Int(result.height) { for x in 0..<Int(result.width) {
                    let p = result.rgba16! + (y * Int(result.row_stride_px) + x) * 4
                    value += [p[0], p[1], p[2], p[3]]
                } }
                return value
            }
            try require(spk_render(original, "full", &documentBefore) == SPK_OK, "Cannot establish cached document negative before colour sampling")
            let documentPixels = ownedPixels(documentBefore)
            let before = try params(original)
            var first = spk_result(), second = spk_result(), third = spk_result()
            defer { spk_result_free(&first); spk_result_free(&second); spk_result_free(&third) }
            try require(spk_render_color_samples(original, &first) == SPK_OK && first.width == 7 && first.height == 9,
                        "Independent sample render failed")
            let kept = pixels(first)
            try require(spk_render_color_samples(reordered, &second) == SPK_OK && spk_render_color_samples(reshaped, &third) == SPK_OK,
                        "Permuted/reshaped sample render failed")
            try require(zip(pixels(second), permutation).allSatisfy { $0.0 == kept[$0.1] }, "Colour samples depend on adjacent colours: \(film)")
            try require(pixels(third) == kept && pixels(first) == kept, "Colour samples depend on chart aspect or retained pixels changed: \(film)")
            try require(try params(original) == before, "Colour sampling mutated saved photo parameters")
            try require(spk_reprint(original, "full", &documentAfter) == SPK_OK && documentAfter.negative_was_cached != 0,
                        "Colour sampling invalidated the document's cached negative")
            try require(ownedPixels(documentAfter) == documentPixels && ownedPixels(documentBefore) == documentPixels,
                        "Colour sampling changed the source/document render or retained texture")
            if film == "kodak_portra_400" {
                // Reproduce the old baker: halation/diffusion off, but normal
                // DIR diffusion and scanner sharpening still mix lattice cells.
                values["auto_exposure"] = .bool(false); values["camera_diffusion_active"] = .bool(false)
                values["geometry_rotation_deg"] = .double(0); values["halation_active"] = .bool(false)
                values["extended_dynamic_range"] = .bool(false)
                values["input_color_space"] = .string("sRGB"); values["input_cctf_decoding"] = .bool(true)
                let legacyJSON = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
                let a = try open(Array(0..<count), width: 7, json: legacyJSON)
                let b = try open(permutation, width: 7, json: legacyJSON)
                defer { spk_session_release(a); spk_session_release(b) }
                var left = spk_result(), right = spk_result()
                defer { spk_result_free(&left); spk_result_free(&right) }
                try require(spk_render(a, "full", &left) == SPK_OK && spk_render(b, "full", &right) == SPK_OK, "Legacy chart reproduction failed")
                let lp = pixels(left), rp = pixels(right)
                for i in 0..<count { for c in 0..<3 { legacyDifference = max(legacyDifference, abs(Int(rp[i][c]) - Int(lp[permutation[i]][c]))) } }
                try require(legacyDifference > 16, "Legacy spatial-mixing control was not exercised")
            }
        }
        return legacyDifference
    }

    private static func checkReplacementContract() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let resources = Bundle.main.url(forResource: "engine", withExtension: nil, subdirectory: StockCatalog.resourceDirectory),
              let engine = spk_engine_create(resources.path, Unmanaged.passUnretained(device as AnyObject).toOpaque())
        else { throw MobileFailure.message("Cannot create streaming contract engine") }
        defer { spk_engine_destroy(engine) }
        func require(_ value: Bool, _ message: String) throws { if !value { throw MobileFailure.message(message) } }
        let width = 32, height = 24
        let values = (0..<(width * height * 4)).map { Float($0 % 4 == 3 ? 1 : 0.18) }
        let changed = (0..<(width * height * 4)).map { Float($0 % 4 == 3 ? 1 : 0.025 + Double($0 % 29) / 70) }
        guard let buffer = device.makeBuffer(bytes: values, length: values.count * 4, options: .storageModeShared),
              let replacement = device.makeBuffer(bytes: changed, length: changed.count * 4, options: .storageModeShared),
              let reference = device.makeBuffer(bytes: changed, length: changed.count * 4, options: .storageModeShared)
        else { throw MobileFailure.message("Cannot create streaming contract buffers") }
        let json = #"{"input_color_space":"ProPhoto RGB","input_cctf_decoding":false,"grain_active":false,"glare_active":false,"product_defaults":true}"#
        var input = spk_device_image(buffer: Unmanaged.passUnretained(buffer as AnyObject).toOpaque(), width: UInt32(width), height: UInt32(height), channels: 4)
        guard let session = spk_open_device(engine, &input, json, nil) else { throw MobileFailure.message("Cannot open contract frame") }
        defer { spk_session_release(session) }
        func render(_ session: OpaquePointer) throws -> spk_result {
            var out = spk_result()
            guard spk_render(session, "full", &out) == SPK_OK else { throw MobileFailure.message(String(cString: spk_last_error(engine))) }
            return out
        }
        func bytes(_ result: spk_result) -> Data { Data(bytes: result.rgba16!, count: Int(result.row_stride_px * result.height) * 8) }
        var invalid = spk_result()
        try require(spk_render_viewfinder(session, 0, &invalid) == SPK_ERR_INVALID_ARG &&
                    spk_render_viewfinder(session, 1601, &invalid) == SPK_ERR_INVALID_ARG, "Invalid viewfinder size accepted")
        var first = try render(session)
        defer { spk_result_free(&first) }
        let before = bytes(first)
        try require(spk_replace_device_frame(session, nil) == SPK_ERR_INVALID_ARG, "Null replacement accepted")
        input.width += 1
        try require(spk_replace_device_frame(session, &input) == SPK_ERR_INVALID_ARG, "Wrong dimensions accepted")
        input.width -= 1; input.channels = 2
        try require(spk_replace_device_frame(session, &input) == SPK_ERR_INVALID_ARG, "Wrong channels accepted")
        var unchanged = try render(session)
        defer { spk_result_free(&unchanged) }
        try require(bytes(unchanged) == before, "Rejected replacement changed the source")
        input.channels = 4; input.buffer = Unmanaged.passUnretained(replacement as AnyObject).toOpaque()
        try require(spk_replace_device_frame(session, &input) == SPK_OK, "Valid replacement failed")
        memset(replacement.contents(), 0, replacement.length)
        input.buffer = Unmanaged.passUnretained(reference as AnyObject).toOpaque()
        guard let expectedSession = spk_open_device(engine, &input, json, nil) else { throw MobileFailure.message("Cannot open independent stream reference") }
        defer { spk_session_release(expectedSession) }
        var actual = try render(session), expected = try render(expectedSession)
        defer { spk_result_free(&actual); spk_result_free(&expected) }
        try require(bytes(actual) == bytes(expected) && bytes(actual) != before, "Replacement retained borrowed input or stale exposure/source")
        try require(bytes(first) == before, "Source replacement mutated a retained result")
    }

    private static func makeHDRFrame() throws -> MobileCameraLookFrame {
        var buffer: CVPixelBuffer?
        let width = 24, height = 16
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_128RGBAFloat, nil, &buffer) == kCVReturnSuccess,
              let buffer else { throw MobileFailure.message("Cannot make floating HDR fixture") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!
        let levels: [Float] = [0.001, 0.004, 0.02, 0.08, 0.184, 0.5, 1.2, 3.5]
        for y in 0..<height { for x in 0..<width {
            let pixel = (base + y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: Float.self) + x * 4
            pixel[0] = levels[x % levels.count]
            pixel[1] = levels[(x / levels.count + y) % levels.count]
            pixel[2] = levels[(x + y * 3) % levels.count]
            pixel[3] = 1
        } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.linearSRGB)!, .shouldPropagate)
        return MobileCameraLookFrame(buffer: buffer, rotation: 0, serial: 10)
    }

    private static func colorRMSE(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width && a.height == b.height else { return .infinity }
        return pixelData(a).withUnsafeBytes { ap in pixelData(b).withUnsafeBytes { bp in
            let left = ap.bindMemory(to: UInt16.self), right = bp.bindMemory(to: UInt16.self)
            var sum = 0.0
            for y in 0..<a.height { for x in 0..<a.width { for c in 0..<3 {
                let delta = (Double(left[y * a.bytesPerRow / 2 + x * 4 + c]) - Double(right[y * b.bytesPerRow / 2 + x * 4 + c])) / 65535
                sum += delta * delta
            } } }
            return sqrt(sum / Double(a.width * a.height * 3))
        } }
    }

    private static func makeFrame(width: Int, height: Int, serial: UInt64, highlight: Bool = false) throws -> MobileCameraLookFrame {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer else { throw MobileFailure.message("Cannot allocate synthetic video frame") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height { for x in 0..<width {
            let pixel = base + y * stride + x * 4
            if highlight {
                let bright = abs(x - width / 2) < width / 24 && abs(y - height / 2) < height / 16
                pixel[0] = bright ? 255 : 18; pixel[1] = bright ? 255 : 24; pixel[2] = bright ? 255 : 32
            } else {
                pixel[0] = UInt8(12 + (x * 181 / width + y * 19 / height) % 230)
                pixel[1] = UInt8(10 + y * 220 / height)
                pixel[2] = UInt8(8 + x * 236 / width)
            }
            pixel[3] = 255
        } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, CGColorSpace(name: CGColorSpace.sRGB)!, .shouldPropagate)
        return MobileCameraLookFrame(buffer: buffer, rotation: 0, serial: serial)
    }
    private static func writeFrame(_ frame: MobileCameraLookFrame, to url: URL) throws {
        let buffer = frame.buffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: stride * height)
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw MobileFailure.message("Cannot create reference video fixture") }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MobileFailure.message("Cannot finish reference fixture") }
    }
    private static func haloRed(_ image: CGImage) -> Double {
        let data = pixelData(image)
        return data.withUnsafeBytes { bytes in
            let pixels = bytes.bindMemory(to: UInt16.self)
            var red = 0.0
            let cx = image.width / 2, cy = image.height / 2
            for y in max(0, cy - image.height / 5)..<min(image.height, cy + image.height / 5) {
                for x in max(0, cx - image.width / 5)..<min(image.width, cx + image.width / 5) {
                    if abs(x - cx) <= image.width / 20 && abs(y - cy) <= image.height / 12 { continue }
                    red += Double(pixels[y * image.bytesPerRow / 2 + x * 4])
                }
            }
            return red
        }
    }
    private static func pixelData(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }
    private static func maxDifference(_ a: CGImage, _ b: CGImage) -> Int {
        guard a.width == b.width, a.height == b.height else { return Int.max }
        let left = pixelData(a), right = pixelData(b)
        guard left.count == right.count else { return Int.max }
        return left.withUnsafeBytes { ap in right.withUnsafeBytes { bp in
            zip(ap.bindMemory(to: UInt16.self), bp.bindMemory(to: UInt16.self))
                .map { abs(Int($0) - Int($1)) }.max() ?? 0
        } }
    }
    private static func writeReport(_ url: URL, passed: Bool, checks: [String], referenceDifference: Int,
                                    diffusionDifferences: [String: Int], timings: [String: [Double]], environment: [String: Any], error: String?) throws {
        var object: [String: Any] = ["passed": passed, "checks": checks,
            "maxVideoVsFileDifference16Bit": referenceDifference, "interleavedWarmRenderMilliseconds": timings, "environment": environment, "nativeDiffusionDifferences16Bit": diffusionDifferences,
            "scope": "synthetic native video/file colour, metering, diffusion and processed-freeze checks; no real camera, RAW equivalence, frame-rate or thermal acceptance"]
        if let error { object["error"] = error }
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]).write(to: url, options: .atomic)
    }
}
#endif
