import Foundation
import SwiftUI

/// User preferences. Views observe the shared instance; background code reads the static accessors.
final class BarqSettings: ObservableObject {
    static let shared = BarqSettings()

    private enum Key {
        static let deviceName = "barq.deviceName"
        static let deviceID = "barq.deviceID"
        static let saveMedia = "barq.saveMediaToPhotos"
        static let onboarded = "barq.onboarded"
        static let sawIntro = "barq.sawIntro"
    }

    private let defaults = UserDefaults.standard

    @Published var deviceName: String {
        didSet { defaults.set(deviceName, forKey: Key.deviceName) }
    }

    @Published var saveMediaToPhotos: Bool {
        didSet { defaults.set(saveMediaToPhotos, forKey: Key.saveMedia) }
    }

    @Published var onboarded: Bool {
        didSet { defaults.set(onboarded, forKey: Key.onboarded) }
    }

    /// The pages that explain Barq the first time.
    @Published var sawIntro: Bool {
        didSet { defaults.set(sawIntro, forKey: Key.sawIntro) }
    }

    let deviceID: String

    private init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [Key.saveMedia: false])
        deviceName = defaults.string(forKey: Key.deviceName) ?? ""
        saveMediaToPhotos = defaults.bool(forKey: Key.saveMedia)
        onboarded = defaults.bool(forKey: Key.onboarded)
        sawIntro = true // Tanzeel's tour comes first
        if let id = defaults.string(forKey: Key.deviceID) {
            deviceID = id
        } else {
            let id = UUID().uuidString
            defaults.set(id, forKey: Key.deviceID)
            deviceID = id
        }
    }

    /// The name other devices see.
    var displayName: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? BarqL10n.text("iPhone") : trimmed
    }

    // Thread-safe reads for non-UI code.
    static var saveMediaToPhotos: Bool { UserDefaults.standard.bool(forKey: Key.saveMedia) }
}
