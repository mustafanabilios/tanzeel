#if DEBUG
import Foundation

/// Debug builds only: `-ReliabilityURL <link>` starts that link by itself and writes one line a
/// second to `reliability.log`, so CI can check the engines against a misbehaving local server.
@MainActor
enum ReliabilityProbe {
    /// The CI simulator has no working background-transfer service: `-ReliabilityForeground YES`
    /// runs the same engines on ordinary sessions.
    nonisolated static func configuration(_ identifier: String) -> URLSessionConfiguration {
        UserDefaults.standard.bool(forKey: "ReliabilityForeground") ? .default : .background(withIdentifier: identifier)
    }

    static func runIfAsked() async {
        guard let text = UserDefaults.standard.string(forKey: "ReliabilityURL"), let url = URL(string: text) else { return }
        let log = DownloadPaths.support.appendingPathComponent("reliability.log")
        try? FileManager.default.removeItem(at: log)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let started = Date()
        func write(_ line: String) {
            guard let handle = try? FileHandle(forWritingTo: log) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((String(format: "%.0f ", Date().timeIntervalSince(started)) + line + "\n").utf8))
        }
        let manager = DownloadManager.shared
        for item in manager.items { manager.remove(item.id, deleteFile: true) }
        if url.pathExtension == "m3u8" {
            do {
                let info = try await StreamInspector.inspect(url: url, headers: [:])
                guard let best = info.variants.first else { write("state=failed no variants"); return }
                manager.addStream(StreamChoice(kind: .hls, streamURL: url, headers: [:], variant: best,
                                               audioOnly: false, title: "reliability", estimatedBytes: 6_500_000))
            } catch { write("state=failed inspect \(error)"); return }
        } else {
            _ = manager.add(urls: [url], customName: "reliability.bin")
        }
        while !Task.isCancelled {
            if let item = manager.items.first {
                write("state=\(item.state) percent=\(String(format: "%.1f", item.fraction * 100)) bytes=\(item.bytesWritten) speed=\(Int(manager.speeds[item.id] ?? 0)) lane=\(item.connectionLimit ?? 0) expired=\(item.linkExpired == true) note=\(item.note ?? "-") error=\(item.errorMessage ?? "-") file=\(item.localURL?.path ?? "-")")
                if item.state == .completed { return }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
#endif
