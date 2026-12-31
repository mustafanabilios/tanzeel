import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Screen brightness and system volume for the player's vertical swipes.
///
/// Brightness goes through the screen and is put back when the player closes. iOS has no call to set the volume,
/// so the slider of the system's own volume view is moved; that also hides the system's volume overlay.
/// The Simulator has neither.
final class SystemLevels {
    let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
    private var originalBrightness: CGFloat?
    private weak var screen: UIScreen?

    init() {
        volumeView.alpha = 0.01
        volumeView.isAccessibilityElement = false
        volumeView.accessibilityElementsHidden = true
    }

    func attach(to screen: UIScreen?) { self.screen = screen }

    var brightness: Double {
        get { Double(screen?.brightness ?? 0.5) }
        set {
            guard let screen else { return }
            if originalBrightness == nil { originalBrightness = screen.brightness }
            screen.brightness = CGFloat(min(max(newValue, 0), 1))
        }
    }

    func restoreBrightness() {
        if let originalBrightness { screen?.brightness = originalBrightness }
        originalBrightness = nil
    }

    var volume: Double {
        get { Double(AVAudioSession.sharedInstance().outputVolume) }
        set { volumeView.subviews.compactMap { $0 as? UISlider }.first?.setValue(Float(min(max(newValue, 0), 1)), animated: false) }
    }
}
