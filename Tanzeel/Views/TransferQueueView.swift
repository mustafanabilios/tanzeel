import SwiftUI

/// The transfer order: how many files run together, and which go first.
struct TransferQueueView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadManager.self) private var manager
    @State private var paywall: PaywallReason?
    private var pro: ProStore { ProStore.shared }
    private var board: TransferBoard { TransferBoard.shared }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    FilesAtOnceControl(paywall: $paywall)
                } footer: {
                    Text(tr("ملف ملف: كل ملف بياخد السرعة كاملة وبيخلص قبل اللي بعده، فبتوصلك أول الملفات أبكر. مع بعض: كلهم بيمشوا سوا وبيتقاسموا السرعة.",
                            "One by one: each file gets the full speed and finishes before the next, so your first files are ready sooner. Together: they all move at once and share the speed."))
                }

                Section {
                    if board.queue.isEmpty {
                        Text(tr("ما في ملفات بالانتظار", "Nothing waiting"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(board.queue.enumerated()), id: \.element) { index, id in
                        if let row = board.row(id) {
                            QueueRow(row: row, place: index + 1, isFirst: board.firstID == id) {
                                if !pro.isPro { paywall = .queue; return }
                                if board.firstID == id && row.item.state.isActive {
                                    manager.endTransferFirst()
                                } else {
                                    manager.transferFirst(id)
                                }
                            }
                        }
                    }
                    .onMove { source, destination in
                        if pro.isPro {
                            manager.moveInQueue(from: source, to: destination)
                            board.publish()
                        } else {
                            paywall = .queue
                        }
                    }
                } header: {
                    Text(tr("الترتيب", "Order"))
                } footer: {
                    Text(tr("اسحب الملفات لترتيبها. «انقله أولاً» بيعطي الملف السرعة كاملة، والباقي بيكمّل لحاله بعده بدون ما يخسر شي.",
                            "Drag files to reorder. “Transfer first” gives a file the full speed; the rest carry on by themselves after it, losing nothing."))
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(tr("ترتيب النقل", "Transfer order"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("تم", "Done")) { dismiss() }
                }
            }
            .fullScreenCover(item: $paywall) { reason in
                PaywallView(reason: reason) { paywall = nil }
            }
        }
    }
}

private struct QueueRow: View {
    let row: TransferBoard.Row
    let place: Int
    let isFirst: Bool
    let onFirst: () -> Void
    private var item: DownloadItem { row.item }

    var body: some View {
        HStack(spacing: 12) {
            Text("\(place)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            Button(action: onFirst) {
                Image(systemName: isFirst && item.state.isActive ? "arrow.up.to.line.circle.fill" : "arrow.up.to.line.circle")
                    .font(.title3)
                    .foregroundStyle(isFirst && item.state.isActive ? Color.cyan : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFirst ? tr("رجّعه للترتيب العادي", "Back to normal order") : tr("انقله أولاً", "Transfer first"))
        }
    }

    private var status: String {
        let percent = item.hasKnownSize ? TanzeelFormat.percent(item.fraction) : ""
        switch item.state {
        case .downloading:
            return [tr("ينتقل الآن", "Transferring"), percent].filter { !$0.isEmpty }.joined(separator: " · ")
        case .waiting:
            if item.isQueued {
                return [tr("في الدور", "In line") + (row.place.map { tr(" · رقم \($0)", " · #\($0)") } ?? ""), percent]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            }
            return tr("يبدأ الآن…", "Starting…")
        case .paused:
            return [tr("متوقف مؤقتاً", "Paused"), percent].filter { !$0.isEmpty }.joined(separator: " · ")
        case .failed:
            return tr("فشل", "Failed")
        case .completed:
            return tr("اكتمل", "Done")
        }
    }
}

/// One by one, or several together. Standard: one by one or two together; Pro: up to five, or all.
struct FilesAtOnceControl: View {
    @Environment(DownloadManager.self) private var manager
    @Binding var paywall: PaywallReason?
    @AppStorage(AppSettings.Keys.filesAtOnce) private var filesAtOnce = 0
    private var pro: ProStore { ProStore.shared }

    private var options: [Int] { [1, 2, 3, 4, 5, 0] }

    /// What actually applies (Standard runs at most two together).
    private var effective: Int {
        if pro.isPro { return filesAtOnce }
        let limit = ProAccess.freeSimultaneousFiles
        return filesAtOnce == 1 ? 1 : limit
    }

    var body: some View {
        Picker(selection: Binding(get: { effective }, set: choose)) {
            ForEach(options, id: \.self) { value in
                Text(label(value)).tag(value)
            }
        } label: {
            Label {
                HStack {
                    Text(tr("عدد الملفات معاً", "Files at once"))
                    if !pro.isPro { ProBadge().onTapGesture { paywall = .simultaneous } }
                }
            } icon: {
                Image(systemName: "square.stack.3d.down.right")
            }
        }
        .pickerStyle(.menu)
    }

    private func label(_ value: Int) -> String {
        switch value {
        case 1: return tr("ملف ملف", "One by one")
        case 0: return tr("كلهم مع بعض", "All together")
        default: return tr("\(value) ملفات مع بعض", "\(value) together")
        }
    }

    private func choose(_ value: Int) {
        if !pro.isPro && !(value == 1 || value == ProAccess.freeSimultaneousFiles) {
            paywall = .simultaneous
            return
        }
        filesAtOnce = value
        manager.queueSettingsChanged()
    }
}
