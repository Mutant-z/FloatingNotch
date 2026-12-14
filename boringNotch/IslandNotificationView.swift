import SwiftUI

extension IslandNotification {
    func cardSize(width: CGFloat, inset: CGFloat) -> CGSize {
        let proposed: CGSize
        if body != nil { proposed = CGSize(width: 380, height: 80) }
        else if title != nil { proposed = CGSize(width: 320, height: 56) }
        else { proposed = CGSize(width: 224, height: 36) }
        return CGSize(width: min(width, proposed.width), height: min(openNotchSize.height, proposed.height + inset))
    }
}

@MainActor
struct NotificationAppIcon: View {
    let id: String
    let size: CGFloat
    private static let cache = NSCache<NSString, NSImage>()

    private var icon: NSImage {
        if let cached = Self.cache.object(forKey: id as NSString) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return NSApp.applicationIconImage ?? NSImage()
        }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        Self.cache.countLimit = 100
        Self.cache.setObject(image, forKey: id as NSString)
        return image
    }

    var body: some View {
        Image(nsImage: icon).resizable().scaledToFit().frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct IslandNotificationView: View {
    let message: IslandNotification
    let size: CGSize
    let inset: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            NotificationAppIcon(id: message.bundleIdentifier, size: message.body != nil ? 40 : message.title != nil ? 34 : 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(message.appName).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if message.count > 1 {
                        Text("+\(message.count - 1)").monospacedDigit().padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.white.opacity(0.16), in: Capsule())
                    } else {
                        Text("刚刚").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11))
                if let title = message.title {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
                if let body = message.body {
                    Text(body).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .id(message.id)
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.12), value: message.id)
        .padding(.horizontal, 14).padding(.top, inset)
        .frame(width: size.width, height: size.height)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }
}
