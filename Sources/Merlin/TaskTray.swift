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
    /// Round 20 (A1): `asking` is a yes dialog that is open, or Merlin's question that waits for the owner's answer
    /// (`AgentJobView.needsAnswer`); `declined` is a run where a yes dialog got no yes (`AgentJobView.declined`).
    enum Phase: Equatable { case queued, running, asking, done, declined, failed, stopped }
    /// How a spoken or typed run ended. `asking`: Merlin's question (the shown line) and its choices.
    enum RunEnd: Equatable { case done(String), failed(String), stopped(String), declined(String), asking(String, [String]) }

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
            case .stopped: return job.needsAnswer == true ? .asking : (job.declined == true ? .declined : .stopped)
            }
        }
        /// Round 20 (A4): the circle waits for the owner's answer to Merlin's question (not a yes dialog).
        var needsAnswer: Bool { !isActive && job.needsAnswer == true }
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

    /// A run ended: its circle shows the end until the owner clears it. Its Stop goes. Round 20 (A1): an `asking` end
    /// keeps the circle with Merlin's question as its last line (no Stop: the run has ended); a `declined` end marks it.
    func endRun(_ id: UUID, _ end: RunEnd) {
        dispatchPrecondition(condition: .onQueue(.main))
        runStops[id] = nil
        updateRun(id) { job in
            let line: String
            job.needsAnswer = nil
            job.declined = nil
            job.choices = nil
            switch end {
            case .done(let l): job.state = .done; line = l
            case .failed(let l): job.state = .failed; line = l
            case .stopped(let l): job.state = .stopped; line = l
            case .declined(let l): job.state = .stopped; job.declined = true; line = l
            case .asking(let q, let choices):
                job.state = .stopped; job.needsAnswer = true; line = q
                job.choices = choices.isEmpty ? nil : choices
                job.addStep(q)
            }
            job.step = AgentPool.firstLine(line)
            job.result = line
            job.ended = Date()
        }
    }

    /// Round 20 (A4, F5): the owner answered Merlin's question: the follow-up run works in the SAME circle (its step
    /// list goes on) with a new Stop. False when the circle is gone (closed) or does not wait for an answer.
    @discardableResult
    func resumeRun(_ id: UUID, stop: @escaping () -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].source == .run, items[i].needsAnswer else { return false }
        var list = items
        list[i].job.state = .working
        list[i].job.needsAnswer = nil
        list[i].job.choices = nil
        list[i].job.ended = nil
        list[i].job.result = nil
        list[i].job.step = AgentLoop.onItLine
        runStops[id] = stop
        publish(list)
        return true
    }

    /// Round 20 (A4): the owner ended Merlin's question ("no", "cancel"): the circle shows stopped.
    func endAsking(_ id: UUID, _ line: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].needsAnswer else { return }
        var list = items
        list[i].job.needsAnswer = nil
        list[i].job.choices = nil
        list[i].job.step = line
        list[i].job.result = line
        publish(list)
    }

    /// Round 20 (A4): the work window's answer to Merlin's question (`TaskWorkView`): set by the app (main.swift).
    /// The words, and whether they are a label the owner picked from Merlin's choices (model text, never own words).
    var onReply: ((UUID, String, Bool) -> Void)?
    func reply(_ id: UUID, _ words: String, picked: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, items.contains(where: { $0.id == id && $0.needsAnswer }) else { return }
        onReply?(id, t, picked)
    }

    /// The ids of the circles that wait for the owner's answer.
    var answerIDs: [UUID] { items.filter(\.needsAnswer).map(\.id) }

    /// The run's outcome as a tray end (pure). Round 20 (A1): through `TaskEnd.kind`, the one end truth that the task
    /// memory uses too. `armed`: the answer path waits for this question (A4); `shown`: the line the owner saw (the
    /// code-written question of a bare order, or the ASK: line without its mark); `unclear`: a third question.
    static func runEnd(_ outcome: AgentLoop.Outcome, stopped: Bool, declined: Bool = false, armed: Bool = false,
                       shown: String? = nil, unclear: Bool = false) -> RunEnd {
        let kind = TaskEnd.kind(outcome, stopped: stopped, declined: declined, armed: armed)
        switch outcome {
        case .question:
            guard kind == .asking, let shown else { return .done("Continued as a question to you.") }
            let a = AgentRequest.askChoices(shown)
            return .asking(a.question, a.choices)
        case .failed(let line): return .failed(line)
        case .done(let line):
            switch kind {
            case .done: return .done(line)
            case .failed: return .failed(line)
            case .declined: return .declined(line)
            case .asking:
                let a = AgentRequest.askChoices(shown ?? AgentRequest.spokenAsk(line) ?? line)
                return .asking(a.question, a.choices)
            case .stopped:
                guard let q = AgentRequest.spokenAsk(line) else { return .stopped(line) }
                return .stopped(TaskEnd.askNote(q, unclear: unclear))
            }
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
        // Round 20 (A4): a circle that waits for the owner's answer stays (an answer, or "cancel", ends it).
        guard let item = items.first(where: { $0.id == id }), !item.isActive, !item.needsAnswer else { return }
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
        while sorted.count > Self.maxCircles, let last = sorted.lastIndex(where: { !$0.isActive && !$0.needsAnswer }) {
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

/// Round 20 (A1): the one end truth of a run, for the task circle AND the task memory (pure).
/// - `stopped`: the Stop button, the time stop (`AgentLoop.lastStopped`) or a "Stopped:" line; also an ASK: end whose
///   answer path is not armed ("Merlin asked a question", never done).
/// - `failed`: an error end.
/// - `asking`: an ASK: end (or the code-written question of a bare order) whose answer path is armed, or a dialog open.
/// - `declined`: a yes dialog of this run got no yes (`AgentTools.declined`, set by code, never from model text).
/// - `done`: everything else. Order: failed, stopped, asking, declined, an unarmed ASK:, done.
enum TaskEnd {
    enum Kind: Equatable { case done, asking, declined, stopped, failed }

    static let askedNote = "Merlin asked a question"
    static let unclearNote = "Merlin could not get a clear order"

    static func kind(_ outcome: AgentLoop.Outcome, stopped: Bool, declined: Bool, armed: Bool, dialogOpen: Bool = false) -> Kind {
        if dialogOpen { return .asking }
        switch outcome {
        case .failed: return .failed
        case .question: return armed ? .asking : .done
        case .done(let line):
            if stopped || line.hasPrefix("Stopped:") { return .stopped }
            let ask = AgentRequest.spokenAsk(line) != nil
            if armed { return .asking }
            if declined { return .declined }
            return ask ? .stopped : .done
        }
    }

    /// The circle's line for an ASK: end that no answer can reach: the note, then the question.
    static func askNote(_ question: String, unclear: Bool = false) -> String {
        let note = unclear ? unclearNote : askedNote
        let q = AgentRequest.askChoices(question).question
        return q.isEmpty ? note + "." : note + ": " + q
    }
}
