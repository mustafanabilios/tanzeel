import SwiftUI
import UniformTypeIdentifiers

/// The iPad's screen. Sideways: a column of tabs and up to three of them side by side. Upright: the tabs
/// on top and one of them below. In a narrow window `RootView` shows the phone's tabs instead.
struct PadWorkspace: View {
    @Bindable private var router = AppRouter.shared
    @State private var settings = false
    /// Tabs that were on the screen once keep living, like the pages of a tab view.
    @State private var opened: Set<PadLayout.Tab> = []
    @State private var dragStart: [CGFloat]?

    private var layout: PadLayout { PadLayout.shared }

    private static let columnWidth: CGFloat = 86
    private static let barHeight: CGFloat = 60
    private static let edge: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let upright = geo.size.height > geo.size.width
            let controls = Self.windowControls(geo)
            let side = upright ? 0 : Self.columnWidth + PadLayout.gap
            let top = upright ? Self.barHeight + 10 : 0
            let area = CGSize(width: max(1, geo.size.width - Self.edge * 2 - side),
                              height: max(1, geo.size.height - Self.edge - top))
            ZStack(alignment: .topLeading) {
                panes(in: area)
                    .padding(.leading, Self.edge + side)
                    .padding(.top, top)
                if upright {
                    PadBar(room: area.width) { settings = true }
                        .frame(height: Self.barHeight)
                        .frame(maxWidth: .infinity)
                } else {
                    PadColumn(room: area.width) { settings = true }
                        .padding(.top, controls)
                        .frame(width: Self.columnWidth, height: area.height)
                        .padding(.leading, Self.edge)
                }
            }
            .animation(.smooth(duration: 0.32), value: upright)
        }
        // The keyboard covers the lower part; it must not squeeze the layout into another shape.
        .ignoresSafeArea(.keyboard)
        .background(PadBackdrop())
        .onChange(of: router.tab, initial: true) { _, tab in
            withAnimation(.smooth(duration: 0.32)) { layout.bring(tab) }
        }
        .sheet(isPresented: $settings, onDismiss: { BarqHost.shared.openIfAsked(); MerulaHost.shared.openIfAsked() }) {
            SettingsView()
        }
    }

    /// Room for the window's own buttons when Tanzeel runs in a window of its own.
    private static func windowControls(_ geo: GeometryProxy) -> CGFloat {
        let corner = geo.containerCornerInsets.topLeading.height - geo.safeAreaInsets.top
        return corner > 30 ? corner : 0
    }

    // MARK: Panes

    private func panes(in area: CGSize) -> some View {
        let tabs = layout.shown(in: area.width)
        let widths = layout.widths(of: tabs, in: area.width)
        return ZStack(alignment: .topLeading) {
            ForEach(PadLayout.order, id: \.self) { tab in
                let place = tabs.firstIndex(of: tab)
                if place != nil || opened.contains(tab) {
                    let width = place.map { widths[$0] } ?? min(area.width, 420)
                    PadPane(tab: tab, width: width)
                        .frame(width: width, height: area.height)
                        .padding(.leading, place.map { Self.start(of: $0, widths) } ?? 0)
                        .opacity(place == nil ? 0 : 1)
                        .allowsHitTesting(place != nil)
                        .accessibilityHidden(place == nil)
                }
            }
            ForEach(Array(tabs.dropLast().enumerated()), id: \.element) { index, _ in
                divider(index, tabs: tabs, widths: widths)
                    .frame(height: area.height)
                    .padding(.leading, Self.start(of: index + 1, widths) - PadLayout.gap / 2 - 15)
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .onChange(of: tabs, initial: true) { _, tabs in opened.formUnion(tabs) }
    }

    private static func start(of index: Int, _ widths: [CGFloat]) -> CGFloat {
        widths.prefix(index).reduce(0) { $0 + $1 + PadLayout.gap }
    }

    @Environment(\.layoutDirection) private var direction

    private func divider(_ index: Int, tabs: [PadLayout.Tab], widths: [CGFloat]) -> some View {
        Capsule()
            .fill(.primary.opacity(dragStart == nil ? 0.32 : 0.7))
            .frame(width: 5, height: 58)
            .frame(width: 30, height: 120)
            .contentShape(Rectangle())
            .hoverEffect(.highlight)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragStart ?? widths
                        dragStart = start
                        let distance = direction == .rightToLeft ? -drag.translation.width : drag.translation.width
                        layout.moveDivider(index, of: tabs, from: start, by: distance)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        layout.saveWidths()
                    }
            )
            .onTapGesture(count: 2) { withAnimation(.smooth) { layout.resetWidths(of: tabs) } }
            .accessibilityElement()
            .accessibilityLabel(tr("عرض التبويبات", "Width of the tabs"))
            .accessibilityAdjustableAction { way in
                layout.moveDivider(index, of: tabs, from: widths, by: way == .increment ? 60 : -60)
                layout.saveWidths()
            }
    }
}

/// One tab in its own card.
private struct PadPane: View {
    let tab: PadLayout.Tab
    let width: CGFloat

    var body: some View {
        Group {
            switch tab {
            case .downloads: ContentView()
            case .files: MyFilesView()
            case .browser: BrowserView(openDownloads: { AppRouter.shared.tab = .downloads })
            }
        }
        .environment(\.pane, PaneInfo(width: width))
        .measured(tab.rawValue)
        .clipShape(.rect(cornerRadius: 28))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Behind the cards: the app's teal and indigo, wide enough for a big screen.
struct PadBackdrop: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            RadialGradient(colors: [.teal.opacity(0.34), .clear], center: .topLeading, startRadius: 0, endRadius: 760)
            RadialGradient(colors: [.indigo.opacity(0.30), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 760)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Tabs

private struct PadTabItem: Identifiable {
    let tab: PadLayout.Tab
    let title: String
    let symbol: String
    let key: KeyEquivalent
    var id: String { tab.rawValue }

    @MainActor static var all: [PadTabItem] {
        [PadTabItem(tab: .browser, title: tr("المتصفح", "Browser"), symbol: "safari", key: "1"),
         PadTabItem(tab: .downloads, title: tr("النقل", "Transfers"), symbol: "arrow.left.arrow.right.circle", key: "2"),
         PadTabItem(tab: .files, title: tr("ملفاتي", "My Files"), symbol: "folder", key: "3")]
    }
}

/// The column at the leading edge when the iPad lies sideways.
private struct PadColumn: View {
    let room: CGFloat
    let openSettings: () -> Void
    @Environment(DownloadManager.self) private var manager
    private var layout: PadLayout { PadLayout.shared }

    var body: some View {
        let shown = layout.shown(in: room)
        VStack(spacing: 8) {
            ForEach(PadTabItem.all) { item in
                let isOn = shown.contains(item.tab)
                Button { AppRouter.shared.tab = item.tab } label: {
                    label(item.title, item.symbol, isOn: isOn, badge: item.tab == .downloads ? manager.snapshot.activeCount : 0)
                }
                .keyboardShortcut(item.key, modifiers: .command)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .measured("button-" + item.id)
            }
            Button { BarqHost.shared.open() } label: {
                label(tr("برق", "Barq"), "bolt.fill", isOn: false, badge: 0)
            }
            .keyboardShortcut("4", modifiers: .command)
            .modifier(BarqDrop())
            Button { MerulaHost.shared.openLibrary() } label: { label("Merula", "play.rectangle", isOn: false, badge: 0) }
                .keyboardShortcut("5", modifiers: .command)

            Spacer(minLength: 0)
            PadSplitMenu(room: room).measured("split")
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 54, height: 48)
                    .contentShape(.rect(cornerRadius: 16))
            }
            .keyboardShortcut(",", modifiers: .command)
            .hoverEffect(.highlight)
            .accessibilityLabel(tr("الإعدادات", "Settings"))
        }
        .buttonStyle(.plain)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    private func label(_ title: String, _ symbol: String, isOn: Bool, badge: Int) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .symbolVariant(isOn ? .fill : .none)
                .frame(height: 26)
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(isOn ? AnyShapeStyle(.teal) : AnyShapeStyle(.primary.opacity(0.85)))
        .padding(.horizontal, 3)
        .frame(width: 72, height: 66)
        .background(.primary.opacity(isOn ? 0.13 : 0), in: .rect(cornerRadius: 20))
        .overlay(alignment: .topTrailing) {
            if badge > 0 { PadBadge(count: badge).padding(5) }
        }
        .contentShape(.rect(cornerRadius: 20))
        .hoverEffect(.highlight)
    }
}

/// The capsule on top when the iPad stands upright.
private struct PadBar: View {
    let room: CGFloat
    let openSettings: () -> Void
    @Environment(DownloadManager.self) private var manager
    private var layout: PadLayout { PadLayout.shared }

    var body: some View {
        let shown = layout.shown(in: room)
        HStack(spacing: 2) {
            ForEach(PadTabItem.all) { item in
                let isOn = shown.contains(item.tab)
                Button { AppRouter.shared.tab = item.tab } label: {
                    label(item.title, item.symbol, isOn: isOn, badge: item.tab == .downloads ? manager.snapshot.activeCount : 0)
                }
                .keyboardShortcut(item.key, modifiers: .command)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
            Button { BarqHost.shared.open() } label: { label(tr("برق", "Barq"), "bolt.fill", isOn: false, badge: 0) }
            Button { MerulaHost.shared.openLibrary() } label: { label("Merula", "play.rectangle", isOn: false, badge: 0) }
                .keyboardShortcut("4", modifiers: .command)
                .modifier(BarqDrop())
            if PadLayout.capacity(room) > 1 { PadSplitMenu(room: room) }
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 48, height: 46)
                    .contentShape(Capsule())
            }
            .keyboardShortcut(",", modifiers: .command)
            .hoverEffect(.highlight)
            .accessibilityLabel(tr("الإعدادات", "Settings"))
        }
        .buttonStyle(.plain)
        .padding(5)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
        .measured("bar")
    }

    private func label(_ title: String, _ symbol: String, isOn: Bool, badge: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).symbolVariant(isOn ? .fill : .none)
            Text(title).lineLimit(1)
            if badge > 0 { PadBadge(count: badge) }
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(isOn ? AnyShapeStyle(.teal) : AnyShapeStyle(.primary.opacity(0.85)))
        .padding(.horizontal, 17)
        .frame(height: 46)
        .background(.primary.opacity(isOn ? 0.13 : 0), in: Capsule())
        .contentShape(Capsule())
        .hoverEffect(.highlight)
    }
}

private struct PadBadge: View {
    let count: Int

    var body: some View {
        Text(count.formatted())
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(.red, in: Capsule())
    }
}

/// One, two or three tabs at once.
private struct PadSplitMenu: View {
    let room: CGFloat
    private var layout: PadLayout { PadLayout.shared }

    var body: some View {
        let most = PadLayout.capacity(room)
        let now = min(layout.wanted, most)
        Menu {
            Picker(tr("التبويبات مع بعض", "Tabs at once"), selection: Binding(get: { now }, set: { count in
                withAnimation(.smooth(duration: 0.32)) { layout.wanted = count }
            })) {
                Label(tr("تبويبة وحدة", "One tab"), systemImage: "rectangle").tag(1)
                if most >= 2 { Label(tr("تبويبتين جنب بعض", "Two tabs side by side"), systemImage: "rectangle.split.2x1").tag(2) }
                if most >= 3 { Label(tr("ثلاث تبويبات", "Three tabs"), systemImage: "rectangle.split.3x1").tag(3) }
            }
        } label: {
            Image(systemName: now == 1 ? "rectangle" : now == 2 ? "rectangle.split.2x1" : "rectangle.split.3x1")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(now > 1 ? AnyShapeStyle(.teal) : AnyShapeStyle(.primary.opacity(0.85)))
                .frame(width: 54, height: 48)
                .background(.teal.opacity(now > 1 ? 0.16 : 0), in: .rect(cornerRadius: 16))
                .contentShape(.rect(cornerRadius: 16))
        }
        .hoverEffect(.highlight)
        .accessibilityLabel(tr("تقسيم الشاشة", "Split the screen"))
    }
}

// MARK: - Drag and drop

/// Links dropped on Transfers: from the browser beside it, or from another app.
struct LinkDrop: ViewModifier {
    @Environment(\.pane) private var pane
    @State private var isOver = false

    func body(content: Content) -> some View {
        if pane == nil {
            content
        } else {
            content
                .overlay {
                    if isOver {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(.teal, style: StrokeStyle(lineWidth: 3, dash: [10, 7]))
                            .background(.teal.opacity(0.14), in: .rect(cornerRadius: 28))
                            .overlay {
                                Label(tr("أفلت الرابط هون", "Drop the link here"), systemImage: "link.badge.plus")
                                    .font(.title3.bold())
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 14)
                                    .glassEffect(.regular, in: .capsule)
                            }
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(.smooth(duration: 0.2), value: isOver)
                .onDrop(of: [.url, .plainText], isTargeted: $isOver) { providers in Self.receive(providers) }
        }
    }

    @MainActor
    static func receive(_ providers: [NSItemProvider]) -> Bool {
        var took = false
        for provider in providers {
            // A file from My Files is already here.
            if provider.hasItemConformingToTypeIdentifier(FileDrag.type) { continue }
            if provider.canLoadObject(ofClass: URL.self) {
                took = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in take([url]) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                took = true
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    Task { @MainActor in take(LinkExtractor.extract(from: text)) }
                }
            }
        }
        return took
    }

    @MainActor
    private static func take(_ urls: [URL]) {
        let browser = BrowserModel.shared
        for url in urls where LinkCatcher.isWebURL(url) {
            // With a page open, the link goes the way a tapped one does: same checks, same sign-in.
            if browser.isShowingStartPage || browser.lastCommittedURL == nil {
                DownloadManager.shared.add(urls: [url])
            } else {
                browser.catchLink(url)
            }
        }
    }
}

/// A file dragged from My Files and dropped on Barq's button is ready to send.
private struct BarqDrop: ViewModifier {
    @State private var isOver = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(isOver ? 1.12 : 1)
            .animation(.snappy, value: isOver)
            .onDrop(of: [.item, .folder], isTargeted: $isOver) { providers in
                FileDrag.ours(in: providers) { urls in BarqHost.shared.open(sending: urls) }
            }
    }
}
