import Foundation

public enum RepeatMode: String, Sendable, Codable, CaseIterable {
    case off, all, one
    public var next: RepeatMode { self == .off ? .all : self == .all ? .one : .off }
}

/// What plays now and what comes after it.
public struct PlayQueue: Sendable, Equatable, Codable {
    public private(set) var items: [UUID]
    public private(set) var index: Int
    public private(set) var isShuffled = false
    public var repeatMode: RepeatMode = .off
    /// Order before shuffling, so turning shuffle off puts everything back.
    private var original: [UUID] = []

    public init(_ items: [UUID] = [], startingAt id: UUID? = nil) {
        var seen = Set<UUID>()
        let unique = items.filter { seen.insert($0).inserted }
        self.items = unique
        index = id.flatMap { unique.firstIndex(of: $0) } ?? 0
    }

    public var current: UUID? { items.indices.contains(index) ? items[index] : nil }
    public var upcoming: ArraySlice<UUID> { index + 1 < items.count ? items[(index + 1)...] : [] }
    public var hasNext: Bool { index + 1 < items.count || (repeatMode == .all && items.count > 1) }
    public var hasPrevious: Bool { index > 0 || (repeatMode == .all && items.count > 1) }

    /// The item after this one. `automatically` is the end of an item, which honours repeat-one; a tap on Next does not.
    public func following(automatically: Bool) -> UUID? {
        if automatically, repeatMode == .one { return current }
        if index + 1 < items.count { return items[index + 1] }
        return repeatMode == .all ? items.first : nil
    }

    public mutating func advance(automatically: Bool) -> UUID? {
        guard let next = following(automatically: automatically) else { return nil }
        index = items.firstIndex(of: next) ?? index
        return next
    }

    public mutating func goBack() -> UUID? {
        if index > 0 { index -= 1 } else if repeatMode == .all, !items.isEmpty { index = items.count - 1 } else { return nil }
        return current
    }

    public mutating func jump(to id: UUID) {
        if let position = items.firstIndex(of: id) { index = position }
    }

    public mutating func playNext(_ id: UUID) {
        guard id != current else { return }
        remove(id)
        items.insert(id, at: min(index + 1, items.count))
        if isShuffled { original.append(id) }
    }

    public mutating func append(_ id: UUID) {
        guard !items.contains(id) else { return }
        items.append(id)
        if isShuffled { original.append(id) }
    }

    /// The playing item stays; everything else can go.
    public mutating func remove(_ id: UUID) {
        guard id != current, let position = items.firstIndex(of: id) else { return }
        items.remove(at: position)
        original.removeAll { $0 == id }
        if position < index { index -= 1 }
    }

    /// Reorders what is still to come. Offsets are inside `upcoming`.
    public mutating func moveUpcoming(from offsets: IndexSet, to destination: Int) {
        var rest = Array(upcoming)
        let moving = offsets.filter { rest.indices.contains($0) }.map { rest[$0] }
        let target = destination - offsets.filter { $0 < destination }.count
        rest.removeAll { moving.contains($0) }
        rest.insert(contentsOf: moving, at: min(max(target, 0), rest.count))
        items.replaceSubrange((index + 1)..., with: rest)
    }

    public mutating func setShuffled(_ shuffled: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffled(shuffled, using: &generator)
    }

    public mutating func setShuffled(_ shuffled: Bool, using generator: inout some RandomNumberGenerator) {
        guard shuffled != isShuffled else { return }
        let playing = current
        if shuffled {
            original = items
            var rest = items.filter { $0 != playing }
            rest.shuffle(using: &generator)
            items = (playing.map { [$0] } ?? []) + rest
            index = 0
        } else {
            items = original.isEmpty ? items : original
            original = []
            index = playing.flatMap { items.firstIndex(of: $0) } ?? 0
        }
        isShuffled = shuffled
    }
}
