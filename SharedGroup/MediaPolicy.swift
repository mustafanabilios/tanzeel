import Foundation

/// Sites whose terms don't allow saving their media (App Store Review Guideline 5.2.3).
/// Tanzeel never catches or downloads media from these hosts.
enum MediaPolicy {
    static let blockedDomains: [String] = [
        "spotify.com", "scdn.co",
        "music.apple.com",
        "netflix.com", "nflxvideo.net",
        "primevideo.com", "disneyplus.com", "hulu.com",
        "tiktok.com", "tiktokcdn.com",
        "instagram.com", "cdninstagram.com",
    ]

    /// YouTube and its media hosts. Personal builds may capture them; App Store builds keep them blocked.
    static let youtubeDomains: [String] = [
        "youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "ytimg.com"
    ]

    static func isBlocked(_ url: URL?) -> Bool {
        isBlocked(host: url?.host)
    }

    static func isYouTubeHost(_ url: URL?) -> Bool {
        isYouTubeHost(host: url?.host)
    }

    static func isYouTubeHost(host: String?) -> Bool {
        listed(host, in: youtubeDomains)
    }

    static func isBlocked(host: String?) -> Bool {
        if isYouTubeHost(host: host) { return !InternalFeature.youtubeCaptureEnabled }
        return listed(host, in: blockedDomains)
    }

    private static func listed(_ host: String?, in domains: [String]) -> Bool {
        guard var host = host?.lowercased(), !host.isEmpty else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        return domains.contains { domain in
            host == domain || host.hasSuffix("." + domain)
        }
    }

    static var blockedMessage: String {
        tr("هالمنصة ما بتسمح بحفظ محتواها، فـ Tanzeel ما بيلتقط وسائطها.",
           "This platform doesn't allow saving its content, so Tanzeel doesn't catch its media.")
    }
}
