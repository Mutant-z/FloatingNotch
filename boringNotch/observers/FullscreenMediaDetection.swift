//
//  FullscreenMediaDetection.swift
//  boringNotch
//
//  Created by Richard Kunkli on 06/09/2024.
//

import AppKit
import Combine
import Defaults
import MacroVisionKit

@MainActor
final class FullscreenMediaDetector: ObservableObject {
    static let shared = FullscreenMediaDetector()
    
    @Published var fullscreenStatus: [String: Bool] = [:]
    
    @Published private(set) var activeScreens: Set<String>?
    private var latestSpaces: [FullScreenMonitor.SpaceInfo] = []
    private var subscriptions = Set<AnyCancellable>()
    private var monitorTask: Task<Void, Never>?
    private var coverageTask: Task<Void, Never>?
    private var followUp: Task<Void, Never>?
    private var coveredScreens = Set<String>()
    private var nativeScreens: Set<String>?
    
    private init() {
        startMonitoring()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
                   workspace.publisher(for: NSWorkspace.didWakeNotification),
                   workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification),
                   NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshCoverage()
                self?.scheduleCoverageCheck()
            }
            .store(in: &subscriptions)
        IslandPreferences.shared.$displays.combineLatest(IslandPreferences.shared.$locked)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshCoverage() }
            .store(in: &subscriptions)
        Defaults.publisher(.hideNotchOption).map { _ in () }
            .merge(with: MusicManager.shared.$bundleIdentifier.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshMediaFilter() }
            .store(in: &subscriptions)
    }
    
    deinit {
        monitorTask?.cancel()
        coverageTask?.cancel()
        followUp?.cancel()
    }
    
    private func startMonitoring() {
        monitorTask = Task { @MainActor in
            let stream = await FullScreenMonitor.shared.spaceChanges()
            for await spaces in stream {
                updateStatus(with: spaces)
            }
        }
    }
    
    private func updateStatus(with spaces: [MacroVisionKit.FullScreenMonitor.SpaceInfo]) {
        latestSpaces = spaces
        nativeScreens = Set(spaces.compactMap(\.screenUUID))
        publishScreens()
        refreshCoverage()
        refreshMediaFilter()
    }

    private func publishScreens() {
        let next = nativeScreens?.union(coveredScreens)
        if next != activeScreens { activeScreens = next }
    }

    func permitsNotification(on id: String) async -> Bool {
        guard nativeScreens?.contains(id) == false,
              let screen = NSScreen.screen(withUUID: id),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        let display = CGDisplayBounds(number.uint32Value)
        let bounds = await Self.windowBounds()
        guard !Task.isCancelled, nativeScreens?.contains(id) == false else { return false }
        let covered = bounds.contains { IslandProfile.coversDisplay(display, window: $0) }
        if covered { coveredScreens.insert(id) }
        else { coveredScreens.remove(id) }
        publishScreens()
        return !covered
    }

    func scheduleCoverageCheck() {
        guard followUp == nil else { return }
        followUp = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.followUp = nil
            self?.refreshCoverage()
        }
    }

    private func refreshCoverage() {
        coverageTask?.cancel()
        let displays = NSScreen.screens.compactMap { screen -> (String, CGRect)? in
            guard let id = screen.displayUUID,
                  nativeScreens?.contains(id) == false,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (id, CGDisplayBounds(number.uint32Value))
        }
        guard !IslandPreferences.shared.locked else { return }
        guard !displays.isEmpty else {
            coveredScreens.removeAll()
            publishScreens()
            return
        }
        coverageTask = Task { [weak self] in
            let windows = await Self.windowBounds()
            guard let self, !Task.isCancelled else { return }
            coveredScreens = Set(displays.compactMap { id, display in
                windows.contains { IslandProfile.coversDisplay(display, window: $0) } ? id : nil
            })
            publishScreens()
        }
    }

    private nonisolated static func windowBounds() async -> [CGRect] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return (windows as? [[String: Any]] ?? []).compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowOwnerPID as String] as? Int32 != ProcessInfo.processInfo.processIdentifier,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
    }

    private func refreshMediaFilter() {
        let spaces = latestSpaces
        var newStatus: [String: Bool] = [:]
        
        for space in spaces {
            if let uuid = space.screenUUID {
                let shouldDetect: Bool
                if Defaults[.hideNotchOption] == .nowPlayingOnly, let musicSourceBundle = MusicManager.shared.bundleIdentifier  {
                    shouldDetect = space.runningApps.contains(musicSourceBundle)
                } else {
                    shouldDetect = true
                }
                newStatus[uuid] = shouldDetect
            }
        }
        
        self.fullscreenStatus = newStatus
    }
}

