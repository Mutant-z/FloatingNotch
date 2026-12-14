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

struct IslandLayoutMetrics {
    let height: CGFloat
    let topOffset: CGFloat = 1
    let leading: CGFloat = 6
    let trailing: CGFloat = 10
    let spacing: CGFloat = 9
    let spectrumWidth: CGFloat = 32
    var artworkSize: CGFloat { min(24, max(0, height - 3)) }
    var width: CGFloat { leading + artworkSize + spacing + spectrumWidth + trailing }
    var size: CGSize { CGSize(width: width, height: height) }
}

struct IslandProfile: Equatable {
    let frame: CGRect
    let visible: CGRect
    let scale: CGFloat
    let fullscreen: Bool?

    static func coversDisplay(_ display: CGRect, window: CGRect) -> Bool {
        abs(display.minX - window.minX) <= 1 && abs(display.maxX - window.maxX) <= 1
            && abs(display.minY - window.minY) <= 1 && abs(display.maxY - window.maxY) <= 1
    }

    var height: CGFloat {
        let reserved = min(frame.height, frame.maxY - visible.maxY)
        guard reserved >= 20 else { return 0 }
        return floor(min(28, reserved - 2) * scale) / scale
    }

    var metrics: IslandLayoutMetrics { IslandLayoutMetrics(height: height) }
    var capsule: CGRect { panel(metrics.size).offsetBy(dx: 0, dy: -metrics.topOffset) }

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
            && (fullscreen == false || options.fullscreenHover)
    }
}

struct IslandPolicy {
    enum Phase: Equatable { case hidden, compact, notification, hud, expanded }
    var hasNotification = false
    var pauseDeadline: TimeInterval = 0
    var hudDeadline: TimeInterval = 0
    var avoiding = false
    var explicitFullscreenOpen = false

    mutating func playbackChanged(playing: Bool, now: TimeInterval) {
        pauseDeadline = playing ? 0 : now + 2
    }

    func phase(profile: IslandProfile?, options: IslandOptions, playing: Bool,
               musicEnabled: Bool, open: Bool, locked: Bool, now: TimeInterval) -> Phase {
        guard let profile, !locked, let fullscreen = profile.fullscreen else { return .hidden }
        if fullscreen { return open && explicitFullscreenOpen ? .expanded : .hidden }
        if open { return .expanded }
        if options.showHUD && hudDeadline > now { return .hud }
        if options.mode != .manual && hasNotification { return .notification }
        guard options.mode != .manual,
              profile.height > 0,
              profile.frame.width >= 100, !avoiding,
              options.mode == .floating || (musicEnabled && (playing || pauseDeadline > now)) else { return .hidden }
        return .compact
    }
}
