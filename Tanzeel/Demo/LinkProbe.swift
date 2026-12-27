#if DEBUG
import Foundation
import WebKit

/// Debug builds only: `-LinkProbe <address of tools/links/server.py>` opens test pages in the
/// in-app browser and writes to `links.log` what the browser did with each kind of link.
@MainActor
enum LinkProbe {
    static var isRunning: Bool { UserDefaults.standard.string(forKey: "LinkProbe") != nil }
    private static var handedOver: [String] = []
    static func opened(_ url: URL) { handedOver.append(url.absoluteString) }

    static func runIfAsked() async {
        guard let base = UserDefaults.standard.string(forKey: "LinkProbe").flatMap(URL.init(string:)) else { return }
        let log = DownloadPaths.support.appendingPathComponent("links.log")
        var lines: [String] = []
        func write(_ line: String) {
            lines.append(line)
            try? lines.joined(separator: "\n").appending("\n").write(to: log, atomically: true, encoding: .utf8)
        }
        write("STARTED")
        let browser = BrowserModel.shared
        // name of the element on the page → tapped by script, which WebKit reports as a tapped link
        for name in ["mail", "store", "install", "upper", "blank", "redirect", "window", "location", "frame", "address"] {
            handedOver = []
            browser.toast = nil
            browser.load(base)
            var ready = false
            for _ in 0..<60 where !ready {
                try? await Task.sleep(for: .milliseconds(500))
                ready = (try? await browser.webView.evaluateJavaScript("document.title + document.readyState") as? String) == "linkscomplete"
            }
            guard ready else { write("\(name) PAGE-NOT-READY"); continue }
            if name == "address" {
                browser.load(URL(string: "itms-services://?action=download-manifest&url=https://example.com/a.plist")!)
            } else {
                _ = try? await browser.webView.evaluateJavaScript("go('\(name)'); 1")
            }
            try? await Task.sleep(for: .seconds(4))
            write("\(name) opened=\(handedOver.count) message=\(browser.toast == nil ? 0 : 1)")
        }
        write("FINISHED")
    }
}
#endif
