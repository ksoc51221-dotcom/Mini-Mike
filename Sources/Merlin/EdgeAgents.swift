import AppKit
import Combine
import SwiftUI

// Merlin agents on the dock (2026-11-27, round nine): the Agents orb, the largest control after the record, sits on the
// rim's middle place (the record stays in the centre). Round 19 S3: it shows a cog, and the small moons beside it are
// gone. A click shows or hides the task strip at the top right (`TaskStrip`).
// The jobs come from `AgentPool` (the Merlin assistant session's API); the dock only shows them and calls start/stop.

/// What the dock needs from the agents (`AgentPool` in the app; a fixture in the tests and pictures).
protocol DockAgentSource: AnyObject {
    var agentJobs: [AgentJobView] { get }
    var agentHistory: [AgentJobView] { get }
    var agentChanges: AnyPublisher<Void, Never> { get }
    func startAgent(_ task: String) -> String
    func stopAgent(_ id: UUID)
    func openAgentResult(_ id: UUID)
}

extension AgentPool: DockAgentSource {
    var agentJobs: [AgentJobView] { jobs }
    var agentHistory: [AgentJobView] { history }
    var agentChanges: AnyPublisher<Void, Never> { objectWillChange.map { _ in () }.eraseToAnyPublisher() }
    func startAgent(_ task: String) -> String { start(task) }
    func stopAgent(_ id: UUID) { stop(id) }
    func openAgentResult(_ id: UUID) { openResult(id) }
}

/// Jobs in memory: the tests and the pictures (never a real agent).
final class FixtureDockAgents: DockAgentSource {
    @Published var jobs: [AgentJobView]
    @Published var history: [AgentJobView]
    private(set) var started: [String] = []
    private(set) var stopped: [UUID] = []
    private(set) var opened: [UUID] = []

    init(jobs: [AgentJobView] = [], history: [AgentJobView] = []) { self.jobs = jobs; self.history = history }

    /// `AgentPool.fixtures` split the way the pool keeps them: the active ones in `jobs`, the ended ones in `history`.
    static func sample() -> FixtureDockAgents {
        let all = AgentPool.fixtures
        return FixtureDockAgents(jobs: all.filter(\.isActive), history: all.filter { !$0.isActive })
    }

    var agentJobs: [AgentJobView] { jobs }
    var agentHistory: [AgentJobView] { history }
    var agentChanges: AnyPublisher<Void, Never> {
        $jobs.map { _ in () }.merge(with: $history.map { _ in () }).dropFirst(2).eraseToAnyPublisher()
    }
    func startAgent(_ task: String) -> String { started.append(task); return "Agent “\(task)” started." }
    func stopAgent(_ id: UUID) { stopped.append(id) }
    func openAgentResult(_ id: UUID) { opened.append(id) }
}

enum DockAgents {
    /// Round 19 S3: the cog shows or hides the task strip on the dock's screen (that screen's frame; nil: unknown).
    /// The app sets it; nil in the tests and pictures.
    nonisolated(unsafe) static var toggleTasks: ((NSRect?) -> Void)?
    /// R7: the dock shows on a screen (that screen's frame), so the strip and its ambient orb go there too. The app sets
    /// it; nil in the tests and pictures.
    nonisolated(unsafe) static var dockScreen: ((NSRect) -> Void)?

    /// The app's pool (nil in the tests and pictures, which set a fixture themselves).
    static func live() -> DockAgentSource? {
        guard !harness else { return nil }
        return (NSApp.delegate as? AppDelegate)?.agents
    }

    /// The tests and the pictures run (no live pool, tray or strip then).
    static var harness: Bool {
        let args = CommandLine.arguments
        return ["--unittest", "--uishots", "--settingsshots", "--edgeglasscheck"].contains(where: { args.contains($0) })
    }
}

extension DockAgents {
    /// What the Agents orb shows: waiting (a yes/no dialog is open) beats working (or queued), then a check for
    /// `AgentArcStyle.doneHold` (10 s) after a job ended done, or a short red ring for `AgentArcStyle.failFlash` after a
    /// job failed, else calm. `running`: the working and waiting jobs (the badge, 1 to 3). `flashUntil`: when the check
    /// or the red ring ends (the dock redraws once then).
    struct Hub: Equatable {
        enum State: Equatable { case idle, working, waiting, done, failed }
        var state: State
        var running: Int
        var flashUntil: Date? = nil
    }

    static func hub(jobs: [AgentJobView], history: [AgentJobView], now: Date = Date()) -> Hub {
        let running = jobs.filter { $0.state == .working || $0.state == .waiting }.count
        if jobs.contains(where: { $0.state == .waiting }) { return Hub(state: .waiting, running: running) }
        if !jobs.isEmpty { return Hub(state: .working, running: running) }
        if let last = history.first, let e = last.ended {
            let ago = now.timeIntervalSince(e)
            if last.state == .done, ago < AgentArcStyle.doneHold {
                return Hub(state: .done, running: 0, flashUntil: e.addingTimeInterval(AgentArcStyle.doneHold))
            }
            if last.state == .failed, ago < AgentArcStyle.failFlash {
                return Hub(state: .failed, running: 0, flashUntil: e.addingTimeInterval(AgentArcStyle.failFlash))
            }
        }
        return Hub(state: .idle, running: 0)
    }
}

// MARK: - The Agents orb on the rim

/// The Agents orb (the largest control after the record): a cog with its badge and its ring. A click on it shows or
/// hides the task strip. Hidden while the disc's search is open (as the rim buttons are).
struct EdgeAgentHub: View {
    @ObservedObject var model: EdgePanelModel
    @State private var hovering = false

    /// The waiting colour (the badge's rim); the one value lives in `AgentArcStyle`.
    static let amber = AgentArcStyle.amber

    var body: some View {
        let _ = DockPerf.tick("agentHub")
        let hub = model.agentHub
        let p = model.palette
        let c = EdgePanelLayout.agentHubCentre
        let size = EdgePanelLayout.agentHubSize
        // Motion only while the dock shows (a hidden dock draws nothing); Reduce Motion gets a static ring with a dot.
        let live = model.shown && !Motion.still
        let arc = AgentArcModel.of(hub: hub, live: live, reduceMotion: Motion.reduceMotion)
        ZStack(alignment: .topLeading) {
            ZStack {
                AgentArcView(model: arc, palette: p, size: size)
                Button { model.tapAgents() } label: {
                    ZStack {
                        Circle().fill(LinearGradient(colors: [p.accentColor, p.accentColor.opacity(0.72)],
                                                     startPoint: .top, endPoint: .bottom))
                        // Plain glass light: a soft top light and a light-to-dark rim (no bend).
                        Circle().fill(LinearGradient(colors: [.white.opacity(0.30), .clear], startPoint: .top, endPoint: .center))
                        Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .black.opacity(0.25)],
                                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                        Image(systemName: hub.state == .done ? "checkmark" : "gearshape.fill")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .frame(width: size, height: size)
                    .shadow(color: p.accentColor.opacity(0.45), radius: 10, x: 0, y: 3)
                    .scaleEffect(hovering && !Motion.reduceMotion ? 1.06 : 1)
                    .contentShape(Circle())
                }
                .buttonStyle(EdgePressStyle(scale: 0.94))
                if hub.running > 0 {
                    Text("\(hub.running)")
                        .font(.geist(11, .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(width: 19, height: 19)
                        .background(Circle().fill(p.baseDarkColor))
                        .overlay(Circle().strokeBorder(hub.state == .waiting ? Self.amber : p.accentColor, lineWidth: 1.5))
                        .offset(x: size * 0.36, y: -size * 0.36)
                        // Never from scale 0 (Round 19 S3).
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size + 16, height: size + 16)
            .position(x: c.x, y: c.y)
            .edgeHover { hovering = $0 }
            .help(helpText(hub))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(helpText(hub))
            .accessibilityAddTraits(.isButton)
        }
        .animation(Motion.still || Motion.reduceMotion ? nil : Motion.edgePop, value: hub.running)
        .animation(Motion.still ? nil : Motion.edgeState, value: hovering)
        // The check (10 s) or the red ring (failed) goes back to calm once, when it ends (nothing else may redraw the
        // dock then). One sleep, cancelled on change: no timer while nothing runs.
        .task(id: hub.flashUntil) {
            guard let until = hub.flashUntil else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(0, until.timeIntervalSinceNow) * 1_000_000_000) + 50_000_000)
            model.objectWillChange.send()
        }
    }

    private func helpText(_ hub: DockAgents.Hub) -> String {
        switch hub.state {
        case .idle: return "Agents: ask an agent"
        case .working: return "Agents: \(hub.running) working"
        case .waiting: return "Agents: one waits for your yes"
        case .done: return "Agents: done"
        case .failed: return "Agents: a task failed"
        }
    }
}

/// An agent job's hover label (the Agents window uses it): the agent's picture (round 16), then the job's name and step line.
struct EdgeAgentLabel: View {
    let job: AgentJobView
    let bot: AgentBot?
    var photo: NSImage? = nil
    let palette: DockPalette

    var body: some View {
        HStack(spacing: 7) {
            // The label is always on the dock's dark base, whatever the dock's own scheme.
            if let bot { AgentAvatar(look: bot.avatar, size: 24, photo: photo).environment(\.colorScheme, .dark) }
            VStack(alignment: .leading, spacing: 1) {
                Text(job.name).font(.geist(11, .semibold)).foregroundStyle(.primary)
                Text(job.step).font(.geist(10)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: 170, alignment: .leading)
        }
        .padding(.leading, bot == nil ? 8 : 5).padding(.trailing, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.baseDarkColor.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairlineColor, lineWidth: 1))
        .fixedSize()
    }
}
