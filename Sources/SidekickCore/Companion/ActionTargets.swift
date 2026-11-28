import AppKit
import ApplicationServices

/// Where on screen a tool call will act, so the companion's feedback matches the real action.
public enum ActionTarget {
    public enum Kind: Sendable { case click, type, keys, scroll, open }

    public struct Resolved: Sendable {
        public let kind: Kind
        /// Global screen points, origin top-left (nil when the action has no screen location).
        public let frame: CGRect?
        public let label: String
    }

    public static func resolve(tool: String, args: ToolArgs) -> Resolved? {
        switch tool {
        case "click":
            guard let x = args.optionalDouble("x"), let y = args.optionalDouble("y") else { return nil }
            return Resolved(kind: .click, frame: CGRect(x: x - 14, y: y - 14, width: 28, height: 28), label: "click")
        case "press_element":
            guard let id = args.optionalDouble("id"), let el = UIElementCache.shared.get(Int(id)) else { return nil }
            let label = AX.string(el, kAXTitleAttribute) ?? AX.string(el, kAXDescriptionAttribute) ?? "press"
            return Resolved(kind: .click, frame: AX.frame(el), label: label)
        case "type_text":
            return Resolved(kind: .type, frame: focusedElementFrame(), label: "typing")
        case "press_keys":
            return Resolved(kind: .keys, frame: focusedElementFrame(), label: args.optionalString("keys") ?? "keys")
        case "scroll":
            if let x = args.optionalDouble("x"), let y = args.optionalDouble("y") {
                return Resolved(kind: .scroll, frame: CGRect(x: x - 14, y: y - 14, width: 28, height: 28), label: "scroll")
            }
            return Resolved(kind: .scroll, frame: nil, label: "scroll")
        case "open_app", "open_url":
            return Resolved(kind: .open, frame: nil, label: args.optionalString("name") ?? args.optionalString("url") ?? "open")
        default:
            return nil
        }
    }

    /// The text field (or other element) that currently has keyboard focus, system-wide.
    static func focusedElementFrame() -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        guard let el = AX.attr(system, kAXFocusedUIElementAttribute), CFGetTypeID(el) == AXUIElementGetTypeID() else { return nil }
        guard let f = AX.frame(el as! AXUIElement), f.width > 1, f.height > 1, f.width < 3000 else { return nil }
        return f
    }
}
