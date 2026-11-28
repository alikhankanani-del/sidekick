import Foundation

/// Restricts file tools to folders the user approved in Settings.
public struct PathSandbox: Sendable, Equatable {
    /// Canonical (symlink-free) absolute paths.
    public let roots: [String]

    /// Path components that are never readable or writable, even inside an approved folder.
    static let blockedComponents: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".kube", ".docker", ".netrc", ".env", "Keychains", ".git-credentials",
    ]

    public init(rootPaths: [String]) {
        roots = rootPaths.compactMap { p in
            let c = Self.canonicalize(Self.expand(p))
            // An approved folder of "/" would make the sandbox meaningless.
            return (c == "/" || c.isEmpty) ? nil : c
        }
    }

    public var isEmpty: Bool { roots.isEmpty }

    static func expand(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed as NSString).expandingTildeInPath
    }

    /// Standardizes `..`/`.` and resolves symlinks in the longest existing prefix,
    /// so a symlink inside an approved folder can't point the tools elsewhere.
    static func canonicalize(_ absolute: String) -> String {
        var path = (absolute as NSString).standardizingPath
        var tail: [String] = []
        while !path.isEmpty, path != "/" {
            if let real = realpath(path, nil) {
                defer { free(real) }
                var resolved = String(cString: real)
                for comp in tail.reversed() { resolved = (resolved as NSString).appendingPathComponent(comp) }
                return resolved
            }
            tail.append((path as NSString).lastPathComponent)
            path = (path as NSString).deletingLastPathComponent
        }
        return "/" + tail.reversed().joined(separator: "/")
    }

    /// Resolves a model-supplied path. Relative paths are taken from the first approved folder.
    public func resolve(_ path: String) throws -> URL {
        guard !roots.isEmpty else {
            throw ToolError("No folders are approved for file access. Ask the user to add one in Sidekick Settings › Safety.")
        }
        guard !path.contains("\0") else { throw ToolError("Invalid path.") }
        var expanded = Self.expand(path)
        if !expanded.hasPrefix("/") { expanded = (roots[0] as NSString).appendingPathComponent(expanded) }
        let canonical = Self.canonicalize(expanded)
        guard contains(canonical) else {
            throw ToolError("'\(path)' is outside the approved folders (\(roots.map(Self.display).joined(separator: ", "))).")
        }
        let comps = canonical.split(separator: "/").map(String.init)
        if let bad = comps.first(where: { Self.blockedComponents.contains($0) }) {
            throw ToolError("Access to '\(bad)' is blocked for safety.")
        }
        return URL(fileURLWithPath: canonical)
    }

    public func contains(_ canonical: String) -> Bool {
        roots.contains { canonical == $0 || canonical.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    /// `~/…` form for display.
    public static func display(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
