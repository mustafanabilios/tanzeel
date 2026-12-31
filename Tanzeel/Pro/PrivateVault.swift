import Foundation
import LocalAuthentication
import Observation

/// Pro: files moved here leave the Files app and open only after Face ID / passcode.
@MainActor
@Observable
final class PrivateVault {
    static let shared = PrivateVault()
    private(set) var isUnlocked = false

    private init() {}

    static var folder: URL {
        let url = DownloadPaths.support.appendingPathComponent("Private", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = false
            var u = url
            try? u.setResourceValues(values)
        }
        return url
    }

    func unlock() async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                      localizedReason: tr("افتح المجلد الخاص", "Open your private folder"))
            isUnlocked = ok
            return ok
        } catch {
            return false
        }
    }

    /// Also when the app leaves the screen.
    func lock() { if isUnlocked { isUnlocked = false } }

    #if DEBUG
    func probeUnlock() { isUnlocked = true }
    #endif
}
