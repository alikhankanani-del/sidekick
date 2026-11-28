import Foundation

/// Free web access for the agent: DuckDuckGo's HTML results page (no key, no account) and plain page fetching.
enum Web {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static func get(_ url: URL, limit: Int = 2_000_000) async throws -> (String, URL) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw ToolError("Couldn't load \(url.host ?? "the page"): \(e.localizedDescription)")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<400).contains(status) else { throw ToolError("\(url.host ?? "The site") answered HTTP \(status).") }
        return (String(decoding: data.prefix(limit), as: UTF8.self), resp.url ?? url)
    }

    static func decode(_ s: String) -> String {
        var t = s
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&nbsp;": " ", "&apos;": "'"] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t.replacingOccurrences(of: #"&#(\d+);"#, with: "", options: .regularExpression)
    }

    static func stripTags(_ s: String) -> String {
        decode(s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Readable text of an HTML page: scripts, styles and navigation chrome removed.
    static func readableText(_ html: String) -> (title: String, text: String) {
        let title = html.range(of: #"<title[^>]*>(.*?)</title>"#, options: [.regularExpression, .caseInsensitive])
            .map { stripTags(String(html[$0])) } ?? ""
        var body = html
        for tag in ["script", "style", "noscript", "svg", "nav", "footer", "header", "form", "iframe"] {
            body = body.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        // Keep paragraph breaks so the text stays readable.
        body = body.replacingOccurrences(of: #"<(br|/p|/div|/li|/h[1-6]|/tr)[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        let lines = body.components(separatedBy: "\n").map(stripTags).filter { $0.count > 2 }
        return (title, lines.joined(separator: "\n"))
    }

    struct Result { let title: String; let url: String; let snippet: String }

    static func search(_ query: String, count: Int) async throws -> [Result] {
        var comps = URLComponents(string: "https://html.duckduckgo.com/html/")!
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        let (html, _) = try await get(comps.url!)
        if html.lowercased().contains("anomaly-modal") { throw ToolError("DuckDuckGo asked for a bot check; try again in a minute.") }
        let pattern = #"class="result__a" href="([^"]+)"[^>]*>([\s\S]*?)</a>[\s\S]*?class="result__snippet"[^>]*>([\s\S]*?)</a>"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = html as NSString
        var results: [Result] = []
        for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            var link = decode(ns.substring(with: m.range(at: 1)))
            // Result links are sometimes wrapped in a DuckDuckGo redirect.
            if let c = URLComponents(string: link.hasPrefix("//") ? "https:" + link : link),
               let target = c.queryItems?.first(where: { $0.name == "uddg" })?.value { link = target }
            if link.contains("duckduckgo.com/y.js") { continue }   // ads
            results.append(Result(title: stripTags(ns.substring(with: m.range(at: 2))), url: link,
                                  snippet: stripTags(ns.substring(with: m.range(at: 3)))))
            if results.count >= count { break }
        }
        return results
    }
}

struct WebSearchTool: Tool {
    let name = "web_search"
    let description = "Search the web (DuckDuckGo). Returns titles, links and snippets. Use fetch_page to read a result."
    let parameters = params([
        "query": prop("string", "Search query"),
        "count": prop("integer", "Number of results, 1-8 (default 5)"),
    ], required: ["query"])
    let returnsUntrustedContent = true
    func risk(for args: ToolArgs) -> RiskLevel { .low }
    func summary(for args: ToolArgs) -> String { "Search the web for \(quoted(args.optionalString("query") ?? ""))" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let query = try args.string("query")
        let count = min(max(Int(args.optionalDouble("count") ?? 5), 1), 8)
        let results = try await Web.search(query, count: count)
        guard !results.isEmpty else { return "No results for \(quoted(query))." }
        return results.enumerated().map { "\($0.offset + 1). \($0.element.title)\n   \($0.element.url)\n   \($0.element.snippet)" }
            .joined(separator: "\n")
    }
}

struct FetchPageTool: Tool {
    let name = "fetch_page"
    let description = "Download a web page and return its readable text (no browser needed)."
    let parameters = params(["url": prop("string", "http(s) URL")], required: ["url"])
    let returnsUntrustedContent = true
    func risk(for args: ToolArgs) -> RiskLevel {
        // A URL carrying data could leak what was read earlier, so those need approval (same rule as open_url).
        guard let s = args.optionalString("url"), let url = try? URLPolicy.validate(s) else { return .low }
        return URLPolicy.risk(url)
    }
    func summary(for args: ToolArgs) -> String { "Read \(args.optionalString("url") ?? "a web page")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let url = try URLPolicy.validate(try args.string("url"))
        let (html, final) = try await Web.get(url)
        let page = Web.readableText(html)
        return "URL: \(final.absoluteString)\nTitle: \(page.title)\n\n" + truncate(page.text, 6000)
    }
}

// MARK: - Memory

/// Facts the user wants Sidekick to remember across sessions (stored only on this Mac).
public struct MemoryStore: Sendable {
    public struct Fact: Codable, Identifiable, Equatable, Sendable {
        public var id = UUID()
        public var text: String
        public var created = Date()
    }

    public let url: URL

    public init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekick/memory.json")
    }

    public func all() -> [Fact] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Fact].self, from: data)) ?? []
    }

    public func save(_ facts: [Fact]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(facts) { try? data.write(to: url, options: .atomic) }
    }

    @discardableResult
    public func remember(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 3, clean.count <= 300 else { return false }
        var facts = all()
        if facts.contains(where: { $0.text.caseInsensitiveCompare(clean) == .orderedSame }) { return true }
        facts.append(Fact(text: clean))
        if facts.count > 60 { facts.removeFirst(facts.count - 60) }
        save(facts)
        return true
    }

    public func forget(_ id: UUID) { save(all().filter { $0.id != id }) }

    /// Short block for system prompts.
    public var promptText: String {
        let facts = all()
        guard !facts.isEmpty else { return "" }
        return "What you know about the user (from earlier conversations):\n" + facts.suffix(30).map { "- \($0.text)" }.joined(separator: "\n")
    }
}

struct RememberTool: Tool {
    let name = "remember"
    let description = "Save a lasting fact or preference about the user (e.g. \"prefers short answers\", \"works in Figma\")."
    let parameters = params(["fact": prop("string", "One short sentence")], required: ["fact"])
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Remember \(quoted(args.optionalString("fact") ?? ""))" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        MemoryStore().remember(try args.string("fact")) ? "Saved." : "That fact is too short or too long to save."
    }
}
