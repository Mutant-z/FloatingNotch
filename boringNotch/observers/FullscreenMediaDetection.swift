//
//  FullscreenMediaDetection.swift
//  boringNotch
//
//  Created by Richard Kunkli on 06/09/2024.
//

import Foundation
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
    
    private init() {
        startMonitoring()
        Defaults.publisher(.hideNotchOption).map { _ in () }
            .merge(with: MusicManager.shared.$bundleIdentifier.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshMediaFilter() }
            .store(in: &subscriptions)
    }
    
    deinit {
        monitorTask?.cancel()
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
        activeScreens = Set(spaces.compactMap(\.screenUUID))
        refreshMediaFilter()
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

