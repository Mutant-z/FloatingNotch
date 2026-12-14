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
    private typealias PermissionState = State<Bool>
    @PermissionState private var trusted = AXIsProcessTrusted()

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

    @Published private(set) var showArtwork = false
    @Published private(set) var playing = false
    @Published private(set) var banner: IslandNotification?
    private var queue = IslandNotificationQueue()
    private var hoveringBanner = false
    private var notifications: NotificationCoordinator { .shared }
    var bannerInset: CGFloat { screen?.safeAreaInsets.top ?? 0 }
    var bannerSize: CGSize? {
        guard let banner, let profile else { return nil }
        return banner.cardSize(width: profile.frame.width, inset: bannerInset)
    }
    private var expandedRect: CGRect { profile?.panel(openNotchSize) ?? .zero }
    private var presentedSize: CGSize?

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
        notifications.events.sink { [weak self] target, message in
            guard let self, !stopped, target == model.screenUUID, windowVisible,
                  !preferences.locked, options.mode != .manual, profile?.fullscreen == false else { return }
            queue.enqueue(message, preferences: notifications.preferences, now: now)
            refresh()
        }.store(in: &subscriptions)
        notifications.clear.sink { [weak self] in
            guard let self else { return }
            queue = IslandNotificationQueue()
            refresh()
        }.store(in: &subscriptions)
        window.acceptsMouseMovedEvents = true
        let center = NotificationCenter.default
        center.publisher(for: NSWindow.willCloseNotification, object: window)
            .sink { [weak self] _ in self?.stop() }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.didWakeNotification),
                   center.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .sink { [weak self] _ in self?.reset() }.store(in: &subscriptions)
        center.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, !monitors.isEmpty else { return }
                installKeyMonitors()
            }.store(in: &subscriptions)
        center.publisher(for: .openFloatingIsland)
            .sink { [weak self] note in
                guard let self, let screen, !preferences.locked, windowVisible else { return }
                if let id = note.object as? String {
                    guard id == model.screenUUID else { return }
                } else if preferences.allDisplays && !screen.frame.contains(pointer) {
                    return
                }
                guard original || profile?.fullscreen != nil else { return }
                openPanel()
                dismissal?.cancel()
                dismissal = nil
                scheduleDismiss(after: 3000)
            }.store(in: &subscriptions)
        center.publisher(for: .islandFileDrag)
            .sink { [weak self] note in
                guard let self, !original, !preferences.locked, !fileDrag, profile?.fullscreen == false,
                      let id = note.object as? String, id == model.screenUUID else { return }
                dismissal?.cancel()
                dismissal = nil
                fileDrag = true
                model.currentView = .shelf
                openPanel()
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
        model.$notchState.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self, state == model.notchState, original || (state == .open) != (phase == .expanded) else { return }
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
                guard let self, !preferences.locked, profile?.fullscreen == false else { return }
                if original { refresh(); return }
                guard peek.show, peek.type != .music, peek.type != .battery, peek.type != .download else { return }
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
        queue = IslandNotificationQueue()
        hoveringBanner = false
        if banner != nil { banner = nil }
        cancelDwell()
        dismissal?.cancel()
        dismissal = nil
        expiry?.cancel()
        settling?.cancel()
        settling = nil
        fileDrag = false
        presentedSize = nil
        blockedUntilExit = false
        policy = IslandPolicy()
    }

    private func reset() {
        guard !stopped else { return }
        clearInteraction()
        if model.notchState == .open && (!original || screen.map(preferences.usesIsland) == true) { model.close() }
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            settling = nil
            refresh()
        }
        refresh()
    }

    func refresh() {
        guard !stopped, let window else { return }
        guard let screen, let id = model.screenUUID else {
            clearInteraction()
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
        let snapshot = IslandProfile(frame: screen.frame, visible: screen.visibleFrame,
            scale: screen.backingScaleFactor,
            fullscreen: settling == nil ? FullscreenMediaDetector.shared.activeScreens?.contains(id) : nil)
        if profile != snapshot { profile = snapshot }
        let instant = now
        if snapshot.fullscreen != false || preferences.locked || options.mode == .manual {
            queue = IslandNotificationQueue()
        }
        let busy = model.notchState == .open ||
            (legacy ? BoringViewCoordinator.shared.sneakPeek.show : options.showHUD && policy.hudDeadline > instant)
        let bannerDeadline = queue.advance(now: instant, date: Date(), busy: busy,
            hovered: hoveringBanner && notifications.preferences.pauseOnHover, seconds: notifications.preferences.seconds)
        if banner != queue.visible { banner = queue.visible }
        policy.hasNotification = banner != nil
        if banner == nil { hoveringBanner = false }
        if model.notchState == .closed { policy.explicitFullscreenOpen = false }
        let isPlaying = MusicManager.shared.isPlaying
        let hasArtwork = isPlaying || policy.pauseDeadline > instant
        if playing != isPlaying { playing = isPlaying }
        if showArtwork != hasArtwork { showArtwork = hasArtwork }
        let next: IslandPolicy.Phase = legacy ? (banner == nil ? .hidden : .notification) :
            policy.phase(profile: snapshot, options: options, playing: isPlaying,
            musicEnabled: BoringViewCoordinator.shared.musicLiveActivityEnabled,
            open: model.notchState == .open, locked: preferences.locked, now: instant)
        let frame = snapshot.panel(windowSize)
        if next != .expanded && next != .notification { window.ignoresMouseEvents = !legacy || preferences.locked }
        if window.frame != frame { window.setFrame(frame, display: false) }
        if phase != next {
            if next != .expanded && next != .notification || phase == .hud { presentedSize = nil }
            phase = next
            if next == .notification { cancelDwell() }
            if next == .expanded {
                cancelDwell()
            } else {
                dismissal?.cancel()
                dismissal = nil
                fileDrag = false
            }
        }
        if preferences.locked || (legacy && next != .notification) {
            removeMonitors()
        } else {
            if input == nil && monitors.isEmpty { installMonitors() }
            if next == .expanded { updateHitTest(pointer) }
            if next == .notification { updateBannerHit(pointer) }
            if next == .compact && options.mode == .floating {
                window.ignoresMouseEvents = !overCapsule(pointer, profile: snapshot)
            }
        }
        expiry?.cancel()
        if let deadline = [policy.pauseDeadline, policy.hudDeadline, bannerDeadline ?? 0].filter({ $0 > instant }).min() {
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
                let wasBanner = phase == .notification && event.type == .leftMouseDown && event.window === window
                handle(event, global: false)
                // The opening press must not also activate a control in the new panel.
                return wasBanner || (wasCompact && phase == .expanded) ? nil : event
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

    private func openPanel() {
        policy.explicitFullscreenOpen = profile?.fullscreen == true
        model.open(refreshMusic: original)
        refresh()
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
        guard let window, let profile else { return }
        let rect = presentedSize.map { profile.panel($0) } ?? expandedRect
        let radius = min(rect.height / 2, 24)
        let inside = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).contains(point)
        let ignore = !inside && !pressed
        if window.ignoresMouseEvents != ignore { window.ignoresMouseEvents = ignore }
    }

    func trackPresentation(_ size: CGSize) {
        guard !stopped, !original || phase == .notification, phase != .hud else { return }
        presentedSize = size
        if phase == .expanded { updateHitTest(pointer) }
        if phase == .notification { updateBannerHit(pointer) }
    }

    private func updateBannerHit(_ point: CGPoint) {
        guard let profile, let size = presentedSize ?? bannerSize else { return }
        let radius = min(20, size.height / 2)
        let inside = NSBezierPath(roundedRect: profile.panel(size), xRadius: radius, yRadius: radius).contains(point)
        let ignores = !inside || !notifications.preferences.openOnClick
        if window?.ignoresMouseEvents != ignores { window?.ignoresMouseEvents = ignores }
        if inside != hoveringBanner {
            hoveringBanner = inside
            DispatchQueue.main.async { [weak self] in
                guard self?.phase == .notification else { return }
                self?.refresh()
            }
        }
    }

    private func overPanel(_ point: CGPoint) -> Bool {
        NSBezierPath(roundedRect: expandedRect, xRadius: 24, yRadius: 24).contains(point)
    }

    private func overCapsule(_ point: CGPoint, profile: IslandProfile) -> Bool {
        let height = profile.height
        guard height > 0 else { return false }
        return NSBezierPath(roundedRect: profile.capsule, xRadius: height / 2,
                            yRadius: height / 2).contains(point)
    }

    private func isHoverTarget(_ point: CGPoint, profile: IslandProfile) -> Bool {
        profile.hotZone.contains(point) || (phase == .compact && options.mode == .floating && overCapsule(point, profile: profile))
    }

    private func handle(_ event: NSEvent, global: Bool) {
        let fullscreenKey = event.type == .keyDown && !event.isARepeat && (event.keyCode == 53 || event.keyCode == 3)
        if global && (fullscreenKey || (event.type == .leftMouseUp && profile?.frame.contains(pointer) == true)) {
            FullscreenMediaDetector.shared.scheduleCoverageCheck()
        }
        handlePointer(event.type, point: pointer,
                      escape: event.type == .keyDown && event.keyCode == 53,
                      global: global)
    }

    func handlePointer(_ type: NSEvent.EventType, point: CGPoint, escape: Bool = false,
                       global: Bool = false) {
        guard !stopped, windowVisible, let profile, !preferences.locked else { return }
        if phase == .notification, let banner {
            updateBannerHit(point)
            let clicked = type == .leftMouseDown && !global && hoveringBanner && notifications.preferences.openOnClick
            if clicked || (escape && !menuTracking && (!global || hoveringBanner || NSApp.isActive)) {
                queue.dismiss()
                refresh()
                if clicked { NotificationAppRegistry.open(banner.bundleIdentifier) }
            }
            return
        }
        guard !original else { return }
        let hot = isHoverTarget(point, profile: profile)
        if hot && type == .mouseMoved && dwell == nil && input == nil {
            FullscreenMediaDetector.shared.scheduleCoverageCheck()
        }
        if !hot { blockedUntilExit = false }
        if type == .keyDown {
            cancelDwell()
            let acceptsEscape = !global || NSApp.isActive || overPanel(point)
            if escape && phase == .expanded && !menuTracking && acceptsEscape { close() }
            return
        }
        if type != .mouseMoved || !hot { cancelDwell() }
        if phase == .expanded {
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
            } else if overPanel(point) {
                dismissal?.cancel()
                dismissal = nil
            } else {
                scheduleDismiss(after: 250)
            }
            return
        }
        let avoid = options.mode != .floating && profile.frame.contains(point) && abs(point.x - profile.frame.midX) <= 52
            && point.y >= profile.frame.maxY - max(26, profile.height + 2)
        if avoid != policy.avoiding {
            policy.avoiding = avoid
            refresh()
        }
        if options.mode == .floating && phase == .compact {
            let over = overCapsule(point, profile: profile)
            window?.ignoresMouseEvents = !over
            if over && type == .leftMouseDown && !menuTracking {
                openPanel()
                return
            }
        }
        guard hot, dwell == nil, !blockedUntilExit, !menuTracking,
              type == .mouseMoved, !pressed,
              profile.mayHover(options), preferences.hoverEnabled else { return }
        let id = model.screenUUID
        let optionsDelay = profile.fullscreen == true ? max(600, options.dwell) : options.dwell
        dwell = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(optionsDelay))
            guard !Task.isCancelled, let self else { return }
            dwell = nil
            guard model.screenUUID == id, windowVisible, !preferences.locked, !menuTracking,
                  preferences.hoverEnabled, !pressed, let current = self.profile,
                  current.mayHover(options), isHoverTarget(pointer, profile: current) else { return }
            openPanel()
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
            } else if fileDrag || !(original ? window?.frame.contains(pointer) == true : overPanel(pointer)) {
                close()
            }
        }
    }
}

private struct IslandSpectrum: View {
    let playing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 / 15 : 1 / 30,
                                paused: !playing)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let width = (size.width - 15) / 6
                for index in 0..<6 {
                    let offset = Double(index)
                    let amplitude = playing ? 0.63 + 0.34 * sin(time * (7 + offset * 0.9) + offset * 2) : 0.28
                    let height = max(width, size.height * amplitude)
                    let rect = CGRect(x: offset * (width + 3), y: (size.height - height) / 2,
                                      width: width, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(.white.opacity(0.9)))
                }
            }
        }
    }
}

private struct IslandCompactView: View {
    let metrics: IslandLayoutMetrics
    let playing: Bool
    let showArtwork: Bool
    let namespace: Namespace.ID
    @ObservedObject private var artwork = MusicManager.shared.islandArtwork

    var body: some View {
        HStack(spacing: metrics.spacing) {
            Group {
                if showArtwork {
                    let shape = RoundedRectangle(cornerRadius: metrics.artworkSize * 0.22, style: .continuous)
                    Image(nsImage: artwork.image).resizable().interpolation(.high).scaledToFill()
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                        .matchedGeometryEffect(id: "albumArt", in: namespace)
                } else {
                    Image(systemName: "sparkles").resizable().scaledToFit().padding(2)
                }
            }
            .frame(width: metrics.artworkSize, height: metrics.artworkSize)
            IslandSpectrum(playing: playing).frame(width: metrics.spectrumWidth, height: metrics.height - 8)
        }
        .foregroundStyle(.white)
        .padding(.leading, metrics.leading).padding(.trailing, metrics.trailing)
        .frame(height: metrics.height)
        .accessibilityLabel(showArtwork ? artwork.title : "FloatingNotch")
    }
}

private struct IslandHUD: View {
    @ObservedObject private var coordinator = BoringViewCoordinator.shared

    var body: some View {
        HStack {
            Image(systemName: coordinator.sneakPeek.icon.isEmpty ? "slider.horizontal.3" : coordinator.sneakPeek.icon)
            ProgressView(value: min(1, max(0, Double(coordinator.sneakPeek.value))))
                .frame(width: 116)
        }
        .foregroundStyle(.white).tint(.white).padding(.horizontal, 12)
        .frame(height: 24).background(.black, in: Capsule()).padding(.top, 2)
    }
}

private struct IslandContainer: View {
    let metrics: IslandLayoutMetrics
    let phase: IslandPolicy.Phase
    let banner: IslandNotification?
    let bannerSize: CGSize?
    let inset: CGFloat
    let playing: Bool
    let showArtwork: Bool
    let trackPresentation: (CGSize) -> Void
    @Namespace private var artworkNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let expanded = phase == .expanded
        let large = expanded || phase == .notification
        let size = bannerSize ?? (expanded ? openNotchSize : metrics.size)
        let shape = RoundedRectangle(cornerRadius: expanded ? 24 : large ? 20 : metrics.height / 2, style: .continuous)
        let animation = Animation.spring(response: large ? 0.32 : 0.26,
                                         dampingFraction: large ? 0.86 : 0.92, blendDuration: 0.1)
        ZStack(alignment: .top) {
            shape.fill(.black).frame(width: size.width, height: size.height)
                .onGeometryChange(for: CGSize.self, of: { $0.size }, action: trackPresentation)
            if let banner, phase == .notification {
                IslandNotificationView(message: banner, size: size, inset: inset)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: reduceMotion ? 0.08 : 0.14)
                        .delay(reduceMotion ? 0 : 0.08)), removal: .opacity.animation(.easeOut(duration: 0.08))))
            } else if expanded {
                ContentView(floating: true, islandNamespace: reduceMotion ? nil : artworkNamespace)
                    .frame(width: openNotchSize.width, height: openNotchSize.height, alignment: .top)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: reduceMotion ? 0.08 : 0.14)
                        .delay(reduceMotion ? 0 : 0.08)), removal: .opacity.animation(.easeOut(duration: 0.08))))
                    .task {
                        try? await Task.sleep(for: .milliseconds(320))
                        if !Task.isCancelled { MusicManager.shared.forceUpdate() }
                    }
            } else if phase == .compact {
                IslandCompactView(metrics: metrics, playing: playing && !reduceMotion,
                                  showArtwork: showArtwork, namespace: artworkNamespace)
                    .transition(.opacity.animation(.easeOut(duration: 0.08)))
            }
        }
        .frame(width: openNotchSize.width, height: openNotchSize.height, alignment: .top)
        .mask(alignment: .top) { shape.frame(width: size.width, height: size.height) }
        .padding(.top, large ? 0 : metrics.topOffset)
        .opacity(phase == .hidden ? 0 : 1)
        .allowsHitTesting(phase != .hidden)
        .accessibilityHidden(phase == .hidden)
        .animation(reduceMotion ? nil : animation, value: size)
    }
}

struct FloatingIsland: View {
    @ObservedObject var controller: IslandController
    let model: BoringViewModel
    @AppStorage("musicLiveActivityEnabled") private var musicEnabled = true

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if controller.original {
                ContentView()
                    .opacity(controller.phase == .notification ? 0 : 1)
                    .allowsHitTesting(controller.phase != .notification)
                    .accessibilityHidden(controller.phase == .notification)
            }
            if controller.phase == .hud {
                IslandHUD()
            } else if let profile = controller.profile, profile.fullscreen == false || controller.phase == .expanded {
                IslandContainer(metrics: profile.metrics, phase: controller.phase,
                                banner: controller.banner, bannerSize: controller.bannerSize, inset: controller.bannerInset,
                                playing: controller.playing, showArtwork: controller.showArtwork,
                                trackPresentation: controller.trackPresentation)
                    .transition(.opacity)
            }
        }
        .onAppear { controller.start() }
        .onDisappear { controller.stop() }
        .onChange(of: musicEnabled) { controller.refresh() }
    }
}
