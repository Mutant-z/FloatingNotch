import CoreGraphics
import Foundation

struct IslandOptions: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case automatic, original, floating, manual
    }

    var mode = Mode.floating
    var dwell = 300.0
    var fullscreenHover = false
    var showHUD = true

    func enabled(safeTop: CGFloat) -> Bool {
        safeTop == 0 && mode != .original
    }
}

struct IslandProfile: Equatable {
    let frame: CGRect
    let visible: CGRect
    let scale: CGFloat
    let fullscreen: Bool?

    var height: CGFloat {
        let reserved = min(frame.height, frame.maxY - visible.maxY)
        return floor(min(22, max(0, reserved - 4)) * scale) / scale
    }

    var hotZone: CGRect {
        CGRect(x: frame.midX - 40, y: frame.maxY - 3, width: 80, height: 3)
    }

    func panel(_ size: CGSize) -> CGRect {
        let width = min(size.width, frame.width)
        let height = min(size.height, frame.height)
        let left = ((frame.midX - width / 2) * scale).rounded() / scale
        return CGRect(x: left, y: frame.maxY - height, width: width, height: height)
    }

    func mayHover(_ options: IslandOptions) -> Bool {
        options.mode != .manual && fullscreen != nil
            && (fullscreen == false || options.fullscreenHover || options.mode == .floating)
    }
}

struct IslandPolicy {
    enum Phase: Equatable { case hidden, compact, hud, expanded }
    var pauseDeadline: TimeInterval = 0
    var hudDeadline: TimeInterval = 0
    var avoiding = false

    mutating func playbackChanged(playing: Bool, now: TimeInterval) {
        pauseDeadline = playing ? 0 : now + 2
    }

    func phase(profile: IslandProfile?, options: IslandOptions, playing: Bool,
               musicEnabled: Bool, open: Bool, locked: Bool, now: TimeInterval) -> Phase {
        guard let profile, !locked else { return .hidden }
        if open { return .expanded }
        if options.showHUD && hudDeadline > now { return .hud }
        guard options.mode != .manual,
              (profile.fullscreen == false || options.mode == .floating), profile.height >= 16,
              profile.frame.width >= 100, !avoiding,
              options.mode == .floating || (musicEnabled && (playing || pauseDeadline > now)) else { return .hidden }
        return .compact
    }
}
