import AppKit
import Combine

enum NotificationAppRegistry {
    private static let localizedNames = [
        "com.tencent.xinWeChat": ["微信", "WeChat"],
        "com.apple.mail": ["邮件", "郵件", "Mail"],
        "com.apple.MobileSMS": ["信息", "訊息", "Messages"],
        "com.apple.ScriptEditor2": ["脚本编辑器", "Script Editor"],
        "com.electron.lark": ["飞书", "Feishu"]
    ]

    static func application(_ url: URL) -> NotificationAppRule? {
        guard url.pathExtension == "app", let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
              id != Bundle.main.bundleIdentifier, id != "com.apple.notificationcenterui" else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return NotificationAppRule(bundleIdentifier: id, displayName: name)
    }

    static func discover(running: [URL], selected: [NotificationAppRule]) async -> ([NotificationAppRule], [String: Set<String>]) {
        let manager = FileManager.default
        var urls = Set(running)
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            let entries = try? manager.contentsOfDirectory(at: URL(fileURLWithPath: folder),
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            urls.formUnion(entries ?? [])
        }
        var apps = [String: NotificationAppRule]()
        var names = [String: Set<String>]()
        for url in urls {
            guard let app = application(url) else { continue }
            apps[app.id] = app
            let localized = manager.displayName(atPath: url.path)
            for name in [app.displayName, url.deletingPathExtension().lastPathComponent,
                         localized.hasSuffix(".app") ? String(localized.dropLast(4)) : localized] + (localizedNames[app.id] ?? []) {
                names[name, default: []].insert(app.id)
            }
        }
        for app in selected where apps[app.id] != nil { names[app.displayName, default: []].insert(app.id) }
        return (apps.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }, names)
    }

    @MainActor static func open(_ id: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              Bundle(url: url)?.bundleIdentifier == id else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

private final class BannerReceiver: NSObject, BannerReceiving {
    let receive: (Data) -> Void
    let status: (String) -> Void

    init(receive: @escaping (Data) -> Void, status: @escaping (String) -> Void) {
        self.receive = receive
        self.status = status
    }
    func didReceiveNotification(_ payload: Data) { receive(payload) }
    func monitoringStatusChanged(_ value: String) { status(value) }
}

@MainActor
final class NotificationCoordinator: ObservableObject {
    static let shared = NotificationCoordinator()
    private let store: UserDefaults?
    private static let key = "FloatingNotch.notifications.v1"
    let events = PassthroughSubject<(String, IslandNotification), Never>()
    let clear = PassthroughSubject<Void, Never>()
    @Published private(set) var status = "stopped"
    @Published private(set) var apps: [NotificationAppRule] = []
    @Published var preferences: BannerPreferences {
        didSet {
            guard oldValue != preferences else { return }
            if let data = try? JSONEncoder().encode(preferences) { store?.set(data, forKey: Self.key) }
            configure()
        }
    }

    private var connection: NSXPCConnection?
    private var session = UUID()
    private var reconnect: Task<Void, Never>?
    private var permission: Task<Void, Never>?
    private var delivery: Task<Void, Never>?
    private var pending: [(String, IslandNotification)] = []
    private var locked = false
    private var names = [String: Set<String>]()
    private var discovery = UUID()

    init(store: UserDefaults? = .standard) {
        self.store = store
        preferences = store?.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(BannerPreferences.self, from: $0)
        } ?? BannerPreferences()
    }

    func refreshApps() async {
        let token = UUID()
        discovery = token
        let workspace = NSWorkspace.shared
        let urls = workspace.runningApplications.filter { $0.bundleIdentifier != Bundle.main.bundleIdentifier }.compactMap(\.bundleURL) +
            preferences.rules.compactMap { workspace.urlForApplication(withBundleIdentifier: $0.id) }
        let result = await NotificationAppRegistry.discover(running: urls, selected: preferences.rules)
        guard discovery == token else { return }
        apps = result.0
        names = result.1
    }

    func stop() {
        session = UUID()
        reconnect?.cancel()
        permission?.cancel()
        delivery?.cancel()
        delivery = nil
        pending.removeAll()
        (connection?.remoteObjectProxy as? BannerMonitoring)?.stopNotificationMonitoring()
        connection?.invalidate()
        connection = nil
        status = "stopped"
        clear.send()
    }

    func configure(locked: Bool? = nil) {
        if let locked { self.locked = locked }
        stop()
        guard preferences.enabled, !self.locked else { return }
        guard preferences.rules.contains(where: { $0.enabled }) else { status = "empty"; return }
        status = "waiting"
        let token = session
        permission = Task { [weak self] in
            guard let self else { return }
            await refreshApps()
            guard !Task.isCancelled, session == token else { return }
            var last: Bool?
            while !Task.isCancelled {
                let trusted = await XPCHelperClient.shared.isAccessibilityAuthorized()
                guard !Task.isCancelled, session == token else { return }
                if trusted != last {
                    last = trusted
                    if trusted { connect(token) }
                    else {
                        status = "permission"
                        pending.removeAll()
                        clear.send()
                        connection?.invalidate()
                        connection = nil
                    }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func connect(_ token: UUID) {
        let rules = preferences.rules.filter(\.enabled)
        let ids = Set(rules.map(\.id))
        let config = BannerConfiguration(rules: rules, names: names.filter { !$0.value.isDisjoint(with: ids) })
        guard let data = try? JSONEncoder().encode(config) else { status = "unsupported"; return }
        let link = NSXPCConnection(serviceName: "local.floatingnotch.desktop.BoringNotchXPCHelper")
        connection = link
        let receiver = BannerReceiver(receive: { [weak self, weak link] payload in
            DispatchQueue.main.async {
                guard let self, let link, self.connection === link, self.session == token,
                      let message = try? JSONDecoder().decode(IslandNotification.self, from: payload),
                      let rule = self.preferences.rules.first(where: { $0.id == message.bundleIdentifier }),
                      let filtered = rule.filter(message) else { return }
                self.route(filtered)
            }
        }, status: { [weak self, weak link] status in
            DispatchQueue.main.async {
                guard let self, let link, self.connection === link, self.session == token else { return }
                self.status = status
                if status != "listening" { self.clear.send() }
            }
        })
        link.remoteObjectInterface = NSXPCInterface(with: BannerMonitoring.self)
        link.exportedInterface = NSXPCInterface(with: BannerReceiving.self)
        link.exportedObject = receiver
        let linkID = ObjectIdentifier(link)
        let disconnected: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.session == token, self.connection.map(ObjectIdentifier.init) == linkID else { return }
                self.stop()
                self.status = "reconnecting"
                self.reconnect = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { self?.configure() }
                }
            }
        }
        link.interruptionHandler = disconnected
        link.invalidationHandler = disconnected
        link.resume()
        let proxy = link.remoteObjectProxyWithErrorHandler { _ in disconnected() } as? BannerMonitoring
        proxy?.startNotificationMonitoring(data) { receiver.monitoringStatusChanged($0) }
    }

    private func route(_ message: IslandNotification) {
        let pointer = NSEvent.mouseLocation
        guard !locked, !IslandPreferences.shared.locked,
              let id = NSScreen.screens.first(where: { $0.frame.contains(pointer) })?.displayUUID else { return }
        if pending.count == 5 { pending.removeFirst() }
        pending.append((id, message))
        guard delivery == nil else { return }
        let token = session
        delivery = Task { [weak self] in
            guard let self else { return }
            while !pending.isEmpty {
                let (target, item) = pending.removeFirst()
                let allowed = await FullscreenMediaDetector.shared.permitsNotification(on: target)
                guard !Task.isCancelled, session == token else { return }
                guard allowed, !locked, !IslandPreferences.shared.locked,
                      item.bundleIdentifier == "local.floatingnotch.desktop" || status == "listening" else { continue }
                events.send((target, item))
            }
            delivery = nil
        }
    }

    func preview() {
        route(IslandNotification(bundleIdentifier: "local.floatingnotch.desktop", appName: "FloatingNotch",
                                 title: "测试通知", body: "这是一条本地预览，不会发送系统通知。"))
    }
}
