import SwiftUI

/// Two buttons. That's the whole app.
struct HomeView: View {
    @EnvironmentObject private var flow: Flow
    @State private var sheet: Sheet?

    private enum Sheet: Identifiable {
        case settings, history, tips
        var id: Self { self }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                RoundButton(symbol: "xmark", label: "Close") { BarqHost.shared.close() }
                RoundButton(symbol: "clock", label: "History") { sheet = .history }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                    Text("Barq")
                }
                .font(.system(size: 24, weight: .heavy))
                Spacer()
                RoundButton(symbol: "questionmark", label: "Help") { BarqHost.shared.replayTour() }
                RoundButton(symbol: "gearshape", label: "Settings") { sheet = .settings }
            }
            BarqTiles {
                BigTile(title: "Send", symbol: "arrow.up", filled: true) { flow.go(.sendWhat) }
                BigTile(title: "Receive", symbol: "arrow.down") { flow.go(.receive) }
            }
            Button {
                Haptics.tap()
                sheet = .tips
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "gauge.with.dots.needle.67percent").font(.system(size: 20, weight: .bold))
                    Text("For top speed").font(.system(size: 18, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: Theme.isSmall ? 48 : 56)
                .background(Theme.card, in: Capsule())
            }
            .buttonStyle(PressStyle())
        }
        .padding(20)
        #if DEBUG
        .onAppear { if Demo.name?.hasPrefix("tips") == true { sheet = .tips } }
        #endif
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .settings: BarqSettingsView()
            case .history: HistoryView()
            case .tips: TipsView()
            }
        }
    }
}

/// First launch: one question.
struct WelcomeView: View {
    @ObservedObject private var settings = BarqSettings.shared
    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)) }

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Group {
                if trimmed.isEmpty {
                    Circle().fill(Theme.ink).frame(width: 130, height: 130)
                        .overlay(Image(systemName: "bolt.fill").font(.system(size: 60, weight: .bold)).foregroundStyle(Theme.inverse))
                } else {
                    Avatar(name: trimmed, size: 130)
                }
            }
            Text("What’s your name?")
                .font(.system(size: 34, weight: .heavy))
                .multilineTextAlignment(.center)
            TextField("Your name", text: $name)
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focused)
                .onSubmit(start)
                .padding(18)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            Spacer()
            BigButton(title: "Start", action: start)
                .disabled(trimmed.isEmpty)
                .opacity(trimmed.isEmpty ? 0.3 : 1)
        }
        .padding(24)
        .onAppear { focused = true }
    }

    private func start() {
        guard !trimmed.isEmpty else { return }
        focused = false
        settings.deviceName = trimmed
        settings.onboarded = true
    }
}

struct HistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = TransferCenter.shared

    var body: some View {
        NavigationStack {
            Group {
                if center.history.isEmpty {
                    ContentUnavailableView("Nothing here yet", systemImage: "clock")
                } else {
                    List(center.history) { record in
                        HStack(spacing: 14) {
                            Image(systemName: record.direction == .sent ? "arrow.up" : "arrow.down")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(record.direction == .sent ? Theme.inverse : Theme.ink)
                                .frame(width: 42, height: 42)
                                .background {
                                    if record.direction == .sent { Circle().fill(Theme.ink) } else { Circle().strokeBorder(Theme.ink, lineWidth: 2) }
                                }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.peerName).font(.headline).lineLimit(1)
                                Text(detail(record)).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(record.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(Theme.muted)
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
                ToolbarItem(placement: .cancellationAction) {
                    if !center.history.isEmpty { Button("Clear") { center.clearHistory() } }
                }
            }
        }
    }

    private func detail(_ record: TransferRecord) -> String {
        let summary = Format.summary(count: record.fileCount, bytes: record.totalBytes, allMedia: false)
        return record.succeeded ? summary + " · " + Format.speed(record.averageSpeed) : summary + " · " + BarqL10n.text("Stopped")
    }
}

struct BarqSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = BarqSettings.shared
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Your name") {
                    TextField("Your name", text: $name).submitLabel(.done).onSubmit(save)
                }
                Section {
                    Toggle("Save photos to Photos", isOn: $settings.saveMediaToPhotos)
                    Button("Open received files") { openReceivedFolder() }
                }
                Section {
                    Link("Help", destination: AppLinks.help)
                    Link("Privacy Policy", destination: AppLinks.privacy)
                    LabeledContent("Version", value: Self.version)
                } footer: {
                    Text("No account, no servers. Files go straight from one phone to the other.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(); dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .onAppear { name = settings.deviceName }
        .onDisappear(perform: save)
    }

    private func save() {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30))
        if !trimmed.isEmpty, trimmed != settings.deviceName { settings.deviceName = trimmed }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }
}
