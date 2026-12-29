import SwiftUI
import UIKit

enum Device {
    @MainActor static let isPad = UIDevice.current.userInterfaceIdiom == .pad
}

extension View {
    /// Debug builds: tells `PadProbe` where this is on the screen.
    func measured(_ name: String) -> some View {
        #if DEBUG
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { PadProbe.frames[name] = $0 }
            .onDisappear { PadProbe.frames[name] = nil }
        #else
        self
        #endif
    }
}

/// The part of the iPad screen a tab is shown in. `nil` in the environment: the phone's layout.
struct PaneInfo: Equatable {
    var width: CGFloat
}

extension EnvironmentValues {
    @Entry var pane: PaneInfo? = nil
}

/// Which tabs share the iPad's screen, and how wide each one is. Remembered between launches.
@MainActor
@Observable
final class PadLayout {
    typealias Tab = RootView.AppTab
    static let shared = PadLayout()

    /// Panes always stand in this order, from the leading edge, so nothing jumps around.
    static let order: [Tab] = [.browser, .downloads, .files]
    static let minimumPane: CGFloat = 330
    static let gap: CGFloat = 14

    private enum Keys {
        static let panes = "pad.panes"
        static let recent = "pad.recent"
        static let weights = "pad.weights"
    }

    /// How many tabs the person wants to see at once: 1, 2 or 3.
    var wanted: Int { didSet { defaults.set(wanted, forKey: Keys.panes) } }
    /// Tabs from the one used last to the oldest. The first ones are on the screen.
    private(set) var recent: [Tab]
    private var weights: [String: [Double]]
    private let defaults = UserDefaults.standard

    private init() {
        let saved = defaults.integer(forKey: Keys.panes)
        wanted = (1...3).contains(saved) ? saved : 2
        let tabs = (defaults.stringArray(forKey: Keys.recent) ?? []).compactMap(Tab.init(rawValue:))
        recent = Set(tabs).count == Self.order.count ? tabs : [.downloads, .browser, .files]
        weights = (defaults.dictionary(forKey: Keys.weights) as? [String: [Double]]) ?? [:]
    }

    /// How many panes fit side by side without getting cramped.
    static func capacity(_ width: CGFloat) -> Int {
        width >= 1_180 ? 3 : width >= 900 ? 2 : 1
    }

    /// The tabs on the screen, in their fixed order.
    func shown(in width: CGFloat) -> [Tab] {
        let front = Set(recent.prefix(min(wanted, Self.capacity(width))))
        return Self.order.filter(front.contains)
    }

    /// Brings a tab onto the screen. It takes the place of the one used longest ago.
    func bring(_ tab: Tab) {
        guard recent.first != tab else { return }
        recent.removeAll { $0 == tab }
        recent.insert(tab, at: 0)
        defaults.set(recent.map(\.rawValue), forKey: Keys.recent)
    }

    // MARK: Widths

    private static func key(_ tabs: [Tab]) -> String { tabs.map(\.rawValue).joined(separator: "+") }

    private static func standard(_ tabs: [Tab]) -> [Double] {
        switch tabs {
        case [.browser, .downloads]: return [0.62, 0.38]
        case [.browser, .files]: return [0.58, 0.42]
        case [.browser, .downloads, .files]: return [0.40, 0.31, 0.29]
        default: return Array(repeating: 1 / Double(max(1, tabs.count)), count: tabs.count)
        }
    }

    func share(of tabs: [Tab]) -> [Double] {
        guard let kept = weights[Self.key(tabs)], kept.count == tabs.count, kept.allSatisfy({ $0 > 0 }) else {
            return Self.standard(tabs)
        }
        return kept
    }

    func widths(of tabs: [Tab], in width: CGFloat) -> [CGFloat] {
        Self.widths(share: share(of: tabs), in: width)
    }

    /// Turns shares into points; no pane gets narrower than `minimumPane` while there is room for all.
    static func widths(share: [Double], in width: CGFloat) -> [CGFloat] {
        let count = share.count
        guard count > 1 else { return [width] }
        let room = max(0, width - gap * CGFloat(count - 1))
        let least = min(minimumPane, room / CGFloat(count))
        let total = max(0.001, share.reduce(0, +))
        var out = share.map { room * CGFloat($0 / total) }
        var short: CGFloat = 0
        for i in out.indices where out[i] < least { short += least - out[i]; out[i] = least }
        while short > 0.5, let widest = out.indices.max(by: { out[$0] < out[$1] }), out[widest] > least {
            let take = min(short, out[widest] - least)
            out[widest] -= take
            short -= take
        }
        return out
    }

    /// Moves the line after pane `index` by `distance` points, counted from where the drag began.
    func moveDivider(_ index: Int, of tabs: [Tab], from start: [CGFloat], by distance: CGFloat) {
        guard start.indices.contains(index + 1) else { return }
        let both = start[index] + start[index + 1]
        let least = min(Self.minimumPane, both / 2)
        var next = start
        next[index] = min(max(start[index] + distance, least), both - least)
        next[index + 1] = both - next[index]
        let total = next.reduce(0, +)
        weights[Self.key(tabs)] = next.map { Double($0 / total) }
    }

    func resetWidths(of tabs: [Tab]) {
        weights[Self.key(tabs)] = nil
        saveWidths()
    }

    func saveWidths() { defaults.set(weights, forKey: Keys.weights) }
}
