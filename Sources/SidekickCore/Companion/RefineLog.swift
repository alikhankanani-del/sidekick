import AppKit
import ApplicationServices

/// A plain step-by-step log of the refine-prompt path, at ~/Library/Logs/Sidekick/refine.log (kept under 256 KB).
public enum RefineLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Sidekick/refine.log")
    private static let queue = DispatchQueue(label: "sidekick.refinelog")
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    public static func write(_ line: String) {
        let text = "\(stamp.string(from: Date())) \(line)\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 256_000 { try? fm.removeItem(at: url) }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(text.utf8))
                try? h.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
    }

    /// "TextEdit (com.apple.TextEdit, pid 123)".
    public static func app(_ pid: pid_t) -> String {
        let a = NSRunningApplication(processIdentifier: pid)
        return "\(a?.localizedName ?? "?") (\(a?.bundleIdentifier ?? "?"), pid \(pid))"
    }

    public static func frontmost() -> String {
        NSWorkspace.shared.frontmostApplication.map { app($0.processIdentifier) } ?? "none"
    }

    public static func element(_ el: AXUIElement?) -> String {
        guard let el else { return "nil" }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        return "\(AX.string(el, kAXRoleAttribute) ?? "?") of pid \(pid)"
    }

    public static func permissions() -> String {
        "AXIsProcessTrusted=\(AXIsProcessTrusted()) CGPreflightPostEventAccess=\(CGPreflightPostEventAccess())"
    }

    public static func short(_ s: String?) -> String {
        guard let s else { return "nil" }
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return "\"\(one.prefix(80))\(one.count > 80 ? "…" : "")\" (\(s.count) chars)"
    }
}
