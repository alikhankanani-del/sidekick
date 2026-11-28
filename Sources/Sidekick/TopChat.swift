import AppKit
import SwiftUI

/// The Sidekick chat: double-tap Option (or tap ⌥Space) and a bar drops from the top centre of the screen, notch
/// style. Ask anything; the answer streams in here as text and is never spoken or shown at the pointer. Small icons
/// open recent chats, start a new one and open the Sidekick app.
@MainActor
final class TopChat {
    let model = TopChatModel()
    private let panel = NotchPanel()
    private let companion: CompanionState
    private var poll: Timer?
    private var doneAt: Date?
    private var wasBusy = false
    private var hideWork: DispatchWorkItem?
    var onAsk: ((String) -> Void)?
    /// Starts a fresh conversation in the brain (set by the app delegate).
    var onNewChat: (() -> Void)?

    static let width: CGFloat = 640

    init(companion: CompanionState) {
        self.companion = companion
        panel.contentView = NSHostingView(rootView: TopChatView(model: model, companion: companion, chats: ChatStore.shared,
                                                               submit: { [weak self] in self?.submit() },
                                                               newChat: { [weak self] in self?.newChat() },
                                                               open: { [weak self] c in self?.open(c) }))
        panel.onEscape = { [weak self] in self?.close() }
        model.onHeight = { [weak self] h in self?.fit(h, now: false) }
        // A monitor was plugged in or out, or a resolution changed: keep the open bar on the top edge of a real screen.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, let screen = self.screen else { return }
                self.model.barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
                self.fit(self.model.height, now: true)
            }
        }
    }

    private var shrinkWork: DispatchWorkItem?

    /// Keeps the window just tall enough for the dropdown (plus room for its shadow), top edge fixed. Grows at
    /// once so nothing is clipped; shrinks after the dropdown's own animation has finished.
    /// The display the bar opened on: the one with the pointer, so with an external monitor it drops from the top
    /// of the screen being used, not always the built-in one. Looked up again by ID, so a changed layout is used.
    private var screenID: CGDirectDisplayID?
    private var screen: NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == screenID }
            ?? ScreenSpace.mouseScreen ?? NSScreen.screens.first
    }

    private func fit(_ contentHeight: CGFloat, now: Bool) {
        guard let screen else { return }
        let h = ceil(contentHeight + 40)
        let frame = NSRect(x: screen.frame.midX - (Self.width + 40) / 2, y: screen.frame.maxY - h, width: Self.width + 40, height: h)
        shrinkWork?.cancel()
        if now || h >= panel.frame.height {
            panel.setFrame(frame, display: true)
        } else {
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.panel.setFrame(frame, display: true) } }
            shrinkWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    var isOpen: Bool { model.open }

    func toggle() { isOpen ? close() : show() }

    func show() {
        screenID = ScreenSpace.mouseScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let screen else { return }
        hideWork?.cancel()
        model.barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        model.page = .chat
        doneAt = nil
        // The last chat stays only if it was less than two minutes ago; otherwise the bar opens clean.
        if let c = ChatStore.shared.currentChat, Date().timeIntervalSince(c.date) > 120 {
            commit()
            ChatStore.shared.current = nil
            onNewChat?()
        }
        fit(model.height, now: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        withAnimation(NotchSettings.shared.motion.spring) { model.open = true }
        model.focus += 1
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    func close() {
        poll?.invalidate()
        poll = nil
        commit()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { model.open = false }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.panel.orderOut(nil) } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// A new, empty conversation.
    func newChat() {
        commit()
        ChatStore.shared.current = nil
        onNewChat?()
        withAnimation(NotchSettings.shared.motion.spring) { model.page = .chat }
        model.focus += 1
        if !isOpen { show() }
    }

    /// Back into an earlier conversation (the brain starts fresh; the transcript is there to read).
    private func open(_ chat: ChatStore.Chat) {
        commit()
        ChatStore.shared.current = chat.id
        onNewChat?()
        withAnimation(NotchSettings.shared.motion.spring) { model.page = .chat }
        model.focus += 1
    }

    private func submit() {
        let t = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        commit()
        model.text = ""
        withAnimation(NotchSettings.shared.motion.spring) {
            ChatStore.shared.ask(t)
            model.page = .chat
        }
        doneAt = nil
        wasBusy = true
        onAsk?(t)
    }

    /// Saves the finished answer into the conversation.
    private func commit() {
        guard ChatStore.shared.pendingAnswer else { return }
        let reply = companion.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        ChatStore.shared.answer(reply.isEmpty || reply == "Thinking…" ? "(stopped)" : reply)
    }

    /// Records the answer once it's done; the bar stays while you read and closes a while after.
    private func tick() {
        let busy = companion.isBusy
        if wasBusy, !busy {
            wasBusy = false
            commit()
        }
        guard !ChatStore.shared.currentTurns.isEmpty else { return }
        if busy { doneAt = nil } else if doneAt == nil { doneAt = Date() }
        let over = panel.frame.contains(NSEvent.mouseLocation)
        if let d = doneAt, !over, model.text.isEmpty, model.page == .chat, Date().timeIntervalSince(d) > 30 { close() }
    }
}

@MainActor
final class TopChatModel: ObservableObject {
    enum Page { case chat, recents }
    @Published var open = false
    @Published var text = ""
    @Published var page = Page.chat
    @Published var barHeight: CGFloat = 30
    /// How tall the answers are, measured as they type out.
    @Published var transcriptHeight: CGFloat = 0
    /// The dropdown's whole height; the window follows it.
    var height: CGFloat = 94 { didSet { if height != oldValue { onHeight?(height) } } }
    var onHeight: ((CGFloat) -> Void)?
    /// Bumped to put the cursor back in the field.
    @Published var focus = 0
}

// MARK: - Conversations

/// The chats asked from the top bar, newest first, kept in Application Support.
@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    struct Turn: Codable, Hashable { var q: String; var a: String? }
    struct Chat: Codable, Identifiable, Hashable {
        var id = UUID()
        var date = Date()
        var turns: [Turn] = []
        var title: String { turns.first?.q ?? "New chat" }
    }

    @Published private(set) var chats: [Chat] = []
    @Published var current: UUID?
    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sidekick")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("top-chats.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Chat].self, from: data) { chats = saved }
    }

    var currentTurns: [Turn] { chats.first { $0.id == current }?.turns ?? [] }
    var currentChat: Chat? { chats.first { $0.id == current } }
    var pendingAnswer: Bool { currentTurns.last.map { $0.a == nil } ?? false }

    func ask(_ q: String) {
        if current == nil || !chats.contains(where: { $0.id == current }) {
            let c = Chat()
            chats.insert(c, at: 0)
            current = c.id
        }
        guard let i = chats.firstIndex(where: { $0.id == current }) else { return }
        chats[i].turns.append(Turn(q: q, a: nil))
        chats[i].date = Date()
        let c = chats.remove(at: i)
        chats.insert(c, at: 0)
    }

    func answer(_ a: String) {
        guard let i = chats.firstIndex(where: { $0.id == current }), let last = chats[i].turns.indices.last else { return }
        chats[i].turns[last].a = a
        chats[i].date = Date()
        save()
    }

    func delete(_ c: Chat) {
        chats.removeAll { $0.id == c.id }
        if current == c.id { current = nil }
        save()
    }

    private func save() {
        chats = Array(chats.prefix(40))
        if let data = try? JSONEncoder().encode(chats) { try? data.write(to: file, options: .atomic) }
    }
}

// MARK: - The bar

struct TopChatView: View {
    @ObservedObject var model: TopChatModel
    @ObservedObject var companion: CompanionState
    @ObservedObject var chats: ChatStore
    @ObservedObject private var history = ChatHistory.shared
    @StateObject private var voiceTab = Local(true)
    let submit: () -> Void
    let newChat: () -> Void
    let open: (ChatStore.Chat) -> Void
    @FocusState private var focused: Bool

    private var accent: Color { NotchSettings.shared.accent.color }

    var body: some View {
        let shape = NotchShape(top: 10, bottom: 26)
        let expanded = model.page == .recents || hasTranscript
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape.fill(Color.black)
                if model.open {
                    VStack(alignment: .leading, spacing: 12) {
                        bar
                        if model.page == .recents { recents.transition(.island) }
                        else if hasTranscript { transcript.transition(.island) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, model.barHeight + 8)
                    .padding(.bottom, 18)
                    .transition(.island)
                }
            }
            .frame(width: model.open ? TopChat.width : 150)
            .frame(height: model.open ? openHeight : 0)
            .animation(.easeOut(duration: 0.2), value: model.transcriptHeight)
            .clipShape(shape)
            .shadow(color: .black.opacity(model.open ? 0.5 : 0), radius: 20, y: 10)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .animation(NotchSettings.shared.motion.spring, value: expanded)
        .animation(NotchSettings.shared.motion.spring, value: model.page)
        .onAppear { model.height = openHeight }
        .onChange(of: openHeight) { h in model.height = h }
        .onChange(of: model.focus) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { focused = true } }
        .onChange(of: companion.mode) { m in Orb.notch.set(orbState(m)) }
    }

    /// The most the answers take before they scroll.
    private static let maxTranscript: CGFloat = 400

    /// Just the bar, the bar and the answers at their own height, or the bar and recent chats.
    private var openHeight: CGFloat {
        if model.page == .recents { return model.barHeight + 470 }
        if !hasTranscript { return model.barHeight + 64 }
        return model.barHeight + 64 + 12 + min(max(model.transcriptHeight, 24), Self.maxTranscript)
    }

    /// The current chat, or, before you've asked anything, your last few exchanges (voice ones too).
    private var hasTranscript: Bool { !chats.currentTurns.isEmpty }

    private var bar: some View {
        HStack(spacing: 8) {
            TextField(chats.currentTurns.isEmpty ? "Ask Sidekick anything…" : "Ask a follow-up…", text: $model.text)
                .textFieldStyle(.plain)
                .font(AppFont.ui(14.5))
                .focused($focused)
                .onSubmit { submit() }
            icon("clock.arrow.circlepath", "History", on: model.page == .recents) {
                model.page = model.page == .recents ? .chat : .recents
            }
            icon("square.and.pencil", "New chat") { newChat() }
            icon("gearshape.fill", "Open the Sidekick app") { Studio.shared.open() }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(focused ? accent.opacity(0.5) : .white.opacity(0.06), lineWidth: 1))
    }

    private func icon(_ symbol: String, _ help: String, on: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button { withAnimation(NotchSettings.shared.motion.spring) { run() } } label: {
            Image(systemName: symbol).font(AppFont.ui(12, .semibold))
                .foregroundColor(on ? .white : .white.opacity(0.6))
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? accent.opacity(0.8) : .white.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let turns = chats.currentTurns
                    ForEach(Array(turns.enumerated()), id: \.offset) { i, turn in
                        let live = i == turns.count - 1 && turn.a == nil
                        question(turn.q)
                        if live {
                            liveAnswer
                        } else if let a = turn.a {
                            answerBlock(a, header: nil)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.vertical, 4)
                .background(GeometryReader { g in Color.clear.preference(key: TranscriptHeightKey.self, value: g.size.height) })
            }
            .frame(height: min(max(model.transcriptHeight, 24), Self.maxTranscript))
            .onPreferenceChange(TranscriptHeightKey.self) { h in
                MainActor.assumeIsolated { if abs(model.transcriptHeight - h) > 0.5 { model.transcriptHeight = h } }
            }
            .scrollIndicators(.never)
            .onChange(of: companion.reply) { _ in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: chats.currentTurns.count) { _ in withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) } }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04), .init(color: .black, location: 0.96), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }

    private func question(_ q: String) -> some View {
        HStack {
            Spacer(minLength: 80)
            Text(q).font(AppFont.ui(13.5)).foregroundColor(.white.opacity(0.92))
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(accent.opacity(0.28)))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(accent.opacity(0.35), lineWidth: 1))
                .textSelection(.enabled)
        }
    }

    private var liveAnswer: some View {
        // Nothing but a caret until the first words arrive: no orb, no "Thinking".
        let reply = companion.mode == .thinking || companion.reply == "Thinking…" ? "" : companion.reply
        return Group {
            if reply.isEmpty { TypingCaret(accent: accent) } else { StreamingText(target: reply, done: !companion.isBusy, accent: accent) }
        }
    }

    private func answerBlock(_ a: String, header: String?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(StreamingText.styled(a)).font(AppFont.ui(14)).foregroundColor(.white.opacity(0.9)).lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func orbState(_ m: CompanionMode) -> String {
        switch m {
        case .thinking: return "solving"
        case .speaking, .pointing: return "composing"
        default: return "breathing"
        }
    }

    // MARK: Recents

    private var recents: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                tab("Voice", "mic.fill", voiceTab.value) { voiceTab.value = true }
                tab("Chat", "keyboard", !voiceTab.value) { voiceTab.value = false }
                Spacer()
                Button("Open in Sidekick") { Studio.shared.open(.history) }
                    .buttonStyle(.plain).font(AppFont.ui(11, .semibold)).foregroundColor(.white.opacity(0.45))
            }
            if voiceTab.value { voiceHistory } else { chatHistory }
        }
    }

    private func tab(_ title: String, _ symbol: String, _ on: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol).font(AppFont.ui(12, .semibold))
                .foregroundColor(on ? .white : .white.opacity(0.55))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(Capsule().fill(on ? accent.opacity(0.8) : .white.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }

    /// What you asked the companion out loud, and what it said, newest first.
    private var voiceHistory: some View {
        let said = history.entries.filter { $0.source.isVoice }.reversed()
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if said.isEmpty {
                    Text("Nothing yet. Hold the talk key and ask something, and it'll be here.").font(AppFont.ui(13)).foregroundColor(.white.opacity(0.5))
                }
                ForEach(Array(said.prefix(60))) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(e.q).font(AppFont.ui(13, .semibold)).lineLimit(2)
                            Spacer(minLength: 8)
                            Text(e.date.formatted(.relative(presentation: .named))).font(AppFont.ui(10.5)).foregroundColor(.white.opacity(0.35))
                        }
                        Text(e.a).font(AppFont.ui(12.5)).foregroundColor(.white.opacity(0.7)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.04)))
                    .contextMenu {
                        Button("Copy answer") { ChatHistory.copy(e.a) }
                        Button("Copy question and answer") { ChatHistory.copy("Q: \(e.q)\nA: \(e.a)") }
                        Button("Delete", role: .destructive) { history.delete(e) }
                    }
                }
            }
        }
        .scrollIndicators(.never)
    }

    private var chatHistory: some View {
        VStack(alignment: .leading, spacing: 8) {
            if chats.chats.isEmpty {
                Text("Nothing yet. Ask something and it'll be here.").font(AppFont.ui(13)).foregroundColor(.white.opacity(0.5))
                    .padding(.top, 8)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(chats.chats) { c in
                        Button { open(c) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "bubble.left.fill").font(AppFont.ui(11)).foregroundColor(accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).font(AppFont.ui(13, .medium)).lineLimit(1)
                                    Text("\(c.turns.count) message\(c.turns.count == 1 ? "" : "s") · \(c.date.formatted(.relative(presentation: .named)))")
                                        .font(AppFont.ui(11)).foregroundColor(.white.opacity(0.45))
                                }
                                Spacer()
                                if c.id == chats.current { Circle().fill(accent).frame(width: 6, height: 6) }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(c.id == chats.current ? 0.1 : 0.04)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Delete", role: .destructive) { chats.delete(c) } }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

// MARK: - Streaming answer

/// The answer typed out as it arrives: plain text revealed a few characters at a time, with a thin blinking caret
/// at the end until it's finished.
struct StreamingText: View {
    let target: String
    let done: Bool
    let accent: Color
    var size: CGFloat = 14
    /// Long text shows only the stretch being typed (for the small bubble by the pointer).
    var windowed = false
    @StateObject private var stream = Streamer()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: stream.caughtUp(target) && done)) { ctx in
            let n = min(stream.advance(to: target, at: ctx.date), target.count)
            let typed = String(target.prefix(n))
            let part = windowed ? CaptionBubble.window(typed, spoken: n) : (typed, n, false)
            let typing = !(stream.caughtUp(target) && done)
            let blink = Int(ctx.date.timeIntervalSinceReferenceDate * 2.4) % 2 == 0
            (Text(part.2 ? "… " : "") + Text(Self.styled(part.0))
             + Text(typing ? "\u{258F}" : "").foregroundColor(accent.opacity(blink ? 0.85 : 0.15)))
                .font(AppFont.ui(size))
                .foregroundColor(.white.opacity(0.92))
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// **bold** and `code` from the reply, as plain styled text.
    static func styled(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

/// One line that types itself out whenever it changes (an agent's current step). No caret, no spinner.
struct TypedLine: View {
    let text: String
    var font: Font = .system(size: 11.5)
    var lines = 1
    @StateObject private var stream = Streamer()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: stream.caughtUp(text))) { ctx in
            let n = min(stream.advance(to: text, at: ctx.date), text.count)
            Text(String(text.prefix(n))).font(font).lineLimit(lines).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A blinking caret on its own, for the moment before the first words arrive.
struct TypingCaret: View {
    let accent: Color
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1 / 2.4)) { ctx in
            Text("\u{258F}").font(AppFont.ui(14)).foregroundColor(accent.opacity(Int(ctx.date.timeIntervalSinceReferenceDate * 2.4) % 2 == 0 ? 0.85 : 0.15))
        }
    }
}

@MainActor
final class Streamer: ObservableObject {
    private var shown = 0.0
    private var last: Date?
    private var lastTarget = ""

    func caughtUp(_ target: String) -> Bool { Int(shown) >= target.count }

    func advance(to target: String, at now: Date) -> Int {
        // A different answer (not a longer version of this one) starts over.
        if !target.hasPrefix(String(lastTarget.prefix(Int(shown)))) { shown = 0 }
        lastTarget = target
        let dt = min(now.timeIntervalSince(last ?? now), 0.1)
        last = now
        let behind = Double(target.count) - shown
        if behind > 0 {
            // About 75 characters a second, a little quicker for long replies or when far behind; never over 120.
            let base = target.count > 600 ? 95.0 : 75.0
            shown = min(Double(target.count), shown + dt * min(base + behind * 0.2, 120))
        }
        return Int(shown)
    }
}

private struct TranscriptHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
