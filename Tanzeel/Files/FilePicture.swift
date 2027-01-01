import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Small pictures of files, made by iOS and kept while the app runs.
final class Thumbnails: @unchecked Sendable {
    static let shared = Thumbnails()
    private let pictures = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var without: Set<String> = []

    private init() { pictures.countLimit = 400 }

    func ready(_ key: String) -> UIImage? { pictures.object(forKey: key as NSString) }

    func make(_ url: URL, key: String, side: CGFloat, scale: CGFloat) async -> UIImage? {
        if let picture = ready(key) { return picture }
        if lock.withLock({ without.contains(key) }) { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                                   representationTypes: .thumbnail)
        do {
            let made = try await withTaskCancellationHandler {
                try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            } onCancel: {
                QLThumbnailGenerator.shared.cancel(request)
            }
            pictures.setObject(made.uiImage, forKey: key as NSString)
            return made.uiImage
        } catch {
            // (Scrolled away before it was ready: ask again next time.)
            if !Task.isCancelled { lock.withLock { _ = without.insert(key) } }
            return nil
        }
    }
}

/// The picture of a photo, film, song or PDF; the symbol of its kind until it is ready or when there is none.
struct FilePicture: View {
    let url: URL
    /// Changes when the file does.
    let stamp: String
    let symbol: String
    let tint: Color
    let side: CGFloat
    let radius: CGFloat
    let symbolSize: CGFloat
    @State private var picture: UIImage?
    @State private var shownKey = ""
    @Environment(\.displayScale) private var scale

    init(url: URL, stamp: String, symbol: String, tint: Color, side: CGFloat, radius: CGFloat, symbolSize: CGFloat) {
        self.url = url
        self.stamp = stamp
        self.symbol = symbol
        self.tint = tint
        self.side = side
        self.radius = radius
        self.symbolSize = symbolSize
    }

    init(entry: FileEntry, side: CGFloat, radius: CGFloat, symbolSize: CGFloat) {
        self.init(url: entry.url, stamp: "\(entry.size)-\(entry.modified.timeIntervalSince1970)", symbol: entry.symbol, tint: entry.tint,
                  side: side, radius: radius, symbolSize: symbolSize)
    }

    static func hasPicture(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio) || type.conforms(to: .pdf)
    }

    private var isFilm: Bool { UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .movie) == true }
    private var key: String { "\(url.path)|\(stamp)|\(Int(side))" }

    var body: some View {
        let shown = shownKey == key ? picture : Thumbnails.shared.ready(key)
        ZStack {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .overlay {
                        if isFilm {
                            Image(systemName: "play.fill")
                                .font(.system(size: side * 0.26, weight: .bold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.55), radius: 3)
                        }
                    }
                    .transition(.opacity)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: side, height: side)
                    .background(tint.opacity(0.17))
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: radius))
        .overlay {
            if shown != nil {
                RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
            }
        }
        .task(id: key) {
            guard Self.hasPicture(url), Thumbnails.shared.ready(key) == nil else { return }
            let made = await Thumbnails.shared.make(url, key: key, side: side, scale: scale)
            guard !Task.isCancelled, let made else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                picture = made
                shownKey = key
            }
        }
        .accessibilityHidden(true)
    }
}
