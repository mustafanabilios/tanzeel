import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if TANZEEL_INTERNAL

/// Asks YouTube's player API as a client that still publishes an HLS master or direct
/// H.264 + AAC URLs. The mobile web player on `m.youtube.com` usually does not: its
/// `formats` entry is progressive 360p (itag 18) and `adaptiveFormats` are SABR or
/// cipher-only, which is why the quality sheet showed a single `local` 360p row.
///
/// Runs without the webview's cookies. A datacenter request is often told to sign in;
/// the same call from the phone is what reaches a real catalog. App Store builds compile
/// this out, and `MediaPolicy` keeps blocking YouTube unless `TANZEEL_INTERNAL` is set.
enum YouTubePlayer {
    /// The id in a watch, shorts, embed, or youtu.be URL.
    static func videoID(in url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            return validated(url.pathComponents.dropFirst().first)
        }
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           let value = items.first(where: { $0.name == "v" })?.value {
            return validated(value)
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if let index = parts.firstIndex(where: { ["shorts", "embed", "live", "v"].contains($0) }),
           index + 1 < parts.count {
            return validated(parts[index + 1])
        }
        return nil
    }

    /// Best catalog these clients will give. Stops once an HLS master arrives.
    static func bestOffer(videoID: String) async -> YouTubeOffer? {
        var best: YouTubeOffer?
        for client in clients {
            if let offer = await fetch(videoID: videoID, client: client), offer.rank > (best?.rank ?? 0) {
                best = offer
            }
            if (best?.rank ?? 0) >= 10_000 { break }
        }
        return best
    }

    // MARK: - Clients

    private struct Client {
        var name: String
        var version: String
        var userAgent: String
        var clientNameID: Int
        var apiKey: String
        var fields: [String: Any]
    }

    /// Public Innertube keys shipped in YouTube's own apps. Not account secrets.
    private static let iosKey = "AIzaSyB-63vPrdThhKuerbB2N_l7Kwwcxj6yUAc"
    private static let androidKey = "AIzaSyA8eiZmM1FaDVjRy-df2KTyQ_vz_yYM39w"
    private static let webKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"

    /// `TVHTML5_SIMPLY_EMBEDDED_PLAYER` 2.0 now answers that the device is no longer supported.
    /// Versions above ANDROID_VR 1.65 tend to return SABR only. Order prefers an HLS master.
    private static let clients: [Client] = [
        Client(name: "IOS", version: "21.26.4",
               userAgent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
               clientNameID: 5, apiKey: iosKey,
               fields: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]),
        Client(name: "TVHTML5", version: "7.20260707.07.00",
               userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)",
               clientNameID: 7, apiKey: webKey, fields: [:]),
        Client(name: "IOS_PRODUCER", version: "0.147.945",
               userAgent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
               clientNameID: 92, apiKey: iosKey,
               fields: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]),
        Client(name: "ANDROID_VR", version: "1.60.19",
               userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
               clientNameID: 28, apiKey: androidKey,
               fields: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32, "osName": "Android", "osVersion": "12L"])
    ]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return URLSession(configuration: config)
    }()

    private static func fetch(videoID: String, client: Client) async -> YouTubeOffer? {
        var bodyClient: [String: Any] = [
            "clientName": client.name,
            "clientVersion": client.version,
            "userAgent": client.userAgent,
            "hl": "en",
            "gl": "US"
        ]
        for (key, value) in client.fields { bodyClient[key] = value }
        let payload: [String: Any] = [
            "context": ["client": bodyClient],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false&key=\(client.apiKey)") else {
            return nil
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(String(client.clientNameID), forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            guard let text = String(data: data, encoding: .utf8), text.first == "{" else { return nil }
            return YouTubeCatalog.parse(json: text)
        } catch {
            return nil
        }
    }

    private static func validated(_ raw: String?) -> String? {
        guard let raw, raw.count == 11 else { return nil }
        let ok = raw.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return ok ? raw : nil
    }
}

#endif
