import SwiftUI
import UniformTypeIdentifiers

/// Under the address field while someone types: open, search, their own sites, where they have been, and one-tap paste.
struct AddressPanel: View {
    let text: String
    /// The iPad's field is on top, the phone's at the bottom: the best answer is always next to the field.
    let isBelowField: Bool
    let onOpen: (URL) -> Void
    let onSubmit: (String) -> Void
    let onClose: () -> Void

    private var browser: BrowserModel { BrowserModel.shared }

    private enum Row: Identifiable {
        case go(URL), search(String), place(HistoryEntry, isOwn: Bool)
        var id: String {
            switch self {
            case .go(let url): return "go" + url.absoluteString
            case .search(let text): return "search" + text
            case .place(let entry, _): return entry.id
            }
        }
    }

    private var rows: [Row] {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The page's own address is there to be replaced, not to look something up.
        let typed = words == browser.currentURL?.absoluteString ? "" : words
        let places = AddressSuggestions.find(typed, sites: browser.sites, history: browser.history).map { entry in
            Row.place(entry, isOwn: browser.sites.contains { $0.url == entry.url })
        }
        guard !typed.isEmpty else { return places }
        if let url = AddressInput.url(typed)?.url { return [.go(url)] + places + [.search(typed)] }
        return [.search(typed)] + places
    }

    var body: some View {
        let list = rows
        ZStack(alignment: isBelowField ? .top : .bottom) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .accessibilityLabel(tr("إغلاق", "Close"))
                .accessibilityAddTraits(.isButton)
            VStack(spacing: 10) {
                if text.isEmpty || text == browser.currentURL?.absoluteString, ClipboardOffer.shared.hasLink { paste }
                if !list.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(isBelowField ? list : list.reversed()) { row in
                            button(row)
                            if row.id != (isBelowField ? list.last?.id : list.first?.id) { Divider().padding(.leading, 52) }
                        }
                    }
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .measured("address-panel")
                }
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .task { await ClipboardOffer.shared.look() }
    }

    private var paste: some View {
        HStack(spacing: 12) {
            Image(systemName: "link").foregroundStyle(.teal).accessibilityHidden(true)
            Text(tr("نسخت رابط؟", "Copied a link?")).font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                Task {
                    let words = await PastedLinks.text(providers)
                    ClipboardOffer.shared.dismiss()
                    if let url = LinkExtractor.extract(from: words).first { onOpen(url) } else if !words.isEmpty { onSubmit(words) }
                }
            }
            .labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .tint(.teal)
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }

    private func button(_ row: Row) -> some View {
        Button {
            switch row {
            case .go(let url): onSubmit(text.isEmpty ? url.absoluteString : text)
            case .search(let words): onClose(); browser.search(words)
            case .place(let entry, _): onOpen(entry.url)
            }
        } label: {
            HStack(spacing: 14) {
                switch row {
                case .go(let url):
                    line("globe", .teal, tr("افتح \(url.host ?? "")", "Open \(url.host ?? "")"), nil)
                case .search(let words):
                    line("magnifyingglass", .secondary, tr("ابحث عن «\(words)»", "Search for “\(words)”"), nil)
                case .place(let entry, let isOwn):
                    line(isOwn ? "star.fill" : "clock.arrow.circlepath", isOwn ? .orange : .secondary, entry.title, entry.url.host)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func line(_ symbol: String, _ tint: Color, _ title: String, _ host: String?) -> some View {
        Group {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint).frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                if let host { Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

/// In place of a page that didn't open: what happened, and the way on.
struct PageProblemView: View {
    let problem: PageProblem
    private var browser: BrowserModel { BrowserModel.shared }

    var body: some View {
        ZStack {
            AmbientBackground()
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: problem.symbol)
                        .font(.system(size: 38, weight: .medium))
                        .foregroundStyle(.orange)
                        .frame(width: 92, height: 92)
                        .background(.orange.opacity(0.15), in: .circle)
                        .accessibilityHidden(true)
                    Text(problem.title).font(.title2.bold()).multilineTextAlignment(.center)
                    Text(problem.message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    VStack(spacing: 10) {
                        Button { browser.retry() } label: {
                            Label(tr("جرّب كمان مرة", "Try again"), systemImage: "arrow.clockwise").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.teal)
                        if let words = problem.search {
                            Button { browser.search(words) } label: {
                                Label(tr("ابحث عنه", "Search for it"), systemImage: "magnifyingglass").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 4)
                            }
                            .buttonStyle(.glass)
                        }
                        Button { browser.closeProblem() } label: {
                            Text(tr("رجوع", "Back")).font(.subheadline.weight(.semibold)).padding(8)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 320)
                    .padding(.top, 8)
                }
                .padding(28)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .measured("page-problem")
            }
            .defaultScrollAnchor(.center)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
