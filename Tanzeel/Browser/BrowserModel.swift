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
    /// The stream promoted to the front: the video actually playing, not a side playlist.
    var primaryStream: CaughtMedia? { foundStreams.first }
    /// A stream the user tapped "Download video" on — shows the quality sheet.
    var pendingStream: PendingStream?
    private(set) var history: [HistoryEntry] = []
    var toast: BrowserToast?

    let webView: WKWebView
    @ObservationIgnored private let coordinator: BrowserCoordinator
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var userAgent: String?
    @ObservationIgnored private(set) var lastCommittedURL: URL?
    #if TANZEEL_INTERNAL
    /// Rank of the YouTube catalog currently offered. A later, poorer response must not replace it.
    @ObservationIgnored private var youtubeOfferRank = 0
    /// Video the native player lookup was started for.
    @ObservationIgnored private var youtubeFetchID: String?
    @ObservationIgnored private var youtubeVideoID: String?
    #endif

    private static let historyKey = "browser.history"

    private init() {
        let coordinator = BrowserCoordinator()

        let contentController = WKUserContentController()
        // Document start so fetch/XHR are wrapped before the player asks for its manifest.
        contentController.addUserScript(WKUserScript(source: MediaSniffer.script,
                                                     injectionTime: .atDocumentStart,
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
        web.isInspectable = true
        web.backgroundColor = .systemBackground

        self.coordinator = coordinator
        self.webView = web
        self.history = Self.loadHistory()

        coordinator.model = self
        web.navigationDelegate = coordinator
        web.uiDelegate = coordinator
        observeWebView()
    }

    // MARK: - Navigation

    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = Self.url(fromInput: trimmed) {
            load(url)
        } else if var components = URLComponents(string: "https://www.google.com/search") {
            components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
            if let url = components.url { load(url) }
        }
    }

    func load(_ url: URL) {
        isShowingStartPage = false
        webView.load(URLRequest(url: url))
    }

    func goBack() {
        if isShowingStartPage, webView.url != nil {
            isShowingStartPage = false
        } else {
            webView.goBack()
        }
    }

    func goForward() { webView.goForward() }

    func reloadOrStop() {
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func goHome() {
        webView.stopLoading()
        isShowingStartPage = true
    }

    func clearWebsiteData() {
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                 modifiedSince: .distantPast,
                                                 completionHandler: {})
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
        showToast(tr("تم مسح بيانات التصفح", "Browsing data cleared"), message: tr("الكوكيز والسجل وذاكرة المواقع", "Cookies, history and site data"), isError: false)
    }

    static func url(fromInput text: String) -> URL? {
        guard !text.contains(" ") else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: text)
        }
        if text.contains("."), let url = URL(string: "https://" + text),
           let host = url.host, host.contains("."), !host.hasSuffix(".") {
            return url
        }
        return nil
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
                case .sizeMismatch:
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

    func showToast(_ title: String, message: String, isError: Bool) {
        toast = BrowserToast(title: title, message: message, isError: isError)
    }

    private func sessionHeaders(for url: URL, referer: URL?) async -> [String: String] {
        var headers: [String: String] = [:]

        if userAgent == nil {
            userAgent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String
        }
        if let userAgent { headers["User-Agent"] = userAgent }
        if let referer, LinkCatcher.isWebURL(referer) { headers["Referer"] = referer.absoluteString }

        let all = await allCookies()
        #if TANZEEL_INTERNAL
        // YouTube media hosts don't carry the page's session. Send both when this build may capture them.
        let cookies = Self.cookies(all, for: url, alsoMatching: MediaPolicy.isYouTubeHost(referer) ? referer : nil)
        if let referer, MediaPolicy.isYouTubeHost(referer), headers["Origin"] == nil,
           let origin = Self.origin(of: referer) {
            headers["Origin"] = origin
        }
        #else
        let cookies = all.filter { LinkCatcher.cookie($0, matches: url) }
        #endif
        if !cookies.isEmpty, let cookieHeader = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"] {
            headers["Cookie"] = cookieHeader
        }
        return headers
    }

    #if TANZEEL_INTERNAL
    private static func cookies(_ all: [HTTPCookie], for url: URL, alsoMatching extra: URL?) -> [HTTPCookie] {
        var cookies = all.filter { LinkCatcher.cookie($0, matches: url) }
        guard let extra else { return cookies }
        var names = Set(cookies.map(\.name))
        for cookie in all where LinkCatcher.cookie(cookie, matches: extra) && names.insert(cookie.name).inserted {
            cookies.append(cookie)
        }
        return cookies
    }

    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }
    #endif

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
        foundMedia = []
        foundStreams = []
        #if TANZEEL_INTERNAL
        youtubeOfferRank = 0
        youtubeFetchID = nil
        youtubeVideoID = nil
        #endif
        refreshState()
    }

    func didFinishNavigation() {
        refreshState()
        #if TANZEEL_INTERNAL
        if let url = webView.url { refreshYouTube(page: url) }
        #endif
        guard let url = webView.url, LinkCatcher.isWebURL(url) else { return }
        let entry = HistoryEntry(url: url, title: webView.title ?? url.host ?? url.absoluteString)
        history.removeAll { $0.url == url }
        history.insert(entry, at: 0)
        if history.count > 12 { history = Array(history.prefix(12)) }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }

    func didFailNavigation(_ error: Error) {
        refreshState()
        let nsError = error as NSError
        // Cancelled, or interrupted because we caught the file — not real errors.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204) { return }
        showToast(tr("تعذّر فتح الصفحة", "Couldn't open the page"), message: nsError.localizedDescription, isError: true)
    }

    func receiveMedia(_ body: Any) {
        guard let dict = body as? [String: Any] else { return }
        #if TANZEEL_INTERNAL
        if (dict["kind"] as? String) == "catalog-clear" {
            if let page = (dict["page"] as? String).flatMap(URL.init(string:)) {
                clearYouTubeCatalog(on: page)
            }
            return
        }
        if (dict["kind"] as? String) == "catalog" {
            receiveYouTubeCatalog(dict)
            return
        }
        #endif
        guard let string = dict["url"] as? String,
              let url = URL(string: string) else { return }
        if MediaPolicy.isBlocked(url) || MediaPolicy.isBlocked(lastCommittedURL) { return }
        if StreamInspector.kind(of: url) != nil || (dict["kind"] as? String) == "stream" {
            guard LinkCatcher.isWebURL(url) || Self.isStoredManifest(url) else { return }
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
        guard LinkCatcher.isDownloadable(url),
              !foundMedia.contains(where: { $0.url == url }),
              foundMedia.count < 150 else { return }
        let media = CaughtMedia(url: url,
                                kind: dict["kind"] as? String ?? "link",
                                label: dict["label"] as? String ?? "")
        foundMedia.append(media)
    }

    private static func isStoredManifest(_ url: URL) -> Bool {
        #if TANZEEL_INTERNAL
        return CapturedManifestStore.isManifest(url)
        #else
        return false
        #endif
    }

    #if TANZEEL_INTERNAL
    /// One offer for the video on screen. A master playlist wins. A synthesized manifest is
    /// kept only until a richer one arrives — the page's own player response is often just
    /// progressive 360p, and posting it again must not wipe an HLS master.
    private func receiveYouTubeCatalog(_ dict: [String: Any]) {
        guard InternalFeature.youtubeCaptureEnabled else { return }
        let page = (dict["page"] as? String).flatMap(URL.init(string:))
        guard let page, MediaPolicy.isYouTubeHost(page) else { return }
        guard let json = dict["json"] as? String, let offer = YouTubeCatalog.parse(json: json) else { return }
        noteYouTubeVideo(on: page)
        applyYouTubeOffer(offer, titleHint: dict["label"] as? String ?? "", page: page)
        refreshYouTube(page: page)
    }

    /// A new video drops the previous catalog so a 360p page response can show immediately,
    /// and a native lookup can still replace it with an HLS master.
    private func noteYouTubeVideo(on page: URL) {
        guard let id = YouTubePlayer.videoID(in: page) else { return }
        guard youtubeVideoID != id else { return }
        clearYouTubeCatalog(on: page)
    }

    /// Drops every captured stream for the previous video. The page title updates on its own;
    /// the manifest must not keep playing the video that was on screen before.
    private func clearYouTubeCatalog(on page: URL) {
        guard let id = YouTubePlayer.videoID(in: page) else { return }
        youtubeVideoID = id
        youtubeOfferRank = 0
        youtubeFetchID = nil
        foundStreams.removeAll { MediaPolicy.isYouTubeHost($0.url) || CapturedManifestStore.isManifest($0.url) }
    }

    private func refreshYouTube(page: URL) {
        guard InternalFeature.youtubeCaptureEnabled, MediaPolicy.isYouTubeHost(page) else { return }
        noteYouTubeVideo(on: page)
        guard let id = youtubeVideoID, youtubeFetchID != id else { return }
        if youtubeOfferRank >= 10_000 {
            youtubeFetchID = id
            return
        }
        youtubeFetchID = id
        let requested = id
        Task { [weak self] in
            guard let offer = await YouTubePlayer.bestOffer(videoID: requested) else { return }
            await MainActor.run {
                guard let self, self.youtubeVideoID == requested else { return }
                guard YouTubePlayer.videoID(in: self.webView.url ?? page) == requested else { return }
                self.applyYouTubeOffer(offer, titleHint: offer.title, page: page)
            }
        }
    }

    private func applyYouTubeOffer(_ offer: YouTubeOffer, titleHint: String, page: URL) {
        guard let pageID = YouTubePlayer.videoID(in: page) else { return }
        if let current = YouTubePlayer.videoID(in: webView.url ?? page), current != pageID { return }
        let slot = YouTubeSession.slot(for: pageID, replacing: youtubeVideoID.map { YouTubeSlot(videoID: $0, rank: youtubeOfferRank) })
        guard let accepted = YouTubeSession.accept(videoID: offer.videoID, pageID: pageID, rank: offer.rank, slot: slot) else { return }
        let url: URL
        switch offer.source {
        case .hls(let manifest), .dash(let manifest):
            url = manifest
        case .manifest(let xml):
            url = CapturedManifestStore.shared.save(xml)
        }
        guard LinkCatcher.isWebURL(url) || CapturedManifestStore.isManifest(url) else { return }
        youtubeVideoID = accepted.videoID
        youtubeOfferRank = accepted.rank
        foundStreams.removeAll { MediaPolicy.isYouTubeHost($0.url) || CapturedManifestStore.isManifest($0.url) }
        let title = offer.title.isEmpty ? titleHint : offer.title
        foundStreams.insert(CaughtMedia(url: url, kind: "stream", label: title), at: 0)
        DiagnosticsLog.add("YouTube catalog rank \(offer.rank)")
    }
    #endif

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

    private func refreshState() {
        progress = webView.estimatedProgress
        title = webView.title ?? ""
        currentURL = webView.url
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
        #if TANZEEL_INTERNAL
        // SPA navigations (history.pushState) change the URL without a new document load.
        if let url = webView.url { noteYouTubeVideo(on: url) }
        #endif
    }

    private static func loadHistory() -> [HistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let list = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return [] }
        return list
    }
}

// MARK: - WebKit delegates

@MainActor
final class BrowserCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    weak var model: BrowserModel?

    // Before loading: magnet links, other apps' links, <a download>, and file-looking links.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let model, let url = navigationAction.request.url else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""

        if scheme == "magnet" {
            model.showToast(tr("روابط التورنت (magnet) غير مدعومة", "Torrent (magnet) links aren't supported"),
                            message: tr("iOS لا يسمح بتطبيقات التورنت — استخدم رابطاً مباشراً للملف", "iOS doesn't allow torrent clients — use a direct file link"),
                            isError: true)
            return .cancel
        }

        let webSchemes: Set<String> = ["http", "https", "about", "blob", "data", "file", "javascript"]
        if !webSchemes.contains(scheme) {
            // A page opened in Tanzeel stays in Tanzeel. Sites jump to their own apps
            // (youtube://, vnd.youtube:, soundcloud://, intent:…) on their own or from an
            // "Open app" button — never follow those. Phone, mail, messages and the App Store
            // open only when the user taps such a link.
            let userTapped = navigationAction.navigationType == .linkActivated
            if userTapped && Self.systemSchemes.contains(scheme) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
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

    /// Links that belong to the system rather than to a site's app.
    private static let systemSchemes: Set<String> = [
        "tel", "telprompt", "mailto", "sms", "facetime", "facetime-audio", "maps",
        "itms-apps", "itms-appss", "itms-services", "app-settings"
    ]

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
        model?.didFailNavigation(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        model?.didFailNavigation(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // target="_blank" / window.open → open in the same view (so downloads are still caught).
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    // Long-press a link → "Download with Tanzeel".
    func webView(_ webView: WKWebView,
                 contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
        let link = elementInfo.linkURL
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
