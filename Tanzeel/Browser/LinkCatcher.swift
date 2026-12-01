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
        "epub", "mobi", "azw3", "cbz", "cbr", "srt", "ass", "torrent"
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
        "application/x-bittorrent", "application/epub+zip", "application/x-mobipocket-ebook"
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

    static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "3gp", "ts", "mpg", "mpeg",
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus", "wma", "m4b"
    ]

    static func isMediaFile(_ url: URL, mime: String = "") -> Bool {
        if mime.hasPrefix("video/") || mime.hasPrefix("audio/") { return true }
        return mediaExtensions.contains(url.pathExtension.lowercased())
    }

    /// Decides from the server response whether a navigation is actually a file.
    static func shouldCatch(response: URLResponse, canShowMIMEType: Bool, autoCatch: Bool, isMainFrame: Bool, pageURL: URL? = nil) -> Bool {
        let mime = response.mimeType?.lowercased() ?? ""
        if let url = response.url, StreamingHostBlocklist.isBlocked(url, page: pageURL), isMediaFile(url, mime: mime) {
            return false
        }
        if let url = response.url, StreamingHostBlocklist.isBlocked(url), mime.hasPrefix("video/") || mime.hasPrefix("audio/") || mediaExtensions.contains(url.pathExtension.lowercased()) || mime.isEmpty {
            // Don't intercept media (or extension-less CDN media) on blocked hosts — let the page play it.
            return false
        }

        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) else { return false }
            if let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
               disposition.contains("attachment") {
                if let url = response.url, StreamingHostBlocklist.isBlocked(url, page: pageURL), isMediaFile(url, mime: mime) {
                    return false
                }
                return true
            }
        }

        if mime.contains("mpegurl") || mime.contains("dash+xml") { return false }

        // WebKit can't display it — it's a download no matter what.
        if !canShowMIMEType {
            if let url = response.url, StreamingHostBlocklist.isBlocked(url, page: pageURL), isMediaFile(url, mime: mime) {
                return false
            }
            return true
        }

        guard autoCatch, isMainFrame else { return false }
        if mime.hasPrefix("video/") || mime.hasPrefix("audio/") { return true }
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

/// JavaScript injected into every page: finds video/audio sources and file links,
/// including media that starts playing later, and reports them to the app.
enum MediaSniffer {
    static let handlerName = "tanzeelMedia"

    static var script: String {
        let blocked = StreamingHostBlocklist.javaScriptArray
        return """
        (function () {
          if (window.__tanzeelSniffer) { return; }
          window.__tanzeelSniffer = true;
          var blocked = \(blocked);
          var fileRe = /\\.(mp4|m4v|mov|mkv|webm|avi|wmv|flv|3gp|mp3|m4a|aac|wav|flac|ogg|opus|zip|rar|7z|tar|gz|iso|dmg|apk|ipa|exe|msi|epub|pdf|srt|ass|torrent)(\\?|#|$)/i;
          var mediaRe = /\\.(mp4|m4v|mov|mkv|webm|avi|wmv|flv|3gp|ts|mpg|mpeg|mp3|m4a|aac|wav|flac|ogg|opus|wma|m4b)(\\?|#|$)/i;
          function hostOf(u) {
            try {
              var h = new URL(u, location.href).hostname.toLowerCase();
              if (h.indexOf('www.') === 0) h = h.slice(4);
              return h;
            } catch (e) { return ''; }
          }
          function isBlockedHost(h) {
            if (!h) return false;
            for (var i = 0; i < blocked.length; i++) {
              var b = blocked[i];
              if (h === b || h.slice(-(b.length + 1)) === '.' + b) return true;
            }
            return false;
          }
          function blockedMedia(u, kind) {
            if (!(isBlockedHost(hostOf(u)) || isBlockedHost(hostOf(location.href)))) return false;
            return kind === 'video' || kind === 'audio' || mediaRe.test(u);
          }
          var seen = {};
          function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return null; } }
          function push(u, kind, label) {
            u = abs(u);
            if (!u || !/^https?:/i.test(u) || seen[u]) { return; }
            if (blockedMedia(u, kind)) { seen[u] = true; return; }
            seen[u] = true;
            try {
              window.webkit.messageHandlers.tanzeelMedia.postMessage({
                url: u, kind: kind, label: String(label || '').trim().slice(0, 120), page: location.href
              });
            } catch (e) {}
          }
          function scan() {
            var media = document.querySelectorAll('video, audio');
            for (var i = 0; i < media.length; i++) {
              var m = media[i], k = m.tagName.toLowerCase();
              if (m.currentSrc) { push(m.currentSrc, k, document.title); }
              if (m.getAttribute('src')) { push(m.getAttribute('src'), k, document.title); }
              var sources = m.querySelectorAll('source[src]');
              for (var j = 0; j < sources.length; j++) { push(sources[j].getAttribute('src'), k, document.title); }
            }
            var links = document.querySelectorAll('a[href]');
            for (var n = 0; n < links.length; n++) {
              var a = links[n], h = a.getAttribute('href');
              if (a.hasAttribute('download') || fileRe.test(h)) {
                push(h, 'link', a.getAttribute('download') || a.textContent);
              }
            }
          }
          document.addEventListener('play', function (e) {
            var t = e.target;
            if (t && t.currentSrc) { push(t.currentSrc, t.tagName.toLowerCase(), document.title); }
          }, true);
          scan();
          var timer = null;
          new MutationObserver(function () {
            if (timer) { return; }
            timer = setTimeout(function () { timer = null; scan(); }, 900);
          }).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'href'] });
        })();
        """
    }
}
