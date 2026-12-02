import Foundation

// Round 13: held approvals. An unattended run (a schedule, an event, an agent that another agent started) never shows
// `AgentDialog`: nobody may be at the Mac. Each of its dialogs waits in the agent's chat as a card ("Waiting for your
// yes": Allow / Don't allow) for `timeout` seconds, then the answer is no.
//
// The route is a thread-local mark. `AgentTools` puts the unattended mark on the tool's thread for the whole of a tool
// call or a web/Chrome gate (`unattended`), and the handler only inside `asking` (`holding`). `AgentDialog.ask` on a
// marked thread never opens the panel: it uses the handler, and with no handler it says no (fail closed). So a
// dialog path that skips `asking` still never reaches the screen.

enum AgentHold {
    /// How long a held approval waits for the user (the web hook allows 300 s). Tests shorten it.
    nonisolated(unsafe) static var timeout: TimeInterval = 240

    private static let key = "merlin.agent.hold"

    /// The mark on one thread: unattended, and the handler while a dialog of `asking` may come.
    private final class Mark {
        let handler: ((AgentQuestion) -> Bool)?
        init(_ handler: ((AgentQuestion) -> Bool)?) { self.handler = handler }
    }

    /// Runs `work` with the unattended mark (no handler) when `unattended`; an attended run gets no mark.
    static func unattended<T>(_ on: Bool, _ work: () -> T) -> T {
        guard on else { return work() }
        return with(Mark(nil), work)
    }

    /// Runs one dialog of an unattended run: the mark now carries the handler. Attended: the work as it is.
    static func holding<T>(_ on: Bool, handler: ((AgentQuestion) -> Bool)?, _ work: () -> T) -> T {
        guard on else { return work() }
        return with(Mark(handler), work)
    }

    private static func with<T>(_ mark: Mark, _ work: () -> T) -> T {
        let d = Thread.current.threadDictionary
        let old = d[key]
        d[key] = mark
        defer { d[key] = old }
        return work()
    }

    /// True while this thread runs an unattended tool call.
    static var isMarked: Bool { Thread.current.threadDictionary[key] is Mark }

    /// The answer for a dialog on this thread: nil when the thread has no mark (the panel shows as before); else the
    /// held answer, or no when there is no handler.
    static func route(_ q: AgentQuestion) -> Bool? {
        guard let mark = Thread.current.threadDictionary[key] as? Mark else { return nil }
        guard let handler = mark.handler else { return false }
        // The handler itself must never open a panel: it runs without the mark's handler.
        return with(Mark(nil)) { handler(q) }
    }
}

/// One held approval in memory: answered once (Allow, Don't allow, or no at the end of the wait), then closed.
final class AgentHoldWaiter {
    let jobID: UUID?
    let deadline: Date
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var answer: Bool?
    private var closed = false

    init(jobID: UUID?, deadline: Date) {
        self.jobID = jobID
        self.deadline = deadline
    }

    /// The first answer counts; any later one (a second click, a click after the wait) does nothing. True if it counted.
    @discardableResult
    func give(_ yes: Bool) -> Bool {
        lock.lock()
        guard answer == nil, !closed else { lock.unlock(); return false }
        answer = yes
        lock.unlock()
        done.signal()
        return true
    }

    var given: Bool? { lock.lock(); defer { lock.unlock() }; return answer }

    /// Waits until an answer or the deadline. On the main thread (tests) it runs the run loop meanwhile, so a click
    /// (or a test's answer on the main queue) can come. Returns the answer, nil at the deadline; then it is closed.
    func wait() -> Bool? {
        if Thread.isMainThread {
            while given == nil && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
        } else {
            _ = done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow))
        }
        lock.lock()
        closed = true
        let a = answer
        lock.unlock()
        return a
    }
}
