import Foundation
import Observation
import UIKit
import WebKit

/// A file/video found on the current page by the media sniffer.
struct CaughtMedia: Identifiable, Hashable {
    var id: String { url.absoluteString }
    let url: URL
    let kind: String
    let label: String

    var fileName: String { FileNamer.initialName(for: url) }

    var kindTitle: String {
        switch kind {
        case "video": return tr("فيديو", "Video")
        case "audio": return tr("صوت", "Audio")
        case "stream": return tr("بث فيديو", "Video stream")
        default: return tr("ملف", "File")
        }
    }
}

struct BrowserToast: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    let isError: Bool
    /// Its own button, in place of "View".
    var action: (title: String, run: @MainActor () -> Void)?

    static func == (a: BrowserToast, b: BrowserToast) -> Bool { a.id == b.id }
}

/// Shown in place of a page that didn't open.
struct PageProblem: Equatable {
    let url: URL
    let symbol: String
    let title: String
    let message: String
    /// The site may not exist: offer to search for what was typed.
    var search: String?
}

struct HistoryEntry: Codable, Hashable, Identifiable {
    var id: String { url.absoluteString }
    let url: URL
    let title: String
}

/// State + actions of the in-app browser. One shared WKWebView survives tab switches.
@MainActor
@Observable
final class BrowserModel {
    static let shared = BrowserModel()

    private(set) var currentURL: URL?
    private(set) var title = ""
    private(set) var progress: Double = 0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isShowingStartPage = true
    private(set) var foundMedia: [CaughtMedia] = []
    /// HLS video streams playing on the current page (offered with a quality picker).
    private(set) var foundStreams: [CaughtMedia] = []
    /// A stream the user tapped "Download video" on — shows the quality sheet.
    var pendingStream: PendingStream?
    private(set) var history: [HistoryEntry] = []
    /// The person's own sites on the start page.
    private(set) var sites: [HistoryEntry] = []
    private(set) var problem: PageProblem?
    private(set) var wantsDesktop = false
    var toast: BrowserToast?

    let webView: WKWebView
    @ObservationIgnored private let coordinator: BrowserCoordinator
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var userAgent: String?
    @ObservationIgnored private(set) var lastCommittedURL: URL?

    @ObservationIgnored private var arriving: [CaughtMedia] = []
    @ObservationIgnored private var knownMedia: Set<URL> = []
    /// An address typed without http or https, while it is being tried.
    @ObservationIgnored private var guess: (url: URL, text: String)?
    @ObservationIgnored private var crashes: [Date] = []
    @ObservationIgnored private var reloadWhenSeen = false
    /// Names and passwords given to sites in this run, so the files behind them open too. A running file
    /// carries its own until it is done, like the site's cookies.
    @ObservationIgnored private var logins: [String: String] = [:]

    private static let historyKey = "browser.history"
    private static let sitesKey = "browser.sites"
    /// Kept for the suggestions; the start page shows the newest few.
    private static let historyLimit = 60

    private init() {
        let coordinator = BrowserCoordinator()

        let contentController = WKUserContentController()
        contentController.addUserScript(WKUserScript(source: MediaSniffer.script,
                                                     injectionTime: .atDocumentEnd,
                                                     forMainFrameOnly: false))
        contentController.add(WeakScriptHandler(coordinator), name: MediaSniffer.handlerName)

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        // Behave like Safari, so sites serve their normal player: Safari's user-agent ending
        // (some sites give embedded browsers a cut-down or broken player), muted autoplay
        // allowed (players that start muted stayed black), full screen, AirPlay and PiP.
        let major = UIDevice.current.systemVersion.split(separator: ".").first.map(String.init) ?? "26"
        configuration.applicationNameForUserAgent = "Version/\(major).0 Mobile/15E148 Safari/604.1"
        configuration.mediaTypesRequiringUserActionForPlayback = .audio
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile

        let web = WKWebView(frame: .zero, configuration: configuration)
        web.allowsBackForwardNavigationGestures = true
        #if DEBUG
        web.isInspectable = true
        #endif
        web.isFindInteractionEnabled = true
        web.backgroundColor = .systemBackground
        let pull = UIRefreshControl()
        web.scrollView.refreshControl = pull

        self.coordinator = coordinator
        self.webView = web
        self.history = Self.load(Self.historyKey)
        self.sites = Self.load(Self.sitesKey)

        coordinator.model = self
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        pull.addTarget(coordinator, action: #selector(BrowserCoordinator.pulled), for: .valueChanged)
        observeWebView()
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadIfEmptied() }
        }
    }

    // MARK: - Navigation

    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let (url, isGuess) = AddressInput.url(trimmed) {
            load(url)
            if isGuess { guess = (url, trimmed) }
        } else {
            search(trimmed)
        }
    }

    func search(_ text: String) {
        if let url = AddressInput.search(text) { load(url) }
    }

    func load(_ url: URL) {
        isShowingStartPage = false
        problem = nil
        guess = nil
        webView.load(URLRequest(url: url))
    }

    /// The page that didn't open, once more.
    func retry() {
        if let problem { load(problem.url) }
    }

    /// Back to what was there before the page that didn't open.
    func closeProblem() {
        problem = nil
        if webView.url == nil || lastCommittedURL == nil { isShowingStartPage = true }
    }

    func goBack() {
        if problem != nil { return closeProblem() }
        if isShowingStartPage, webView.url != nil {
            isShowingStartPage = false
        } else {
            webView.goBack()
        }
    }

    func goForward() { webView.goForward() }

    func reloadOrStop() {
        if webView.isLoading { webView.stopLoading() } else if problem != nil { retry() } else { webView.reload() }
    }

    /// The computer version of the site: some show their files only there.
    func setDesktop(_ on: Bool) {
        guard wantsDesktop != on else { return }
        wantsDesktop = on
        let major = UIDevice.current.systemVersion.split(separator: ".").first.map(String.init) ?? "26"
        webView.customUserAgent = on
            ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(major).0 Safari/605.1.15" : nil
        userAgent = nil
        if !isShowingStartPage { webView.reload() }
    }

    func findInPage() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    // MARK: - Sites on the start page

    var isSaved: Bool { currentURL.map { url in sites.contains { $0.url == url } } ?? false }

    func toggleSite() {
        guard let url = currentURL, LinkCatcher.isWebURL(url) else { return }
        if isSaved { return removeSite(url) }
        sites.insert(HistoryEntry(url: url, title: title.isEmpty ? url.host ?? url.absoluteString : title), at: 0)
        Self.store(sites, Self.sitesKey)
        showToast(tr("صار بالصفحة الرئيسية", "On the start page"), message: title.isEmpty ? url.host ?? "" : title, isError: false, action: (tr("تراجع", "Undo"), { self.removeSite(url) }))
    }

    func removeSite(_ url: URL) {
        sites.removeAll { $0.url == url }
        Self.store(sites, Self.sitesKey)
    }

    func removeFromHistory(_ url: URL) {
        history.removeAll { $0.url == url }
        Self.store(history, Self.historyKey)
    }

    func goHome() {
        webView.stopLoading()
        problem = nil
        isShowingStartPage = true
    }

    func clearWebsiteData() {
        logins = [:]
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                 modifiedSince: .distantPast,
                                                 completionHandler: {})
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
        showToast(tr("تم مسح بيانات التصفح", "Browsing data cleared"), message: tr("الكوكيز والسجل وذاكرة المواقع", "Cookies, history and site data"), isError: false)
    }

    // MARK: - Catching links

    /// Hands a link to the background downloader, carrying the site's session with it.
    func catchLink(_ url: URL, suggestedName: String? = nil, referer: URL? = nil) {
        if MediaPolicy.isBlocked(url) || MediaPolicy.isBlocked(referer ?? lastCommittedURL) {
            showToast(tr("غير مسموح", "Not allowed"), message: MediaPolicy.blockedMessage, isError: true)
            return
        }
        if StreamInspector.kind(of: url) != nil {
            prepareStream(url)
            return
        }
        guard LinkCatcher.isDownloadable(url) else {
            showToast(tr("لا يمكن حفظ هذا الرابط مباشرة", "This link can't be saved directly"),
                      message: tr("يبدو أنه بث مباشر وليس ملفاً واحداً", "It looks like a live stream, not a single file"),
                      isError: true)
            return
        }
        let pageURL = referer ?? lastCommittedURL
        Task { @MainActor in
            let headers = await self.sessionHeaders(for: url, referer: pageURL)
            let manager = DownloadManager.shared
            let refreshing = manager.refreshTargetID != nil
            let added = manager.add(urls: [url], customName: suggestedName, headers: headers, pageURL: pageURL)
            if refreshing && added > 0 {
                // The manager matches it to the expired download by size and continues it.
                self.showToast(tr("جارٍ مطابقة الرابط الجديد…", "Matching the new link…"),
                               message: suggestedName ?? FileNamer.initialName(for: url), isError: false)
                return
            }
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(added > 0 ? .success : .warning)
            self.showToast(added > 0 ? tr("أُضيف إلى ملفاتك", "Added to your files") : tr("موجود في ملفاتك مسبقاً", "Already in your files"),
                           message: suggestedName ?? FileNamer.initialName(for: url),
                           isError: false)
        }
    }

    /// Collects the site's session (cookies, referer, user agent) and opens the quality picker.
    func prepareStream(_ url: URL) {
        if MediaPolicy.isBlocked(url) || MediaPolicy.isBlocked(lastCommittedURL) {
            showToast(tr("غير مسموح", "Not allowed"), message: MediaPolicy.blockedMessage, isError: true)
            return
        }
        let pageURL = lastCommittedURL
        let pageTitle = webView.title
        let manager = DownloadManager.shared
        if let target = manager.refreshTargetID,
           let item = manager.items.first(where: { $0.id == target }), item.isStream {
            // The user came here to refresh this video's expired link.
            Task { @MainActor in
                let headers = await self.sessionHeaders(for: url, referer: pageURL)
                switch await manager.refreshLink(target, with: url, headers: headers) {
                case .refreshed:
                    self.showToast(tr("تم تحديث الرابط ⚡︎", "Link refreshed ⚡︎"),
                                   message: tr("«\(item.fileName)» يكمل من حيث توقف", "“\(item.fileName)” continues where it stopped"),
                                   isError: false)
                case .sizeMismatch, .differentFile:
                    self.showToast(tr("فيديو مختلف", "Different video"),
                                   message: tr("هذا الرابط لفيديو آخر", "This link is for a different video"), isError: true)
                case .failed(let message):
                    self.showToast(tr("تعذّر التحديث", "Couldn't refresh"), message: message, isError: true)
                }
            }
            return
        }
        Task { @MainActor in
            let headers = await self.sessionHeaders(for: url, referer: pageURL)
            self.pendingStream = PendingStream(url: url, headers: headers,
                                               title: (pageTitle?.isEmpty ?? true) ? nil : pageTitle,
                                               pageURL: pageURL)
        }
    }

    var isCurrentSiteBlocked: Bool { MediaPolicy.isBlocked(lastCommittedURL) }

    func catchAllFoundMedia() {
        for media in foundMedia { catchLink(media.url) }
    }

    func showToast(_ title: String, message: String, isError: Bool, action: (title: String, run: @MainActor () -> Void)? = nil) {
        toast = BrowserToast(title: title, message: message, isError: isError, action: action)
    }

    // MARK: - Sites that ask for a name and password

    /// Basic is the kind a file request can repeat by itself.
    func signedIn(_ space: URLProtectionSpace, name: String, password: String) {
        guard space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic else { return }
        logins[Self.place(space.protocol ?? "", space.host, space.port)] = "Basic " + Data("\(name):\(password)".utf8).base64EncodedString()
    }

    private static func place(_ scheme: String, _ host: String, _ port: Int) -> String { "\(scheme.lowercased())://\(host.lowercased()):\(port)" }

    /// Only for the very server it was given to.
    private func login(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host else { return nil }
        return logins[Self.place(scheme, host, url.port ?? (scheme == "https" ? 443 : 80))]
    }

    // MARK: - Windows a page wants to open

    /// A script asked for a window on another site. It used to take the place of the page, which is what
    /// advertising does to the site someone was reading.
    func offerWindow(_ url: URL) {
        showToast(tr("الموقع بدو يفتح صفحة ثانية", "This site wants to open another page"), message: url.host ?? url.absoluteString, isError: true,
                  action: (tr("افتح", "Open"), { self.load(url) }))
    }

    fileprivate func sessionHeaders(for url: URL, referer: URL?) async -> [String: String] {
        var headers: [String: String] = [:]

        if userAgent == nil {
            userAgent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String
        }
        if let userAgent { headers["User-Agent"] = userAgent }
        if let referer, LinkCatcher.isWebURL(referer) { headers["Referer"] = referer.absoluteString }
        if let login = login(for: url) { headers["Authorization"] = login }

        let cookies = await allCookies().filter { LinkCatcher.cookie($0, matches: url) }
        if !cookies.isEmpty, let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"] {
            headers["Cookie"] = cookieHeader
        }
        return headers
    }

    private func allCookies() async -> [HTTPCookie] {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    // MARK: - Coordinator callbacks

    func didCommitNavigation() {
        lastCommittedURL = webView.url
        knownMedia = []
        arriving = []
        if !foundMedia.isEmpty { foundMedia = [] }
        if !foundStreams.isEmpty { foundStreams = [] }
        if problem != nil { problem = nil }
        guess = nil
        PageDialogs.newPage()
        refreshState()
    }

    func didFinishNavigation() {
        refreshState()
        guard let url = webView.url, LinkCatcher.isWebURL(url) else { return }
        let entry = HistoryEntry(url: url, title: webView.title ?? url.host ?? url.absoluteString)
        history.removeAll { $0.url == url }
        history.insert(entry, at: 0)
        if history.count > Self.historyLimit { history = Array(history.prefix(Self.historyLimit)) }
        Self.store(history, Self.historyKey)
    }

    /// `opened`: part of the page is there already, so only a message.
    func didFailNavigation(_ error: Error, opened: Bool) {
        refreshState()
        let nsError = error as NSError
        // Cancelled, or interrupted because we caught the file — not real errors.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204) { return }
        let typed = guess
        guess = nil
        let code = nsError.domain == NSURLErrorDomain ? nsError.code : 0
        guard !opened, let url = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? typed?.url ?? webView.url else {
            showToast(tr("تعذّر فتح الصفحة", "Couldn't open the page"), message: nsError.localizedDescription, isError: true)
            return
        }
        // https was our own guess and nobody speaks it there: once more with http. Never when the site's
        // certificate is the problem — that is a warning, not a missing door.
        if let typed, url.host == typed.url.host, url.scheme == "https", var parts = URLComponents(url: typed.url, resolvingAgainstBaseURL: false),
           [NSURLErrorCannotConnectToHost, NSURLErrorSecureConnectionFailed, NSURLErrorNetworkConnectionLost].contains(code) {
            parts.scheme = "http"
            if let plain = parts.url { return load(plain) }
        }
        problem = Self.problem(url, code: code, text: nsError.localizedDescription, typed: typed?.text)
    }

    private static func problem(_ url: URL, code: Int, text: String, typed: String?) -> PageProblem {
        let host = url.host ?? url.absoluteString
        switch code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return PageProblem(url: url, symbol: "wifi.slash", title: tr("ما في إنترنت", "No internet connection"),
                               message: tr("تأكد من الواي فاي أو بيانات الجوال وجرّب كمان مرة.", "Check Wi-Fi or mobile data and try again."))
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return PageProblem(url: url, symbol: "questionmark.circle", title: tr("ما لقينا هالموقع", "This site wasn't found"),
                               message: tr("تأكد من العنوان: \(host)", "Check the address: \(host)"), search: typed ?? host)
        case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return PageProblem(url: url, symbol: "clock.badge.exclamationmark", title: tr("الموقع ما ردّ", "The site doesn't answer"),
                               message: tr("ممكن يكون \(host) مشغول أو مسكّر هلأ.", "\(host) may be busy or down right now."))
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorSecureConnectionFailed:
            return PageProblem(url: url, symbol: "lock.slash", title: tr("الاتصال مش آمن", "The connection isn't safe"),
                               message: tr("ما قدرنا نتأكد إنه هاد فعلاً \(host)، فما فتحناه.", "We couldn't make sure this is really \(host), so it wasn't opened."))
        default:
            return PageProblem(url: url, symbol: "exclamationmark.triangle", title: tr("تعذّر فتح الصفحة", "Couldn't open the page"), message: text)
        }
    }

    /// iOS took the page's memory, or the page was too much for it. Loading it again and again would never end.
    func pageEmptied() {
        guard UIApplication.shared.applicationState == .active else {
            reloadWhenSeen = true
            return
        }
        crashes = crashes.filter { $0.timeIntervalSinceNow > -60 } + [Date()]
        if crashes.count <= 2 {
            webView.reload()
        } else if let url = webView.url ?? lastCommittedURL {
            crashes = []
            problem = PageProblem(url: url, symbol: "bolt.slash", title: tr("هالصفحة تقيلة على الجهاز", "This page is too heavy"),
                                  message: tr("وقفت أكثر من مرة، فما رجعنا فتحناها لحالها.", "It stopped several times, so it isn't opened again by itself."))
        }
    }

    private func reloadIfEmptied() {
        guard reloadWhenSeen else { return }
        reloadWhenSeen = false
        webView.reload()
    }

    func receiveMedia(_ body: Any) {
        guard let dict = body as? [String: Any],
              let string = dict["url"] as? String,
              let url = URL(string: string) else { return }
        if MediaPolicy.isBlocked(url) || MediaPolicy.isBlocked(lastCommittedURL) { return }
        if StreamInspector.kind(of: url) != nil || (dict["kind"] as? String) == "stream" {
            guard LinkCatcher.isWebURL(url) else { return }
            let isMain = (dict["main"] as? Bool) ?? false
            if let existing = foundStreams.firstIndex(where: { $0.url == url }) {
                // The video actually playing on screen goes first.
                if isMain, existing != 0 { foundStreams.insert(foundStreams.remove(at: existing), at: 0) }
                return
            }
            guard foundStreams.count < 20 else { return }
            let media = CaughtMedia(url: url, kind: "stream", label: dict["label"] as? String ?? "")
            if isMain { foundStreams.insert(media, at: 0) } else { foundStreams.append(media) }
            return
        }
        guard LinkCatcher.isDownloadable(url), knownMedia.count < 150, knownMedia.insert(url).inserted else { return }
        let media = CaughtMedia(url: url,
                                kind: dict["kind"] as? String ?? "link",
                                label: dict["label"] as? String ?? "")
        // A page reports its links one by one, all in the same moment: show them together.
        arriving.append(media)
        guard arriving.count == 1 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !arriving.isEmpty else { return }
            foundMedia += arriving
            arriving = []
        }
    }

    // MARK: - Private

    private func observeWebView() {
        let handler: (WKWebView) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshState() }
        }
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { web, _ in handler(web) },
            webView.observe(\.title, options: [.new]) { web, _ in handler(web) },
            webView.observe(\.url, options: [.new]) { web, _ in handler(web) },
            webView.observe(\.canGoBack, options: [.new]) { web, _ in handler(web) },
            webView.observe(\.canGoForward, options: [.new]) { web, _ in handler(web) },
            webView.observe(\.isLoading, options: [.new]) { web, _ in handler(web) }
        ]
    }

    /// Only what changed: every one of these redraws something.
    private func refreshState() {
        func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<BrowserModel, Value>, _ value: Value) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        set(\.progress, webView.estimatedProgress)
        set(\.title, webView.title ?? "")
        set(\.currentURL, webView.url)
        set(\.canGoBack, webView.canGoBack)
        set(\.canGoForward, webView.canGoForward)
        set(\.isLoading, webView.isLoading)
        if !isLoading, let pull = webView.scrollView.refreshControl, pull.isRefreshing { pull.endRefreshing() }
    }

    private static func load(_ key: String) -> [HistoryEntry] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([HistoryEntry].self, from: $0) } ?? []
    }

    private static func store(_ list: [HistoryEntry], _ key: String) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - WebKit delegates

@MainActor
final class BrowserCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    weak var model: BrowserModel?

    // Before loading: magnet links, other apps' links, <a download>, and file-looking links.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = model?.wantsDesktop == true ? .desktop : .mobile
        return (verdict(webView, navigationAction), preferences)
    }

    private func verdict(_ webView: WKWebView, _ navigationAction: WKNavigationAction) -> WKNavigationActionPolicy {
        guard let model, let url = navigationAction.request.url else { return .allow }
        switch LinkPolicy.verdict(url) {
        case .web:
            break
        case .magnet:
            model.showToast(tr("روابط التورنت (magnet) غير مدعومة", "Torrent (magnet) links aren't supported"),
                            message: tr("iOS لا يسمح بتطبيقات التورنت — استخدم رابطاً مباشراً للملف", "iOS doesn't allow torrent clients — use a direct file link"),
                            isError: true)
            return .cancel
        case .installer:
            model.showToast(tr("روابط تثبيت التطبيقات غير مدعومة", "Links that install apps aren't supported"),
                            message: tr("Tanzeel لا يثبّت التطبيقات. استخدم App Store", "Tanzeel doesn't install apps. Use the App Store"),
                            isError: true)
            return .cancel
        case .system:
            // Phone, mail, messages and the App Store open only when the user taps such a link.
            if navigationAction.navigationType == .linkActivated { LinkPolicy.openInSystem(url) }
            return .cancel
        case .blocked:
            // A page opened in Tanzeel stays in Tanzeel. Sites jump to their own apps
            // (youtube://, vnd.youtube:, soundcloud://, intent:…) on their own or from an
            // "Open app" button — never follow those.
            return .cancel
        }

        guard LinkCatcher.isWebURL(url) else { return Self.allowHere }

        if navigationAction.shouldPerformDownload {
            model.catchLink(url, referer: webView.url)
            return .cancel
        }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let method = (navigationAction.request.httpMethod ?? "GET").uppercased()
        if AppSettings.autoCatchEnabled, isMainFrame, method == "GET", LinkCatcher.looksLikeFile(url) {
            model.catchLink(url, referer: webView.url)
            return .cancel
        }
        return Self.allowHere
    }

    /// WebKit's "allow without trying app links": the page loads here instead of iOS handing a
    /// universal link (youtube.com, soundcloud.com…) to an installed app. Other iOS browsers
    /// load pages the same way.
    private static let allowHere = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

    // After the server answers: catch anything that is really a file.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard let model,
              let url = navigationResponse.response.url,
              LinkCatcher.isDownloadable(url) else { return .allow }

        let shouldCatch = LinkCatcher.shouldCatch(response: navigationResponse.response,
                                                  canShowMIMEType: navigationResponse.canShowMIMEType,
                                                  autoCatch: AppSettings.autoCatchEnabled,
                                                  isMainFrame: navigationResponse.isForMainFrame)
        guard shouldCatch else { return .allow }
        model.catchLink(url, referer: model.lastCommittedURL)
        return .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        model?.didCommitNavigation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model?.didFinishNavigation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        model?.didFailNavigation(error, opened: true)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        model?.didFailNavigation(error, opened: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        model?.pageEmptied()
    }

    @objc func pulled() {
        guard let web = model?.webView else { return }
        if web.url == nil { web.scrollView.refreshControl?.endRefreshing() } else { web.reload() }
    }

    // MARK: What a site asks the person

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await PageDialogs.tell(message, in: webView, host: Self.host(frame))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await PageDialogs.confirm(message, in: webView, host: Self.host(frame))
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await PageDialogs.prompt(prompt, text: defaultText, in: webView, host: Self.host(frame))
    }

    private static func host(_ frame: WKFrameInfo) -> String {
        let host = frame.securityOrigin.host
        return host.isEmpty ? tr("هالصفحة", "this page") : host
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod), !space.isProxy() else {
            return (.performDefaultHandling, nil)
        }
        if challenge.previousFailureCount == 0, let known = challenge.proposedCredential, known.hasPassword {
            model?.signedIn(space, name: known.user ?? "", password: known.password ?? "")
            return (.useCredential, known)
        }
        guard let answer = await PageDialogs.signIn(host: space.host, isEncrypted: space.receivesCredentialSecurely,
                                                    again: challenge.previousFailureCount > 0, in: webView) else {
            return (.performDefaultHandling, nil)
        }
        model?.signedIn(space, name: answer.name, password: answer.password)
        return (.useCredential, URLCredential(user: answer.name, password: answer.password, persistence: .forSession))
    }

    // Tanzeel's camera permission is only for reading Barq's code, never for websites.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    // target="_blank" / window.open → open in the same view (so downloads are still caught).
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        let url = navigationAction.request.url
        // A tapped link, the site's own pages and files open here. A script that wants a window on another site has to ask.
        if navigationAction.navigationType != .linkActivated, let url, LinkCatcher.isWebURL(url), !LinkCatcher.looksLikeFile(url),
           let here = webView.url?.host, let there = url.host, !Self.sameSite(here, there) {
            model?.offerWindow(url)
        } else {
            webView.load(navigationAction.request)
        }
        return nil
    }

    /// files.example.com and www.example.com belong together. (Close enough for a question; nothing is decided by it alone.)
    static func sameSite(_ a: String, _ b: String) -> Bool {
        func end(_ host: String) -> String {
            let parts = host.lowercased().split(separator: ".")
            // example.co.uk: a short ending needs one more part.
            let count = parts.count > 2 && parts[parts.count - 2].count <= 3 && parts[parts.count - 1].count == 2 ? 3 : 2
            return parts.suffix(count).joined(separator: ".")
        }
        return end(a) == end(b)
    }

    // Long-press a link → "Download with Tanzeel".
    func webView(_ webView: WKWebView,
                 contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        let link = elementInfo.linkURL
        // No menu and no preview for a link that would install an app.
        if let link, LinkPolicy.isInstaller(link) { return nil }
        let referer = webView.url
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            MainActor.assumeIsolated { () -> UIMenu in
                guard let link, LinkCatcher.isDownloadable(link) else {
                    return UIMenu(title: "", children: suggested)
                }
                let download = UIAction(title: tr("حفظ بواسطة Tanzeel", "Save with Tanzeel"),
                                        image: UIImage(systemName: "arrow.down.circle.fill")) { _ in
                    MainActor.assumeIsolated {
                        self?.model?.catchLink(link, referer: referer)
                    }
                }
                let children: [UIMenuElement] = [download] + suggested
                return UIMenu(title: "", children: children)
            }
        }
    }

    // Media sniffer messages.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        model?.receiveMedia(message.body)
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
@MainActor
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

#if DEBUG
extension BrowserModel {
    func probeHeaders(for url: URL) async -> [String: String] { await sessionHeaders(for: url, referer: nil) }

    /// Store-capture page: a fictional product download page (no real brand).
    func loadDemoPage() {
        isShowingStartPage = false
        webView.loadHTMLString(Self.demoHTML, baseURL: DemoDirector.demoSite)
    }

    private static let demoHTML = #"""
<!doctype html><html lang="en"><head><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Atlas OS 4.2 — Downloads</title><style>
:root{color-scheme:dark}*{box-sizing:border-box}body{margin:0;font:16px -apple-system,system-ui;background:#0b1020;color:#e8ecf5}
.hero{padding:42px 22px 26px;background:radial-gradient(120% 90% at 20% 0%,#1f6f78 0%,#122042 55%,#0b1020 100%)}
.tag{display:inline-block;font-size:12px;letter-spacing:.08em;text-transform:uppercase;color:#7ee3dc;background:#7ee3dc1f;padding:5px 10px;border-radius:99px}
h1{font-size:34px;margin:14px 0 8px;letter-spacing:-.02em}p{color:#aab3c8;margin:0;line-height:1.45}
.list{padding:18px}.card{display:flex;align-items:center;gap:14px;padding:16px;border-radius:20px;background:#ffffff0d;border:1px solid #ffffff14;margin-bottom:12px}
.ic{width:46px;height:46px;border-radius:14px;display:grid;place-items:center;font-weight:700;font-size:13px}
.a{background:#2dd4bf26;color:#5eead4}.b{background:#818cf826;color:#a5b4fc}.c{background:#f59e0b26;color:#fcd34d}
.t{flex:1}.t b{display:block;font-size:15px}.t span{font-size:13px;color:#8d96ad}
.btn{background:#14b8a6;color:#03211e;font-weight:700;font-size:14px;padding:10px 14px;border-radius:12px;text-decoration:none}
</style></head><body><div class="hero"><span class="tag">Release 4.2</span><h1>Atlas OS</h1>
<p>Fast, open, and ready for your next project. Pick an image and start.</p></div>
<div class="list">
<div class="card"><div class="ic a">ISO</div><div class="t"><b>Atlas OS 4.2 — Full</b><span>arm64 · 7.0 GB</span></div><a class="btn" href="Atlas-OS-4.2-arm64-full.iso">Get</a></div>
<div class="card"><div class="ic b">ZIP</div><div class="t"><b>Developer Toolkit</b><span>All platforms · 1.4 GB</span></div><a class="btn" href="toolkit.zip">Get</a></div>
<div class="card"><div class="ic c">PDF</div><div class="t"><b>Installation Guide</b><span>48 pages · 12 MB</span></div><a class="btn" href="guide.pdf">Get</a></div>
<div class="card"><div class="ic a">MP4</div><div class="t"><b>What's new in 4.2</b><span>Video walkthrough · 1080p</span></div><a class="btn" href="whats-new.m3u8">Watch</a></div>
</div></body></html>
"""#
}
#endif
