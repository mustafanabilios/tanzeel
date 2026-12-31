import SwiftUI
import UIKit

extension UserDefaults {
    /// Merula's settings stay apart from Tanzeel's.
    nonisolated(unsafe) static let merula = UserDefaults(suiteName: "com.mustafanabil.tanzeel.merula") ?? .standard
}

/// Merula's texts follow the language chosen inside Tanzeel, not only the phone's. They live in Tanzeel's own table.
nonisolated enum MerulaText {
    nonisolated(unsafe) static var bundle = Bundle.main
    nonisolated(unsafe) static var locale = Locale.current

    /// A page of the studio's site, in Arabic when Tanzeel is.
    static func page(_ name: String) -> URL {
        URL(string: "https://mnapp.pages.dev/" + (locale.language.languageCode?.identifier == "ar" ? "ar/" : "") + name)!
    }
}

extension String {
    nonisolated init(here text: String.LocalizationValue) {
        self.init(localized: text, bundle: MerulaText.bundle, locale: MerulaText.locale)
    }
}

/// Stands in for the app delegate Merula has on its own: the rotate button holds the player in landscape until it closes.
/// Tanzeel's delegate asks `Merula.shared.orientations`.
enum AppDelegate {
    static var orientations: UIInterfaceOrientationMask = .allButUpsideDown

    static func hold(_ mask: UIInterfaceOrientationMask, in scene: UIWindowScene?) {
        guard orientations != mask else { return }
        orientations = mask
        guard let scene else { return }
        var top = scene.keyWindow?.rootViewController
        while let next = top {
            next.setNeedsUpdateOfSupportedInterfaceOrientations()
            top = next.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}
