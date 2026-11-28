import SidekickCore
import SwiftUI

struct ChatView: View {
    @EnvironmentObject var model: AssistantModel
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var voice: VoiceInput
    @StateObject private var draft = Local("")
    @FocusState private var focused: Bool

    private static let suggestions = [
        "What's on my screen right now?",
        "Open Safari and go to apple.com",
        "Which apps are open?",
        "Summarize the page in my browser",
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.conversation.items.isEmpty && !model.isRunning { emptyState }
                        ForEach(model.conversation.items) { ChatItemView(item: $0) }
                        if !model.streamingText.isEmpty { AssistantBubble(text: model.streamingText) }
                        if let req = model.pendingApproval { ApprovalCard(request: req) }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(14)
                }
                .onChange(of: model.conversation.items.count) { scrollDown(proxy) }
                .onChange(of: model.streamingText) { scrollDown(proxy) }
                .onChange(of: model.pendingApproval) { scrollDown(proxy) }
                .onAppear { proxy.scrollTo("bottom") }
            }
            if model.isRunning { progressBar }
            inputBar
        }
        .onReceive(NotificationCenter.default.publisher(for: .sidekickFocusInput)) { note in
            if let text = note.object as? String { draft.value = text }
            focused = true
        }
        .onChange(of: voice.transcript) { if voice.isListening { draft.value = voice.transcript } }
    }

    private func scrollDown(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How can I help?").font(.title3.weight(.semibold))
            Text("Ask a question, or tell me to do something on your Mac. I'll ask before clicking, typing or changing files.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(Self.suggestions, id: \.self) { s in
                Button { model.send(s) } label: {
                    HStack {
                        Text(s).font(.callout)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
    }

    private var progressBar: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if model.step > 0 {
                Text("Step \(model.step)/\(settings.maxSteps)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            Button(role: .destructive) { model.stop() } label: {
                Label("Stop", systemImage: "stop.fill").font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop (⌘. here, \(settings.stopShortcut.display) from anywhere)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.3))
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(voice.isListening ? "Listening…" : "Ask or tell Sidekick what to do…", text: $draft.value, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...6)
                .focused($focused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    submit()
                    return .handled
                }
                .padding(.vertical, 6)
            Button { voice.toggle() } label: {
                Image(systemName: voice.isListening ? "stop.circle.fill" : "mic")
                    .font(.system(size: 15))
                    .foregroundStyle(voice.isListening ? .red : .secondary)
                    .frame(width: 26, height: 28)
            }
            .buttonStyle(.plain)
            .help(voice.isListening ? "Stop listening" : "Speak (on-device dictation)")
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.4))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Send (↩)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
        .padding(10)
        .overlay(alignment: .top) {
            if let err = voice.error {
                Text(err).font(.caption).foregroundStyle(.red).padding(.horizontal, 14).offset(y: -12)
                    .onTapGesture { voice.error = nil }
            }
        }
    }

    private var canSend: Bool { !model.isRunning && !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func submit() {
        guard canSend else { return }
        if voice.isListening { voice.stop(deliver: false) }
        model.send(draft.value)
        draft.value = ""
    }
}

struct ChatItemView: View {
    let item: ChatItem

    var body: some View {
        switch item.kind {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(item.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
            }
        case .assistant:
            AssistantBubble(text: item.text)
        case .tool:
            ToolStepView(item: item)
        case .denied:
            Label("Not allowed: \(item.text)", systemImage: "hand.raised.fill")
                .font(.caption).foregroundStyle(.orange)
        case .error:
            Label(item.text, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.red).textSelection(.enabled)
        case .info:
            Text(item.text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AssistantBubble: View {
    let text: String
    var body: some View {
        Text(Self.markdown(text))
            .textSelection(.enabled)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct ToolStepView: View {
    let item: ChatItem
    @StateObject private var expanded = Local(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { if item.detail != nil { expanded.value.toggle() } } label: {
                HStack(spacing: 6) {
                    icon.frame(width: 14)
                    Text(item.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    if item.detail != nil {
                        Image(systemName: expanded.value ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded.value, let detail = item.detail {
                ScrollView {
                    Text(detail)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.leading, 4)
    }

    @ViewBuilder private var icon: some View {
        if item.detail == nil {
            ProgressView().controlSize(.mini)
        } else if item.isError {
            Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.red)
        } else {
            Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        }
    }
}

struct ApprovalCard: View {
    @EnvironmentObject var model: AssistantModel
    let request: ApprovalRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Allow this action?", systemImage: request.risk == .high ? "exclamationmark.shield.fill" : "shield.lefthalf.filled")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text(request.summary)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            Text(request.reason).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Deny") { model.respondToApproval(false) }
                    .keyboardShortcut(.cancelAction)
                Button("Allow") { model.respondToApproval(true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.5)))
    }
}
