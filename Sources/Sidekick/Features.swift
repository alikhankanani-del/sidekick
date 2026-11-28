import AppKit
import Combine
import SwiftUI

/// Wires the Option-twice chat bar into the companion.
extension AppDelegate {
    func startFeatures() {
        topChat.onAsk = { [weak self] t in self?.companion.ask(t, textOnly: true) }
        topChat.onNewChat = { [weak self] in self?.companion.resetConversation() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            if ObsidianVault.shared.enabled { ObsidianVault.shared.ensure() }
            MemoryKeeper.shared.start()
        }
    }

    func stopFeatures() {}
}

@MainActor var featureBag = Set<AnyCancellable>()
