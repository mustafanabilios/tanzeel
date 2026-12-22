import Foundation
import Network

/// A tiny HTTP server for the app's own player: bound to 127.0.0.1 (nothing outside this iPhone
/// can reach it), on a random port, behind a random path, and only while the player is open.
final class PlayServer: @unchecked Sendable {
    static let shared = PlayServer()

    private let queue = DispatchQueue(label: "tanzeel.play", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16?
    private var token = ""
    private var open: [ObjectIdentifier: Client] = [:]

    var baseURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return port.flatMap { URL(string: "http://127.0.0.1:\($0)/\(token)/") }
    }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        guard let made = try? NWListener(using: parameters) else {
            DiagnosticsLog.add("play: the local server couldn't start")
            return
        }
        token = UUID().uuidString
        let token = token
        made.stateUpdateHandler = { [weak self, weak made] state in
            guard let self else { return }
            self.lock.lock()
            if case .ready = state { self.port = made?.port?.rawValue }
            if case .failed(let error) = state {
                DiagnosticsLog.add("play: server failed \(error)")
                self.port = nil
                self.listener = nil
            }
            self.lock.unlock()
        }
        made.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let client = Client(connection, token: token) { [weak self] client in
                guard let self else { return }
                self.lock.lock(); self.open[ObjectIdentifier(client)] = nil; self.lock.unlock()
            }
            self.lock.lock(); self.open[ObjectIdentifier(client)] = client; self.lock.unlock()
            client.run(on: self.queue)
        }
        made.start(queue: queue)
        listener = made
    }

    /// iOS can take the port away while the app is suspended.
    func restart() {
        stop()
        start()
    }

    func stop() {
        lock.lock()
        let clients = Array(open.values)
        open.removeAll()
        listener?.cancel()
        listener = nil
        port = nil
        lock.unlock()
        clients.forEach { $0.cancel() }
    }

    // MARK: One connection

    private final class Client: @unchecked Sendable {
        private let connection: NWConnection
        private let token: String
        private let done: (Client) -> Void
        private let lock = NSLock()
        private var closed = false
        private var work: Task<Void, Never>?

        init(_ connection: NWConnection, token: String, done: @escaping (Client) -> Void) {
            self.connection = connection
            self.token = token
            self.done = done
        }

        private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

        func cancel() {
            lock.lock()
            let first = !closed
            closed = true
            lock.unlock()
            guard first else { return }
            work?.cancel()
            connection.cancel()
            done(self)
        }

        func run(on queue: DispatchQueue) {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.cancel()
                default: break
                }
            }
            connection.start(queue: queue)
            work = Task.detached(priority: .userInitiated) { [self] in
                var buffer = Data()
                while !isClosed, let request = await nextRequest(&buffer) {
                    guard await answer(request) else { break }
                }
                cancel()
            }
        }

        private struct Request { var method: String; var path: String; var range: (Int64, Int64?)? }

        private func nextRequest(_ buffer: inout Data) async -> Request? {
            let end = Data("\r\n\r\n".utf8)
            while true {
                if let found = buffer.range(of: end) {
                    let text = String(decoding: buffer[buffer.startIndex..<found.lowerBound], as: UTF8.self)
                    buffer = Data(buffer[found.upperBound...])
                    let lines = text.components(separatedBy: "\r\n")
                    let first = lines[0].split(separator: " ")
                    guard first.count >= 2 else { return nil }
                    var request = Request(method: String(first[0]), path: String(first[1]))
                    if let line = lines.first(where: { $0.lowercased().hasPrefix("range:") }), let eq = line.firstIndex(of: "=") {
                        let bounds = line[line.index(after: eq)...].split(separator: "-", omittingEmptySubsequences: false)
                        if let from = Int64(bounds.first?.trimmingCharacters(in: .whitespaces) ?? "") {
                            request.range = (from, bounds.count > 1 ? Int64(bounds[1].trimmingCharacters(in: .whitespaces)) : nil)
                        }
                    }
                    return request
                }
                guard buffer.count < 65_536, let more = await receive() else { return nil }
                buffer.append(more)
            }
        }

        private func receive() async -> Data? {
            await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, error in
                    continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
                }
            }
        }

        /// Completes when the system took the bytes, so nothing piles up in memory.
        private func send(_ data: Data) async -> Bool {
            await withCheckedContinuation { continuation in
                connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
            }
        }

        private func header(_ status: String, type: String, length: Int64, extra: String = "") -> Data {
            Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\n\(extra)Connection: keep-alive\r\n\r\n".utf8)
        }

        private func reply(_ data: Data, type: String, to request: Request) async -> Bool {
            var body = data[...]
            var head = header("200 OK", type: type, length: Int64(data.count))
            if let (from, to) = request.range, from < data.count {
                let end = min(Int64(data.count) - 1, to ?? Int64(data.count) - 1)
                body = data[(data.startIndex + Int(from))...(data.startIndex + Int(end))]
                head = header("206 Partial Content", type: type, length: end - from + 1,
                              extra: "Content-Range: bytes \(from)-\(end)/\(data.count)\r\n")
            }
            guard await send(head) else { return false }
            return request.method == "HEAD" ? true : await send(Data(body))
        }

        private func notFound() async -> Bool { await send(header("404 Not Found", type: "text/plain", length: 0)) }

        private func answer(_ request: Request) async -> Bool {
            let parts = request.path.split(separator: "/").map(String.init)
            guard parts.count >= 3, parts[0] == token else { return await notFound() }
            if parts[1] == "f", let id = UUID(uuidString: (parts[2] as NSString).deletingPathExtension) {
                return await file(id, ext: (parts[2] as NSString).pathExtension, request)
            }
            guard parts[1] == "s", let id = UUID(uuidString: parts[2]), parts.count >= 4 else { return await notFound() }
            if parts[3].hasSuffix(".m3u8") {
                guard let text = await PlaybackCenter.shared.playlist(id, name: parts[3]) else { return await notFound() }
                return await reply(Data(text.utf8), type: "application/vnd.apple.mpegurl", to: request)
            }
            guard parts.count == 5, let track = Int(parts[3]) else { return await notFound() }
            let name = parts[4] as NSString
            return await segment(id, track, name.hasPrefix("init") ? -1 : Int(name.deletingPathExtension) ?? -2, ext: name.pathExtension, request)
        }

        private func segment(_ id: UUID, _ track: Int, _ index: Int, ext: String, _ request: Request) async -> Bool {
            guard index >= -1 else { return await notFound() }
            while !isClosed {
                switch await PlaybackCenter.shared.segment(id, track: track, index: index) {
                case .gone: return await notFound()
                case .missing: try? await Task.sleep(for: .milliseconds(200))
                case .ready(let info):
                    guard let data = try? StreamAssembler.playableSegment(work: StreamEngine.workFolder(for: id), track: info,
                                                                         trackIndex: track, index: index) else { return await notFound() }
                    let type = ["ts": "video/mp2t", "aac": "audio/aac"][ext] ?? "video/mp4"
                    return await reply(data, type: type, to: request)
                }
            }
            return false
        }

        private func file(_ id: UUID, ext: String, _ request: Request) async -> Bool {
            guard let total = await PlaybackCenter.shared.fileLength(id) else { return await notFound() }
            let from = request.range?.0 ?? 0
            let to = min(total - 1, request.range?.1 ?? total - 1)
            guard from <= to else {
                return await send(header("416 Range Not Satisfiable", type: "text/plain", length: 0, extra: "Content-Range: bytes */\(total)\r\n"))
            }
            let type = ["mp3": "audio/mpeg", "m4a": "audio/mp4", "mov": "video/quicktime"][ext] ?? "video/mp4"
            let head = request.range == nil
                ? header("200 OK", type: type, length: total)
                : header("206 Partial Content", type: type, length: to - from + 1, extra: "Content-Range: bytes \(from)-\(to)/\(total)\r\n")
            guard await send(head) else { return false }
            if request.method == "HEAD" { return true }

            var position = from
            while position <= to, !isClosed {
                switch await PlaybackCenter.shared.filePart(id, at: position) {
                case .gone: return false
                case .missing: try? await Task.sleep(for: .milliseconds(200))
                case .file(let url, let offset, let length):
                    guard let handle = try? FileHandle(forReadingFrom: url) else {
                        // The part was just joined into the finished file: ask again.
                        try? await Task.sleep(for: .milliseconds(200))
                        continue
                    }
                    defer { try? handle.close() }
                    try? handle.seek(toOffset: UInt64(offset))
                    var left = min(length, to - position + 1)
                    while left > 0, !isClosed {
                        guard let chunk = try? handle.read(upToCount: Int(min(left, 262_144))), !chunk.isEmpty else { return false }
                        guard await send(chunk) else { return false }
                        left -= Int64(chunk.count)
                        position += Int64(chunk.count)
                    }
                }
            }
            return position > to
        }
    }
}
