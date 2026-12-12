import Foundation
import UserNotifications

/// Local notifications when downloads finish while the app is in the background.
@MainActor
final class NotificationService {
    static let shared = NotificationService()
    private var didAsk = false

    private init() {}

    func requestAuthorizationIfNeeded() {
        #if DEBUG
        if DemoDirector.isActive { return }
        #endif
        guard AppSettings.notificationsEnabled, !didAsk else { return }
        didAsk = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notifyFinished(fileName: String) {
        post(title: tr("تم حفظ الملف ✅", "File saved ✅"), body: fileName, id: "file-\(UUID().uuidString)")
    }

    /// A transfer's link expired while the app was away: finished parts are kept.
    func notifyNeedsRefresh(fileName: String, percent: Int) {
        post(title: tr("الرابط انتهى عند \(percent)٪", "Link expired at \(percent)%"),
             body: tr("«\(fileName)» محفوظ لحد هون — افتح Tanzeel وحدّث الرابط لتكمل.",
                      "“\(fileName)” is kept so far — open Tanzeel and refresh the link to continue."),
             id: "refresh-" + fileName)
    }

    /// iOS paused a merge in the background: everything is kept; opening the app finishes it.
    func notifyMergeWaiting(fileName: String) {
        post(title: tr("بقيت خطوة أخيرة", "One last step"),
             body: tr("افتح Tanzeel ليكمل دمج «\(fileName)» — كل الأجزاء محفوظة.",
                      "Open Tanzeel to finish merging “\(fileName)” — all parts are saved."),
             id: "merge-" + fileName)
    }

    func notifyBatchFinished(completed: Int, failed: Int) {
        let body = failed > 0
            ? tr("اكتمل \(completed) — فشل \(failed). افتح التطبيق لإعادة المحاولة.", "\(completed) done — \(failed) failed. Open the app to retry.")
            : tr("تم حفظ \(completed) ملفات في مجلد Tanzeel داخل تطبيق الملفات.", "\(completed) files saved to the Tanzeel folder in the Files app.")
        post(title: tr("اكتملت قائمة الملفات", "File list finished"), body: body, id: "batch-\(UUID().uuidString)")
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
