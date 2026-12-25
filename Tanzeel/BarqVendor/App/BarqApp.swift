import SwiftUI
import UIKit

enum AppLinks {
    static let help = URL(string: "https://tanzeelapp.surge.sh/support.html")!
    static let privacy = URL(string: "https://tanzeelapp.surge.sh/privacy.html")!
}

/// Which screen is showing. One screen at a time, always one tap from home.
@MainActor
final class Flow: ObservableObject {
    enum Screen: Equatable { case home, sendWhat, sendWho, receive, android, linked, web }

    @Published private(set) var screen = Screen.home
    let selection = SendSelection()

    /// What is really on the glass. Every screen says so itself when it appears.
    fileprivate var showing = Screen.home

    func go(_ next: Screen) {
        withAnimation(.snappy(duration: 0.28)) { screen = next }
        guard showing != next else { return }
        Task {
            // SwiftUI now and then forgets to draw the next screen, mostly when Apple's file or photo picker
            // has only just closed. The files were ready, but the person still saw the old screen.
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard screen == next, showing != next else { return }
                ConnectionLog.add("screen: \(next) did not appear, drawing again")
                redraw += 1
            }
        }
    }

    /// Goes up when the screens have to be drawn again.
    @Published private(set) var redraw = 0

    func goHome() {
        AndroidLink.shared.disconnect()
        WebShareCenter.shared.stop()
        selection.clear()
        go(.home)
    }
}

struct BarqRootView: View {
    @ObservedObject var flow: Flow
    @ObservedObject private var settings = BarqSettings.shared
    @ObservedObject private var center = TransferCenter.shared
    @ObservedObject private var android = AndroidLink.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasAway = false
    @State private var splashing = BarqRootView.startsWithSplash

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            if !settings.onboarded {
                WelcomeView().transition(.opacity)
            } else {
                screen.transition(.opacity)
                if center.active != nil {
                    TransferView().transition(.move(edge: .bottom).combined(with: .opacity)).zIndex(1)
                }
                if let request = center.incoming {
                    IncomingView(request: request)
                        .onAppear {
                            ConnectionLog.add("receive: the question is on the screen")
                            center.shownQuestion = request.id
                        }
                        .id("\(request.id) \(center.redraw)")
                        .transition(.opacity).zIndex(2)
                }
            }
            if splashing {
                SplashView { splashing = false }.zIndex(3)
            }
        }
        .environmentObject(flow)
        .animation(.snappy(duration: 0.3), value: center.active == nil)
        .animation(.snappy(duration: 0.3), value: center.incoming)
        .animation(.snappy(duration: 0.3), value: settings.onboarded)
        .animation(.snappy(duration: 0.3), value: settings.sawIntro)
        // The first pages are black in every mode, so the clock at the top has to be white.
        .preferredColorScheme(settings.onboarded || settings.sawIntro ? nil : .dark)
        .statusBarHidden(splashing)
        .onChange(of: flow.screen) { _, _ in updateRadio() }
        .onChange(of: center.active == nil) { _, _ in updateRadio() }
        .onChange(of: center.active?.isFinal) { _, _ in updateRadio() }
        .onChange(of: center.active?.delivered) { _, _ in updateRadio() }
        .onChange(of: scenePhase) { _, phase in
            updateRadio()
            if phase == .background { wasAway = true }
            if phase == .active, wasAway {
                wasAway = false
                PeerService.shared.refresh()
                if !center.isBusy { android.refresh() }
                WebShareCenter.shared.refresh()
            }
        }
        .onChange(of: android.state) { _, state in androidChanged(state) }
        .onAppear {
            updateRadio()
            #if DEBUG
            Demo.apply(to: flow)
            AutoTest.run(flow)
            #endif
        }
        .alert(Text("This iPhone is full"),
               isPresented: Binding(get: { center.notice != nil }, set: { if !$0 { center.notice = nil } })) {
            Button("OK", role: .cancel) { center.notice = nil }
        } message: {
            Text(center.notice ?? "")
        }
    }

    @ViewBuilder
    private var screen: some View {
        let now = flow.screen
        Group {
            switch now {
            case .home: HomeView()
            case .sendWhat: SendWhatView(selection: flow.selection)
            case .sendWho: SendWhoView(selection: flow.selection)
            case .receive: ReceiveView()
            case .android: AndroidView()
            case .linked: LinkedView(selection: flow.selection)
            case .web: WebShareView(selection: flow.selection)
            }
        }
        .onAppear {
            ConnectionLog.add("screen: \(now)")
            flow.showing = now
        }
        // A new number makes it a new view, so that it cannot be forgotten twice.
        .id("\(now) \(flow.redraw)")
    }

    /// Turns Apple's direct link on only where two iPhones need it. It slows every other kind of Wi-Fi.
    private func updateRadio() {
        UIApplication.shared.isIdleTimerDisabled = flow.screen != .home || center.active != nil
        #if DEBUG
        if Demo.isOn { return }
        #endif
        let peers = PeerService.shared
        if let active = center.active, !active.isAndroid, !active.isFinal || active.direction == .sent {
            // A receiver must stay reachable so the sender can come back after a drop. A sender keeps looking
            // until the other iPhone has answered, because the address it knows may be an old one.
            peers.set(active.direction == .received ? .receive : active.phase == .waiting && !active.delivered ? .send : .off)
        } else if scenePhase == .background || android.isActive {
            peers.set(.off)
        } else {
            switch flow.screen {
            case .receive: peers.set(.receive)
            case .sendWho: peers.set(.send)
            default: peers.set(.off)
            }
        }
    }

    private func androidChanged(_ state: AndroidLink.State) {
        updateRadio()
        switch state {
        case .linked where flow.screen == .android:
            flow.go(.linked)
            let files = flow.selection.take()
            if !files.isEmpty { center.sendToAndroid(files) }
        case .failed where flow.screen == .linked, .blocked where flow.screen == .linked:
            flow.go(.android)
        case .idle where flow.screen == .linked && center.active == nil:
            flow.go(.home)
        default:
            break
        }
    }

    private static var startsWithSplash: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "nosplash") || AutoTest.role != nil { return false }
        if Demo.isOn { return Demo.name?.hasPrefix("splash") == true }
        #endif
        return BarqHost.shared.playsSplash
    }

    private func open(_ url: URL) {
        // Somebody tapped a file or a code: straight to it.
        splashing = false
        if let code = AndroidCode(url.absoluteString) {
            flow.go(.android)
            android.connect(code)
            return
        }
        // A file shared into Barq from another app.
        guard url.isFileURL, !center.isBusy else { return }
        center.dismissActive()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        flow.selection.clear()
        if flow.selection.addShared(url) { flow.go(.sendWho) }
    }
}
