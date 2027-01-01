import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Knows that the clipboard holds a link without reading it: iOS answers that question without telling us the link,
/// and hands it over only when the person taps Paste.
@MainActor
@Observable
final class ClipboardOffer {
    static let shared = ClipboardOffer()
    private static let key = "clipboard.handled"
    private(set) var hasLink = false
    @ObservationIgnored private var handled: Int {
        get { UserDefaults.standard.object(forKey: Self.key) as? Int ?? -1 }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    private init() {}

    func look() async {
        #if DEBUG
        if DemoDirector.isActive { return }
        #endif
        let board = UIPasteboard.general
        let count = board.changeCount
        guard count != handled else { return show(false) }
        var found = try? await board.detectedPatterns(for: [\.probableWebURL])
        if found == nil {
            // (Right after starting, iOS sometimes has no answer yet.)
            try? await Task.sleep(for: .seconds(1))
            found = try? await board.detectedPatterns(for: [\.probableWebURL])
        }
        guard count == board.changeCount, count != handled else { return }
        // (Tanzeel and some other apps copy a link only as a link, and the question is about texts.)
        show(found?.contains(\.probableWebURL) == true || board.contains(pasteboardTypes: [UTType.url.identifier]))
    }

    /// Used, closed, or copied from Tanzeel itself.
    func dismiss() {
        handled = UIPasteboard.general.changeCount
        show(false)
    }

    private func show(_ on: Bool) {
        guard hasLink != on else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { hasLink = on }
    }
}

/// "You copied a link": one tap on Paste and the file is on its way. Links that may be a page and not a file go
/// through the Add link sheet first.
struct PasteOffer: View {
    let review: (String) -> Void
    @Environment(\.scenePhase) private var scenePhase
    private var offer: ClipboardOffer { ClipboardOffer.shared }

    var body: some View {
        Group {
            if offer.hasLink {
                HStack(spacing: 12) {
                    Image(systemName: "link")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.teal)
                        .accessibilityHidden(true)
                    Text(tr("نسخت رابط؟", "Copied a link?"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                        Task { await take(providers) }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .tint(.teal)
                    Button { offer.dismiss() } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary).frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("إغلاق", "Close"))
                }
                .padding(.leading, 18)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .frame(maxWidth: 460)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 16)
                .measured("paste-offer")
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: scenePhase) { if scenePhase == .active { await offer.look() } }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in Task { await offer.look() } }
    }

    private func take(_ providers: [NSItemProvider]) async {
        let links = LinkExtractor.extract(from: await PastedLinks.text(providers))
        offer.dismiss()
        guard !links.isEmpty else {
            DownloadManager.shared.post(tr("ما لقينا رابط", "No link found"),
                                        tr("انسخ رابط الملف وجرّب كمان مرة", "Copy the file's link and try again"), isError: true)
            return
        }
        if links.allSatisfy(PastedLinks.looksLikeFile) {
            let manager = DownloadManager.shared
            let said = manager.notice?.id
            if manager.add(urls: links) == 0, manager.pendingStream == nil, manager.notice?.id == said {
                manager.post(tr("موجود بالقائمة", "Already in the list"), links[0].lastPathComponent, isError: false)
            }
        } else {
            review(links.map(\.absoluteString).joined(separator: "\n"))
        }
    }
}

enum PastedLinks {
    /// What was pasted: a link, or a text with links in it.
    static func text(_ providers: [NSItemProvider]) async -> String {
        var text: [String] = []
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self), let url = await load(provider, URL.self) {
                text.append(url.absoluteString)
            } else if provider.canLoadObject(ofClass: String.self), let words = await load(provider, String.self) {
                text.append(words)
            }
        }
        return text.joined(separator: "\n")
    }

    private static func load<T: _ObjectiveCBridgeable>(_ provider: NSItemProvider, _ type: T.Type) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }

    /// The address ends in a file's name. Pages (.html, .php, or no ending) may be something else.
    static func looksLikeFile(_ url: URL) -> Bool {
        let ending = url.pathExtension.lowercased()
        guard (1...5).contains(ending.count), !["html", "htm", "php", "asp", "aspx", "jsp", "cgi"].contains(ending) else { return false }
        return UTType(filenameExtension: ending).map { !$0.isDynamic } ?? false
    }
}
