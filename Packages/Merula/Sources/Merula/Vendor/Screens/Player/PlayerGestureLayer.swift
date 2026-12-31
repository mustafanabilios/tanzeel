import SahraCore
import SwiftUI
import UIKit

/// Touches on the picture. UIKit recognisers, because taps, holds and drags have to give way to each other precisely.
struct PlayerGestureLayer: UIViewRepresentable {
    let player: PlaybackCenter
    let interface: PlayerInterface
    let levels: SystemLevels
    let preferences: PlaybackPreferences

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTap))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.hold))
        hold.minimumPressDuration = 0.4
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch))
        for recogniser in [double, single, hold, pan, pinch] as [UIGestureRecognizer] {
            recogniser.delegate = coordinator
            view.addGestureRecognizer(recogniser)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureLayer
        private var drag: PlayerGestures.Drag?
        private var dragStart = CGPoint.zero
        private var startLevel = 0.0
        private var startTime = 0.0
        private var skipTotal = 0.0
        private var lastSkip: (forward: Bool, at: Date)?
        private let tick = UIImpactFeedbackGenerator(style: .light)

        init(_ parent: PlayerGestureLayer) { self.parent = parent }

        private var player: PlaybackCenter { parent.player }
        private var interface: PlayerInterface { parent.interface }

        @objc func singleTap(_ gesture: UITapGestureRecognizer) {
            if interface.panel != nil { return interface.closePanel() }
            interface.toggle()
        }

        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard !interface.isLocked, interface.panel == nil, let view = gesture.view else { return }
            switch PlayerGestures.zone(x: gesture.location(in: view).x, width: view.bounds.width) {
            case .center: player.togglePlayPause()
            case .leading: skip(forward: false)
            case .trailing: skip(forward: true)
            }
            tick.impactOccurred()
        }

        /// Quick repeated double taps add up in one indicator.
        private func skip(forward: Bool) {
            guard player.isSeekable else { return }
            let seconds = player.skipSeconds
            if let lastSkip, lastSkip.forward == forward, Date().timeIntervalSince(lastSkip.at) < 1 { skipTotal += seconds } else { skipTotal = seconds }
            lastSkip = (forward, Date())
            player.skip(forward ? seconds : -seconds)
            interface.indicator = .skip(seconds: skipTotal, forward: forward)
            interface.release(after: 0.7)
        }

        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard parent.preferences.longPressBoosts, !interface.isLocked, interface.panel == nil else { return }
            switch gesture.state {
            case .began:
                guard player.isPlaying else { return }
                tick.impactOccurred()
                interface.hide()
                player.setBoost(true)
            case .ended, .cancelled, .failed: player.setBoost(false)
            default: break
            }
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .ended, !interface.isLocked, interface.panel == nil else { return }
            let new: PictureFit = gesture.scale > 1.08 ? .fill : gesture.scale < 0.92 ? .fit : player.fit
            guard new != player.fit else { return }
            player.setFit(new)
            player.show(new.name, symbol: new.symbol)
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard !interface.isLocked, interface.panel == nil, let view = gesture.view else { return }
            let moved = gesture.translation(in: view)
            switch gesture.state {
            case .began:
                dragStart = gesture.location(in: view)
                dragStart.x -= moved.x
                dragStart.y -= moved.y
                drag = nil
            case .changed:
                if drag == nil { begin(moved, in: view) }
                follow(moved, in: view)
            case .ended:
                if drag == .seek, case .seek(let target, _) = interface.indicator {
                    player.seek(to: target)
                    interface.indicator = nil
                } else if drag != nil {
                    interface.release()
                }
                drag = nil
            case .cancelled, .failed:
                interface.indicator = nil
                drag = nil
            default: break
            }
        }

        private func begin(_ moved: CGPoint, in view: UIView) {
            let safe = view.window?.safeAreaInsets ?? .zero
            drag = PlayerGestures.drag(start: (dragStart.x, dragStart.y), translation: (moved.x, moved.y),
                                       size: (view.bounds.width, view.bounds.height),
                                       edge: (max(safe.top, 24) + 16, max(safe.bottom, 20) + 16, 22))
            switch drag {
            case .seek where !player.isSeekable || player.clock.duration <= 0: drag = nil
            case .seek: startTime = player.clock.time
            case .brightness: startLevel = parent.levels.brightness
            case .volume: startLevel = parent.levels.volume
            case nil: break
            }
        }

        private func follow(_ moved: CGPoint, in view: UIView) {
            switch drag {
            case .seek:
                let duration = player.clock.duration
                let offset = PlayerGestures.seekOffset(translation: moved.x, width: view.bounds.width, duration: duration, sensitivity: parent.preferences.seekSensitivity)
                let target = min(max(startTime + offset, 0), duration)
                interface.indicator = .seek(target: target, delta: target - startTime)
            case .brightness:
                let level = min(max(startLevel + PlayerGestures.levelOffset(translation: moved.y, height: view.bounds.height), 0), 1)
                parent.levels.brightness = level
                interface.indicator = .brightness(level)
            case .volume:
                let level = min(max(startLevel + PlayerGestures.levelOffset(translation: moved.y, height: view.bounds.height), 0), 1)
                parent.levels.volume = level
                interface.indicator = .volume(level)
            case nil: break
            }
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
    }
}

extension PictureFit {
    var name: String {
        switch self {
        case .fit: String(here: "Whole picture")
        case .fill: String(here: "Fill the screen")
        case .stretch: String(here: "Stretch")
        }
    }

    var symbol: String {
        switch self {
        case .fit: "arrow.down.right.and.arrow.up.left"
        case .fill: "arrow.up.left.and.arrow.down.right"
        case .stretch: "arrow.left.and.right"
        }
    }
}
