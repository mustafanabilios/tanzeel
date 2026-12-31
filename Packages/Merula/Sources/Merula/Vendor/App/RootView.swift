import SahraCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackCenter.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        @Bindable var library = library
        @Bindable var player = player
        ZStack {
            Group { if Merula.shared.isLibraryShown { MainTabs() } else { Color.black.ignoresSafeArea() } }
                .accessibilityHidden(player.isPlayerPresented || model.showsWelcome || model.showsSplash)
                .allowsHitTesting(!player.isPlayerPresented && !model.showsWelcome)
            if player.isPlayerPresented {
                PlayerScreen()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(2)
            }
            if model.showsSplash, !player.isPlayerPresented {
                SplashView(isFirst: model.showsWelcome) { model.showsSplash = false }.zIndex(3)
            }
        }
        // A film that another app hands over never waits for the opening scene.
        .onChange(of: player.isPlayerPresented) { _, shown in if shown { model.showsSplash = false } }
        .animation(Motion.scene, value: player.isPlayerPresented)
        .fullScreenCover(isPresented: $player.isListeningPresented) { ListeningScreen() }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .settings: SettingsScreen()
            case .addLink: AddLinkSheet()
            case .details(let id): DetailsSheet(id: id)
            }
        }
        .onChange(of: player.isPlayerPresented) { _, shown in if shown { model.sheet = nil } }
        .importAlert($library.problem)
        .task { await prepare() }
    }

    private func prepare() async {
        library.restore(PlaybackCheckpoint.read())
        library.refresh()
        if let folder = LaunchOptions.sampleFolder { await Samples.load(from: folder, into: library) }
        if let name = LaunchOptions.opens, let item = library.items().first(where: { $0.fileName.hasPrefix(name) }) { player.play(item) }
    }
}

private extension View {
    func importAlert(_ item: Binding<ImportProblem?>) -> some View {
        alert(item.wrappedValue?.title ?? "", isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(item.wrappedValue?.advice ?? "")
        }
    }
}

extension ImportProblem {
    var title: String {
        switch self {
        case .notMedia(let name): String(here: "“\(name)” isn’t a video or sound file")
        case .unreadable(let name): String(here: "“\(name)” can’t be opened")
        case .badLink: String(here: "This link doesn’t work")
        }
    }

    var advice: String {
        switch self {
        case .notMedia: String(here: "Choose a video, a song, or a subtitle that belongs to a video in your library.")
        case .unreadable: String(here: "Make sure the whole file has arrived, then add it again.")
        case .badLink: String(here: "Copy the whole address of the video, starting with https://")
        }
    }
}

/// Library sections, used by the iPad sidebar and the iPhone filters.
enum LibrarySection: Hashable, CaseIterable, Identifiable {
    case all, movies, shows, videos, audio, recent, favorites, folders
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .videos: "Videos"
        case .audio: "Audio"
        case .recent: "Recently Added"
        case .favorites: "Favorites"
        case .folders: "Folders"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .movies: "film"
        case .shows: "tv"
        case .videos: "video"
        case .audio: "music.note"
        case .recent: "clock"
        case .favorites: "heart"
        case .folders: "folder"
        }
    }
}

private struct MainTabs: View {
    enum Place: Hashable { case home, library, search, section(LibrarySection) }

    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var place = Place.home

    /// Only iPad turns the sections of the library into a sidebar. The open iPhone Duo is as wide, but would line up all of them in its tab bar,
    /// so it keeps the three tabs and the filters of an iPhone.
    private var hasSidebar: Bool { widthClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        TabView(selection: $place) {
            Tab("Home", systemImage: "house", value: Place.home) {
                HomeScreen { place = hasSidebar ? .section($0) : .library; librarySection = $0 }.miniPlayer()
            }
            if hasSidebar {
                TabSection("Library") {
                    ForEach(LibrarySection.allCases) { section in
                        Tab(value: Place.section(section)) {
                            NavigationStack { LibraryScreen(section: .constant(section), showsFilters: false) }.miniPlayer()
                        } label: {
                            Label { Text(section.title) } icon: { Image(systemName: section.symbol) }
                        }
                    }
                }
            } else {
                Tab("Library", systemImage: "rectangle.stack", value: Place.library) {
                    NavigationStack { LibraryScreen(section: $librarySection, showsFilters: true) }.miniPlayer()
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: Place.search, role: .search) {
                SearchScreen().miniPlayer()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onAppear { if LaunchOptions.startsInLibrary { place = hasSidebar ? .section(.all) : .library } }
        .onChange(of: hasSidebar) { _, now in
            // A resized window keeps its place.
            if now, place == .library { place = .section(librarySection) }
            if !now, case .section(let section) = place { librarySection = section; place = .library }
        }
    }

    @State private var librarySection = LibrarySection.all
}

/// The three ways to bring something in, in one menu.
struct AddMenu<Label: View>: View {
    @ViewBuilder var label: Label
    @Environment(AppModel.self) private var model
    @Environment(LibraryStore.self) private var library
    @State private var picker: Picker?

    enum Picker: Identifiable { case files, folder; var id: Self { self } }

    var body: some View {
        Menu {
            Button { picker = .files } label: { SwiftUI.Label("Choose Files", systemImage: "doc.badge.plus") }
            Button { picker = .folder } label: { SwiftUI.Label("Add a Folder", systemImage: "folder.badge.plus") }
        } label: { label }
        .accessibilityIdentifier("add")
        .fileImporter(isPresented: Binding(get: { picker != nil }, set: { if !$0 { picker = nil } }),
                      allowedContentTypes: picker == .folder ? [.folder] : MediaTypes.importable, allowsMultipleSelection: picker != .folder) { [picker] result in
            guard case .success(let urls) = result else { return }
            Task {
                if picker == .folder, let folder = urls.first { await library.link(folder: folder) } else { await library.add(urls) }
            }
        }
    }
}

nonisolated enum MediaTypes {
    static let subtitles: [UTType] = ["srt", "vtt", "ass", "ssa", "ttml", "sub"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
    /// Video and sound by type, and the containers iOS has no type for by extension.
    static let importable: [UTType] = [.movie, .video, .audio, .audiovisualContent]
        + MediaExtensions.video.union(MediaExtensions.audio).sorted().compactMap { UTType(filenameExtension: $0) } + Array(subtitles.dropLast())
}
