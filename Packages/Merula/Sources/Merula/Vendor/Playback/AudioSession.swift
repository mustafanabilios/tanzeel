import AVFoundation

nonisolated enum AudioSession {
    /// Activating can block, so it never happens on the main thread.
    @concurrent
    static func activate(forVideo: Bool) async {
        let session = AVAudioSession.sharedInstance()
        do {
            let mode: AVAudioSession.Mode = forVideo ? .moviePlayback : .default
            if session.category != .playback || session.mode != mode { try session.setCategory(.playback, mode: mode) }
            try session.setActive(true)
        } catch {
            Log.playback.error("Audio session: \(error.localizedDescription, privacy: .public)")
        }
    }

    @concurrent
    static func deactivate() async {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
