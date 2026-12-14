import AppKit
import ApplicationServices

struct NotificationBannerParser {
    static func source(description: String, fields: [String]) -> String? {
        let suffix = fields.filter { !$0.isEmpty }.joined(separator: ", ")
        guard !suffix.isEmpty, description.hasSuffix(" " + suffix) else { return nil }
        return String(description.dropLast(suffix.count + 1))
    }

    static func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(node, key as CFString, &value)
        return value
    }

    static func parse(_ node: AXUIElement, config: BannerConfiguration) -> IslandNotification? {
        let bundle = attribute(node, "AXBundleIdentifier") as? String
        let directName = attribute(node, "AXApplicationName") as? String
        let children = attribute(node, "AXChildren") as? [AXUIElement] ?? []
        var elements = [String: AXUIElement]()
        for child in children where attribute(child, "AXRole") as? String == "AXStaticText" {
            if let key = attribute(child, "AXIdentifier") as? String { elements[key] = child }
        }
        func value(_ key: String) -> String? {
            guard let child = elements[key], let text = attribute(child, "AXValue") as? String, !text.isEmpty else { return nil }
            return text
        }
        var name = directName ?? value("appName")
        if name == nil && bundle == nil {
            guard let description = attribute(node, "AXAttributedDescription") as? NSAttributedString else { return nil }
            guard config.names.keys.contains(where: { description.string.hasPrefix($0 + " ") }) ||
                config.rules.contains(where: { rule in
                    rule.confirmedName.map { description.string.hasPrefix($0 + " ") } == true
                }) else { return nil }
            name = source(description: description.string, fields: ["title", "subtitle", "body"].compactMap(value))
        }
        guard let rule = config.resolve(bundle: bundle, name: name ?? "") else { return nil }
        let title = rule.previewMode != .appOnly ? value("title").map { String($0.prefix(160)) } : nil
        let body = rule.previewMode == .full ? value("body").map { String($0.prefix(500)) } : nil
        return IslandNotification(bundleIdentifier: rule.id, appName: rule.displayName, title: title, body: body)
    }
}

final class NotificationBannerObserver {
    private let config: BannerConfiguration
    private let deliver: (IslandNotification) -> Void
    private let report: (String) -> Void
    private(set) var status = "waiting" {
        didSet { if oldValue != status { report(status) } }
    }
    private var observer: AXObserver?
    private var root: AXUIElement?
    private var tokens = [NSObjectProtocol]()
    private var checks = [DispatchWorkItem]()
    private var seen = [String: Date]()
    private var baseline = true
    private let centerID = "com.apple.notificationcenterui"

    init(config: BannerConfiguration, deliver: @escaping (IslandNotification) -> Void, report: @escaping (String) -> Void) {
        self.config = config
        self.deliver = deliver
        self.report = report
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            tokens.append(workspace.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == self.centerID else { return }
                self.attach()
            })
        }
        attach()
    }

    func stop() {
        detach()
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        tokens.removeAll()
        status = "stopped"
    }

    private func detach() {
        checks.forEach { $0.cancel() }
        checks.removeAll()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        root = nil
        seen.removeAll()
        baseline = true
    }

    private func attach() {
        detach()
        guard AXIsProcessTrusted() else { status = "permission"; return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: centerID).first,
              app.bundleURL?.path == "/System/Library/CoreServices/NotificationCenter.app" else {
            status = "waiting"
            return
        }
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        var handle: AXObserver?
        let result = AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<NotificationBannerObserver>.fromOpaque(context).takeUnretainedValue().schedule()
        }, &handle)
        guard result == .success, let handle else { status = "unsupported"; return }
        let events = ["AXWindowCreated", "AXCreated", "AXLayoutChanged", "AXValueChanged"]
        let context = Unmanaged.passUnretained(self).toOpaque()
        let registered = events.filter {
            AXObserverAddNotification(handle, application, $0 as CFString, context) == .success
        }
        guard !registered.isEmpty else { status = "unsupported"; return }
        root = application
        observer = handle
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(handle), .commonModes)
        scan()
        status = baseline ? "waiting" : "listening"
        if baseline { schedule() }
    }

    private func schedule() {
        guard checks.isEmpty else { return }
        for delay in [80, 200, 400] {
            let check = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if delay == 400 { self.checks.removeAll() }
                self.scan()
            }
            checks.append(check)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: check)
        }
    }

    private func scan() {
        guard let root else { return }
        guard AXIsProcessTrusted() else { detach(); status = "permission"; return }
        guard let windows = NotificationBannerParser.attribute(root, "AXWindows") as? [AXUIElement] else { return }
        let now = Date()
        seen = seen.filter { now.timeIntervalSince($0.value) < 120 }
        var budget = 160
        func visit(_ node: AXUIElement, depth: Int) {
            guard depth < 9, budget > 0 else { return }
            budget -= 1
            if NotificationBannerParser.attribute(node, "AXSubrole") as? String == "AXNotificationCenterBanner" {
                guard let key = NotificationBannerParser.attribute(node, "AXIdentifier") as? String, !key.isEmpty else { return }
                if baseline || seen[key] != nil { seen[key] = now; return }
                guard let message = NotificationBannerParser.parse(node, config: config) else { return }
                seen[key] = now
                deliver(message)
                return
            }
            let children = NotificationBannerParser.attribute(node, "AXChildren") as? [AXUIElement] ?? []
            for child in children.prefix(40) { visit(child, depth: depth + 1) }
        }
        for window in windows where NotificationBannerParser.attribute(window, "AXSubrole") as? String == "AXSystemDialog" {
            visit(window, depth: 0)
        }
        baseline = false
        status = "listening"
    }
}
