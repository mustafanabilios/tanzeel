import SwiftUI
import UIKit
import WebKit

/// In-app browser with automatic link catching ("magnetic" catch):
/// any file you open or tap is handed straight to the background downloader.
struct BrowserView: View {
    var openDownloads: () -> Void

    @AppStorage(AppSettings.Keys.autoCatch) private var autoCatch = true
    @State private var addressText = ""
    @State private var showMedia = false
    @FocusState private var addressFocused: Bool

    @Environment(DownloadManager.self) private var manager
    /// On the iPad the bar is on top, like Safari's.
    @Environment(\.pane) private var pane
    private var browser: BrowserModel { BrowserModel.shared }

    var body: some View {
        ZStack {
            AmbientBackground()

            WebViewContainer(webView: browser.webView)
                .opacity(browser.isShowingStartPage ? 0 : 1)
                .allowsHitTesting(!browser.isShowingStartPage)

            if browser.isShowingStartPage {
                StartPageView(autoCatch: autoCatch) { url in
                    addressFocused = false
                    browser.load(url)
                }
                .transition(.opacity)
            } else if let problem = browser.problem {
                PageProblemView(problem: problem).transition(.opacity)
            }

            if addressFocused {
                AddressPanel(text: addressText, isBelowField: pane != nil,
                             onOpen: { url in
                                 addressFocused = false
                                 browser.load(url)
                             },
                             onSubmit: { words in
                                 addressFocused = false
                                 browser.submit(words)
                             },
                             onClose: { addressFocused = false })
                    .transition(.opacity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if let stream = browser.foundStreams.last, !addressFocused {
                    VideoCatchPill {
                        browser.prepareStream(stream.url)
                    }
                    .padding(.bottom, pane == nil ? 0 : 14)
                    .transition(.move(edge: .bottom).combined(with: .scale(scale: 0.8)).combined(with: .opacity))
                }
                if pane == nil { bottomBar }
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.75), value: browser.foundStreams.count)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if pane != nil { bottomBar }
                if let target = manager.refreshTargetID,
                   let row = TransferBoard.shared.row(target) {
                    RefreshModeBanner(fileName: row.item.fileName) {
                        withAnimation(.smooth) { manager.refreshTargetID = nil }
                    }
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .animation(.smooth, value: manager.refreshTargetID)
        .sheet(item: Binding(get: { browser.pendingStream }, set: { browser.pendingStream = $0 })) { pending in
            VideoQualitySheet(streamURL: pending.url, headers: pending.headers, pageTitle: pending.title) { choice in
                manager.addStream(choice, pageURL: pending.pageURL)
                browser.showToast(tr("أُضيف إلى ملفاتك", "Added to your files"),
                                  message: choice.title, isError: false)
            }
        }
        .overlay(alignment: .top) {
            if let toast = browser.toast {
                ToastView(toast: toast, onShow: openDownloads)
                    .padding(.horizontal, 16)
                    .padding(.top, pane == nil ? 8 : 70)
                    .frame(maxWidth: 560)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        // (Longer when it has something to answer.)
                        try? await Task.sleep(for: .seconds(toast.action == nil ? 3 : 7))
                        if browser.toast?.id == toast.id { browser.toast = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.35), value: browser.toast)
        .animation(.easeInOut(duration: 0.2), value: browser.isShowingStartPage)
        .animation(.easeInOut(duration: 0.2), value: browser.problem)
        .animation(.easeOut(duration: 0.18), value: addressFocused)
        .sheet(isPresented: $showMedia) {
            CaughtMediaSheet()
        }
        .onChange(of: browser.currentURL) { _, _ in
            if !addressFocused { addressText = displayText }
        }
        .onChange(of: browser.isShowingStartPage) { _, _ in
            if !addressFocused { addressText = displayText }
        }
        .onChange(of: addressFocused) { _, focused in
            if focused {
                addressText = browser.isShowingStartPage ? "" : (browser.currentURL?.absoluteString ?? "")
                // Like Safari: typing replaces the old address.
                if !addressText.isEmpty {
                    Task {
                        try? await Task.sleep(for: .milliseconds(80))
                        UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                    }
                }
            } else {
                addressText = displayText
            }
        }
        .onAppear { addressText = displayText }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .tanzeelDemoFocusAddress)) { note in
            addressFocused = note.object != nil
            guard let text = note.object as? String else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                addressText = text
            }
        }
        #endif
    }

    private var displayText: String {
        guard !browser.isShowingStartPage, let url = browser.currentURL else { return "" }
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: - Bottom bar (Safari-style, Liquid Glass)

    private var bottomBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if !addressFocused {
                    Button {
                        browser.goBack()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .disabled(!browser.canGoBack && browser.problem == nil && !(browser.isShowingStartPage && browser.currentURL != nil))
                    .accessibilityLabel(tr("رجوع", "Back"))
                    .transition(.scale.combined(with: .opacity))
                    .keyboardShortcut("[", modifiers: .command)

                    if (pane?.width ?? 0) >= 560 {
                        Button { browser.goForward() } label: {
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .disabled(!browser.canGoForward)
                        .keyboardShortcut("]", modifiers: .command)
                        .accessibilityLabel(tr("للأمام", "Forward"))
                    }
                }

                addressField

                if addressFocused {
                    Button(tr("إلغاء", "Cancel")) { addressFocused = false }
                        .buttonStyle(.glass)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    if !(browser.foundMedia.isEmpty && browser.foundStreams.isEmpty) {
                        Button {
                            showMedia = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text("\(browser.foundMedia.count + browser.foundStreams.count)")
                                    .monospacedDigit()
                            }
                            .font(.system(size: 15, weight: .bold))
                            .frame(height: 30)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.teal)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel(tr("الملفات المكتشفة في الصفحة", "Files found on this page"))
                    }

                    moreMenu
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .animation(.spring(duration: 0.3), value: addressFocused)
        .animation(.spring(duration: 0.3), value: browser.foundMedia.isEmpty)
    }

    private var addressField: some View {
        HStack(spacing: 8) {
            Image(systemName: addressFocused ? "magnifyingglass" : (browser.currentURL?.scheme == "https" ? "lock.fill" : "globe"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField(tr("ابحث أو أدخل رابطاً", "Search or enter a link"), text: $addressText)
                .focused($addressFocused)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .multilineTextAlignment(addressFocused ? .leading : .center)
                .environment(\.layoutDirection, addressFocused ? .leftToRight : L10n.direction(for: L10n.current))
                .onSubmit {
                    browser.submit(addressText)
                    addressFocused = false
                }

            if addressFocused {
                if !addressText.isEmpty {
                    Button {
                        addressText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("مسح", "Clear"))
                }
            } else if !browser.isShowingStartPage {
                Button {
                    browser.reloadOrStop()
                } label: {
                    Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(browser.isLoading ? tr("إيقاف", "Stop") : tr("إعادة فتح الصفحة", "Reload"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if browser.isLoading && !browser.isShowingStartPage {
                LoadingBar()
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .contentShape(Capsule())
        .onTapGesture { addressFocused = true }
        .background {
            if pane != nil {
                Button("") { addressFocused = true }
                    .keyboardShortcut("l", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            Toggle(isOn: $autoCatch) {
                Label(tr("الالتقاط التلقائي لروابط الملفات", "Auto-catch file links"), systemImage: "wand.and.sparkles")
            }

            if let url = browser.currentURL, !browser.isShowingStartPage {
                Button {
                    browser.toggleSite()
                } label: {
                    Label(browser.isSaved ? tr("شيله من الصفحة الرئيسية", "Remove from start page") : tr("أضفه للصفحة الرئيسية", "Add to start page"),
                          systemImage: browser.isSaved ? "star.slash" : "star")
                }
                Button {
                    browser.findInPage()
                } label: {
                    Label(tr("ابحث في الصفحة", "Find on page"), systemImage: "text.magnifyingglass")
                }
                Divider()
                Button {
                    browser.catchLink(url)
                } label: {
                    Label(tr("حفظ رابط هذه الصفحة", "Save this page's link"), systemImage: "arrow.down.doc")
                }
                Button {
                    showMedia = true
                } label: {
                    Label(tr("الملفات المكتشفة (\(browser.foundMedia.count))", "Files found (\(browser.foundMedia.count))"), systemImage: "list.bullet.rectangle")
                }
                Divider()
                ShareLink(item: url) {
                    Label(tr("مشاركة الصفحة", "Share page"), systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.url = url
                    ClipboardOffer.shared.dismiss()
                } label: {
                    Label(tr("نسخ الرابط", "Copy link"), systemImage: "link")
                }
                Button {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                } label: {
                    Label(tr("فتح في Safari", "Open in Safari"), systemImage: "safari")
                }
            }

            Divider()
            Toggle(isOn: Binding(get: { browser.wantsDesktop }, set: { browser.setDesktop($0) })) {
                Label(tr("نسخة الكمبيوتر من المواقع", "Desktop sites"), systemImage: "desktopcomputer")
            }
            Button {
                browser.goForward()
            } label: {
                Label(tr("للأمام", "Forward"), systemImage: "chevron.forward")
            }
            .disabled(!browser.canGoForward)
            Button {
                browser.goHome()
            } label: {
                Label(tr("الصفحة الرئيسية", "Start page"), systemImage: "house")
            }
            Button {
                openDownloads()
            } label: {
                Label(tr("عرض الملفات", "Show files"), systemImage: "folder")
            }
            Divider()
            Button(role: .destructive) {
                browser.clearWebsiteData()
            } label: {
                Label(tr("مسح بيانات التصفح", "Clear browsing data"), systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(tr("المزيد", "More"))
    }
}

/// On its own: the progress changes many times while a page opens, and only this line should be drawn for it.
private struct LoadingBar: View {
    var body: some View {
        let progress = BrowserModel.shared.progress
        CapsuleBar(fraction: progress, tint: .teal, height: 3)
            .padding(.horizontal, 18)
            .padding(.bottom, 3)
            .animation(.linear(duration: 0.2), value: progress)
    }
}

// MARK: - Web view host

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Toast

private struct ToastView: View {
    let toast: BrowserToast
    var onShow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                .font(.title3)
                .foregroundStyle(toast.isError ? Color.orange : Color.teal)

            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title)
                    .font(.subheadline.weight(.semibold))
                Text(toast.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let action = toast.action {
                Button(action.title) {
                    BrowserModel.shared.toast = nil
                    action.run()
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.glassProminent)
                .tint(.teal)
            } else if !toast.isError {
                Button(tr("عرض", "View"), action: onShow)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glassProminent)
                    .tint(.teal)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}

// MARK: - Start page

private struct StartPageView: View {
    let autoCatch: Bool
    var onOpen: (URL) -> Void

    private var browser: BrowserModel { BrowserModel.shared }

    private struct QuickSite: Identifiable {
        var id: String { url }
        let title: String
        let symbol: String
        let url: String
    }

    private let quickSites: [QuickSite] = [
        QuickSite(title: "Google", symbol: "magnifyingglass", url: "https://www.google.com"),
        QuickSite(title: "DuckDuckGo", symbol: "shield.lefthalf.filled", url: "https://duckduckgo.com"),
        QuickSite(title: "Archive", symbol: "building.columns", url: "https://archive.org"),
        QuickSite(title: "GitHub", symbol: "chevron.left.forwardslash.chevron.right", url: "https://github.com")
    ]

    private var recent: [HistoryEntry] { Array(browser.history.prefix(8)) }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "safari")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.teal)
                        .frame(width: 92, height: 92)
                        .glassEffect(.regular.tint(.teal.opacity(0.15)), in: .circle)
                    Text(tr("متصفح Tanzeel Files", "Tanzeel Files Browser"))
                        .font(.title2.bold())
                    Text(tr("افتح موقعاً واضغط رابط ملف — مثل مستند أو أرشيف — ليُحفظ في تطبيق الملفات.", "Open a site and tap a file link — a document or archive, for example — to save it in the Files app."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .padding(.top, 30)

                HStack(spacing: 10) {
                    Image(systemName: autoCatch ? "wand.and.sparkles" : "hand.raised")
                        .foregroundStyle(autoCatch ? Color.teal : Color.orange)
                    Text(autoCatch
                         ? tr("الالتقاط التلقائي مفعّل — روابط الملفات اللي بتضغطها تنضاف لملفاتك فوراً.", "Auto-catch is on — file links you tap go straight to your files.")
                         : tr("الالتقاط التلقائي متوقف — اضغط مطولاً على أي رابط واختر «حفظ بواسطة Tanzeel».", "Auto-catch is off — long-press any link and choose “Save with Tanzeel”."))
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 14)], spacing: 14) {
                    ForEach(browser.sites) { site in
                        Button { onOpen(site.url) } label: {
                            VStack(spacing: 8) {
                                SiteLetter(site: site, side: 58)
                                Text(site.title)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: 84)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                withAnimation(.smooth) { browser.removeSite(site.url) }
                            } label: {
                                Label(tr("شيله من الصفحة الرئيسية", "Remove from start page"), systemImage: "star.slash")
                            }
                        }
                    }
                    ForEach(quickSites) { site in
                        Button {
                            if let url = URL(string: site.url) { onOpen(url) }
                        } label: {
                            VStack(spacing: 8) {
                                Image(systemName: site.symbol)
                                    .font(.system(size: 22, weight: .medium))
                                    .frame(width: 58, height: 58)
                                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                                Text(site.title)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !browser.history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(tr("زرتها مؤخراً", "Recently visited"))
                            .font(.headline)
                        VStack(spacing: 0) {
                            ForEach(recent) { entry in
                                Button {
                                    onOpen(entry.url)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.subheadline)
                                                .lineLimit(1)
                                            Text(entry.url.host ?? entry.url.absoluteString)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        withAnimation(.smooth) { browser.removeFromHistory(entry.url) }
                                    } label: {
                                        Label(tr("شيله من السجل", "Remove from history"), systemImage: "trash")
                                    }
                                }
                                if entry.id != recent.last?.id {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                        .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

/// A site of the person's own: its first letter on a color that is always the same for it.
struct SiteLetter: View {
    let site: HistoryEntry
    let side: CGFloat

    private var name: String {
        let host = site.url.host?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    private var tint: Color {
        let colors: [Color] = [.teal, .indigo, .orange, .pink, .blue, .green, .purple, .red]
        return colors[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % colors.count]
    }

    var body: some View {
        Text(name.prefix(1).uppercased())
            .font(.system(size: side * 0.42, weight: .bold, design: .rounded))
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(tint.opacity(0.17), in: .rect(cornerRadius: side * 0.31))
            .accessibilityHidden(true)
    }
}

// MARK: - Caught media sheet

/// IDM-style floating "Download this video" button.
private struct VideoCatchPill: View {
    var action: () -> Void
    @State private var glow = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "play.rectangle.on.rectangle.fill")
                    .symbolEffect(.pulse, options: .repeating)
                Text(tr("حفظ الوسائط", "Save media"))
                    .font(.subheadline.weight(.bold))
                Image(systemName: "chevron.up.circle.fill")
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .buttonStyle(.glassProminent)
        .tint(.purple)
        .shadow(color: .purple.opacity(glow ? 0.55 : 0.15), radius: glow ? 18 : 6)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { glow = true }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: glow)
    }
}

/// Shown while the user is catching a fresh link for an expired download.
private struct RefreshModeBanner: View {
    let fileName: String
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "link.badge.plus")
                .foregroundStyle(.teal)
                .symbolEffect(.pulse, options: .repeating)
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("اضغط رابط الملف من جديد", "Tap the file link again"))
                    .font(.footnote.weight(.semibold))
                Text(tr("لتحديث رابط «\(fileName)»", "to refresh “\(fileName)”"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button(tr("إلغاء", "Cancel"), action: onCancel)
                .font(.caption.weight(.semibold))
                .buttonStyle(.glass)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

struct CaughtMediaSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var browser: BrowserModel { BrowserModel.shared }

    var body: some View {
        NavigationStack {
            List {
                if !browser.foundStreams.isEmpty {
                    Section {
                        ForEach(browser.foundStreams) { media in
                            Button {
                                dismiss()
                                browser.prepareStream(media.url)
                            } label: {
                                HStack(spacing: 12) {
                                    FileIconView(fileName: "video.mp4", tint: .purple)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(media.label.isEmpty ? tr("فيديو", "Video") : media.label)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Text("\(media.kindTitle) • \(media.url.host ?? "")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Label(tr("الجودة", "Quality"), systemImage: "slider.horizontal.3")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.purple)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(tr("فيديوهات بجودات متعددة", "Videos with multiple qualities"))
                    }
                }
                if browser.foundMedia.isEmpty && browser.foundStreams.isEmpty {
                    ContentUnavailableView(tr("لا توجد ملفات مكتشفة", "No files found"),
                                           systemImage: "magnifyingglass",
                                           description: Text(tr("شغّل الوسائط في الصفحة أو انتظر حتى تكتمل الصفحة، وستظهر هنا تلقائياً.", "Play the media on the page or wait for it to load — it will show up here automatically.")))
                        .listRowBackground(Color.clear)
                } else if !browser.foundMedia.isEmpty {
                    Section {
                        ForEach(browser.foundMedia) { media in
                            HStack(spacing: 12) {
                                FileIconView(fileName: media.fileName, tint: .teal)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(media.fileName)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(media.kindTitle) • \(media.url.host ?? "")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button {
                                    browser.catchLink(media.url)
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.glassProminent)
                                .buttonBorderShape(.circle)
                                .tint(.teal)
                            }
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.url = media.url
                                    ClipboardOffer.shared.dismiss()
                                } label: {
                                    Label(tr("نسخ الرابط", "Copy link"), systemImage: "link")
                                }
                            }
                        }
                    } footer: {
                        Text(tr("الوسائط المحمية (DRM) أو من منصات البث والتواصل ما بتظهر هنا.", "DRM-protected media and media from streaming or social platforms don't appear here."))
                    }
                }
            }
            .navigationTitle(tr("ملفات الصفحة", "Page files"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("إغلاق", "Close")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("حفظ الكل", "Save all")) {
                        browser.catchAllFoundMedia()
                        dismiss()
                    }
                    .disabled(browser.foundMedia.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
