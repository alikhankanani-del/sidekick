import Carbon.HIToolbox
import AppKit
import AVFoundation
import Combine
import Speech
import SidekickCore
import SwiftUI

extension Notification.Name {
    static let sidekickFocusInput = Notification.Name("SidekickFocusInput")
    static let sidekickSuspendHotKeys = Notification.Name("SidekickSuspendHotKeys")
    static let sidekickResumeHotKeys = Notification.Name("SidekickResumeHotKeys")
    static let sidekickShowScreen = Notification.Name("SidekickShowScreen")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = AppSettings()
    lazy var voice = VoiceInput()
    lazy var model = AssistantModel(settings: settings, host: AppHost(delegate: self))
    lazy var companion = CompanionController(voice: voice, model: model, settings: settings) { [weak self] in self?.currentTargetPID() }
    let modifierPushToTalk = ModifierPushToTalk()
    lazy var quickInput = QuickInput()
    /// Short notices (agent finished, needs your OK) as a small toast near the bottom of the screen.
    lazy var notch = NotchController()
    lazy var topChat = TopChat(companion: companion.state)
    lazy var training = VoiceTraining(voice: voice, settings: settings)
    lazy var tour = WelcomeTour(app: self)
    private var listenRetry: Timer?
    @Published var modifierPushToTalkActive = false
    /// ⌥Space: a quick tap toggles the chat panel; holding it is push-to-talk.
    private var summonPressedAt: Date?
    private var summonHoldEngaged = false
    private var summonHoldTimer: Timer?
    var panel: FloatingPanel!
    var statusItem: NSStatusItem!
    @Published var hotKeyProblem: String?
    /// The app the user was in before summoning Sidekick; target of clicks and typing.
    var targetApp: NSRunningApplication?
    private var panelHiddenForInput = false
    private var bag = Set<AnyCancellable>()
    private let statusMenu = NSMenu()
    /// The red Stop pill under the menu bar icon while Sidekick is talking or working.
    private var lastStop = Date.distantPast

    func applicationWillTerminate(_ note: Notification) { stopFeatures() }

    /// Opening Sidekick again (Finder, Spotlight, its Dock icon) brings up the Sidekick app window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Studio.shared.open()
        return false
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        // The internet speed test is gone: drop the result it left behind.
        ["net.speed.at", "net.speed.bps"].forEach(UserDefaults.standard.removeObject(forKey:))
        AppFont.registerBundled()
        NSApp.setActivationPolicy(.accessory)
        installEditMenu()
        targetApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }

        let root = RootView()
            .environmentObject(model)
            .environmentObject(settings)
            .environmentObject(voice)
            .environmentObject(self)
        panel = FloatingPanel(rootView: root)
        panel.onEscape = { [weak self] in self?.hidePanel() }
        applyTheme()

        setUpStatusItem()
        registerHotKeys()
        startFeatures()

        model.onNeedsAttention = { [weak self] in self?.showPanel(focus: false) }
        voice.onFinished = { [weak self] text in
            guard let self else { return }
            if self.settings.voiceAutoSend { self.model.send(text) }
            else { NotificationCenter.default.post(name: .sidekickFocusInput, object: text) }
        }

        // Track the user's app so actions target it rather than Sidekick.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { $0 != .current }
            .sink { [weak self] app in self?.targetApp = app }
            .store(in: &bag)

        settings.$summonShortcut.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.registerHotKeys() } }.store(in: &bag)
        settings.$stopShortcut.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.registerHotKeys() } }.store(in: &bag)
        settings.$theme.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.applyTheme() } }.store(in: &bag)
        NotificationCenter.default.addObserver(forName: .sidekickSuspendHotKeys, object: nil, queue: .main) { _ in
            HotKeyManager.shared.unregisterAll()
        }
        NotificationCenter.default.addObserver(forName: .sidekickResumeHotKeys, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.registerHotKeys() }
        }

        // Status icon reflects what Sidekick is doing (running, listening, capturing).
        Publishers.CombineLatest3(model.$isRunning, voice.$isListening, model.$isCapturing)
            .receive(on: RunLoop.main)
            .sink { [weak self] running, listening, capturing in self?.updateStatusIcon(running: running, listening: listening, capturing: capturing) }
            .store(in: &bag)

        setUpCompanion()
        // Not needed in the first seconds: the local model list, and the permission report.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in Task { await self?.model.refreshModels() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.observePermissionChecks() }
        welcome()
        if let dir = ProcessInfo.processInfo.environment["SIDEKICK_SNAPSHOT_DIR"] { Task { await runSnapshots(to: dir) } }
        if let out = ProcessInfo.processInfo.environment["SIDEKICK_EDIT_TEST"] { runEditShortcutTest(writingTo: out) }
    }

    // MARK: Welcome

    /// First launch: the setup checklist (and Sidekick says hi). Setup done but no tour yet: the tour.
    /// Every other launch: a short hello beside the cursor.
    private func welcome() {
        let d = UserDefaults.standard
        if ProcessInfo.processInfo.environment["SIDEKICK_SNAPSHOT_DIR"] != nil { showPanel(focus: true); return }
        // People who set Sidekick up before the checklist existed ("onboarded") skip it.
        let setupDone = d.bool(forKey: "setupComplete") || d.bool(forKey: "onboarded")
        if !setupDone {
            showPanel(focus: false)
            NotificationCenter.default.post(name: .sidekickShowScreen, object: "welcome")
            tour.introduceSetup(panelFrame: panel.frame)
        } else if !d.bool(forKey: WelcomeTour.doneKey), settings.showCompanion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.tour.start() }
        } else {
            tour.greet()
        }
    }

    func finishSetup(startTour: Bool) {
        UserDefaults.standard.set(true, forKey: "setupComplete")
        NotificationCenter.default.post(name: .sidekickShowScreen, object: "chat")
        hidePanel()
        if startTour { self.startTour() } else { UserDefaults.standard.set(true, forKey: WelcomeTour.doneKey) }
    }

    func startTour() {
        hidePanel()
        if !settings.showCompanion { settings.showCompanion = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.tour.start() }
    }

    /// The menu bar icon's frame in CG space (for the tour to point at).
    var statusItemFrameCG: CGRect? {
        guard let window = statusItem.button?.window else { return nil }
        let f = window.frame
        return CGRect(x: f.minX, y: ScreenSpace.mainHeight - f.maxY, width: f.width, height: f.height)
    }

    // MARK: Self-test snapshots

    /// Debug aid: renders the panel's own views to PNG (no Screen Recording permission needed).
    /// SIDEKICK_SNAPSHOT_DIR=/tmp/shots [SIDEKICK_SNAPSHOT_PROMPT="…"] Sidekick.app/Contents/MacOS/Sidekick
    private func runSnapshots(to dir: String) async {
        func shot(_ name: String) {
            guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await pause(2)
        for theme in [Theme.light, .dark] {
            let saved = settings.theme
            settings.theme = theme
            await pause(0.6)
            shot("chat-\(theme.rawValue)")
            for s in ["settings", "history"] {
                NotificationCenter.default.post(name: .sidekickShowScreen, object: s)
                await pause(0.8)
                shot("\(s)-\(theme.rawValue)")
            }
            NotificationCenter.default.post(name: .sidekickShowScreen, object: "chat")
            settings.theme = saved
        }
        if let prompt = ProcessInfo.processInfo.environment["SIDEKICK_SNAPSHOT_PROMPT"] {
            model.newChat()
            model.send(prompt)
            var n = 0
            while model.isRunning, n < 600 {
                await pause(0.5)
                n += 1
                if n % 10 == 0 { shot("prompt-progress") }
                if model.pendingApproval != nil { shot("prompt-approval"); model.respondToApproval(false) }
            }
            await pause(0.5)
            shot("prompt-done")
        }
        if ProcessInfo.processInfo.environment["SIDEKICK_TOUR_TEST"] == "1" { await runTourSnapshots(dir: dir) }
        if let job = ProcessInfo.processInfo.environment["SIDEKICK_AGENT_TEST"] { await runAgentTest(job, dir: dir) }
        if let question = ProcessInfo.processInfo.environment["SIDEKICK_COMPANION_PROMPT"] {
            await runCompanionSnapshots(question: question, dir: dir)
        }
        FileManager.default.createFile(atPath: dir + "/DONE", contents: nil)
    }

    /// A standard Edit menu (never visible for a menu-bar app) so text fields get Cut/Copy/Paste/Undo.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Debug: checks that ⌘V/⌘C/⌘X/⌘A typed in a Sidekick panel reach its text field (clipboard is never touched).
    private func runEditShortcutTest(writingTo path: String) {
        final class Recorder: NSTextView {
            var seen: [String] = []
            override func paste(_ sender: Any?) { seen.append("paste") }
            override func copy(_ sender: Any?) { seen.append("copy") }
            override func cut(_ sender: Any?) { seen.append("cut") }
            override func selectAll(_ sender: Any?) { seen.append("selectAll") }
        }
        let testPanel = FloatingPanel(rootView: EmptyView())
        let field = Recorder(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        testPanel.contentView = field
        testPanel.makeFirstResponder(field)
        var results: [String] = []
        for key in ["v", "c", "x", "a"] {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                         windowNumber: testPanel.windowNumber, context: nil, characters: key,
                                         charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
            results.append("⌘\(key.uppercased()) handled=\(testPanel.performKeyEquivalent(with: event))")
        }
        results.append("field received: \(field.seen.joined(separator: ", "))")
        try? results.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: Permission status

    /// Any local process can post `local.sidekick.checkPermissions` (a distributed notification, no data sent);
    /// Sidekick then retries the ⌃⌥ event tap and writes its permission status to Application Support.
    private func observePermissionChecks() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.sidekick.checkPermissions"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.writePermissionStatus() }
        }
        writePermissionStatus()
    }

    func writePermissionStatus() {
        if settings.modifierPushToTalk && !modifierPushToTalkActive { updateModifierPushToTalk() }
        let status: [String: Any] = [
            "accessibility": Permissions.accessibility,
            "screenRecording": Permissions.screenRecording,
            "inputMonitoring": ModifierPushToTalk.hasPermission,
            "microphone": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            "speechRecognition": SFSpeechRecognizer.authorizationStatus() == .authorized,
            "onDeviceSpeech": SFSpeechRecognizer(locale: .current)?.supportsOnDeviceRecognition ?? false,
            "holdControlOptionActive": modifierPushToTalkActive,
            "hotKeyProblem": hotKeyProblem ?? "",
            "checked": ISO8601DateFormatter().string(from: Date()),
        ]
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sidekick")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("permissions.json"))
        }
    }

    // MARK: Companion

    private func setUpCompanion() {
        companion.applyVisibility()
        companion.notch = notch
        Studio.shared.app = self
        modifierPushToTalk.onPress = { [weak self] in self?.companion.pushToTalkPressed() }
        modifierPushToTalk.onRelease = { [weak self] in self?.companion.pushToTalkReleased() }
        modifierPushToTalk.onCancel = { [weak self] in self?.companion.pushToTalkCancelled() }
        // Double Option: the chat from the top centre (or the floating box if that's off).
        modifierPushToTalk.onDoubleOption = { [weak self] in
            guard let self else { return }
            self.companion.prewarm()
            NotchSettings.shared.typingBar ? self.topChat.toggle() : self.quickInput.toggle()
        }
        modifierPushToTalk.onEscape = { [weak self] in
            guard let self else { return }
            if self.tour.isRunning { self.tour.stop() }
            self.companion.escapePressed()
        }
        modifierPushToTalk.onStopAll = { [weak self] in self?.emergencyStop() }
        modifierPushToTalk.onUserInput = { [weak self] click in self?.companion.userActivity(isClick: click) }
        modifierPushToTalk.keys = settings.holdKeys
        settings.$holdKeys.dropFirst().sink { [weak self] k in self?.modifierPushToTalk.keys = k }.store(in: &bag)
        quickInput.onSubmit = { [weak self] text in self?.companion.ask(text) }
        updateModifierPushToTalk()
        settings.$modifierPushToTalk.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.updateModifierPushToTalk() } }.store(in: &bag)
    }

    func updateModifierPushToTalk() {
        if settings.modifierPushToTalk {
            modifierPushToTalkActive = modifierPushToTalk.start()
            // Permission is often granted after launch: check again every few seconds (a cheap call) until it works.
            listenRetry?.invalidate()
            if !modifierPushToTalkActive {
                listenRetry = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] t in
                    MainActor.assumeIsolated {
                        guard let self else { t.invalidate(); return }
                        if self.modifierPushToTalk.start() {
                            self.modifierPushToTalkActive = true
                            t.invalidate()
                        }
                    }
                }
            }
        } else {
            modifierPushToTalk.stop()
            modifierPushToTalkActive = false
        }
    }

    func currentTargetPID() -> pid_t? {
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front != .current { return front.processIdentifier }
        return targetApp?.processIdentifier
    }

    private func summonPressed() {
        guard summonPressedAt == nil else { return }   // ignore key repeat
        summonPressedAt = Date()
        summonHoldEngaged = false
        summonHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.summonPressedAt != nil else { return }
                self.summonHoldEngaged = true
                self.companion.pushToTalkPressed()
            }
        }
    }

    private func summonReleased() {
        summonHoldTimer?.invalidate()
        summonPressedAt = nil
        if summonHoldEngaged {
            summonHoldEngaged = false
            companion.pushToTalkReleased()
        } else {
            togglePanel()
        }
    }

    /// Self-test: runs one background task and logs its steps, providers, approvals (all denied) and result.
    private func runAgentTest(_ job: String, dir: String) async {
        hidePanel()
        guard let task = companion.tasks.start(job) else { try? "no agent".write(toFile: dir + "/agent-log.txt", atomically: true, encoding: .utf8); return }
        var log = "task: \(job)\nautopilot: \(settings.autopilot)\n"
        let start = Date()
        while Date().timeIntervalSince(start) < 150 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let req = task.pendingApproval {
                log += String(format: "%.1fs", Date().timeIntervalSince(start)) + " ASKED: \(req.summary) — \(req.reason) (denied by test)\n"
                task.answer(false)
            }
            if task.status == .done || task.status == .failed || task.status == .stopped { break }
        }
        if task.isActive { task.stop() }
        log += "steps:\n" + task.steps.map { "  - \($0)" }.joined(separator: "\n")
        log += "\nroutes: \(task.routes.joined(separator: " | ")) | last: \(task.lastRoute)\nstatus: \(task.status) after \(Int(Date().timeIntervalSince(start)))s\nresult: \(task.result)\n"
        log += "messages:\n" + task.messages.map { "  [\($0.role)] \($0.content.prefix(160).replacingOccurrences(of: "\n", with: " "))\($0.toolCalls.map { " calls: \($0.map(\.function.name))" } ?? "")" }.joined(separator: "\n")
        try? log.write(toFile: dir + "/agent-log.txt", atomically: true, encoding: .utf8)
    }

    /// Self-test: plays the welcome tour silently and saves a composite at each new caption.
    /// Leaves the user's "tour done" flag and voice setting as they were.
    private func runTourSnapshots(dir: String) async {
        hidePanel()
        let d = UserDefaults.standard
        let hadDone = d.object(forKey: WelcomeTour.doneKey)
        // Muted without touching the saved voice setting (a killed test must not leave Sidekick silent).
        companion.muted = true
        defer {
            companion.muted = false
            if let hadDone { d.set(hadDone, forKey: WelcomeTour.doneKey) } else { d.removeObject(forKey: WelcomeTour.doneKey) }
        }
        let url = URL(fileURLWithPath: dir)
        tour.start()
        var log = "", last = "", n = 0
        let start = Date()
        while tour.isRunning, Date().timeIntervalSince(start) < 150 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            let caption = companion.state.caption
            if caption != last {
                last = caption
                n += 1
                try? await Task.sleep(nanoseconds: 700_000_000)
                companion.overlay.debugComposite(to: url.appendingPathComponent(String(format: "tour-%02d.png", n)))
                log += String(format: "%.1fs ", Date().timeIntervalSince(start)) + "\(caption) | drawings=\(companion.overlay.annotations.windows.count) idle=\(companion.debugIdle)\n"
                try? log.write(to: url.appendingPathComponent("tour-log.txt"), atomically: true, encoding: .utf8)
            }
        }
        log += "finished=\(!tour.isRunning) after \(Int(Date().timeIntervalSince(start)))s\n"
        try? log.write(to: url.appendingPathComponent("tour-log.txt"), atomically: true, encoding: .utf8)
    }

    /// Runs one companion turn and saves composites of each visible state.
    /// SIDEKICK_COMPANION_SAMPLE=1 swaps in a fixed element list (only for this self-test) so pointing
    /// can be checked on a Mac where Sidekick hasn't been granted Accessibility/Screen Recording yet.
    private func runCompanionSnapshots(question: String, dir: String) async {
        hidePanel()
        var marks: [CGRect] = []
        if ProcessInfo.processInfo.environment["SIDEKICK_COMPANION_SAMPLE"] == "math", let screen = NSScreen.screens.first {
            // A derivation laid out down the screen, for walkthrough tests.
            let w = screen.frame.width, h = screen.frame.height
            let lines = ["Find the fourth derivative of f(x) = 3x^5 - 2x^2 + 1 at x = 1", "f'(x) = 15x^4 - 4x", "f''(x) = 60x^3 - 4",
                         "f'''(x) = 180x^2", "f''''(x) = 360x", "f''''(1) = 360"]
            let items = lines.enumerated().map { ("text", $0.element, CGRect(x: w * 0.3, y: h * 0.18 + CGFloat($0.offset) * 70, width: w * 0.32, height: 30)) }
            marks = items.map(\.2)
            companion.contextOverride = ScreenContext(
                appName: "Preview", windowTitle: "Calculus homework", displayBounds: CGRect(origin: .zero, size: screen.frame.size),
                cursor: CGPoint(x: w / 2, y: h / 2),
                elements: items.enumerated().map { ScreenElement(id: $0.offset + 1, role: $0.element.0, label: $0.element.1, frame: $0.element.2, source: .text) },
                notes: [])
        }
        if ProcessInfo.processInfo.environment["SIDEKICK_COMPANION_SAMPLE"] == "1", let screen = NSScreen.screens.first {
            let w = screen.frame.width, h = screen.frame.height
            let items: [(String, String, CGRect)] = [
                ("menu", "File", CGRect(x: 120, y: 4, width: 36, height: 18)),
                ("searchfield", "Search", CGRect(x: w * 0.18, y: h * 0.14, width: 180, height: 28)),
                ("button", "Wi-Fi", CGRect(x: w * 0.18, y: h * 0.22, width: 180, height: 26)),
                ("button", "Bluetooth", CGRect(x: w * 0.18, y: h * 0.26, width: 180, height: 26)),
                ("button", "Appearance", CGRect(x: w * 0.18, y: h * 0.34, width: 180, height: 26)),
                ("checkbox", "Light", CGRect(x: w * 0.52, y: h * 0.30, width: 64, height: 48)),
                ("checkbox", "Dark", CGRect(x: w * 0.60, y: h * 0.30, width: 64, height: 48)),
                ("checkbox", "Auto", CGRect(x: w * 0.68, y: h * 0.30, width: 64, height: 48)),
            ]
            marks = items.map(\.2)
            companion.contextOverride = ScreenContext(
                appName: "System Settings", windowTitle: "Appearance", displayBounds: CGRect(origin: .zero, size: screen.frame.size),
                cursor: CGPoint(x: w / 2, y: h / 2),
                elements: items.enumerated().map { ScreenElement(id: $0.offset + 1, role: $0.element.0, label: $0.element.1, frame: $0.element.2, source: .accessibility) },
                notes: [])
        }
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        let url = URL(fileURLWithPath: dir)
        companion.overlay.debugComposite(to: url.appendingPathComponent("companion-0-idle.png"), marks: marks)
        if ProcessInfo.processInfo.environment["SIDEKICK_DRAW_TEST"] == "1", let ctx = companion.contextOverride {
            // Debug: draw circles on two sample elements and snapshot the stroke as it's drawn.
            companion.overlay.draw(.circle, aroundCG: ctx.elements[3].frame)
            companion.overlay.draw(.circle, aroundCG: ctx.elements[6].frame)
            for (i, t) in [0.15, 0.25, 0.6].enumerated() {
                await pause(t)
                companion.overlay.debugComposite(to: url.appendingPathComponent("draw-\(i).png"), marks: marks)
            }
            companion.overlay.debugComposite(to: url.appendingPathComponent("drawings.png"), marks: marks)
            try? "annotation windows: \(companion.overlay.annotations.windows.count) frames: \(companion.overlay.annotations.windows.map { NSStringFromRect($0.frame) })".write(
                to: url.appendingPathComponent("draw-log.txt"), atomically: true, encoding: .utf8)
            companion.overlay.clearHighlight()
        }
        settings.voiceReplies = ProcessInfo.processInfo.environment["SIDEKICK_COMPANION_VOICE"] == "1" ? true : settings.voiceReplies
        // Self-tests never open the microphone (a copy launched from a terminal has no mic permission of its own).
        let followUp = settings.followUpListening
        settings.followUpListening = false
        defer { settings.followUpListening = followUp }
        companion.ask(question)
        var seen: [CompanionMode] = []
        var log = ""
        let start = Date()
        while Date().timeIntervalSince(start) < 90 {
            await pause(0.25)
            let mode = companion.state.mode
            if seen.last != mode {
                seen.append(mode)
                let t = String(format: "%.2f", Date().timeIntervalSince(start))
                log += "\(t)s \(mode) caption=\"\(companion.state.caption)\" drawings=\(companion.overlay.annotations.windows.count)\n"
                await pause(0.6)   // let the flight/rings settle before capturing
                companion.overlay.debugComposite(to: url.appendingPathComponent("companion-\(seen.count)-\(mode).png"), marks: marks)
            }
            if mode == .pointing, companion.overlay.annotations.windows.count > 0, !log.contains("first drawing") {
                log += String(format: "%.2f", Date().timeIntervalSince(start)) + "s first drawing visible\n"
                companion.overlay.debugComposite(to: url.appendingPathComponent("companion-drawing.png"), marks: marks)
            }
            if mode == .speaking || mode == .pointing {
                log += String(format: "%.2f", Date().timeIntervalSince(start)) + "s   spoken \(companion.state.spokenCount)/\(companion.state.caption.count) speaking=\(companion.speech.isSpeaking)\n"
            }
            if seen.count > 1, mode == .idle { break }
        }
        log += "raw reply: \(companion.lastReply)\ntimings: \(companion.lastTimings)\n"
        if ProcessInfo.processInfo.environment["SIDEKICK_GUIDE_TEST"] == "1", companion.debugClickGuideTarget() {
            // Simulated click on the circled target: the guide should move to step 2 on its own.
            log += String(format: "%.2f", Date().timeIntervalSince(start)) + "s simulated click; guide step now \(companion.guideStep ?? 0)\n"
            companion.overlay.debugComposite(to: url.appendingPathComponent("guide-after-click.png"), marks: marks)
            let clicked = Date()
            while Date().timeIntervalSince(clicked) < 60 {
                await pause(0.5)
                if companion.state.mode == .idle && Date().timeIntervalSince(clicked) > 3 { break }
            }
            log += "step 2 caption: \(companion.state.caption)\n"
            companion.overlay.debugComposite(to: url.appendingPathComponent("guide-step2.png"), marks: marks)
        }
        try? log.write(to: url.appendingPathComponent("companion-log.txt"), atomically: true, encoding: .utf8)
        companion.contextOverride = nil
    }

    // MARK: Hotkeys

    func registerHotKeys() {
        var problems: [String] = []
        if !HotKeyManager.shared.register(id: 1, settings.summonShortcut, onRelease: { [weak self] in self?.summonReleased() },
                                          handler: { [weak self] in self?.summonPressed() }) {
            problems.append("\(settings.summonShortcut.display) is already used by another app")
        }
        if !HotKeyManager.shared.register(id: 2, settings.stopShortcut, handler: { [weak self] in self?.emergencyStop() }) {
            problems.append("\(settings.stopShortcut.display) is already used by another app")
        }
        hotKeyProblem = problems.isEmpty ? nil : problems.joined(separator: "; ") + ". Choose another shortcut in Settings."
    }

    // MARK: Panel

    /// ⌥Space (a tap): the chat bar at the top of the screen.
    func togglePanel() { topChat.toggle() }

    func showPanel(focus: Bool) {
        panelHiddenForInput = false
        if !panel.isVisible {
            // Grow out of the companion pointer (or the mouse if the pointer is hidden).
            panel.pop(from: companion.overlay.isVisible ? companion.overlay.pointerPosition : NSEvent.mouseLocation)
        } else {
            panel.orderFrontRegardless()
        }
        if focus {
            panel.makeKey()
            NotificationCenter.default.post(name: .sidekickFocusInput, object: nil)
        }
    }

    func hidePanel() {
        voice.stop(deliver: false)
        guard panel.isVisible else { return }
        panel.shrink(to: companion.overlay.isVisible ? companion.overlay.pointerPosition : NSEvent.mouseLocation) {}
    }

    func emergencyStop() {
        // ⌘Esc and the hot key can both report one press.
        guard Date().timeIntervalSince(lastStop) > 0.3 else { return }
        lastStop = Date()
        tour.stop()
        voice.stop(deliver: false)
        companion.stopEverything()
        model.stop()
    }

    func applyTheme() { panel?.appearance = settings.theme.appearance }

    // MARK: Interaction host (called by tools)

    func prepareForInput() async {
        if panel.isVisible {
            panelHiddenForInput = true
            panel.orderOut(nil)
        }
        if let app = targetApp, !app.isTerminated { app.activate() }
        try? await Task.sleep(nanoseconds: 250_000_000)
    }

    func finishInput() {
        // Show progress again without stealing keyboard focus from the user's app.
        if panelHiddenForInput { panel.orderFrontRegardless() }
        panelHiddenForInput = false
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(running: false, listening: false, capturing: false)
        statusMenu.delegate = self
        statusItem.menu = statusMenu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String, _ action: Selector?, on: Bool? = nil, key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if let on { item.state = on ? .on : .off }
            item.target = self
            menu.addItem(item)
        }
        add("Ask Sidekick…  (double-tap ⌥)", "sparkle", #selector(menuAsk))
        add("New Chat", "square.and.pencil", #selector(menuNewChat))
        menu.addItem(.separator())
        add("Stop Sidekick  (\(settings.stopShortcut.display))", "stop.fill", #selector(menuStop))
        menu.addItem(.separator())
        add("Companion Next to Cursor", "cursorarrow.rays", #selector(menuToggleCompanion), on: settings.showCompanion)
        add("Voice Replies", "speaker.wave.2.fill", #selector(menuToggleVoice), on: settings.voiceReplies)
        menu.addItem(.separator())
        add("Agents and Tasks", "person.2.fill", #selector(menuHub))
        menu.addItem(.separator())
        add("Take the Welcome Tour", "map", #selector(menuTour))
        add("Open Sidekick…", "macwindow", #selector(menuSettings), key: ",")
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Sidekick", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quit)
    }

    func askFromMenu() {
        companion.prewarm()
        NotchSettings.shared.typingBar ? topChat.show() : quickInput.toggle()
    }
    @objc private func menuAsk() { askFromMenu() }
    @objc private func menuStopTalking() { companion.stopNow() }
    @objc private func menuToggleVoice() { settings.voiceReplies.toggle() }
    @objc private func menuHub() { companion.tasks.hub.showFull() }
    @objc private func menuShow() { topChat.show() }
    @objc private func menuToggleCompanion() { settings.showCompanion.toggle() }
    @objc private func menuTour() { startTour() }
    @objc private func menuStop() { emergencyStop() }
    @objc private func menuNewChat() { topChat.newChat() }
    /// Everything is set up in the Sidekick app window.
    @objc func menuSettings() { Studio.shared.open() }

    private func updateStatusIcon(running: Bool, listening: Bool, capturing: Bool) {
        let (symbol, label): (String, String) =
            capturing ? ("eye.circle.fill", "Sidekick is reading the screen")
            : listening ? ("mic.circle.fill", "Sidekick is listening")
            : running ? ("bolt.circle.fill", "Sidekick is working")
            : ("", "Sidekick")
        // At rest the icon is Sidekick's own mark; while it works it shows what it is doing.
        let image = symbol.isEmpty ? SidekickGlyph.image() : NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        image?.isTemplate = !(listening || capturing)
        if listening || capturing {
            let color: NSColor = listening ? .systemRed : .systemBlue
            statusItem.button?.image = image?.withSymbolConfiguration(.init(paletteColors: [.white, color]))
        } else {
            statusItem.button?.image = image
        }
        statusItem.button?.toolTip = label
    }
}

extension AppDelegate: ObservableObject {}

/// Bridges tool calls (off the main thread) to the app.
final class AppHost: InteractionHost, @unchecked Sendable {
    weak var delegate: AppDelegate?
    init(delegate: AppDelegate) { self.delegate = delegate }

    func prepareForInput() async { await delegate?.prepareForInput() }
    func finishInput() async { await MainActor.run { delegate?.finishInput() } }
    func setCapturing(_ active: Bool) async { await MainActor.run { delegate?.model.isCapturing = active } }
    func targetAppPID() async -> pid_t? {
        await MainActor.run {
            let front = NSWorkspace.shared.frontmostApplication
            if let front, front != .current { return front.processIdentifier }
            return delegate?.targetApp?.processIdentifier
        }
    }
    func didActivate(pid: pid_t) async {
        await MainActor.run {
            if let app = NSRunningApplication(processIdentifier: pid), app != .current { delegate?.targetApp = app }
        }
    }
}
