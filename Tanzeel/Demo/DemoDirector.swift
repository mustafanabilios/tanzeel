#if DEBUG
import Foundation
import SwiftUI
import UIKit

/// Debug-only "store capture" mode. Never compiled into Release / App Store builds.
///
/// Launch arguments (set by the CI capture job):
///   -TanzeelDemo YES            sample data instead of the real engine
///   -demoLang ar|en             app language
///   -demoScene <name>           downloads | browser | quality | settings | refresh | onboarding | film-*
///   -demoPage <n>               first onboarding page
@MainActor
enum DemoDirector {
    static let args = UserDefaults.standard
    nonisolated static var isActive: Bool { UserDefaults.standard.bool(forKey: "TanzeelDemo") }
    static var scene: String { args.string(forKey: "demoScene") ?? "downloads" }
    static var lang: String { args.string(forKey: "demoLang") ?? "en" }
    static var onboardingStartPage: Int { args.integer(forKey: "demoPage") }
    static var autoplayOnboarding: Bool { scene == "film-onboarding" }
    static var isArabic: Bool { lang == "ar" }

    static let sampleStream = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8")!
    static let demoSite = URL(string: "https://files.example.com/atlas/")!

    /// Runs before any view exists.
    static func bootstrap() {
        guard isActive else { return }
        L10n.defaults.set(lang, forKey: L10n.storageKey)
        UserDefaults.standard.set(lang, forKey: L10n.storageKey)
        let showsOnboarding = scene == "onboarding" || scene == "film-onboarding"
        if scene == "paywall-a" { ProStore.shared.demoOverride(variant: .a) }
        if scene == "paywall-b" { ProStore.shared.demoOverride(variant: .b) }
        UserDefaults.standard.set(!showsOnboarding, forKey: OnboardingView.completedKey)
        UserDefaults.standard.set(8, forKey: AppSettings.Keys.maxConnections)
        AppSettings.batchStartedAt = Date().addingTimeInterval(-3 * 3600)
        if scene.hasPrefix("pad-") {
            seedFiles()
            UserDefaults.standard.removeObject(forKey: "pad.weights")
            UserDefaults.standard.set(["pad-two": 2, "pad-three": 3][scene] ?? 1, forKey: "pad.panes")
            UserDefaults.standard.set(["downloads", "browser", "files"], forKey: "pad.recent")
        }
    }

    // MARK: Sample data

    private static func name(_ ar: String, _ en: String) -> String { isArabic ? ar : en }

    static func seedItems() -> [DownloadItem] {
        let now = Date()
        func pieces(total: Int64, count: Int, done: Int) -> [DownloadPiece] {
            var result = DownloadManager.demoPieces(total: total, count: count)
            for i in result.indices {
                // Scatter the finished pieces a little so the bar looks like real parallel work.
                result[i].done = i < done || (i % 7 == 3 && i < done + 6)
            }
            return result
        }
        var items: [DownloadItem] = []

        let film = scene.hasPrefix("film")
        var big = DownloadItem(id: UUID(), url: URL(string: "https://files.example.com/atlas/Atlas-OS-4.2-arm64.iso")!,
                               fileName: "Atlas-OS-4.2-arm64.iso", hasCustomName: false, state: .downloading)
        big.totalBytes = 6_442_450_944
        big.pieces = pieces(total: big.totalBytes, count: 48, done: film ? 6 : 21)
        big.bytesWritten = big.pieces?.filter(\.done).reduce(0) { $0 + $1.length } ?? 0
        big.createdAt = now.addingTimeInterval(-300)
        items.append(big)

        var zip = DownloadItem(id: UUID(), url: URL(string: "https://files.example.com/design/Brand-Kit-2026.zip")!,
                               fileName: name("حقيبة-الهوية-2026.zip", "Brand-Kit-2026.zip"), hasCustomName: false, state: .downloading)
        zip.totalBytes = 1_288_490_188
        zip.pieces = pieces(total: zip.totalBytes, count: 24, done: film ? 4 : 17)
        zip.bytesWritten = zip.pieces?.filter(\.done).reduce(0) { $0 + $1.length } ?? 0
        zip.createdAt = now.addingTimeInterval(-240)
        items.append(zip)

        var expired = DownloadItem(id: UUID(), url: URL(string: "https://cdn.example.net/x/Course-Recordings-Week3.mp4")!,
                                   fileName: name("تسجيلات-الأسبوع-الثالث.mp4", "Course-Recordings-Week3.mp4"),
                                   hasCustomName: false, state: .paused)
        expired.totalBytes = 2_147_483_648
        expired.bytesWritten = 1_395_864_371
        expired.linkExpired = true
        expired.pageURL = demoSite
        expired.createdAt = now.addingTimeInterval(-3000)
        if !film { items.append(expired) }

        if scene == "queue" {
            // A queue: one file goes first, two wait their turn.
            manager_seedQueue(&items, now: now)
        }

        if scene == "player" {
            var movie = DownloadItem(id: UUID(), url: URL(string: "https://files.example.com/The-Lantern-Road.mp4")!,
                                     fileName: name("طريق-الفوانيس.mp4", "The-Lantern-Road.mp4"), hasCustomName: false, state: .downloading)
            movie.totalBytes = 1_460_000_000
            movie.pieces = pieces(total: movie.totalBytes, count: 48, done: 25)
            movie.bytesWritten = movie.pieces?.filter(\.done).reduce(0) { $0 + $1.length } ?? 0
            movie.createdAt = now
            items.insert(movie, at: 0)
        }

        let done: [(String, String, Int64, Double)] = [
            ("محاضرات-الفيزيولوجيا.pdf", "Physiology-Lectures.pdf", 48_234_496, 600),
            ("بودكاست-الحلقة-112.m4a", "Podcast-Episode-112.m4a", 96_468_992, 1500),
            ("رحلة-العائلة-2026.mp4", "Family-Trip-2026.mp4", 1_825_361_100, 2400),
            ("صور-الحفل.zip", "Event-Photos.zip", 734_003_200, 3600)
        ]
        for (ar, en, size, ago) in done {
            var item = DownloadItem(id: UUID(), url: URL(string: "https://files.example.com/\(en)")!,
                                    fileName: name(ar, en), hasCustomName: false, state: .completed)
            item.totalBytes = size
            item.bytesWritten = size
            item.completedAt = now.addingTimeInterval(-ago)
            item.createdAt = now.addingTimeInterval(-ago - 120)
            items.append(item)
        }
        return items
    }

    private static func manager_seedQueue(_ items: inout [DownloadItem], now: Date) {
        let waiting: [(String, String, Int64, Int64)] = [
            ("دورة-التصميم-الكاملة.zip", "Design-Course-Full.zip", 3_221_225_472, 0),
            ("محاضرة-التشريح-07.mp4", "Anatomy-Lecture-07.mp4", 912_261_120, 210_763_776)
        ]
        for (i, (ar, en, size, done)) in waiting.enumerated() {
            var item = DownloadItem(id: UUID(), url: URL(string: "https://files.example.com/\(en)")!,
                                    fileName: name(ar, en), hasCustomName: false, state: .waiting)
            item.totalBytes = size
            item.bytesWritten = done
            item.queued = true
            item.createdAt = now.addingTimeInterval(-200 + Double(i) * 10)
            items.append(item)
        }
        UserDefaults.standard.set(2, forKey: AppSettings.Keys.filesAtOnce)
    }

    /// Bytes per second shown for an active demo transfer (jittered so the numbers feel alive).
    static func speed(for item: DownloadItem) -> Double {
        let base: Double = item.isStream ? 9_400_000 : (item.totalBytes > 3_000_000_000 ? 31_500_000 : 14_200_000)
        return base * Double.random(in: 0.88...1.12)
    }

    // MARK: Scene script

    static func run(router: AppRouter) async {
        guard isActive else { return }
        let manager = DownloadManager.shared
        let browser = BrowserModel.shared
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

        switch scene {
        case "browser", "film-browser":
            router.tab = .browser
            await wait(0.4)
            browser.loadDemoPage()
            await wait(scene == "film-browser" ? 2.6 : 2.2)
            browser.catchLink(URL(string: "https://files.example.com/atlas/Atlas-OS-4.2-arm64-full.iso")!,
                              suggestedName: "Atlas-OS-4.2-full.iso")
        case "quality", "film-quality":
            router.tab = .browser
            await wait(0.4)
            browser.loadDemoPage()
            await wait(1.8)
            browser.prepareStream(sampleStream)
            if scene == "film-quality" {
                await wait(5.5)
                browser.pendingStream = nil
                await wait(0.6)
                router.tab = .downloads
                manager.demoAddStream(title: name("فيديو-الرحلة", "Trip-Video"), quality: "1080p")
            }
        case "paywall-a", "paywall-b":
            router.tab = .downloads
            await wait(0.3)
            ProStore.shared.presentedReason = .speed
        case "unzip":
            router.tab = .downloads
            await wait(1.2)
            manager.demoNotice(name("تم فك الضغط ✓", "Unzipped ✓"),
                               name("صور-الحفل — 24 ملف بمجلد جديد", "Event-Photos — 24 files in a new folder"))
        case "queue":
            router.tab = .downloads
            manager.transferFirstID = manager.items.first?.id
            await wait(0.8)
            NotificationCenter.default.post(name: .tanzeelDemoShowQueue, object: nil)
        case "player":
            await wait(0.6)
            if let movie = manager.items.first(where: { manager.items.first?.id == $0.id }) { PlaybackCenter.shared.open(movie) }
        case let name where name.hasPrefix("pad-"):
            // iPad store pictures: `-demoTurn landscape | portrait`
            await showPad(String(name.dropFirst(4)), router: router)
        case "whatsnew":
            break // the sheet shows itself
        case "barq-tour":
            // `-demoPage 0…2`
            router.tab = .files
            for key in ["barq.onboardingSeen", "barq.tourShown"] { UserDefaults.standard.removeObject(forKey: key) }
            await wait(0.6)
            BarqHost.shared.open()
        case "barq":
            // Barq's own demo screens: `-demo what | who | receive | progress | done | web | …`
            router.tab = .files
            UserDefaults.standard.set(true, forKey: "barq.onboardingSeen")
            await wait(0.6)
            BarqHost.shared.open()
        case "barq-paywall":
            router.tab = .files
            await wait(0.4)
            ProStore.shared.demoOverride(variant: .a)
            ProStore.shared.presentedReason = .barq
        case "barq-empty":
            clearFiles()
            router.tab = .files
        case "files", "unzipped":
            seedFiles()
            await wait(0.4)
            if scene == "files" {
                router.reveal(DownloadPaths.documents)
            } else {
                router.reveal(DownloadPaths.documents.appendingPathComponent(name("صور-الحفل", "Event-Photos"), isDirectory: true))
                await wait(1.0)
                manager.demoNotice(name("تم فك الضغط ✓", "Unzipped ✓"),
                                   name("صور-الحفل — 24 ملف", "Event-Photos — 24 files"))
            }
        case "film-downloads":
            router.tab = .downloads
            await wait(6)
            manager.demoFinishSmallest()
        default:
            router.tab = .downloads
        }
    }
}
extension DemoDirector {
    static func turn(_ way: String?) async {
        guard let way, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: way == "landscape" ? .landscapeRight : .portrait)) { error in
            NSLog("turn: \(error)")
        }
        try? await Task.sleep(for: .seconds(1.5))
    }

    private static func showPad(_ name: String, router: AppRouter) async {
        await turn(args.string(forKey: "demoTurn"))
        let browser = BrowserModel.shared
        switch name {
        case "two", "three", "browser":
            router.tab = .browser
            browser.loadDemoPage()
        case "files":
            router.tab = .files
        default:
            router.tab = .downloads
        }
    }

    static var contractName: String { name("العقد-النهائي.pdf", "Final-Contract.pdf") }

    /// A page that iOS can draw a preview of.
    private static func drawContract(_ url: URL) {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        try? UIGraphicsPDFRenderer(bounds: page).writePDF(to: url) { pdf in
            pdf.beginPage()
            UIColor.white.setFill(); pdf.fill(page)
            let title = name("العقد النهائي", "Final contract") as NSString
            let style = NSMutableParagraphStyle(); style.alignment = isArabic ? .right : .left
            title.draw(in: CGRect(x: 56, y: 64, width: 483, height: 50),
                       withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.black, .paragraphStyle: style])
            UIColor(white: 0.82, alpha: 1).setFill()
            for (i, width) in [483, 460, 474, 300, 0, 483, 440, 470, 455, 220, 0, 483, 465, 380].enumerated() where width > 0 {
                pdf.fill(CGRect(x: isArabic ? 539 - width : 56, y: 150 + i * 28, width: width, height: 10))
            }
            UIColor.black.setFill()
            pdf.fill(CGRect(x: isArabic ? 339 : 56, y: 730, width: 200, height: 2))
        }
    }

    static func clearFiles() {
        let root = DownloadPaths.documents
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Sample files for the My Files shots. Sparse files: real sizes on screen, no disk used.
    static func seedFiles() {
        let fm = FileManager.default
        let root = DownloadPaths.documents
        if let old = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for url in old { try? fm.removeItem(at: url) }
        }
        func file(_ path: String, _ bytes: Int64, daysAgo: Double) {
            let url = root.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: nil)
            if let h = try? FileHandle(forWritingTo: url) { try? h.truncate(atOffset: UInt64(bytes)); try? h.close() }
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
        }
        let photos = name("صور-الحفل", "Event-Photos")
        for i in 1...24 { file("\(photos)/IMG_\(4100 + i).jpg", Int64(2_400_000 + i * 91_000), daysAgo: 0.02) }
        file(name("صور-الحفل.zip", "Event-Photos.zip"), 61_800_000, daysAgo: 0.03)
        file(name("محاضرات/المحاضرة-1.mp4", "Lectures/Lecture-01.mp4"), 412_000_000, daysAgo: 3)
        file(name("محاضرات/المحاضرة-2.mp4", "Lectures/Lecture-02.mp4"), 398_000_000, daysAgo: 2)
        file(name("محاضرات/الملخص.pdf", "Lectures/Summary.pdf"), 4_800_000, daysAgo: 2)
        file(name("مشروع-التخرج.zip", "Graduation-Project.zip"), 148_000_000, daysAgo: 1)
        if scene.hasPrefix("pad-") { drawContract(root.appendingPathComponent(contractName)) } else { file(contractName, 1_350_000, daysAgo: 5) }
        file("Atlas-OS-4.2-arm64.iso", 6_442_450_944, daysAgo: 0.5)
        file(name("بودكاست-الحلقة-12.m4a", "Podcast-Episode-12.m4a"), 58_000_000, daysAgo: 4)
    }
}

extension Notification.Name {
    static let tanzeelDemoShowQueue = Notification.Name("tanzeel.demo.showQueue")
}
#endif
