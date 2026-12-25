import Foundation
import Network

/// Barq protocol, version 2. The Android side is Wire.java; the two must stay in step.
///
/// Control connection, one per transfer: frame = [u32 length][u8 type][JSON], length = type + JSON.
/// Data connections, several per transfer: a `dataHello` frame, then binary records:
///   sender   → [0x07][file u32][offset u64][length u32] + bytes, and [0x0F] when nothing is left
///   receiver → [0x08][file u32][offset u64] once those bytes are written
/// Link connection (iPhone to Android, while the two are paired): hello / helloOK, then pings.
///
/// If the control connection drops, the sender opens a new one and sends `resume`; the receiver
/// answers with where things stand (accept, complete or decline) and the transfer carries on.
enum FrameType: UInt8 {
    case offer = 1
    case accept = 2
    case decline = 3
    case cancel = 4
    case complete = 5
    case dataHello = 6
    case resume = 7
    case hello = 9
    case helloOK = 10
    case ping = 11
}

enum DataRecord {
    static let segment: UInt8 = 0x07
    static let ack: UInt8 = 0x08
    static let end: UInt8 = 0x0F
    static let segmentHeaderSize = 16   // after the type byte
    static let ackSize = 12             // after the type byte
}

struct OfferFile: Codable, Hashable {
    var name: String
    var size: Int64
}

struct OfferMessage: Codable {
    var version: Int
    var sessionID: String
    var senderID: String
    var senderName: String
    var files: [OfferFile]
    var streams: Int
    var token: String?
    /// A small JPEG of the first photo in base64, for the screen only. Barq 1.1 neither sends nor reads it.
    var picture: String?

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

struct DeclineMessage: Codable {
    enum Reason: String, Codable { case declined, busy, space, update, unknown }
    var reason: Reason
}

struct SessionMessage: Codable {
    var sessionID: String
}

struct DataHelloMessage: Codable {
    var sessionID: String
    var stream: Int
}

struct CompleteMessage: Codable {
    var savedToPhotos: Int
    var savedToFiles: Int
}

struct HelloMessage: Codable {
    var version: Int
    var token: String
    var id: String
    var name: String
    var port: Int
}

struct HelloReply: Codable {
    var id: String
    var name: String
    var version: Int
}

struct EmptyMessage: Codable {}

enum Wire {
    static let maxFrame = 4 * 1024 * 1024

    static func frame<T: Encodable>(_ type: FrameType, _ body: T) throws -> Data {
        let payload = try JSONEncoder().encode(body)
        var data = Data(capacity: payload.count + 5)
        data.appendBE(UInt32(payload.count + 1))
        data.append(type.rawValue)
        data.append(payload)
        return data
    }

    /// Skips frame types this version doesn't know, so newer apps can add some.
    static func readFrame(_ conn: NWConnection) async throws -> (FrameType, Data) {
        while true {
            let header = try await conn.receiveExactly(4)
            let length = Int(header.readBE(UInt32.self, at: 0))
            guard length >= 1, length <= maxFrame else { throw BarqError.protocolError("frame size \(length)") }
            let body = try await conn.receiveExactly(length)
            if let type = FrameType(rawValue: body[body.startIndex]) {
                return (type, Data(body.dropFirst()))
            }
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw BarqError.protocolError("bad \(type)")
        }
    }

    static func segmentHeader(_ segment: Segment) -> Data {
        var data = Data(capacity: 17)
        data.append(DataRecord.segment)
        data.appendBE(UInt32(segment.file))
        data.appendBE(UInt64(segment.offset))
        data.appendBE(UInt32(segment.length))
        return data
    }

    static func ack(fileIndex: Int, offset: Int64) -> Data {
        var data = Data(capacity: 13)
        data.append(DataRecord.ack)
        data.appendBE(UInt32(fileIndex))
        data.appendBE(UInt64(offset))
        return data
    }
}

/// A frame connection that keeps itself honest: it pings regularly and closes when the other
/// phone goes silent or the network under it disappears, so the session can reconnect fast.
final class ControlLink {
    let connection: NWConnection
    private let lock = NSLock()
    private var lastHeard = CFAbsoluteTimeGetCurrent()
    private var closed = false
    private var timer: DispatchSourceTimer?
    private var spoken = false
    /// Called once, when the first frame of any kind arrives: proof that the app at the other end is awake.
    var onFirstWord: (() -> Void)?

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func send<T: Encodable>(_ type: FrameType, _ body: T) async throws {
        try await connection.sendData(Wire.frame(type, body))
    }

    /// Sends without waiting. Used for goodbyes.
    func post<T: Encodable>(_ type: FrameType, _ body: T) {
        guard let data = try? Wire.frame(type, body) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    /// The next frame that isn't a ping.
    func read() async throws -> (FrameType, Data) {
        while true {
            let frame = try await Wire.readFrame(connection)
            let first = lock.withLock { () -> Bool in
                lastHeard = CFAbsoluteTimeGetCurrent()
                defer { spoken = true }
                return !spoken
            }
            if first { onFirstWord?() }
            if frame.0 != .ping { return frame }
        }
    }

    var hasSpoken: Bool { lock.withLock { spoken } }

    /// A sleeping app still accepts connections but never answers. Don't sit there waiting for it.
    func expectFirstWord(within seconds: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !self.hasSpoken else { return }
            self.close()
        }
    }

    func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "barq.ping"))
        timer.schedule(deadline: .now(), repeating: NetConfig.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let silent = self.lock.withLock { CFAbsoluteTimeGetCurrent() - self.lastHeard }
            if silent > NetConfig.silenceLimit {
                self.close()
            } else {
                self.post(.ping, EmptyMessage())
            }
        }
        let alreadyRunning: Bool = lock.withLock {
            if self.timer != nil || closed { return true }
            self.timer = timer
            lastHeard = CFAbsoluteTimeGetCurrent()
            return false
        }
        if alreadyRunning {
            timer.resume()
            timer.cancel()
            return
        }
        timer.resume()
        // The network vanished (for example Wi-Fi was turned off): don't wait for the silence limit.
        connection.viabilityUpdateHandler = { [weak self] viable in
            guard !viable else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                guard let self else { return }
                if self.connection.currentPath?.status != .satisfied { self.close() }
            }
        }
    }

    func close() {
        let timer: DispatchSourceTimer? = lock.withLock {
            closed = true
            let t = self.timer
            self.timer = nil
            return t
        }
        timer?.cancel()
        connection.cancel()
    }

    /// Gives the last frame time to leave before closing.
    func closeSoon() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { self.close() }
    }
}
