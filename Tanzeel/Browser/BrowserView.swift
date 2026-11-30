import SwiftUI
import UIKit
import WebKit

/// In-app browser with automatic link catching ("magnetic" catch):
/// any file you open or tap is handed straight to the background downloader.
struct BrowserView: View {
    var openDownloads: () -> Void

    @AppStorage(AppSettings.Keys.autoCatch) private var autoCatch = true
    @State private var addressText = ""
    @State private var showMedia = false
    @FocusState private var addressFocused: Bool

    private var browser: BrowserModel { BrowserModel.shared }

    var body: some View {
        ZStack {
            AmbientBackground()

            WebViewContainer(webView: browser.webView)
                .opacity(browser.isShowingStartPage ? 0 : 1)
                .allowsHitTesting(!browser.isShowingStartPage)

            if browser.isShowingStartPage {
                StartPageView(autoCatch: autoCatch) { url in
                    addressFocused = false
                    browser.load(url)
                }
                .transition(.opacity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .overlay(alignment: .top) {
            if let toast = browser.toast {
                ToastView(toast: toast, onShow: openDownloads)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(3))
                        if browser.toast?.id == toast.id { browser.toast = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.35), value: browser.toast)
        .animation(.easeInOut(duration: 0.2), value: browser.isShowingStartPage)
        .sheet(isPresented: $showMedia) {
            CaughtMediaSheet()
        }
        .onChange(of: browser.currentURL) { _, _ in
            if !addressFocused { addressText = displayText }
        }
        .onChange(of: browser.isShowingStartPage) { _, _ in
            if !addressFocused { addressText = displayText }
        }
        .onChange(of: addressFocused) { _, focused in
            if focused {
                addressText = browser.isShowingStartPage ? "" : (browser.currentURL?.absoluteString ?? "")
            } else {
                addressText = displayText
            }
        }
        .onAppear { addressText = displayText }
    }

    private var displayText: String {
        guard !browser.isShowingStartPage, let url = browser.currentURL else { return "" }
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: - Bottom bar (Safari-style, Liquid Glass)

    private var bottomBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if !addressFocused {
                    Button {
                        browser.goBack()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .disabled(!browser.canGoBack && !(browser.isShowingStartPage && browser.currentURL != nil))
                    .transition(.scale.combined(with: .opacity))
                }

                addressField

                if addressFocused {
                    Button("إلغاء") { addressFocused = false }
                        .buttonStyle(.glass)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    if !browser.foundMedia.isEmpty {
                        Button {
                            showMedia = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text("\(browser.foundMedia.count)")
                                    .monospacedDigit()
                            }
                            .font(.system(size: 15, weight: .bold))
                            .frame(height: 30)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.teal)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel("الملفات المكتشفة في الصفحة")
                    }

                    moreMenu
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .animation(.spring(duration: 0.3), value: addressFocused)
        .animation(.spring(duration: 0.3), value: browser.foundMedia.isEmpty)
    }

    private var addressField: some View {
        HStack(spacing: 8) {
            Image(systemName: addressFocused ? "magnifyingglass" : (browser.currentURL?.scheme == "https" ? "lock.fill" : "globe"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("ابحث أو أدخل رابطاً", text: $addressText)
                .focused($addressFocused)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .multilineTextAlignment(addressFocused ? .leading : .center)
                .environment(\.layoutDirection, addressFocused ? .leftToRight : .rightToLeft)
                .onSubmit {
                    browser.submit(addressText)
                    addressFocused = false
                }

            if addressFocused {
                if !addressText.isEmpty {
                    Button {
                        addressText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            } else if !browser.isShowingStartPage {
                Button {
                    browser.reloadOrStop()
                } label: {
                    Image(systemName: browser.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if browser.isLoading && !browser.isShowingStartPage {
                CapsuleBar(fraction: browser.progress, tint: .teal, height: 3)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 3)
                    .animation(.linear(duration: 0.2), value: browser.progress)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .contentShape(Capsule())
        .onTapGesture { addressFocused = true }
    }

    private var moreMenu: some View {
        Menu {
            Toggle(isOn: $autoCatch) {
                Label("الالتقاط التلقائي للروابط", systemImage: "wand.and.sparkles")
            }

            if let url = browser.currentURL, !browser.isShowingStartPage {
                Button {
                    browser.catchLink(url)
                } label: {
                    Label("تنزيل رابط هذه الصفحة", systemImage: "arrow.down.doc")
                }
                Button {
                    showMedia = true
                } label: {
                    Label("الملفات المكتشفة (\(browser.foundMedia.count))", systemImage: "list.bullet.rectangle")
                }
                Divider()
                ShareLink(item: url) {
                    Label("مشاركة الصفحة", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.url = url
                } label: {
                    Label("نسخ الرابط", systemImage: "link")
                }
                Button {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                } label: {
                    Label("فتح في Safari", systemImage: "safari")
                }
            }

            Divider()
            Button {
                browser.goForward()
            } label: {
                Label("للأمام", systemImage: "chevron.forward")
            }
            .disabled(!browser.canGoForward)
            Button {
                browser.goHome()
            } label: {
                Label("الصفحة الرئيسية", systemImage: "house")
            }
            Button {
                openDownloads()
            } label: {
                Label("عرض التنزيلات", systemImage: "arrow.down.circle")
            }
            Divider()
            Button(role: .destructive) {
                browser.clearWebsiteData()
            } label: {
                Label("مسح بيانات التصفح", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
    }
}

// MARK: - Web view host

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - Toast

private struct ToastView: View {
    let toast: BrowserToast
    var onShow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                .font(.title3)
                .foregroundStyle(toast.isError ? Color.orange : Color.teal)

            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title)
                    .font(.subheadline.weight(.semibold))
                Text(toast.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !toast.isError {
                Button("عرض", action: onShow)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glassProminent)
                    .tint(.teal)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }
}

// MARK: - Start page

private struct StartPageView: View {
    let autoCatch: Bool
    var onOpen: (URL) -> Void

    private var browser: BrowserModel { BrowserModel.shared }

    private struct QuickSite: Identifiable {
        var id: String { url }
        let title: String
        let symbol: String
        let url: String
    }

    private let quickSites: [QuickSite] = [
        QuickSite(title: "Google", symbol: "magnifyingglass", url: "https://www.google.com"),
        QuickSite(title: "DuckDuckGo", symbol: "shield.lefthalf.filled", url: "https://duckduckgo.com"),
        QuickSite(title: "Archive", symbol: "building.columns", url: "https://archive.org"),
        QuickSite(title: "GitHub", symbol: "chevron.left.forwardslash.chevron.right", url: "https://github.com")
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 10) {
                    Image(systemName: "safari")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.teal)
                        .frame(width: 92, height: 92)
                        .glassEffect(.regular.tint(.teal.opacity(0.15)), in: .circle)
                    Text("متصفح تنزيل")
                        .font(.title2.bold())
                    Text("افتح أي موقع، وأي ملف تضغط عليه بيتحمّل تلقائياً في الخلفية.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .padding(.top, 30)

                HStack(spacing: 10) {
                    Image(systemName: autoCatch ? "wand.and.sparkles" : "hand.raised")
                        .foregroundStyle(autoCatch ? Color.teal : Color.orange)
                    Text(autoCatch
                         ? "الالتقاط التلقائي مفعّل — الفيديوهات والملفات تنضاف للتنزيلات فوراً."
                         : "الالتقاط التلقائي متوقف — اضغط مطولاً على أي رابط واختر «تنزيل بواسطة تنزيل».")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 14)], spacing: 14) {
                    ForEach(quickSites) { site in
                        Button {
                            if let url = URL(string: site.url) { onOpen(url) }
                        } label: {
                            VStack(spacing: 8) {
                                Image(systemName: site.symbol)
                                    .font(.system(size: 22, weight: .medium))
                                    .frame(width: 58, height: 58)
                                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                                Text(site.title)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !browser.history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("زرتها مؤخراً")
                            .font(.headline)
                        VStack(spacing: 0) {
                            ForEach(browser.history) { entry in
                                Button {
                                    onOpen(entry.url)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.subheadline)
                                                .lineLimit(1)
                                            Text(entry.url.host ?? entry.url.absoluteString)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if entry.id != browser.history.last?.id {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                        .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

// MARK: - Caught media sheet

struct CaughtMediaSheet: View {
    @Environment(\.dismiss) private var dismiss

    private var browser: BrowserModel { BrowserModel.shared }

    var body: some View {
        NavigationStack {
            List {
                if browser.foundMedia.isEmpty {
                    ContentUnavailableView("لا توجد ملفات مكتشفة",
                                           systemImage: "magnifyingglass",
                                           description: Text("شغّل الفيديو في الصفحة أو انتظر تحميلها، وسيظهر هنا تلقائياً."))
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(browser.foundMedia) { media in
                            HStack(spacing: 12) {
                                FileIconView(fileName: media.fileName, tint: .teal)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(media.fileName)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(media.kindTitle) • \(media.url.host ?? "")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button {
                                    browser.catchLink(media.url)
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .font(.system(size: 15, weight: .bold))
                                        .frame(width: 26, height: 26)
                                }
                                .buttonStyle(.glassProminent)
                                .buttonBorderShape(.circle)
                                .tint(.teal)
                            }
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.url = media.url
                                } label: {
                                    Label("نسخ الرابط", systemImage: "link")
                                }
                            }
                        }
                    } footer: {
                        Text("الفيديوهات اللي بتشتغل كبث مباشر (HLS/blob) ما بتظهر هنا لأنها مش ملف واحد.")
                    }
                }
            }
            .navigationTitle("ملفات الصفحة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("تنزيل الكل") {
                        browser.catchAllFoundMedia()
                        dismiss()
                    }
                    .disabled(browser.foundMedia.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
