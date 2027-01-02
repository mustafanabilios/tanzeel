import Foundation
import Observation
import UIKit

/// A short message shown as a banner over the app (link refreshed, site blocked…).
struct ManagerNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    let isError: Bool
    /// Takes it back. The banner has a button for it.
    var undo: (@MainActor () -> Void)?

    static func == (a: ManagerNotice, b: ManagerNotice) -> Bool { a.id == b.id }
}

/// A video stream waiting for the user to choose a quality.
struct PendingStream: Identifiable {
    let id = UUID()
    let url: URL
    let headers: [String: String]
    let title: String?
    let pageURL: URL?
}

enum RefreshOutcome {
    case refreshed
    case sizeMismatch(expected: Int64, found: Int64)
    /// The same size, but other bytes.
    case differentFile
    case failed(String)
}

/// The download engine.
///
/// 1. **Background, without a time limit.** Every transfer runs in a *background* `URLSession`,
///    executed by the system daemon (nsurlsessiond) — it keeps going while the app is
///    suspended or terminated by iOS, until the file is complete.
/// 2. **Multi-connection acceleration (IDM-style).** A short probe (`Range: bytes=0-0`) checks
///    whether the server really honours byte ranges. If so, the file is split into many
///    pieces that download in parallel — all created up front in the background session, so
///    the system keeps feeding free connections with the next piece even while the app sleeps.
///    Pieces are verified (status, Content-Range, size, If-Range) before they're merged.
/// 3. **Resume that survives anything.** Finished pieces are kept on disk; an interrupted
///    piece resumes from its resume data, which is checked so a bad blob can never corrupt
///    the file. When the link itself expires, a fresh link (pasted, or caught again in the
///    browser) is matched by size, compared with the finished pieces byte by byte in a few places
///    (`SameFile`), and the download continues from where it stopped.
/// 4. **Video streams (HLS)** go through `HLSDownloader` and appear here like any other item.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    nonisolated static var sessionIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "com.mustafanabil.tanzeel") + ".background-downloads"
    }

    private(set) var items: [DownloadItem] = []
    private(set) var speeds: [UUID: Double] = [:]
    private(set) var snapshot = DownloadSnapshot()
    /// Bytes received so far by each running piece (drives the segmented progress bar).
    private(set) var pieceProgress: [UUID: [Int: Int64]] = [:]
    var notice: ManagerNotice?
    /// A stream link that arrived from Safari, a pasted .m3u8 or a URL — shows the quality sheet.
    var pendingStream: PendingStream?
    /// The item whose expired link the user is refreshing through the browser.
    var refreshTargetID: UUID?
    /// Free tier: shown once after the first sizeable file finishes ("with Pro it could be faster").
    var firstSuccess: FirstSuccessInfo?

    private let delegate = DownloadSessionDelegate()
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var tasks: [UUID: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var pieceTasks: [UUID: [Int: URLSessionDownloadTask]] = [:]
    @ObservationIgnored private var resumedTasks: Set<Int> = []
    @ObservationIgnored private var unreliableResume: Set<UUID> = []
    /// Odd answers to piece requests since the last piece arrived (finished pieces are never dropped for them).
    @ObservationIgnored private var rangeTrouble: [UUID: Int] = [:]
    /// Classic transfers whose first response was already checked for range support.
    @ObservationIgnored private var rangeChecked: Set<UUID> = []
    @ObservationIgnored private var probing: Set<UUID> = []
    @ObservationIgnored private var probedIDs: Set<UUID> = []
    @ObservationIgnored private var merging: Set<UUID> = []
    @ObservationIgnored private var meters: [UUID: SpeedMeter] = [:]
    @ObservationIgnored private var pausing: Set<UUID> = []
    /// Classic transfers set aside for the queue (their cancellation must not mark them paused).
    @ObservationIgnored private var yielding: Set<UUID> = []
    /// The file that goes first and has the connection to itself; the rest wait until it's done.
    var transferFirstID: UUID? = UUID(uuidString: UserDefaults.standard.string(forKey: AppSettings.Keys.transferFirst) ?? "") {
        didSet { UserDefaults.standard.set(transferFirstID?.uuidString, forKey: AppSettings.Keys.transferFirst) }
    }
    @ObservationIgnored private var removing: Set<UUID> = []
    @ObservationIgnored private var saveWork: DispatchWorkItem?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var backgroundCompletionHandlers: [String: () -> Void] = [:]
    @ObservationIgnored private var finishedEventsWithoutHandler: Set<String> = []
    @ObservationIgnored private var waitingForMerges: Set<String> = []
    /// Sessions limited to 2 / 1 connection per server, for sites that refuse parallel connections.
    @ObservationIgnored private var laneSessions: [Int: URLSession] = [:]
    @ObservationIgnored private var recentPieceFailures: [UUID: [TimeInterval]] = [:]
    /// Consecutive failures per piece — sets how long the system waits before trying it again.
    @ObservationIgnored private var pieceFailures: [UUID: [Int: Int]] = [:]
    /// Waiting for cancelled pieces to hand over their resume data before continuing on fewer connections.
    @ObservationIgnored private var steppingDown: Set<UUID> = []
    /// Pieces queued while the app was in the background. iOS treats those as optional and may
    /// hold them back; they are queued again, normally, as soon as the app is open.
    @ObservationIgnored private var heldBack: [UUID: Set<Int>] = [:]
    @ObservationIgnored private var didReconcile = false
    /// Bytes last seen on each running piece, and when they last grew.
    @ObservationIgnored private var piecePulse: [UUID: [Int: (bytes: Int64, at: TimeInterval)]] = [:]
    @ObservationIgnored private var pieceQueuedAt: [UUID: [Int: TimeInterval]] = [:]
    /// Last sign of life of each file, and how many rounds of silence it had in a row.
    @ObservationIgnored private var beat: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var silentRounds: [UUID: Int] = [:]
    @ObservationIgnored private var refusals: [UUID: [TimeInterval]] = [:]
    @ObservationIgnored private var linkStrikes: [UUID: Int] = [:]
    @ObservationIgnored private var bestBytes: [UUID: Int64] = [:]
    /// Extra copies of pieces running on the fast lane (see `FastPool`).
    @ObservationIgnored private var fastTasks: [UUID: [Int: URLSessionDownloadTask]] = [:]
    @ObservationIgnored private var manners: [UUID: FastLaneManners] = [:]
    @ObservationIgnored private var usedFast: Set<UUID> = []
    @ObservationIgnored private lazy var fastPool = FastPool(delegate: delegate)
    @ObservationIgnored private var fillPlanned = false
    /// Where someone is watching (a byte position): pieces from there on come first.
    @ObservationIgnored private var playFrom: [UUID: Int64] = [:]
    @ObservationIgnored private var movedForward: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var wantedSince: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var mergeProgress: [UUID: Double] = [:]
    @ObservationIgnored private var tickCount = 0
    /// Comparing the finished pieces with what the server has now; nothing new starts meanwhile.
    @ObservationIgnored private var verifying: Set<UUID> = []
    /// Pieces that arrived with an unknown ETag: kept aside until the comparison is done.
    @ObservationIgnored private var parked: [UUID: [(piece: Int, task: Int, arrival: PieceArrival)]] = [:]
    /// Comparisons that found the same file although the server's answer suggested otherwise.
    @ObservationIgnored private var checksPassed: [UUID: Int] = [:]
    /// Files without ETags whose pieces were compared before joining.
    @ObservationIgnored private var proven: Set<UUID> = []
    /// Started over in this run: late answers to the old requests don't count.
    @ObservationIgnored private var restarted: Set<UUID> = []
    /// How many extra connections are worth having, from the new bytes they really bring.
    @ObservationIgnored private var governor = TurboGovernor()
    /// Which connections crawl (see `PaceWatch`), for files and streams.
    @ObservationIgnored private var pace: [UUID: PaceWatch] = [:]
    /// More connections, one by one, where a site once refused several together.
    @ObservationIgnored private var climbs: [UUID: GentleClimb] = [:]
    @ObservationIgnored private var limitSeen: [UUID: Int64] = [:]
    /// Requests the speed limit has paused for a moment.
    @ObservationIgnored private var held: [ObjectIdentifier: URLSessionTask] = [:]
    /// The limit is evidently gone: no new extra connections, and full speed once these are done.
    @ObservationIgnored private var freeing: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var freedOnce: Set<UUID> = []
    /// Connections were just closed or replaced: a site that counts them may still see the old ones.
    @ObservationIgnored private var settling: [UUID: TimeInterval] = [:]
    private static let settleTime: TimeInterval = 1.5
    /// Speed over the last minute, for the time left: it shouldn't jump with every part.
    private(set) var steadySpeeds: [UUID: Double] = [:]
    @ObservationIgnored private var usefulSeen: [UUID: Int64] = [:]
    @ObservationIgnored private var usefulHosts: Set<String> = []
    @ObservationIgnored private var usefulBytes: Int64 = 0
    /// Bytes of copies that lost the race. Only a number, for the diagnostics.
    @ObservationIgnored private(set) var wastedBytes: Int64 = 0
    /// Pieces whose queued copy already made room once for an extra copy that was further.
    @ObservationIgnored private var movedBack: [UUID: Set<Int>] = [:]

    private init() {
        #if DEBUG
        if DemoDirector.isActive {
            items = DemoDirector.seedItems()
            session = URLSession(configuration: .ephemeral)
            DispatchQueue.main.async { DownloadManager.shared.startDemoEngine() }
            return
        }
        #endif
        items = DownloadStore.load()
        for i in items.indices where items[i].state == .completed { items[i].requestHeaders = nil }
        recoverPrivateFiles()
        if AppSettings.clearedOldConnectionLimits {
            for i in items.indices where items[i].state != .completed { items[i].connectionLimit = nil }
            DownloadStore.save(items)
        }

        #if DEBUG
        let config = ReliabilityProbe.configuration(Self.sessionIdentifier)
        #else
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        #endif
        config.sessionSendsLaunchEvents = true      // relaunch the app when transfers finish
        config.isDiscretionary = false              // start now, don't wait for Wi-Fi/charging
        config.allowsCellularAccess = true          // per-request setting narrows this
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.httpMaximumConnectionsPerHost = AppSettings.connectionsPerServer
        config.timeoutIntervalForRequest = TransferHealth.requestTimeout
        config.timeoutIntervalForResource = 7 * 24 * 60 * 60 // a full week per file
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        laneSessions[0] = session
        for lane in [2, 1] {
            #if DEBUG
            let laneConfig = ReliabilityProbe.configuration(Self.sessionIdentifier + ".l\(lane)")
            #else
            let laneConfig = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier + ".l\(lane)")
            #endif
            laneConfig.sessionSendsLaunchEvents = true
            laneConfig.isDiscretionary = false
            laneConfig.allowsCellularAccess = true
            laneConfig.allowsExpensiveNetworkAccess = true
            laneConfig.allowsConstrainedNetworkAccess = true
            laneConfig.httpMaximumConnectionsPerHost = lane
            laneConfig.timeoutIntervalForRequest = TransferHealth.requestTimeout
            laneConfig.timeoutIntervalForResource = 7 * 24 * 60 * 60
            laneSessions[lane] = URLSession(configuration: laneConfig, delegate: delegate, delegateQueue: nil)
        }

        let streams = HLSDownloader.shared
        streams.onProgress = { id, fraction in DownloadManager.shared.handleStreamProgress(id: id, fraction: fraction) }
        streams.onStatus = { id, status in DownloadManager.shared.handleStreamStatus(id: id, status: status) }
        streams.onFinished = { id in DownloadManager.shared.finalizeStagedFile(id: id, suggestedName: nil, mimeType: nil) }
        streams.onFailed = { id, message in DownloadManager.shared.handleStreamFailure(id: id, message: message) }
        let engine = StreamEngine.shared
        engine.onProgress = { id, fraction, received in
            DownloadManager.shared.handleStreamProgress(id: id, fraction: fraction, received: received)
        }
        engine.onStatus = { id, status in DownloadManager.shared.handleStreamStatus(id: id, status: status) }
        engine.onNote = { id, note in DownloadManager.shared.handleStreamNote(id: id, note: note) }
        engine.onMerge = { id, fraction in
            let manager = DownloadManager.shared
            manager.mergeProgress[id] = fraction
            manager.recomputeSnapshot()
            ContinuedProcessingController.shared.update(with: manager.snapshot)
        }
        engine.onFinished = { id in DownloadManager.shared.finalizeStagedFile(id: id, suggestedName: nil, mimeType: nil) }
        engine.onFailed = { id, message in DownloadManager.shared.handleStreamFailure(id: id, message: message) }
        engine.onExpired = { id, message in DownloadManager.shared.handleStreamExpired(id: id, message: message) }
        engine.reconcile()
        let dash = DASHDownloader.shared
        dash.onProgress = { id, fraction in DownloadManager.shared.handleStreamProgress(id: id, fraction: fraction) }
        dash.onStatus = { id, status in DownloadManager.shared.handleStreamStatus(id: id, status: status) }
        dash.onFinished = { id in DownloadManager.shared.finalizeStagedFile(id: id, suggestedName: nil, mimeType: nil) }
        dash.onFailed = { id, message in DownloadManager.shared.handleStreamFailure(id: id, message: message) }

        NetworkWatch.shared.onBack = { DownloadManager.shared.networkCameBack() }
        NetworkWatch.shared.start()
        reconcileWithSystem()
        DispatchQueue.main.async { HLSDownloader.shared.reconcile() }
    }

    // MARK: - Adding

    @discardableResult
    func add(urls: [URL], customName: String? = nil, headers: [String: String]? = nil, pageURL: URL? = nil,
             scheduledAt: Date? = nil, wifiOnly: Bool = false) -> Int {
        #if DEBUG
        if DemoDirector.isActive { return demoAdd(urls: urls, customName: customName) }
        #endif
        var candidates: [URL] = []
        for url in urls {
            if MediaPolicy.isBlocked(url) {
                post(tr("غير مسموح", "Not allowed"), MediaPolicy.blockedMessage, isError: true)
                continue
            }
            // A stream playlist isn't a file: let the user pick a quality instead.
            if StreamInspector.kind(of: url) != nil {
                pendingStream = PendingStream(url: url, headers: headers ?? [:], title: customName,
                                              pageURL: pageURL ?? Self.referer(in: headers))
                continue
            }
            candidates.append(url)
        }

        // The same link caught again with a fresh session (new cookies) revives an expired download.
        var revived = 0
        if let headers, !headers.isEmpty {
            for url in candidates {
                guard let existing = items.first(where: { $0.url == url && $0.state != .completed }),
                      !existing.state.isActive,
                      existing.id == refreshTargetID || existing.needsNewLink,
                      let i = index(of: existing.id) else { continue }
                items[i].requestHeaders = headers
                if items[i].pieces != nil { DownloadPaths.deletePieceResumeData(for: existing.id) }
                if refreshTargetID == existing.id { refreshTargetID = nil }
                resume(existing.id)
                revived += 1
                post(tr("تم تحديث الرابط ⚡︎", "Link refreshed ⚡︎"),
                     tr("«\(existing.fileName)» يكمل من حيث توقف", "“\(existing.fileName)” continues where it stopped"),
                     isError: false)
            }
        }

        let fresh = candidates.filter { url in
            !items.contains { $0.url == url && $0.state != .completed }
        }
        guard !fresh.isEmpty else { return revived }
        markBatchStartIfIdle()

        let trimmedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let useCustom = fresh.count == 1 && !trimmedName.isEmpty

        for url in fresh {
            let name = useCustom ? FileNamer.sanitize(trimmedName) : FileNamer.initialName(for: url)
            var item = DownloadItem(id: UUID(), url: url, fileName: name, hasCustomName: useCustom, state: .waiting)
            item.requestHeaders = (headers?.isEmpty ?? true) ? nil : headers
            item.pageURL = pageURL ?? Self.referer(in: headers)
            if ProAccess.isPro {
                if let scheduledAt, scheduledAt > Date() {
                    item.scheduledAt = scheduledAt
                    item.note = Self.scheduleNote(scheduledAt)
                }
                if wifiOnly { item.wifiOnly = true }
            }
            let mayStart = canStartAnother(excluding: item.id)
            if !mayStart { item.queued = true }
            items.insert(item, at: 0)
            if mayStart { prepare(item.id) }
        }

        NotificationService.shared.requestAuthorizationIfNeeded()
        didChange(forceActivity: true)
        ContinuedProcessingController.shared.beginIfNeeded()
        return fresh.count + revived
    }

    /// Adds the quality the user picked in the video sheet.
    func addStream(_ choice: StreamChoice, pageURL: URL? = nil) {
        #if DEBUG
        if DemoDirector.isActive {
            demoAddStream(title: choice.title, quality: choice.audioOnly ? tr("صوت", "Audio") : choice.variant.label)
            return
        }
        #endif
        guard !MediaPolicy.isBlocked(choice.streamURL), !MediaPolicy.isBlocked(pageURL) else {
            post(tr("غير مسموح", "Not allowed"), MediaPolicy.blockedMessage, isError: true)
            return
        }
        let base = FileNamer.sanitize(choice.title)
        let name = (base.isEmpty ? "Video" : base) + (choice.audioOnly ? ".m4a" : ".mp4")
        var item = DownloadItem(id: UUID(), url: choice.streamURL, fileName: name, hasCustomName: true, state: .waiting)
        item.requestHeaders = choice.headers.isEmpty ? nil : choice.headers
        item.pageURL = pageURL ?? Self.referer(in: choice.headers)
        item.stream = StreamDetails(peakBitrate: choice.variant.bandwidth,
                                    audioOnly: choice.audioOnly,
                                    title: choice.title,
                                    qualityLabel: choice.audioOnly ? tr("صوت", "Audio") : choice.variant.label,
                                    estimatedBytes: choice.estimatedBytes,
                                    kind: choice.kind,
                                    videoID: choice.kind == .dash && !choice.audioOnly ? choice.variant.id : nil,
                                    audioID: choice.kind == .dash ? choice.audioTrack?.id : nil,
                                    audioLanguage: choice.audioTrack?.language,
                                    audioName: choice.audioTrack?.name,
                                    mediaURL: choice.kind == .hls ? choice.variant.url : nil,
                                    audioURL: choice.audioURL,
                                    height: choice.variant.height)
        item.totalBytes = choice.estimatedBytes ?? -1
        item.fractionOverride = 0

        markBatchStartIfIdle()
        let mayStart = canStartAnother(excluding: item.id)
        if !mayStart { item.queued = true }
        items.insert(item, at: 0)
        if mayStart { startStream(item.id) }
        NotificationService.shared.requestAuthorizationIfNeeded()
        didChange(forceActivity: true)
        ContinuedProcessingController.shared.beginIfNeeded()
    }

    /// Links queued by the Share extension and the Safari extension.
    func drainInbox() {
        for entry in SharedInbox.drainEntries() {
            guard let url = URL(string: entry.url) else { continue }
            if entry.isStream {
                if MediaPolicy.isBlocked(url) {
                    post(tr("غير مسموح", "Not allowed"), MediaPolicy.blockedMessage, isError: true)
                    continue
                }
                pendingStream = PendingStream(url: url, headers: entry.headers ?? [:], title: entry.title,
                                              pageURL: Self.referer(in: entry.headers))
            } else {
                add(urls: [url], headers: entry.headers)
            }
        }
    }

    // MARK: - Controls

    func pause(_ id: UUID) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        items[index].state = .paused
        items[index].queued = nil
        items[index].errorMessage = nil
        items[index].note = nil
        speeds[id] = nil
        meters[id] = nil

        if items[index].isStream {
            StreamRouter.pause(id: id)
        } else if items[index].pieces != nil {
            cancelPieceTasks(id, keepResumeData: true)
        } else if let task = tasks[id] {
            cancelKeepingResumeData(id: id, task: task)
        }
        didChange(forceActivity: true)
    }

    func resume(_ id: UUID, keepPlace: Bool = false) {
        guard let index = index(of: id) else { return }
        let state = items[index].state
        guard state == .paused || state == .failed || state == .waiting else { return }
        if state == .failed { items[index].retryCount = 0 }
        items[index].linkExpired = nil
        items[index].errorMessage = nil
        if !items.contains(where: { $0.id != id && ($0.state.isActive || $0.state == .paused) }) {
            AppSettings.batchStartedAt = Date()
        }
        items[index].state = .waiting
        // A resumed file joins the back of the queue (Transfer first puts it in front).
        if !keepPlace { items[index].rank = Date().timeIntervalSinceReferenceDate }
        if canStartAnother(excluding: id) {
            items[index].queued = nil
            startTransfer(id)
        } else {
            items[index].queued = true
        }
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
        // Keep their order in the queue.
        let stopped = items.filter { $0.state == .paused || $0.state == .failed }.sorted { $0.queueRank < $1.queueRank }
        for item in stopped { resume(item.id, keepPlace: true) }
    }

    func remove(_ id: UUID, deleteFile: Bool) {
        guard let index = index(of: id) else { return }
        let item = items[index]
        if item.isStream { StreamRouter.cancel(id: id) }
        if let task = tasks[id] {
            removing.insert(id)
            task.cancel()
            tasks[id] = nil
        }
        cancelPieceTasks(id, keepResumeData: false)
        DownloadPaths.discardPieces(for: id)
        DownloadStore.deleteResumeData(for: id)
        if deleteFile, let url = item.localURL {
            try? FileManager.default.removeItem(at: url)
        }
        items.remove(at: index)
        speeds[id] = nil
        meters[id] = nil
        pieceProgress[id] = nil
        if refreshTargetID == id { refreshTargetID = nil }
        didChange(forceActivity: true)
    }

    // MARK: - Finished files off the list, and back

    struct TakenRow {
        let index: Int
        let item: DownloadItem
    }

    func takeRows(_ ids: Set<UUID>) -> [TakenRow] {
        let taken = items.enumerated().filter { ids.contains($0.element.id) && $0.element.state == .completed }
            .map { TakenRow(index: $0.offset, item: $0.element) }
        guard !taken.isEmpty else { return [] }
        let gone = Set(taken.map(\.item.id))
        items.removeAll { gone.contains($0.id) }
        didChange(forceActivity: false)
        return taken
    }

    /// Everything finished. Not the private files: the list is the only way to them.
    func takeFinished() -> [TakenRow] {
        takeRows(Set(items.filter { $0.state == .completed && $0.isPrivate != true }.map(\.id)))
    }

    func putBack(_ rows: [TakenRow]) {
        for row in rows.sorted(by: { $0.index < $1.index }) where index(of: row.item.id) == nil {
            items.insert(row.item, at: min(row.index, items.count))
        }
        didChange(forceActivity: false)
    }

    /// Up to 2.1, "Clear completed" also took private files off the list, and nothing showed them again.
    func recoverPrivateFiles() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        let known = Set(items.filter { $0.isPrivate == true }.compactMap(\.localFileName))
        let files = (try? FileManager.default.contentsOfDirectory(at: DownloadPaths.privateFolder, includingPropertiesForKeys: Array(keys),
                                                                  options: [.skipsHiddenFiles])) ?? []
        for url in files where !known.contains(url.lastPathComponent) {
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isDirectory != true else { continue }
            var item = DownloadItem(id: UUID(), url: url, fileName: url.lastPathComponent, hasCustomName: true, state: .completed)
            item.localFileName = url.lastPathComponent
            item.isPrivate = true
            item.totalBytes = Int64(values?.fileSize ?? 0)
            item.bytesWritten = item.totalBytes
            item.completedAt = values?.contentModificationDate
            items.append(item)
        }
    }

    var hasActive: Bool { items.contains { $0.state.isActive } }
    var hasPausedOrFailed: Bool { items.contains { $0.state == .paused || $0.state == .failed } }

    /// Per-piece completion (0...1) in file order, for the segmented bar.
    func pieceFractions(for item: DownloadItem) -> [Double] {
        guard let pieces = item.pieces, !pieces.isEmpty else { return [] }
        let live = pieceProgress[item.id] ?? [:]
        let ordered = pieces.sorted { $0.start < $1.start }
        func filled(_ piece: DownloadPiece) -> Int64 {
            piece.done ? piece.length : min(live[piece.index] ?? 0, piece.length)
        }
        guard ordered.count > 64 else {
            return ordered.map { Double(filled($0)) / Double(max(1, $0.length)) }
        }
        // Hundreds of small pieces: show 64 even slices of the file.
        let total = max(1, (ordered.last?.end ?? 0) + 1)
        var have = [Int64](repeating: 0, count: 64)
        var size = [Int64](repeating: 0, count: 64)
        for piece in ordered {
            let bucket = min(63, Int(piece.start * 64 / total))
            have[bucket] += filled(piece)
            size[bucket] += piece.length
        }
        return (0..<64).map { size[$0] > 0 ? Double(have[$0]) / Double(size[$0]) : 0 }
    }

    /// Connections currently receiving data for this item.
    func activeConnections(for id: UUID) -> Int {
        let extra = fastTasks[id]?.count ?? 0
        let limit = items.first(where: { $0.id == id })?.connectionLimit ?? AppSettings.connectionsPerServer
        return min(max(0, (pieceProgress[id]?.count ?? 0) - extra), limit, AppSettings.connectionsPerServer) + extra
    }

    // MARK: - Refreshing an expired link

    /// Swaps in a fresh link for the same file and continues from the pieces already on disk.
    func refreshLink(_ id: UUID, with url: URL, headers: [String: String]? = nil) async -> RefreshOutcome {
        guard let item = items.first(where: { $0.id == id }) else {
            return .failed(tr("الملف غير موجود في القائمة", "This file is no longer in the list"))
        }
        guard !MediaPolicy.isBlocked(url) else { return .failed(MediaPolicy.blockedMessage) }

        if item.isStream {
            return await refreshStream(id, with: url, headers: headers ?? item.requestHeaders ?? [:])
        }

        var candidate = item
        candidate.url = url
        candidate.validator = nil
        // Old cookies only make sense for the same site.
        if let headers {
            candidate.requestHeaders = headers.isEmpty ? nil : headers
        } else if url.host != item.url.host {
            candidate.requestHeaders = nil
        }

        guard let probe = await RangeProbe.run(makeRequest(for: candidate)) else {
            return .failed(tr("تعذّر الوصول إلى الرابط الجديد", "Couldn't reach the new link"))
        }
        guard (200..<300).contains(probe.statusCode) else {
            return .failed(Self.httpMessage(probe.statusCode))
        }
        if item.pieces != nil {
            guard probe.acceptsRanges else {
                return .failed(tr("الرابط الجديد لا يدعم الاستكمال", "The new link doesn't support resuming"))
            }
            guard probe.totalBytes == item.totalBytes else {
                return .sizeMismatch(expected: item.totalBytes, found: probe.totalBytes)
            }
        }
        // The same size isn't proof: compare what is already here with what the new link serves.
        var tags: Set<String> = []
        if !item.finishedPieces.isEmpty {
            switch await SameFile.check(makeRequest(for: candidate), id: id, pieces: item.finishedPieces, total: item.totalBytes) {
            case .same(let found): tags = found
            case .different: return .differentFile
            case .noRanges: return .failed(tr("الرابط الجديد لا يدعم الاستكمال", "The new link doesn't support resuming"))
            case .unreachable:
                return .failed(tr("ما قدرنا نقارن الرابط الجديد بالأجزاء المحفوظة — جرّب مرة ثانية",
                                  "Couldn't compare the new link with the saved parts — try again"))
            }
        }
        guard let current = items.first(where: { $0.id == id }), current.state != .completed else {
            return .failed(tr("الملف غير موجود في القائمة", "This file is no longer in the list"))
        }
        adoptLink(id, url: url, headers: candidate.requestHeaders, pageURL: nil, probe: probe, tags: tags)
        return .refreshed
    }

    /// A fresh link for a video stream: the engine re-reads it, matches the same quality and
    /// length, and continues with the segments that are still missing.
    private func refreshStream(_ id: UUID, with url: URL, headers: [String: String]) async -> RefreshOutcome {
        guard index(of: id) != nil else { return .failed(tr("الملف غير موجود في القائمة", "This file is no longer in the list")) }
        if !StreamEngine.shared.owns(id: id) {
            // Started before 1.3.1 on the old engine: it can't continue, so move it to the new one.
            HLSDownloader.shared.cancel(id: id)
            DASHDownloader.shared.cancel(id: id)
            guard let index = index(of: id) else { return .failed("") }
            items[index].url = url
            items[index].requestHeaders = headers.isEmpty ? nil : headers
            items[index].stream?.mediaURL = nil
            items[index].stream?.audioURL = nil
            items[index].linkExpired = nil
            items[index].errorMessage = nil
            items[index].state = .waiting
            startStream(id)
            didChange(forceActivity: true)
            return .refreshed
        }
        let outcome = await StreamEngine.shared.refresh(id: id, manifest: url, headers: headers)
        if case .refreshed = outcome, let index = index(of: id) {
            items[index].url = url
            items[index].requestHeaders = headers.isEmpty ? nil : headers
            items[index].linkExpired = nil
            items[index].errorMessage = nil
            items[index].retryCount = 0
            markBatchStartIfIdle()
            items[index].state = .downloading
            if refreshTargetID == id { refreshTargetID = nil }
            ensureTicker()
            didChange(forceActivity: true)
            ContinuedProcessingController.shared.beginIfNeeded()
        }
        return outcome
    }

    /// The user wants to catch a fresh link in the browser: the next link with the same
    /// size and the same bytes is attached to this download automatically.
    func beginBrowserRefresh(_ id: UUID) {
        refreshTargetID = id
    }

    // MARK: - App lifecycle

    func appDidBecomeActive() {
        #if DEBUG
        if DemoDirector.isActive {
            recomputeSnapshot()
            LiveActivityController.shared.sync(snapshot, force: true)
            return
        }
        #endif
        DiagnosticsLog.add("app active: active=\(items.filter { $0.state.isActive }.count) reconciled=\(didReconcile)")
        drainInbox()
        HLSDownloader.shared.appDidBecomeActive()
        StreamEngine.shared.appDidBecomeActive()
        // Time spent suspended isn't silence: start every clock again.
        SpeedLimiter.shared.appIsBack()
        let now = Self.uptime
        for id in pieceTasks.keys { beat[id] = now }
        for id in piecePulse.keys { for index in piecePulse[id]!.keys { piecePulse[id]![index]!.at = now } }
        requeueHeldBack()
        if didReconcile { restartOrphans() }
        // Foreground is the only moment a Live Activity / continued task can be started.
        recomputeSnapshot()
        LiveActivityController.shared.sync(snapshot, force: true)
        if hasActive { ContinuedProcessingController.shared.beginIfNeeded() }
    }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The network returned (or moved between Wi-Fi and cellular): nobody should sit out a back-off.
    private func networkCameBack() {
        pace.removeAll()
        governor.newConditions()
        guard didReconcile else { return }
        StreamEngine.shared.startWaitingSegments()
        requeueHeldBack()
    }

    func appDidEnterBackground() {
        #if DEBUG
        if DemoDirector.isActive { return }
        #endif
        DiagnosticsLog.add("app background: active=\(items.filter { $0.state.isActive }.count) merging=\(mergeProgress.count)")
        if !ContinuedProcessingController.shared.isRunning { SpeedLimiter.shared.appIsLeaving() }
        saveNow()
        recomputeSnapshot()
        LiveActivityController.shared.sync(snapshot, force: true)
        // Let the extra copies that are nearly done finish; the background queue holds every
        // missing part anyway.
        if !usedFast.isEmpty || AppSettings.turboEnabled {
            let grace = BackgroundTaskBox()
            grace.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.fastLane") { grace.end() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { grace.end() }
        }
    }

    // MARK: - Background session plumbing

    nonisolated static var laneIdentifiers: [String] {
        [sessionIdentifier, sessionIdentifier + ".l2", sessionIdentifier + ".l1"]
    }

    func setBackgroundCompletionHandler(_ handler: @escaping () -> Void, identifier: String) {
        backgroundCompletionHandlers[identifier] = handler
        if finishedEventsWithoutHandler.remove(identifier) != nil {
            backgroundEventsFinished(identifier: identifier)
        }
    }

    func backgroundEventsFinished(identifier: String? = nil) {
        let identifier = identifier ?? Self.sessionIdentifier
        // Merging pieces may still be running — hand control back only when it's done.
        guard merging.isEmpty, verifying.isEmpty else {
            waitingForMerges.insert(identifier)
            return
        }
        saveNow()
        recomputeSnapshot()
        guard let handler = backgroundCompletionHandlers.removeValue(forKey: identifier) else {
            finishedEventsWithoutHandler.insert(identifier)
            LiveActivityController.shared.sync(snapshot, force: true)
            return
        }
        let current = snapshot
        Task { @MainActor in
            await LiveActivityController.shared.syncAndWait(current)
            handler()
        }
    }

    // MARK: - Delegate callbacks (main actor)

    func handleProgress(tag: TaskTag, taskIdentifier: Int, written: Int64, expected: Int64) {
        if let piece = tag.piece {
            handlePieceProgress(id: tag.id, pieceIndex: piece, taskIdentifier: taskIdentifier,
                                written: written, expected: expected)
            return
        }
        let id = tag.id
        guard let index = index(of: id), isCurrent(id, taskIdentifier) else { return }
        guard items[index].state.isActive else { return }
        // The body of an error page: `handleServerError` deals with it.
        if let status = (tasks[id]?.response as? HTTPURLResponse)?.statusCode, status >= 400 { return }
        if upgradeToPiecesIfPossible(id, index: index, written: written, expected: expected) { return }
        items[index].state = .downloading
        items[index].bytesWritten = max(0, written)
        if items[index].retryCount > 0, written > (bestBytes[id] ?? 0) {
            items[index].retryCount = 0 // moving forward again
        }
        bestBytes[id] = max(bestBytes[id] ?? 0, written)
        if expected > 0 { items[index].totalBytes = expected }
        items[index].errorMessage = nil
        if items[index].note != nil { items[index].note = nil }
        measure(id, bytes: items[index].bytesWritten)
        recomputeSnapshot()
        ensureTicker()
    }

    func handleCompletion(tag: TaskTag, taskIdentifier: Int, info: CompletionInfo) {
        if let piece = tag.piece {
            handlePieceCompletion(id: tag.id, pieceIndex: piece, taskIdentifier: taskIdentifier, info: info)
            return
        }
        let id = tag.id
        // Removed, or switched to pieces: its partial data has no use.
        if removing.remove(id) != nil { return }
        if let data = info.resumeData { DownloadStore.saveResumeData(data, for: id) }

        guard let index = index(of: id) else { return }

        // A stale task (e.g. an old one cancelled during relaunch) — keep its resume data only.
        if let current = tasks[id], current.laneKey != taskIdentifier { return }
        tasks[id] = nil
        speeds[id] = nil
        meters[id] = nil

        if yielding.remove(id) != nil {
            // Set aside for its turn in the queue; it stays waiting.
            didChange(forceActivity: false)
            return
        }
        if pausing.remove(id) != nil {
            items[index].state = .paused
            didChange(forceActivity: true)
            return
        }

        // Success was already handled in finalizeStagedFile / handleServerError.
        if info.succeeded {
            if items[index].state.isActive {
                scheduleRetry(id, message: tr("إعادة المحاولة…", "Retrying…"))
            }
            didChange(forceActivity: false)
            return
        }

        guard items[index].state.isActive else {
            didChange(forceActivity: false)
            return
        }

        DiagnosticsLog.add("single \(id.uuidString.prefix(8)) ended: code=\(info.code?.rawValue ?? 0) cancelled=\(info.isCancelled) resume=\(info.resumeData != nil || DownloadStore.hasResumeData(for: id)) at=\(items[index].bytesWritten)")
        if info.isCancelled {
            // Cancelled by the system (e.g. the app was force-quit). Pick up where we stopped.
            startTask(for: id)
        } else if !info.isPermanent && items[index].retryCount < (info.isTransient ? 40 : 12) {
            scheduleRetry(id, message: (info.message ?? tr("خطأ في الشبكة", "Network error")) + tr(" — إعادة المحاولة…", " — retrying…"))
        } else {
            items[index].state = .failed
            items[index].errorMessage = info.message ?? tr("تعذّر النقل", "Transfer failed")
            notifyIfBatchFinished()
        }
        didChange(forceActivity: true)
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
        var folder = DownloadPaths.documents
        var subfolder: String?
        if AppSettings.autoSortEnabled, let category = FileCategory.folderName(for: name) {
            subfolder = category
            folder = folder.appendingPathComponent(category, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var destination = FileNamer.uniqueURL(in: folder, for: name)
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? destination.setResourceValues(values)

            let size: Int? = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            items[index].state = .completed
            items[index].fileName = destination.lastPathComponent
            items[index].localFileName = subfolder.map { "\($0)/\(destination.lastPathComponent)" } ?? destination.lastPathComponent
            items[index].completedAt = Date()
            items[index].errorMessage = nil
            items[index].note = nil
            items[index].linkExpired = nil
            // The site's cookies and sign-in were for the transfer: nothing needs them any more.
            items[index].requestHeaders = nil
            items[index].fractionOverride = nil
            if let size {
                items[index].bytesWritten = Int64(size)
                items[index].totalBytes = Int64(size)
            } else if items[index].totalBytes > 0 {
                items[index].bytesWritten = items[index].totalBytes
            }
            // Written down first: closing the app now must not make it look unfinished.
            saveNow()
            DownloadStore.deleteResumeData(for: id)
            DownloadPaths.deletePieces(for: id)
            if usefulBytes > 0 {
                DiagnosticsLog.add("turbo so far: \(usefulBytes >> 20) MB new, \(wastedBytes >> 20) MB twice")
            }
            NotificationService.shared.notifyFinished(fileName: destination.lastPathComponent)
            noteSuccess(items[index])
        } catch {
            items[index].state = .failed
            items[index].errorMessage = tr("تعذّر نقل الملف إلى مجلد Tanzeel", "Couldn't move the file into the Tanzeel folder")
        }
        speeds[id] = nil
        meters[id] = nil
        tasks[id] = nil
        pieceProgress[id] = nil
        didChange(forceActivity: true)
        notifyIfBatchFinished()
    }

    func handleServerError(id: UUID, taskIdentifier: Int, statusCode: Int, retryAfter: TimeInterval?) {
        guard let index = index(of: id), isCurrent(id, taskIdentifier) else { return }
        tasks[id] = nil
        // A server that is busy for a moment isn't the end: ask again, when it said to.
        let passing = retryAfter != nil || [408, 425, 429].contains(statusCode) || (500...599).contains(statusCode)
        if passing, items[index].state.isActive, items[index].retryCount < 12 {
            DiagnosticsLog.add("single \(id.uuidString.prefix(8)): HTTP \(statusCode), wait=\(retryAfter.map { Int($0) } ?? 0) try \(items[index].retryCount + 1)")
            speeds[id] = nil
            meters[id] = nil
            if let retryAfter, ServerWait.note(items[index].url, seconds: retryAfter) != .known { holdRequests(to: items[index].url) }
            scheduleRetry(id, message: Self.httpMessage(statusCode) + tr(" — إعادة المحاولة…", " — retrying…"))
            didChange(forceActivity: true)
            return
        }
        DownloadStore.deleteResumeData(for: id)
        items[index].state = .failed
        items[index].errorMessage = Self.httpMessage(statusCode)
        if Self.isExpiredStatus(statusCode) { items[index].linkExpired = true }
        speeds[id] = nil
        meters[id] = nil
        didChange(forceActivity: true)
        notifyIfBatchFinished()
    }

    func handleLocalFailure(id: UUID, taskIdentifier: Int, message: String) {
        guard index(of: id) != nil, isCurrent(id, taskIdentifier) else { return }
        tasks[id] = nil
        fail(id, message: message)
        didChange(forceActivity: true)
    }

    // MARK: - Pieces: progress & arrival

    private func handlePieceProgress(id: UUID, pieceIndex: Int, taskIdentifier: Int, written: Int64, expected: Int64) {
        if Self.isFast(taskIdentifier) {
            guard let task = fastTasks[id]?[pieceIndex], task.laneKey == taskIdentifier, let index = index(of: id),
                  let piece = items[index].pieces?.first(where: { $0.index == pieceIndex }), !piece.done else { return }
            guard (task.response as? HTTPURLResponse)?.statusCode == 206, expected <= 0 || expected == piece.length else {
                // An error page (`handlePieceHTTPError` reads what the server wants), or the whole file.
                if let status = (task.response as? HTTPURLResponse)?.statusCode, status >= 400 { return }
                task.cancel()
                fastTasks[id]?[pieceIndex] = nil
                extraRefused(id)
                return
            }
            pieceProgress[id, default: [:]][pieceIndex] = min(piece.length, max(written, pieceProgress[id]?[pieceIndex] ?? 0))
            recomputePieceBytes(at: index)
            if items[index].state.isActive { items[index].state = .downloading }
            measure(id, bytes: items[index].bytesWritten)
            return
        }
        guard let index = index(of: id),
              let task = pieceTasks[id]?[pieceIndex], task.laneKey == taskIdentifier,
              items[index].state.isActive,
              let piece = items[index].pieces?.first(where: { $0.index == pieceIndex }) else { return }

        // The body of an error page: `handlePieceHTTPError` deals with it when it's complete.
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status >= 400 { return }

        // The server is sending something other than this piece — stop it right away
        // instead of finding out after downloading the wrong bytes.
        if expected > 0 && expected != piece.length {
            task.cancel()
            pieceTasks[id]?[pieceIndex] = nil
            pieceProgress[id]?[pieceIndex] = nil
            let status = (task.response as? HTTPURLResponse)?.statusCode
            if resumedTasks.remove(taskIdentifier) != nil || status == 206 {
                unreliableResume.insert(id)
                startPieces(id)
            } else {
                pieceGotWrongAnswer(id, pieceIndex: pieceIndex, status: status)
            }
            return
        }

        // Two copies of one piece: whichever is behind makes room right away.
        if let twin = fastTasks[id]?[pieceIndex], piecePulse[id]?[pieceIndex] == nil {
            if twin.countOfBytesReceived <= written {
                wastedBytes += twin.countOfBytesReceived
                fastTasks[id]?[pieceIndex] = nil
                twin.cancel()
            } else if !resumedTasks.contains(taskIdentifier), movedBack[id, default: []].insert(pieceIndex).inserted {
                // It stays queued (the app may be closed any moment), but at the back.
                wastedBytes += written
                pieceTasks[id]?[pieceIndex] = nil
                task.cancel()
                startPieces(id)
                return
            }
        }

        var live = pieceProgress[id] ?? [:]
        live[pieceIndex] = fastTasks[id]?[pieceIndex] == nil
            ? min(max(0, written), piece.length) : min(piece.length, max(written, live[pieceIndex] ?? 0))
        pieceProgress[id] = live
        piecePulse[id, default: [:]][pieceIndex] = (written, Self.uptime)
        silentRounds[id] = nil
        recomputePieceBytes(at: index)
        items[index].state = .downloading
        items[index].errorMessage = nil
        if items[index].note != nil, !merging.contains(id) { items[index].note = nil }
        measure(id, bytes: items[index].bytesWritten)
        recomputeSnapshot()
        ensureTicker()
    }

    /// `wasParked`: judged again after the comparison it waited for.
    func handlePieceArrival(id: UUID, index pieceIndex: Int, taskIdentifier: Int, arrival: PieceArrival, wasParked: Bool = false) {
        let incoming = arrival.incoming
        let fm = FileManager.default
        let tracked = Self.isFast(taskIdentifier) ? fastTasks[id]?[pieceIndex] : pieceTasks[id]?[pieceIndex]
        if restarted.contains(id), !wasParked, tracked?.laneKey != taskIdentifier {
            try? fm.removeItem(at: incoming) // an answer to a request from before starting over
            return
        }
        if let index = index(of: id), items[index].finishedPieces.isEmpty, let tag = arrival.tag, arrival.statusCode == 206,
           arrival.contentRange?.total == items[index].totalBytes, !items[index].knownTags.isEmpty, !items[index].knownTags.contains(tag) {
            // Nothing is here yet, so nothing can be mixed: the first piece names the version.
            items[index].validator = tag
            items[index].trustedTags = nil
        }
        if Self.isFast(taskIdentifier) {
            // An extra copy never decides anything about the transfer: good bytes or nothing.
            if fastTasks[id]?[pieceIndex]?.laneKey == taskIdentifier { fastTasks[id]?[pieceIndex] = nil }
            guard let index = index(of: id), !merging.contains(id),
                  let piece = items[index].pieces?.first(where: { $0.index == pieceIndex }), !piece.done else {
                wastedBytes += max(0, arrival.fileSize)
                try? fm.removeItem(at: incoming)
                return
            }
            let verdict = items[index].judge(arrival, for: piece)
            if verdict == .otherVersion {
                park(id, piece: pieceIndex, task: taskIdentifier, arrival: arrival)
                return
            }
            guard verdict == .good, arrival.contentRange?.start == piece.start else {
                try? fm.removeItem(at: incoming)
                if arrival.statusCode != 206 { extraRefused(id) }
                return
            }
            manners[id, default: FastLaneManners()].accepted()
            if let twin = pieceTasks[id]?[pieceIndex] {
                wastedBytes += twin.countOfBytesReceived
                pieceTasks[id]?[pieceIndex] = nil
                resumedTasks.remove(twin.laneKey)
                twin.cancel()
            }
            try? fm.removeItem(at: DownloadPaths.pieceResumeURL(for: id, index: pieceIndex))
        }
        guard let index = index(of: id),
              var pieces = items[index].pieces,
              let position = pieces.firstIndex(where: { $0.index == pieceIndex }) else {
            try? fm.removeItem(at: incoming)
            return
        }
        let wasResumed = resumedTasks.remove(taskIdentifier) != nil
        if pieceTasks[id]?[pieceIndex]?.laneKey == taskIdentifier {
            pieceTasks[id]?[pieceIndex] = nil
        }
        let piece = pieces[position]
        guard !piece.done else {
            wastedBytes += max(0, arrival.fileSize)
            try? fm.removeItem(at: incoming)
            return
        }

        // The server ignored the range and sent the whole file — fine if it's all there.
        if arrival.statusCode == 200 {
            let total = items[index].totalBytes
            if total > 0, arrival.fileSize == total {
                cancelPieceTasks(id, keepResumeData: false)
                let staged = DownloadPaths.stagedURL(for: id)
                try? fm.removeItem(at: staged)
                if (try? fm.moveItem(at: incoming, to: staged)) != nil {
                    PieceArrival.removeStamp(staged)
                    items[index].pieces = nil
                    DownloadPaths.deletePieces(for: id)
                    finalizeStagedFile(id: id, suggestedName: nil, mimeType: nil)
                    return
                }
            }
            try? fm.removeItem(at: incoming)
            // The server answered a range request with the whole file or an error page.
            pieceGotWrongAnswer(id, pieceIndex: pieceIndex, status: 200)
            return
        }

        let verdict = items[index].judge(arrival, for: piece)
        if verdict == .good {
            pace[id]?.arrived("\(taskIdentifier)", bytes: piece.length, now: Self.uptime)
            let destination = DownloadPaths.pieceURL(for: id, index: pieceIndex)
            try? fm.removeItem(at: destination)
            do {
                try fm.moveItem(at: incoming, to: destination)
                PieceArrival.removeStamp(destination)
                remember(arrival, at: index)
                pieces[position].done = true
                items[index].pieces = pieces
                items[index].retryCount = 0
                rangeTrouble[id] = nil
                linkStrikes[id] = nil
                silentRounds[id] = nil
                beat[id] = Self.uptime
                piecePulse[id]?[pieceIndex] = nil
                pieceFailures[id]?[pieceIndex] = nil
                pieceProgress[id]?[pieceIndex] = nil
                if let twin = fastTasks[id]?.removeValue(forKey: pieceIndex) {
                    wastedBytes += twin.countOfBytesReceived
                    twin.cancel()
                }
                recomputePieceBytes(at: index)
                scheduleSave()
                mergeIfComplete(id)
                fastLaneMoved()
            } catch {
                try? fm.removeItem(at: incoming)
                fail(id, message: tr("تعذّر حفظ جزء من الملف — تحقق من المساحة المتاحة", "Couldn't save part of the file — check available storage"))
            }
        } else if verdict == .otherVersion {
            park(id, piece: pieceIndex, task: taskIdentifier, arrival: arrival)
        } else {
            // Wrong bytes: throw them away and fetch this piece again, cleanly.
            try? fm.removeItem(at: incoming)
            pieceProgress[id]?[pieceIndex] = nil
            if wasResumed || arrival.contentRange != nil {
                unreliableResume.insert(id) // a ranged reply with wrong bytes: refetch this piece cleanly
            } else {
                pieceGotWrongAnswer(id, pieceIndex: pieceIndex, status: arrival.statusCode)
                return
            }
            items[index].retryCount += 1
            if items[index].retryCount > 10 {
                fail(id, message: tr("الخادم يرسل بيانات غير مكتملة", "The server keeps sending incomplete data"))
            } else if items[index].state.isActive {
                startPieces(id)
            }
        }
        didChange(forceActivity: false)
    }

    /// Bytes that may be from another version aren't used, nor thrown away, until we know.
    private func park(_ id: UUID, piece pieceIndex: Int, task: Int, arrival: PieceArrival) {
        guard let index = index(of: id), items[index].state.isActive, !merging.contains(id),
              arrival.contentRange?.total == items[index].totalBytes else {
            // Another size: there is nothing to wait for.
            try? FileManager.default.removeItem(at: arrival.incoming)
            pieceProgress[id]?[pieceIndex] = nil
            checkVersion(id, piece: pieceIndex, status: arrival.statusCode, tag: arrival.tag)
            return
        }
        parked[id, default: []].append((pieceIndex, task, arrival))
        checkVersion(id, piece: pieceIndex, status: arrival.statusCode, tag: arrival.tag)
        // No comparison can run now (the server asked for a break): the piece is asked for again.
        if !verifying.contains(id) { settleParked(id, use: false) }
    }

    private func settleParked(_ id: UUID, use: Bool) {
        for (pieceIndex, task, arrival) in parked.removeValue(forKey: id) ?? [] {
            if use {
                handlePieceArrival(id: id, index: pieceIndex, taskIdentifier: task, arrival: arrival, wasParked: true)
            } else {
                try? FileManager.default.removeItem(at: arrival.incoming)
                pieceProgress[id]?[pieceIndex] = nil
            }
        }
    }

    /// What a good piece tells about the version it came from.
    private func remember(_ arrival: PieceArrival, at index: Int) {
        guard let tag = arrival.tag, items[index].tagsUnreliable != true else {
            items[index].unproven = true
            return
        }
        guard items[index].knownTags.isEmpty else { return }
        items[index].trustedTags = [tag]
        if !items[index].finishedPieces.isEmpty { items[index].unproven = true }
    }

    /// The server turned an extra connection away.
    private func extraRefused(_ id: UUID) {
        if isLimited(id) { limitedRefused(id); return }
        manners[id, default: FastLaneManners()].refused()
        extraRefused()
    }

    func extraRefused() { governor.refused(now: Self.uptime) }

    /// The server named a time. Until then nothing more goes to it, from anywhere in the app.
    private func serverAskedToWait(_ id: UUID, seconds: TimeInterval, status: Int) {
        guard let index = index(of: id) else { return }
        let kind = ServerWait.note(items[index].url, seconds: seconds)
        guard kind != .known else {
            if !steppingDown.contains(id) { startPieces(id) } // queued again, for after the wait
            return
        }
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): HTTP \(status), the server asks for \(Int(seconds)) s")
        governor.refused(now: Self.uptime)
        items[index].retryCount += 1
        guard items[index].retryCount <= 40 else {
            fail(id, message: Self.httpMessage(status))
            return
        }
        climbs[id, default: GentleClimb()].close()
        // Waited as asked and still too much: fewer connections from now on.
        if kind == .again, canStepDown(index) { stepDownPieces(id, reason: status) }
        holdRequests(to: items[index].url)
    }

    /// Takes back every request to this server that hasn't begun; they're queued again for when
    /// its wait is over. What is already arriving goes on.
    func holdRequests(to url: URL) {
        for item in items where item.state.isActive && !item.isQueued && !item.isStream && ServerWait.sameServer(item.url, url) {
            for (pieceIndex, task) in fastTasks[item.id] ?? [:] where task.countOfBytesReceived == 0 {
                fastTasks[item.id]?[pieceIndex] = nil
                task.cancel()
            }
            guard item.pieces != nil, !steppingDown.contains(item.id) else { continue }
            replacePieces(item.id, Set((pieceTasks[item.id] ?? [:]).filter { $0.value.countOfBytesReceived == 0 }.keys))
        }
        StreamEngine.shared.holdRequests(to: url)
    }

    func handlePieceHTTPError(id: UUID, index pieceIndex: Int, taskIdentifier: Int, statusCode: Int, retryAfter: TimeInterval?) {
        if Self.isFast(taskIdentifier) {
            if fastTasks[id]?[pieceIndex]?.laneKey == taskIdentifier { fastTasks[id]?[pieceIndex] = nil }
            pieceProgress[id]?[pieceIndex] = nil
            if let retryAfter, index(of: id) != nil {
                serverAskedToWait(id, seconds: retryAfter, status: statusCode)
            } else {
                extraRefused(id)
            }
            return
        }
        resumedTasks.remove(taskIdentifier)
        guard let index = index(of: id) else { return }
        // Late answers to requests from before a change of lanes, or to a connection that has been
        // replaced since, say nothing about the requests that are out now.
        let current = pieceTasks[id]?[pieceIndex]?.laneKey
        if steppingDown.contains(id) || current.map({ $0 != taskIdentifier }) ?? false
            || taskIdentifier / 100_000_000 != lane(at: index) { return }
        pieceTasks[id]?[pieceIndex] = nil
        pieceProgress[id]?[pieceIndex] = nil
        guard items[index].state.isActive else { return }
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): HTTP \(statusCode) on piece \(pieceIndex) lane=\(lane(at: index)) done=\(items[index].pieces?.filter(\.done).count ?? 0)")

        // Many servers answer extra parallel connections with 403 / 429 / 503: use fewer
        // connections before concluding anything. Finished pieces are always kept.
        // One such answer alone is an accident: only that piece is asked for again.
        let pushback = [401, 403, 404, 410, 420, 421, 429, 451, 509].contains(statusCode) || (500...599).contains(statusCode)
        beat[id] = Self.uptime
        piecePulse[id]?[pieceIndex] = nil
        if let retryAfter {
            serverAskedToWait(id, seconds: retryAfter, status: statusCode)
            didChange(forceActivity: true)
            return
        }
        if pushback, isLimited(id), !(fastTasks[id]?.isEmpty ?? true) {
            // One of the extra connections took this one's place: that one was too many.
            limitedRefused(id)
            schedulePieceRetry(id, piece: pieceIndex, message: TransferHealth.reconnecting)
            didChange(forceActivity: false)
            return
        }
        if pushback, Self.uptime < settling[id] ?? 0 {
            schedulePieceRetry(id, piece: pieceIndex, message: TransferHealth.reconnecting, atLeast: Self.settleTime)
            didChange(forceActivity: false)
            return
        }
        if pushback, lane(at: index) != 1 {
            let now = Self.uptime
            let recent = (refusals[id] ?? []).filter { now - $0 < TransferHealth.refusalWindow } + [now]
            refusals[id] = recent
            if recent.count >= TransferHealth.refusalsBeforeSlowingDown {
                refusals[id] = nil
                stepDownPieces(id, reason: statusCode)
            } else {
                if isLimited(id) { holdQueue(id, for: 2) }
                schedulePieceRetry(id, piece: pieceIndex, message: TransferHealth.reconnecting)
            }
            didChange(forceActivity: true)
            return
        }

        switch statusCode {
        case 401, 403, 404, 410:
            // Every request asks the original link again, so a new address is picked up by itself.
            let strikes = (linkStrikes[id] ?? 0) + 1
            linkStrikes[id] = strikes
            if strikes >= 4 {
                linkStrikes[id] = nil
                expire(id, statusCode: statusCode)
            } else {
                // Everything that waits in line would get the same answer within a second, and
                // that would look like four strikes: one question at a time.
                let pause: TimeInterval = [3, 8, 20][strikes - 1]
                holdQueue(id, for: pause)
                schedulePieceRetry(id, piece: pieceIndex, message: TransferHealth.reconnecting, atLeast: pause)
            }
        case 416:
            if items[index].pieces?.contains(where: \.done) == true {
                // Usually a stale resume offset or a CDN node that disagrees: ask again cleanly.
                // Finished pieces stay; only a link refresh can tell if the file really changed.
                pieceGotWrongAnswer(id, pieceIndex: pieceIndex, status: 416)
            } else {
                restartFromScratch(id)
            }
        case 408, 425, 429, 500...599:
            schedulePieceRetry(id, piece: pieceIndex, message: Self.httpMessage(statusCode), limit: 30)
        default:
            fail(id, message: Self.httpMessage(statusCode))
        }
        didChange(forceActivity: true)
    }

    private func handlePieceCompletion(id: UUID, pieceIndex: Int, taskIdentifier: Int, info: CompletionInfo) {
        if Self.isFast(taskIdentifier) {
            guard fastTasks[id]?[pieceIndex]?.laneKey == taskIdentifier else { return }
            fastTasks[id]?[pieceIndex] = nil
            if piecePulse[id]?[pieceIndex] == nil { pieceProgress[id]?[pieceIndex] = nil }
            if info.looksLikeServerRefusal { extraRefused(id) }
            if let index = index(of: id) { recomputePieceBytes(at: index) }
            return
        }
        let isCurrentTask = pieceTasks[id]?[pieceIndex]?.laneKey == taskIdentifier
        let wasResumed = resumedTasks.remove(taskIdentifier) != nil
        guard let index = index(of: id) else { return }
        let resumeURL = DownloadPaths.pieceResumeURL(for: id, index: pieceIndex)

        guard isCurrentTask else {
            // Cancelled by us (pause/expiry) — keep the resume data while the piece is idle.
            if let data = info.resumeData, pieceTasks[id]?[pieceIndex] == nil {
                try? data.write(to: resumeURL, options: [.atomic])
            }
            return
        }
        pieceTasks[id]?[pieceIndex] = nil
        piecePulse[id]?[pieceIndex] = nil
        beat[id] = Self.uptime

        if info.succeeded {
            // Finished without delivering a file (very rare): fetch the piece again.
            if items[index].state.isActive,
               items[index].pieces?.first(where: { $0.index == pieceIndex })?.done == false {
                schedulePieceRetry(id, piece: pieceIndex, message: tr("إعادة المحاولة…", "Retrying…"), limit: 12)
            }
            return
        }

        if let data = info.resumeData {
            try? data.write(to: resumeURL, options: [.atomic])
        } else {
            pieceProgress[id]?[pieceIndex] = nil
        }
        if wasResumed && info.resumeData == nil {
            unreliableResume.insert(id)
            if items[index].state.isActive, !info.isCancelled {
                startPieces(id) // next attempt is a clean ranged request
                return
            }
        }
        guard items[index].state.isActive else { return }

        if info.looksLikeServerRefusal, isLimited(id), !(fastTasks[id]?.isEmpty ?? true) {
            limitedRefused(id)
        } else if info.looksLikeServerRefusal {
            // Several connections turned away before a single byte = the server limits parallel
            // connections. (A weak network — timeouts, "offline", drops mid-transfer — never counts.)
            let now = ProcessInfo.processInfo.systemUptime
            var failures = (recentPieceFailures[id] ?? []).filter { now - $0 < 20 }
            failures.append(now)
            recentPieceFailures[id] = failures
            if failures.count >= 4, lane(at: index) != 1 {
                recentPieceFailures[id] = []
                stepDownPieces(id, reason: 0)
                recomputePieceBytes(at: index)
                didChange(forceActivity: true)
                return
            }
        }
        if info.isCancelled {
            startPieces(id) // cancelled by the system (force-quit) — pick up where we stopped
        } else if info.isTransient {
            schedulePieceRetry(id, piece: pieceIndex,
                               message: (info.message ?? tr("خطأ في الشبكة", "Network error")) + tr(" — إعادة الاتصال…", " — reconnecting…"))
        } else if info.looksLikeServerRefusal {
            schedulePieceRetry(id, piece: pieceIndex, message: tr("إعادة المحاولة…", "Retrying…"), limit: 30)
        } else if !info.isPermanent {
            schedulePieceRetry(id, piece: pieceIndex, message: info.message ?? TransferHealth.reconnecting, limit: 20)
        } else {
            fail(id, message: info.message ?? tr("تعذّر النقل", "Transfer failed"))
        }
        recomputePieceBytes(at: index)
        didChange(forceActivity: true)
    }

    // MARK: - Streams

    private func handleStreamProgress(id: UUID, fraction: Double, received: Int64? = nil) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        items[index].state = .downloading
        items[index].fractionOverride = fraction
        items[index].errorMessage = nil
        if let estimate = items[index].stream?.estimatedBytes, estimate > 0 {
            items[index].bytesWritten = Int64(Double(estimate) * fraction)
        }
        if let received {
            measure(id, bytes: received) // bytes that really arrived, not the estimate
        } else if fraction < 1 {
            measure(id, bytes: items[index].bytesWritten)
        }
        recomputeSnapshot()
        ensureTicker()
    }

    private func handleStreamStatus(id: UUID, status: String?) {
        guard let index = index(of: id) else { return }
        items[index].note = status
        if status != nil, items[index].state != .completed { items[index].state = .downloading }
    }

    private func handleStreamNote(id: UUID, note: String?) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        items[index].note = note
    }

    /// The stream's link stopped working: keep every finished segment and ask for a fresh link.
    private func handleStreamExpired(id: UUID, message: String) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        items[index].state = .failed
        items[index].linkExpired = true
        items[index].note = nil
        items[index].errorMessage = message
        speeds[id] = nil
        meters[id] = nil
        NotificationService.shared.notifyNeedsRefresh(fileName: items[index].fileName,
                                                      percent: Int((items[index].fraction * 100).rounded()))
        notifyIfBatchFinished()
        didChange(forceActivity: true)
    }

    private func handleStreamFailure(id: UUID, message: String) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        fail(id, message: message)
        didChange(forceActivity: true)
    }

    private func startStream(_ id: UUID) {
        guard let index = index(of: id), let details = items[index].stream else { return }
        items[index].state = .waiting
        items[index].errorMessage = nil
        // Transfers started before 1.3.1 finish on their original engine; everything else
        // runs on the background segment engine (keeps segments, survives expired links).
        if !HLSDownloader.shared.owns(id: id) && !DASHDownloader.shared.owns(id: id) {
            let selection = StreamSelection(mediaURL: details.mediaURL, audioURL: details.audioURL,
                                            height: details.height, bandwidth: details.peakBitrate,
                                            audioLanguage: details.audioLanguage, audioName: details.audioName,
                                            videoID: details.videoID, audioID: details.audioID)
            StreamEngine.shared.start(id: id,
                                      manifest: items[index].url,
                                      headers: items[index].requestHeaders ?? [:],
                                      kind: details.kind ?? .hls,
                                      selection: selection,
                                      audioOnly: details.audioOnly,
                                      title: details.title)
            items[index].state = .downloading
            ensureTicker()
            return
        }
        if details.kind == .dash {
            DASHDownloader.shared.start(id: id,
                                        manifest: items[index].url,
                                        headers: items[index].requestHeaders ?? [:],
                                        videoID: details.videoID,
                                        audioID: details.audioID,
                                        audioOnly: details.audioOnly,
                                        title: details.title)
            items[index].state = .downloading
            ensureTicker()
            return
        }
        if HLSDownloader.shared.hasTask(id: id), HLSDownloader.shared.resume(id: id) {
            items[index].state = .downloading
        } else {
            HLSDownloader.shared.start(id: id,
                                       url: items[index].url,
                                       headers: items[index].requestHeaders ?? [:],
                                       peakBitrate: details.peakBitrate,
                                       audioOnly: details.audioOnly,
                                       title: details.title,
                                       audioLanguage: details.audioLanguage,
                                       audioName: details.audioName)
        }
        ensureTicker()
    }

    // MARK: - Internals: starting transfers

    private func index(of id: UUID) -> Int? {
        items.firstIndex { $0.id == id }
    }

    private func isCurrent(_ id: UUID, _ taskIdentifier: Int) -> Bool {
        guard let task = tasks[id] else { return true }
        return task.laneKey == taskIdentifier
    }

    private static func referer(in headers: [String: String]?) -> URL? {
        guard let value = headers?["Referer"], let url = URL(string: value), LinkCatcher.isWebURL(url) else { return nil }
        return url
    }

    private func markBatchStartIfIdle() {
        if !items.contains(where: { $0.state.isActive || $0.state == .paused }) {
            AppSettings.batchStartedAt = Date()
        }
    }

    private func makeRequest(for item: DownloadItem) -> URLRequest {
        var request = URLRequest(url: item.url)
        request.allowsCellularAccess = AppSettings.allowsCellular && item.wifiOnly != true
        // With a speed limit other apps go first, also when iOS runs this without us.
        if SpeedLimiter.shared.isOn { request.networkServiceType = .background }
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

    /// Chooses the right engine for the item.
    private func startTransfer(_ id: UUID) {
        guard let index = index(of: id) else { return }
        if items[index].isStream {
            startStream(id)
        } else if items[index].pieces != nil {
            startPieces(id)
        } else if probing.contains(id) {
            return
        } else if !probedIDs.contains(id), items[index].bytesWritten == 0, !DownloadStore.hasResumeData(for: id) {
            prepare(id)
        } else {
            startTask(for: id)
        }
    }

    /// Probes the server, names the file and plans the pieces, then starts.
    private func prepare(_ id: UUID) {
        guard let index = index(of: id), !probing.contains(id) else { return }
        if ServerWait.until(items[index].url) != nil {
            // Not even the check: the first request goes out when the wait is over, and moves to
            // pieces by itself when the server can do that.
            probedIDs.insert(id)
            startTask(for: id)
            return
        }
        probing.insert(id)
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.prepare") { background.end() }
        items[index].state = .waiting
        items[index].note = tr("جارٍ فحص الرابط وتجهيز الاتصالات…", "Checking the link and preparing connections…")
        let request = makeRequest(for: items[index])
        Task { @MainActor in
            defer { background.end() }
            // A weak connection can time the check out; without it the file would go to a
            // single connection that can't resume. Ask again before settling for that.
            var probe = await RangeProbe.run(request)
            for wait in [2.0, 5.0] where probe == nil {
                try? await Task.sleep(for: .seconds(wait))
                guard self.probing.contains(id) else { return }
                probe = await RangeProbe.run(request)
            }
            self.applyProbe(id, probe: probe)
        }
    }

    /// `mayAttach`: the link may turn out to be a fresh one for a file whose link expired.
    private func applyProbe(_ id: UUID, probe: ProbeResult?, mayAttach: Bool = true) {
        probing.remove(id)
        guard let index = index(of: id) else { return }
        items[index].note = nil
        guard items[index].state == .waiting else { return } // paused or removed meanwhile
        probedIDs.insert(id)

        if let wait = probe?.retryAfter { _ = ServerWait.note(items[index].url, seconds: wait) }

        if mayAttach, let probe, let target = refreshTarget(for: items[index], probe: probe) {
            attachFreshLink(id, to: target, probe: probe)
            return
        }

        if let probe {
            items[index].fileName = FileNamer.finalName(current: items[index].fileName,
                                                        isCustom: items[index].hasCustomName,
                                                        suggested: probe.suggestedName,
                                                        mimeType: probe.mimeType)
            if probe.totalBytes > 0 { items[index].totalBytes = probe.totalBytes }
            if probe.acceptsRanges, probe.totalBytes > 0 {
                if let host = items[index].url.host, let limit = AppSettings.connectionLimit(for: host) {
                    items[index].connectionLimit = limit
                }
                items[index].pieces = PiecePlanner.plan(total: probe.totalBytes,
                                                        connections: items[index].connectionLimit ?? AppSettings.connectionsPerServer,
                                                        film: PlaybackCenter.hasIndex(items[index].fileName))
                items[index].validator = probe.validator
            }
        }
        DiagnosticsLog.add("probe \(id.uuidString.prefix(8)): " + (probe.map {
            "status=\($0.statusCode) ranges=\($0.acceptsRanges) total=\($0.totalBytes) validator=\($0.validator != nil)"
        } ?? "no answer") + " → " + (items[index].pieces.map { "\($0.count) pieces" } ?? "one connection"))
        // Set aside for its turn while the link was being checked: start when the queue says so.
        if items[index].isQueued {
            didChange(forceActivity: false)
            return
        }
        startTransfer(id)
        didChange(forceActivity: true)
    }

    /// The new link looks like the one an older transfer is waiting for (same size): it continues
    /// that transfer only when its bytes match the pieces already here. Otherwise it's a new file.
    private func attachFreshLink(_ id: UUID, to target: UUID, probe: ProbeResult) {
        guard let index = index(of: id), let old = items.first(where: { $0.id == target }) else { return }
        let request = makeRequest(for: items[index])
        let finished = old.finishedPieces
        probing.insert(id)
        items[index].note = tr("بنتأكد إنه نفس الملف…", "Checking it's the same file…")
        Task { @MainActor in
            var answer = SameFile.Answer.same(tags: [])
            if !finished.isEmpty {
                answer = await SameFile.check(request, id: target, pieces: finished, total: probe.totalBytes)
            }
            self.probing.remove(id)
            guard let index = self.index(of: id), self.items[index].state == .waiting else { return }
            guard case .same(let tags) = answer, let old = self.items.first(where: { $0.id == target }),
                  !old.state.isActive, old.state != .completed else {
                if self.refreshTargetID == target {
                    self.refreshTargetID = nil
                    self.post(tr("ملف مختلف", "A different file"),
                              tr("هذا مش نفس «\(old.fileName)» — بينتقل كملف جديد، والأجزاء القديمة محفوظة",
                                 "This isn't the same as “\(old.fileName)” — it transfers as a new file, and the saved parts are kept"),
                              isError: true)
                }
                self.applyProbe(id, probe: probe, mayAttach: false)
                return
            }
            let fresh = self.items.remove(at: index)
            self.adoptLink(target, url: fresh.url, headers: fresh.requestHeaders, pageURL: fresh.pageURL, probe: probe, tags: tags)
            self.post(tr("تم تحديث الرابط ⚡︎", "Link refreshed ⚡︎"),
                      tr("«\(old.fileName)» يكمل من حيث توقف", "“\(old.fileName)” continues where it stopped"),
                      isError: false)
        }
    }

    /// A newly probed link that may be the same file as a download whose link expired.
    private func refreshTarget(for item: DownloadItem, probe: ProbeResult) -> UUID? {
        guard probe.acceptsRanges, probe.totalBytes > 0 else { return nil }
        let candidateName = FileNamer.finalName(current: item.fileName, isCustom: false,
                                                suggested: probe.suggestedName, mimeType: probe.mimeType)
        return items.first { other in
            guard other.id != item.id, !other.isStream, other.state != .completed,
                  !other.state.isActive, other.totalBytes == probe.totalBytes else { return false }
            if other.id == refreshTargetID { return true }
            return (other.needsNewLink || other.state == .failed) && Self.sameFileName(other.fileName, candidateName)
        }?.id
    }

    private static func sameFileName(_ a: String, _ b: String) -> Bool {
        func base(_ name: String) -> String {
            var stem = (name as NSString).deletingPathExtension.lowercased()
            if let range = stem.range(of: #" \(\d+\)$"#, options: .regularExpression) { stem.removeSubrange(range) }
            return stem
        }
        return base(a) == base(b)
    }

    /// `tags`: what the new link's answers carried when its bytes were compared with ours.
    private func adoptLink(_ id: UUID, url: URL, headers: [String: String]?, pageURL: URL?, probe: ProbeResult, tags: Set<String>) {
        guard let index = index(of: id) else { return }
        if let task = tasks[id] { removing.insert(id); task.cancel(); tasks[id] = nil }
        cancelPieceTasks(id, keepResumeData: false)

        items[index].url = url
        items[index].requestHeaders = (headers?.isEmpty ?? true) ? nil : headers
        if let pageURL { items[index].pageURL = pageURL }
        items[index].linkExpired = nil
        items[index].errorMessage = nil
        items[index].retryCount = 0
        forgetVersion(at: index)
        items[index].validator = probe.validator
        if !tags.isEmpty { items[index].trustedTags = Array(tags) }
        // Resume blobs remember the old URL — drop them. Finished pieces stay.
        DownloadPaths.deletePieceResumeData(for: id)
        DownloadStore.deleteResumeData(for: id)
        pieceProgress[id] = nil
        if items[index].pieces == nil {
            items[index].bytesWritten = 0
            if probe.acceptsRanges, probe.totalBytes > 0 {
                items[index].totalBytes = probe.totalBytes
                items[index].pieces = PiecePlanner.plan(total: probe.totalBytes, connections: AppSettings.connectionsPerServer)
            }
        }
        recomputePieceBytes(at: index)
        probedIDs.insert(id)
        if refreshTargetID == id { refreshTargetID = nil }
        markBatchStartIfIdle()
        items[index].state = .waiting
        startTransfer(id)
        didChange(forceActivity: true)
        ContinuedProcessingController.shared.beginIfNeeded()
    }

    /// Creates a background task for every unfinished piece that has none. All of them are
    /// queued at once; the session runs `connectionsPerServer` in parallel and starts the next
    /// as soon as one finishes — without needing the app to be awake.
    /// Queues every unfinished piece in the background session at once. The system then works
    /// through the queue on its own — the app doesn't need to be awake for the transfer to go on.
    /// `notBefore`: the system (not an app timer, which stops when iOS suspends the app) waits
    /// until then before starting the pieces queued now.
    private func startPieces(_ id: UUID, notBefore: Date? = nil) {
        guard let index = index(of: id), items[index].pieces != nil, !steppingDown.contains(id), !verifying.contains(id) else { return }
        var running = pieceTasks[id] ?? [:]
        let useResumeData = !unreliableResume.contains(id)
        // (Not while they're being joined: the note next to the file counts on this plan.)
        if !FileManager.default.fileExists(atPath: DownloadPaths.joinNoteURL(for: id).path),
           let refined = PiecePlanner.refine(items[index].pieces ?? [], total: items[index].totalBytes, keep: { piece in
            running[piece.index] != nil
                || FileManager.default.fileExists(atPath: DownloadPaths.pieceResumeURL(for: id, index: piece.index).path)
        }) {
            items[index].pieces = refined
            scheduleSave()
        }
        guard let pieces = items[index].pieces.map({ inTransferOrder($0, of: items[index]) }) else { return }
        let lane = self.lane(at: index)
        let session = laneSessions[lane] ?? self.session!
        // (Only while nothing arrives: a replaced connection isn't news.)
        if isLimited(id), (speeds[id] ?? 0) == 0 { items[index].note = Self.laneNote(lane) }
        let firstBatch = lane == 0 ? AppSettings.connectionsPerServer : lane
        var position = 0
        let inBackground = UIApplication.shared.applicationState != .active
        var begin = items[index].scheduledAt.flatMap { $0 > Date() ? $0 : nil }
        if let notBefore, notBefore > (begin ?? .distantPast) { begin = notBefore }
        // The server asked for a break: respected by every retry, opening the app included.
        let wait = ServerWait.until(items[index].url)
        if let wait, wait > (begin ?? .distantPast) { begin = wait }

        for piece in pieces where !piece.done && running[piece.index] == nil {
            let resumeURL = DownloadPaths.pieceResumeURL(for: id, index: piece.index)
            let task: URLSessionDownloadTask
            if useResumeData, let data = try? Data(contentsOf: resumeURL) {
                task = session.downloadTask(withResumeData: data)
                resumedTasks.insert(task.laneKey)
            } else {
                var request = makeRequest(for: items[index])
                request.setValue(piece.rangeHeader, forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                request.timeoutInterval = TransferHealth.timeout(position: running.count, connections: firstBatch)
                if let validator = items[index].validator, items[index].ifRangeOff != true {
                    request.setValue(validator, forHTTPHeaderField: "If-Range")
                }
                task = session.downloadTask(with: request)
                if fastTasks[id]?[piece.index] == nil { pieceProgress[id]?[piece.index] = nil }
            }
            try? FileManager.default.removeItem(at: resumeURL)
            task.taskDescription = TaskTag(id: id, piece: piece.index, lane: lane).description
            if let begin { task.earliestBeginDate = begin }
            // Earlier pieces first, so the file fills in roughly from the start. (One that an extra
            // copy is already bringing can wait.)
            task.priority = fastTasks[id]?[piece.index] != nil ? URLSessionTask.lowPriority
                : (position < firstBatch ? URLSessionTask.highPriority : URLSessionTask.defaultPriority)
            position += 1
            pieceQueuedAt[id, default: [:]][piece.index] = Self.uptime + (begin.map { max(0, $0.timeIntervalSinceNow) } ?? 0)
            if inBackground || begin != nil, !resumedTasks.contains(task.laneKey) { heldBack[id, default: []].insert(piece.index) }
            running[piece.index] = task
            task.resume()
        }
        pieceTasks[id] = running
        if position > 0, position == running.count {
            // Nothing else is running: silence only counts from when these may start.
            beat[id] = Self.uptime + (begin.map { max(0, $0.timeIntervalSinceNow) } ?? 0)
        }
        items[index].state = items[index].bytesWritten > 0 ? .downloading : .waiting
        items[index].errorMessage = nil
        if let wait, position > 0 { items[index].note = ServerWait.text(wait) }
        if running.isEmpty { mergeIfComplete(id) }
        ensureTicker()
    }

    /// Every few seconds while the app is open: replaces connections that stay open without
    /// sending anything (see `StreamEngine.checkStalls`).
    private func checkPieceStalls() {
        let now = Self.uptime
        for (id, tasks) in pieceTasks where !tasks.isEmpty {
            guard let index = index(of: id), items[index].state.isActive, let pieces = items[index].pieces,
                  !merging.contains(id), !steppingDown.contains(id), !verifying.contains(id),
                  !items[index].isScheduled else { continue }
            guard NetworkWatch.shared.isOnline else {
                beat[id] = now
                items[index].note = TransferHealth.offline
                continue
            }
            if let wait = ServerWait.until(items[index].url) {
                beat[id] = now
                if (speeds[id] ?? 0) == 0 { items[index].note = ServerWait.text(wait) }
                continue
            }
            let pulse = piecePulse[id] ?? [:]
            let lane = self.lane(at: index)
            let lanes = max(1, lane == 0 ? AppSettings.connectionsPerServer : lane)
            let othersMove = pulse.values.contains { now - $0.at < 5 }
            let limit = TransferHealth.quietLimit(speed: speeds[id] ?? 0)
            var dead = othersMove ? Set(pulse.filter { now - $0.value.at > limit }.keys) : []

            // Being held back isn't silence: only a whole transfer that stops counts then.
            if SpeedLimiter.shared.isHoldingBack { dead = [] }

            // Accepted but never answered: pieces long after it are finished already.
            let ordered = pieces.sorted { $0.start < $1.start }
            // (The fast lane finishes pieces out of order, and covers these by itself.)
            let body = PlaybackCenter.hasIndex(items[index].fileName) ? Array(ordered.dropLast()) : ordered
            if !usedFast.contains(id), playFrom[id] == nil, !SpeedLimiter.shared.isHoldingBack, let newest = body.lastIndex(where: \.done), newest > lanes * 2 {
                for piece in body[..<(newest - lanes * 2)]
                where !piece.done && pulse[piece.index] == nil && now - (pieceQueuedAt[id]?[piece.index] ?? now) > 20 {
                    dead.insert(piece.index)
                }
            }
            dead.formIntersection(tasks.keys)

            let lastSign = max(beat[id] ?? now, pulse.values.map(\.at).max() ?? 0)
            if beat[id] == nil { beat[id] = now }
            let round = silentRounds[id, default: 0]
            let silent = now - lastSign
            if silent > TransferHealth.silenceLimit(round: round) {
                silentRounds[id] = round + 1
                let waiting = ordered.map(\.index).filter { tasks[$0] != nil }
                dead.formUnion(round == 0 ? Array(waiting.prefix(lanes * 2)) : waiting)
            } else if silent > 6, items[index].note == nil {
                items[index].note = TransferHealth.reconnecting
            }
            guard !dead.isEmpty else { continue }
            DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): replacing \(dead.count) silent connection(s), quiet \(Int(silent))s round=\(silentRounds[id, default: 0]) at=\(items[index].bytesWritten)")
            replacePieces(id, dead)
        }
    }

    /// Requests of this file that haven't begun yet wait a little.
    private func holdQueue(_ id: UUID, for seconds: TimeInterval) {
        for (pieceIndex, task) in pieceTasks[id] ?? [:] where task.countOfBytesReceived == 0 && !resumedTasks.contains(task.laneKey) {
            pieceTasks[id]?[pieceIndex] = nil
            task.cancel()
        }
        startPieces(id, notBefore: Date().addingTimeInterval(seconds))
    }

    private func replacePieces(_ id: UUID, _ indices: Set<Int>, settle: Bool = false) {
        if settle { settling[id] = Self.uptime + Self.settleTime * 2 }
        let group = DispatchGroup()
        for pieceIndex in indices {
            guard let task = pieceTasks[id]?[pieceIndex] else { continue }
            pieceTasks[id]?[pieceIndex] = nil
            piecePulse[id]?[pieceIndex] = nil
            let resumed = resumedTasks.remove(task.laneKey) != nil
            guard resumed || task.countOfBytesReceived > TransferHealth.worthKeeping else {
                pieceProgress[id]?[pieceIndex] = nil
                task.cancel()
                continue
            }
            group.enter()
            task.cancel(byProducingResumeData: { data in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let manager = DownloadManager.shared
                        if manager.pieceTasks[id]?[pieceIndex] == nil {
                            if let data {
                                try? data.write(to: DownloadPaths.pieceResumeURL(for: id, index: pieceIndex), options: [.atomic])
                            } else {
                                manager.pieceProgress[id]?[pieceIndex] = nil
                            }
                        }
                        group.leave()
                    }
                }
            })
        }
        beat[id] = Self.uptime
        var continued = false
        let resume: @MainActor () -> Void = { [weak self] in
            guard let self, !continued else { return }
            continued = true
            guard let index = self.index(of: id), self.items[index].state.isActive, !self.items[index].isQueued else { return }
            // Parts with bytes to continue from go last: a site that still counts the old
            // connections would refuse them, and what they had would be gone.
            self.startPieces(id, notBefore: settle ? Date().addingTimeInterval(Self.settleTime) : nil)
            self.recomputePieceBytes(at: index)
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { resume() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { resume() } }
    }

    /// From the start of the file — or from where someone is watching. Films keep their index at
    /// either end, so a video's last piece comes early: then it can be played while it arrives.
    private func inTransferOrder(_ pieces: [DownloadPiece], of item: DownloadItem) -> [DownloadPiece] {
        var ordered = pieces.sorted { $0.start < $1.start }
        if let from = playFrom[item.id], let first = ordered.firstIndex(where: { $0.end >= from }), first > 0 {
            ordered = Array(ordered[first...]) + Array(ordered[..<first])
        }
        if ordered.count > 3, PlaybackCenter.hasIndex(item.fileName), playFrom[item.id] == nil {
            ordered.insert(ordered.removeLast(), at: 1)
        }
        return ordered
    }

    // MARK: - Fast lane

    private static func isFast(_ taskIdentifier: Int) -> Bool { taskIdentifier >= FastPool.firstLane * 100_000_000 }

    /// A part arrived: give its connection the next one right away.
    func fastLaneMoved() {
        guard !fillPlanned else { return }
        fillPlanned = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                DownloadManager.shared.fillPlanned = false
                DownloadManager.shared.fillFastLane()
            }
        }
    }

    /// Hands the extra connections out: first what someone is watching, then (Turbo) the files
    /// in queue order, the first one taking all it can use.
    func fillFastLane() {
        #if DEBUG
        if DemoDirector.isActive { return }
        #endif
        let turbo = AppSettings.turboEnabled && !NetworkWatch.shared.isConstrained
        let watched = PlaybackCenter.shared.playing
        let limited = transferOrder.filter { !$0.isQueued && isLimited($0.id) }
        guard turbo || watched != nil || !limited.isEmpty else {
            if !fastTasks.isEmpty || !usedFast.isEmpty { stopFastLane() }
            return
        }
        guard NetworkWatch.shared.isOnline,
              TransferHealth.inFront || ContinuedProcessingController.shared.isRunning else { return }
        // One allowance for everything: copies already running count, whoever they work for.
        // When it shrinks, those finish what they carry and aren't replaced.
        for item in limited where freeing[item.id] == nil {
            let own = extraConnections(of: item)
            let share = min((climbs[item.id]?.allowed ?? 0) - own, AppSettings.turboConnections - extraConnections)
            guard share > 0 else { continue }
            _ = item.isStream ? StreamEngine.shared.fillFastLane(item.id, adding: share) : fillPieces(item.id, adding: share)
        }
        var room = (turbo ? governor.allowed : 0) - turboRunning
        var order = transferOrder.filter { !$0.isQueued && !isLimited($0.id) }
        if let watched, let i = order.firstIndex(where: { $0.id == watched }) { order.insert(order.remove(at: i), at: 0) }
        for item in order {
            guard turbo || item.id == watched else { continue }
            var share = room
            if item.id == watched {
                let own = extraConnections(of: item)
                share = max(room, min(AppSettings.playbackConnections - own, AppSettings.turboConnections - extraConnections))
            }
            guard share > 0 else { continue }
            room -= item.isStream ? StreamEngine.shared.fillFastLane(item.id, adding: share) : fillPieces(item.id, adding: share)
        }
    }

    /// Once a second with Turbo: is each extra connection still worth it?
    private func steerTurbo() {
        guard AppSettings.turboEnabled, !NetworkWatch.shared.isConstrained, TransferHealth.inFront else { return }
        var seen: [UUID: Int64] = [:], hosts: Set<String> = []
        for item in items where item.state.isActive && !item.isQueued {
            let bytes = item.isStream ? StreamEngine.shared.usefulBytes(item.id) : item.bytesWritten
            usefulBytes += max(0, bytes - (usefulSeen[item.id] ?? bytes))
            seen[item.id] = bytes
            hosts.insert(item.url.host ?? "")
        }
        usefulSeen = seen
        if !hosts.isSubset(of: usefulHosts) { governor.newConditions() }
        usefulHosts = hosts
        let before = governor.allowed
        governor.tick(now: Self.uptime, useful: usefulBytes, wasted: wastedBytes, running: turboRunning)
        if governor.allowed != before {
            DiagnosticsLog.add("turbo: \(before) → \(governor.allowed) extra, \(Int(snapshot.speed / 1000)) KB/s, twice=\(wastedBytes >> 10) KB")
        }
    }

    /// An extra copy of a stream's segment, or the queued one, that arrived for nothing.
    func countWasted(_ bytes: Int64) { wastedBytes += max(0, bytes) }

    /// Extra connections running right now, for all files and streams together.
    var extraConnections: Int { fastTasks.values.reduce(0) { $0 + $1.count } + StreamEngine.shared.extraConnections }

    private func extraConnections(of item: DownloadItem) -> Int {
        item.isStream ? StreamEngine.shared.extraConnections(item.id) : (fastTasks[item.id]?.count ?? 0)
    }

    /// The extra connections that Turbo decides about.
    private var turboRunning: Int {
        extraConnections - items.filter { $0.state.isActive && isLimited($0.id) }.reduce(0) { $0 + extraConnections(of: $1) }
    }

    // MARK: - Sites that refused several connections

    private func laneNow(_ id: UUID) -> Int {
        guard let index = index(of: id) else { return 0 }
        return items[index].isStream ? StreamEngine.shared.lane(id) : (items[index].pieces == nil ? 0 : Self.lane(for: items[index].connectionLimit))
    }

    func isLimited(_ id: UUID) -> Bool { laneNow(id) != 0 }

    /// An extra connection on such a site was turned away, or took the place of a normal one.
    func limitedRefused(_ id: UUID) {
        climbs[id, default: GentleClimb()].refused(now: Self.uptime)
        freeing[id] = nil
        let allowed = climbs[id]?.allowed ?? 0
        DiagnosticsLog.add("limit \(id.uuidString.prefix(8)): refused, \(allowed) extra from now on")
        StreamEngine.shared.trimFastLane(id, to: allowed)
        // The ones that brought the least make room.
        for (pieceIndex, task) in (fastTasks[id] ?? [:]).sorted(by: { $0.value.countOfBytesReceived < $1.value.countOfBytesReceived })
            .prefix(max(0, (fastTasks[id]?.count ?? 0) - allowed)) { dropFast(id, pieceIndex, task) }
    }

    func limitedClosed(_ id: UUID) { climbs[id, default: GentleClimb()].close() }

    /// A stream's segment arrived.
    func arrived(_ id: UUID, on line: String, bytes: Int64) { pace[id]?.arrived(line, bytes: bytes, now: Self.uptime) }

    private func dropFast(_ id: UUID, _ pieceIndex: Int, _ task: URLSessionDownloadTask) {
        fastTasks[id]?[pieceIndex] = nil
        task.cancel()
        if piecePulse[id]?[pieceIndex] == nil { pieceProgress[id]?[pieceIndex] = nil }
    }

    /// Once a second while the app is open: one more connection where that is welcome, and back
    /// to full speed (in the background too) once the site has taken all of them for a while.
    private func climbBack() {
        for item in items where item.state.isActive && !item.isQueued && !item.isScheduled {
            let id = item.id, lane = laneNow(id)
            guard lane != 0, ServerWait.until(item.url) == nil else { continue }
            let running = extraConnections(of: item)
            if let since = freeing[id] {
                guard running == 0 || Self.uptime - since > 8 else { continue }
                freeing[id] = nil
                freedOnce.insert(id)
                if let host = item.url.host { AppSettings.forgetConnectionLimit(for: host) }
                if item.isStream { StreamEngine.shared.fullSpeed(id) } else { changeLane(id, to: 0, why: "the site takes more again") }
                continue
            }
            let delivering = item.isStream ? StreamEngine.shared.extraDelivering(id)
                : (fastTasks[id] ?? [:]).values.filter { $0.countOfBytesReceived > 0 && ($0.response as? HTTPURLResponse)?.statusCode == 206 }.count
            let before = climbs[id]?.allowed ?? 0
            let free = climbs[id, default: GentleClimb()].tick(now: Self.uptime, delivering: delivering, cap: AppSettings.connectionsPerServer - lane)
            if let now = climbs[id]?.allowed, now != before {
                DiagnosticsLog.add("limit \(id.uuidString.prefix(8)): \(lane) + \(now) connections, \(Int((speeds[id] ?? 0) / 1000)) KB/s")
            }
            if free, !freedOnce.contains(id) { freeing[id] = Self.uptime }
        }
    }

    // MARK: - Connections that crawl

    private func keepPace() {
        guard NetworkWatch.shared.isOnline else { return }
        let now = Self.uptime
        let active = Set(items.filter { $0.state.isActive && !$0.isQueued }.map(\.id))
        pace = pace.filter { active.contains($0.key) }
        climbs = climbs.filter { active.contains($0.key) }
        for id in active {
            guard let index = index(of: id) else { continue }
            let item = items[index]
            guard ServerWait.until(item.url) == nil else { continue }
            if item.isStream {
                var watch = pace[id] ?? PaceWatch()
                let slow = StreamEngine.shared.crawling(id, &watch)
                pace[id] = watch
                if !slow.isEmpty { StreamEngine.shared.replaceCrawling(id, slow) }
                continue
            }
            guard let pieces = item.pieces, !merging.contains(id), !steppingDown.contains(id), !verifying.contains(id) else { continue }
            let keeps = !unreliableResume.contains(id) && item.validator != nil && item.ifRangeOff != true
            var lines: [PaceWatch.Line] = [], owner: [String: (piece: Int, fast: Bool)] = [:]
            for piece in pieces where !piece.done {
                if let task = pieceTasks[id]?[piece.index], let pulse = piecePulse[id]?[piece.index] {
                    let key = "\(task.laneKey)"
                    lines.append(.init(key: key, received: pulse.bytes, whole: piece.length, keeps: keeps))
                    owner[key] = (piece.index, false)
                }
                if let task = fastTasks[id]?[piece.index], task.countOfBytesReceived > 0,
                   (task.response as? HTTPURLResponse)?.statusCode == 206 {
                    let key = "\(task.laneKey)"
                    lines.append(.init(key: key, received: task.countOfBytesReceived, whole: piece.length, keeps: false))
                    owner[key] = (piece.index, true)
                }
            }
            let slow = pace[id, default: PaceWatch()].look(now: now, lines: lines).compactMap { owner[$0] }
            guard !slow.isEmpty else { continue }
            DiagnosticsLog.add("pace \(id.uuidString.prefix(8)): \(slow.count) of \(lines.count) crawl, new connections (\(Int((speeds[id] ?? 0) / 1000)) KB/s)")
            for one in slow where one.fast { if let task = fastTasks[id]?[one.piece] { dropFast(id, one.piece, task) } }
            replacePieces(id, Set(slow.filter { !$0.fast }.map(\.piece)), settle: isLimited(id))
            recomputePieceBytes(at: index)
        }
    }

    // MARK: - Speed limit

    /// Bytes of every file and stream since the last call, for `SpeedLimiter`.
    func arrivedSinceLastLook() -> Int64 {
        var sum: Int64 = 0, seen: [UUID: Int64] = [:]
        for item in items where item.state.isActive || limitSeen[item.id] != nil {
            let bytes = item.isStream ? StreamEngine.shared.usefulBytes(item.id) : item.bytesWritten
            sum += max(0, bytes - (limitSeen[item.id] ?? bytes))
            if item.state.isActive { seen[item.id] = bytes }
        }
        limitSeen = seen
        return sum
    }

    /// Over the limit: whatever is arriving stops for a moment.
    func holdBack() {
        let moving = Array(tasks.values) + pieceTasks.values.flatMap(\.values) + fastTasks.values.flatMap(\.values)
        for task in moving + StreamEngine.shared.liveTasks where task.state == .running && task.countOfBytesReceived > 0 {
            let key = ObjectIdentifier(task)
            guard held[key] == nil else { continue }
            held[key] = task
            task.suspend()
        }
        // Waiting for its turn isn't silence.
        let now = Self.uptime
        for id in pieceTasks.keys { beat[id] = now }
        StreamEngine.shared.heldBackByLimit()
    }

    func letGo() {
        guard !held.isEmpty else { return }
        for task in held.values where task.state == .suspended { task.resume() }
        held = [:]
    }

    /// Another limit, or none: the parts continue on the number of connections it needs.
    func limitChanged(from before: Int) {
        guard didReconcile else { return }
        letGo()
        limitSeen = [:]
        meters = [:]
        for item in items where item.state.isActive && !item.isQueued && !item.isStream && item.pieces != nil {
            guard let running = pieceTasks[item.id], !merging.contains(item.id), !verifying.contains(item.id),
                  LimitWidth.fewer(Self.lane(for: item.connectionLimit), before) != LimitWidth.fewer(Self.lane(for: item.connectionLimit), SpeedLimiter.shared.lane),
                  !running.isEmpty else { continue }
            restartOnLane(item.id, why: "speed limit")
        }
        StreamEngine.shared.limitChanged(from: before)
        fastLaneMoved()
    }

    private func stopFastLane() {
        StreamEngine.shared.stopFastLane()
        for id in fastTasks.keys { stopFastPieces(id) }
        usedFast.removeAll()
    }

    private func stopFastPieces(_ id: UUID) {
        guard let tasks = fastTasks.removeValue(forKey: id) else { return }
        for (pieceIndex, task) in tasks {
            task.cancel()
            if piecePulse[id]?[pieceIndex] == nil { pieceProgress[id]?[pieceIndex] = nil }
        }
    }

    /// Starts up to `extra` more copies; returns how many it started.
    private func fillPieces(_ id: UUID, adding extra: Int) -> Int {
        guard let index = index(of: id), items[index].state.isActive, let pieces = items[index].pieces,
              !merging.contains(id), !steppingDown.contains(id), !verifying.contains(id),
              ServerWait.until(items[index].url) == nil,
              items[index].wifiOnly != true, isLimited(id) || manners[id]?.isWelcome ?? true else { return 0 }
        var busy = fastTasks[id] ?? [:]
        var open = inTransferOrder(pieces, of: items[index]).filter {
            !$0.done && busy[$0.index] == nil && (pieceProgress[id]?[$0.index] ?? 0) == 0
        }
        // The background queue is about to start the first few itself — unless someone has
        // been waiting for them, or nothing else is left.
        let waited = playFrom[id] != nil && Self.uptime - (wantedSince[id] ?? 0) > 3
        let lane = self.lane(at: index)
        let soon = waited ? 0 : (lane == 0 ? AppSettings.connectionsPerServer : lane)
        // Near the end only those are left: start from the back, the queue comes from the front.
        if open.count > soon { open.removeFirst(soon) } else { open.reverse() }
        let chosen = open.prefix(extra)
        for piece in chosen {
            let (session, lane) = fastPool.next()
            var request = makeRequest(for: items[index])
            request.setValue(piece.rangeHeader, forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if let validator = items[index].validator, items[index].ifRangeOff != true {
                request.setValue(validator, forHTTPHeaderField: "If-Range")
            }
            request.timeoutInterval = 20
            let task = session.downloadTask(with: request)
            task.taskDescription = TaskTag(id: id, piece: piece.index, lane: lane).description
            busy[piece.index] = task
            task.resume()
        }
        if !busy.isEmpty { usedFast.insert(id) }
        fastTasks[id] = busy
        return chosen.count
    }

    /// The player needs these bytes and they aren't here: this part and the ones after go first.
    func watching(_ id: UUID, from position: Int64?) {
        guard let position else { playFrom[id] = nil; return }
        guard let index = index(of: id), let pieces = items[index].pieces,
              let wanted = pieces.first(where: { $0.start <= position && position <= $0.end }) else { return }
        guard playFrom[id] != wanted.start else { return }
        playFrom[id] = wanted.start
        wantedSince[id] = Self.uptime
        fastLaneMoved()
        guard lane(at: index) != 0, !wanted.done, items[index].state.isActive,
              (pieceProgress[id]?[wanted.index] ?? 0) == 0, Self.uptime - (movedForward[id] ?? 0) > 8 else { return }
        // A site that takes only one or two connections: reorder the queue itself.
        movedForward[id] = Self.uptime
        replacePieces(id, Set((pieceTasks[id] ?? [:]).filter { $0.value.countOfBytesReceived == 0 }.keys))
    }

    /// The player closed: put a file together that finished meanwhile.
    func watchingEnded(_ id: UUID) {
        playFrom[id] = nil
        StreamEngine.shared.watching(id, segment: nil)
        guard let index = index(of: id), items[index].state.isActive else { return }
        if items[index].isStream { StreamEngine.shared.ensureRunning(id: id) } else { mergeIfComplete(id) }
        fastLaneMoved()
    }

    private func cancelPieceTasks(_ id: UUID, keepResumeData: Bool, then: (@MainActor () -> Void)? = nil) {
        stopFastPieces(id)
        piecePulse[id] = nil
        movedBack[id] = nil
        guard let running = pieceTasks[id], !running.isEmpty else {
            pieceTasks[id] = nil
            then?()
            return
        }
        pieceTasks[id] = nil
        let group = DispatchGroup()
        for (pieceIndex, task) in running {
            resumedTasks.remove(task.laneKey)
            if keepResumeData {
                group.enter()
                task.cancel(byProducingResumeData: { data in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if let data, DownloadManager.shared.pieceTasks[id]?[pieceIndex] == nil {
                                try? data.write(to: DownloadPaths.pieceResumeURL(for: id, index: pieceIndex), options: [.atomic])
                            }
                            group.leave()
                        }
                    }
                })
            } else {
                task.cancel()
            }
        }
        if let then {
            group.notify(queue: .main) { MainActor.assumeIsolated { then() } }
        }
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

    /// Classic single-connection transfer (server without range support).
    private func startTask(for id: UUID, notBefore: Date? = nil) {
        guard let index = index(of: id), tasks[id] == nil else { return }

        let task: URLSessionDownloadTask
        if let data = DownloadStore.resumeData(for: id) {
            task = session.downloadTask(withResumeData: data)
            DownloadStore.deleteResumeData(for: id)
        } else {
            task = session.downloadTask(with: makeRequest(for: items[index]))
            items[index].bytesWritten = 0
        }
        task.taskDescription = TaskTag(id: id, piece: nil).description
        if let at = items[index].scheduledAt, at > Date() { task.earliestBeginDate = at }
        if let notBefore, notBefore > (task.earliestBeginDate ?? .distantPast) { task.earliestBeginDate = notBefore }
        let wait = ServerWait.until(items[index].url)
        if let wait, wait > (task.earliestBeginDate ?? .distantPast) { task.earliestBeginDate = wait }
        items[index].note = wait.map { ServerWait.text($0) } ?? items[index].note
        tasks[id] = task
        items[index].state = items[index].bytesWritten > 0 ? .downloading : .waiting
        items[index].errorMessage = nil
        task.resume()
        ensureTicker()
    }

    // MARK: - Internals: recovery

    private func mergeIfComplete(_ id: UUID) {
        guard let index = index(of: id), let pieces = items[index].pieces, !pieces.isEmpty,
              pieces.allSatisfy(\.done), !merging.contains(id), !verifying.contains(id) else { return }
        // Someone is watching these very pieces: join them when they're done.
        guard !PlaybackCenter.shared.isPlaying(id) else {
            items[index].note = tr("وصل كامل — بيتجمّع لما تسكّر المشغّل", "All here — it's put together when you close the player")
            return
        }
        if items[index].unproven == true, pieces.count > 1, !proven.contains(id) {
            compareBeforeJoining(id)
            return
        }
        merging.insert(id)
        cancelPieceTasks(id, keepResumeData: false)
        items[index].state = .downloading
        items[index].note = tr("جارٍ دمج الأجزاء…", "Merging pieces…")
        let total = items[index].totalBytes

        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.merge") { background.end() }

        Task { @MainActor in
            do {
                try await PieceMerger.merge(id: id, pieces: pieces, total: total)
                self.merging.remove(id)
                self.finalizeStagedFile(id: id, suggestedName: nil, mimeType: nil)
            } catch {
                self.merging.remove(id)
                self.recoverFromMergeFailure(id, error: error)
            }
            background.end()
            self.releaseWaitingEvents()
        }
    }

    /// Work iOS was waiting for is done: tell it.
    private func releaseWaitingEvents() {
        guard !waitingForMerges.isEmpty, merging.isEmpty, verifying.isEmpty else { return }
        let waiting = waitingForMerges
        waitingForMerges = []
        for identifier in waiting { backgroundEventsFinished(identifier: identifier) }
    }

    /// This server never named a version, so nothing could show that the file changed on the way:
    /// compare the oldest, newest and some other pieces with what it has now.
    private func compareBeforeJoining(_ id: UUID) {
        guard let index = index(of: id) else { return }
        guard ServerWait.until(items[index].url) == nil else {
            proven.insert(id) // it wouldn't answer anyway
            mergeIfComplete(id)
            return
        }
        items[index].note = tr("بنتأكد من الملف…", "Checking the file…")
        compare(id) { [weak self] answer in
            guard let self, let index = self.index(of: id), self.items[index].state.isActive else { return }
            if case .different = answer {
                self.restartForNewVersion(id)
            } else {
                // Nothing suggested a change; not reaching the server is no reason to hold it back.
                self.proven.insert(id)
                self.mergeIfComplete(id)
            }
        }
    }

    private func compare(_ id: UUID, then: @escaping @MainActor (SameFile.Answer) -> Void) {
        guard let index = index(of: id), !verifying.contains(id) else { return }
        verifying.insert(id)
        let request = makeRequest(for: items[index])
        let finished = items[index].finishedPieces
        let total = items[index].totalBytes
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.compare") { background.end() }
        Task { @MainActor in
            let answer = await SameFile.check(request, id: id, pieces: finished, total: total)
            DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): compared \(finished.count) finished piece(s) with the server → \(answer)")
            self.verifying.remove(id)
            if let i = self.index(of: id) { self.items[i].note = nil }
            then(answer)
            self.didChange(forceActivity: false)
            background.end()
            self.releaseWaitingEvents()
        }
    }

    /// An answer that may come from another version of the file. Its bytes wait aside while the
    /// finished pieces are compared with the server; nothing else is asked for meanwhile.
    private func checkVersion(_ id: UUID, piece pieceIndex: Int, status: Int, tag: String?) {
        guard let index = index(of: id), items[index].state.isActive, !verifying.contains(id), !merging.contains(id) else { return }
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): maybe another version (HTTP \(status), tag=\(tag != nil)) on piece \(pieceIndex)")
        guard !items[index].finishedPieces.isEmpty else {
            // Nothing here yet that could be mixed.
            if status == 200 { stopIfRange(id); startPieces(id) } else { restartForNewVersion(id) }
            return
        }
        guard ServerWait.until(items[index].url) == nil else { startPieces(id); return }
        compare(id) { [weak self] answer in
            guard let self else { return }
            guard let index = self.index(of: id), self.items[index].state.isActive, self.items[index].pieces != nil else {
                self.settleParked(id, use: false)
                return
            }
            if case .same = answer {} else { self.settleParked(id, use: false) }
            switch answer {
            case .same(let tags):
                // Mirrors that name the same file differently: trust the names we compared.
                let passed = (self.checksPassed[id] ?? 0) + 1
                self.checksPassed[id] = passed
                let known = Set(self.items[index].trustedTags ?? []).union(tags)
                self.items[index].trustedTags = Array(known)
                let stillUnknown = tag.map { !self.items[index].knownTags.contains($0) } ?? false
                if known.count > 4 || (passed > 1 && stillUnknown) {
                    self.items[index].tagsUnreliable = true
                    self.items[index].unproven = true
                }
                self.stopIfRange(id)
                self.settleParked(id, use: true)
                if status == 416 || passed > 3 { self.stepAside(id, pieceIndex: pieceIndex, status: status) } else { self.startPieces(id) }
            case .different:
                self.restartForNewVersion(id)
            case .noRanges:
                self.stopIfRange(id)
                self.stepAside(id, pieceIndex: pieceIndex, status: status)
            case .unreachable:
                // Never guess: ask again a little later. Nothing foreign gets in meanwhile.
                self.schedulePieceRetry(id, piece: pieceIndex, message: TransferHealth.reconnecting, atLeast: 5)
            }
        }
    }

    /// `If-Range` only brings the whole file here. The version of every piece is still checked
    /// when it arrives (`judge`), or before joining when the server names none.
    private func stopIfRange(_ id: UUID) {
        guard let index = index(of: id) else { return }
        items[index].ifRangeOff = true
        // Resume blobs repeat the old If-Range: start the open pieces cleanly.
        DownloadPaths.deletePieceResumeData(for: id)
        unreliableResume.insert(id)
        scheduleSave()
    }

    /// The file really changed on the server: its parts can't be continued. Start with the new
    /// version — and when it keeps changing, take it over one connection, in one piece.
    private func restartForNewVersion(_ id: UUID) {
        guard let index = index(of: id) else { return }
        let times = (items[index].versionRestarts ?? 0) + 1
        items[index].versionRestarts = times
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): the file changed on the server (\(times))")
        if !items[index].finishedPieces.isEmpty {
            post(tr("الملف تغيّر على الموقع", "The file changed on the site"),
                 tr("«\(items[index].fileName)» بيبدأ من جديد بالنسخة الجديدة", "“\(items[index].fileName)” starts again with the new version"),
                 isError: false)
        }
        if times > 2 { rangeRejected(id) } else { restartFromScratch(id) }
        didChange(forceActivity: true)
    }

    /// Forgets everything that named the old version.
    private func forgetVersion(at index: Int) {
        items[index].validator = nil
        items[index].trustedTags = nil
        items[index].ifRangeOff = nil
        items[index].tagsUnreliable = nil
        items[index].unproven = nil
        checksPassed[items[index].id] = nil
        settleParked(items[index].id, use: false)
        proven.remove(items[index].id)
    }

    private func recoverFromMergeFailure(_ id: UUID, error: Error) {
        guard let index = index(of: id), var pieces = items[index].pieces else { return }
        items[index].note = nil
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): join stopped (\(error)), \(PieceMerger.checkpoint(id, pieces)?.joined ?? 0) of \(pieces.count) joined")
        switch error as? PieceMerger.MergeError {
        case .missingPiece:
            // Those already joined are in the file; only what is really gone is fetched again.
            let joined = Set(pieces.sorted { $0.start < $1.start }
                .prefix(PieceMerger.checkpoint(id, pieces)?.joined ?? 0).map(\.index))
            for position in pieces.indices where !joined.contains(pieces[position].index)
                && !FileManager.default.fileExists(atPath: DownloadPaths.pieceURL(for: id, index: pieces[position].index).path) {
                pieces[position].done = false
            }
            items[index].pieces = pieces
            proven.remove(id)
        case .noRoom:
            // Trying again right away can't help. Resume carries on from the last joined part.
            fail(id, message: PieceMerger.MergeError.noRoom.localizedDescription)
            didChange(forceActivity: true)
            return
        default:
            // Joining failed (storage, a file being moved…): the parts are fine — keep them
            // and try the join again; Resume tries again after that.
            items[index].retryCount += 1
            DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): join failed (\(error)) try \(items[index].retryCount)")
            if items[index].retryCount > 3 {
                fail(id, message: error.localizedDescription)
                return
            }
        }
        recomputePieceBytes(at: index)
        items[index].state = .waiting
        startPieces(id)
        didChange(forceActivity: true)
    }

    /// A piece request got something other than its bytes (the whole file, an error page, 416).
    /// Finished pieces are never thrown away for this alone — earlier pieces already proved the
    /// server serves ranges for this file:
    /// 1. compare them with the server (`checkVersion`): if the file changed, start over with the
    ///    new version; if not, stop sending If-Range (mirrors often disagree on ETag /
    ///    Last-Modified, and a server that can't match it answers with the whole file);
    /// 2. use fewer connections (full → 2 → 1);
    /// 3. on one connection, keep trying the piece; after a dozen odd answers in a row, ask for a
    ///    fresh link — and continue from every finished piece once it comes.
    /// Only a file with no finished piece at all falls back to one classic connection.
    private func pieceGotWrongAnswer(_ id: UUID, pieceIndex: Int, status: Int?) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        let short = id.uuidString.prefix(8)
        let finished = items[index].pieces?.filter(\.done).count ?? 0
        DiagnosticsLog.add("pieces \(short): odd answer \(status ?? 0) on piece \(pieceIndex), finished=\(finished) lane=\(lane(at: index)) validator=\(items[index].validator != nil)")

        guard !verifying.contains(id) else { return } // asked again when the comparison is done
        if (items[index].validator != nil && items[index].ifRangeOff != true) || (status == 416 && checksPassed[id, default: 0] < 3) {
            checkVersion(id, piece: pieceIndex, status: status ?? 200, tag: nil)
            return
        }
        stepAside(id, pieceIndex: pieceIndex, status: status)
    }

    /// Steps 2 and 3 of `pieceGotWrongAnswer`.
    private func stepAside(_ id: UUID, pieceIndex: Int, status: Int?) {
        guard let index = index(of: id), items[index].state.isActive else { return }
        let finished = items[index].finishedPieces.count
        if canStepDown(index) {
            stepDownPieces(id, reason: status ?? 0)
            return
        }
        guard finished > 0 else {
            rangeRejected(id)
            return
        }
        let trouble = rangeTrouble[id, default: 0] + 1
        rangeTrouble[id] = trouble
        if trouble > 12 {
            rangeTrouble[id] = nil
            expire(id, statusCode: status ?? 0)
            return
        }
        schedulePieceRetry(id, piece: pieceIndex,
                           message: tr("الخادم ردّ بشكل غريب — نعيد المحاولة، والأجزاء المكتملة محفوظة",
                                       "The server answered oddly — trying again; finished parts are kept"))
    }

    /// A single-connection transfer whose response turns out to serve byte ranges (the check
    /// before starting timed out, or got a different answer): switch to small pieces right away,
    /// so a dropped connection no longer means starting the whole file over.
    private func upgradeToPiecesIfPossible(_ id: UUID, index: Int, written: Int64, expected: Int64) -> Bool {
        guard !rangeChecked.contains(id) else { return false }
        guard let task = tasks[id], let http = task.response as? HTTPURLResponse else { return false }
        rangeChecked.insert(id)
        let ranges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")
        guard ranges, http.statusCode == 200, expected > 16 << 20, written < 8 << 20,
              items[index].rangesUnreliable != true, items[index].pieces == nil else { return false }
        DiagnosticsLog.add("single \(id.uuidString.prefix(8)): server serves ranges → switching to pieces (total \(expected))")
        removing.insert(id)
        task.cancel()
        tasks[id] = nil
        DownloadStore.deleteResumeData(for: id)
        items[index].totalBytes = expected
        items[index].bytesWritten = 0
        let probe = RangeProbe.analyse(http)
        items[index].validator = probe.validator
        items[index].pieces = PiecePlanner.plan(total: expected,
                                                connections: items[index].connectionLimit ?? AppSettings.connectionsPerServer,
                                                film: PlaybackCenter.hasIndex(items[index].fileName))
        scheduleSave()
        startPieces(id)
        didChange(forceActivity: false)
        return true
    }

    /// The server doesn't really serve ranges — fall back to one classic connection.
    private func rangeRejected(_ id: UUID) {
        guard let index = index(of: id) else { return }
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): ranges rejected → one connection")
        items[index].rangesUnreliable = true
        restarted.insert(id)
        cancelPieceTasks(id, keepResumeData: false)
        DownloadPaths.discardPieces(for: id)
        items[index].pieces = nil
        forgetVersion(at: index)
        items[index].bytesWritten = 0
        pieceProgress[id] = nil
        movedBack[id] = nil
        probedIDs.insert(id)
        guard items[index].state.isActive else { return }
        startTask(for: id)
        didChange(forceActivity: false)
    }

    /// The connections in use for this file: what the site takes, or what a speed limit needs.
    private func lane(at index: Int) -> Int {
        LimitWidth.fewer(Self.lane(for: items[index].connectionLimit), SpeedLimiter.shared.lane)
    }

    /// 0 = full speed; 2 / 1 = the reduced lanes.
    static func lane(for limit: Int?) -> Int {
        guard let limit else { return 0 }
        return limit <= 1 ? 1 : (limit <= 2 ? 2 : 0)
    }

    static func laneNote(_ lane: Int) -> String {
        lane == 1
            ? tr("الخادم يقبل اتصالاً واحداً — نكمل بهدوء", "This server allows one connection — continuing gently")
            : tr("الخادم يحدّ الاتصالات — نكمل باتصالين", "This server limits connections — continuing with 2")
    }

    /// The probe already proved range support (that's why there are pieces): an odd answer to a
    /// piece is first read as pushback against parallel connections, until one connection is left.
    private func canStepDown(_ index: Int) -> Bool {
        lane(at: index) != 1
    }

    /// Continues with fewer parallel connections (full → 2 → 1) and remembers the site.
    /// Finished pieces stay; running pieces keep their resume data.
    private func stepDownPieces(_ id: UUID, reason: Int) {
        guard let index = index(of: id), !steppingDown.contains(id) else { return }
        let next = lane(at: index) == 0 ? 2 : 1
        if let host = items[index].url.host { AppSettings.rememberConnectionLimit(next, for: host) }
        changeLane(id, to: next, why: "reason \(reason)")
    }

    /// The same parts on another number of connections; what each one already has is kept.
    private func changeLane(_ id: UUID, to next: Int, why: String) {
        guard let index = index(of: id), !steppingDown.contains(id) else { return }
        items[index].connectionLimit = next == 0 ? nil : next
        items[index].note = next == 0 ? nil : Self.laneNote(next)
        items[index].state = next == 0 && items[index].bytesWritten > 0 ? .downloading : .waiting
        restartOnLane(id, why: why)
    }

    /// Takes the running requests back and queues them again on the lane that applies now.
    private func restartOnLane(_ id: UUID, why: String) {
        guard let index = index(of: id), !steppingDown.contains(id) else { return }
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): \(why) → lane \(lane(at: index))")
        pieceProgress[id] = nil
        items[index].retryCount = 0
        items[index].errorMessage = nil
        recomputePieceBytes(at: index)
        scheduleSave()
        // Continue as soon as the cancelled pieces have handed over their resume data — no app
        // timer (it would never fire once iOS suspends the app). A background-task assertion
        // keeps the app awake for those few moments even when this happens in the background.
        steppingDown.insert(id)
        settling[id] = Self.uptime + Self.settleTime * 2
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.lanes") { background.end() }
        cancelPieceTasks(id, keepResumeData: true) { [weak self] in
            guard let self else { background.end(); return }
            self.steppingDown.remove(id)
            if let i = self.index(of: id), self.items[i].state.isActive {
                self.startPieces(id, notBefore: Date().addingTimeInterval(Self.settleTime))
                self.didChange(forceActivity: false)
            }
            background.end()
        }
    }

    private func restartFromScratch(_ id: UUID) {
        guard let index = index(of: id) else { return }
        DiagnosticsLog.add("pieces \(id.uuidString.prefix(8)): restart from scratch (file changed on server)")
        restarted.insert(id)
        cancelPieceTasks(id, keepResumeData: false)
        DownloadPaths.discardPieces(for: id)
        items[index].pieces = nil
        forgetVersion(at: index)
        items[index].bytesWritten = 0
        items[index].totalBytes = -1
        pieceProgress[id] = nil
        movedBack[id] = nil
        probedIDs.remove(id)
        prepare(id)
    }

    private func expire(_ id: UUID, statusCode: Int) {
        guard let index = index(of: id) else { return }
        DiagnosticsLog.add("transfer \(id.uuidString.prefix(8)): link expired (\(statusCode)), kept \(items[index].bytesWritten) bytes")
        cancelPieceTasks(id, keepResumeData: true)
        items[index].state = .failed
        items[index].linkExpired = true
        items[index].note = nil
        items[index].errorMessage = tr("انتهت صلاحية الرابط (\(statusCode)) — حدّثه وكمّل من حيث توقف",
                                       "The link expired (\(statusCode)) — refresh it to continue where it stopped")
        speeds[id] = nil
        meters[id] = nil
        notifyIfBatchFinished()
    }

    private func fail(_ id: UUID, message: String) {
        guard let index = index(of: id) else { return }
        if items[index].pieces != nil { cancelPieceTasks(id, keepResumeData: true) }
        items[index].state = .failed
        items[index].note = nil
        items[index].errorMessage = message
        speeds[id] = nil
        meters[id] = nil
        notifyIfBatchFinished()
    }

    /// Queues the failed piece again right away; the *system* waits out the back-off
    /// (`earliestBeginDate`), so the retry happens even while iOS keeps the app suspended.
    /// Network trouble never gives up on its own — a weak connection only slows things down.
    private func schedulePieceRetry(_ id: UUID, piece pieceIndex: Int? = nil, message: String, limit: Int? = nil,
                                    atLeast: TimeInterval = 0) {
        guard let index = index(of: id) else { return }
        var attempt = 1
        if let pieceIndex {
            var counts = pieceFailures[id] ?? [:]
            attempt = (counts[pieceIndex] ?? 0) + 1
            counts[pieceIndex] = attempt
            pieceFailures[id] = counts
        }
        if let limit {
            items[index].retryCount += 1
            guard items[index].retryCount <= limit else {
                fail(id, message: message)
                return
            }
            attempt = max(attempt, items[index].retryCount)
        }
        items[index].note = message
        let foreground = TransferHealth.inFront
        let delay = max(atLeast, TransferHealth.retryDelay(attempt: attempt, foreground: foreground))
        startPieces(id, notBefore: Date().addingTimeInterval(delay))
    }

    private func scheduleRetry(_ id: UUID, message: String) {
        guard let index = index(of: id) else { return }
        items[index].retryCount += 1
        let delay = TransferHealth.retryDelay(attempt: items[index].retryCount,
                                              foreground: TransferHealth.inFront)
        guard tasks[id] == nil else { return }
        // Queued now, started by the system after the back-off — works while the app is suspended.
        startTask(for: id, notBefore: Date().addingTimeInterval(delay))
        items[index].state = .waiting
        items[index].note = ServerWait.until(items[index].url).map { ServerWait.text($0) } ?? message
    }

    /// Pieces queued from the background that haven't started yet: queue them again now that the
    /// app is in front, so iOS runs them right away instead of whenever it sees fit.
    private func requeueHeldBack() {
        pieceFailures.removeAll()
        let held = heldBack
        heldBack = [:]
        for (id, indices) in held {
            guard let index = index(of: id), items[index].state.isActive else { continue }
            var replaced = false
            for pieceIndex in indices {
                guard let task = pieceTasks[id]?[pieceIndex], task.countOfBytesReceived == 0,
                      !resumedTasks.contains(task.laneKey) else { continue }
                pieceTasks[id]?[pieceIndex] = nil
                task.cancel()
                replaced = true
            }
            if replaced { startPieces(id) }
        }
    }

    /// Re-attaches to transfers that kept running while the app was not alive.
    private func reconcileWithSystem() {
        let group = DispatchGroup()
        let lock = NSLock()
        var all: [URLSessionTask] = []
        for lane in laneSessions.values {
            group.enter()
            lane.getAllTasks { tasks in
                lock.lock(); all += tasks; lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                self?.attach(all)
            }
        }
    }

    private func attach(_ systemTasks: [URLSessionTask]) {
        for task in systemTasks {
            // Paused by a speed limit when the app was closed: go on.
            if task.state == .suspended { task.resume() }
            guard let downloadTask = task as? URLSessionDownloadTask,
                  let tag = TaskTag(task.taskDescription),
                  let index = index(of: tag.id),
                  items[index].state != .completed else {
                task.cancel()
                continue
            }
            let id = tag.id

            if let pieceIndex = tag.piece {
                guard let piece = items[index].pieces?.first(where: { $0.index == pieceIndex }), !piece.done else {
                    task.cancel()
                    continue
                }
                var running = pieceTasks[id] ?? [:]
                running[pieceIndex] = downloadTask
                pieceTasks[id] = running
                if items[index].state == .paused || items[index].state == .failed {
                    cancelPieceTasks(id, keepResumeData: true)
                    continue
                }
                let received = downloadTask.countOfBytesReceived
                if received > 0 {
                    var live = pieceProgress[id] ?? [:]
                    live[pieceIndex] = min(received, piece.length)
                    pieceProgress[id] = live
                }
                recomputePieceBytes(at: index)
                items[index].state = items[index].bytesWritten > 0 ? .downloading : .waiting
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

        recoverPiecesOnDisk()

        // Files that finished while we weren't around but never got finalized.
        for item in items where item.state != .completed {
            let staged = DownloadPaths.stagedURL(for: item.id)
            guard FileManager.default.fileExists(atPath: staged.path) else { continue }
            // A merge interrupted by the app dying leaves a partial file — never finalize that
            // (`restartOrphans` carries on with it).
            if let pieces = item.pieces {
                if FileManager.default.fileExists(atPath: DownloadPaths.joinNoteURL(for: item.id).path) {
                    guard PieceMerger.checkpoint(item.id, pieces)?.joined == pieces.count else { continue }
                }
                guard DownloadPaths.fileSize(staged) == item.totalBytes else { continue }
            }
            finalizeStagedFile(id: item.id, suggestedName: nil, mimeType: nil)
        }

        // Give the session a moment to deliver pending "cancelled + resume data" events
        // (this happens after a force-quit), then restart anything that is orphaned.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.didReconcile = true
                self.restartOrphans()
                self.didChange(forceActivity: false)
            }
        }
        didChange(forceActivity: false)
    }

    /// Pieces that reached the disk while the app was dying but weren't recorded yet.
    private func recoverPiecesOnDisk() {
        let fm = FileManager.default
        for index in items.indices where items[index].state != .completed {
            guard var pieces = items[index].pieces else { continue }
            let id = items[index].id
            var changed = false
            for position in pieces.indices where !pieces[position].done {
                let piece = pieces[position]
                let part = DownloadPaths.pieceURL(for: id, index: piece.index)
                let incoming = DownloadPaths.incomingPieceURL(for: id, index: piece.index)
                if DownloadPaths.fileSize(part) == piece.length {
                    pieces[position].done = true
                    changed = true
                } else if let arrival = PieceArrival(parked: incoming), items[index].judge(arrival, for: piece) == .good {
                    // Judged like any arrival: its size alone says nothing about what's in it.
                    try? fm.removeItem(at: part)
                    if (try? fm.moveItem(at: incoming, to: part)) != nil {
                        PieceArrival.removeStamp(part)
                        remember(arrival, at: index)
                        pieces[position].done = true
                        changed = true
                    }
                }
            }
            if changed {
                items[index].pieces = pieces
                recomputePieceBytes(at: index)
            }
        }
    }

    private func restartOrphans() {
        for item in items where item.state.isActive && !item.isQueued {
            let id = item.id
            if item.isStream {
                // The segment engine checks its own job (a finished transfer nobody is merging,
                // leftover tasks); the older engines restart when they hold no task.
                if StreamEngine.shared.ensureRunning(id: id) {
                    if let i = index(of: id), items[i].state == .waiting { items[i].state = .downloading }
                } else if !StreamRouter.hasTask(id: id) {
                    startStream(id)
                }
            } else if let pieces = item.pieces {
                if pieces.allSatisfy(\.done) {
                    mergeIfComplete(id)
                } else if pieces.contains(where: { !$0.done && pieceTasks[id]?[$0.index] == nil }) {
                    startPieces(id)
                }
            } else if tasks[id] == nil, !probing.contains(id) {
                startTransfer(id)
            }
        }
    }

    // MARK: - Internals: bookkeeping

    private func recomputePieceBytes(at index: Int) {
        guard items.indices.contains(index), let pieces = items[index].pieces else { return }
        let live = pieceProgress[items[index].id] ?? [:]
        var total: Int64 = 0
        for piece in pieces {
            total += piece.done ? piece.length : min(live[piece.index] ?? 0, piece.length)
        }
        items[index].bytesWritten = total
    }

    private func measure(_ id: UUID, bytes: Int64) {
        let meter = meters[id] ?? SpeedMeter()
        meter.add(bytes: bytes)
        meters[id] = meter
        speeds[id] = meter.speed
    }

    func post(_ title: String, _ message: String, isError: Bool, undo: (@MainActor () -> Void)? = nil) {
        notice = ManagerNotice(title: title, message: message, isError: isError, undo: undo)
    }

    private func didChange(forceActivity: Bool) {
        pumpQueue()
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
            if item.state.isActive {
                s.speed += speeds[item.id] ?? 0
                s.steadySpeed += steadySpeeds[item.id] ?? speeds[item.id] ?? 0
            }
        }
        s.currentName = downloadingName ?? waitingName ?? s.lastFinishedName
        let merging = mergeProgress.filter { id, _ in items.contains { $0.id == id && $0.state.isActive } }.values
        s.mergeFraction = merging.isEmpty ? nil : merging.min()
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
        // (When the speed limit decides, more or other connections would change nothing.)
        if TransferHealth.inFront, !SpeedLimiter.shared.isHoldingBack {
            climbBack()
            keepPace()
        }
        SpeedLimiter.shared.wake()
        steerTurbo()
        fillFastLane()
        // Turbo keeps the screen on: a locked phone gives every app less of the line.
        let awake = AppSettings.turboEnabled && hasActive
        if UIApplication.shared.isIdleTimerDisabled != awake { UIApplication.shared.isIdleTimerDisabled = awake }
        for (id, meter) in meters {
            // Held back, a file arrives in gulps: the average says it better.
            let speed = SpeedLimiter.shared.isHoldingBack ? meter.steady : meter.speed
            if speeds[id] != speed { speeds[id] = speed }
            let steady = meter.steady
            if steadySpeeds[id] != steady { steadySpeeds[id] = steady }
        }
        steadySpeeds = steadySpeeds.filter { meters[$0.key] != nil }
        recomputeSnapshot()
        SpeedHistory.shared.record(speeds, running: items.filter { $0.state == .downloading }.map(\.id))
        LiveActivityController.shared.sync(snapshot, force: false)
        ContinuedProcessingController.shared.update(with: snapshot)
        tickCount += 1
        if tickCount % 10 == 0, UIApplication.shared.applicationState == .active {
            StreamEngine.shared.checkMerges()
        }
        if tickCount % 3 == 0, TransferHealth.inFront {
            StreamEngine.shared.checkStalls()
            checkPieceStalls()
        }

        if !hasActive {
            UIApplication.shared.isIdleTimerDisabled = false
            ticker?.invalidate()
            ticker = nil
        }
    }

    /// Soon, and at the latest 0.8 s from now: waiting for a quiet moment meant that a fast file was never written down.
    private func scheduleSave() {
        guard saveWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveWork = nil
                DownloadStore.saveSoon(self.items)
            }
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

    private static func isExpiredStatus(_ code: Int) -> Bool {
        [401, 403, 404, 410].contains(code)
    }

    static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401, 403: return tr("الخادم رفض الوصول (\(code)) — قد يكون الرابط منتهي الصلاحية", "The server denied access (\(code)) — the link may have expired")
        case 404, 410: return tr("الملف غير موجود على الخادم (\(code))", "File not found on the server (\(code))")
        case 416: return tr("لا يمكن الاستكمال من الخادم (416)", "The server can't resume this transfer (416)")
        case 429: return tr("طلبات كثيرة — حاول لاحقاً (429)", "Too many requests — try again later (429)")
        case 500...599: return tr("خطأ في الخادم (\(code))", "Server error (\(code))")
        default: return tr("استجابة غير متوقعة من الخادم (\(code))", "Unexpected server response (\(code))")
        }
    }
}

/// Transfer speed over the last few seconds, and over the last minute for the time left.
final class SpeedMeter {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private var lastRaw: Int64 = 0
    private var dropped: Int64 = 0
    private var minute: [(time: TimeInterval, bytes: Int64)] = []

    func add(bytes raw: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        // A replaced connection can hand back a little: the speed of the others stays right.
        if raw < lastRaw { dropped += lastRaw - raw }
        lastRaw = raw
        let bytes = raw + dropped
        if samples.count > 1, now - samples[samples.count - 2].time < 0.1 {
            samples[samples.count - 1] = (now, bytes)
        } else {
            samples.append((now, bytes))
        }
        samples.removeAll { now - $0.time > 8 }
        if now - (minute.last?.time ?? 0) >= 1 { minute.append((now, bytes)) }
        minute.removeAll { now - $0.time > 60 }
    }

    /// The pace to expect: a minute's average (or since the start, when that's shorter).
    var steady: Double {
        let now = ProcessInfo.processInfo.systemUptime
        guard let first = minute.first, let last = samples.last, now - last.time < 30, now - first.time > 5 else { return speed }
        return Double(last.bytes - first.bytes) / (now - first.time)
    }

    var speed: Double {
        let now = ProcessInfo.processInfo.systemUptime
        guard let first = samples.first, let last = samples.last else { return 0 }
        if now - last.time > 4 { return 0 } // stalled
        let span = max(last.time - first.time, 0.5)
        guard samples.count > 1 else { return 0 }
        return Double(last.bytes - first.bytes) / span
    }
}

// MARK: - Free tier queue, Pro changes, selling moments

struct FirstSuccessInfo: Identifiable, Equatable {
    let id = UUID()
    let fileName: String
    let seconds: Double
}

extension DownloadManager {
    // MARK: Transfer queue

    /// How many files may transfer at once right now.
    var slotLimit: Int {
        if hasTransferFirst { return 1 }
        let chosen = AppSettings.filesAtOnce
        let limit = chosen <= 0 ? Int.max : chosen
        return ProAccess.isPro ? limit : min(limit, ProAccess.freeSimultaneousFiles)
    }

    private var hasTransferFirst: Bool {
        guard let first = transferFirstID else { return false }
        return items.contains { $0.id == first && $0.state.isActive }
    }

    /// A merge is processor work, not network: it neither takes a slot nor gets set aside.
    private func isMerging(_ id: UUID) -> Bool { merging.contains(id) || mergeProgress[id] != nil }

    /// Files that are transferring or waiting their turn, in queue order.
    var transferOrder: [DownloadItem] {
        items.filter { $0.state.isActive && !$0.isScheduled }.sorted(by: queueSort)
    }

    /// Everything not finished, in queue order — what the queue screen shows and reorders.
    var queueList: [DownloadItem] {
        items.filter { $0.state != .completed && !$0.isScheduled }.sorted(by: queueSort)
    }

    private func queueSort(_ a: DownloadItem, _ b: DownloadItem) -> Bool {
        if a.id == transferFirstID { return true }
        if b.id == transferFirstID { return false }
        return a.queueRank < b.queueRank
    }

    /// Position among the files waiting their turn (1 = next).
    func queuePosition(of id: UUID) -> Int? {
        let waiting = transferOrder.filter(\.isQueued)
        return waiting.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    /// The same for every waiting file at once.
    var queuePlaces: [UUID: Int] {
        guard items.contains(where: \.isQueued) else { return [:] }
        return Dictionary(uniqueKeysWithValues: transferOrder.filter(\.isQueued).enumerated().map { ($0.element.id, $0.offset + 1) })
    }

    func canStartAnother(excluding id: UUID) -> Bool {
        if hasTransferFirst && transferFirstID != id { return false }
        let running = items.filter {
            $0.id != id && $0.state.isActive && !$0.isQueued && !$0.isScheduled && !isMerging($0.id)
        }.count
        return running < slotLimit
    }

    /// The queue's single decision point: the first files in queue order transfer (as many as
    /// the limit allows); any other running file is set aside, keeping its progress, until its
    /// turn comes. Runs after every change (added, finished, failed, paused, reordered…).
    func pumpQueue() {
        #if DEBUG
        if DemoDirector.isActive { return } // store captures: sample data, no real transfers
        #endif
        if let first = transferFirstID, !(items.first { $0.id == first }?.state.isActive ?? false) {
            transferFirstID = nil
        }
        let limit = slotLimit
        var used = 0
        for item in transferOrder {
            if isMerging(item.id) { continue }
            guard let i = index(of: item.id) else { continue }
            if used < limit {
                used += 1
                if items[i].isQueued {
                    items[i].queued = nil
                    startTransfer(item.id)
                }
            } else if !items[i].isQueued {
                // Almost done: let it finish rather than throw away the last stretch.
                if !hasTransferFirst && item.hasKnownSize && item.fraction >= 0.95 {
                    used += 1
                    continue
                }
                yieldSlot(item.id)
            }
        }
    }

    /// Sets a running file aside for its turn: tasks stop, finished parts and resume data stay.
    private func yieldSlot(_ id: UUID) {
        guard let i = index(of: id) else { return }
        items[i].queued = true
        items[i].state = .waiting
        items[i].note = nil
        speeds[id] = nil
        meters[id] = nil
        if items[i].isStream {
            StreamRouter.pause(id: id)
        } else if items[i].pieces != nil {
            cancelPieceTasks(id, keepResumeData: true)
        } else if let task = tasks[id] {
            yielding.insert(id)
            task.cancel(byProducingResumeData: { data in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let data { DownloadStore.saveResumeData(data, for: id) }
                    }
                }
            })
        }
        DiagnosticsLog.add("queue: \(id.uuidString.prefix(8)) waits its turn")
    }

    /// Puts a file at the front with the connection to itself; the others wait until it's done.
    func transferFirst(_ id: UUID) {
        guard let i = index(of: id), items[i].state != .completed else { return }
        if !items[i].state.isActive { resume(id) }
        guard let j = index(of: id) else { return }
        items[j].rank = (items.map(\.queueRank).min() ?? 0) - 1
        if items[j].isQueued || !items[j].state.isActive {
            items[j].state = .waiting
            items[j].queued = true
        }
        transferFirstID = id
        DiagnosticsLog.add("queue: \(id.uuidString.prefix(8)) goes first")
        didChange(forceActivity: true)
    }

    /// Back to the normal queue: the others resume next to it.
    func endTransferFirst() {
        transferFirstID = nil
        didChange(forceActivity: true)
    }

    /// Reorders the queue screen's list (`queueList` positions).
    func moveInQueue(from source: IndexSet, to destination: Int) {
        var list = queueList
        guard let from = source.first, list.indices.contains(from) else { return }
        let movedID = list[from].id
        list.move(fromOffsets: source, toOffset: destination)
        guard let moved = list.firstIndex(where: { $0.id == movedID }) else { return }
        reRank(list, at: moved)
    }

    /// Moves a file one place up (-1) or down (+1) in the queue.
    func moveInQueue(_ id: UUID, by step: Int) {
        var list = queueList
        guard let from = list.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(0, from + step), list.count - 1)
        guard to != from else { return }
        list.swapAt(from, to)
        reRank(list, at: to)
    }

    private func reRank(_ list: [DownloadItem], at position: Int) {
        let id = list[position].id
        // The first spot belongs to Transfer first while it's on.
        if hasTransferFirst, transferFirstID != id, position == 0 { return }
        if transferFirstID == id, position != 0 { transferFirstID = nil }
        let before = position > 0 ? list[position - 1].queueRank : nil
        let after = position + 1 < list.count ? list[position + 1].queueRank : nil
        let rank: Double
        switch (before, after) {
        case let (b?, a?): rank = (b + a) / 2
        case let (b?, nil): rank = b + 1
        case let (nil, a?): rank = a - 1
        default: rank = 0
        }
        if let i = index(of: id) { items[i].rank = rank }
        didChange(forceActivity: false)
    }

    /// The setting changed: apply the new limit right away.
    func queueSettingsChanged() {
        didChange(forceActivity: true)
    }

    func proStatusChanged() {
        pumpQueue()
        recomputeSnapshot()
    }

    static func scheduleNote(_ date: Date) -> String {
        tr("مجدول: \(date.formatted(date: .abbreviated, time: .shortened))",
           "Scheduled: \(date.formatted(date: .abbreviated, time: .shortened))")
    }

    fileprivate func noteSuccess(_ item: DownloadItem) {
        let defaults = UserDefaults.standard
        let count = defaults.integer(forKey: AppSettings.Keys.successfulTransfers) + 1
        defaults.set(count, forKey: AppSettings.Keys.successfulTransfers)
        // The thank-you / rating card goes first; the Pro offer waits for a later file.
        if ReviewPrompter.shared.fileArrived(successCount: count) { return }

        guard !ProAccess.isPro, !defaults.bool(forKey: AppSettings.Keys.firstSuccessShown),
              item.totalBytes > 5_000_000, !item.isStream else { return }
        let seconds = (item.completedAt ?? Date()).timeIntervalSince(item.createdAt)
        guard seconds > 20 else { return }
        defaults.set(true, forKey: AppSettings.Keys.firstSuccessShown)
        firstSuccess = FirstSuccessInfo(fileName: item.fileName, seconds: seconds)
    }

    /// Pro: move a finished file into the Face ID folder (out of the Files app) or back.
    func setPrivate(_ id: UUID, _ makePrivate: Bool) {
        guard let i = index(of: id), items[i].state == .completed, let from = items[i].localURL else { return }
        let name = from.lastPathComponent
        let folder = makePrivate ? DownloadPaths.privateFolder : DownloadPaths.documents
        let to = FileNamer.uniqueURL(in: folder, for: name)
        do {
            try FileManager.default.moveItem(at: from, to: to)
            items[i].isPrivate = makePrivate ? true : nil
            items[i].localFileName = to.lastPathComponent
            items[i].fileName = to.lastPathComponent
            saveNow()
        } catch {
            post(tr("تعذّر نقل الملف", "Couldn't move the file"), error.localizedDescription, isError: true)
        }
    }

    /// Keeps the list in step with renames and moves made in My Files.
    func fileMoved(from old: URL, to new: URL) {
        let root = DownloadPaths.documents.standardizedFileURL.path
        let oldPath = old.standardizedFileURL.path
        let newPath = new.standardizedFileURL.path
        var changed = false
        for i in items.indices where items[i].isPrivate != true {
            guard let local = items[i].localURL?.standardizedFileURL.path else { continue }
            let updated: String
            if local == oldPath { updated = newPath }
            else if local.hasPrefix(oldPath + "/") { updated = newPath + local.dropFirst(oldPath.count) }
            else { continue }
            guard updated.hasPrefix(root + "/") else { continue }
            items[i].localFileName = String(updated.dropFirst(root.count + 1))
            items[i].fileName = (updated as NSString).lastPathComponent
            changed = true
        }
        if changed { scheduleSave() }
    }

    /// Files or folders left My Files: take the rows that pointed at them.
    func takeRows(at urls: [URL]) -> [TakenRow] {
        let paths = urls.map(\.standardizedFileURL.path)
        let gone = items.filter { item in
            guard item.isPrivate != true, item.state == .completed,
                  let local = item.localURL?.standardizedFileURL.path else { return false }
            return paths.contains { local == $0 || local.hasPrefix($0 + "/") }
        }
        return takeRows(Set(gone.map(\.id)))
    }
}

/// Pro auto-sort folders.
enum FileCategory {
    static func folderName(for fileName: String) -> String? {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "mkv", "avi", "webm", "3gp": return "Videos"
        case "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus": return "Audio"
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "epub", "pages", "numbers", "key", "csv":
            return "Documents"
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "iso", "dmg", "ipa", "apk":
            return "Archives"
        case "jpg", "jpeg", "png", "heic", "gif", "webp", "tiff", "bmp", "svg": return "Images"
        default: return nil
        }
    }
}

#if DEBUG
// MARK: - Store-capture demo engine (Debug builds only)

extension DownloadManager {
    func startDemoEngine() {
        recomputeSnapshot()
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { DownloadManager.shared.demoTick(0.2) }
        }
        RunLoop.main.add(timer, forMode: .common)
        LiveActivityController.shared.sync(snapshot, force: true)
    }

    func demoAdd(urls: [URL], customName: String?) -> Int {
        for url in urls {
            var item = DownloadItem(id: UUID(), url: url, fileName: customName ?? FileNamer.initialName(for: url),
                                    hasCustomName: customName != nil, state: .downloading)
            let total: Int64 = 7_516_192_768
            item.totalBytes = total
            item.pieces = Self.demoPieces(total: total, count: 48)
            items.insert(item, at: 0)
        }
        recomputeSnapshot()
        return urls.count
    }

    /// `PadProbe`: a transfer that isn't one, and its bytes the way a connection reports them.
    func probePut(_ item: DownloadItem) {
        items.insert(item, at: 0)
        recomputeSnapshot()
    }
    func probeArrive(_ id: UUID, piece: Int, bytes: Int64) {
        guard let i = index(of: id) else { return }
        pieceProgress[id, default: [:]][piece] = bytes
        recomputePieceBytes(at: i)
        items[i].state = .downloading
        measure(id, bytes: items[i].bytesWritten)
        recomputeSnapshot()
    }
    func probeState(_ id: UUID, _ state: DownloadState) {
        guard let i = index(of: id) else { return }
        items[i].state = state
    }

    static func demoPieces(total: Int64, count: Int) -> [DownloadPiece] {
        let size: Int64 = total / Int64(count)
        var result: [DownloadPiece] = []
        for i in 0..<count {
            let start: Int64 = Int64(i) * size
            let end: Int64 = (i == count - 1) ? total - 1 : start + size - 1
            result.append(DownloadPiece(index: i, start: start, end: end))
        }
        return result
    }

    func demoAddStream(title: String, quality: String) {
        var item = DownloadItem(id: UUID(), url: DemoDirector.sampleStream, fileName: title + ".mp4",
                                hasCustomName: true, state: .downloading)
        item.stream = StreamDetails(peakBitrate: 6_000_000, audioOnly: false, title: title,
                                    qualityLabel: quality, estimatedBytes: 412_000_000)
        item.totalBytes = 412_000_000
        item.fractionOverride = 0.05
        items.insert(item, at: 0)
        recomputeSnapshot()
    }

    /// Lets the film end on a "completed" moment.
    func demoNotice(_ title: String, _ message: String) {
        post(title, message, isError: false)
    }

    func demoFinishSmallest() {
        guard let i = items.indices.filter({ items[$0].state == .downloading })
            .min(by: { items[$0].totalBytes < items[$1].totalBytes }) else { return }
        demoComplete(at: i)
    }

    private func demoComplete(at i: Int) {
        let id = items[i].id
        items[i].state = .completed
        items[i].completedAt = Date()
        items[i].bytesWritten = max(items[i].totalBytes, 0)
        items[i].fractionOverride = nil
        items[i].note = nil
        if var pieces = items[i].pieces {
            for k in pieces.indices { pieces[k].done = true }
            items[i].pieces = pieces
        }
        speeds[id] = nil
        pieceProgress[id] = nil
        post(tr("تم حفظ الملف ✓", "File saved ✓"), items[i].fileName, isError: false)
    }

    func demoTick(_ dt: Double) {
        let connections = AppSettings.connectionsPerServer
        for i in items.indices where items[i].state == .downloading {
            let id = items[i].id
            let speed = DemoDirector.speed(for: items[i])
            speeds[id] = speed
            let delta = Int64(speed * dt)

            if items[i].isStream {
                let total = Double(max(1, items[i].totalBytes))
                let f = min(1, (items[i].fractionOverride ?? 0) + Double(delta) / total)
                items[i].fractionOverride = f
                items[i].bytesWritten = Int64(f * total)
                items[i].note = f > 0.93 ? tr("جارٍ التحويل إلى MP4…", "Converting to MP4…") : nil
                if f >= 1 { demoComplete(at: i) }
                continue
            }

            guard var pieces = items[i].pieces else { continue }
            var live = pieceProgress[id] ?? [:]
            for piece in pieces where !piece.done && live[piece.index] == nil && live.count < connections {
                live[piece.index] = 0
            }
            let share = delta / Int64(max(1, live.count))
            for (index, got) in Array(live) {
                guard let k = pieces.firstIndex(where: { $0.index == index }) else { continue }
                let jitter: Int64 = Int64.random(in: 7...13)
                let next: Int64 = got + share * jitter / 10
                if next >= pieces[k].length {
                    pieces[k].done = true
                    live[index] = nil
                } else {
                    live[index] = next
                }
            }
            items[i].pieces = pieces
            pieceProgress[id] = live
            recomputePieceBytes(at: i)
            if pieces.allSatisfy(\.done) { demoComplete(at: i) }
        }
        recomputeSnapshot()
        LiveActivityController.shared.sync(snapshot, force: false)
    }
}
#endif
