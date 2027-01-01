import SwiftUI

/// One transfer in the list. It watches its own numbers, so a running file redraws its own row and leaves the others alone.
struct TransferRowHost<Menu: View, Leading: View>: View {
    let row: TransferBoard.Row
    let isFirst: Bool
    /// Its details are open beside the list (iPad).
    let isOpen: Bool
    let onUpgrade: () -> Void
    let onPrimary: () -> Void
    let onTap: () -> Void
    @ViewBuilder let menu: (DownloadItem) -> Menu
    @ViewBuilder let leading: (DownloadItem) -> Leading
    let onDelete: (DownloadItem) -> Void

    var body: some View {
        #if DEBUG
        let _ = { TransferBoard.rowDraws += 1 }()
        #endif
        let item = row.item
        DownloadRow(
            item: item,
            speed: row.speed,
            pace: row.pace,
            pieceFractions: row.pieces,
            connections: row.connections,
            onUpgrade: onUpgrade,
            queuePosition: row.place,
            isFirst: isFirst,
            onPlay: PlaybackCenter.shared.canPlay(item) ? { PlaybackCenter.shared.open(item) } : nil,
            onPrimaryAction: onPrimary
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityAction(named: tr("التفاصيل", "Details"), onTap)
        .overlay {
            if isOpen {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(.teal.opacity(0.75), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu { menu(item) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { onDelete(item) } label: { Label(tr("حذف", "Delete"), systemImage: "trash") }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) { leading(item) }
    }
}

/// The header card, alone with the numbers that change all the time.
struct LiveSummary: View {
    let onSpeed: () -> Void
    var body: some View { SummaryCard(snapshot: TransferBoard.shared.snapshot, onSpeed: onSpeed) }
}

/// Everything about one transfer: beside the list on the iPad, in a sheet on the phone.
struct TransferDetailHost: View {
    struct Actions {
        let primary: () -> Void
        let first: () -> Void
        let newLink: () -> Void
        let play: () -> Void
        let reveal: (URL) -> Void
        let barq: (URL) -> Void
        let merula: (URL) -> Void
    }
    let row: TransferBoard.Row
    let inSheet: Bool
    let actions: Actions

    var body: some View {
        TransferDetail(row: row, isFirst: TransferBoard.shared.firstID == row.id, inSheet: inSheet, actions: actions)
    }
}
