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
                    Text(tr("التطبيق بيقسم الملف لقطع وبينزّلها بعدة اتصالات بنفس الوقت، متل IDM. هالشي بيسرّع السيرفرات اللي بتحدد سرعة كل اتصال لحاله، وبيشتغل بالخلفية كمان. التغيير بيتطبق بالمرة الجاية اللي بتفتح فيها التطبيق.", "Files are split into pieces and downloaded over several connections at once, like IDM. This speeds up servers that cap each connection, and it keeps working in the background. Changes apply the next time the app opens."))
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
                        Label(tr("إشعار عند اكتمال التنزيل", "Notify when a download finishes"), systemImage: "bell.badge")
                    }

                    if !activitiesAllowed {
                        Label(tr("الأنشطة المباشرة مغلقة من إعدادات النظام لهذا التطبيق.", "Live Activities are turned off for this app in system Settings."), systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(tr("الخلفية والإشعارات", "Background & notifications"))
                } footer: {
                    Text(tr("التحميل نفسه يستمر في الخلفية دائماً حتى ينتهي الملف — حتى لو أغلق النظام التطبيق. خيار «تحديث مباشر في الخلفية» يستخدم ميزة iOS 26 لإبقاء التطبيق نشطاً حتى تتحدث نسبة التقدم والسرعة والوقت المتبقي في النشاط المباشر لحظة بلحظة.", "Downloads always keep running in the background until the file is complete — even if iOS closes the app. “Live updates in background” uses an iOS 26 feature to keep the app active so progress, speed and time left update live in the Live Activity."))
                }

                Section {
                    Toggle(isOn: $autoCatch) {
                        Label(tr("الالتقاط التلقائي للروابط", "Auto-catch download links"), systemImage: "wand.and.sparkles")
                    }
                    Button(role: .destructive) {
                        BrowserModel.shared.clearWebsiteData()
                    } label: {
                        Label(tr("مسح بيانات التصفح", "Clear browsing data"), systemImage: "trash")
                    }
                } header: {
                    Text(tr("المتصفح", "Browser"))
                } footer: {
                    Text(tr("لما يكون مفعّل، أي فيديو أو ملف بتفتحه أو بتضغط زر تحميله في المتصفح بينضاف للتنزيلات فوراً، ومعه الكوكيز تبعت الموقع عشان الروابط اللي بتحتاج تسجيل دخول تشتغل.", "When on, any video or file you open or tap “download” on in the browser goes straight to your downloads — along with the site's cookies, so links that need a sign-in still work."))
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(tr("التقاط التحميلات من Safari", "Catch downloads from Safari"), systemImage: "safari.fill")
                            .font(.subheadline.weight(.semibold))
                        Text(tr("فعّل إضافة تنزيل: الإعدادات › التطبيقات › Safari › الإضافات › Tanzeel، وشغّلها واسمح لها بكل المواقع. بعدها بيظهر زر «⬇ تنزيل» فوق الفيديوهات وروابط الملفات بـ Safari.", "Turn on the Tanzeel extension: Settings › Apps › Safari › Extensions › Tanzeel, switch it on and allow All Websites. A “⬇ Tanzeel” button then appears on videos and file links in Safari."))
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
                        Label(tr("فتح مجلد تنزيل في تطبيق الملفات", "Open the Tanzeel folder in Files"), systemImage: "folder")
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
                        Text(tr("• يمكنك مشاركة أي رابط من Safari أو Telegram إلى «تنزيل» عبر قائمة المشاركة.", "• Share any link from Safari or Telegram to Tanzeel using the share sheet."))
                        Text(tr("• لا تسحب التطبيق من قائمة التطبيقات المفتوحة أثناء التحميل؛ iOS يوقف التنزيلات عند الإغلاق القسري، وتستكمل تلقائياً من حيث توقفت عند فتحه مرة أخرى.", "• Don't swipe the app away from the app switcher while downloading — iOS stops downloads on force-quit. They resume automatically from where they stopped when you reopen it."))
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
