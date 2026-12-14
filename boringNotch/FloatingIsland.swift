import AppKit
import ApplicationServices
import Combine
import SwiftUI

extension Notification.Name {
    static let openFloatingIsland = Notification.Name("FloatingNotch.open")
    static let islandFileDrag = Notification.Name("FloatingNotch.fileDrag")
}

@MainActor
final class IslandPreferences: ObservableObject {
    static let shared = IslandPreferences()
    private static let key = "FloatingNotch.displays.v1"
    @Published var locked = false
    @Published var displays: [String: IslandOptions] {
        didSet {
            if let data = try? JSONEncoder().encode(displays) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.key) ?? Data()
        displays = (try? JSONDecoder().decode([String: IslandOptions].self, from: data)) ?? [:]
    }

    func usesIsland(_ screen: NSScreen) -> Bool {
        guard let id = screen.displayUUID else { return false }
        return displays[id, default: IslandOptions()].enabled(safeTop: screen.safeAreaInsets.top)
    }
}

struct IslandSettings: View {
    let id: String
    let name: String
    @ObservedObject private var preferences = IslandPreferences.shared

    var body: some View {
        let options = Binding(
            get: { preferences.displays[id] ?? IslandOptions() },
            set: { preferences.displays[id] = $0 }
        )
        if let screen = NSScreen.screen(withUUID: id), screen.safeAreaInsets.top == 0 {
            DisclosureGroup("FloatingNotch · " + name) {
                Picker("显示模式", selection: options.mode) {
                    Text("自动（空闲隐藏）").tag(IslandOptions.Mode.automatic)
                    Text("原版刘海").tag(IslandOptions.Mode.original)
                    Text("悬浮胶囊（桌面常驻）").tag(IslandOptions.Mode.floating)
                    Text("仅手动显示").tag(IslandOptions.Mode.manual)
                }
                if options.wrappedValue.mode != .original {
                    if options.wrappedValue.mode != .manual {
                        Slider(value: options.dwell, in: 150...900, step: 50) {
                            Text("悬停延迟 · \(Int(options.wrappedValue.dwell)) ms")
                        }
                        Toggle("允许全屏悬停唤醒", isOn: options.fullscreenHover)
                    }
                    Toggle("临时系统提示（需开启 HUD 替换）", isOn: options.showHUD)
                    Button("展开此屏幕的面板") {
                        NotificationCenter.default.post(name: .openFloatingIsland, object: id)
                    }
                    EscPermissionRow()
                }
                Button("恢复默认") { preferences.displays[id] = nil }
            }
        }
    }
}

private struct EscPermissionRow: View {
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        HStack {
            Text(trusted ? "Esc 关闭浮岛：辅助功能已授权" : "Esc 关闭浮岛：需要辅助功能权限（沙盒应用可能被系统限制；可直接点击面板外收起）")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("检查") { trusted = AXIsProcessTrusted() }
            Button("请求权限") {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
                trusted = AXIsProcessTrusted()
            }
        }
    }
}

@MainActor
final class IslandController: ObservableObject {
    weak var window: NSWindow?
    let model: BoringViewModel
    @Published private(set) var phase = IslandPolicy.Phase.hidden
    @Published private(set) var original = false
    @Published private(set) var profile: IslandProfile?
    private struct DisplayContext: Equatable {
        let id: String?
        let options: IslandOptions
        let fullscreen: Bool?
        let locked: Bool
    }

    var hasRecentPlayback: Bool { policy.pauseDeadline > now }

    private var policy = IslandPolicy()
    private var options = IslandOptions()
    private var subscriptions = Set<AnyCancellable>()
    private var monitors: [Any] = []
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var dwell: Task<Void, Never>?
    private var dismissal: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var blockedUntilExit = false
    private var fileDrag = false
    private var menuTracking = false
    private var stopped = false
    struct PointerInput {
        let location: () -> CGPoint
        let pressed: () -> Bool
    }

    private let input: PointerInput?
    private var pointer: CGPoint { input?.location() ?? NSEvent.mouseLocation }
    private var pressed: Bool { input?.pressed() ?? (NSEvent.pressedMouseButtons != 0) }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var preferences: IslandPreferences { .shared }
    private var windowVisible: Bool { (window?.alphaValue ?? 0) > 0 }
    private var screen: NSScreen? { model.screenUUID.flatMap { NSScreen.screen(withUUID: $0) } }

    init(window: NSWindow, model: BoringViewModel, input: PointerInput? = nil) {
        self.input = input
        self.window = window
        self.model = model
    }

    func start() {
        guard subscriptions.isEmpty, let window else { return }
        stopped = false
        window.acceptsMouseMovedEvents = true
        let center = NotificationCenter.default
        center.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.stop() }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.didWakeNotification),
                   center.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .sink { [weak self] _ in self?.reset() }.store(in: &subscriptions)
        center.publisher(for: .openFloatingIsland)
            .sink { [weak self] note in
                guard let self, let screen, !preferences.locked, windowVisible else { return }
                if let id = note.object as? String {
                    guard id == model.screenUUID else { return }
                } else if preferences.allDisplays && !screen.frame.contains(pointer) {
                    return
                }
                model.open()
                refresh()
                dismissal?.cancel()
                dismissal = nil
                scheduleDismiss(after: 3000)
            }.store(in: &subscriptions)
        center.publisher(for: .islandFileDrag)
            .sink { [weak self] note in
                guard let self, !original, !preferences.locked, !fileDrag,
                      let id = note.object as? String, id == model.screenUUID else { return }
                dismissal?.cancel()
                dismissal = nil
                fileDrag = true
                model.open()
                model.currentView = .shelf
                refresh()
                if !pressed { scheduleDismiss(after: 250) }
            }.store(in: &subscriptions)
        center.publisher(for: NSMenu.didBeginTrackingNotification)
            .merge(with: center.publisher(for: NSMenu.didEndTrackingNotification))
            .sink { [weak self] note in
                self?.menuTracking = note.name == NSMenu.didBeginTrackingNotification
                self?.cancelDwell()
            }.store(in: &subscriptions)
        Publishers.CombineLatest4(model.$screenUUID, preferences.$displays,
                                  FullscreenMediaDetector.shared.$activeScreens, preferences.$locked)
            .map { id, displays, activeScreens, locked in
                DisplayContext(id: id, options: displays[id ?? ""] ?? IslandOptions(),
                               fullscreen: id.flatMap { activeScreens?.contains($0) }, locked: locked)
            }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reset() }.store(in: &subscriptions)
        model.$notchState.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if state == .closed { self.window?.ignoresMouseEvents = true }
                refresh()
            }.store(in: &subscriptions)
        MusicManager.shared.$isPlaying.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] playing in
                guard let self else { return }
                policy.playbackChanged(playing: playing, now: now)
                refresh()
            }.store(in: &subscriptions)
        BoringViewCoordinator.shared.$sneakPeek.receive(on: DispatchQueue.main)
            .sink { [weak self] peek in
                guard let self, peek.show, peek.type != .music, peek.type != .battery,
                      peek.type != .download, !original, !preferences.locked else { return }
                policy.hudDeadline = now + 1.2
                refresh()
            }.store(in: &subscriptions)
        refresh()
    }

    func stop() {
        stopped = true
        subscriptions.removeAll()
        clearInteraction()
        removeMonitors()
        window?.ignoresMouseEvents = true
    }

    private func cancelDwell() {
        dwell?.cancel()
        dwell = nil
    }

    private func clearInteraction() {
        cancelDwell()
        dismissal?.cancel()
        dismissal = nil
        expiry?.cancel()
        settling?.cancel()
        settling = nil
        fileDrag = false
        blockedUntilExit = false
        policy = IslandPolicy()
    }

    private func reset() {
        guard !stopped else { return }
        clearInteraction()
        if model.notchState == .open && (!original || screen.map(preferences.usesIsland) == true) { model.close() }
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            settling = nil
            refresh()
        }
        refresh()
    }

    func refresh() {
        guard !stopped, let window else { return }
        guard let screen, let id = model.screenUUID else {
            window.ignoresMouseEvents = true
            original = false
            phase = .hidden
            profile = nil
            removeMonitors()
            return
        }
        options = preferences.displays[id] ?? IslandOptions()
        let legacy = !preferences.usesIsland(screen)
        if original != legacy { original = legacy }
        if legacy {
            if phase != .hidden { phase = .hidden }
            removeMonitors()
            window.ignoresMouseEvents = false
            let frame = IslandProfile(frame: screen.frame, visible: screen.visibleFrame,
                scale: screen.backingScaleFactor, fullscreen: nil).panel(windowSize)
            if window.frame != frame { window.setFrame(frame, display: true) }
            return
        }
        let snapshot = IslandProfile(frame: screen.frame, visible: screen.visibleFrame,
            scale: screen.backingScaleFactor,
            fullscreen: settling == nil ? FullscreenMediaDetector.shared.activeScreens?.contains(id) : nil)
        if profile != snapshot { profile = snapshot }
        let instant = now
        let next = policy.phase(profile: snapshot, options: options, playing: MusicManager.shared.isPlaying,
            musicEnabled: BoringViewCoordinator.shared.musicLiveActivityEnabled,
            open: model.notchState == .open, locked: preferences.locked, now: instant)
        let frame = snapshot.panel(next == .expanded ? openNotchSize : windowSize)
        if next != .expanded { window.ignoresMouseEvents = true }
        if window.frame != frame { window.setFrame(frame, display: true) }
        if phase != next {
            phase = next
            if next == .expanded {
                cancelDwell()
            } else {
                dismissal?.cancel()
                dismissal = nil
                fileDrag = false
            }
        }
        if preferences.locked {
            removeMonitors()
        } else {
            if input == nil { installMonitors() }
            if next == .expanded { updateHitTest(pointer) }
            if next == .compact && options.mode == .floating {
                window.ignoresMouseEvents = !overCapsule(pointer, profile: snapshot)
            }
        }
        expiry?.cancel()
        if let deadline = [policy.pauseDeadline, policy.hudDeadline].filter({ $0 > instant }).min() {
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(deadline - instant))
                if !Task.isCancelled { self?.refresh() }
            }
        }
    }

    private func installMonitors() {
        if monitors.isEmpty {
            let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                              .rightMouseDown, .otherMouseDown, .scrollWheel]
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                guard let self else { return event }
                let wasCompact = phase == .compact && event.type == .leftMouseDown && event.window === window
                handle(event, global: false)
                // The opening press must not also activate a control in the new panel.
                return wasCompact && phase == .expanded ? nil : event
            }) { monitors.append(local) }
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
                self?.handle(event, global: true)
            }) { monitors.append(global) }
        }
        installKeyMonitors()
    }

    /// Escape only works while the panel is focused or receives the key event
    /// itself. A system-wide monitor is best effort: sandboxed apps may not be
    /// able to obtain the accessibility trust it requires.
    private func installKeyMonitors() {
        if keyMonitor == nil, let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            self?.handle(event, global: false)
            return event
        }) { keyMonitor = local }
        if AXIsProcessTrusted() {
            if globalKeyMonitor == nil {
                globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                    self?.handle(event, global: true)
                }
            }
        } else if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        [keyMonitor, globalKeyMonitor].compactMap { $0 }.forEach { NSEvent.removeMonitor($0) }
        keyMonitor = nil
        globalKeyMonitor = nil
    }

    private func close() {
        guard !SharingStateManager.shared.preventNotchClose else { return }
        window?.ignoresMouseEvents = true
        fileDrag = false
        blockedUntilExit = true
        cancelDwell()
        model.close()
        refresh()
    }

    private func updateHitTest(_ point: CGPoint) {
        guard let window else { return }
        let path = NSBezierPath(roundedRect: window.frame, xRadius: 20, yRadius: 20)
        window.ignoresMouseEvents = !path.contains(point) && !pressed
    }

    private func overCapsule(_ point: CGPoint, profile: IslandProfile) -> Bool {
        let height = profile.height
        guard height >= 16 else { return false }
        let rect = CGRect(x: profile.frame.midX - (height + 60) / 2,
                          y: profile.frame.maxY - height - 2,
                          width: height + 60, height: height)
        return NSBezierPath(roundedRect: rect, xRadius: height / 2,
                            yRadius: height / 2).contains(point)
    }

    private func isHoverTarget(_ point: CGPoint, profile: IslandProfile) -> Bool {
        profile.hotZone.contains(point) || (options.mode == .floating && overCapsule(point, profile: profile))
    }

    private func handle(_ event: NSEvent, global: Bool) {
        handlePointer(event.type, point: pointer,
                      escape: event.type == .keyDown && event.keyCode == 53,
                      global: global)
    }

    func handlePointer(_ type: NSEvent.EventType, point: CGPoint, escape: Bool = false,
                       global: Bool = false) {
        guard !stopped, windowVisible, let profile, !preferences.locked, !original else { return }
        let hot = isHoverTarget(point, profile: profile)
        if !hot { blockedUntilExit = false }
        if type == .keyDown {
            cancelDwell()
            let acceptsEscape = !global || NSApp.isActive || window?.frame.contains(point) == true
            if escape && phase == .expanded && !menuTracking && acceptsEscape { close() }
            return
        }
        if type != .mouseMoved || !hot { cancelDwell() }
        if phase == .expanded {
            let overPanel = window?.frame.contains(point) == true
            updateHitTest(point)
            if fileDrag {
                // A file drag keeps the panel alive until the drag ends, even
                // when the pointer leaves the panel. After release the normal
                // dismissal delay applies.
                if pressed {
                    dismissal?.cancel()
                    dismissal = nil
                } else {
                    scheduleDismiss(after: 250)
                }
            } else if overPanel {
                dismissal?.cancel()
                dismissal = nil
            } else {
                scheduleDismiss(after: 250)
            }
            return
        }
        let avoid = options.mode != .floating && profile.frame.contains(point) && abs(point.x - profile.frame.midX) <= 52
            && point.y >= profile.frame.maxY - 26
        if avoid != policy.avoiding {
            policy.avoiding = avoid
            refresh()
        }
        if options.mode == .floating && phase == .compact {
            let over = overCapsule(point, profile: profile)
            window?.ignoresMouseEvents = !over
            if over && type == .leftMouseDown && !menuTracking {
                model.open()
                refresh()
                return
            }
        }
        guard hot, dwell == nil, !blockedUntilExit, !menuTracking,
              type == .mouseMoved, !pressed,
              profile.mayHover(options), preferences.hoverEnabled else { return }
        let id = model.screenUUID
        let optionsDelay = options.dwell
        dwell = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(optionsDelay))
            guard !Task.isCancelled, let self else { return }
            dwell = nil
            guard model.screenUUID == id, windowVisible, !preferences.locked, !menuTracking,
                  preferences.hoverEnabled, !pressed, let current = self.profile,
                  current.mayHover(options), isHoverTarget(pointer, profile: current) else { return }
            model.open()
            refresh()
        }
    }

    private func scheduleDismiss(after delay: Int) {
        guard dismissal == nil else { return }
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled, let self else { return }
            dismissal = nil
            guard phase == .expanded || (original && model.notchState == .open) else { return }
            if menuTracking || model.isBatteryPopoverActive || model.anyDropZoneTargeting
                || SharingStateManager.shared.preventNotchClose || pressed {
                scheduleDismiss(after: 250)
            } else if fileDrag || window?.frame.contains(pointer) != true {
                close()
            }
        }
    }
}

private struct IslandSpectrum: View {
    let playing: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<6, id: \.self) { index in
                Capsule()
                    .phaseAnimator(playing ? [false, true] : [false]) { bar, tall in
                        bar.scaleEffect(y: tall ? 1 : (index.isMultiple(of: 2) ? 0.35 : 0.55))
                    } animation: { _ in
                        .easeInOut(duration: 0.24 + Double(index % 4) * 0.08)
                    }
            }
        }
    }
}

struct FloatingIsland: View {
    @ObservedObject var controller: IslandController
    @ObservedObject var model: BoringViewModel
    @ObservedObject private var music = MusicManager.shared
    @ObservedObject private var coordinator = BoringViewCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if controller.original {
                ContentView()
            } else if controller.phase == .expanded {
                ContentView(floating: true)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .top).combined(with: .opacity))
            } else if controller.phase == .compact, let height = controller.profile?.height {
                HStack(spacing: 8) {
                    Group {
                        if music.isPlaying || controller.hasRecentPlayback {
                            Image(nsImage: music.albumArt).resizable().scaledToFill()
                        } else {
                            Image(systemName: "sparkles").resizable().scaledToFit().padding(2)
                        }
                    }
                    .frame(width: height - 4, height: height - 4).clipShape(Circle())
                    IslandSpectrum(playing: music.isPlaying && !reduceMotion)
                        .frame(width: 36, height: height - 6)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: height)
                .background(.black, in: Capsule()).padding(.top, 2)
                .accessibilityLabel(music.songTitle)
            } else if controller.phase == .hud {
                HStack {
                    Image(systemName: coordinator.sneakPeek.icon.isEmpty ? "slider.horizontal.3" : coordinator.sneakPeek.icon)
                    ProgressView(value: min(1, max(0, Double(coordinator.sneakPeek.value))))
                        .frame(width: 116)
                }
                .foregroundStyle(.white).tint(.white).padding(.horizontal, 12)
                .frame(height: 24).background(.black, in: Capsule()).padding(.top, 2)
            }
        }
        .animation(reduceMotion ? .linear(duration: 0.08) : .easeOut(duration: 0.16), value: controller.phase)
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
        .onChange(of: coordinator.musicLiveActivityEnabled) { controller.refresh() }
    }
}
