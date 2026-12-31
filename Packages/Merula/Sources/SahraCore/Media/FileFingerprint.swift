import CryptoKit
import Foundation

/// Identifies files without reading them whole.
public enum FileFingerprint {
    public static let hashChunk = 65_536

    /// The hash OpenSubtitles matches releases by: file size plus the 64-bit little-endian sums of the first and last 64 KB.
    public static func movieHash(size: UInt64, head: Data, tail: Data) -> String? {
        guard head.count == hashChunk, tail.count == hashChunk else { return nil }
        var hash = size
        for chunk in [head, tail] {
            chunk.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: hashChunk, by: 8) {
                    hash = hash &+ UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                }
            }
        }
        return String(repeating: "0", count: max(0, 16 - String(hash, radix: 16).count)) + String(hash, radix: 16)
    }

    public struct Result: Sendable, Equatable {
        public let size: Int64
        /// Stays the same when a file is renamed, moved or shared again.
        public let fingerprint: String
        public let movieHash: String?
    }

    public static func compute(fileAt url: URL) throws -> Result {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let head = try handle.read(upToCount: hashChunk) ?? Data()
        var tail = head
        if size > UInt64(hashChunk) {
            try handle.seek(toOffset: size - UInt64(hashChunk))
            tail = try handle.read(upToCount: hashChunk) ?? Data()
        }
        var digest = SHA256()
        digest.update(data: withUnsafeBytes(of: size.littleEndian) { Data($0) })
        digest.update(data: head)
        digest.update(data: tail)
        let print = digest.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        return Result(size: Int64(clamping: size), fingerprint: print, movieHash: movieHash(size: size, head: head, tail: tail))
    }
}
