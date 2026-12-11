import BackgroundTasks
import Foundation

/// iOS 26 `BGContinuedProcessingTask`: keeps the app process running in the background
/// while the user's downloads are in progress, so the Live Activity keeps getting live
/// speed / ETA updates. The transfers themselves never depend on this — they run in the
/// background URLSession and finish even if iOS ends this task early.
@MainActor
final class ContinuedProcessingController {
    static let shared = ContinuedProcessingController()

    private var task: BGContinuedProcessingTask?
    private var pendingIdentifier: String?
    private var lastSubtitle = ""

    private init() {}

    /// Must match the wildcard entry in Info.plist › BGTaskSchedulerPermittedIdentifiers.
    private var identifierPrefix: String {
        (Bundle.main.bundleIdentifier ?? "com.mustafanabil.tanzeel") + ".downloads"
    }

    var isRunning: Bool { task != nil }

    /// Call from the foreground right after the user starts/resumes downloads.
    func beginIfNeeded() {
        guard AppSettings.continuedProcessingEnabled,
              task == nil, pendingIdentifier == nil,
              DownloadManager.shared.hasActive else { return }

        // Apple's guidance: one handler per concrete identifier, registered right before submit.
        let identifier = "\(identifierPrefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { bgTask in
            MainActor.assumeIsolated {
                ContinuedProcessingController.shared.attach(bgTask, identifier: identifier)
            }
        }
        guard registered else { return }

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: tr("حفظ الملفات", "Saving files"),
            subtitle: tr("جارٍ التحضير…", "Preparing…")
        )
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
            pendingIdentifier = identifier
        } catch {
            print("Continued processing submit failed:", error)
        }
    }

    func update(with snapshot: DownloadSnapshot) {
        guard let task else { return }

        if snapshot.activeCount == 0 {
            finish(success: snapshot.failedCount == 0)
            return
        }

        // Never report going backwards: iOS reads a shrinking or stuck progress as a task that
        // stopped working and ends it early.
        let units = min(999, Int64((snapshot.fraction * 1000).rounded()))
        if units > task.progress.completedUnitCount { task.progress.completedUnitCount = units }

        var parts = [TanzeelFormat.percent(snapshot.fraction)]
        if snapshot.speed > 0 { parts.append(TanzeelFormat.speed(snapshot.speed)) }
        if let eta = snapshot.eta { parts.append(TanzeelFormat.remaining(eta)) }
        let subtitle = parts.joined(separator: " • ")
        guard subtitle != lastSubtitle else { return }
        lastSubtitle = subtitle

        let title = snapshot.activeCount > 1
            ? tr("حفظ \(snapshot.activeCount) ملفات", "Saving \(snapshot.activeCount) files")
            : (snapshot.currentName.isEmpty ? tr("حفظ ملف", "Saving a file") : snapshot.currentName)
        task.updateTitle(title, subtitle: subtitle)
    }

    // MARK: - Private

    private func attach(_ bgTask: BGTask, identifier: String) {
        guard let continued = bgTask as? BGContinuedProcessingTask else {
            bgTask.setTaskCompleted(success: false)
            return
        }
        // Stale request, or the downloads already finished before the task started.
        guard identifier == pendingIdentifier, DownloadManager.shared.hasActive else {
            if identifier == pendingIdentifier { pendingIdentifier = nil }
            continued.setTaskCompleted(success: true)
            return
        }

        pendingIdentifier = nil
        task = continued
        lastSubtitle = ""
        continued.progress.totalUnitCount = 1000
        continued.expirationHandler = {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // iOS needs the resources back. Downloads keep running in the
                    // background URLSession; only the live UI updates pause.
                    ContinuedProcessingController.shared.finish(success: false)
                }
            }
        }
        update(with: DownloadManager.shared.snapshot)
    }

    private func finish(success: Bool) {
        guard let task else { return }
        self.task = nil
        lastSubtitle = ""
        task.progress.completedUnitCount = task.progress.totalUnitCount
        task.setTaskCompleted(success: success)
    }
}
