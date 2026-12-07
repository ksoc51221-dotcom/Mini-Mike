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
    /// True when the last result may hold private data (`list_schedules` then marks its caller as private).
    var lastResultIsPrivate: Bool {
        guard let r = lastResult, !r.isEmpty else { return false }
        return lastPrivate ?? when.isEvent
    }
    /// The day of `firesThatDay` ("2026-12-02").
    var firesDay: String?
    var firesThatDay: Int
    var lastResult: String?
    /// Item C: the last result comes from a run that read private data. Nil on older files: an event routine's
    /// non-empty last result counts as private (its run started private).
    var lastPrivate: Bool? = nil
    /// Events: the last check, and the items known then (nil until the first check, which only records).
    var lastPoll: Date?
    var seen: [String]?
    /// Back-off after failed runs: how many failed in a row, and the time before which it doesn't fire.
    var failStreak: Int?
    var waitUntil: Date?
    /// Repair 2, R1: the agent whose chat created this routine (its rules apply to each run, read at run time). Nil
    /// on older files: the target agent.
    var creator: UUID? = nil
    /// Pre-install review 5: the creator agent was deleted: a frozen copy of its rules then (used instead of the
    /// live lookup). Nil: the creator lives (or none).
    var creatorRules: [String]? = nil
    /// Repair 4, finding 2: the deleted creator was in the lost-rules state: each risky step of a run asks. It stays
    /// until the routine is cancelled (no sheet can clear it). Nil: no.
    var creatorRulesUnchecked: Bool? = nil
    /// Repair C3: the routine was made in a Tab + Q hand-off run, started through this agent (Merlin). Each run reads that
    /// agent's rules and lost-rules state NOW, as its own list (never merged into `creatorRules`). Nil: older files, and
    /// every routine made in a typed chat. `freezeCreator` never touches it.
    var starter: UUID? = nil
    /// Repair 4, finding 6: event checks that could not read their source, in a row (nil: none). Each one waits the
    /// back-off before the next check; the third puts one line in the agent's chat; a good read clears it.
    var readFails: Int? = nil
    /// Repair 2, finding 2: a calendar routine's events found but not run yet (a busy agent, a fire deferred by the
    /// sleep window): the next check looks back to here (at most `AgentEvents.maxLookBack`), so they are the one
    /// catch-up, never lost. Nil: none waits.
    var pendingSince: Date? = nil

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

extension AgentSchedule {
    /// Words in the user's own request that ask to cancel a routine: a verb (cancel, stop, delete, remove, turn off,
    /// end, drop) and a routine word (routine, schedule, reminder, …) both in Merlin's words. `cancel_schedule` works
    /// only with them, and still asks first.
    static func hasCancelCue(_ words: String) -> Bool {
        let w = words.lowercased().replacingOccurrences(of: "’", with: "'")
        let verb = #"(?<![a-z])(cancel|cancell?ing|stop|delete|remove|turn off|switch off|end|drop|get rid of|unschedule)(?![a-z])"#
        let noun = #"(?<![a-z])(routines?|schedules?|scheduled|reminders?|daily|recurring|repeat(ing)?|automation)(?![a-z])"#
        return w.range(of: verb, options: .regularExpression) != nil && w.range(of: noun, options: .regularExpression) != nil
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
        if let data = try? Data(contentsOf: file), let lossy = try? Self.decoder.decode([AgentLossy<AgentSchedule>].self, from: data) {
            // Repair 2, finding 9: an entry that fails to decode or that `sanitized` drops is kept in a copy of the
            // file (schedules.json.bad-<date>) before the next save can write over it.
            let list = lossy.compactMap(\.value)
            schedules = Self.sanitized(list)
            unreadable = false
            if schedules.count < lossy.count, AgentFileDrops.keepBadCopy(of: file) != nil { save(schedules) }
        } else {
            schedules = []
            unreadable = true
        }
    }

    /// A hand-edited file is checked like a new routine: an entry that a yes could never have made is dropped (a task
    /// too long for the dialog, a daily time in the sleep window or out of range, an empty event, a second copy of an
    /// id, an 11th active one); counters are clamped (a failed-run streak 0…3, fires that day 0…6).
    static func sanitized(_ list: [AgentSchedule]) -> [AgentSchedule] {
        var ids = Set<UUID>()
        var active = 0
        var out: [AgentSchedule] = []
        for var s in list {
            let task = s.task.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty, task.count <= maxTask, !ids.contains(s.id) else { continue }
            switch s.when {
            case .daily(let h, let m), .weekdays(let h, let m):
                guard (0...23).contains(h), (0...59).contains(m), !AgentWhen.sleepHours.contains(h) else { continue }
            case .once: break // never fires in the sleep window anyway (`due`)
            case .mailFrom(let w), .eventStart(let w):
                let t = w.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, t.count <= 200 else { continue }
            case .fileIn(let path):
                guard path.hasPrefix("/"), path.count <= 1024 else { continue }
            }
            if s.active {
                guard active < maxActive else { continue }
                active += 1
            }
            s.failStreak = s.failStreak.map { min(max($0, 0), AgentSchedule.backoff.count) }
            s.firesThatDay = min(max(s.firesThatDay, 0), maxFiresPerDay)
            if let seen = s.seen, seen.count > AgentEvents.maxFiles { s.seen = Array(seen.suffix(AgentEvents.maxFiles)) }
            ids.insert(s.id)
            out.append(s)
        }
        return out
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

    /// The routines an agent created for other agents (the delete dialog counts them).
    func createdForOthers(by bot: UUID) -> [AgentSchedule] { schedules.filter { $0.creator == bot && $0.botID != bot } }

    /// Pre-install review 5: the creator agent is deleted: its routines for other agents keep its rules as they are now.
    func freezeCreator(_ bot: UUID, rules: [String], unchecked: Bool = false) {
        guard !createdForOthers(by: bot).isEmpty else { return }
        _ = save(schedules.map { s in
            guard s.creator == bot && s.botID != bot else { return s }
            var c = s; c.creatorRules = rules; c.creatorRulesUnchecked = unchecked ? true : nil; return c
        })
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
        if let before = schedules.first(where: { $0.id == id }) { preFire[id] = before }
        return change(id) { s in
            s.lastFire = now
            let day = AgentSchedule.dayKey(now, calendar)
            s.firesThatDay = s.firesDay == day ? s.firesThatDay + 1 : 1
            s.firesDay = day
            if case .once = s.when { s.active = false }
            if let seen { s.seen = seen }
            if let polled { s.lastPoll = polled }
            s.pendingSince = nil
            s.lastResult = "Running…"
            s.lastPrivate = false
        }
    }

    /// The routine as it was before its last fire (memory only; gone after a quit, so a crash never fires twice).
    private var preFire: [UUID: AgentSchedule] = [:]
    static let sleepDeferLine = "Not run: it could start only after 04:00 (your sleep). It runs once at 12:00."

    /// A fire whose run could not start before 04:00 (it waited in the queue): the fire is given back, so it is the
    /// one catch-up at 12:00, not lost. The day's count, the one-time state and an event's cursor go back too.
    @discardableResult
    func unfire(_ id: UUID) -> Bool {
        guard let before = preFire.removeValue(forKey: id) else { return false }
        return change(id) { s in
            // The calendar check looks back to the deferred fire's events at 12:00 (finding 2).
            if case .eventStart = s.when, let fired = s.lastFire {
                let from = fired.addingTimeInterval(-AgentEvents.eventWindow)
                s.pendingSince = min(before.pendingSince ?? from, from)
            }
            s.lastFire = before.lastFire
            s.firesDay = before.firesDay
            s.firesThatDay = before.firesThatDay
            s.active = before.active
            s.seen = before.seen
            s.lastPoll = before.lastPoll
            s.lastResult = Self.sleepDeferLine
            s.lastPrivate = false
        }
    }

    /// A calendar check found events its busy agent couldn't run: the next check looks back to `from` (finding 2).
    func recordPending(_ id: UUID, from: Date) {
        guard let s = schedules.first(where: { $0.id == id }), case .eventStart = s.when else { return }
        let since = min(s.pendingSince ?? from, from)
        guard since != s.pendingSince else { return }
        change(id) { $0.pendingSince = since }
    }

    func clearPending(_ id: UUID) {
        guard schedules.first(where: { $0.id == id })?.pendingSince != nil else { return }
        change(id) { $0.pendingSince = nil }
    }

    /// Repair 4, finding 6: a check that could not read its source: the cursor and `lastPoll` stay, the next check
    /// waits 15 min, then 1 h, then 4 h. The count in a row.
    @discardableResult
    func recordFailedRead(_ id: UUID, at now: Date) -> Int {
        var n = 0
        change(id) { s in
            n = max(0, s.readFails ?? 0) + 1
            s.readFails = n
            s.waitUntil = now.addingTimeInterval(AgentSchedule.backoff[min(n, AgentSchedule.backoff.count) - 1])
        }
        return n
    }

    /// A check that read its source: the failed reads are over.
    func clearReadFails(_ id: UUID) {
        guard schedules.first(where: { $0.id == id })?.readFails != nil else { return }
        change(id) { $0.readFails = nil }
    }

    /// An event check that fired nothing: what it saw, and when.
    func recordPoll(_ id: UUID, at now: Date, seen: [String]?) {
        guard let s = schedules.first(where: { $0.id == id }), s.lastPoll != now || s.seen != seen else { return }
        change(id) { $0.lastPoll = now; if let seen { $0.seen = seen } }
    }

    /// A run ended. Failed (or stopped by a cap): the next fire waits 15 min, then 1 h, then 4 h. Done: no wait.
    /// The user's own Stop changes nothing.
    func recordEnd(_ id: UUID, state: AgentJobView.State, line: String, userStopped: Bool, at now: Date, privateRun: Bool = false) {
        preFire[id] = nil
        change(id) { s in
            s.lastResult = String(((state == .done ? "" : state.rawValue.capitalized + ": ") + line).prefix(160))
            s.lastPrivate = privateRun
            if state == .done {
                s.failStreak = nil
                s.waitUntil = nil
            } else if state == .failed || (state == .stopped && !userStopped) {
                let n = max(0, s.failStreak ?? 0) + 1
                s.failStreak = n
                s.waitUntil = now.addingTimeInterval(AgentSchedule.backoff[min(max(n, 1), AgentSchedule.backoff.count) - 1])
            }
        }
    }

    func record(_ id: UUID, result: String) {
        change(id) { $0.lastResult = String(result.prefix(160)); $0.lastPrivate = false }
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
    var calendar: Calendar = .autoupdatingCurrent
    /// Repair C3: in a Tab + Q hand-off run to an agent that is not Merlin, the agent the run was started through. A
    /// routine made in that run records it (`stamp`); its runs read that agent's rules then. Nil: a typed chat, unchanged.
    var starter: UUID? = nil

    /// Repair C3: a NEW routine made in this run records the starter (its rules are read at each run, not copied here).
    func stamp(_ s: inout AgentSchedule) {
        if let starter { s.starter = starter }
    }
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
    /// The routine's agent can take a run now (no job of it runs or waits). Checked BEFORE the fire is written, so a
    /// busy agent leaves the fire due (the next tick tries again) and an event's cursor where it was. Live:
    /// `AgentBots.runningJob`.
    var isFree: (AgentSchedule) -> Bool = { _ in true }
    /// Repair 4, finding 6: a fixed line for the routine's agent's chat (the failed-read line). Live: `AgentBots`.
    var postLine: (AgentSchedule, String) -> Void = { _, _ in }
    private var timer: Timer?
    private var checking = false

    init(store: AgentScheduleStore, events: AgentEventBackends, now: @escaping () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent,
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
        s.isFree = { [weak bots] sched in bots?.runningJob(sched.botID) == nil }
        s.postLine = { [weak bots] sched, line in bots?.postRoutineLine(line, to: sched.botID) }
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
    /// Nothing at all (the fire stays due) when the clock NOW is in the sleep window or the agent is busy: false.
    @discardableResult
    private func fireOne(_ id: UUID, at t: Date, data: String?, catchUp: Bool, seen: [String]? = nil, polled: Date? = nil) -> Bool {
        guard !AgentWhen.inSleep(now(), calendar), let before = store.schedules.first(where: { $0.id == id }), isFree(before) else { return false }
        guard store.markFired(id, at: t, calendar: calendar, seen: seen, polled: polled),
              let s = store.schedules.first(where: { $0.id == id }) else { return false }
        let r = start(s, data, catchUp)
        if !r.started, store.schedules.first(where: { $0.id == id })?.lastResult != AgentScheduleStore.sleepDeferLine { store.record(id, result: "Not run: " + r.line) }
        return true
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
            // The clock again, now (a check begun at 03:59:50 may end after 04:00): in the window nothing fires and
            // no cursor moves, so the 12:00 check finds the same items.
            guard !AgentWhen.inSleep(self.now(), self.calendar) else { return }
            for (s, c) in results where c.checked {
                // Repair 4, finding 6: a failed read moves nothing (no lastPoll, no cursor, no cleared look-back); a
                // calendar routine looks back over the outage at the next good read (at most 12 hours).
                if c.failed {
                    if case .eventStart = s.when { self.store.recordPending(s.id, from: AgentEvents.eventFrom(s, now: t)) }
                    if self.store.recordFailedRead(s.id, at: t) == AgentEvents.failsBeforeLine {
                        self.postLine(s, AgentEvents.failedReadLine(s.when))
                    }
                    continue
                }
                self.store.clearReadFails(s.id)
                if let data = c.data {
                    // A busy agent: the cursor stays, the next check (after the interval) finds the items again.
                    if !self.fireOne(s.id, at: t, data: data, catchUp: false, seen: c.seen, polled: t) {
                        self.store.recordPoll(s.id, at: t, seen: nil)
                        self.store.recordPending(s.id, from: AgentEvents.eventFrom(s, now: t))
                    }
                } else {
                    self.store.recordPoll(s.id, at: t, seen: c.seen)
                    self.store.clearPending(s.id) // a full check found nothing new: no old look-back stays (finding 2)
                }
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
