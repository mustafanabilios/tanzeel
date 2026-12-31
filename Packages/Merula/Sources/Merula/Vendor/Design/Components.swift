import SahraCore
import SwiftUI

/// Artwork for a title, or a quiet stand-in that still tells titles apart.
struct Artwork: View {
    let item: MediaItem
    var pixels: CGFloat = 720
    @State private var image: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Rectangle()
            .fill(Theme.Colors.artwork)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else {
                    Image(systemName: item.kind.symbol)
                        .font(.title2)
                        .foregroundStyle(Theme.Colors.secondaryText.opacity(0.7))
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: ArtworkKey(id: item.id, exists: item.hasArtwork, title: item.onlineArtworkChecked)) {
                if let ready = ArtworkStore.shared.cached(item.id, pixels: pixels) { image = ready; return }
                guard item.hasArtwork else { image = nil; return }
                let loaded = await ArtworkStore.shared.image(for: item.id, pixels: pixels)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : Motion.fade) { image = loaded }
            }
    }

    private struct ArtworkKey: Hashable { let id: UUID; let exists: Bool; let title: Bool }
}

extension MediaKind {
    var symbol: String {
        switch self {
        case .movie: "film"
        case .episode: "tv"
        case .video: "video"
        case .audio: "music.note"
        }
    }
}

/// Sits in the middle of the screen while there is room, and scrolls when there is not: landscape phones, large text.
struct CenteredScroll<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content.frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// How far a title was watched.
struct ProgressLine: View {
    let value: Double
    var body: some View {
        Capsule().fill(.white.opacity(0.32))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Theme.Colors.progress).frame(width: max(3, proxy.size.width * value))
                }
            }
            .frame(height: 3)
            .clipShape(Capsule())
            .animation(Motion.standard, value: value)
            // Films run from left to right in every language, as on the player's own bar.
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }
}

extension MediaItem {
    /// "S1 · E4" or the year, whatever places the title.
    var caption: String? {
        if isAudio { return artist }
        if let code = identity.episodeCode { return title == seriesName ? code : "\(code) · \(title)" }
        return year.map { String($0) }
    }

    var remainingText: String {
        let minutes = Int((remaining / 60).rounded(.up))
        let length = Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
        return String(here: "\(length) left")
    }

    var durationText: String? { duration > 0 ? TimeText.clock(duration) : nil }

    /// Everything VoiceOver should say about a cell.
    var spokenLabel: String {
        var parts = [headline]
        if let caption { parts.append(caption) }
        if isInProgress { parts.append(remainingText) } else if duration > 0 {
            parts.append(Duration.seconds(duration.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)))
        }
        if isWatched { parts.append(String(here: "Watched")) }
        if isFavorite { parts.append(String(here: "Favorite")) }
        if isMissing { parts.append(String(here: "File not found")) }
        return parts.joined(separator: ", ")
    }
}

/// The one thing to do next.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.Colors.onAccent)
            .padding(.horizontal, 22)
            .frame(minHeight: 50)
            .background(Theme.Colors.beak, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// Closes a sheet. A symbol, so that iPhone Duo can place it in the bar at its side.
struct DoneButton: View {
    let action: () -> Void
    var body: some View { Button(action: action) { Label("Done", systemImage: "checkmark") }.fontWeight(.semibold) }
}

/// "Adding 3 of 12", above the tab bar.
struct ImportPill: View {
    let progress: LibraryStore.Progress
    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                .progressViewStyle(.circular)
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 1) {
                Text("Adding \(progress.done + 1) of \(progress.total)").font(.subheadline.weight(.medium)).contentTransition(.numericText())
                Text(progress.name).font(.caption).foregroundStyle(Theme.Colors.secondaryText).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .floatingSurface(in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Menu of everything that can be done with a title, shared by every list.
struct ItemActions: ViewModifier {
    let item: MediaItem
    @Environment(AppModel.self) private var model
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackCenter.self) private var player
    @State private var isRemoving = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button { player.playNext(item) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
                Button { player.addToQueue(item) } label: { Label("Add to Queue", systemImage: "text.append") }
                Divider()
                Button {
                    item.isFavorite.toggle()
                    library.save()
                } label: {
                    Label(item.isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: item.isFavorite ? "heart.slash" : "heart")
                }
                if !item.isAudio {
                    Button {
                        item.isWatched.toggle()
                        item.position = 0
                        library.save()
                    } label: {
                        Label(item.isWatched ? "Mark as Not Watched" : "Mark as Watched", systemImage: item.isWatched ? "eye.slash" : "eye")
                    }
                }
                Button { model.sheet = .details(item.id) } label: { Label("Details", systemImage: "info.circle") }
                Divider()
                Button(role: .destructive) { isRemoving = true } label: { Label("Remove", systemImage: "trash") }
            }
            .removalDialog(isPresented: $isRemoving, items: [item])
    }
}

extension View {
    func itemActions(_ item: MediaItem) -> some View { modifier(ItemActions(item: item)) }

    /// Says exactly what happens to the file before anything is removed.
    func removalDialog(isPresented: Binding<Bool>, items: [MediaItem], then: @escaping () -> Void = {}) -> some View {
        modifier(RemovalDialog(isPresented: isPresented, items: items, done: then))
    }
}

private struct RemovalDialog: ViewModifier {
    @Binding var isPresented: Bool
    let items: [MediaItem]
    let done: () -> Void
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackCenter.self) private var player

    private var ownsFiles: Bool { items.contains { $0.isInOwnFolder } }

    func body(content: Content) -> some View {
        content.confirmationDialog(items.count == 1 ? Text("Remove “\(items[0].headline)”?") : Text("Remove \(items.count) titles?"),
                                   isPresented: $isPresented, titleVisibility: .visible) {
            Button("Remove from Library", role: ownsFiles ? nil : .destructive) { remove(deleting: false) }
            if ownsFiles { Button("Delete the File Too", role: .destructive) { remove(deleting: true) } }
        } message: {
            Text(ownsFiles ? "Removing keeps the file in Merula’s folder. Deleting it can’t be undone." : "The original file stays where it is.")
        }
    }

    private func remove(deleting: Bool) {
        player.forget(Set(items.map(\.id)))
        withAnimation(Motion.standard) { library.remove(items, deletingFiles: deleting) }
        done()
    }
}
