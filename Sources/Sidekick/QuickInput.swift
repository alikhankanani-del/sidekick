import AppKit
import SwiftUI

/// A small text box that appears by the cursor (double-tap Control), for typing instead of talking.
@MainActor
final class QuickInput {
    private let panel: QuickInputPanel
    private let model = QuickInputModel()
    var onSubmit: ((String) -> Void)?

    init() {
        panel = QuickInputPanel()
        panel.contentView = NSHostingView(rootView: QuickInputView(model: model))
        model.submit = { [weak self] text in
            self?.hide()
            self?.onSubmit?(text)
        }
        model.cancel = { [weak self] in self?.hide() }
        panel.onEscape = { [weak self] in self?.hide() }
    }

    func toggle() { panel.isVisible ? hide() : show() }

    func show() {
        let m = NSEvent.mouseLocation
        let size = NSSize(width: 320, height: 44)
        var origin = NSPoint(x: m.x + 14, y: m.y - size.height - 14)
        if let vf = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) })?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
            origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        model.text = ""
        panel.orderFrontRegardless()
        panel.makeKey()
        model.focusToken += 1
    }

    func hide() { panel.orderOut(nil) }
}

final class QuickInputPanel: NSPanel {
    var onEscape: (() -> Void)?
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 44), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .floating
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingShortcuts.handle(event, in: self) || super.performKeyEquivalent(with: event)
    }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func resignKey() {
        super.resignKey()
        orderOut(nil)   // clicking elsewhere dismisses it, like Spotlight
    }
}

@MainActor
final class QuickInputModel: ObservableObject {
    @Published var text = ""
    @Published var focusToken = 0
    var submit: ((String) -> Void)?
    var cancel: (() -> Void)?
}

struct QuickInputView: View {
    @ObservedObject var model: QuickInputModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Triangle().fill(companionAccent).frame(width: 9, height: 9).rotationEffect(.degrees(-45))
            TextField("Ask Sidekick…", text: $model.text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit {
                    let t = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { model.cancel?() } else { model.submit?(t) }
                }
        }
        .padding(.horizontal, 12)
        .frame(width: 320, height: 40)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.09).opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(companionAccent.opacity(0.6), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .onChange(of: model.focusToken) { focused = true }
    }
}
