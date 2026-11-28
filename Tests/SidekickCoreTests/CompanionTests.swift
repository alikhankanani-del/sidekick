import Foundation
import Testing
@testable import SidekickCore

private func sampleContext() -> ScreenContext {
    ScreenContext(appName: "System Settings", windowTitle: "Appearance",
                  displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900), cursor: CGPoint(x: 700, y: 450),
                  elements: [
                      ScreenElement(id: 1, role: "menu", label: "File", frame: CGRect(x: 120, y: 4, width: 36, height: 18), source: .menuBar),
                      ScreenElement(id: 2, role: "checkbox", label: "Dark", frame: CGRect(x: 1100, y: 200, width: 60, height: 60), source: .accessibility),
                      ScreenElement(id: 3, role: "text", label: "Appearance", frame: CGRect(x: 600, y: 420, width: 120, height: 22), source: .text),
                  ], notes: [])
}

@Suite struct PointTagTests {
    @Test func pointsOnlyAtRealElements() {
        let ctx = sampleContext()
        let r = PointTag.parse("Click the Dark option in the top right. [POINT:2]", context: ctx)
        #expect(r.spoken == "Click the Dark option in the top right.")
        #expect(r.targets == [PointTarget(frame: ctx.elements[1].frame, label: "Dark")])
        // An element number the model invented is dropped, never guessed.
        #expect(PointTag.parse("There. [POINT:99]", context: ctx).targets.isEmpty)
        #expect(PointTag.parse("A VPN is a private network. [POINT:none]", context: ctx) == ("A VPN is a private network.", []))
    }

    @Test func acceptsVariantsAndCoordinates() {
        let ctx = sampleContext()
        #expect(PointTag.parse("Open File. [point: 1 : file menu]", context: ctx).targets.first?.label == "file menu")
        #expect(PointTag.parse("Here [POINT:#3]", context: ctx).targets.first?.frame == ctx.elements[2].frame)
        let xy = PointTag.parse("[POINT:500,300:spot] Look here", context: ctx)
        #expect(xy.targets.first?.frame.midX == 500 && xy.spoken == "Look here")
        // Coordinates off the captured display are rejected.
        #expect(PointTag.parse("[POINT:5000,300:x]", context: ctx).targets.isEmpty)
        #expect(PointTag.parse("First [POINT:1] then [POINT:2]", context: ctx).targets.count == 2)
    }

    @Test func rawCoordinatesWorkOnAnyCapturedScreen() {
        // External monitor to the left of a Retina laptop, at a different size: negative x is a real screen.
        let screens = [CapturedScreen(number: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), hasMouse: true),
                       CapturedScreen(number: 2, bounds: CGRect(x: -2560, y: -300, width: 2560, height: 1440), hasMouse: false)]
        let ctx = ScreenContext(appName: "Safari", windowTitle: nil, displayBounds: screens[0].bounds, cursor: .zero,
                                elements: [], notes: [], screens: screens)
        #expect(PointTag.parse("[POINT:-1200,400:tab]", context: ctx).targets.count == 1)
        #expect(PointTag.parse("[POINT:-3000,400:gap]", context: ctx).targets.isEmpty)
    }

    @Test func spokenTextIsClean() {
        #expect(speakable("**Done!** Calculator is open 😊") == "Done! Calculator is open")
        #expect(speakable("Press `cmd+t` 👍🏽 now") == "Press cmd+t now")
    }
}

@Suite struct CompanionIntentTests {
    @Test func routesActionsAndQuestions() {
        for t in ["open Safari", "Open Calculator for me.", "can you open my downloads", "please go to apple.com",
                  "hey sidekick, click the save button", "do it", "Type hello world"] {
            #expect(CompanionIntent.isActionRequest(t), "\(t) should act")
        }
        for t in ["how do I switch to dark mode?", "where is the save button", "what is this window",
                  "can you show me how to add a project", "could you explain this error", "teach me git", "Is this safe?"] {
            #expect(!CompanionIntent.isActionRequest(t), "\(t) should guide")
        }
    }
}

@Suite struct ScreenContextTests {
    @Test func regionsAndPrompt() {
        let ctx = sampleContext()
        #expect(ctx.region(of: ctx.elements[0].frame) == "menu bar, left")
        #expect(ctx.region(of: ctx.elements[1].frame) == "top right")
        #expect(ctx.region(of: ctx.elements[2].frame) == "center")
        #expect(ctx.promptText.contains("[2] checkbox \"Dark\" (top right, y"))
    }

    @Test func actionTargetsFollowRealArguments() {
        let click = ActionTarget.resolve(tool: "click", args: ToolArgs(["x": 300, "y": 200]))
        #expect(click?.kind == .click && click?.frame?.midX == 300 && click?.frame?.midY == 200)
        #expect(ActionTarget.resolve(tool: "list_folder", args: ToolArgs([:])) == nil)
        #expect(CompanionIntent.actionToolNames.allSatisfy { ToolRegistry.standard.tool(named: $0) != nil })
    }
}

@Suite struct GuideAndWriteTests {
    @Test func guideStepsThatOnlyReportMeanDone() {
        #expect(!CompanionIntent.isInstruction("You've got fifty four hundred words in your chemistry internal assessment right there."))
        #expect(!CompanionIntent.isInstruction("You are looking right at the usage chart and request count right here."))
        #expect(CompanionIntent.isInstruction("Now click on Word count right near the top of the menu."))
        #expect(CompanionIntent.isInstruction("Head up to the Tools menu to get started."))
        #expect(CompanionIntent.isInstruction("Choose folder to pick your skills directory."))
    }

    @Test func howToIsAGuideNotAWalkthrough() {
        #expect(!CompanionIntent.wantsWalkthrough("Teach me how to check my usage."))
        #expect(CompanionIntent.wantsGuide("Teach me how to check my usage."))
        #expect(CompanionIntent.wantsWalkthrough("Explain this derivation step by step"))
        #expect(CompanionIntent.wantsWalkthrough("Walk me through how to solve this equation"))
    }

    @Test func writeRequests() {
        for t in ["write it where I am", "Write a reply saying I'll be there at five", "can you rewrite this more formally",
                  "make this sound friendlier", "type out a short summary here", "Reply to this email and say thanks",
                  "translate this into Spanish", "fix the grammar in this paragraph"] {
            #expect(CompanionIntent.wantsWrite(t), "\(t) should write")
        }
        for t in ["how do I write a function in Python?", "what type of chart is this", "where is the reply button",
                  "explain this paragraph", "what's the weather like"] {
            #expect(!CompanionIntent.wantsWrite(t), "\(t) should not write")
        }
    }

    @Test func cleansWrittenText() {
        #expect(WritePrompt.clean("Here's a reply:\nThanks, see you at five!") == "Thanks, see you at five!")
        #expect(WritePrompt.clean("\"Sounds great.\"") == "Sounds great.")
        #expect(WritePrompt.clean("```\nlet x = 1\n```") == "let x = 1")
        #expect(WritePrompt.clean("Dear Sam, thanks. [POINT:4]") == "Dear Sam, thanks.")
    }

    @Test func doneInCasualWords() {
        #expect(FollowUpFilter.isDone("I think we're good bro."))
        #expect(FollowUpFilter.isDone("Nah, I'm all set, thanks"))
        #expect(FollowUpFilter.isDone("That's all for now."))
        #expect(!FollowUpFilter.isDone("What does the good part of the graph mean?"))
        #expect(!FollowUpFilter.isDone("No, I meant the second table"))
    }

    @Test func pointerAndSelectionReachThePrompt() {
        var ctx = ScreenContext(appName: "Preview", windowTitle: nil, displayBounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                cursor: CGPoint(x: 510, y: 205),
                                elements: [ScreenElement(id: 1, role: "text", label: "Table 1", frame: CGRect(x: 400, y: 190, width: 220, height: 30), source: .text)],
                                notes: [])
        ctx.selectedText = "XL-Regular"
        let p = ctx.promptText
        #expect(p.contains("mouse pointer is at y205 x510, on [1] \"Table 1\""))
        #expect(p.contains("«XL-Regular»"))
    }
}

@Suite struct GroqRoutingTests {
    @Test func screenshotOnlyForScreenQuestions() {
        for t in ["what is this?", "where's the save button", "explain this graph", "why is the blue one lower",
                  "what does that error mean", "how do I add a printer", "read me the second paragraph"] {
            #expect(CompanionIntent.needsScreen(t), "\(t) needs the screen")
        }
        for t in ["what's the capital of Australia?", "how does a car engine work", "tell me a joke",
                  "what's the difference between wifi and bluetooth", "remember I prefer short answers"] {
            #expect(!CompanionIntent.needsScreen(t), "\(t) doesn't need the screen")
        }
    }

    @Test func groqDurations() {
        #expect(RateBudget.seconds("7.66s") == 7.66)
        #expect(RateBudget.seconds("2m59.5s") == 179.5)
        #expect(RateBudget.seconds("450ms") == 0.45)
        #expect(RateBudget.seconds("1h2m3s") == 3723)
    }

    @Test func budgetCountsImagesFlat() {
        var m = ChatMessage.user(String(repeating: "a", count: 3500))
        let textOnly = OpenAIChatClient.estimateTokens(system: "", messages: [m])
        m.images = [Data(count: 10), Data(count: 10), Data(count: 10)]
        // Only one image is sent, and on Groq it costs 2,048 tokens however small it is.
        #expect(OpenAIChatClient.estimateTokens(system: "", messages: [m]) == textOnly + 2048)
        #expect(textOnly == 1000 + OpenAIChatClient.maxOutputTokens)
    }

    @Test func groqRequestShape() throws {
        var m = ChatMessage.user("hi")
        m.images = [Data([1, 2, 3])]
        let data = try OpenAIChatClient.body(provider: .groq(model: "m"), system: "sys", messages: [m], temperature: 0.5, noReasoning: true, stream: true)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect(obj["reasoning_effort"] as? String == "none")
        #expect(obj["stream"] as? Bool == true)
        let msgs = obj["messages"] as! [[String: Any]]
        let parts = msgs[1]["content"] as! [[String: Any]]
        #expect((parts[1]["image_url"] as! [String: Any])["url"] as? String == "data:image/jpeg;base64,AQID")
        // Other providers don't get Groq's reasoning parameter.
        let mistral = try JSONSerialization.jsonObject(with: OpenAIChatClient.body(provider: .mistral(), system: "s", messages: [m], temperature: 0.5, noReasoning: true, stream: true)) as! [String: Any]
        #expect(mistral["reasoning_effort"] == nil && mistral["reasoning_format"] == nil)
    }

    @Test func toolCallsGetMatchingIds() throws {
        let history: [ChatMessage] = [
            .user("open spotify"),
            ChatMessage(role: "assistant", content: "", toolCalls: [ToolCall(name: "open_app", arguments: ["name": "Spotify"]),
                                                                  ToolCall(name: "wait", arguments: [:])]),
            .tool("open_app", "Opened Spotify."),
            .tool("wait", "Waited."),
        ]
        let wire = OpenAIChatClient.wireMessages(system: "s", messages: history, maxImages: 1)
        let calls = wire[2]["tool_calls"] as! [[String: Any]]
        let ids = calls.map { $0["id"] as! String }
        #expect(ids.allSatisfy { $0.count == 9 && $0.allSatisfy { $0.isLetter || $0.isNumber } })
        #expect(wire[3]["tool_call_id"] as? String == ids[0] && wire[4]["tool_call_id"] as? String == ids[1])
        #expect((calls[0]["function"] as! [String: Any])["arguments"] as? String == "{\"name\":\"Spotify\"}")
    }

    @Test func parsesToolCallReplies() throws {
        let json = #"{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"id":"x","type":"function","function":{"name":"open_url","arguments":"{\"url\":\"https://imdb.com\"}"}}]}}]}"#
        let m = try OpenAIChatClient.parseCompletion(Data(json.utf8), provider: "Groq")
        #expect(m.toolCalls?.first?.function.name == "open_url")
        #expect(m.toolCalls?.first?.function.arguments["url"]?.stringValue == "https://imdb.com")
    }

    @Test func trimmingKeepsTextAndIds() {
        let els = (1...100).map { i in
            ScreenElement(id: i, role: i <= 60 ? "button" : "text", label: "e\(i)",
                          frame: CGRect(x: CGFloat(i * 9), y: 100, width: 8, height: 8), source: i <= 60 ? .accessibility : .text)
        }
        let ctx = ScreenContext(appName: "A", windowTitle: nil, displayBounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                cursor: CGPoint(x: 900, y: 100), elements: els, notes: [])
        let t = ctx.trimmed(to: 70)
        #expect(t.elements.count == 70)
        #expect(t.elements.filter { $0.source == .text }.count == 35)
        #expect(t.elements.contains { $0.id == 100 })
    }
}

@Suite struct QuickToolsTests {
    @Test func calculatorBasics() throws {
        let c = Calculator()
        #expect(try c.evaluate("2 + 3 × 4") == 14)
        #expect(try c.evaluate("2^3^2") == 512)
        #expect(try c.evaluate("-2^2") == -4)
        #expect(try c.evaluate("(1+2)(3+4)") == 21)
        #expect(try c.evaluate("2π") == 2 * .pi)
        #expect(try c.evaluate("5!") == 120)
        #expect(try c.evaluate("√16 + log(1000) + log2(8)") == 10)
        #expect(try c.evaluate("50%") == 0.5)
        #expect(try c.evaluate("7 % 3") == 1)
        #expect(try c.evaluate("1.5e3") == 1500)
        #expect(Calculator.format(try c.evaluate("sin(30)")) == "0.5")
        #expect(Calculator.format(try c.evaluate("sin 180")) == "0")
        #expect(Calculator.format(try Calculator(angle: .radians).evaluate("cos(pi)")) == "-1")
        #expect(Calculator.format(try c.evaluate("2sin(30)+ln(e)")) == "2")
        #expect(throws: Calculator.Failure.self) { try c.evaluate("1/0") }
        #expect(throws: Calculator.Failure.self) { try c.evaluate("2 +") }
        #expect(throws: Calculator.Failure.self) { try c.evaluate("foo(2)") }
    }

    @Test func autopilotAsksOnlyForConsequentialThings() {
        func ask(_ tool: String, _ args: [String: JSONValue] = [:], summary: String = "", risk: RiskLevel = .high,
                 label: String? = nil, app: String? = "com.google.Chrome") -> Bool {
            ActionGuard.decide(tool: tool, args: ToolArgs(args), summary: summary, risk: risk, targetLabel: label, frontApp: app).ask
        }
        // Everyday navigation just happens.
        #expect(!ask("open_app", ["name": "Spotify"], summary: "Open Spotify", risk: .low))
        #expect(!ask("click", ["x": 10, "y": 10], summary: "Click at (10, 10)", label: "link “Top rated movies”"))
        #expect(!ask("type_text", ["text": "best sci-fi movies 2026"], summary: "Type “best sci-fi movies 2026”"))
        #expect(!ask("press_keys", ["keys": "return"], summary: "Press return"))
        #expect(!ask("scroll", summary: "Scroll down", risk: .low))
        // Consequential things still ask.
        #expect(ask("click", ["x": 1, "y": 1], summary: "Click at (1, 1)", label: "button “Place order”"))
        #expect(ask("press_element", ["id": 3], summary: "Press button “Send” [#3]"))
        #expect(ask("click", ["x": 1, "y": 1], summary: "Click at (1, 1)", label: "button “Delete”"))
        #expect(ask("type_text", ["text": "hunter2!Pass"], summary: "Type"))
        #expect(ask("type_text", ["text": "4242 4242 4242 4242"], summary: "Type"))
        #expect(ask("press_keys", ["keys": "return"], summary: "Press return", app: "com.apple.MobileSMS"))
        #expect(ask("click", ["x": 1, "y": 1], summary: "Click", label: "checkbox “Wi-Fi”", app: "com.apple.systempreferences"))
        #expect(ask("run_command", summary: "Run ls"))
        #expect(ask("move_to_trash", summary: "Trash file"))
        #expect(ask("quit_app", summary: "Quit Safari"))
        #expect(ask("press_keys", ["keys": "cmd+delete"], summary: "Press cmd+delete"))
    }
}

@Suite struct LeanGroqTests {
    @Test func leanTurnIsMuchSmaller() {
        let els = (1...120).map { i in
            ScreenElement(id: i, role: i % 3 == 0 ? "button" : "text", label: "Some on-screen label number \(i) here",
                          frame: CGRect(x: CGFloat(i % 12) * 80, y: CGFloat(i / 12) * 60, width: 70, height: 20), source: i % 3 == 0 ? .accessibility : .text)
        }
        let ctx = ScreenContext(appName: "Preview", windowTitle: "Report", displayBounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                                cursor: CGPoint(x: 500, y: 300), elements: els, notes: [])
        var before = ChatMessage.user(ctx.trimmed(to: 70).promptText + "\nThey said: what does this mean?")
        before.images = [Data(count: 100)]
        let old = OpenAIChatClient.estimateTokens(system: TalkPrompt.full(memory: ""), messages: [before], output: 500)
        let now = OpenAIChatClient.estimateTokens(system: TalkPrompt.lean(memory: ""), messages: [.user(ctx.trimmed(to: 45).promptText + "\nThey said: what does this mean?")])
        print("Groq turn tokens: before \(old), after \(now)")
        #expect(Double(now) < Double(old) * 0.5)
        #expect(TalkPrompt.lean(memory: "").count * 5 < TalkPrompt.full(memory: "").count * 2)
    }

    @Test func pixelsOnlyForVisualQuestions() {
        #expect(CompanionIntent.needsPixels("what does this graph show"))
        #expect(CompanionIntent.needsPixels("explain this derivation"))
        #expect(CompanionIntent.needsPixels("what's that icon in the corner"))
        #expect(!CompanionIntent.needsPixels("where's the save button"))
        #expect(!CompanionIntent.needsPixels("what does this paragraph mean"))
        #expect(!CompanionIntent.needsPixels("how do I add a printer"))
    }
}
