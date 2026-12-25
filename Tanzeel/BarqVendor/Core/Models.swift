import Foundation
import Network
import UniformTypeIdentifiers

/// A file prepared for sending. The URL always points to a local file the app owns
/// (a copy in the outgoing cache), so it stays readable for the whole transfer.
struct OutgoingFile: Identifiable, Hashable {
    let id: UUID
    let url: URL
    let name: String
    let size: Int64

    init(url: URL, name: String? = nil) {
        self.id = UUID()
        self.url = url
        self.name = name ?? url.lastPathComponent
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        self.size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    var isMedia: Bool { FileKind.of(name: name).isMedia }

    #if DEBUG
    init(demo name: String, size: Int64) {
        id = UUID()
        url = URL(fileURLWithPath: "/dev/null")
        self.name = name
        self.size = size
    }
    #endif
}

/// A nearby iPhone running Barq, found over Bonjour (Wi-Fi or the direct peer-to-peer link).
struct PeerDevice: Identifiable, Hashable {
    let id: String          // the remote device's stable id (from TXT record)
    let name: String        // display name chosen by the remote user
    let endpoint: NWEndpointBox
    /// The direct (router-free) interface this phone was seen on, if any.
    var direct: NWInterface?
    /// When that phone started listening, by its own clock. iPhones remember old addresses of a phone for
    /// a long time, so the same phone can show up several times: only the latest is real.
    var since = 0

    static func == (lhs: PeerDevice, rhs: PeerDevice) -> Bool { lhs.id == rhs.id && lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(name) }
}

enum TransferDirection: String, Codable {
    case sent
    case received
}

enum TransferChannel: String, Codable {
    case iphone
    case android
    case browser
}

/// One line in the history list.
struct TransferRecord: Identifiable, Codable, Hashable {
    var id = UUID()
    var date = Date()
    var direction: TransferDirection
    var channel: TransferChannel
    var peerName: String
    var fileCount: Int
    var totalBytes: Int64
    var seconds: Double
    var savedToPhotos: Int = 0
    var savedToFiles: Int = 0
    var succeeded: Bool = true

    var averageSpeed: Double { seconds > 0 ? Double(totalBytes) / seconds : 0 }
}

/// Simple classification used for icons and for deciding what goes to Photos.
enum FileKind {
    case image, video, audio, pdf, archive, document, other

    static func of(name: String) -> FileKind {
        let ext = (name as NSString).pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) { return .document }
        return .other
    }

    var isMedia: Bool { self == .image || self == .video }

    var symbol: String {
        switch self {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "waveform"
        case .pdf: return "doc.richtext"
        case .archive: return "archivebox"
        case .document: return "doc.text"
        case .other: return "doc"
        }
    }
}

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        let value = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        let mb = value / 1_000_000
        let text = mb >= 100 ? String(format: "%.0f MB/s", mb) : mb >= 1 ? String(format: "%.1f MB/s", mb) : String(format: "%.0f KB/s", value / 1_000)
        // Keep number and unit in this order inside Arabic text.
        return "\u{2066}" + text + "\u{2069}"
    }

    /// "12 photos · 340 MB", or "3 files · 20 MB" when it isn't all photos and videos.
    static func summary(count: Int, bytes: Int64, allMedia: Bool) -> String {
        let what: String
        if allMedia {
            what = count == 1 ? BarqL10n.text("1 photo or video") : String(format: BarqL10n.text("%d photos and videos"), count)
        } else {
            what = count == 1 ? BarqL10n.text("1 file") : String(format: BarqL10n.text("%d files"), count)
        }
        return what + " · " + self.bytes(bytes)
    }

    /// Time left in words a child can follow.
    static func timeLeft(_ seconds: Double) -> String {
        if seconds < 5 { return BarqL10n.text("Almost done") }
        if seconds < 60 { return String(format: BarqL10n.text("%d seconds left"), Int((seconds / 5).rounded(.up)) * 5) }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes == 1 { return BarqL10n.text("1 minute left") }
        return String(format: BarqL10n.text("%d minutes left"), minutes)
    }
}

enum BarqError: LocalizedError {
    case connectionClosed
    case noRoute
    case cancelled          // by the person holding this phone
    case remoteCancelled
    case declined
    case busy
    case notEnoughSpace
    case needsUpdate
    case sessionGone
    case fileProblem(String)
    case protocolError(String)

    /// Worth reconnecting for? Everything except a plain lost connection is final.
    var isFinal: Bool {
        switch self {
        case .connectionClosed, .noRoute: return false
        default: return true
        }
    }

    var errorDescription: String? {
        switch self {
        case .connectionClosed, .sessionGone: return BarqL10n.text("The phones lost each other. Keep them close and try again.")
        case .noRoute: return BarqL10n.text("Couldn’t reach the other phone. Keep them close, with Wi‑Fi on.")
        case .cancelled, .remoteCancelled: return BarqL10n.text("The other phone stopped the transfer.")
        case .declined: return BarqL10n.text("The other phone said no.")
        case .busy: return BarqL10n.text("The other phone is busy. Try again in a moment.")
        case .notEnoughSpace: return BarqL10n.text("The other phone is full.")
        case .needsUpdate: return BarqL10n.text("Update Barq on both phones, then try again.")
        case .fileProblem(let name): return BarqL10n.text("Couldn’t read or save a file.") + " " + name
        case .protocolError(let detail): return BarqL10n.text("Something went wrong. Try again.") + " (\(detail))"
        }
    }
}
