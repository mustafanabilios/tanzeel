import Foundation

/// How the segments of a track are packaged.
enum SegmentContainer: String, Codable {
    /// MPEG-TS (.ts) — remuxed to MP4 on device by `TSRemuxer`.
    case ts
    /// Fragmented MP4 (CMAF / .m4s, HLS with EXT-X-MAP, DASH) — joined as is.
    case fmp4
    /// HLS "packed audio" (raw ADTS .aac with ID3 timestamps).
    case packedAudio
    /// Decided after the first segment arrives (by its first bytes).
    case unknown
}

/// AES-128 key of an HLS playlist (EXT-X-KEY METHOD=AES-128 — a clear key, not DRM).
struct SegmentKey: Codable, Hashable {
    var uri: URL
    /// Hex IV from the playlist; nil = derived from the segment's media sequence number.
    var iv: String?
}

/// One downloadable piece of a stream.
struct StreamSegment: Codable, Hashable {
    var url: URL
    /// "start-end" (inclusive) for byte-range segments.
    var range: String?
    var keyIndex: Int?
    /// Media sequence number (HLS IV default); index for DASH.
    var sequence: Int
    var duration: Double
}

/// The ordered segments of one track (video, audio, or both muxed).
struct SegmentTrack: Codable {
    enum Role: String, Codable { case muxed, video, audio }
    var role: Role
    var container: SegmentContainer
    var initSegment: StreamSegment?
    var segments: [StreamSegment]
    var keys: [SegmentKey]
    /// The media playlist / manifest it came from.
    var source: URL

    var duration: Double { segments.reduce(0) { $0 + $1.duration } }

    /// Same video, possibly behind a fresh link: same number of segments, same length.
    func matches(_ other: SegmentTrack) -> Bool {
        guard other.segments.count == segments.count else { return false }
        let a = duration, b = other.duration
        guard a > 0, b > 0 else { return true }
        return abs(a - b) <= max(1.5, a * 0.002)
    }
}

enum StreamPlanError: LocalizedError {
    case live
    case protected
    case empty

    var errorDescription: String? {
        switch self {
        case .live: return tr("هذا بث مباشر — لا يمكن حفظه كملف", "This is a live stream — it can't be saved as a file")
        case .protected: return tr("هذا الفيديو محمي (DRM) ولا يمكن حفظه", "This video is protected (DRM) and can't be saved")
        case .empty: return tr("ما لقينا أجزاء الفيديو في الرابط", "No video segments were found in the link")
        }
    }
}

/// Turns an HLS media playlist into a `SegmentTrack`.
enum HLSPlanner {
    static func plan(mediaPlaylist url: URL, headers: [String: String], role: SegmentTrack.Role) async throws -> SegmentTrack {
        let text = try await HLSInspector.fetch(url, headers: headers)
        return try parse(text, baseURL: url, role: role)
    }

    static func parse(_ text: String, baseURL url: URL, role: SegmentTrack.Role) throws -> SegmentTrack {
        var segments: [StreamSegment] = []
        var keys: [SegmentKey] = []
        var currentKey: Int?
        var initSegment: StreamSegment?
        var sequence = 0
        var pendingDuration: Double?
        var pendingRange: (length: Int64, offset: Int64?)?
        var lastRangeEnd: [URL: Int64] = [:]
        var ended = false
        var vod = false

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-ENDLIST") {
                ended = true
            } else if line.hasPrefix("#EXT-X-PLAYLIST-TYPE:") {
                vod = line.uppercased().hasSuffix("VOD")
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let attrs = HLSInspector.attributes(of: line)
                if HLSInspector.isDRM(attrs) { throw StreamPlanError.protected }
                let method = (attrs["METHOD"] ?? "NONE").uppercased()
                if method == "NONE" {
                    currentKey = nil
                } else if method == "AES-128", let uri = attrs["URI"], let keyURL = URL(string: uri, relativeTo: url)?.absoluteURL {
                    keys.append(SegmentKey(uri: keyURL, iv: attrs["IV"]))
                    currentKey = keys.count - 1
                } else {
                    throw StreamPlanError.protected
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = HLSInspector.attributes(of: line)
                if let uri = attrs["URI"], let mapURL = URL(string: uri, relativeTo: url)?.absoluteURL {
                    var range: String?
                    if let br = attrs["BYTERANGE"], let parsed = byteRange(br) {
                        let offset = parsed.offset ?? 0
                        range = "\(offset)-\(offset + parsed.length - 1)"
                    }
                    // Only the first map is used: a stream that switches init segments mid-way
                    // (rare, after a discontinuity) keeps the first one.
                    if initSegment == nil {
                        initSegment = StreamSegment(url: mapURL, range: range, keyIndex: nil, sequence: -1, duration: 0)
                    }
                }
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count)
                let number = value.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                pendingDuration = Double(number.trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingRange = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
            } else if line.hasPrefix("#") {
                continue
            } else if let duration = pendingDuration, let segmentURL = URL(string: line, relativeTo: url)?.absoluteURL {
                var range: String?
                if let pending = pendingRange {
                    let offset = pending.offset ?? lastRangeEnd[segmentURL] ?? 0
                    range = "\(offset)-\(offset + pending.length - 1)"
                    lastRangeEnd[segmentURL] = offset + pending.length
                }
                segments.append(StreamSegment(url: segmentURL, range: range, keyIndex: currentKey,
                                              sequence: sequence, duration: duration))
                sequence += 1
                pendingDuration = nil
                pendingRange = nil
            }
        }

        guard ended || vod else { throw StreamPlanError.live }
        guard !segments.isEmpty else { throw StreamPlanError.empty }

        let container: SegmentContainer
        if initSegment != nil {
            container = .fmp4
        } else {
            switch segments[0].url.pathExtension.lowercased() {
            case "ts", "tsv", "tsa", "m2ts", "mts": container = .ts
            case "aac", "adts": container = .packedAudio
            case "m4s", "mp4", "m4a", "m4v", "cmfv", "cmfa": container = .fmp4
            default: container = .unknown
            }
        }
        return SegmentTrack(role: role, container: container, initSegment: initSegment,
                            segments: segments, keys: keys, source: url)
    }

    /// "1024@2048" → (1024, 2048); "1024" → (1024, nil).
    private static func byteRange(_ text: String) -> (length: Int64, offset: Int64?)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "@")
        guard let length = Int64(parts.first ?? ""), length > 0 else { return nil }
        return (length, parts.count > 1 ? Int64(parts[1]) : nil)
    }
}

extension DASHTrackPlan {
    /// The DASH plan in the shared stream format (always fragmented MP4).
    func segmentTrack(role: SegmentTrack.Role, source: URL, duration: Double?) -> SegmentTrack {
        let each = (duration ?? 0) / Double(max(1, segments.count))
        let mapped = segments.enumerated().map { index, segment in
            StreamSegment(url: segment.url, range: segment.range, keyIndex: nil, sequence: index, duration: each)
        }
        let initSegment = initialization.map { StreamSegment(url: $0.url, range: $0.range, keyIndex: nil, sequence: -1, duration: 0) }
        return SegmentTrack(role: role, container: .fmp4, initSegment: initSegment, segments: mapped, keys: [], source: source)
    }
}
