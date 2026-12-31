import SahraCore
import SwiftData
import SwiftUI

/// Opens on the film you were watching. Everything else comes after.
struct HomeScreen: View {
    let openSection: (LibrarySection) -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.horizontalSizeClass) private var widthClass
    @Query(sort: \MediaItem.lastPlayedAt, order: .reverse) private var byPlayed: [MediaItem]
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var byAdded: [MediaItem]

    private var watching: [MediaItem] { byPlayed.filter { $0.lastPlayedAt != nil && $0.isInProgress && !$0.isAudio } }
    private var recent: [MediaItem] {
        let shown = Set(watching.map(\.id))
        return Array(byPlayed.filter { $0.lastPlayedAt != nil && !shown.contains($0.id) }.prefix(12))
    }

    var body: some View {
        NavigationStack {
            Group {
                if byAdded.isEmpty { FirstVisit() } else { content }
            }
            .screenBackground()
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    WordmarkView().frame(height: 30)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { Merula.shared.close() } label: { Label("Close", systemImage: "xmark") }.accessibilityIdentifier("merula.close")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }.accessibilityIdentifier("settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    AddMenu { Label("Add", systemImage: "plus") }
                }
            }
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                if let first = watching.first {
                    ContinueHero(item: first)
                    if watching.count > 1 {
                        Shelf(title: "Continue Watching", items: Array(watching.dropFirst().prefix(12)), style: .resume)
                    }
                }
                Shelf(title: "Recently Added", items: Array(byAdded.prefix(16)), style: .plain) { openSection(.recent) }
                let favorites = byAdded.filter(\.isFavorite)
                if !favorites.isEmpty { Shelf(title: "Favorites", items: Array(favorites.prefix(16)), style: .plain) { openSection(.favorites) } }
                if !recent.isEmpty { Shelf(title: "Recently Played", items: recent, style: .plain) }
                LibraryOverview(items: byAdded, open: openSection)
            }
            .padding(.bottom, Theme.Spacing.xl)
        }
        .background(alignment: .top) {
            if let light = watching.first ?? byAdded.first { RoomLight(item: light) }
        }
    }
}

/// The film lights the room: a soft wash of its own colours behind the top of the screen.
private struct RoomLight: View {
    let item: MediaItem
    @State private var image: UIImage?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color.clear
            .frame(height: 520)
            .overlay {
                if let image, !reduceTransparency {
                    Image(uiImage: image).resizable().scaledToFill()
                        .blur(radius: 70, opaque: true)
                        .saturation(1.25)
                        .opacity(scheme == .dark ? 0.42 : 0.28)
                }
            }
            .clipped()
            .mask(LinearGradient(colors: [.black, .black.opacity(0.65), .clear], startPoint: .top, endPoint: .bottom))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: "\(item.id)\(item.hasArtwork)") {
                let loaded = await ArtworkStore.shared.image(for: item.id, pixels: 120)
                withAnimation(.easeInOut(duration: 0.6)) { image = loaded }
            }
    }
}

private struct ContinueHero: View {
    let item: MediaItem
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // A phone on its side has little height, so the film and its name stand next to each other there too.
        let isLow = heightClass == .compact
        Button { player.play(item) } label: {
            if isLow || widthClass == .regular && !typeSize.isAccessibilitySize {
                HStack(alignment: .center, spacing: Theme.Spacing.xl) {
                    picture.frame(maxWidth: isLow ? 340 : 620)
                    details.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    picture
                    details
                }
            }
        }
        .buttonStyle(PressableStyle(scale: 0.985))
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Resume \(item.spokenLabel)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("resume")
        .itemActions(item)
    }

    private var picture: some View {
        Artwork(item: item, pixels: 1280)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .bottom) {
                ProgressLine(value: item.progress).padding(.horizontal, 16).padding(.bottom, 14)
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
    }

    private var details: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Theme.Spacing.l) {
                titles
                Spacer(minLength: 0)
                resume
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                titles
                resume
            }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(item.headline).font(Theme.Fonts.hero).foregroundStyle(Theme.Colors.primaryText).lineLimit(2).multilineTextAlignment(.leading)
            Text([item.caption, item.remainingText].compactMap { $0 }.joined(separator: "  ·  "))
                .font(.subheadline).foregroundStyle(Theme.Colors.secondaryText).lineLimit(2).multilineTextAlignment(.leading)
        }
        .frame(minWidth: 150, alignment: .leading)
    }

    private var resume: some View {
        Label("Resume", systemImage: "play.fill")
            .font(.headline)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.Colors.onAccent)
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .background(Theme.Colors.beak, in: Capsule())
    }
}

struct Shelf: View {
    enum Style { case resume, plain }
    let title: LocalizedStringKey
    let items: [MediaItem]
    let style: Style
    var openAll: (() -> Void)?

    @Environment(PlaybackCenter.self) private var player
    @ScaledMetric(relativeTo: .body) private var width = 210.0

    init(title: LocalizedStringKey, items: [MediaItem], style: Style, openAll: (() -> Void)? = nil) {
        self.title = title
        self.items = items
        self.style = style
        self.openAll = openAll
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Group {
                if let openAll {
                    Button(action: openAll) {
                        HStack(spacing: 6) {
                            Text(title).font(Theme.Fonts.section).foregroundStyle(Theme.Colors.primaryText)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.Colors.secondaryText)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title).font(Theme.Fonts.section).foregroundStyle(Theme.Colors.primaryText)
                }
            }
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Theme.Spacing.l)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        MediaCell(item: item) { player.play(item, among: style == .resume ? [] : Self.neighbours(of: item, in: items)) }
                            // Covers are square, and as high as the films next to them.
                            .frame(width: min(width, 320) * (item.isAudio ? 9 / 16 : 1))
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, Theme.Spacing.l, for: .scrollContent)
        }
    }

    /// Songs play on into songs. A film stands alone.
    static func neighbours(of item: MediaItem, in items: [MediaItem]) -> [MediaItem] {
        switch item.kind {
        case .audio: items.filter(\.isAudio)
        case .episode: items.filter { $0.seriesName == item.seriesName }.sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
        default: [item]
        }
    }
}

/// How much is there, and the way in.
private struct LibraryOverview: View {
    let items: [MediaItem]
    let open: (LibrarySection) -> Void
    @ScaledMetric(relativeTo: .body) private var minimum = 150.0

    private var rows: [(LibrarySection, Int)] {
        [(.movies, items.filter { $0.kind == .movie }.count),
         (.shows, Set(items.filter { $0.kind == .episode }.map { $0.seriesName ?? $0.title }).count),
         (.videos, items.filter { $0.kind == .video }.count),
         (.audio, items.filter(\.isAudio).count)].filter { $0.1 > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Your Library").font(Theme.Fonts.section).foregroundStyle(Theme.Colors.primaryText).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 10)], spacing: 10) {
                ForEach(rows, id: \.0) { section, count in
                    Button { open(section) } label: {
                        HStack {
                            Image(systemName: section.symbol).foregroundStyle(Theme.Colors.accent).frame(width: 26)
                            Text(section.title).foregroundStyle(Theme.Colors.primaryText).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            Text(count, format: .number).foregroundStyle(Theme.Colors.secondaryText).monospacedDigit()
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 52)
                        .background(Theme.Colors.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
    }
}

/// Before anything was added: one sentence and one button.
private struct FirstVisit: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(\.verticalSizeClass) private var heightClass

    private var isLow: Bool { heightClass == .compact }

    var body: some View {
        CenteredScroll {
            VStack(spacing: isLow ? Theme.Spacing.m : Theme.Spacing.l) {
                MerulaMark(isAlive: true).frame(width: isLow ? 96 : 168)
                    .padding(.bottom, Theme.Spacing.s)
                Text("What are we watching tonight?").font(Theme.Fonts.hero).multilineTextAlignment(.center).foregroundStyle(Theme.Colors.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Add a video from your phone, a drive or a server. It stays where it is, and Merula remembers where you stopped.")
                    .font(.body).foregroundStyle(Theme.Colors.secondaryText).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                AddMenu {
                    Label("Add Videos", systemImage: "plus")
                        .font(.headline).foregroundStyle(Theme.Colors.onAccent)
                        .padding(.horizontal, 26).frame(minHeight: 52)
                        .background(Theme.Colors.beak, in: Capsule())
                }
                .padding(.top, Theme.Spacing.s)
                SubtitleLanguageMenu(preferences: preferences)
            }
            .frame(maxWidth: isLow ? 520 : 420)
            .padding(isLow ? Theme.Spacing.m : Theme.Spacing.xl)
        }
    }
}

/// The one question worth asking before the first film. Everything else has a sensible answer already.
struct SubtitleLanguageMenu: View {
    @Bindable var preferences: Preferences
    var isProminent = false

    var body: some View {
        Menu {
            LanguagePicker(title: "Subtitles", none: "Same as Device", selection: $preferences.subtitles.primaryLanguage)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "captions.bubble")
                Text("Subtitles: \(preferences.subtitles.languages.first.flatMap(SubtitleController.languageName) ?? "")")
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isProminent ? Theme.Colors.primaryText : Theme.Colors.secondaryText)
            .padding(.horizontal, isProminent ? 18 : 14).frame(minHeight: isProminent ? 50 : 44)
            .background { if isProminent { Capsule().fill(Theme.Colors.elevated).strokeBorder(Theme.Colors.hairline, lineWidth: 1) } }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("first.subtitles")
    }
}
