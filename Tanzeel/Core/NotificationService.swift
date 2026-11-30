import Foundation
import UserNotifications

/// Local notifications when downloads finish while the app is in the background.
@MainActor
final class NotificationService {
    static let shared = NotificationService()
    private var didAsk = false

    private init() {}

    func requestAuthorizationIfNeeded() {
        guard AppSettings.notificationsEnabled, !didAsk else { return }
        didAsk = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyFinished(fileName: String) {
        post(title: "اكتمل التنزيل ✅", body: fileName, id: "file-\(UUID().uuidString)")
    }

    func notifyBatchFinished(completed: Int, failed: Int) {
        let body = failed > 0
            ? "اكتمل \(completed) — فشل \(failed). افتح التطبيق لإعادة المحاولة."
            : "تم تنزيل \(completed) ملفات وحفظها في مجلد تنزيل داخل تطبيق الملفات."
        post(title: "انتهت قائمة التنزيل", body: body, id: "batch-\(UUID().uuidString)")
    }

    private func post(title: String, body: String, id: String) {
        guard AppSettings.notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
