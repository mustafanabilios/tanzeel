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

    /// Fraction done, and the bytes really received so far (for the speed).
    var onProgress: ((UUID, Double, Int64?) -> Void)?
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
    nonisolated static let meterForDelegate = SegmentMeter()
    private var meter: SegmentMeter { Self.meterForDelegate }
    /// Last sign of life of each job: bytes, a finished segment, or segments being queued.
    private var beat: [UUID: TimeInterval] = [:]
    /// Rounds of silence in a row; grows the patience and the size of the restart.
    private var silentRounds: [UUID: Int] = [:]
    private var queuedAt: [UUID: [String: TimeInterval]] = [:]
    /// The bar never goes back when a connection is replaced.
    private var shownFraction: [UUID: Double] = [:]
    private var refusals: [UUID: [TimeInterval]] = [:]
    private var reconnecting: Set<UUID> = []
    /// Asking the playlist for new segment links; and how far the job was at the last time.
    private var renewing: Set<UUID> = []
    private var renewedAt: [UUID: Int] = [:]
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Extra copies of segments running on the fast lane (see `FastPool`).
    private var fast: [UUID: [String: URLSessionDownloadTask]] = [:]
    private var manners: [UUID: FastLaneManners] = [:]
    private var usedFast: Set<UUID> = []
    private lazy var fastPool = FastPool(delegate: delegate)
    /// Where someone is watching: segments from here on come first.
    private var playFrom: [UUID: Int] = [:]
    private var movedForward: [UUID: TimeInterval] = [:]
    private var wantedSince: [UUID: TimeInterval] = [:]
    private var rate: [UUID: (bytes: Int64, at: TimeInterval, speed: Double)] = [:]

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
            #if DEBUG
            let config = ReliabilityProbe.configuration(Self.identifier(lane: lane))
            #else
            let config = URLSessionConfiguration.background(withIdentifier: Self.identifier(lane: lane))
            #endif
            config.sessionSendsLaunchEvents = true
            config.isDiscretionary = false
            config.allowsCellularAccess = true
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
            config.httpMaximumConnectionsPerHost = lane == 0 ? min(8, max(2, AppSettings.connectionsPerServer)) : lane
            config.timeoutIntervalForRequest = TransferHealth.requestTimeout
            config.timeoutIntervalForResource = 7 * 24 * 60 * 60
            sessions[lane] = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    // MARK: - Public API

    func owns(id: UUID) -> Bool { jobs[id] != nil }

    func hasTask(id: UUID) -> Bool {
        !(running[id]?.isEmpty ?? true) || planning.contains(id) || assembling.contains(id) || renewing.contains(id)
    }

    func progress(id: UUID) -> Double? {
        guard let job = jobs[id], job.totalSegments > 0 else { return nil }
        // Segments still arriving count too — a stream can be a handful of long segments.
        let finished = job.finishedSegments
        let average = finished > 0 ? Double(job.bytes) / Double(finished) : 1_000_000
        var units = Double(finished)
        // A segment can be arriving twice (background queue and fast lane): count it once.
        let arriving = Dictionary(meter.snapshot(id).map { ($0.key.replacingOccurrences(of: "F", with: ""), $0.value) },
                                  uniquingKeysWith: { $0.written > $1.written ? $0 : $1 })
        for live in arriving.values {
            let size = live.expected > 0 ? Double(live.expected) : max(average, 1)
            units += min(0.97, Double(live.written) / size)
        }
        return min(1, units / Double(job.totalSegments))
    }

    private func receivedBytes(_ id: UUID) -> Int64 {
        (jobs[id]?.bytes ?? 0) + meter.snapshot(id).values.reduce(0) { $0 + $1.written }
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
        meter.restartClocks()
        for id in running.keys { beat[id] = Self.now }
        startWaitingSegments()
    }

    /// Segments waiting out a back-off, or queued while iOS had the app in the background:
    /// queue them again so they start now (the app is open, or the network just came back).
    func startWaitingSegments() {
        segmentFailures.removeAll()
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

    // MARK: - Watching for silence

    /// Called every few seconds while the app is open. A mobile network or a tired server can
    /// leave a connection open without sending anything; iOS waits very long before it gives up
    /// on one, and says nothing meanwhile. Replace such connections ourselves.
    func checkStalls() {
        guard NetworkWatch.shared.isOnline else {
            for id in running.keys where !paused.contains(id) && !(running[id]?.isEmpty ?? true) {
                beat[id] = Self.now
                showReconnecting(id, TransferHealth.offline)
            }
            meter.restartClocks()
            return
        }
        let now = Self.now
        for (id, tasks) in running where !tasks.isEmpty {
            guard let job = jobs[id], let tracks = job.tracks, !paused.contains(id), !planning.contains(id),
                  !assembling.contains(id), !steppingDown.contains(id), !renewing.contains(id) else { continue }
            if let wait = ServerWait.until(Self.nextMissing(job)) {
                beat[id] = now
                if (rate[id]?.speed ?? 0) < 1 { showReconnecting(id, ServerWait.text(wait)) }
                continue
            }
            let live = meter.snapshot(id).filter { !$0.key.hasSuffix("F") }
            let bytes = receivedBytes(id)
            if let last = rate[id], now - last.at >= 2 {
                rate[id] = (bytes, now, Double(max(0, bytes - last.bytes)) / (now - last.at))
            } else if rate[id] == nil { rate[id] = (bytes, now, 0) }
            let lanes = max(1, lane(of: job) == 0 ? AppSettings.connectionsPerServer : lane(of: job))

            // 1. Connections that were delivering and went quiet.
            let othersMove = live.values.contains { now - $0.movedAt < 5 }
            let limit = TransferHealth.quietLimit(speed: rate[id]?.speed ?? 0)
            var dead = othersMove ? Set(live.filter { now - $0.value.movedAt > limit }.keys) : []

            // 2. Accepted but never answered: segments long after it are finished already.
            //    (The fast lane finishes segments out of order, and covers these by itself.)
            for (t, track) in tracks.enumerated() where job.done.indices.contains(t) && !usedFast.contains(id) {
                guard let newest = job.done[t].lastIndex(of: true), newest > lanes * 2 else { continue }
                for i in 0..<min(track.segments.count, newest - lanes * 2) where !job.done[t][i] {
                    let key = SegmentTag.key(track: t, index: i)
                    if tasks[key] != nil, live[key] == nil, now - (queuedAt[id]?[key] ?? now) > 20 { dead.insert(key) }
                }
            }
            dead.formIntersection(tasks.keys)

            // 3. The whole transfer is silent: replace what the connections are busy with; if that
            //    doesn't help, everything.
            let lastSign = max(beat[id] ?? now, live.values.map(\.movedAt).max() ?? 0)
            if beat[id] == nil { beat[id] = now }
            let round = silentRounds[id, default: 0]
            let silent = now - lastSign
            if silent > TransferHealth.silenceLimit(round: round) {
                silentRounds[id] = round + 1
                let ordered = tasks.keys.sorted { Self.order($0) < Self.order($1) }
                dead.formUnion(round == 0 ? Array(ordered.prefix(lanes * 2)) : ordered)
            } else if silent > 6 {
                showReconnecting(id, TransferHealth.reconnecting)
            }
            guard !dead.isEmpty else { continue }
            DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): replacing \(dead.count) silent connection(s), quiet \(Int(silent))s round=\(silentRounds[id, default: 0]) done=\(job.finishedSegments)/\(job.totalSegments)")
            replace(id, dead)
        }
    }

    private static func order(_ key: String) -> Int {
        let parts = key.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? parts[1] * 8 + parts[0] : .max
    }

    private func showReconnecting(_ id: UUID, _ text: String) {
        reconnecting.insert(id)
        onNote?(id, text)
    }

    /// Drops these connections and queues their segments again, first in line.
    private func replace(_ id: UUID, _ keys: Set<String>) {
        let work = Self.workFolder(for: id)
        let group = DispatchGroup()
        for key in keys {
            guard let task = running[id]?.removeValue(forKey: key) else { continue }
            meter.end(id, key)
            hand(over: task, work: work, group: group)
        }
        beat[id] = Self.now
        var continued = false
        let resume: @MainActor () -> Void = { [weak self] in
            guard !continued else { return }
            continued = true
            self?.enqueue(id)
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { resume() } }
        // The system normally hands partial data over within milliseconds; never wait for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { resume() } }
    }

    /// Cancels a task, keeping what it already received when that is worth it.
    private func hand(over task: URLSessionDownloadTask, work: URL, group: DispatchGroup) {
        guard let tag = SegmentTag(task.taskDescription), task.countOfBytesReceived > TransferHealth.worthKeeping else {
            task.cancel()
            return
        }
        group.enter()
        task.cancel(byProducingResumeData: { data in
            if let data {
                let url = StreamAssembler.segmentURL(work: work, track: tag.track, index: tag.index).appendingPathExtension("resume")
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: [.atomic])
            }
            group.leave()
        })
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
        if paused.contains(id) || planning.contains(id) || assembling.contains(id) || renewing.contains(id) { return true }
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
        forget(id)
        save()
        try? FileManager.default.removeItem(at: Self.workFolder(for: id))
    }

    private func forget(_ id: UUID) {
        meter.clear(id)
        beat[id] = nil
        silentRounds[id] = nil
        queuedAt[id] = nil
        shownFraction[id] = nil
        refusals[id] = nil
        renewedAt[id] = nil
        reconnecting.remove(id)
        heldBack[id] = nil
        manners[id] = nil
        usedFast.remove(id)
        playFrom[id] = nil
        movedForward[id] = nil
        wantedSince[id] = nil
        rate[id] = nil
    }

    // MARK: - Fast lane and watching

    /// Starts up to `extra` more copies for this job; returns how many it started.
    func fillFastLane(_ id: UUID, adding extra: Int) -> Int {
        guard let job = jobs[id], let tracks = job.tracks, !paused.contains(id), !assembling.contains(id),
              !renewing.contains(id), !steppingDown.contains(id), job.lane != 0 || manners[id]?.isWelcome ?? true,
              ServerWait.until(Self.nextMissing(job)) == nil else { return 0 }
        var busy = fast[id] ?? [:]
        let live = meter.snapshot(id)
        let from = playFrom[id]
        let longest = tracks.map(\.segments.count).max() ?? 0
        let order = from.map { Array($0..<max($0, longest)) + Array(0..<min($0, longest)) } ?? Array(0..<longest)
        var open: [SegmentTag] = []
        for i in order {
            for (t, track) in tracks.enumerated() where i < track.segments.count && !job.done[t][i] {
                let tag = SegmentTag(id: id, track: t, index: i, fast: true)
                if busy[tag.key] == nil, live[tag.key] == nil { open.append(tag) }
            }
            if open.count > extra + 3 * AppSettings.connectionsPerServer { break }
        }
        // The background queue is about to start the first few itself — unless someone has
        // been waiting for them, or nothing else is left.
        let waited = from != nil && Self.now - (wantedSince[id] ?? 0) > 3
        let soon = waited ? 0 : (lane(of: job) == 0 ? AppSettings.connectionsPerServer : lane(of: job))
        // Near the end only those are left: start from the back, the queue comes from the front.
        if open.count > soon { open.removeFirst(soon) } else { open.reverse() }
        let chosen = open.prefix(extra)
        for tag in chosen {
            var request = makeRequest(tracks[tag.track].segments[tag.index], job: job)
            request.timeoutInterval = 20
            let task = fastPool.next().session.downloadTask(with: request)
            task.taskDescription = tag.description
            busy[tag.key] = task
            task.resume()
        }
        if !busy.isEmpty { usedFast.insert(id) }
        fast[id] = busy
        return chosen.count
    }

    var extraConnections: Int { fast.values.reduce(0) { $0 + $1.count } }
    func extraConnections(_ id: UUID) -> Int { fast[id]?.count ?? 0 }

    func extraDelivering(_ id: UUID) -> Int { (fast[id] ?? [:]).values.filter { $0.countOfBytesReceived > 0 }.count }
    /// 0 = full speed; 2 / 1 = a site that refused several connections.
    func lane(_ id: UUID) -> Int { jobs[id]?.lane ?? 0 }

    /// Too many extra connections for this site: the ones that brought the least make room.
    func trimFastLane(_ id: UUID, to count: Int) {
        let tasks = (fast[id] ?? [:]).sorted { $0.value.countOfBytesReceived < $1.value.countOfBytesReceived }
        for (key, task) in tasks.prefix(max(0, tasks.count - count)) {
            fast[id]?[key] = nil
            meter.end(id, key + "F")
            task.cancel()
        }
    }

    /// The connections that crawl (see `PaceWatch`).
    func crawling(_ id: UUID, _ pace: inout PaceWatch) -> [(key: String, fast: Bool)] {
        guard jobs[id]?.tracks != nil, !paused.contains(id), !planning.contains(id), !assembling.contains(id),
              !steppingDown.contains(id), !renewing.contains(id) else { return [] }
        var lines: [PaceWatch.Line] = [], owner: [String: (key: String, fast: Bool)] = [:]
        for (meterKey, live) in meter.snapshot(id) where live.expected > 0 {
            let isFast = meterKey.hasSuffix("F"), key = isFast ? String(meterKey.dropLast()) : meterKey
            guard let task = isFast ? fast[id]?[key] : running[id]?[key] else { continue }
            let line = Self.line(meterKey, ObjectIdentifier(task))
            lines.append(.init(key: line, received: live.written, whole: live.expected, keeps: false))
            owner[line] = (key, isFast)
        }
        return pace.look(now: Self.now, lines: lines).compactMap { owner[$0] }
    }

    func replaceCrawling(_ id: UUID, _ slow: [(key: String, fast: Bool)]) {
        DiagnosticsLog.add("pace \(id.uuidString.prefix(8)): \(slow.count) segment(s) crawl, new connections")
        for one in slow where one.fast {
            fast[id]?.removeValue(forKey: one.key)?.cancel()
            meter.end(id, one.key + "F")
        }
        let queued = Set(slow.filter { !$0.fast }.map(\.key))
        if !queued.isEmpty { replace(id, queued) }
    }

    private static func line(_ meterKey: String, _ task: ObjectIdentifier) -> String { "\(meterKey)#\(task.hashValue)" }

    /// The site takes several connections again.
    func fullSpeed(_ id: UUID) {
        guard var job = jobs[id], job.lane != 0, !steppingDown.contains(id) else { return }
        DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): the site takes more again → lane 0")
        job.lane = 0
        jobs[id] = job
        save()
        steppingDown.insert(id)
        cancelTasks(id) { [weak self] in
            self?.steppingDown.remove(id)
            self?.enqueue(id)
        }
    }

    /// Bytes that count: a segment arriving twice counts once.
    func usefulBytes(_ id: UUID) -> Int64 {
        let live = Dictionary(meter.snapshot(id).map { ($0.key.replacingOccurrences(of: "F", with: ""), $0.value.written) },
                              uniquingKeysWith: max)
        return (jobs[id]?.bytes ?? 0) + live.values.reduce(0, +)
    }

    /// Everything that is on its way, for the speed limit.
    var liveTasks: [URLSessionTask] { running.values.flatMap(\.values) + fast.values.flatMap(\.values) }
    /// Waiting for its turn under a speed limit isn't silence.
    func heldBackByLimit() {
        let now = Self.now
        for id in running.keys { beat[id] = now }
        meter.restartClocks()
    }

    /// The connections in use: what the site takes, or what a speed limit needs.
    private func lane(of job: StreamJob) -> Int { LimitWidth.fewer(job.lane, SpeedLimiter.shared.lane) }

    /// Another speed limit, or none: the segments continue on the number of connections it needs.
    func limitChanged(from before: Int) {
        for (id, job) in jobs where !(running[id]?.isEmpty ?? true) && !paused.contains(id) && !assembling.contains(id)
            && !renewing.contains(id) && !steppingDown.contains(id) {
            guard LimitWidth.fewer(job.lane, before) != lane(of: job) else { continue }
            DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): speed limit → lane \(lane(of: job))")
            steppingDown.insert(id)
            cancelTasks(id) { [weak self] in
                self?.steppingDown.remove(id)
                self?.enqueue(id)
            }
        }
    }

    /// Takes back every request to this server that hasn't begun; they're queued again for when
    /// its wait is over. What is already arriving goes on.
    func holdRequests(to url: URL) {
        for (id, job) in jobs where !paused.contains(id) && ServerWait.sameServer(Self.nextMissing(job), url) {
            for (key, task) in fast[id] ?? [:] where task.countOfBytesReceived == 0 {
                fast[id]?[key] = nil
                task.cancel()
            }
            let waiting = (running[id] ?? [:]).filter { $0.value.countOfBytesReceived == 0 }
            guard !waiting.isEmpty else { continue }
            for (key, task) in waiting {
                running[id]?[key] = nil
                task.cancel()
            }
            enqueue(id)
        }
    }

    func stopFastLane(_ id: UUID? = nil) {
        for key in id.map({ [$0] }) ?? Array(fast.keys) {
            fast.removeValue(forKey: key)?.values.forEach { task in
                if let tag = SegmentTag(task.taskDescription) { meter.end(key, tag.meterKey) }
                task.cancel()
            }
        }
    }

    /// The player needs this segment and it isn't here: it and the ones after it go first.
    func watching(_ id: UUID, segment: Int?) {
        guard let segment else { playFrom[id] = nil; return }
        guard playFrom[id] != segment else { return }
        let jumped = abs((playFrom[id] ?? 0) - segment) > 3
        playFrom[id] = segment
        wantedSince[id] = Self.now
        guard let job = jobs[id], lane(of: job) != 0, jumped, Self.now - (movedForward[id] ?? 0) > 8 else { return }
        // A site that takes only one or two connections: reorder the queue itself.
        movedForward[id] = Self.now
        let waiting = (running[id] ?? [:]).filter { $0.value.countOfBytesReceived == 0 }.keys
        replace(id, Set(waiting))
    }

    /// What the player may read right now.
    struct Watchable {
        var tracks: [SegmentTrack]
        var done: [[Bool]]
        var initDone: [Bool]
    }

    /// 64 even slices of the stream, each 0…1 full.
    func arrivalMap(_ id: UUID) -> [Double] {
        guard let done = jobs[id]?.done.max(by: { $0.count < $1.count }), !done.isEmpty else { return [] }
        let slices = min(64, done.count)
        var have = [Double](repeating: 0, count: slices), size = have
        for (i, here) in done.enumerated() {
            let slot = min(slices - 1, i * slices / done.count)
            size[slot] += 1
            if here { have[slot] += 1 }
        }
        return zip(have, size).map { $1 > 0 ? $0 / $1 : 0 }
    }

    func watchable(_ id: UUID) -> Watchable? {
        guard let job = jobs[id], let tracks = job.tracks, !assembling.contains(id) else { return nil }
        return Watchable(tracks: tracks, done: job.done, initDone: job.initDone)
    }

    private func makeRequest(_ segment: StreamSegment, job: StreamJob) -> URLRequest {
        var request = URLRequest(url: segment.url)
        if SpeedLimiter.shared.isOn { request.networkServiceType = .background }
        request.setValue("Tanzeel/1.0 (iPhone; iOS)", forHTTPHeaderField: "User-Agent")
        for (field, value) in job.headers { request.setValue(value, forHTTPHeaderField: field) }
        if job.headers.keys.contains(where: { $0.caseInsensitiveCompare("Cookie") == .orderedSame }) {
            request.httpShouldHandleCookies = false
        }
        if let range = segment.range { request.setValue("bytes=\(range)", forHTTPHeaderField: "Range") }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    /// Swaps in a fresh link for the same video and continues with the missing segments.
    func refresh(id: UUID, manifest: URL, headers: [String: String]) async -> RefreshOutcome {
        do {
            let job = try await relinked(id, manifest: manifest, headers: headers)
            cancelTasks(id)
            jobs[id] = job
            refusals[id] = nil
            renewedAt[id] = nil
            save()
            paused.remove(id)
            run(id)
            return .refreshed
        } catch {
            return .failed(Self.message(for: error))
        }
    }

    private struct RelinkError: LocalizedError {
        let errorDescription: String?
    }

    /// The job with its missing segments pointing at the links `manifest` hands out now.
    private func relinked(_ id: UUID, manifest: URL, headers: [String: String]) async throws -> StreamJob {
        guard let start = jobs[id] else {
            throw RelinkError(errorDescription: tr("الملف غير موجود في القائمة", "This file is no longer in the list"))
        }
        let fresh = try await Self.planTracks(kind: start.kind, manifest: manifest, headers: headers,
                                              selection: start.selection, audioOnly: start.audioOnly, matching: start)
        // Segments may have finished while the playlist was being read.
        guard var job = jobs[id] else { throw CancellationError() }
        job.manifest = manifest
        job.headers = headers
        job.strikes = 0
        guard let old = job.tracks else { return job }
        guard fresh.tracks.count == old.count, zip(old, fresh.tracks).allSatisfy({ $0.matches($1) }) else {
            throw RelinkError(errorDescription: tr("الرابط الجديد لفيديو مختلف (عدد الأجزاء أو المدة غير مطابقة)",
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
        try await Self.fetchKeys(for: merged, headers: headers, work: Self.workFolder(for: id))
        guard let latest = jobs[id] else { throw CancellationError() }
        job.tracks = merged
        job.selection = fresh.selection
        job.done = latest.done
        job.initDone = latest.initDone
        job.bytes = latest.bytes
        return job
    }

    /// Segment links often expire while the playlist that lists them still works. Read the
    /// playlist again, as any player does, before telling anyone the link is dead.
    private func renew(_ id: UUID, status: Int) {
        guard let job = jobs[id], !renewing.contains(id) else { return }
        renewing.insert(id)
        renewedAt[id] = job.finishedSegments
        refusals[id] = nil
        let before = Self.nextMissing(job)
        DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): HTTP \(status), reading the playlist again")
        showReconnecting(id, TransferHealth.reconnecting)
        cancelTasks(id)
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.renew") { background.end() }
        Task { @MainActor in
            let result: Result<StreamJob, Error>
            do { result = .success(try await self.relinked(id, manifest: job.manifest, headers: job.headers)) }
            catch { result = .failure(error) }
            self.renewing.remove(id)
            defer { background.end() }
            guard self.jobs[id] != nil else { return }
            if case .success(let renewed) = result, Self.nextMissing(renewed) != before {
                DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): new segment links, continuing")
                self.jobs[id] = renewed
                self.save()
                if !self.paused.contains(id) { self.run(id) }
                return
            }
            guard !self.paused.contains(id) else { return }
            // Same links again: it's the number of connections, or the link really is gone.
            if let current = self.jobs[id], current.lane != 1 {
                self.stepDown(id)
            } else {
                self.retryLater(id, after: 3)
            }
        }
    }

    private static func nextMissing(_ job: StreamJob) -> URL? {
        for (t, track) in (job.tracks ?? []).enumerated() {
            if let i = track.segments.indices.first(where: { !job.done[t][$0] }) { return track.segments[i].url }
        }
        return nil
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
            if task.state == .suspended { task.resume() } // paused by a speed limit when the app was closed
            guard let tag = SegmentTag(task.taskDescription), let job = jobs[tag.id],
                  job.lane == lane || (SpeedLimiter.shared.isOn && LimitWidth.fewer(job.lane, lane) == lane), !paused.contains(tag.id),
                  let download = task as? URLSessionDownloadTask else {
                task.cancel()
                continue
            }
            running[tag.id, default: [:]][tag.key] = download
            queuedAt[tag.id, default: [:]][tag.key] = Self.now
            beat[tag.id] = Self.now
            if download.countOfBytesReceived > 0 {
                meter.move(tag, written: download.countOfBytesReceived, expected: download.countOfBytesExpectedToReceive)
            }
        }
    }

    // MARK: - Run

    private func run(_ id: UUID) {
        guard var job = jobs[id], !paused.contains(id), !planning.contains(id), !assembling.contains(id),
              !renewing.contains(id) else { return }
        if job.tracks == nil {
            planning.insert(id)
            onStatus?(id, tr("جارٍ تجهيز الأجزاء…", "Preparing segments…"))
            Task { @MainActor in
                defer { self.planning.remove(id) }
                do {
                    // A weak network can drop the first request too: that's no reason to give up.
                    let planned = try await Self.patiently {
                        let planned = try await Self.planTracks(kind: job.kind, manifest: job.manifest, headers: job.headers,
                                                                selection: job.selection, audioOnly: job.audioOnly, matching: nil)
                        try await Self.fetchKeys(for: planned.tracks, headers: job.headers, work: Self.workFolder(for: id))
                        return planned
                    }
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

    private static func patiently<T>(_ work: @MainActor () async throws -> T) async throws -> T {
        for wait in [2.0, 5, 10, 15] {
            do { return try await work() } catch let error as URLError where !CompletionInfo(error: error).isPermanent {
                DiagnosticsLog.add("stream plan: network error \(error.code.rawValue), trying again")
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await work()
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
        guard let job = jobs[id], let tracks = job.tracks, let session = sessions[lane(of: job)],
              !steppingDown.contains(id), !paused.contains(id), !renewing.contains(id) else { return }
        var queued = running[id] ?? [:]
        guard queued.count < Self.maxQueued else { return }
        let work = Self.workFolder(for: id)
        var order = 0
        let inBackground = UIApplication.shared.applicationState != .active
        let lanes = max(1, lane(of: job) == 0 ? AppSettings.connectionsPerServer : lane(of: job))
        var waitingFor: Date?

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
                var request = makeRequest(segment, job: job)
                request.timeoutInterval = TransferHealth.timeout(position: queued.count, connections: lanes)
                task = session.downloadTask(with: request)
            }
            try? FileManager.default.removeItem(at: resumeURL)
            task.taskDescription = SegmentTag(id: id, track: track, index: index).description
            // The server asked for a break: respected by every retry, opening the app included.
            let wait = ServerWait.until(segment.url)
            if let wait { waitingFor = wait }
            let begin = [notBefore, wait].compactMap { $0 }.max()
            if let begin { task.earliestBeginDate = begin }
            task.priority = order < 8 ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
            order += 1
            if (inBackground || begin != nil), !resumed { heldBack[id, default: []].insert(key) }
            queued[key] = task
            queuedAt[id, default: [:]][key] = Self.now + (begin.map { max(0, $0.timeIntervalSinceNow) } ?? 0)
            task.resume()
        }

        // Interleave tracks so video and audio progress together.
        for (t, track) in tracks.enumerated() where !job.initDone[t] {
            if let initSegment = track.initSegment { add(initSegment, track: t, index: -1) }
        }
        let longest = tracks.map(\.segments.count).max() ?? 0
        let from = min(playFrom[id] ?? 0, longest)
        for i in Array(from..<longest) + Array(0..<from) {
            for (t, track) in tracks.enumerated() where i < track.segments.count && !job.done[t][i] {
                add(track.segments[i], track: t, index: i)
            }
            if queued.count >= Self.maxQueued { break }
        }
        running[id] = queued
        if order > 0, order == queued.count {
            // Nothing else is running: silence only counts from when these may start.
            beat[id] = Self.now + ([notBefore, waitingFor].compactMap { $0 }.max().map { max(0, $0.timeIntervalSinceNow) } ?? 0)
        }
        if let waitingFor { showReconnecting(id, ServerWait.text(waitingFor)) }
        if !reconnecting.contains(id) { onNote?(id, job.lane == 0 ? nil : laneNote(job.lane)) }
    }

    private func cancelTasks(_ id: UUID, then: (@MainActor () -> Void)? = nil) {
        stopFastLane(id)
        meter.clear(id)
        guard let tasks = running.removeValue(forKey: id), !tasks.isEmpty else {
            then?()
            return
        }
        let work = Self.workFolder(for: id)
        let group = DispatchGroup()
        for task in tasks.values { hand(over: task, work: work, group: group) }
        if let then {
            group.notify(queue: .main) { MainActor.assumeIsolated { then() } }
        }
    }

    // MARK: - Task events (main actor)

    fileprivate func segmentArrived(_ tag: SegmentTag, task taskRef: ObjectIdentifier, file: URL?, status: Int, bytes: Int64,
                                    retryAfter: TimeInterval?) {
        guard var job = jobs[tag.id], job.tracks != nil else {
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        }
        let already = tag.index < 0 ? job.initDone[tag.track] : job.done[tag.track][tag.index]
        if tag.fast {
            if let mine = fast[tag.id]?[tag.key], ObjectIdentifier(mine) == taskRef { fast[tag.id]?[tag.key] = nil }
            meter.end(tag.id, tag.meterKey)
            // An extra copy never decides anything about the transfer: good bytes or nothing.
            guard !already, (200..<300).contains(status), let file,
                  expectedLength(tag, in: job).map({ $0 == bytes }) ?? true else {
                if let file { try? FileManager.default.removeItem(at: file) }
                if already {
                    DownloadManager.shared.countWasted(bytes)
                } else if retryAfter != nil {
                    refused(tag, status: status, retryAfter: retryAfter)
                } else if job.lane != 0 {
                    DownloadManager.shared.limitedRefused(tag.id)
                } else {
                    manners[tag.id, default: FastLaneManners()].refused()
                    DownloadManager.shared.extraRefused()
                }
                return
            }
            manners[tag.id, default: FastLaneManners()].accepted()
            if let twin = running[tag.id]?.removeValue(forKey: tag.key) {
                DownloadManager.shared.countWasted(twin.countOfBytesReceived)
                twin.cancel()
            }
            try? FileManager.default.removeItem(at: StreamAssembler.segmentURL(work: Self.workFolder(for: tag.id), track: tag.track, index: tag.index).appendingPathExtension("resume"))
        } else if already {
            if let current = running[tag.id]?[tag.key], ObjectIdentifier(current) == taskRef { running[tag.id]?[tag.key] = nil }
            meter.end(tag.id, tag.key)
            if let file { try? FileManager.default.removeItem(at: file) }
            return
        } else if let current = running[tag.id]?[tag.key] {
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
        meter.end(tag.id, tag.key)
        beat[tag.id] = Self.now
        guard (200..<300).contains(status), let file else {
            if let file { try? FileManager.default.removeItem(at: file) }
            refused(tag, status: status, retryAfter: retryAfter)
            return
        }
        // A part of a file must be exactly that part (some servers answer with the whole file).
        if let wanted = expectedLength(tag, in: job), wanted != bytes {
            try? FileManager.default.removeItem(at: file)
            DiagnosticsLog.add("stream \(tag.id.uuidString.prefix(8)): segment \(tag.index) has \(bytes) of \(wanted) bytes, fetching it again")
            retry(tag)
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
        if !tag.fast, let twin = fast[tag.id]?.removeValue(forKey: tag.key) {
            DownloadManager.shared.countWasted(twin.countOfBytesReceived)
            twin.cancel()
            meter.end(tag.id, tag.key + "F")
        }
        segmentFailures[tag.id]?[tag.key] = nil
        queuedAt[tag.id]?[tag.key] = nil
        DownloadManager.shared.arrived(tag.id, on: Self.line(tag.meterKey, taskRef), bytes: bytes)
        silentRounds[tag.id] = nil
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
        DownloadManager.shared.fastLaneMoved()
    }

    fileprivate func segmentFailed(_ tag: SegmentTag, task taskRef: ObjectIdentifier, info: CompletionInfo) {
        guard jobs[tag.id] != nil else { return }
        if tag.fast {
            if let mine = fast[tag.id]?[tag.key], ObjectIdentifier(mine) == taskRef {
                fast[tag.id]?[tag.key] = nil
                meter.end(tag.id, tag.meterKey)
                if info.looksLikeServerRefusal {
                    manners[tag.id, default: FastLaneManners()].refused()
                    DownloadManager.shared.extraRefused()
                }
            }
            return
        }
        // Only react to the task we're tracking (cancelled and replaced tasks report here too).
        guard let current = running[tag.id]?[tag.key], ObjectIdentifier(current) == taskRef else { return }
        running[tag.id]?[tag.key] = nil
        meter.end(tag.id, tag.key)
        beat[tag.id] = Self.now
        if let data = info.resumeData {
            let url = StreamAssembler.segmentURL(work: Self.workFolder(for: tag.id), track: tag.track, index: tag.index).appendingPathExtension("resume")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic])
        }
        guard !paused.contains(tag.id) else { return }
        if info.isCancelled {
            // Cancelled by the system, not by us (ours are no longer tracked): carry on.
            retry(tag)
            return
        }
        DiagnosticsLog.add("stream \(tag.id.uuidString.prefix(8)): segment \(tag.key) ended code=\(info.code?.rawValue ?? 0) after \(info.receivedBytes) bytes")
        if info.isStorageProblem {
            onFailed?(tag.id, info.message ?? tr("تعذّر حفظ جزء من الفيديو — تحقق من المساحة المتاحة",
                                                 "Couldn't save part of the video — check available storage"))
            return
        }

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
        retry(tag)
    }

    /// Queues one segment again after a short back-off that grows with its failures.
    private func retry(_ tag: SegmentTag, atLeast: TimeInterval = 0) {
        let attempt = (segmentFailures[tag.id]?[tag.key] ?? 0) + 1
        segmentFailures[tag.id, default: [:]][tag.key] = attempt
        let foreground = TransferHealth.inFront
        retryLater(tag.id, after: max(atLeast, TransferHealth.retryDelay(attempt: attempt, foreground: foreground)))
    }

    private func expectedLength(_ tag: SegmentTag, in job: StreamJob) -> Int64? {
        guard let tracks = job.tracks, tracks.indices.contains(tag.track) else { return nil }
        let track = tracks[tag.track]
        let segment = tag.index < 0 ? track.initSegment : (track.segments.indices.contains(tag.index) ? track.segments[tag.index] : nil)
        guard let parts = segment?.range?.split(separator: "-"), parts.count == 2,
              let start = Int64(parts[0]), let end = Int64(parts[1]) else { return nil }
        return end - start + 1
    }

    /// The server answered with an error status for one segment.
    private func refused(_ tag: SegmentTag, status: Int, retryAfter: TimeInterval?) {
        guard var job = jobs[tag.id], !renewing.contains(tag.id), !steppingDown.contains(tag.id) else { return }
        let id = tag.id
        if let retryAfter, let url = Self.nextMissing(job) {
            // It named a time: until then nothing more goes to it, from anywhere in the app.
            let kind = ServerWait.note(url, seconds: retryAfter)
            guard kind != .known else { enqueue(id); return }
            DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): HTTP \(status), the server asks for \(Int(retryAfter)) s")
            DownloadManager.shared.extraRefused()
            DownloadManager.shared.limitedClosed(id)
            // Waited as asked and still too much: fewer connections from now on.
            if kind == .again, job.lane != 1 { stepDown(id) }
            DownloadManager.shared.holdRequests(to: url)
            enqueue(id)
            return
        }
        DiagnosticsLog.add("stream \(id.uuidString.prefix(8)): HTTP \(status) on segment \(tag.key) lane=\(job.lane)")
        let gone = [401, 403, 404, 410, 416].contains(status)
        let limiting = gone || [420, 421, 429, 451, 509].contains(status) || (500...599).contains(status)
        guard limiting else { retry(tag, atLeast: 3); return }

        if job.lane != 0, !(fast[id]?.isEmpty ?? true) {
            // One of the extra connections took this one's place: that one was too many.
            DownloadManager.shared.limitedRefused(id)
            retry(tag)
            return
        }

        // One refusal is an accident: just ask for that segment again. Only several within a few
        // seconds mean something, and then nothing that already arrived is thrown away.
        let now = Self.now
        let recent = (refusals[id] ?? []).filter { now - $0 < TransferHealth.refusalWindow } + [now]
        refusals[id] = recent
        let mayRenew = gone && renewedAt[id] != job.finishedSegments
        if job.lane != 1 {
            guard recent.count >= TransferHealth.refusalsBeforeSlowingDown else { retry(tag); return }
            refusals[id] = nil
            if mayRenew { renew(id, status: status) } else { stepDown(id) }
            return
        }
        guard gone else { retry(tag, atLeast: 5); return }
        if mayRenew { renew(id, status: status); return }
        // One connection, fresh links, still refused: a few patient tries, then it's really gone.
        job.strikes += 1
        jobs[id] = job
        if job.strikes >= 4 {
            cancelTasks(id)
            save()
            onExpired?(id, tr("انتهت صلاحية الرابط (\(status)) — حدّثه وكمّل من حيث توقف",
                              "The link expired (\(status)) — refresh it to continue where it stopped"))
        } else {
            retryLater(id, after: [3, 8, 20][min(job.strikes - 1, 2)])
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
        silentRounds[id] = nil
        if reconnecting.remove(id) != nil, let job = jobs[id] {
            onNote?(id, job.lane == 0 ? nil : laneNote(job.lane))
        }
        report(id)
    }

    private func report(_ id: UUID, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - (lastReport[id] ?? 0) >= 0.3, let fraction = progress(id: id) else { return }
        lastReport[id] = now
        let shown = min(0.99, max(fraction, shownFraction[id] ?? 0))
        shownFraction[id] = shown
        onProgress?(id, shown, receivedBytes(id))
    }

    // MARK: - Assemble

    private func assemble(_ id: UUID) {
        guard let job = jobs[id], let tracks = job.tracks, !assembling.contains(id) else { return }
        // Someone is watching these very segments: put the file together when they're done.
        guard !PlaybackCenter.shared.isPlaying(id) else {
            onStatus?(id, tr("وصل كامل — بيتجمّع لما تسكّر المشغّل", "All here — it's put together when you close the player"))
            return
        }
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
                    engine.forget(id)
                    engine.save()
                    engine.onProgress?(id, 1, nil)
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
                        engine.shownFraction[id] = nil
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
    /// An extra copy on the fast lane ("|F" at the end).
    var fast = false

    init(id: UUID, track: Int, index: Int, fast: Bool = false) {
        self.id = id
        self.track = track
        self.index = index
        self.fast = fast
    }

    init?(_ description: String?) {
        guard let parts = description?.split(separator: "|"), parts.count == 4 || parts.count == 5, parts[0] == "S",
              let id = UUID(uuidString: String(parts[1])), let track = Int(parts[2]), let index = Int(parts[3]) else { return nil }
        self.init(id: id, track: track, index: index, fast: parts.count == 5)
    }

    var description: String { "S|\(id.uuidString)|\(track)|\(index)" + (fast ? "|F" : "") }
    var key: String { Self.key(track: track, index: index) }
    var meterKey: String { fast ? key + "F" : key }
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
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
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
        let retryAfter = (downloadTask.response as? HTTPURLResponse)?.retryAfter
        let taskRef = ObjectIdentifier(downloadTask)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                StreamEngine.shared.segmentArrived(tag, task: taskRef, file: parked, status: finalStatus, bytes: size,
                                                   retryAfter: retryAfter)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let tag = SegmentTag(downloadTask.taskDescription) else { return }
        // An error page isn't progress.
        if let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, status >= 300 { return }
        StreamEngine.meterForDelegate.move(tag, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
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

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64,
                    expectedTotalBytes: Int64) {
        guard let tag = SegmentTag(downloadTask.taskDescription) else { return }
        StreamEngine.meterForDelegate.move(tag, written: fileOffset, expected: expectedTotalBytes)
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
