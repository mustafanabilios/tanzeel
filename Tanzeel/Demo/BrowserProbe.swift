#if DEBUG
import SwiftUI
import WebKit

/// Debug builds only: `-BrowserProbe <address of tools/browser/server.py>` uses the in-app browser the way a person does
/// and writes to `browser.log` what came out.
@MainActor
enum BrowserProbe {
    static var isRunning: Bool { UserDefaults.standard.string(forKey: "BrowserProbe") != nil }
    private static var lines: [String] = []

    private static func write(_ line: String) {
        lines.append(line)
        try? lines.joined(separator: "\n").appending("\n")
            .write(to: DownloadPaths.support.appendingPathComponent("browser.log"), atomically: true, encoding: .utf8)
    }
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        write((ok ? "OK " : "FAILED ") + name + (detail.isEmpty ? "" : " | " + detail))
    }
    private static func until(_ seconds: Double, _ test: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if test() { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return test()
    }
    private static func js(_ code: String) async -> Any? { try? await BrowserModel.shared.webView.evaluateJavaScript(code) }
    private static func title(_ wanted: String, _ seconds: Double = 40) async -> Bool {
        await until(seconds) { BrowserModel.shared.webView.title == wanted && !BrowserModel.shared.webView.isLoading }
    }

    static func runIfAsked() async {
        guard let base = UserDefaults.standard.string(forKey: "BrowserProbe").flatMap(URL.init(string:)) else { return }
        write("STARTED")
        addresses()
        suggestions()
        store()
        AppRouter.shared.tab = .browser
        try? await Task.sleep(for: .seconds(2))
        let browser = BrowserModel.shared
        browser.clearWebsiteData()
        for site in browser.sites { browser.removeSite(site.url) }

        browser.load(base.appendingPathComponent("first"))
        check("a page opens", await title("page /first", 90))
        await boxes()
        await windows(base)
        await signIn(base)
        await problems(base)
        await rest(base)
        write("FINISHED")
    }

    // MARK: Without a page

    private static func addresses() {
        func go(_ text: String) -> String { AddressInput.url(text).map { $0.url.absoluteString + ($0.isGuess ? " guess" : "") } ?? "search" }
        let want = ["example.com": "https://example.com guess", "example.com/a b": "search", "cats": "search", "iOS 26": "search", "2.5": "search",
                    "192.168.1.5": "http://192.168.1.5", "192.168.1.5:8080/files": "http://192.168.1.5:8080/files", "nas.local:5000": "http://nas.local:5000",
                    "nas:5000": "http://nas:5000", "https://a.com/x": "https://a.com/x", "a.com:443": "https://a.com:443 guess", "what:ever": "search",
                    ".com": "search", "file.": "search", " example.com ": "https://example.com guess"]
        let wrong = want.filter { go($0.key) != $0.value }.map { "\($0.key) → \(go($0.key))" }
        check("address: what is an address and what is a search", wrong.isEmpty, wrong.joined(separator: ", "))
    }

    private static func suggestions() {
        func entry(_ url: String, _ title: String) -> HistoryEntry { HistoryEntry(url: URL(string: url)!, title: title) }
        let sites = [entry("https://files.example.com/", "My files")]
        let history = [entry("https://news.org/files", "News"), entry("https://www.filehouse.net/", "House"), entry("https://a.org/", "Big Files here"),
                       entry("https://files.example.com/", "again"), entry("https://z.org/", "ملفات مهمّة")]
        let found = AddressSuggestions.find("Fil", sites: sites, history: history).map { $0.url.host ?? "" }
        check("suggestions: own sites, then hosts, then titles, once each", found == ["files.example.com", "www.filehouse.net", "a.org", "news.org"], found.joined(separator: " "))
        check("suggestions: Arabic", AddressSuggestions.find("مهمة", sites: [], history: history).count == 1)
        check("suggestions: nothing typed shows the own sites", AddressSuggestions.find("", sites: sites, history: history) == sites)
    }

    private static func store() {
        var item = DownloadItem(id: UUID(), url: URL(string: "https://a.com/x.zip")!, fileName: "x.zip", hasCustomName: false, state: .paused)
        item.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let coder = JSONEncoder()
        coder.dateEncodingStrategy = .iso8601
        let one = String(decoding: (try? coder.encode(item)) ?? Data(), as: UTF8.self)
        let mixed = DownloadStore.read(Data("[\(one),{\"state\":\"from another version\"},\(one)]".utf8))
        check("list: a broken row costs only itself", mixed?.items == [item, item] && mixed?.lost == 1)
        check("list: half a file is no list", DownloadStore.read(Data("[\(one),{\"st".utf8)) == nil)
        // On disk: the newest one broken, the one from the last start takes its place.
        let before = DownloadManager.shared.items
        DownloadStore.save([item])
        let whole = DownloadStore.load()
        DownloadStore.save([item]) // (the writer is done with the spare copy when this returns)
        try? Data("[{\"half".utf8).write(to: DownloadPaths.stateFile)
        let rescued = DownloadStore.load()
        let aside = DownloadPaths.support.appendingPathComponent("downloads.damaged.json")
        check("list: the copy of the last start is used", whole == [item] && rescued == [item] && FileManager.default.fileExists(atPath: aside.path))
        try? FileManager.default.removeItem(at: aside)
        DownloadStore.save([])
        check("list: an empty list stays empty", DownloadStore.load().isEmpty)
        DownloadStore.save(before)
    }

    // MARK: What pages ask

    private static func boxes() async {
        _ = await js("setTimeout(() => { window.r = confirm('Start the file?') }, 50); 1")
        var up = await until(15) { PageDialogs.shown != nil }
        check("confirm: the question shows, with the site's name", up && PageDialogs.shown?.alert.message == "Start the file?"
              && PageDialogs.shown?.alert.title?.contains("127.0.0.1") == true, PageDialogs.shown?.alert.title ?? "nothing")
        PageDialogs.shown?.press(1, [])
        try? await Task.sleep(for: .seconds(1.5))
        let yes = await js("window.r") as? Bool
        check("confirm: yes means yes", yes == true)

        _ = await js("setTimeout(() => { window.p = prompt('Name?', 'a') }, 50); 1")
        up = await until(15) { PageDialogs.shown != nil }
        PageDialogs.shown?.press(1, ["مرحبا"])
        try? await Task.sleep(for: .seconds(1.5))
        let text = await js("window.p") as? String
        check("prompt: the text arrives", up && text == "مرحبا", text ?? "nothing")

        _ = await js("setTimeout(() => { alert('1'); window.after = 1 }, 50); 1")
        up = await until(15) { PageDialogs.shown != nil }
        let canStop = PageDialogs.shown?.alert.actions.count == 2
        PageDialogs.shown?.press(1, []) // the third box offers to stop them
        try? await Task.sleep(for: .seconds(1.5))
        _ = await js("setTimeout(() => { window.q = confirm('again?') }, 50); 1")
        try? await Task.sleep(for: .seconds(3))
        let after = await js("window.after") as? Int, again = await js("window.q") as? Bool
        check("alert: a page can be told to stop", up && canStop && PageDialogs.shown == nil && after == 1 && again == false)
    }

    private static func windows(_ base: URL) async {
        let browser = BrowserModel.shared
        let other = "http://localhost:\(base.port ?? 80)/ad"
        browser.toast = nil
        _ = await js("window.open('\(other)'); 1")
        let asked = await until(15) { browser.toast?.action != nil }
        check("windows: another site has to ask, and the page stays", asked && browser.webView.title == "page /first", browser.toast?.message ?? "nothing")
        browser.toast?.action?.run()
        check("windows: and opens when told to", await title("page /ad"))
        browser.toast = nil
        _ = await js("window.open('/same'); 1")
        check("windows: the site's own page opens", await title("page /same") && browser.toast == nil)
        check("windows: which hosts belong together", BrowserCoordinator.sameSite("files.example.com", "www.example.com")
              && BrowserCoordinator.sameSite("a.example.co.uk", "example.co.uk") && !BrowserCoordinator.sameSite("one.co.uk", "two.co.uk")
              && !BrowserCoordinator.sameSite("example.com", "ads.net"))
    }

    private static func signIn(_ base: URL) async {
        let browser = BrowserModel.shared, manager = DownloadManager.shared
        browser.load(base.appendingPathComponent("secret/"))
        var up = await until(40) { PageDialogs.shown != nil }
        check("sign in: asks, and says that it isn't encrypted", up && PageDialogs.shown?.alert.textFields?.count == 2
              && PageDialogs.shown?.alert.message?.contains("\n") == true, PageDialogs.shown?.alert.message ?? "nothing")
        PageDialogs.shown?.press(1, ["mona", "wrong"])
        up = await until(20) { PageDialogs.shown != nil }
        check("sign in: a wrong password asks again", up, PageDialogs.shown?.alert.message ?? "nothing")
        PageDialogs.shown?.press(1, ["mona", "s3cret:x"])
        check("sign in: the page opens", await title("secret"))

        for item in manager.items { manager.remove(item.id, deleteFile: true) }
        browser.catchLink(base.appendingPathComponent("secret/file.bin"))
        let done = await until(120) { manager.items.first?.state == .completed || manager.items.first?.state == .failed }
        let file = manager.items.first?.localURL.flatMap { try? Data(contentsOf: $0) }
        check("sign in: and the password leaves with the transfer", manager.items.first?.requestHeaders == nil)
        check("sign in: a file behind it arrives complete", done && file?.count == 3_145_728, "\(file?.count ?? 0) bytes, \(manager.items.first?.errorMessage ?? "no message")")
        // Another port is another server: it must not get the password.
        let elsewhere = await headers(URL(string: "http://127.0.0.1:1/x")!), here = await headers(base.appendingPathComponent("secret/x"))
        check("sign in: nobody else gets the password", here && !elsewhere)
        for item in manager.items { manager.remove(item.id, deleteFile: true) }
    }
    private static func headers(_ url: URL) async -> Bool { await BrowserModel.shared.probeHeaders(for: url)["Authorization"] != nil }

    private static func problems(_ base: URL) async {
        let browser = BrowserModel.shared
        browser.submit("files.localhost:\(base.port ?? 80)/guess")
        let opened = await title("page /guess")
        check("address: a server without https opens too", opened && browser.webView.url?.scheme == "http", browser.webView.url?.absoluteString ?? "-")
        browser.load(URL(string: "http://127.0.0.1:9/")!)
        let shown = await until(40) { browser.problem != nil }
        try? await Task.sleep(for: .seconds(1))
        let at = PadProbe.frames["page-problem"] ?? .zero
        check("problem: a page that doesn't open says so", shown && at.width > 200, "\(browser.problem?.title ?? "nothing") \(Int(at.width))x\(Int(at.height))")
        browser.goBack()
        check("problem: back to the page before", browser.problem == nil && !browser.isShowingStartPage && browser.webView.title == "page /guess")
        browser.submit("no-such-site.invalid")
        let missing = await until(40) { browser.problem != nil }
        check("problem: a site that doesn't exist can be searched for", missing && browser.problem?.search == "no-such-site.invalid", browser.problem?.title ?? "nothing")
        browser.load(base.appendingPathComponent("first"))
        _ = await title("page /first")
        for _ in 1...2 {
            browser.pageEmptied()
            _ = await until(20) { !browser.webView.isLoading }
        }
        let twice = browser.problem == nil
        browser.pageEmptied()
        check("problem: a page that keeps stopping isn't opened for ever", twice && browser.problem != nil)
        browser.load(base.appendingPathComponent("first"))
        _ = await title("page /first")
    }

    private static func rest(_ base: URL) async {
        let browser = BrowserModel.shared
        browser.toggleSite()
        check("own sites: added", browser.isSaved && browser.sites.first?.title == "page /first")
        browser.toast?.action?.run()
        check("own sites: undone", !browser.isSaved && browser.sites.isEmpty)
        browser.toggleSite()

        browser.load(base.appendingPathComponent("many"))
        _ = await title("many")
        check("page files: all of them, together", await until(15) { browser.foundMedia.count == 120 }, "\(browser.foundMedia.count)")

        browser.setDesktop(true)
        browser.load(base.appendingPathComponent("ua"))
        let desktop = await until(40) { browser.webView.title?.hasPrefix("ua ") == true && !browser.webView.isLoading }
        let computer = browser.webView.title ?? ""
        browser.setDesktop(false)
        let back = await until(40) { browser.webView.title?.contains("Mobile") == true && !browser.webView.isLoading }
        check("desktop sites: on and off", desktop && computer.contains("Macintosh") && !computer.contains("Mobile") && back, computer)

        browser.findInPage()
        check("find on page: opens", await until(15) { browser.webView.findInteraction?.isFindNavigatorVisible == true })
        browser.webView.findInteraction?.dismissFindNavigator()
        try? await Task.sleep(for: .seconds(1))

        NotificationCenter.default.post(name: .tanzeelDemoFocusAddress, object: "pag")
        let shown = await until(15) { PadProbe.frames["address-panel"] != nil }
        try? await Task.sleep(for: .seconds(2))
        let at = PadProbe.frames["address-panel"] ?? .zero
        check("typing: the suggestions are on the screen", shown && at.minX >= 0 && at.maxX <= PadProbe.window.width + 0.5 && at.minY >= 0 && at.height > 90,
              "x\(Int(at.minX)) y\(Int(at.minY)) \(Int(at.width))x\(Int(at.height)) of \(Int(PadProbe.window.width))x\(Int(PadProbe.window.height))")
        NotificationCenter.default.post(name: .tanzeelDemoFocusAddress, object: nil)
        check("typing: and gone again", await until(10) { PadProbe.frames["address-panel"] == nil })
        browser.goHome()
        for site in browser.sites { browser.removeSite(site.url) }
    }
}
#endif
