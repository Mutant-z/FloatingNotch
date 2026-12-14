import Foundation

struct BannerPreferences: Codable, Equatable {
    var enabled = false
    var seconds = 4
    var pauseOnHover = true
    var openOnClick = true
    var merge = true
    var rules: [NotificationAppRule] = []
}

struct IslandNotificationQueue {
    private(set) var current: IslandNotification?
    private(set) var waiting = [IslandNotification]()
    private var lastTick: TimeInterval?
    private var elapsed: TimeInterval = 0
    private var total: TimeInterval = 0
    private var limit: TimeInterval = 0
    private var paused = false
    private var blocked = false

    var visible: IslandNotification? { blocked ? nil : current }

    mutating func enqueue(_ message: IslandNotification, preferences: BannerPreferences, now: TimeInterval) {
        guard message.id != current?.id, !waiting.contains(where: { $0.id == message.id }) else { return }
        if preferences.merge {
            func matches(_ item: IslandNotification) -> Bool {
                item.bundleIdentifier == message.bundleIdentifier &&
                    abs(item.receivedAt.timeIntervalSince(message.receivedAt)) <= 3
            }
            if let active = current, matches(active) {
                var next = message
                next.count += active.count
                current = next
                let sinceTick = paused || blocked ? 0 : max(0, now - (lastTick ?? now))
                limit = min(8, elapsed + sinceTick + Double(preferences.seconds))
                return
            }
            if let index = waiting.lastIndex(where: matches) {
                var next = message
                next.count += waiting[index].count
                waiting[index] = next
                return
            }
        }
        if waiting.count >= 5 { waiting.removeFirst() }
        waiting.append(message)
    }

    mutating func dismiss() {
        current = nil
        paused = false
        lastTick = nil
    }

    mutating func advance(now: TimeInterval, date: Date, busy: Bool, hovered: Bool, seconds: Int) -> TimeInterval? {
        let wasBlocked = blocked
        if let lastTick, current != nil, !paused && !blocked {
            let delta = max(0, now - lastTick)
            elapsed += delta
            total += delta
        }
        lastTick = now
        blocked = busy
        paused = hovered && !busy
        waiting.removeAll { date.timeIntervalSince($0.receivedAt) >= 15 }
        if total >= 12 { self = Self(); return nil }
        if elapsed >= limit || ((busy || wasBlocked) && current.map { date.timeIntervalSince($0.receivedAt) >= 15 } == true) {
            current = nil
        }
        if current == nil && waiting.isEmpty { self = Self(); return nil }
        if !busy && current == nil {
            current = waiting.removeFirst()
            elapsed = 0
            limit = Double(seconds)
        }
        var delays = waiting.map { 15 - date.timeIntervalSince($0.receivedAt) }
        if let current {
            if busy { delays.append(15 - date.timeIntervalSince(current.receivedAt)) }
            else if !paused { delays.append(min(limit - elapsed, 12 - total)) }
        }
        return delays.min().map { now + max(0.01, $0) }
    }
}
