import BackgroundTasks
import Network
import UIKit

/// Keeps a transfer alive when the user leaves the app.
/// iOS 26+: a continued-processing task with a system progress banner.
/// Older iOS: a regular background task (about 30 seconds), and the screen stays awake while the app is open.
@MainActor
final class BackgroundActivity {
    static let shared = BackgroundActivity()

    nonisolated static var identifier: String {
        (Bundle.main.bundleIdentifier ?? "com.mustafanabil.barq") + ".transfer"
    }

    private var legacyTask: UIBackgroundTaskIdentifier = .invalid
    private var continuedTask: AnyObject?
    private var running = false
    private var title = ""
    private var fraction: Double = 0

    private init() {}

    /// Must run during app launch.
    nonisolated static func registerHandlers() {
        if #available(iOS 26.0, *) {
            _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                Task { @MainActor in BackgroundActivity.shared.attach(task) }
            }
        }
    }

    func begin(title: String) {
        running = true
        self.title = title
        fraction = 0
        UIApplication.shared.isIdleTimerDisabled = true
        if legacyTask == .invalid {
            legacyTask = UIApplication.shared.beginBackgroundTask(withName: "Barq transfer") { [weak self] in
                Task { @MainActor in self?.endLegacy() }
            }
        }
        if #available(iOS 26.0, *) {
            let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: title,
                                                           subtitle: BarqL10n.text("Starting…"))
            request.strategy = .fail
            try? BGTaskScheduler.shared.submit(request)
        }
    }

    func update(fraction: Double, subtitle: String) {
        self.fraction = fraction
        if #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(fraction * 1000)
            task.updateTitle(title, subtitle: subtitle)
        }
    }

    func end(success: Bool) {
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
        endLegacy()
        if #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = success ? 1000 : task.progress.completedUnitCount
            task.setTaskCompleted(success: success)
        }
        continuedTask = nil
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGContinuedProcessingTask) {
        guard running else {
            task.setTaskCompleted(success: true)
            return
        }
        continuedTask = task
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = Int64(fraction * 1000)
        task.expirationHandler = {
            Task { @MainActor in BackgroundActivity.shared.continuedTask = nil }
        }
    }

    private func endLegacy() {
        if legacyTask != .invalid {
            UIApplication.shared.endBackgroundTask(legacyTask)
            legacyTask = .invalid
        }
    }
}

/// Tells whether the iPhone is joined to a Wi-Fi network (router or hotspot).
/// Used for the Turbo tip: a phone joined to a network splits its radio time between
/// that network and the direct link.
@MainActor
final class WiFiMonitor: ObservableObject {
    static let shared = WiFiMonitor()

    @Published private(set) var isOnWiFi = false

    private var monitor: NWPathMonitor?

    private init() { start() }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let joined = path.status == .satisfied
                && path.availableInterfaces.contains { $0.type == .wifi && $0.name.hasPrefix("en") }
            Task { @MainActor in self?.isOnWiFi = joined }
        }
        monitor.start(queue: DispatchQueue(label: "barq.wifi"))
    }
}
