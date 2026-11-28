import Foundation

private let fm = FileManager.default

private func display(_ url: URL) -> String { PathSandbox.display(url.path) }

struct ListFolderTool: Tool {
    let name = "list_folder"
    let description = "List files in a folder. Only approved folders are accessible; with no path, lists the approved folders."
    let parameters = params(["path": prop("string", "Folder path, e.g. ~/Documents/Notes")])
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "List \(args.optionalString("path") ?? "approved folders")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        guard let path = args.optionalString("path") else {
            if context.sandbox.isEmpty { _ = try context.sandbox.resolve(".") }
            return "Approved folders:\n" + context.sandbox.roots.map(PathSandbox.display).joined(separator: "\n")
        }
        let url = try context.sandbox.resolve(path)
        let items = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])
        let lines = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(200).map { item -> String in
                let v = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                return v?.isDirectory == true ? item.lastPathComponent + "/" : "\(item.lastPathComponent) (\(v?.fileSize ?? 0) bytes)"
            }
        return "\(display(url)) — \(items.count) items:\n" + (lines.isEmpty ? "(empty)" : lines.joined(separator: "\n"))
    }
}

struct FindFilesTool: Tool {
    let name = "find_files"
    let description = "Find files whose name contains some text, inside the approved folders."
    let parameters = params(["name": prop("string", "Part of the file name")], required: ["name"])
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Find files named \(quoted(args.optionalString("name") ?? ""))" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let query = try args.string("name").lowercased()
        if context.sandbox.isEmpty { _ = try context.sandbox.resolve(".") }
        let hits = try Self.search(query, roots: context.sandbox.roots)
        return hits.isEmpty ? "No files matching \(quoted(query)) found." : hits.joined(separator: "\n")
    }

    static func search(_ query: String, roots: [String]) throws -> [String] {
        var hits: [String] = []
        var scanned = 0
        for root in roots {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                scanned += 1
                if scanned > 20000 || hits.count >= 50 { break }
                if scanned % 500 == 0 { try Task.checkCancellation() }
                if url.lastPathComponent.lowercased().contains(query) { hits.append(display(url)) }
            }
        }
        return hits
    }
}

struct ReadTextFileTool: Tool {
    let name = "read_text_file"
    let description = "Read a text file from an approved folder."
    let parameters = params(["path": prop("string", "File path")], required: ["path"])
    let returnsUntrustedContent = true
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Read \(args.optionalString("path") ?? "file")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let url = try context.sandbox.resolve(try args.string("path"))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 64 * 1024) ?? Data()
        guard !data.contains(0) else { throw ToolError("\(display(url)) looks like a binary file, not text.") }
        return truncate(String(decoding: data, as: UTF8.self), 6000)
    }
}

struct WriteTextFileTool: Tool {
    let name = "write_text_file"
    let description = "Create a text file in an approved folder. Set overwrite=true to replace an existing file."
    let parameters = params([
        "path": prop("string", "File path"),
        "content": prop("string", "Text content"),
        "overwrite": prop("boolean", "Replace the file if it exists"),
    ], required: ["path", "content"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String {
        let verb = args.bool("overwrite", default: false) ? "Overwrite" : "Create"
        return "\(verb) \(args.optionalString("path") ?? "file") (\(args.optionalString("content")?.count ?? 0) characters)"
    }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let url = try context.sandbox.resolve(try args.string("path"))
        let content = args.raw["content"]?.stringValue ?? ""
        guard content.utf8.count <= 1_000_000 else { throw ToolError("Content is too large (max 1 MB).") }
        let exists = fm.fileExists(atPath: url.path)
        if exists && !args.bool("overwrite", default: false) {
            throw ToolError("\(display(url)) already exists. Ask the user before overwriting.")
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
        return "\(exists ? "Overwrote" : "Created") \(display(url)) (\(size) bytes on disk)."
    }
}

struct CreateFolderTool: Tool {
    let name = "create_folder"
    let description = "Create a folder inside an approved folder."
    let parameters = params(["path": prop("string", "Folder path")], required: ["path"])
    func risk(for args: ToolArgs) -> RiskLevel { .low }
    func summary(for args: ToolArgs) -> String { "Create folder \(args.optionalString("path") ?? "")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let url = try context.sandbox.resolve(try args.string("path"))
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return "Folder \(display(url)) exists now."
    }
}

struct MoveItemTool: Tool {
    let name = "move_item"
    let description = "Move or rename a file/folder. Both paths must be in approved folders; never overwrites."
    let parameters = params([
        "from": prop("string", "Current path"),
        "to": prop("string", "New path"),
    ], required: ["from", "to"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String { "Move \(args.optionalString("from") ?? "?") → \(args.optionalString("to") ?? "?")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let from = try context.sandbox.resolve(try args.string("from"))
        var to = try context.sandbox.resolve(try args.string("to"))
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: to.path, isDirectory: &isDir), isDir.boolValue {
            to = to.appendingPathComponent(from.lastPathComponent)
        }
        guard !fm.fileExists(atPath: to.path) else { throw ToolError("\(display(to)) already exists.") }
        try fm.moveItem(at: from, to: to)
        return "Moved to \(display(to)). Exists: \(fm.fileExists(atPath: to.path))."
    }
}

struct TrashItemTool: Tool {
    let name = "move_to_trash"
    let description = "Move a file/folder in an approved folder to the Trash (recoverable). Nothing is permanently deleted."
    let parameters = params(["path": prop("string", "Path")], required: ["path"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String { "Move \(args.optionalString("path") ?? "?") to the Trash" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let url = try context.sandbox.resolve(try args.string("path"))
        guard !context.sandbox.roots.contains(url.path) else { throw ToolError("An approved folder itself can't be trashed.") }
        var result: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &result)
        return "Moved \(display(url)) to the Trash."
    }
}

struct RunCommandTool: Tool {
    let name = "run_command"
    let description = "Run one allowlisted read-only command (no shell): \(CommandPolicy.allowedCommands.joined(separator: ", ")). Paths must be in approved folders."
    let parameters = params([
        "command": prop("string", "Command name, e.g. ls"),
        "args": prop("array", "Arguments, e.g. [\"-la\", \"~/Documents\"]"),
    ], required: ["command"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String {
        "Run: " + ([args.optionalString("command") ?? "?"] + args.stringArray("args")).joined(separator: " ")
    }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let v = try CommandPolicy.validate(command: try args.string("command"), arguments: args.stringArray("args"), sandbox: context.sandbox)
        return try await CommandPolicy.run(v)
    }
}
