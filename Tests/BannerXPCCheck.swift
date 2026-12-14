import AppKit
import Combine

final class XPCHelperClient {
    static let shared = XPCHelperClient()
    func isAccessibilityAuthorized() async -> Bool {
        let link = NSXPCConnection(serviceName: "local.floatingnotch.desktop.BoringNotchXPCHelper")
        link.remoteObjectInterface = NSXPCInterface(with: BoringNotchXPCHelperProtocol.self)
        link.resume()
        defer { link.invalidate() }
        return await withCheckedContinuation { reply in
            let proxy = link.remoteObjectProxyWithErrorHandler { error in
                print("FAIL: authorization XPC", error.localizedDescription)
                exit(1)
            } as! BoringNotchXPCHelperProtocol
            proxy.isAccessibilityAuthorized { reply.resume(returning: $0) }
        }
    }
}

struct IslandPreferences {
    static let shared = IslandPreferences()
    let locked = false
}

struct FullscreenMediaDetector {
    static let shared = FullscreenMediaDetector()
    let activeScreens: Set<String>? = []
    func permitsNotification(on id: String) async -> Bool { true }
}

@main
enum BannerXPCCheck {
    @MainActor static func main() {
        Task { @MainActor in
            let coordinator = NotificationCoordinator(store: nil)
            let bundle = "com.apple.ScriptEditor2"
            var messages = [(String, IslandNotification)]()
            let events = coordinator.events.sink { messages.append($0) }
            defer { events.cancel(); coordinator.stop() }
            for mode in [NotificationPreviewMode.full, .titleOnly, .appOnly] {
                let rule = NotificationAppRule(bundleIdentifier: bundle, displayName: "Script Editor", previewMode: mode)
                coordinator.preferences = BannerPreferences(enabled: true, rules: [rule])
                for _ in 0..<60 where coordinator.status == "waiting" {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                let status = coordinator.status
                if status == "permission" { print("SKIP: helper not authorized"); exit(0) }
                guard status == "listening" else { print("FAIL: monitor status:", status); exit(1) }
                guard let target = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.displayUUID else {
                    print("FAIL: no display for pointer")
                    exit(1)
                }
                messages.removeAll()
                let marker = UUID().uuidString
                let sender = Process()
                sender.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                sender.arguments = ["-e", "display notification \"\(marker)\" with title \"FloatingNotch\" subtitle \"Synthetic\""]
                do {
                    try sender.run()
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    print("FAIL: test notification could not be sent")
                    exit(1)
                }
                guard messages.count == 1, let (screen, item) = messages.first,
                      screen == target, item.bundleIdentifier == bundle,
                      item.title == (mode == .appOnly ? nil : "FloatingNotch"),
                      item.body == (mode == .full ? marker : nil) else {
                    print("FAIL: routed banner count or redaction:", messages.count, mode)
                    exit(1)
                }
                print("PASS: synthetic banner -> AX -> XPC -> coordinator, display and preview:", mode)
            }
            coordinator.stop()
            exit(0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(30))
        print("FAIL: XPC timeout")
        exit(1)
    }
}
