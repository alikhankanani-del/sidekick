import AppKit
import ApplicationServices
import CoreGraphics
import IOKit.hid
import SidekickCore

/// Which keys you hold to talk (modifier-only holds, detected by the event tap).
enum HoldKeys: String, CaseIterable, Identifiable {
    case controlOption, rightOption, controlShift, optionCommand, fn
    var id: String { rawValue }
    var label: String {
        switch self {
        case .controlOption: return "⌃⌥  Control + Option"
        case .rightOption: return "Right ⌥ Option"
        case .controlShift: return "⌃⇧  Control + Shift"
        case .optionCommand: return "⌥⌘  Option + Command"
        case .fn: return "fn / 🌐 Globe"
        }
    }
    /// Short form for captions ("Hold ⌃⌥ and talk").
    var symbol: String {
        switch self {
        case .controlOption: return "⌃⌥"
        case .rightOption: return "right ⌥"
        case .controlShift: return "⌃⇧"
        case .optionCommand: return "⌥⌘"
        case .fn: return "fn"
        }
    }
    /// Spoken form for the welcome tour.
    var spoken: String {
        switch self {
        case .controlOption: return "Control and Option"
        case .rightOption: return "the right Option key"
        case .controlShift: return "Control and Shift"
        case .optionCommand: return "Option and Command"
        case .fn: return "the fn key"
        }
    }

    /// True when exactly these keys are down.
    func matches(_ flags: CGEventFlags) -> Bool {
        let all: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand, .maskSecondaryFn]
        let down = flags.intersection(all)
        switch self {
        case .controlOption: return down == [.maskControl, .maskAlternate]
        case .controlShift: return down == [.maskControl, .maskShift]
        case .optionCommand: return down == [.maskAlternate, .maskCommand]
        case .fn: return down == [.maskSecondaryFn]
        case .rightOption:
            // Device-specific bits: 0x40 is the right Option key, 0x20 the left one.
            return down == [.maskAlternate] && flags.rawValue & 0x40 != 0 && flags.rawValue & 0x20 == 0
        }
    }
}

/// Hold-to-talk on ⌃⌥ (modifiers only, like Clicky) and double-tap Control for the text box, detected with a
/// listen-only event tap. macOS allows the tap with either Accessibility or Input Monitoring; without both,
/// `start()` returns false and the ⌥Space hold (Carbon hotkey, no permission) remains available.
@MainActor
final class ModifierPushToTalk {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// The user pressed another key while holding ⌃⌥, i.e. they were using a normal shortcut.
    var onCancel: (() -> Void)?
    /// Control tapped twice quickly with nothing else pressed (HeyClicky's text-box gesture).
    var onDoubleControl: (() -> Void)?
    /// Option tapped twice quickly: the quick-tools drawer.
    var onDoubleOption: (() -> Void)?
    var onStopAll: (() -> Void)?
    private var optionTaps = DoubleTap(flag: .maskAlternate)
    /// Esc pressed anywhere (used to end hands-free listening). Listen-only: Esc still reaches the app.
    var onEscape: (() -> Void)?
    /// Any other key press or click by the user (true = click). Sidekick gets out of the way when they've moved on.
    var onUserInput: ((Bool) -> Void)?
    var keys: HoldKeys = .controlOption
    private var lastControlTap: Date?
    private var controlDown: Date?
    private var otherInputSinceControl = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var held = false
    private var engaged = false
    private var holdTimer: Timer?
    /// Short delay before listening, so quick ⌃⌥-shortcuts (e.g. ⌃⌥←) don't trigger it.
    private let engageDelay: TimeInterval = 0.22

    var isRunning: Bool { tap != nil }

    nonisolated static var hasPermission: Bool { CGPreflightListenEventAccess() }
    /// The tap also works when Sidekick is trusted for Accessibility, which users grant anyway for pointing.
    nonisolated static var canListen: Bool { CGPreflightListenEventAccess() || AXIsProcessTrusted() }
    /// IOHIDRequestAccess is what adds the app to the Input Monitoring list (the CG call alone often doesn't).
    nonisolated static func requestPermission() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        _ = CGRequestListenEventAccess()
    }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        // Never trigger the system prompt on our own; the user asks for it from Settings.
        guard Self.canListen else { return false }
        // Mouse and scroll events are included only so ⌃-click or ⌃-scroll never count as a double tap.
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
        let mask = types.reduce(0) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<ModifierPushToTalk>.fromOpaque(info).takeUnretainedValue()
            // Sidekick's own ⌘C/⌘V (reading a selection, writing where you are) must not cancel hold-to-talk.
            if event.getIntegerValueField(.eventSourceUserData) == FocusedText.syntheticMarker { return Unmanaged.passUnretained(event) }
            let flags = event.flags
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            // The tap's run loop source is on the main run loop, so this runs on the main thread.
            MainActor.assumeIsolated { me.handle(type: type, flags: flags, keyCode: keyCode) }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask), callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let s = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        source = s
        return true
    }

    func stop() {
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = tap { CFMachPortInvalidate(t) }
        tap = nil
        source = nil
        reset()
    }

    private func handle(type: CGEventType, flags: CGEventFlags, keyCode: Int64 = 0) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return
        }
        if type == .leftMouseDown || type == .rightMouseDown || type == .scrollWheel {
            optionTaps.interrupt()
            otherInputSinceControl = true
            lastControlTap = nil
            if type != .scrollWheel { onUserInput?(true) }
            return
        }
        if type == .keyDown {
            optionTaps.interrupt()
            if keyCode == 53, flags.contains(.maskCommand) { onStopAll?() }   // ⌘Esc, also when the hot key can't fire
            else if keyCode == 53 { onEscape?() } else if !held { onUserInput?(false) }
            otherInputSinceControl = true
            lastControlTap = nil
            if held && !engaged { reset() }               // ⌃⌥+key shortcut: not for us
            else if engaged { onCancel?(); reset() }
            return
        }
        trackDoubleControl(flags)
        if keys != .rightOption, optionTaps.track(flags) { onDoubleOption?() }
        let exact = keys.matches(flags)
        if exact && !held {
            held = true
            holdTimer = Timer.scheduledTimer(withTimeInterval: engageDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.held else { return }
                    self.engaged = true
                    self.onPress?()
                }
            }
        } else if !exact && held {
            let wasEngaged = engaged
            reset()
            if wasEngaged { onRelease?() }
        }
    }

    /// Two clean Control taps within 0.35 s (no other key or modifier, each tap short) open the text box.
    private func trackDoubleControl(_ flags: CGEventFlags) {
        let others: CGEventFlags = [.maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
        let onlyControl = flags.contains(.maskControl) && flags.intersection(others).isEmpty
        if onlyControl && controlDown == nil {
            controlDown = Date()
            otherInputSinceControl = false
        } else if !flags.contains(.maskControl), let down = controlDown {
            controlDown = nil
            guard !otherInputSinceControl, Date().timeIntervalSince(down) < 0.3 else { lastControlTap = nil; return }
            if let last = lastControlTap, Date().timeIntervalSince(last) < 0.35 {
                lastControlTap = nil
                onDoubleControl?()
            } else {
                lastControlTap = Date()
            }
        } else if !flags.intersection(others).isEmpty {
            otherInputSinceControl = true
            lastControlTap = nil
        }
    }

    private func reset() {
        holdTimer?.invalidate()
        holdTimer = nil
        held = false
        engaged = false
    }
}

/// Detects a clean double tap of one modifier key (nothing else pressed in between, each tap short).
struct DoubleTap {
    let flag: CGEventFlags
    private var down: Date?
    private var lastTap: Date?
    private var dirty = false

    init(flag: CGEventFlags) { self.flag = flag }

    /// Feed every flags change; returns true on the second tap.
    mutating func track(_ flags: CGEventFlags) -> Bool {
        let all: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
        let others = all.subtracting(flag)
        let alone = flags.contains(flag) && flags.intersection(others).isEmpty
        if alone && down == nil {
            down = Date()
            dirty = false
        } else if !flags.contains(flag), let d = down {
            down = nil
            guard !dirty, Date().timeIntervalSince(d) < 0.3 else { lastTap = nil; return false }
            if let last = lastTap, Date().timeIntervalSince(last) < 0.35 {
                lastTap = nil
                return true
            }
            lastTap = Date()
        } else if !flags.intersection(others).isEmpty {
            dirty = true
            lastTap = nil
        }
        return false
    }

    /// A key or click happened: the next tap starts over.
    mutating func interrupt() {
        dirty = true
        lastTap = nil
    }
}
