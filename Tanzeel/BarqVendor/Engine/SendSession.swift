import Foundation
import Network

struct Segment: Hashable {
    let file: Int
    let offset: Int64
    let length: Int
}

/// Work shared by all data connections of one transfer. A segment is "in flight" until the
/// receiver confirms it is on disk; if a connection drops, its unconfirmed segments go back.
final class SegmentQueue {
    private let lock = NSLock()
    private var pending: [Segment]          // reversed: next segment is last
    private var inFlight: [[Segment]]
    private var outstanding: Int

    init(_ segments: [Segment], workers: Int) {
        pending = segments.reversed()
        inFlight = Array(repeating: [], count: workers)
        outstanding = segments.count
    }

    var isDone: Bool { lock.withLock { outstanding == 0 } }

    func next(worker: Int) -> Segment? {
        lock.withLock {
            let flying = inFlight[worker].reduce(0) { $0 + $1.length }
            guard flying < NetConfig.maxInFlight, let segment = pending.popLast() else { return nil }
            inFlight[worker].append(segment)
            return segment
        }
    }

    func isIdle(worker: Int) -> Bool { lock.withLock { inFlight[worker].isEmpty } }

    /// Returns how many bytes were confirmed.
    func ack(worker: Int, file: Int, offset: Int64) -> Int {
        lock.withLock {
            guard let index = inFlight[worker].firstIndex(where: { $0.file == file && $0.offset == offset }) else { return 0 }
            outstanding -= 1
            return inFlight[worker].remove(at: index).length
        }
    }

    func requeue(worker: Int) {
        lock.withLock {
            pending.append(contentsOf: inFlight[worker].reversed())
            inFlight[worker] = []
        }
    }
}

/// Sends a batch of files to another phone over several parallel connections.
/// Survives dropped links: it reconnects and carries on from the last confirmed piece.
final class SendSession {
    enum Target {
        case iphone(PeerDevice)
        case android(host: String, port: UInt16, token: String)
    }

    enum Status {
        /// The other phone has the question on its screen.
        case delivered
        case accepted
        case reconnecting(Bool)
        /// Whether data runs over the direct link (true) or through a router (false).
        case route(direct: Bool)
    }

    let sessionID = UUID().uuidString
    let files: [OutgoingFile]
    let progress = ByteCounter()
    var onStatus: ((Status) -> Void)?
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    private let target: Target
    private let senderID: String
    private let senderName: String
    private let queue: SegmentQueue

    private let lock = NSLock()
    private var control: ControlLink?
    private var dataConnections: [ObjectIdentifier: NWConnection] = [:]
    private var linkUp = false
    private var stopping = false
    private var userCancelled = false
    private var fileProblem: String?
    private var pinned: NWInterface?        // force data over this interface (the direct link)
    private var routeGeneration = 0
    private var workers: [Task<Void, Never>] = []

    init(files: [OutgoingFile], to target: Target, senderID: String, senderName: String) {
        self.files = files
        self.target = target
        self.senderID = senderID
        self.senderName = senderName
        var segments: [Segment] = []
        for (index, file) in files.enumerated() {
            var offset: Int64 = 0
            while offset < file.size {
                let length = Int(min(Int64(NetConfig.segmentSize), file.size - offset))
                segments.append(Segment(file: index, offset: offset, length: length))
                offset += Int64(length)
            }
        }
        queue = SegmentQueue(segments, workers: NetConfig.dataStreams)
    }

    // MARK: Control

    /// Runs the whole transfer and returns once the other phone has saved everything.
    func run() async throws -> CompleteMessage {
        defer { shutdown() }
        guard var link = await open(for: NetConfig.connectLimit) else { throw isCancelled ? BarqError.cancelled : BarqError.noRoute }
        // Until the other phone has answered, it may never have seen the offer, so it is sent again.
        var delivered = false
        var started = false
        var lostAt: Date?

        while true {
            do {
                if !delivered { link.onFirstWord = { [weak self] in self?.onStatus?(.delivered) } }
                if delivered {
                    try await link.send(.resume, SessionMessage(sessionID: sessionID))
                } else {
                    try await link.send(.offer, makeOffer())
                }
                link.startHeartbeat()
                link.expectFirstWord(within: NetConfig.firstWordLimit)
                probeDirectLink(from: link)

                while true {
                    let (type, body) = try await link.read()
                    switch type {
                    case .accept:
                        lock.withLock { linkUp = true }
                        if lostAt != nil { onStatus?(.reconnecting(false)) }
                        lostAt = nil
                        if !started {
                            started = true
                            onStatus?(.accepted)
                            startWorkers()
                        }
                    case .complete:
                        progress.set(totalBytes)
                        return try Wire.decode(CompleteMessage.self, body)
                    case .cancel:
                        throw BarqError.remoteCancelled
                    case .decline:
                        let reason = try Wire.decode(DeclineMessage.self, body).reason
                        // It doesn't know this transfer (the app was reopened): ask it again from the start.
                        if reason == .unknown, !started { throw OfferLost() }
                        throw Self.error(for: reason)
                    default:
                        break
                    }
                }
            } catch let error as BarqError where error.isFinal {
                throw error
            } catch {
                delivered = !(error is OfferLost) && (delivered || link.hasSpoken)
                lock.withLock { linkUp = false }
                link.close()
                closeData()
                if let name = lock.withLock({ fileProblem }) { throw BarqError.fileProblem(name) }
                if isCancelled { throw BarqError.cancelled }
                if lostAt == nil {
                    lostAt = Date()
                    if started { onStatus?(.reconnecting(true)) }
                }
                // The pinned interface may be the one that died.
                lock.withLock { pinned = nil; routeGeneration += 1 }
                try? await Task.sleep(nanoseconds: 250_000_000)
                let left = (delivered ? NetConfig.reconnectLimit : NetConfig.connectLimit) - Date().timeIntervalSince(lostAt!)
                guard let next = await open(for: left) else {
                    throw isCancelled ? BarqError.cancelled : delivered ? BarqError.connectionClosed : BarqError.noRoute
                }
                link = next
            }
        }
    }

    private struct OfferLost: Error {}

    func cancel() {
        let link: ControlLink? = lock.withLock {
            userCancelled = true
            return control
        }
        guard let link else { return }
        link.post(.cancel, EmptyMessage())
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { link.close() }
    }

    private func makeOffer() -> OfferMessage {
        var token: String?
        if case .android(_, _, let t) = target { token = t }
        return OfferMessage(version: NetConfig.protocolVersion, sessionID: sessionID, senderID: senderID, senderName: senderName,
                            files: files.map { OfferFile(name: $0.name, size: $0.size) }, streams: NetConfig.dataStreams, token: token)
    }

    private static func error(for reason: DeclineMessage.Reason) -> BarqError {
        switch reason {
        case .busy: return .busy
        case .space: return .notEnoughSpace
        case .update: return .needsUpdate
        case .unknown: return .sessionGone
        case .declined: return .declined
        }
    }

    private func open(for seconds: TimeInterval) async -> ControlLink? {
        let deadline = Date().addingTimeInterval(seconds)
        while !isCancelled, Date() < deadline {
            if let connection = await connectOnce() {
                let link = ControlLink(connection)
                // Stopped while connecting: the other phone must never see this offer.
                let wanted = lock.withLock { () -> Bool in
                    if userCancelled { return false }
                    control = link
                    return true
                }
                if wanted { return link }
                connection.cancel()
                return nil
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        return nil
    }

    /// Tries the system's choice of route and, a moment later, the direct link as well. The first to
    /// answer wins. Some routers don't let their guests talk to each other, and then only the direct link works.
    private func connectOnce() async -> NWConnection? {
        var attempts = [(connection: makeConnection(interface: nil), delay: 0.0)]
        if case .iphone(let peer) = target, let direct = peer.direct {
            attempts.append((makeConnection(interface: direct), 1.0))
        }
        return await withTaskGroup(of: NWConnection?.self) { group in
            for (index, attempt) in attempts.enumerated() {
                group.addTask {
                    if attempt.delay > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt.delay * 1e9)) }
                    guard !Task.isCancelled else { return nil }
                    do {
                        try await attempt.connection.startAndWait(queue: DispatchQueue(label: "barq.send.control.\(index)"), timeout: 5)
                        return attempt.connection
                    } catch {
                        return nil
                    }
                }
            }
            var winner: NWConnection?
            for await connection in group {
                guard let connection else { continue }
                if winner == nil {
                    winner = connection
                    group.cancelAll()
                    for attempt in attempts where attempt.connection !== connection { attempt.connection.cancel() }
                } else {
                    connection.cancel()
                }
            }
            return winner
        }
    }

    // MARK: Connections

    private var endpoint: NWEndpoint {
        switch target {
        case .iphone(let peer): return peer.endpoint.endpoint
        case .android(let host, let port, _): return .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 1)
        }
    }

    private var isPeer: Bool { if case .iphone = target { return true } else { return false } }

    private func makeConnection(interface: NWInterface?, to endpoint: NWEndpoint? = nil) -> NWConnection {
        let params = NetConfig.tcpParameters(peerToPeer: isPeer)
        if let interface { params.requiredInterface = interface }
        return NWConnection(to: endpoint ?? self.endpoint, using: params)
    }

    /// When both iPhones are on the same router, the system always sends traffic through it, even
    /// if it is slow. Check whether the direct link works too, and if so use it for the files.
    private func probeDirectLink(from link: ControlLink) {
        guard case .iphone(let peer) = target, let interface = peer.direct, !link.connection.isDirect else { return }
        Task {
            let test = self.makeConnection(interface: interface)
            defer { test.cancel() }
            guard (try? await test.startAndWait(queue: DispatchQueue(label: "barq.probe"), timeout: 6)) != nil, test.isDirect else { return }
            self.lock.withLock {
                self.pinned = interface
                self.routeGeneration += 1
            }
        }
    }

    private func openData(_ index: Int) async throws -> NWConnection {
        let (interface, link) = lock.withLock { (pinned, control) }
        var connection: NWConnection
        if interface == nil, let path = link?.connection.currentPath, let remote = path.remoteEndpoint {
            // Same address the control connection found: no second lookup.
            connection = makeConnection(interface: isPeer ? path.availableInterfaces.first : nil, to: remote)
        } else {
            connection = makeConnection(interface: interface)
        }
        track(connection)
        do {
            try await connection.startAndWait(queue: DispatchQueue(label: "barq.send.\(index)"), timeout: 5)
        } catch {
            untrack(connection)
            connection = makeConnection(interface: nil)
            track(connection)
            try await connection.startAndWait(queue: DispatchQueue(label: "barq.send.\(index).b"), timeout: 5)
        }
        try await connection.sendData(Wire.frame(.dataHello, DataHelloMessage(sessionID: sessionID, stream: index)))
        if index == 0 { onStatus?(.route(direct: !isPeer || connection.isDirect)) }
        return connection
    }

    // MARK: Data

    private func startWorkers() {
        let tasks = (0..<NetConfig.dataStreams).map { index in
            Task.detached(priority: .userInitiated) { await self.worker(index) }
        } + [Task.detached { await self.supervise() }]
        lock.withLock { workers = tasks }
    }

    private func worker(_ index: Int) async {
        while !isStopping, !queue.isDone {
            guard lock.withLock({ linkUp }) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            let unacked = ByteCounter()
            var clean = false
            if let connection = try? await openData(index) {
                clean = await pump(connection, worker: index, unacked: unacked)
                if !clean { connection.cancel() }
                untrack(connection, cancel: false)
            }
            queue.requeue(worker: index)
            progress.add(-Int(unacked.value))
            if clean { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    /// Returns true once there is nothing left to send, false if this connection should be replaced.
    private func pump(_ connection: NWConnection, worker: Int, unacked: ByteCounter) async -> Bool {
        let broken = Flag()
        let acks = Task.detached {
            while let record = try? await connection.receiveExactly(1 + DataRecord.ackSize), record[record.startIndex] == DataRecord.ack {
                let bytes = self.queue.ack(worker: worker, file: Int(record.readBE(UInt32.self, at: 1)), offset: Int64(record.readBE(UInt64.self, at: 5)))
                unacked.add(-bytes)
            }
            broken.set()
            connection.cancel()
        }
        let generation = lock.withLock { routeGeneration }
        var draining: Date?
        var openIndex = -1
        var handle: FileHandle?
        defer { try? handle?.close() }

        do {
            while !isStopping, !broken.isSet {
                // A better route appeared: finish what is in flight, then reconnect over it.
                if lock.withLock({ routeGeneration }) != generation {
                    draining = draining ?? Date()
                    if queue.isIdle(worker: worker) || Date().timeIntervalSince(draining!) > 2 { return false }
                    try await Task.sleep(nanoseconds: 5_000_000)
                    continue
                }
                guard let segment = queue.next(worker: worker) else {
                    if queue.isDone {
                        try await connection.sendData(Data([DataRecord.end]))
                        acks.cancel()
                        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { connection.cancel() }
                        return true
                    }
                    try await Task.sleep(nanoseconds: 3_000_000)
                    continue
                }
                if openIndex != segment.file {
                    try? handle?.close()
                    handle = try? FileHandle(forReadingFrom: files[segment.file].url)
                    openIndex = segment.file
                }
                guard let handle, (try? handle.seek(toOffset: UInt64(segment.offset))) != nil else {
                    failFile(segment.file)
                    return false
                }
                try await connection.sendData(Wire.segmentHeader(segment))
                var remaining = segment.length
                while remaining > 0 {
                    guard let chunk = try? handle.read(upToCount: min(remaining, NetConfig.ioChunk)), !chunk.isEmpty else {
                        failFile(segment.file)
                        return false
                    }
                    try await connection.sendData(chunk)
                    remaining -= chunk.count
                    progress.add(chunk.count)
                    unacked.add(chunk.count)
                }
            }
        } catch {
            // The link hiccuped. The worker puts unconfirmed pieces back and reconnects.
        }
        return false
    }

    /// Restarts stalled data connections, and leaves the direct link if it turns out slow.
    private func supervise() async {
        var last: Int64 = -1
        var movedAt = Date()
        var windowStart = Date()
        var windowBytes = progress.value
        var directSpeed: Double?
        while !isStopping, !queue.isDone {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let now = progress.value
            let (up, onDirect) = lock.withLock { (linkUp, pinned) }
            if now != last || !up {
                last = now
                movedAt = Date()
            } else if Date().timeIntervalSince(movedAt) > 10 {
                closeData()
                movedAt = Date()
            }

            let elapsed = Date().timeIntervalSince(windowStart)
            guard up, elapsed >= 4 else { continue }
            let speed = Double(now - windowBytes) / elapsed
            windowStart = Date()
            windowBytes = now
            guard totalBytes - now > 40_000_000, case .iphone(let peer) = target, let interface = peer.direct else { continue }
            if onDirect != nil, directSpeed == nil {
                directSpeed = speed
                // Unusually slow for a direct link: see if the router does better.
                if speed < 3_000_000 { lock.withLock { pinned = nil; routeGeneration += 1 } }
            } else if onDirect == nil, let direct = directSpeed, direct > speed * 1.2 {
                lock.withLock { pinned = interface; routeGeneration += 1 }
                directSpeed = .infinity     // settled: don't switch again
            }
        }
    }

    private func failFile(_ index: Int) {
        let link: ControlLink? = lock.withLock {
            fileProblem = files[index].name
            stopping = true
            return control
        }
        link?.post(.cancel, EmptyMessage())
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { link?.close() }
    }

    // MARK: Bookkeeping

    private var isStopping: Bool { lock.withLock { stopping } }
    private var isCancelled: Bool { lock.withLock { userCancelled } }

    private func track(_ connection: NWConnection) {
        lock.withLock { dataConnections[ObjectIdentifier(connection)] = connection }
    }

    private func untrack(_ connection: NWConnection, cancel: Bool = true) {
        lock.withLock { dataConnections[ObjectIdentifier(connection)] = nil }
        if cancel { connection.cancel() }
    }

    private func closeData() {
        let all = lock.withLock { Array(dataConnections.values) }
        all.forEach { $0.cancel() }
    }

    private func shutdown() {
        let (link, tasks) = lock.withLock { () -> (ControlLink?, [Task<Void, Never>]) in
            stopping = true
            linkUp = false
            return (control, workers)
        }
        link?.closeSoon()
        closeData()
        tasks.forEach { $0.cancel() }
    }
}
