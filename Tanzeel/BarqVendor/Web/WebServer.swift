import Foundation
import Network
import Security

struct WebClient: Identifiable, Equatable {
    let id: String
    let label: String
}

struct WebUpload: Identifiable, Equatable {
    let id: String
    let name: String
    let size: Int64
    var received: Int64
    var done: Bool
    var savedToPhotos: Bool
}

/// A tiny HTTP/1.1 server so any phone with a browser (Android, another iPhone, a laptop)
/// can send files to this iPhone and fetch files from it over the local network.
///
/// Every request must carry the session key from the QR code (`k`) and a per-browser id (`c`).
/// The first time a browser shows up, the iPhone user is asked to allow it.
final class WebServer {
    struct Snapshot {
        var pending: WebClient?
        var approved: [WebClient]
        var uploads: [WebUpload]
        var uploadedBytes: Int64
        var downloadedBytes: Int64
        var completedDownloads: Int
    }

    private final class Upload {
        let id: String
        let name: String
        let size: Int64
        let url: URL
        let received = ByteCounter()
        var done = false
        var finalizing = false
        var savedToPhotos = false

        init(id: String, name: String, size: Int64, url: URL) {
            self.id = id
            self.name = name
            self.size = size
            self.url = url
        }
    }

    let token: String
    /// Typed by hand instead of the token. It only leads to the page: the iPhone still has to say yes.
    let code = String(Int.random(in: 1000...9999))
    private var wrongCodes = 0
    private(set) var port: UInt16 = 0

    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var offered: [OutgoingFile] = []
    private var approved: [String: WebClient] = [:]
    private var approvedOrder: [String] = []
    private var denied: Set<String> = []
    private var pending: WebClient?
    private var uploads: [String: Upload] = [:]
    private var uploadOrder: [String] = []
    private var completedDownloads = 0
    private let uploadCounter = ByteCounter()
    private let downloadCounter = ByteCounter()
    private let folder: URL
    private let deviceName: String
    private let page: Data

    init(deviceName: String) {
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        self.deviceName = deviceName
        folder = FileStore.newFolder(in: FileStore.incomingRoot)
        if let url = Bundle.main.url(forResource: "index", withExtension: "html"),
           let data = try? Data(contentsOf: url) {
            page = data
        } else {
            page = Data("<!doctype html><title>Barq</title><p>Page missing.</p>".utf8)
        }
    }

    // MARK: Lifecycle

    /// Starts listening, preferring port 8080 so the address is easy to type.
    func start() async throws -> UInt16 {
        do {
            return try await startListener(port: 8080)
        } catch {
            return try await startListener(port: nil)
        }
    }

    /// Starts listening again on the same address if possible, so pages that are already open keep working.
    func reopen() async throws {
        let (old, port) = lock.withLock { (listener, self.port) }
        old?.cancel()
        try? await Task.sleep(nanoseconds: 200_000_000)
        do {
            _ = try await startListener(port: port)
        } catch {
            _ = try await startListener(port: nil)
        }
    }

    private func startListener(port: UInt16?) async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        let params = NWParameters(tls: nil, tcp: tcp)
        params.allowLocalEndpointReuse = true
        let listener: NWListener
        if let port, let nwPort = NWEndpoint.Port(rawValue: port) {
            listener = try NWListener(using: params, on: nwPort)
        } else {
            listener = try NWListener(using: params)
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        let ready: UInt16 = try await withCheckedThrowingContinuation { cont in
            let once = OnceFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.fire() { cont.resume(throwing: error) }
                    listener.cancel()
                case .cancelled:
                    if once.fire() { cont.resume(throwing: BarqError.cancelled) }
                default:
                    break
                }
            }
            listener.start(queue: DispatchQueue(label: "barq.web.listener"))
        }
        lock.withLock {
            self.listener = listener
            self.port = ready
        }
        return ready
    }

    func stop() {
        lock.lock()
        let listener = self.listener
        let open = Array(connections.values)
        self.listener = nil
        connections.removeAll()
        lock.unlock()
        listener?.cancel()
        open.forEach { $0.cancel() }
        let folder = self.folder
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: State shared with the UI

    func setOffered(_ files: [OutgoingFile]) {
        lock.lock(); offered = files; lock.unlock()
    }

    func resolvePending(allow: Bool) {
        lock.lock()
        if let client = pending {
            if allow {
                approved[client.id] = client
                approvedOrder.append(client.id)
            } else {
                denied.insert(client.id)
            }
        }
        pending = nil
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(
            pending: pending,
            approved: approvedOrder.compactMap { approved[$0] },
            uploads: uploadOrder.compactMap { id in
                guard let u = uploads[id] else { return nil }
                return WebUpload(id: u.id, name: u.name, size: u.size, received: min(u.received.value, u.size),
                                 done: u.done, savedToPhotos: u.savedToPhotos)
            },
            uploadedBytes: uploadCounter.value,
            downloadedBytes: downloadCounter.value,
            completedDownloads: completedDownloads
        )
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        lock.lock(); connections[ObjectIdentifier(connection)] = connection; lock.unlock()
        connection.start(queue: DispatchQueue(label: "barq.web.conn"))
        Task {
            let http = HTTPConnection(connection)
            do {
                while let request = try await http.readRequest() {
                    let keepAlive = try await self.route(request, http: http)
                    if !keepAlive || request.wantsClose { break }
                }
            } catch {
                // Client went away or sent garbage: just drop the connection.
            }
            connection.cancel()
            self.lock.withLock { self.connections[ObjectIdentifier(connection)] = nil }
        }
    }

    private enum Access { case ok, pending, denied, badKey }

    private func access(_ request: HTTPRequest) -> Access {
        guard request.query["k"] == token else { return .badKey }
        guard let client = request.query["c"], !client.isEmpty, client.count <= 64 else { return .badKey }
        lock.lock(); defer { lock.unlock() }
        if approved[client] != nil { return .ok }
        if denied.contains(client) { return .denied }
        if pending == nil {
            pending = WebClient(id: client, label: Self.label(from: request.headers["user-agent"] ?? ""))
        }
        return .pending
    }

    /// Returns whether the connection can stay open.
    private func route(_ request: HTTPRequest, http: HTTPConnection) async throws -> Bool {
        let path = request.path

        if path == "/" || path == "/index.html" {
            guard request.query["k"] == token else {
                try await http.respond(status: 403, headers: [("Content-Type", "text/html; charset=utf-8")],
                                       body: Data(Self.expiredPage.utf8))
                return true
            }
            try await http.respond(status: 200, headers: [("Content-Type", "text/html; charset=utf-8")], body: page)
            return true
        }

        if path.count == 5, Int(path.dropFirst()) != nil {
            let right = lock.withLock { () -> Bool in
                guard wrongCodes < 30 else { return false }
                if path.dropFirst() == code { return true }
                wrongCodes += 1
                return false
            }
            if right {
                try await http.respond(status: 302, headers: [("Location", "/?k=\(token)")])
            } else {
                try await http.respond(status: 403, headers: [("Content-Type", "text/html; charset=utf-8")],
                                       body: Data(Self.expiredPage.utf8))
            }
            return true
        }

        if path == "/favicon.ico" {
            try await http.respond(status: 204)
            return true
        }

        guard path.hasPrefix("/api/") else {
            try await http.respond(status: 404)
            return true
        }

        let state = access(request)

        if path == "/api/state" {
            switch state {
            case .badKey:
                try await http.respondJSON(["status": "expired"], status: 403)
            case .denied:
                try await http.respondJSON(["status": "denied"])
            case .pending:
                try await http.respondJSON(["status": "pending", "name": deviceName])
            case .ok:
                let files = lock.withLock {
                    offered.map { ["id": $0.id.uuidString, "name": $0.name, "size": $0.size] as [String: Any] }
                }
                try await http.respondJSON(["status": "approved", "name": deviceName, "files": files])
            }
            return true
        }

        guard state == .ok else {
            // Drain any body so the connection stays usable.
            if request.contentLength > 0 && request.contentLength <= 64 * 1024 * 1024 {
                try await http.readBody(length: request.contentLength) { _ in }
            } else if request.contentLength > 0 {
                return false
            }
            try await http.respondJSON(["status": state == .denied ? "denied" : "pending"], status: 403)
            return true
        }

        let parts = path.split(separator: "/").map(String.init)   // ["api", "upload", id, "done"]

        if request.method == "POST", path == "/api/upload" {
            return try await startUploads(request, http: http)
        }
        if request.method == "PUT", parts.count == 3, parts[1] == "upload" {
            return try await receiveChunk(id: parts[2], request: request, http: http)
        }
        if request.method == "POST", parts.count == 4, parts[1] == "upload", parts[3] == "done" {
            return try await finishUpload(id: parts[2], http: http)
        }
        if (request.method == "GET" || request.method == "HEAD"), parts.count == 3, parts[1] == "file" {
            return try await serveFile(id: parts[2], request: request, http: http)
        }
        try await http.respond(status: 404)
        return true
    }

    // MARK: Uploads (browser → iPhone)

    private func startUploads(_ request: HTTPRequest, http: HTTPConnection) async throws -> Bool {
        let body = try await http.readBodyData(length: request.contentLength)
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let files = json["files"] as? [[String: Any]], !files.isEmpty, files.count <= 5000 else {
            try await http.respondJSON(["error": "bad request"], status: 400)
            return true
        }
        let total = files.reduce(Int64(0)) { $0 + ((($1["size"] as? NSNumber)?.int64Value) ?? 0) }
        if total + 100 * 1024 * 1024 > FileStore.availableSpace() {
            try await http.respondJSON(["error": "space"], status: 413)
            return true
        }
        var ids: [String] = []
        for file in files {
            let name = FileStore.sanitize((file["name"] as? String) ?? "File")
            let size = max(0, ((file["size"] as? NSNumber)?.int64Value) ?? 0)
            let id = UUID().uuidString
            let url = FileStore.uniqueURL(in: folder, name: name)
            try FileStore.preallocate(url, size: size)
            let upload = Upload(id: id, name: name, size: size, url: url)
            lock.withLock {
                uploads[id] = upload
                uploadOrder.append(id)
            }
            ids.append(id)
        }
        try await http.respondJSON(["ids": ids])
        return true
    }

    private func upload(_ id: String) -> Upload? {
        lock.lock(); defer { lock.unlock() }
        return uploads[id]
    }

    private func receiveChunk(id: String, request: HTTPRequest, http: HTTPConnection) async throws -> Bool {
        let length = request.contentLength
        guard let upload = upload(id), !upload.done,
              let offset = Int64(request.query["offset"] ?? ""), offset >= 0,
              offset + Int64(length) <= upload.size else {
            if length > 0 { return false }
            try await http.respondJSON(["error": "bad chunk"], status: 400)
            return true
        }
        let handle = try FileHandle(forWritingTo: upload.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        try await http.readBody(length: length) { chunk in
            try handle.write(contentsOf: chunk)
            upload.received.add(chunk.count)
            self.uploadCounter.add(chunk.count)
        }
        try await http.respondJSON(["ok": true])
        return true
    }

    private func finishUpload(id: String, http: HTTPConnection) async throws -> Bool {
        let (upload, shouldFinalize) = lock.withLock { () -> (Upload?, Bool) in
            let upload = uploads[id]
            let should = upload != nil && !(upload!.done || upload!.finalizing)
            if should { upload!.finalizing = true }
            return (upload, should)
        }
        guard let upload else {
            try await http.respondJSON(["error": "unknown"], status: 404)
            return true
        }
        if shouldFinalize {
            let result = await FileStore.finalize([(url: upload.url, name: upload.name)])
            lock.withLock {
                upload.done = true
                upload.savedToPhotos = result.photos > 0
                upload.received.set(upload.size)
            }
        }
        try await http.respondJSON(["ok": true, "photos": upload.savedToPhotos])
        return true
    }

    // MARK: Downloads (iPhone → browser)

    private func serveFile(id: String, request: HTTPRequest, http: HTTPConnection) async throws -> Bool {
        let file = lock.withLock { offered.first { $0.id.uuidString == id } }
        guard let file, FileManager.default.fileExists(atPath: file.url.path) else {
            try await http.respond(status: 404)
            return true
        }
        let size = file.size
        var start: Int64 = 0
        var end: Int64 = max(0, size - 1)
        var status = 200
        if request.headers["range"] != nil {
            guard let range = request.range(for: size) else {
                try await http.respond(status: 416, headers: [("Content-Range", "bytes */\(size)")])
                return true
            }
            start = range.lowerBound
            end = range.upperBound
            status = 206
        }
        let length = size == 0 ? 0 : end - start + 1
        var headers: [(String, String)] = [
            ("Content-Type", "application/octet-stream"),
            ("Content-Disposition", Self.contentDisposition(file.name)),
            ("Accept-Ranges", "bytes"),
            ("Content-Length", String(length))
        ]
        if status == 206 { headers.append(("Content-Range", "bytes \(start)-\(end)/\(size)")) }
        try await http.respond(status: status, headers: headers, body: nil)
        guard request.method == "GET", length > 0 else { return true }

        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        var remaining = length
        while remaining > 0 {
            let want = Int(min(Int64(2 * 1024 * 1024), remaining))
            guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else { return false }
            try await http.connection.sendData(chunk)
            remaining -= Int64(chunk.count)
            downloadCounter.add(chunk.count)
        }
        if end == size - 1 {
            lock.withLock { completedDownloads += 1 }
        }
        return true
    }

    // MARK: Helpers

    static func contentDisposition(_ name: String) -> String {
        let ascii = name.unicodeScalars.map { $0.isASCII && $0 != "\"" && $0 != "\\" && $0.value >= 32 ? String($0) : "_" }.joined()
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ascii
        return "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
    }

    static func label(from userAgent: String) -> String {
        if userAgent.contains("Android") { return BarqL10n.text("Android phone") }
        if userAgent.contains("iPhone") { return BarqL10n.text("iPhone browser") }
        if userAgent.contains("iPad") { return BarqL10n.text("iPad browser") }
        if userAgent.contains("Macintosh") || userAgent.contains("Windows") || userAgent.contains("Linux") {
            return BarqL10n.text("Computer browser")
        }
        return BarqL10n.text("Browser")
    }

    static let expiredPage = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Barq</title><style>body{font-family:-apple-system,Roboto,system-ui,sans-serif;background:#fff;color:#000;
    display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0;text-align:center;padding:24px}
    @media(prefers-color-scheme:dark){body{background:#000;color:#fff}}</style></head>
    <body><div><h2>Barq</h2><p>This link has expired. Scan the QR code on the iPhone again.</p>
    <p dir="rtl">انتهت صلاحية هذا الرابط. امسح رمز QR على الآيفون مرة أخرى.</p></div></body></html>
    """
}
