import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Artwork on disk and, downsampled, in memory.
final class ArtworkStore {
    static let shared = ArtworkStore()

    private let cache = NSCache<NSString, UIImage>()
    /// Changes when a picture is replaced, so views load it again.
    private var versions: [UUID: Int] = [:]

    private init() { cache.totalCostLimit = 96 * 1024 * 1024 }

    nonisolated static func file(for id: UUID) -> URL { AppFolders.artwork.appending(path: id.uuidString + ".jpg") }

    func cached(_ id: UUID, pixels: CGFloat) -> UIImage? { cache.object(forKey: key(id, pixels)) }

    func image(for id: UUID, pixels: CGFloat) async -> UIImage? {
        let key = key(id, pixels)
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = await Self.load(Self.file(for: id), pixels: Self.bucket(pixels)) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        return image
    }

    @discardableResult
    func save(_ image: CGImage, for id: UUID) async -> Bool {
        await finish(Self.write(image, to: Self.file(for: id)), id)
    }

    @discardableResult
    func save(_ data: Data, for id: UUID) async -> Bool {
        await finish(Self.write(data, to: Self.file(for: id)), id)
    }

    func remove(_ id: UUID) {
        versions[id, default: 0] += 1
        try? FileManager.default.removeItem(at: Self.file(for: id))
    }

    private func finish(_ saved: Bool, _ id: UUID) -> Bool {
        if saved { versions[id, default: 0] += 1 }
        return saved
    }

    private func key(_ id: UUID, _ pixels: CGFloat) -> NSString { "\(id.uuidString).\(versions[id] ?? 0).\(Int(Self.bucket(pixels)))" as NSString }

    /// Few sizes, so a rotation does not decode everything again.
    private static func bucket(_ pixels: CGFloat) -> CGFloat { [120, 360, 720, 1280].first { $0 >= pixels } ?? 1280 }

    @concurrent
    private nonisolated static func load(_ url: URL, pixels: CGFloat) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return downsample(source, pixels: pixels).map { UIImage(cgImage: $0) }
    }

    private nonisolated static func downsample(_ source: CGImageSource, pixels: CGFloat) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    @concurrent
    private nonisolated static func write(_ image: CGImage, to url: URL) async -> Bool {
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(target)
    }

    @concurrent
    private nonisolated static func write(_ data: Data, to url: URL) async -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = downsample(source, pixels: 1280) else { return false }
        return await write(image, to: url)
    }
}
