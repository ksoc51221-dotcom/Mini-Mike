import AppKit
import Combine
import SwiftUI

// The task strip (Round 19 S3): a row of small circles at the top right of the dock's screen, one per task in the tray.
// The cog on the dock (or the ambient orb) opens it; it stays until the cog is clicked again, or it closes when the
// last circle is clicked away. A click on a circle only opens that task's work window.
// The ambient orb: while one task or more is active, the strip shows by itself, collapsed to one 30 pt arc orb at the
// top right; it hides when no task is active, and on a full-screen Space.
// The panel never takes the keyboard and never activates Merlin (a non-activating panel that cannot be key).
// Motion: the circle arrival follows motion.dev's "Transitions" spring (type "spring", default bounce 0.25; its own
// example is visualDuration 0.5, bounce 0.25): a 0.35 s spring with bounce 0.25, from scale 0.9 and opacity 0 (never
// from 0). Reduce Motion: a 0.12 s fade only.

final class TaskStrip: ObservableObject {
    static let shared = TaskStrip()

    /// The panel is on screen (the orb or the strip). The circles' arcs move only while it is.
    @Published private(set) var shown = false
    /// The strip is open (the cog or the orb opened it); false: the orb, or nothing.
    @Published private(set) var expanded = false

    enum Mode: Equatable { case hidden, orb, strip }

    /// What shows (pure): an open strip always (the owner asked for it); else the orb while a task is active, but never
    /// on a full-screen Space.
    static func mode(expanded: Bool, active: Int, fullScreen: Bool) -> Mode {
        if expanded { return .strip }
        return active > 0 && !fullScreen ? .orb : .hidden
    }

    // MARK: Layout (pure)

    /// Room on the left of the circles for a hover label (`EdgeAgentLabel`: 170 pt of text plus its padding and a gap).
    static let labelRoom: CGFloat = 190
    /// Room on every side for the arc and its glow.
    static let glowInset: CGFloat = 10
    /// The circles' distance from the visible frame's right and top edges.
    static let margin: CGFloat = 12
    static let perRow = 8
    static let emptyWidth: CGFloat = 96
    static let pillHeight: CGFloat = 22

    /// The panel's frame for `count` circles on a screen's `visible` frame (below the menu bar and the notch), with
    /// label room on the left, glow room on every side, and a row for the Routines pill when `routines`.
    static func frame(count: Int, visible: NSRect, routines: Bool = false) -> NSRect {
        let d = AgentArcStyle.stripCircle, gap = AgentArcStyle.stripSpacing
        let rows = max(1, Int((Double(count) / Double(perRow)).rounded(.up)))
        let cols = min(count, perRow)
        let circles = cols == 0 ? emptyWidth : CGFloat(cols) * d + CGFloat(cols - 1) * gap
        let content = CGFloat(rows) * d + CGFloat(rows - 1) * gap + (routines ? gap + pillHeight : 0)
        let w = labelRoom + circles + 2 * glowInset, h = content + 2 * glowInset
        let right = visible.maxX - margin + glowInset, top = visible.maxY - margin + glowInset
        return NSRect(x: right - w, y: top - h, width: w, height: h)
    }

    // MARK: The app's strip

    private var tray: TaskTray?
    private var panel: FloatingPanel?
    private var dock: NSRect?
    private var fullScreen = false
    private var lastCount = 0
    private var started = false
    private var watches: [AnyCancellable] = []
    private var observers: [NSObjectProtocol] = []

    /// Watches the tray (the orb shows by itself). Once, on main; nothing in the tests or pictures.
    func start() {
        guard !started, !DockAgents.harness, let tray = TaskTray.live() else { return }
        started = true
        self.tray = tray
        // objectWillChange fires before the change: read the tray on the next main turn.
        watches.append(tray.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.sync() })
        if let schedules = AgentBots.shared?.schedules {
            watches.append(schedules.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.sync() })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            // The window list follows the Space a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.spaceChanged() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.sync() })
        sync()
    }

    /// The cog: opens or closes the strip on the dock's screen (`dock`: that screen's frame; nil: the menu-bar screen).
    func toggle(on dock: NSRect?) {
        guard !DockAgents.harness else { return }
        start()
        if let dock { self.dock = dock }
        expanded.toggle()
        sync()
    }

    /// The orb: opens the strip.
    func openFromOrb() {
        expanded = true
        sync()
    }

    private func spaceChanged() {
        fullScreen = Self.isFullScreen(Self.liveWindows(), screens: NSScreen.screens.map(\.frame.size))
        if fullScreen { expanded = false } // never left over a full-screen video after a Space change
        sync()
    }

    private func sync() {
        guard let tray else { return }
        let count = tray.items.count
        if expanded, count == 0, lastCount > 0 { expanded = false } // the last circle was clicked away
        lastCount = count
        let mode = Self.mode(expanded: expanded, active: tray.activeCount, fullScreen: fullScreen)
        guard mode != .hidden, let visible = TaskScreen.visible(for: dock, screens: TaskScreen.live) else {
            panel?.orderOut(nil)
            if shown { shown = false }
            return
        }
        let routines = mode == .strip && (AgentBots.shared?.schedules.schedules.count ?? 0) > 0
        let f = Self.frame(count: mode == .orb ? 1 : count, visible: visible, routines: routines)
        let p = ensurePanel(tray)
        p.setFrame(f, display: true)
        if !shown { shown = true }
        p.orderFrontRegardless()
    }

    private func ensurePanel(_ tray: TaskTray) -> FloatingPanel {
        if let panel { return panel }
        let p = FloatingPanel(size: NSSize(width: 1, height: 1), canKey: false)
        p.hasShadow = false // the circles draw their own
        let root = TaskStripView(strip: self, tray: tray, schedules: AgentBots.shared?.schedules,
                                 onOpen: { [weak self] id in TaskWorkWindow.open(id, tray: tray, screen: self?.dock) },
                                 onRoutines: { [weak self] in TaskWorkWindow.openRoutines(screen: self?.dock) },
                                 onOrb: { [weak self] in self?.openFromOrb() })
        p.contentView = TaskStripHostingView(rootView: AnyView(root))
        panel = p
        return p
    }

    // MARK: A full-screen Space (a small heuristic, isolated here)

    struct WindowInfo { var layer: Int; var size: CGSize; var own: Bool }

    /// A full-screen Space: another app's normal window covers a whole screen (pure).
    static func isFullScreen(_ windows: [WindowInfo], screens: [CGSize]) -> Bool {
        windows.contains { w in !w.own && w.layer == 0 && screens.contains { abs($0.width - w.size.width) < 1 && abs($0.height - w.size.height) < 1 } }
    }

    /// The windows on screen now (layer, size and owner only).
    static func liveWindows() -> [WindowInfo] {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let layer = d[kCGWindowLayer as String] as? Int, let b = d[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = b["Width"], let h = b["Height"] else { return nil }
            return WindowInfo(layer: layer, size: CGSize(width: w, height: h), own: (d[kCGWindowOwnerPID as String] as? Int32) == me)
        }
    }
}

/// A click on a circle works at once, while Merlin is not the active app.
private final class TaskStripHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The strip's content, pinned to the panel's top right.
struct TaskStripView: View {
    @ObservedObject var strip: TaskStrip
    @ObservedObject var tray: TaskTray
    let schedules: AgentScheduleStore?
    let onOpen: (UUID) -> Void
    let onRoutines: () -> Void
    let onOrb: () -> Void
    private let palette = DockPalette.standard

    var body: some View {
        // Arcs move only while the panel shows (and never in the pictures).
        let live = strip.shown && !Motion.still
        VStack(alignment: .trailing, spacing: AgentArcStyle.stripSpacing) {
            if strip.expanded {
                if tray.items.isEmpty {
                    Text("No tasks.").font(.geist(12)).foregroundStyle(palette.inkColor.opacity(0.75))
                        .frame(width: TaskStrip.emptyWidth, height: AgentArcStyle.stripCircle)
                        .background(Capsule().fill(palette.baseDarkColor.opacity(0.9)))
                } else {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: AgentArcStyle.stripSpacing) {
                            ForEach(row) { item in
                                TaskCircle(item: item, palette: palette, live: live) { onOpen(item.id) }
                                    .transition(Self.arrival)
                            }
                        }
                    }
                }
                if let schedules { TaskRoutinesPill(schedules: schedules, palette: palette, action: onRoutines) }
            } else {
                TaskOrb(items: tray.items, palette: palette, live: live, action: onOrb).transition(Self.arrival)
            }
        }
        .animation(Motion.still ? nil : (Motion.reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.35, bounce: 0.25)),
                   value: tray.items.map(\.id))
        .padding(TaskStrip.glowInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private var rows: [[TaskTray.Item]] {
        stride(from: 0, to: tray.items.count, by: TaskStrip.perRow).map { Array(tray.items[$0..<min($0 + TaskStrip.perRow, tray.items.count)]) }
    }

    static var arrival: AnyTransition {
        Motion.reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity)
    }
}

/// One task's circle: its arc, a mark, the phase rim, and its hover label on the left. A click opens its window.
struct TaskCircle: View {
    let item: TaskTray.Item
    let palette: DockPalette
    let live: Bool
    let action: () -> Void
    @State private var hovering = false

    /// The arc for a task: only an active one can move, and only while `live`.
    static func arc(_ job: AgentJobView, live: Bool, now: Date = Date()) -> AgentArcModel {
        AgentArcModel.of(phase: job.arcPhase, endedAt: job.ended, now: now, live: live, reduceMotion: Motion.reduceMotion, small: true)
    }

    var body: some View {
        let d = AgentArcStyle.stripCircle
        Button(action: action) {
            ZStack {
                Circle().fill(palette.baseDarkColor.opacity(0.9))
                Circle().strokeBorder(rim, lineWidth: 1.5)
                mark
            }
            .frame(width: d, height: d)
            .scaleEffect(hovering && !Motion.reduceMotion ? 1.06 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(EdgePressStyle(scale: 0.94))
        .focusable(false)
        .background(AgentArcView(model: Self.arc(item.job, live: live), palette: palette, size: d))
        .overlay(alignment: .trailing) {
            if hovering {
                EdgeAgentLabel(job: item.job, bot: nil, palette: palette)
                    .offset(x: -(d + 4))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .zIndex(hovering ? 1 : 0)
        .edgeHover { hovering = $0 }
        .animation(Motion.still ? nil : .spring(duration: 0.2, bounce: 0.15), value: hovering)
        .accessibilityLabel("\(item.job.name): \(TaskWorkView.word(item.phase))")
    }

    private var rim: Color {
        switch item.phase {
        case .queued, .running: return palette.accentColor.opacity(item.phase == .queued ? 0.4 : 0.8)
        case .asking: return AgentArcStyle.amber
        case .done: return palette.accentColor
        case .failed: return AgentArcStyle.failRed
        case .stopped: return palette.inkColor.opacity(0.4)
        }
    }

    @ViewBuilder private var mark: some View {
        switch item.phase {
        case .queued, .running:
            Text(Self.initials(item.job.name)).font(.geist(11, .semibold)).foregroundStyle(palette.inkColor)
        default:
            Image(systemName: TaskWorkView.symbol(item.phase)).font(.system(size: 11, weight: .bold)).foregroundStyle(rim)
        }
    }

    /// One or two letters of the task's name ("Price ceilings sources" -> "PC").
    static func initials(_ name: String) -> String {
        String(name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }
}

/// The ambient orb: one 30 pt arc orb while tasks are active (the count inside). A click opens the strip.
struct TaskOrb: View {
    let items: [TaskTray.Item]
    let palette: DockPalette
    let live: Bool
    let action: () -> Void

    /// The orb's arc: waiting beats running; nothing active gives no arc.
    static func arc(_ items: [TaskTray.Item], live: Bool) -> AgentArcModel {
        let active = items.filter(\.isActive)
        let phase: AgentArcPhase = active.isEmpty ? .idle
            : active.contains { $0.phase == .asking } ? .waiting
            : active.contains { $0.phase == .running } ? .running : .queued
        return AgentArcModel.of(phase: phase, live: live, reduceMotion: Motion.reduceMotion, small: true)
    }

    var body: some View {
        let d = AgentArcStyle.stripCircle
        let active = items.filter(\.isActive).count
        Button(action: action) {
            ZStack {
                Circle().fill(palette.baseDarkColor.opacity(0.9))
                Circle().strokeBorder(palette.accentColor.opacity(0.6), lineWidth: 1.5)
                Text("\(active)").font(.geist(11, .semibold)).monospacedDigit().foregroundStyle(palette.inkColor)
            }
            .frame(width: d, height: d)
            .contentShape(Circle())
        }
        .buttonStyle(EdgePressStyle(scale: 0.94))
        .focusable(false)
        .background(AgentArcView(model: Self.arc(items, live: live), palette: palette, size: d))
        .accessibilityLabel("Tasks: \(active) working. Show them")
    }
}

/// "Routines (n)": shown when n > 0, also with no task. It opens the routines window.
private struct TaskRoutinesPill: View {
    @ObservedObject var schedules: AgentScheduleStore
    let palette: DockPalette
    let action: () -> Void

    var body: some View {
        let n = schedules.schedules.count
        if n > 0 {
            Button(action: action) {
                Text("Routines (\(n))").font(.geist(11, .medium)).foregroundStyle(palette.inkColor)
                    .padding(.horizontal, 10).frame(height: TaskStrip.pillHeight)
                    .background(Capsule().fill(palette.baseDarkColor.opacity(0.9)))
                    .overlay(Capsule().strokeBorder(palette.hairlineColor, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(EdgePressStyle(scale: 0.96))
            .focusable(false)
        }
    }
}
