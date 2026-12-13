import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A byte-addressable piece of a DASH track (an init segment or a media segment).
struct DASHSegment: Codable, Hashable {
    var url: URL
    /// "start-end" for SegmentList / indexed files, nil for the whole resource.
    var range: String?
}

/// Everything needed to fetch one Representation: init segment + media segments, in order.
struct DASHTrackPlan: Codable {
    var representationID: String
    var initialization: DASHSegment?
    var segments: [DASHSegment]
}

enum DASHError: LocalizedError {
    case notManifest
    case unsupportedFormat
    case noSegments

    var errorDescription: String? {
        switch self {
        case .notManifest:
            return tr("الرابط مش بث فيديو صالح", "This link isn't a valid video stream")
        case .unsupportedFormat:
            return tr("صيغة الفيديو هذه غير مدعومة على iPhone (WebM / VP9).",
                      "This video format isn't supported on iPhone (WebM / VP9).")
        case .noSegments:
            return tr("ما قدرنا نقرأ أجزاء الفيديو من الملف.", "Couldn't read the video's segments from the manifest.")
        }
    }
}

/// Reads MPEG-DASH manifests (.mpd): lists qualities and audio tracks, detects DRM and live
/// streams, and turns a chosen Representation into a flat list of segment URLs.
///
/// Supports SegmentTemplate (with $Number$ / $Time$ / SegmentTimeline), SegmentList and
/// single-file Representations (BaseURL / SegmentBase). Only MP4-family tracks that
/// AVFoundation can mux on device are offered (H.264, HEVC, Dolby Vision, AAC, AC-3, E-AC-3).
enum DASHManifest {

    // MARK: - Inspect (for the quality sheet)

    static func inspect(url: URL, headers: [String: String]) async throws -> StreamInfo {
        let doc = try await load(url: url, headers: headers)
        let mpd = doc.root

        let isLive = (mpd["type"] ?? "static").lowercased() == "dynamic"
        let duration = presentationDuration(mpd: mpd)
        guard let period = mainPeriod(mpd: mpd) else { throw DASHError.notManifest }

        var protected = false
        var videos: [StreamVariant] = []
        var audios: [StreamAudioTrack] = []
        var sawUnsupported = false

        for set in period.node.children(named: "AdaptationSet") {
            let kind = contentType(of: set)
            if kind == "text" || kind == "image" { continue }
            if !set.children(named: "ContentProtection").isEmpty { protected = true }

            for rep in set.children(named: "Representation") {
                if !rep.children(named: "ContentProtection").isEmpty { protected = true }
                let mime = (rep["mimeType"] ?? set["mimeType"] ?? "").lowercased()
                let codecs = rep["codecs"] ?? set["codecs"]
                let repKind = kind ?? contentType(mime: mime, codecs: codecs)
                guard let id = rep["id"], !id.isEmpty else { continue }
                guard isPlayable(mime: mime, codecs: codecs) else { sawUnsupported = true; continue }
                let bandwidth = Int(rep["bandwidth"] ?? "") ?? 0

                if repKind == "audio" {
                    audios.append(StreamAudioTrack(id: id,
                                                   language: set["lang"] ?? rep["lang"],
                                                   name: set["label"] ?? set.child(named: "Label")?.text ?? rep["label"],
                                                   bandwidth: bandwidth,
                                                   codecs: codecs,
                                                   isDefault: set.children(named: "Role").contains { $0["value"] == "main" }))
                } else if repKind == "video" {
                    let width = Int(rep["width"] ?? set["width"] ?? "")
                    let height = Int(rep["height"] ?? set["height"] ?? "")
                    let fps = frameRate(rep["frameRate"] ?? set["frameRate"])
                    var label = height.map { "\($0)p" } ?? (bandwidth > 0 ? "\(bandwidth / 1000) kbps" : tr("الجودة الأصلية", "Original"))
                    if let fps, fps > 31, height != nil { label += " \(Int(fps.rounded()))" }
                    videos.append(StreamVariant(id: id, url: url, bandwidth: bandwidth, averageBandwidth: nil,
                                                width: width, height: height, codecs: codecs, frameRate: fps,
                                                isAudioOnly: false, label: label))
                }
            }
        }

        if videos.isEmpty && audios.isEmpty {
            if protected { return StreamInfo(kind: .dash, masterURL: url, variants: [], duration: duration, isProtected: true, isLive: isLive) }
            throw sawUnsupported ? DASHError.unsupportedFormat : DASHError.notManifest
        }

        // Best first; for equal heights prefer the higher bitrate. Drop exact duplicates.
        videos.sort { ($0.height ?? 0, $0.bandwidth) > ($1.height ?? 0, $1.bandwidth) }
        var seen = Set<String>()
        videos = videos.filter { seen.insert("\($0.height ?? 0)-\($0.codecName ?? "")-\($0.bandwidth / 50_000)").inserted }

        // One entry per language / name: keep the best bitrate of each.
        var bestAudio: [String: StreamAudioTrack] = [:]
        for track in audios {
            let key = "\(track.language ?? "")|\(track.name ?? "")"
            if let current = bestAudio[key], current.bandwidth >= track.bandwidth { continue }
            bestAudio[key] = track
        }
        let tracks = bestAudio.values.sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return ($0.language ?? "") < ($1.language ?? "")
        }

        // Audio-only must still be offered when the manifest has no video at all.
        if videos.isEmpty, let first = tracks.first {
            return StreamInfo(kind: .dash, masterURL: url,
                              variants: [StreamVariant(id: first.id, url: url, bandwidth: first.bandwidth, averageBandwidth: nil,
                                                       width: nil, height: nil, codecs: first.codecs, frameRate: nil,
                                                       isAudioOnly: true, label: tr("صوت", "Audio"))],
                              duration: duration, isProtected: protected, isLive: isLive, audioTracks: tracks)
        }

        return StreamInfo(kind: .dash, masterURL: url, variants: videos, duration: duration,
                          isProtected: protected, isLive: isLive, audioTracks: tracks)
    }

    // MARK: - Plan (for the downloader)

    /// Builds the ordered segment list of one Representation of the manifest's main period.
    static func plan(url: URL, headers: [String: String], representationID: String) async throws -> DASHTrackPlan {
        let doc = try await load(url: url, headers: headers)
        let mpd = doc.root
        guard let period = mainPeriod(mpd: mpd) else { throw DASHError.notManifest }
        if (mpd["type"] ?? "static").lowercased() == "dynamic" { throw DASHError.notManifest }

        for set in period.node.children(named: "AdaptationSet") {
            for rep in set.children(named: "Representation") where rep["id"] == representationID {
                let base = resolveBase(doc.url, [mpd, period.node, set, rep])
                let plan = try buildPlan(rep: rep, set: set, period: period, base: base)
                guard !plan.segments.isEmpty else { throw DASHError.noSegments }
                return plan
            }
        }
        throw DASHError.noSegments
    }

    private static func buildPlan(rep: XMLNodeLite, set: XMLNodeLite, period: Period, base: URL) throws -> DASHTrackPlan {
        let repID = rep["id"] ?? ""
        let bandwidth = rep["bandwidth"] ?? ""

        // SegmentTemplate (Representation overrides AdaptationSet overrides Period).
        let templates = [period.node.child(named: "SegmentTemplate"), set.child(named: "SegmentTemplate"), rep.child(named: "SegmentTemplate")].compactMap { $0 }
        if !templates.isEmpty {
            var attrs: [String: String] = [:]
            for t in templates { attrs.merge(t.attributes) { _, new in new } }
            let timeline = templates.last { $0.child(named: "SegmentTimeline") != nil }?.child(named: "SegmentTimeline")
            guard let media = attrs["media"] else { throw DASHError.noSegments }
            let timescale = Double(attrs["timescale"] ?? "") ?? 1
            let startNumber = Int(attrs["startNumber"] ?? "") ?? 1
            let pto = Double(attrs["presentationTimeOffset"] ?? "") ?? 0

            var initSeg: DASHSegment?
            if let initialization = attrs["initialization"] {
                let path = substitute(initialization, id: repID, bandwidth: bandwidth, number: nil, time: nil)
                if let u = URL(string: path, relativeTo: base)?.absoluteURL { initSeg = DASHSegment(url: u) }
            }

            var segments: [DASHSegment] = []
            func add(number: Int, time: Int64?) {
                let path = substitute(media, id: repID, bandwidth: bandwidth, number: number, time: time)
                if let u = URL(string: path, relativeTo: base)?.absoluteURL { segments.append(DASHSegment(url: u)) }
            }

            if let timeline {
                var number = startNumber
                var current: Int64 = 0
                let end = period.duration.map { Int64($0 * timescale + pto) }
                for s in timeline.children(named: "S") {
                    if let t = Int64(s["t"] ?? "") { current = t }
                    guard let d = Int64(s["d"] ?? ""), d > 0 else { continue }
                    var repeats = Int(s["r"] ?? "") ?? 0
                    if repeats < 0 {
                        // Repeat until the end of the period.
                        if let end {
                            repeats = max(0, Int((Double(end - current) / Double(d)).rounded(.up)) - 1)
                        } else {
                            repeats = 0
                        }
                    }
                    for _ in 0...repeats {
                        add(number: number, time: current)
                        number += 1
                        current += d
                        if segments.count > 50_000 { throw DASHError.noSegments }
                    }
                }
            } else if let d = Double(attrs["duration"] ?? ""), d > 0, let total = period.duration {
                let count = Int((total * timescale / d).rounded(.up))
                guard count > 0, count < 50_000 else { throw DASHError.noSegments }
                for i in 0..<count { add(number: startNumber + i, time: Int64(Double(i) * d + pto)) }
            } else {
                throw DASHError.noSegments
            }
            return DASHTrackPlan(representationID: repID, initialization: initSeg, segments: segments)
        }

        // SegmentList.
        if let list = rep.child(named: "SegmentList") ?? set.child(named: "SegmentList") {
            var initSeg: DASHSegment?
            if let i = list.child(named: "Initialization") {
                let u = i["sourceURL"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL } ?? base
                initSeg = DASHSegment(url: u, range: i["range"])
            }
            let segments: [DASHSegment] = list.children(named: "SegmentURL").compactMap { s in
                let u = s["media"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL } ?? base
                return DASHSegment(url: u, range: s["mediaRange"])
            }
            return DASHTrackPlan(representationID: repID, initialization: initSeg, segments: segments)
        }

        // A single file (BaseURL, optionally indexed by SegmentBase): fetch it whole.
        return DASHTrackPlan(representationID: repID, initialization: nil, segments: [DASHSegment(url: base)])
    }

    // MARK: - Helpers

    private struct Period {
        var node: XMLNodeLite
        var duration: Double?
    }

    /// The period with the longest duration — skips pre-roll / ad periods.
    private static func mainPeriod(mpd: XMLNodeLite) -> Period? {
        let periods = mpd.children(named: "Period")
        guard !periods.isEmpty else { return nil }
        let total = presentationDuration(mpd: mpd)
        var result: [Period] = []
        for (index, p) in periods.enumerated() {
            var duration = p["duration"].flatMap(isoDuration)
            if duration == nil {
                let start = p["start"].flatMap(isoDuration) ?? 0
                if index + 1 < periods.count, let next = periods[index + 1]["start"].flatMap(isoDuration) {
                    duration = next - start
                } else if let total {
                    duration = total - start
                }
            }
            result.append(Period(node: p, duration: duration))
        }
        return result.max { ($0.duration ?? 0) < ($1.duration ?? 0) }
    }

    private static func presentationDuration(mpd: XMLNodeLite) -> Double? {
        mpd["mediaPresentationDuration"].flatMap(isoDuration)
    }

    /// "PT1H2M3.5S", "P1DT2H" → seconds.
    static func isoDuration(_ text: String) -> Double? {
        var seconds = 0.0
        var number = ""
        var inTime = false
        for c in text.uppercased() {
            switch c {
            case "P": continue
            case "T": inTime = true
            case "0"..."9", ".": number.append(c)
            default:
                guard let value = Double(number) else { return nil }
                number = ""
                switch c {
                case "Y": seconds += value * 31_536_000
                case "M": seconds += inTime ? value * 60 : value * 2_592_000
                case "W": seconds += value * 604_800
                case "D": seconds += value * 86_400
                case "H": seconds += value * 3600
                case "S": seconds += value
                default: return nil
                }
            }
        }
        return seconds > 0 ? seconds : nil
    }

    private static func frameRate(_ text: String?) -> Double? {
        guard let text else { return nil }
        let parts = text.split(separator: "/")
        if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0 { return a / b }
        return Double(text)
    }

    private static func contentType(of set: XMLNodeLite) -> String? {
        if let type = set["contentType"]?.lowercased() { return type }
        let mime = set["mimeType"]?.lowercased() ?? ""
        if mime.hasPrefix("video") { return "video" }
        if mime.hasPrefix("audio") { return "audio" }
        if mime.hasPrefix("text") || mime.contains("ttml") || mime.contains("vtt") { return "text" }
        if mime.hasPrefix("image") { return "image" }
        return nil
    }

    private static func contentType(mime: String, codecs: String?) -> String {
        if mime.hasPrefix("audio") { return "audio" }
        if mime.hasPrefix("video") { return "video" }
        let c = (codecs ?? "").lowercased()
        if ["avc", "hvc", "hev", "dvh", "av01", "vp0"].contains(where: c.contains) { return "video" }
        return "audio"
    }

    /// MP4-family tracks AVFoundation can mux with passthrough.
    private static func isPlayable(mime: String, codecs: String?) -> Bool {
        if mime.contains("webm") { return false }
        guard mime.isEmpty || mime.contains("mp4") else { return false }
        guard let codecs = codecs?.lowercased(), !codecs.isEmpty else { return true }
        let allowed = ["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "mp4a", "ac-3", "ec-3"]
        return codecs.split(separator: ",").allSatisfy { codec in
            let c = codec.trimmingCharacters(in: .whitespaces)
            return allowed.contains { c.hasPrefix($0) }
        }
    }

    /// $RepresentationID$, $Number%05d$, $Time$, $Bandwidth$, $$.
    private static func substitute(_ template: String, id: String, bandwidth: String, number: Int?, time: Int64?) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "$") {
            out += rest[rest.startIndex..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "$") else { out += rest[open...]; return out }
            let token = String(rest[afterOpen..<close])
            rest = rest[rest.index(after: close)...]
            if token.isEmpty { out += "$"; continue }
            let parts = token.split(separator: "%", maxSplits: 1)
            let name = String(parts[0])
            let width = parts.count == 2 ? Int(parts[1].dropFirst().dropLast()) ?? 0 : 0
            func pad(_ value: String) -> String {
                value.count >= width ? value : String(repeating: "0", count: width - value.count) + value
            }
            switch name {
            case "RepresentationID": out += id
            case "Number": out += pad(String(number ?? 0))
            case "Time": out += pad(String(time ?? 0))
            case "Bandwidth": out += pad(bandwidth)
            default: out += "$" + token + "$"
            }
        }
        out += rest
        return out
    }

    /// Resolves the BaseURL chain MPD → Period → AdaptationSet → Representation.
    private static func resolveBase(_ manifest: URL, _ chain: [XMLNodeLite]) -> URL {
        var base = manifest
        for node in chain {
            if let text = node.child(named: "BaseURL")?.text.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty, let u = URL(string: text, relativeTo: base)?.absoluteURL {
                base = u
            }
        }
        return base
    }

    private struct Document {
        var root: XMLNodeLite
        var url: URL
    }

    private static func load(url: URL, headers: [String: String]) async throws -> Document {
        let text = try await HLSInspector.fetch(url, headers: headers)
        guard text.contains("<MPD") || text.contains(":MPD") else { throw DASHError.notManifest }
        guard let root = XMLNodeLite.parse(Data(text.utf8)), root.name == "MPD" else { throw DASHError.notManifest }
        if let location = root.child(named: "Location")?.text.trimmingCharacters(in: .whitespacesAndNewlines),
           let moved = URL(string: location, relativeTo: url)?.absoluteURL, moved != url {
            // The manifest moved: read it from its new place (once).
            let movedText = try await HLSInspector.fetch(moved, headers: headers)
            if let movedRoot = XMLNodeLite.parse(Data(movedText.utf8)), movedRoot.name == "MPD" {
                return Document(root: movedRoot, url: moved)
            }
        }
        return Document(root: root, url: url)
    }
}

// MARK: - A tiny XML tree

/// Minimal DOM built with `XMLParser`; element names are stored without namespace prefixes.
final class XMLNodeLite {
    let name: String
    let attributes: [String: String]
    private(set) var children: [XMLNodeLite] = []
    fileprivate(set) var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    subscript(_ key: String) -> String? { attributes[key] }

    func children(named name: String) -> [XMLNodeLite] { children.filter { $0.name == name } }
    func child(named name: String) -> XMLNodeLite? { children.first { $0.name == name } }

    static func parse(_ data: Data) -> XMLNodeLite? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return nil }
        return builder.root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNodeLite?
        var stack: [XMLNodeLite] = []

        private func strip(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            var attrs: [String: String] = [:]
            for (k, v) in attributeDict { attrs[strip(k)] = v }
            let node = XMLNodeLite(name: strip(elementName), attributes: attrs)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }
    }
}
