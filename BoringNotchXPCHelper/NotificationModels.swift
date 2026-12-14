import Foundation

enum NotificationPreviewMode: String, CaseIterable, Codable {
    case appOnly, titleOnly, full
}

struct NotificationAppRule: Identifiable, Codable, Equatable {
    let bundleIdentifier: String
    var displayName: String
    var enabled = true
    var previewMode = NotificationPreviewMode.appOnly
    var confirmedName: String?
    var id: String { bundleIdentifier }

    func filter(_ message: IslandNotification) -> IslandNotification? {
        guard enabled, message.bundleIdentifier == id else { return nil }
        var result = message
        result.appName = displayName
        if previewMode == .appOnly { result.title = nil }
        if previewMode != .full { result.body = nil }
        return result
    }
}

struct IslandNotification: Identifiable, Codable, Equatable {
    var id = UUID()
    let bundleIdentifier: String
    var appName: String
    var title: String?
    var body: String?
    var receivedAt = Date()
    var count = 1
}

struct BannerConfiguration: Codable {
    let rules: [NotificationAppRule]
    let names: [String: Set<String>]

    func resolve(bundle: String?, name: String) -> NotificationAppRule? {
        if let bundle, !bundle.isEmpty {
            return rules.first { $0.enabled && $0.id == bundle }
        }
        guard !name.isEmpty else { return nil }
        let confirmed = rules.filter { $0.enabled && $0.confirmedName == name }
        if !confirmed.isEmpty { return confirmed.count == 1 ? confirmed.first : nil }
        guard let matches = names[name], matches.count == 1 else { return nil }
        return rules.first { $0.enabled && matches.contains($0.id) }
    }
}

@objc protocol BannerMonitoring {
    func startNotificationMonitoring(_ configuration: Data, with reply: @escaping (String) -> Void)
    func stopNotificationMonitoring()
    func notificationMonitoringStatus(with reply: @escaping (String) -> Void)
}

@objc protocol BannerReceiving {
    func didReceiveNotification(_ payload: Data)
    func monitoringStatusChanged(_ status: String)
}
