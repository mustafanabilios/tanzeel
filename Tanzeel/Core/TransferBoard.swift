import Foundation
import Observation

/// What the screens show of the transfers. The engine hears from every connection four times a second, which is
/// 64 changes a second for one file on 16 connections. The screens take a fresh copy four times a second,
/// and at once when something really happens: a file starts, stops, finishes, moves or has something to say.
@MainActor
@Observable
final class TransferBoard {
    static let shared = TransferBoard()
    nonisolated static let interval: TimeInterval = 0.25

    /// The list itself: changes only when a file comes, goes or changes state.
    struct Entry: Identifiable, Equatable {
        let id: UUID
        let state: DownloadState
        let isPrivate: Bool
        /// Its numbers. Always the same object for the same file, so it says nothing about the list.
        let row: Row

        static func == (a: Entry, b: Entry) -> Bool { a.id == b.id && a.state == b.state && a.isPrivate == b.isPrivate }
    }

    /// One transfer. A row on the screen watches its own and nothing else.
    @MainActor
    @Observable
    final class Row: Identifiable {
        nonisolated let id: UUID
        fileprivate(set) var item: DownloadItem
        fileprivate(set) var speed = 0.0
        /// The last minute's average, for the time left.
        fileprivate(set) var pace: Double?
        fileprivate(set) var pieces: [Double] = []
        fileprivate(set) var connections = 0
        fileprivate(set) var place: Int?

        fileprivate init(_ item: DownloadItem) {
            id = item.id
            self.item = item
        }

        fileprivate func update(_ now: DownloadItem, _ manager: DownloadManager, place: Int?) {
            if item != now { item = now }
            let running = now.state != .completed
            let speed = running ? manager.speeds[id] ?? 0 : 0
            if self.speed != speed { self.speed = speed }
            let pace = running ? manager.steadySpeeds[id] : nil
            if self.pace != pace { self.pace = pace }
            let pieces = running ? manager.pieceFractions(for: now) : []
            if self.pieces != pieces { self.pieces = pieces }
            let connections = running ? manager.activeConnections(for: id) : 0
            if self.connections != connections { self.connections = connections }
            if self.place != place { self.place = place }
        }
    }

    private(set) var entries: [Entry] = []
    private(set) var snapshot = DownloadSnapshot()
    private(set) var activeCount = 0
    /// When the newest finished file arrived.
    private(set) var lastFinish: Date?
    private(set) var firstID: UUID?
    /// The transfer order, first to last.
    private(set) var queue: [UUID] = []

    @ObservationIgnored private var rows: [UUID: Row] = [:]
    @ObservationIgnored private var publishedAt: TimeInterval = 0
    @ObservationIgnored private var planned = false
    /// Turns in which the engine changed something, and how many of them reached the screens.
    @ObservationIgnored private(set) var changes = 0
    @ObservationIgnored private(set) var publishes = 0

    #if DEBUG
    /// Rows drawn since the start (`PadProbe`).
    static var rowDraws = 0
    #endif

    private init() {
        publish()
        watch()
    }

    func row(_ id: UUID) -> Row? { rows[id] }

    var hasActive: Bool { entries.contains { $0.state.isActive } }
    var hasPausedOrFailed: Bool { entries.contains { $0.state == .paused || $0.state == .failed } }

    // MARK: Following the engine

    private func watch() {
        withObservationTracking {
            let manager = DownloadManager.shared
            _ = manager.items
            _ = manager.speeds
            _ = manager.steadySpeeds
            _ = manager.pieceProgress
            _ = manager.snapshot
            _ = manager.transferFirstID
        } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { TransferBoard.shared.look() } }
        }
    }

    private func look() {
        changes += 1
        let wait = publishedAt + Self.interval - ProcessInfo.processInfo.systemUptime
        if wait <= 0 || somethingHappened {
            publish()
        } else if !planned {
            planned = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                MainActor.assumeIsolated {
                    let board = TransferBoard.shared
                    guard board.planned else { return }
                    board.publish()
                }
            }
        }
        watch()
    }

    /// More than numbers: nobody should wait to see it.
    private var somethingHappened: Bool {
        let manager = DownloadManager.shared
        guard manager.items.count == entries.count, manager.transferFirstID == firstID else { return true }
        for (item, entry) in zip(manager.items, entries) {
            guard item.id == entry.id, item.state == entry.state, (item.isPrivate == true) == entry.isPrivate,
                  let shown = rows[item.id]?.item else { return true }
            if item.state == .completed { continue }
            if (item.note == nil) != (shown.note == nil) || item.errorMessage != shown.errorMessage
                || item.isQueued != shown.isQueued || item.fileName != shown.fileName { return true }
        }
        return false
    }

    /// The new copy, now: after something the person did by hand.
    func publish() {
        planned = false
        publishes += 1
        publishedAt = ProcessInfo.processInfo.systemUptime
        let manager = DownloadManager.shared
        let places = manager.queuePlaces
        var list: [Entry] = []
        list.reserveCapacity(manager.items.count)
        var kept: [UUID: Row] = [:]
        for item in manager.items {
            let row = rows[item.id] ?? Row(item)
            row.update(item, manager, place: places[item.id])
            kept[item.id] = row
            list.append(Entry(id: item.id, state: item.state, isPrivate: item.isPrivate == true, row: row))
        }
        rows = kept
        if entries != list { entries = list }
        if snapshot != manager.snapshot { snapshot = manager.snapshot }
        if activeCount != snapshot.activeCount { activeCount = snapshot.activeCount }
        if firstID != manager.transferFirstID { firstID = manager.transferFirstID }
        let order = manager.queueList.map(\.id)
        if queue != order { queue = order }
        let last = manager.items.lazy.compactMap(\.completedAt).max()
        if lastFinish != last { lastFinish = last }
    }
}
