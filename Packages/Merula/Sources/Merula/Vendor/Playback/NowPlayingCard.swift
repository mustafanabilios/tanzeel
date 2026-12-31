import MediaPlayer
import SahraCore
import UIKit

/// The Lock Screen, Control Center and headphone buttons.
final class NowPlayingCard {
    private weak var center: PlaybackCenter?
    private var artworkID: UUID?
    private var artwork: MPMediaItemArtwork?
    private var isConnected = false

    func connect(to center: PlaybackCenter) {
        self.center = center
        guard !isConnected else { return }
        isConnected = true
        let commands = MPRemoteCommandCenter.shared()
        handle(commands.playCommand) { $0.resume() }
        handle(commands.pauseCommand) { $0.pause() }
        handle(commands.togglePlayPauseCommand) { $0.togglePlayPause() }
        handle(commands.stopCommand) { $0.pause() }
        handle(commands.nextTrackCommand) { $0.next() }
        handle(commands.previousTrackCommand) { $0.previous() }
        handle(commands.skipForwardCommand) { $0.skip($0.skipSeconds) }
        handle(commands.skipBackwardCommand) { $0.skip(-$0.skipSeconds) }
        commands.changePlaybackPositionCommand.addTarget { [weak center] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent, let center, center.item != nil else { return .noActionableNowPlayingItem }
            center.seek(to: event.positionTime)
            return .success
        }
        commands.changePlaybackRateCommand.supportedPlaybackRates = PlaybackSpeed.all.map { NSNumber(value: $0) }
        commands.changePlaybackRateCommand.addTarget { [weak center] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent, let center, center.item != nil else { return .noActionableNowPlayingItem }
            center.setSpeed(Double(event.playbackRate))
            return .success
        }
    }

    private func handle(_ command: MPRemoteCommand, _ action: @escaping (PlaybackCenter) -> Void) {
        command.addTarget { [weak self] _ in
            guard let center = self?.center, center.item != nil else { return .noActionableNowPlayingItem }
            action(center)
            return .success
        }
    }

    func update(for center: PlaybackCenter) {
        let info = MPNowPlayingInfoCenter.default()
        guard let item = center.item, center.phase != .failed else {
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
            return
        }
        let commands = MPRemoteCommandCenter.shared()
        commands.nextTrackCommand.isEnabled = center.hasNext
        commands.previousTrackCommand.isEnabled = item.isAudio || center.hasPrevious
        // Track buttons for music, skip buttons for films.
        let skips = !item.isAudio && !center.hasNext && !center.hasPrevious
        for command in [commands.skipForwardCommand, commands.skipBackwardCommand] {
            command.isEnabled = skips
            command.preferredIntervals = [NSNumber(value: center.skipSeconds)]
        }

        var card: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: center.clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: center.phase == .playing ? center.speed : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: center.speed,
            MPNowPlayingInfoPropertyMediaType: item.isAudio ? MPNowPlayingInfoMediaType.audio.rawValue : MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if center.clock.duration > 0 { card[MPMediaItemPropertyPlaybackDuration] = center.clock.duration }
        if let artist = item.artist ?? item.seriesName { card[MPMediaItemPropertyArtist] = artist }
        if let album = item.album { card[MPMediaItemPropertyAlbumTitle] = album }
        if artworkID == item.id, let artwork { card[MPMediaItemPropertyArtwork] = artwork }
        info.nowPlayingInfo = card
        info.playbackState = center.isPlaying ? .playing : .paused

        guard artworkID != item.id else { return }
        artworkID = item.id
        artwork = nil
        let id = item.id
        Task { [weak self, weak center] in
            guard let image = await ArtworkStore.shared.image(for: id, pixels: 720), let self, self.artworkID == id else { return }
            self.artwork = Self.wrap(image)
            if let center { self.update(for: center) }
        }
    }

    /// The system asks for the picture on its own thread, so this must not belong to the main actor.
    private nonisolated static func wrap(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
