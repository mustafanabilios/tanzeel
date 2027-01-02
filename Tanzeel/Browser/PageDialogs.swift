import UIKit
import WebKit

/// What a website asks the person: its own messages and questions, and a name and password. Without an answer from the
/// app WebKit says "no" by itself, so a page that asks "Are you sure?" looked as if its button did nothing.
@MainActor
enum PageDialogs {
    /// Answers exactly once, also when the box goes away without a tap: WebKit waits for it.
    private final class Reply<Value> {
        private var waiting: CheckedContinuation<Value, Never>?
        private let otherwise: Value
        init(_ waiting: CheckedContinuation<Value, Never>, otherwise: Value) {
            self.waiting = waiting
            self.otherwise = otherwise
        }
        func give(_ value: Value) {
            waiting?.resume(returning: value)
            waiting = nil
        }
        deinit { waiting?.resume(returning: otherwise) }
    }

    /// Boxes this page has shown. From the third on, the person can make it stop.
    private static var count = 0
    private static var isMuted = false
    static func newPage() {
        count = 0
        isMuted = false
    }

    #if DEBUG
    /// The box on the screen, for `BrowserProbe`: press a button, with the fields filled in.
    static var shown: (alert: UIAlertController, press: (Int, [String]) -> Void)?
    #endif

    // MARK: A page's own boxes

    static func tell(_ message: String, in web: WKWebView, host: String) async {
        _ = await ask(message, in: web, host: host, fields: [], buttons: [tr("تمام", "OK")])
    }

    static func confirm(_ message: String, in web: WKWebView, host: String) async -> Bool {
        await ask(message, in: web, host: host, fields: [], buttons: [tr("إلغاء", "Cancel"), tr("تمام", "OK")])?.button == 1
    }

    static func prompt(_ message: String, text: String?, in web: WKWebView, host: String) async -> String? {
        let answer = await ask(message, in: web, host: host, fields: [text ?? ""], buttons: [tr("إلغاء", "Cancel"), tr("تمام", "OK")])
        return answer?.button == 1 ? answer?.texts.first : nil
    }

    private static func ask(_ message: String, in web: WKWebView, host: String, fields: [String], buttons: [String]) async -> (button: Int, texts: [String])? {
        guard !isMuted else { return nil }
        count += 1
        return await show(title: tr("رسالة من \(host)", "Message from \(host)"), message: String(message.prefix(1_000)), in: web,
                          fields: fields.map { ($0, "", false) }, buttons: buttons,
                          extra: count >= 3 ? (tr("وقّف رسائل هالصفحة", "Stop messages from this page"), { isMuted = true }) : nil)
    }

    // MARK: Name and password

    static func signIn(host: String, isEncrypted: Bool, again: Bool, in web: WKWebView) async -> (name: String, password: String)? {
        var lines = [again ? tr("الاسم أو كلمة السر مش صح. جرّب كمان مرة.", "The name or password isn't right. Try again.")
                           : tr("الموقع بيطلب اسم مستخدم وكلمة سر.", "This site asks for a name and a password.")]
        if !isEncrypted { lines.append(tr("الاتصال مع هالموقع مش مشفّر.", "The connection to this site isn't encrypted.")) }
        let answer = await show(title: host, message: lines.joined(separator: "\n"), in: web,
                                fields: [("", tr("اسم المستخدم", "Name"), false), ("", tr("كلمة السر", "Password"), true)],
                                buttons: [tr("إلغاء", "Cancel"), tr("دخول", "Sign in")], extra: nil)
        guard let answer, answer.button == 1, answer.texts.count == 2 else { return nil }
        return (answer.texts[0], answer.texts[1])
    }

    // MARK: The box

    private static func show(title: String, message: String, in web: WKWebView, fields: [(text: String, hint: String, isSecret: Bool)],
                             buttons: [String], extra: (title: String, run: () -> Void)?) async -> (button: Int, texts: [String])? {
        // A page in a tab nobody looks at has nothing to say.
        guard var top = web.window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        guard !(top is UIAlertController) else { return nil }

        return await withCheckedContinuation { (waiting: CheckedContinuation<(button: Int, texts: [String])?, Never>) in
            let reply = Reply(waiting, otherwise: nil)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for field in fields {
                alert.addTextField {
                    $0.text = field.text
                    $0.placeholder = field.hint
                    $0.isSecureTextEntry = field.isSecret
                    $0.autocapitalizationType = .none
                    $0.autocorrectionType = .no
                    if field.isSecret { $0.textContentType = .password } else if !field.hint.isEmpty { $0.textContentType = .username }
                }
            }
            let texts = { [weak alert] in alert?.textFields?.map { $0.text ?? "" } ?? [] }
            for (index, name) in buttons.enumerated() {
                let style: UIAlertAction.Style = buttons.count > 1 && index == 0 ? .cancel : .default
                alert.addAction(UIAlertAction(title: name, style: style) { _ in reply.give((index, texts())) })
            }
            if let extra {
                alert.addAction(UIAlertAction(title: extra.title, style: .destructive) { _ in
                    extra.run()
                    reply.give(nil)
                })
            }
            if buttons.count > 1 { alert.preferredAction = alert.actions[1] }
            #if DEBUG
            shown = (alert, { [weak alert] button, filled in
                for (field, text) in zip(alert?.textFields ?? [], filled) { field.text = text }
                let words = texts()
                alert?.dismiss(animated: false)
                if button < buttons.count { reply.give((button, words)) } else { extra?.run(); reply.give(nil) }
                shown = nil
            })
            #endif
            top.present(alert, animated: true)
        }
    }
}
