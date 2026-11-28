import AppKit
import SidekickCore
import SwiftUI

/// The user's Obsidian vault, laid out so Claude spends as few tokens as possible finding things: a CLAUDE.md map at
/// the root, one folder per kind of note, Sidekick's memory as a plain bullet list, and agent runs logged as notes.
/// Claude reads it with plain file tools (Glob/Grep/Read), which is cheaper than any plugin or MCP server.
@MainActor
final class ObsidianVault: ObservableObject {
    static let shared = ObsidianVault()
    private let d = UserDefaults.standard

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "vault.enabled"); if enabled { ensure() } } }
    @Published var path: String { didSet { d.set(path, forKey: "vault.path"); if enabled { ensure() } } }
    /// Agents may add notes to the vault without asking (overwriting an existing note still asks).
    @Published var agentsWrite: Bool { didSet { d.set(agentsWrite, forKey: "vault.agentsWrite") } }
    /// Each finished agent run is saved as a note in Sidekick/Agent Runs.
    @Published var logRuns: Bool { didSet { d.set(logRuns, forKey: "vault.logRuns") } }
    @Published private(set) var recent: [URL] = []

    private init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "vault.enabled") as? Bool ?? true
        path = d.string(forKey: "vault.path") ?? (NSHomeDirectory() + "/Documents/Vault")
        agentsWrite = d.object(forKey: "vault.agentsWrite") as? Bool ?? true
        logRuns = d.object(forKey: "vault.logRuns") as? Bool ?? true
        if enabled { ensure() }
    }

    var root: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }
    private func url(_ rel: String) -> URL { root.appendingPathComponent(rel) }
    static var appInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian") != nil }

    // MARK: Layout

    /// Creates the vault's folders and starter files once; never overwrites anything already there.
    func ensure() {
        let fm = FileManager.default
        for dir in ["Inbox", "Daily", "Projects", "Areas", "Resources", "Archive", "Templates", "Attachments",
                    "Sidekick/Agent Runs", "Sidekick/Notes", ".obsidian"] {
            try? fm.createDirectory(at: url(dir), withIntermediateDirectories: true)
        }
        let files: [String: String] = [
            "CLAUDE.md": Self.claudeGuide, "Home.md": Self.home, "Sidekick/Memory.md": Self.memoryHeader,
            "Templates/Daily.md": "# {{date:dddd D MMMM YYYY}}\n\n## Notes\n\n## Tasks\n- [ ] \n",
            "Templates/Project.md": "---\nstatus: active\ntags: [project]\n---\n# {{title}}\n\n**Goal:** \n\n## Next steps\n- [ ] \n\n## Log\n",
            ".obsidian/app.json": #"{"newFileLocation":"folder","newFileFolderPath":"Inbox","attachmentFolderPath":"Attachments","alwaysUpdateLinks":true}"#,
            ".obsidian/daily-notes.json": #"{"folder":"Daily","format":"YYYY-MM-DD","template":"Templates/Daily"}"#,
            ".obsidian/templates.json": #"{"folder":"Templates"}"#,
            ".obsidian/core-plugins.json": #"["file-explorer","global-search","switcher","graph","backlink","outgoing-link","tag-pane","page-preview","daily-notes","templates","note-composer","command-palette","outline","word-count","file-recovery"]"#,
        ]
        for (rel, text) in files where !fm.fileExists(atPath: url(rel).path) {
            try? text.write(to: url(rel), atomically: true, encoding: .utf8)
        }
        syncMemory()
        refreshRecent()
        if !fm.fileExists(atPath: url(".git").path) {
            try? ".obsidian/workspace*.json\n.trash/\n.DS_Store\n".write(to: url(".gitignore"), atomically: true, encoding: .utf8)
            git(["init", "-q"])
            commit("Vault created")
        }
    }

    // MARK: History

    /// Commits everything in the vault to its own local git history (never pushed), so any change can be undone.
    func commit(_ message: String) {
        guard enabled, FileManager.default.fileExists(atPath: url(".git").path) || message == "Vault created" else { return }
        git(["add", "-A"])
        git(["-c", "user.name=Sidekick", "-c", "user.email=sidekick@localhost", "commit", "-q", "--allow-empty-message", "-m", message])
    }

    private func git(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", root.path] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    // MARK: Writing

    /// Adds a timestamped line to today's daily note ("note buy milk").
    func capture(_ text: String) {
        guard enabled else { return }
        ensure()
        let day = Date().formatted(.iso8601.year().month().day())
        let file = url("Daily/\(day).md")
        if !FileManager.default.fileExists(atPath: file.path) {
            try? "# \(Date().formatted(date: .complete, time: .omitted))\n\n## Notes\n".write(to: file, atomically: true, encoding: .utf8)
        }
        append("- \(Date().formatted(date: .omitted, time: .shortened)) \(text)\n", to: file)
        refreshRecent()
    }

    /// Saves a finished agent run as a note, so later runs (and the user) can find what was done.
    func logRun(_ task: AgentTask) {
        guard enabled, logRuns else { return }
        let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)", timeZone: .current, calendar: .current))
        let name = task.title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")).joined().prefix(60)
        let steps = task.steps.suffix(30).map { "- \($0)" }.joined(separator: "\n")
        let note = """
        ---
        type: agent-run
        status: \(task.status == .done ? "done" : "stopped")
        date: \(Date().formatted(.iso8601))
        tags: [sidekick, agent]
        ---
        # \(task.title)

        ## Result
        \(task.result)

        ## Steps
        \(steps)

        """
        try? note.write(to: url("Sidekick/Agent Runs/\(stamp) \(name).md"), atomically: true, encoding: .utf8)
        refreshRecent()
    }

    private func append(_ line: String, to file: URL) {
        guard let h = try? FileHandle(forWritingTo: file) else { try? line.write(to: file, atomically: true, encoding: .utf8); return }
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    }

    // MARK: Memory

    /// Keeps Sidekick's memory and Sidekick/Memory.md in step both ways: facts Sidekick learns appear as bullets,
    /// bullets the user adds or deletes in Obsidian are picked up.
    func syncMemory() {
        guard enabled else { return }
        let store = MemoryStore()
        let file = url("Sidekick/Memory.md")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? Self.memoryHeader
        let bullets = text.split(separator: "\n").compactMap { l -> String? in
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("- ") ? String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces) : nil
        }.filter { !$0.isEmpty }
        let synced = Set(d.stringArray(forKey: "vault.memorySynced") ?? [])
        var facts = store.all()
        // Deleted in Obsidian since the last sync → forget; new in Obsidian → learn.
        facts.removeAll { synced.contains($0.text) && !bullets.contains($0.text) }
        store.save(facts)
        for b in bullets where !facts.contains(where: { $0.text == b }) { store.remember(b) }
        let lines = store.all().map(\.text)
        if lines != bullets {
            let body = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            try? (body + "\n\n" + lines.map { "- \($0)" }.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        d.set(lines, forKey: "vault.memorySynced")
    }

    // MARK: Reading

    func refreshRecent() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var notes: [(URL, Date)] = []
        for case let u as URL in e where u.pathExtension == "md" && u.lastPathComponent != "CLAUDE.md" {
            notes.append((u, (try? u.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast))
        }
        recent = notes.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
    }

    /// Notes whose name or text contains the query (newest first, at most 8).
    func search(_ q: String) -> [URL] {
        let q = q.lowercased()
        guard q.count >= 2, let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var hits: [URL] = []
        for case let u as URL in e where u.pathExtension == "md" {
            if u.lastPathComponent.lowercased().contains(q) || ((try? String(contentsOf: u, encoding: .utf8))?.lowercased().contains(q) ?? false) {
                hits.append(u)
                if hits.count == 8 { break }
            }
        }
        return hits
    }

    /// Opens a note in Obsidian when it's installed, otherwise in the default Markdown app.
    func open(_ note: URL? = nil) {
        let target = note ?? url("Home.md")
        if Self.appInstalled, var c = URLComponents(string: "obsidian://open") {
            c.queryItems = [URLQueryItem(name: "path", value: target.path)]
            if let u = c.url { NSWorkspace.shared.open(u); return }
        }
        NSWorkspace.shared.open(target)
    }

    /// The sentence agents get so they know the vault exists and how to use it cheaply.
    var agentPrompt: String {
        guard enabled else { return "" }
        return "\nThe user's Obsidian vault (their notes and long-term memory) is at \(root.path). Read its CLAUDE.md before using it, search with Grep/Glob instead of reading whole folders, and save anything worth keeping there as a new note (Inbox/ unless CLAUDE.md says otherwise)."
    }

    // MARK: Starter files

    static let claudeGuide = """
    # Vault guide for Claude

    This is the user's Obsidian vault. Sidekick (their Mac assistant) and Claude Code agents read and write it.

    ## Where things are
    - `Home.md` — map of the vault. Start here, then Grep; don't read folders whole.
    - `Inbox/` — new notes land here; one idea per note.
    - `Daily/YYYY-MM-DD.md` — daily notes; quick captures are appended as `- HH:MM text`.
    - `Projects/` — one note per active project (status in frontmatter: active / paused / done).
    - `Areas/` — ongoing responsibilities (health, school, money…). `Resources/` — reference material.
    - `Archive/` — finished or inactive notes. Never delete notes; move them here.
    - `Sidekick/Memory.md` — facts about the user, one `- bullet` each. Keep bullets short; this is sent with every Sidekick question.
    - `Sidekick/Agent Runs/` — one note per finished agent task (what was asked, steps, result).
    - `Sidekick/Notes/` — notes written in Sidekick's notes widget.
    - `Templates/`, `Attachments/` — Obsidian templates and pasted files.
    - `Claude Code/` — Claude Code's own memory files (managed by Claude Code; don't edit from Sidekick).

    ## Upkeep
    Sidekick's memory keeper files chats and agent runs here automatically (Haiku, after a few quiet minutes) and tidies once a
    day. Every change is logged under `## Sidekick log` in that day's daily note and committed to the vault's local git history.

    ## Conventions
    - Markdown with YAML frontmatter when useful (`tags`, `status`, `date`).
    - Link related notes with `[[Note name]]`; tag with `#tag`.
    - File names: plain words, no dates except daily notes and agent runs.
    - Prefer appending to an existing note over creating a near-duplicate; search first.
    - Keep notes short and factual. Don't paste huge raw dumps; summarise and link the source.
    """

    static let home = """
    # Home

    - [[CLAUDE]] — how this vault is organised
    - [[Memory]] — what Sidekick remembers about you
    - Inbox: new notes · Daily: daily notes · Projects: active work

    ## Active projects
    """

    static let memoryHeader = """
    # Sidekick memory

    Facts Sidekick remembers about you, one per bullet. Add, edit or delete bullets here and Sidekick picks them up.
    """
}

/// Settings › Obsidian.
struct ObsidianSettingsSection: View {
    @ObservedObject var vault = ObsidianVault.shared
    @ObservedObject var keeper = MemoryKeeper.shared
    var body: some View {
        Section("Obsidian") {
            Toggle("Use an Obsidian vault for notes, memory and agent logs", isOn: $vault.enabled)
            HStack {
                TextField("Vault folder", text: $vault.path).disabled(!vault.enabled)
                Button("Choose…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true
                    p.canChooseFiles = false
                    if p.runModal() == .OK, let u = p.url { vault.path = u.path }
                }
                Button("Open") { vault.open() }
            }
            Toggle("Agents can add notes without asking", isOn: $vault.agentsWrite).disabled(!vault.enabled)
            Toggle("Save each agent run as a note", isOn: $vault.logRuns).disabled(!vault.enabled)
            Toggle("Keep Claude's memory up to date automatically", isOn: $keeper.auto).disabled(!vault.enabled)
            Toggle("Tidy the vault once a day", isOn: $keeper.nightly).disabled(!vault.enabled)
            HStack {
                Text(keeper.running ? "Updating memory…" : keeper.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Update now") { keeper.update() }.disabled(keeper.running)
                Button("Tidy now") { keeper.tidy() }.disabled(keeper.running)
            }
        }
    }
}
