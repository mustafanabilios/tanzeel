import Foundation

/// Rules that decide which browser navigations are files to hand over to the downloader.
enum LinkCatcher {
    static let fileExtensions: Set<String> = [
        // video
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "3gp", "ts", "mpg", "mpeg",
        // audio
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "wma", "m4b",
        // archives & disk images
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "iso", "dmg", "img", "bin",
        // apps & installers
        "ipa", "apk", "xapk", "exe", "msi", "pkg", "deb", "rpm",
        // books & subtitles & misc
        "epub", "mobi", "azw3", "cbz", "cbr", "srt", "ass"
    ]

    /// Streaming playlists — not a single file, so they can't be downloaded directly.
    static let streamExtensions: Set<String> = ["m3u8", "m3u", "mpd", "f4m"]

    static let downloadMIMETypes: Set<String> = [
        "application/octet-stream", "binary/octet-stream", "application/force-download",
        "application/download", "application/x-download",
        "application/zip", "application/x-zip-compressed", "application/x-rar-compressed",
        "application/vnd.rar", "application/x-7z-compressed", "application/x-tar",
        "application/gzip", "application/x-gzip", "application/x-bzip2", "application/x-xz",
        "application/x-iso9660-image", "application/x-apple-diskimage",
        "application/vnd.android.package-archive", "application/x-msdownload",
        "application/epub+zip", "application/x-mobipocket-ebook"
    ]

    static func isWebURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        return (scheme == "http" || scheme == "https") && url.host != nil
    }

    static func isStream(_ url: URL) -> Bool {
        streamExtensions.contains(url.pathExtension.lowercased())
    }

    /// Can this URL be fetched as a single file by the background downloader?
    static func isDownloadable(_ url: URL) -> Bool {
        isWebURL(url) && !isStream(url)
    }

    static func looksLikeFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && fileExtensions.contains(ext)
    }

    /// Decides from the server response whether a navigation is actually a file.
    static func shouldCatch(response: URLResponse, canShowMIMEType: Bool, autoCatch: Bool, isMainFrame: Bool) -> Bool {
        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) else { return false }
            if let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
               disposition.contains("attachment") {
                return true
            }
        }

        let mime = response.mimeType?.lowercased() ?? ""
        if mime.contains("mpegurl") || mime.contains("dash+xml") { return false }

        // WebKit can't display it — it's a download no matter what.
        if !canShowMIMEType { return true }

        guard autoCatch, isMainFrame else { return false }
        // Playable audio/video in the browser is not treated as a file to save.
        // Reviewers (and Guideline 5.2.3) expect no in-page media grabbing.
        if mime.hasPrefix("video/") || mime.hasPrefix("audio/") { return false }
        if downloadMIMETypes.contains(mime) { return true }
        if let url = response.url, looksLikeFile(url), mime != "text/html" { return true }
        return false
    }

    /// Cookie matching for a URL (domain, path, secure, expiry).
    static func cookie(_ cookie: HTTPCookie, matches url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        guard host == domain || host.hasSuffix("." + domain) else { return false }
        if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }
        if let expiry = cookie.expiresDate, expiry < Date() { return false }
        let path = url.path.isEmpty ? "/" : url.path
        return path.hasPrefix(cookie.path)
    }
}
