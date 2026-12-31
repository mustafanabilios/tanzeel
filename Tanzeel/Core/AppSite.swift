import Foundation

/// Tanzeel's pages on the site of all his apps, in Arabic when the app is.
enum AppSite {
    static var privacy: URL { page("privacy") }
    static var support: URL { page("support") }

    private static func page(_ name: String) -> URL {
        URL(string: "https://mnapp.pages.dev/" + (L10n.isArabic ? "ar/" : "") + "tanzeel/" + name)!
    }
}
