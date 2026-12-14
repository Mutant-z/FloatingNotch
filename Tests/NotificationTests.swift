import Foundation

@main
enum NotificationTests {
    static func main() throws {
        let base = Date()
        func item(_ id: String, _ time: Double = 0) -> IslandNotification {
            IslandNotification(bundleIdentifier: id, appName: id, title: "Title", body: "Private",
                               receivedAt: base.addingTimeInterval(time))
        }
        var settings = BannerPreferences()
        precondition(!settings.enabled && settings.rules.isEmpty && settings.seconds == 4)
        var rule = NotificationAppRule(bundleIdentifier: "A", displayName: "App")
        let incoming = item("A")
        precondition(rule.filter(item("B")) == nil)
        precondition(rule.filter(incoming)?.title == nil && rule.filter(incoming)?.body == nil)
        rule.previewMode = .titleOnly
        precondition(rule.filter(incoming)?.title == "Title" && rule.filter(incoming)?.body == nil)
        rule.previewMode = .full
        precondition(rule.filter(incoming)?.body == "Private")
        rule.enabled = false
        precondition(rule.filter(incoming) == nil)
        rule.enabled = true
        let names: [String: Set<String>] = ["应用": ["A"], "App": ["A", "B"]]
        let config = BannerConfiguration(rules: [rule], names: names)
        precondition(config.resolve(bundle: "B", name: "应用") == nil)
        precondition(config.resolve(bundle: "A", name: "") == rule)
        precondition(config.resolve(bundle: nil, name: "应用") == rule)
        precondition(config.resolve(bundle: nil, name: "App") == nil)
        precondition(config.resolve(bundle: nil, name: "Other") == nil)
        rule.confirmedName = "App"
        precondition(BannerConfiguration(rules: [rule], names: names).resolve(bundle: nil, name: "App") == rule)
        precondition(NotificationBannerParser.source(description: "App Name Title, Private", fields: ["Title","Private"]) == "App Name")
        precondition(NotificationBannerParser.source(description: "Other App Title", fields: ["Title"]) == "Other App")
        precondition(NotificationBannerParser.source(description: "App Title", fields: ["Private"]) == nil)
        settings.rules = [rule]
        let encoded = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(BannerPreferences.self, from: encoded)
        precondition(settings == restored && !String(decoding: encoded, as: UTF8.self).contains("Private"))

        var queue = IslandNotificationQueue()
        func send(_ value: IslandNotification) {
            queue.enqueue(value, preferences: settings, now: value.receivedAt.timeIntervalSince(base))
        }
        @discardableResult
        func tick(_ time: Double, busy: Bool = false, hovered: Bool = false) -> Double? {
            queue.advance(now: time, date: base.addingTimeInterval(time), busy: busy, hovered: hovered, seconds: settings.seconds)
        }
        send(incoming)
        precondition(tick(0) == 4)
        send(incoming)
        precondition(queue.visible?.count == 1)
        send(item("A", 2))
        precondition(tick(2) == 6 && queue.visible?.count == 2)
        send(item("A", 5))
        precondition(tick(5) == 8 && queue.visible?.count == 3)
        precondition(tick(6, hovered: true) == nil)
        precondition(tick(25) == 27)
        precondition(tick(27) == nil && queue.visible == nil)
        send(item("A"))
        send(item("B", 1))
        send(item("C", 2))
        send(item("D", 3))
        tick(3)
        precondition(queue.visible?.bundleIdentifier == "A")
        tick(7)
        precondition(queue.visible?.bundleIdentifier == "B")
        tick(11)
        precondition(queue.visible?.bundleIdentifier == "C")
        tick(15)
        precondition(queue.visible == nil && queue.waiting.isEmpty)
        send(incoming)
        tick(0, busy: true)
        precondition(queue.visible == nil && queue.waiting.count == 1)
        tick(15)
        precondition(queue.visible == nil && queue.waiting.isEmpty)
        send(incoming)
        tick(0)
        tick(1, busy: true)
        precondition(queue.visible == nil)
        precondition(tick(3) == 6 && queue.visible == incoming)
        tick(4, busy: true)
        precondition(tick(20) == nil && queue.visible == nil)
        send(incoming)
        tick(0)
        queue.dismiss()
        tick(4)
        precondition(queue.visible == nil)
        settings.merge = false
        for _ in 0..<100 { send(item("A")) }
        precondition(queue.waiting.count == 5)
        tick(0)
        precondition(queue.visible?.count == 1 && queue.waiting.count == 4)
        print("PASS: notification privacy, source matching, queue, merging, TTL, busy, hover, burst limits")
    }
}
