import Compression
import Foundation

/// Minimal ZIP reader (stored + deflate entries, ZIP64 sizes) built on Apple's Compression
/// framework — no third-party code. Encrypted entries are refused.
enum ZipExtractor {
    enum Failure: LocalizedError {
        case notZip, encrypted, unsupported(UInt16), corrupt, noSpace

        var errorDescription: String? {
            switch self {
            case .notZip: return tr("الملف ليس أرشيف ZIP صالحاً.", "This isn't a valid ZIP archive.")
            case .encrypted: return tr("الأرشيف محمي بكلمة سر.", "The archive is password-protected.")
            case .unsupported: return tr("نوع ضغط غير مدعوم داخل الأرشيف.", "The archive uses an unsupported compression method.")
            case .corrupt: return tr("الأرشيف تالف.", "The archive is damaged.")
            case .noSpace: return tr("ما في مساحة كافية على الجهاز لفك هذا الأرشيف.", "There isn't enough space on this device to unzip this archive.")
            }
        }
    }

    /// Extracts `archive` into a new folder next to it and returns that folder.
    static func extract(_ archive: URL) throws -> URL {
        let data = try Data(contentsOf: archive, options: .alwaysMapped)
        let base = archive.deletingPathExtension().lastPathComponent
        let parent = archive.deletingLastPathComponent()
        var folder = parent.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(base) \(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        do {
            let entries = try centralDirectory(data)
            try checkSpace(entries, at: folder)
            for entry in entries {
                try write(entry, from: data, into: folder)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return folder
    }

    // MARK: - Reading

    private struct Entry {
        var name: String
        var method: UInt16
        var flags: UInt16
        var compressedSize: Int
        var size: Int
        var localOffset: Int
    }

    private static func u16(_ d: Data, _ o: Int) -> UInt16 {
        guard o + 2 <= d.count else { return 0 }
        return UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8
    }

    private static func u32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(u16(d, o)) | UInt32(u16(d, o + 2)) << 16
    }

    private static func u64(_ d: Data, _ o: Int) -> UInt64 {
        UInt64(u32(d, o)) | UInt64(u32(d, o + 4)) << 32
    }

    private static func centralDirectory(_ d: Data) throws -> [Entry] {
        // End of central directory: search backwards (comment can be up to 64 KB).
        guard d.count >= 22 else { throw Failure.notZip }
        var eocd = -1
        var i = d.count - 22
        let floor = max(0, d.count - 22 - 65_535)
        while i >= floor {
            if u32(d, i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.notZip }
        var count = Int(u16(d, eocd + 10))
        var offset = Int(u32(d, eocd + 16))

        // ZIP64 end of central directory.
        if offset == 0xFFFF_FFFF || count == 0xFFFF, eocd >= 20, u32(d, eocd - 20) == 0x0706_4b50 {
            let z64 = Int(u64(d, eocd - 20 + 8))
            guard u32(d, z64) == 0x0606_4b50 else { throw Failure.corrupt }
            count = Int(u64(d, z64 + 32))
            offset = Int(u64(d, z64 + 48))
        }

        var entries: [Entry] = []
        var p = offset
        for _ in 0..<count {
            guard u32(d, p) == 0x0201_4b50 else { throw Failure.corrupt }
            let flags = u16(d, p + 8)
            let method = u16(d, p + 10)
            var csize = Int(u32(d, p + 20))
            var size = Int(u32(d, p + 24))
            let nameLen = Int(u16(d, p + 28))
            let extraLen = Int(u16(d, p + 30))
            let commentLen = Int(u16(d, p + 32))
            var local = Int(u32(d, p + 42))
            let nameStart = d.startIndex + p + 46
            guard nameStart + nameLen <= d.endIndex else { throw Failure.corrupt }
            let nameData = d[nameStart..<nameStart + nameLen]
            var name = decodeName(Data(nameData), utf8Flag: (flags & 0x800) != 0)

            // ZIP64 extra field carries the real sizes / offset.
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let tag = u16(d, e), len = Int(u16(d, e + 2))
                if tag == 0x7075, len > 5, (flags & 0x800) == 0 {
                    // Info-ZIP Unicode Path: version (1) + CRC of the header name (4) + UTF-8 name.
                    let s0 = d.startIndex + e + 4 + 5, s1 = d.startIndex + e + 4 + len
                    if s1 <= d.endIndex, let unicode = String(data: d[s0..<s1], encoding: .utf8), !unicode.isEmpty {
                        name = unicode
                    }
                }
                if tag == 0x0001 {
                    var q = e + 4
                    if size == 0xFFFF_FFFF { size = Int(u64(d, q)); q += 8 }
                    if csize == 0xFFFF_FFFF { csize = Int(u64(d, q)); q += 8 }
                    if local == 0xFFFF_FFFF { local = Int(u64(d, q)) }
                }
                e += 4 + len
            }

            entries.append(Entry(name: name, method: method, flags: flags,
                                 compressedSize: csize, size: size, localOffset: local))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    /// Many tools (Android, Linux, some Windows apps) store UTF-8 names without setting the
    /// UTF-8 flag, so Arabic names used to come out garbled. Try UTF-8 first, then the
    /// classic DOS code page the ZIP format falls back to.
    private static func decodeName(_ data: Data, utf8Flag: Bool) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if !utf8Flag {
            let dos = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
            if let name = String(data: data, encoding: dos) { return name }
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Refuses to start when the unpacked files can't fit on the device.
    private static func checkSpace(_ entries: [Entry], at folder: URL) throws {
        let needed = entries.reduce(Int64(0)) { $0 + Int64($1.size) }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free > 0, needed > free {
            throw Failure.noSpace
        }
    }

    private static func write(_ entry: Entry, from d: Data, into folder: URL) throws {
        // Never write outside the target folder ("../" or absolute paths).
        let parts = entry.name.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !parts.isEmpty, !entry.name.hasPrefix("__MACOSX") else { return }
        var target = folder
        for part in parts { target.appendPathComponent(part) }

        if entry.name.hasSuffix("/") {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            return
        }
        guard entry.flags & 0x1 == 0 else { throw Failure.encrypted }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

        let h = entry.localOffset
        guard u32(d, h) == 0x0403_4b50 else { throw Failure.corrupt }
        let start = h + 30 + Int(u16(d, h + 26)) + Int(u16(d, h + 28))
        guard start + entry.compressedSize <= d.count else { throw Failure.corrupt }
        let body = d[(d.startIndex + start) ..< (d.startIndex + start + entry.compressedSize)]

        switch entry.method {
        case 0:
            try copyStored(body, to: target)
        case 8:
            try inflate(body, to: target)
        default:
            throw Failure.unsupported(entry.method)
        }
    }

    /// Writes a stored (uncompressed) entry in 4 MB slices instead of copying it all into memory.
    private static func copyStored(_ body: Data, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var offset = body.startIndex
        let slice = 4 << 20
        while offset < body.endIndex {
            let end = min(offset + slice, body.endIndex)
            try handle.write(contentsOf: body[offset..<end])
            offset = end
        }
    }

    /// Streams raw DEFLATE (COMPRESSION_ZLIB in Apple's framework) to disk in 1 MB chunks,
    /// so a multi-gigabyte entry never sits in memory.
    private static func inflate(_ input: Data, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        let chunk = 1 << 20
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw Failure.corrupt
        }
        defer { compression_stream_destroy(stream) }

        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = input.count
            while true {
                stream.pointee.dst_ptr = dst
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - stream.pointee.dst_size
                if produced > 0 { try handle.write(contentsOf: Data(bytes: dst, count: produced)) }
                if status == COMPRESSION_STATUS_END { break }
                guard status == COMPRESSION_STATUS_OK else { throw Failure.corrupt }
                if produced == 0 && stream.pointee.src_size == 0 { throw Failure.corrupt }
            }
        }
    }
}
