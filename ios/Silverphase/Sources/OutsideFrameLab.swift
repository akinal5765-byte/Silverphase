#if DEBUG
import AVFoundation
import CoreImage
import SwiftUI
import simd

// Debug-only isolated field test. No camera graph or frames are shared with
// MobileStillCamera, the locked camera, the film processor or the photo library.
struct OutsideFrameLab: View {
    var exit: @MainActor @Sendable () -> Void
    @State private var imageOrientation: Image.Orientation = .right
    @StateObject private var model = OutsideFrameLabModel()
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack(spacing: 14) {
            Text("框外取景实验 · 1×").font(.headline)
            Text("中央是主摄；暗部来自超广角，仅供构图。近物边缘可能有视差。").font(.caption)
            if let image = model.image {
                Image(decorative: image, scale: 1, orientation: imageOrientation).resizable().scaledToFit()
                    .accessibilityIdentifier("outsideFrameLive")
            } else { Spacer() }
            Text(model.status).font(.caption.monospacedDigit()).multilineTextAlignment(.center)
                .accessibilityIdentifier("outsideFrameStatus")
            HStack {
                Button("开始验证") { model.start() }.disabled(model.busy || phase != .active).accessibilityIdentifier("outsideFrameStart")
                if model.image != nil { Button("验证快门") { model.verifyStill() }.disabled(model.testingPhoto) }
                Button("退出实验") { model.close(exit) }.accessibilityIdentifier("outsideFrameExit")
            }.buttonStyle(.bordered)
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black).foregroundStyle(.white)
        .background(OutsideFrameSceneProbe(changed: { imageOrientation = $0 }).allowsHitTesting(false))
        .background(MobileOrientationObserver().allowsHitTesting(false))
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in
            if ProcessInfo.processInfo.isLowPowerModeEnabled { model.stop("已进入低电量模式，已关闭双摄。") }
        }
        // A first-use system permission sheet briefly makes the scene inactive.
        // Backgrounding always cancels the pending generation.
        .onChange(of: phase) { _, next in
            if next == .background || (next == .inactive && model.image != nil) {
                model.stop("已暂停；返回后可重新验证。")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.stop("内存紧张，已关闭双摄。")
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                model.stop("设备温度高，已关闭双摄。")
            }
        }
        .onDisappear { model.stop("已退出实验。") }
    }
}

private struct OutsideFrameSceneProbe: UIViewRepresentable {
    var changed: (Image.Orientation) -> Void
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.changed = changed; view.setNeedsLayout() }
    final class Probe: UIView {
        var changed: ((Image.Orientation) -> Void)?
        private var previous: UIInterfaceOrientation?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let scene = window?.windowScene else { return }
            let orientation: UIInterfaceOrientation
            if #available(iOS 26, *) { orientation = scene.effectiveGeometry.interfaceOrientation }
            else { orientation = scene.interfaceOrientation }
            guard orientation != previous else { return }
            previous = orientation
            let mapped: Image.Orientation
            switch orientation {
            case .landscapeRight: mapped = .up
            case .landscapeLeft: mapped = .down
            case .portraitUpsideDown: mapped = .left
            default: mapped = .right
            }
            DispatchQueue.main.async { [weak self] in self?.changed?(mapped) }
        }
    }
}

@MainActor private final class OutsideFrameLabModel: ObservableObject {
    @Published var image: CGImage?
    @Published var status = "尚未启动。此实验不会保存照片。"
    @Published var busy = false
    @Published var testingPhoto = false
    private let graph = OutsideFrameGraph()
    private var generation = 0
    func start() {
        guard !busy else { return }
#if targetEnvironment(simulator)
        status = "模拟器没有后置双摄，不能验证框外画面。"
#else
        guard UIDevice.current.userInterfaceIdiom == .phone,
              AVCaptureMultiCamSession.isMultiCamSupported else {
            status = "当前设备不支持双摄实验，普通相机未改变。"; return
        }
        if #available(iOS 27.1, *), !MobileDeviceLayout.isOrdinaryPhoneForOutsideFrameLab {
            status = "实验仅限已识别的非折叠 iPhone。"; return
        }
        generation += 1
        let version = generation
        busy = true; status = "正在验证相机权限和拍摄规格…"
        Task { [self] in
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard generation == version else { return }
            guard granted else { stop("没有相机权限。"); return }
            graph.start { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == version else { return }
                    switch event {
                    case .message(let text): self.status = text
                    case .frame(let img): self.image = img
                    case .photo(let text): self.testingPhoto = false; self.status = text
                    case .unavailable(let text): self.stop(text)
                    }
                }
            }
        }
#endif
    }
    func verifyStill() {
        guard image != nil, busy, !testingPhoto else { return }
        testingPhoto = true; status = "正在验证主摄实际输出…"; graph.verifyStill()
    }
    func stop(_ text: String) {
        generation += 1; busy = false; testingPhoto = false; image = nil; status = text; graph.stop()
    }
    func close(_ done: @escaping @MainActor @Sendable () -> Void) {
        generation += 1; busy = false; testingPhoto = false; image = nil
        graph.stop { Task { @MainActor in done() } }
    }
}

private enum OutsideFrameEvent: Sendable { case message(String), frame(CGImage), photo(String), unavailable(String) }
private struct OutsideFrameRefusal: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

private final class OutsideFrameGraph: NSObject, AVCaptureDataOutputSynchronizerDelegate, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "silverphase.debug.outside-frame")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var session: AVCaptureMultiCamSession?
    private var primary: AVCaptureVideoDataOutput?, auxiliary: AVCaptureVideoDataOutput?
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private var rotation: simd_float3x3?
    private var emit: (@Sendable (OutsideFrameEvent) -> Void)?
    private var observers = [NSObjectProtocol]()
    private var pressure = [NSKeyValueObservation]()
    private var restore: [() -> Void] = []
    private var photoOutput: AVCapturePhotoOutput?
    private var photoRequest: Int64?
    private var observedPhoto: String?
    private var lastFrame = 0.0
    private var timeout: DispatchWorkItem?
    private var detail = ""
    private var hasFrame = false

    func start(_ report: @escaping @Sendable (OutsideFrameEvent) -> Void) {
        queue.async {
            self.tearDown(); self.emit = report
            do { try self.configure() }
            catch { self.fail(error.localizedDescription) }
        }
    }
    func stop(_ completion: (@Sendable () -> Void)? = nil) {
        queue.async { self.tearDown(); completion?() }
    }
    private func fail(_ description: String) {
        let report = emit; tearDown(); report?(.unavailable(description))
    }
    private func tearDown() {
        timeout?.cancel(); timeout = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll(); pressure.removeAll()
        synchronizer?.setDelegate(nil, queue: nil); synchronizer = nil
        if let session, session.isRunning { session.stopRunning() }
        session = nil; photoOutput = nil; photoRequest = nil; observedPhoto = nil; primary = nil; auxiliary = nil; rotation = nil
        for reset in restore.reversed() { reset() }
        restore.removeAll(); emit = nil; hasFrame = false; lastFrame = 0
    }

    private func signature(_ output: AVCapturePhotoOutput) -> OutsideFrameStillRequirements {
        .init(raw: Set(output.availableRawPhotoPixelFormatTypes),
              codecs: Set(output.availablePhotoCodecTypes.map(\.rawValue)),
              width: output.maxPhotoDimensions.width, height: output.maxPhotoDimensions.height,
              flash: Set(output.supportedFlashModes.map(\.rawValue)))
    }

    private func largestPhoto(_ format: AVCaptureDevice.Format) -> CMVideoDimensions? {
        format.supportedMaxPhotoDimensions.filter { $0.width != 5712 || $0.height != 4284 }
            .max { Int64($0.width)*Int64($0.height) < Int64($1.width)*Int64($1.height) }
    }

    private func addSingleCamera(_ device: AVCaptureDevice) throws -> (OutsideFrameStillRequirements, AVCaptureDevice.Format, Bool) {
        // Measure the same public .photo/quality/immediate-resolution policy as MobileStillCamera.
        let single = AVCaptureSession(), output = AVCapturePhotoOutput(), video = AVCaptureVideoDataOutput()
        let input = try AVCaptureDeviceInput(device: device)
        single.beginConfiguration()
        guard single.canAddInput(input) else { single.commitConfiguration(); throw OutsideFrameRefusal("无法测量主摄。") }
        single.addInput(input)
        guard single.canSetSessionPreset(.photo), single.canAddOutput(output) else {
            single.commitConfiguration(); throw OutsideFrameRefusal("缺少单摄照片基线。")
        }
        single.sessionPreset = .photo; single.addOutput(output)
        guard single.canAddOutput(video) else { single.commitConfiguration(); throw OutsideFrameRefusal("缺少预览基线。") }
        single.addOutput(video)
        output.maxPhotoQualityPrioritization = .quality
        if output.isAppleProRAWSupported { output.isAppleProRAWEnabled = true }
        single.commitConfiguration()
        guard let size = largestPhoto(device.activeFormat) else { throw OutsideFrameRefusal("缺少主摄尺寸。") }
        output.maxPhotoDimensions = size
        single.startRunning()
        defer { single.stopRunning() }
        guard single.isRunning else { throw OutsideFrameRefusal("主摄未能启动。") }
        return (signature(output), device.activeFormat, device.isGeometricDistortionCorrectionEnabled)
    }

    private func configure() throws {
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { throw OutsideFrameRefusal("低电量模式或温度限制。") }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera],
                                                          mediaType: .video, position: .back)
        guard let main = discovery.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }),
              let aux = discovery.devices.first(where: { $0.deviceType == .builtInUltraWideCamera }),
              discovery.supportedMultiCamDeviceSets.contains(where: { $0.contains(main) && $0.contains(aux) }),
              let packed = AVCaptureDevice.extrinsicMatrix(from: aux, to: main),
              packed.count == MemoryLayout<simd_float4x3>.size else {
            throw OutsideFrameRefusal("没有受支持且经过标定的广角＋超广角组合。")
        }
        let extrinsic = packed.withUnsafeBytes { $0.loadUnaligned(as: simd_float4x3.self) }
        rotation = simd_float3x3(columns: (extrinsic[0], extrinsic[1], extrinsic[2]))
        let (baseline, singleFormat, singleGDC) = try addSingleCamera(main)
        func compatible(_ fmt: AVCaptureDevice.Format, fps: Double) -> Bool {
            fmt.isMultiCamSupported && fmt.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= fps && $0.maxFrameRate >= fps }
        }
        // Never sacrifice resolution to fit two cameras. Prefer the baseline format, then
        // a 4:3 MultiCam format with the exact same immediate still resolution.
        func fieldOfView(_ f: AVCaptureDevice.Format) -> Float {
            singleGDC ? f.geometricDistortionCorrectedVideoFieldOfView : f.videoFieldOfView
        }
        let mf = ([singleFormat] + main.formats).first { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return compatible(f, fps: 24) && 3*d.width == 4*d.height &&
                f.isVideoBinned == singleFormat.isVideoBinned &&
                abs(fieldOfView(f) - fieldOfView(singleFormat)) <= 1.0 &&
                f.supportedMaxPhotoDimensions.contains { $0.width == baseline.width && $0.height == baseline.height }
        }
        let af = aux.formats.filter {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return compatible($0, fps: 12) && d.width <= 1280 && 3*d.width == 4*d.height
        }.sorted { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <
                   CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }.first
        guard let mf, let af else {
            throw OutsideFrameRefusal("双摄没有保留单摄 \(baseline.width)×\(baseline.height) 的兼容格式。")
        }
        let s = AVCaptureMultiCamSession(); session = s
        let photo = AVCapturePhotoOutput()
        func attach(_ device: AVCaptureDevice, _ format: AVCaptureDevice.Format, _ fps: Int32) throws -> AVCaptureInput.Port {
            try device.lockForConfiguration()
            let old = device.activeFormat, oldMin = device.activeVideoMinFrameDuration, oldMax = device.activeVideoMaxFrameDuration
            let oldZoom = device.videoZoomFactor, oldGDC = device.isGeometricDistortionCorrectionEnabled
            restore.append {
                guard (try? device.lockForConfiguration()) != nil else { return }
                defer { device.unlockForConfiguration() }
                device.activeFormat = old
                device.activeVideoMinFrameDuration = oldMin; device.activeVideoMaxFrameDuration = oldMax
                if (device.minAvailableVideoZoomFactor...device.maxAvailableVideoZoomFactor).contains(oldZoom) {
                    device.videoZoomFactor = oldZoom
                }
                if device.isGeometricDistortionCorrectionSupported { device.isGeometricDistortionCorrectionEnabled = oldGDC }
            }
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: fps)
            device.activeVideoMinFrameDuration = duration; device.activeVideoMaxFrameDuration = duration
            device.videoZoomFactor = 1
            if device === aux, device.isGeometricDistortionCorrectionSupported { device.isGeometricDistortionCorrectionEnabled = true }
            device.unlockForConfiguration()
            let input = try AVCaptureDeviceInput(device: device)
            guard s.canAddInput(input) else { throw OutsideFrameRefusal("无法同时连接两个镜头。") }
            input.videoMinFrameDurationOverride = duration
            s.addInputWithNoConnections(input)
            guard let port = input.ports.first(where: { $0.mediaType == .video }) else { throw OutsideFrameRefusal("缺少视频端口。") }
            return port
        }
        func connect(_ output: AVCaptureOutput, _ port: AVCaptureInput.Port) throws -> AVCaptureConnection {
            guard s.canAddOutput(output) else { throw OutsideFrameRefusal("镜头不支持目标输出。") }
            s.addOutputWithNoConnections(output)
            let conn = AVCaptureConnection(inputPorts: [port], output: output)
            guard s.canAddConnection(conn) else { throw OutsideFrameRefusal("无法独立连接主摄和辅助预览。") }
            s.addConnection(conn); return conn
        }
        func frames(_ port: AVCaptureInput.Port) throws -> AVCaptureVideoDataOutput {
            let video = AVCaptureVideoDataOutput()
            video.alwaysDiscardsLateVideoFrames = true
            let conn = try connect(video, port)
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false; conn.isVideoMirrored = false
            }
            if conn.isVideoRotationAngleSupported(0) { conn.videoRotationAngle = 0 }
            guard conn.videoRotationAngle == 0, !conn.isVideoMirrored, conn.isCameraIntrinsicMatrixDeliverySupported else {
                throw OutsideFrameRefusal("无可靠的逐帧相机内参，不能对齐。")
            }
            conn.isCameraIntrinsicMatrixDeliveryEnabled = true
            return video
        }
        s.beginConfiguration()
        do {
            let m = try attach(main, mf, 24), a = try attach(aux, af, 12)
            _ = try connect(photo, m)
            primary = try frames(m); auxiliary = try frames(a)
            photo.maxPhotoQualityPrioritization = .quality
            if photo.isAppleProRAWSupported { photo.isAppleProRAWEnabled = true }
            guard main.activeFormat.supportedMaxPhotoDimensions.contains(where: {
                $0.width == baseline.width && $0.height == baseline.height
            }) else { throw OutsideFrameRefusal("建立连接后，主摄支持的照片尺寸已改变。") }
            photo.maxPhotoDimensions = .init(width: baseline.width, height: baseline.height)
        } catch { s.commitConfiguration(); throw error }
        s.commitConfiguration()
        guard let primary, let auxiliary, OutsideFrameGeometry.withinBudget(hardware: s.hardwareCost, pressure: s.systemPressureCost) else {
            throw OutsideFrameRefusal("超出硬件或持续运行预算；不降低主摄规格。")
        }
        let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [auxiliary, primary])
        synchronizer = sync; sync.setDelegate(self, queue: queue)
        s.startRunning()
        guard s.isRunning, main.activeFormat === mf, aux.activeFormat === af,
              main.isGeometricDistortionCorrectionEnabled == singleGDC,
              OutsideFrameGeometry.withinBudget(hardware: s.hardwareCost, pressure: s.systemPressureCost),
              signature(photo).preserves(baseline), photo.maxPhotoQualityPrioritization == .quality else {
            throw OutsideFrameRefusal("双摄不能保持当前单摄 RAW、尺寸或闪光规格。")
        }
        guard aux.isGeometricDistortionCorrectionEnabled else {
            throw OutsideFrameRefusal("超广角未提供畸变校正，不能可靠投影。")
        }
        detail = "广角＋超广角 · \(baseline.width)×\(baseline.height) · RAW 格式 \(baseline.raw.count) · 硬件 \(Int(s.hardwareCost*100))% / 压力 \(Int(s.systemPressureCost*100))%"
        emit?(.message("等待同步画面 · " + detail))
        photoOutput = photo
        let sessionID = ObjectIdentifier(s)
        for n in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: s, queue: nil) { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self, let current = self.session, ObjectIdentifier(current) == sessionID else { return }
                    self.fail("相机中断。返回后可手动重试。")
                }
            })
        }
        for device in [main, aux] {
            pressure.append(device.observe(\.systemPressureState, options: [.initial, .new]) { [weak self] dev, _ in
                guard [.serious, .critical, .shutdown].contains(dev.systemPressureState.level) else { return }
                self?.queue.async { [weak self] in
                    guard let self, let current = self.session, ObjectIdentifier(current) == sessionID else { return }
                    self.fail("系统压力高，已停止双摄。")
                }
            })
        }
        armWatchdog()
    }

    // One still from the primary photo port. It stays in AVFoundation memory:
    // no data representation, save job or Photos access. This checks negotiated
    // capability against actual resolved output without polluting the library.
    func verifyStill() {
        queue.async {
            guard let output = self.photoOutput, self.session?.isRunning == true,
                  self.hasFrame, self.photoRequest == nil else {
                self.emit?(.photo("没有活动的主摄照片输出。")); return
            }
            let types = output.availableRawPhotoPixelFormatTypes
            let settings: AVCapturePhotoSettings
            if let raw = types.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) {
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                settings.maxPhotoDimensions = output.maxPhotoDimensions
                settings.photoQualityPrioritization = .quality
            } else if let raw = types.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat) {
                settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                settings.photoQualityPrioritization = .speed
            } else {
                let codec: AVVideoCodecType = output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
                guard output.availablePhotoCodecTypes.contains(codec) else {
                    self.emit?(.photo("主摄无可用的处理后照片编码。")); return
                }
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
                settings.maxPhotoDimensions = output.maxPhotoDimensions
                settings.photoQualityPrioritization = .quality
            }
            self.photoRequest = settings.uniqueID; self.observedPhoto = nil
            // A real high-resolution still may intentionally stall preview.
            self.timeout?.cancel()
            self.armWatchdog(seconds: 15)
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let id = photo.resolvedSettings.uniqueID, raw = photo.isRawPhoto
        let dim = raw ? photo.resolvedSettings.rawPhotoDimensions : photo.resolvedSettings.photoDimensions
        let kind: String
        if raw, let px = photo.pixelBuffer {
            let type = CVPixelBufferGetPixelFormatType(px)
            kind = AVCapturePhotoOutput.isAppleProRAWPixelFormat(type) ? "Apple ProRAW" :
                (AVCapturePhotoOutput.isBayerRAWPixelFormat(type) ? "Bayer RAW" : "RAW")
        } else { kind = raw ? "RAW" : "处理后照片" }
        let text = error?.localizedDescription ?? "主摄实拍：\(kind) \(dim.width)×\(dim.height)，未保存。"
        queue.async {
            if self.photoRequest == id { self.observedPhoto = text }
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        let id = resolvedSettings.uniqueID, failure = error?.localizedDescription
        queue.async {
            guard self.photoRequest == id else { return }
            self.emit?(.photo(failure ?? self.observedPhoto ?? "未收到照片。"))
            self.photoRequest = nil; self.observedPhoto = nil; self.armWatchdog()
        }
    }

    private func armWatchdog(seconds: Double = 3) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fail("未收到可标定的同步画面，已停止双摄。") }
        timeout = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard self.synchronizer === synchronizer, let primary, let auxiliary, let rotation else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFrame >= 0.1 else { return }
        func sample(_ out: AVCaptureVideoDataOutput) -> (CIImage, simd_float3x3, Double)? {
            guard let sd = collection.synchronizedData(for: out) as? AVCaptureSynchronizedSampleBufferData,
                  !sd.sampleBufferWasDropped, let px = CMSampleBufferGetImageBuffer(sd.sampleBuffer),
                  let bytes = CMGetAttachment(sd.sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                    attachmentModeOut: nil) as? Data, bytes.count == MemoryLayout<simd_float3x3>.size else { return nil }
            let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sd.sampleBuffer))
            guard time.isFinite else { return nil }
            return (CIImage(cvPixelBuffer: px), bytes.withUnsafeBytes { $0.loadUnaligned(as: simd_float3x3.self) }, time)
        }
        guard let (m, km, tm) = sample(primary), let (a, ka, ta) = sample(auxiliary), abs(tm - ta) <= 1.0/24,
              let pts = OutsideFrameGeometry.corners(auxSize: a.extent.size, mainSize: m.extent.size,
                auxK: ka, mainK: km, auxToMain: rotation) else { return }
        lastFrame = now
        let keys = ["inputTopLeft","inputTopRight","inputBottomRight","inputBottomLeft"]
        let quad = Dictionary(uniqueKeysWithValues: zip(keys, pts.map { CIVector(cgPoint: $0) }))
        let projected = a.applyingFilter("CIPerspectiveTransform", parameters: quad)
        let rect = m.extent.insetBy(dx: -m.extent.width * 0.15, dy: -m.extent.height * 0.22).integral
        let dim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55)).cropped(to: rect)
        let bg = CIImage(color: .black).cropped(to: rect)
        let composite = m.composited(over: dim.composited(over: projected.composited(over: bg))).cropped(to: rect)
        // Rotate the final image for the actual interface, not each sensor frame.
        let scale = min(1, 960 / max(composite.extent.width, composite.extent.height))
        let small = composite.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = context.createCGImage(small, from: small.extent) else { return }
        if photoRequest == nil { armWatchdog() }
        if !hasFrame { hasFrame = true; emit?(.message(detail)) }
        emit?(.frame(image))
    }
}
#endif
