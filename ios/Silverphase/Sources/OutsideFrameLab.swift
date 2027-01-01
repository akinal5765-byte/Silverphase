#if DEBUG
import AVFoundation
import CoreImage
import OSLog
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
        VStack(spacing: 12) {
            Text("框外取景实验 · 1×").font(.headline)
            Text(model.photoGrade
                 ? "双摄＋主摄照片输出；取景覆盖依赖真实标定。"
                 : "仅验证真实双摄预览，不拍照、不改变普通相机画质。")
                .font(.caption).multilineTextAlignment(.center)
            if let image = model.image {
                Image(decorative: image, scale: 1, orientation: imageOrientation).resizable().scaledToFit()
                    .accessibilityIdentifier("outsideFrameLive")
            } else if model.primaryImage != nil || model.auxiliaryImage != nil {
                HStack(alignment: .top, spacing: 8) {
                    feed(model.primaryImage, title: "主摄", identifier: "outsideFramePrimary")
                    feed(model.auxiliaryImage, title: "超广角", identifier: "outsideFrameAuxiliary")
                }
                Text("独立镜头画面 · 尚未验证标定拼接，不是框外成像")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Spacer()
                if model.busy { ProgressView().tint(.white) }
                Spacer()
            }
            Text(model.status).font(.caption.monospacedDigit()).multilineTextAlignment(.center)
                .accessibilityIdentifier("outsideFrameStatus")
            if !model.telemetry.isEmpty {
                Text(model.telemetry).font(.caption2.monospacedDigit()).multilineTextAlignment(.center)
                    .foregroundStyle(.secondary).accessibilityIdentifier("outsideFrameTelemetry")
            }
            VStack(spacing: 6) {
                HStack {
                    Button("开始验证") { model.start(.preview) }
                        .disabled(model.busy || model.stopping).accessibilityIdentifier("outsideFrameStart")
                    if model.busy { Button("停止") { model.stop("已停止实验。") } }
                    Button("退出实验") { model.close(exit) }.disabled(model.stopping)
                        .accessibilityIdentifier("outsideFrameExit")
                }
                if model.hasBothFeeds && !model.photoGrade && !model.stopping {
                    Button("验证拍照规格") { model.startPhotoGrade() }.accessibilityIdentifier("outsideFramePhotoGrade")
                }
                if model.photoAvailable && model.hasBothFeeds {
                    Button("验证快门") { model.verifyStill() }.disabled(model.testingPhoto)
                        .accessibilityIdentifier("outsideFrameShutter")
                }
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
            if next == .background || (next == .inactive && model.hasAnyFeed) {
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

    private func feed(_ image: CGImage?, title: String, identifier: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption.weight(.medium))
            if let image {
                Image(decorative: image, scale: 1, orientation: imageOrientation).resizable().scaledToFit()
                    .accessibilityIdentifier(identifier)
            } else {
                Rectangle().fill(.white.opacity(0.08)).aspectRatio(3.0/4, contentMode: .fit)
                    .overlay { Text("等待画面").font(.caption2) }
            }
        }.frame(maxWidth: .infinity)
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

private enum OutsideFrameProbeMode: Sendable { case preview, photo }

@MainActor private final class OutsideFrameLabModel: ObservableObject {
    @Published var image: CGImage?
    @Published var primaryImage: CGImage?
    @Published var auxiliaryImage: CGImage?
    @Published var status = "尚未启动。此实验不会保存照片。"
    @Published var telemetry = ""
    @Published var busy = false
    @Published var stopping = false
    @Published var testingPhoto = false
    @Published var photoGrade = false
    @Published var photoAvailable = false
    var hasAnyFeed: Bool { image != nil || primaryImage != nil || auxiliaryImage != nil }
    var hasBothFeeds: Bool { image != nil || (primaryImage != nil && auxiliaryImage != nil) }
    private let graph = OutsideFrameGraph()
    private var generation = 0
    private var startupWatchdog: Task<Void, Never>?

    func start(_ mode: OutsideFrameProbeMode) {
        guard !busy, !stopping else { return }
#if targetEnvironment(simulator)
        status = "模拟器没有后置双摄，不能验证框外画面。"
#else
        // Do not silently disable this button behind a stale SwiftUI scene
        // phase. A real user tap must always receive visible feedback.
        guard UIApplication.shared.applicationState == .active else {
            status = "App 尚未进入前台；返回后重试。"; return
        }
        guard UIDevice.current.userInterfaceIdiom == .phone,
              AVCaptureMultiCamSession.isMultiCamSupported else {
            status = "当前设备不支持双摄实验，普通相机未改变。"; return
        }
        if #available(iOS 27.1, *), !MobileDeviceLayout.isOrdinaryPhoneForOutsideFrameLab {
            status = "已检测到折叠设备；此实验只验证普通 iPhone。"; return
        }
        generation += 1
        let version = generation
        busy = true; photoGrade = mode == .photo; photoAvailable = false
        status = "正在检查相机权限…"; telemetry = ""
        Task { [self] in
            let granted: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: granted = true
            case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .video)
            default: granted = false
            }
            guard generation == version else { return }
            guard granted else { stop("没有相机权限；请在系统设置中允许 Silverphase 使用相机。"); return }
            status = "相机权限有效，正在配置双摄…"
            // Independent of the AVFoundation serial graph queue, whose
            // synchronous startRunning() can block. Keep UI responsive.
            startupWatchdog = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.generation == version, !self.hasBothFeeds else { return }
                self.stop("双摄启动超时。最后状态：" + self.status)
            }
            graph.start(mode: mode) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == version else { return }
                    switch event {
                    case .message(let text): self.status = text
                    case .frame(let frame):
                        self.image = frame.composite
                        self.primaryImage = frame.primary; self.auxiliaryImage = frame.auxiliary
                        self.telemetry = frame.telemetry
                        if self.hasBothFeeds { self.startupWatchdog?.cancel(); self.startupWatchdog = nil }
                    case .photoCapability: self.photoAvailable = true
                    case .photo(let text): self.testingPhoto = false; self.status = text
                    case .unavailable(let text): self.stop(text)
                    }
                }
            }
        }
#endif
    }

    func startPhotoGrade() {
        guard busy, !stopping, hasBothFeeds, !photoGrade else { return }
        stop("释放预览会话，验证主摄拍照规格…") { [weak self] in self?.start(.photo) }
    }

    func verifyStill() {
        guard photoAvailable, busy, !testingPhoto else { return }
        testingPhoto = true; status = "正在验证主摄实际输出…"; graph.verifyStill()
    }
    func stop(_ text: String, then: (@MainActor @Sendable () -> Void)? = nil) {
        startupWatchdog?.cancel(); startupWatchdog = nil
        generation += 1
        let version = generation
        busy = false; testingPhoto = false; photoAvailable = false
        image = nil; primaryImage = nil; auxiliaryImage = nil
        status = text; stopping = true
        graph.stop { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == version else { return }
                self.stopping = false; then?()
            }
        }
    }
    func close(_ done: @escaping @MainActor @Sendable () -> Void) {
        stop("正在释放相机…", then: done)
    }
}

private struct OutsideFramePresentation: Sendable {
    let composite: CGImage?
    let primary: CGImage?
    let auxiliary: CGImage?
    let telemetry: String
}
private enum OutsideFrameEvent: Sendable {
    case message(String), frame(OutsideFramePresentation), photoCapability, photo(String), unavailable(String)
}
private struct OutsideFrameRefusal: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

private final class OutsideFrameGraph: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "silverphase.debug.outside-frame")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var session: AVCaptureMultiCamSession?
    private var primary: AVCaptureVideoDataOutput?, auxiliary: AVCaptureVideoDataOutput?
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
    private var mainCount = 0, auxCount = 0
    private struct Sample {
        let pixels: CVPixelBuffer
        let intrinsic: simd_float3x3?
        let time: Double
    }
    private var mainSample: Sample?, auxSample: Sample?
    private var alignmentReason = ""
    private let logger = Logger(subsystem: "com.silverphase.editor", category: "OutsideFrameLab")

    private func stage(_ text: String) {
        logger.notice("\(text, privacy: .public)")
        emit?(.message(text))
    }

    func start(mode: OutsideFrameProbeMode, _ report: @escaping @Sendable (OutsideFrameEvent) -> Void) {
        queue.async {
            self.tearDown(); self.emit = report
            do { try self.configure(mode: mode) }
            catch { self.fail(error.localizedDescription) }
        }
    }
    func stop(_ completion: (@Sendable () -> Void)? = nil) {
        queue.async { self.tearDown(); completion?() }
    }
    private func fail(_ description: String) {
        logger.error("\(description, privacy: .public)")
        let report = emit; tearDown(); report?(.unavailable(description))
    }
    private func tearDown() {
        timeout?.cancel(); timeout = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll(); pressure.removeAll()
        primary?.setSampleBufferDelegate(nil, queue: nil); auxiliary?.setSampleBufferDelegate(nil, queue: nil)
        if let session, session.isRunning { session.stopRunning() }
        session = nil; photoOutput = nil; photoRequest = nil; observedPhoto = nil; primary = nil; auxiliary = nil; rotation = nil
        for reset in restore.reversed() { reset() }
        restore.removeAll(); emit = nil; hasFrame = false; lastFrame = 0
        mainSample = nil; auxSample = nil; mainCount = 0; auxCount = 0; lastHealthyMain = 0; lastHealthyAux = 0; alignmentReason = ""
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

    private func previewFormats(_ device: AVCaptureDevice) -> [AVCaptureDevice.Format] {
        // Prefer binned 4:3 at a small advertised video size; don't require
        // an arbitrary <=1280/12fps format that a newer camera may not offer.
        let candidates = device.formats.filter { $0.isMultiCamSupported }
        func rank(_ format: AVCaptureDevice.Format) -> (Int, Int, Int64) {
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return (d.width <= 1920 && d.height <= 1920 ? 0 : 1,
                    (format.isVideoBinned ? 0 : 2) + (3*d.width == 4*d.height ? 0 : 1),
                    Int64(d.width)*Int64(d.height))
        }
        return candidates.sorted { rank($0) < rank($1) }
    }

    private func choosePair(main: [AVCaptureDevice.Format], aux: [AVCaptureDevice.Format])
        -> (AVCaptureDevice.Format, AVCaptureDevice.Format, Int32)? {
        for fps in OutsideFrameProbePolicy.candidateFrameRates {
            func supports(_ f: AVCaptureDevice.Format) -> Bool {
                f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate }
            }
            if let m = main.first(where: supports), let a = aux.first(where: supports) { return (m,a,fps) }
        }
        return nil
    }

    private func configure(mode: OutsideFrameProbeMode) throws {
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { throw OutsideFrameRefusal("低电量模式或温度限制。") }
        stage("发现后置物理镜头…")
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera],
                                                          mediaType: .video, position: .back)
        guard let main = discovery.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }),
              let aux = discovery.devices.first(where: { $0.deviceType == .builtInUltraWideCamera }) else {
            throw OutsideFrameRefusal("没有发现后置广角或超广角。")
        }
        guard discovery.supportedMultiCamDeviceSets.contains(where: { $0.contains(main) && $0.contains(aux) }) else {
            throw OutsideFrameRefusal("系统未公布广角＋超广角可同时运行的设备集合。")
        }
        if let packed = AVCaptureDevice.extrinsicMatrix(from: aux, to: main),
           packed.count == MemoryLayout<simd_float4x3>.size {
            let extrinsic = packed.withUnsafeBytes { $0.loadUnaligned(as: simd_float4x3.self) }
            rotation = simd_float3x3(columns: (extrinsic[0], extrinsic[1], extrinsic[2]))
        } else { alignmentReason = "没有可用工厂外参" }

        // Proof of dual streams is independent of still compatibility.
        // Only the explicit second stage is allowed to connect a photo output.
        var baseline: OutsideFrameStillRequirements?
        var singleGDC = main.isGeometricDistortionCorrectionEnabled
        var mainOptions = previewFormats(main)
        if mode == .photo {
            stage("测量普通主摄照片基线…")
            let (base, singleFormat, gdc) = try addSingleCamera(main)
            baseline = base; singleGDC = gdc
            stage("寻找保留 \(base.width)×\(base.height) 的双摄主摄格式…")
            func fieldOfView(_ f: AVCaptureDevice.Format) -> Float {
                gdc ? f.geometricDistortionCorrectedVideoFieldOfView : f.videoFieldOfView
            }
            mainOptions = ([singleFormat] + main.formats).filter { f in
                let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                return f.isMultiCamSupported && 3*d.width == 4*d.height &&
                    f.isVideoBinned == singleFormat.isVideoBinned &&
                    abs(fieldOfView(f) - fieldOfView(singleFormat)) <= 1.0 &&
                    f.supportedMaxPhotoDimensions.contains { $0.width == base.width && $0.height == base.height }
            }
        }
        let auxOptions = previewFormats(aux)
        guard let pair = choosePair(main: mainOptions, aux: auxOptions) else {
            if let baseline {
                throw OutsideFrameRefusal("双摄未找到保留单摄 \(baseline.width)×\(baseline.height) 的格式；普通相机未改变。")
            }
            throw OutsideFrameRefusal("没有可并行预览的兼容格式（主摄 \(mainOptions.count)，超广角 \(auxOptions.count)）。")
        }
        let (mf, af, fps) = pair
        let md = CMVideoFormatDescriptionGetDimensions(mf.formatDescription)
        let ad = CMVideoFormatDescriptionGetDimensions(af.formatDescription)
        stage("连接主摄 \(md.width)×\(md.height) 与超广角 \(ad.width)×\(ad.height) @ \(fps)fps…")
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
            if (device.minAvailableVideoZoomFactor...device.maxAvailableVideoZoomFactor).contains(1) {
                device.videoZoomFactor = 1
            }
            if device === aux, device.isGeometricDistortionCorrectionSupported { device.isGeometricDistortionCorrectionEnabled = true }
            device.unlockForConfiguration()
            let input = try AVCaptureDeviceInput(device: device)
            guard s.canAddInput(input) else { throw OutsideFrameRefusal("无法同时连接两个镜头。") }
            s.addInputWithNoConnections(input)
            // Apple resets this override on addInput. Set it *after* adding
            // the input so hardwareCost accounts for the bounded frame rate.
            input.videoMinFrameDurationOverride = duration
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
            if conn.videoRotationAngle == 0, !conn.isVideoMirrored, conn.isCameraIntrinsicMatrixDeliverySupported {
                conn.isCameraIntrinsicMatrixDeliveryEnabled = true
            } else {
                alignmentReason = "至少一个视频端口不能提供原生方向的逐帧内参"
            }
            video.setSampleBufferDelegate(self, queue: queue)
            return video
        }
        s.beginConfiguration()
        do {
            let m = try attach(main, mf, fps), a = try attach(aux, af, fps)
            if let baseline {
                _ = try connect(photo, m)
                photo.maxPhotoQualityPrioritization = .quality
                if photo.isAppleProRAWSupported { photo.isAppleProRAWEnabled = true }
                guard main.activeFormat.supportedMaxPhotoDimensions.contains(where: {
                    $0.width == baseline.width && $0.height == baseline.height
                }) else { throw OutsideFrameRefusal("建立连接后，主摄支持的照片尺寸已改变。") }
                photo.maxPhotoDimensions = .init(width: baseline.width, height: baseline.height)
            }
            primary = try frames(m); auxiliary = try frames(a)
        } catch { s.commitConfiguration(); throw error }
        s.commitConfiguration()
        guard primary != nil, auxiliary != nil else { throw OutsideFrameRefusal("未建立两个视频输出。") }
        func costs() -> String {
            "硬件 \(String(format: "%.2f", s.hardwareCost)) / 压力 \(String(format: "%.2f", s.systemPressureCost))"
        }
        guard OutsideFrameGeometry.withinBudget(hardware: s.hardwareCost, pressure: s.systemPressureCost) else {
            throw OutsideFrameRefusal("双摄预算超限 · " + costs() + "；未启动，不降低拍照规格。")
        }
        stage("启动双摄会话 · " + costs())
        s.startRunning()
        guard s.isRunning else { throw OutsideFrameRefusal("AVFoundation 未启动双摄会话。") }
        guard main.activeFormat === mf, aux.activeFormat === af else {
            throw OutsideFrameRefusal("会话启动后实际活动格式改变。")
        }
        guard OutsideFrameGeometry.withinBudget(hardware: s.hardwareCost, pressure: s.systemPressureCost) else {
            throw OutsideFrameRefusal("运行中的双摄预算超限 · " + costs())
        }
        if !aux.isGeometricDistortionCorrectionEnabled {
            alignmentReason = "超广角未启用畸变校正"
        }
        if let baseline {
            guard main.isGeometricDistortionCorrectionEnabled == singleGDC,
                  signature(photo).preserves(baseline), photo.maxPhotoQualityPrioritization == .quality else {
                throw OutsideFrameRefusal("双摄已建立但主摄实际 RAW、尺寸、编码、闪光或采样规格未达到单摄基线。\n普通相机未改变，不能验证快门。")
            }
            detail = "通过拍照规格门槛 · \(baseline.width)×\(baseline.height) · RAW \(baseline.raw.count) · " + costs()
            photoOutput = photo
            emit?(.photoCapability)
        } else {
            detail = "仅预览 · \(md.width)×\(md.height) / \(ad.width)×\(ad.height) @ \(fps)fps · " + costs()
        }
        stage("等待两个实际视频输出 · " + detail)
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

    private func armWatchdog(seconds: Double = 5) {
        timeout?.cancel()
        let seenMain = mainCount, seenAux = auxCount
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.fail("等待双摄帧超时 · 主摄 \(self.mainCount) / 超广角 \(self.auxCount) 帧（本次等待新增 \(self.mainCount-seenMain) / \(self.auxCount-seenAux)）")
        }
        timeout = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private var lastHealthyMain = 0
    private var lastHealthyAux = 0

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === primary || output === auxiliary,
              let px = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard time.isFinite else { return }
        let data = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix,
                                    attachmentModeOut: nil) as? Data
        let intrinsic = data.flatMap { bytes in
            bytes.count == MemoryLayout<simd_float3x3>.size
                ? bytes.withUnsafeBytes { $0.loadUnaligned(as: simd_float3x3.self) } : nil
        }
        let sample = Sample(pixels: px, intrinsic: intrinsic, time: time)
        if output === primary { mainCount += 1; mainSample = sample }
        else { auxCount += 1; auxSample = sample }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFrame >= 0.1 else { return }
        lastFrame = now
        // Renew the stall watchdog only when BOTH feed counters advance.
        // Thus one camera cannot falsely satisfy the live-dual check.
        if photoRequest == nil && OutsideFrameProbePolicy.advanced(main: mainCount, auxiliary: auxCount,
                sinceMain: lastHealthyMain, sinceAuxiliary: lastHealthyAux) {
            lastHealthyMain = mainCount; lastHealthyAux = auxCount; armWatchdog()
        }
        let counts = "主摄 \(mainCount) 帧 / 超广角 \(auxCount) 帧"
        func render(_ frame: CIImage, maximum: CGFloat) -> CGImage? {
            let scale = min(1, maximum / max(frame.extent.width, frame.extent.height))
            let small = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            return context.createCGImage(small, from: small.extent)
        }
        let m = mainSample.map { CIImage(cvPixelBuffer: $0.pixels) }
        let a = auxSample.map { CIImage(cvPixelBuffer: $0.pixels) }
        var composite: CGImage?
        var reason = alignmentReason
        if let m, let a, let km = mainSample?.intrinsic, let ka = auxSample?.intrinsic,
           let tm = mainSample?.time, let ta = auxSample?.time,
           let rotation, alignmentReason.isEmpty {
            // No fabricated alignment: timestamps must be close and the
            // hardware-derived projection must cover the actual main frame.
            if OutsideFrameProbePolicy.alignedTimestamps(tm, ta) {
                if let pts = OutsideFrameGeometry.corners(auxSize: a.extent.size, mainSize: m.extent.size,
                        auxK: ka, mainK: km, auxToMain: rotation) {
                    let keys = ["inputTopLeft","inputTopRight","inputBottomRight","inputBottomLeft"]
                    let quad = Dictionary(uniqueKeysWithValues: zip(keys, pts.map { CIVector(cgPoint: $0) }))
                    let projected = a.applyingFilter("CIPerspectiveTransform", parameters: quad)
                    let rect = m.extent.insetBy(dx: -m.extent.width * 0.15, dy: -m.extent.height * 0.22).integral
                    let dim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55)).cropped(to: rect)
                    let bg = CIImage(color: .black).cropped(to: rect)
                    let merged = m.composited(over: dim.composited(over: projected.composited(over: bg))).cropped(to: rect)
                    composite = render(merged, maximum: 960)
                    if composite == nil { reason = "合成帧渲染失败" }
                } else { reason = "标定投影未覆盖主摄完整画面" }
            } else { reason = "两路时间差超过 42ms" }
        } else if reason.isEmpty { reason = "等待两路实际帧与逐帧内参" }
        let mainImage = composite == nil ? m.flatMap { render($0, maximum: 640) } : nil
        let auxImage = composite == nil ? a.flatMap { render($0, maximum: 640) } : nil
        if !hasFrame && mainCount > 0 && auxCount > 0 {
            hasFrame = true
            stage("收到两个物理镜头的实时画面 · " + detail)
        }
        let telemetry = counts + "\n" + (composite != nil ? "逐帧标定与时间差检查通过" : reason)
        emit?(.frame(.init(composite: composite, primary: mainImage, auxiliary: auxImage, telemetry: telemetry)))
    }
}
#endif
