import SahraCore
import SwiftUI

struct AddLinkSheet: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var isWrong = false
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://", text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.URL)
                        .submitLabel(.go).focused($isFocused).onSubmit(open)
                        .environment(\.layoutDirection, .leftToRight)
                    PasteButton(payloadType: String.self) { @Sendable texts in
                        let text = texts.first ?? ""
                        Task { @MainActor in link = text }
                    }
                } footer: {
                    Text(isWrong ? "This link doesn’t work. Copy the whole address of the video, starting with https://" : "The direct address of a video or a stream you’re allowed to watch.")
                        .foregroundStyle(isWrong ? Theme.Colors.error : Theme.Colors.secondaryText)
                }
            }
            .navigationTitle("Open a Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Play", action: open).disabled(link.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .onAppear { isFocused = true }
            .onChange(of: link) { isWrong = false }
        }
        .presentationDetents([.medium])
    }

    private func open() {
        guard let item = try? library.addLink(link) else { return isWrong = true }
        dismiss()
        player.play(item)
    }
}

struct DetailsSheet: View {
    let id: UUID
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var item: MediaItem?

    var body: some View {
        NavigationStack {
            Group { if let item { DetailsForm(item: item) } }
                .navigationTitle("Details")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        DoneButton { dismiss() }
                    }
                }
        }
        .onAppear { item = library.item(id) }
        // Also when the sheet is swiped away.
        .onDisappear { library.save() }
    }
}

private struct DetailsForm: View {
    @Bindable var item: MediaItem

    var body: some View {
        Form {
            Section {
                TextField("Title", text: $item.title)
                Picker("Kind", selection: Binding(get: { item.kind }, set: { change($0) })) {
                    Text("Movie").tag(MediaKind.movie)
                    Text("TV Episode").tag(MediaKind.episode)
                    Text("Video").tag(MediaKind.video)
                    if item.isAudio { Text("Audio").tag(MediaKind.audio) }
                }
                if item.kind == .episode {
                    TextField("Series", text: Binding(get: { item.seriesName ?? "" }, set: { item.seriesName = $0.isEmpty ? nil : $0 }))
                    Stepper("Season \(item.season ?? 1)", value: Binding(get: { item.season ?? 1 }, set: { item.season = $0 }), in: 0...99)
                    Stepper("Episode \(item.episode ?? 1)", value: Binding(get: { item.episode ?? 1 }, set: { item.episode = $0 }), in: 0...999)
                }
            }
            if let overview = item.overview, !overview.isEmpty { Section { Text(overview).font(.subheadline) } }
            Section {
                ForEach(MediaDetails.rows(for: item), id: \.0) { name, value in
                    LabeledContent(name) { Text(value).textSelection(.enabled) }
                }
            }
        }
    }

    private func change(_ kind: MediaKind) {
        item.kind = kind
        if kind == .episode, item.seriesName == nil {
            item.seriesName = item.title
            item.season = item.season ?? 1
            item.episode = item.episode ?? 1
        } else if kind != .episode {
            item.seriesName = nil
            item.season = nil
            item.episode = nil
        }
    }
}
