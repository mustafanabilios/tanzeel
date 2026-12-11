import AVFoundation
import UIKit

/// What we remember about each DASH transfer across launches.
private struct DASHRecord: Codable {
    var manifest: URL
    var headers: [String: String]
    var videoID: String?
    var audioID: String?
    var audioOnly: Bool
    var title: String
    /// Filled once the manifest has been read; lets a transfer resume without re-reading it.
    var video: DASHTrackPlan?
    var audio: DASHTrackPlan?
}

/// Downloads MPEG-DASH streams segment by segment (several in parallel), keeps every finished
/// segment on disk so a pause, a drop or a relaunch resumes where it stopped, then joins the
/// segments and muxes video + audio into one MP4 (or an M4A) on device — no re-encoding.
///
/// Runs while the app is active and while iOS 26 keeps it alive with `BGContinuedProcessingTask`
/// (started by `DownloadManager`); anything unfinished continues on the next launch.
@MainActor
final class DASHDownloader {
    static let shared = DASHDownloader()

    var onProgress: ((UUID, Double) -> Void)?
    var onStatus: ((UUID, String?) -> Void)?
    var onFinished: ((UUID) -> Void)?
    var onFailed: ((UUID, String) -> Void)?

    private var records: [UUID: DASHRecord] = [:]
    private var running: [UUID: Task<Void, Never>] = [:]
    private var lastReport: [UUID: TimeInterval] = [:]

    private static let parallel = 6

    private init() {
        records = Self.loadRecords()
    }

    // MARK: - Public API

    /// True when this engine owns the transfer (so pause/cancel are routed here).
    func owns(id: UUID) -> Bool { records[id] != nil }

    func hasTask(id: UUID) -> Bool { running[id] != nil }

    func start(id: UUID, manifest: URL, headers: [String: String],
               videoID: String?, audioID: String?, audioOnly: Bool, title: String) {
        if let existing = records[id],
           existing.manifest == manifest, existing.videoID == videoID,
           existing.audioID == audioID, existing.audioOnly == audioOnly {
            run(id)
            return
        }
        cancel(id: id)
        records[id] = DASHRecord(manifest: manifest, headers: headers, videoID: audioOnly ? nil : videoID,
                                 audioID: audioID, audioOnly: audioOnly, title: title)
        saveRecords()
        run(id)
    }

    @discardableResult
    func resume(id: UUID) -> Bool {
        guard records[id] != nil else { return false }
        run(id)
        return true
    }

    func pause(id: UUID) {
        running[id]?.cancel()
        running[id] = nil
    }

    func cancel(id: UUID) {
        running[id]?.cancel()
        running[id] = nil
        records[id] = nil
        lastReport[id] = nil
        saveRecords()
        try? FileManager.default.removeItem(at: Self.workFolder(for: id))
    }

    // MARK: - Run

    private func run(_ id: UUID) {
        guard running[id] == nil, records[id] != nil else { return }
        running[id] = Task { [weak self] in
            await self?.perform(id)
        }
    }

    private func perform(_ id: UUID) async {
        defer { running[id] = nil }
        guard var record = records[id] else { return }
        do {
            // 1. Plans (once).
            if record.video == nil, let videoID = record.videoID {
                onStatus?(id, tr("جارٍ تجهيز الأجزاء…", "Preparing segments…"))
                record.video = try await DASHManifest.plan(url: record.manifest, headers: record.headers, representationID: videoID)
            }
            if record.audio == nil, let audioID = record.audioID {
                record.audio = try await DASHManifest.plan(url: record.manifest, headers: record.headers, representationID: audioID)
            }
            guard records[id] != nil else { return }
            records[id] = record
            saveRecords()
            onStatus?(id, nil)

            // 2. Segments.
            let folder = Self.workFolder(for: id)
            var jobs: [(DASHSegment, URL)] = []
            for (plan, sub) in [(record.video, "v"), (record.audio, "a")] {
                guard let plan else { continue }
                let dir = folder.appendingPathComponent(sub, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if let initSeg = plan.initialization { jobs.append((initSeg, dir.appendingPathComponent("init"))) }
                for (i, seg) in plan.segments.enumerated() {
                    jobs.append((seg, dir.appendingPathComponent(String(format: "%06d", i))))
                }
            }
            let total = jobs.count
            var done = jobs.filter { FileManager.default.fileExists(atPath: $0.1.path) }.count
            let pending = jobs.filter { !FileManager.default.fileExists(atPath: $0.1.path) }
            report(id, Double(done) / Double(max(1, total)) * 0.97, force: true)

            let headers = record.headers
            try await withThrowingTaskGroup(of: Void.self) { group in
                var next = 0
                while next < pending.count && next < Self.parallel {
                    let (segment, destination) = pending[next]
                    group.addTask { try await Self.fetch(segment, to: destination, headers: headers) }
                    next += 1
                }
                while try await group.next() != nil {
                    try Task.checkCancellation()
                    done += 1
                    report(id, Double(done) / Double(max(1, total)) * 0.97)
                    if next < pending.count {
                        let (segment, destination) = pending[next]
                        group.addTask { try await Self.fetch(segment, to: destination, headers: headers) }
                        next += 1
                    }
                }
            }
            try Task.checkCancellation()

            // 3. Join + mux.
            onStatus?(id, record.audioOnly ? tr("جارٍ التحويل إلى M4A…", "Converting to M4A…")
                                           : tr("جارٍ دمج الصوت والصورة…", "Merging video and audio…"))
            let backgroundTask = BackgroundTaskBox()
            backgroundTask.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.dashMux") { backgroundTask.end() }
            defer { backgroundTask.end() }

            let videoFile = try record.video.map { try Self.join(plan: $0, in: folder.appendingPathComponent("v"), as: "video.mp4") }
            let audioFile = try record.audio.map { try Self.join(plan: $0, in: folder.appendingPathComponent("a"), as: "audio.mp4") }
            let staged = DownloadPaths.stagedURL(for: id)
            try await Self.mux(video: videoFile, audio: audioFile, audioOnly: record.audioOnly, to: staged)

            try? FileManager.default.removeItem(at: folder)
            records[id] = nil
            lastReport[id] = nil
            saveRecords()
            onStatus?(id, nil)
            onProgress?(id, 1)
            onFinished?(id)
        } catch is CancellationError {
            // Paused: finished segments stay on disk.
        } catch let error as URLError where error.code == .cancelled {
            // Paused while a request was in flight.
        } catch {
            if Task.isCancelled { return }
            onStatus?(id, nil)
            onFailed?(id, Self.message(for: error))
        }
    }

    private func report(_ id: UUID, _ fraction: Double, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - (lastReport[id] ?? 0) >= 0.25 else { return }
        lastReport[id] = now
        onProgress?(id, min(1, max(0, fraction)))
    }

    // MARK: - Networking

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        config.httpMaximumConnectionsPerHost = parallel
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    nonisolated private static func fetch(_ segment: DASHSegment, to destination: URL, headers: [String: String]) async throws {
        var lastError: Error = URLError(.unknown)
        for attempt in 0..<4 {
            try Task.checkCancellation()
            var request = URLRequest(url: segment.url, timeoutInterval: 30)
            for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
            if headers.keys.contains(where: { $0.caseInsensitiveCompare("Cookie") == .orderedSame }) {
                request.httpShouldHandleCookies = false
            }
            if let range = segment.range { request.setValue("bytes=\(range)", forHTTPHeaderField: "Range") }
            do {
                let (temp, response) = try await session.download(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: temp)
                    // 4xx won't fix itself (expired link / forbidden).
                    if (400..<500).contains(http.statusCode) && http.statusCode != 429 {
                        throw DASHFetchError.http(http.statusCode)
                    }
                    lastError = DASHFetchError.http(http.statusCode)
                } else {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: temp, to: destination)
                    return
                }
            } catch let error as DASHFetchError {
                throw error
            } catch {
                if (error as? URLError)?.code == .cancelled || error is CancellationError { throw error }
                lastError = error
            }
            try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt)) * 700_000_000))
        }
        throw lastError
    }

    // MARK: - Join + mux

    nonisolated private static func join(plan: DASHTrackPlan, in dir: URL, as name: String) throws -> URL {
        let output = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: output)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var parts: [URL] = []
        if plan.initialization != nil { parts.append(dir.appendingPathComponent("init")) }
        for i in plan.segments.indices { parts.append(dir.appendingPathComponent(String(format: "%06d", i))) }
        for part in parts {
            let reader = try FileHandle(forReadingFrom: part)
            while let chunk = try reader.read(upToCount: 4 << 20), !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
            }
            try reader.close()
            try? FileManager.default.removeItem(at: part)
        }
        return output
    }

    nonisolated private static func mux(video: URL?, audio: URL?, audioOnly: Bool, to output: URL) async throws {
        let composition = AVMutableComposition()
        // The composition only references the source tracks: keep their assets alive until the export ends.
        var sources: [AVURLAsset] = []

        func insert(_ type: AVMediaType, from url: URL) async throws -> Bool {
            let asset = AVURLAsset(url: url)
            sources.append(asset)
            guard let track = try await asset.loadTracks(withMediaType: type).first else { return false }
            let range = try await track.load(.timeRange)
            guard let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
            try target.insertTimeRange(range, of: track, at: .zero)
            if type == .video { target.preferredTransform = try await track.load(.preferredTransform) }
            return true
        }

        var hasAudio = false
        if !audioOnly, let video {
            guard try await insert(.video, from: video) else { throw DASHError.noSegments }
            if audio == nil { hasAudio = try await insert(.audio, from: video) } // muxed representation
        }
        if let audio { hasAudio = try await insert(.audio, from: audio) || hasAudio }
        if audioOnly && !hasAudio, let video { hasAudio = try await insert(.audio, from: video) }
        if audioOnly && !hasAudio { throw DASHError.noSegments }

        let fileType: AVFileType = audioOnly ? .m4a : .mp4
        let presets = audioOnly ? [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A]
                                : [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        let temporary = output.deletingPathExtension().appendingPathExtension(audioOnly ? "export.m4a" : "export.mp4")
        var lastError: Error = DASHError.noSegments
        for preset in presets {
            try? FileManager.default.removeItem(at: temporary)
            guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            exporter.shouldOptimizeForNetworkUse = true
            do {
                try await exporter.export(to: temporary, as: fileType)
                try? FileManager.default.removeItem(at: output)
                try FileManager.default.moveItem(at: temporary, to: output)
                if let video { try? FileManager.default.removeItem(at: video) }
                if let audio { try? FileManager.default.removeItem(at: audio) }
                withExtendedLifetime(sources) {}
                return
            } catch {
                lastError = error
            }
        }
        try? FileManager.default.removeItem(at: temporary)
        withExtendedLifetime(sources) {}
        throw lastError
    }

    // MARK: - Helpers

    private enum DASHFetchError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(let code) where code == 403 || code == 410:
                return tr("الرابط انتهت صلاحيته (\(code)). افتح الصفحة من جديد والتقط الفيديو مرة ثانية.",
                          "The link expired (\(code)). Reopen the page and catch the video again.")
            case .http(let code):
                return tr("الخادم رفض الطلب (\(code))", "The server refused the request (\(code))")
            }
        }
    }

    private static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet: return tr("لا يوجد اتصال بالإنترنت", "No internet connection")
            case .timedOut: return tr("انتهت مهلة الاتصال بالخادم", "The server took too long to respond")
            case .networkConnectionLost: return tr("انقطع الاتصال أثناء النقل", "The connection was lost during the transfer")
            default: break
            }
        }
        if let local = error as? LocalizedError, let text = local.errorDescription { return text }
        return tr("تعذّر حفظ الوسائط: ", "Couldn't save the media: ") + error.localizedDescription
    }

    nonisolated private static func workFolder(for id: UUID) -> URL {
        DownloadPaths.support.appendingPathComponent("dash", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static var recordsURL: URL {
        DownloadPaths.support.appendingPathComponent("dash.json")
    }

    private static func loadRecords() -> [UUID: DASHRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let raw = try? JSONDecoder().decode([String: DASHRecord].self, from: data) else { return [:] }
        var result: [UUID: DASHRecord] = [:]
        for (key, value) in raw {
            if let id = UUID(uuidString: key) { result[id] = value }
        }
        return result
    }

    private func saveRecords() {
        var raw: [String: DASHRecord] = [:]
        for (id, record) in records { raw[id.uuidString] = record }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? data.write(to: Self.recordsURL, options: [.atomic])
    }
}

/// Sends pause / resume / cancel to whichever engine owns a stream transfer.
@MainActor
enum StreamRouter {
    static func pause(id: UUID) {
        if StreamEngine.shared.owns(id: id) { StreamEngine.shared.pause(id: id); return }
        if DASHDownloader.shared.owns(id: id) { DASHDownloader.shared.pause(id: id) } else { HLSDownloader.shared.pause(id: id) }
    }

    static func cancel(id: UUID) {
        StreamEngine.shared.cancel(id: id)
        DASHDownloader.shared.cancel(id: id)
        HLSDownloader.shared.cancel(id: id)
    }

    static func hasTask(id: UUID) -> Bool {
        StreamEngine.shared.hasTask(id: id) || DASHDownloader.shared.hasTask(id: id) || HLSDownloader.shared.hasTask(id: id)
    }
}
