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
///
/// Installed at document start. File-extension playlists are not the only shape a
/// player uses — many manifests are extension-less — so fetch/XHR are wrapped and
/// matched on the URL and the response type as well as `.m3u8` / `.mpd`.
enum MediaSniffer {
    static let handlerName = "tanzeelMedia"

    static var script: String { core + youtubeAddon }

    private static let core = #"""
    (function () {
      if (window.__tanzeelSniffer) { return; }
      window.__tanzeelSniffer = true;
      var fileRe = /\.(mp4|m4v|mov|mkv|webm|avi|wmv|flv|3gp|mp3|m4a|aac|wav|flac|ogg|opus|zip|rar|7z|tar|gz|iso|dmg|apk|ipa|exe|msi|epub|pdf|srt|ass|torrent)(\?|#|$)/i;
      // Extension-less masters: YouTube's manifest host, and CDNs that hide the suffix.
      var manifestRe = /\.(m3u8|m3u|mpd)(\?|#|$)|\/api\/manifest\/hls|\/api\/manifest\/dash|\/hls_playlist|\/hls_variant|format=m3u8|format=mpd|mpegurl|dash\+xml/i;
      var seen = {};
      function abs(u) { try { return new URL(u, location.href).href; } catch (e) { return null; } }
      function isMasterURL(u) {
        return /\/hls_variant|\/api\/manifest\/dash|\.mpd(\?|#|$)|dash\+xml/i.test(u || '');
      }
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
        if (manifestRe.test(u)) { kind = 'stream'; }
        seen[u] = main ? 'main' : true;
        try {
          window.webkit.messageHandlers.tanzeelMedia.postMessage({
            url: u, kind: kind, label: String(label || '').trim().slice(0, 120), page: location.href, main: !!main
          });
        } catch (e) {}
      }
      function noteResponse(url, ct) {
        var type = ct || '';
        var typedDash = /dash\+xml|application\/mpd/i.test(type);
        var typedHLS = /mpegurl/i.test(type);
        if (!url || !(manifestRe.test(url) || typedDash || typedHLS)) { return; }
        push(url, 'stream', document.title, isMasterURL(url) || typedDash);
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
      // Prefer a master playlist over the single-quality playlist requested after it.
      function latestManifest() {
        try {
          var entries = performance.getEntriesByType('resource'), best = null, master = null;
          for (var i = 0; i < entries.length; i++) {
            var name = entries[i].name;
            if (!manifestRe.test(name)) { continue; }
            best = name;
            if (isMasterURL(name)) { master = name; }
          }
          return master || best;
        } catch (e) { return null; }
      }
      document.addEventListener('play', function (e) {
        var t = e.target;
        if (!t) { return; }
        var big = (t.videoWidth || t.clientWidth || 0) >= 320 && !(t.loop && t.muted);
        if (t.currentSrc && /^https?:/i.test(t.currentSrc)) {
          push(t.currentSrc, manifestRe.test(t.currentSrc) ? 'stream' : t.tagName.toLowerCase(), document.title, big);
        }
        if (big) {
          setTimeout(function () {
            var m = latestManifest();
            if (m) { push(m, 'stream', document.title, true); }
          }, 1200);
        }
        if (window.__tzOnPlay) { try { window.__tzOnPlay(); } catch (e) {} }
      }, true);
      // Players (hls.js, video.js…) fetch the playlist with XHR: watch network entries too.
      function scanStreams() {
        try {
          var entries = performance.getEntriesByType('resource');
          for (var i = 0; i < entries.length; i++) {
            var name = entries[i].name;
            if (manifestRe.test(name)) { push(name, 'stream', document.title, isMasterURL(name)); }
          }
        } catch (e) {}
      }
      function observeFetch(reqUrl, res) {
        var url = reqUrl || '';
        try { if (res && res.url) { url = res.url; } } catch (e) {}
        var ct = '';
        try { ct = (res.headers && res.headers.get && res.headers.get('content-type')) || ''; } catch (e) {}
        noteResponse(url, ct);
        if (window.__tzNoteResponse) { try { window.__tzNoteResponse(url, ct, res); } catch (e) {} }
      }
      function hookFetch() {
        if (window.__tzFetch || !window.fetch) { return; }
        window.__tzFetch = true;
        var orig = window.fetch;
        window.fetch = function (input, init) {
          var reqUrl = '';
          try { reqUrl = (typeof input === 'string') ? input : ((input && input.url) || ''); } catch (e) {}
          if (window.__tzNoteRequest) { try { window.__tzNoteRequest(reqUrl); } catch (e) {} }
          return orig.apply(this, arguments).then(function (res) {
            try { observeFetch(reqUrl, res); } catch (e) {}
            return res;
          });
        };
      }
      function hookXHR() {
        if (window.__tzXHRHook || !window.XMLHttpRequest) { return; }
        window.__tzXHRHook = true;
        var open = XMLHttpRequest.prototype.open;
        var send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          try { this.__tzURL = (typeof url === 'string') ? url : String(url || ''); } catch (e) {}
          return open.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          var xhr = this;
          xhr.addEventListener('load', function () {
            try {
              var url = xhr.responseURL || xhr.__tzURL || '';
              var ct = '';
              try { ct = xhr.getResponseHeader('content-type') || ''; } catch (e) {}
              noteResponse(url, ct);
              if (window.__tzNoteXHR) { window.__tzNoteXHR(xhr); }
            } catch (e) {}
          });
          return send.apply(this, arguments);
        };
      }
      function boot() {
        scan();
        scanStreams();
        var root = document.documentElement;
        if (!root || root.__tzObserved) { return; }
        root.__tzObserved = true;
        var timer = null;
        new MutationObserver(function () {
          if (timer) { return; }
          timer = setTimeout(function () { timer = null; scan(); }, 900);
        }).observe(root, { childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'href'] });
      }
      hookFetch();
      hookXHR();
      setInterval(scanStreams, 2000);
      scanStreams();
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', boot);
      } else {
        boot();
      }
    })();
    """#

    #if TANZEEL_INTERNAL
    /// Reads the player response YouTube fetches when a video starts, and asks clients that
    /// still return an HLS master or direct H.264 URLs when the mobile web player only has
    /// SABR plus a progressive 360p file. A poorer catalog never replaces a richer one.
    /// Compiled out of App Store builds.
    private static let youtubeAddon = #"""
    (function () {
      if (window.__tzYouTube) { return; }
      window.__tzYouTube = true;
      function host() {
        var h = (location.hostname || '').toLowerCase();
        if (h.indexOf('www.') === 0) { h = h.slice(4); }
        return h;
      }
      function onYouTube() {
        var h = host();
        return h === 'youtu.be' || h === 'youtube.com' || h === 'youtube-nocookie.com' ||
          h.slice(-12) === '.youtube.com' || h.slice(-21) === '.youtube-nocookie.com';
      }
      function videoId() {
        try {
          var u = new URL(location.href);
          var v = u.searchParams.get('v');
          if (v) { return v; }
          var parts = u.pathname.split('/').filter(Boolean);
          if ((parts[0] === 'shorts' || parts[0] === 'embed' || parts[0] === 'live' || parts[0] === 'v') && parts[1]) { return parts[1]; }
          if (host() === 'youtu.be' && parts[0]) { return parts[0]; }
        } catch (e) {}
        return null;
      }
      function directVideo(format) {
        if (!format || !format.url) { return false; }
        if (format.url.indexOf('sabr=1') !== -1 || format.url.indexOf('ump=1') !== -1) { return false; }
        var mime = String(format.mimeType || '').toLowerCase();
        if (mime.indexOf('video/mp4') !== 0) { return false; }
        if (mime.indexOf('av01') !== -1 || mime.indexOf('vp9') !== -1 || mime.indexOf('vp09') !== -1) { return false; }
        return true;
      }
      // HLS masters outrank everything. Otherwise count distinct playable H.264 heights.
      // SABR URLs and cipher-only formats score nothing, so a lone progressive 360p cannot
      // replace a later full ladder.
      function score(sd) {
        if (!sd) { return 0; }
        if (sd.hlsManifestUrl) { return 10000; }
        if (sd.dashManifestUrl) { return 9000; }
        var seen = {};
        var n = 0;
        function walk(list) {
          if (!list) { return; }
          for (var i = 0; i < list.length; i++) {
            if (!directVideo(list[i])) { continue; }
            var key = String(list[i].height || list[i].qualityLabel || list[i].itag);
            if (seen[key]) { continue; }
            seen[key] = 1;
            n++;
          }
        }
        walk(sd.adaptiveFormats);
        walk(sd.formats);
        return n;
      }
      function fill(sd) {
        var map = window.__tzPlayback || {};
        function apply(list) {
          if (!list) { return; }
          for (var i = 0; i < list.length; i++) {
            var itag = list[i] && list[i].itag;
            if (itag != null && !list[i].url && map[String(itag)]) { list[i].url = map[String(itag)]; }
          }
        }
        apply(sd.formats);
        apply(sd.adaptiveFormats);
      }
      function responseId(data) {
        var details = data && data.videoDetails;
        return details && details.videoId ? String(details.videoId) : '';
      }
      function remember(data, sd) {
        var details = (data && data.videoDetails) || {};
        window.__tzLastPlayer = { streamingData: sd, videoDetails: { title: details.title || '', lengthSeconds: details.lengthSeconds || '', videoId: responseId(data) || videoId() || '' } };
      }
      function postCatalog(data) {
        if (!onYouTube() || !data || !data.streamingData) { return; }
        var id = videoId();
        var rid = responseId(data);
        // A response with no video id, or for a different video, must not be saved under this page.
        if (!rid || (id && rid !== id)) { return; }
        if (id && window.__tzFor && window.__tzFor !== id) { return; }
        var sd;
        try { sd = JSON.parse(JSON.stringify(data.streamingData)); } catch (e) { return; }
        fill(sd);
        var s = score(sd);
        if (s <= 0) {
          if (!window.__tzLastPlayer) { remember(data, sd); }
          return;
        }
        if (s < (window.__tzCatalogScore || 0)) { return; }
        window.__tzCatalogScore = s;
        remember(data, sd);
        var key = String(s) + '|' + String(sd.hlsManifestUrl || '') + '|' + String(sd.dashManifestUrl || '');
        if (window.__tzCatalogKey === key) { return; }
        window.__tzCatalogKey = key;
        var details = data.videoDetails || {};
        try {
          window.webkit.messageHandlers.tanzeelMedia.postMessage({
            kind: 'catalog',
            page: location.href,
            label: String(details.title || document.title || '').slice(0, 180),
            json: JSON.stringify(window.__tzLastPlayer)
          });
        } catch (e) {}
      }
      function notePlayback(url) {
        if (!url || !onYouTube()) { return; }
        try {
          var u = new URL(url, location.href);
          if (u.hostname.toLowerCase().indexOf('googlevideo.com') === -1) { return; }
          if (u.pathname.indexOf('videoplayback') === -1) { return; }
          if (u.searchParams.get('sabr') === '1' || u.searchParams.get('ump') === '1') { return; }
          var itag = u.searchParams.get('itag');
          if (!itag) { return; }
          window.__tzPlayback = window.__tzPlayback || {};
          if (window.__tzPlayback[itag] === u.href) { return; }
          window.__tzPlayback[itag] = u.href;
          if (window.__tzLastPlayer) { postCatalog(window.__tzLastPlayer); }
        } catch (e) {}
      }
      window.__tzNoteRequest = function (url) { notePlayback(url); };
      window.__tzNoteResponse = function (url, ct, res) {
        notePlayback(url);
        if (!/\/youtubei\/v1\/player/i.test(url || '')) { return; }
        try { res.clone().json().then(function (j) { postCatalog(j); }).catch(function () {}); } catch (e) {}
      };
      window.__tzNoteXHR = function (xhr) {
        var url = '';
        try { url = xhr.responseURL || xhr.__tzURL || ''; } catch (e) {}
        notePlayback(url);
        if (!/\/youtubei\/v1\/player/i.test(url)) { return; }
        try {
          var t = xhr.responseText;
          if (t && t.charAt(0) === '{') { postCatalog(JSON.parse(t)); }
        } catch (e) {}
      };
      function cfg(name) {
        try {
          if (window.ytcfg && window.ytcfg.get) { return window.ytcfg.get(name); }
          if (window.ytcfg && window.ytcfg.data_) { return window.ytcfg.data_[name]; }
        } catch (e) {}
        return null;
      }
      function requestClient(id, client) {
        var key = cfg('INNERTUBE_API_KEY');
        if (!key || !id) { return Promise.resolve(null); }
        var ctx = cfg('INNERTUBE_CONTEXT') || {};
        var base = ctx.client || {};
        var bodyClient = { clientName: client.clientName, clientVersion: client.clientVersion, hl: base.hl || 'en', gl: base.gl || 'US' };
        if (client.userAgent) { bodyClient.userAgent = client.userAgent; }
        if (client.deviceModel) {
          bodyClient.deviceMake = client.deviceMake;
          bodyClient.deviceModel = client.deviceModel;
          bodyClient.osName = client.osName;
          bodyClient.osVersion = client.osVersion;
        }
        if (client.androidSdkVersion) { bodyClient.androidSdkVersion = client.androidSdkVersion; }
        // No web visitor and no cookies: those make YouTube answer as MWEB (SABR + itag 18).
        return fetch('https://www.youtube.com/youtubei/v1/player?prettyPrint=false&key=' + encodeURIComponent(key), {
          method: 'POST', credentials: 'omit', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ context: { client: bodyClient }, videoId: id, contentCheckOk: true, racyCheckOk: true })
        }).then(function (r) { return r.json(); }).catch(function () { return null; });
      }
      function richEnough() {
        return (window.__tzCatalogScore || 0) >= 10000;
      }
      function resetFor(id) {
        window.__tzFor = id || '';
        window.__tzAsked = null;
        window.__tzCatalogKey = null;
        window.__tzCatalogScore = 0;
        window.__tzLastPlayer = null;
        window.__tzPlayback = {};
        try {
          window.webkit.messageHandlers.tanzeelMedia.postMessage({ kind: 'catalog-clear', page: location.href });
        } catch (e) {}
      }
      function watchId() {
        var id = videoId() || '';
        if (id === (window.__tzFor || '')) { return; }
        resetFor(id);
      }
      function hookHistory() {
        if (window.__tzHistory) { return; }
        window.__tzHistory = true;
        function wrap(name) {
          var original = history[name];
          if (!original) { return; }
          history[name] = function () {
            var result = original.apply(this, arguments);
            setTimeout(watchId, 0);
            return result;
          };
        }
        wrap('pushState');
        wrap('replaceState');
        window.addEventListener('popstate', function () { setTimeout(watchId, 0); });
      }
      function harvest() {
        if (!onYouTube()) { return; }
        watchId();
        try { if (window.ytInitialPlayerResponse) { postCatalog(window.ytInitialPlayerResponse); } } catch (e) {}
        try {
          var raw = window.ytplayer && window.ytplayer.config && window.ytplayer.config.args && window.ytplayer.config.args.raw_player_response;
          if (raw) { postCatalog(raw); }
        } catch (e) {}
        var id = videoId();
        if (!id || window.__tzAsked === id || richEnough()) { return; }
        window.__tzAsked = id;
        // TVHTML5_SIMPLY_EMBEDDED_PLAYER 2.0 now returns "no longer supported". These clients
        // still answer a player request; IOS / TV often include an HLS master.
        var clients = [
          { clientName: 'IOS', clientVersion: '21.26.4', deviceMake: 'Apple', deviceModel: 'iPhone16,2', osName: 'iPhone', osVersion: '18.3.2.22D82', userAgent: 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)' },
          { clientName: 'TVHTML5', clientVersion: '7.20260707.07.00', userAgent: 'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)' },
          { clientName: 'IOS_PRODUCER', clientVersion: '0.147.945', deviceMake: 'Apple', deviceModel: 'iPhone16,2', osName: 'iPhone', osVersion: '18.3.2.22D82', userAgent: 'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)' },
          { clientName: 'ANDROID_VR', clientVersion: '1.60.19', deviceMake: 'Oculus', deviceModel: 'Quest 3', osName: 'Android', osVersion: '12L', androidSdkVersion: 32, userAgent: 'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip' }
        ];
        function next(i) {
          if (i >= clients.length || richEnough()) { return; }
          requestClient(id, clients[i]).then(function (j) {
            if (j) { postCatalog(j); }
            if (!richEnough()) { next(i + 1); }
          });
        }
        next(0);
      }
      window.__tzOnPlay = function () { harvest(); };
      hookHistory();
      document.addEventListener('yt-navigate-finish', function () {
        watchId();
        setTimeout(harvest, 400);
      });
      setInterval(function () {
        if (!onYouTube()) { return; }
        watchId();
        try {
          var initial = window.ytInitialPlayerResponse;
          if (initial && (!responseId(initial) || responseId(initial) === videoId())) { postCatalog(initial); }
        } catch (e) {}
      }, 2000);
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', function () { setTimeout(harvest, 700); });
      } else {
        setTimeout(harvest, 700);
      }
    })();
    """#
    #else
    private static let youtubeAddon = ""
    #endif
}
