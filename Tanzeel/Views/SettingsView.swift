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

    @AppStorage(AppSettings.Keys.autoSort) private var autoSort = false
    @State private var paywall: PaywallReason?
    private var pro: ProStore { ProStore.shared }
    private var connectionCap: Int { pro.isPro ? ProAccess.proConnections : ProAccess.freeConnections }

    @State private var usedSpace: Int64 = 0
    @State private var diagnosticsURL: URL?
    @State private var activitiesAllowed = true
    @State private var redeemingCode = false
    @AppStorage(AppSettings.turboKey) private var turbo = false
    @State private var showLimit = false

    var body: some View {
        NavigationStack {
            Form {
                proSection

                Section {
                    BarqSettingsRow {
                        BarqHost.shared.openOnceDismissed()
                        dismiss()
                    }
                }

                MerulaSettingsSection(openLibrary: {
                    MerulaHost.shared.openOnceDismissed()
                    dismiss()
                }, onUpgrade: { paywall = .merula })

                Section {
                    Picker(selection: $languageChoice) {
                        Text(tr("لغة الجهاز", "System")).tag(AppLanguage.system.rawValue)
                        ForEach(AppLanguage.allCases.filter { $0 != .system }) { language in
                            Text(language.nativeName).tag(language.rawValue)
                        }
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
                    Stepper(value: Binding(get: { min(maxConnections, connectionCap) }, set: { maxConnections = $0 }),
                            in: 1...connectionCap) {
                        Label {
                            HStack {
                                Text(tr("اتصالات لكل سيرفر", "Connections per server"))
                                Spacer()
                                if !pro.isPro { ProBadge().onTapGesture { paywall = .speed } }
                                Text("×\(min(maxConnections, connectionCap))")
                                    .font(.body.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.yellow)
                                    .contentTransition(.numericText(value: Double(min(maxConnections, connectionCap))))
                            }
                        } icon: {
                            Image(systemName: "bolt.horizontal.fill")
                        }
                    }
                    .animation(.smooth, value: maxConnections)
                    Toggle(isOn: Binding(get: { turbo && pro.isPro }, set: { on in
                        if pro.isPro {
                            if on { SpeedLimiter.shared.set(0) }
                            turbo = on
                        } else { paywall = .speed }
                    })) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text("Turbo")
                                    if !pro.isPro { ProBadge() }
                                }
                                Text(tr("بياخد كل سرعة بيقدر عليها طول ما التطبيق مفتوح. التصفح وباقي التطبيقات ممكن يبطؤوا كثير، والشاشة بتضل مضوية.",
                                        "Takes all the speed it can while the app is open. Browsing and other apps can get very slow, and the screen stays on."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "flame.fill").foregroundStyle(.orange)
                        }
                    }
                    Button { showLimit = true } label: {
                        LabeledContent {
                            Text(SpeedLimiter.shared.isOn ? TanzeelFormat.speed(Double(SpeedLimiter.shared.limit)) : tr("بدون حد", "No limit"))
                                .monospacedDigit()
                        } label: {
                            Label(tr("حد السرعة", "Speed limit"), systemImage: "gauge.with.dots.needle.33percent")
                        }
                    }
                    .tint(.primary)
                    .sheet(isPresented: $showLimit) { SpeedLimitSheet() }
                    FilesAtOnceControl(paywall: $paywall)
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
                    Toggle(isOn: Binding(get: { autoSort && pro.isPro }, set: { on in
                        if pro.isPro { autoSort = on } else if on { paywall = .autoSort }
                    })) {
                        HStack(spacing: 6) {
                            Label(tr("ترتيب الملفات تلقائياً حسب النوع", "Sort files by type automatically"), systemImage: "folder.fill.badge.gearshape")
                            if !pro.isPro { ProBadge() }
                        }
                    }
                    LabeledContent(tr("المساحة المستخدمة", "Storage used"), value: TanzeelFormat.bytes(usedSpace))
                    LabeledContent(tr("عدد الملفات", "Files"), value: "\(TransferBoard.shared.entries.filter { $0.state == .completed }.count)")
                    Button {
                        FilesAppOpener.openDownloadsFolder()
                    } label: {
                        Label(tr("فتح مجلد Tanzeel في تطبيق الملفات", "Open the Tanzeel folder in Files"), systemImage: "folder")
                    }
                } header: {
                    Text(tr("التخزين", "Storage"))
                } footer: {
                    Text(Device.isPad
                         ? tr("الملفات محفوظة في: الملفات › على الـ iPad › Tanzeel", "Files are saved in: Files › On My iPad › Tanzeel")
                         : tr("الملفات محفوظة في: الملفات › على الـ iPhone › Tanzeel", "Files are saved in: Files › On My iPhone › Tanzeel"))
                }

                Section {
                    Link(destination: ReviewPrompter.writeReviewURL) {
                        Label(tr("قيّم Tanzeel في المتجر", "Rate Tanzeel on the App Store"), systemImage: "star.bubble")
                    }
                } footer: {
                    Text(tr("تقييمك بيساعد Tanzeel يظهر لناس عندهم نفس المشكلة. شكراً إلك 💙",
                            "Your rating helps Tanzeel reach people with the same problem. Thank you 💙"))
                }

                Section {
                    if let diagnosticsURL {
                        ShareLink(item: diagnosticsURL) {
                            Label(tr("مشاركة سجل التشخيص", "Share diagnostics log"), systemImage: "stethoscope")
                        }
                    }
                } footer: {
                    Text(tr("سجل تقني لما جرى أثناء النقل والدمج، بدون روابط أو محتوى ملفات. شاركه مع المطوّر عند حدوث مشكلة.",
                            "A technical record of what transfers and merges did — no links or file contents. Share it with the developer when something goes wrong."))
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
                Section {
                    Link(destination: AppSite.support) { Label(tr("المساعدة والتواصل", "Help and contact"), systemImage: "questionmark.circle") }
                    Link(destination: AppSite.privacy) { Label(tr("الخصوصية", "Privacy"), systemImage: "hand.raised") }
                    NavigationLink(tr("تراخيص البرمجيات", "Software licenses")) { LicensesView() }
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
            .fullScreenCover(item: $paywall) { reason in
                PaywallView(reason: reason) { paywall = nil }
            }
            .task {
                diagnosticsURL = DiagnosticsLog.exportCopy()
                usedSpace = DownloadStore.usedSpace()
                activitiesAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
            }
        }
    }

    @ViewBuilder
    private var proSection: some View {
        Section {
            if pro.isPro {
                Label(tr("Tanzeel Pro مفعّل ✓", "Tanzeel Pro is active ✓"), systemImage: "bolt.fill")
                    .foregroundStyle(.yellow)
                    .font(.headline)
                if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                    Link(destination: url) {
                        Label(tr("إدارة الاشتراك", "Manage subscription"), systemImage: "creditcard")
                    }
                }
            } else {
                Button {
                    paywall = .settings
                } label: {
                    HStack {
                        Label(tr("احصل على Tanzeel Pro", "Get Tanzeel Pro"), systemImage: "bolt.fill")
                            .font(.headline)
                            .foregroundStyle(.yellow)
                        Spacer()
                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                    }
                }
                Button(tr("استعادة المشتريات", "Restore purchases")) {
                    Task { await pro.restore() }
                }
            }
            Button {
                redeemingCode = true
            } label: {
                Label(tr("استخدام رمز عرض", "Redeem offer code"), systemImage: "ticket")
            }
            .offerCodeRedemption(isPresented: $redeemingCode) { _ in
                Task { await pro.refreshEntitlements() }
            }

        } header: {
            Text("Tanzeel Pro")
        }
    }
}

/// The terms of the library that opens RAR archives.
private struct LicensesView: View {
    private var text: String {
        Bundle.main.url(forResource: "UnRAR-License", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, .leftToRight)
        }
        .navigationTitle(tr("تراخيص البرمجيات", "Software licenses"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
