import AppKit
import SidekickCore
import SwiftUI

/// The top-right hub: just Atticus's orb while Sidekick works. Hovering opens it halfway (the task it's doing now
/// and usage); clicking opens it fully (every task, updates, usage). Drag the orb and throw it at a screen edge to
/// put it away once the work is done. It pops up only while there is something to show.
@MainActor
final class HubModel: ObservableObject {
    enum Level { case orb, semi, full }
    @Published var level: Level = .orb
    /// A short line from Sidekick itself (instant commands, the companion's own actions).
    @Published var flash: String?
    @Published var updates: [(id: UUID, at: Date, text: String)] = []
    @Published var dragging = false
}

final class HubPanel: NSPanel {
    private weak var manager: AgentTaskManager?
    let model = HubModel()
    private var hosting: NSHostingView<AnyView>!
    private var hoverTimer: Timer?
    private var flashTimer: Timer?
    private var hideTimer: Timer?
    private var size = NSSize(width: 48, height: 48)
    /// Thrown away: stays hidden until something new happens (a new task or a question).
    private var dismissed = false
    private var seenTasks: Set<UUID> = []
    private var outside: Date?
    private var drag: (mouse: CGPoint, origin: CGPoint, samples: [(CGPoint, TimeInterval)])?

    @MainActor init(manager: AgentTaskManager) {
        self.manager = manager
        super.init(contentRect: NSRect(x: 0, y: 0, width: 48, height: 48), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        hosting = NSHostingView(rootView: AnyView(HubView(manager: manager, model: model, panel: nil)))
        hosting.sizingOptions = [.intrinsicContentSize]   // measured for `resize`; the panel pins itself to the corner
        contentView = hosting
        hosting.rootView = AnyView(HubView(manager: manager, model: model, panel: self))
    }

    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingShortcuts.handle(event, in: self) || super.performKeyEquivalent(with: event)
    }

    @MainActor private var waiting: Bool { manager?.tasks.contains { $0.status == .needsApproval } == true }

    /// Something worth showing: an agent working or waiting, one that just finished, or a fresh flash.
    @MainActor private var hasNews: Bool {
        guard let manager else { return false }
        if waiting { return true }
        if dismissed { return false }
        return model.flash != nil || manager.tasks.contains { $0.isActive || ($0.finishedAt.map { Date().timeIntervalSince($0) < 45 } ?? false) }
    }

    @MainActor func refresh() {
        // A new task or a question brings a thrown-away hub back.
        let ids = Set(manager?.tasks.map(\.id) ?? [])
        if !ids.subtracting(seenTasks).isEmpty || waiting { dismissed = false }
        seenTasks = ids
        let active = manager?.tasks.contains { $0.isActive } == true || model.flash != nil
        Orb.hub.set(waiting ? "connecting" : active ? "working" : "breathing")
        if waiting, model.level == .orb { setLevel(.semi) }
        if hasNews || model.level != .orb {
            hideTimer?.invalidate(); hideTimer = nil
            resize()
            if !isVisible { alphaValue = 1; place(); orderFrontRegardless() }
            startHoverWatch()
        } else if isVisible, hideTimer == nil, !model.dragging {
            hideTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.hasNews, self.model.level == .orb else { self?.hideTimer = nil; return }
                    NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.animator().alphaValue = 0 }) {
                        MainActor.assumeIsolated { if !self.hasNews && self.model.level == .orb { self.orderOut(nil) } }
                    }
                    self.hideTimer = nil
                    self.hoverTimer?.invalidate(); self.hoverTimer = nil
                }
            }
        }
    }

    @MainActor func setLevel(_ level: HubModel.Level) {
        guard level != model.level else { return }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { model.level = level }
        resize()
    }

    /// Opened from elsewhere (the notch): straight to the full view.
    @MainActor func showFull() {
        dismissed = false
        if !isVisible { alphaValue = 1; place(); orderFrontRegardless() }
        setLevel(.full)
        startHoverWatch()
    }

    /// A click on the orb or the half-open view opens it fully (and back).
    @MainActor func toggleFull() { setLevel(model.level == .full ? .semi : .full) }

    /// A one-off line ("Opening YouTube"), shown when the hub is open and kept under Updates.
    @MainActor func flash(_ text: String, seconds: Double = 3.5) {
        model.flash = text
        note(text)
        flashTimer?.invalidate()
        flashTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.flash = nil; self?.refresh() }
        }
        refresh()
    }

    @MainActor func note(_ text: String) {
        model.updates.insert((UUID(), Date(), text), at: 0)
        if model.updates.count > 6 { model.updates.removeLast(model.updates.count - 6) }
    }

    /// Hovering opens the hub halfway; leaving for a moment folds it back to the orb.
    @MainActor private func startHoverWatch() {
        guard hoverTimer == nil else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, !self.model.dragging else { return }
                if !self.hasNews, self.model.level == .orb, self.hideTimer == nil { self.refresh() }   // a finished task ages out
                let inside = self.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation)
                if inside {
                    self.outside = nil
                    if self.model.level == .orb { self.setLevel(.semi) }
                } else if self.model.level != .orb, !self.waiting {
                    if self.outside == nil { self.outside = Date() }
                    if Date().timeIntervalSince(self.outside!) > 0.35 { self.outside = nil; self.setLevel(.orb); self.refresh() }
                }
            }
        }
    }

    @MainActor func mouseInside() -> Bool { isVisible && frame.contains(NSEvent.mouseLocation) }

    // MARK: Drag and throw

    @MainActor func dragChanged() {
        let m = NSEvent.mouseLocation
        if drag == nil {
            drag = (m, frame.origin, [])
            model.dragging = true
            if model.level != .orb { withAnimation(.easeOut(duration: 0.15)) { model.level = .orb }; resize() }
        }
        guard var d = drag else { return }
        d.samples.append((m, ProcessInfo.processInfo.systemUptime))
        if d.samples.count > 6 { d.samples.removeFirst() }
        drag = d
        setFrameOrigin(NSPoint(x: d.origin.x + m.x - d.mouse.x, y: d.origin.y + m.y - d.mouse.y))
    }

    /// Thrown fast or dropped at a screen edge: it flies off that way and is put away. Otherwise it springs home.
    @MainActor func dragEnded() {
        guard let d = drag else { return }
        drag = nil
        model.dragging = false
        let vf = (screen ?? NSScreen.screens.first)?.frame ?? .zero
        var v = CGVector(dx: 0, dy: 0)
        if let a = d.samples.first, let b = d.samples.last, b.1 > a.1 { v = CGVector(dx: (b.0.x - a.0.x) / (b.1 - a.1), dy: (b.0.y - a.0.y) / (b.1 - a.1)) }
        let f = frame
        let speed = hypot(v.dx, v.dy)
        // Dragged partly off the screen (home sits inside it, so a plain click at home never counts).
        let nearEdge = !vf.contains(f)
        let projected = CGPoint(x: f.midX + v.dx * 0.25, y: f.midY + v.dy * 0.25)
        let thrownOut = speed > 900 && !vf.insetBy(dx: 40, dy: 40).contains(projected)
        if nearEdge || thrownOut {
            // Fly on in the throw's direction (or straight out of the nearest edge) and fade.
            var dir = speed > 200 ? CGVector(dx: v.dx / speed, dy: v.dy / speed) : CGVector(dx: f.midX < vf.midX ? -1 : 1, dy: 0)
            if speed <= 200, f.maxY > vf.maxY - 30 { dir = CGVector(dx: 0, dy: 1) }
            let target = f.offsetBy(dx: dir.dx * 400, dy: dir.dy * 400)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                self.animator().setFrame(target, display: true)
                self.animator().alphaValue = 0
            }) {
                MainActor.assumeIsolated { self.putAway() }
            }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.32
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.3, 0.4, 1)
                self.animator().setFrame(self.home, display: true)
            }
        }
    }

    /// Thrown away: finished tasks are cleared; running ones keep going quietly until something needs the user.
    @MainActor private func putAway() {
        orderOut(nil)
        alphaValue = 1
        dismissed = true
        model.level = .orb
        manager?.tasks.filter { !$0.isActive && $0.status != .needsApproval }.forEach { manager?.remove($0) }
        hoverTimer?.invalidate(); hoverTimer = nil
        place()
    }

    // MARK: Size and place

    @MainActor private func fit(_ s: CGSize) {
        if s.width > 0, s.height > 0 { size = NSSize(width: ceil(s.width), height: ceil(s.height)) }
        if drag == nil { place() }
    }

    /// Sizes the panel to its content (after SwiftUI has laid out this change).
    @MainActor func resize() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hosting.layoutSubtreeIfNeeded()
                self.fit(self.hosting.fittingSize)
            }
        }
    }

    /// Pinned under the menu bar at the top right of the main display.
    @MainActor private var home: NSRect {
        let vf = NSScreen.screens.first?.visibleFrame ?? .zero
        return NSRect(x: vf.maxX - size.width - 10, y: vf.maxY - size.height - 8, width: size.width, height: size.height)
    }

    @MainActor private func place() { setFrame(home, display: true) }
}

struct HubView: View {
    @ObservedObject var manager: AgentTaskManager
    @ObservedObject var model: HubModel
    weak var panel: HubPanel?
    @ObservedObject private var usage = UsageMeter.shared

    var body: some View {
        content
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        switch model.level {
        case .orb:
            orb.transition(.scale(scale: 0.7, anchor: .topTrailing).combined(with: .opacity))
        case .semi:
            semi.transition(.scale(scale: 0.5, anchor: .topTrailing).combined(with: .opacity))
        case .full:
            expanded.transition(.scale(scale: 0.8, anchor: .topTrailing).combined(with: .opacity))
        }
    }

    private var current: AgentTask? { manager.tasks.first { $0.status == .needsApproval } ?? manager.tasks.first { $0.isActive } }

    private var caption: String {
        if let t = manager.tasks.first(where: { $0.status == .needsApproval }) { return t.pendingApproval?.reason ?? "Waiting for you" }
        if let flash = model.flash { return flash }
        if let t = current { return t.now.isEmpty ? "Working on it" : t.now }
        if let t = manager.tasks.first {
            let first = t.result.split(whereSeparator: { ".!?\n".contains($0) }).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return (t.status == .done ? "Done" : "Stopped") + (first.isEmpty ? ": \(t.title)" : ": \(first)")
        }
        return "Ready"
    }

    // MARK: The orb alone (drag it, throw it at an edge to put it away; click to open fully)

    private var orb: some View {
        ZStack(alignment: .topTrailing) {
            OrbRepresentable(orb: Orb.hub).frame(width: 30, height: 30)
                .padding(7)
                .background(Circle().fill(Color(white: 0.06).opacity(0.94)))
                .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 0.8))
            let running = manager.tasks.filter(\.isActive).count
            if manager.tasks.contains(where: { $0.status == .needsApproval }) {
                Circle().fill(Color.orange).frame(width: 9, height: 9).overlay(Circle().stroke(.black, lineWidth: 1.5))
            } else if running > 1 {
                Text("\(running)").font(.system(size: 9, weight: .bold)).foregroundColor(.black)
                    .padding(.horizontal, 4).padding(.vertical, 1).background(Capsule().fill(.white))
            }
        }
        .scaleEffect(model.dragging ? 1.12 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: model.dragging)
        .padding(3)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { _ in panel?.dragChanged() }
            .onEnded { _ in panel?.dragEnded() })
        .onTapGesture { panel?.toggleFull() }
        .help("Hover for what it's doing, click for everything. Drag it to a screen edge to put it away.")
    }

    // MARK: Half open: the task it's doing now, and usage

    private var semi: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                OrbRepresentable(orb: Orb.hub).frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(current?.title ?? manager.tasks.first?.title ?? "Sidekick")
                        .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    TypedLine(text: caption, font: .system(size: 11.5), lines: 2).foregroundColor(.white.opacity(0.7))
                }
                Spacer(minLength: 0)
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: caption)
            if let t = manager.tasks.first(where: { $0.status == .needsApproval }), let req = t.pendingApproval {
                VStack(alignment: .leading, spacing: 6) {
                    Text(req.summary).font(.system(size: 10.5, design: .monospaced)).foregroundColor(.white.opacity(0.7)).lineLimit(3)
                    HStack {
                        Button("Not now") { t.answer(false) }.controlSize(.small)
                        Button("Allow") { t.answer(true) }.controlSize(.small).buttonStyle(.borderedProminent).tint(companionAccent)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(companionAccent.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 10)).foregroundColor(.white.opacity(0.45))
                Text("\(UsageMeter.money(usage.todayCost)) today · \(usage.todayAsks + usage.todayAgentRuns) runs")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundColor(.white.opacity(0.55))
                if let status = usage.limitStatus {
                    Circle().fill(status == "allowed" ? Color.green : Color.orange).frame(width: 5, height: 5)
                }
                Spacer(minLength: 4)
                Text("Click for more").font(.system(size: 10)).foregroundColor(.white.opacity(0.35))
            }
        }
        .padding(11)
        .frame(width: 290, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.07).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.15), lineWidth: 0.8))
        .contentShape(Rectangle())
        .onTapGesture { panel?.toggleFull() }
        .padding(2)
    }

    // MARK: Expanded: agents, updates, usage

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                OrbRepresentable(orb: Orb.hub).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sidekick").font(.system(size: 13, weight: .semibold))
                    Text(caption).font(.system(size: 11)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if !manager.tasks.isEmpty {
                ForEach(manager.tasks) { task in
                    HubTaskRow(task: task, onClose: { manager.remove(task) })
                }
            }
            if !model.updates.isEmpty {
                section("Updates") {
                    ForEach(model.updates.prefix(4), id: \.id) { u in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(u.text).font(.system(size: 11.5)).foregroundColor(.white.opacity(0.8)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(u.at, style: .time).font(.system(size: 10)).foregroundColor(.white.opacity(0.35))
                        }
                    }
                }
            }
            section("Usage today") {
                HStack(spacing: 14) {
                    stat(UsageMeter.money(usage.todayCost), "of plan usage")
                    stat("\(usage.todayAsks)", usage.todayAsks == 1 ? "ask" : "asks")
                    stat("\(usage.todayAgentRuns)", usage.todayAgentRuns == 1 ? "agent run" : "agent runs")
                }
                if let last = usage.lastCost {
                    Text("Last one ≈ \(UsageMeter.money(last)) at API list prices. Your Claude plan isn't charged per ask.")
                        .font(.system(size: 10)).foregroundColor(.white.opacity(0.4)).fixedSize(horizontal: false, vertical: true)
                }
                if let status = usage.limitStatus {
                    HStack(spacing: 5) {
                        Circle().fill(status == "allowed" ? Color.green : Color.orange).frame(width: 6, height: 6)
                        Text(limitLine(status)).font(.system(size: 10.5)).foregroundColor(.white.opacity(0.6))
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.07).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(0.15), lineWidth: 0.8))
        .padding(2)
    }

    private func limitLine(_ status: String) -> String {
        let kind = (usage.limitKind ?? "").replacingOccurrences(of: "_", with: "-")
        let name = kind.isEmpty ? "Plan limit" : kind.prefix(1).uppercased() + kind.dropFirst() + " limit"
        let ok = status == "allowed" ? "OK" : "nearly used up"
        guard let r = usage.limitResets else { return "\(name): \(ok)" }
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = Calendar.current.isDateInToday(r) ? .none : .short
        return "\(name): \(ok) · resets \(f.string(from: r))"
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ body: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white.opacity(0.38)).tracking(0.6)
            body()
        }
        .padding(.top, 2)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit())
            Text(label).font(.system(size: 10)).foregroundColor(.white.opacity(0.45))
        }
    }
}

/// One agent in the expanded hub: live caption, recent steps, a question to answer, the result and a follow-up box.
struct HubTaskRow: View {
    @ObservedObject var task: AgentTask
    let onClose: () -> Void
    @StateObject private var followUp = Local("")
    @StateObject private var open = Local(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                statusIcon.frame(width: 14)
                Text(task.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 4)
                if task.isActive {
                    Button { task.stop() } label: { Image(systemName: "stop.fill").font(.system(size: 9)) }
                        .buttonStyle(.plain).foregroundColor(.white.opacity(0.6)).help("Stop")
                }
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundColor(.white.opacity(0.5)).help("Dismiss")
            }
            if task.isActive || task.status == .needsApproval {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(task.steps.suffix(4).enumerated()), id: \.offset) { i, step in
                        let latest = i == min(task.steps.count, 4) - 1
                        HStack(spacing: 6) {
                            Circle().fill(latest ? companionAccent : .white.opacity(0.25)).frame(width: 4, height: 4)
                            Text(step + (latest && task.status == .running ? "…" : ""))
                                .font(.system(size: 11.5)).foregroundColor(.white.opacity(latest ? 0.9 : 0.45)).lineLimit(1)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.2), value: task.steps.count)
            }
            if let req = task.pendingApproval {
                VStack(alignment: .leading, spacing: 6) {
                    Text(req.reason).font(.system(size: 12, weight: .semibold))
                    Text(req.summary).font(.system(size: 10.5, design: .monospaced)).foregroundColor(.white.opacity(0.7)).lineLimit(4)
                    HStack {
                        Button("Not now") { task.answer(false) }.controlSize(.small)
                        Button("Allow") { task.answer(true) }.controlSize(.small).buttonStyle(.borderedProminent).tint(companionAccent)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(companionAccent.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            }
            if !task.result.isEmpty {
                Text(task.result)
                    .font(.system(size: 12)).foregroundColor(.white.opacity(0.88))
                    .lineLimit(open.value ? 40 : 4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { open.value.toggle() }
                if !task.isActive {
                    HStack(spacing: 6) {
                        TextField("Follow up…", text: $followUp.value).textFieldStyle(.plain).font(.system(size: 12)).onSubmit(send)
                        Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 15)) }
                            .buttonStyle(.plain).foregroundColor(companionAccent)
                            .disabled(followUp.value.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                }
            }
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                Text("\(task.brainName) · \(task.steps.count) step\(task.steps.count == 1 ? "" : "s") · \(OrbStatus.format((task.finishedAt ?? ctx.date).timeIntervalSince(task.started)))")
                    .font(.system(size: 10).monospacedDigit()).foregroundColor(.white.opacity(0.35)).lineLimit(1)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(0.05)))
    }

    @ViewBuilder private var statusIcon: some View {
        switch task.status {
        case .running: Circle().fill(companionAccent).frame(width: 6, height: 6).frame(width: 11)
        case .needsApproval: Image(systemName: "hand.raised.fill").font(.system(size: 10)).foregroundColor(companionAccent)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundColor(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundColor(.orange)
        case .stopped: Image(systemName: "stop.circle").font(.system(size: 11)).foregroundColor(.white.opacity(0.5))
        }
    }

    private func send() {
        let t = followUp.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        followUp.value = ""
        task.send(t)
    }
}
