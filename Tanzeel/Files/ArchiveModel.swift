import SwiftUI
import UIKit

/// An open archive: what's inside, and which files have been taken out of it.
///
/// Files land in a folder next to the archive that carries its name, in the same folders as
/// inside. Nothing is ever overwritten, and a file that is already there counts as unpacked.
@MainActor
@Observable
final class ArchiveModel: Identifiable {
    enum Phase: Equatable { case opening, ready, locked, failed(String) }
    /// Waiting for a password: to open the archive at all, or for these files.
    struct Lock: Equatable { var entries: [Int] = []; var wasWrong = false }
    enum Status: Equatable {
        case packed, waiting, unpacking(Double), out(URL), failed(String)
        var isBusy: Bool { switch self { case .waiting, .unpacking: true; default: false } }
        var file: URL? { if case .out(let url) = self { url } else { nil } }
    }

    /// A folder or file inside, as the list shows it.
    struct Node: Identifiable, Hashable {
        let id: String
        let name: String
        /// The entry in the archive; nil for a folder.
        let entry: Int?
        let size: Int64
        /// Every file below it (itself, for a file).
        let files: [Int]
        var isFolder: Bool { entry == nil }
    }

    nonisolated let id = UUID()
    let url: URL
    private(set) var phase = Phase.opening
    /// Folder path → what's in it. "" is the top.
    private(set) var children: [String: [Node]] = [:]
    private(set) var allFiles: [Node] = []
    private(set) var totalSize: Int64 = 0
    private(set) var status: [Int: Status] = [:]
    /// Bytes that are out, and how far the running job is.
    private(set) var outSize: Int64 = 0
    private(set) var jobSize: Int64 = 0
    private(set) var jobDone: Int64 = 0
    private(set) var isWorking = false
    var lock: Lock? { didSet { if let lock { waiting = lock.entries } } }
    /// What a password was asked for (the question itself closes before its answer arrives).
    @ObservationIgnored private var waiting: [Int] = []

    @ObservationIgnored private var zip: (any ArchiveReader)?
    /// Only for as long as the archive is open; never written anywhere.
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var queue: ArraySlice<Int> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let stop = StopFlag()

    var name: String { url.lastPathComponent }
    var packedSize: Int64 { volumes.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) } }
    private(set) var outCount = 0
    var isAllOut: Bool { !allFiles.isEmpty && outCount == allFiles.count }
    func status(of node: Node) -> Status { node.entry.map { status[$0] ?? .packed } ?? .packed }

    init(url: URL) { self.url = url }

    /// The folder the files go to: the archive's name, next to it.
    var folder: URL {
        let parent = url.deletingLastPathComponent()
        // "Film.part1.rar" → "Film"
        let base = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: #"\.part\d+$"#, with: "", options: [.regularExpression, .caseInsensitive])
        var folder = parent.appendingPathComponent(base, isDirectory: true), n = 2, isFolder: ObjCBool = false
        while FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), !isFolder.boolValue {
            folder = parent.appendingPathComponent("\(base) \(n)", isDirectory: true)
            n += 1
        }
        return folder
    }

    /// Every file the archive consists of ("Film.part1.rar", "Film.part2.rar", …).
    var volumes: [URL] {
        let name = url.lastPathComponent
        guard let mark = name.range(of: #"\.part\d+\.rar$"#, options: [.regularExpression, .caseInsensitive]) else { return [url] }
        let base = String(name[..<mark.lowerBound])
        let beside = (try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return beside.filter { other in
            let n = other.lastPathComponent
            guard n.hasPrefix(base), let end = n.range(of: #"\.part\d+\.rar$"#, options: [.regularExpression, .caseInsensitive]) else { return false }
            return n[..<end.lowerBound] == base[...]
        }
    }

    // MARK: - Opening

    func open() async {
        guard zip == nil else { refresh(); return }
        phase = .opening
        let url = url, folder = folder, password = password
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws -> (any ArchiveReader, [String: [Node]], [Node], [Int: URL]) in
                // By what's in the file: the name can be wrong.
                let zip: any ArchiveReader = RarArchive.looksLikeRar(url) ? try RarArchive(url: url, password: password) : try ZipArchive(url: url)
                let (children, files) = Self.tree(zip.entries)
                return (zip, children, files, Self.alreadyOut(zip.entries, in: folder))
            }
        }.value
        switch result {
        case .success(let (zip, children, files, out)):
            self.zip = zip
            self.children = children
            allFiles = files
            totalSize = files.reduce(0) { $0 + $1.size }
            settle(out)
            phase = files.isEmpty ? .failed(tr("هذا الأرشيف فاضي.", "This archive is empty.")) : .ready
        case .failure(let error):
            switch error as? ArchiveFailure {
            case .needsPassword?, .wrongPassword?:
                self.password = nil
                phase = .locked
                lock = Lock(wasWrong: (error as? ArchiveFailure) == .wrongPassword)
            default: phase = .failed(error.localizedDescription)
            }
        }
    }

    /// The person typed a password: go on with what was waiting for it.
    func unlock(with text: String) {
        lock = nil
        guard !text.isEmpty else { return }
        password = text
        if zip == nil { Task { await open() } } else { unpack(waiting) }
    }

    /// Files may have been deleted or moved since: ask the disk again.
    func refresh() {
        guard let zip, !isWorking else { return }
        let folder = folder
        Task {
            let out = await Task.detached(priority: .utility) { Self.alreadyOut(zip.entries, in: folder) }.value
            if !isWorking { settle(out) }
        }
    }

    private func settle(_ out: [Int: URL]) {
        guard let zip else { return }
        status = status.filter { if case .failed = $0.value { true } else { false } }
        for (entry, file) in out { status[entry] = .out(file) }
        outCount = out.count
        outSize = out.keys.reduce(0) { $0 + zip.entries[$1].size }
    }

    nonisolated private static func alreadyOut(_ entries: [ArchiveEntry], in folder: URL) -> [Int: URL] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        var out: [Int: URL] = [:]
        let wrapped = isWrapped(entries, in: folder)
        for (i, entry) in entries.enumerated() where !entry.isFolder {
            let file = target(of: entry, in: folder, wrapped: wrapped)
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true, Int64(values?.fileSize ?? -1) == entry.size { out[i] = file }
        }
        return out
    }

    /// "Trip.zip" that holds one folder "Trip": not Trip/Trip/….
    nonisolated private static func isWrapped(_ entries: [ArchiveEntry], in folder: URL) -> Bool {
        entries.allSatisfy { $0.parts.first == folder.lastPathComponent && ($0.isFolder || $0.parts.count > 1) }
    }
    nonisolated private static func target(of entry: ArchiveEntry, in folder: URL, wrapped: Bool) -> URL {
        entry.parts.dropFirst(wrapped ? 1 : 0).reduce(folder) { $0.appendingPathComponent($1) }
    }

    /// Folders from the paths (many archives don't list them), folders first, then by name.
    nonisolated static func tree(_ entries: [ArchiveEntry]) -> ([String: [Node]], [Node]) {
        var below: [String: [Int]] = [:], inside: [String: Set<String>] = [:], here: [String: [Int]] = [:]
        for (i, entry) in entries.enumerated() {
            var path = ""
            for part in entry.isFolder ? entry.parts[...] : entry.parts.dropLast() {
                let next = path.isEmpty ? part : path + "/" + part
                inside[path, default: []].insert(next)
                path = next
                if !entry.isFolder { below[path, default: []].append(i) }
            }
            if !entry.isFolder { here[path, default: []].append(i) }
        }
        let byName: (Node, Node) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var children: [String: [Node]] = [:], files: [Node] = []
        for path in Set(inside.keys).union(here.keys) {
            // (An empty folder stays out of the list: there's nothing in it to take.)
            let folders = (inside[path] ?? []).filter { below[$0] != nil }.map { child in
                Node(id: child, name: String(child.split(separator: "/").last ?? ""), entry: nil,
                     size: below[child]!.reduce(0) { $0 + entries[$1].size }, files: below[child]!)
            }.sorted(by: byName)
            let own = (here[path] ?? []).map { i in
                Node(id: "\(i)|" + entries[i].path, name: entries[i].parts.last ?? "", entry: i, size: entries[i].size, files: [i])
            }.sorted(by: byName)
            children[path] = folders + own
            files += own
        }
        return (children, files.sorted { $0.entry! < $1.entry! })
    }

    /// Archives often wrap everything in one folder: start where the choice begins.
    var firstFolder: [String] {
        var path = "", way: [String] = []
        while let only = children[path], only.count == 1, only[0].isFolder {
            path = only[0].id
            way.append(path)
        }
        return way
    }

    func size(of entries: some Sequence<Int>) -> Int64 {
        guard let zip else { return 0 }
        return entries.reduce(0) { $0 + zip.entries[$1].size }
    }
    func isLocked(_ entry: Int) -> Bool { password == nil && zip?.entries[entry].isEncrypted ?? false }
    var isSolid: Bool { zip?.isSolid ?? false }

    // MARK: - Unpacking

    /// Takes these files out, one after the other. More can be added while it runs.
    func unpack(_ entries: [Int]) {
        guard let zip else { return }
        let wanted = entries.filter { !(status[$0]?.isBusy ?? false) && status[$0]?.file == nil }
        guard !wanted.isEmpty else { return }
        if zip.takesPassword, password == nil, wanted.contains(where: { zip.entries[$0].isEncrypted }) {
            lock = Lock(entries: wanted)
            ArchiveCenter.shared.needsPassword(self)
            return
        }
        let need = size(of: wanted) + (isWorking ? size(of: queue) : 0)
        if let free = Self.freeSpace(at: url.deletingLastPathComponent()), need > free {
            for entry in wanted { status[entry] = .failed(ArchiveFailure.noSpace.localizedDescription) }
            DownloadManager.shared.post(tr("المساحة ما بتكفي", "Not enough space"),
                                        tr("بدها \(TanzeelFormat.bytes(need))، والمتاح \(TanzeelFormat.bytes(free)). اختار ملفات أقل.",
                                           "This needs \(TanzeelFormat.bytes(need)) and \(TanzeelFormat.bytes(free)) are free. Pick fewer files."), isError: true)
            return
        }
        if !isWorking { jobSize = 0; jobDone = 0 }
        for entry in wanted { status[entry] = .waiting }
        queue += wanted
        jobSize += zip.work(for: wanted)
        guard !isWorking else { return }
        isWorking = true
        stop.isSet = false
        ArchiveCenter.shared.began(self)
        worker = Task { await work(zip) }
    }

    func cancel() {
        stop.isSet = true
        for entry in queue { status[entry] = nil }
        queue = []
    }

    private func work(_ zip: any ArchiveReader) async {
        // Leaving the app in the middle: iOS grants a little more time; after that it goes on when
        // the app is opened again.
        let background = BackgroundTaskBox()
        background.id = UIApplication.shared.beginBackgroundTask(withName: "Tanzeel.unzip") { background.end() }
        let folder = folder, stop = stop, wrapped = Self.isWrapped(zip.entries, in: folder)
        var count = 0, problem: String?, lastURL: URL?
        var refused: [Int] = [], wasWrong = false
        while !queue.isEmpty {
            // Everything that waits goes in one pass: in a solid archive that is far quicker.
            let now = Array(queue).sorted(), before = jobDone, weight = zip.work(for: now), password = password
            queue = []
            stop.isSet = false
            let meter = UnpackMeter()
            func take() {
                for (index, result) in meter.takeFinished() {
                    switch result {
                    case .success(let file):
                        status[index] = .out(file)
                        outSize += zip.entries[index].size
                        outCount += 1
                        count += 1
                        lastURL = file
                    case .failure(let error):
                        switch error as? ArchiveFailure {
                        case .cancelled?: status[index] = nil
                        case .needsPassword?, .wrongPassword?:
                            status[index] = nil
                            refused.append(index)
                            wasWrong = wasWrong || (error as? ArchiveFailure) == .wrongPassword
                        default:
                            problem = error.localizedDescription
                            status[index] = .failed(error.localizedDescription)
                        }
                    }
                }
            }
            let job = Task.detached(priority: .userInitiated) {
                zip.unpack(now, password: password, place: { index in
                    var target = Self.target(of: zip.entries[index], in: folder, wrapped: wrapped)
                    // Another file of that name is there already: this one gets a number.
                    if !zip.entries[index].isFolder, FileManager.default.fileExists(atPath: target.path) {
                        target = FileNamer.uniqueURL(in: target.deletingLastPathComponent(), for: target.lastPathComponent)
                    }
                    return target
                }, progress: { meter.progress = $0 }, finished: { meter.finished($0, $1) }, isCancelled: { stop.isSet })
                meter.isDone = true
            }
            while !meter.isDone {
                try? await Task.sleep(for: .milliseconds(100))
                take()
                let progress = meter.progress
                if let current = progress.current, status[current]?.isBusy == true { status[current] = .unpacking(progress.fraction) }
                jobDone = before + min(weight, progress.bytes)
            }
            await job.value
            take()
            jobDone = before + weight
        }
        isWorking = false
        worker = nil
        background.end()
        if !refused.isEmpty {
            if wasWrong { self.password = nil }
            lock = Lock(entries: refused, wasWrong: wasWrong)
            ArchiveCenter.shared.needsPassword(self)
        }
        ArchiveCenter.shared.ended(self, unpacked: count, last: lastURL, problem: problem)
    }

    private static func freeSpace(at folder: URL) -> Int64? {
        (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
    }
}

/// Written while a file is unpacked, read for the ring beside its name.
private final class UnpackMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ArchiveProgress(), out: [(Int, Result<URL, Error>)] = [], over = false
    var progress: ArchiveProgress {
        get { lock.lock(); defer { lock.unlock() }; return now }
        set { lock.lock(); now = newValue; lock.unlock() }
    }
    var isDone: Bool {
        get { lock.lock(); defer { lock.unlock() }; return over }
        set { lock.lock(); over = newValue; lock.unlock() }
    }
    func finished(_ index: Int, _ result: Result<URL, Error>) { lock.lock(); out.append((index, result)); lock.unlock() }
    func takeFinished() -> [(Int, Result<URL, Error>)] { lock.lock(); defer { lock.unlock() }; let all = out; out = []; return all }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Which archive is on the screen, and the ones still unpacking after their screen was closed.
@MainActor
@Observable
final class ArchiveCenter {
    static let shared = ArchiveCenter()
    static let knownKey = "archives.opened"
    var showing: ArchiveModel?
    @ObservationIgnored private var busy: [String: ArchiveModel] = [:]

    static func isArchive(_ url: URL?) -> Bool { ["zip", "rar"].contains(url?.pathExtension.lowercased() ?? "") }

    /// Shows what's inside. Nothing is unpacked until someone asks for it.
    func open(_ url: URL) {
        UserDefaults.standard.set(true, forKey: Self.knownKey)
        showing = model(for: url)
    }

    /// Unpacks everything without looking inside first.
    func unpackAll(_ url: URL) {
        let model = model(for: url)
        Task {
            await model.open()
            if case .failed(let why) = model.phase {
                DownloadManager.shared.post(tr("تعذّر فك الضغط", "Couldn't unzip"), why, isError: true)
            } else if model.phase == .locked {
                showing = model
            } else if model.isAllOut {
                AppRouter.shared.reveal(model.folder)
            } else {
                DownloadManager.shared.post(tr("جارٍ فك الضغط…", "Unzipping…"), url.lastPathComponent, isError: false)
                model.unpack(model.allFiles.compactMap(\.entry))
            }
        }
    }

    private func model(for url: URL) -> ArchiveModel { busy[url.standardizedFileURL.path] ?? ArchiveModel(url: url) }

    /// Only its own screen can ask.
    fileprivate func needsPassword(_ model: ArchiveModel) { if showing?.id != model.id { showing = model } }

    fileprivate func began(_ model: ArchiveModel) { busy[model.url.standardizedFileURL.path] = model }

    fileprivate func ended(_ model: ArchiveModel, unpacked: Int, last: URL?, problem: String?) {
        busy[model.url.standardizedFileURL.path] = nil
        // On its own screen the list says it all.
        guard showing?.id != model.id else { return }
        if let problem {
            DownloadManager.shared.post(tr("تعذّر فك الضغط", "Couldn't unzip"), problem, isError: true)
        } else if let last {
            DownloadManager.shared.post(tr("تم فك الضغط ✓", "Unzipped ✓"), unpacked == 1 ? last.lastPathComponent : model.folder.lastPathComponent, isError: false)
            if unpacked > 1, PlaybackCenter.shared.playing == nil { AppRouter.shared.reveal(model.folder) }
        }
    }
}
