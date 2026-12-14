import Foundation

/// Sites whose terms don't allow saving their media (App Store Review Guideline 5.2.3).
/// Tanzeel never catches or downloads media from these hosts.
enum MediaPolicy {
    static let blockedDomains: [String] = [
        // Restored for the App Store build (1.3.2) — guideline 5.2.3.
        "youtube.com", "youtu.be", "youtube-nocookie.com", "googlevideo.com", "ytimg.com",
        "vimeo.com", "vimeocdn.com",
        "soundcloud.com", "sndcdn.com",
        "facebook.com", "fbcdn.net",
        "spotify.com", "scdn.co",
        "music.apple.com",
        "netflix.com", "nflxvideo.net",
        "primevideo.com", "disneyplus.com", "hulu.com",
        "tiktok.com", "tiktokcdn.com",
        "instagram.com", "cdninstagram.com",
    ]

    static func isBlocked(_ url: URL?) -> Bool {
        isBlocked(host: url?.host)
    }

    static func isBlocked(host: String?) -> Bool {
        guard var host = host?.lowercased(), !host.isEmpty else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        return blockedDomains.contains { domain in
            host == domain || host.hasSuffix("." + domain)
        }
    }

    static var blockedMessage: String {
        tr("هالمنصة ما بتسمح بحفظ محتواها، فـ Tanzeel ما بيلتقط وسائطها.",
           "This platform doesn't allow saving its content, so Tanzeel doesn't catch its media.")
    }
}
