import CryptoKit
import Foundation

// Round 13, slice 5: "Self-improvement cards". An agent may suggest a better text for its own role, or for one of its
// taught tasks, with `suggest_change`. The suggestion is only a card in the agent's chat: the exact change as a line
// diff, with Apply and Dismiss. Nothing changes until Merlin clicks Apply (`AgentBots.applySuggestion`, called only by
// that button); no tool and no text can apply it. The agent may suggest only for a text it read in full in this run
// (the whole role in its prompt, or a taught task in `taughtRead`), and on Apply the card refuses as out of date when
// that text changed after the suggestion (design 8d). Rules are never a target: they stay Merlin's typed words.

/// A suggestion card, kept on its chat message (`AgentMessage.suggestion`).
struct AgentSuggestion: Codable, Equatable {
    enum Status: String, Codable { case open, applied, dismissed, outOfDate }
    /// "role", "taught:<name>" or (slice A) "new:<name>" for a new taught task made from the run's own steps.
    var target: String
    /// The taught task's id (nil for the role): a rename or a delete makes the card out of date.
    var taughtID: UUID?
    var reason: String
    /// The text the agent read (for a taught task: its steps, one a line) and its hash then.
    var baseText: String
    var baseHash: String
    /// Exactly what Apply writes.
    var newText: String
    /// The run read web pages / private data (one line on the card).
    var readWeb: Bool
    var readPrivate: Bool
    var status: Status
    var decided: Date? = nil

    var isRole: Bool { target == "role" }
    var taughtName: String? { target.hasPrefix("taught:") ? String(target.dropFirst(7)) : nil }
    /// Slice A: the name of a suggested NEW taught task (nil: a change to the role or to a task that exists).
    var newTaskName: String? { target.hasPrefix("new:") ? String(target.dropFirst(4)) : nil }
    /// "role", "taught task Weekly report" or "Suggested new taught task Weekly report".
    var title: String {
        if let n = newTaskName { return "Suggested new taught task \(n)" }
        return "Suggested change to " + (taughtName.map { "taught task \($0)" } ?? "role")
    }
    var diff: [AgentSuggest.Line] { AgentSuggest.diff(baseText, newText) }
}

/// What the tool hands to the store (`AgentBots.suggest`): the call's text and what this run read.
struct AgentSuggestCall {
    var target: String
    var newText: String
    var reason: String
    /// The role's hash when the whole role was in this run's prompt (nil: the prompt cut it, or no role read).
    var roleRead: String?
    var taughtRead: [AgentTaughtRead]
    var web: Bool
    var personal: Bool
}

enum AgentSuggest {
    /// The role's limit (a changed role in the sheet, and Apply). A longer role (an older file) is used in full until
    /// Merlin edits it; it can't be a suggestion's target.
    static let maxRole = 1000
    static let maxTaught = AgentTaughtRules.maxTotal
    static let maxReason = 300
    static let maxOpen = 5

    /// Repair 3, finding 6: the fixed refusal of a private run.
    static let privateRefusal = "Not suggested: this task used private data, so it can't suggest changes. Suggest in a later task that reads no private data."
    static let outOfDateLine = "This text changed after the suggestion. Nothing was changed."
    /// Repair A1, fault 2: the refusal of `new:` in a routine, a handoff or any run Merlin didn't start in this chat.
    static let newOnlyUserLine = "only a task the user starts in this agent's chat can suggest a new taught task. You may still suggest a change to your role or to a taught task you read in full."
    /// Round 16, slice 4: the line for a run that may not propose a new task (a routine, a hand-off): no `new:`.
    static let promptLine = "If you notice that your role, or a taught task you just read in full, could be better, you may call suggest_change once with the exact new text. It is only a suggestion card for the user, who decides; it changes nothing by itself. Rules can't be suggested."
    /// The same, for Merlin's own run in this agent's chat: it may also suggest a new taught task.
    static let promptLineNew = promptLine + " If the steps you just did make a task the user will likely ask for again, you may instead suggest it as a new taught task (target new:<short name>, the steps one a line); that is only a suggestion card too."

    static func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// The text of a taught task as the card shows and writes it: its steps, one a line.
    static func text(_ t: AgentTaught) -> String { t.steps.joined(separator: "\n") }

    /// The role as the prompt shows it. Repair 3, finding 7: in full, also an older role past `maxRole` (it is used as it
    /// is until Merlin edits it; only a changed role must fit the limit).
    static func promptRole(_ role: String) -> String { role }

    /// The edit sheet's one problem line. Repair 3, finding 7: the role limit only for a changed role (an older long
    /// role that is unchanged never blocks a save of the other fields).
    static func sheetProblemLine(role: String, rules: String, old: AgentBot?) -> String {
        if let why = AgentRules.problem(rules) { return why }
        if let why = roleSecret(role, old: old?.role) { return why }
        let r = role.trimmingCharacters(in: .whitespacesAndNewlines)
        if old == nil && r.count > maxRole { return "The role can have at most \(maxRole) characters." }
        if r != (old?.role ?? "").trimmingCharacters(in: .whitespacesAndNewlines) && r.count > maxRole {
            return "You changed the role: a changed role can have at most \(maxRole) characters (it has \(r.count))."
        }
        return "That name is empty or another agent has it."
    }

    /// Repair 4, finding 4: the sheet's secret check of a role, the same as a suggestion's, on a changed role only
    /// (an older role that is unchanged never blocks a save). The fixed line, or nil.
    static func roleSecret(_ role: String, old: String?) -> String? {
        let r = role.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r != (old ?? "").trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return AgentMemory.holdsSecret(r) ? AgentMemory.secretLine : nil
    }

    /// Why a role can't be written (nil: it can): the sheet's limit, one line, no hidden characters, no secret.
    static func roleProblem(_ role: String) -> String? {
        if role.count > maxRole { return "The role can have at most \(maxRole) characters." }
        if role != role.trimmingCharacters(in: .whitespacesAndNewlines) || AgentEvents.inline(role) != role {
            return "The role must be one line of plain text."
        }
        if AgentMemory.holdsSecret(role) { return AgentMemory.secretLine }
        return nil
    }

    /// Why a taught task's new steps can't be written (nil: they can): the sheet's rules (step limits, the secret
    /// check), and the text must be exactly the steps the sheet would keep (so what shows is what is written).
    static func taughtProblem(_ text: String, task: AgentTaught, others: [AgentTaught]) -> String? {
        if text.count > maxTaught { return "The new steps can have at most \(maxTaught) characters." }
        let steps = AgentTaughtRules.steps(from: text)
        if let why = AgentTaughtRules.problem(name: task.name, steps: steps, others: others, strictName: false) { return why }
        return formatProblem(text)
    }

    /// The text must be exactly the steps the sheet would keep (so what shows is what is written).
    static func formatProblem(_ text: String) -> String? {
        let steps = AgentTaughtRules.steps(from: text)
        if steps.joined(separator: "\n") != text || steps.contains(where: { AgentEvents.inline($0) != $0 }) {
            return "Write the steps one a line, with no empty lines, extra spaces or hidden characters."
        }
        return nil
    }

    /// Slice A: why a NEW taught task can't be suggested (nil: it can): the Teach sheet's own rules (the strict name
    /// rule, a name in use, 1 to 20 steps, the step and total lengths, the secret check on every line), the room for
    /// one more task, and the exact one-a-line text.
    static func newTaskProblem(name: String, text: String, others: [AgentTaught]) -> String? {
        if text.count > maxTaught { return "The new steps can have at most \(maxTaught) characters." }
        if others.count >= AgentTaughtRules.maxTasks { return "This agent keeps \(AgentTaughtRules.maxTasks) taught tasks already." }
        if let why = AgentTaughtRules.problem(name: name, steps: AgentTaughtRules.steps(from: text), others: others) { return why }
        return formatProblem(text)
    }

    /// One line of the diff.
    struct Line: Equatable {
        enum Kind: Equatable { case same, removed, added }
        var kind: Kind
        var text: String
    }

    /// The line diff old → new (longest common subsequence): every line once, removed before added at each change.
    static func diff(_ old: String, _ new: String) -> [Line] {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n"), b = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var l = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                l[i][j] = a[i] == b[j] ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
            }
        }
        var out: [Line] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] { out.append(Line(kind: .same, text: a[i])); i += 1; j += 1 }
            else if i < a.count, j == b.count || l[i + 1][j] >= l[i][j + 1] { out.append(Line(kind: .removed, text: a[i])); i += 1 }
            else { out.append(Line(kind: .added, text: b[j])); j += 1 }
        }
        return out
    }

    /// The card's one line about what the run read (nil: neither).
    static func readLine(web: Bool, personal: Bool) -> String? {
        switch (web, personal) {
        case (true, true): return "This run read web pages and private data."
        case (true, false): return "This run read web pages."
        case (false, true): return "This run read private data."
        default: return nil
        }
    }
}

// MARK: The store

extension AgentBots {
    /// The open suggestion cards of an agent.
    func openSuggestions(_ bot: UUID) -> Int { messages(bot).filter { $0.suggestion?.status == .open }.count }

    /// The current text and hash of a suggestion's target (nil: the taught task is gone or renamed).
    private func current(_ s: AgentSuggestion, bot: AgentBot) -> (text: String, hash: String)? {
        if s.isRole { return (bot.role, AgentSuggest.sha(bot.role)) }
        // Slice A: a new task's card is out of date once a task with its name exists (made in the sheet or by another card).
        if let n = s.newTaskName {
            return (bot.taught ?? []).contains { $0.name.lowercased() == n.lowercased() } ? nil : ("", "")
        }
        guard let t = (bot.taught ?? []).first(where: { $0.id == s.taughtID }), t.name == s.taughtName else { return nil }
        return (AgentSuggest.text(t), AgentTaughtRules.hash(t))
    }

    /// The tool's call (main thread): checks everything, then posts the card in this agent's chat ONLY. The line is
    /// for the model. It never changes the role or a taught task.
    /// Repair A1, fault 2: `mayProposeNew` only for Merlin's own run in this agent's chat (a user run, not a handoff,
    /// an asked agent or a group run); a routine keeps the role and `taught:` targets only.
    func suggest(_ c: AgentSuggestCall, bot id: UUID, job: UUID?, mayProposeNew: Bool = false) -> AgentToolResult {
        func no(_ why: String) -> AgentToolResult { AgentToolResult(text: "Not suggested: " + why, isError: true) }
        guard let b = bots.first(where: { $0.id == id }) else { return no("this agent is gone.") }
        let target = c.target.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = AgentEvents.inline(c.reason).trimmingCharacters(in: .whitespaces)
        guard !reason.isEmpty else { return no("give a short reason.") }
        guard reason.count <= AgentSuggest.maxReason else { return no("the reason can have at most \(AgentSuggest.maxReason) characters.") }
        // Repair 4, finding 1: the reason here; the new text in its branch below (a taught task: the changed lines only).
        guard !AgentMemory.holdsSecret(reason) else { return no("the text can't hold a password, a code or a card number.") }
        guard !c.personal else { return AgentToolResult(text: AgentSuggest.privateRefusal, isError: true) }
        guard openSuggestions(id) < AgentSuggest.maxOpen else { return no("\(AgentSuggest.maxOpen) suggestions already wait for the user. Wait until the user answers them.") }
        var s = AgentSuggestion(target: "role", taughtID: nil, reason: reason, baseText: "", baseHash: "", newText: c.newText,
                                readWeb: c.web, readPrivate: c.personal, status: .open)
        if target.lowercased() == "role" {
            // Repair 3, finding 7: an older role over the limit is in the prompt in full, but it is never a target.
            guard b.role.count <= AgentSuggest.maxRole else {
                return no("the role is longer than \(AgentSuggest.maxRole) characters, so it can't be suggested. The user edits it in the agent's sheet.")
            }
            guard let read = c.roleRead, read == AgentSuggest.sha(b.role) else {
                return no("you can suggest a change only to a role you read in full in this run.")
            }
            if AgentMemory.holdsSecret(c.newText) { return no("the text can't hold a password, a code or a card number.") }
            if let why = AgentSuggest.roleProblem(c.newText) { return no(why) }
            s.baseText = b.role; s.baseHash = read
        } else if target.lowercased().hasPrefix("taught:") {
            let name = AgentTaughtRules.cleanName(String(target.dropFirst(7)))
            let list = b.taught ?? []
            guard let t = list.first(where: { $0.name.lowercased() == name.lowercased() }),
                  c.taughtRead.contains(where: { $0.name == t.name && $0.hash == AgentTaughtRules.hash(t) }) else {
                return no("you can suggest a change only to a taught task you read in full in this run.")
            }
            if AgentTaughtRules.steps(from: c.newText).contains(where: { !t.steps.contains($0) && AgentMemory.holdsSecret($0) }) {
                return no("the text can't hold a password, a code or a card number.")
            }
            if let why = AgentSuggest.taughtProblem(c.newText, task: t, others: list.filter { $0.id != t.id }) { return no(why) }
            s.target = "taught:" + t.name; s.taughtID = t.id
            s.baseText = AgentSuggest.text(t); s.baseHash = AgentTaughtRules.hash(t)
        } else if target.lowercased().hasPrefix("new:") {
            // Slice A: a new taught task from the steps this run did. Same gates as above (who may suggest, a private
            // run, one a run, 5 open); the steps go through the Teach sheet's rules now and `teach` again on Apply.
            // Repair A1, fault 2: only Merlin's own run in this agent's chat may propose a whole new task.
            guard mayProposeNew else { return no(AgentSuggest.newOnlyUserLine) }
            let name = AgentTaughtRules.cleanName(String(target.dropFirst(4)))
            let list = b.taught ?? []
            // Repair A1, fault 1: a name in use is refused (never an edit card: that would skip the read-in-full check).
            let key = AgentTaughtRules.nameKey(name)
            if list.contains(where: { AgentTaughtRules.nameKey($0.name) == key }) {
                return no("A task with that name exists. Read it in full and use taught:\(name).")
            }
            if let why = AgentSuggest.newTaskProblem(name: name, text: c.newText, others: list) { return no(why) }
            s.target = "new:" + name
        } else {
            return no(mayProposeNew ? "the target is “role”, “taught:<name>” or “new:<name>”. Rules can't be suggested; the user types them."
                                    : "the target is “role” or “taught:<name>”. Rules can't be suggested; the user types them.")
        }
        guard s.newText != s.baseText else { return no("the new text is the same as the old one.") }
        appendSuggestion(AgentMessage(id: UUID(), role: .agent, text: s.title, date: Date(), jobID: job, suggestion: s), to: id)
        return AgentToolResult(text: "Suggested. A card in your chat shows the change; only the user can apply it.", isError: false)
    }

    /// Merlin's click on Apply (only the card's button calls this): nil when written, else the card's line. If the
    /// text changed after the suggestion, the card becomes out of date and nothing is written.
    @discardableResult
    func applySuggestion(_ message: UUID, bot id: UUID, now: Date = Date()) -> String? {
        guard let m = messages(id).first(where: { $0.id == message }), var s = m.suggestion, s.status == .open,
              let b = bots.first(where: { $0.id == id }) else { return "This suggestion is closed." }
        guard let cur = current(s, bot: b), cur.hash == s.baseHash else {
            s.status = .outOfDate; s.decided = now
            setSuggestion(s, message: message, bot: id)
            return AgentSuggest.outOfDateLine
        }
        if s.isRole {
            if let why = AgentSuggest.roleProblem(s.newText) { return why }
            setRole(s.newText, bot: id, now: now)
        } else if let n = s.newTaskName {
            // Slice A: only through the Teach sheet's own save (every rule again, and the 20-task limit).
            if let why = AgentSuggest.newTaskProblem(name: n, text: s.newText, others: b.taught ?? []) { return why }
            if let why = teach(name: n, steps: s.newText, bot: id, editing: nil, now: now) { return why }
        } else {
            let list = b.taught ?? []
            guard let t = list.first(where: { $0.id == s.taughtID }) else { return AgentSuggest.outOfDateLine }
            if let why = AgentSuggest.taughtProblem(s.newText, task: t, others: list.filter { $0.id != t.id }) { return why }
            if let why = teach(name: t.name, steps: s.newText, bot: id, editing: t.id, now: now) { return why }
        }
        s.status = .applied; s.decided = now
        setSuggestion(s, message: message, bot: id)
        return nil
    }

    /// Merlin's click on Dismiss.
    func dismissSuggestion(_ message: UUID, bot id: UUID, now: Date = Date()) {
        guard var s = messages(id).first(where: { $0.id == message })?.suggestion, s.status == .open else { return }
        s.status = .dismissed; s.decided = now
        setSuggestion(s, message: message, bot: id)
    }
}
