import SwiftUI
import Combine

final class XPCHelperClient {
    static let shared = XPCHelperClient()
    func isAccessibilityAuthorized() async -> Bool { false }
    func requestAccessibilityAuthorization() {}
}

extension IslandPreferences {
    var allDisplays: Bool { false }
    var hoverEnabled: Bool { true }
}
class MusicManager: ObservableObject {
    static let shared = MusicManager()
    @Published var bundleIdentifier: String? = "fixture.player"
    @Published var isPlaying = false
    var albumArt = NSImage()
    let islandArtwork = IslandArtwork()
    func forceUpdate() {}
    var songTitle = ""
}
enum Kind { case music, battery, download, volume }
struct Peek { var show = false; var type = Kind.music; var icon = ""; var value: CGFloat = 0 }
class BoringViewCoordinator: ObservableObject {
    static let shared = BoringViewCoordinator()
    @Published var sneakPeek = Peek()
    @Published var musicLiveActivityEnabled = true
}
class SharingStateManager {
    static let shared = SharingStateManager()
    var preventNotchClose = false
}
#if !canImport(MacroVisionKit)
class FullscreenMediaDetector: ObservableObject {
    static let shared = FullscreenMediaDetector()
    @Published var activeScreens: Set<String>? = []
    func permitsNotification(on id: String) async -> Bool { activeScreens?.contains(id) == false }
    func scheduleCoverageCheck() {}
}
#endif
class BoringViewModel: ObservableObject {
    enum State { case open, closed }
    enum Section { case shelf, home }
    @Published var currentView = Section.home
    @Published var screenUUID: String?
    @Published var notchState = State.closed
    var isBatteryPopoverActive = false
    var anyDropZoneTargeting = false
    func open(refreshMusic: Bool = true) { notchState = .open }
    func close() { notchState = .closed }
}
struct ContentView: View {
    var floating = false
    var islandNamespace: Namespace.ID?
    var body: some View { Color.black }
}
let windowSize = CGSize(width:640,height:210)
let openNotchSize = CGSize(width:640,height:190)
