import ActivityKit
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var manager

    @AppStorage(AppSettings.Keys.allowsCellular) private var allowsCellular = true
    @AppStorage(AppSettings.Keys.maxConnections) private var maxConnections = 8
    @AppStorage(AppSettings.Keys.liveActivity) private var liveActivity = true
    @AppStorage(AppSettings.Keys.continuedProcessing) private var continuedProcessing = true
    @AppStorage(AppSettings.Keys.notifications) private var notifications = true
    @AppStorage(AppSettings.Keys.autoCatch) private var autoCatch = true

    @AppStorage(L10n.storageKey, store: L10n.defaults) private var languageChoice = AppLanguage.system.rawValue
    @AppStorage(OnboardingView.completedKey) private var onboardingCompleted = true

    @State private var usedSpace: Int64 = 0
    @State private var activitiesAllowed = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $languageChoice) {
                        Text(tr("لغة الجهاز", "System")).tag(AppLanguage.system.rawValue)
                        Text("العربية").tag(AppLanguage.arabic.rawValue)
                        Text("English").tag(AppLanguage.english.rawValue)
                    } label: {
                        Label(tr("اللغة", "Language"), systemImage: "globe")
                    }
                    Button {
                        dismiss()
                        onboardingCompleted = false
                    } label: {
                        Label(tr("عرض شاشات الترحيب", "Show welcome tour"), systemImage: "sparkles")
                    }
                } header: {
                    Text(tr("عام", "General"))
                }

                Section {
                    Toggle(isOn: $allowsCellular) {
                        Label(tr("السماح ببيانات الجوال", "Allow cellular data"), systemImage: "antenna.radiowaves.left.and.right")
                    }
                    Stepper(value: $maxConnections, in: 1...16) {
                        Label {
                            HStack {
                                Text(tr("اتصالات لكل سيرفر", "Connections per server"))
                                Spacer()
                                Text("×\(maxConnections)")
                                    .font(.body.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.yellow)
                                    .contentTransition(.numericText(value: Double(maxConnections)))
                            }
                        } icon: {
                            Image(systemName: "bolt.horizontal.fill")
                        }
                    }
                    .animation(.smooth, value: maxConnections)
                } header: {
                    Text(tr("الشبكة والتسريع", "Network & acceleration"))
                } footer: {
                    Text(tr("إذا الخادم بيدعم، بيتقسّم الملف لأجزاء بتنتقل بعدة اتصالات بنفس الوقت وبعدين بتنجمع وبتتأكد. هالشي بيسرّع الخوادم اللي بتحدد سرعة كل اتصال، وبيشتغل بالخلفية كمان. التغيير بيتطبق بالمرة الجاية اللي بتفتح فيها التطبيق.", "When the server supports it, a file is split into parts that transfer over several connections at once, then joined and verified. This speeds up servers that cap each connection, and it keeps working in the background. Changes apply the next time the app opens."))
                }

                Section {
                    Toggle(isOn: $liveActivity) {
                        Label(tr("النشاط المباشر (Live Activity)", "Live Activity"), systemImage: "platter.filled.top.iphone")
                    }
                    .onChange(of: liveActivity) { _, enabled in
                        if !enabled { LiveActivityController.shared.endNow() }
                        else { manager.appDidBecomeActive() }
                    }

                    Toggle(isOn: $continuedProcessing) {
                        Label(tr("تحديث مباشر في الخلفية", "Live updates in background"), systemImage: "bolt.horizontal.circle")
                    }

                    Toggle(isOn: $notifications) {
                        Label(tr("إشعار عند اكتمال الملف", "Notify when a file finishes"), systemImage: "bell.badge")
                    }

                    if !activitiesAllowed {
                        Label(tr("الأنشطة المباشرة مغلقة من إعدادات النظام لهذا التطبيق.", "Live Activities are turned off for this app in system Settings."), systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(tr("الخلفية والإشعارات", "Background & notifications"))
                } footer: {
                    Text(tr("نقل الملف نفسه يستمر في الخلفية دائماً حتى ينتهي — حتى لو أغلق النظام التطبيق. خيار «تحديث مباشر في الخلفية» يستخدم ميزة iOS 26 لإبقاء التطبيق نشطاً حتى تتحدث نسبة التقدم والسرعة والوقت المتبقي في النشاط المباشر لحظة بلحظة.", "The transfer itself keeps running in the background until the file is complete — even if iOS closes the app. “Live updates in background” uses an iOS 26 feature to keep the app active so progress, speed and time left update live in the Live Activity."))
                }

                Section {
                    Toggle(isOn: $autoCatch) {
                        Label(tr("الالتقاط التلقائي لروابط الملفات", "Auto-catch file links"), systemImage: "wand.and.sparkles")
                    }
                    Button(role: .destructive) {
                        BrowserModel.shared.clearWebsiteData()
                    } label: {
                        Label(tr("مسح بيانات التصفح", "Clear browsing data"), systemImage: "trash")
                    }
                } header: {
                    Text(tr("المتصفح", "Browser"))
                } footer: {
                    Text(tr("لما يكون مفعّل، أي رابط ملف تضغطه في المتصفح ينضاف إلى ملفاتك فوراً، ومعه كوكيز الموقع حتى تعمل الروابط اللي بتحتاج تسجيل دخول.", "When on, any file link you tap in the browser goes straight to your files — along with the site's cookies, so links that need a sign-in still work."))
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(tr("إرسال الروابط من Safari", "Send links from Safari"), systemImage: "safari.fill")
                            .font(.subheadline.weight(.semibold))
                        Text(tr("فعّل إضافة Tanzeel: الإعدادات › التطبيقات › Safari › الإضافات › Tanzeel، وشغّلها واسمح لها بالمواقع. بعدها بيظهر زر «Tanzeel» جنب روابط الملفات بـ Safari.", "Turn on the Tanzeel extension: Settings › Apps › Safari › Extensions › Tanzeel, switch it on and allow websites. A “Tanzeel” button then appears next to file links in Safari."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(tr("إضافة Safari", "Safari extension"))
                }

                Section {
                    LabeledContent(tr("المساحة المستخدمة", "Storage used"), value: TanzeelFormat.bytes(usedSpace))
                    LabeledContent(tr("عدد الملفات", "Files"), value: "\(manager.items.filter { $0.state == .completed }.count)")
                    Button {
                        FilesAppOpener.openDownloadsFolder()
                    } label: {
                        Label(tr("فتح مجلد Tanzeel في تطبيق الملفات", "Open the Tanzeel folder in Files"), systemImage: "folder")
                    }
                } header: {
                    Text(tr("التخزين", "Storage"))
                } footer: {
                    Text(tr("الملفات محفوظة في: الملفات › على الـ iPhone › Tanzeel", "Files are saved in: Files › On My iPhone › Tanzeel"))
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("نصائح", "Tips"))
                            .font(.headline)
                        Text(tr("• يمكنك مشاركة رابط ملف من Safari أو Telegram إلى Tanzeel Files عبر قائمة المشاركة.", "• Share a file link from Safari or Telegram to Tanzeel Files using the share sheet."))
                        Text(tr("• لا تسحب التطبيق من قائمة التطبيقات المفتوحة أثناء نقل ملف؛ iOS يوقف النقل عند الإغلاق القسري، ويستكمل تلقائياً من حيث توقف عند فتحه مرة أخرى.", "• Don't swipe the app away from the app switcher during a transfer — iOS stops it on force-quit. It resumes automatically from where it stopped when you reopen the app."))
                        Text(tr("• رابط سريع للاختصارات: tanzeel://add?url=LINK", "• Shortcuts link: tanzeel://add?url=LINK"))
                            .textSelection(.enabled)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AmbientBackground())
            .navigationTitle(tr("الإعدادات", "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("تم", "Done")) { dismiss() }
                }
            }
            .task {
                usedSpace = DownloadStore.usedSpace()
                activitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
            }
        }
    }
}
