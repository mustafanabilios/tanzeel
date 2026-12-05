import Foundation
import SafariServices

/// Receives `browser.runtime.sendNativeMessage` calls from the Tanzeel Safari extension
/// and queues the caught links in the shared keychain inbox for the app to pick up.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]

        let response: [String: Any]
        switch message["action"] as? String {
        case "enqueue":
            let entries = Self.entries(from: message["items"])
            SharedInbox.enqueue(entries: entries)
            response = ["ok": !entries.isEmpty, "count": entries.count]
        case "ping":
            response = ["ok": true]
        default:
            response = ["ok": false, "error": "unknown action"]
        }

        let reply = NSExtensionItem()
        reply.userInfo = [SFExtensionMessageKey: response]
        context.completeRequest(returningItems: [reply], completionHandler: nil)
    }

    private static func entries(from value: Any?) -> [InboxEntry] {
        guard let items = value as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var result: [InboxEntry] = []
        for item in items {
            guard let raw = (item["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  seen.insert(raw).inserted else { continue }

            var headers: [String: String] = [:]
            if let referer = nonEmpty(item["referer"]) { headers["Referer"] = referer }
            if let cookie = nonEmpty(item["cookie"]) { headers["Cookie"] = cookie }
            if let agent = nonEmpty(item["userAgent"]) { headers["User-Agent"] = agent }

            let kind = nonEmpty(item["kind"]) == "stream" ? "stream" : "file"
            result.append(InboxEntry(url: raw,
                                     headers: headers.isEmpty ? nil : headers,
                                     kind: kind,
                                     title: nonEmpty(item["title"])))
        }
        return result
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}
