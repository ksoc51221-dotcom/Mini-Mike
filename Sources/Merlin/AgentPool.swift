import AppKit
import Combine

// Merlin agents, layer 2: a pool. Up to 3 agents work at once (each its own `AgentLoop` and tool server, on the worker
// profile: Sonnet, the web, 40 tool calls, 10 minutes, $1.00), up to 5 more wait, and the pool starts nothing new after
// $3.00 in one day. Each job has a short name, a state, a step line, the time and the cost, and Stop. A yes/no dialog
// names the agent that asks. The result goes in a note: the one the task named (`note_save`), else "Agent – …".
//
// For the dock (UI/UX builds the view): `jobs` (running and waiting), `history` (the last 10 that ended), `start(_:)`,
// `stop(_:)`, `openResult(_:)`, and `AgentPool.fixtures` (one job in each state) for pictures and tests. All on the main
// thread; `AgentPool` is an `ObservableObject`.

/// Who started a job (round 13). `user`: Merlin typed or spoke the task. `schedule` and `event`: a routine the user
/// approved fired. `agent`: another agent asked (`ask_agent`). The quick loop's `start_agent` is a `user` run (attended,
/// `JobOptions.handoff`). Schedule, event and agent runs are
/// unattended: their dialogs wait in the agent's chat (`AgentHold`), they get no `remember`, `start_agent` or schedule
/// tools, no Chrome clicks, and no "in your words" pass (`userWords` is nil).
enum AgentOrigin: Codable, Equatable {
    case user
    case schedule(UUID)
    case event(UUID)
    case agent(callerJobID: UUID?, depth: Int)

    /// Nobody typed this task now: every dialog goes to the chat hold, never to a panel.
    var isUnattended: Bool { self != .user }
    /// Only a user run has the user's own words, the `remember` and schedule tools, `start_agent` and Chrome clicks.
    var isUser: Bool { self == .user }
    /// An event run starts as if it read private data (its payload is mail, a file name or an event).
    var startsPrivate: Bool { if case .event = self { return true }; return false }
    /// A routine on a time (not an event): its stored task may replay a taught task (repair 2, finding 5).
    var isTimeRoutine: Bool { if case .schedule = self { return true }; return false }
    /// The routine behind a schedule or event run.
    var scheduleID: UUID? {
        switch self { case .schedule(let id), .event(let id): return id; default: return nil }
    }

    /// The origin of a `start_agent` call made now on this thread (set by `AgentTools` around the call); nil: none.
    nonisolated(unsafe) static var callerOrigin: AgentOrigin?
}

/// One job's run: the real `AgentLoop`, or a test's fake (`AgentPool.makeRunner`).
protocol AgentJobRunner: AnyObject {
    func run(_ request: String, tools: AgentTools, model: String?, profile: AgentLoop.Profile, finish: @escaping (AgentLoop.Outcome) -> Void)
    func stop(force: Bool, reason: String)
    var onProgress: ((String?, Int) -> Void)? { get set }
    var lastCostUSD: Double? { get }
    var lastTokens: Int { get }
    /// The run's own spend so far (an estimate while it works).
    var liveCostUSD: Double { get }
    /// Seconds on the run's clock (a dialog stops it).
    var elapsed: TimeInterval { get }
    /// What the agents it asked spent: it counts against the run's own cap.
    var extraSpentUSD: Double { get set }
    /// Round 19 build 5, C5: the same run with the PAST TASKS block (data in the user message, never in the request).
    func run(_ request: String, tools: AgentTools, model: String?, profile: AgentLoop.Profile, pastTasks: String?,
             finish: @escaping (AgentLoop.Outcome) -> Void)
}

extension AgentJobRunner {
    /// A runner with no block support runs without it.
    func run(_ request: String, tools: AgentTools, model: String?, profile: AgentLoop.Profile, pastTasks: String?,
             finish: @escaping (AgentLoop.Outcome) -> Void) {
        run(request, tools: tools, model: model, profile: profile, finish: finish)
    }
}

extension AgentLoop: AgentJobRunner {
    func run(_ request: String, tools: AgentTools, model: String?, profile: AgentLoop.Profile, pastTasks: String?,
             finish: @escaping (AgentLoop.Outcome) -> Void) {
        run(request, tools: tools, model: model, profile: profile, roster: nil, chatSoFar: nil, pastTasks: pastTasks, finish: finish)
    }
}

/// One agent job as a view shows it.
struct AgentJobView: Identifiable, Equatable, Codable {
    enum State: String, Equatable, Codable {
        /// In the queue: it starts when one of the 3 places is free.
        case queued
        case working
        /// A yes/no dialog of this agent is open (a send, a script).
        case waiting
        case done
        case stopped
        case failed
    }

    let id: UUID
    /// Three words of the task ("Price ceilings sources").
    var name: String
    var task: String
    var state: State
    /// What it does now, in plain words ("Reading: econlib.org"); at the end, the one-line result.
    var step: String
    var started: Date?
    var ended: Date?
    var tokens: Int
    var costUSD: Double?
    /// The note with the result (open it with `openResult`).
    var resultNote: String?
    /// The whole final reply (a chat agent shows it in its chat).
    var result: String?
    /// The chat agent that asked (nil: a job from the quick loop or the dock).
    var botID: UUID?
    /// The step lines so far, oldest first (at most `maxSteps`); the last one is the current step. Optional: older files lack it.
    var steps: [String]? = nil
    /// Result cards made from the tools' results (an email read, an event added, a note saved). Optional: older files lack it.
    var cards: [AgentCard]? = nil
    /// Who started it (nil on disk: `.user`).
    var origin: AgentOrigin? = nil
    /// Round 13, slice 3: the taught tasks this run read in full (the matched block or `taught_task`), each with the
    /// SHA-256 of its text then. Optional: older files lack it.
    var taughtRead: [AgentTaughtRead]? = nil
    /// Repair 2: the app's fixed lines for the chat (`AgentTools.notices`), and whether THIS run read private data
    /// (`AgentTools.personalReadInRun`). Optional: older files lack them.
    var notices: [String]? = nil
    var readPrivate: Bool? = nil
    /// Round 20 (A1, A4): the task ended on Merlin's question and waits for the owner's answer (a run circle only; the
    /// state is `.stopped`, so it is not active: no Stop, and the owner can close it). Optional: older files lack it.
    var needsAnswer: Bool? = nil
    /// Round 20 (A1): a yes dialog of this task got no yes (No, Esc, a timeout, an unattended hold). Set by code.
    var declined: Bool? = nil
    /// Round 20 (A4): the short choices of Merlin's question (model text: a picked one is never the owner's own words).
    var choices: [String]? = nil

    static let maxSteps = 12

    /// Adds a step line, unless it repeats the last one; keeps the newest `maxSteps`.
    mutating func addStep(_ line: String) {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, steps?.last != t else { return }
        var list = steps ?? []
        list.append(t)
        if list.count > Self.maxSteps { list.removeFirst(list.count - Self.maxSteps) }
        steps = list
    }

    var isActive: Bool { state == .queued || state == .working || state == .waiting }

    /// "1:23" since the start (to the end, once it ended).
    func elapsedText(now: Date = Date()) -> String {
        guard let started else { return "0:00" }
        let s = max(0, Int((ended ?? now).timeIntervalSince(started)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    var costText: String { costUSD.map { String(format: "$%.2f", $0) } ?? "\(tokens / 1000)k tokens" }
}

/// One result of an agent's work, shown as a card under its answer: made from a tool's result only (never from the
/// model's own words). Stored with the job and the chat message, so every field a later round adds must be optional.
struct AgentCard: Codable, Equatable, Identifiable {
    var id = UUID()
    /// "email", "event", "note", "message", "file", "link", "contact" or "reminder".
    var kind: String
    var title: String
    var subtitle: String
    /// Short (at most `maxDetail` characters).
    var detail: String
    /// A Merlin note to open on a click.
    var note: String? = nil
    /// A web address or a file path to open on a click.
    var url: String? = nil
    /// An "Asked <agent>" card (`kind == "agent"`): the id of the agent that answered, so the card shows its picture
    /// after a rename. Nil on older cards: they show the plain symbol (never a match by name).
    var agentID: UUID? = nil

    static let maxDetail = 200
}

final class AgentPool: ObservableObject {
    static let size = 3
    static let maxQueue = 5
    static let historySize = 10
    static let dailyCapUSD = 3.0
    /// Unattended runs (schedule, event, agent) together may use at most this much of the day's cap.
    static let unattendedCapUSD = 1.5

    @Published private(set) var jobs: [AgentJobView] = []
    @Published private(set) var history: [AgentJobView] = []

    let profile: AgentLoop.Profile
    /// Fresh tools for one job: (the agent's name, to put in its dialogs) → tools, or nil if Merlin's actions aren't ready.
    private let makeTools: (String) -> AgentTools?
    private let saveNote: (String, String) -> String
    private let openNote: (String) -> Void
    private let report: (String) -> Void
    private let spend: AgentSpend
    private let store: UserDefaults
    static let historyKey = "agentHistory"
    private var loops: [UUID: AgentJobRunner] = [:]
    /// Makes the run of one job (tests: a fake). Nil: the real `AgentLoop`.
    var makeRunner: ((AgentJobView) -> AgentJobRunner)?
    /// The chat agents (set by `AgentBots`): a run that may ask agents gets `ask_agent` and `read_agent_messages`.
    weak var bots: AgentBots?
    /// Round 13, slice 2. The tools of each running job; the agent each caller waits for (one at a time); what its
    /// asked agents spent (part of its own cap); whose share (unattended or not) each job's money is; and the
    /// private-data marks of a job that ended (the caller takes them).
    private var jobTools: [UUID: AgentTools] = [:]
    private(set) var callees: [UUID: UUID] = [:]
    private var calleeSpent: [UUID: Double] = [:]
    private var unattendedMoney: [UUID: Bool] = [:]
    private var endMarks: [UUID: AgentMarks] = [:]
    /// Round 19 build 5, C4: the task memory (injected at launch; nil: nothing is recorded, as in every test that does
    /// not hand in its own temporary store), the tool names and the app-checked target of each job that ended (for its
    /// record), and how many jobs the pool took (started or queued), so a hand-off knows its job was really taken.
    var taskMemory: TaskMemory?
    private var endTools: [UUID: (names: [String], target: String?)] = [:]
    private(set) var accepted = 0
    /// The money each running job may still spend (its own cap): kept free in the day's total.
    private var reserves: [UUID: Double] = [:]
    /// The same, for the unattended jobs only (their own $1.50 share).
    private var unattendedReserves: [UUID: Double] = [:]
    /// What a chat agent asks of one job: its model, the full prompt (role and chat so far), and where the result goes.
    struct JobOptions {
        var model: String?
        /// The agent's effort ("low", "medium", "high"; `AgentBot.runEffort`). Nil: the CLI's own default.
        var effort: String?
        var prompt: String?
        var saveToNote = true
        var onEnd: ((AgentJobView) -> Void)?
        /// Keeps a fact in the chat agent's memory: (fact) → the line for the model. Nil: no `remember` tool.
        var remember: ((String) -> String)? = nil
        /// Who starts it. Nil: `.user`, unless a `start_agent` call is running now (`AgentOrigin.callerOrigin`).
        var origin: AgentOrigin? = nil
        /// Where an unattended run's dialogs wait (the agent's chat). Nil: an unattended dialog says no at once.
        var hold: ((AgentQuestion) -> Bool)? = nil
        /// The schedule tools of a user run (`schedule_task`, `list_schedules`, `cancel_schedule`). Nil: none.
        var schedules: AgentScheduleAccess? = nil
        /// Round 13, slice 2 (an asked agent): the job that asked (it waits), the chat agents above it (no loops), the
        /// marks it starts with, and its money and time (at most what the caller has left).
        var parent: UUID? = nil
        var chain: [UUID] = []
        var startMarks: AgentMarks? = nil
        var budgetCap: Double? = nil
        var timeCap: TimeInterval? = nil
        /// A job the quick loop handed over (`start_agent`, `AgentBots.handoff`): a user run (the panel, Chrome
        /// clicks, `remember`), with Merlin's own words as `userWords` and the quick run's marks as `startMarks`, but
        /// no `ask_agent` or `read_agent_messages`.
        var handoff = false
        /// Round 18, F1.5: a group-chat run. It is a user run, but its prompt holds other agents' answers: no Mac tools.
        var inGroup = false
        /// Merlin's own words for this run when they differ from the task (a handoff). Nil: the task.
        var userWords: String? = nil
        /// Round 19 build 5, C4: the owner's own typed or spoken words of this job, for the task memory (set only by
        /// `AgentBots.dispatch` for an attended run and by an agentless hand-off). Nil: the job records nothing. And
        /// whether its prompt held chat history (then the record keeps the words only, never the result).
        var recordWords: String? = nil
        var hadChat = false
        /// Round 19 build 5, C5: the PAST TASKS block for the owner's words (`pastBlock`), or nil.
        var pastTasks: String? = nil
        /// A schedule or event run that could start only inside 04:00–12:00 (it waited in the queue): it never
        /// starts, and this is called instead of `onEnd` (the routine gives its fire back for 12:00).
        var onSleep: (() -> Void)? = nil
        /// Round 13, slice 3: the taught task Merlin's words named (its steps are in `prompt`), and the agent's taught
        /// tasks by name for the `taught_task` tool (nil: no tool).
        var taughtStart: AgentTaughtRead? = nil
        var taughtLookup: ((String) -> AgentTaught?)? = nil
        /// Coordinator item A: the run starts private ONLY because of flagged messages in its chat, and their texts.
        var chatFlagOnly = false
        var chatFlagTexts: [String] = []
        /// Round 13, slice 4: Merlin's rules for the agent (a copy) and the reviewer of risky steps. No rules: no
        /// reviewer call at all.
        var rules: [String] = []
        var reviewer: AgentReviewer? = nil
        /// Repair 3, finding 4: the agent lost rules Merlin has not checked: every risky step asks (no reviewer call).
        var rulesUnchecked = false
        /// Round 13, slice 5: the role's hash when the whole role is in the prompt, and the store's suggestion card
        /// (nil: no `suggest_change`; set only for an attended run or a time routine).
        var roleRead: String? = nil
        var suggest: ((AgentSuggestCall) -> AgentToolResult)? = nil
        /// Round 16, slice 4: the run may suggest a new taught task (Merlin's own run in this chat), so the tool offers it.
        var suggestNew = false
    }
    private var options: [UUID: JobOptions] = [:]
    private var wroteNote: [UUID: String] = [:]
    /// The clock and calendar of the sleep check at the real start (tests: fakes).
    var now: () -> Date = { Date() }
    var calendar: Calendar = .autoupdatingCurrent
    private var slept: Set<UUID> = []
    static let sleepLine = "Not run now: no routine starts from 04:00 to 12:00 (your sleep). It runs once at 12:00."

    init(profile: AgentLoop.Profile = .worker, makeTools: @escaping (String) -> AgentTools?,
         saveNote: @escaping (String, String) -> String, openNote: @escaping (String) -> Void = { _ in },
         report: @escaping (String) -> Void, spend: AgentSpend = AgentSpend(), store: UserDefaults = .standard) {
        self.profile = profile
        self.store = store
        if let data = store.data(forKey: Self.historyKey), let saved = try? JSONDecoder().decode([AgentJobView].self, from: data) {
            history = Array(saved.prefix(Self.historySize))
        }
        self.makeTools = makeTools
        self.saveNote = saveNote
        self.openNote = openNote
        self.report = report
        self.spend = spend
    }

    var running: Int { jobs.filter { $0.state == .working || $0.state == .waiting }.count }
    var limitsLine: String {
        // S2b: the dollar part only while `MoneyGates.on`; off, money limits nothing ("Limits: 10 min a task, 3 at once.").
        MoneyGates.on
            ? "Limits: \(Int(profile.timeLimit / 60)) min" + (profile.budgetUSD.map { String(format: ", $%.2f", $0) } ?? "") + "."
            : "Limits: \(Int(profile.timeLimit / 60)) min a task, \(Self.size) at once."
    }

    /// Starts a job, or queues it. The line goes back to whoever asked (the quick loop, the card).
    @discardableResult
    func start(_ task: String) -> String { start(task, name: nil, botID: nil, options: JobOptions()) }

    /// A job for a chat agent: its own name, model and prompt; the result goes to `onEnd` (and to no note).
    @discardableResult
    func start(_ task: String, name: String?, botID: UUID?, options given: JobOptions) -> String {
        var opts = given
        let origin = opts.origin ?? AgentOrigin.callerOrigin ?? .user
        opts.origin = origin
        let task = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return "Give the agent a task." }
        if let parent = opts.parent {
            // An asked agent: its money comes out of the caller's (checked in `askInfo`), and it never waits in the
            // queue behind the caller that waits for it (no deadlock): no free place, no run.
            guard running < Self.size else { return "All agents are busy, try later." }
            guard jobs.contains(where: { $0.id == parent && $0.state != .queued }), callees[parent] == nil else { return "The agent that asked has ended." }
            let job = AgentJobView(id: UUID(), name: name ?? Self.name(for: task), task: task, state: .queued, step: "Starting",
                                   started: nil, ended: nil, tokens: 0, costUSD: nil, resultNote: nil, result: nil, botID: botID, origin: origin)
            options[job.id] = opts
            jobs.append(job)
            accepted += 1
            callees[parent] = job.id
            launch(job.id)
            return "Agent “\(job.name)” started."
        }
        guard !MoneyGates.on || Self.jobBudget(cap: Self.dailyCapUSD, today: spend.today, reserved: reserves.values.reduce(0, +), task: profile.budgetUSD ?? 0) != nil else {
            return String(format: "The agents can spend $%.2f a day, and the rest of today's money is taken. Try again tomorrow, or stop a running agent first.", Self.dailyCapUSD)
        }
        guard !MoneyGates.on || !origin.isUnattended || unattendedBudget() != nil else {
            return String(format: "Routines and agent-started tasks can spend $%.2f a day, and that share is used up. Nothing ran.", Self.unattendedCapUSD)
        }
        guard jobs.filter({ $0.state == .queued }).count < Self.maxQueue else {
            return "\(Self.maxQueue) agent tasks wait already. Nothing was added."
        }
        let job = AgentJobView(id: UUID(), name: name ?? Self.name(for: task), task: task, state: .queued, step: "Waiting for a free agent",
                               started: nil, ended: nil, tokens: 0, costUSD: nil, resultNote: nil, result: nil, botID: botID,
                               origin: origin)
        options[job.id] = opts
        jobs.append(job)
        accepted += 1
        if running < Self.size {
            launch(job.id)
            if slept.remove(job.id) != nil { return Self.sleepLine }
            return "Agent “\(job.name)” started. \(limitsLine)"
        }
        return "Agent “\(job.name)” waits: \(Self.size) agents are busy."
    }

    /// Stop: a working job ends now (its loop stops); a queued one leaves the queue.
    func stop(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        if jobs[i].state == .queued {
            var j = jobs.remove(at: i)
            j.state = .stopped
            j.step = "Stopped before it started"
            j.ended = Date()
            options.removeValue(forKey: id)?.onEnd?(j)
            remember(j)
        } else {
            loops[id]?.stop(force: false, reason: "you stopped it")
        }
        // A caller's Stop stops the agent it asked.
        if let c = callees[id] { loops[c]?.stop(force: false, reason: "the agent that asked was stopped") }
    }

    func stopAll() { jobs.map(\.id).forEach(stop) }

    /// Merlin quits: every agent ends now (no 3 s grace after the app is gone).
    func stopAllNow() {
        jobs.removeAll { $0.state == .queued }
        loops.values.forEach { $0.stop(force: true, reason: "you stopped it") }
    }

    /// A job's tools by its origin: the dialogs (panel or chat hold), the tools (no `remember` or routine tools
    /// unless a user run), the user's own words (none unless a user run) and the start marks (an event run starts
    /// private). Static, so the tests check it without a run.
    static func configure(_ tools: AgentTools, task: String, options opts: JobOptions) {
        let origin = opts.origin ?? .user
        tools.applyOrigin(origin)
        tools.hold = opts.hold
        tools.remember = origin.isUser ? opts.remember : nil
        tools.handoff = opts.handoff
        tools.inGroup = opts.inGroup
        tools.schedules = origin.isUser ? opts.schedules : nil
        if !origin.isUser { tools.startAgent = nil }
        if let m = opts.startMarks { tools.inheritMarks(m) }
        tools.chatFlagOnly = origin.isUser && opts.chatFlagOnly
        tools.chatFlagTexts = tools.chatFlagOnly ? opts.chatFlagTexts : []
        tools.taughtLookup = opts.taughtLookup
        // Repair 2, finding 5: a user run Merlin typed, or a routine whose stored task names it (`.schedule`, never an event).
        if let r = opts.taughtStart, origin.isUser || origin.isTimeRoutine { tools.noteTaught(r) }
        // The user's own words (not the role or the chat so far): the `remember` tool reads its cue only here. An
        // unattended run has none: nothing in it is "in your words".
        tools.userWords = origin.isUser ? (opts.userWords ?? task) : nil
        // Repair 2, R1: the rules of the whole chain (each list checked on its own; together they may pass 10 lines).
        tools.rules = AgentRules.merged(opts.rules.map { [$0] })
        tools.reviewer = tools.rules.isEmpty ? nil : opts.reviewer
        tools.rulesUnchecked = opts.rulesUnchecked
        // Slice 5: never for an event run or an asked agent (their input is foreign text).
        let maySuggest = origin == .user || origin.isTimeRoutine
        tools.suggestChange = maySuggest ? opts.suggest : nil
        tools.mayProposeNew = maySuggest && opts.suggestNew
        tools.roleRead = maySuggest ? opts.roleRead : nil
    }

    /// What one more unattended job may use of the $1.50 share (nil: the share is used up).
    private func unattendedBudget() -> Double? {
        Self.jobBudget(cap: Self.unattendedCapUSD, today: spend.unattendedToday, reserved: unattendedReserves.values.reduce(0, +), task: profile.budgetUSD ?? 0)
    }

    /// The money one more job may use: its task cap, or less when the day has less left; nil under $0.10.
    /// `reserved`: what the running jobs may still spend.
    static func jobBudget(cap: Double, today: Double, reserved: Double, task: Double) -> Double? {
        let left = cap - today - reserved
        guard left >= 0.10 else { return nil }
        return min(task, left)
    }

    // MARK: Asking an agent (round 13, slice 2)

    /// What a caller may give an agent it asks, now (main thread): its origin, its chat agent and the ones above it,
    /// whether it waits for one already, and the money and seconds it has left. Nil: it is not running.
    func askInfo(_ caller: UUID) -> AgentAskCaller? {
        guard let job = jobs.first(where: { $0.id == caller && $0.state != .queued }), let opts = options[caller] else { return nil }
        let own = loops[caller]?.liveCostUSD ?? 0
        let cap = profile.budgetUSD.map { min($0, (reserves[caller] ?? 0) + (calleeSpent[caller] ?? 0)) } ?? 0
        let money = cap - own - (calleeSpent[caller] ?? 0) - (jobTools[caller]?.reviewSpentUSD ?? 0)
        var limit = profile.timeLimit
        if let t = opts.timeCap { limit = min(limit, t) }
        let time = limit - (loops[caller]?.elapsed ?? 0)
        return AgentAskCaller(origin: opts.origin ?? .user, botID: job.botID, chain: opts.chain, busy: callees[caller] != nil,
                              // S2b: with the money switch off, the money left never reads below the ask floor.
                              moneyLeft: MoneyGates.on ? money : max(money, AgentAsk.minMoney), timeLeft: time, name: job.name, rules: opts.rules, rulesUnchecked: opts.rulesUnchecked)
    }

    /// The marks of a job that ended (once): its caller takes them.
    /// The money all running jobs keep free in the day's total (tests: nothing is left behind).
    var reservedUSD: Double { reserves.values.reduce(0, +) + unattendedReserves.values.reduce(0, +) }

    func takeMarks(_ id: UUID) -> AgentMarks? { endMarks.removeValue(forKey: id) }
    /// The same, without taking them (the chat flags an answer of a run that read private data).
    func peekMarks(_ id: UUID) -> AgentMarks? { endMarks[id] }

    /// True while this job runs (or waits for a free place).
    func isActive(_ id: UUID) -> Bool { jobs.contains { $0.id == id } }

    /// Tests only: the tools of a running job.
    func debugTools(_ id: UUID) -> AgentTools? { jobTools[id] }

    /// Opens a Merlin note by name (a note card's click).
    func open(note: String) { openNote(note) }

    /// Opens the note with the result of an ended job.
    func openResult(_ id: UUID) {
        guard let note = (history + jobs).first(where: { $0.id == id })?.resultNote else { return }
        openNote(note)
    }

    private func update(_ id: UUID, _ change: (inout AgentJobView) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    private func launch(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        let opts = options[id] ?? JobOptions()
        let origin = opts.origin ?? .user
        // The sleep window at the REAL start: a routine that waited in the queue past 04:00 doesn't start now. It
        // leaves quietly (no failure, no back-off, no history line) and its fire goes back for the 12:00 catch-up.
        if origin.scheduleID != nil, AgentWhen.inSleep(now(), calendar) {
            jobs.removeAll { $0.id == id }
            options[id] = nil
            slept.insert(id)
            opts.onSleep?()
            if let next = jobs.first(where: { $0.state == .queued }), running < Self.size { launch(next.id) }
            return
        }
        // An asked agent's money is moved out of its caller's reserve (it counts in the caller's share, once).
        let parent = opts.parent
        let moneyUnattended = parent.flatMap { unattendedMoney[$0] } ?? origin.isUnattended
        // S2b: with the money switch off, every job gets its task cap as a number for the log (nil reads as 0) and
        // money never fails a job.
        guard var budget = !MoneyGates.on ? profile.budgetUSD ?? 0
                : parent != nil ? min(opts.budgetCap ?? 0, profile.budgetUSD ?? 0)
                : Self.jobBudget(cap: Self.dailyCapUSD, today: spend.today, reserved: reserves.values.reduce(0, +), task: profile.budgetUSD ?? 0) else {
            finish(id, state: .failed, line: String(format: "The agents' $%.2f for today is used up. Try again tomorrow.", Self.dailyCapUSD))
            return
        }
        if MoneyGates.on && origin.isUnattended && parent == nil {
            guard let share = unattendedBudget() else {
                finish(id, state: .failed, line: String(format: "The $%.2f a day for routines and agent-started tasks is used up. Nothing ran.", Self.unattendedCapUSD))
                return
            }
            budget = min(budget, share)
        }
        guard let tools = makeTools(job.name) else {
            finish(id, state: .failed, line: "Merlin's tools aren't ready, so the agent didn't start.")
            return
        }
        tools.saveNote = { [weak self] note, text in
            let line = self?.saveNote(note, text) ?? "Notes aren't ready"
            DispatchQueue.main.async { self?.wroteNote[id] = note }
            return line
        }
        tools.startAgent = nil // an agent doesn't start agents
        Self.configure(tools, task: job.task, options: opts)
        if let bots, tools.mayAskAgents {
            tools.askAgent = { [weak bots, weak tools] name, task, marks in
                guard let bots else { return AgentAskReply(text: "No agents are ready.", isError: true) }
                return bots.ask(name, task: task, caller: id, marks: marks, cancelled: { tools?.cancelled ?? true })
            }
            tools.readAgentChat = { [weak bots] name, last in
                let read = { bots?.readChat(name, last: last) ?? AgentToolResult(text: "No agents are ready.", isError: true) }
                return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
            }
            // The memory slice: the run's own agent only (a job with no agent gets no tool).
            if let botID = job.botID {
                tools.searchHistory = { [weak bots] query in
                    let search = { bots?.searchHistory(query, bot: botID) ?? (AgentToolResult(text: "No agents are ready.", isError: true), false) }
                    return Thread.isMainThread ? search() : DispatchQueue.main.sync(execute: search)
                }
            }
        }
        jobTools[id] = tools
        unattendedMoney[id] = moneyUnattended
        if !tools.taughtRead.isEmpty { update(id) { $0.taughtRead = tools.taughtRead } }
        tools.onTaught = { [weak self] list in DispatchQueue.main.async { self?.update(id) { $0.taughtRead = list } } }
        tools.onStep = { [weak self] line in DispatchQueue.main.async { self?.update(id) { $0.step = line; $0.addStep(line) } } }
        // Repair 2, R2: a third blocked step stops the run; R6: what is left for a rule check.
        tools.onRuleStop = { [weak self] line in DispatchQueue.main.async { self?.loops[id]?.stop(force: false, reason: line) } }
        tools.onCard = { [weak self] card in
            DispatchQueue.main.async { self?.update(id) { $0.cards = ($0.cards ?? []) + [card] } }
        }
        tools.onAsk = { [weak self] asking in
            DispatchQueue.main.async {
                self?.update(id) { $0.state = asking ? .waiting : .working }
                // An asked agent waits for Merlin's yes: every caller up the chain (A→B→C) stops its clock too.
                self?.setHeld(above: id, asking)
            }
        }
        let loop: AgentJobRunner = makeRunner?(job) ?? AgentLoop()
        loops[id] = loop
        loop.onProgress = { [weak self] now, tokens in
            self?.update(id) {
                if let now { $0.step = now; $0.addStep(now) }
                $0.tokens = tokens
            }
        }
        update(id) {
            $0.state = .working
            $0.step = "Starting"
            $0.started = Date()
        }
        var jobProfile = profile
        jobProfile.effort = opts.effort.flatMap { AgentBot.efforts.contains($0) ? $0 : nil }
        if profile.budgetUSD != nil { jobProfile.budgetUSD = budget }
        if let cap = opts.timeCap { jobProfile.timeLimit = min(jobProfile.timeLimit, cap) }
        if let parent {
            reserves[parent] = (reserves[parent] ?? 0) - budget
            if moneyUnattended { unattendedReserves[parent] = (unattendedReserves[parent] ?? 0) - budget }
        }
        reserves[id] = budget
        if MoneyGates.on, profile.budgetUSD != nil { // off: no money left to run out of, so no `noBudgetLine`
            let cap = budget
            tools.reviewBudgetLeft = { [weak loop, weak tools] in
                cap - (loop?.liveCostUSD ?? 0) - (loop?.extraSpentUSD ?? 0) - (tools?.reviewSpentUSD ?? 0)
            }
        }
        if moneyUnattended { unattendedReserves[id] = budget }
        loop.run(opts.prompt ?? job.task, tools: tools, model: opts.model, profile: jobProfile, pastTasks: opts.pastTasks) { [weak self] outcome in
            guard let self else { return }
            let cost = loop.lastCostUSD
            // A stopped or capped run reports no cost: count all of its cap, so the day's limit holds. A caller's
            // cap already lost what its asked agents spent (they count it themselves, once).
            let asked = self.calleeSpent.removeValue(forKey: id) ?? 0
            // Round 13, slice 4: the rule checks' cost is the run's own spend too (the CLI's cost doesn't hold it).
            let reviewed = tools.reviewSpentUSD
            // S2b: off, a stopped run logs its estimate, not its full cap (the cap limits nothing then).
            let own = (cost ?? (MoneyGates.on ? max(0, budget - asked - reviewed) : loop.liveCostUSD)) + reviewed
            self.spend.add(own, unattended: moneyUnattended)
            self.reserves[id] = nil
            self.unattendedReserves[id] = nil
            // A held step that never got its late `onAsk(false)` (the job was stopped while its card waited): every
            // caller above starts its clock again.
            self.setHeld(above: id, false)
            if let parent, self.loops[parent] != nil {
                // The caller's reserve gets back what its asked agent didn't spend; its cap counts what it did.
                // Its own spend and what the agents it asked spent (A→B→C: C's cost reaches A too). A caller that
                // already ended keeps nothing under its id (no reserve left behind).
                let total = own + asked
                self.calleeSpent[parent, default: 0] += total
                self.reserves[parent] = (self.reserves[parent] ?? 0) + max(0, budget - total)
                if moneyUnattended { self.unattendedReserves[parent] = (self.unattendedReserves[parent] ?? 0) + max(0, budget - total) }
                self.loops[parent]?.extraSpentUSD = self.calleeSpent[parent] ?? 0
                if self.callees[parent] == id { self.callees[parent] = nil }
            }
            self.endMarks[id] = tools.marks
            self.endTools[id] = (tools.toolNames, tools.target)
            self.jobTools[id] = nil
            self.unattendedMoney[id] = nil
            let readList = tools.taughtRead
            let notices = tools.notices, readPrivate = tools.personalReadInRun
            self.update(id) {
                if !readList.isEmpty { $0.taughtRead = readList }
                if !notices.isEmpty { $0.notices = notices }
                if readPrivate { $0.readPrivate = true }
                $0.costUSD = cost.map { $0 + asked + reviewed }
                $0.tokens = loop.lastTokens
            }
            // Round 20 (A1): the one end truth (`TaskEnd.kind`). A pool job has no answer path in this round: its ASK:
            // end is stopped with the note, never done; a dialog that got no yes marks the job declined.
            let end = TaskEnd.kind(outcome, stopped: false, declined: tools.declined, armed: false)
            if end == .declined { self.update(id) { $0.declined = true } }
            switch outcome {
            case .done(let text) where end == .stopped && AgentRequest.spokenAsk(text) != nil:
                self.finish(id, state: .stopped, line: TaskEnd.askNote(AgentRequest.spokenAsk(text) ?? ""), result: text)
            case .done(let text):
                let stopped = text.hasPrefix("Stopped:") || end == .declined
                if let note = self.wroteNote[id] {
                    self.finish(id, state: stopped ? .stopped : .done, line: stopped ? text : "Wrote in the note \(note)", note: note)
                } else if stopped && text.count < 160 {
                    self.finish(id, state: .stopped, line: text)
                } else if !opts.saveToNote {
                    self.finish(id, state: stopped ? .stopped : .done, line: Self.firstLine(text), result: text)
                } else {
                    let note = Self.noteName(job.task)
                    _ = self.saveNote(note, Self.noteBody(task: job.task, result: text, cost: cost.map { String(format: "$%.2f", $0) } ?? "cost unknown"))
                    self.finish(id, state: stopped ? .stopped : .done, line: Self.firstLine(text), note: note)
                }
            case .question:
                self.finish(id, state: .failed, line: "It didn't read that as a task.")
            case .failed(let line):
                self.finish(id, state: .failed, line: line)
            }
        }
    }

    /// Sets `heldElsewhere` on every caller above this job (its parent, the parent's parent, …). Main thread.
    private func setHeld(above id: UUID, _ held: Bool) {
        var seen: Set<UUID> = [id]
        var next = options[id]?.parent
        while let p = next, seen.insert(p).inserted {
            jobTools[p]?.heldElsewhere = held
            next = options[p]?.parent
        }
    }

    private func finish(_ id: UUID, state: AgentJobView.State, line: String, note: String? = nil, result: String? = nil) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        var j = jobs.remove(at: i)
        j.state = state
        j.step = line.hasPrefix("Stopped: ") ? String(line.dropFirst(9)).capitalizedFirst : line
        j.ended = Date()
        j.resultNote = note
        j.result = result
        if let parent = options[id]?.parent, callees[parent] == id { callees[parent] = nil }
        // A caller that ended stops the agent it asked.
        if let c = callees[id] { loops[c]?.stop(force: false, reason: "the agent that asked has ended") }
        // Round 19 build 5, C4: read before `onEnd` (it takes the marks): the job's options, marks and tool facts.
        let recordOpts = options[id], recordMarks = endMarks[id], recordTools = endTools.removeValue(forKey: id)
        options.removeValue(forKey: id)?.onEnd?(j)
        loops[id] = nil
        wroteNote[id] = nil
        remember(j)
        record(j, options: recordOpts, marks: recordMarks, tools: recordTools)
        let verb = state == .done ? "done" : (state == .stopped ? "stopped" : "failed")
        report("Agent “\(j.name)” \(verb): \(j.step)" + (j.costUSD.map { String(format: " ($%.2f)", $0) } ?? ""))
        if let next = jobs.first(where: { $0.state == .queued }), running < Self.size { launch(next.id) }
    }

    /// Round 19 build 5, C4: one record for a job the owner typed or spoke (`recordWords`), at its one end point. A
    /// group run, a job with no own words, or no store: nothing. The words are the owner's only; the result is the
    /// app's line or the run's answer, and `TaskMemory.record` keeps it only for a clean run (its own gates).
    private func record(_ j: AgentJobView, options o: JobOptions?, marks: AgentMarks?, tools: (names: [String], target: String?)?) {
        guard let o, !o.inGroup, let words = o.recordWords, let memory = taskMemory, Thread.isMainThread else { return }
        let profile = profile
        MainActor.assumeIsolated {
            let run = TaskRun(words: words, resultText: j.result ?? j.step, note: j.resultNote, target: tools?.target,
                              toolNames: tools?.names, origin: o.origin, marks: marks, readPrivate: j.readPrivate == true,
                              hadChat: o.hadChat, webUngated: TaskMemory.webUngated(profile), ok: j.state == .done,
                              kind: o.handoff ? .handoff : .agent, botID: j.botID, jobID: j.id)
            _ = memory.record(run)
        }
    }

    /// Round 19 build 5, C5: the PAST TASKS block for the owner's own words, from the injected store (nil: none). Main thread.
    func pastBlock(_ words: String, origin: AgentOrigin) -> String? {
        guard let memory = taskMemory, Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { memory.pastTasks(for: words, origin: origin) }
    }

    private func remember(_ j: AgentJobView) {
        history.insert(j, at: 0)
        if history.count > Self.historySize { history.removeLast(history.count - Self.historySize) }
        if let data = try? JSONEncoder().encode(history) { store.set(data, forKey: Self.historyKey) }
    }

    // MARK: Words

    private static let small: Set<String> = ["a", "an", "the", "to", "of", "on", "in", "for", "and", "my", "me", "find", "please",
                                             "can", "you", "some", "about", "it", "them", "put", "with", "research", "look", "up"]

    /// Three words that name the task ("find five sources on price ceilings" → "Five sources price").
    static func name(for task: String) -> String {
        let words = task.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let picked = words.filter { !small.contains($0.lowercased()) }.prefix(3)
        let name = (picked.isEmpty ? words.prefix(3) : picked).joined(separator: " ")
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func noteName(_ task: String) -> String {
        "Agent – " + task.split(separator: " ").prefix(6).joined(separator: " ")
    }

    static func noteBody(task: String, result: String, cost: String) -> String {
        "Task: \(task)\n\n\(result)\n\n(Merlin agent, \(cost))"
    }

    static func firstLine(_ text: String) -> String {
        let line = (text.split(separator: "\n").first.map(String.init) ?? text)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
        return line.count > 90 ? String(line.prefix(90)) + "…" : line
    }

    /// Writes into the note the agent named (found as the user would find it), or a new one.
    static func liveSaveNote(_ note: String, _ text: String) -> String {
        guard let library = CommandRunner.shared?.library else { return "Notes aren't ready" }
        if let s = library.findSheet(note).sheet {
            return library.appendToSheet(s.id, text) ? "Added to the note \(s.name)" : "Couldn't write in \(s.name)"
        }
        guard let s = library.createSheet(named: note, markup: text) else { return "That note needs a name" }
        return "Saved in the note \(s.name)"
    }

    static func liveOpenNote(_ note: String) {
        _ = CommandRunner.shared?.run(.openNote(note))
    }

    /// Pictures only (`--agentsshot`): show these jobs as running, with no process behind them.
    func debugShow(_ list: [AgentJobView]) { jobs = list }

    /// One job in each state, for the dock's pictures and tests.
    static var fixtures: [AgentJobView] {
        let now = Date()
        func job(_ name: String, _ state: AgentJobView.State, _ step: String, _ ago: TimeInterval, cost: Double? = nil, note: String? = nil) -> AgentJobView {
            AgentJobView(id: UUID(), name: name, task: name.lowercased(), state: state, step: step, started: state == .queued ? nil : now - ago,
                         ended: [.done, .stopped, .failed].contains(state) ? now - 5 : nil, tokens: 24_000, costUSD: cost, resultNote: note, result: nil, botID: nil)
        }
        return [job("Price ceilings sources", .working, "Reading: econlib.org", 83),
                job("Email to Tom", .waiting, "Asks: send this email?", 20),
                job("Phone plans compared", .queued, "Waiting for a free agent", 0),
                job("Printing press history", .done, "Wrote in the note History", 312, cost: 0.12, note: "History"),
                job("Laptop prices", .stopped, "Stopped: you stopped it.", 40, cost: 0.03),
                job("Concert tickets", .failed, "It took over 10 min", 600, cost: 0.41)]
    }
}

/// What the agents spent today (UserDefaults), for the daily cap.
final class AgentSpend {
    private let defaults: UserDefaults
    private let key = "agentSpendToday"
    private let calendar = Calendar.current

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var today: Double {
        guard let d = defaults.dictionary(forKey: key), let day = d["day"] as? Double,
              calendar.isDateInToday(Date(timeIntervalSince1970: day)) else { return 0 }
        return d["usd"] as? Double ?? 0
    }

    /// What unattended runs (schedule, event, agent) spent today: part of `today`, with its own $1.50 share.
    var unattendedToday: Double {
        guard let d = defaults.dictionary(forKey: key), let day = d["day"] as? Double,
              calendar.isDateInToday(Date(timeIntervalSince1970: day)) else { return 0 }
        return d["unattended"] as? Double ?? 0
    }

    func add(_ usd: Double, unattended: Bool = false) {
        defaults.set(["day": Date().timeIntervalSince1970, "usd": today + usd,
                      "unattended": unattendedToday + (unattended ? usd : 0)], forKey: key)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
