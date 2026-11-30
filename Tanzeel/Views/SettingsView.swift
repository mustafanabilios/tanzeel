import ActivityKit
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var manager

    @AppStorage(AppSettings.Keys.allowsCellular) private var allowsCellular = true
    @AppStorage(AppSettings.Keys.maxConnections) private var maxConnections = 4
    @AppStorage(AppSettings.Keys.liveActivity) private var liveActivity = true
    @AppStorage(AppSettings.Keys.continuedProcessing) private var continuedProcessing = true
    @AppStorage(AppSettings.Keys.notifications) private var notifications = true
    @AppStorage(AppSettings.Keys.autoCatch) private var autoCatch = true

    @State private var usedSpace: Int64 = 0
    @State private var activitiesAllowed = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $allowsCellular) {
                        Label("السماح ببيانات الجوال", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    Stepper(value: $maxConnections, in: 1...8) {
                        Label("تنزيلات متزامنة لكل موقع: \(maxConnections)", systemImage: "arrow.down.to.line.compact")
                    }
                } header: {
                    Text("الشبكة")
                } footer: {
                    Text("عدد التنزيلات المتزامنة يُطبَّق عند فتح التطبيق في المرة القادمة.")
                }

                Section {
                    Toggle(isOn: $liveActivity) {
                        Label("النشاط المباشر (Live Activity)", systemImage: "platter.filled.top.iphone")
                    }
                    .onChange(of: liveActivity) { _, enabled in
                        if !enabled { LiveActivityController.shared.endNow() }
                        else { manager.appDidBecomeActive() }
                    }

                    Toggle(isOn: $continuedProcessing) {
                        Label("تحديث مباشر في الخلفية", systemImage: "bolt.horizontal.circle")
                    }

                    Toggle(isOn: $notifications) {
                        Label("إشعار عند اكتمال التنزيل", systemImage: "bell.badge")
                    }

                    if !activitiesAllowed {
                        Label("الأنشطة المباشرة مغلقة من إعدادات النظام لهذا التطبيق.", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("الخلفية والإشعارات")
                } footer: {
                    Text("التحميل نفسه يستمر في الخلفية دائماً حتى ينتهي الملف — حتى لو أغلق النظام التطبيق. خيار «تحديث مباشر في الخلفية» يستخدم ميزة iOS 26 لإبقاء التطبيق نشطاً حتى تتحدث نسبة التقدم والسرعة والوقت المتبقي في النشاط المباشر لحظة بلحظة.")
                }

                Section {
                    Toggle(isOn: $autoCatch) {
                        Label("الالتقاط التلقائي للروابط", systemImage: "wand.and.sparkles")
                    }
                    Button(role: .destructive) {
                        BrowserModel.shared.clearWebsiteData()
                    } label: {
                        Label("مسح بيانات التصفح", systemImage: "trash")
                    }
                } header: {
                    Text("المتصفح")
                } footer: {
                    Text("لما يكون مفعّل، أي فيديو أو ملف بتفتحه أو بتضغط زر تحميله في المتصفح بينضاف للتنزيلات فوراً، ومعه الكوكيز تبعت الموقع عشان الروابط اللي بتحتاج تسجيل دخول تشتغل.")
                }

                Section {
                    LabeledContent("المساحة المستخدمة", value: TanzeelFormat.bytes(usedSpace))
                    LabeledContent("عدد الملفات", value: "\(manager.items.filter { $0.state == .completed }.count)")
                    Button {
                        FilesAppOpener.openDownloadsFolder()
                    } label: {
                        Label("فتح مجلد تنزيل في تطبيق الملفات", systemImage: "folder")
                    }
                } header: {
                    Text("التخزين")
                } footer: {
                    Text("الملفات محفوظة في: الملفات › على الـ iPhone › Tanzeel")
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("نصائح")
                            .font(.headline)
                        Text("• يمكنك مشاركة أي رابط من Safari أو Telegram إلى «تنزيل» عبر قائمة المشاركة.")
                        Text("• لا تسحب التطبيق من قائمة التطبيقات المفتوحة أثناء التحميل؛ iOS يوقف التنزيلات عند الإغلاق القسري، وتستكمل تلقائياً من حيث توقفت عند فتحه مرة أخرى.")
                        Text("• رابط سريع للاختصارات: tanzeel://add?url=LINK")
                            .textSelection(.enabled)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AmbientBackground())
            .navigationTitle("الإعدادات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
            .task {
                usedSpace = DownloadStore.usedSpace()
                activitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
            }
        }
    }
}
