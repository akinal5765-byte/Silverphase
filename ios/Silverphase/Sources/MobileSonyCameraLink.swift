#if SILVERPHASE_APP && DEBUG
import AccessorySetupKit
@preconcurrency import CoreBluetooth
import Network
import NetworkExtension
import UIKit

// Interoperability reference: Saschl/Alpha-GPS (GPL-3.0),
// 69155325a2665e560dcf8f9352d7b26c7aa8d797, SonyWifiBootstrap and IosAccessoryPickerItems.
@MainActor
final class MobileSonyCameraLink: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    enum Failure: LocalizedError {
        case unavailable, accessory, bluetooth, timeout, services, credentials, wifi, busy
        case join(Int), notAssociated, noGateway, startRejected(Int), cameraStatus(Int)
        var errorDescription: String? {
            switch self {
            case .unavailable: "Sony automatic connection is not available in this build."
            case .accessory: "Sony camera setup was cancelled or not authorized."
            case .bluetooth: "Bluetooth disconnected or is unavailable."
            case .timeout: "The camera did not respond. Check the camera's Smartphone Connection screen."
            case .services: "The selected camera did not expose the Sony Wi-Fi setup service."
            case .credentials: "The camera did not provide valid Wi-Fi credentials."
            case .wifi: "Could not verify the camera Wi-Fi network and its gateway."
            case .busy: "Wait for the previous camera connection to close."
            case let .join(code): TDetached("iOS could not join the camera Wi-Fi (code \(code)).",
                                    "iOS 无法加入相机 Wi-Fi（代码 \(code)）。", "iOS 無法加入相機 Wi-Fi（代碼 \(code)）。")
            case .notAssociated: TDetached("The phone is not confirmed on the camera’s Wi-Fi.",
                                   "未确认手机已加入相机 Wi-Fi。", "未確認手機已加入相機 Wi-Fi。")
            case .noGateway: TDetached("Camera Wi-Fi joined, but iOS did not report its address.",
                               "已加入相机 Wi-Fi，但未找到相机地址。", "已加入相機 Wi-Fi，但找不到相機位址。")
            case let .startRejected(code): TDetached("The camera refused to start Wi-Fi (Bluetooth code \(code)).",
                                              "相机拒绝启动 Wi-Fi（蓝牙代码 \(code)）。", "相機拒絕啟動 Wi-Fi（藍牙代碼 \(code)）。")
            case let .cameraStatus(code): TDetached("The camera reported a Wi-Fi error (code \(code)).",
                                             "相机报告 Wi-Fi 错误（代码 \(code)）。", "相機回報 Wi-Fi 錯誤（代碼 \(code)）。")
            }
        }
    }

    private static let service = CBUUID(string: "8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF")
    private static func characteristic(_ code: String) -> CBUUID {
        CBUUID(string: "0000" + code + "-0000-1000-8000-00805f9b34fb")
    }
    private let accessories = ASAccessorySession()
    private var activated = false
    private var selected: UUID?
    private var picker: CheckedContinuation<UUID, any Error>?
    private var manager: CBCentralManager?
    private var peer: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var pending: CheckedContinuation<Data, any Error>?
    private var operation = UUID()
    private var waitingFor: CBUUID?
    private var network: String?
    private var ownsNetworkConfiguration = false
    private let attempt = UUID()
    private var waitingForDisconnect = false
    private var checkingConfiguration = false
    private var configurationRemoved = false
    private var cancelled = false
    private var monitor: NWPathMonitor?
    private var gateway: String?
    private var wifiWatch: Task<Void, Never>?
    private var activeWiFiSession: MobileTetherWiFiSession?
    private var onLoss: (@MainActor () -> Void)?

    static var enabled: Bool {
        #if SILVERPHASE_SONY_CAMERA_LAB
        Bundle.main.object(forInfoDictionaryKey: "SilverphaseCameraLabMode") as? String == "SILVERPHASE_SONY_CAMERA_LAB"
        #else
        false
        #endif
    }

    func connect(reuse: Bool, progress: (String) -> Void,
                 onLoss: @escaping @MainActor () -> Void) async throws -> MobileTetherWiFiSession {
        guard Self.enabled else { throw Failure.unavailable }
        let gate = MobileSonyConnectionGate.shared
        if gate.draining {
            progress(T("Closing previous camera session", "正在关闭上次连接", "正在關閉上次連線"))
        }
        guard try await gate.claim(attempt) else { throw Failure.busy }
        var succeeded = false
        defer {
            if !succeeded { retire(nil) }
        }
        try check()
        self.onLoss = onLoss
        accessories.activate(on: .main) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        MobileSonyCameraTrace.record(reuse ? "reconnect requested" : "pair requested")
        progress(T("Waiting for camera permission", "等待相机授权", "等待相機授權"))
        try await wait(seconds: 6) { activated }
        let camera: UUID
        let saved = UserDefaults.standard.string(forKey: "SonyLabAccessory").flatMap { UUID(uuidString: $0) }
        let previous = saved.flatMap { isAuthorized($0) ? $0 : nil }
        if reuse, let uuid = previous {
            camera = uuid
        } else {
            camera = try await choose()
        }
        selected = camera
        guard isAuthorized(camera) else { throw Failure.accessory }
        // Keep a first pairing retryable even if the following Wi-Fi prompt is declined.
        // Don't replace a working reconnect target with a failed second camera.
        if previous == nil { UserDefaults.standard.set(camera.uuidString, forKey: "SonyLabAccessory") }
        MobileSonyCameraTrace.record("accessory authorized")
        progress(T("Connecting over Bluetooth", "连接相机蓝牙", "連接相機藍牙"))
        let central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
        manager = central
        try await wait(seconds: 12) { central.state == .poweredOn }
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [camera]).first else { throw Failure.bluetooth }
        try await wait(seconds: 8) { peripheral.state != .disconnecting }
        peer = peripheral
        peripheral.delegate = self
        if peripheral.state != .connected { central.connect(peripheral) }
        try await wait(seconds: 20) { peripheral.state == .connected }
        MobileSonyCameraTrace.record("bluetooth connected")
        peripheral.discoverServices([Self.service])
        try await wait(seconds: 10) { !characteristics.isEmpty }
        let start = Self.characteristic("CC08"), name = Self.characteristic("CC06"), pass = Self.characteristic("CC07")
        guard characteristics[start] != nil, characteristics[name] != nil, characteristics[pass] != nil else {
            throw Failure.services
        }
        let status = Self.characteristic("CC09")
        progress(T("Preparing camera Wi-Fi", "准备相机 Wi-Fi", "準備相機 Wi-Fi"))
        var state = try await wifiState(status)
        let stopDeadline = ContinuousClock.now.advanced(by: .seconds(12))
        while state?.state == .stopping {
            guard ContinuousClock.now < stopDeadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(500))
            state = try await wifiState(status)
        }
        if state?.state != .ready, state?.state != .starting {
            do {
                _ = try await exchange(start, write: Data([1]))
                MobileSonyCameraTrace.record("camera accepted wifi start")
            } catch {
                let original = error
                try check()
                state = try await wifiState(status)
                if state?.state != .ready, state?.state != .starting {
                    MobileSonyCameraTrace.record("camera wifi start rejected", error: original)
                    throw Failure.startRejected((original as NSError).code)
                }
                MobileSonyCameraTrace.record("camera wifi already active after start rejection", error: original)
            }
        } else {
            MobileSonyCameraTrace.record("reusing active camera wifi")
        }
        let until = ContinuousClock.now.advanced(by: .seconds(25))
        var pair: (String, String)?
        var credentialError: (any Error)?
        while ContinuousClock.now < until {
            try check()
            let current = try await wifiState(status)
            if let current, current.state == .off, (2...5).contains(current.reason) {
                throw Failure.cameraStatus(Int(current.reason))
            }
            if current?.state == .stopping || current?.state == .starting {
                try await Task.sleep(for: .milliseconds(500))
                continue
            }
            do {
                let ssid = try await exchange(name)
                let password = try await exchange(pass)
                if let n = Self.credential(ssid, range: 1...32), let p = Self.credential(password, range: 8...63) {
                    pair = (n, p)
                    break
                }
            } catch {
                try check()
                credentialError = error
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard let (ssid, password) = pair else {
            MobileSonyCameraTrace.record("camera wifi credentials unavailable", error: credentialError)
            throw Failure.credentials
        }
        MobileSonyCameraTrace.record("camera wifi credentials read")
        progress(T("Waiting for iOS to join camera Wi-Fi", "等待 iOS 加入相机 Wi-Fi", "等待 iOS 加入相機 Wi-Fi"))
        network = ssid
        let currentSSID = await NEHotspotNetwork.fetchCurrent()?.ssid
        try check()
        if MobileSonyWiFiAssociation.matches(currentSSID, expected: ssid) {
            // A manually joined network belongs to the user, not this session.
            MobileSonyCameraTrace.record("reusing independently verified camera wifi")
        } else {
            let config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
            // Preserve background transfer support; remove only configurations we applied.
            config.joinOnce = false
            do {
                try await NEHotspotConfigurationManager.shared.apply(config)
                ownsNetworkConfiguration = true
                MobileSonyCameraTrace.record("ios accepted wifi configuration")
            } catch {
                try check()
                let e = error as NSError
                if e.domain == NEHotspotConfigurationErrorDomain,
                   e.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
                    MobileSonyCameraTrace.record("ios reports already associated")
                } else if e.domain == NEHotspotConfigurationErrorDomain,
                          e.code == NEHotspotConfigurationError.internal.rawValue,
                          MobileSonyWiFiAssociation.matches(await NEHotspotNetwork.fetchCurrent()?.ssid, expected: ssid) {
                    // iOS can report an internal error during handoff even after joining.
                    // Continue only when the current network exactly matches this camera.
                    MobileSonyCameraTrace.record("camera wifi verified despite ios internal join error")
                } else {
                    MobileSonyCameraTrace.record("ios wifi configuration rejected", error: error)
                    throw Failure.join(e.code)
                }
            }
        }
        try check()
        let pathMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor = pathMonitor
        pathMonitor.pathUpdateHandler = { [weak self, weak pathMonitor] path in
            guard let pathMonitor else { return }
            let candidate = path.status == .satisfied ? path.gateways.compactMap { endpoint -> String? in
                guard case let .hostPort(host, _) = endpoint, case let .ipv4(address) = host else { return nil }
                let value = "\(address)"
                return (try? MobileTetherWiFiSession.privateIPv4(value)) != nil ? value : nil
            } : []
            let distinct = Set(candidate)
            let host = distinct.count == 1 ? distinct.first : nil
            Task { @MainActor [weak self] in
                guard let self, self.monitor === pathMonitor else { return }
                if self.gateway != host || self.activeWiFiSession == nil {
                    MobileSonyCameraTrace.record("wifi route candidates=\(distinct.count)")
                }
                self.gateway = host
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "Silverphase.Sony.CameraWiFi"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        var everAssociated = false
        var lastMatch: Bool?
        var retriedHandshake = false
        while ContinuousClock.now < deadline {
            try check()
            let joined = await NEHotspotNetwork.fetchCurrent()
            let matches = MobileSonyWiFiAssociation.matches(joined?.ssid, expected: ssid)
            if lastMatch != matches {
                MobileSonyCameraTrace.record(matches ? "expected wifi confirmed" : (joined == nil ? "ios did not expose wifi association" : "wifi does not match camera"))
                lastMatch = matches
            }
            everAssociated = everAssociated || matches
            if let host = gateway, matches {
                try check()
                guard gateway == host else { continue }
                MobileSonyCameraTrace.record("camera network and route ready")
                progress(T("Opening camera card session", "打开索尼读卡会话", "開啟 Sony 讀卡連線"))
                let session: MobileTetherWiFiSession
                do {
                    session = try await MobileTetherWiFiSession.connectSony(host: host, clientID: Self.clientID)
                } catch {
                    try check()
                    // A departing client can leave the camera briefly unavailable.
                    // Return through SSID and route verification before a fresh socket pair.
                    guard !retriedHandshake, Self.transientHandshake(error),
                          ContinuousClock.now.advanced(by: .seconds(1)) < deadline else { throw error }
                    retriedHandshake = true
                    MobileSonyCameraTrace.record("retrying camera handshake once", error: error)
                    try await Task.sleep(for: .milliseconds(900))
                    continue
                }
                do {
                    try check()
                    guard await MobileSonyWiFiAssociation.matches(NEHotspotNetwork.fetchCurrent()?.ssid, expected: ssid),
                          gateway == host else { throw Failure.wifi }
                    try check()
                    guard !(await session.closed) else { throw MobileTetherWiFiSession.Failure.disconnected }
                    try check()
                } catch {
                    await Task { await session.close() }.value
                    throw error
                }
                UserDefaults.standard.set(camera.uuidString, forKey: "SonyLabAccessory")
                activeWiFiSession = session
                MobileSonyCameraTrace.record("camera card session opened")
                wifiWatch = Task { @MainActor [weak self] in
                    var misses = 0
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(1))
                        guard let self, !Task.isCancelled, self.activeWiFiSession === session else { return }
                        if await session.closed {
                            guard !Task.isCancelled, self.activeWiFiSession === session else { return }
                            MobileSonyCameraTrace.record("camera transport closed")
                            self.lost()
                            return
                        }
                        let current = await NEHotspotNetwork.fetchCurrent()?.ssid
                        guard !Task.isCancelled, self.activeWiFiSession === session else { return }
                        misses = (current == nil || MobileSonyWiFiAssociation.matches(current, expected: ssid)) && self.gateway == host ? 0 : misses + 1
                        if misses >= 2 { self.lost(); return }
                    }
                }
                succeeded = true
                return session
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        MobileSonyCameraTrace.record(everAssociated ? "association passed; route missing" : "association could not be confirmed")
        throw everAssociated ? Failure.noGateway : Failure.notAssociated
    }

    private static func transientHandshake(_ error: any Error) -> Bool {
        if let network = error as? NWError, case let .posix(code) = network {
            return code == .ECONNRESET || code == .ECONNREFUSED
        }
        guard let failure = error as? MobileTetherWiFiSession.Failure else { return false }
        switch failure {
        case .disconnected, .operationRejected(0x2019), .operationRejected(0x201e): return true
        default: return false
        }
    }

    private func wifiState(_ id: CBUUID) async throws -> (state: MobileSonyWiFiState, reason: UInt8)? {
        guard let item = characteristics[id], item.properties.contains(.read) else { return nil }
        do { return MobileSonyWiFiState.parse(try await exchange(id)) }
        catch {
            try check()
            MobileSonyCameraTrace.record("camera wifi status unavailable", error: error)
            return nil
        }
    }

    func disconnect() {
        guard !cancelled else { return }
        cancelled = true
        MobileSonyConnectionGate.shared.retire(attempt)
        finish(.failure(CancellationError()))
        if let picker {
            self.picker = nil
            picker.resume(throwing: CancellationError())
        }
        if let session = activeWiFiSession {
            activeWiFiSession = nil
            retire(session)
        }
        // During setup, connect's defer owns retirement, including a late apply result.
    }

    private func lost() {
        guard !cancelled else { return }
        let notify = onLoss
        disconnect()
        notify?()
    }

    private func retire(_ session: MobileTetherWiFiSession?) {
        cancelled = true
        MobileSonyConnectionGate.shared.retire(attempt)
        onLoss = nil
        wifiWatch?.cancel()
        wifiWatch = nil
        monitor?.cancel()
        monitor = nil
        gateway = nil
        // This task must survive cancellation or destruction of the presenting view.
        Task { @MainActor in
            if let session { await session.close() }
            await self.releaseRadio()
            MobileSonyConnectionGate.shared.release(self.attempt)
        }
    }

    private func releaseRadio() async {
        accessories.invalidate()
        peer?.delegate = nil
        if let peer, let manager, manager.state == .poweredOn, peer.state != .disconnected {
            waitingForDisconnect = true
            manager.cancelPeripheralConnection(peer)
        }
        if let network, ownsNetworkConfiguration {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: network)
        }
        // Both system requests are asynchronous. Bound the wait even if iOS
        // withholds a callback (for example when Bluetooth powers off).
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline {
            if ownsNetworkConfiguration, !configurationRemoved, !checkingConfiguration, let network {
                checkingConfiguration = true
                NEHotspotConfigurationManager.shared.getConfiguredSSIDs { [weak self] names in
                    let removed = !names.contains { $0.utf8.elementsEqual(network.utf8) }
                    Task { @MainActor [weak self] in
                        self?.configurationRemoved = removed
                        self?.checkingConfiguration = false
                    }
                }
            }
            if !waitingForDisconnect && (!ownsNetworkConfiguration || configurationRemoved) { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if waitingForDisconnect || (ownsNetworkConfiguration && !configurationRemoved) {
            MobileSonyCameraTrace.record("camera release confirmation timed out")
        } else {
            MobileSonyCameraTrace.record("camera link released")
        }
        network = nil
        ownsNetworkConfiguration = false
        peer = nil
        manager?.delegate = nil
        manager = nil
        characteristics = [:]
        selected = nil
    }

    private static var clientID: UUID {
        let key = "SonyLabPTPClientID"
        if let value = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: value) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    private func check() throws {
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        if let selected, !isAuthorized(selected) { throw Failure.accessory }
    }

    private func wait(seconds: Int, until: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !until() {
            try check()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(120))
        }
        try check()
    }

    private func isAuthorized(_ id: UUID) -> Bool {
        activated && accessories.accessories.contains { $0.bluetoothIdentifier == id && $0.state == .authorized }
    }

    private func choose() async throws -> UUID {
        let descriptor = ASDiscoveryDescriptor()
        descriptor.bluetoothCompanyIdentifier = ASBluetoothCompanyIdentifier(rawValue: 0x012d)
        descriptor.supportedOptions = .bluetoothPairingLE
        guard let image = UIImage(systemName: "camera.fill") else { throw Failure.accessory }
        let item = ASPickerDisplayItem(name: "Sony Alpha", productImage: image, descriptor: descriptor)
        return try await withCheckedThrowingContinuation { continuation in
            picker = continuation
            selected = nil
            accessories.showPicker(for: [item]) { [weak self] error in
                guard error != nil else { return }
                Task { @MainActor in
                    guard let self, let picker = self.picker else { return }
                    self.picker = nil
                    picker.resume(throwing: Failure.accessory)
                }
            }
        }
    }

    private func handle(_ event: ASAccessoryEvent) {
        guard !cancelled else { return }
        switch event.eventType {
        case .activated: activated = true
        case .accessoryAdded where picker != nil: selected = event.accessory?.bluetoothIdentifier
        case .pickerDidDismiss:
            guard let picker else { return }
            self.picker = nil
            if let selected, isAuthorized(selected) { picker.resume(returning: selected) }
            else { picker.resume(throwing: Failure.accessory) }
        case .accessoryRemoved, .accessoryChanged:
            if let id = event.accessory?.bluetoothIdentifier, id == selected, !isAuthorized(id), picker == nil {
                lost()
            }
        case .invalidated:
            activated = false; lost()
        default: break
        }
    }

    static func credential(_ data: Data, range: ClosedRange<Int>) -> String? {
        let value = data.dropFirst(3)
        guard range.contains(value.count), value.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(decoding: value, as: UTF8.self)
    }

    private func exchange(_ uuid: CBUUID, write: Data? = nil) async throws -> Data {
        try check()
        guard let peer, peer.state == .connected, let ch = characteristics[uuid] else { throw Failure.bluetooth }
        let token = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            operation = token
            waitingFor = uuid
            pending = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard let self, self.operation == token else { return }
                self.finish(.failure(Failure.timeout))
            }
            if let write { peer.writeValue(write, for: ch, type: .withResponse) }
            else { peer.readValue(for: ch) }
        }
    }

    private func finish(_ outcome: Result<Data, any Error>) {
        operation = UUID()
        waitingFor = nil
        let value = pending
        pending = nil
        value?.resume(with: outcome)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn { waitingForDisconnect = false }
        if selected != nil, central.state == .poweredOff { lost() }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        if peer === peripheral { waitingForDisconnect = false; lost() }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        if peer === peripheral { waitingForDisconnect = false; lost() }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        if !cancelled, peer === peripheral, error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) {
            peripheral.discoverCharacteristics([Self.characteristic("CC06"), Self.characteristic("CC07"),
                                                Self.characteristic("CC08"), Self.characteristic("CC09")], for: service)
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        if !cancelled, peer === peripheral, error == nil {
            for item in service.characteristics ?? [] { characteristics[item.uuid] = item }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor item: CBCharacteristic, error: (any Error)?) {
        guard peer === peripheral, item.uuid == waitingFor else { return }
        if let error { finish(.failure(error)) } else { finish(.success(item.value ?? Data())) }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor item: CBCharacteristic, error: (any Error)?) {
        guard peer === peripheral, item.uuid == waitingFor else { return }
        if let error { finish(.failure(error)) } else { finish(.success(Data())) }
    }
}
#endif
