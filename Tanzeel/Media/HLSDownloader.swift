import AVFoundation
import UIKit

/// What we remember about each stream download across launches.
private struct StreamRecord: Codable {
    var title: String
    var audioOnly: Bool
    /// Location of the .movpkg, relative to NSHomeDirectory() (the container path changes between launches).
    var packagePath: String?
    /// The download finished but the MP4/M4A export hasn't completed yet.
    var needsExport: Bool
}

private enum HLSDownloadError: LocalizedError {
    case exportFailed
    case packageMissing

    var errorDescription: String? {
        switch self {
        case .exportFailed: return tr("تعذّر تحويل الفيديو", "Couldn't convert the video")
        case .packageMissing: return tr("الملف المؤقت للفيديو مفقود", "The temporary video file is missing")
        }
    }
}

/// Downloads HLS streams with `AVAssetDownloadURLSession` (keeps going in the background,
/// like the file engine), then converts the downloaded package to a plain MP4 / M4A that
/// the parent moves into the Files folder.
@MainActor
final class HLSDownloader: NSObject {
    static let shared = HLSDownloader()

    static var sessionIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "com.mustafanabil.tanzeel") + ".background-streams"
    }

    var onProgress: ((UUID, Double) -> Void)?
    var onStatus: ((UUID, String?) -> Void)?
    var onFinished: ((UUID) -> Void)?
    var onFailed: ((UUID, String) -> Void)?

    private let delegate = StreamSessionDelegate()
    private var session: AVAssetDownloadURLSession!
    private var tasks: [UUID: AVAssetDownloadTask] = [:]
    private var observations: [UUID: NSKeyValueObservation] = [:]
    private var records: [UUID: StreamRecord] = [:]
    private var starting: Set<UUID> = []
    private var exporting: Set<UUID> = []
    /// Tasks we cancelled on purpose — their completion events are ignored.
    private var cancelledTaskIDs: Set<Int> = []
    private var lastFraction: [UUID: Double] = [:]
    private var lastReport: [UUID: TimeInterval] = [:]
    private var backgroundCompletionHandler: (() -> Void)?
    private var eventsFinishedWithoutHandler = false

    private override init() {
        super.init()
        records = Self.loadRecords()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        session = AVAssetDownloadURLSession(configuration: config,
                                            assetDownloadDelegate: delegate,
                                            delegateQueue: .main)
    }

    // MARK: - Public API

    func start(id: UUID, url: URL, headers: [String: String], peakBitrate: Int, audioOnly: Bool, title: String,
               audioLanguage: String? = nil, audioName: String? = nil) {
        dropTask(for: id)
        deletePackage(for: id)
        try? FileManager.default.removeItem(at: DownloadPaths.stagedURL(for: id))
        records[id] = StreamRecord(title: title, audioOnly: audioOnly, packagePath: nil, needsExport: false)
        saveRecords()
        lastFraction[id] = 0
        starting.insert(id)

        let asset = AVURLAsset(url: url, options: Self.assetOptions(for: url, headers: headers))
        Task { @MainActor in
            let qualifier = await Self.qualifier(for: asset, peakBitrate: peakBitrate, audioOnly: audioOnly)
            let audioSelection = await Self.audioSelection(for: asset, language: audioLanguage, name: audioName)
            // Cancelled or restarted while we were reading the variants.
            guard self.starting.remove(id) != nil, self.records[id] != nil, self.tasks[id] == nil else { return }

            let configuration = AVAssetDownloadConfiguration(asset: asset, title: title)
            if let qualifier {
                configuration.primaryContentConfiguration.variantQualifiers = [qualifier]
            }
            if let audioSelection {
                configuration.primaryContentConfiguration.mediaSelections = [audioSelection]
            }
            let task = self.session.makeAssetDownloadTask(downloadConfiguration: configuration)
            task.taskDescription = id.uuidString
            self.tasks[id] = task
            self.observe(task, id: id)
            task.resume()
        }
    }

    func pause(id: UUID) {
        tasks[id]?.suspend()
    }

    @discardableResult
    func resume(id: UUID) -> Bool {
        if starting.contains(id) || exporting.contains(id) { return true }
        if records[id]?.needsExport == true {
            export(id)
            return true
        }
        guard let task = tasks[id] else { return false }
        task.resume()
        return true
    }

    func cancel(id: UUID) {
        starting.remove(id)
        dropTask(for: id)
        deletePackage(for: id)
        records[id] = nil
        lastFraction[id] = nil
        lastReport[id] = nil
        saveRecords()
    }

    /// True for transfers started on this (pre-1.3.1) engine.
    func owns(id: UUID) -> Bool { records[id] != nil }

    func hasTask(id: UUID) -> Bool {
        tasks[id] != nil || starting.contains(id) || exporting.contains(id) || records[id]?.needsExport == true
    }

    func reconcile() {
        session.getAllTasks { systemTasks in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    HLSDownloader.shared.attach(systemTasks)
                }
            }
        }
        resumePendingExports()
    }

    func setBackgroundCompletionHandler(_ handler: @escaping () -> Void) {
        backgroundCompletionHandler = handler
        if eventsFinishedWithoutHandler {
            eventsFinishedWithoutHandler = false
            backgroundEventsFinished()
        }
    }

    func appDidBecomeActive() {
        resumePendingExports()
    }

    // MARK: - Delegate callbacks (main queue)

    fileprivate func taskWillDownload(_ task: AVAssetDownloadTask, to location: URL) {
        guard let id = Self.id(of: task), records[id] != nil else { return }
        records[id]?.packagePath = Self.relativePath(for: location)
        saveRecords()
    }

    fileprivate func taskDidLoad(_ task: AVAssetDownloadTask, loaded: [NSValue], expected: CMTimeRange) {
        guard let id = Self.id(of: task) else { return }
        let total = expected.duration.seconds
        guard total.isFinite, total > 0 else { return }
        let done = loaded.reduce(0.0) { sum, value in
            let seconds = value.timeRangeValue.duration.seconds
            return sum + (seconds.isFinite ? seconds : 0)
        }
        report(id, fraction: done / total)
    }

    fileprivate func taskDidFinishDownloading(_ task: AVAssetDownloadTask, to location: URL) {
        guard let id = Self.id(of: task), records[id] != nil else { return }
        records[id]?.packagePath = Self.relativePath(for: location)
        saveRecords()
    }

    fileprivate func taskDidComplete(_ task: URLSessionTask, error: Error?) {
        if cancelledTaskIDs.remove(task.taskIdentifier) != nil { return }
        guard let id = Self.id(of: task) else { return }
        if let current = tasks[id], current.taskIdentifier != task.taskIdentifier { return }
        tasks[id] = nil
        observations[id] = nil

        guard records[id] != nil else { return }

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            deletePackage(for: id)
            records[id] = nil
            saveRecords()
            onFailed?(id, Self.message(for: error))
            return
        }

        report(id, fraction: 1, force: true)
        records[id]?.needsExport = true
        saveRecords()
        export(id)
    }

    fileprivate func backgroundEventsFinished() {
        guard let handler = backgroundCompletionHandler else {
            eventsFinishedWithoutHandler = true
            return
        }
        backgroundCompletionHandler = nil
        handler()
    }

    // MARK: - Export

    private func resumePendingExports() {
        for (id, record) in records where record.needsExport {
            export(id)
        }
    }

    private func export(_ id: UUID) {
        guard !exporting.contains(id), let record = records[id], record.needsExport else { return }
        guard let package = packageURL(for: record),
              FileManager.default.fileExists(atPath: package.path) else {
            records[id] = nil
            saveRecords()
            onFailed?(id, HLSDownloadError.packageMissing.localizedDescription)
            return
        }

        exporting.insert(id)
        onStatus?(id, record.audioOnly
                  ? tr("جارٍ التحويل إلى M4A…", "Converting to M4A…")
                  : tr("جارٍ التحويل إلى MP4…", "Converting to MP4…"))

        let backgroundTask = BackgroundTaskBox()
        backgroundTask.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.streamExport") {
            backgroundTask.end()
        }

        let staged = DownloadPaths.stagedURL(for: id)
        let audioOnly = record.audioOnly
        Task { @MainActor in
            let error = await Self.runExport(package: package, to: staged, audioOnly: audioOnly)
            self.exporting.remove(id)

            if let error {
                if UIApplication.shared.applicationState == .background {
                    // Probably interrupted by the system — try again when the app is opened.
                    self.onStatus?(id, tr("بيكمل التحويل لما تفتح التطبيق", "Conversion continues when you open the app"))
                } else {
                    self.deletePackage(for: id)
                    self.records[id] = nil
                    self.saveRecords()
                    self.onStatus?(id, nil)
                    self.onFailed?(id, HLSDownloadError.exportFailed.localizedDescription + " — " + error.localizedDescription)
                }
            } else {
                self.deletePackage(for: id)
                self.records[id] = nil
                self.lastFraction[id] = nil
                self.lastReport[id] = nil
                self.saveRecords()
                self.onStatus?(id, nil)
                self.onFinished?(id)
            }

            backgroundTask.end()
        }
    }

    /// Converts the downloaded .movpkg into a single MP4 (or M4A) at `output`.
    nonisolated private static func runExport(package: URL, to output: URL, audioOnly: Bool) async -> Error? {
        let asset = AVURLAsset(url: package)
        let fileType: AVFileType = audioOnly ? .m4a : .mp4
        let presets = audioOnly
            ? [AVAssetExportPresetAppleM4A]
            : [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        // Export to a file with the proper extension, then move it to the exact staged path.
        let temporary = output.deletingPathExtension()
            .appendingPathExtension(audioOnly ? "export.m4a" : "export.mp4")

        var lastError: Error = HLSDownloadError.exportFailed
        for preset in presets {
            try? FileManager.default.removeItem(at: temporary)
            guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            exporter.shouldOptimizeForNetworkUse = true
            do {
                try await exporter.export(to: temporary, as: fileType)
                try? FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: temporary, to: output)
                return nil
            } catch {
                lastError = error
            }
        }
        try? FileManager.default.removeItem(at: temporary)
        return lastError
    }

    // MARK: - Internals

    private func attach(_ systemTasks: [URLSessionTask]) {
        for task in systemTasks {
            guard let assetTask = task as? AVAssetDownloadTask,
                  let id = Self.id(of: task) else {
                task.cancel()
                continue
            }
            guard records[id] != nil else {
                cancelledTaskIDs.insert(task.taskIdentifier)
                task.cancel()
                continue
            }
            if tasks[id] == nil {
                tasks[id] = assetTask
                observe(assetTask, id: id)
            }
        }
    }

    private func observe(_ task: AVAssetDownloadTask, id: UUID) {
        observations[id] = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
            let fraction = progress.fractionCompleted
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    HLSDownloader.shared.report(id, fraction: fraction)
                }
            }
        }
    }

    private func report(_ id: UUID, fraction: Double, force: Bool = false) {
        guard fraction.isFinite else { return }
        let value = min(1, max(0, fraction))
        // Two sources (task progress + loaded time ranges): never move backwards.
        guard value >= (lastFraction[id] ?? 0) || force else { return }
        lastFraction[id] = value
        let now = ProcessInfo.processInfo.systemUptime
        guard force || value >= 1 || now - (lastReport[id] ?? 0) >= 0.25 else { return }
        lastReport[id] = now
        onProgress?(id, value)
    }

    private func dropTask(for id: UUID) {
        if let task = tasks[id] {
            cancelledTaskIDs.insert(task.taskIdentifier)
            task.cancel()
        }
        tasks[id] = nil
        observations[id] = nil
    }

    private func packageURL(for record: StreamRecord) -> URL? {
        guard let path = record.packagePath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path)
    }

    private func deletePackage(for id: UUID) {
        guard let record = records[id], let url = packageURL(for: record) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func relativePath(for location: URL) -> String {
        let home = NSHomeDirectory()
        var path = location.path
        if path.hasPrefix(home) { path = String(path.dropFirst(home.count)) }
        while path.hasPrefix("/") { path.removeFirst() }
        return path
    }

    private static func id(of task: URLSessionTask) -> UUID? {
        task.taskDescription.flatMap { UUID(uuidString: $0) }
    }

    private static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet: return tr("لا يوجد اتصال بالإنترنت", "No internet connection")
            case .timedOut: return tr("انتهت مهلة الاتصال بالخادم", "The server took too long to respond")
            case .networkConnectionLost: return tr("انقطع الاتصال أثناء النقل", "The connection was lost during the transfer")
            case .userAuthenticationRequired: return tr("الخادم يطلب تسجيل الدخول", "The server requires signing in")
            default: break
            }
        }
        return tr("تعذّر حفظ الوسائط: ", "Couldn't save the media: ") + error.localizedDescription
    }

    /// Picks the exact variant the user chose (matched by peak bitrate).
    nonisolated private static func qualifier(for asset: AVURLAsset, peakBitrate: Int, audioOnly: Bool) async -> AVAssetVariantQualifier? {
        if let variants = try? await asset.load(.variants), !variants.isEmpty {
            let rated = variants.filter { ($0.peakBitRate ?? 0) > 0 }
            let pool = rated.isEmpty ? variants : rated
            var chosen: AVAssetVariant?
            if audioOnly {
                let audio = pool.filter { $0.videoAttributes == nil }
                chosen = (audio.isEmpty ? pool : audio).min { ($0.peakBitRate ?? 0) < ($1.peakBitRate ?? 0) }
            } else if peakBitrate > 0 {
                let target = Double(peakBitrate)
                let video = pool.filter { $0.videoAttributes != nil }
                let candidates = video.isEmpty ? pool : video
                let exact = candidates.first { abs(($0.peakBitRate ?? 0) - target) < 1 }
                let below = candidates.filter { ($0.peakBitRate ?? 0) <= target }
                    .max { ($0.peakBitRate ?? 0) < ($1.peakBitRate ?? 0) }
                let lowest = candidates.min { ($0.peakBitRate ?? 0) < ($1.peakBitRate ?? 0) }
                chosen = exact ?? below ?? lowest
            }
            if let chosen { return AVAssetVariantQualifier(variant: chosen) }
        }
        guard peakBitrate > 0 else { return nil }
        let predicate = NSPredicate(format: "peakBitRate <= %@", NSNumber(value: peakBitrate + 1))
        return AVAssetVariantQualifier(predicate: predicate)
    }

    /// The alternate audio rendition the user picked (language and/or NAME from EXT-X-MEDIA).
    nonisolated private static func audioSelection(for asset: AVURLAsset, language: String?, name: String?) async -> AVMediaSelection? {
        guard language != nil || name != nil,
              let group = try? await asset.loadMediaSelectionGroup(for: .audible),
              let preferred = try? await asset.load(.preferredMediaSelection) else { return nil }
        let options = group.options
        let byName = name.flatMap { n in options.first { $0.displayName.caseInsensitiveCompare(n) == .orderedSame } }
        let byLanguage = language.flatMap { lang in
            options.first { ($0.extendedLanguageTag ?? $0.locale?.identifier ?? "").lowercased().hasPrefix(lang.lowercased()) }
        }
        guard let option = byName ?? byLanguage,
              let selection = preferred.mutableCopy() as? AVMutableMediaSelection else { return nil }
        selection.select(option, in: group)
        return selection
    }

    private static func assetOptions(for url: URL, headers: [String: String]) -> [String: Any] {
        var options: [String: Any] = [:]
        var extra: [String: String] = [:]
        for (field, value) in headers {
            switch field.lowercased() {
            case "cookie":
                if let host = url.host {
                    let cookies: [HTTPCookie] = value.split(separator: ";").compactMap { pair in
                        let parts = pair.split(separator: "=", maxSplits: 1)
                        guard parts.count == 2 else { return nil }
                        let name = parts[0].trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty else { return nil }
                        return HTTPCookie(properties: [
                            .name: name,
                            .value: parts[1].trimmingCharacters(in: .whitespaces),
                            .domain: host,
                            .path: "/"
                        ])
                    }
                    if !cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = cookies }
                }
            case "user-agent":
                options[AVURLAssetHTTPUserAgentKey] = value
            default:
                extra[field] = value
            }
        }
        // Widely used AVURLAsset option for extra request headers (e.g. Referer) on segment requests.
        if !extra.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = extra }
        return options
    }

    // MARK: - Persistence

    private static var recordsURL: URL {
        DownloadPaths.support.appendingPathComponent("streams.json")
    }

    private static func loadRecords() -> [UUID: StreamRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let raw = try? JSONDecoder().decode([String: StreamRecord].self, from: data) else { return [:] }
        var result: [UUID: StreamRecord] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) { result[id] = value }
        }
        return result
    }

    private func saveRecords() {
        var raw: [String: StreamRecord] = [:]
        for (id, record) in records { raw[id.uuidString] = record }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? data.write(to: Self.recordsURL, options: [.atomic])
    }
}

/// Holds a background-task identifier so both the expiration handler and the export can end it.
final class BackgroundTaskBox: @unchecked Sendable {
    var id: UIBackgroundTaskIdentifier = .invalid

    func end() {
        // The expiration handler runs on the main thread and must end the task before returning.
        if Thread.isMainThread {
            endNow()
        } else {
            DispatchQueue.main.async { self.endNow() }
        }
    }

    private func endNow() {
        guard id != .invalid else { return }
        let identifier = id
        id = .invalid
        MainActor.assumeIsolated {
            UIApplication.shared.endBackgroundTask(identifier)
        }
    }
}

/// Receives AVAssetDownloadURLSession callbacks on the main queue and forwards them.
private final class StreamSessionDelegate: NSObject, AVAssetDownloadDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        MainActor.assumeIsolated {
            HLSDownloader.shared.taskWillDownload(assetDownloadTask, to: location)
        }
    }

    func urlSession(_ session: URLSession,
                    assetDownloadTask: AVAssetDownloadTask,
                    didLoad timeRange: CMTimeRange,
                    totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                    timeRangeExpectedToLoad: CMTimeRange) {
        MainActor.assumeIsolated {
            HLSDownloader.shared.taskDidLoad(assetDownloadTask, loaded: loadedTimeRanges, expected: timeRangeExpectedToLoad)
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated {
            HLSDownloader.shared.taskDidFinishDownloading(assetDownloadTask, to: location)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            HLSDownloader.shared.taskDidComplete(task, error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            HLSDownloader.shared.backgroundEventsFinished()
        }
    }
}
