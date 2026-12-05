#if SILVERPHASE_APP && (DEBUG || SILVERPHASE_SONY_CAMERA_CANDIDATE)
import Foundation

/// An execution grant, not a second downloader. A request in the scheduler
/// is not a grant. No identifier is persisted and no batch is resurrected.
@MainActor protocol MobileCameraImportLease: AnyObject {
    var active: Bool { get }
    func begin(total: Int, granted: @escaping @MainActor () -> Void, foregroundOnly: @escaping @MainActor () -> Void, stopped: @escaping @MainActor () -> Void)
    func update(units: Int64, saved: Int)
    func finish(success: Bool)
}
@MainActor final class MobileForegroundCameraLease: MobileCameraImportLease {
    var active: Bool { false }
    func begin(total: Int, granted: @escaping @MainActor () -> Void, foregroundOnly: @escaping @MainActor () -> Void, stopped: @escaping @MainActor () -> Void) { foregroundOnly() }
    func update(units: Int64, saved: Int) {}
    func finish(success: Bool) {}
}
@MainActor func mobileCameraImportLease() -> any MobileCameraImportLease {
#if os(iOS) && (SILVERPHASE_SONY_CAMERA_LAB || SILVERPHASE_SONY_CAMERA_CANDIDATE) && !targetEnvironment(macCatalyst)
    if #available(iOS 26, *), let bundleID = Bundle.main.bundleIdentifier,
       (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?
        .contains(bundleID + ".cameraImport.*") == true {
        return MobileSystemCameraLease(bundleID: bundleID)
    }
#endif
    return MobileForegroundCameraLease()
}

#if os(iOS) && (SILVERPHASE_SONY_CAMERA_LAB || SILVERPHASE_SONY_CAMERA_CANDIDATE) && !targetEnvironment(macCatalyst)
import BackgroundTasks

@available(iOS 26, *)
@MainActor private final class MobileSystemCameraLease: MobileCameraImportLease {
    private let bundleID: String
    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var onGrant: (@MainActor () -> Void)?
    private var unavailable: (@MainActor () -> Void)?
    private var stop: (@MainActor () -> Void)?
    private var total = 0
    private var units: Int64 = 0
    private var saved = 0
    var active: Bool { task != nil }
    init(bundleID: String) { self.bundleID = bundleID }

    private var title: String { T("Import from Camera", "从相机导入", "從相機匯入") }
    private var subtitle: String {
        T("Imported \(saved) of \(total)", "已导入 \(saved)／\(total) 张", "已匯入 \(saved)／\(total) 張")
    }
    func begin(total: Int, granted: @escaping @MainActor () -> Void, foregroundOnly: @escaping @MainActor () -> Void, stopped: @escaping @MainActor () -> Void) {
        guard total > 0, identifier == nil else { return }
        let id = bundleID + ".cameraImport." + UUID().uuidString
        identifier = id; self.total = total; units = 0; saved = 0; stop = stopped; unavailable = foregroundOnly; onGrant = granted
        // Register the concrete (never reused) identifier, not the plist wildcard.
        // Continued-processing registrations are exempt from launch-time registration.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] job in
            MainActor.assumeIsolated {
                guard let self, self.identifier == id, let task = job as? BGContinuedProcessingTask else {
                    job.setTaskCompleted(success: false); return
                }
                self.task = task; self.unavailable = nil
                self.onGrant?(); self.onGrant = nil
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.identifier == id else { return }
                        let callback = self.stop
                        self.finish(success: false)
                        callback?()
                    }
                }
                task.progress.totalUnitCount = Int64(self.total) * 1000
                task.progress.completedUnitCount = self.units
                task.updateTitle(self.title, subtitle: self.subtitle)
                MobileSonyCameraTrace.record("background import execution granted")
            }
        }
        guard registered else { declined(id); return }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: subtitle)
        request.strategy = .fail  // Do not queue unattended imports or reconnect later.
        if #available(iOS 27, *) {
            Task { @MainActor [weak self] in
                guard let self, self.identifier == id else { return }
                do { try await BGTaskScheduler.shared.submitTaskRequest(request) }
                catch { self.declined(id) }
            }
        } else {
            do { try BGTaskScheduler.shared.submit(request) }
            catch { declined(id) }
        }
    }
    private func declined(_ id: String) {
        guard identifier == id else { return }
        MobileSonyCameraTrace.record("background import unavailable; foreground only")
        let fallback = unavailable
        finish(success: false)
        fallback?()
    }
    func update(units: Int64, saved: Int) {
        guard identifier != nil else { return }
        self.units = max(self.units, min(Int64(total) * 1000, units))
        task?.progress.completedUnitCount = self.units
        if self.saved != saved {
            self.saved = saved
            task?.updateTitle(title, subtitle: subtitle)
        }
    }
    func finish(success: Bool) {
        guard let id = identifier else { return }
        identifier = nil; stop = nil; unavailable = nil; onGrant = nil
        if let task {
            self.task = nil
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
    }
}
#endif
#endif
