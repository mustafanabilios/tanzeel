import Foundation
import Network

/// Receives one batch of files. Files are saved as they finish, and a dropped link is not the
/// end: the sender reconnects and only sends what is missing.
final class ReceiveSession: @unchecked Sendable {
    enum Event {
        case reconnecting(Bool)
        case finished(photos: Int, files: Int)
        case failed(BarqError)
    }

    private enum State { case pending, accepted, finished, ended }

    private final class Slot {
        var done = Set<Int64>()
        var left: Int64
        var url: URL?
        var complete = false
        init(size: Int64) { left = size }
    }

    let offer: OfferMessage
    let progress = ByteCounter()
    /// Called on an arbitrary thread.
    var onEvent: ((Event) -> Void)?

    private let lock = NSLock()
    private var control: ControlLink
    private var dataConnections: [ObjectIdentifier: NWConnection] = [:]
    private var state = State.pending
    private var slots: [Slot]
    private var filesLeft: Int
    private var photos = 0
    private var files = 0
    private var lossMark = 0
    private let folder: URL
    private var saver: Saver!

    init(offer: OfferMessage, control: ControlLink) {
        self.offer = offer
        self.control = control
        slots = offer.files.map { Slot(size: $0.size) }
        filesLeft = offer.files.count
        folder = FileStore.newFolder(in: FileStore.incomingRoot)
        saver = Saver { [weak self] result in await self?.saved(result) }
        SessionRegistry.shared.register(self)
    }

    var totalBytes: Int64 { offer.totalBytes }

    // MARK: Decisions

    func accept() async {
        let ok = lock.withLock { () -> Bool in
            guard state == .pending else { return false }
            state = .accepted
            return true
        }
        guard ok else { return }
        // Empty files never get a segment, so they are created here.
        for (index, file) in offer.files.enumerated() where file.size == 0 {
            if (try? prepare(index)) != nil { await completed(index) }
        }
        try? await lock.withLock { control }.send(.accept, EmptyMessage())
        await finishIfDone()
    }

    func decline(_ reason: DeclineMessage.Reason) {
        let link: ControlLink? = lock.withLock {
            guard state == .pending else { return nil }
            state = .ended
            return control
        }
        guard let link else { return }
        link.post(.decline, DeclineMessage(reason: reason))
        link.closeSoon()
        cleanup()
    }

    /// The same phone started over with a new transfer, so this one is never coming back.
    func supersede() { end(.remoteCancelled) }

    /// The person holding this phone tapped Cancel.
    func cancel() {
        lock.withLock { control }.post(.cancel, EmptyMessage())
        end(.cancelled)
    }

    // MARK: Control

    /// Reads a control connection until it closes. `resumed` means the sender came back after a drop.
    func serve(_ link: ControlLink, resumed: Bool) async {
        if resumed {
            let (old, now) = lock.withLock { () -> (ControlLink, State) in
                let old = control
                control = link
                lossMark += 1
                return (old, state)
            }
            if old !== link { old.close() }
            closeData()
            switch now {
            case .pending: break
            case .accepted:
                try? await link.send(.accept, EmptyMessage())
                onEvent?(.reconnecting(false))
            case .finished: await sendComplete(link)
            case .ended: link.post(.cancel, EmptyMessage())
            }
        }
        link.startHeartbeat()
        do {
            while true {
                let (type, _) = try await link.read()
                if type == .cancel {
                    end(.remoteCancelled)
                    return
                }
            }
        } catch {
            link.close()
            controlLost(link)
        }
    }

    private func controlLost(_ link: ControlLink) {
        let mark: (Int, State)? = lock.withLock {
            guard link === control, state == .pending || state == .accepted else { return nil }
            lossMark += 1
            return (lossMark, state)
        }
        guard let mark else { return }
        closeData()
        if mark.1 == .accepted { onEvent?(.reconnecting(true)) }
        let grace = mark.1 == .pending ? 8 : NetConfig.reconnectLimit + 5
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self, self.lock.withLock({ self.lossMark }) == mark.0 else { return }
            self.end(.connectionClosed)
        }
    }

    private func sendComplete(_ link: ControlLink) async {
        let message = lock.withLock { CompleteMessage(savedToPhotos: photos, savedToFiles: files) }
        try? await link.send(.complete, message)
    }

    // MARK: Data

    func attachData(_ connection: NWConnection) async {
        let allowed = lock.withLock { () -> Bool in
            guard state == .accepted else { return false }
            dataConnections[ObjectIdentifier(connection)] = connection
            return true
        }
        if allowed {
            await readSegments(connection)
            lock.withLock { dataConnections[ObjectIdentifier(connection)] = nil }
        }
        connection.cancel()
    }

    private func readSegments(_ connection: NWConnection) async {
        var openIndex = -1
        var handle: FileHandle?
        var partial = 0
        defer {
            try? handle?.close()
            progress.add(-partial)
        }
        do {
            while true {
                let type = try await connection.receiveExactly(1)
                let kind = type[type.startIndex]
                if kind == DataRecord.end { return }
                guard kind == DataRecord.segment else { return }
                let header = try await connection.receiveExactly(DataRecord.segmentHeaderSize)
                let index = Int(header.readBE(UInt32.self, at: 0))
                let offset = Int64(clamping: header.readBE(UInt64.self, at: 4))
                let length = Int(header.readBE(UInt32.self, at: 12))
                guard index < offer.files.count, length > 0, length <= 64 * 1024 * 1024,
                      offset <= offer.files[index].size, offset + Int64(length) <= offer.files[index].size else { return }

                // A piece we already have (its confirmation got lost) is read and thrown away.
                let needed = lock.withLock { !slots[index].complete && !slots[index].done.contains(offset) }
                if needed, openIndex != index {
                    try? handle?.close()
                    handle = nil
                    do {
                        handle = try FileHandle(forWritingTo: try prepare(index))
                    } catch {
                        lock.withLock { control }.post(.cancel, EmptyMessage())
                        end(.fileProblem(offer.files[index].name))
                        return
                    }
                    openIndex = index
                }
                if needed { try handle?.seek(toOffset: UInt64(offset)) }
                var remaining = length
                partial = 0
                while remaining > 0 {
                    let want = min(remaining, NetConfig.ioChunk)
                    guard let chunk = try await connection.receiveChunk(min: min(want, 131_072), max: want) else { return }
                    remaining -= chunk.count
                    guard needed else { continue }
                    do {
                        try handle?.write(contentsOf: chunk)
                    } catch {
                        lock.withLock { control }.post(.cancel, EmptyMessage())
                        end(.fileProblem(offer.files[index].name))
                        return
                    }
                    progress.add(chunk.count)
                    partial += chunk.count
                }
                try await connection.sendData(Wire.ack(fileIndex: index, offset: offset))
                guard needed else { continue }
                let (fresh, finished) = lock.withLock { () -> (Bool, Bool) in
                    let slot = slots[index]
                    guard slot.done.insert(offset).inserted else { return (false, false) }
                    slot.left -= Int64(length)
                    let finished = slot.left <= 0 && !slot.complete
                    if finished { slot.complete = true }
                    return (true, finished)
                }
                if fresh { partial = 0 } else { progress.add(-partial); partial = 0 }
                if finished {
                    try? handle?.close()
                    handle = nil
                    openIndex = -1
                    let index = index
                    Task.detached { await self.completed(index) }
                }
            }
        } catch {
            // Not fatal: the sender re-sends whatever was not confirmed.
        }
    }

    /// Creates the partial file the first time one of its pieces arrives.
    private func prepare(_ index: Int) throws -> URL {
        try lock.withLock {
            if let url = slots[index].url { return url }
            let url = folder.appendingPathComponent("\(index)-" + FileStore.sanitize(offer.files[index].name))
            try FileStore.preallocate(url, size: offer.files[index].size)
            slots[index].url = url
            return url
        }
    }

    private func completed(_ index: Int) async {
        guard let url = lock.withLock({ () -> URL? in slots[index].complete = true; return slots[index].url }) else { return }
        await saver.add(url, name: offer.files[index].name)
    }

    private func saved(_ result: FileStore.FinalizeResult) async {
        if let name = result.failed {
            lock.withLock { control }.post(.cancel, EmptyMessage())
            end(.fileProblem(name))
            return
        }
        lock.withLock {
            photos += result.photos
            files += result.files
            filesLeft -= result.photos + result.files
        }
        await finishIfDone()
    }

    private func finishIfDone() async {
        let link: ControlLink? = lock.withLock {
            guard filesLeft <= 0, state == .accepted else { return nil }
            state = .finished
            return control
        }
        guard let link else { return }
        await sendComplete(link)
        let (photos, files) = lock.withLock { (self.photos, self.files) }
        onEvent?(.finished(photos: photos, files: files))
        try? FileManager.default.removeItem(at: folder)
        // Stay reachable for a while in case the last message got lost and the sender asks again.
        DispatchQueue.global().asyncAfter(deadline: .now() + NetConfig.reconnectLimit) {
            SessionRegistry.shared.remove(self.offer.sessionID)
        }
    }

    // MARK: Ending

    private func end(_ error: BarqError) {
        let link: ControlLink? = lock.withLock {
            guard state == .pending || state == .accepted else { return nil }
            state = .ended
            return control
        }
        guard let link else { return }
        closeData()
        link.closeSoon()
        cleanup()
        onEvent?(.failed(error))
    }

    private func closeData() {
        let all = lock.withLock { Array(dataConnections.values) }
        all.forEach { $0.cancel() }
    }

    private func cleanup() {
        SessionRegistry.shared.remove(offer.sessionID)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [folder] in
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// Lets new connections find the transfer they belong to.
final class SessionRegistry {
    static let shared = SessionRegistry()
    private let lock = NSLock()
    private var sessions: [String: ReceiveSession] = [:]

    func register(_ session: ReceiveSession) { lock.withLock { sessions[session.offer.sessionID] = session } }
    func remove(_ id: String) { lock.withLock { sessions[id] = nil } }
    func session(_ id: String) -> ReceiveSession? { lock.withLock { sessions[id] } }
}

/// First stop for every incoming connection: reads the opening frame and routes it.
enum IncomingRouter {
    static func handle(_ connection: NWConnection, onOffer: @escaping (ReceiveSession) async -> Void) {
        let queue = DispatchQueue(label: "barq.in")
        Task {
            do {
                try await connection.startAndWait(queue: queue, timeout: 10)
                let guardTimer = DispatchWorkItem { connection.cancel() }
                queue.asyncAfter(deadline: .now() + 10, execute: guardTimer)
                let (type, body) = try await Wire.readFrame(connection)
                guardTimer.cancel()
                switch type {
                case .offer:
                    let link = ControlLink(connection)
                    let version = try? Wire.decode(VersionOnly.self, body)
                    guard version?.version == NetConfig.protocolVersion else {
                        link.post(.decline, DeclineMessage(reason: .update))
                        link.closeSoon()
                        return
                    }
                    let offer = try Wire.decode(OfferMessage.self, body)
                    if let known = SessionRegistry.shared.session(offer.sessionID) {
                        // Our first answer got lost, so the sender asked again.
                        await known.serve(link, resumed: true)
                        return
                    }
                    let session = ReceiveSession(offer: offer, control: link)
                    Task { await onOffer(session) }
                    await session.serve(link, resumed: false)
                case .resume:
                    let link = ControlLink(connection)
                    let id = try Wire.decode(SessionMessage.self, body).sessionID
                    if let session = SessionRegistry.shared.session(id) {
                        await session.serve(link, resumed: true)
                    } else {
                        link.post(.decline, DeclineMessage(reason: .unknown))
                        link.closeSoon()
                    }
                case .dataHello:
                    let hello = try Wire.decode(DataHelloMessage.self, body)
                    if let session = SessionRegistry.shared.session(hello.sessionID) {
                        await session.attachData(connection)
                    } else {
                        connection.cancel()
                    }
                default:
                    connection.cancel()
                }
            } catch {
                connection.cancel()
            }
        }
    }

    private struct VersionOnly: Decodable { var version: Int }
}
