import AVFoundation
import Foundation

/// Lets a film be watched while the rest of it is still arriving.
///
/// Apple's player reads from a small server inside the app (`PlayServer`, reachable only from
/// this iPhone). The server hands out the parts that are here; when the player asks for one that
/// isn't, that part — and the ones after it — move to the front of the transfer.
@MainActor
@Observable
final class PlaybackCenter {
    static let shared = PlaybackCenter()

    struct Session: Identifiable, Equatable {
        let id: UUID
        let title: String
        /// Merula has the screen: Tanzeel's own player stays closed.
        var inMerula = false
    }

    /// The open player.
    private(set) var session: Session?
    var playing: UUID? { session?.id }

    @ObservationIgnored private var filmIndexReady: Set<UUID> = []

    func isPlaying(_ id: UUID) -> Bool { session?.id == id }

    nonisolated static func isFilm(_ name: String) -> Bool {
        ["mp4", "m4v", "mov"].contains((name as NSString).pathExtension.lowercased())
    }
    /// Containers only Merula can read, also while they are still arriving.
    nonisolated static func isForMerula(_ name: String) -> Bool { ["mkv", "webm"].contains((name as NSString).pathExtension.lowercased()) }
    /// Films keep their index at an end of the file: both ends are cut into small parts and come first.
    nonisolated static func hasIndex(_ name: String) -> Bool { isFilm(name) || isForMerula(name) }
    private nonisolated static func isSong(_ name: String) -> Bool {
        ["mp3", "m4a"].contains((name as NSString).pathExtension.lowercased())
    }

    // MARK: Opening and closing

    /// Whether this unfinished transfer can be watched (formats Apple's player knows, in parts).
    func canPlay(_ item: DownloadItem) -> Bool {
        #if DEBUG
        if DemoDirector.isActive { return item.state == .downloading && (item.isStream || Self.isFilm(item.fileName)) }
        #endif
        guard item.state != .completed, !item.isQueued || item.bytesWritten > 0 else { return false }
        if item.isStream {
            guard let stream = StreamEngine.shared.watchable(item.id) else { return false }
            return Self.isPlayable(stream.tracks)
        }
        return item.pieces != nil && (Self.hasIndex(item.fileName) || Self.isSong(item.fileName)) && (item.isPrivate != true || !Self.isForMerula(item.fileName))
    }

    private static func isPlayable(_ tracks: [SegmentTrack]) -> Bool {
        guard (1...2).contains(tracks.count) else { return false }
        return tracks.allSatisfy { track in
            // One big file cut into byte ranges isn't a list of playable segments.
            if track.container == .fmp4, track.initSegment == nil { return false }
            return !track.segments.isEmpty
        }
    }

    func open(_ item: DownloadItem) {
        guard canPlay(item) else { return }
        if !item.isStream, Self.isForMerula(item.fileName) { return MerulaHost.shared.watch(item) }
        PlayServer.shared.start()
        session = Session(id: item.id, title: item.fileName)
        if item.state == .paused || item.state == .failed, !item.needsNewLink { DownloadManager.shared.resume(item.id) }
        DownloadManager.shared.fastLaneMoved()
    }

    /// The same preparations, with Merula in front.
    func openForMerula(_ item: DownloadItem) {
        PlayServer.shared.start()
        session = Session(id: item.id, title: item.fileName, inMerula: true)
        if item.state == .paused || item.state == .failed, !item.needsNewLink { DownloadManager.shared.resume(item.id) }
        DownloadManager.shared.fastLaneMoved()
    }

    func close() {
        guard let id = session?.id else { return }
        session = nil
        filmIndexReady.remove(id)
        PlayServer.shared.stop()
        DownloadManager.shared.watchingEnded(id)
    }

    // MARK: What the player opens

    func playerURL(_ id: UUID) -> URL? {
        #if DEBUG
        if DemoDirector.isActive { return DownloadPaths.documents.appendingPathComponent("demo-film.mp4") }
        #endif
        guard let item = DownloadManager.shared.items.first(where: { $0.id == id }) else { return nil }
        if item.state == .completed { return item.localURL }
        guard let base = PlayServer.shared.baseURL else { return nil }
        if item.isStream {
            guard let stream = StreamEngine.shared.watchable(id) else { return nil }
            return base.appendingPathComponent("s/\(id.uuidString)/" + (stream.tracks.count == 1 ? "t0.m3u8" : "master.m3u8"))
        }
        return base.appendingPathComponent("f/\(id.uuidString)." + (item.fileName as NSString).pathExtension.lowercased())
    }

    // MARK: How much is here

    /// Total length in seconds, when the transfer itself knows it (streams).
    func knownDuration(_ id: UUID) -> Double? {
        StreamEngine.shared.watchable(id).flatMap { $0.tracks.map(\.duration).max() }
    }

    /// Seconds that can be played from `time` without waiting. `duration` is needed for files.
    func secondsReady(_ id: UUID, from time: Double, duration: Double) -> Double {
        #if DEBUG
        if DemoDirector.isActive { return .infinity }
        #endif
        guard let item = DownloadManager.shared.items.first(where: { $0.id == id }) else { return 0 }
        if item.state == .completed { return .infinity }
        if item.isStream {
            guard let stream = StreamEngine.shared.watchable(id) else { return 0 }
            var least = Double.infinity
            for (t, track) in stream.tracks.enumerated() {
                if track.initSegment != nil, !stream.initDone[t] { return 0 }
                var clock = 0.0, ready = 0.0, reachedEnd = true
                for (i, segment) in track.segments.enumerated() {
                    let end = clock + segment.duration
                    if end > time {
                        guard stream.done[t][i] else { reachedEnd = false; break }
                        ready = end - time
                    }
                    clock = end
                }
                least = min(least, reachedEnd ? .infinity : ready)
            }
            return least
        }
        guard let pieces = item.pieces, item.totalBytes > 0, duration > 0 else { return 0 }
        let position = Int64(Double(item.totalBytes) * min(1, max(0, time / duration)))
        var end = position
        for piece in pieces.sorted(by: { $0.start < $1.start }) where piece.end >= position {
            guard piece.done else { return Double(end - position) / Double(item.totalBytes) * duration }
            end = piece.end + 1
        }
        return .infinity
    }

    enum Start: Equatable { case ready, waiting, impossible }

    /// Enough of the beginning (and the film's index, wherever it is) to start?
    func start(_ id: UUID) -> Start {
        #if DEBUG
        if DemoDirector.isActive { return .ready }
        #endif
        guard let item = DownloadManager.shared.items.first(where: { $0.id == id }) else { return .impossible }
        if item.state == .completed { return .ready }
        if item.isStream {
            guard let stream = StreamEngine.shared.watchable(id) else { return .waiting }
            let length = stream.tracks.map(\.duration).max() ?? 0
            if secondsReady(id, from: 0, duration: length) >= min(8, length) { return .ready }
            StreamEngine.shared.watching(id, segment: 0)
            return .waiting
        }
        guard item.pieces?.min(by: { $0.start < $1.start })?.done == true else {
            DownloadManager.shared.watching(id, from: 0)
            return .waiting
        }
        guard Self.isFilm(item.fileName), !filmIndexReady.contains(id) else { return .ready }
        switch filmIndex(item) {
        case .here:
            filmIndexReady.insert(id)
            DownloadManager.shared.watching(id, from: 0)
            return .ready
        case .missing(let position):
            DownloadManager.shared.watching(id, from: position)
            return .waiting
        case .unknown:
            return .impossible
        }
    }

    // MARK: MP4 index ("moov")

    private enum FilmIndex { case here, missing(Int64), unknown }

    /// Walks the file's top-level boxes to the index and checks that all of it has arrived.
    private func filmIndex(_ item: DownloadItem) -> FilmIndex {
        var offset: Int64 = 0
        for _ in 0..<64 {
            guard offset + 8 <= item.totalBytes else { return .unknown }
            guard let head = bytes(of: item, at: offset, count: 16) else { return .missing(offset) }
            guard head.count >= 8 else { return .unknown }
            var size = head[0..<4].reduce(Int64(0)) { $0 << 8 | Int64($1) }
            let type = String(decoding: head[4..<8], as: UTF8.self)
            if offset == 0, !["ftyp", "moov", "mdat", "free", "skip", "wide"].contains(type) { return .unknown }
            if size == 1, head.count == 16 { size = head[8..<16].reduce(Int64(0)) { $0 << 8 | Int64($1) } }
            if size == 0 { size = item.totalBytes - offset }
            guard size >= 8 else { return .unknown }
            if type == "moov" {
                let end = min(item.totalBytes, offset + size) - 1
                let gap = (item.pieces ?? []).sorted { $0.start < $1.start }
                    .first { $0.end >= offset && $0.start <= end && !$0.done }
                return gap.map { .missing(max(offset, $0.start)) } ?? .here
            }
            offset += size
        }
        return .unknown
    }

    private func bytes(of item: DownloadItem, at offset: Int64, count: Int) -> [UInt8]? {
        var out: [UInt8] = []
        var position = offset
        while out.count < count, position < item.totalBytes {
            guard case .file(let url, let start, let length) = part(of: item, at: position),
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            try? handle.seek(toOffset: UInt64(start))
            guard let data = try? handle.read(upToCount: min(count - out.count, Int(min(length, 64)))), !data.isEmpty else { return nil }
            out += [UInt8](data)
            position += Int64(data.count)
        }
        return out
    }

    // MARK: For the server

    enum Part { case file(URL, offset: Int64, length: Int64), missing, gone }

    func fileLength(_ id: UUID) -> Int64? {
        DownloadManager.shared.items.first { $0.id == id }.flatMap { $0.totalBytes > 0 ? $0.totalBytes : nil }
    }

    func filePart(_ id: UUID, at position: Int64) -> Part {
        guard isPlaying(id), let item = DownloadManager.shared.items.first(where: { $0.id == id }) else { return .gone }
        let found = part(of: item, at: position)
        if case .missing = found, filmIndexReady.contains(id) || !Self.isFilm(item.fileName) {
            DownloadManager.shared.watching(id, from: position)
        }
        return found
    }

    private func part(of item: DownloadItem, at position: Int64) -> Part {
        if item.state == .completed, let url = item.localURL {
            return .file(url, offset: position, length: item.totalBytes - position)
        }
        guard let piece = item.pieces?.first(where: { $0.start <= position && position <= $0.end }) else { return .gone }
        guard piece.done else { return .missing }
        let disk = DownloadPaths.bytesOnDisk(for: item.id, piece: piece)
        return .file(disk.url, offset: disk.offset + position - piece.start, length: piece.end - position + 1)
    }

    func playlist(_ id: UUID, name: String) -> String? {
        guard isPlaying(id), let stream = StreamEngine.shared.watchable(id) else { return nil }
        if name == "master.m3u8" {
            guard let video = stream.tracks.firstIndex(where: { $0.role != .audio }),
                  let audio = stream.tracks.firstIndex(where: { $0.role == .audio }) else { return nil }
            return """
            #EXTM3U
            #EXT-X-VERSION:7
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Audio",DEFAULT=YES,AUTOSELECT=YES,URI="t\(audio).m3u8"
            #EXT-X-STREAM-INF:BANDWIDTH=2000000,AUDIO="a"
            t\(video).m3u8

            """
        }
        guard name.hasPrefix("t"), let t = Int(name.dropFirst().prefix { $0.isNumber }), stream.tracks.indices.contains(t) else { return nil }
        let track = stream.tracks[t]
        let ext: String
        switch track.container {
        case .ts, .unknown: ext = "ts"
        case .fmp4: ext = "m4s"
        case .packedAudio: ext = "aac"
        }
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-PLAYLIST-TYPE:VOD", "#EXT-X-MEDIA-SEQUENCE:0",
                     "#EXT-X-TARGETDURATION:\(Int((track.segments.map(\.duration).max() ?? 10).rounded(.up)))"]
        if track.initSegment != nil { lines.append("#EXT-X-MAP:URI=\"\(t)/init.mp4\"") }
        for (i, segment) in track.segments.enumerated() {
            lines.append(String(format: "#EXTINF:%.5f,", segment.duration))
            lines.append("\(t)/\(i).\(ext)")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    enum SegmentAnswer { case ready(SegmentTrack), missing, gone }

    func segment(_ id: UUID, track t: Int, index i: Int) -> SegmentAnswer {
        guard isPlaying(id), let stream = StreamEngine.shared.watchable(id), stream.tracks.indices.contains(t),
              i < stream.tracks[t].segments.count else { return .gone }
        if i < 0 ? stream.initDone[t] : stream.done[t][i] { return .ready(stream.tracks[t]) }
        StreamEngine.shared.watching(id, segment: max(0, i))
        DownloadManager.shared.fastLaneMoved()
        return .missing
    }
}
