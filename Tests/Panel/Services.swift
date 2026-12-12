import SwiftUI
import Combine

extension IslandPreferences {
    var allDisplays: Bool { false }
    var hoverEnabled: Bool { true }
}
class MusicManager: ObservableObject {
    static let shared = MusicManager()
    @Published var isPlaying = false
    var albumArt = NSImage()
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
class FullscreenMediaDetector: ObservableObject {
    static let shared = FullscreenMediaDetector()
    @Published var activeScreens: Set<String>? = []
}
class BoringViewModel: ObservableObject {
    enum State { case open, closed }
    enum Section { case shelf, home }
    @Published var currentView = Section.home
    @Published var screenUUID: String?
    @Published var notchState = State.closed
    var isBatteryPopoverActive = false
    var anyDropZoneTargeting = false
    func open() { notchState = .open }
    func close() { notchState = .closed }
}
struct ContentView: View {
    var floating = false
    var body: some View { Color.black }
}
let windowSize = CGSize(width:640,height:210)
let openNotchSize = CGSize(width:640,height:190)
