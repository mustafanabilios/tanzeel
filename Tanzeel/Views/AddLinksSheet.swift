import SwiftUI

struct AddLinksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var manager

    @State private var text: String
    /// Worked out once for each change of the text: long texts made typing heavy when every line of the form asked again.
    @State private var detected: [URL]
    @State private var customName = ""
    @State private var scheduleLater = false
    @State private var startAt = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    @State private var wifiOnly = false
    @State private var paywall: PaywallReason?
    private var isPro: Bool { ProStore.shared.isPro }
    @FocusState private var editorFocused: Bool

    init(text: String = "") {
        _text = State(initialValue: text)
        _detected = State(initialValue: text.isEmpty ? [] : LinkExtractor.extract(from: text))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.callout.monospaced())
                        .frame(minHeight: 150)
                        .focused($editorFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .environment(\.layoutDirection, .leftToRight)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text("https://example.com/file.zip")
                                    .font(.callout.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }

                    HStack {
                        PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
                            Task {
                                let pasted = await PastedLinks.text(providers)
                                guard !pasted.isEmpty else { return }
                                text = text.isEmpty ? pasted : text + "\n" + pasted
                                // Nothing left to type: the link and the Save button in full view.
                                if !detected.isEmpty { editorFocused = false }
                                ClipboardOffer.shared.dismiss()
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        .buttonBorderShape(.capsule)

                        Spacer()

                        if !text.isEmpty {
                            Button(tr("مسح", "Clear"), role: .destructive) { text = "" }
                                .buttonStyle(.glass)
                        }
                    }
                } header: {
                    Text(tr("الروابط", "Links"))
                } footer: {
                    Text(detected.isEmpty
                         ? tr("ضع رابطاً واحداً أو عدة روابط، كل رابط في سطر.", "Paste one or more links, one per line.")
                         : tr("تم اكتشاف \(detected.count) \(detected.count == 1 ? "رابط" : "روابط") جاهزة للحفظ.", "\(detected.count) \(detected.count == 1 ? "link" : "links") ready to save."))
                }

                Section {
                    Toggle(isOn: proBinding($scheduleLater)) {
                        HStack(spacing: 6) {
                            Label(tr("ابدأ لاحقاً", "Start later"), systemImage: "clock.badge.checkmark")
                            if !isPro { ProBadge() }
                        }
                    }
                    if scheduleLater {
                        DatePicker(tr("الوقت", "Time"), selection: $startAt, in: Date()...,
                                   displayedComponents: [.date, .hourAndMinute])
                    }
                    Toggle(isOn: proBinding($wifiOnly)) {
                        HStack(spacing: 6) {
                            Label(tr("على Wi-Fi فقط", "Wi-Fi only"), systemImage: "wifi")
                            if !isPro { ProBadge() }
                        }
                    }
                } header: {
                    Text(tr("الجدولة", "Schedule"))
                } footer: {
                    Text(tr("الملف بيبدأ بالوقت اللي تختاره حتى لو التطبيق مسكّر.", "The file starts at the time you pick, even if the app is closed."))
                }

                if detected.count == 1 {
                    Section {
                        TextField(tr("اتركه فارغاً لاستخدام الاسم الأصلي", "Leave empty to keep the original name"), text: $customName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text(tr("اسم الملف (اختياري)", "File name (optional)"))
                    } footer: {
                        Text(tr("إذا لم تكتب امتداداً، سيُضاف تلقائياً حسب نوع الملف من الخادم.", "If you don't add an extension, it's added automatically from the server's file type."))
                    }
                }

                if !detected.isEmpty {
                    Section(tr("المعاينة", "Preview")) {
                        ForEach(detected.prefix(20), id: \.self) { url in
                            HStack(spacing: 10) {
                                FileIconView(fileName: FileNamer.initialName(for: url), tint: .teal)
                                    .scaleEffect(0.75)
                                    .frame(width: 36, height: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(FileNamer.initialName(for: url))
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(url.host ?? url.absoluteString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        if detected.count > 20 {
                            Text(tr("و \(detected.count - 20) روابط أخرى…", "and \(detected.count - 20) more links…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AmbientBackground())
            .navigationTitle(tr("إضافة رابط", "Add link"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("إلغاء", "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        startDownloads()
                    } label: {
                        Label(tr("حفظ", "Save"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.teal)
                    .disabled(detected.isEmpty)
                }
            }
            .onAppear { editorFocused = text.isEmpty }
            .onChange(of: text) { _, new in detected = LinkExtractor.extract(from: new) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .fullScreenCover(item: $paywall) { reason in
            PaywallView(reason: reason) { paywall = nil }
        }
    }

    /// Pro toggles: free users get the paywall instead of the switch.
    private func proBinding(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue && isPro }, set: { newValue in
            if isPro { value.wrappedValue = newValue } else if newValue { paywall = .schedule }
        })
    }

    private func startDownloads() {
        let urls = detected
        guard !urls.isEmpty else { return }
        manager.add(urls: urls, customName: urls.count == 1 ? customName : nil,
                    scheduledAt: scheduleLater && isPro ? startAt : nil,
                    wifiOnly: wifiOnly && isPro)
        dismiss()
    }
}
