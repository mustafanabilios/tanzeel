import ImageIO
import QuickLookThumbnailing
import UIKit

/// The picture that crosses from one phone to the other while files are being sent: the first photo
/// of the batch, or a page when there are no photos. It also comes as dots, dark ones big and light ones small.
final class Poster: Equatable, @unchecked Sendable {
    /// Laid out for the graphics chip: three groups of four numbers.
    struct Dot {
        var place: SIMD4<Float>     // x and y inside the picture (0 to 1), brightness, distance from the middle
        var order: SIMD4<Float>     // two random numbers, spare, spare
        var color: SIMD4<Float>
    }

    static let size = CGSize(width: 480, height: 600)
    static let columns = 36
    static let rows = 45
    static var aspect: CGFloat { size.width / size.height }

    let image: UIImage
    let dots: [Dot]
    /// The order in which dots leave the sender (top ones first) and land on the receiver (bottom ones first).
    let leaving: [Int]
    let landing: [Int]

    static func == (a: Poster, b: Poster) -> Bool { a === b }

    init(image: UIImage) {
        self.image = image
        let sampled = Self.sample(image)
        dots = sampled
        func sorted(_ key: (Dot) -> Float) -> [Int] {
            let keys = sampled.map(key)
            return Array(sampled.indices).sorted { keys[$0] < keys[$1] }
        }
        leaving = sorted { $0.place.y + $0.order.x * 0.16 }
        landing = sorted { -$0.place.y - $0.order.y * 0.16 }
    }

    /// Small enough to travel with the question: about 50 KB.
    var encoded: String? { image.jpegData(compressionQuality: 0.7)?.base64EncodedString() }

    // MARK: Making one

    @MainActor private static var prepared: (key: URL, task: Task<Poster, Never>)?

    /// Starts as soon as files are picked, so the picture is ready before it is needed.
    @MainActor @discardableResult
    static func prepare(_ files: [OutgoingFile]) -> Task<Poster, Never>? {
        guard let file = files.first(where: \.isMedia) ?? files.first else { return nil }
        if let prepared, prepared.key == file.url { return prepared.task }
        let task = Task.detached(priority: .userInitiated) { await make(url: file.url, name: file.name) }
        prepared = (file.url, task)
        return task
    }

    private static func make(url: URL, name: String) async -> Poster {
        switch FileKind.of(name: name) {
        case .image:
            if let picture = photo(CGImageSourceCreateWithURL(url as CFURL, nil)) { return Poster(image: cover(picture)) }
        case .video:
            if let picture = await preview(url) { return Poster(image: cover(picture)) }
        default:
            return page(name: name, preview: await preview(url))
        }
        return page(name: name)
    }

    /// The picture that came with the question. It is somebody else's data, so odd ones are refused.
    static func received(_ text: String?, firstFile name: String) -> Poster {
        guard let text, text.count < 1_500_000, let data = Data(base64Encoded: text),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...2000).contains(width), (1...2000).contains(height),
              let picture = photo(source) else { return page(name: name) }
        return Poster(image: cover(picture))
    }

    private static func photo(_ source: CGImageSource?) -> CGImage? {
        guard let source else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func preview(_ url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: 1, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }

    private static func draw(_ actions: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { actions($0.cgContext) }
    }

    private static func cover(_ picture: CGImage) -> UIImage {
        let (w, h) = (CGFloat(picture.width), CGFloat(picture.height))
        let scale = max(size.width / w, size.height / h)
        return draw { _ in
            UIImage(cgImage: picture).draw(in: CGRect(x: (size.width - w * scale) / 2, y: (size.height - h * scale) / 2, width: w * scale, height: h * scale))
        }
    }

    /// A sheet of paper with the document's first page on it, or just lines and the kind of file.
    static func page(name: String, preview: CGImage? = nil) -> Poster {
        let kind = String((name as NSString).pathExtension.uppercased().prefix(5))
        return Poster(image: draw { context in
            UIColor(white: 0.55, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let sheet = CGRect(x: 80, y: 58, width: 320, height: 484)
            UIColor.white.setFill()
            guard let preview else {
                let fold: CGFloat = 90
                context.addLines(between: [CGPoint(x: sheet.minX, y: sheet.minY), CGPoint(x: sheet.maxX - fold, y: sheet.minY),
                                           CGPoint(x: sheet.maxX, y: sheet.minY + fold), CGPoint(x: sheet.maxX, y: sheet.maxY),
                                           CGPoint(x: sheet.minX, y: sheet.maxY)])
                context.fillPath()
                UIColor(white: 0.79, alpha: 1).setFill()
                context.addLines(between: [CGPoint(x: sheet.maxX - fold, y: sheet.minY), CGPoint(x: sheet.maxX, y: sheet.minY + fold),
                                           CGPoint(x: sheet.maxX - fold, y: sheet.minY + fold)])
                context.fillPath()
                UIColor.black.setFill()
                for (index, width) in [236, 208, 236, 175, 236].enumerated() {
                    context.fill(CGRect(x: 122, y: 200 + CGFloat(index) * 38, width: CGFloat(width), height: 14))
                }
                let font = UIFont.systemFont(ofSize: 74, weight: .black)
                (kind as NSString).draw(in: CGRect(x: 118, y: 412, width: 260, height: 100), withAttributes: [.font: font, .foregroundColor: UIColor.black])
                return
            }
            let scale = min(sheet.width / CGFloat(preview.width), sheet.height / CGFloat(preview.height))
            let (w, h) = (CGFloat(preview.width) * scale, CGFloat(preview.height) * scale)
            let place = CGRect(x: sheet.midX - w / 2, y: sheet.midY - h / 2, width: w, height: h)
            context.fill(place)
            UIImage(cgImage: preview).draw(in: place)
        })
    }

    // MARK: Dots

    private static func random(_ seed: Int) -> Float {
        let x = sin(Double(seed) * 127.1 + 11.7) * 43758.5453
        return Float(x - x.rounded(.down))
    }

    private static func sample(_ image: UIImage) -> [Dot] {
        var pixels = [UInt8](repeating: 128, count: columns * rows * 4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let picture = image.cgImage,
                  let context = CGContext(data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        }
        var dots: [Dot] = []
        dots.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let n = row * columns + column
                let rgb = SIMD3<Float>(Float(pixels[n * 4]), Float(pixels[n * 4 + 1]), Float(pixels[n * 4 + 2])) / 255
                let x = (Float(column) + (row % 2 == 0 ? 0.25 : 0.75)) / Float(columns)
                let y = (Float(row) + 0.5) / Float(rows)
                let light = rgb.x * 0.3 + rgb.y * 0.59 + rgb.z * 0.11
                let fromMiddle = ((x - 0.5) * (x - 0.5) + (y - 0.5) * (y - 0.5) * 1.5625).squareRoot()
                dots.append(Dot(place: SIMD4(x, y, light, fromMiddle),
                                order: SIMD4(random(n), random(n + 5000), 0, 0),
                                color: SIMD4(rgb.x, rgb.y, rgb.z, 1)))
            }
        }
        // Use the whole range, so pale and dark pictures are as clear as the rest.
        let lights = dots.map(\.place.z)
        let (low, high) = (lights.min() ?? 0, lights.max() ?? 1)
        if high - low > 0.02 {
            for index in dots.indices { dots[index].place.z = (dots[index].place.z - low) / (high - low) }
        }
        return dots
    }
}
