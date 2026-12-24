import Foundation
import Network

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]   // lowercased names

    var contentLength: Int { Int(headers["content-length"] ?? "") ?? 0 }
    var wantsClose: Bool { headers["connection"]?.lowercased() == "close" }

    static func parse(_ head: Data) -> HTTPRequest? {
        guard let text = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard requestLine.count >= 2 else { return nil }
        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])

        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            let queryString = String(target[target.index(after: q)...])
            for pair in queryString.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
                let value = parts.count > 1 ? (String(parts[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "") : ""
                query[key] = value
            }
        }
        path = path.removingPercentEncoding ?? path

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return HTTPRequest(method: method, path: path, query: query, headers: headers)
    }

    /// Parses "bytes=START-" or "bytes=START-END" for a file of `size` bytes.
    func range(for size: Int64) -> ClosedRange<Int64>? {
        guard let value = headers["range"], value.hasPrefix("bytes="), size > 0 else { return nil }
        let spec = value.dropFirst("bytes=".count)
        guard !spec.contains(",") else { return nil }
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            // suffix range: last N bytes
            guard let n = Int64(parts[1]), n > 0 else { return nil }
            return max(0, size - n)...(size - 1)
        }
        guard let start = Int64(parts[0]), start < size else { return nil }
        let end = parts[1].isEmpty ? size - 1 : min(size - 1, Int64(parts[1]) ?? (size - 1))
        guard end >= start else { return nil }
        return start...end
    }
}

/// One keep-alive HTTP/1.1 connection.
final class HTTPConnection {
    let connection: NWConnection
    private var buffer = Data()
    private static let headTerminator = Data("\r\n\r\n".utf8)

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    /// Returns nil when the client closed the connection between requests.
    func readRequest() async throws -> HTTPRequest? {
        while true {
            if let range = buffer.range(of: Self.headTerminator) {
                let head = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                buffer = Data(buffer[range.upperBound...])
                guard let request = HTTPRequest.parse(head) else { throw BarqError.protocolError("bad http head") }
                return request
            }
            if buffer.count > 64 * 1024 { throw BarqError.protocolError("http head too large") }
            guard let chunk = try await connection.receiveChunk(max: 64 * 1024) else {
                if buffer.isEmpty { return nil }
                throw BarqError.connectionClosed
            }
            buffer.append(chunk)
        }
    }

    /// Streams exactly `length` body bytes to `sink`.
    func readBody(length: Int, sink: (Data) throws -> Void) async throws {
        var remaining = length
        if !buffer.isEmpty, remaining > 0 {
            let take = min(remaining, buffer.count)
            try sink(buffer.subdata(in: buffer.startIndex..<(buffer.startIndex + take)))
            buffer = Data(buffer.dropFirst(take))
            remaining -= take
        }
        while remaining > 0 {
            guard let chunk = try await connection.receiveChunk(min: min(remaining, 131_072), max: min(remaining, NetConfig.ioChunk)) else {
                throw BarqError.connectionClosed
            }
            if chunk.isEmpty { continue }
            try sink(chunk)
            remaining -= chunk.count
        }
    }

    func readBodyData(length: Int, limit: Int = 1024 * 1024) async throws -> Data {
        guard length <= limit else { throw BarqError.protocolError("body too large") }
        var out = Data()
        try await readBody(length: length) { out.append($0) }
        return out
    }

    func respond(status: Int, headers: [(String, String)] = [], body: Data? = nil, keepAlive: Bool = true) async throws {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var all = headers
        if !all.contains(where: { $0.0.lowercased() == "content-length" }) {
            all.append(("Content-Length", String(body?.count ?? 0)))
        }
        all.append(("Connection", keepAlive ? "keep-alive" : "close"))
        all.append(("Cache-Control", "no-store"))
        for (name, value) in all { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        var data = Data(head.utf8)
        if let body { data.append(body) }
        try await connection.sendData(data)
    }

    func respondJSON(_ object: [String: Any], status: Int = 200) async throws {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        try await respond(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: body)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 416: return "Range Not Satisfiable"
        default: return "Error"
        }
    }
}
