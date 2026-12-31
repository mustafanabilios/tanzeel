import SahraCore
import SwiftData
import SwiftUI

struct LibraryScreen: View {
    @Binding var section: LibrarySection
    let showsFilters: Bool

    @Environment(AppModel.self) private var model
    @Environment(LibraryStore.self) private var library
    @Environment(Preferences.self) private var preferences
    @Environment(PlaybackCenter.self) private var player
    @Query private var everything: [MediaItem]
    @Query(sort: \LinkedFolder.name) private var folders: [LinkedFolder]
    @State private var selection: Set<UUID>?
    @State private var isRemoving = false

    private var titles: [MediaItem] {
        let filtered = everything.filter {
            switch section {
            case .all, .recent, .folders: true
            case .movies: $0.kind == .movie
            case .shows: $0.kind == .episode
            case .videos: $0.kind == .video
            case .audio: $0.kind == .audio
            case .favorites: $0.isFavorite
            }
        }
        if section == .recent { return Array(filtered.sorted { $0.addedAt > $1.addedAt }.prefix(60)) }
        return filtered.sorted(by: preferences.library.sort, ascending: preferences.library.isAscending)
    }

    var body: some View {
        let titles = titles
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if showsFilters { filters }
                Group {
                    switch section {
                    case .shows: ShowGrid(episodes: titles)
                    case .folders: FolderList(folders: folders)
                    default: MediaCollection(items: titles, usesGrid: preferences.library.usesGrid, selection: selection) { tapped($0, among: titles) }
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
            }
            .padding(.bottom, Theme.Spacing.xl)
        }
        .overlay { if titles.isEmpty && section != .folders { EmptySection(section: section) } }
        .animation(Motion.standard, value: preferences.library)
        .animation(Motion.standard, value: section)
        .screenBackground()
        .navigationTitle(Text(showsFilters ? "Library" : section.title))
        .toolbar { toolbar(titles) }
        .refreshable { library.refresh(); await library.waitForRefresh() }
        .removalDialog(isPresented: $isRemoving, items: titles.filter { selection?.contains($0.id) == true }) { selection = nil }
        .onChange(of: section) { selection = nil }
    }

    private func tapped(_ item: MediaItem, among titles: [MediaItem]) {
        if selection != nil {
            if selection?.remove(item.id) == nil { selection?.insert(item.id) }
        } else {
            player.play(item, among: Shelf.neighbours(of: item, in: titles))
        }
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(LibrarySection.allCases) { option in
                    let isCurrent = option == section
                    Button { section = option } label: {
                        Text(option.title)
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Theme.Colors.background : Theme.Colors.primaryText)
                            .padding(.horizontal, 15)
                            .frame(minHeight: 36)
                            .background(isCurrent ? Theme.Colors.primaryText : Theme.Colors.elevated, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, Theme.Spacing.l, for: .scrollContent)
        .sensoryFeedback(.selection, trigger: section)
    }

    @ToolbarContentBuilder private func toolbar(_ titles: [MediaItem]) -> some ToolbarContent {
        if let chosen = selection {
            ToolbarItem(placement: .topBarLeading) {
                Button("Remove", systemImage: "trash", role: .destructive) { isRemoving = true }.disabled(chosen.isEmpty)
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("Favorite", systemImage: "heart") {
                    for item in titles where chosen.contains(item.id) { item.isFavorite = true }
                    library.save()
                    selection = nil
                }.disabled(chosen.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) { DoneButton { selection = nil } }
        } else {
            if section != .folders && section != .shows {
                ToolbarItem(placement: .topBarTrailing) { viewMenu(canSelect: !titles.isEmpty) }
            }
            ToolbarItem(placement: .topBarTrailing) { AddMenu { Label("Add", systemImage: "plus") } }
        }
    }

    private func viewMenu(canSelect: Bool) -> some View {
        @Bindable var preferences = preferences
        return Menu {
            Picker("Layout", selection: $preferences.library.usesGrid) {
                Label("Grid", systemImage: "square.grid.2x2").tag(true)
                Label("List", systemImage: "list.bullet").tag(false)
            }
            if section != .recent {
                Picker("Sort By", selection: $preferences.library.sort) {
                    ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                }
                Picker("Order", selection: $preferences.library.isAscending) {
                    Label("Ascending", systemImage: "arrow.up").tag(true)
                    Label("Descending", systemImage: "arrow.down").tag(false)
                }
            }
            if canSelect { Button("Select", systemImage: "checkmark.circle") { selection = [] } }
        } label: { Label("View Options", systemImage: "line.3.horizontal.decrease") }
    }
}

extension LibrarySort {
    var title: LocalizedStringKey {
        switch self {
        case .added: "Date Added"
        case .played: "Last Played"
        case .title: "Title"
        case .duration: "Length"
        case .size: "File Size"
        }
    }
}

extension [MediaItem] {
    func sorted(by sort: LibrarySort, ascending: Bool) -> [MediaItem] {
        let ordered: [MediaItem] = switch sort {
        case .added: self.sorted { $0.addedAt < $1.addedAt }
        case .played: self.sorted { ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast) }
        case .title: self.sorted { $0.headline.localizedStandardCompare($1.headline) == .orderedDescending }
        case .duration: self.sorted { $0.duration < $1.duration }
        case .size: self.sorted { $0.fileSize < $1.fileSize }
        }
        return ascending ? ordered : ordered.reversed()
    }
}

private struct EmptySection: View {
    let section: LibrarySection

    var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(systemName: section.symbol) }
        } description: {
            Text(advice)
        } actions: {
            if section != .favorites { AddMenu { Text("Add Videos") }.buttonStyle(.borderedProminent).tint(Theme.Colors.beak).foregroundStyle(Theme.Colors.onAccent) }
        }
    }

    private var title: LocalizedStringKey {
        switch section {
        case .favorites: "No favorites yet"
        case .audio: "No music yet"
        default: "Nothing here yet"
        }
    }

    private var advice: LocalizedStringKey {
        switch section {
        case .favorites: "Touch and hold any title, then choose Add to Favorites."
        case .audio: "Songs and recordings you add appear here."
        default: "Videos you add appear here on their own."
        }
    }
}

// MARK: - TV shows

private struct ShowGrid: View {
    let episodes: [MediaItem]
    @Environment(\.horizontalSizeClass) private var widthClass
    @ScaledMetric(relativeTo: .body) private var minimum = 158.0

    private var shows: [(name: String, episodes: [MediaItem])] {
        Dictionary(grouping: episodes) { $0.seriesName ?? $0.title }
            .map { (name: $0.key, episodes: $0.value.sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: widthClass == .regular ? 220 : minimum), spacing: 14, alignment: .top)], spacing: 22) {
            ForEach(shows, id: \.name) { show in
                NavigationLink { ShowScreen(name: show.name) } label: {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        Artwork(item: show.episodes.first(where: \.hasArtwork) ?? show.episodes[0])
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(show.name).font(Theme.Fonts.itemTitle).foregroundStyle(Theme.Colors.primaryText).lineLimit(2)
                            Text("\(show.episodes.count) episodes").font(Theme.Fonts.detail).foregroundStyle(Theme.Colors.secondaryText)
                        }
                        .multilineTextAlignment(.leading)
                    }
                }
                .buttonStyle(PressableStyle())
                .hoverEffect(.lift)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
        }
    }
}

private struct ShowScreen: View {
    let name: String
    @Environment(PlaybackCenter.self) private var player
    @Query private var episodes: [MediaItem]

    init(name: String) {
        self.name = name
        _episodes = Query(filter: #Predicate { $0.seriesName == name })
    }

    var body: some View {
        let ordered = episodes.sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
        let seasons = Dictionary(grouping: ordered) { $0.season ?? 0 }
        let next = ordered.first(where: \.isInProgress) ?? ordered.first { !$0.isWatched } ?? ordered.first
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if let next {
                    Button { player.play(next, among: ordered) } label: {
                        Label {
                            Text(next.isInProgress ? "Resume \(next.identity.episodeCode ?? "")" : "Play \(next.identity.episodeCode ?? "")")
                        } icon: { Image(systemName: "play.fill") }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                if let overview = ordered.compactMap(\.overview).first, !overview.isEmpty {
                    Text(overview).font(.subheadline).foregroundStyle(Theme.Colors.secondaryText).lineLimit(4)
                }
                ForEach(seasons.keys.sorted(), id: \.self) { season in
                    if season > 0 { Text("Season \(season)").font(Theme.Fonts.section).accessibilityAddTraits(.isHeader) }
                    LazyVStack(spacing: 0) {
                        ForEach(seasons[season] ?? []) { episode in EpisodeRow(item: episode) { player.play(episode, among: ordered) } }
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .screenBackground()
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.large)
    }
}

private struct EpisodeRow: View {
    let item: MediaItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                Artwork(item: item, pixels: 360).frame(width: 124, height: 70)
                    .overlay(alignment: .bottom) { if item.isInProgress { ProgressLine(value: item.progress).padding(6) } }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Episode \(item.episode ?? 0)").font(.body.weight(.medium)).foregroundStyle(Theme.Colors.primaryText)
                    Text([item.title == item.seriesName ? nil : item.title, item.isInProgress ? item.remainingText : item.durationText].compactMap { $0 }.joined(separator: "  ·  "))
                        .font(Theme.Fonts.detail).foregroundStyle(Theme.Colors.secondaryText).lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if item.isWatched { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.Colors.secondaryText) }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spokenLabel)
        .accessibilityAddTraits(.isButton)
        .itemActions(item)
    }
}

// MARK: - Folders

private struct FolderList: View {
    let folders: [LinkedFolder]
    @Environment(LibraryStore.self) private var library
    @State private var removing: LinkedFolder?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            row(name: String(here: "Merula’s Folder"), detail: String(here: "In the Files app. Anything you put there shows up here."), symbol: "tray.full") {
                FolderScreen(name: String(here: "Merula’s Folder"), folder: nil)
            }
            ForEach(folders) { folder in
                row(name: folder.name, detail: String(here: "Kept up to date"), symbol: "folder") { FolderScreen(name: folder.name, folder: folder.id) }
                    .contextMenu { Button("Remove Folder", systemImage: "trash", role: .destructive) { removing = folder } }
            }
        }
        .confirmationDialog(Text("Remove this folder?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove from Library", role: .destructive) { if let removing { library.unlink(removing) } }
        } message: { Text("Its files stay where they are.") }
    }

    private func row(name: String, detail: String, symbol: String, @ViewBuilder destination: @escaping () -> some View) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Theme.Colors.accent).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body.weight(.medium)).foregroundStyle(Theme.Colors.primaryText)
                    Text(detail).font(Theme.Fonts.detail).foregroundStyle(Theme.Colors.secondaryText)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.Colors.secondaryText)
            }
            .padding(16)
            .background(Theme.Colors.elevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.99))
    }
}

private struct FolderScreen: View {
    let name: String
    /// Nil is Sahra's own folder.
    let folder: UUID?
    @Environment(Preferences.self) private var preferences
    @Environment(PlaybackCenter.self) private var player
    @Query private var everything: [MediaItem]

    var body: some View {
        let items = everything.filter { folder == nil ? $0.isInOwnFolder : $0.folderID == folder }.sorted(by: .title, ascending: true)
        ScrollView {
            MediaCollection(items: items, usesGrid: preferences.library.usesGrid) { player.play($0, among: Shelf.neighbours(of: $0, in: items)) }
                .padding(Theme.Spacing.l)
        }
        .overlay { if items.isEmpty { EmptySection(section: .folders) } }
        .screenBackground()
        .navigationTitle(name)
    }
}
