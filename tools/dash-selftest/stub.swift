import Foundation
func tr(_ ar: String, _ en: String) -> String { en }
enum DownloadPaths {
    static var support: URL { FileManager.default.temporaryDirectory }
    static func fileSize(_ url: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value }
}
