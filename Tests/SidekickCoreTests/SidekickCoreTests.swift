import Foundation
import Testing
@testable import SidekickCore

private func tempDir() throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sidekick-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
}

@Suite struct SandboxTests {
    @Test func allowsInsideAndRejectsOutside() throws {
        let root = try tempDir()
        let sb = PathSandbox(rootPaths: [root])
        #expect(try sb.resolve(root + "/a.txt").lastPathComponent == "a.txt")
        #expect(try sb.resolve("notes/b.txt").path.hasSuffix("/notes/b.txt"))   // relative → first root
        #expect(throws: ToolError.self) { try sb.resolve("/etc/hosts") }
        #expect(throws: ToolError.self) { try sb.resolve(root + "/../escape.txt") }
        #expect(throws: ToolError.self) { try sb.resolve("../../escape.txt") }
        #expect(throws: ToolError.self) { try sb.resolve(root + "-sibling/x") }  // prefix trick
    }

    @Test func symlinkCannotEscape() throws {
        let root = try tempDir()
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: "/etc")
        let sb = PathSandbox(rootPaths: [root])
        #expect(throws: ToolError.self) { try sb.resolve(root + "/link/hosts") }
    }

    @Test func blocksSecretsAndBadRoots() throws {
        let root = try tempDir()
        let sb = PathSandbox(rootPaths: [root])
        #expect(throws: ToolError.self) { try sb.resolve(".ssh/id_rsa") }
        #expect(PathSandbox(rootPaths: ["/"]).isEmpty)
        #expect(throws: ToolError.self) { try PathSandbox(rootPaths: []).resolve("x") }
    }
}

@Suite struct CommandPolicyTests {
    @Test func allowlistAndPaths() throws {
        let root = try tempDir()
        let sb = PathSandbox(rootPaths: [root])
        let v = try CommandPolicy.validate(command: "ls", arguments: ["-la", root], sandbox: sb)
        #expect(v.executable.path == "/bin/ls")
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "rm", arguments: ["-rf", root], sandbox: sb) }
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "bash", arguments: ["-c", "ls"], sandbox: sb) }
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "cat", arguments: ["/etc/passwd"], sandbox: sb) }
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "ls", arguments: ["/"], sandbox: sb) }
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "tail", arguments: ["-f", root + "/x"], sandbox: sb) }
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "date", arguments: ["0101120026"], sandbox: sb) }
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "ls", arguments: [], sandbox: PathSandbox(rootPaths: [])) }
        // grep's first operand is a pattern, later ones are sandboxed paths.
        _ = try CommandPolicy.validate(command: "grep", arguments: ["-r", "/etc", root], sandbox: sb)
        #expect(throws: ToolError.self) { try CommandPolicy.validate(command: "grep", arguments: ["x", "/etc/hosts"], sandbox: sb) }
    }

    @Test func runsWithoutShell() async throws {
        let v = try CommandPolicy.validate(command: "date", arguments: ["+%Y"], sandbox: PathSandbox(rootPaths: []))
        let out = try await CommandPolicy.run(v)
        #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) == String(Calendar.current.component(.year, from: Date())))
        // Shell metacharacters are passed literally, never interpreted.
        let root = try tempDir()
        let v2 = try CommandPolicy.validate(command: "ls", arguments: [root + "/;rm -rf x"], sandbox: PathSandbox(rootPaths: [root]))
        let out2 = try await CommandPolicy.run(v2)
        #expect(out2.contains("No such file"))
    }
}

@Suite struct URLAndModelPolicyTests {
    @Test func urls() throws {
        #expect(try URLPolicy.validate("apple.com").absoluteString == "https://apple.com")
        #expect(throws: ToolError.self) { try URLPolicy.validate("javascript:alert(1)") }
        #expect(throws: ToolError.self) { try URLPolicy.validate("file:///etc/passwd") }
        #expect(throws: ToolError.self) { try URLPolicy.validate("ssh://host") }
        #expect(URLPolicy.risk(try URLPolicy.validate("https://apple.com/mac")) == .low)
        #expect(URLPolicy.risk(try URLPolicy.validate("https://evil.example/?d=secret")) == .high)
    }

    @Test func localOnlyOllama() {
        #expect(OllamaClient.isLocal(URL(string: "http://127.0.0.1:11434")!))
        #expect(OllamaClient.isLocal(URL(string: "http://localhost:11434")!))
        #expect(!OllamaClient.isLocal(URL(string: "https://ollama.com")!))
        #expect(throws: OllamaError.self) { try OllamaClient(baseURL: URL(string: "http://192.168.1.5:11434")!) }
        #expect(OllamaClient.isCloudModel("gemma4:cloud"))
        #expect(OllamaClient.isCloudModel("gemma4:31b-cloud"))
        #expect(!OllamaClient.isCloudModel("qwen3:4b-instruct"))
    }
}

@Suite struct ParsingTests {
    @Test func toolCallArgumentsAsObjectOrString() throws {
        let a = try JSONDecoder().decode(FunctionCall.self, from: Data(#"{"name":"click","arguments":{"x":10,"y":"20"}}"#.utf8))
        #expect(a.arguments["x"]?.doubleValue == 10)
        #expect(ToolArgs(a.arguments).optionalDouble("y") == 20)
        let b = try JSONDecoder().decode(FunctionCall.self, from: Data(#"{"name":"open_app","arguments":"{\"name\":\"Notes\"}"}"#.utf8))
        #expect(b.arguments["name"]?.stringValue == "Notes")
    }

    @Test func streamChunk() throws {
        let line = #"{"model":"m","message":{"role":"assistant","content":"","tool_calls":[{"function":{"name":"wait","arguments":{"seconds":1}}}]},"done":false}"#
        let c = try JSONDecoder().decode(ChatChunk.self, from: Data(line.utf8))
        #expect(c.message?.toolCalls?.first?.function.name == "wait")
        let done = try JSONDecoder().decode(ChatChunk.self, from: Data(#"{"done":true,"prompt_eval_count":5,"eval_count":7}"#.utf8))
        #expect(done.done && done.evalCount == 7)
    }

    @Test func keyChords() throws {
        let (code, flags) = try Input.parseChord("cmd+shift+t")
        #expect(code == 17 && flags.contains(.maskCommand) && flags.contains(.maskShift))
        #expect(try Input.parseChord("Return").0 == 36)
        #expect(throws: ToolError.self) { try Input.parseChord("hyper+x") }
        #expect(throws: ToolError.self) { try Input.parseChord("cmd+") }
    }

    @Test func thinkingIsStripped() {
        #expect(Agent.stripThinking("reasoning…</think>\n\nHello") == "\n\nHello")
        #expect(Agent.stripThinking("<think>still going") == "")
        #expect(Agent.stripThinking("Plain answer") == "Plain answer")
    }
}

@Suite struct AgentHistoryTests {
    @Test func trimStartsAtUserMessage() {
        var msgs: [ChatMessage] = []
        for i in 0..<20 {
            msgs.append(.user("q\(i)"))
            msgs.append(ChatMessage(role: "assistant", content: "", toolCalls: [ToolCall(name: "wait", arguments: [:])]))
            msgs.append(.tool("wait", String(repeating: "x", count: 500)))
        }
        let t = Agent.trim(msgs, limit: 10, charBudget: 2000)
        #expect(t.first?.role == "user")
        #expect(t.count <= 10)
        #expect(t.last == msgs.last)
    }

    @Test func danglingCallsAreClosed() {
        var msgs: [ChatMessage] = [
            .user("go"),
            ChatMessage(role: "assistant", content: "", toolCalls: [ToolCall(name: "a", arguments: [:]), ToolCall(name: "b", arguments: [:])]),
            .tool("a", "ok"),
        ]
        Agent.closeDanglingCalls(&msgs)
        #expect(msgs.count == 4 && msgs[3].toolName == "b" && msgs[3].content.hasPrefix("CANCELLED"))
    }

    @Test func riskLevels() {
        let r = ToolRegistry.standard
        #expect(Set(r.names).count == r.names.count)
        for name in ["click", "type_text", "press_keys", "write_text_file", "move_item", "move_to_trash", "run_command", "quit_app", "press_element"] {
            #expect(r.tool(named: name)?.risk(for: ToolArgs([:])) == .high, "\(name) must require approval")
        }
        for name in ["read_screen", "list_ui_elements", "browser_read_page", "read_text_file"] {
            #expect(r.tool(named: name)?.returnsUntrustedContent == true, "\(name) output must be marked untrusted")
        }
    }
}

@Suite struct StoreTests {
    @Test func roundTrip() throws {
        let store = ConversationStore(directory: URL(fileURLWithPath: try tempDir()))
        var c = Conversation(title: "Test")
        c.items.append(ChatItem(kind: .user, text: "hi"))
        c.messages.append(.user("hi"))
        try store.save(c)
        #expect(store.list().map(\.id) == [c.id])
        #expect(try store.load(c.id).messages == c.messages)
        store.delete(c.id)
        #expect(store.list().isEmpty)
    }
}
