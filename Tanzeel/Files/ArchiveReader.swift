import Foundation

/// Why an archive, or a file in it, can't be read.
enum ArchiveFailure: LocalizedError, Equatable {
    case notArchive, encrypted, needsPassword, wrongPassword, unsupported, corrupt, noSpace, tooLarge, missingPart(String), cancelled

    var errorDescription: String? {
        switch self {
        case .notArchive: return tr("هذا مش أرشيف ZIP أو RAR صالح.", "This isn't a valid ZIP or RAR archive.")
        case .encrypted: return tr("الأرشيف محمي بكلمة سر.", "The archive is password-protected.")
        case .needsPassword: return tr("محمي بكلمة سر", "Password-protected")
        case .wrongPassword: return tr("كلمة السر غلط.", "That password isn't right.")
        case .unsupported: return tr("نوع ضغط غير مدعوم داخل الأرشيف.", "The archive uses an unsupported compression method.")
        case .corrupt: return tr("الأرشيف تالف.", "The archive is damaged.")
        case .noSpace: return tr("ما في مساحة كافية على الجهاز لفك هذا الأرشيف.", "There isn't enough space on this device to unzip this archive.")
        case .tooLarge: return tr("هذا الملف بده ذاكرة أكثر من المتاحة على الجهاز.", "This file needs more memory than this device has.")
        case .missingPart(let name): return tr("ناقص جزء من الأرشيف: \(name). حط كل الأجزاء بنفس المجلد.", "A part of this archive is missing: \(name). Put all the parts in the same folder.")
        case .cancelled: return nil
        }
    }
}

struct ArchiveEntry: Sendable {
    /// Folders and name, cleaned: never leads outside the folder it's unpacked into.
    var parts: [String]
    var isFolder: Bool
    var size: Int64
    var modified: Date?
    var isEncrypted: Bool

    var path: String { parts.joined(separator: "/") }

    /// Some Windows tools write backslashes. "..", "." and empty parts are dropped, and what macOS
    /// adds for itself isn't content (nil).
    static func parts(of name: String) -> [String]? {
        let parts = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
            .filter { $0 != "." && $0 != ".." && !$0.contains("\0") }
        return parts.isEmpty || parts[0] == "__MACOSX" || parts.last == ".DS_Store" ? nil : parts.map(short)
    }

    /// iOS takes names of up to 255 bytes; Windows allows Arabic ones that are far longer.
    private static func short(_ name: String) -> String {
        guard name.utf8.count > 240 else { return name }
        let dot = name.lastIndex(of: ".").flatMap { name[$0...].utf8.count <= 16 && $0 != name.startIndex ? $0 : nil }
        let end = dot.map { String(name[$0...]) } ?? ""
        var body = dot.map { name[..<$0] } ?? name[...]
        while body.utf8.count + end.utf8.count > 240 { body.removeLast() }
        return body + end
    }
}

/// How far a job is, written while it runs.
struct ArchiveProgress: Sendable {
    /// Bytes worked through, including any that had to be read on the way to the wanted ones.
    var bytes: Int64 = 0
    var current: Int?
    /// Of the current file.
    var fraction = 0.0
}

/// An archive that can list its contents without unpacking, and take out chosen files.
protocol ArchiveReader: Sendable {
    var entries: [ArchiveEntry] { get }
    /// Packed in one piece: a file can only be reached through the ones before it.
    var isSolid: Bool { get }
    /// Can ask for a password (otherwise a locked entry just says so).
    var takesPassword: Bool { get }
    /// The bytes that taking these out means working through.
    func work(for wanted: [Int]) -> Int64
    /// Takes the entries out. `place` says where each one goes, right before it is written;
    /// `finished` is called once for each entry that was tried, `needsPassword` and
    /// `wrongPassword` end the job.
    func unpack(_ wanted: [Int], password: String?, place: @escaping (Int) -> URL, progress: @escaping (ArchiveProgress) -> Void,
                finished: @escaping (Int, Result<URL, Error>) -> Void, isCancelled: @escaping () -> Bool)
}

/// A file on its way out of an archive: it appears under its real name only when it is complete.
final class UnpackedFile {
    let target: URL
    private let part: URL
    private var handle: FileHandle?
    private(set) var written: Int64 = 0

    init(target: URL) throws {
        self.target = target
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        part = folder.appendingPathComponent(".\(UUID().uuidString).unzipping")
        guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw ArchiveFailure.noSpace }
        handle = try FileHandle(forWritingTo: part)
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return }
        do {
            try handle?.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none))
        } catch {
            throw Self.isFull(error as NSError) ? ArchiveFailure.noSpace : error
        }
        written += Int64(bytes.count)
    }

    func finish(modified: Date?) throws {
        try handle?.close()
        handle = nil
        if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: part.path) }
        try FileManager.default.moveItem(at: part, to: target)
    }

    func discard() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: part)
    }

    private static func isFull(_ error: NSError) -> Bool {
        (error.domain == NSCocoaErrorDomain && error.code == CocoaError.Code.fileWriteOutOfSpace.rawValue)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
            || (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isFull) ?? false
    }
}
