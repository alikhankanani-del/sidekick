import Foundation
import Testing
@testable import SidekickCore

private let ctx = ScreenContext(
    appName: "Finder", windowTitle: nil, displayBounds: CGRect(x: 0, y: 0, width: 1000, height: 500), cursor: .zero,
    elements: [ScreenElement(id: 1, role: "button", label: "Share", frame: CGRect(x: 600, y: 40, width: 40, height: 20), source: .accessibility)],
    notes: [])

@Suite struct DirectiveTests {
    @Test func elementAndNormalizedTargets() {
        let r = Directives.parse("Hit share. [POINT:1] Then this icon [CIRCLE:500,250] and that area [BOX:100,100,200,300]", context: ctx, mode: .normalizedYX)
        #expect(r.spoken == "Hit share. Then this icon and that area")
        #expect(r.directives.count == 3)
        #expect(r.directives[0] == .show(.point, ctx.elements[0].frame, label: "Share"))
        // y=500/1000 of 500pt tall, x=250/1000 of 1000pt wide → (250, 250)
        if case .show(.circle, let rect, _) = r.directives[1] { #expect(rect.midX == 250 && rect.midY == 250) } else { Issue.record("no circle") }
        if case .show(.circle, let rect, _) = r.directives[2] { #expect(rect == CGRect(x: 100, y: 50, width: 200, height: 50)) } else { Issue.record("boxes are drawn as circles") }
    }

    @Test func pointSnapsToElementUnderIt() {
        // y=100 (50pt), x=620 (620pt) lands inside the Share button → use its exact frame.
        let r = Directives.parse("[POINT:100,620]", context: ctx, mode: .normalizedYX)
        #expect(r.directives == [.show(.point, ctx.elements[0].frame, label: "Share")])
    }

    @Test func localModelOnlyUsesElements() {
        #expect(Directives.parse("[POINT:500,250]", context: ctx, mode: .elementsOnly).directives.isEmpty)
        #expect(Directives.parse("[POINT:9]", context: ctx, mode: .normalizedYX).directives.isEmpty)
    }

    @Test func actionTags() {
        let r = Directives.parse("Let me check. [SEARCH:weather in Mumbai] [REMEMBER:Lives in Mumbai] [AGENT:draft a reply to Sam]", context: nil, mode: .normalizedYX)
        #expect(r.spoken == "Let me check.")
        #expect(r.directives == [.search("weather in Mumbai"), .remember("Lives in Mumbai"), .agent("draft a reply to Sam")])
    }

    @Test func streamingSentences() {
        let a = Directives.sentences("Open the File menu. [POINT:2] Then pick Expo")
        #expect(a.done == ["Open the File menu. [POINT:2]"])
        #expect(a.rest == " Then pick Expo")
        let b = Directives.sentences("What a [POINT:1] nice day! Really? Yes")
        #expect(b.done == ["What a [POINT:1] nice day!", "Really?"])
        #expect(b.rest == " Yes")
        // An unfinished tag is never split.
        #expect(Directives.sentences("Click it [POINT:3. more").done.isEmpty)
    }
}

@Suite struct SpeechAccuracyTests {
    @Test func scoresTranscripts() {
        let ref = "Open Figma and call Priya at five thirty."
        #expect(SpeechAccuracy.score(reference: ref, transcript: "open figma and call priya at five thirty").wordErrorRate == 0)
        let s = SpeechAccuracy.score(reference: ref, transcript: "open sigma and call pria at 5:30")
        #expect(s.missed.contains("Figma") && s.missed.contains("Priya"))
        #expect(s.wordErrorRate > 0.3 && s.wordErrorRate < 0.7)
        #expect(SpeechAccuracy.score(reference: ref, transcript: "").wordErrorRate == 1)
    }
}

@Suite struct SmallModelQuirkTests {
    @Test func bareElementNumbersPoint() {
        let r = Directives.parse("Just click the \"Share\" button [1] and you're set.", context: ctx, mode: .elementsOnly)
        #expect(r.spoken == "Just click the \"Share\" button and you're set.")
        #expect(r.directives == [.show(.point, ctx.elements[0].frame, label: "Share")])
        #expect(!CompanionIntent.isActionRequest("circle the bluetooth setting for me"))
    }
}

@Suite struct MathSpeechTests {
    @Test func latexBecomesWords() {
        #expect(speakable("find the fourth derivative of $f(x) = 3x^5 - 2x^2 + 1$ and plug in one")
                == "find the fourth derivative of f of x equals 3x to the fifth minus 2x squared plus 1 and plug in one")
        #expect(speakable("the first is $15x^4 - 4x$, the second is $60x^3 - 4$") == "the first is 15x to the fourth minus 4x, the second is 60x cubed minus 4")
        #expect(speakable("Plugging in one gives you $360$.") == "Plugging in one gives you 360.")
        #expect(speakable("the function is $f(x) = \\frac{x^3}{12} - 2x^2$") == "the function is f of x equals x cubed over 12 minus 2x squared")
        #expect(speakable("so f'(x) is zero") == "so f prime of x is zero")
        // Ordinary text and prices-in-words aren't touched.
        #expect(speakable("Open Safari, then type well-known sites.") == "Open Safari, then type well-known sites.")
    }
}

@Suite struct FollowUpFilterTests {
    @Test func dropsSilenceAndEndsOnDonePhrases() {
        // From the turn log: Whisper heard "." in silence while Apple heard nothing.
        #expect(!FollowUpFilter.isRealSpeech(".", appleHeard: ""))
        #expect(!FollowUpFilter.isRealSpeech("Thank you.", appleHeard: ""))
        #expect(!FollowUpFilter.isRealSpeech("What?", appleHeard: ""))
        #expect(FollowUpFilter.isRealSpeech("So could you suggest me one?", appleHeard: "Suggest me"))
        #expect(FollowUpFilter.isRealSpeech("How do I export this video", appleHeard: ""))
        #expect(FollowUpFilter.isDone("No, I think I'm okay."))
        #expect(FollowUpFilter.isDone("That's all, thanks"))
        #expect(FollowUpFilter.isDone("stop"))
        #expect(!FollowUpFilter.isDone("No, what do I do on the search button?"))
        #expect(!FollowUpFilter.isDone("Stop the music and open Spotify settings for me please"))
    }
}

@Suite struct MultiScreenPointingTests {
    // Main display 1920x1080 at the origin; the laptop screen 1440x900 to its left (negative x), like a real setup.
    static let main = CapturedScreen(number: 2, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), hasMouse: false)
    static let laptop = CapturedScreen(number: 1, bounds: CGRect(x: -1440, y: 180, width: 1440, height: 900), hasMouse: true)
    static let ctx = ScreenContext(
        appName: "Finder", windowTitle: nil, displayBounds: laptop.bounds, cursor: .zero,
        elements: [
            ScreenElement(id: 1, role: "text", label: "Remote Control", frame: CGRect(x: 1700, y: 70, width: 110, height: 18), source: .text),
            ScreenElement(id: 2, role: "button", label: "Choose folder", frame: CGRect(x: 1600, y: 60, width: 100, height: 20), source: .accessibility),
            ScreenElement(id: 3, role: "text", label: "Safari", frame: CGRect(x: -800, y: 1000, width: 50, height: 16), source: .text),
        ],
        notes: [], screens: [laptop, main])

    @Test func pointsOnTheNamedScreen() {
        // y=73/1000*1080=79, x=920/1000*1920=1766 on screen 2 → inside "Remote Control".
        let r = Directives.parse("It's right there. [CIRCLE:73,920:Remote Control:screen2]", context: Self.ctx, mode: .normalizedYX)
        #expect(r.directives == [.show(.circle, Self.ctx.elements[0].frame, label: "Remote Control")])
        #expect(r.spoken == "It's right there.")
    }

    @Test func labelBeatsANearbyWrongElement() {
        // The point lands on "Choose folder", but the model said "Remote Control", which is 40 pt away: trust the label.
        let r = Directives.parse("[POINT:65,860:remote control:screen2]", context: Self.ctx, mode: .normalizedYX)
        #expect(r.directives.first == .show(.point, Self.ctx.elements[0].frame, label: "remote control"))
    }

    @Test func defaultScreenIsTheMouseScreen() {
        // No screen given → screen 1 (laptop): y=911 → 180+820=1000, x=444 → -1440+639=-801 → "Safari".
        let r = Directives.parse("[POINT:911,444:Safari]", context: Self.ctx, mode: .normalizedYX)
        #expect(r.directives.first == .show(.point, Self.ctx.elements[2].frame, label: "Safari"))
    }

    @Test func noSpaceBeforePunctuation() {
        #expect(Directives.parse("Click the markup button right up there in the toolbar . [POINT:28]", context: nil, mode: .normalizedYX).spoken
                == "Click the markup button right up there in the toolbar.")
        #expect(speakable("Right here , see ?") == "Right here, see?")
    }
}

@Suite struct IntentRuleTests {
    @Test func circlesOnlyWhenLocating() {
        for t in ["Where do I check my battery?", "show me the export button", "can you circle the save icon",
                  "I can't find the settings", "which button turns on remote control"] {
            #expect(CompanionIntent.wantsLocate(t), "\(t) should allow a circle")
        }
        for t in ["what's the difference between wifi and bluetooth?", "how do I make this better?", "Could you teach me how to code?",
                  "explain this derivation"] {
            #expect(!CompanionIntent.wantsLocate(t), "\(t) shouldn't circle")
        }
    }

    @Test func walkthroughsWhenExplaining() {
        for t in ["Explain this derivation to me", "walk me through question two", "can you solve question 2 step by step",
                  "help me understand this code"] {
            #expect(CompanionIntent.wantsWalkthrough(t), "\(t) should walk through")
        }
        #expect(!CompanionIntent.wantsWalkthrough("where's the wifi button"))
    }
}

@Suite struct GuideIntentTests {
    @Test func howToStartsAGuide() {
        for t in ["How do I insert an equation in Word?", "how can I connect my AirPods", "Show me how to create an API key",
                  "help me set up two-factor authentication"] {
            #expect(CompanionIntent.wantsGuide(t), "\(t) should be guided")
        }
        for t in ["Explain this derivation", "what's the weather", "walk me through this code"] {
            #expect(!CompanionIntent.wantsGuide(t), "\(t) shouldn't be guided")
        }
    }

    @Test func nextStepPhrases() {
        for t in ["next", "Okay, done.", "I did it", "what's next?", "and then"] { #expect(CompanionIntent.isNextStep(t), "\(t)") }
        for t in ["How do I insert an equation?", "next to the save button there's a menu, what is it?"] { #expect(!CompanionIntent.isNextStep(t), "\(t)") }
    }

    @Test func doneTag() {
        let r = Directives.parse("That's everything, you're all set! [DONE]", context: nil, mode: .normalizedYX)
        #expect(r.directives == [.done] && r.spoken == "That's everything, you're all set!")
    }
}
