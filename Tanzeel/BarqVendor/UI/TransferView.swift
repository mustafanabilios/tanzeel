import SwiftUI

/// Progress of the current transfer, then the result. The moving picture is in TransferMotion; what is here
/// shows failures, and everything on a device that can't draw the dots.
struct TransferView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject private var center = TransferCenter.shared
    @ObservedObject private var android = AndroidLink.shared
    @ObservedObject private var settings = BarqSettings.shared

    var body: some View {
        Group {
            if let transfer = center.active, transfer.canMove {
                TransferMotion(transfer: transfer, poster: center.poster) { bottom(transfer) }
                    .id(transfer.id)
            } else {
                VStack(spacing: Theme.isSmall ? 12 : 20) {
                    if let transfer = center.active {
                        PhonePair(from: transfer.direction == .sent ? settings.displayName : transfer.peerName,
                                  to: transfer.direction == .sent ? transfer.peerName : settings.displayName,
                                  moving: transfer.phase == .transferring && !transfer.reconnecting)
                            .padding(.top, 8)
                        Spacer(minLength: 0)
                        middle(transfer)
                        Spacer(minLength: 0)
                        bottom(transfer)
                    }
                }
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page.ignoresSafeArea())
    }

    @ViewBuilder
    private func middle(_ transfer: ActiveTransfer) -> some View {
        switch transfer.phase {
        case .waiting:
            Pulse(size: Theme.size(260)) { Avatar(name: transfer.peerName, size: Theme.size(120)) }
            Group {
                if transfer.delivered {
                    Text("Waiting for \(transfer.peerName) to say yes")
                } else {
                    Text("Connecting…")
                }
            }
                .font(.system(size: 26, weight: .heavy))
                .multilineTextAlignment(.center)
        case .transferring:
            ZStack {
                BarqProgressRing(fraction: transfer.fraction, lineWidth: 24)
                VStack(spacing: 2) {
                    Text("\(Int(transfer.fraction * 100))%")
                        .font(.system(size: 70, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                    Text(Format.speed(transfer.speed))
                        .font(.system(size: 20, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                        .opacity(transfer.reconnecting || transfer.isSaving ? 0 : 1)
                }
                .padding(.horizontal, 44)
            }
            .frame(maxWidth: 290, maxHeight: 290)
            .opacity(transfer.reconnecting ? 0.35 : 1)
            Group {
                if transfer.reconnecting {
                    Text("Hold on, reconnecting…")
                } else if transfer.isSaving {
                    Text("Saving…")
                } else if let eta = transfer.eta {
                    Text(Format.timeLeft(eta))
                } else {
                    Text("Starting…")
                }
            }
            .font(.system(size: 26, weight: .heavy))
            .multilineTextAlignment(.center)
            if transfer.suggestLeavingWiFi {
                Hint(symbol: "wifi", text: Text("Want it faster? Swipe down from the top corner and tap the blue Wi‑Fi button."))
                    .transition(.opacity)
            }
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: Theme.size(92), weight: .heavy))
                .foregroundStyle(Theme.inverse)
                .frame(width: Theme.size(190), height: Theme.size(190))
                .background(Theme.ink, in: Circle())
            Text("Done!").font(.system(size: Theme.size(44), weight: .heavy))
            Pill(text: Format.summary(count: transfer.fileCount, bytes: transfer.totalBytes, allMedia: false)
                 + " · " + Format.speed(transfer.averageSpeed))
        case .failed(let message):
            Image(systemName: "exclamationmark")
                .font(.system(size: 80, weight: .heavy))
                .frame(width: Theme.size(170), height: Theme.size(170))
                .background(Circle().strokeBorder(Theme.ink, lineWidth: 6))
            Text(message)
                .font(.system(size: 24, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func bottom(_ transfer: ActiveTransfer) -> some View {
        switch transfer.phase {
        case .waiting, .transferring:
            BigButton(title: "Stop", symbol: "xmark", filled: false) {
                center.cancelActive()
                leave(transfer)
            }
        case .done:
            if transfer.direction == .received {
                if transfer.savedToPhotos > 0 {
                    BigButton(title: "See the photos", symbol: "photo", filled: false) { openPhotos() }
                }
                if transfer.savedToFiles > 0 {
                    BigButton(title: "See the files", symbol: "folder", filled: false) { openReceivedFolder() }
                }
            }
            BigButton(title: "OK") {
                center.dismissActive()
                leave(transfer)
            }
        case .failed:
            if transfer.direction == .sent {
                BigButton(title: "Try again", symbol: "arrow.clockwise") { tryAgain(transfer) }
                BigButton(title: "Close", filled: false) {
                    center.dismissActive()
                    leave(transfer)
                }
            } else {
                BigButton(title: "OK") {
                    center.dismissActive()
                    leave(transfer)
                }
            }
        }
    }

    /// Back to the Android if it is still connected, otherwise home.
    private func leave(_ transfer: ActiveTransfer) {
        if transfer.isAndroid, android.state == .linked || android.state == .lost {
            flow.go(.linked)
        } else if transfer.isAndroid || flow.screen != .receive {
            flow.goHome()
        }
    }

    private func tryAgain(_ transfer: ActiveTransfer) {
        let files = center.reclaimFiles()
        if transfer.isAndroid, android.state == .linked {
            center.sendToAndroid(files)
        } else {
            flow.selection.restore(files)
            flow.go(transfer.isAndroid ? .android : .sendWho)
        }
    }
}

private extension ActiveTransfer {
    @MainActor var canMove: Bool {
        switch phase {
        case .waiting: return DotPipeline.isReady
        case .transferring, .done: return withDots
        case .failed: return false
        }
    }
}

/// Two phones with dots running from one to the other.
private struct PhonePair: View {
    let from: String
    let to: String
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            person(from)
            TimelineView(.animation(paused: !moving || reduceMotion)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate * 6) % 5
                HStack(spacing: 9) {
                    ForEach(0..<5, id: \.self) { index in
                        Circle().fill(Theme.ink).frame(width: 9, height: 9)
                            .opacity(moving && index == step ? 1 : 0.22)
                    }
                }
            }
            person(to)
        }
        .accessibilityHidden(true)
    }

    private func person(_ name: String) -> some View {
        VStack(spacing: 6) {
            Avatar(name: name, size: Theme.size(58))
            Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1).frame(maxWidth: 100)
        }
    }
}
