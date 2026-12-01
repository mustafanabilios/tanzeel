import SwiftUI

struct AddLinksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var manager

    @State private var text = ""
    @State private var customName = ""
    @FocusState private var editorFocused: Bool

    private var detected: [URL] { LinkExtractor.extract(from: text) }
    private var savable: [URL] { detected.filter { !StreamingHostBlocklist.isBlocked($0) } }
    private var blockedCount: Int { detected.count - savable.count }


    private var footerText: String {
        if detected.isEmpty {
            return tr("ضع رابطاً واحداً أو عدة روابط، كل رابط في سطر.", "Paste one or more links, one per line.")
        }
        if savable.isEmpty {
            return tr("هذه الروابط من منصات بث أو تواصل ولا يمكن حفظ وسائطها.", "These links are from streaming or social platforms, and their media can't be saved.")
        }
        if blockedCount > 0 {
            return tr("\(savable.count) جاهزة للحفظ. تم تجاوز \(blockedCount) من منصات البث أو التواصل.", "\(savable.count) ready to save. \(blockedCount) from streaming or social platforms were skipped.")
        }
        return tr("تم اكتشاف \(savable.count) \(savable.count == 1 ? "رابط" : "روابط") جاهزة للحفظ.", "\(savable.count) \(savable.count == 1 ? "link" : "links") ready to save.")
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
                        PasteButton(payloadType: String.self) { strings in
                            let pasted = strings.joined(separator: "\n")
                            text = text.isEmpty ? pasted : text + "\n" + pasted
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
                    Text(footerText)
                }

                if savable.count == 1 {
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
                     .disabled(savable.isEmpty)
                }
            }
            .onAppear { editorFocused = true }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func startDownloads() {
        let urls = savable
        guard !urls.isEmpty else { return }
        manager.add(urls: urls, customName: urls.count == 1 ? customName : nil)
        dismiss()
    }
}
