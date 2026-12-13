import Foundation
import UIKit

/// What the user picked, kept so a fresh link can be matched to the same quality.
struct StreamSelection: Codable {
    // HLS
    var mediaURL: URL?
    var audioURL: URL?
    var height: Int?
    var bandwidth: Int
    var audioLanguage: String?
    var audioName: String?
    // DASH
    var videoID: String?
    var audioID: String?
}

/// One stream transfer, persisted across launches.
private struct StreamJob: Codable {
    var manifest: URL
    var headers: [String: String]
    var kind: StreamKind
    var audioOnly: Bool
    var title: String
    var selection: StreamSelection
    var tracks: [SegmentTrack]?
    /// done[track][segment]
    var done: [[Bool]] = []
    var initDone: [Bool] = []
    /// 0 = full speed lane, then 2, then 1 connection.
    var lane: Int = 0
    var bytes: Int64 = 0
    /// Consecutive "refused" answers on the single-connection lane.
    var strikes: Int = 0

    var totalSegments: Int { (tracks ?? []).reduce(0) { $0 + $1.segments.count + ($1.initSegment == nil ? 0 : 1) } }
    /// Counts an init segment only for tracks that have one — `initDone` is also `true` for
    /// tracks without one, and counting those made a job look complete with its last segment(s)
    /// still missing: the merge then started, found the gap, and started again, forever.
    var finishedSegments: Int {
        var count = done.reduce(0) { $0 + $1.filter { $0 }.count }
        for (t, track) in (tracks ?? []).enumerated()
        where track.initSegment != nil && initDone.indices.contains(t) && initDone[t] {
            count += 1
        }
        return count
    }
}

/// Downloads HLS and MPEG-DASH streams segment by segment on **background** URLSessions,
/// so iOS keeps transferring while the app is suspended or closed.
///
/// - Finished segments stay on disk: a pause, a drop, a relaunch or an expired link never
///   loses them. A fresh link (caught again in the browser or pasted) is matched to the same
///   quality and the transfer continues with the missing segments only.
/// - Servers that limit parallel connections are detected (403 / 429 / 503 bursts) and the
///   job steps down to 2 and then 1 connection instead of failing; the site is remembered.
/// - When every segment is in, `StreamAssembler` builds the MP4 / M4A on device.
@MainActor
final class StreamEngine: NSObject {
    static let shared = StreamEngine()

    var onProgress: ((UUID, Double) -> Void)?
    var onStatus: ((UUID, String?) -> Void)?
    var onFinished: ((UUID) -> Void)?
    var onFailed: ((UUID, String) -> Void)?
    /// The link stopped working (403 / 410…): the item should ask for a fresh link.
    var onExpired: ((UUID, String) -> Void)?
    var onNote: ((UUID, String?) -> Void)?
    /// Merge progress (0…1) while segments are being put together; nil when not merging.
    var onMerge: ((UUID, Double?) -> Void)?

    static let lanes = [0, 2, 1]
    static func identifier(lane: Int) -> String {
        (Bundle.main.bundleIdentifier ?? "com.mustafanabil.tanzeel") + ".streams" + (lane == 0 ? "" : ".l\(lane)")
    }
    static var identifiers: [String] { lanes.map(identifier(lane:)) }

    private var jobs: [UUID: StreamJob] = [:]
    private var sessions: [Int: URLSession] = [:]
    private var running: [UUID: [String: URLSessionDownloadTask]] = [:]
    private var planning: Set<UUID> = []
    private var assembling: Set<UUID> = []
    /// Assemblies iOS cut short in the background; resumed when the app is opened.
    private var interruptedAssembly: Set<UUID> = []
    /// The running merge for each job, so a pause (or a stuck merge) can stop it.
    private var assemblyTasks: [UUID: Task<Void, Never>] = [:]
    /// When each running merge last moved forward.
    private var assemblyBeat: [UUID: Date] = [:]
    private var assemblyRestarts: [UUID: Int] = [:]
    private var paused: Set<UUID> = []
    private var recentFailures: [UUID: [TimeInterval]] = [:]
    private var segmentFailures: [UUID: [String: Int]] = [:]
    private var steppingDown: Set<UUID> = []
    /// Segments queued while the app was in the background (iOS may hold those back).
    private var heldBack: [UUID: Set<String>] = [:]
    private var lastReport: [UUID: TimeInterval] = [:]
    private var completionHandlers: [String: () -> Void] = [:]
    private var saveWork: DispatchWorkItem?
    private let delegate = StreamTaskDelegate()

    /// Enough for nearly every film to be queued in full while the app is in the foreground:
    /// iOS treats tasks created later from the background as optional and may hold them back.
    private static let maxQueued = 2000

    private override init() {
        super.init()
        jobs = Self.loadJobs()
        if AppSettings.clearedOldConnectionLimits {
            for id in jobs.keys { jobs[id]?.lane = 0 }
            save()
        }
        for lane in Self.lanes {
            let config = URLSessionConfiguration.background(withIdentifier: Self.identifier(lane: lane))
            config.sessionSendsLaunchEvents = true
            config.isDiscretionary = false
            config.allowsCellularAccess = true
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
            config.httpMaximumConnectionsPerHost = lane == 0 ? min(8, max(2, AppSettings.connectionsPerServer)) : lane
            config.timeoutIntervalForRequest = 90
            config.timeoutIntervalForResource = 7 * 24 * 60 * 60
            sessions[lane] = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    // MARK: - Public API

    func owns(id: UUID) -> Bool { jobs[id] != nil }

    func hasTask(id: UUID) -> Bool {
        !(running[id]?.isEmpty ?? true) || planning.contains(id) || assembling.contains(id)
    }

    func progress(id: UUID) -> Double? {
        guard let job = jobs[id], job.totalSegments > 0 else { return nil }
        return Double(job.finishedSegments) / Double(job.totalSegments)
    }

    /// Starts (or continues) a transfer. A job that already exists keeps its finished segments.
    func start(id: UUID, manifest: URL, headers: [String: String], kind: StreamKind,
               selection: StreamSelection, audioOnly: Bool, title: String) {
        paused.remove(id)
        if jobs[id] == nil {
            var job = StreamJob(manifest: manifest, headers: headers, kind: kind, audioOnly: audioOnly,
                                title: title, selection: selection)
            if let host = manifest.host, let remembered = AppSettings.connectionLimit(for: host) {
                job.lane = remembered <= 1 ? 1 : (remembered <= 2 ? 2 : 0)
            }
            jobs[id] = job
            save()
        }
        run(id)
    }

    /// Segments queued from the background that haven't started: queue them again normally.
    func appDidBecomeActive() {
        for id in interruptedAssembly where jobs[id] != nil && !paused.contains(id) { assemble(id) }
        interruptedAssembly.removeAll()
        let held = heldBack
        heldBack = [:]
        for (id, keys) in held where jobs[id] != nil && !paused.contains(id) {
            var replaced = false
            for key in keys {
                guard let task = running[id]?[key], task.countOfBytesReceived == 0 else { continue }
                running[id]?[key] = nil
                task.cancel()
                replaced = true
            }
            if replaced { enqueue(id) }
        }
    }

    func pause(id: UUID) {
        paused.insert(id)
        cancelTasks(id)
        if let merge = assemblyTasks[id] {
            DiagnosticsLog.add("merge \(id.uuidString.prefix(8)) stopped by pause")
            merge.cancel()
        }
    }

    /// Makes sure a job is moving: merges a fully transferred job that nobody is merging, or
    /// queues its missing segments. Returns false when the engine doesn't know the job.
    @discardableResult
    func ensureRunning(id: UUID) -> Bool {
        guard let job = jobs[id] else { return false }
        if paused.contains(id) || planning.contains(id) || assembling.contains(id) { return true }
        if job.tracks != nil {
            recoverFilesOnDisk(id)
            if let current = jobs[id], current.finishedSegments >= current.totalSegments {
                // Leftover tasks for segments already on disk must not keep the merge waiting.
                if let leftovers = running.removeValue(forKey: id), !leftovers.isEmpty {
                    DiagnosticsLog.add("job \(id.uuidString.prefix(8)) complete; dropping \(leftovers.count) leftover tasks")
                    leftovers.values.forEach { $0.cancel() }
                }
                assemble(id)
                return true
            }
        }
        if running[id]?.isEmpty ?? true { run(id) }
        return true
    }

    /// Called every few seconds while the app is open: a merge that stopped moving for a few
    /// minutes is stopped and started again from its last finished step (twice at most).
    func checkMerges() {
        for (id, beat) in assemblyBeat where Date().timeIntervalSince(beat) > 180 {
            guard let merge = assemblyTasks[id] else { continue }
            let restarts = assemblyRestarts[id, default: 0]
            DiagnosticsLog.add("merge \(id.uuidString.prefix(8)) no progress for 180s (restart \(restarts))")
            assemblyBeat[id] = Date()
            if restarts < 2 {
                assemblyRestarts[id] = restarts + 1
                restartAfterCancel.insert(id)
            }
            merge.cancel()
        }
    }
    private var restartAfterCancel: Set<UUID> = []

    func cancel(id: UUID) {
        paused.remove(id)
        cancelTasks(id)
        jobs[id] = nil
        planning.remove(id)
        recentFailures[id] = nil
        segmentFailures[id] = nil
        save()
        try? FileManager.default.removeItem(at: Self.workFolder(for: id))
    }

    /// Swaps in a fresh link for the same video and continues with the missing segments.
    func refresh(id: UUID, manifest: URL, headers: [String: String]) async -> RefreshOutcome {
        guard var job = jobs[id] else { return .failed(tr("الملف غير موجود في القائمة", "This file is no longer in the list")) }
        do {
            let fresh = try await Self.planTracks(kind: job.kind, manifest: manifest, headers: headers,
                                                  selection: job.selection, audioOnly: job.audioOnly, matching: job)
            guard let old = job.tracks else {
                job.manifest = manifest
                job.headers = headers
                jobs[id] = job
                save()
                run(id)
                return .refreshed
            }
            guard fresh.tracks.count == old.count, zip(old, fresh.tracks).allSatisfy({ $0.matches($1) }) else {
                return .failed(tr("الرابط الجديد لفيديو مختلف (عدد الأجزاء أو المدة غير مطابقة)",
                                  "The new link is a different video (its length doesn't match)"))
            }
            // Finished segments keep their old entries (and keys); the rest move to the fresh link.
            var merged: [SegmentTrack] = []
            for (t, pair) in zip(old, fresh.tracks).enumerated() {
                var track = pair.1
                let offset = pair.0.keys.count
                track.keys = pair.0.keys + pair.1.keys
                for i in track.segments.indices {
                    if job.done[t][i] {
                        track.segments[i] = pair.0.segments[i]
                    } else if let k = track.segments[i].keyIndex {
                        track.segments[i].keyIndex = k + offset
                    }
                }
                if job.initDone[t] { track.initSegment = pair.0.initSegment }
                track.container = pair.0.container == .unknown ? track.container : pair.0.container
                merged.append(track)
            }
            cancelTasks(id)
            job.manifest = manifest
            job.headers = headers
            job.tracks = merged
            job.selection = fresh.selection
            job.strikes = 0
            try await Self.fetchKeys(for: merged, headers: headers, work: Self.workFolder(for: id))
            jobs[id] = job
            save()
            paused.remove(id)
            run(id)
            return .refreshed
        } catch {
            return .failed(Self.message(for: error))
        }
    }

    // MARK: - Background session plumbing

    func reconcile() {
        for (lane, session) in sessions {
            session.getAllTasks { tasks in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { StreamEngine.shared.attach(tasks, lane: lane) }
                }
            }
        }
    }

    func setBackgroundCompletionHandler(_ handler: @escaping () -> Void, identifier: String) {
        completionHandlers[identifier] = handler
    }

    fileprivate func eventsFinished(identifier: String) {
        save()
        completionHandlers.removeValue(forKey: identifier)?()
    }

    private func attach(_ tasks: [URLSessionTask], lane: Int) {
        for task in tasks {
            guard let tag = SegmentTag(task.taskDescription), let job = jobs[tag.id],
                  job.lane == lane, !paused.contains(tag.id),
                  let download = task as? URLSessionDownloadTask else {
                task.cancel()
                continue
            }
            running[tag.id, default: [:]][tag.key] = download
        }
    }

    // MARK: - Run

    private func run(_ id: UUID) {
        guard var job = jobs[id], !paused.contains(id), !planning.contains(id), !assembling.contains(id) else { return }
        if job.tracks == nil {
            planning.insert(id)
            onStatus?(id, tr("جارٍ تجهيز الأجزاء…", "Preparing segments…"))
            Task { @MainActor in
                defer { self.planning.remove(id) }
                do {
                    let planned = try await Self.planTracks(kind: job.kind, manifest: job.manifest, headers: job.headers,
                                                            selection: job.selection, audioOnly: job.audioOnly, matching: nil)
                    try await Self.fetchKeys(for: planned.tracks, headers: job.headers, work: Self.workFolder(for: id))
                    guard self.jobs[id] != nil else { return }
                    job.tracks = planned.tracks
                    job.selection = planned.selection
                    job.done = planned.tracks.map { Array(repeating: false, count: $0.segments.count) }
                    job.initDone = planned.tracks.map { $0.initSegment == nil }
                    self.jobs[id] = job
                    self.save()
                    self.onStatus?(id, nil)
                    self.planning.remove(id)
                    self.run(id)
                } catch {
                    self.onStatus?(id, nil)
                    if Self.isExpiry(error) {
                        self.onExpired?(id, Self.message(for: error))
                    } else {
                        self.onFailed?(id, Self.message(for: error))
                    }
                }
            }
            return
        }
        recoverFilesOnDisk(id)
        guard let current = jobs[id] else { return }
        if current.finishedSegments >= current.totalSegments {
            assemble(id)
            return
        }
        enqueue(id)
        report(id, force: true)
    }

    /// Segments that reached the disk while the app was away but weren't recorded.
    private func recoverFilesOnDisk(_ id: UUID) {
        guard var job = jobs[id], let tracks = job.tracks else { return }
        let work = Self.workFolder(for: id)
        var changed = false
        for (t, track) in tracks.enumerated() {
            if !job.initDone[t], FileManager.default.fileExists(atPath: StreamAssembler.segmentURL(work: work, track: t, index: -1).path) {
                job.initDone[t] = true
                changed = true
            }
            for i in track.segments.indices where !job.done[t][i] {
                if FileManager.default.fileExists(atPath: StreamAssembler.segmentURL(work: work, track: t, index: i).path) {
                    job.done[t][i] = true
                    changed = true
                }
            }
        }
        if changed { jobs[id] = job; save() }
    }

    /// Queues a background task for every missing segment (up to a cap), on the job's lane.
    /// `notBefore`: the system waits until then before starting the tasks queued now (a back-off
    /// that keeps working while iOS has the app suspended — unlike an app timer).
    private func enqueue(_ id: UUID, notBefore: Date? = nil) {
        guard let job = jobs[id], let tracks = job.tracks, let session = sessions[job.lane],
              !steppingDown.contains(id), !paused.contains(id) else { return }
        var queued = running[id] ?? [:]
        guard queued.count < Self.maxQueued else { return }
        let work = Self.workFolder(for: id)
        var order = 0
        let inBackground = UIApplication.shared.applicationState != .active

        func add(_ segment: StreamSegment, track: Int, index: Int) {
            let key = SegmentTag.key(track: track, index: index)
            guard queued[key] == nil, queued.count < Self.maxQueued else { return }
            let resumeURL = StreamAssembler.segmentURL(work: work, track: track, index: index).appendingPathExtension("resume")
            let task: URLSessionDownloadTask
            var resumed = false
            if let data = try? Data(contentsOf: resumeURL) {
                task = session.downloadTask(withResumeData: data)
                resumed = true
            } else {
                var request = URLRequest(url: segment.url)
                request.setValue("Tanzeel/1.0 (iPhone; iOS)", forHTTPHeaderField: "User-Agent")
                var headers = job.headers
                // googlevideo URLs are signed for the client that minted them. The page's
                // YouTube cookies are not for that host and can replace the media with an error page.
                if segment.url.host?.lowercased().contains("googlevideo.com") == true {
                    headers = headers.filter { $0.key.caseInsensitiveCompare("Cookie") != .orderedSame }
                }
                for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
                if headers.keys.contains(where: { $0.caseInsensitiveCompare("Cookie") == .orderedSame }) {
                    request.httpShouldHandleCookies = false
                }
                if let range = segment.range { request.setValue("bytes=\(range)", forHTTPHeaderField: "Range") }
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                task = session.downloadTask(with: request)
            }
            try? FileManager.default.removeItem(at: resumeURL)
            task.taskDescription = SegmentTag(id: id, track: track, index: index).description
            if let notBefore { task.earliestBeginDate = notBefore }
            task.priority = order < 8 ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
            order += 1
            if inBackground, !resumed { heldBack[id, default: []].insert(key) }
            queued[key] = task
            task.resume()
        }

        // Interleave tracks so video and audio progress together.
        for (t, track) in tracks.enumerated() where !job.initDone[t] {
            if let initSegment = track.initSegment { add(initSegment, track: t, index: -1) }
        }
        let longest = tracks.map(\.segments.count).max() ?? 0
        for i in 0..<longest {
            for (t, track) in tracks.enumerated() where i < track.segments.count && !job.done[t][i] {
                add(track.segments[i], track: t, index: i)
            }
            if queued.count >= Self.maxQueued { break }
        }
        running[id] = queued
        onNote?(id, job.lane == 0 ? nil : laneNote(job.lane))
    }

    private func cancelTasks(_ id: UUID, then: (@MainActor () -> Void)? = nil) {
        guard let tasks = running.removeValue(forKey: id), !tasks.isEmpty else {
            then?()
            return
        }
        let work = Self.workFolder(for: id)
        let group = DispatchGroup()
        for (_, task) in tasks {
            guard let tag = SegmentTag(task.taskDescription) else { task.cancel(); continue }
            // Long segments (whole files, big byte ranges) keep their partial data.
            if task.countOfBytesReceived > 1_000_000 {
                group.enter()
                task.cancel(byProducingResumeData: { data in
                    if let data {
                        let url = StreamAssembler.segmentURL(work: work, track: tag.track, index: tag.index).appendingPathExtension("resume")
                        try? data.write(to: url, options: [.atomic])
                    }
                    group.leave()
                })
            } else {
                task.cancel()
            }
        }
        if let then {
            group.notify(queue: .main) { MainActor.assumeIsolated { then() } }
        }
    }

    // MARK: - Task events (main actor)

    fileprivate func segmentArrived(_ tag: SegmentTag, task taskRef: ObjectIdentifier, file: URL?, status: Int, bytes: Int64) {
        guard var job = jobs[tag.id], job.tracks != nil else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        if let current = running[tag.id]?[tag.key] {
            // A replaced task can still deliver: take its bytes, but drop the replacement only if
            // this delivery is usable (otherwise the replacement keeps going).
            if ObjectIdentifier(current) == taskRef {
                running[tag.id]?[tag.key] = nil
            } else if (200..<300).contains(status), file != nil {
                current.cancel()
                running[tag.id]?[tag.key] = nil
            } else {
                if let file { try? FileManager.default.removeItem(at: file) }
                return
            }
        }
        guard (200..<300).contains(status), let file else {
            if let file { try? FileManager.default.removeItem(at: file) }
            refused(tag, status: status)
            return
        }
        let destination = StreamAssembler.segmentURL(work: Self.workFolder(for: tag.id), track: tag.track, index: tag.index)
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        guard (try? FileManager.default.moveItem(at: file, to: destination)) != nil else {
            onFailed?(tag.id, tr("تعذّر حفظ جزء من الفيديو — تحقق من المساحة المتاحة",
                                 "Couldn't save part of the video — check available storage"))
            return
        }
        if tag.index < 0 { job.initDone[tag.track] = true } else { job.done[tag.track][tag.index] = true }
        segmentFailures[tag.id]?[tag.key] = nil
        job.bytes += bytes
        job.strikes = 0
        jobs[tag.id] = job
        scheduleSave()
        report(tag.id)

        if job.finishedSegments >= job.totalSegments {
            cancelTasks(tag.id)
            save()
            assemble(tag.id)
        } else if (running[tag.id]?.count ?? 0) < Self.maxQueued / 2, !paused.contains(tag.id) {
            enqueue(tag.id)
        }
    }

    fileprivate func segmentFailed(_ tag: SegmentTag, task taskRef: ObjectIdentifier, info: CompletionInfo) {
        guard jobs[tag.id] != nil else { return }
        // Only react to the task we're tracking (cancelled and replaced tasks report here too).
        guard let current = running[tag.id]?[tag.key], ObjectIdentifier(current) == taskRef else { return }
        running[tag.id]?[tag.key] = nil
        if let data = info.resumeData {
            let url = StreamAssembler.segmentURL(work: Self.workFolder(for: tag.id), track: tag.track, index: tag.index).appendingPathExtension("resume")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic])
        }
        guard !paused.contains(tag.id), !info.isCancelled else { return }

        // Several connections turned away before a single byte usually means the server limits
        // connections. A weak network (timeouts, offline, drops mid-transfer) never counts.
        if info.looksLikeServerRefusal {
            let now = ProcessInfo.processInfo.systemUptime
            var failures = (recentFailures[tag.id] ?? []).filter { now - $0 < 20 }
            failures.append(now)
            recentFailures[tag.id] = failures
            if failures.count >= 4, let job = jobs[tag.id], job.lane != 1 {
                recentFailures[tag.id] = []
                stepDown(tag.id)
                return
            }
        }
        var counts = segmentFailures[tag.id] ?? [:]
        let attempt = (counts[tag.key] ?? 0) + 1
        counts[tag.key] = attempt
        segmentFailures[tag.id] = counts
        retryLater(tag.id, after: min(120, 2 * pow(2, Double(min(attempt, 7) - 1))))
    }

    /// The server answered with an error status for one segment.
    private func refused(_ tag: SegmentTag, status: Int) {
        guard var job = jobs[tag.id] else { return }
        let limiting = [401, 403, 404, 410, 420, 421, 429, 451, 503, 509].contains(status) || (500...599).contains(status)
        if limiting, job.lane != 1 {
            stepDown(tag.id)
            return
        }
        switch status {
        case 401, 403, 404, 410, 416:
            // Already on one connection: one more polite try, then the link is really gone.
            job.strikes += 1
            jobs[tag.id] = job
            if job.strikes >= 2 {
                cancelTasks(tag.id)
                save()
                onExpired?(tag.id, tr("انتهت صلاحية الرابط (\(status)) — حدّثه وكمّل من حيث توقف",
                                      "The link expired (\(status)) — refresh it to continue where it stopped"))
            } else {
                retryLater(tag.id, after: 6)
            }
        default:
            retryLater(tag.id, after: 15)
        }
    }

    /// Fewer parallel connections for this job (full → 2 → 1), remembered for the site.
    private func stepDown(_ id: UUID) {
        guard var job = jobs[id] else { return }
        guard !steppingDown.contains(id) else { return }
        let next = job.lane == 0 ? 2 : 1
        job.lane = next
        job.strikes = 0
        jobs[id] = job
        save()
        if let host = job.manifest.host { AppSettings.rememberConnectionLimit(next, for: host) }
        onNote?(id, laneNote(next))
        // Continue once the cancelled segments have handed over their partial data. No app
        // timer: it would never fire while iOS keeps the app suspended in the background.
        steppingDown.insert(id)
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.streamLanes") { background.end() }
        cancelTasks(id) { [weak self] in
            self?.steppingDown.remove(id)
            self?.enqueue(id)
            background.end()
        }
    }

    private func laneNote(_ lane: Int) -> String {
        lane == 1
            ? tr("الخادم يقبل اتصالاً واحداً — نكمل بهدوء", "This server allows one connection — continuing gently")
            : tr("الخادم يحدّ الاتصالات — نكمل باتصالين", "This server limits connections — continuing with 2")
    }

    /// Re-queues the missing segments now; the system starts them after `seconds`.
    private func retryLater(_ id: UUID, after seconds: Double) {
        guard jobs[id] != nil, !paused.contains(id) else { return }
        enqueue(id, notBefore: Date().addingTimeInterval(seconds))
    }

    fileprivate func received(_ id: UUID) {
        report(id)
    }

    private func report(_ id: UUID, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - (lastReport[id] ?? 0) >= 0.3, let fraction = progress(id: id) else { return }
        lastReport[id] = now
        onProgress?(id, min(0.99, fraction))
    }

    // MARK: - Assemble

    private func assemble(_ id: UUID) {
        guard let job = jobs[id], let tracks = job.tracks, !assembling.contains(id) else { return }
        assembling.insert(id)
        interruptedAssembly.remove(id)
        let short = String(id.uuidString.prefix(8))
        let label = job.audioOnly ? tr("جارٍ التحويل إلى M4A…", "Converting to M4A…")
                                  : tr("جارٍ دمج الصوت والصورة…", "Merging video and audio…")
        onStatus?(id, label + " 0%")
        onMerge?(id, 0)
        assemblyBeat[id] = Date()
        let work = Self.workFolder(for: id)
        let output = DownloadPaths.stagedURL(for: id)
        let audioOnly = job.audioOnly
        let files = (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []
        let steps = files.filter { $0.contains("-joined") || $0.contains("-remux") || $0.contains(".export") }
        DiagnosticsLog.add("merge \(short) start: tracks=\(tracks.count) [\(tracks.map { "\($0.role)/\($0.container)/\($0.segments.count)" }.joined(separator: ","))] files=\(files.count) steps=\(steps) app=\(UIApplication.shared.applicationState.rawValue)")
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.streamAssemble") {
            DiagnosticsLog.add("merge \(short) background time ran out")
            background.end()
        }
        let shown = AssemblyProgress()
        let progress: @Sendable (Double) -> Void = { fraction in
            guard let percent = shown.next(fraction) else { return }
            if percent % 10 == 0 { DiagnosticsLog.add("merge \(short) \(percent)%") }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let engine = StreamEngine.shared
                    guard engine.assembling.contains(id) else { return }
                    engine.assemblyBeat[id] = Date()
                    engine.onStatus?(id, label + " \(percent)%")
                    engine.onMerge?(id, Double(percent) / 100)
                }
            }
        }
        let started = Date()
        assemblyTasks[id] = Task.detached(priority: .userInitiated) {
            let result: Result<Void, Error>
            do {
                try await StreamAssembler.assemble(tracks: tracks, work: work, audioOnly: audioOnly, output: output,
                                                   progress: progress)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                let engine = StreamEngine.shared
                engine.assembling.remove(id)
                engine.assemblyTasks[id] = nil
                engine.assemblyBeat[id] = nil
                background.end()
                engine.onStatus?(id, nil)
                engine.onMerge?(id, nil)
                let seconds = Int(Date().timeIntervalSince(started))
                switch result {
                case .success:
                    DiagnosticsLog.add("merge \(short) done in \(seconds)s via \(StreamAssembler.lastMuxPath)")
                    engine.assemblyRestarts[id] = nil
                    try? FileManager.default.removeItem(at: work)
                    engine.jobs[id] = nil
                    engine.save()
                    engine.onProgress?(id, 1)
                    engine.onFinished?(id)
                case .failure(let error):
                    DiagnosticsLog.add("merge \(short) ended after \(seconds)s: \(error) app=\(UIApplication.shared.applicationState.rawValue)")
                    if engine.restartAfterCancel.remove(id) != nil {
                        engine.assemble(id)
                    } else if engine.paused.contains(id) {
                        engine.onStatus?(id, nil)
                    } else if case StreamAssembler.AssemblyError.missingSegment(let track, _) = error {
                        // A segment vanished: mark what's missing in that track and fetch it again.
                        if var job = engine.jobs[id], job.done.indices.contains(track) {
                            job.done[track] = job.done[track].map { _ in false }
                            if job.initDone.indices.contains(track) {
                                job.initDone[track] = job.tracks?[track].initSegment == nil
                            }
                            engine.jobs[id] = job
                        }
                        engine.recoverFilesOnDisk(id)
                        // Fetch what's missing — never go straight back into a merge from here.
                        let missing = (engine.jobs[id]?.totalSegments ?? 0) - (engine.jobs[id]?.finishedSegments ?? 0)
                        DiagnosticsLog.add("merge \(short) missing segment(s): \(missing) to fetch again")
                        engine.enqueue(id)
                        engine.report(id, force: true)
                    } else if UIApplication.shared.applicationState != .active || error is CancellationError {
                        // iOS stopped the work in the background. Every finished step is kept on
                        // disk; carry on from there as soon as the app is open again.
                        engine.interruptedAssembly.insert(id)
                        engine.onStatus?(id, tr("سيكمل الدمج عند فتح التطبيق", "Merging continues when you open Tanzeel"))
                        NotificationService.shared.notifyMergeWaiting(fileName: job.title)
                    } else {
                        engine.onFailed?(id, Self.message(for: error))
                    }
                }
            }
        }
    }

    // MARK: - Planning

    private struct Planned {
        var tracks: [SegmentTrack]
        var selection: StreamSelection
    }

    /// Reads the manifest and builds the track plans for the user's choice. With `matching`,
    /// the quality is chosen to match an existing job (a refreshed link).
    private static func planTracks(kind: StreamKind, manifest: URL, headers: [String: String],
                                   selection: StreamSelection, audioOnly: Bool, matching job: StreamJob?) async throws -> Planned {
        var selection = selection
        switch kind {
        case .dash:
            let info = try await DASHManifest.inspect(url: manifest, headers: headers)
            if info.isProtected { throw StreamPlanError.protected }
            if info.isLive { throw StreamPlanError.live }
            // Re-match by quality when the ids changed behind the fresh link.
            if let wanted = selection.videoID, !info.variants.contains(where: { $0.id == wanted }) {
                selection.videoID = closest(info.variants.filter { !$0.isAudioOnly }, height: selection.height, bandwidth: selection.bandwidth)?.id
            }
            if let wanted = selection.audioID, !info.audioTracks.contains(where: { $0.id == wanted }) {
                selection.audioID = (info.audioTracks.first { $0.language == selection.audioLanguage && $0.name == selection.audioName }
                                     ?? info.audioTracks.first)?.id
            }
            var tracks: [SegmentTrack] = []
            if !audioOnly, let videoID = selection.videoID {
                let plan = try await DASHManifest.plan(url: manifest, headers: headers, representationID: videoID)
                tracks.append(try await splitIfWhole(plan.segmentTrack(role: .video, source: manifest, duration: info.duration), headers: headers))
            }
            if let audioID = selection.audioID {
                let plan = try await DASHManifest.plan(url: manifest, headers: headers, representationID: audioID)
                tracks.append(try await splitIfWhole(plan.segmentTrack(role: .audio, source: manifest, duration: info.duration), headers: headers))
            }
            guard !tracks.isEmpty else { throw StreamPlanError.empty }
            return Planned(tracks: tracks, selection: selection)

        case .hls:
            // A fresh link points at a master playlist again: find the same quality in it.
            if job != nil || selection.mediaURL == nil {
                let info = try await HLSInspector.inspect(url: manifest, headers: headers)
                if info.isProtected { throw StreamPlanError.protected }
                if info.isLive { throw StreamPlanError.live }
                let candidates = audioOnly ? info.variants : info.variants.filter { !$0.isAudioOnly }
                guard let variant = closest(candidates, height: selection.height, bandwidth: selection.bandwidth) ?? info.variants.first else {
                    throw StreamPlanError.empty
                }
                selection.mediaURL = variant.url
                selection.audioURL = nil
                if selection.audioLanguage != nil || selection.audioName != nil || variant.audioGroup != nil {
                    let inGroup = info.audioRenditions.filter { $0.group == variant.audioGroup }
                    let rendition = inGroup.first { $0.name == selection.audioName && $0.language == selection.audioLanguage }
                        ?? inGroup.first { $0.language == selection.audioLanguage }
                        ?? inGroup.first { $0.isDefault }
                        ?? inGroup.first
                    selection.audioURL = rendition?.uri
                }
            }
            guard let mediaURL = selection.mediaURL else { throw StreamPlanError.empty }
            var tracks: [SegmentTrack] = []
            if audioOnly, let audioURL = selection.audioURL {
                tracks.append(try await HLSPlanner.plan(mediaPlaylist: audioURL, headers: headers, role: .audio))
            } else {
                tracks.append(try await HLSPlanner.plan(mediaPlaylist: mediaURL, headers: headers,
                                                        role: selection.audioURL == nil ? .muxed : .video))
                if let audioURL = selection.audioURL, audioURL != mediaURL {
                    tracks.append(try await HLSPlanner.plan(mediaPlaylist: audioURL, headers: headers, role: .audio))
                }
            }
            return Planned(tracks: tracks, selection: selection)
        }
    }

    private static func closest(_ variants: [StreamVariant], height: Int?, bandwidth: Int) -> StreamVariant? {
        variants.min { a, b in
            let ha = abs((a.height ?? 0) - (height ?? 0)), hb = abs((b.height ?? 0) - (height ?? 0))
            if ha != hb { return ha < hb }
            return abs(a.bandwidth - bandwidth) < abs(b.bandwidth - bandwidth)
        }
    }

    /// A single-file Representation becomes 8 MB byte ranges: parallel, resumable pieces.
    private static func splitIfWhole(_ track: SegmentTrack, headers: [String: String]) async throws -> SegmentTrack {
        guard track.segments.count == 1, track.segments[0].range == nil, track.initSegment == nil else { return track }
        var request = URLRequest(url: track.segments[0].url)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        guard let probe = await RangeProbe.run(request), probe.acceptsRanges, probe.totalBytes > 0 else { return track }
        let size: Int64 = 8 << 20
        var segments: [StreamSegment] = []
        var start: Int64 = 0
        let each = track.duration / Double(max(1, (probe.totalBytes + size - 1) / size))
        while start < probe.totalBytes {
            let end = min(probe.totalBytes - 1, start + size - 1)
            segments.append(StreamSegment(url: track.segments[0].url, range: "\(start)-\(end)", keyIndex: nil,
                                          sequence: segments.count, duration: each))
            start = end + 1
        }
        var split = track
        split.segments = segments
        return split
    }

    /// AES-128 keys are fetched right away, while the link is fresh.
    private static func fetchKeys(for tracks: [SegmentTrack], headers: [String: String], work: URL) async throws {
        for track in tracks {
            for key in track.keys {
                let url = StreamAssembler.keyURL(work: work, key: key)
                if FileManager.default.fileExists(atPath: url.path) { continue }
                var request = URLRequest(url: key.uri, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw HLSInspectorError.http(http.statusCode)
                }
                guard data.count == 16 else { throw StreamAssembler.AssemblyError.missingKey }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: [.atomic])
            }
        }
    }

    // MARK: - Helpers

    private static func isExpiry(_ error: Error) -> Bool {
        if case HLSInspectorError.http(let code) = error { return [401, 403, 404, 410].contains(code) }
        return false
    }

    static func message(for error: Error) -> String {
        if let local = error as? LocalizedError, let text = local.errorDescription { return text }
        return tr("تعذّر حفظ الوسائط: ", "Couldn't save the media: ") + error.localizedDescription
    }

    nonisolated static func workFolder(for id: UUID) -> URL {
        DownloadPaths.support.appendingPathComponent("streams", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static var jobsURL: URL { DownloadPaths.support.appendingPathComponent("streams.json") }

    private static func loadJobs() -> [UUID: StreamJob] {
        guard let data = try? Data(contentsOf: jobsURL),
              let raw = try? JSONDecoder().decode([String: StreamJob].self, from: data) else { return [:] }
        var result: [UUID: StreamJob] = [:]
        for (key, value) in raw { if let id = UUID(uuidString: key) { result[id] = value } }
        return result
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func save() {
        saveWork?.cancel()
        saveWork = nil
        var raw: [String: StreamJob] = [:]
        for (id, job) in jobs { raw[id.uuidString] = job }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? data.write(to: Self.jobsURL, options: [.atomic])
    }
}

// MARK: - Task tags

/// "S|<uuid>|<track>|<index>" (index -1 = init segment).
struct SegmentTag {
    let id: UUID
    let track: Int
    let index: Int

    init(id: UUID, track: Int, index: Int) {
        self.id = id
        self.track = track
        self.index = index
    }

    init?(_ description: String?) {
        guard let parts = description?.split(separator: "|"), parts.count == 4, parts[0] == "S",
              let id = UUID(uuidString: String(parts[1])), let track = Int(parts[2]), let index = Int(parts[3]) else { return nil }
        self.init(id: id, track: track, index: index)
    }

    var description: String { "S|\(id.uuidString)|\(track)|\(index)" }
    var key: String { Self.key(track: track, index: index) }
    static func key(track: Int, index: Int) -> String { "\(track):\(index)" }
}

// MARK: - Delegate

/// Runs on URLSession's queue; files are parked before the method returns, then the
/// bookkeeping hops to the main actor.
private final class StreamTaskDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var lastForward: [UUID: TimeInterval] = [:]

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let tag = SegmentTag(downloadTask.taskDescription) else {
            try? FileManager.default.removeItem(at: location)
            return
        }
        var status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let rangeHeader = downloadTask.originalRequest?.value(forHTTPHeaderField: "Range")
        let contentRange = (downloadTask.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range")
        if let rangeHeader, status == 200, let body = try? Data(contentsOf: location) {
            if let sliced = StreamBytes.rangedBody(body, status: status, rangeHeader: rangeHeader, contentRange: contentRange) {
                if sliced.count != body.count { try? sliced.write(to: location, options: .atomic) }
            } else {
                try? FileManager.default.removeItem(at: location)
                status = 502
            }
        }
        let size = DownloadPaths.fileSize(location) ?? 0
        var parked: URL?
        if (200..<300).contains(status), size > 0 {
            let folder = StreamEngine.workFolder(for: tag.id).appendingPathComponent("incoming", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent("\(tag.track)-\(tag.index)-\(UUID().uuidString.prefix(6))")
            if (try? FileManager.default.moveItem(at: location, to: target)) != nil { parked = target }
        } else {
            try? FileManager.default.removeItem(at: location)
        }
        let finalStatus = size > 0 ? status : 502
        let taskRef = ObjectIdentifier(downloadTask)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                StreamEngine.shared.segmentArrived(tag, task: taskRef, file: parked, status: finalStatus, bytes: size)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let tag = SegmentTag(downloadTask.taskDescription) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let forward = now - (lastForward[tag.id] ?? 0) >= 0.5
        if forward { lastForward[tag.id] = now }
        lock.unlock()
        guard forward else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StreamEngine.shared.received(tag.id) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let tag = SegmentTag(task.taskDescription) else { return }
        var info = CompletionInfo(error: error)
        info.receivedBytes = task.countOfBytesReceived
        let taskRef = ObjectIdentifier(task)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StreamEngine.shared.segmentFailed(tag, task: taskRef, info: info) }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StreamEngine.shared.eventsFinished(identifier: identifier) }
        }
    }
}

/// Turns assembly progress into whole percents, reporting each new value once.
private final class AssemblyProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func next(_ fraction: Double) -> Int? {
        let percent = min(99, max(0, Int(fraction * 100)))
        lock.lock()
        defer { lock.unlock() }
        guard percent > last else { return nil }
        last = percent
        return percent
    }
}
