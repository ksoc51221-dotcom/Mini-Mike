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
    /// R7: the solid part under the pointer (`solidRects` order: a circle's index is its item's index in the tray), or
    /// nil. It drives the hover too, so a label never depends on an enter or exit the panel missed while it ignored
    /// the mouse.
    @Published private(set) var pointerIndex: Int?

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

    /// R7: the parts of the panel that take a click (panel coordinates, bottom-left origin): each circle in the tray's
    /// order, then the Routines pill (`pillWidth` wide, measured); the orb alone in its mode. The label room, the glow
    /// room and the "No tasks." line are clear: a click there goes to the app below. Mirrors `TaskStripView`: rows of
    /// `perRow`, left to right, each row flush right, the pill below.
    static func solidRects(mode: Mode, count: Int, routines: Bool, pillWidth: CGFloat, size: CGSize) -> [NSRect] {
        let d = AgentArcStyle.stripCircle, gap = AgentArcStyle.stripSpacing
        let right = size.width - glowInset, top = size.height - glowInset
        func circle(row: Int, fromRight i: Int) -> NSRect {
            NSRect(x: right - CGFloat(i + 1) * d - CGFloat(i) * gap, y: top - CGFloat(row + 1) * d - CGFloat(row) * gap,
                   width: d, height: d)
        }
        switch mode {
        case .hidden: return []
        case .orb: return [circle(row: 0, fromRight: 0)]
        case .strip:
            var rects = (0..<count).map { k in
                let row = k / perRow, inRow = min(count - row * perRow, perRow)
                return circle(row: row, fromRight: inRow - 1 - k % perRow)
            }
            if routines {
                let rows = max(1, Int((Double(count) / Double(perRow)).rounded(.up)))
                let below = top - CGFloat(rows) * d - CGFloat(rows - 1) * gap - gap
                rects.append(NSRect(x: right - pillWidth, y: below - pillHeight, width: pillWidth, height: pillHeight))
            }
            return rects
        }
    }

    /// A point takes the click (and the hover): inside a solid part, or within 3 pt of one (so a circle's hover starts
    /// before the pointer reaches it).
    static func takesClick(_ p: NSPoint, rects: [NSRect]) -> Bool { hitIndex(p, rects: rects) != nil }

    /// The solid part a point is on (with the same 3 pt ring), or nil.
    static func hitIndex(_ p: NSPoint, rects: [NSRect]) -> Int? {
        rects.firstIndex { $0.insetBy(dx: -3, dy: -3).contains(p) }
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
    /// R7: the solid parts in screen coordinates, the pill's measured width, and the pointer watch while shown.
    private var solid: [NSRect] = []
    private var pillWidth: CGFloat = 110
    private var pointerMonitors: [Any] = []
    private var pointerTimer: Timer?

    /// The dock's screen as the strip knows it (nil: none yet; then the menu-bar screen).
    var dockScreen: NSRect? { dock }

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
        // R7: Reduce Motion changed: the views read it again (the arrival, the springs, the arcs).
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
            self?.sync()
        })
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

    /// R7: the dock showed on a screen (that screen's frame): the orb and the strip go there. Stored before `start()`
    /// too (then `sync` does nothing).
    func setDock(_ screen: NSRect) {
        guard dock != screen else { return }
        dock = screen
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
            watchPointer(false)
            return
        }
        let routines = mode == .strip && (AgentBots.shared?.schedules.schedules.count ?? 0) > 0
        let f = Self.frame(count: mode == .orb ? 1 : count, visible: visible, routines: routines)
        let p = ensurePanel(tray)
        p.setFrame(f, display: true)
        let placed = p.frame // as macOS placed it
        solid = Self.solidRects(mode: mode, count: count, routines: routines, pillWidth: pillWidth, size: placed.size)
            .map { $0.offsetBy(dx: placed.minX, dy: placed.minY) }
        if !shown { shown = true }
        p.orderFrontRegardless()
        watchPointer(true)
        updateClickThrough()
    }

    /// R7: the panel takes the mouse only while the pointer is on a solid part; elsewhere a click goes to the app below.
    /// The pointer is read from move events (a global and a local monitor, for low delay) and from a 10 Hz timer while
    /// the panel shows (move events do not reach every app state; the timer always does).
    private func watchPointer(_ on: Bool) {
        if on {
            guard pointerTimer == nil else { return }
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.updateClickThrough() }
            RunLoop.main.add(t, forMode: .common)
            pointerTimer = t
            let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
            if let m = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { [weak self] _ in self?.updateClickThrough() }) {
                pointerMonitors.append(m)
            }
            if let m = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] e in self?.updateClickThrough(); return e }) {
                pointerMonitors.append(m)
            }
        } else {
            pointerMonitors.forEach(NSEvent.removeMonitor)
            pointerMonitors = []
            pointerTimer?.invalidate()
            pointerTimer = nil
            if pointerIndex != nil { pointerIndex = nil }
        }
    }

    private func updateClickThrough() {
        guard let panel, shown else { return }
        let index = Self.hitIndex(NSEvent.mouseLocation, rects: solid), on = index != nil
        if panel.ignoresMouseEvents == on { panel.ignoresMouseEvents = !on }
        if pointerIndex != index { pointerIndex = index }
    }

    /// The pill's width as laid out (its text decides it).
    fileprivate func pillMeasured(_ width: CGFloat) {
        guard width > 0, abs(width - pillWidth) >= 0.5 else { return }
        pillWidth = width
        DispatchQueue.main.async { [weak self] in self?.sync() } // not inside SwiftUI's layout pass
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
                                TaskCircle(item: item, palette: palette, live: live,
                                           hovering: strip.pointerIndex != nil && strip.pointerIndex == tray.items.firstIndex { $0.id == item.id }) {
                                    onOpen(item.id)
                                }
                                    .transition(Self.arrival)
                            }
                        }
                    }
                }
                if let schedules {
                    TaskRoutinesPill(schedules: schedules, palette: palette, action: onRoutines, onWidth: { [weak strip] in strip?.pillMeasured($0) })
                }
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
    /// R7: the strip's own pointer watch says the pointer is on this circle (no tracking area: the panel ignores the
    /// mouse off the solid parts, so an enter or exit can be missed).
    var hovering = false
    let action: () -> Void

    /// The arc for a task: only an active one can move, and only while `live`.
    static func arc(_ job: AgentJobView, live: Bool, now: Date = Date()) -> AgentArcModel {
        AgentArcModel.of(phase: job.arcPhase, endedAt: job.ended, now: now, live: live, reduceMotion: Motion.reduceMotion, small: true)
    }

    var body: some View {
        let d = AgentArcStyle.stripCircle
        Button(action: action) {
            ZStack {
                if item.phase == .done {
                    TaskDoneSeal(size: d, checkSize: 13, settled: item.job.ended)
                } else {
                    Circle().fill(palette.baseDarkColor.opacity(0.9))
                    Circle().strokeBorder(rim, lineWidth: 1.5)
                    mark
                }
            }
            .frame(width: d, height: d)
            .overlay(alignment: .topTrailing) {
                if item.needsAnswer { TaskNeedsDot().offset(x: 1, y: -1) }
            }
            .scaleEffect(hovering && !Motion.reduceMotion ? 1.06 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(EdgePressStyle(scale: 0.94))
        .focusable(false)
        .background(AgentArcView(model: Self.arc(item.job, live: live), palette: palette, size: d))
        .overlay(alignment: .trailing) {
            if hovering && !Motion.still {
                EdgeAgentLabel(job: item.job, bot: nil, palette: palette)
                    .offset(x: -(d + 4))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .zIndex(hovering ? 1 : 0)
        .animation(Motion.still ? nil : .spring(duration: 0.2, bounce: 0.15), value: hovering)
        .accessibilityLabel("\(item.job.name): \(TaskWorkView.word(item.phase))")
        .help(TaskWorkView.word(item.phase) + ": " + item.job.task) // R20 A2: the state word, then the task words
    }

    private var rim: Color {
        switch item.phase {
        case .queued, .running: return palette.accentColor.opacity(item.phase == .queued ? 0.4 : 0.8)
        case .asking: return AgentArcStyle.amber
        case .done: return AgentArcStyle.doneGreen
        case .failed: return AgentArcStyle.failRed
        case .declined: return AgentArcStyle.endGrey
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

/// Round 20 (A2): the done seal: a solid green disc that scales 0.9 to 1 with a soft spring, and a white check that
/// draws itself (a path trim 0 to 1, 0.35 s ease-out). Reduce Motion and the pictures: the end state at once.
struct TaskDoneSeal: View {
    let size: CGFloat
    let checkSize: CGFloat
    /// The end time: a new end draws again.
    var settled: Date?
    @State private var drawn: CGFloat = 0
    @State private var grown = false

    static var animates: Bool { !Motion.reduceMotion && !Motion.still }

    var body: some View {
        ZStack {
            Circle().fill(AgentArcStyle.doneGreen)
            TaskCheckShape()
                .trim(from: 0, to: Self.animates ? drawn : 1)
                .stroke(Color.white, style: StrokeStyle(lineWidth: max(1.6, checkSize * 0.17), lineCap: .round, lineJoin: .round))
                .frame(width: checkSize, height: checkSize * 0.8)
        }
        .frame(width: size, height: size)
        .scaleEffect(Self.animates && !grown ? 0.9 : 1)
        .onAppear(perform: play)
        .onChange(of: settled) { _, _ in play() }
    }

    private func play() {
        guard Self.animates else { drawn = 1; grown = true; return }
        drawn = 0
        grown = false
        withAnimation(.spring(duration: 0.4, bounce: 0.2)) { grown = true }
        withAnimation(.easeOut(duration: 0.35)) { drawn = 1 }
    }
}

/// A check mark as a path (a symbol cannot be trimmed): short stroke down, long stroke up.
struct TaskCheckShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.55))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}

/// Round 20 (A2): the 7 pt amber dot of a circle that needs the owner: a slow 2 s pulse; Reduce Motion: still.
struct TaskNeedsDot: View {
    @State private var low = false
    var body: some View {
        Circle().fill(AgentArcStyle.amber)
            .frame(width: 7, height: 7)
            .opacity(low ? 0.35 : 1)
            .onAppear {
                guard TaskDoneSeal.animates else { return }
                withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { low = true }
            }
            .allowsHitTesting(false)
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
    /// R7: the laid-out width, for the strip's solid parts.
    var onWidth: (CGFloat) -> Void = { _ in }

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
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onWidth($0) }
        }
    }
}
