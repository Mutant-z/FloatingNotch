import SwiftUI

final class FlatDisplay: NSScreen {
    var identifierForTest = "flat"
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    override var frame: NSRect { CGRect(x: 0, y: 0, width: 1440, height: 900) }
    override var visibleFrame: NSRect { CGRect(x: 0, y: 0, width: 1440, height: 874) }
    override var backingScaleFactor: CGFloat { 2 }
}

extension NSScreen {
    var displayUUID: String? { (self as? FlatDisplay)?.identifierForTest }
    static func screen(withUUID id: String) -> NSScreen? {
        guard ["flat", "other"].contains(id) else { return nil }
        let display = FlatDisplay()
        display.identifierForTest = id
        return display
    }
}

@main
struct PanelCheck {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        IslandPreferences.shared.displays["flat"] = IslandOptions(mode: .automatic)
        IslandPreferences.shared.displays["other"] = IslandOptions(mode: .automatic)
        let model = BoringViewModel()
        model.screenUUID = "flat"
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let hot = CGPoint(x: 720, y: 899)
        let away = CGPoint(x: 340, y: 700)
        var location = hot
        var holding = false
        let input = IslandController.PointerInput(location: { location }, pressed: { holding })
        let controller = IslandController(window: panel, model: model, input: input)
        let root = FloatingIsland(controller: controller, model: model)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        controller.start()
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        // Persistent mode accepts the visible capsule, below the top-edge hot zone.
        IslandPreferences.shared.displays["flat"] = IslandOptions()
        try await Task.sleep(for: .milliseconds(450))
        location = CGPoint(x: 720, y: 887)
        controller.refresh()
        controller.handlePointer(.mouseMoved, point: location)
        precondition(controller.phase == .compact && !panel.ignoresMouseEvents)
        try await Task.sleep(for: .milliseconds(400))
        // Hovering the visible capsule should open it in persistent mode.
        precondition(controller.phase == .expanded)
        controller.handlePointer(.keyDown, point: location, escape: true)
        precondition(controller.phase == .compact)
        controller.handlePointer(.mouseMoved, point: away)
        location = CGPoint(x: 720, y: 887)
        controller.handlePointer(.mouseMoved, point: location)
        controller.handlePointer(.leftMouseDown, point: location)
        precondition(controller.phase == .expanded)
        controller.handlePointer(.keyDown, point: location, escape: true)
        location = hot
        IslandPreferences.shared.displays["flat"] = IslandOptions(mode: .automatic)
        try await Task.sleep(for: .milliseconds(450))
        controller.handlePointer(.mouseMoved, point: away)
        controller.refresh()
        MusicManager.shared.isPlaying = true
        try await Task.sleep(for: .milliseconds(100))
        precondition(panel.ignoresMouseEvents && controller.phase == .compact)
        for _ in 0..<20 {
            controller.handlePointer(.mouseMoved, point: hot)
            controller.handlePointer(.mouseMoved, point: away)
        }
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .compact)
        controller.handlePointer(.mouseMoved, point: hot)
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .expanded && !panel.ignoresMouseEvents)
        controller.handlePointer(.keyDown, point: hot, escape: true)
        controller.handlePointer(.mouseMoved, point: hot)
        try await Task.sleep(for: .milliseconds(400))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        controller.handlePointer(.mouseMoved, point: away)
        controller.handlePointer(.mouseMoved, point: hot)
        FullscreenMediaDetector.shared.activeScreens = ["flat"]
        try await Task.sleep(for: .milliseconds(450))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        let secondPanel = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        secondPanel.isReleasedWhenClosed = false
        let secondModel = BoringViewModel()
        secondModel.screenUUID = "other"
        let second = IslandController(window: secondPanel, model: secondModel, input: input)
        second.start()
        precondition(second.phase == .compact)
        NotificationCenter.default.post(name: .islandFileDrag, object: "other")
        precondition(second.phase == .expanded && secondModel.currentView == .shelf)
        precondition(model.currentView == .home)
        secondPanel.close()
        precondition(controller.phase == .hidden)
        holding = true
        NotificationCenter.default.post(name: .islandFileDrag, object: "flat")
        precondition(controller.phase == .expanded && model.currentView == .shelf)
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .expanded)
        holding = false
        controller.handlePointer(.leftMouseUp, point: hot)
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)

        // A file drag keeps the panel open while the button is held even when
        // the pointer leaves the panel; releasing outside closes it afterwards.
        location = away
        holding = true
        NotificationCenter.default.post(name: .islandFileDrag, object: "flat")
        precondition(controller.phase == .expanded && model.currentView == .shelf)
        controller.handlePointer(.mouseMoved, point: away)
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .expanded)
        holding = false
        controller.handlePointer(.leftMouseUp, point: away)
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)
        controller.handlePointer(.mouseMoved, point: away)
        location = hot

        // Esc from a global monitor only applies when the panel can accept it;
        // a local event (app active) always closes an expanded island.
        location = away
        NotificationCenter.default.post(name: .openFloatingIsland, object: "flat")
        precondition(controller.phase == .expanded)
        controller.handlePointer(.keyDown, point: away, escape: true, global: true)
        precondition(controller.phase == .expanded)
        controller.handlePointer(.keyDown, point: hot, escape: true, global: true)
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)
        NotificationCenter.default.post(name: .openFloatingIsland, object: "flat")
        precondition(controller.phase == .expanded)
        controller.handlePointer(.keyDown, point: away, escape: true)
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)
        location = hot

        NotificationCenter.default.post(name: .openFloatingIsland, object: "flat")
        precondition(panel.frame.size == openNotchSize && controller.phase == .expanded)
        IslandPreferences.shared.locked = true
        try await Task.sleep(for: .milliseconds(50))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        IslandPreferences.shared.locked = false
        try await Task.sleep(for: .milliseconds(450))
        BoringViewCoordinator.shared.sneakPeek = Peek(show: true, type: .volume)
        try await Task.sleep(for: .milliseconds(100))
        precondition(panel.ignoresMouseEvents && controller.phase == .hud)
        try await Task.sleep(for: .milliseconds(1250))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        FullscreenMediaDetector.shared.activeScreens = []
        try await Task.sleep(for: .milliseconds(450))
        precondition(controller.phase == .compact)
        FullscreenMediaDetector.shared.activeScreens = ["other"]
        model.screenUUID = "other"
        try await Task.sleep(for: .milliseconds(450))
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)
        FullscreenMediaDetector.shared.activeScreens = []
        try await Task.sleep(for: .milliseconds(450))
        guard controller.phase == .compact else {
            print("FAIL: fullscreen exit after display reassignment")
            exit(1)
        }
        model.screenUUID = "removed"
        try await Task.sleep(for: .milliseconds(100))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        panel.close()
        NotificationCenter.default.post(name: .openFloatingIsland, object: "removed")
        precondition(model.notchState == .closed)
        for _ in 0..<5 {
            weak var released: IslandController?
            autoreleasepool {
                let probe = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                probe.isReleasedWhenClosed = false
                let viewModel = BoringViewModel()
                viewModel.screenUUID = "flat"
                let session = IslandController(window: probe, model: viewModel)
                released = session
                session.start()
                session.handlePointer(.mouseMoved, point: hot)
                probe.close()
            }
            precondition(released == nil)
        }
        print("PASS: AppKit panel lifecycle, simulated display, fixture services")
    }
}
