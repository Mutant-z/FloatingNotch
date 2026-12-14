import CoreGraphics
import Foundation

@main
enum IslandPolicyTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: Bool, _ name: String) {
            precondition(condition, name)
            checks += 1
        }
        nonisolated func screen(_ reserve: CGFloat = 26, fullscreen: Bool? = false) -> IslandProfile {
            let frame = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
            return IslandProfile(frame: frame, visible: CGRect(x: -1920, y: 370, width: 1920,
                height: 1010 - reserve), scale: 2, fullscreen: fullscreen)
        }
        var options = IslandOptions()
        var policy = IslandPolicy()
        check(options.mode == .floating, "default persistent island")
        check(policy.phase(profile: screen(), options: options, playing: false,
                           musicEnabled: false, open: false, locked: false, now: 10) == .compact,
              "persistent idle without media")
        check(policy.phase(profile: screen(fullscreen: true), options: options, playing: false,
                           musicEnabled: false, open: false, locked: false, now: 10) == .hidden,
              "desktop persistence excludes fullscreen")
        check(!screen(fullscreen: true).mayHover(options), "persistent island respects fullscreen preference")
        func phase(_ profile: IslandProfile? = screen(), playing: Bool = true,
                   enabled: Bool = true, open: Bool = false, locked: Bool = false,
                   now: Double = 10) -> IslandPolicy.Phase {
            policy.phase(profile: profile, options: options, playing: playing, musicEnabled: enabled,
                         open: open, locked: locked, now: now)
        }
        check(phase(screen(fullscreen: nil)) == .hidden, "unstable desktop")
        check(phase(screen(fullscreen: true), open: true) == .hidden, "stale open")
        policy.explicitFullscreenOpen = true
        check(phase(screen(fullscreen: true), open: true) == .expanded, "explicit fullscreen open")
        check(phase(screen(fullscreen: nil), open: true) == .hidden, "unstable even when requested")
        policy.explicitFullscreenOpen = false
        options.mode = .automatic
        check(options.enabled(safeTop: 0), "flat")
        check(!options.enabled(safeTop: 32), "physical")
        check(phase(nil, open: true) == .hidden, "unplug")
        check(phase(screen(0)) == .hidden, "auto hide")
        check(phase(screen(19)) == .hidden, "insufficient")
        check(phase(screen(20)) == .compact && screen(20).height == 18, "minimum")
        check(screen(26).height == 24 && screen(33).height == 28, "cap")
        for reserve in 20...36 {
            let profile = screen(CGFloat(reserve))
            check(profile.metrics.artworkSize == min(24, CGFloat(reserve - 5)), "artwork size")
            check(profile.capsule.minY > profile.visible.maxY && profile.capsule.maxY < profile.frame.maxY, "safe bounds")
        }
        check(phase(screen(fullscreen: nil)) == .hidden, "unknown")
        check(phase(screen(fullscreen: true)) == .hidden, "other application")
        check(phase(playing: false) == .hidden, "idle")
        check(phase(enabled: false) == .hidden, "music disabled")
        check(phase(open: true, locked: true) == .hidden, "lock")
        check(screen().panel(CGSize(width: 640, height: 190)) == CGRect(x: -1280, y: 1190,
            width: 640, height: 190), "negative origin")
        check(screen().panel(CGSize(width: 4000, height: 2000)) == screen().frame, "constrained")
        check(IslandProfile.coversDisplay(screen().frame, window: screen().frame), "borderless fullscreen")
        check(!IslandProfile.coversDisplay(screen().frame, window: screen().visible), "maximized below menu bar")
        check(!IslandProfile.coversDisplay(screen().frame, window: screen().frame.offsetBy(dx: 1920, dy: 0)), "other display")
        check(screen().hotZone.contains(CGPoint(x: -960, y: 1379)), "trigger")
        check(!screen().hotZone.contains(CGPoint(x: -960, y: 1376)), "outside trigger")
        check(!screen(fullscreen: true).mayHover(options), "no fullscreen hover")
        options.fullscreenHover = true
        check(screen(fullscreen: true).mayHover(options), "opt in")
        check(!screen(fullscreen: nil).mayHover(options), "unstable")
        options.mode = .manual
        check(phase() == .hidden && !screen().mayHover(options), "manual")
        check(phase(open: true) == .expanded, "manual open")
        options.mode = .original
        check(!options.enabled(safeTop: 0), "rollback")
        options.mode = .floating
        check(!options.enabled(safeTop: 32), "protect camera")
        options.mode = .automatic
        policy.avoiding = true
        check(phase() == .hidden, "avoid")
        policy.avoiding = false
        policy.playbackChanged(playing: false, now: 8.1)
        check(phase(playing: false) == .compact, "pause grace")
        check(phase(playing: false, now: 10.1) == .hidden, "pause expired")
        policy.playbackChanged(playing: true, now: 10)
        check(phase(now: 10.1) == .compact && policy.pauseDeadline == 0, "resume")
        policy.hudDeadline = 11.2
        check(phase(screen(fullscreen: true)) == .hidden, "no fullscreen HUD")
        check(phase(screen(fullscreen: nil)) == .hidden, "no unstable HUD")
        check(phase() == .hud, "temporary")
        check(phase(open: true) == .expanded, "panel priority")
        check(phase(locked: true) == .hidden, "lock priority")
        check(phase(screen(fullscreen: true), now: 11.2) == .hidden, "fresh decision")
        options.showHUD = false
        check(phase() == .compact, "HUD opt out")
        let displays = ["external": options, "internal": IslandOptions()]
        let data = try JSONEncoder().encode(displays)
        let decoded = try JSONDecoder().decode([String: IslandOptions].self, from: data)
        check(decoded == displays, "preferences")
        print("PASS: \(checks) island policy checks")
    }
}
