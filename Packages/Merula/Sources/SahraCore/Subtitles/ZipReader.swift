import Compression
import Foundation

/// Reads small ZIP archives, which is how some services deliver subtitles.
public struct ZipReader {
    public struct Entry: Sendable, Hashable {
        public let name: String
        public let size: Int
        let compressedSize: Int
        let method: UInt16
        let headerOffset: Int
    }

    public enum ZipError: Error { case notAnArchive, unsupported, damaged, tooLarge }

    /// A subtitle is never this large. The limit keeps a hostile archive from filling memory.
    public static let entryLimit = 20_000_000

    public let entries: [Entry]
    private let bytes: [UInt8]

    public init(_ data: Data) throws {
        bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw ZipError.notAnArchive }
        var end = bytes.count - 22
        let floor = max(0, bytes.count - 65_557)
        while end >= floor, !(bytes[end] == 0x50 && bytes[end + 1] == 0x4B && bytes[end + 2] == 5 && bytes[end + 3] == 6) { end -= 1 }
        guard end >= floor else { throw ZipError.notAnArchive }

        let count = Int(Self.u16(bytes, end + 10))
        var offset = Int(Self.u32(bytes, end + 16))
        var found: [Entry] = []
        for _ in 0..<count {
            guard offset >= 0, offset + 46 <= bytes.count, Self.u32(bytes, offset) == 0x0201_4B50 else { throw ZipError.damaged }
            let nameLength = Int(Self.u16(bytes, offset + 28))
            let extra = Int(Self.u16(bytes, offset + 30)), comment = Int(Self.u16(bytes, offset + 32))
            guard offset + 46 + nameLength <= bytes.count else { throw ZipError.damaged }
            let nameData = Data(bytes[(offset + 46)..<(offset + 46 + nameLength)])
            let isEncrypted = Self.u16(bytes, offset + 8) & 1 == 1
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            if !isEncrypted, !name.hasSuffix("/") {
                found.append(Entry(name: name, size: Int(Self.u32(bytes, offset + 24)), compressedSize: Int(Self.u32(bytes, offset + 20)),
                                   method: Self.u16(bytes, offset + 10), headerOffset: Int(Self.u32(bytes, offset + 42))))
            }
            offset += 46 + nameLength + extra + comment
        }
        entries = found
    }

    public func contents(of entry: Entry) throws -> Data {
        guard entry.size <= Self.entryLimit, entry.compressedSize <= Self.entryLimit else { throw ZipError.tooLarge }
        let header = entry.headerOffset
        guard header + 30 <= bytes.count, Self.u32(bytes, header) == 0x0403_4B50 else { throw ZipError.damaged }
        let start = header + 30 + Int(Self.u16(bytes, header + 26)) + Int(Self.u16(bytes, header + 28))
        guard start + entry.compressedSize <= bytes.count else { throw ZipError.damaged }
        let packed = Array(bytes[start..<(start + entry.compressedSize)])
        switch entry.method {
        case 0: return Data(packed)
        case 8:
            guard entry.size > 0 else { return Data() }
            var output = [UInt8](repeating: 0, count: entry.size)
            let written = compression_decode_buffer(&output, output.count, packed, packed.count, nil, COMPRESSION_ZLIB)
            guard written == entry.size else { throw ZipError.damaged }
            return Data(output)
        default: throw ZipError.unsupported
        }
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16 }
}
