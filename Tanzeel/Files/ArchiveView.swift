import QuickLook
import SwiftUI

/// What's inside an archive. A tap takes out just that file; the rest stays packed.
struct ArchiveView: View {
    let model: ArchiveModel
    @State private var path: [String] = []
    @State private var selecting = false
    @State private var picked: Set<Int> = []
    @State private var preview: URL?
    @State private var password = ""
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            level("", title: model.name)
                .navigationDestination(for: String.self) { folder in
                    level(folder, title: folder.split(separator: "/").last.map(String.init) ?? "")
                }
        }
        .safeAreaInset(edge: .bottom) {
            if model.phase == .ready { bar.padding(.horizontal, 16).padding(.bottom, 8) }
        }
        .quickLookPreview($preview)
        .tint(.teal)
        .task {
            await model.open()
            if model.phase == .ready, path.isEmpty { path = model.firstFolder }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .ready, path.isEmpty { path = model.firstFolder }
        }
        .alert(model.lock?.wasWrong == true ? tr("كلمة السر غلط.", "That password isn't right.") : tr("الأرشيف محمي بكلمة سر.", "The archive is password-protected."),
               isPresented: Binding(get: { model.lock != nil }, set: { if !$0 { model.lock = nil } })) {
            SecureField(tr("كلمة السر", "Password"), text: $password)
            Button(tr("متابعة", "Continue")) {
                model.unlock(with: password)
                password = ""
            }
            Button(tr("إلغاء", "Cancel"), role: .cancel) { password = "" }
        } message: {
            Text(tr("اكتب كلمة السر اللي معك من المصدر. ما بنحفظها.", "Enter the password you got with the file. It isn't saved."))
        }
        .sensoryFeedback(.success, trigger: model.outCount) { old, new in new > old }
        .animation(.smooth(duration: 0.25), value: selecting)
        .animation(.smooth(duration: 0.25), value: model.isWorking)
    }

    private func level(_ folder: String, title: String) -> some View {
        ArchiveLevel(model: model, folder: folder, selecting: $selecting, picked: $picked, open: { preview = $0 })
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(tr("إغلاق", "Close"))
                }
                if model.phase == .ready, model.allFiles.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(selecting ? tr("تم", "Done") : tr("تحديد", "Select")) {
                            selecting.toggle()
                            picked = []
                        }
                    }
                }
            }
    }

    // MARK: - The bar at the bottom

    @ViewBuilder
    private var bar: some View {
        VStack(spacing: 10) {
            if model.isWorking {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("جارٍ فك الضغط…", "Unzipping…")).font(.subheadline.weight(.semibold))
                        ProgressView(value: min(1, Double(model.jobDone) / Double(max(1, model.jobSize))))
                    }
                    Text("\(TanzeelFormat.bytes(model.jobDone)) / \(TanzeelFormat.bytes(model.jobSize))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(tr("إيقاف", "Stop")) { model.cancel() }
                        .buttonStyle(.glass)
                }
                .padding(.horizontal, 8)
            } else if selecting {
                let size = model.size(of: picked)
                Button {
                    model.unpack(picked.sorted())
                    selecting = false
                    picked = []
                } label: {
                    Text(picked.isEmpty ? tr("اختار اللي بدك إياه", "Pick what you need")
                         : tr("فك المحدد (\(picked.count.formatted())) · \(TanzeelFormat.bytes(size))", "Unzip selected (\(picked.count.formatted())) · \(TanzeelFormat.bytes(size))"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .disabled(picked.isEmpty)
            } else {
                HStack(spacing: 10) {
                    if model.outCount > 0 {
                        Button {
                            dismiss()
                            AppRouter.shared.reveal(model.folder)
                        } label: { Text(tr("اعرضها بملفاتي", "Show in My Files")).frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent)
                    }
                    if model.isAllOut {
                        // Both copies on the phone: the packed one isn't needed any more.
                        Button { deleting = true } label: {
                            Text(tr("احذف المضغوط · \(TanzeelFormat.bytes(model.packedSize))", "Delete archive · \(TanzeelFormat.bytes(model.packedSize))")).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .tint(.red)
                        .confirmationDialog(tr("حذف الملف المضغوط؟", "Delete the archive?"), isPresented: $deleting, titleVisibility: .visible) {
                            Button(tr("احذف المضغوط", "Delete archive"), role: .destructive) {
                                FileActions.delete(model.volumes)
                                dismiss()
                                AppRouter.shared.reveal(model.folder)
                            }
                            Button(tr("إلغاء", "Cancel"), role: .cancel) {}
                        } message: {
                            Text(tr("الملفات اللي فكّيتها بتضل عندك.", "The files you unzipped stay."))
                        }
                    } else {
                        Button { model.unpack(model.allFiles.compactMap(\.entry)) } label: {
                            Text(model.outCount > 0 ? tr("فك الباقي · \(TanzeelFormat.bytes(model.totalSize - model.outSize))", "Unzip the rest · \(TanzeelFormat.bytes(model.totalSize - model.outSize))")
                                 : tr("فك الكل · \(TanzeelFormat.bytes(model.totalSize))", "Unzip all · \(TanzeelFormat.bytes(model.totalSize))"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .controlSize(.large)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 30))
        .frame(maxWidth: 620)
        .measured("archive-bar")
    }
}

/// One folder of the archive.
private struct ArchiveLevel: View {
    let model: ArchiveModel
    let folder: String
    @Binding var selecting: Bool
    @Binding var picked: Set<Int>
    let open: (URL) -> Void
    @State private var search = ""

    private var shown: [ArchiveModel.Node] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return model.children[folder] ?? [] }
        // Everywhere in this folder and below.
        let below = folder.isEmpty ? model.allFiles : model.allFiles.filter { $0.id.drop { $0 != "|" }.dropFirst().hasPrefix(folder + "/") }
        return Array(below.filter { $0.name.localizedCaseInsensitiveContains(query) }.prefix(300))
    }

    var body: some View {
        ZStack {
            AmbientBackground()
            switch model.phase {
            case .opening: ProgressView().controlSize(.large)
            case .locked:
                ContentUnavailableView {
                    Label(tr("محمي بكلمة سر", "Password-protected"), systemImage: "lock.fill")
                } actions: {
                    Button(tr("اكتب كلمة السر", "Enter the password")) { model.lock = .init() }.buttonStyle(.glassProminent).tint(.orange)
                }
            case .failed(let why):
                ContentUnavailableView(tr("ما قدرنا نفتح الأرشيف", "Couldn't open the archive"), systemImage: "doc.zipper", description: Text(why))
            case .ready: list
            }
        }
        .searchable(text: $search, prompt: tr("ابحث جوّا الأرشيف", "Search the archive"))
    }

    private var list: some View {
        List {
            Group {
                if search.isEmpty { SpaceCard(model: model) }
                ForEach(shown) { node in row(node) }
                if shown.isEmpty {
                    Text(tr("لا شيء يطابق البحث", "Nothing matches"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func row(_ node: ArchiveModel.Node) -> some View {
        if node.isFolder, !selecting {
            NavigationLink(value: node.id) { ArchiveRow(node: node, model: model, pick: nil) }
                .navigationLinkIndicatorVisibility(.hidden)
                .buttonStyle(.plain)
                .contextMenu {
                    Button { model.unpack(node.files) } label: { Label(tr("فك هذا المجلد", "Unzip this folder"), systemImage: "arrow.up.bin") }
                }
        } else {
            Button { tap(node) } label: { ArchiveRow(node: node, model: model, pick: selecting ? isPicked(node) : nil) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selecting && isPicked(node) ? .isSelected : [])
                .measured(shown.first(where: { !$0.isFolder })?.id == node.id ? "archive-file" : "archive-row")
        }
    }

    private func isPicked(_ node: ArchiveModel.Node) -> Bool { !node.files.isEmpty && node.files.allSatisfy(picked.contains) }

    private func tap(_ node: ArchiveModel.Node) {
        if selecting {
            if isPicked(node) { picked.subtract(node.files) } else { picked.formUnion(node.files) }
        } else if let file = model.status(of: node).file {
            // Still there? It may have been moved since.
            if FileManager.default.fileExists(atPath: file.path) { open(file) } else { model.refresh() }
        } else {
            model.unpack(node.files)
        }
    }
}

/// How much is out, and how much space staying packed saves.
private struct SpaceCard: View {
    let model: ArchiveModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr("\(model.allFiles.count.formatted()) ملف", model.allFiles.count == 1 ? "1 file" : "\(model.allFiles.count.formatted()) files"))
                    .font(.headline)
                Spacer()
                Text(tr("\(TanzeelFormat.bytes(model.totalSize)) بعد الفك", "\(TanzeelFormat.bytes(model.totalSize)) unzipped"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if model.outSize > 0 {
                ProgressView(value: min(1, Double(model.outSize) / Double(max(1, model.totalSize)))).tint(.orange)
            }
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(.orange.opacity(0.10)), in: .rect(cornerRadius: 24))
        .animation(.smooth, value: model.outSize)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        if model.isAllOut { return tr("كل الملفات انفكّت.", "Everything is unzipped.") }
        if model.outCount > 0 {
            return tr("فكّيت \(TanzeelFormat.bytes(model.outSize))، ووفّرت \(TanzeelFormat.bytes(model.totalSize - model.outSize)) من المساحة.",
                      "\(TanzeelFormat.bytes(model.outSize)) unzipped, \(TanzeelFormat.bytes(model.totalSize - model.outSize)) of space saved.")
        }
        if model.isSolid {
            return tr("اضغط على الملف اللي بدك إياه وبينفك لحاله. هذا الأرشيف مضغوط كقطعة وحدة، فالملفات اللي بآخره بتاخذ وقت أطول.",
                      "Tap the file you need to unzip just that one. This archive is packed in one piece, so files near its end take longer.")
        }
        return tr("اضغط على الملف اللي بدك إياه وبينفك لحاله، والباقي بيضل مضغوط وما بياخذ مساحة.",
                  "Tap the file you need to unzip just that one. The rest stays packed and takes no extra space.")
    }
}

private struct ArchiveRow: View {
    let node: ArchiveModel.Node
    let model: ArchiveModel
    /// Set while selecting.
    let pick: Bool?

    private var look: FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/" + node.name), name: node.name, isFolder: node.isFolder, size: node.size, modified: .distantPast, childCount: node.files.count)
    }

    var body: some View {
        let look = look, status = model.status(of: node)
        HStack(spacing: 14) {
            if let pick {
                Image(systemName: pick ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(pick ? AnyShapeStyle(.teal) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
            }
            Image(systemName: look.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(look.tint)
                .frame(width: 46, height: 46)
                .glassEffect(.regular.tint(look.tint.opacity(0.18)), in: .rect(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(node.name).font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                if case .failed(let why) = status {
                    Text(why).font(.caption).foregroundStyle(.red)
                } else {
                    Text(node.isFolder ? "\(look.countText) · \(TanzeelFormat.bytes(node.size))" : TanzeelFormat.bytes(node.size))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if pick == nil { trailing(status) }
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .contentShape(.rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func trailing(_ status: ArchiveModel.Status) -> some View {
        if let entry = node.entry {
            switch status {
            case .packed where model.isLocked(entry):
                Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel(tr("محمي بكلمة سر", "Password-protected"))
            case .packed: pill(tr("فك", "Unzip"), .orange)
            case .failed: pill(tr("إعادة", "Retry"), .red)
            case .out: pill(tr("فتح", "Open"), .teal)
            case .waiting: ProgressView().controlSize(.small).padding(.trailing, 8)
            case .unpacking(let done):
                ZStack {
                    Circle().stroke(.orange.opacity(0.2), lineWidth: 4)
                    Circle().trim(from: 0, to: max(0.03, min(1, done))).stroke(.orange, style: .init(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .frame(width: 26, height: 26)
                .padding(.trailing, 6)
                .animation(.linear(duration: 0.12), value: done)
            }
        } else {
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.trailing, 6)
        }
    }

    private func pill(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption.bold())
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular.tint(color.opacity(0.25)), in: .capsule)
            .foregroundStyle(color)
    }
}

/// Shown in My Files next to a ZIP until one has been opened: nobody looks for this by themselves.
struct ArchiveTip: View {
    let archive: URL
    @AppStorage(ArchiveCenter.knownKey) private var isKnown = false

    var body: some View {
        if !isKnown {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "doc.zipper")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 46, height: 46)
                    .glassEffect(.regular.tint(.orange.opacity(0.18)), in: .rect(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(tr("ما بدك كل اللي جوّا المضغوط؟", "Don't need the whole archive?")).font(.headline)
                    Text(tr("افتحه، شوف شو جواته، وفك بس الملف اللي بدك إياه. وهيك بتوفر مساحة.",
                            "Look inside, unzip just the file you need, and save the space."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { ArchiveCenter.shared.open(archive) } label: { Text(tr("شوف المحتويات", "Look inside")) }
                        .buttonStyle(.glassProminent)
                        .tint(.orange)
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 4)
                }
                Spacer(minLength: 0)
                Button { withAnimation(.smooth) { isKnown = true } } label: {
                    Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(.secondary).frame(width: 30, height: 30).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("إغلاق", "Close"))
            }
            .padding(14)
            .glassEffect(.regular.tint(.orange.opacity(0.08)), in: .rect(cornerRadius: 24))
            .measured("archive-tip")
        }
    }
}
