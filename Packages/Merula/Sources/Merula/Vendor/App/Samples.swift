import Foundation
import SahraCore

/// Fills a temporary library from a folder, for screenshots and interface tests. Runs only with a launch argument.
enum Samples {
    static func load(from path: String, into library: LibraryStore) async {
        let folder = URL(filePath: path)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { MediaExtensions.isMedia($0) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if LaunchOptions.isForStore { return await arrange(files, in: library) }
        let items = await library.add(files)
        await library.waitForInspection()
        for (index, item) in items.enumerated() {
            guard let pose = poses[index % poses.count], item.duration > 0 else { continue }
            item.position = item.duration * pose
            item.lastPlayedAt = Date().addingTimeInterval(Double(-index) * 5000)
        }
        for item in items.prefix(3) { item.isFavorite = true }
        library.save()
    }

    /// The library on the App Store pictures: what was watched last, how far, and in which order it was added.
    private static let shelf: [(names: [String], position: Double?)] = [
        (["True.North", "أقصى الشمال"], 0.58), (["Harbour.Lights.S01E02", "أضواء الميناء S01E02"], 0.24), (["The Night Bus", "حافلة الليل"], 0.71),
        (["Caravan", "القافلة"], 0.36), (["Low.Tide", "البحر الهادئ"], nil), (["Second.Orbit", "المدار الثاني"], nil),
        (["Harbour.Lights.S01E01", "أضواء الميناء S01E01"], nil), (["Harbour.Lights.S01E03", "أضواء الميناء S01E03"], nil), (["After Midnight", "بعد منتصف الليل"], nil)
    ]

    private static func arrange(_ files: [URL], in library: LibraryStore) async {
        var ordered: [(MediaItem, Double?)] = []
        for (names, position) in shelf {
            guard let file = files.first(where: { file in names.contains { file.lastPathComponent.hasPrefix($0) } }), let item = await library.add([file]).first else { continue }
            ordered.append((item, position))
        }
        await library.waitForInspection()
        for (index, (item, position)) in ordered.enumerated() {
            item.addedAt = Date().addingTimeInterval(Double(-(index * 5 + 3) % 9) * 3600)
            if let position {
                item.position = item.duration * position
                item.lastPlayedAt = Date().addingTimeInterval(Double(-index) * 5000)
            }
            item.isFavorite = [0, 4, 5].contains(index)
        }
        library.save()
    }

    private static let poses: [Double?] = [0.42, 0.71, nil, 0.18, nil, nil]
}
