import AVFoundation
import SwiftUI

/// Point the camera at the Android's screen; the rest happens by itself.
struct AndroidView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject private var link = AndroidLink.shared
    @State private var cameraDenied = false
    @State private var wrongCode = false

    var body: some View {
        VStack(spacing: 18) {
            switch link.state {
            case .idle: scanner
            case .joining, .linked, .lost: joining
            case .failed(let message): failed(message)
            case .blocked: blocked
            }
        }
        .padding(20)
        .task {
            cameraDenied = !(await AVCaptureDevice.requestAccess(for: .video))
        }
    }

    @ViewBuilder
    private var scanner: some View {
        ScreenHeader(title: Text("Point at the Android’s screen")) {
            if flow.selection.files.isEmpty { flow.goHome() } else { flow.go(.sendWho) }
        }
        if cameraDenied {
            Spacer()
            Hint(symbol: "camera", text: Text("Barq needs the camera to read the code. Open Settings and turn it on."))
            BigButton(title: "Open Settings", symbol: "gear") { openAppSettings() }
            Spacer()
        } else {
            CodeScanner { text in
                guard link.state == .idle else { return }
                if let code = AndroidCode(text) {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    link.connect(code)
                } else {
                    wrongCode = true
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
            .overlay {
                Image(systemName: "viewfinder")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.ultraLight)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(44)
            }
            .accessibilityLabel(Text("Camera"))
            Hint(symbol: "qrcode", text: wrongCode ? Text("That’s a different code. Open Barq on the Android to see the right one.")
                                                   : Text("Open Barq on the Android. It shows a code."))
        }
        BigButton(title: "No app? Use the browser", symbol: "globe", filled: false) { flow.go(.web) }
    }

    @ViewBuilder
    private var joining: some View {
        ScreenHeader(title: Text("Connecting…"), backSymbol: "xmark") { flow.goHome() }
        Spacer()
        Pulse(size: Theme.size(280)) { Avatar(name: link.name, size: Theme.size(120)) }
        Text(link.name).font(.system(size: 26, weight: .heavy)).lineLimit(1)
        Spacer()
        Hint(symbol: "hand.tap", text: Text("If the iPhone asks, tap Join."))
    }

    @ViewBuilder
    private var blocked: some View {
        ScreenHeader(title: Text("Didn’t connect")) { flow.goHome() }
        Spacer()
        LocalNetworkWarning()
        Spacer()
        BigButton(title: "Try again", symbol: "arrow.clockwise", filled: false) { link.disconnect() }
    }

    @ViewBuilder
    private func failed(_ message: String) -> some View {
        ScreenHeader(title: Text("Didn’t connect")) { flow.goHome() }
        Spacer()
        Hint(symbol: "exclamationmark", text: Text(message))
        Hint(symbol: "iphone.gen3.radiowaves.left.and.right", text: Text("Put the phones next to each other, with Wi‑Fi on."))
        Spacer()
        BigButton(title: "Try again", symbol: "arrow.clockwise") { link.disconnect() }
    }
}

/// Paired with an Android. Either phone can send now.
struct LinkedView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject var selection: SendSelection
    @ObservedObject private var link = AndroidLink.shared

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                Avatar(name: link.name, size: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.name).font(.system(size: 24, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.6)
                    (link.state == .lost ? Text("Reconnecting…") : Text("Connected"))
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                RoundButton(symbol: "xmark", label: "Disconnect") { flow.goHome() }
            }
            PickTiles(selection: selection) { TransferCenter.shared.sendToAndroid(selection.take()) }
                .disabled(link.state != .linked)
                .opacity(link.state == .linked ? 1 : 0.4)
            Hint(symbol: "arrow.down", text: Text("To receive, pick files on the Android."))
        }
        .padding(20)
    }
}
