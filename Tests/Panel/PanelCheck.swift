import SwiftUI
import MacroVisionKit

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
    @MainActor static func checkArtwork() async {
        let artwork = MusicManager.shared.islandArtwork
        let bitmap = CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 2048,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        bitmap.fill(CGRect(x: 64, y: 64, width: 384, height: 384))
        let source = bitmap.makeImage()!
        let icon = NSImage(cgImage: source, size: .zero)
        let data = NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:])!
        func load(_ bytes: Data?, icon: NSImage?) async -> (NSImage, Bool) {
            await withCheckedContinuation { continuation in
                artwork.load(data: bytes, title: "current", icon: { icon }) { image, fallback in
                    continuation.resume(returning: (image, fallback))
                }
            }
        }
        let album = await load(data, icon: nil)
        precondition(!album.1 && album.0.size.width == 256 && artwork.image.size.width == 64)
        let fallback = await load(Data([0, 1]), icon: icon)
        precondition(fallback.1 && (190...194).contains(Int(fallback.0.size.width)))
        let placeholder = await load(nil, icon: nil)
        precondition(placeholder.1 && placeholder.0 === artwork.image && placeholder.0 !== fallback.0)
        artwork.load(data: nil, title: "superseded", icon: { icon }) { _, _ in preconditionFailure("stale icon") }
        let cached = await load(data, icon: nil)
        precondition(!cached.1 && artwork.title == "current")
        print("PASS: artwork decoding, icon alpha trim, fallback, repeated and superseded tracks")
    }

    @MainActor static func checkRender(_ root: FloatingIsland, expected: CGSize) {
        let renderer = ImageRenderer(content: root.frame(width: windowSize.width, height: windowSize.height))
        renderer.scale = 2
        guard let image = renderer.cgImage else { preconditionFailure("missing island image") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        let center = bitmap.pixelsWide / 2
        let middle = Int(expected.height)
        let horizontal = (0..<bitmap.pixelsWide).filter { bitmap.colorAt(x: $0, y: middle)!.alphaComponent > 0.5 }
        let vertical = (0..<bitmap.pixelsHigh).filter { bitmap.colorAt(x: center, y: $0)!.alphaComponent > 0.5 }
        precondition(abs(horizontal.count - Int(expected.width * 2)) <= 2, "render width: \(horizontal.count)")
        precondition(abs(vertical.count - Int(expected.height * 2)) <= 2, "render height: \(vertical.count)")
    }

    @MainActor static func main() async throws {
        _ = NSApplication.shared
        await checkArtwork()
        let detector = FullscreenMediaDetector.shared
        precondition(detector.activeScreens == nil)
        FullScreenMonitor.shared.send([])
        try await Task.sleep(for: .milliseconds(100))
        precondition(detector.activeScreens == [])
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
        checkRender(root, expected: .zero)
        let events = NotificationCoordinator.shared.events
        let banner = IslandNotification(bundleIdentifier: "fixture.player", appName: "Player", title: "Title", body: "Body")
        events.send(("other", banner))
        precondition(controller.phase == .hidden)
        location = away
        events.send(("flat", banner))
        precondition(controller.phase == .notification && controller.banner == banner && model.notchState == .closed)
        precondition(panel.ignoresMouseEvents && panel.frame.size == windowSize)
        checkRender(root, expected: CGSize(width: 380, height: 80))
        controller.trackPresentation(CGSize(width: 380, height: 80))
        location = CGPoint(x: 720, y: 860)
        controller.handlePointer(.mouseMoved, point: location)
        precondition(!panel.ignoresMouseEvents)
        controller.handlePointer(.keyDown, point: location, escape: true)
        precondition(controller.banner == nil && controller.phase == .hidden && panel.ignoresMouseEvents)
        events.send(("flat", banner))
        IslandPreferences.shared.locked = true
        try await Task.sleep(for: .milliseconds(80))
        precondition(controller.phase == .hidden && controller.banner == nil && panel.ignoresMouseEvents)
        events.send(("flat", banner))
        IslandPreferences.shared.locked = false
        try await Task.sleep(for: .milliseconds(350))
        precondition(controller.phase == .hidden && controller.banner == nil)
        location = hot
        // Persistent mode accepts the visible capsule, below the top-edge hot zone.
        IslandPreferences.shared.displays["flat"] = IslandOptions()
        try await Task.sleep(for: .milliseconds(450))
        location = CGPoint(x: 720, y: 887)
        controller.refresh()
        controller.handlePointer(.mouseMoved, point: location)
        precondition(controller.phase == .compact && !panel.ignoresMouseEvents)
        checkRender(root, expected: controller.profile!.metrics.size)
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
        let fixedFrame = panel.frame
        events.send(("flat", banner))
        precondition(controller.phase == .expanded && controller.banner == nil)
        checkRender(root, expected: openNotchSize)
        let movingEdge = CGPoint(x: 900, y: 830)
        controller.trackPresentation(CGSize(width: 160, height: 60))
        controller.handlePointer(.mouseMoved, point: movingEdge)
        precondition(panel.ignoresMouseEvents)
        controller.trackPresentation(openNotchSize)
        controller.handlePointer(.mouseMoved, point: movingEdge)
        precondition(!panel.ignoresMouseEvents)
        let shadow = CGPoint(x: 720, y: 700)
        controller.handlePointer(.mouseMoved, point: shadow)
        precondition(panel.ignoresMouseEvents)
        controller.handlePointer(.keyDown, point: location, escape: true)
        precondition(controller.phase == .notification && controller.banner == banner)
        controller.handlePointer(.keyDown, point: location, escape: true)
        precondition(controller.phase == .compact)
        controller.handlePointer(.leftMouseDown, point: location)
        for _ in 0..<50 {
            controller.handlePointer(.keyDown, point: location, escape: true)
            precondition(controller.phase == .compact && panel.frame == fixedFrame)
            controller.handlePointer(.leftMouseDown, point: location)
            precondition(controller.phase == .expanded && panel.frame == fixedFrame)
        }
        FullScreenMonitor.shared.send(["flat"])
        try await Task.sleep(for: .milliseconds(50))
        events.send(("flat", banner))
        precondition(controller.banner == nil)
        precondition(detector.activeScreens == ["flat"] && detector.fullscreenStatus["flat"] == false)
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents && model.notchState == .closed)
        try await Task.sleep(for: .milliseconds(300))
        controller.handlePointer(.mouseMoved, point: hot)
        NotificationCenter.default.post(name: .islandFileDrag, object: "flat")
        BoringViewCoordinator.shared.sneakPeek = Peek(show: true, type: .volume)
        try await Task.sleep(for: .milliseconds(650))
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)
        IslandPreferences.shared.displays["flat"]?.fullscreenHover = true
        try await Task.sleep(for: .milliseconds(300))
        location = hot
        controller.handlePointer(.mouseMoved, point: hot)
        try await Task.sleep(for: .milliseconds(400))
        precondition(controller.phase == .hidden)
        try await Task.sleep(for: .milliseconds(300))
        precondition(controller.phase == .expanded)
        controller.handlePointer(.keyDown, point: location, escape: true)
        FullScreenMonitor.shared.send([])
        try await Task.sleep(for: .milliseconds(350))
        MusicManager.shared.isPlaying = true
        try await Task.sleep(for: .milliseconds(50))
        precondition(controller.showArtwork && controller.playing)
        location = away
        events.send(("flat", banner))
        precondition(controller.phase == .notification)
        NotificationCoordinator.shared.clear.send()
        precondition(controller.phase == .compact && controller.playing && controller.banner == nil)
        MusicManager.shared.isPlaying = false
        try await Task.sleep(for: .milliseconds(50))
        precondition(controller.showArtwork && !controller.playing)
        try await Task.sleep(for: .milliseconds(2100))
        precondition(!controller.showArtwork && controller.phase == .compact)
        location = hot
        IslandPreferences.shared.displays["flat"] = IslandOptions(mode: .automatic)
        try await Task.sleep(for: .milliseconds(450))
        controller.handlePointer(.mouseMoved, point: away)
        controller.refresh()
        MusicManager.shared.isPlaying = true
        try await Task.sleep(for: .milliseconds(100))
        precondition(panel.ignoresMouseEvents && controller.phase == .compact)
        checkRender(root, expected: controller.profile!.metrics.size)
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
        FullScreenMonitor.shared.send(["flat"])
        try await Task.sleep(for: .milliseconds(450))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        let secondPanel = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        checkRender(root, expected: .zero)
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
        FullScreenMonitor.shared.send([])
        try await Task.sleep(for: .milliseconds(350))
        controller.handlePointer(.mouseMoved, point: hot)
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
        FullScreenMonitor.shared.send(["flat"])
        try await Task.sleep(for: .milliseconds(350))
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
        precondition(panel.frame.size == windowSize && controller.phase == .expanded)
        IslandPreferences.shared.locked = true
        try await Task.sleep(for: .milliseconds(50))
        precondition(panel.ignoresMouseEvents && controller.phase == .hidden)
        IslandPreferences.shared.locked = false
        FullScreenMonitor.shared.send([])
        try await Task.sleep(for: .milliseconds(450))
        BoringViewCoordinator.shared.sneakPeek = Peek(show: true, type: .volume)
        try await Task.sleep(for: .milliseconds(100))
        precondition(panel.ignoresMouseEvents && controller.phase == .hud)
        events.send(("flat", banner))
        precondition(controller.phase == .hud && controller.banner == nil)
        try await Task.sleep(for: .milliseconds(1250))
        precondition(controller.phase == .notification)
        FullScreenMonitor.shared.send(["flat"])
        try await Task.sleep(for: .milliseconds(100))
        precondition(controller.banner == nil && controller.phase == .hidden && panel.ignoresMouseEvents)
        FullScreenMonitor.shared.send([])
        try await Task.sleep(for: .milliseconds(350))
        precondition(panel.ignoresMouseEvents && controller.phase == .compact)
        FullScreenMonitor.shared.send([])
        try await Task.sleep(for: .milliseconds(450))
        precondition(controller.phase == .compact)
        FullScreenMonitor.shared.send(["other"])
        model.screenUUID = "other"
        try await Task.sleep(for: .milliseconds(450))
        precondition(controller.phase == .hidden && panel.ignoresMouseEvents)
        FullScreenMonitor.shared.send([])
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
