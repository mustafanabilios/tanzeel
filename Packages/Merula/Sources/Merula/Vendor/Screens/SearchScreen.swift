import SahraCore
import SwiftData
import SwiftUI

struct SearchScreen: View {
    @Environment(PlaybackCenter.self) private var player
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var everything: [MediaItem]
    @State private var text = ""

    private var results: [MediaItem] {
        let words = FilenameParser.normalized(text).split(separator: " ")
        guard !words.isEmpty else { return [] }
        return everything.filter { item in
            let haystack = FilenameParser.normalized([item.title, item.seriesName, item.artist, item.album, item.fileName].compactMap { $0 }.joined(separator: " "))
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    var body: some View {
        let results = results
        NavigationStack {
            ScrollView {
                MediaCollection(items: results, usesGrid: false) { player.play($0, among: Shelf.neighbours(of: $0, in: results)) }.padding(.horizontal, Theme.Spacing.l)
            }
            .overlay {
                if text.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("Find anything in your library", systemImage: "magnifyingglass", description: Text("Search by title, series, singer or file name."))
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: text)
                }
            }
            .screenBackground()
            .navigationTitle("Search")
            .searchable(text: $text, prompt: Text("Films, series, music"))
        }
    }
}
