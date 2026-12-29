import Compression
import Foundation

/// Reads a ZIP without unpacking it: the list of what's inside comes from the index at its end,
/// so even a huge archive opens at once, and any single file can be taken out by itself.
/// Stored and deflated entries, ZIP64, built on Apple's Compression framework.
struct ZipArchive: ArchiveReader {
    private struct Source: Sendable {
        var packed: Int64
        var method: UInt16
        var crc: UInt32
        var offset: Int
    }

    let entries: [ArchiveEntry]
    let isSolid = false
    let takesPassword = false
    private let sources: [Source]
    private let data: Data

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        (entries, sources) = try Self.index(data)
    }

    func work(for wanted: [Int]) -> Int64 { wanted.reduce(0) { $0 + entries[$1].size } }

    func unpack(_ wanted: [Int], password: String?, place: @escaping (Int) -> URL, progress: @escaping (ArchiveProgress) -> Void,
                finished: @escaping (Int, Result<URL, Error>) -> Void, isCancelled: @escaping () -> Bool) {
        var passed: Int64 = 0
        for index in wanted {
            let size = entries[index].size, before = passed
            let result = Result { () throws -> URL in
                if isCancelled() { throw ArchiveFailure.cancelled }
                let target = place(index)
                try unpack(index, to: target, progress: { bytes in
                    progress(ArchiveProgress(bytes: before + bytes, current: index, fraction: size > 0 ? Double(bytes) / Double(size) : 1))
                }, isCancelled: isCancelled)
                return target
            }
            passed += size
            finished(index, result)
            if case .failure(let error) = result, (error as? ArchiveFailure) == .noSpace {
                for rest in wanted.drop(while: { $0 != index }).dropFirst() { finished(rest, .failure(error)) }
                return
            }
        }
    }

    // MARK: - Unpacking one file

    private func unpack(_ index: Int, to target: URL, progress: @escaping (Int64) -> Void, isCancelled: @escaping () -> Bool) throws {
        let entry = entries[index], source = sources[index]
        if entry.isFolder {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            return
        }
        if entry.isEncrypted { throw ArchiveFailure.encrypted }
        guard source.method == 0 || source.method == 8 else { throw ArchiveFailure.unsupported }
        let h = source.offset
        guard Self.u32(data, h) == 0x0403_4b50 else { throw ArchiveFailure.corrupt }
        let start = h + 30 + Int(Self.u16(data, h + 26)) + Int(Self.u16(data, h + 28))
        guard source.packed >= 0, start <= data.count, source.packed <= Int64(data.count - start) else { throw ArchiveFailure.corrupt }
        let body = data[(data.startIndex + start) ..< (data.startIndex + start + Int(source.packed))]

        let file = try UnpackedFile(target: target)
        do {
            var crc = Checksum()
            let put: (UnsafeRawBufferPointer) throws -> Void = { bytes in
                if isCancelled() { throw ArchiveFailure.cancelled }
                // An entry that grows past what the index says is broken, or a trap.
                guard file.written + Int64(bytes.count) <= entry.size else { throw ArchiveFailure.corrupt }
                crc.add(bytes)
                try file.write(bytes)
                progress(file.written)
            }
            if source.method == 0 { try Self.copy(body, put) } else { try Self.inflate(body, put) }
            guard file.written == entry.size, crc.value == source.crc else { throw ArchiveFailure.corrupt }
            try file.finish(modified: entry.modified)
        } catch {
            file.discard()
            throw error
        }
    }

    private static func copy(_ body: Data, _ put: (UnsafeRawBufferPointer) throws -> Void) throws {
        try body.withUnsafeBytes { raw in
            var at = 0
            while at < raw.count {
                let end = min(at + (1 << 20), raw.count)
                try put(UnsafeRawBufferPointer(rebasing: raw[at..<end]))
                at = end
            }
        }
    }

    /// Raw DEFLATE (COMPRESSION_ZLIB in Apple's framework), 1 MB at a time.
    private static func inflate(_ body: Data, _ put: (UnsafeRawBufferPointer) throws -> Void) throws {
        let chunk = 1 << 20
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { out.deallocate() }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw ArchiveFailure.corrupt }
        defer { compression_stream_destroy(stream) }
        try body.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { throw ArchiveFailure.corrupt }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            while true {
                stream.pointee.dst_ptr = out
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.pointee.dst_size
                if produced > 0 { try put(UnsafeRawBufferPointer(start: out, count: produced)) }
                if status == COMPRESSION_STATUS_END { break }
                guard status == COMPRESSION_STATUS_OK, produced > 0 || stream.pointee.src_size > 0 else { throw ArchiveFailure.corrupt }
            }
        }
    }

    // MARK: - The index

    private static func u16(_ d: Data, _ o: Int) -> UInt16 {
        guard o >= 0, o <= d.count - 2 else { return 0 }
        return UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8
    }
    private static func u32(_ d: Data, _ o: Int) -> UInt32 { UInt32(u16(d, o)) | UInt32(u16(d, o &+ 2)) << 16 }
    private static func u64(_ d: Data, _ o: Int) -> UInt64 { UInt64(u32(d, o)) | UInt64(u32(d, o &+ 4)) << 32 }
    /// A size or place from the file: nothing negative or absurd gets any further.
    private static func big(_ d: Data, _ o: Int) throws -> Int {
        guard let value = Int(exactly: u64(d, o)), value < 1 << 50 else { throw ArchiveFailure.corrupt }
        return value
    }

    private static func index(_ d: Data) throws -> ([ArchiveEntry], [Source]) {
        // Its last record is at the end; a comment of up to 64 KB can follow.
        guard d.count >= 22 else { throw ArchiveFailure.notArchive }
        var end = -1, i = d.count - 22
        let floor = max(0, d.count - 22 - 65_535)
        while i >= floor {
            if d[d.startIndex + i] == 0x50, u32(d, i) == 0x0605_4b50 {
                // Its comment reaches exactly to the end of the file; the same letters inside a
                // comment don't fit. (Without an exact fit, the last one found has to do.)
                if i + 22 + Int(u16(d, i + 20)) == d.count { end = i; break }
                if end < 0 { end = i }
            }
            i -= 1
        }
        guard end >= 0 else { throw ArchiveFailure.notArchive }
        var count = Int(u16(d, end + 10)), offset = Int(u32(d, end + 16))
        if offset == 0xFFFF_FFFF || count == 0xFFFF, end >= 20, u32(d, end - 20) == 0x0706_4b50 {
            let z = try big(d, end - 20 + 8)
            guard u32(d, z) == 0x0606_4b50 else { throw ArchiveFailure.corrupt }
            count = try big(d, z + 32)
            offset = try big(d, z + 48)
        }

        var entries: [ArchiveEntry] = [], sources: [Source] = []
        entries.reserveCapacity(min(count, 100_000))
        var p = offset
        for _ in 0..<count {
            guard p <= d.count - 46, u32(d, p) == 0x0201_4b50 else { throw ArchiveFailure.corrupt }
            let flags = u16(d, p + 8), nameLength = Int(u16(d, p + 28)), extraLength = Int(u16(d, p + 30))
            var packed = Int(u32(d, p + 20)), size = Int(u32(d, p + 24)), local = Int(u32(d, p + 42))
            let nameStart = d.startIndex + p + 46
            guard nameStart + nameLength + extraLength <= d.endIndex else { throw ArchiveFailure.corrupt }
            var name = text(Data(d[nameStart..<nameStart + nameLength]), isUTF8: flags & 0x800 != 0)

            var e = p + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let tag = u16(d, e), length = Int(u16(d, e + 2))
                if tag == 0x7075, length > 5, flags & 0x800 == 0, e + 4 + length <= extraEnd {
                    // Info-ZIP Unicode Path: version (1), checksum of the plain name (4), the name in UTF-8.
                    if let unicode = String(data: d[(d.startIndex + e + 9)..<(d.startIndex + e + 4 + length)], encoding: .utf8), !unicode.isEmpty { name = unicode }
                }
                if tag == 0x0001 {
                    // ZIP64: the real sizes and place.
                    var q = e + 4
                    if size == 0xFFFF_FFFF { size = try big(d, q); q += 8 }
                    if packed == 0xFFFF_FFFF { packed = try big(d, q); q += 8 }
                    if local == 0xFFFF_FFFF { local = try big(d, q) }
                }
                e += 4 + length
            }

            if let parts = ArchiveEntry.parts(of: name) {
                entries.append(ArchiveEntry(parts: parts, isFolder: name.hasSuffix("/") || name.hasSuffix("\\"), size: Int64(size),
                                            modified: date(u16(d, p + 14), u16(d, p + 12)), isEncrypted: flags & 1 != 0))
                sources.append(Source(packed: Int64(packed), method: u16(d, p + 10), crc: u32(d, p + 16), offset: local))
            }
            p += 46 + nameLength + extraLength + Int(u16(d, p + 32))
        }
        return (entries, sources)
    }

    /// Many tools store UTF-8 names without saying so; the format's own fallback is a DOS code page.
    private static func text(_ bytes: Data, isUTF8: Bool) -> String {
        if let utf8 = String(data: bytes, encoding: .utf8) { return utf8 }
        if !isUTF8, let name = String(data: bytes, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))) { return name }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func date(_ day: UInt16, _ time: UInt16) -> Date? {
        guard day != 0 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 1980 + Int(day >> 9), month: Int(day >> 5 & 15), day: Int(day & 31),
            hour: Int(time >> 11), minute: Int(time >> 5 & 63), second: Int(time & 31) * 2))
    }
}

/// CRC-32, eight bytes at a time.
private struct Checksum {
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 8 * 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            t[i] = c
        }
        for i in 0..<256 { for k in 1..<8 { let c = t[(k - 1) * 256 + i]; t[k * 256 + i] = t[Int(c & 255)] ^ (c >> 8) } }
        return t
    }()
    private var state: UInt32 = 0xFFFF_FFFF
    var value: UInt32 { ~state }

    mutating func add(_ bytes: UnsafeRawBufferPointer) {
        var c = state, i = 0
        let n = bytes.count
        Self.tables.withUnsafeBufferPointer { t in
            while i + 8 <= n {
                let a = c ^ UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self))
                let b = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i + 4, as: UInt32.self))
                var next: UInt32 = t[1792 + Int(a & 255)]
                next ^= t[1536 + Int((a >> 8) & 255)]
                next ^= t[1280 + Int((a >> 16) & 255)]
                next ^= t[1024 + Int(a >> 24)]
                next ^= t[768 + Int(b & 255)]
                next ^= t[512 + Int((b >> 8) & 255)]
                next ^= t[256 + Int((b >> 16) & 255)]
                next ^= t[Int(b >> 24)]
                c = next
                i += 8
            }
            while i < n {
                let slot = Int((c ^ UInt32(bytes[i])) & 255)
                c = t[slot] ^ (c >> 8)
                i += 1
            }
        }
        state = c
    }
}
