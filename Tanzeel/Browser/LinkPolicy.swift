import UIKit

/// Links that are not web pages: which of them may leave the in-app browser, and which never do.
/// Everything that isn't listed here stays closed.
@MainActor
enum LinkPolicy {
    enum Verdict { case web, magnet, installer, system, blocked }

    private nonisolated static let webSchemes: Set<String> = ["http", "https", "about", "blob", "data", "file", "javascript"]

    /// Phone, mail, messages, maps and App Store pages. Opened only when the user taps such a link.
    private nonisolated static let systemSchemes: Set<String> = [
        "tel", "telprompt", "mailto", "sms", "facetime", "facetime-audio", "maps", "itms-apps", "itms-appss"
    ]

    nonisolated static func verdict(_ url: URL) -> Verdict {
        let scheme = url.scheme?.lowercased() ?? ""
        if webSchemes.contains(scheme) { return .web }
        if scheme == "magnet" { return .magnet }
        if isInstaller(url) { return .installer }
        return systemSchemes.contains(scheme) ? .system : .blocked
    }

    /// Of Apple's own `itms` links only App Store pages are let through. The others can make iOS install
    /// an app from outside the App Store, so Tanzeel never passes them on, however the page asks
    /// (guideline 2.5.2).
    nonisolated static func isInstaller(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme.hasPrefix("itms") && !systemSchemes.contains(scheme)
    }

    /// The only way a link from a web page reaches iOS.
    static func openInSystem(_ url: URL) {
        guard verdict(url) == .system else { return }
        #if DEBUG
        if LinkProbe.isRunning { LinkProbe.opened(url); return }
        #endif
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}
