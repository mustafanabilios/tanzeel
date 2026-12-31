import SwiftUI
import UIKit

/// App-wide navigation requests (switch tab, open a page in the browser).
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()
    var tab: RootView.AppTab = .downloads
    /// Folders open in My Files, from the top.
    var filesPath: [URL] = []

    private init() {}

    /// Opens My Files at `folder` (a folder inside Tanzeel's folder).
    func reveal(_ folder: URL) {
        let root = DownloadPaths.documents.standardizedFileURL
        let target = folder.standardizedFileURL
        var path: [URL] = []
        if target.path.hasPrefix(root.path + "/") {
            var current = root
            for part in target.path.dropFirst(root.path.count + 1).split(separator: "/") {
                current = current.appendingPathComponent(String(part), isDirectory: true)
                path.append(current)
            }
        }
        tab = .files
        filesPath = path
    }

    func openInBrowser(_ url: URL) {
        tab = .browser
        BrowserModel.shared.load(url)
    }
}

/// IDM's "Refresh download address": give an expired download a fresh link and it continues
/// from the pieces already on disk — by pasting the new link, or by catching it again in the browser.
struct RefreshLinkSheet: View {
    let item: DownloadItem

    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var manager
    @State private var linkText = ""
    @State private var isWorking = false
    @State private var errorText: String?
    @State private var succeeded = false

    private var keptBytes: Int64 { item.isSegmented || item.pieces != nil ? item.bytesWritten : 0 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    if let pageURL = item.pageURL {
                        browserCard(pageURL)
                    }
                    pasteCard
                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(20)
                .animation(.smooth, value: errorText)
            }
            .background(AmbientBackground())
            .navigationTitle(tr("تحديث الرابط", "Refresh link"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("إغلاق", "Close")) { dismiss() }
                }
            }
            .sensoryFeedback(.success, trigger: succeeded)
            .onAppear {
                if let pasted = UIPasteboard.general.hasURLs ? UIPasteboard.general.url : nil, pasted != item.url {
                    linkText = pasted.absoluteString
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "link.badge.plus")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.teal)
                .frame(width: 76, height: 76)
                .glassEffect(.regular.tint(.teal.opacity(0.2)), in: .circle)
            Text(item.fileName)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if keptBytes > 0, item.totalBytes > 0 {
                Text(tr("محفوظ \(TanzeelFormat.bytes(keptBytes)) من \(TanzeelFormat.bytes(item.totalBytes)) — رح يكمّل من هون",
                        "\(TanzeelFormat.bytes(keptBytes)) of \(TanzeelFormat.bytes(item.totalBytes)) saved — it continues from here"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func browserCard(_ pageURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tr("التقطه من الموقع من جديد", "Catch it again from the site"), systemImage: "safari")
                .font(.subheadline.weight(.semibold))
            Text(tr("بنفتحلك الصفحة اللي جبت منها الملف. اضغط رابط الملف مرة ثانية، والتطبيق بيتعرّف إنه نفس الملف وبيكمّل تلقائياً.",
                    "We'll open the page the file came from. Tap the file link again — Tanzeel recognises the same file and continues automatically."))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(pageURL.host ?? pageURL.absoluteString)
                .font(.caption.monospaced())
                .foregroundStyle(.teal)
            Button {
                manager.beginBrowserRefresh(item.id)
                dismiss()
                AppRouter.shared.openInBrowser(pageURL)
            } label: {
                Label(tr("فتح الصفحة", "Open the page"), systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.teal)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private var pasteCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tr("أو الصق رابطاً جديداً", "Or paste a new link"), systemImage: "doc.on.clipboard")
                .font(.subheadline.weight(.semibold))
            TextField("https://", text: $linkText, axis: .vertical)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lineLimit(1...3)
                .font(.callout.monospaced())
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
                .environment(\.layoutDirection, .leftToRight)
            Button {
                apply()
            } label: {
                HStack {
                    if isWorking { ProgressView().controlSize(.small) }
                    Text(isWorking ? tr("جارٍ التحقق…", "Checking…") : tr("تحديث ومتابعة", "Refresh & continue"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.indigo)
            .disabled(isWorking || LinkExtractor.extract(from: linkText).isEmpty)
            Text(tr("لازم يكون نفس الملف بالزبط: بنقارنه بالأجزاء المحفوظة قبل ما نكمّل.",
                    "It must be the exact same file: it's compared with the saved parts before continuing."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private func apply() {
        guard let url = LinkExtractor.extract(from: linkText).first else { return }
        isWorking = true
        errorText = nil
        Task {
            let outcome = await manager.refreshLink(item.id, with: url)
            isWorking = false
            switch outcome {
            case .refreshed:
                succeeded = true
                dismiss()
            case .sizeMismatch(let expected, let found):
                errorText = tr("هذا ملف مختلف: الحجم \(TanzeelFormat.bytes(found)) بدل \(TanzeelFormat.bytes(expected)).",
                               "That's a different file: \(TanzeelFormat.bytes(found)) instead of \(TanzeelFormat.bytes(expected)).")
            case .differentFile:
                errorText = tr("هذا ملف مختلف: نفس الحجم بس محتوى ثاني. الأجزاء المحفوظة ما انلمست.",
                               "That's a different file: same size, other content. The saved parts weren't touched.")
            case .failed(let message):
                errorText = message
            }
        }
    }
}

/// Global banner for manager notices (link refreshed, blocked site…).
struct NoticeBanner: View {
    let notice: ManagerNotice

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: notice.isError ? "hand.raised.fill" : notice.undo != nil ? "trash.fill" : "bolt.fill")
                .font(.title3)
                .foregroundStyle(notice.isError ? .orange : .teal)
                .symbolEffect(.bounce, value: notice.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.subheadline.weight(.semibold))
                Text(notice.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if let undo = notice.undo {
                Button {
                    withAnimation(.smooth) { DownloadManager.shared.notice = nil }
                    undo()
                } label: {
                    Text(tr("تراجع", "Undo")).font(.subheadline.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                }
                .buttonStyle(.glassProminent)
                .tint(.teal)
                .measured("undo")
            }
        }
        .padding(14)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        .frame(maxWidth: 560)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }
}
