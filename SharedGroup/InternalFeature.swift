import Foundation

/// Personal-build switches. App Store archives do not define `TANZEEL_INTERNAL`,
/// so Release builds compile these off and keep the stricter media rules.
enum InternalFeature {
    /// Capture YouTube qualities and audio formats in the in-app browser.
    /// Debug builds define the flag. A personal TestFlight archive can define it
    /// with the workflow input `internal=true`. App Store builds leave it unset.
    static var youtubeCaptureEnabled: Bool {
        #if TANZEEL_INTERNAL
        true
        #else
        false
        #endif
    }
}
