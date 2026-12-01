import Foundation
import Observation
import UIKit

/// The download engine.
///
/// Background strategy (the core requirement of the app):
/// 1. Every transfer runs in a *background* `URLSession`. The transfer is executed by the
///    system daemon (nsurlsessiond), not by our process — so it keeps going with no time
///    limit while the app is in the background, suspended, or even terminated by iOS,
///    until the file is complete. iOS relaunches the app in the background when it's done.
/// 2. Resumable: pausing, failures and app termination produce resume data, so the
///    transfer continues from the last byte instead of restarting.
/// 3. While transfers run, an iOS 26 `BGContinuedProcessingTask` keeps the app process
///    alive in the background, so the Live Activity gets live progress, speed and ETA.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    static var sessionIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "com.mustafanabil.tanzeel") + ".background-downloads"
    }

    private(set) var items: [DownloadItem] = []
    private(set) var speeds: [UUID: Double] = [:]
    private(set) var snapshot = DownloadSnapshot()

    private let delegate = DownloadSessionDelegate()
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var tasks: [UUID: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var meters: [UUID: SpeedMeter] = [:]
    @ObservationIgnored private var pausing: Set<UUID> = []
    @ObservationIgnored private var removing: Set<UUID> = []
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var backgroundCompletionHandler: (() -> Void)?
    @ObservationIgnored private var finishedEventsWithoutHandler = false
    @ObservationIgnored private var didReconcile = false

    private init() {
        items = DownloadStore.load()

        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true      // relaunch the app when transfers finish
        config.isDiscretionary = false              // start now, don't wait for Wi-Fi/charging
        config.allowsCellularAccess = true          // per-request setting narrows this
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.httpMaximumConnectionsPerHost = AppSettings.maxConnectionsPerHost
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 7 * 24 * 60 * 60 // a full week per file
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        reconcileWithSystem()
    }

    // MARK: - Public API

    @discardableResult
    func add(urls: [URL], customName: String? = nil, headers: [String: String]? = nil) -> Int {
        let fresh = urls.filter { url in
            !StreamingHostBlocklist.isBlocked(url)
            && !items.contains { $0.url == url && $0.state != .completed }
        }
        guard !fresh.isEmpty else { return 0 }

        if !items.contains(where: { $0.state.isActive || $0.state == .paused }) {
            AppSettings.batchStartedAt = Date()
        }

        let trimmedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let useCustom = fresh.count == 1 && !trimmedName.isEmpty

        for url in fresh {
            let name = useCustom ? FileNamer.sanitize(trimmedName) : FileNamer.initialName(for: url)
            var item = DownloadItem(id: UUID(), url: url, fileName: name, hasCustomName: useCustom, state: .waiting)
            item.requestHeaders = (headers?.isEmpty ?? true) ? nil : headers
            items.insert(item, at: 0)
            startTask(for: item.id)
        }

        NotificationService.shared.requestAuthorizationIfNeeded()
        didChange(forceActivity: true)
        ContinuedProcessingController.shared.beginIfNeeded()
        return fresh.count
    }

    func pause(_ id: UUID) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        items[index].state = .paused
        items[index].errorMessage = nil
        speeds[id] = nil
        meters[id] = nil

        if let task = tasks[id] {
            cancelKeepingResumeData(id: id, task: task)
        }
        didChange(forceActivity: true)
    }

    private func cancelKeepingResumeData(id: UUID, task: URLSessionDownloadTask) {
        pausing.insert(id)
        task.cancel(byProducingResumeData: { data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let data { DownloadStore.saveResumeData(data, for: id) }
                }
            }
        })
    }

    func resume(_ id: UUID) {
        guard let index = index(of: id) else { return }
        let state = items[index].state
        guard state == .paused || state == .failed || state == .waiting else { return }
        if state == .failed { items[index].retryCount = 0 }
        if !items.contains(where: { $0.id != id && ($0.state.isActive || $0.state == .paused) }) {
            AppSettings.batchStartedAt = Date()
        }
        startTask(for: id)
        didChange(forceActivity: true)
        ContinuedProcessingController.shared.beginIfNeeded()
    }

    func toggle(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if item.state.isActive { pause(id) } else { resume(id) }
    }

    func pauseAll() {
        for item in items where item.state.isActive { pause(item.id) }
    }

    func resumeAll() {
        for item in items where item.state == .paused || item.state == .failed { resume(item.id) }
    }

    func remove(_ id: UUID, deleteFile: Bool) {
        guard let index = index(of: id) else { return }
        let item = items[index]
        if let task = tasks[id] {
            removing.insert(id)
            task.cancel()
            tasks[id] = nil
        }
        DownloadStore.deleteResumeData(for: id)
        try? FileManager.default.removeItem(at: DownloadPaths.stagedURL(for: id))
        if deleteFile, let url = item.localURL {
            try? FileManager.default.removeItem(at: url)
        }
        items.remove(at: index)
        speeds[id] = nil
        meters[id] = nil
        didChange(forceActivity: true)
    }

    func clearCompleted() {
        items.removeAll { $0.state == .completed }
        didChange(forceActivity: false)
    }

    var hasActive: Bool { items.contains { $0.state.isActive } }
    var hasPausedOrFailed: Bool { items.contains { $0.state == .paused || $0.state == .failed } }

    /// Called when the scene becomes active.
    func appDidBecomeActive() {
        let shared = SharedInbox.drain()
        if !shared.isEmpty { add(urls: shared) }
        for item in items where item.state.isActive && tasks[item.id] == nil && didReconcile {
            startTask(for: item.id)
        }
        // Foreground is the only moment a Live Activity / continued task can be started.
        recomputeSnapshot()
        LiveActivityController.shared.sync(snapshot, force: true)
        if hasActive { ContinuedProcessingController.shared.beginIfNeeded() }
    }

    func appDidEnterBackground() {
        saveNow()
        recomputeSnapshot()
        LiveActivityController.shared.sync(snapshot, force: true)
    }

    // MARK: - Background session plumbing

    func setBackgroundCompletionHandler(_ handler: @escaping () -> Void) {
        backgroundCompletionHandler = handler
        if finishedEventsWithoutHandler {
            finishedEventsWithoutHandler = false
            backgroundEventsFinished()
        }
    }

    func backgroundEventsFinished() {
        saveNow()
        recomputeSnapshot()
        guard let handler = backgroundCompletionHandler else {
            finishedEventsWithoutHandler = true
            LiveActivityController.shared.sync(snapshot, force: true)
            return
        }
        backgroundCompletionHandler = nil
        let current = snapshot
        Task { @MainActor in
            await LiveActivityController.shared.syncAndWait(current)
            handler()
        }
    }

    // MARK: - Delegate callbacks (main actor)

    func handleProgress(id: UUID, taskIdentifier: Int, written: Int64, expected: Int64) {
        guard let index = index(of: id), isCurrent(id, taskIdentifier) else { return }
        guard items[index].state.isActive else { return }
        items[index].state = .downloading
        items[index].bytesWritten = max(0, written)
        if expected > 0 { items[index].totalBytes = expected }
        items[index].errorMessage = nil

        let meter = meters[id] ?? SpeedMeter()
        meter.add(bytes: written)
        meters[id] = meter
        speeds[id] = meter.speed

        recomputeSnapshot()
        ensureTicker()
    }

    func finalizeStagedFile(id: UUID, suggestedName: String?, mimeType: String?) {
        let staged = DownloadPaths.stagedURL(for: id)
        guard let index = index(of: id) else {
            try? FileManager.default.removeItem(at: staged)
            return
        }
        // Already finalized (e.g. by the relaunch check) — nothing left to move.
        guard items[index].state != .completed,
              FileManager.default.fileExists(atPath: staged.path) else { return }
        let item = items[index]
        let name = FileNamer.finalName(current: item.fileName,
                                       isCustom: item.hasCustomName,
                                       suggested: suggestedName,
                                       mimeType: mimeType)
        var destination = FileNamer.uniqueURL(in: DownloadPaths.documents, for: name)
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? destination.setResourceValues(values)

            let size: Int? = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            items[index].state = .completed
            items[index].fileName = destination.lastPathComponent
            items[index].localFileName = destination.lastPathComponent
            items[index].completedAt = Date()
            items[index].errorMessage = nil
            if let size {
                items[index].bytesWritten = Int64(size)
                items[index].totalBytes = Int64(size)
            } else if items[index].totalBytes > 0 {
                items[index].bytesWritten = items[index].totalBytes
            }
            DownloadStore.deleteResumeData(for: id)
            NotificationService.shared.notifyFinished(fileName: destination.lastPathComponent)
        } catch {
            items[index].state = .failed
            items[index].errorMessage = tr("تعذّر نقل الملف إلى مجلد التنزيلات", "Couldn't move the file into the downloads folder")
        }
        speeds[id] = nil
        meters[id] = nil
        tasks[id] = nil
        didChange(forceActivity: true)
        notifyIfBatchFinished()
    }

    func handleServerError(id: UUID, taskIdentifier: Int, statusCode: Int) {
        guard let index = index(of: id), isCurrent(id, taskIdentifier) else { return }
        tasks[id] = nil
        DownloadStore.deleteResumeData(for: id)
        items[index].state = .failed
        items[index].errorMessage = Self.httpMessage(statusCode)
        speeds[id] = nil
        meters[id] = nil
        didChange(forceActivity: true)
        notifyIfBatchFinished()
    }

    func handleLocalFailure(id: UUID, taskIdentifier: Int, message: String) {
        guard let index = index(of: id), isCurrent(id, taskIdentifier) else { return }
        tasks[id] = nil
        items[index].state = .failed
        items[index].errorMessage = message
        speeds[id] = nil
        meters[id] = nil
        didChange(forceActivity: true)
    }

    func handleCompletion(id: UUID, taskIdentifier: Int, info: CompletionInfo) {
        if let data = info.resumeData { DownloadStore.saveResumeData(data, for: id) }

        if removing.remove(id) != nil { return }
        guard let index = index(of: id) else { return }

        // A stale task (e.g. an old one cancelled during relaunch) — keep its resume data only.
        if let current = tasks[id], current.taskIdentifier != taskIdentifier { return }
        tasks[id] = nil
        speeds[id] = nil
        meters[id] = nil

        if pausing.remove(id) != nil {
            items[index].state = .paused
            didChange(forceActivity: true)
            return
        }

        // Success was already handled in finalizeStagedFile / handleServerError.
        if info.succeeded {
            if items[index].state.isActive {
                // Finished without a file (very rare): retry from scratch.
                scheduleRetry(id, message: tr("إعادة المحاولة…", "Retrying…"))
            }
            didChange(forceActivity: false)
            return
        }

        guard items[index].state.isActive else {
            didChange(forceActivity: false)
            return
        }

        if info.isCancelled {
            // Cancelled by the system (e.g. the app was force-quit). Pick up where we stopped.
            startTask(for: id)
        } else if info.isTransient && items[index].retryCount < 8 {
            scheduleRetry(id, message: (info.message ?? tr("خطأ في الشبكة", "Network error")) + tr(" — إعادة المحاولة…", " — retrying…"))
        } else {
            items[index].state = .failed
            items[index].errorMessage = info.message ?? tr("فشل التحميل", "Download failed")
            notifyIfBatchFinished()
        }
        didChange(forceActivity: true)
    }

    // MARK: - Internals

    private func index(of id: UUID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    private func isCurrent(_ id: UUID, _ taskIdentifier: Int) -> Bool {
        guard let task = tasks[id] else { return true }
        return task.taskIdentifier == taskIdentifier
    }

    private func makeRequest(for item: DownloadItem) -> URLRequest {
        var request = URLRequest(url: item.url)
        request.allowsCellularAccess = AppSettings.allowsCellular
        request.setValue("Tanzeel/1.0 (iPhone; iOS)", forHTTPHeaderField: "User-Agent")
        for (field, value) in item.requestHeaders ?? [:] {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if item.requestHeaders?["Cookie"] != nil {
            // Use the browser's cookies exactly as captured.
            request.httpShouldHandleCookies = false
        }
        return request
    }

    private func startTask(for id: UUID) {
        guard let index = index(of: id), tasks[id] == nil else { return }

        let task: URLSessionDownloadTask
        if let data = DownloadStore.resumeData(for: id) {
            task = session.downloadTask(withResumeData: data)
            DownloadStore.deleteResumeData(for: id)
        } else {
            task = session.downloadTask(with: makeRequest(for: items[index]))
            items[index].bytesWritten = 0
        }
        task.taskDescription = id.uuidString
        tasks[id] = task
        items[index].state = items[index].bytesWritten > 0 ? .downloading : .waiting
        items[index].errorMessage = nil
        task.resume()
        ensureTicker()
    }

    private func scheduleRetry(_ id: UUID, message: String) {
        guard let index = index(of: id) else { return }
        items[index].retryCount += 1
        items[index].state = .waiting
        items[index].errorMessage = message
        let delay = min(60, pow(2, Double(items[index].retryCount)))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let i = self.index(of: id),
                      self.items[i].state == .waiting, self.tasks[id] == nil else { return }
                self.startTask(for: id)
                self.didChange(forceActivity: false)
            }
        }
    }

    /// Re-attaches to transfers that kept running while the app was not alive.
    private func reconcileWithSystem() {
        session.getAllTasks { [weak self] systemTasks in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.attach(systemTasks)
                }
            }
        }
    }

    private func attach(_ systemTasks: [URLSessionTask]) {
        for task in systemTasks {
            guard let downloadTask = task as? URLSessionDownloadTask,
                  let description = task.taskDescription,
                  let id = UUID(uuidString: description),
                  let index = index(of: id),
                  items[index].state != .completed else {
                task.cancel()
                continue
            }
            tasks[id] = downloadTask
            if items[index].state == .paused || items[index].state == .failed {
                // The user paused it before the app died — make sure it stays paused.
                items[index].state = .paused
                cancelKeepingResumeData(id: id, task: downloadTask)
                continue
            }
            let received = downloadTask.countOfBytesReceived
            let expected = downloadTask.countOfBytesExpectedToReceive
            if received > 0 { items[index].bytesWritten = received }
            if expected > 0 { items[index].totalBytes = expected }
            items[index].state = received > 0 ? .downloading : .waiting
        }

        // Files that finished while we weren't around but never got finalized.
        for item in items where item.state != .completed {
            if FileManager.default.fileExists(atPath: DownloadPaths.stagedURL(for: item.id).path) {
                finalizeStagedFile(id: item.id, suggestedName: nil, mimeType: nil)
            }
        }

        // Give the session a moment to deliver pending "cancelled + resume data" events
        // (this happens after a force-quit), then restart anything that is orphaned.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.didReconcile = true
                for item in self.items where item.state.isActive && self.tasks[item.id] == nil {
                    self.startTask(for: item.id)
                }
                self.didChange(forceActivity: false)
            }
        }
        didChange(forceActivity: false)
    }

    private func didChange(forceActivity: Bool) {
        recomputeSnapshot()
        scheduleSave()
        if hasActive { ensureTicker() }
        LiveActivityController.shared.sync(snapshot, force: forceActivity)
        ContinuedProcessingController.shared.update(with: snapshot)
    }

    private func recomputeSnapshot() {
        let batchStart = AppSettings.batchStartedAt
        var s = DownloadSnapshot()
        var latestFinish: Date = .distantPast
        var downloadingName: String?
        var waitingName: String?

        for item in items {
            let inBatch: Bool
            switch item.state {
            case .waiting, .downloading:
                s.activeCount += 1
                inBatch = true
                if item.state == .downloading {
                    if downloadingName == nil { downloadingName = item.fileName }
                } else if waitingName == nil {
                    waitingName = item.fileName
                }
            case .paused:
                s.pausedCount += 1
                inBatch = true
            case .failed:
                inBatch = item.createdAt >= batchStart
                if inBatch { s.failedCount += 1 }
            case .completed:
                inBatch = (item.completedAt ?? .distantPast) >= batchStart
                if inBatch { s.completedInBatch += 1 }
                if let done = item.completedAt, done > latestFinish {
                    latestFinish = done
                    s.lastFinishedName = item.fileName
                }
            }
            guard inBatch else { continue }
            s.batchTotal += 1
            if item.totalBytes > 0 {
                s.expectedBytes += item.totalBytes
                s.writtenBytes += min(item.bytesWritten, item.totalBytes)
            } else if item.state == .completed {
                s.expectedBytes += item.bytesWritten
                s.writtenBytes += item.bytesWritten
            }
            if item.state.isActive { s.speed += speeds[item.id] ?? 0 }
        }
        s.currentName = downloadingName ?? waitingName ?? s.lastFinishedName
        if snapshot != s { snapshot = s }
    }

    private func ensureTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// Once per second: decay stale speeds, refresh the Live Activity and the system progress.
    private func tick() {
        for (id, meter) in meters {
            let speed = meter.speed
            if speeds[id] != speed { speeds[id] = speed }
        }
        recomputeSnapshot()
        LiveActivityController.shared.sync(snapshot, force: false)
        ContinuedProcessingController.shared.update(with: snapshot)

        if !hasActive {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        DownloadStore.save(items)
    }

    private func notifyIfBatchFinished() {
        guard !hasActive else { return }
        let s = snapshot
        guard s.batchTotal > 1 else { return }
        NotificationService.shared.notifyBatchFinished(completed: s.completedInBatch, failed: s.failedCount)
    }

    private static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401, 403: return tr("الخادم رفض الوصول (\(code)) — قد يكون الرابط منتهي الصلاحية", "The server denied access (\(code)) — the link may have expired")
        case 404, 410: return tr("الملف غير موجود على الخادم (\(code))", "File not found on the server (\(code))")
        case 416: return tr("لا يمكن استكمال التحميل من الخادم (416)", "The server can't resume this download (416)")
        case 429: return tr("طلبات كثيرة — حاول لاحقاً (429)", "Too many requests — try again later (429)")
        case 500...599: return tr("خطأ في الخادم (\(code))", "Server error (\(code))")
        default: return tr("استجابة غير متوقعة من الخادم (\(code))", "Unexpected server response (\(code))")
        }
    }
}

/// Rolling-window transfer speed (last ~5 seconds).
final class SpeedMeter {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    func add(bytes: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = samples.last, bytes < last.bytes { samples.removeAll() } // restarted
        samples.append((now, bytes))
        samples.removeAll { now - $0.time > 5 }
    }

    var speed: Double {
        let now = ProcessInfo.processInfo.systemUptime
        guard let first = samples.first, let last = samples.last else { return 0 }
        if now - last.time > 3 { return 0 } // stalled
        let span = max(last.time - first.time, 0.5)
        guard samples.count > 1 else { return 0 }
        return Double(last.bytes - first.bytes) / span
    }
}
