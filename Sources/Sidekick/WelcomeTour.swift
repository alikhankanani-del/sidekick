import AppKit
import SidekickCore
import SwiftUI

/// The hello when Sidekick starts, and the first-run tour, where Sidekick introduces itself and shows
/// the user around their own screen: the menu bar icon, how to talk, pointing, guides, writing and task cards.
@MainActor
final class WelcomeTour {
    private unowned let app: AppDelegate
    private var task: Task<Void, Never>?
    private var tryWaiter: CheckedContinuation<Bool, Never>?
    var isRunning: Bool { task != nil }

    static let doneKey = "tourDone"

    init(app: AppDelegate) { self.app = app }

    private var companion: CompanionController { app.companion }
    private var settings: AppSettings { app.settings }

    /// What to hold to talk, spoken ("Control and Option") or written ("⌃⌥").
    private var talkKeys: (spoken: String, symbol: String) {
        if settings.modifierPushToTalk && app.modifierPushToTalkActive { return (settings.holdKeys.spoken, settings.holdKeys.symbol) }
        return (settings.summonShortcut.display, settings.summonShortcut.display)
    }

    // MARK: Hello

    /// Every launch: the companion whips in from the edge of the screen to the cursor. Silent: no voice, no caption.
    func greet() {
        guard settings.showCompanion, settings.greetOnLaunch else { return }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await companion.overlay.arrive()
        }
    }

    /// First launch, before permissions: say hi and point at the setup checklist.
    func introduceSetup(panelFrame: CGRect) {
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            await companion.overlay.greet()
            let cg = CGRect(x: panelFrame.minX, y: ScreenSpace.mainHeight - panelFrame.maxY, width: panelFrame.width, height: 60)
            await companion.show(cg: cg, label: "", circle: false)
            await companion.narrate("Hi, I'm Sidekick! Let's get me set up. It only takes a minute.")
            await companion.backToCursor()
            companion.hideCaption(after: 4)
        }
    }

    // MARK: Tour

    func start() {
        stop()
        task = Task { [weak self] in
            await self?.run()
            self?.finish()
        }
    }

    /// Esc, the emergency stop, or starting it again.
    func stop() {
        guard let task else { return }
        task.cancel()
        tryWaiter?.resume(returning: false)
        tryWaiter = nil
        finish()
        Task { await companion.backToCursor() }
    }

    private func finish() {
        task = nil
        companion.onTurnFinished = nil
        companion.nextTurnHint = nil
        companion.suppressFollowUp = false
        companion.hideCaption(after: 2.5)
    }

    private func run() async {
        let c = companion
        c.suppressFollowUp = true
        c.speech.useKokoro = settings.useKokoro
        c.speech.prepare()
        await c.overlay.greet()

        guard await say("Hi, I'm Sidekick! I live right here, next to your cursor.") else { return }
        guard await say("When you talk to me, I look at your screen, answer out loud, and point things out.") else { return }

        if let icon = app.statusItemFrameCG {
            await c.show(cg: icon, label: "Sidekick", circle: true)
            guard await say("This sparkle in your menu bar is my home. Settings, the chat panel and this tour live there.") else { return }
            await c.backToCursor()
        }

        let keys = talkKeys
        guard await say("To talk to me, hold \(keys.spoken), ask anything, then let go.") else { return }
        guard await say("Try it now. Hold \(keys.spoken) and say hi.") else { return }
        c.nextTurnHint = "This is their very first try, during your welcome tour. Reply warmly in one short sentence. Don't point and don't ask a question."
        let tried = await waitForTry(seconds: 25)
        guard !Task.isCancelled else { return }
        await waitUntilIdle()
        guard await say(tried ? "Perfect, just like that." : "No rush, you can try it any time.") else { return }

        if app.modifierPushToTalkActive {
            guard await say("If you'd rather type, double-tap Control and a little text box pops up.") else { return }
        }

        // Pointing demo on something every Mac has: the Apple menu.
        if let main = NSScreen.screens.first {
            let menuBar = main.frame.height - main.visibleFrame.maxY
            await c.show(cg: CGRect(x: 8, y: 2, width: 24, height: max(menuBar - 4, 18)), label: "", circle: true)
            guard await say("Ask me where something is, and I'll show you, like this.") else { return }
            await c.backToCursor()
        }
        guard await say("Ask how to do something, and we'll do it together. I'll circle each thing to click, and wait for you.") else { return }
        guard await say("If you select some text, or move your mouse around something while you ask, I'll know that's what you mean.") else { return }
        guard await say("And if you ask me to write something, like a reply, I'll type it right where your cursor is.") else { return }

        if let main = NSScreen.screens.first {
            let v = main.visibleFrame
            let topRight = CGRect(x: v.maxX - 300, y: main.frame.height - v.maxY + 12, width: 280, height: 60)
            await c.show(cg: topRight, label: "", circle: false)
            guard await say("Bigger jobs run in the background, with a card up here so you can follow along.") else { return }
            await c.backToCursor()
        }
        guard await say("Press Escape any time to stop me. That's the tour. I'm right here whenever you need me!") else { return }
        await c.overlay.greet()
        UserDefaults.standard.set(true, forKey: Self.doneKey)
    }

    /// Speaks one line of the tour once Sidekick is free. False if the tour was stopped.
    private func say(_ line: String) async -> Bool {
        await waitUntilIdle()
        guard !Task.isCancelled else { return false }
        await companion.narrate(line)
        try? await Task.sleep(nanoseconds: 250_000_000)
        return !Task.isCancelled
    }

    /// The user may be talking to Sidekick in the middle of the tour; wait for that turn to finish.
    private func waitUntilIdle() async {
        var waited = 0.0
        while !companion.isIdle, waited < 60, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 0.2
        }
    }

    /// Waits for the user's first spoken turn to finish, or gives up after `seconds` if they don't try.
    private func waitForTry(seconds: Double) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            tryWaiter = c
            companion.onTurnFinished = { [weak self] in
                self?.tryWaiter?.resume(returning: true)
                self?.tryWaiter = nil
                self?.companion.onTurnFinished = nil
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                guard let self, self.tryWaiter != nil else { return }
                // Mid-turn when time ran out: that still counts, so let it finish first.
                let wasTrying = !self.companion.isIdle
                var waited = 0.0
                while !self.companion.isIdle, waited < 60, self.tryWaiter != nil {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    waited += 0.2
                }
                self.tryWaiter?.resume(returning: wasTrying)
                self.tryWaiter = nil
                self.companion.onTurnFinished = nil
            }
        }
    }
}

/// First launch: a friendly checklist for permissions and free keys, then the tour.
struct WelcomeView: View {
    @EnvironmentObject var app: AppDelegate
    @EnvironmentObject var settings: AppSettings
    @StateObject private var perms = Local(PermissionState())
    private let tick = Timer.publish(every: 1.2, on: .main, in: .common).autoconnect()

    private var ready: Bool { perms.value.mic && perms.value.accessibility && perms.value.screen }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Triangle().fill(companionAccent)
                        .frame(width: 20, height: 20)
                        .rotationEffect(.degrees(-45))
                        .padding(.top, 3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Hi, I'm Sidekick").font(.title3.weight(.semibold))
                        Text("I live next to your cursor. Hold a key, ask anything, and I'll look at your screen, answer out loud and point things out. Three quick steps first.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section("1 · Let me hear you") {
                PermissionRow(name: "Microphone", detail: "So you can talk to me", granted: perms.value.mic,
                              request: { Task { _ = await VoiceInput.authorize(); perms.value.refresh() } }, pane: "Privacy_Microphone")
                PermissionRow(name: "Speech Recognition", detail: "Live captions while you talk", granted: perms.value.speech,
                              request: { Task { _ = await VoiceInput.authorize(); perms.value.refresh() } }, pane: "Privacy_SpeechRecognition")
            }
            Section("2 · Let me see and point") {
                PermissionRow(name: "Accessibility", detail: "Find buttons and menus to point at, and hold-to-talk", granted: perms.value.accessibility,
                              request: Permissions.requestAccessibility, pane: "Privacy_Accessibility")
                PermissionRow(name: "Screen Recording", detail: "See your screen, only while you're asking", granted: perms.value.screen,
                              request: Permissions.requestScreenRecording, pane: "Privacy_ScreenCapture")
                Text("Turn Sidekick on in each list. If macOS asks to quit and reopen Sidekick, say yes: this checklist comes back where you left it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            AISection()
            Section {
                HStack {
                    Button("Skip for now") { app.finishSetup(startTour: false) }
                    Spacer()
                    Button(ready ? "Start the tour" : "Start the tour anyway") { app.finishSetup(startTour: true) }
                        .buttonStyle(.borderedProminent)
                        .tint(companionAccent)
                }
                if !ready {
                    Text("I work best once Microphone, Accessibility and Screen Recording are on.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { perms.value.refresh() }
        .onReceive(tick) { _ in perms.value.refresh() }
    }
}
