public final class FullScreenMonitor {
    public static let shared = FullScreenMonitor()
    public struct SpaceInfo {
        public let screenUUID: String?
        public let runningApps = ["fixture.browser"]
    }
    private let events = AsyncStream<[SpaceInfo]>.makeStream()

    public func spaceChanges() async -> AsyncStream<[SpaceInfo]> { events.stream }

    public func send(_ screens: Set<String>) {
        events.continuation.yield(screens.map { SpaceInfo(screenUUID: $0) })
    }
}
