import SahraCore
import SwiftData
import SwiftUI

struct SettingsScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    link("Playback", "play.circle") { PlaybackSettings() }
                    link("Subtitles", "captions.bubble") { SubtitleSettings() }
                    link("Audio", "waveform") { AudioSettings() }
                }
                Section {
                    link("Appearance", "circle.lefthalf.filled") { AppearanceSettings() }
                    link("Library", "rectangle.stack") { LibrarySettings() }
                    link("Storage", "internaldrive") { StorageSettings() }
                }
                Section {
                    link("Privacy", "hand.raised") { PrivacySettings() }
                    link("About", "info.circle") { AboutSettings() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() }.accessibilityIdentifier("settings.done") } }
        }
    }

    private func link(_ title: LocalizedStringKey, _ symbol: String, @ViewBuilder destination: @escaping () -> some View) -> some View {
        NavigationLink {
            destination().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        } label: {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(Theme.Colors.accent) }
        }
    }
}

private struct PlaybackSettings: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Toggle("Continue Where I Stopped", isOn: $preferences.playback.resumes)
                Toggle("Play the Next Episode", isOn: $preferences.playback.playsNextAutomatically)
                Picker("Skip Buttons", selection: $preferences.playback.skipSeconds) {
                    ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }
            Section {
                Toggle("Picture in Picture", isOn: $preferences.playback.startsPictureInPicture)
                Toggle("Keep Playing in the Background", isOn: $preferences.playback.continuesInBackground)
            } footer: { Text("Picture in Picture opens on its own when you leave Merula during a video.") }
            Section("Gestures") {
                Picker("Swipe to Seek", selection: $preferences.playback.seekSensitivity) {
                    Text("Slow").tag(0.6)
                    Text("Normal").tag(1.0)
                    Text("Fast").tag(1.6)
                }
                Toggle("Hold for Double Speed", isOn: $preferences.playback.longPressBoosts)
            }
            Section {
                Toggle("Remember Playback Speed", isOn: $preferences.playback.remembersSpeed)
                Toggle("Show Playback Details", isOn: $preferences.playback.showsDetails)
            } header: { Text("Advanced") } footer: { Text("Details appear in the player under More, then About This Video.") }
        }
    }
}

struct LanguagePicker: View {
    let title: LocalizedStringKey
    let none: LocalizedStringKey
    @Binding var selection: String

    private static let common = ["ar", "en", "fr", "es", "de"]
    private static let more = ["bg", "cs", "da", "el", "fa", "fi", "he", "hi", "hr", "hu", "id", "it", "ja", "ko", "ms", "nb", "nl", "pl", "pt", "ro", "ru", "sr", "sv", "th", "tr", "uk", "ur", "vi", "zh"]

    var body: some View {
        Picker(title, selection: $selection) {
            Text(none).tag("")
            Section { ForEach(Self.common, id: \.self) { Text(SubtitleController.languageName($0) ?? $0).tag($0) } }
            Section { ForEach(Self.more, id: \.self) { Text(SubtitleController.languageName($0) ?? $0).tag($0) } }
        }
    }
}

private struct SubtitleSettings: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                CaptionPreview(style: preferences.subtitles).listRowInsets(EdgeInsets())
            }
            Section {
                LanguagePicker(title: "Main Language", none: "Same as Device", selection: $preferences.subtitles.primaryLanguage)
                LanguagePicker(title: "If Not Available", none: "None", selection: $preferences.subtitles.secondaryLanguage)
                Toggle("Turn On Automatically", isOn: $preferences.subtitles.turnsOnAutomatically)
            } footer: {
                Text("When a film opens, Merula looks for the main language in the video, next to it and then online.")
            }
            Section("Look") {
                HStack {
                    Text("Size")
                    Slider(value: $preferences.subtitles.size, in: 0.6...2, step: 0.1) { Text("Size") }
                }
                Picker("Color", selection: $preferences.subtitles.tint) {
                    ForEach(CaptionTint.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Bold", isOn: $preferences.subtitles.isBold)
                HStack {
                    Text("Background")
                    Slider(value: $preferences.subtitles.backgroundOpacity, in: 0...0.9, step: 0.1) { Text("Background") }
                }
                HStack {
                    Text("Height")
                    Slider(value: $preferences.subtitles.height, in: 0.02...0.4) { Text("Height") }
                }
            }
            Section {
                Toggle("Find Subtitles Online", isOn: $preferences.subtitles.searchesOnline)
                NavigationLink("Subtitle Services") { SubtitleServices().navigationTitle("Subtitle Services").navigationBarTitleDisplayMode(.inline) }
            } header: { Text("Online") } footer: {
                Text("For films and series, Merula sends the title and a short fingerprint of the file to the subtitle service. Never the video itself.")
            }
        }
    }
}

extension CaptionTint {
    var title: LocalizedStringKey {
        switch self {
        case .white: "White"
        case .yellow: "Yellow"
        case .cream: "Cream"
        case .blue: "Light Blue"
        }
    }
}

private struct CaptionPreview: View {
    let style: SubtitlePreferences

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.20, blue: 0.27), Color(red: 0.42, green: 0.33, blue: 0.27)], startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(red: 0.97, green: 0.80, blue: 0.55)).frame(width: 70).blur(radius: 1).offset(x: 70, y: -66).accessibilityHidden(true)
            CaptionLabel(runs: [CaptionRun(String(here: "See you tonight?"))], size: 20 * style.size, style: style)
                .padding(.bottom, max(10, 150 * style.height))
        }
        .frame(height: 170)
        .clipped()
    }
}

private struct SubtitleServices: View {
    @State private var openSubtitles = ServiceKey.openSubtitles.personal ?? ""
    @State private var subDL = ServiceKey.subDL.personal ?? ""
    @State private var user = ""
    @State private var password = ""
    @State private var signedIn = OpenSubtitlesProvider.signedInUser
    @State private var isWorking = false
    @State private var failure: LocalizedStringKey?

    var body: some View {
        Form {
            Section {
                SecureField("OpenSubtitles key", text: $openSubtitles).onChange(of: openSubtitles) { _, new in Keychain.write(new.trimmingCharacters(in: .whitespacesAndNewlines), ServiceKey.openSubtitles.rawValue) }
                SecureField("SubDL key", text: $subDL).onChange(of: subDL) { _, new in Keychain.write(new.trimmingCharacters(in: .whitespacesAndNewlines), ServiceKey.subDL.rawValue) }
            } header: { Text("Your Own Keys") } footer: { Text("Optional. Free keys come from opensubtitles.com and subdl.com. They stay in this device’s Keychain.") }
            if ServiceKey.openSubtitles.value != nil {
                Section {
                    if let signedIn {
                        LabeledContent("Signed in", value: signedIn)
                        Button("Sign Out", role: .destructive) {
                            OpenSubtitlesProvider.signOut()
                            self.signedIn = nil
                        }
                    } else {
                        TextField("User name", text: $user).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                        Button { signIn() } label: { if isWorking { ProgressView() } else { Text("Sign In") } }.disabled(user.isEmpty || password.isEmpty || isWorking)
                        if let failure { Text(failure).foregroundStyle(Theme.Colors.error) }
                    }
                } header: { Text("OpenSubtitles Account") } footer: { Text("A free account allows more subtitles each day. Your password isn’t stored.") }
            }
        }
        .textInputAutocapitalization(.never)
    }

    private func signIn() {
        isWorking = true
        failure = nil
        Task {
            do {
                try await OpenSubtitlesProvider.signIn(user: user, password: password)
                signedIn = OpenSubtitlesProvider.signedInUser
            } catch WebError.unauthorized {
                failure = "The user name or password isn’t right."
            } catch {
                failure = "Couldn’t reach OpenSubtitles. Try again."
            }
            password = ""
            isWorking = false
        }
    }
}

private struct AudioSettings: View {
    @Environment(Preferences.self) private var preferences
    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                LanguagePicker(title: "Preferred Language", none: "Original", selection: $preferences.audio.language)
            } footer: { Text("Used when a video has more than one sound track. A track you pick in the player is remembered for that video.") }
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(Preferences.self) private var preferences
    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Picker("Appearance", selection: $preferences.appearance) {
                Text("Same as Device").tag(AppAppearance.system)
                Text("Light").tag(AppAppearance.light)
                Text("Dark").tag(AppAppearance.dark)
            }
            .pickerStyle(.inline).labelsHidden()
        }
    }
}

private struct LibrarySettings: View {
    @Environment(Preferences.self) private var preferences
    @Environment(LibraryStore.self) private var library
    @Query(sort: \LinkedFolder.name) private var folders: [LinkedFolder]

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            if ServiceKey.tmdb.value != nil {
                Section {
                    Toggle("Find Artwork Online", isOn: $preferences.library.findsArtworkOnline)
                } footer: { Text("Sends the title of a film or series to TMDB to get its picture and description.") }
            }
            Section {
                if folders.isEmpty { Text("No folders yet").foregroundStyle(Theme.Colors.secondaryText) }
                ForEach(folders) { Label($0.name, systemImage: "folder") }
                    .onDelete { offsets in offsets.map { folders[$0] }.forEach { library.unlink($0) } }
            } header: { Text("Folders") } footer: { Text("Removing a folder never deletes its files.") }
            Section { Button("Look for New Files") { library.refresh() } }
        }
    }
}

private struct StorageSettings: View {
    @Environment(LibraryStore.self) private var library
    @State private var sizes: (videos: Int64, artwork: Int64, subtitles: Int64, free: Int64)?

    var body: some View {
        Form {
            Section {
                row("Files in Merula’s Folder", sizes?.videos)
                row("Artwork", sizes?.artwork)
                row("Subtitles", sizes?.subtitles)
                row("Free Space", sizes?.free)
            } footer: { Text("Videos you add from other places aren’t copied, so they don’t count here.") }
            Section {
                Button("Make Artwork Again") {
                    for item in library.items() {
                        ArtworkStore.shared.remove(item.id)
                        item.hasArtwork = false
                        item.isInspected = false
                        item.onlineArtworkChecked = false
                    }
                    library.save()
                    library.refresh()
                    Task { sizes = await Self.measure() }
                }
            } footer: { Text("Clears the saved pictures and creates fresh ones.") }
        }
        .task { sizes = await Self.measure() }
    }

    private func row(_ title: LocalizedStringKey, _ size: Int64?) -> some View {
        LabeledContent(title) { if let size { Text(size, format: .byteCount(style: .file)) } else { ProgressView() } }
    }

    @concurrent
    private nonisolated static func measure() async -> (videos: Int64, artwork: Int64, subtitles: Int64, free: Int64) {
        let free = try? AppFolders.own.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return (AppFolders.size(of: AppFolders.own), AppFolders.size(of: AppFolders.artwork), AppFolders.size(of: AppFolders.subtitles), free ?? 0)
    }
}

private struct PrivacySettings: View {
    @Environment(LibraryStore.self) private var library
    @State private var isClearing = false

    var body: some View {
        Form {
            Section {
                point("iphone", "Everything stays on your device. There’s no account, no ads and no tracking.")
                point("captions.bubble", "Finding subtitles sends a title and a file fingerprint, only if you leave it on.")
                point("film", "Your videos are never uploaded.")
                Link(destination: AppLinks.privacy) { Label("Privacy Policy", systemImage: "arrow.up.forward").foregroundStyle(Theme.Colors.accent) }
            }
            Section {
                Button("Clear Watch History", role: .destructive) { isClearing = true }
            } footer: { Text("Forgets what you played and where you stopped. Your library stays.") }
        }
        .confirmationDialog("Clear your watch history?", isPresented: $isClearing, titleVisibility: .visible) {
            Button("Clear Watch History", role: .destructive) { library.clearHistory() }
        } message: { Text("Every video will start from the beginning. This can’t be undone.") }
    }

    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(Theme.Colors.accent) }.padding(.vertical, 4)
    }
}

/// Pages on the web. The site lives in the `site` folder of the repository.
nonisolated enum AppLinks {
    static let site = URL(string: "https://mustafanabilios.github.io/Merula/")!
    static let privacy = URL(string: "https://tanzeelapp.surge.sh/privacy.html")!
    static let support = URL(string: "https://tanzeelapp.surge.sh/support.html")!
}

private struct AboutSettings: View {
    @Environment(Preferences.self) private var preferences
    @Environment(AppModel.self) private var model

    /// The introduction covers the whole app, so the settings have to go first.
    private func dismissAll() { model.sheet = nil }

    private func external(_ title: LocalizedStringKey, _ symbol: String, _ url: URL) -> some View {
        Link(destination: url) {
            HStack {
                Label { Text(title).foregroundStyle(Theme.Colors.primaryText) } icon: { Image(systemName: symbol).foregroundStyle(Theme.Colors.accent) }
                Spacer()
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.Colors.secondaryText).accessibilityHidden(true)
            }
        }
    }

    private var version: String { MerulaInfo.version }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    MerulaMark(isAlive: true).frame(width: 128).padding(.top, 8)
                    WordmarkView().frame(height: 48)
                    Text("Version \(version)").font(.footnote).foregroundStyle(Theme.Colors.secondaryText)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            Section {
                external("Website", "globe", AppLinks.site)
                external("Help and Contact", "questionmark.circle", AppLinks.support)
                external("Privacy Policy", "hand.raised", AppLinks.privacy)
            }
            Section { NavigationLink("Acknowledgements") { Acknowledgements().navigationTitle("Acknowledgements").navigationBarTitleDisplayMode(.inline) } }
        }
    }
}

/// Licence notices, read from the text file that ships with the app.
private struct Acknowledgements: View {
    private var text: String {
        Bundle.module.url(forResource: "Acknowledgements", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    var body: some View {
        ScrollView { Text(text).font(.footnote).textSelection(.enabled).padding().frame(maxWidth: .infinity, alignment: .leading) }
            .environment(\.layoutDirection, .leftToRight)
            .screenBackground()
    }
}
