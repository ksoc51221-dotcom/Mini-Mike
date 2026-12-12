import AppKit
import SwiftUI

// The work window of one task (Round 19 S3): the request, the live steps, the result with its cards, Stop, a held
// yes/no, and the routines with Cancel. A titled window of normal level, centred on the dock's screen (so its buttons
// are never under the strip or the pointer). A routines-only mode lists the routines when no task exists.
// The held card is a copy of the old window's card: fixed labels, No before Yes, the countdown only while it waits, no
// key can press either button, and its two buttons make the one existing call on the agents' store with the message id.
// Motion (motion.dev "layout" pattern, translated): the content fades and scales in from 0.96 (never from 0).

/// Where a window of Merlin's tasks goes: the visible frame of the screen that holds the dock (pure, for the tests).
enum TaskScreen {
    /// `dock`: the dock's screen frame (nil: unknown). `screens`: each screen's frame and visible frame, the menu-bar
    /// screen first. The screen whose frame holds the dock's centre wins, else the first screen.
    static func visible(for dock: NSRect?, screens: [(frame: NSRect, visible: NSRect)]) -> NSRect? {
        if let dock, let s = screens.first(where: { $0.frame.contains(NSPoint(x: dock.midX, y: dock.midY)) }) { return s.visible }
        return screens.first?.visible
    }

    static var live: [(frame: NSRect, visible: NSRect)] { NSScreen.screens.map { ($0.frame, $0.visibleFrame) } }

    /// A window of `size` centred on `visible`.
    static func centred(_ size: CGSize, in visible: NSRect) -> NSRect {
        let w = min(size.width, visible.width), h = min(size.height, visible.height)
        return NSRect(x: (visible.midX - w / 2).rounded(), y: (visible.midY - h / 2).rounded(), width: w, height: h)
    }
}

enum TaskWorkWindow {
    enum Key: Hashable { case task(UUID), routines }

    static let size = CGSize(width: 520, height: 600)
    static let minSize = NSSize(width: 420, height: 360)

    private static var panels: [Key: LibraryPanel] = [:]
    /// Each panel's close watcher, held strongly here (a window's delegate is weak); removed on close.
    private static var closers: [Key: Closer] = [:]

    /// Opens a task's window (or brings it forward). Never in the tests or pictures.
    static func open(_ id: UUID, tray: TaskTray, screen: NSRect? = nil) {
        let title = tray.items.first { $0.id == id }.map { String($0.job.task.prefix(60)) } ?? "Task"
        show(.task(id), title: title, screen: screen, onClose: { tray.seen(id) }) {
            TaskWorkView(id: id, tray: tray, bots: AgentBots.shared)
        }
    }

    /// The routines alone (the strip's Routines pill).
    static func openRoutines(screen: NSRect? = nil) {
        guard let bots = AgentBots.shared else { return }
        show(.routines, title: "Routines", screen: screen, onClose: {}) { TaskRoutinesView(schedules: bots.schedules) }
    }

    private static func show<V: View>(_ key: Key, title: String, screen: NSRect?, onClose: @escaping () -> Void,
                                      @ViewBuilder content: () -> V) {
        guard !DockAgents.harness else { return }
        if let p = panels[key] {
            NSApp.activate(ignoringOtherApps: true)
            p.makeKeyAndOrderFront(nil)
            return
        }
        let p = LibraryWindow.makePanel(ThemedRoot { content() }, size: size)
        p.title = title
        // After makePanel: a normal window (not floating), a small floor of its own, and our watcher as the delegate.
        p.level = .normal
        p.minSize = minSize
        let closer = Closer(key: key, onClose: onClose)
        closers[key] = closer
        p.delegate = closer
        if let visible = TaskScreen.visible(for: screen, screens: TaskScreen.live) {
            p.setFrame(TaskScreen.centred(p.frame.size, in: visible), display: false)
        } else {
            p.center()
        }
        panels[key] = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    /// The window closed: the task is seen (a finished circle goes; a running one stays). R7: the maps let go of the
    /// window and its watcher at once, so a reopen right after the close builds a new window that this close never
    /// clears; the two stay alive until the next turn (not freed inside their own close), when the delegate is reset.
    private final class Closer: NSObject, NSWindowDelegate {
        let key: Key
        let onClose: () -> Void
        init(key: Key, onClose: @escaping () -> Void) { self.key = key; self.onClose = onClose }

        func windowWillClose(_ notification: Notification) {
            onClose()
            let closing = notification.object as? NSWindow
            guard let closing, TaskWorkWindow.panels[key] === closing else { return }
            let window = TaskWorkWindow.panels.removeValue(forKey: key)
            let watcher = TaskWorkWindow.closers.removeValue(forKey: key)
            DispatchQueue.main.async {
                if window?.delegate === watcher { window?.delegate = nil }
                _ = watcher
            }
        }
    }
}

/// One task: its request, state, steps, result, Stop, a held yes/no and the routines.
struct TaskWorkView: View {
    let id: UUID
    @ObservedObject var tray: TaskTray
    let bots: AgentBots?
    @State private var shown = false

    var body: some View {
        Group {
            if let item = tray.items.first(where: { $0.id == id }) {
                content(item)
            } else {
                Text("This task is no longer in the list.")
                    .font(Font.geist(13)).foregroundStyle(Ink.onVariant)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Ink.lowest)
        .modifier(TaskArrival(shown: $shown))
    }

    private func content(_ item: TaskTray.Item) -> some View {
        let job = item.job
        return VStack(alignment: .leading, spacing: 14) {
            header(item)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TaskStepsList(job: job, active: item.isActive)
                    if !item.isActive { result(job) }
                    asking(item)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            if let bots { TaskRoutinesDisclosure(schedules: bots.schedules) }
            if item.isActive {
                HStack {
                    Spacer()
                    Button { tray.stop(id) } label: {
                        Text("Stop").font(Font.geist(12.5, .medium)).padding(.horizontal, 14).padding(.vertical, 5)
                            .background(Ink.high, in: Capsule())
                    }
                    .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onSurface)
                    .focusable(false)
                    .help("Stop this task")
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ item: TaskTray.Item) -> some View {
        let job = item.job
        let arc = AgentArcModel.of(phase: job.arcPhase, endedAt: job.ended, live: item.isActive && !Motion.still,
                                   reduceMotion: Motion.reduceMotion, small: true)
        return VStack(alignment: .leading, spacing: 8) {
            Text(job.task).font(Font.geist(16, .semibold)).foregroundStyle(Ink.onSurface)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ZStack {
                    if item.phase == .done {
                        TaskDoneSeal(size: 14, checkSize: 7, settled: job.ended) // R20 A2: the strip's green seal
                    } else {
                        AgentArcView(model: arc, palette: .standard, size: 12)
                        Image(systemName: Self.symbol(item.phase)).font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Self.tint(item.phase))
                    }
                }
                .frame(width: 20, height: 20)
                Text(Self.word(item.phase)).font(Font.geist(12, .medium)).foregroundStyle(Self.wordTint(item.phase))
                // The elapsed clock ticks once a second only while the task is active.
                if item.isActive {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(job.elapsedText(now: ctx.date)).font(Font.geist(12).monospacedDigit()).foregroundStyle(Ink.onVariant)
                    }
                } else {
                    Text(job.elapsedText()).font(Font.geist(12).monospacedDigit()).foregroundStyle(Ink.onVariant)
                }
            }
        }
    }

    @ViewBuilder private func result(_ job: AgentJobView) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(job.result ?? job.step).font(Font.geist(13)).lineSpacing(2).foregroundStyle(Ink.onSurface)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            ForEach(job.cards ?? []) { card in AgentCardView(card: card, open: nil) }
            if job.resultNote != nil {
                Button { tray.openResult(id) } label: {
                    Text("Open note").font(Font.geist(12, .medium)).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Ink.high, in: Capsule())
                }
                .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onSurface)
            }
        }
    }

    /// A held question of an unattended agent job shows its card here; any other question is a dialog on screen.
    @ViewBuilder private func asking(_ item: TaskTray.Item) -> some View {
        if let bots, let botID = item.job.botID {
            TaskHeldCard(bots: bots, job: item.job, botID: botID)
        } else if item.needsAnswer {
            TaskReplyCard(item: item, tray: tray) // R20 A4: Merlin's question, its choices and the owner's reply field
        } else if item.phase == .asking {
            Text("Merlin asks in a dialog on your screen.").font(Font.geist(12.5)).foregroundStyle(Ink.onVariant)
        }
    }

    static func word(_ phase: TaskTray.Phase) -> String {
        switch phase {
        case .queued: return "Waiting for a free agent"
        case .running: return "Working"
        case .asking: return "Needs you"
        case .done: return "Done"
        case .declined: return "Not done: you said no"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        }
    }

    static func symbol(_ phase: TaskTray.Phase) -> String {
        switch phase {
        case .queued: return "clock"
        case .running: return "ellipsis"
        case .asking: return "questionmark"
        case .done: return "checkmark"
        case .declined: return "xmark"
        case .failed: return "exclamationmark"
        case .stopped: return "stop.fill"
        }
    }

    static func tint(_ phase: TaskTray.Phase) -> Color {
        switch phase {
        case .asking: return AgentArcStyle.amber
        case .failed: return AgentArcStyle.failRed
        case .done: return AgentArcStyle.doneGreen
        case .declined: return AgentArcStyle.endGrey
        default: return Ink.onVariant
        }
    }

    /// R20 A2: the header's state word takes the state colour where it has one (needs you, done, failed).
    static func wordTint(_ phase: TaskTray.Phase) -> Color {
        switch phase {
        case .asking, .done, .failed: return tint(phase)
        default: return Ink.onVariant
        }
    }
}

/// Round 20 (A4, F5): Merlin's question waits here with no time limit while the circle exists. The typed words are the
/// owner's own; a choice button sends its label marked as picked from Merlin's choices (model text, never own words).
/// It answers no yes dialog: the reply starts the follow-up run in the same circle (`TaskTray.reply`).
private struct TaskReplyCard: View {
    let item: TaskTray.Item
    @ObservedObject var tray: TaskTray
    @State private var words = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Merlin asks").font(Font.geist(11.5, .medium)).foregroundStyle(AgentArcStyle.amber)
            Text(item.job.result ?? item.job.step).font(Font.geist(13)).foregroundStyle(Ink.onSurface)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let choices = item.job.choices, !choices.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(choices.prefix(AgentRequest.maxChoices).enumerated()), id: \.offset) { _, label in
                        Button { tray.reply(item.id, label, picked: true) } label: {
                            Text(label).font(Font.geist(12, .medium)).lineLimit(1)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Ink.high, in: Capsule())
                        }
                        .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onSurface)
                        .focusable(false)
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Your reply", text: $words)
                    .textFieldStyle(.roundedBorder).font(Font.geist(12.5))
                    .onSubmit(send)
                Button(action: send) {
                    Text("Send").font(Font.geist(12, .medium)).padding(.horizontal, 12).padding(.vertical, 4)
                        .background(Ink.high, in: Capsule())
                }
                .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onSurface)
                .focusable(false)
                .disabled(words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(Ink.low, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func send() {
        let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        words = ""
        tray.reply(item.id, t, picked: false)
    }
}

/// The content fades and scales in from 0.96 (Reduce Motion: a fade only; pictures: at once).
private struct TaskArrival: ViewModifier {
    @Binding var shown: Bool
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || Motion.reduceMotion ? 1 : 0.96)
            .onAppear {
                guard !Motion.still else { shown = true; return }
                withAnimation(Motion.reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25).delay(0.08)) { shown = true }
            }
    }
}

/// The steps, oldest first, the current one last; a new one slides in and the list follows it.
private struct TaskStepsList: View {
    let job: AgentJobView
    let active: Bool

    var body: some View {
        let steps = job.steps ?? (job.step.isEmpty ? [] : [job.step])
        ScrollViewReader { reader in
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, line in
                    Text(line).font(Font.geist(12.5)).foregroundStyle(i == steps.count - 1 && active ? Ink.onSurface : Ink.onVariant)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                        .id(i)
                }
            }
            .animation(Motion.still ? nil : .snappy(duration: 0.25), value: steps.count)
            .onChange(of: steps.count) { _, n in
                guard n > 0 else { return }
                if Motion.still { reader.scrollTo(n - 1) } else { withAnimation(.snappy(duration: 0.25)) { reader.scrollTo(n - 1) } }
            }
        }
    }
}

/// The held question of this job: a copy of the old window's card (the same fields, the same fixed labels, No first,
/// the countdown only while it waits). Neither button takes the keyboard focus, and neither has a key.
private struct TaskHeldCard: View {
    @ObservedObject var bots: AgentBots
    let job: AgentJobView
    let botID: UUID

    var body: some View {
        if let m = bots.chats[botID]?.first(where: { $0.jobID == job.id && $0.approval != nil && $0.approval?.outcome == nil
                                                   && bots.isLive($0.id) }),
           let a = m.approval {
            card(m, a)
        }
    }

    private func card(_ m: AgentMessage, _ a: AgentApproval) -> some View {
        let live = bots.isLive(m.id) && a.outcome == nil
        let bot = bots.bots.first { $0.id == botID }
        return HStack(alignment: .top, spacing: 10) {
            if let bot { AgentMark(bot: bot, job: nil, size: 24).padding(.top, 2) }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: live ? "hand.raised.fill" : "xmark").font(.system(size: 10, weight: .semibold))
                    Text(live ? "Waiting for your yes" : "Expired").font(Font.geist(11, .medium))
                    Spacer(minLength: 8)
                    if live {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let left = max(0, Int(a.deadline.timeIntervalSince(ctx.date).rounded(.up)))
                            Text(String(format: "%d:%02d left", left / 60, left % 60))
                                .font(Font.geist(11).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                    }
                }
                .foregroundStyle(live ? Color.orange : Ink.onVariant)
                Text(a.title).font(Font.geist(14, .semibold)).foregroundStyle(live ? Ink.onSurface : Ink.onVariant)
                    .fixedSize(horizontal: false, vertical: true)
                if !a.detail.isEmpty {
                    // While it waits, all of it shows (the yes covers exactly what is here).
                    Text(a.detail).font(Font.geist(12.5)).lineSpacing(1.5).foregroundStyle(Ink.onVariant)
                        .lineLimit(live ? nil : 3).fixedSize(horizontal: false, vertical: live).textSelection(.enabled)
                }
                if live, let more = a.details, !more.isEmpty {
                    ScrollView {
                        Text(more).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Ink.onSurface)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    .frame(maxHeight: 180)
                    .background(Ink.high.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                if let w = a.warning, live { Text(w).font(Font.geist(11.5)).foregroundStyle(Color.orange) }
                if let r = a.rule { AgentRuleTag(text: r) }
                if live {
                    HStack(spacing: 8) {
                        // No key answers it: only a click (like the dialog, where no key can say yes).
                        Button { bots.answer(m.id, yes: false) } label: {
                            Text("Don't allow").font(Font.geist(12.5, .medium)).padding(.horizontal, 12).padding(.vertical, 5)
                                .background(Ink.high, in: Capsule())
                        }
                        .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onSurface)
                        .focusable(false)
                        Button { bots.answer(m.id, yes: true) } label: {
                            Text("Allow").font(Font.geist(12.5, .semibold)).padding(.horizontal, 14).padding(.vertical, 5)
                                .background(Ink.accent, in: Capsule())
                        }
                        .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onAccent)
                        .focusable(false)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(live ? Color.orange.opacity(0.5) : Ink.outline.opacity(0.14), lineWidth: 1))
            .frame(maxWidth: 540, alignment: .leading)
            .animation(AgentMotion.arriveOrFade, value: live)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(live ? "Waiting for your yes" : "Expired"): \(a.title)")
    }
}

/// "Routines (n)" in a task's window: the list folds open.
private struct TaskRoutinesDisclosure: View {
    @ObservedObject var schedules: AgentScheduleStore
    @State private var open = false

    var body: some View {
        if !schedules.schedules.isEmpty {
            DisclosureGroup(isExpanded: $open) {
                TaskRoutinesList(schedules: schedules).padding(.top, 6)
            } label: {
                Text("Routines (\(schedules.schedules.count))").font(Font.geist(12.5, .medium)).foregroundStyle(Ink.onSurface)
            }
        }
    }
}

/// The routines-only window (the strip's pill): every routine, with Cancel.
struct TaskRoutinesView: View {
    @ObservedObject var schedules: AgentScheduleStore
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Routines").font(Font.geist(16, .semibold)).foregroundStyle(Ink.onSurface)
            ScrollView { TaskRoutinesList(schedules: schedules) }
            Text("No routine runs from 04:00 to 12:00.").font(Font.geist(10.5)).foregroundStyle(Ink.onVariant)
        }
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Ink.lowest)
        .modifier(TaskArrival(shown: $shown))
    }
}

/// Each routine: its task, when, and Cancel (or Remove when it no longer runs). Cancel is the store's own cancel by id.
private struct TaskRoutinesList: View {
    @ObservedObject var schedules: AgentScheduleStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if schedules.schedules.isEmpty {
                Text("No routines.").font(Font.geist(12)).foregroundStyle(Ink.onVariant)
            }
            ForEach(schedules.schedules) { s in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(s.task).font(Font.geist(12.5, .medium)).foregroundStyle(s.active ? Ink.onSurface : Ink.onVariant)
                            .lineLimit(2).help(s.task)
                        Spacer(minLength: 4)
                        Button { withAnimation(AgentMotion.arriveOrFade) { _ = schedules.cancel(s.id) } } label: {
                            Text(s.active ? "Cancel" : "Remove").font(Font.geist(11, .medium)).padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Ink.high, in: Capsule())
                        }
                        .buttonStyle(AgentPressStyle()).foregroundStyle(Ink.onSurface)
                        .focusable(false)
                        .help(s.active ? "Stop this routine" : "Remove it from the list")
                    }
                    Text(s.when.label()).font(Font.geist(11)).foregroundStyle(Ink.onVariant).lineLimit(2)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Ink.high.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}
