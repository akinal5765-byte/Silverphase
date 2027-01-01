import AVFoundation
#if SILVERPHASE_APP
import AVKit
#endif
import AVKit
import CoreImage
import ImageIO
import OSLog
import SwiftUI

enum MobileCaptureFormat: String, Sendable {
    case proRAW = "ProRAW", bayer = "RAW", heic = "HEIC", jpeg = "JPEG"
    var fileExtension: String {
        switch self {
        case .proRAW, .bayer: "dng"
        case .heic: "heic"
        case .jpeg: "jpg"
        }
    }
}

enum MobileFrontFraming: String, CaseIterable, Sendable {
    case portrait = "3:4", landscape = "4:3", square = "1:1"

    var aspect: CGFloat {
        switch self {
        case .portrait: 3.0 / 4.0
        case .landscape: 4.0 / 3.0
        case .square: 1
        }
    }

    @available(iOS 26, *)
    var deviceAspect: AVCaptureDevice.AspectRatio {
        // The front sensor's native axes are transposed relative to the
        // upright viewfinder and the orientation-corrected photo.
        switch self {
        case .portrait: .ratio4x3
        case .landscape: .ratio3x4
        case .square: .ratio1x1
        }
    }
}

enum MobileCameraLens: String, Identifiable, Sendable {
    case ultraWide, wide, wide35, wideCrop, wideCrop3, telephoto, telephotoCrop8, front

    var id: Self { self }
    /// `@MainActor` because two of the lens names are copy; the rest are
    /// magnifications, which do not translate.
    @MainActor var title: String {
        switch self {
        case .ultraWide: T("Ultra Wide", "超广角", "超廣角")
        case .wide: "1×"
        case .wide35: "35 mm"
        case .wideCrop: "2×"
        case .wideCrop3: "3×"
        case .telephoto: T("Telephoto", "长焦", "長焦")
        case .telephotoCrop8: "8×"
        case .front: T("Front", "前置", "前置")
        }
    }
    var transitionValue: Double? {
        switch self {
        case .wide: 1
        case .wide35: 35
        case .wideCrop: 2
        case .wideCrop3: 3
        case .telephoto: 4
        case .telephotoCrop8: 8
        default: nil
        }
    }

    var physicalLens: Self {
        switch self {
        case .wideCrop, .wideCrop3, .wide35: .wide
        case .telephotoCrop8: .telephoto
        default: self
        }
    }

    func findDevice() -> AVCaptureDevice? {
        switch self {
        case .ultraWide: AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide, .wide35, .wideCrop, .wideCrop3: AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .telephoto, .telephotoCrop8: AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        case .front: Self.squareFrontCamera() ?? AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
    }

    private static func squareFrontCamera() -> AVCaptureDevice? {
        guard #available(iOS 26, *) else { return nil }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInTrueDepthCamera, .builtInWideAngleCamera],
            mediaType: .video, position: .front
        )
            .devices.first { device in
                device.formats.contains {
                    !$0.supportedMaxPhotoDimensions.isEmpty &&
                        $0.supportedDynamicAspectRatios.contains(MobileFrontFraming.portrait.deviceAspect)
                }
            }
    }

}

struct MobileCameraConfiguration: @unchecked Sendable {
    // The view uses device only to create the system rotation coordinator.
    let device: AVCaptureDevice
    let selectedLens: MobileCameraLens
    let format: MobileCaptureFormat
    let aspect: CGFloat
    let photoAspect: CGFloat
    let photoMegapixels: Double
    let frontFraming: MobileFrontFraming?
    let availableFrontFramings: [MobileFrontFraming]
    let rearLenses: [MobileCameraLens]
    let lensTitles: [MobileCameraLens: String]
    let alternateLenses: [MobileCameraLens: MobileCameraLens]
    let hasFrontCamera: Bool
    let hasPortraitCamera: Bool
    let apertureSession = UUID()
    let apertureStops: [Float]
    var aperture: Float?
    var flashModes: [AVCaptureDevice.FlashMode]
}

// Session and output operations are serialized on queue. The main actor uses
// the session only to connect its preview layer and observe notifications.
final class MobileStillCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
#if SILVERPHASE_APP
    let lookFrames = MobileCameraLookFrames()

    @MainActor func lookGeometry() -> (angle: CGFloat, mirrored: Bool) {
        (previewLayer?.connection?.videoRotationAngle ?? 0, previewLayer?.connection?.isVideoMirrored == true)
    }
#endif
    @MainActor var horizonCaptureAngle: CGFloat? { rotation?.videoRotationAngleForHorizonLevelCapture }
    @MainActor var hasLivePreview: Bool { previewLayer?.isPreviewing == true }
    @MainActor private var rotation: AVCaptureDevice.RotationCoordinator?
    @MainActor private weak var previewLayer: AVCaptureVideoPreviewLayer?
    @MainActor private var previewDeviceID: String?
    private let queue = DispatchQueue(label: "silverphase.camera")
    private var output = AVCapturePhotoOutput()
    private var previewOutput: AVCaptureVideoDataOutput?
    private var previewBuffer: CVPixelBuffer?
    private var previewBufferRotation: CGFloat = 0
    private var previewFrameCount = 0
    private let freezeQueue = DispatchQueue(label: "silverphase.camera.freeze", qos: .userInitiated)
    private lazy var previewContext = CIContext(options: [.cacheIntermediates: false])
    private var captureDelegate: StillCaptureDelegate?
    private var input: AVCaptureDeviceInput?
    private var activeLens: MobileCameraLens?
    private var aperture: Float?
    private var focusRequest = 0
    private var portraitCapture = false
    private var prefersRAW = MobileCameraRecipe.defaultPrefersRAW
    private var prefers12MP = MobileCameraRecipe.defaultPrefers12MP
    private var supportsWideCrop = false
    private lazy var devices: [MobileCameraLens: AVCaptureDevice] = Dictionary(uniqueKeysWithValues:
        [MobileCameraLens.ultraWide, .wide, .telephoto, .front].compactMap { lens in
            lens.findDevice().map { (lens, $0) }
        }
    )

    override init() { super.init() }

    @MainActor func attachPreview(_ layer: AVCaptureVideoPreviewLayer, device: AVCaptureDevice) -> AVCaptureDevice.RotationCoordinator {
        detachPreview()
        layer.session = session
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        previewLayer = layer
        previewDeviceID = device.uniqueID
        rotation = coordinator
        return coordinator
    }

    @MainActor func hasAttachedPreview(for device: AVCaptureDevice) -> Bool {
        previewDeviceID == device.uniqueID && previewLayer?.session === session
    }

    @MainActor func detachPreview() {
        previewLayer?.session = nil
        previewLayer = nil
        previewDeviceID = nil
        rotation = nil
    }

    // Retain the frame and the viewfinder geometry together. Render it off
    // the capture queue so the first use of Core Image cannot delay the shutter.
    @MainActor func snapshotPreview() async -> CIImage? {
        let angle = previewLayer?.connection?.videoRotationAngle ?? 0
        let mirrored = previewLayer?.connection?.isVideoMirrored == true
        return await withCheckedContinuation { continuation in
            queue.async {
                guard let buffer = self.previewBuffer else {
                    continuation.resume(returning: nil)
                    return
                }
                let radians = -(angle - self.previewBufferRotation) * .pi / 180
                var image = CIImage(cvPixelBuffer: buffer).transformed(by: CGAffineTransform(rotationAngle: radians))
                image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                if mirrored { image = image.oriented(.upMirrored) }
                continuation.resume(returning: image)
            }
        }
    }

    @MainActor func freezePreview() async -> CGImage? {
        guard let image = await snapshotPreview() else { return nil }
        return await renderFreeze(image)
    }

    func renderFreeze(_ image: CIImage) async -> CGImage? {
        await withCheckedContinuation { continuation in
            freezeQueue.async {
                let scale = min(1, 1280 / max(image.extent.width, image.extent.height))
                let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                continuation.resume(returning: self.previewContext.createCGImage(scaled, from: scaled.extent))
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard output === previewOutput, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        previewBuffer = buffer
        previewBufferRotation = connection.videoRotationAngle
        previewFrameCount = min(previewFrameCount + 1, 3)
#if SILVERPHASE_APP
        lookFrames.store(buffer, rotation: connection.videoRotationAngle,
                         sensorISO: input.map { Double($0.device.iso) },
                         sensorDuration: input.map { CMTimeGetSeconds($0.device.exposureDuration) })
#endif
    }

    func hasSettledPreview() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.previewOutput == nil || self.previewFrameCount >= 3)
            }
        }
    }

    func start(lens: MobileCameraLens, portrait: Bool, prefersRAW: Bool, prefers12MP: Bool,
               frontFraming: MobileFrontFraming = .portrait) async throws -> MobileCameraConfiguration {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    self.prefers12MP = prefers12MP
                    self.prefersRAW = prefersRAW
                    let rampsZoom = self.session.isRunning && !portrait && !self.portraitCapture &&
                        self.activeLens?.physicalLens == lens.physicalLens && self.activeLens != lens
                    let device: AVCaptureDevice
                    if portrait {
                        device = try self.startPortrait(lens: lens)
                    } else {
                        device = try self.configure(lens: lens, portrait: false)
                        try self.startConfiguredDevice(lens: lens, device: device, frontFraming: frontFraming, rampsZoom: rampsZoom)
                    }
#if SILVERPHASE_APP
                    // Same queue as the video delegate. Old physical-output
                    // callbacks are rejected by output identity; zoom frames
                    // from this configuration remain live throughout the ramp.
                    self.lookFrames.beginConfiguration()
#endif
                    if rampsZoom {
                        self.finishZoom(lens: lens, request: self.focusRequest,
                                        attempts: 20, continuation: continuation)
                    } else {
                        continuation.resume(returning: self.currentConfiguration(device: device))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func updateCapturePreferences(prefersRAW: Bool, prefers12MP: Bool) async -> (format: MobileCaptureFormat, megapixels: Double, flashModes: [AVCaptureDevice.FlashMode])? {
        await withCheckedContinuation { continuation in
            queue.async {
                self.prefersRAW = prefersRAW
                self.prefers12MP = prefers12MP
                guard self.session.isRunning, let device = self.input?.device else {
                    continuation.resume(returning: nil)
                    return
                }
                let format = self.captureFormat()
                continuation.resume(returning: (format, self.estimatedCaptureMegapixels(device: device, format: format),
                                                self.supportedFlashModes(on: device)))
                self.prepareHighResolutionCapture(on: device, format: format)
            }
        }
    }

    private func finishZoom(lens: MobileCameraLens, request: Int, attempts: Int,
                            continuation: CheckedContinuation<MobileCameraConfiguration, any Error>) {
        queue.asyncAfter(deadline: .now() + .milliseconds(30)) {
            guard self.focusRequest == request, self.session.isRunning, let device = self.input?.device else {
                continuation.resume(throwing: CancellationError())
                return
            }
            if device.isRampingVideoZoom, attempts > 0 {
                self.finishZoom(lens: lens, request: request, attempts: attempts - 1, continuation: continuation)
                return
            }
            do {
                // Set the exact final factor before deriving the available RAW format.
                try self.applyControls(lens: lens, device: device)
                continuation.resume(returning: self.currentConfiguration(device: device))
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    func stop() {
        queue.async {
            self.focusRequest += 1
            if self.session.isRunning { self.session.stopRunning() }
            self.previewBuffer = nil
#if SILVERPHASE_APP
            self.lookFrames.clear()
#endif
            self.previewFrameCount = 0
        }
    }

    private func portraitDevices(for lens: MobileCameraLens) -> [AVCaptureDevice] {
        let position: AVCaptureDevice.Position = lens == .front ? .front : .back
        let types: [AVCaptureDevice.DeviceType] = position == .front
            ? [.builtInTrueDepthCamera]
            : [.builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera]
        return types.compactMap { AVCaptureDevice.default($0, for: .video, position: position) }
            .filter { device in
                position == .front || device.formats.contains { !$0.supportedVideoZoomRangesForDepthDataDelivery.isEmpty }
            }
    }

    private func startPortrait(lens: MobileCameraLens) throws -> AVCaptureDevice {
        var candidates = portraitDevices(for: lens)
        // Keep the current graph across zoom selections and session resumes.
        // On first entry prefer the triple device, but preserve the old dual
        // path on hardware where the triple photo configuration lacks depth.
        if portraitCapture, let current = input?.device,
           let index = candidates.firstIndex(where: { $0.uniqueID == current.uniqueID }) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        var lastError: Error = MobileFailure.message(TDetached(
            "The current lens or capture configuration does not support portrait depth.",
            "当前镜头或拍摄配置不支持人像深度。", "目前鏡頭或拍攝設定檔不支援人像深度。"))
        for candidate in candidates {
            do {
                let device = try configure(lens: lens, portrait: true, portraitDevice: candidate)
                guard output.isDepthDataDeliveryEnabled else { continue }
                try startConfiguredDevice(lens: lens, device: device, frontFraming: .portrait, rampsZoom: false)
                return device
            } catch { lastError = error }
        }
        throw lastError
    }

    private func startConfiguredDevice(lens: MobileCameraLens, device: AVCaptureDevice,
                                       frontFraming: MobileFrontFraming, rampsZoom: Bool) throws {
        if lens == .front, !portraitCapture {
            try configureFrontFraming(frontFraming, device: device)
        }
        if !session.isRunning {
            if !portraitCapture, let dimensions = maximumImmediatePhotoDimensions(for: device) {
                output.maxPhotoDimensions = dimensions
            }
#if !SILVERPHASE_APP
            let log = Logger(subsystem: "com.silverphase.editor", category: "LockedCamera")
            log.notice("Capture graph configured, starting session")
#endif
            session.startRunning()
#if !SILVERPHASE_APP
            log.notice("Session start returned, running: \(self.session.isRunning)")
#endif
        }
        guard session.isRunning else { throw MobileFailure.message(TDetached("The camera could not be started", "无法启动相机", "無法啟動相機")) }
        try applyControls(lens: lens, device: device, rampsZoom: rampsZoom)
    }

    private func configure(lens: MobileCameraLens, portrait: Bool,
                           portraitDevice: AVCaptureDevice? = nil) throws -> AVCaptureDevice {
        guard let device = portrait ? portraitDevice : lens.physicalLens.findDevice() else {
            throw MobileFailure.message(TDetached("This device has no lens of that kind", "此设备没有所选镜头", "此設備沒有所選鏡頭"))
        }
        if input?.device.uniqueID != device.uniqueID || portraitCapture != portrait {
            let next = try AVCaptureDeviceInput(device: device)
            // Rebuild the still-photo graph while stopped. RAW and flash
            // capabilities belong to the new input and its photo output.
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            if session.outputs.contains(output) { session.removeOutput(output) }
            if let previewOutput { session.removeOutput(previewOutput) }
            previewOutput = nil
#if SILVERPHASE_APP
            lookFrames.clear()
#endif
            previewBuffer = nil
            previewFrameCount = 0
            if let input { session.removeInput(input) }
            input = nil
            activeLens = nil
            guard session.canAddInput(next) else {
                throw MobileFailure.message(TDetached("The lens could not be switched", "无法切换镜头", "無法切換鏡頭"))
            }
            session.addInput(next)
            if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
            let nextOutput = AVCapturePhotoOutput()
            guard session.canAddOutput(nextOutput) else {
                session.removeInput(next)
                throw MobileFailure.message(TDetached("The photo output could not be configured", "无法配置照片输出", "無法設定檔照片輸出"))
            }
            session.addOutput(nextOutput)
            if !portrait { nextOutput.maxPhotoQualityPrioritization = .quality }
            let frames = AVCaptureVideoDataOutput()
            frames.alwaysDiscardsLateVideoFrames = true
#if SILVERPHASE_APP
            frames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            frames.automaticallyConfiguresOutputBufferDimensions = false
            frames.deliversPreviewSizedOutputBuffers = true
#endif
            if session.canAddOutput(frames) {
                session.addOutput(frames)
#if !SILVERPHASE_APP
                // The preview layer presents the first frame. This output only supplies
                // transition snapshots and can come up after the viewfinder is live.
                if #available(iOS 26, *), frames.isDeferredStartSupported {
                    frames.isDeferredStartEnabled = true
                }
#endif
                if let connection = frames.connection(with: .video), connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
                frames.setSampleBufferDelegate(self, queue: queue)
                previewOutput = frames
            }
            if portrait {
                nextOutput.isDepthDataDeliveryEnabled = nextOutput.isDepthDataDeliverySupported
                if nextOutput.isDepthDataDeliveryEnabled && nextOutput.isPortraitEffectsMatteDeliverySupported {
                    nextOutput.isPortraitEffectsMatteDeliveryEnabled = true
                }
            } else if nextOutput.isAppleProRAWSupported {
                nextOutput.isAppleProRAWEnabled = true
            }
            output = nextOutput
            input = next
            portraitCapture = portrait
        }
        return device
    }

    private typealias PortraitZoom = MobilePortraitZoomPolicy.Choice<MobileCameraLens>

    private func portraitZoomChoices(on device: AVCaptureDevice) -> [PortraitZoom] {
        guard portraitCapture, output.isDepthDataDeliveryEnabled, device.position == .back else { return [] }
        let factors = [CGFloat(1)] + device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let constituents = device.constituentDevices
        guard factors.count == constituents.count else { return [] }
        let native = zip(constituents, factors).compactMap { constituent, factor -> PortraitZoom? in
            let lens: MobileCameraLens
            switch constituent.deviceType {
            case .builtInUltraWideCamera: lens = .ultraWide
            case .builtInWideAngleCamera: lens = .wide
            case .builtInTelephotoCamera: lens = .telephoto
            default: return nil
            }
            return PortraitZoom(lens: lens, factor: factor)
        }
        guard native.count == constituents.count else { return [] }
        return MobilePortraitZoomPolicy.choices(native: native, wide: .wide, wideCrop: .wideCrop,
            minimum: device.minAvailableVideoZoomFactor, maximum: device.maxAvailableVideoZoomFactor,
            depthRanges: device.activeFormat.supportedVideoZoomRangesForDepthDataDelivery)
    }

    private func validPortraitZoom(_ factor: CGFloat, device: AVCaptureDevice) -> Bool {
        output.isDepthDataDeliveryEnabled && MobilePortraitZoomPolicy.supports(factor,
            minimum: device.minAvailableVideoZoomFactor, maximum: device.maxAvailableVideoZoomFactor,
            depthRanges: device.activeFormat.supportedVideoZoomRangesForDepthDataDelivery)
    }

    private func applyControls(lens: MobileCameraLens, device: AVCaptureDevice, rampsZoom: Bool = false) throws {
        focusRequest += 1
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        var selectedLens = lens
        if portraitCapture {
            // Leave TrueDepth's existing front framing/zoom path unchanged.
            if lens != .front {
                guard let choice = MobilePortraitZoomPolicy.resolve(lens, preferred: .wide,
                        choices: portraitZoomChoices(on: device)),
                      validPortraitZoom(choice.factor, device: device) else {
                    throw MobileFailure.message(TDetached("The current lens does not support that focal length", "当前镜头不支持该焦段", "目前鏡頭不支援該焦段"))
                }
                selectedLens = choice.lens
                let zoom = choice.factor
                if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
                // AVFoundation can raise an Objective-C exception for factors
                // between discrete supported intervals. Never ramp over a gap.
                if device.videoZoomFactor != zoom { device.videoZoomFactor = zoom }
            }
        } else {
            if lens.physicalLens == .wide { supportsWideCrop = device.maxAvailableVideoZoomFactor >= 2 }
            let zoom: CGFloat?
            switch lens {
            case .wide35: zoom = zoomFor35mm(on: device)
            case .wideCrop, .telephotoCrop8: zoom = 2
            case .wideCrop3: zoom = 3
            default: zoom = 1
            }
            guard let zoom, (device.minAvailableVideoZoomFactor...device.maxAvailableVideoZoomFactor).contains(zoom) else {
                throw MobileFailure.message(TDetached("The current lens does not support that focal length", "当前镜头不支持该焦段", "目前鏡頭不支援該焦段"))
            }
            if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
            if device.videoZoomFactor != zoom {
                if rampsZoom { device.ramp(toVideoZoomFactor: zoom, withRate: 5) }
                else { device.videoZoomFactor = zoom }
            }
        }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        // Keep the selected stop across crops of the same physical camera.
        if activeLens?.physicalLens != selectedLens.physicalLens { aperture = nil }
        applyExposure(on: device)
        activeLens = selectedLens
    }

    private func zoomFor35mm(on device: AVCaptureDevice) -> CGFloat? {
        guard #available(iOS 26, *) else { return nil }
        let focalLength = device.nominalFocalLengthIn35mmFilm
        guard focalLength > 0, focalLength < 35 else { return nil }
        let zoom = 35 / CGFloat(focalLength)
        return (device.minAvailableVideoZoomFactor...device.maxAvailableVideoZoomFactor).contains(zoom) ? zoom : nil
    }

    private func lensTitles() -> [MobileCameraLens: String] {
        guard let wide = devices[.wide] else { return [:] }
        var titles: [MobileCameraLens: String] = [:]
        for lens in [MobileCameraLens.ultraWide, .telephoto] {
            guard let device = devices[lens] else { continue }
            let ratio: Double
            if #available(iOS 26, *), wide.nominalFocalLengthIn35mmFilm > 0, device.nominalFocalLengthIn35mmFilm > 0 {
                ratio = Double(device.nominalFocalLengthIn35mmFilm) / Double(wide.nominalFocalLengthIn35mmFilm)
            } else {
                let wideAngle = Double(wide.activeFormat.videoFieldOfView)
                let angle = Double(device.activeFormat.videoFieldOfView)
                guard wideAngle > 0, angle > 0 else { continue }
                ratio = tan(wideAngle * .pi / 360) / tan(angle * .pi / 360)
            }
            titles[lens] = lens == .telephoto && abs(ratio - 4) < 0.35
                ? "4×" : ratio.formatted(.number.precision(.fractionLength(0...1))) + "×"
        }
        return titles
    }

    private func supportsSensorCrop(_ device: AVCaptureDevice?, factor: CGFloat) -> Bool {
        guard let device, device.maxAvailableVideoZoomFactor >= factor else { return false }
        return device.formats.contains { format in
            format.videoMaxZoomFactor >= factor && (
                format.secondaryNativeResolutionZoomFactors.contains { abs($0 - factor) < 0.05 } ||
                format.supportedMaxPhotoDimensions.contains { Int64($0.width) * Int64($0.height) >= 40_000_000 }
            )
        }
    }

    private func configureFrontFraming(_ framing: MobileFrontFraming, device: AVCaptureDevice) throws {
        guard #available(iOS 26, *) else { return }
        let ratio = framing.deviceAspect
        if !device.activeFormat.supportedDynamicAspectRatios.contains(ratio) {
            let format = device.formats.filter {
                $0.supportedDynamicAspectRatios.contains(ratio) && !$0.supportedMaxPhotoDimensions.isEmpty
            }.max { lhs, rhs in
                let left = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
                let right = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
                return Int64(left.width) * Int64(left.height) < Int64(right.width) * Int64(right.height)
            }
            guard let format else { return }
            if session.isRunning { session.stopRunning() }
            try device.lockForConfiguration()
            device.activeFormat = format
            device.unlockForConfiguration()
        }
        guard device.dynamicAspectRatio != ratio else { return }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.setDynamicAspectRatio(ratio, completionHandler: nil)
    }

    private func currentConfiguration(device: AVCaptureDevice) -> MobileCameraConfiguration {
        let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        var lenses: [MobileCameraLens] = [.ultraWide, .wide, .wideCrop, .telephoto].filter {
            $0 == .wideCrop ? supportsWideCrop : devices[$0] != nil
        }
        // Normal wide crop capability is initialized by applyControls; depth
        // stops are a separate contract belonging only to the active virtual input.
        var titles = lensTitles()
        var alternates: [MobileCameraLens: MobileCameraLens] = [:]
        if devices[.wide].flatMap(zoomFor35mm(on:)) != nil { alternates[.wide] = .wide35 }
        if supportsSensorCrop(devices[.wide], factor: 3) { alternates[.wideCrop] = .wideCrop3 }
        if titles[.telephoto] == "4×", supportsSensorCrop(devices[.telephoto], factor: 2) {
            alternates[.telephoto] = .telephotoCrop8
        }
        if portraitCapture {
            let choices = portraitZoomChoices(on: device)
            lenses = choices.map(\.lens)
            titles = Dictionary(uniqueKeysWithValues: choices.map { choice in
                let magnification = Double(choice.factor * device.displayVideoZoomFactorMultiplier)
                return (choice.lens, magnification.formatted(.number.precision(.fractionLength(0...1))) + "×")
            })
            alternates = [:]
        }
        let format = captureFormat()
        prepareHighResolutionCapture(on: device, format: format)
        // The camera shows the still frame, not the dimensions of the active
        // video stream. Bayer/depth keep their existing format fallback.
        let stillDimensions = format != .bayer
            ? requestedPhotoDimensions(for: device, lowResolution: prefers12MP, portrait: portraitCapture) : nil
        let framingDimensions = stillDimensions ?? dimensions
        func landscapeAspect(_ dimensions: CMVideoDimensions) -> CGFloat {
            CGFloat(max(dimensions.width, dimensions.height)) / CGFloat(max(1, min(dimensions.width, dimensions.height)))
        }
        let aspect = landscapeAspect(dimensions)
        let photoAspect = landscapeAspect(framingDimensions)
        var availableFrontFramings: [MobileFrontFraming] = []
        var frontFraming: MobileFrontFraming?
        if #available(iOS 26, *), activeLens == .front, !portraitCapture {
            availableFrontFramings = MobileFrontFraming.allCases.filter { framing in
                device.formats.contains {
                    !$0.supportedMaxPhotoDimensions.isEmpty && $0.supportedDynamicAspectRatios.contains(framing.deviceAspect)
                }
            }
            frontFraming = availableFrontFramings.first { $0.deviceAspect == device.dynamicAspectRatio }
        }
        return MobileCameraConfiguration(device: device, selectedLens: activeLens ?? .wide, format: format, aspect: aspect, photoAspect: photoAspect,
            photoMegapixels: estimatedCaptureMegapixels(device: device, format: format),
            frontFraming: frontFraming, availableFrontFramings: availableFrontFramings,
            rearLenses: lenses,
            lensTitles: titles,
            alternateLenses: alternates,
            hasFrontCamera: devices[.front] != nil,
            hasPortraitCamera: activeLens.map { !portraitDevices(for: $0).isEmpty } == true,
            apertureStops: apertureStops(on: device), aperture: aperture,
            flashModes: supportedFlashModes(on: device))
    }

    private func supportedFlashModes(on device: AVCaptureDevice) -> [AVCaptureDevice.FlashMode] {
        device.hasFlash ? [.off, .auto, .on].filter(output.supportedFlashModes.contains) : [.off]
    }

    private func apertureStops(on device: AVCaptureDevice) -> [Float] {
        guard #available(iOS 27, *), !portraitCapture,
              device.isExposureModeSupported(.continuousAutoExposure),
              device.isExposureModeSupported(.custom) else { return [] }
        let format = device.activeFormat
        let low = format.minLensAperture, high = format.maxLensAperture
        guard low < high, supportsAperture(low, on: device), supportsAperture(high, on: device) else { return [] }
        // Recommended stops are ruler markings, not the set of allowed values.
        return Set(format.recommendedLensApertureStops.filter { $0 > low && $0 < high } + [low, high]).sorted()
    }

    private func supportsAperture(_ value: Float, on device: AVCaptureDevice) -> Bool {
        guard #available(iOS 27, *), !portraitCapture, value.isFinite, value > 0,
              device.isExposureModeSupported(.custom), device.isExposureModeSupported(.continuousAutoExposure)
        else { return false }
        let format = device.activeFormat
        return format.minLensAperture < format.maxLensAperture &&
            value >= format.minLensAperture && value <= format.maxLensAperture &&
            format.supportsExposureModeCustom(lensAperture: value, duration: AVCaptureDevice.autoExposureDuration,
                                              iso: AVCaptureDevice.autoISO)
    }

    // Called on the session queue with the device locked. A tap changes the
    // metering point, so restore aperture priority even after an AE/AF lock.
    private func applyExposure(on device: AVCaptureDevice, completion: (@Sendable (Bool) -> Void)? = nil) {
        if #available(iOS 27, *), let aperture, supportsAperture(aperture, on: device) {
            device.setExposureModeCustom(lensAperture: aperture, duration: AVCaptureDevice.autoExposureDuration,
                                         iso: AVCaptureDevice.autoISO) { _ in completion?(true) }
        } else {
            let automatic = aperture == nil
            aperture = nil
            let supported = device.isExposureModeSupported(.continuousAutoExposure)
            if supported { device.exposureMode = .continuousAutoExposure }
            completion?(automatic && supported)
        }
    }

    func currentLensAperture() async -> Float? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.input?.device.lensAperture)
            }
        }
    }

    func setAperture(_ stop: Float?, lens: MobileCameraLens) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard self.session.isRunning, !self.session.isInterrupted, self.activeLens == lens,
                      self.captureDelegate == nil, let device = self.input?.device else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    if let stop, !self.supportsAperture(stop, on: device) {
                        continuation.resume(returning: false)
                        return
                    }
                    self.aperture = stop
                    self.applyExposure(on: device) { applied in
                        continuation.resume(returning: applied)
                    }
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    func focus(at point: CGPoint, lens: MobileCameraLens, lock: Bool) {
        queue.async {
            guard self.activeLens == lens, let device = self.input?.device else { return }
            self.focusRequest += 1
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = point
                    self.applyExposure(on: device)
                }
                if lock { self.finishFocusLock(request: self.focusRequest, attempts: 10) }
            } catch {
                // The capture device can become unavailable during an interruption.
            }
        }
    }

    private func finishFocusLock(request: Int, attempts: Int) {
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
            guard self.focusRequest == request, self.session.isRunning, let device = self.input?.device else { return }
            if attempts > 0, device.isAdjustingFocus || device.isAdjustingExposure {
                self.finishFocusLock(request: request, attempts: attempts - 1)
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            } catch {
                // The capture device can become unavailable during an interruption.
            }
        }
    }

    private func maximumImmediatePhotoDimensions(for device: AVCaptureDevice, lowResolution: Bool = false) -> CMVideoDimensions? {
        let sizes = device.activeFormat.supportedMaxPhotoDimensions
            .filter { dimensions in
                // AVFoundation delivers this 24 MP mode only through deferred photo delivery.
                dimensions.width != 5712 || dimensions.height != 4284
            }
        func pixels(_ size: CMVideoDimensions) -> Int64 { Int64(size.width) * Int64(size.height) }
        if lowResolution {
            return sizes.filter { pixels($0) <= 13_000_000 }.max { pixels($0) < pixels($1) }
                ?? sizes.min { pixels($0) < pixels($1) }
        }
        return sizes.max { pixels($0) < pixels($1) }
    }

    private func captureFormat() -> MobileCaptureFormat {
        if prefersRAW && !portraitCapture {
            let rawFormats = output.availableRawPhotoPixelFormatTypes
            if rawFormats.contains(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) { return .proRAW }
            // AVFoundation validates both zoom factors even if Bayer is advertised.
            if let device = input?.device, !device.isRampingVideoZoom, device.videoZoomFactor == 1,
               output.connection(with: .video)?.videoScaleAndCropFactor == 1,
               rawFormats.contains(where: AVCapturePhotoOutput.isBayerRAWPixelFormat) { return .bayer }
        }
        return output.availablePhotoCodecTypes.contains(.hevc) ? .heic : .jpeg
    }

    private func requestedPhotoDimensions(for device: AVCaptureDevice, lowResolution: Bool,
                                          portrait: Bool) -> CMVideoDimensions? {
        let limit = output.maxPhotoDimensions
        guard !portrait, let dimensions = maximumImmediatePhotoDimensions(for: device, lowResolution: lowResolution),
              dimensions.width <= limit.width, dimensions.height <= limit.height else { return nil }
        return dimensions
    }

    // Estimate from the configured still path, not the video preview pixels.
    // Bayer and depth captures use the lower native still fallback.
    private func estimatedCaptureMegapixels(device: AVCaptureDevice, format: MobileCaptureFormat) -> Double {
        let dimensions = format == .bayer || portraitCapture
            ? maximumImmediatePhotoDimensions(for: device, lowResolution: true)
            : requestedPhotoDimensions(for: device, lowResolution: prefers12MP, portrait: false)
                ?? maximumImmediatePhotoDimensions(for: device, lowResolution: prefers12MP)
        guard let dimensions else { return prefers12MP ? 12 : 48 }
        return max(0.1, Double(dimensions.width) * Double(dimensions.height) / 1_000_000)
    }

    private func configurePhotoQuality(_ settings: AVCapturePhotoSettings, format: MobileCaptureFormat,
                                       device: AVCaptureDevice, portrait: Bool) {
        switch format {
        case .bayer:
            settings.photoQualityPrioritization = .speed
        case .proRAW, .heic, .jpeg:
            guard !portrait else { return }
            if let dimensions = requestedPhotoDimensions(for: device, lowResolution: prefers12MP, portrait: portrait) {
                settings.maxPhotoDimensions = dimensions
            }
            settings.photoQualityPrioritization = prefers12MP ? .balanced : output.maxPhotoQualityPrioritization
        }
    }

    private func prepareHighResolutionCapture(on device: AVCaptureDevice, format: MobileCaptureFormat) {
        guard !portraitCapture else { return }
        let settings: AVCapturePhotoSettings
        switch format {
        case .proRAW:
            guard let raw = output.availableRawPhotoPixelFormatTypes.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) else { return }
            settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
        case .heic, .jpeg:
            let codec: AVVideoCodecType = format == .heic ? .hevc : .jpeg
            guard output.availablePhotoCodecTypes.contains(codec) else { return }
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
        case .bayer:
            return
        }
        configurePhotoQuality(settings, format: format, device: device, portrait: false)
        guard Int64(settings.maxPhotoDimensions.width) * Int64(settings.maxPhotoDimensions.height) >= 40_000_000 else {
            if !output.preparedPhotoSettingsArray.isEmpty {
                output.setPreparedPhotoSettingsArray([], completionHandler: nil)
            }
            return
        }
        output.setPreparedPhotoSettingsArray([settings], completionHandler: nil)
    }

    @MainActor func capture(lens: MobileCameraLens, flash: AVCaptureDevice.FlashMode, portrait: Bool,
                            mirrored: Bool, pose: MobileCameraCapturePose? = nil,
                            displayCaptureAngle: CGFloat? = nil, location: MobileCaptureLocation? = nil) async throws -> (data: Data, format: MobileCaptureFormat, angle: CGFloat) {
        let angle: CGFloat?
        if let displayCaptureAngle { angle = displayCaptureAngle }
        else if #available(iOS 27, *), let pose {
            guard let rotation else { throw MobileFailure.message(TDetached("The capture orientation is not ready yet. Try again.", "相机拍摄方向尚未准备好，请重试。", "相機拍攝方向尚未準備好，請重試。")) }
            // Capture uses the physical pose latched at shutter press.
            // AVFoundation resolves the sensor's mounting; never infer capture
            // orientation from the rotating extension host or the preview layer.
            angle = rotation.videoRotationAngleRelative(toDeviceOrientation: pose.videoOrientation)
        } else {
            angle = rotation?.videoRotationAngleForHorizonLevelCapture
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.session.isRunning, !self.session.isInterrupted, self.activeLens == lens,
                      let device = self.input?.device, !device.isRampingVideoZoom,
                      let connection = self.output.connection(with: .video),
                      connection.isActive, self.captureDelegate == nil,
                      self.portraitCapture == portrait,
                      !portrait || (self.output.isDepthDataDeliveryEnabled &&
                        (lens == .front || (self.validPortraitZoom(device.videoZoomFactor, device: device) &&
                            self.portraitZoomChoices(on: device).contains {
                                $0.lens == lens && abs($0.factor - device.videoZoomFactor) < 0.00001
                            }))) else {
                    continuation.resume(throwing: MobileFailure.message(TDetached("The camera is not ready", "相机尚未准备好", "相機尚未準備好")))
                    return
                }
                if let angle {
                    if connection.isVideoRotationAngleSupported(angle) {
                        connection.videoRotationAngle = angle
                    } else if displayCaptureAngle != nil,
                              connection.isVideoRotationAngleSupported((angle / 90).rounded() * 90 == 360 ? 0 : (angle / 90).rounded() * 90) {
                        // Some still formats accept only the nearest quarter turn.
                        let quarter = (angle / 90).rounded() * 90
                        connection.videoRotationAngle = quarter == 360 ? 0 : quarter
                    } else if pose != nil || displayCaptureAngle != nil {
                        continuation.resume(throwing: MobileFailure.message(TDetached("The camera does not support this capture orientation.", "当前相机不支持本次拍摄方向。", "目前相機不支援本次拍攝方向。")))
                        return
                    }
                }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = mirrored
                }
                if flash == .on, !device.isFlashAvailable {
                    continuation.resume(throwing: MobileFailure.message(TDetached("The flash is unavailable. Turn it off and try again.", "闪光灯暂时不可用，请关闭闪光灯后重试", "閃光燈暫時不可用，請關閉閃光燈後重試")))
                    return
                }
                let format = self.captureFormat()
                let settings: AVCapturePhotoSettings
                switch format {
                case .proRAW, .bayer:
                    let formats = self.output.availableRawPhotoPixelFormatTypes
                    let raw = formats.first { format == .proRAW
                        ? AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                        : AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
                    }
                    guard let raw else {
                        continuation.resume(throwing: MobileFailure.message(TDetached("The camera does not support the selected RAW format", "当前相机不支持所选 RAW 格式", "目前相機不支援所選 RAW 格式")))
                        return
                    }
                    settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                case .heic, .jpeg:
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: format == .heic ? AVVideoCodecType.hevc : .jpeg])
                }
                if let location {
                    settings.metadata = [kCGImagePropertyGPSDictionary as String: location.gps]
                }
                self.configurePhotoQuality(settings, format: format, device: device, portrait: portrait)
                if portrait {
                    settings.isDepthDataDeliveryEnabled = true
                    settings.isPortraitEffectsMatteDeliveryEnabled = self.output.isPortraitEffectsMatteDeliveryEnabled
                }
                if self.output.supportedFlashModes.contains(flash) { settings.flashMode = flash }
                let appliedAngle = connection.videoRotationAngle
                let delegate = StillCaptureDelegate(format: format, lens: lens, requested: settings.maxPhotoDimensions) { result in
                    self.queue.async {
                        self.captureDelegate = nil
                        continuation.resume(with: result.map { (data: $0, format: format, angle: appliedAngle) })
                    }
                }
                self.captureDelegate = delegate
                self.output.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }
}

private extension MobileCameraCapturePose {
    var videoOrientation: AVCaptureVideoOrientation {
        switch self {
        case .portrait: .portrait
        case .landscapeLeft: .landscapeLeft
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeRight: .landscapeRight
        }
    }
}

private final class StillCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    let format: MobileCaptureFormat
    let lens: MobileCameraLens
    let requested: CMVideoDimensions
#if DEBUG
    private let submittedAt = ProcessInfo.processInfo.systemUptime
#endif
    let finish: @Sendable (Result<Data, Error>) -> Void
    private var data: Data?
    private var processingError: Error?

    init(format: MobileCaptureFormat, lens: MobileCameraLens, requested: CMVideoDimensions,
         finish: @escaping @Sendable (Result<Data, Error>) -> Void) {
        self.format = format
        self.lens = lens
        self.requested = requested
        self.finish = finish
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { processingError = error; return }
        guard photo.isRawPhoto == (format == .proRAW || format == .bayer) else { return }
        data = photo.fileDataRepresentation()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let error = error ?? processingError { finish(.failure(error)) }
        else if let data, !data.isEmpty {
#if DEBUG
            let size = format == .proRAW || format == .bayer ? resolvedSettings.rawPhotoDimensions : resolvedSettings.photoDimensions
            let elapsed = ProcessInfo.processInfo.systemUptime - submittedAt
            Logger(subsystem: "com.silverphase.editor", category: "Camera")
                .notice("Captured \(self.lens.rawValue, privacy: .public) \(self.format.rawValue, privacy: .public): requested \(self.requested.width)x\(self.requested.height), delivered \(size.width)x\(size.height), AVFoundation and file serialization \(elapsed, format: .fixed(precision: 3)) s")
#endif
            finish(.success(data))
        }
        else {
            let raw = resolvedSettings.rawPhotoDimensions
            let processed = resolvedSettings.photoDimensions
            Logger(subsystem: "com.silverphase.editor", category: "Camera")
                .error("Missing original for \(self.lens.rawValue, privacy: .public) \(self.format.rawValue, privacy: .public); resolved RAW \(raw.width)x\(raw.height), processed \(processed.width)x\(processed.height)")
            finish(.failure(MobileFailure.message(TDetached("The camera did not return an original", "相机未返回原片", "相機未返回原片"))))
        }
    }
}

struct MobileCameraPreview: UIViewRepresentable {
    let camera: MobileStillCamera
    let device: AVCaptureDevice
    @Binding var previewAngle: CGFloat
    @Binding var previewing: Bool
    let mirrored: Bool
    let hardwareShutterEnabled: Bool
    let shutter: () -> Void
    let canAdjustExposure: Bool
    let exposureRotation: Double
    let rearSelfieChanged: (Bool) -> Void
    let focusDevicePoint: CGPoint?
    let focusProjection: (CGPoint, CGPoint?) -> Void
    let focus: (CGPoint, CGPoint, Bool) -> Void
    let adjustExposure: (CGFloat?) -> Void

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.installGestures()
        view.shutter = shutter
        let captureInteraction = AVCaptureEventInteraction { [weak view] event in
            if event.phase == .ended { view?.shutter?() }
        }
        captureInteraction.isEnabled = hardwareShutterEnabled
        view.addInteraction(captureInteraction)
        view.captureInteraction = captureInteraction
        view.previewLayer.videoGravity = .resizeAspectFill
        let rotation = camera.attachPreview(view.previewLayer, device: device)
        view.rotation = rotation
        view.mirrored = mirrored
        view.rearSelfieChanged = rearSelfieChanged
#if SILVERPHASE_APP
        if #available(iOS 27.1, *) {
            view.observeRearCameraDirection(device)
        }
#endif
        view.orientationChanged = { angle in
            if previewAngle != angle { previewAngle = angle }
        }
        view.updateConnectionOrientation()
        view.previewObservation = view.previewLayer.observe(\.isPreviewing, options: [.initial, .new]) { [weak view] _, change in
            guard change.newValue != nil else { return }
            Task { @MainActor in
                guard let view, view.previewLayer.session != nil else { return }
                // The notification may have been queued before backgrounding
                // or while a restart was underway. Read the current layer.
                let value = view.previewLayer.isPreviewing
                if previewing != value { previewing = value }
            }
        }
        view.rotationObservation = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak view] _, _ in
            Task { @MainActor in view?.setNeedsLayout() }
        }
#if SILVERPHASE_APP
        view.captureRotationObservation = rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak view] _, _ in
            Task { @MainActor in view?.captureRotationChanged() }
        }
#endif
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {
        view.shutter = shutter
        view.captureInteraction?.isEnabled = hardwareShutterEnabled
        view.rearSelfieChanged = rearSelfieChanged
        view.mirrored = mirrored
        view.focusDevicePoint = focusDevicePoint
        view.focusProjection = focusProjection
        view.updateConnectionOrientation()
        view.canAdjustExposure = canAdjustExposure
        view.exposureRotation = exposureRotation
        view.focus = focus
        view.adjustExposure = adjustExposure
    }

    static func dismantleUIView(_ view: Preview, coordinator: ()) {
        view.rotationObservation?.invalidate()
#if SILVERPHASE_APP
        view.captureRotationObservation?.invalidate()
#endif
        view.previewObservation?.invalidate()
        view.captureInteraction?.isEnabled = false
        view.rotation = nil
        view.focusDevicePoint = nil
        view.focusProjection = nil
        view.previewLayer.session = nil
    }

    final class Preview: UIView, UIGestureRecognizerDelegate {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var rotationObservation: NSKeyValueObservation?
        var previewObservation: NSKeyValueObservation?
        var rotation: AVCaptureDevice.RotationCoordinator?
        var orientationChanged: ((CGFloat) -> Void)?
        private var reportedPreviewAngle: CGFloat?
        var mirrored = false
        var captureInteraction: AVCaptureEventInteraction?
        var shutter: (() -> Void)?
        var canAdjustExposure = false
        var exposureRotation = 0.0
        var rearSelfieChanged: ((Bool) -> Void)?
#if SILVERPHASE_APP
        private var directionCoordinator: AnyObject?
        private var lastRearSelfie: Bool?
        var captureRotationObservation: NSKeyValueObservation?

        func captureRotationChanged() {
            guard lastRearSelfie == true, previewLayer.session != nil else { return }
            updateConnectionOrientation()
        }

        @available(iOS 27.1, *)
        func observeRearCameraDirection(_ device: AVCaptureDevice) {
            let id = device.uniqueID
            directionCoordinator = AVCaptureDeviceDirectionCoordinator(view: self, deviceTypes: [device.deviceType]) { [weak self] map in
                let forward = map.forwardFacingDeviceDescriptors.contains { $0.uniqueID == id }
                let backward = map.backwardFacingDeviceDescriptors.contains { $0.uniqueID == id }
                // Ignore the empty map emitted between display hierarchies.
                guard forward || backward else { return }
                let rearSelfie = map.forwardFacingDeviceDescriptors.contains { $0.uniqueID == id && $0.position == .back }
                Task { @MainActor [weak self] in
                    guard let self, self.previewLayer.session != nil else { return }
                    if self.lastRearSelfie != rearSelfie {
                        self.lastRearSelfie = rearSelfie
                        self.rearSelfieChanged?(rearSelfie)
                    }
                    self.updateConnectionOrientation()
                }
            }
        }
#endif
        private var dragRotation: Double?
        var focusDevicePoint: CGPoint?
        var focusProjection: ((CGPoint, CGPoint?) -> Void)?
        private var focusProjectionScheduled = false
        var focus: ((CGPoint, CGPoint, Bool) -> Void)?
        var adjustExposure: ((CGFloat?) -> Void)?

        func installGestures() {
            let tap = UITapGestureRecognizer(target: self, action: #selector(focusGesture(_:)))
            let press = UILongPressGestureRecognizer(target: self, action: #selector(focusGesture(_:)))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(exposureGesture(_:)))
            tap.require(toFail: press)
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(tap)
            addGestureRecognizer(press)
            addGestureRecognizer(pan)
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: self)
            return canAdjustExposure && MobileCameraFocusOrientation.acceptsDrag(velocity, rotation: exposureRotation)
        }

        @objc private func focusGesture(_ gesture: UIGestureRecognizer) {
            let locks = gesture is UILongPressGestureRecognizer
            guard gesture.state == (locks ? .began : .ended), bounds.width > 0, bounds.height > 0 else { return }
            let point = gesture.location(in: self)
            guard let projected = MobileCameraFocusProjection.visiblePoint(point, in: bounds) else { return }
            focus?(projected, previewLayer.captureDevicePointConverted(fromLayerPoint: point), locks)
        }

        @objc private func exposureGesture(_ pan: UIPanGestureRecognizer) {
            if pan.state == .began { dragRotation = exposureRotation }
            switch pan.state {
            case .began, .changed:
                guard canAdjustExposure, dragRotation == exposureRotation else {
                    dragRotation = nil
                    adjustExposure?(nil)
                    return
                }
                // Project the movement onto the same down axis as the rotated EV indicator.
                let translation = pan.translation(in: self)
                adjustExposure?(MobileCameraFocusOrientation.verticalDrag(translation, rotation: exposureRotation))
                pan.setTranslation(.zero, in: self)
            case .ended, .cancelled, .failed:
                dragRotation = nil
                adjustExposure?(nil)
            default:
                break
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateConnectionOrientation()
        }

        // SwiftUI can be updating the UIView while its bounds and connection
        // change. Read the live layer once that update is done, not a saved
        // screen-space tap or a second independently guessed crop transform.
        private func scheduleFocusProjection() {
            guard focusDevicePoint != nil, !focusProjectionScheduled else { return }
            focusProjectionScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.focusProjectionScheduled = false
                guard self.previewLayer.session != nil, self.previewLayer.connection != nil,
                      let devicePoint = self.focusDevicePoint else { return }
                let point = self.previewLayer.layerPointConverted(fromCaptureDevicePoint: devicePoint)
                self.focusProjection?(devicePoint, MobileCameraFocusProjection.visiblePoint(point, in: self.bounds))
            }
        }

        func updateConnectionOrientation() {
            guard let rotation, let connection = previewLayer.connection else { return }
            defer { scheduleFocusProjection() }
            // The coordinator is attached to this layer and already accounts
            // for which Duo display hosts it. The static capture-for-pose API
            // does not use the layer coordinate system.
            let layerAngle = rotation.videoRotationAngleForHorizonLevelPreview
#if SILVERPHASE_APP
            // Open Duo rear selfies need the outer display conversion from
            // the moving still reference, not a fixed turn. Use the selected
            // layer angle for native, film and frozen preview alike.
            let angle = MobileCameraViewfinderGeometry.previewAngle(
                layer: layerAngle, capture: rotation.videoRotationAngleForHorizonLevelCapture,
                rearSelfie: lastRearSelfie == true
            )
#else
            let angle = layerAngle
#endif
            if connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
                connection.videoRotationAngle = angle
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                if connection.isVideoMirrored != mirrored { connection.isVideoMirrored = mirrored }
            }
            let applied = connection.videoRotationAngle
            guard reportedPreviewAngle != applied else { return }
            reportedPreviewAngle = applied
            Task { @MainActor [weak self] in self?.orientationChanged?(applied) }
        }
    }
}
