import AppKit
import SwiftUI

/// Runs the production IslandController and FloatingIsland against the real
/// NSScreen layout and real NSPanels. It does not need synthetic mouse or key
/// events: pointer state is injected, so it stays usable without accessibility
/// permission. Real first-click routing, Finder drags and hot-plugging still
/// require the manual steps in docs/06-验收标准.md.
@main
struct RealScreenCheck {
    final class Pointer {
        var location: CGPoint
        var pressed = false
        init(_ location: CGPoint) { self.location = location }
    }

    struct Session {
        let screen: NSScreen
        let id: String
        let model: BoringViewModel
        let panel: NSPanel
        let controller: IslandController
        let pointer: Pointer
    }

    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        _ = NSApp.setActivationPolicy(.accessory)

        var checks = 0
        func check(_ condition: Bool, _ name: String) {
            precondition(condition, name)
            checks += 1
        }
        func pause(_ milliseconds: Int) async {
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }

        print("Displays: \(NSScreen.screens.count)")
        let eligible: [(screen: NSScreen, id: String)] = NSScreen.screens.compactMap { screen in
            guard let id = screen.displayUUID else {
                print("SKIP: \(screen.localizedName) has no persistent UUID")
                return nil
            }
            let snapshot = makeProfile(for: screen)
            let reserved = screen.frame.maxY - screen.visibleFrame.maxY
            print(String(format: "%@ · safeTop %.0f · reserved %.0f · capsule %.0f · 1x/2x %.0f",
                         screen.localizedName, screen.safeAreaInsets.top, reserved,
                         snapshot.height, screen.backingScaleFactor))
            if screen.safeAreaInsets.top > 0 {
                let model = BoringViewModel()
                model.screenUUID = id
                let panel = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                let controller = IslandController(window: panel, model: model)
                controller.start()
                check(controller.original, "physical notch stays on original layout")
                check(panel.frame == snapshot.panel(windowSize), "original window frame")
                let message = IslandNotification(bundleIdentifier: "fixture", appName: "Test", title: "Title", body: "Body")
                NotificationCoordinator.shared.events.send((id, message))
                check(controller.phase == .notification, "physical notch receives banner")
                check(controller.bannerSize?.height == screen.safeAreaInsets.top + 80, "content clears camera")
                let root = FloatingIsland(controller: controller, model: model)
                let renderer = ImageRenderer(content: root.frame(width: windowSize.width, height: windowSize.height))
                check(renderer.cgImage != nil, "native notification renders")
                NotificationCoordinator.shared.clear.send()
                check(controller.original && controller.banner == nil, "restores native layout")
                panel.close()
                print("PASS: native notch routing, notification placement, rendering and restoration on \(screen.localizedName)")
                return nil
            }
            guard snapshot.height > 0 else { return nil }
            return (screen, id)
        }
        guard !eligible.isEmpty else {
            print("SKIP: real-screen acceptance needs a notchless display with at least 20 pt of reserved space")
            return
        }

        // Geometry on every eligible display, including negative origins.
        for entry in eligible {
            let snapshot = makeProfile(for: entry.screen)
            let compact = snapshot.panel(windowSize)
            let expanded = snapshot.panel(openNotchSize)
            check(abs(compact.midX - entry.screen.frame.midX) <= 0.5, "compact horizontally centered on \(entry.screen.localizedName)")
            check(abs(compact.maxY - entry.screen.frame.maxY) <= 0.5, "compact top flush on \(entry.screen.localizedName)")
            check(snapshot.hotZone.maxY == entry.screen.frame.maxY, "hot zone at the top edge on \(entry.screen.localizedName)")
            check(expanded.width <= entry.screen.frame.width && expanded.height <= entry.screen.frame.height,
                  "expanded panel fits on \(entry.screen.localizedName)")
        }

        var sessions: [Session] = []
        for entry in eligible {
            IslandPreferences.shared.displays[entry.id] = IslandOptions(mode: .automatic)
            let pointer = Pointer(CGPoint(x: entry.screen.frame.midX, y: entry.screen.frame.maxY - 1))
            let model = BoringViewModel()
            model.screenUUID = entry.id
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: windowSize),
                styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
                backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .mainMenu + 3
            panel.collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            let controller = IslandController(
                window: panel, model: model,
                input: .init(location: { pointer.location }, pressed: { pointer.pressed }))
            let host = NSHostingView(rootView: FloatingIsland(controller: controller, model: model))
            host.sizingOptions = []
            panel.contentView = host
            controller.start()
            panel.orderFrontRegardless()
            sessions.append(Session(screen: entry.screen, id: entry.id, model: model, panel: panel,
                                    controller: controller, pointer: pointer))
        }

        for session in sessions {
            check(session.controller.phase == .hidden, "starts hidden on \(session.screen.localizedName)")
            check(session.panel.ignoresMouseEvents, "hidden window passes clicks on \(session.screen.localizedName)")
            check(session.panel.frame == makeProfile(for: session.screen).panel(windowSize),
                  "hidden window frame on \(session.screen.localizedName)")
        }

        MusicManager.shared.isPlaying = true
        await pause(150)
        for session in sessions {
            check(session.controller.phase == .compact, "compact while playing on \(session.screen.localizedName)")
            check(session.panel.ignoresMouseEvents, "compact window passes clicks on \(session.screen.localizedName)")
            check(abs(session.panel.frame.midX - session.screen.frame.midX) <= 0.5,
                  "compact window centered on \(session.screen.localizedName)")
            check(abs(session.panel.frame.maxY - session.screen.frame.maxY) <= 0.5,
                  "compact window top flush on \(session.screen.localizedName)")
        }
        check(Set(sessions.map { $0.panel.frame.midX }).count == sessions.count,
              "one window per display without cross-screen drift")

        // Dwell, expansion and pointer hit-testing on the first display.
        let first = sessions[0]
        first.pointer.location = CGPoint(x: first.screen.frame.midX, y: first.screen.frame.maxY - 1)
        first.controller.handlePointer(.mouseMoved, point: first.pointer.location)
        await pause(400)
        check(first.controller.phase == .expanded, "dwell expands on the real display")
        check(!first.panel.ignoresMouseEvents, "expanded panel receives clicks")
        check(first.panel.frame == makeProfile(for: first.screen).panel(windowSize), "fixed host frame")

        first.pointer.location = CGPoint(x: first.screen.frame.midX,
                                         y: first.screen.frame.maxY - openNotchSize.height - 10)
        first.controller.handlePointer(.mouseMoved, point: first.pointer.location)
        check(first.panel.ignoresMouseEvents, "expanded panel passes clicks outside its frame")
        await pause(400)
        check(first.controller.phase == .hidden, "leaving the panel collapses the island")

        // Menu command opens regardless of hover, then Esc scoping.
        let hot = CGPoint(x: first.screen.frame.midX, y: first.screen.frame.maxY - 1)
        NotificationCenter.default.post(name: .openFloatingIsland, object: first.id)
        check(first.controller.phase == .expanded, "menu opens the island")
        first.controller.handlePointer(.keyDown, point: first.pointer.location, escape: true, global: true)
        check(first.controller.phase == .expanded, "global Esc outside the panel is ignored")
        first.controller.handlePointer(.keyDown, point: hot, escape: true, global: true)
        check(first.controller.phase == .hidden, "global Esc over the panel closes it")
        check(first.panel.ignoresMouseEvents, "closed panel passes clicks")

        // Fullscreen changes hide every display and recover afterwards.
        FullscreenMediaDetector.shared.activeScreens = Set(sessions.map(\.id))
        await pause(500)
        for session in sessions {
            check(session.controller.phase == .hidden && session.panel.ignoresMouseEvents,
                  "fullscreen hides \(session.screen.localizedName)")
        }
        FullscreenMediaDetector.shared.activeScreens = []
        await pause(500)
        for session in sessions {
            check(session.controller.phase == .compact, "fullscreen exit restores \(session.screen.localizedName)")
        }

        // Rebinding a window to another real display keeps its frame consistent.
        if sessions.count > 1 {
            let target = sessions[1]
            first.model.screenUUID = target.id
            await pause(500)
            check(first.controller.profile?.frame == target.screen.frame, "rebinding changes the profile")
            check(abs(first.panel.frame.midX - target.screen.frame.midX) <= 0.5,
                  "rebinding moves the panel to the target display")
            check(first.controller.phase == .compact, "rebinding recomputes the phase")
            first.model.screenUUID = first.id
            await pause(500)
            check(first.controller.profile?.frame == first.screen.frame, "rebinding back restores the profile")
        }

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await pause(500)
        check(first.controller.phase == .compact, "wake resets and recomputes")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        await pause(500)
        check(first.controller.phase == .compact, "space change resets and recomputes")

        // The default personal-use mode must remain visible without a player.
        MusicManager.shared.isPlaying = false
        BoringViewCoordinator.shared.musicLiveActivityEnabled = false
        for session in sessions {
            IslandPreferences.shared.displays[session.id] = IslandOptions()
        }
        await pause(2500)
        for session in sessions {
            session.controller.refresh()
            check(session.controller.phase == .compact, "default island visible while idle")
            let center = CGPoint(x: session.screen.frame.midX, y: session.screen.frame.maxY - 12)
            session.pointer.location = center
            session.controller.handlePointer(.mouseMoved, point: center)
            check(session.controller.phase == .compact && !session.panel.ignoresMouseEvents, "visible capsule accepts clicks")
            session.controller.handlePointer(.leftMouseDown, point: center)
            check(session.controller.phase == .expanded, "click opens panel immediately")
            session.pointer.location = CGPoint(x: center.x, y: center.y - 300)
            session.controller.handlePointer(.mouseMoved, point: session.pointer.location)
        }
        await pause(400)
        for session in sessions {
            check(session.controller.phase == .compact && session.panel.ignoresMouseEvents, "leaving restores capsule and passes clicks outside")
        }

        FullscreenMediaDetector.shared.activeScreens = [first.id]
        await pause(400)
        for session in sessions {
            let covered = session.id == first.id
            check(session.controller.phase == (covered ? .hidden : .compact), "per-screen desktop persistence")
            if covered { check(session.panel.ignoresMouseEvents, "fullscreen passes through in persistent mode") }
        }
        FullscreenMediaDetector.shared.activeScreens = []
        await pause(400)
        check(first.controller.phase == .compact, "persistent capsule returns after fullscreen")
        for session in sessions { session.panel.close() }
        await pause(100)
        for session in sessions { check(session.panel.ignoresMouseEvents, "closed window passes clicks") }

        print("PASS: \(checks) real-screen checks across \(sessions.count) display(s)")
        print("NOTE: first-click routing into another app, Finder drags, unplug and sleep still require the manual acceptance steps")
    }

    @MainActor
    private static func makeProfile(for screen: NSScreen) -> IslandProfile {
        IslandProfile(frame: screen.frame, visible: screen.visibleFrame,
                      scale: screen.backingScaleFactor, fullscreen: false)
    }
}
