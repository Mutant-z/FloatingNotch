import AppKit
import ApplicationServices

@main
struct BannerProbe {
    static func main() throws {
        guard AXIsProcessTrusted() else { print("SKIP: accessibility unavailable"); return }
        let bundle = "com.apple.ScriptEditor2"
        let config = BannerConfiguration(rules: [
            NotificationAppRule(bundleIdentifier: bundle, displayName: "Script Editor", previewMode: .full)
        ], names: ["脚本编辑器": [bundle], "Script Editor": [bundle]])
        let marker = UUID().uuidString
        var matches = 0
        let observer = NotificationBannerObserver(config: config, deliver: { message in
            if message.title == "FloatingNotch" && message.body == marker { matches += 1 }
        }, report: { print("AX:", $0) })
        observer.start()
        defer { observer.stop() }
        let sender = Process()
        sender.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        sender.arguments = ["-e", "display notification \"\(marker)\" with title \"FloatingNotch\""]
        try sender.run()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        guard matches == 1 else { print("FAIL: synthetic banners matched:", matches); exit(1) }
        print("PASS: one synthetic AX banner, exact title and body")
    }
}
