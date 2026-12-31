import SahraCore
import SwiftUI

/// Options beside the film, never over all of it, so every change can be seen at once.
struct PlayerPanelHost: View {
    let isWide: Bool
    @Environment(PlayerInterface.self) private var interface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: isWide ? .trailing : .bottom) {
            if let panel = interface.panel {
                Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { interface.closePanel() }.accessibilityHidden(true)
                PanelFrame(panel: panel)
                    .frame(maxWidth: isWide ? 390 : .infinity, maxHeight: isWide ? .infinity : 440)
                    .padding(isWide ? 12 : 10)
                    .transition(reduceMotion ? .opacity : .move(edge: isWide ? .trailing : .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isWide ? .trailing : .bottom)
    }
}

private struct PanelFrame: View {
    let panel: PlayerInterface.Panel
    @Environment(PlayerInterface.self) private var interface

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if panel == .queue || panel == .information {
                    Button { interface.panel = .more } label: { Image(systemName: "chevron.backward").font(.headline).frame(width: 44, height: 44) }.accessibilityLabel("Back")
                }
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { interface.closePanel() } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.bold)).foregroundStyle(.white.opacity(0.7)).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("panel.close")
            }
            .padding(.leading, panel == .queue || panel == .information ? 6 : 22)
            .padding(.trailing, 8)
            .padding(.top, 8)
            switch panel {
            case .subtitles: SubtitlePanel()
            case .audio: AudioPanel()
            case .speed: SpeedPanel()
            case .more: MorePanel()
            case .queue: QueuePanel()
            case .information: InformationPanel()
            }
        }
        .foregroundStyle(.white)
        .background(Color(red: 0.07, green: 0.08, blue: 0.10).opacity(0.72))
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var title: LocalizedStringKey {
        switch panel {
        case .subtitles: "Subtitles"
        case .audio: "Audio"
        case .speed: "Speed"
        case .more: "More"
        case .queue: "Up Next"
        case .information: "About This Video"
        }
    }
}

/// One choice in a panel.
private struct ChoiceRow: View {
    let title: String
    var detail: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundStyle(Theme.Colors.accent).opacity(isSelected ? 1 : 0).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(isSelected ? .semibold : .regular)).lineLimit(2)
                    if let detail, !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(2) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PanelHeading: View {
    let text: LocalizedStringKey
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.55)).padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Subtitles

private struct SubtitlePanel: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(Preferences.self) private var preferences
    @State private var isImporting = false
    @State private var isSearchingByTitle = false
    @State private var title = ""

    var body: some View {
        let subtitles = player.subtitles
        ScrollView {
            VStack(spacing: 0) {
                ChoiceRow(title: String(here: "Off"), isSelected: !subtitles.isOn) { subtitles.select(.off, announce: false) }
                ForEach(subtitles.files) { file in
                    ChoiceRow(title: SubtitleController.label(file), detail: file.language == nil ? nil : file.name, isSelected: subtitles.choice == .file(file.id)) {
                        subtitles.select(.file(file.id), announce: false)
                    }
                    .contextMenu { Button("Delete Subtitle", systemImage: "trash", role: .destructive) { subtitles.delete(file) } }
                }
                ForEach(subtitles.embedded) { track in
                    ChoiceRow(title: SubtitleController.label(track), detail: String(here: "In the video"), isSelected: subtitles.choice == .embedded(track.id)) {
                        subtitles.select(.embedded(track.id), announce: false)
                    }
                }
                online
                actions
                if subtitles.isOn { adjustments }
            }
            .padding(.bottom, 18)
        }
        .scrollIndicators(.hidden)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: MediaTypes.subtitles) { result in
            if case .success(let url) = result { subtitles.add(url) }
        }
        .alert("Search by Title", isPresented: $isSearchingByTitle) {
            TextField("Title", text: $title)
            Button("Search") { subtitles.search(title: title) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var online: some View {
        let subtitles = player.subtitles
        switch subtitles.status {
        case .searching: progress("Looking for subtitles…")
        case .downloading: progress("Getting the subtitle…")
        case .failed(let failure): note(failure)
        case .nothingFound: message("No subtitles found. Try searching by another title.")
        case .needsChoice: message("None of these is a sure match. Pick the one closest to your file.")
        case .idle: EmptyView()
        }
        if !subtitles.results.isEmpty {
            PanelHeading(text: "Found Online")
            ForEach(subtitles.results) { result in
                let isStored = subtitles.files.contains { $0.reference == result.candidate.id }
                if !isStored {
                    ChoiceRow(title: SubtitleController.languageName(result.candidate.language) ?? result.candidate.language,
                              detail: result.candidate.releaseName, isSelected: false) { subtitles.use(result) }
                }
            }
        }
    }

    private var actions: some View {
        let subtitles = player.subtitles
        return VStack(spacing: 0) {
            Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5).padding(.horizontal, 22).padding(.vertical, 8)
            languageMenu
            if subtitles.canSearchOnline {
                action("Find Online", "magnifyingglass") { subtitles.search() }
                action("Search by Title", "character.cursor.ibeam") {
                    title = player.item?.headline ?? ""
                    isSearchingByTitle = true
                }
            }
            action("Choose a File", "doc.badge.plus") { isImporting = true }
            if !subtitles.canSearchOnline, subtitles.files.isEmpty, subtitles.embedded.isEmpty {
                message("Online subtitles need a key. Add one in Settings, under Subtitles.")
            }
            if subtitles.files.count + (subtitles.supportsTwoEmbedded ? subtitles.embedded.count : 0) > 1 || (subtitles.isOn && !subtitles.files.isEmpty) { secondMenu }
        }
    }

    private var languageMenu: some View {
        @Bindable var preferences = preferences
        return Menu {
            LanguagePicker(title: "Main Language", none: "Same as Device", selection: $preferences.subtitles.primaryLanguage)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe").frame(width: 20)
                Text("Main Language")
                Spacer()
                Text(preferences.subtitles.languages.first.flatMap(SubtitleController.languageName) ?? "").foregroundStyle(.white.opacity(0.7))
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.white.opacity(0.5))
            }
            .foregroundStyle(Theme.Colors.accent)
            .padding(.horizontal, 18).frame(minHeight: 50).contentShape(Rectangle())
        }
        .onChange(of: preferences.subtitles.primaryLanguage) { player.subtitles.languageChanged() }
    }

    private var secondMenu: some View {
        let subtitles = player.subtitles
        return Menu {
            Picker("Second Subtitle", selection: Binding(get: { subtitles.secondChoice }, set: { subtitles.selectSecond($0) })) {
                Text("Off").tag(SubtitleChoice.off)
                ForEach(subtitles.files) { Text(SubtitleController.label($0)).tag(SubtitleChoice.file($0.id)) }
                if subtitles.supportsTwoEmbedded { ForEach(subtitles.embedded) { Text(SubtitleController.label($0)).tag(SubtitleChoice.embedded($0.id)) } }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "text.below.photo").frame(width: 20)
                Text("Second Subtitle")
                Spacer()
                Text(subtitles.name(of: subtitles.secondChoice) ?? String(here: "Off")).foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 18).frame(minHeight: 50).contentShape(Rectangle())
        }
    }

    private var adjustments: some View {
        @Bindable var preferences = preferences
        return VStack(spacing: 14) {
            PanelHeading(text: "Timing").padding(.horizontal, -18)
            OffsetControl()
            PanelHeading(text: "Text Size").padding(.horizontal, -18)
            HStack(spacing: 14) {
                Image(systemName: "textformat.size.smaller").accessibilityHidden(true)
                Slider(value: $preferences.subtitles.size, in: 0.6...2, step: 0.1) { Text("Text Size") }
                Image(systemName: "textformat.size.larger").accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 18)
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 20)
                Text(title)
                Spacer()
            }
            .foregroundStyle(Theme.Colors.accent)
            .padding(.horizontal, 18).frame(minHeight: 50).contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
    }

    private func progress(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            ProgressView().tint(.white)
            Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.75))
            Spacer()
        }
        .padding(.horizontal, 20).frame(minHeight: 50)
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.75)).padding(.horizontal, 22).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ failure: SubtitleService.Failure) -> some View {
        switch failure {
        case .notConfigured: message("Online subtitles need a key. Add one in Settings, under Subtitles.")
        case .offline: message("You’re offline. Subtitles you already have still work.")
        case .limitReached: message("The daily limit is reached. Try again tomorrow, or add a file.")
        case .unavailable: message("The subtitle service isn’t answering. Try again in a moment.")
        }
    }
}

/// Moves the lines earlier or later while the film goes on.
private struct OffsetControl: View {
    @Environment(PlaybackCenter.self) private var player

    var body: some View {
        let offset = player.subtitles.offset
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                step(-0.5, "−0.5")
                step(-0.1, "−0.1")
                Button { player.subtitles.setOffset(0) } label: {
                    Text(offset == 0 ? "0 s" : "\(offset > 0 ? "+" : "−")\(abs(offset).formatted(.number.precision(.fractionLength(1)))) s")
                        .font(.headline).monospacedDigit().contentTransition(.numericText()).frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityLabel("Delay")
                .accessibilityValue(Text("\(offset.formatted()) seconds"))
                .accessibilityHint("Resets to zero")
                step(0.1, "+0.1")
                step(0.5, "+0.5")
            }
            Text(offset == 0 ? "Lines too early? Press plus. Too late? Press minus." : "Saved for this video.")
                .font(.footnote).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
        }
        .animation(Motion.quick, value: offset)
        .sensoryFeedback(.selection, trigger: offset)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func step(_ amount: Double, _ label: String) -> some View {
        Button { player.subtitles.setOffset(player.subtitles.offset + amount) } label: {
            Text(label).font(.subheadline.weight(.semibold)).monospacedDigit().frame(width: 56, height: 44).background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.93))
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(amount > 0 ? Text("Later by \(abs(amount).formatted()) seconds") : Text("Earlier by \(abs(amount).formatted()) seconds"))
    }
}

// MARK: - Audio and speed

private struct AudioPanel: View {
    @Environment(PlaybackCenter.self) private var player

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if player.audioTracks.isEmpty {
                    Text("This video has no sound.").foregroundStyle(.white.opacity(0.7)).padding(24)
                }
                ForEach(Array(player.audioTracks.enumerated()), id: \.element.id) { index, track in
                    let name = track.name.isEmpty || track.language == nil ? nil : track.name
                    ChoiceRow(title: PlaybackCenter.label(track, index: index), detail: [name, track.detail].compactMap { $0 }.joined(separator: " · "),
                              isSelected: track.id == player.selectedAudioTrack) { player.selectAudioTrack(track) }
                }
                Toggle(isOn: Binding(get: { player.isSoundOnly }, set: { player.setSoundOnly($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sound Only")
                        Text("Hides the picture and saves battery").font(.footnote).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .padding(.horizontal, 22).padding(.top, 14).frame(minHeight: 60)
            }
            .padding(.bottom, 18)
        }
    }
}

private struct SpeedPanel: View {
    @Environment(PlaybackCenter.self) private var player

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(PlaybackSpeed.all, id: \.self) { speed in
                    ChoiceRow(title: speed == 1 ? String(here: "Normal") : "\(speed.formatted())×", isSelected: player.speed == speed) { player.setSpeed(speed) }
                }
            }
            .padding(.bottom, 18)
        }
    }
}

// MARK: - More

private struct MorePanel: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(PlayerInterface.self) private var interface

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SleepTimerMenu { row("Sleep Timer", "moon.zzz", value: SleepTimerMenu<EmptyView>.summary(player)) }
                link("Up Next", "list.bullet", value: player.queue.upcoming.isEmpty ? nil : player.queue.upcoming.count.formatted()) { interface.panel = .queue }
                link(loopTitle, "repeat", value: loopValue, isOn: player.loop.start != nil) { player.markLoop() }
                HStack(spacing: 12) {
                    Image(systemName: "film").frame(width: 24)
                    Text("Frame by Frame")
                    Spacer()
                    stepButton("chevron.left", "Previous Frame", -1)
                    stepButton("chevron.right", "Next Frame", 1)
                }
                .padding(.horizontal, 20).frame(minHeight: 54)
                .environment(\.layoutDirection, .leftToRight)
                link("Start from the Beginning", "arrow.counterclockwise") { player.seek(to: 0); interface.closePanel() }
                link("About This Video", "info.circle") { interface.panel = .information }
            }
            .padding(.bottom, 18)
        }
    }

    private var loopTitle: LocalizedStringKey {
        player.loop.isComplete ? "Stop Repeating" : player.loop.start != nil ? "Repeat until Here" : "Repeat from Here"
    }

    private var loopValue: String? {
        guard let start = player.loop.start else { return nil }
        return TimeText.clock(start) + " – " + (player.loop.end.map { TimeText.clock($0) } ?? "…")
    }

    private func stepButton(_ symbol: String, _ label: LocalizedStringKey, _ frames: Int) -> some View {
        Button { player.stepFrame(frames) } label: {
            Image(systemName: symbol).font(.headline).frame(width: 52, height: 44).background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.93))
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    private func link(_ title: LocalizedStringKey, _ symbol: String, value: String? = nil, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { row(title, symbol, value: value, isOn: isOn) }.buttonStyle(PressableStyle(scale: 0.99))
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, value: String? = nil, isOn: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24)
            Text(title)
            Spacer()
            if let value { Text(value).font(.subheadline).foregroundStyle(.white.opacity(0.6)).monospacedDigit() }
        }
        .foregroundStyle(isOn ? Theme.Colors.accent : .white)
        .padding(.horizontal, 20).frame(minHeight: 54).contentShape(Rectangle())
    }
}

struct SleepTimerMenu<Label: View>: View {
    @ViewBuilder var label: Label
    @Environment(PlaybackCenter.self) private var player

    var body: some View {
        Menu {
            Picker("Sleep Timer", selection: Binding(get: { player.sleepTimer }, set: { player.setSleepTimer($0) })) {
                Text("Off").tag(SleepTimer?.none)
                ForEach([15, 30, 45, 60, 90], id: \.self) { Text("\($0) minutes").tag(SleepTimer?.some(.minutes($0))) }
                Text("When This Ends").tag(SleepTimer?.some(.endOfTitle))
            }
        } label: { label }
    }

    static func summary(_ player: PlaybackCenter) -> String? {
        if player.sleepTimer == .endOfTitle { return String(here: "When This Ends") }
        return player.sleepDate.map { $0.formatted(date: .omitted, time: .shortened) }
    }
}

struct QueuePanel: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let upcoming = player.queue.upcoming.compactMap { library.item($0) }
        if upcoming.isEmpty {
            Text("Nothing is waiting. Touch and hold a title in your library, then choose Add to Queue.")
                .font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding(28).frame(maxHeight: .infinity, alignment: .top)
        } else {
            List {
                ForEach(upcoming) { item in
                    Button { player.jump(to: item) } label: {
                        HStack(spacing: 12) {
                            Artwork(item: item, pixels: 120).frame(width: item.isAudio ? 44 : 72, height: 44).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.headline).font(.body).foregroundStyle(.white).lineLimit(1)
                                if let caption = item.caption { Text(caption).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
                            }
                        }
                    }
                }
                .onMove { player.moveUpcoming(from: $0, to: $1) }
                .onDelete { offsets in offsets.map { upcoming[$0].id }.forEach { player.removeFromQueue($0) } }
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(.white.opacity(0.12))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
        }
    }
}

private struct InformationPanel: View {
    @Environment(PlaybackCenter.self) private var player
    @Environment(Preferences.self) private var preferences

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let item = player.item { ForEach(MediaDetails.rows(for: item), id: \.0) { DetailRow(name: $0.0, value: $0.1) } }
                if preferences.playback.showsDetails {
                    PanelHeading(text: "Playback")
                    DetailRow(name: String(here: "Player"), value: player.engineKind == .apple ? "AVFoundation" : "FFmpeg + VideoToolbox")
                    if let start = player.metrics.timeToFirstFrame { DetailRow(name: String(here: "First picture after"), value: "\(start.formatted(.number.precision(.fractionLength(2)))) s") }
                    if let seek = player.metrics.lastSeek { DetailRow(name: String(here: "Last jump took"), value: "\(seek.formatted(.number.precision(.fractionLength(2)))) s") }
                    DetailRow(name: String(here: "Interruptions"), value: player.metrics.stalls.formatted())
                    if let dropped = player.metrics.droppedFrames { DetailRow(name: String(here: "Skipped frames"), value: dropped.formatted()) }
                }
            }
            .padding(.bottom, 18)
        }
    }
}

struct DetailRow: View {
    let name: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).opacity(0.65)
            Spacer(minLength: 16)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.subheadline).padding(.horizontal, 22).padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}

/// Facts about a file, in words people know where there are any.
enum MediaDetails {
    static func rows(for item: MediaItem) -> [(String, String)] {
        var rows: [(String, String)] = []
        if item.duration > 0 { rows.append((String(here: "Length"), TimeText.clock(item.duration))) }
        if item.width > 0 { rows.append((String(here: "Picture"), "\(quality(item)) · \(item.width) × \(item.height)")) }
        if item.frameRate > 1 { rows.append((String(here: "Frames per second"), item.frameRate.formatted(.number.precision(.fractionLength(0...3))))) }
        if let range = item.dynamicRange { rows.append((String(here: "Color range"), range)) }
        if let codec = item.videoCodec { rows.append((String(here: "Video format"), codec)) }
        if item.container != .unknown { rows.append((String(here: "File type"), item.container.displayName)) }
        if !item.audioTracks.isEmpty { rows.append((String(here: "Sound"), item.audioTracks.map(track).joined(separator: "\n"))) }
        if !item.subtitleTracks.isEmpty { rows.append((String(here: "Subtitles inside"), item.subtitleTracks.map(track).joined(separator: "\n"))) }
        if item.fileSize > 0 { rows.append((String(here: "Size"), item.fileSize.formatted(.byteCount(style: .file)))) }
        rows.append((String(here: "File name"), item.fileName))
        rows.append((String(here: "Added"), item.addedAt.formatted(date: .abbreviated, time: .omitted)))
        return rows
    }

    private static func quality(_ item: MediaItem) -> String {
        switch max(item.height, item.width * 9 / 16) {
        case 2000...: "4K"
        case 1400...: "1440p"
        case 1000...: "1080p"
        case 700...: "720p"
        default: "SD"
        }
    }

    private static func track(_ track: TrackFact) -> String {
        let channels = track.channels.flatMap { [1: "Mono", 2: "Stereo", 6: "5.1", 8: "7.1"][$0] }
        return [track.language.flatMap(SubtitleController.languageName) ?? (track.name.isEmpty ? nil : track.name), track.codec, channels]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
