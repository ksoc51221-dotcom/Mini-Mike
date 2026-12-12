import AppKit
import Combine

// The task tray (Round 19 S3): one list of the owner's tasks for the top-right strip and the dock's cog. It merges the
// pool's jobs (`DockAgentSource`) and the spoken or typed runs (`beginRun` ... `endRun`). A finished task keeps its
// circle until the owner clicks it and closes its work window (`seen`). Nothing here is written to disk.
// Threads: the AgentPool pattern. The class is not main-actor bound; every mutator checks that it runs on the main
// queue (`dispatchPrecondition`), and the callers on other threads hop with `DispatchQueue.main.async` (FIFO order).

final class TaskTray: ObservableObject {
    /// At most this many circles. Active tasks are never dropped; the oldest finished one goes first.
    static let maxCircles = 12

    enum Source: Equatable { case pool, run }
    enum Phase: Equatable { case queued, running, asking, done, failed, stopped }
    /// How a spoken or typed run ended.
    enum RunEnd: Equatable { case done(String), failed(String), stopped(String) }

    struct Item: Identifiable, Equatable {
        var job: AgentJobView
        let source: Source
        var id: UUID { job.id }
        var isActive: Bool { job.isActive }
        var phase: Phase {
            switch job.state {
            case .queued: return .queued
            case .working: return .running
            case .waiting: return .asking
            case .done: return .done
            case .failed: return .failed
            case .stopped: return .stopped
            }
        }
    }

    /// Active items by start time (oldest first), then finished items by end time (newest first).
    @Published private(set) var items: [Item] = []

    private(set) weak var source: DockAgentSource?
    private var sourceWatch: AnyCancellable?
    /// Pool ids seen active in this launch (the restart rule: an old launch's history gives no circle).
    private var seenActive: Set<UUID> = []
    /// Ids the owner cleared (or the cap dropped): they never come back.
    private var dismissed: Set<UUID> = []
    /// The Stop of each active run (a side table: `AgentJobView` is Codable). `endRun` removes it.
    private var runStops: [UUID: () -> Void] = [:]
    /// The order an item came in (a tie-break, so the order is stable).
    private var arrival: [UUID: Int] = [:]
    private var nextArrival = 0

    init(source: DockAgentSource?) {
        if let source { attach(source) }
    }

    /// Watches a pool (once). Its changes land on main after the change (`objectWillChange` fires before it).
    func attach(_ source: DockAgentSource) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.source = source
        sourceWatch = source.agentChanges.receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, let s = self.source else { return }
            self.sync(jobs: s.agentJobs, history: s.agentHistory)
        }
        sync(jobs: source.agentJobs, history: source.agentHistory)
    }

    // MARK: The pool

    /// Takes the pool's lists in. Internal so the tests call it directly.
    func sync(jobs: [AgentJobView], history: [AgentJobView]) {
        dispatchPrecondition(condition: .onQueue(.main))
        var list = items
        let live = Set(jobs.map(\.id))
        for job in jobs where !dismissed.contains(job.id) {
            seenActive.insert(job.id)
            if let i = list.firstIndex(where: { $0.id == job.id }) { list[i].job = job } else { list.append(Item(job: job, source: .pool)); arrive(job.id) }
        }
        let ended = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        list = list.compactMap { item in
            guard item.source == .pool, !live.contains(item.id) else { return item }
            if let done = ended[item.id], !done.isActive { return Item(job: done, source: .pool) }
            if !item.isActive { return item } // our own copy: the pool's trim to 10 never removes an unclicked circle
            dismissed.insert(item.id) // it left the pool with no record: drop it
            return nil
        }
        publish(list)
    }

    // MARK: Spoken and typed runs

    /// A run starts: a new circle, working now. `stop` asks the run to stop (a weak loop closure; `endRun` removes it).
    @discardableResult
    func beginRun(task: String, stop: @escaping () -> Void) -> UUID {
        dispatchPrecondition(condition: .onQueue(.main))
        let id = UUID()
        let job = AgentJobView(id: id, name: AgentPool.name(for: task), task: task, state: .working, step: AgentLoop.onItLine,
                               started: Date(), ended: nil, tokens: 0, costUSD: nil, resultNote: nil, result: nil, botID: nil)
        runStops[id] = stop
        arrive(id)
        publish(items + [Item(job: job, source: .run)])
        return id
    }

    /// A step line of an active run. Nothing after its end.
    func runStep(_ id: UUID, _ line: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        updateRun(id) { job in
            job.addStep(line)
            if let last = job.steps?.last { job.step = last }
        }
    }

    /// A run's yes/no dialog opens (true) or closes (false). Nothing on an item that is no longer active: a late
    /// false after a stop must not make a finished circle work again.
    func runAsking(_ id: UUID, _ on: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        updateRun(id) { job in job.state = on ? .waiting : .working }
    }

    /// A run ended: its circle shows the end until the owner clears it. Its Stop goes.
    func endRun(_ id: UUID, _ end: RunEnd) {
        dispatchPrecondition(condition: .onQueue(.main))
        runStops[id] = nil
        updateRun(id) { job in
            let line: String
            switch end {
            case .done(let l): job.state = .done; line = l
            case .failed(let l): job.state = .failed; line = l
            case .stopped(let l): job.state = .stopped; line = l
            }
            job.step = AgentPool.firstLine(line)
            job.result = line
            job.ended = Date()
        }
    }

    /// The run's outcome as a tray end (pure).
    static func runEnd(_ outcome: AgentLoop.Outcome, stopped: Bool) -> RunEnd {
        switch outcome {
        case .done(let line): return stopped ? .stopped(line) : .done(line)
        case .failed(let line): return .failed(line)
        case .question: return .done("Continued as a question to you.")
        }
    }

    private func updateRun(_ id: UUID, _ change: (inout AgentJobView) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].source == .run, items[i].isActive else { return }
        var list = items
        change(&list[i].job)
        publish(list)
    }

    // MARK: The owner

    /// Stop: a pool job by its exact id, a run through its own closure (once).
    func stop(_ id: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let item = items.first(where: { $0.id == id }), item.isActive else { return }
        switch item.source {
        case .pool: source?.stopAgent(id)
        case .run: runStops.removeValue(forKey: id)?()
        }
    }

    /// The owner closed the task's window: a finished circle goes (for good); an active one stays.
    func seen(_ id: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let item = items.first(where: { $0.id == id }), !item.isActive else { return }
        dismissed.insert(id)
        publish(items.filter { $0.id != id })
    }

    /// Opens a pool job's result note.
    func openResult(_ id: UUID) { source?.openAgentResult(id) }

    // MARK: The dock's cog

    /// The active runs (the pool's own jobs reach the dock through its source).
    var hubJobs: [AgentJobView] { items.filter { $0.source == .run && $0.isActive }.map(\.job) }
    /// The finished runs, newest first.
    var hubHistory: [AgentJobView] {
        items.filter { $0.source == .run && !$0.isActive }.map(\.job).sorted { ($0.ended ?? .distantPast) > ($1.ended ?? .distantPast) }
    }
    var activeCount: Int { items.filter(\.isActive).count }

    // MARK: Order and cap

    private func arrive(_ id: UUID) {
        guard arrival[id] == nil else { return }
        arrival[id] = nextArrival
        nextArrival += 1
    }

    private func publish(_ list: [Item]) {
        var sorted = Self.ordered(list, arrival: arrival)
        while sorted.count > Self.maxCircles, let last = sorted.lastIndex(where: { !$0.isActive }) {
            dismissed.insert(sorted[last].id) // the oldest finished one
            sorted.remove(at: last)
        }
        if sorted != items { items = sorted }
    }

    static func ordered(_ list: [Item], arrival: [UUID: Int] = [:]) -> [Item] {
        let active = list.filter(\.isActive).sorted { a, b in
            let sa = a.job.started ?? .distantFuture, sb = b.job.started ?? .distantFuture
            return sa != sb ? sa < sb : (arrival[a.id] ?? 0) < (arrival[b.id] ?? 0)
        }
        let finished = list.filter { !$0.isActive }.sorted { a, b in
            let ea = a.job.ended ?? .distantPast, eb = b.job.ended ?? .distantPast
            return ea != eb ? ea > eb : (arrival[a.id] ?? 0) > (arrival[b.id] ?? 0)
        }
        return active + finished
    }

    // MARK: The app's tray

    private static var shared: TaskTray?

    /// The app's tray (made once, on main). Nil in the tests and pictures, the same as `DockAgents.live()`.
    static func live() -> TaskTray? {
        guard !DockAgents.harness, NSApp?.delegate is AppDelegate else { return nil }
        if let shared {
            if shared.source == nil, let pool = DockAgents.live() { shared.attach(pool) }
            return shared
        }
        let tray = TaskTray(source: DockAgents.live())
        shared = tray
        return tray
    }
}
