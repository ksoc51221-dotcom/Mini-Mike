import AppKit
import Combine

// Round 13, slice 1: routines. An agent runs a task again by itself: once at a time, each day, Monday to Friday, or
// when something happens (an email from someone, a calendar event that starts, a new file in a folder). Each routine
// is made only in a user's own run, after a yes that shows the whole task, and fires through `AgentPool` with every
// cap and dialog rule; its runs are unattended (`AgentOrigin.schedule` / `.event`), so their questions wait in the
// agent's chat. No routine fires from 04:00 to 12:00 (the user's sleep). Missed times give at most one catch-up run.
// The fire time is on disk before a run starts, so a crash can never fire it twice.

/// When a routine runs.
enum AgentWhen: Codable, Equatable {
    case once(Date)
    case daily(hour: Int, minute: Int)
    case weekdays(hour: Int, minute: Int)
    /// A new email in Mail's inbox whose sender holds these words (an address or a name).
    case mailFrom(String)
    /// A calendar event starts whose title holds these words ("any": every event).
    case eventStart(String)
    /// A new file in this folder (an absolute path).
    case fileIn(String)

    var isEvent: Bool {
        switch self { case .mailFrom, .eventStart, .fileIn: return true; default: return false }
    }

    /// The sleep window: no routine fires from 04:00 to 12:00 local time.
    static let sleepHours = 4..<12
    static func inSleep(_ date: Date, _ calendar: Calendar) -> Bool { sleepHours.contains(calendar.component(.hour, from: date)) }
    static let sleepLine = "Merlin runs no routines from 04:00 to 12:00 (your sleep). Pick a time from 12:00 to 03:59."

    /// "daily 18:00", "weekdays 17:30", "once 2026-12-04 18:00", "mail from tutor@school.org", "event start any",
    /// "file in ~/Downloads" → the time or event, or the reason it is refused.
    static func parse(_ raw: String, now: Date, calendar: Calendar) -> (when: AgentWhen?, problem: String?) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let lower = text.lowercased()
        let help = "Write when as “once YYYY-MM-DD HH:MM”, “daily HH:MM”, “weekdays HH:MM”, “mail from <address or name>”, “event start <title words or any>” or “file in <folder>”."
        func clock(_ s: String) -> (Int, Int)? {
            guard let g = ActionCommand.match(#"^(\d{1,2}):(\d{2})$"#, s), g.count == 2, let h = Int(g[0]), let m = Int(g[1]),
                  (0...23).contains(h), (0...59).contains(m) else { return nil }
            return (h, m)
        }
        func rest(_ head: String) -> String? {
            guard lower.hasPrefix(head) else { return nil }
            let r = String(text.dropFirst(head.count)).trimmingCharacters(in: .whitespaces)
            return r.isEmpty ? nil : String(r.prefix(200))
        }
        for (head, daily) in [("daily ", true), ("weekdays ", false)] {
            guard lower.hasPrefix(head) else { continue }
            guard let hm = clock(String(lower.dropFirst(head.count))) else { return (nil, "The time must be HH:MM, like 18:00. " + help) }
            guard !sleepHours.contains(hm.0) else { return (nil, sleepLine) }
            return (daily ? .daily(hour: hm.0, minute: hm.1) : .weekdays(hour: hm.0, minute: hm.1), nil)
        }
        if lower.hasPrefix("once ") {
            guard let g = ActionCommand.match(#"^once (\d{4})-(\d{2})-(\d{2})[ t](\d{1,2}):(\d{2})$"#, lower), g.count == 5,
                  let y = Int(g[0]), let mo = Int(g[1]), let d = Int(g[2]), let h = Int(g[3]), let mi = Int(g[4]),
                  (0...23).contains(h), (0...59).contains(mi),
                  let date = calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi)),
                  calendar.component(.day, from: date) == d, calendar.component(.month, from: date) == mo
            else { return (nil, "The date must be YYYY-MM-DD HH:MM, like 2026-12-04 18:00. " + help) }
            guard !sleepHours.contains(h) else { return (nil, sleepLine) }
            guard date > now else { return (nil, "That time has passed. Pick a time in the future.") }
            return (.once(date), nil)
        }
        if let who = rest("mail from ") { return (.mailFrom(who), nil) }
        if let words = rest("event start ") { return (.eventStart(words.lowercased() == "any" ? "any" : words), nil) }
        if let path = rest("file in ") {
            let full = (path as NSString).expandingTildeInPath
            guard full.hasPrefix("/") else { return (nil, "Give the folder as a full path, like ~/Downloads.") }
            return (.fileIn((full as NSString).standardizingPath), nil)
        }
        return (nil, help)
    }

    /// The line the user reads (the dialog, the Routines list).
    func label(_ calendar: Calendar = .current) -> String {
        func hm(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
        switch self {
        case .once(let d):
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_GB"); f.calendar = calendar; f.timeZone = calendar.timeZone
            f.dateFormat = "EEEE d MMMM yyyy 'at' HH:mm"
            return "Once, on " + f.string(from: d)
        case .daily(let h, let m): return "Every day at " + hm(h, m)
        case .weekdays(let h, let m): return "Monday to Friday at " + hm(h, m)
        case .mailFrom(let who): return "When an email from “\(who)” arrives (checked every 10 minutes while Mail is open)"
        case .eventStart(let w): return w == "any" ? "When a calendar event starts" : "When a calendar event with “\(w)” in its title starts"
        case .fileIn(let path): return "When a file is added to \((path as NSString).abbreviatingWithTildeInPath) (checked every 5 minutes)"
        }
    }

    /// A short form for a chat line ("Routine: every day at 18:00").
    var short: String {
        switch self {
        case .once: return "once"
        case .daily(let h, let m): return String(format: "every day at %02d:%02d", h, m)
        case .weekdays(let h, let m): return String(format: "weekdays at %02d:%02d", h, m)
        case .mailFrom(let who): return "email from \(who)"
        case .eventStart(let w): return w == "any" ? "calendar event" : "event “\(w)”"
        case .fileIn(let p): return "new file in \((p as NSString).lastPathComponent)"
        }
    }
}

/// One routine of one agent, on disk in schedules.json beside the chats.
struct AgentSchedule: Codable, Identifiable, Equatable {
    let id: UUID
    var botID: UUID
    /// The task, exactly as the user approved it; each run gets this text and nothing else as its task.
    var task: String
    var when: AgentWhen
    var created: Date
    /// False: a one-time routine that ran (kept for its last result until cancelled).
    var active: Bool
    /// When it fired last (written before the run starts).
    var lastFire: Date?
    /// The day of `firesThatDay` ("2026-12-02").
    var firesDay: String?
    var firesThatDay: Int
    var lastResult: String?
    /// Events: the last check, and the items known then (nil until the first check, which only records).
    var lastPoll: Date?
    var seen: [String]?
    /// Back-off after failed runs: how many failed in a row, and the time before which it doesn't fire.
    var failStreak: Int?
    var waitUntil: Date?

    init(id: UUID = UUID(), botID: UUID, task: String, when: AgentWhen, created: Date) {
        self.id = id; self.botID = botID; self.task = task; self.when = when; self.created = created
        active = true; firesThatDay = 0
    }

    /// The id the model and the user see: its first 8 characters.
    var shortID: String { String(id.uuidString.prefix(8)).lowercased() }

    static func dayKey(_ d: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Fires still allowed on the day of `now` (6 a day).
    func firesLeft(_ now: Date, _ calendar: Calendar) -> Int {
        firesDay == Self.dayKey(now, calendar) ? max(0, AgentScheduleStore.maxFiresPerDay - firesThatDay) : AgentScheduleStore.maxFiresPerDay
    }

    /// The first time slot after `date` (nil for an event routine, or a one-time routine that ran). `Calendar.nextDate`,
    /// never 86,400 s: a day with a clock change is still one day, and a repeated hour counts once.
    func nextSlot(after date: Date, _ calendar: Calendar) -> Date? {
        switch when {
        case .once(let d): return lastFire == nil && active ? d : nil
        case .daily(let h, let m):
            return calendar.nextDate(after: date, matching: DateComponents(hour: h, minute: m), matchingPolicy: .nextTime,
                                     repeatedTimePolicy: .first, direction: .forward)
        case .weekdays(let h, let m):
            var d = date
            for _ in 0..<8 {
                guard let n = calendar.nextDate(after: d, matching: DateComponents(hour: h, minute: m), matchingPolicy: .nextTime,
                                                repeatedTimePolicy: .first, direction: .forward) else { return nil }
                if !calendar.isDateInWeekend(n) { return n }
                d = n
            }
            return nil
        default: return nil
        }
    }

    /// The next run, for the Routines list (nil: an event routine or nothing more).
    func nextRun(now: Date, _ calendar: Calendar) -> Date? {
        guard active, let slot = nextSlot(after: lastFire ?? created, calendar) else { return nil }
        guard slot <= now else { return slot }
        // Missed: one catch-up now, or at 12:00 when now is in the sleep window.
        return AgentWhen.inSleep(now, calendar) ? calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) : now
    }

    /// The waits after 1, 2, 3 or more failed runs in a row (a done run resets them).
    static let backoff: [TimeInterval] = [15 * 60, 60 * 60, 4 * 60 * 60]

    /// False while a back-off wait runs.
    func mayFire(_ now: Date) -> Bool { waitUntil.map { now >= $0 } ?? true }

    /// A slot missed by more than this is a catch-up run (the timer ticks each 30 s).
    static let grace: TimeInterval = 5 * 60

    struct Fire: Equatable {
        let id: UUID
        let catchUp: Bool
    }

    /// The time routines due now: pure, with the clock and the calendar given. Nothing in the sleep window; each
    /// routine at most once a call, however many slots it missed (one catch-up, never a backlog); at most 6 a day.
    static func due(_ list: [AgentSchedule], now: Date, calendar: Calendar) -> [Fire] {
        guard !AgentWhen.inSleep(now, calendar) else { return [] }
        return list.compactMap { s in
            guard s.active, !s.when.isEvent, s.firesLeft(now, calendar) > 0, s.mayFire(now),
                  let slot = s.nextSlot(after: s.lastFire ?? s.created, calendar), slot <= now else { return nil }
            return Fire(id: s.id, catchUp: now.timeIntervalSince(slot) > grace)
        }
    }

    /// Words in the user's own request that ask for a routine (`schedule_task` works only with one of them).
    static func hasCue(_ words: String) -> Bool {
        let w = words.lowercased().replacingOccurrences(of: "’", with: "'")
        let patterns = [#"(?<![a-z])(every|each|daily|weekday|weekdays|tomorrow|schedule|scheduled|routine|routines|remind me)(?![a-z])"#,
                        #"(?<![a-z])at \d{1,2}(:\d{2}|\s?(am|pm))?(?![\d])"#,
                        #"(?<![a-z])when(ever)?(?![a-z]).{0,80}?(?<![a-z])(arrives?|comes?( in)?|starts?|is added|are added|gets? added|lands?|appears?)(?![a-z])"#]
        return patterns.contains { w.range(of: $0, options: .regularExpression) != nil }
    }
}

/// The routines on disk. All on the main thread. A file that can't be read is kept as it is and never written over.
final class AgentScheduleStore: ObservableObject {
    static let maxActive = 10
    static let maxFiresPerDay = 6
    /// The longest task: all of it fits in the yes dialog.
    static let maxTask = 600

    @Published private(set) var schedules: [AgentSchedule] = []
    /// The file exists but could not be read: nothing is written over it until it is fixed or removed.
    private(set) var unreadable = false
    let file: URL

    init(folder: URL) {
        file = folder.appendingPathComponent("schedules.json")
        load()
    }

    func load() {
        guard FileManager.default.fileExists(atPath: file.path) else { schedules = []; unreadable = false; return }
        if let data = try? Data(contentsOf: file), let list = try? Self.decoder.decode([AgentSchedule].self, from: data) {
            schedules = list
            unreadable = false
        } else {
            schedules = []
            unreadable = true
        }
    }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }()

    /// Writes the list; false (and nothing written) when the file was unreadable or the write failed.
    @discardableResult
    private func save(_ list: [AgentSchedule]) -> Bool {
        guard !unreadable, let data = try? Self.encoder.encode(list) else { return false }
        do { try data.write(to: file, options: .atomic) } catch { return false }
        schedules = list
        return true
    }

    var activeCount: Int { schedules.filter(\.active).count }
    func of(bot: UUID) -> [AgentSchedule] { schedules.filter { $0.botID == bot } }

    /// A routine by its id or its 8-character short id.
    func find(_ token: String) -> AgentSchedule? {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.count >= 8 else { return nil }
        let hits = schedules.filter { $0.id.uuidString.lowercased() == t || $0.shortID == t }
        return hits.count == 1 ? hits[0] : nil
    }

    /// Adds a routine: nil when saved, else the reason (the limit, an unreadable file).
    func add(_ s: AgentSchedule) -> String? {
        guard !unreadable else { return "Merlin can't read its routines file, so it changes nothing in it. Nothing was set up." }
        guard activeCount < Self.maxActive else { return "There are \(Self.maxActive) routines already. Cancel one first. Nothing was set up." }
        return save(schedules + [s]) ? nil : "Merlin couldn't save the routine. Nothing was set up."
    }

    @discardableResult
    func cancel(_ id: UUID) -> Bool {
        guard schedules.contains(where: { $0.id == id }) else { return false }
        return save(schedules.filter { $0.id != id })
    }

    /// An agent was deleted: its routines go too.
    func removeAll(bot: UUID) {
        if schedules.contains(where: { $0.botID == bot }) { save(schedules.filter { $0.botID != bot }) }
    }

    @discardableResult
    private func change(_ id: UUID, _ edit: (inout AgentSchedule) -> Void) -> Bool {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return false }
        var list = schedules
        edit(&list[i])
        return save(list)
    }

    /// The fire, on disk BEFORE the run starts (false: not written, so the caller starts nothing). Also the event
    /// check that found it (`seen`, `polled`).
    func markFired(_ id: UUID, at now: Date, calendar: Calendar, seen: [String]? = nil, polled: Date? = nil) -> Bool {
        change(id) { s in
            s.lastFire = now
            let day = AgentSchedule.dayKey(now, calendar)
            s.firesThatDay = s.firesDay == day ? s.firesThatDay + 1 : 1
            s.firesDay = day
            if case .once = s.when { s.active = false }
            if let seen { s.seen = seen }
            if let polled { s.lastPoll = polled }
            s.lastResult = "Running…"
        }
    }

    /// An event check that fired nothing: what it saw, and when.
    func recordPoll(_ id: UUID, at now: Date, seen: [String]?) {
        guard let s = schedules.first(where: { $0.id == id }), s.lastPoll != now || s.seen != seen else { return }
        change(id) { $0.lastPoll = now; if let seen { $0.seen = seen } }
    }

    /// A run ended. Failed (or stopped by a cap): the next fire waits 15 min, then 1 h, then 4 h. Done: no wait.
    /// The user's own Stop changes nothing.
    func recordEnd(_ id: UUID, state: AgentJobView.State, line: String, userStopped: Bool, at now: Date) {
        change(id) { s in
            s.lastResult = String(((state == .done ? "" : state.rawValue.capitalized + ": ") + line).prefix(160))
            if state == .done {
                s.failStreak = nil
                s.waitUntil = nil
            } else if state == .failed || (state == .stopped && !userStopped) {
                let n = (s.failStreak ?? 0) + 1
                s.failStreak = n
                s.waitUntil = now.addingTimeInterval(AgentSchedule.backoff[min(n, AgentSchedule.backoff.count) - 1])
            }
        }
    }

    func record(_ id: UUID, result: String) {
        change(id) { $0.lastResult = String(result.prefix(160)) }
    }

    /// Pictures only (`--agentsshot`): a routine shown with a last result.
    func debugAdd(_ s: AgentSchedule) { schedules.append(s) }
}

/// What `schedule_task`, `list_schedules` and `cancel_schedule` may use in one user run (set by `AgentBots.send`).
struct AgentScheduleAccess {
    let store: AgentScheduleStore
    /// The agent of this run ("this agent" when the call names none).
    let botID: UUID
    let botName: String
    /// Another agent by name → (id, name), or nil.
    var findBot: (String) -> (id: UUID, name: String)?
    /// An agent's name by its id (the list).
    var nameOf: (UUID) -> String? = { _ in nil }
    var now: () -> Date = { Date() }
    var calendar: Calendar = .current
    /// The yes/no before a routine is made (tests set a fake).
    var confirm: (AgentQuestion) -> Bool = { AgentDialog.ask($0) }
    /// Checks the source of an event routine while the user is there (a folder can be read; Mail or the calendar can
    /// be asked): nil, or why it can't be watched. Live: `AgentEvents.livePrepare`.
    var prepare: (AgentWhen) -> String? = { _ in nil }
}

/// The clock of the routines: a timer each 30 s on the main run loop (started at launch, never by a test flag).
/// Each tick fires the time routines that are due and checks the event routines whose interval passed.
final class AgentScheduler {
    nonisolated(unsafe) static var shared: AgentScheduler?
    static let tickSeconds: TimeInterval = 30

    let store: AgentScheduleStore
    let events: AgentEventBackends
    var now: () -> Date
    var calendar: Calendar
    /// Starts one run: (routine, event data or nil, catch-up?) → (started?, the line). Live: `AgentBots.runRoutine`.
    let start: (AgentSchedule, String?, Bool) -> (started: Bool, line: String)
    /// Live: event checks run on a background queue (AppleScript, EventKit, the disk); tests: in line.
    var checkInBackground = false
    private var timer: Timer?
    private var checking = false

    init(store: AgentScheduleStore, events: AgentEventBackends, now: @escaping () -> Date = { Date() }, calendar: Calendar = .current,
         start: @escaping (AgentSchedule, String?, Bool) -> (started: Bool, line: String)) {
        self.store = store
        self.events = events
        self.now = now
        self.calendar = calendar
        self.start = start
    }

    /// The app's scheduler, at launch (a normal launch only: no test flag reads the real Agents folder).
    static func startLive(bots: AgentBots) {
        guard Migration.isNormalLaunch(CommandLine.arguments), shared == nil else { return }
        let s = AgentScheduler(store: bots.schedules, events: .live) { [weak bots] sched, data, catchUp in
            bots?.runRoutine(sched, data: data, catchUp: catchUp) ?? (false, "The agents aren't ready.")
        }
        s.checkInBackground = true
        shared = s
        s.resume()
    }

    func resume() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.tickSeconds, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// One tick (tests call it with a fake clock).
    func tick() {
        guard !store.unreadable else { return }
        let t = now()
        for fire in AgentSchedule.due(store.schedules, now: t, calendar: calendar) {
            fireOne(fire.id, at: t, data: nil, catchUp: fire.catchUp)
        }
        checkEvents(at: t)
    }

    /// Writes the fire first; only then starts the run. A refused run uses the fire up (one line in the chat, no retry).
    private func fireOne(_ id: UUID, at t: Date, data: String?, catchUp: Bool, seen: [String]? = nil, polled: Date? = nil) {
        guard store.markFired(id, at: t, calendar: calendar, seen: seen, polled: polled),
              let s = store.schedules.first(where: { $0.id == id }) else { return }
        let r = start(s, data, catchUp)
        if !r.started { store.record(id, result: "Not run: " + r.line) }
    }

    private func checkEvents(at t: Date) {
        guard !checking, !AgentWhen.inSleep(t, calendar) else { return }
        let list = store.schedules.filter { s in
            s.active && s.when.isEvent && s.firesLeft(t, calendar) > 0 && s.mayFire(t)
                && (s.lastPoll.map { t.timeIntervalSince($0) >= AgentEvents.interval(s.when) } ?? true)
        }
        guard !list.isEmpty else { return }
        let backends = events
        let apply: ([(AgentSchedule, AgentEvents.Check)]) -> Void = { [weak self] results in
            guard let self else { return }
            self.checking = false
            for (s, c) in results where c.checked {
                if let data = c.data { self.fireOne(s.id, at: t, data: data, catchUp: false, seen: c.seen, polled: t) }
                else { self.store.recordPoll(s.id, at: t, seen: c.seen) }
            }
        }
        checking = true
        if checkInBackground {
            DispatchQueue.global(qos: .utility).async {
                let results = list.map { ($0, AgentEvents.check($0, now: t, backends: backends)) }
                DispatchQueue.main.async { apply(results) }
            }
        } else {
            apply(list.map { ($0, AgentEvents.check($0, now: t, backends: backends)) })
        }
    }
}
