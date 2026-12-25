import SwiftUI

/// Step 1: what to send.
struct SendWhatView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject var selection: SendSelection

    var body: some View {
        VStack(spacing: 20) {
            ScreenHeader(title: Text("What do you want to send?")) { flow.goHome() }
            PickTiles(selection: selection) { flow.go(.sendWho) }
        }
        .padding(20)
    }
}

/// Photos or files, two giant buttons. Shows progress while the picks are being prepared.
struct PickTiles: View {
    @ObservedObject var selection: SendSelection
    let onReady: () -> Void

    var body: some View {
        Group {
            if let preparing = selection.preparing {
                VStack(spacing: 24) {
                    Spacer()
                    BarqProgressRing(fraction: Double(preparing.done) / Double(max(1, preparing.total)), lineWidth: 16)
                        .frame(width: 170, height: 170)
                        .overlay(Text("\(preparing.done)/\(preparing.total)").font(.system(size: 30, weight: .heavy, design: .rounded)))
                    Text("Getting them ready…").font(.system(size: 24, weight: .bold))
                    Spacer()
                    BigButton(title: "Cancel", filled: false) { selection.clear() }
                }
            } else {
                VStack(spacing: 16) {
                    BigTile(title: "Photos", symbol: "photo.on.rectangle.angled", filled: true) {
                        Pickers.shared.photos { selection.add(media: $0, then: onReady) }
                    }
                    BigTile(title: "Files", symbol: "folder") {
                        Pickers.shared.files { selection.add(documents: $0, then: onReady) }
                    }
                }
            }
        }
        .alert(Text("Couldn’t read or save a file."), isPresented: $selection.nothingCame) {
            Button("OK", role: .cancel) {}
        }
    }
}

/// Step 2: who gets it. iPhones show up by themselves; one button for Android.
struct SendWhoView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject var selection: SendSelection
    @ObservedObject private var peers = PeerService.shared

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(title: Text("Who gets it?")) { flow.go(.sendWhat) }
            HStack {
                Pill(text: selection.summary, symbol: "paperclip")
                Spacer()
            }
            if peers.localNetworkDenied {
                Spacer()
                LocalNetworkWarning()
            } else if peers.peers.isEmpty {
                Spacer(minLength: 0)
                Pulse(size: Theme.size(250)) {
                    Image(systemName: "iphone.gen3").font(.system(size: Theme.size(64), weight: .semibold))
                }
                Text("On the other iPhone, open Barq and tap Receive")
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16)], spacing: 24) {
                        ForEach(peers.peers) { peer in
                            Button {
                                Haptics.tap()
                                TransferCenter.shared.send(selection.take(), to: peer)
                            } label: {
                                VStack(spacing: 12) {
                                    Avatar(name: peer.name, size: 120)
                                    Text(peer.name).font(.system(size: 22, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                                }
                                .foregroundStyle(Theme.ink)
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.top, 20)
                }
                .scrollBounceBehavior(.basedOnSize)
                Text("Tap the person").font(.system(size: 22, weight: .bold))
            }
            Spacer(minLength: 0)
            BigButton(title: "It’s an Android phone", symbol: "qrcode.viewfinder", filled: false) { flow.go(.android) }
        }
        .padding(20)
    }
}

/// This phone is ready. Nothing to do here but wait.
struct ReceiveView: View {
    @EnvironmentObject private var flow: Flow
    @ObservedObject private var peers = PeerService.shared
    @ObservedObject private var settings = BarqSettings.shared

    var body: some View {
        VStack(spacing: 18) {
            ScreenHeader(title: Text("Ready!")) { flow.goHome() }
            Spacer(minLength: 0)
            if peers.localNetworkDenied {
                LocalNetworkWarning()
            } else {
                Pulse(size: Theme.size(290)) { Avatar(name: settings.displayName, size: Theme.size(116)) }
                Text(settings.displayName).font(.system(size: 26, weight: .heavy)).lineLimit(1)
                Text("On the other iPhone, tap Send")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            BigButton(title: "From an Android phone", symbol: "qrcode.viewfinder", filled: false) { flow.go(.android) }
        }
        .padding(20)
    }
}

/// "Ahmad wants to send you 12 photos." Yes or no.
struct IncomingView: View {
    let request: IncomingRequest
    @ObservedObject private var center = TransferCenter.shared

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Avatar(name: request.senderName, size: Theme.size(150))
            Text(request.senderName).font(.system(size: 34, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.6)
            Text("wants to send you").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.muted)
            Pill(text: Format.summary(count: request.files.count, bytes: request.totalBytes,
                                      allMedia: request.files.allSatisfy { FileKind.of(name: $0.name).isMedia }))
            Spacer()
            BigButton(title: "Yes, get it", symbol: "checkmark") { center.answer(accept: true) }
            BigButton(title: "No", filled: false) { center.answer(accept: false) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page.ignoresSafeArea())
    }
}
