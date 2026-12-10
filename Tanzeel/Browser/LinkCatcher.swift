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

    static let script = #"""
    (function () {
      if (window.__tanzeelSniffer) { return; }
      window.__tanzeelSniffer = true;
      var fileRe = /\.(mp4|m4v|mov|mkv|webm|avi|wmv|flv|3gp|mp3|m4a|aac|wav|flac|ogg|opus|zip|rar|7z|tar|gz|iso|dmg|apk|ipa|exe|msi|epub|pdf|srt|ass|torrent)(\?|#|$)/i;
      var streamRe = /\.(m3u8|mpd)(\?|#|$)/i;
      var seen = {};
      function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return null; } }
      function push(u, kind, label, main) {
        u = abs(u);
        if (!u || !/^https?:/i.test(u)) { return; }
        if (seen[u]) {
          // Already sent: only re-send to promote it to "the video on screen".
          if (main && seen[u] !== 'main') {
            seen[u] = 'main';
            try { window.webkit.messageHandlers.tanzeelMedia.postMessage({ url: u, kind: 'stream', label: String(label || '').trim().slice(0, 120), page: location.href, main: true }); } catch (e) {}
          }
          return;
        }
        if (streamRe.test(u)) { kind = 'stream'; }
        seen[u] = main ? 'main' : true;
        try {
          window.webkit.messageHandlers.tanzeelMedia.postMessage({
            url: u, kind: kind, label: String(label || '').trim().slice(0, 120), page: location.href, main: !!main
          });
        } catch (e) {}
      }
      function scan() {
        var media = document.querySelectorAll('video, audio');
        for (var i = 0; i < media.length; i++) {
          var m = media[i], k = m.tagName.toLowerCase();
          // Skip short looping previews / ad teasers.
          if (m.loop && m.muted && isFinite(m.duration) && m.duration > 0 && m.duration < 8) { continue; }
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
      // The manifest requested most recently before a real video starts playing is the main one.
      function latestManifest() {
        try {
          var entries = performance.getEntriesByType('resource'), best = null;
          for (var i = 0; i < entries.length; i++) {
            if (streamRe.test(entries[i].name)) { best = entries[i].name; }
          }
          return best;
        } catch (e) { return null; }
      }
      document.addEventListener('play', function (e) {
        var t = e.target;
        if (!t) { return; }
        var big = (t.videoWidth || t.clientWidth || 0) >= 320 && !(t.loop && t.muted);
        if (t.currentSrc && /^https?:/i.test(t.currentSrc)) {
          push(t.currentSrc, streamRe.test(t.currentSrc) ? 'stream' : t.tagName.toLowerCase(), document.title, big);
        }
        if (big) {
          setTimeout(function () {
            var m = latestManifest();
            if (m) { push(m, 'stream', document.title, true); }
          }, 1200);
        }
      }, true);
      // Players (hls.js, video.js…) fetch the playlist with XHR: watch network entries too.
      function scanStreams() {
        try {
          var entries = performance.getEntriesByType('resource');
          for (var i = 0; i < entries.length; i++) {
            if (streamRe.test(entries[i].name)) { push(entries[i].name, 'stream', document.title); }
          }
        } catch (e) {}
      }
      setInterval(scanStreams, 2000);
      scan();
      scanStreams();
      var timer = null;
      new MutationObserver(function () {
        if (timer) { return; }
        timer = setTimeout(function () { timer = null; scan(); }, 900);
      }).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'href'] });
    })();
    """#
}
