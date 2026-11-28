import AppKit
import SwiftUI

/// Every question asked of the companion, by voice, in the prompt box or in the typing bar at the top, with its
/// answer. Kept in Application Support so it survives restarts; the newest 1,000 are kept.
@MainActor
final class ChatHistory: ObservableObject {
    static let shared = ChatHistory()

    enum Source: String, Codable {
        case voice, typed, chatBar
        var title: String { self == .voice ? "Voice" : self == .typed ? "Prompt box" : "Typing bar" }
        /// Voice is the companion you talk to; the rest is typed chat.
        var isVoice: Bool { self == .voice }
        var symbol: String { self == .voice ? "mic.fill" : self == .typed ? "keyboard" : "text.bubble.fill" }
    }

    struct Entry: Codable, Identifiable, Hashable {
        var id = UUID()
        var date: Date
        var q: String
        var a: String
        var source: Source
    }

    @Published private(set) var entries: [Entry] = []
    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sidekick")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        } else {
            // First run: bring in what the typing bar already kept, so history doesn't start empty.
            entries = ChatStore.shared.chats.flatMap { c in
                c.turns.compactMap { t in t.a.map { Entry(date: c.date, q: t.q, a: $0, source: .chatBar) } }
            }
            .sorted { $0.date < $1.date }
            save()
        }
        importTurnLog()
    }

    /// Once: the companion's earlier turns from its turn log (turns.jsonl), so voice history goes back further.
    private func importTurnLog() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "history.importedTurns") else { return }
        d.set(true, forKey: "history.importedTurns")
        let url = file.deletingLastPathComponent().appendingPathComponent("turns.jsonl")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let iso = ISO8601DateFormatter()
        var found: [Entry] = []
        for line in text.split(separator: "\n") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let q = (o["transcript"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty,
                  let a = (o["reply"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty,
                  let date = (o["time"] as? String).flatMap(iso.date(from:)) else { continue }
            let source: Source = o["typed"] as? Bool == true ? .typed : .voice
            // Not twice: skip what's already here from the same minute.
            if entries.contains(where: { $0.q == q && abs($0.date.timeIntervalSince(date)) < 120 }) { continue }
            found.append(Entry(date: date, q: q, a: Self.spoken(a), source: source))
        }
        guard !found.isEmpty else { return }
        entries = (entries + found).sorted { $0.date < $1.date }
        if entries.count > 1000 { entries.removeFirst(entries.count - 1000) }
        save()
    }

    /// A logged reply without its pointer tags ("[POINT:…]"), as it was said.
    private static func spoken(_ s: String) -> String {
        s.replacingOccurrences(of: #"\[[A-Z]+(:[^\]]*)?\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Records an answer. A second pass at the same question (after a web search or a look at the screen) replaces
    /// the first one's holding line ("let me check").
    func add(q: String, a: String, source: Source) {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines), a = a.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !a.isEmpty, a != "Thinking…" else { return }
        if let last = entries.last, last.q == q, Date().timeIntervalSince(last.date) < 120 {
            entries[entries.count - 1].a = a
        } else {
            entries.append(Entry(date: Date(), q: q, a: a, source: source))
        }
        if entries.count > 1000 { entries.removeFirst(entries.count - 1000) }
        save()
    }

    func delete(_ e: Entry) { entries.removeAll { $0.id == e.id }; save() }
    func clear() { entries = []; save() }

    func recent(_ n: Int) -> [Entry] { Array(entries.suffix(n)) }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: file, options: .atomic) }
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

/// The History tab in the Sidekick app: every question and answer, newest first, searchable, with copy buttons.
struct StudioHistoryPage: View {
    @ObservedObject private var history = ChatHistory.shared
    @StateObject private var query = Local("")
    @StateObject private var copied = Local<UUID?>(nil)
    @StateObject private var confirmClear = Local(false)
    @StateObject private var voice = Local(true)

    private var shown: [ChatHistory.Entry] {
        let q = query.value.trimmingCharacters(in: .whitespaces).lowercased()
        let all = history.entries.reversed().filter { $0.source.isVoice == voice.value }
        return q.isEmpty ? Array(all) : all.filter { $0.q.lowercased().contains(q) || $0.a.lowercased().contains(q) }
    }

    var body: some View {
        StudioPage(tab: .history) {
            if !history.entries.isEmpty {
                StudioButton(title: "Clear all", symbol: "trash") { confirmClear.value = true }
            }
        } content: {
            StudioChips(options: [true, false], selection: $voice.value, label: { $0 ? "Voice" : "Chat" },
                        symbol: { $0 ? "mic.fill" : "keyboard" })
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.white.opacity(0.45))
                TextField("Search questions and answers", text: $query.value).textFieldStyle(.plain).font(AppFont.ui(14))
                if !query.value.isEmpty {
                    Button { query.value = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.4)) }.buttonStyle(.plain)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(StudioStyle.panel))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(StudioStyle.stroke, lineWidth: 1))
            if shown.isEmpty {
                Text(history.entries.isEmpty || query.value.isEmpty ? (voice.value ? "Nothing yet. Hold the talk key and ask Sidekick something, and it'll be here." : "Nothing yet. Type a question in the typing bar or prompt box, and it'll be here.")
                                             : "Nothing matches “\(query.value)”.")
                    .font(AppFont.ui(13)).foregroundColor(.white.opacity(0.45)).padding(.top, 8)
            }
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(shown.prefix(300)) { e in row(e) }
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmClear.value) {
            Button("Clear all", role: .destructive) { history.clear() }
        } message: { Text("This removes every saved question and answer from this Mac.") }
    }

    private func row(_ e: ChatHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: e.source.symbol).font(AppFont.ui(10.5, .bold)).foregroundColor(StudioStyle.accent)
                Text(e.source.title + " · " + e.date.formatted(date: .abbreviated, time: .shortened))
                    .font(AppFont.mono(10.5)).foregroundColor(.white.opacity(0.45))
                Spacer()
                copyButton(copied.value == e.id ? "Copied" : "Copy answer", e) { ChatHistory.copy(e.a) }
                copyButton("Copy both", e) { ChatHistory.copy("Q: \(e.q)\nA: \(e.a)") }
                Button { history.delete(e) } label: { Image(systemName: "trash").font(AppFont.ui(11)).foregroundColor(.white.opacity(0.35)) }
                    .buttonStyle(.plain).help("Delete")
            }
            Text(e.q).font(AppFont.ui(13.5, .semibold)).textSelection(.enabled)
            Text(StreamingText.styled(e.a)).font(AppFont.ui(13)).foregroundColor(.white.opacity(0.78)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(StudioStyle.panel))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(StudioStyle.stroke, lineWidth: 1))
    }

    private func copyButton(_ title: String, _ e: ChatHistory.Entry, _ run: @escaping () -> Void) -> some View {
        Button {
            run()
            copied.value = e.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copied.value == e.id { copied.value = nil } }
        } label: {
            Text(title).font(AppFont.ui(11, .semibold)).foregroundColor(.white.opacity(0.7))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }
}
