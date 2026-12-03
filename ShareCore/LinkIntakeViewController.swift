import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Shared entry point for both extensions:
/// - TanzeelShare  (com.apple.share-services): the app row of the share sheet.
/// - TanzeelAction (com.apple.ui-services):    the actions list ("Download by Tanzeel").
/// Collects the links and hands them to the app through the App Group.
class LinkIntakeViewController: UIViewController {
    private let model = ShareModel()

    /// Action extensions are presented as a sheet, so they get an opaque background.
    var usesOpaqueBackground: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = usesOpaqueBackground ? .systemGroupedBackground : .clear

        let root = ShareCardView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        .environment(\.layoutDirection, L10n.direction(for: L10n.current))

        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { @MainActor in
            let urls = await Self.collectLinks(from: items)
            let allowed = urls.filter { !StreamingHostBlocklist.isBlocked($0) }
            model.rejectedStreaming = allowed.isEmpty && !urls.isEmpty
            SharedInbox.enqueue(allowed)
            model.links = allowed
            model.isLoading = false
        }
    }

    private static func collectLinks(from items: [NSExtensionItem]) async -> [URL] {
        var urls: [URL] = []
        for item in items {
            if let text = item.attributedContentText?.string {
                urls += LinkExtractor.extract(from: text)
            }
            for provider in item.attachments ?? [] {
                let type: UTType
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    type = .url
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    type = .plainText
                } else {
                    continue
                }
                do {
                    let loaded = try await provider.loadItem(forTypeIdentifier: type.identifier, options: nil)
                    urls += links(in: loaded)
                } catch {
                    continue
                }
            }
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.absoluteString).inserted }
    }

    private static func links(in loaded: Any) -> [URL] {
        if let url = loaded as? URL {
            return url.isFileURL ? [] : LinkExtractor.extract(from: url.absoluteString)
        }
        if let string = loaded as? String {
            return LinkExtractor.extract(from: string)
        }
        if let data = loaded as? Data, let string = String(data: data, encoding: .utf8) {
            return LinkExtractor.extract(from: string)
        }
        return []
    }
}

@MainActor
final class ShareModel: ObservableObject {
    @Published var links: [URL] = []
    @Published var isLoading = true
    @Published var rejectedStreaming = false
}

struct ShareCardView: View {
    @ObservedObject var model: ShareModel
    var onDone: () -> Void

    var body: some View {
        VStack {
            Spacer()
            VStack(spacing: 16) {
                Image(systemName: model.links.isEmpty && !model.isLoading ? "link.badge.plus" : "arrow.down.circle.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.teal)
                    .frame(width: 84, height: 84)
                    .glassEffect(.regular.tint(.teal.opacity(0.15)), in: .circle)

                if model.isLoading {
                    ProgressView()
                    Text(tr("جارٍ قراءة الرابط…", "Reading the link…")).font(.headline)
                } else if model.rejectedStreaming {
                    Text(tr("لا يمكن حفظ وسائط هذا الموقع", "This site's media can't be saved")).font(.headline)
                    Text(tr("Tanzeel لا يحفظ الوسائط من منصات البث أو التواصل.", "Tanzeel doesn't save media from streaming or social platforms."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if model.links.isEmpty {
                    Text(tr("لم يتم العثور على رابط", "No link found")).font(.headline)
                    Text(tr("شارك رابطاً يبدأ بـ http أو https.", "Share a link that starts with http or https."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.links.count == 1 ? tr("أُضيف الرابط إلى Tanzeel Files", "Link added to Tanzeel Files") : tr("أُضيفت \(model.links.count) روابط إلى Tanzeel Files", "\(model.links.count) links added to Tanzeel Files"))
                        .font(.headline)
                    Text(model.links.first?.lastPathComponent ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(tr("افتح تطبيق Tanzeel Files ليبدأ حفظ الملف ويستمر النقل في الخلفية.", "Open Tanzeel Files to start saving the file; the transfer can continue in the background."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button(action: onDone) {
                    Text(tr("تم", "Done"))
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .tint(.teal)
                .disabled(model.isLoading)
            }
            .padding(24)
            .glassEffect(.regular, in: .rect(cornerRadius: 32))
            .padding(20)
        }
    }
}
