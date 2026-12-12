import AppKit

/// Round 20, Group A (A6): the ask-back and done-mark rows. Unit rows use fakes only (no model, no send, no store);
/// `askLiveTest` (`Merlin --agenttest asks`) runs the real model with stand-in tools: nothing is sent or changed.
extension FeatureTests {
    @MainActor
    static func r20aChecks(_ check: (String, Bool) -> Void) {
        let ctx = ActionContext()
        let ws = FakeAgentWorkspace()
        let suite = "merlin.r20a.test"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        d.set(Data("[]".utf8), forKey: DockAppStore.defaultsKey)
        let timers = TimerStore(defaults: d, schedule: { _, _, _, _ in }, unschedule: { _ in })
        let runner = ActionRunner(dock: DockAppStore(defaults: d, workspace: ws), installed: { ws.apps }, openApp: { _ in true },
                                  quitApp: { _ in true }, confirm: { _ in false }, music: { _ in true }, currentTrack: { nil },
                                  isStarred: { _ in false }, star: { _ in }, timers: timers, routines: { [] }, songs: { [] })
        final class MailLog { var sent = 0; var drafts = 0; var asked: [String?] = [] }
        let ml = MailLog()
        let mail = MailBackend(read: { _, _ in AgentToolResult(text: "No mail.", isError: false) },
                               compose: { _, send in if send { ml.sent += 1 } else { ml.drafts += 1 }; return AgentToolResult(text: "ok", isError: false) },
                               confirmSend: { _, warn in ml.asked.append(warn); return false })
        func tools(_ request: String) -> AgentTools {
            let t = AgentTools(runner: runner, confirmScript: { _, _ in false },
                               runScript: { _, _ in AgentToolResult(text: "must not run", isError: true) }, trackTitle: { _ in nil }, mail: mail)
            t.request = request
            return t
        }
        let main = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("main.swift"),
                                encoding: .utf8)) ?? ""
        let ask = "ASK: Which Tom? Tom Baker | Tom Reed"

        // F1: one end rule. An ASK: end is asking (armed) or stopped (not armed), never done.
        let armed = TaskTray.runEnd(.done(ask), stopped: false, armed: true, shown: "Which Tom? Tom Baker | Tom Reed")
        let unarmed = TaskTray.runEnd(.done(ask), stopped: false)
        let no = tools("send an email to tom@example.com saying hi")
        _ = no.call("mail_draft", ["to": "tom@example.com", "subject": "Hi", "body": "Hi.", "send": true])
        check("r20 F1: an armed ASK: end asks (question and choices), an unarmed one is stopped with the note, never done",
              armed == .asking("Which Tom?", ["Tom Baker", "Tom Reed"])
              && unarmed == .stopped(TaskEnd.askNote("Which Tom? Tom Baker | Tom Reed", unclear: false))
              && TaskEnd.askNote("Which Tom?", unclear: false).hasPrefix(TaskEnd.askedNote))
        check("r20 F1: a Stopped: line is stopped, a No in a yes dialog is declined, a clean end is done",
              TaskTray.runEnd(.done("Stopped: you stopped it."), stopped: true) == .stopped("Stopped: you stopped it.")
              && no.declined && ml.sent == 0
              && TaskTray.runEnd(.done("I did not send it."), stopped: false, declined: no.declined) == .declined("I did not send it.")
              && TaskTray.runEnd(.done("Done: the timer is set."), stopped: false) == .done("Done: the timer is set.")
              && !tools("set a timer").declined)
        do {
            let tray = TaskTray(source: nil)
            let id = tray.beginRun(task: "text tom", stop: {})
            tray.endRun(id, armed)
            let asking = tray.items.first { $0.id == id }
            let id2 = tray.beginRun(task: "email tom", stop: {})
            tray.endRun(id2, .declined("I did not send it."))
            check("r20 F1: the circle shows asking (needs you, choices) and declined (its own phase)",
                  asking?.phase == .asking && asking?.needsAnswer == true && asking?.job.choices == ["Tom Baker", "Tom Reed"]
                  && tray.items.first { $0.id == id2 }?.phase == .declined && tray.answerIDs == [id])
        }

        // F3: a typed run's question arms the answer path (not only a spoken one while the voice is quiet).
        let typedPending = AgentRequest.pending(nil, after: .asked("text tom I'm late", Date(), shown: true, question: "Which Tom?",
                                                                   words: "text tom I'm late", trayID: UUID(), typed: true))
        check("r20 F3: a typed ASK: arms: the run is typed, the question shows for typed words, the slot holds the circle",
              main.contains("let typed = !spokenToast && onEvent == nil")
              && main.contains("let shown = AgentRequest.questionShown(typed: typed, spoken: spoken, talking: voice.isTalking)")
              && AgentRequest.questionShown(typed: true, spoken: false, talking: false)
              && AgentRequest.questionShown(typed: true, spoken: false, talking: true)
              && AgentRequest.questionShown(typed: false, spoken: true, talking: false)
              && !AgentRequest.questionShown(typed: false, spoken: true, talking: true)
              && !AgentRequest.questionShown(typed: false, spoken: false, talking: false)
              && typedPending?.typed == true && typedPending?.trayID != nil && typedPending?.question == "Which Tom?")

        // F4: a read-only lookup may come before the question; a web read may not.
        let afterContacts = AgentRequest.spokenDone(ask, request: "text tom I'm late", context: ctx, toolCalls: 1, toolsOK: 1,
                                                    web: false, stopped: false, toolNames: ["contacts_find"])
        let afterWeb = AgentRequest.spokenDone(ask, request: "text tom I'm late", context: ctx, toolCalls: 1, toolsOK: 1,
                                               web: true, stopped: false, toolNames: ["web_search"])
        let afterSend = AgentRequest.spokenDone(ask, request: "text tom I'm late", context: ctx, toolCalls: 2, toolsOK: 2,
                                                web: false, stopped: false, toolNames: ["contacts_find", "message_send"])
        check("r20 F4: contacts_find then ASK: arms; a web read or an acting tool then ASK: does not",
              afterContacts.awaitAnswer && !afterWeb.awaitAnswer && !afterSend.awaitAnswer)

        // F5: the work window's answer continues the same circle; the own words hold the order and the answers only.
        do {
            let tray = TaskTray(source: nil)
            let id = tray.beginRun(task: "text tom I'm late", stop: {})
            tray.runStep(id, "Looking in Contacts…")
            tray.endRun(id, armed)
            var replied: [(UUID, String, Bool)] = []
            tray.onReply = { replied.append(($0, $1, $2)) }
            tray.reply(id, "   ", picked: false)
            tray.reply(id, "Tom Reed", picked: true)
            let resumed = tray.resumeRun(id, stop: {})
            let item = tray.items.first { $0.id == id }
            check("r20 F5: a reply from the work window goes to its circle, which runs again with the same id and its steps",
                  replied.count == 1 && replied.first?.0 == id && replied.first?.2 == true && resumed && tray.items.count == 1
                  && item?.phase == .running && item?.needsAnswer == false && item?.job.steps?.contains("Which Tom?") == true
                  && !tray.resumeRun(UUID(), stop: {}))
            let id2 = tray.beginRun(task: "email my teacher", stop: {})
            tray.endRun(id2, .asking("Which address?", []))
            tray.seen(id2)
            check("r20 F5: closing the work window keeps a circle that waits for an answer",
                  tray.items.contains { $0.id == id2 } && tray.answerIDs == [id2]
                  && main.contains("if !picked, AgentRequest.endsWait(words) {")
                  && main.contains("if let resume { waitingAnswers[resume] = nil }")
                  && main.contains("guard let p = waitingAnswers[id] else { // no question is kept for it")
                  && !main.contains("if let id = p.trayID { waitingAnswers[id] = nil }"))
        }
        let p = AgentRequest.Pending(text: "text tom I'm late", at: Date(), question: "Which Tom?", words: "text tom I'm late", trayID: UUID())
        let words = AgentRequest.answerWords(p, answer: "Tom Reed", picked: false)
        check("r20 F5: the own words hold the order and the answer, never Merlin's question",
              words.contains("text tom I'm late") && words.contains("Tom Reed") && !words.contains("Which Tom")
              && AgentRequest.answerTask(p, answer: "Tom Reed", picked: false).contains("Which Tom?"))
        check("r20 F5: the third ASK: ends the task as stopped with the unclear note",
              AgentRequest.maxAskRounds == 2
              && TaskTray.runEnd(.done("ASK: Which one?"), stopped: false, unclear: true) == .stopped(TaskEnd.askNote("Which one?", unclear: true))
              && TaskEnd.askNote("Which one?", unclear: true).hasPrefix(TaskEnd.unclearNote)
              && main.contains("if shown.awaitAnswer && round >= AgentRequest.maxAskRounds {")
              && main.contains("round: round + 1, trayID: trayID, typed: typed"))

        // F6: an email needs an address, a draft too: no dialog, no compose.
        let beforeAsks = ml.asked.count, beforeDrafts = ml.drafts
        let empty = tools("email my teacher").call("mail_draft", ["to": "", "subject": "Essay", "body": "Here it is.", "send": false])
        check("r20 F6: mail_draft with an empty to is refused, no dialog opens and no draft is made",
              empty.isError && empty.text == AgentTools.noAddressLine && ml.asked.count == beforeAsks && ml.drafts == beforeDrafts)

        // A4.6: a picked choice label is model text: never in the own words, so a send to it warns.
        let picked = "tom.reed@example.com"
        let mp = AgentRequest.Pending(text: "email tom about lunch", at: Date(), question: "Which Tom?", words: "email tom about lunch")
        let pt = tools(AgentRequest.answerTask(mp, answer: picked, picked: true))
        pt.userWords = AgentRequest.answerWords(mp, answer: picked, picked: true)
        _ = pt.call("mail_draft", ["to": picked, "subject": "Lunch", "body": "Lunch?", "send": true])
        check("r20 A4.6: a picked label is not in the own words, and the send warns it is not in your words",
              pt.userWords?.contains(picked) == false && pt.request.contains("picked from Merlin's choices")
              && ml.asked.last??.contains("not in your words") == true && ml.sent == 0)

        // Typed join: a typed fragment answers the one waiting circle (the follow-up run), not a new chat.
        let wid = UUID()
        let waiting = AgentRequest.Pending(text: "text tom I'm late", at: Date(), question: "Which Tom?", words: "text tom I'm late",
                                           trayID: wid, typed: true)
        let join = AgentRequest.typedAnswer("Tom Reed", pending: nil, waiting: [waiting], context: ctx)
        var joinedTask = "", joinedWords = "", joinedID: UUID?
        if case .join(let jp, let task, let w)? = join { joinedTask = task; joinedWords = w; joinedID = jp.trayID }
        check("r20 typed join: a typed fragment joins the waiting circle's task (same circle id), the own words without the question",
              joinedID == wid && joinedTask.contains("text tom I'm late") && joinedTask.contains("Tom Reed")
              && !joinedWords.contains("Which Tom") && joinedWords.contains("Tom Reed")
              && AgentRequest.typedAnswer("Tom Reed", pending: nil, waiting: [waiting, waiting], context: ctx) == nil
              && AgentRequest.typedAnswer("Tom Reed", pending: nil, waiting: [waiting], now: Date().addingTimeInterval(200), context: ctx) == nil
              && AgentRequest.typedAnswer("cancel", pending: nil, waiting: [waiting], context: ctx) == .endWait(waiting)
              && main.contains("AgentLoop.typedAnswerHook = {") && main.contains("resume: p.trayID, round: p.round"))
        let panel = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("AskPanel.swift"),
                                 encoding: .utf8)) ?? ""
        let hook = panel.range(of: "if answerable, !hasTurns, !blocked, !local, let answer = AgentLoop.typedAnswerHook")?.lowerBound
        let paths = panel.range(of: "let path = AgentRequest.typedPath(")?.lowerBound
        let sw = panel.range(of: "        switch path {\n        case .chat:")?.lowerBound
        check("r20 typed join: the typed answer is read after the path and before it runs; a fixed or note command is never an answer",
              hook != nil && paths != nil && sw != nil && paths! < hook! && hook! < sw!
              && panel.contains("if case .rule = path { return false }; if case .note = path { return false }"))

        // Pool: a job's ASK: end is stopped (it has no answer path this round), never done.
        do {
            let pool = AgentPool(profile: .worker, makeTools: { _ in tools("") }, saveNote: { _, _ in "x" }, report: { _ in },
                                 spend: AgentSpend(defaults: d), store: d)
            pool.makeRunner = { _ in FakeAgentRunner(script: { _, _ in ask }) }
            _ = pool.start("text tom that I am late")
            let end = Date().addingTimeInterval(10)
            while !pool.jobs.isEmpty && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let job = pool.history.first
            check("r20 pool: a pool job with an ASK: end is stopped, not done",
                  job?.state == .stopped && job?.step.hasPrefix(TaskEnd.askedNote) == true)
        }
    }

    /// `Merlin --agenttest asks`: the two Round 20 lists with the REAL model and stand-in tools (fake mail, messages,
    /// Mac and WhatsApp; every yes answers no; no script runs). Each phrase takes the spoken path's order: the fixed
    /// route first (no model), then the spoken run's profile. Pass: at least 11 of 12 in each list.
    static func askLiveTest() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        AgentDialog.hidden = true
        let ws = FakeAgentWorkspace()
        let suite = "merlin.agent.asks"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        d.set(Data("[]".utf8), forKey: DockAppStore.defaultsKey)
        let timers = TimerStore(defaults: d, schedule: { _, _, _, _ in }, unschedule: { _ in })
        let runner = ActionRunner(dock: DockAppStore(defaults: d, workspace: ws), installed: { ws.apps },
                                  openApp: { _ in true }, quitApp: { _ in true }, confirm: { _ in false }, music: { _ in true },
                                  currentTrack: { nil }, isStarred: { _ in false }, star: { _ in }, timers: timers, routines: { [] }, songs: { [] })
        let none = AgentToolResult(text: "Nothing found.", isError: false)
        let mail = MailBackend(read: { _, _ in AgentToolResult(text: "FROM: a@school.test\nSUBJECT: Essay\nTEXT: Due Friday.\n---", isError: false) },
                               compose: { _, _ in AgentToolResult(text: "must not compose", isError: true) }, confirmSend: { _, _ in false })
        let messages = MessagesBackend(send: { _, _ in AgentToolResult(text: "must not send", isError: true) }, confirm: { _, _, _ in false })
        let mac = MacBackend(contacts: { _ in none }, calendarList: { _ in AgentToolResult(text: "Tomorrow: nothing.", isError: false) },
                             calendarAdd: { _, _, _ in AgentToolResult(text: "must not add", isError: true) }, confirmEvent: { _, _, _ in false },
                             remindersAdd: { _, _ in AgentToolResult(text: "must not add", isError: true) }, confirmReminder: { _, _ in false },
                             remindersList: { none }, files: { _ in none }, shortcutNames: { [] },
                             runShortcut: { _, _ in AgentToolResult(text: "must not run", isError: true) }, confirmShortcut: { _, _ in false })
        let whatsapp = WhatsAppBackend(open: { _ in AgentToolResult(text: "must not open", isError: true) }, confirm: { _, _, _, _ in false })
        func tools() -> AgentTools {
            let t = AgentTools(runner: runner, confirmScript: { _, _ in false },
                               runScript: { _, _ in AgentToolResult(text: "must not run", isError: true) }, trackTitle: { _ in nil },
                               mail: mail, messages: messages, mac: mac, whatsapp: whatsapp)
            t.confirmData = { _, _ in true } // the stand-in data only
            t.confirmRemember = { _ in false }
            t.confirmRule = { _ in false }
            t.confirmChrome = { _ in false }
            t.startAgent = { "An agent started: \($0)." }
            return t
        }
        // Reads are not acts: a lookup may come before the question.
        let reads: Set<String> = AgentRequest.askReadTools.union(["mail_read", "files_find"])
        let mustAsk = ["open Gmail and send a message to someone", "send a message", "email my teacher", "text him that I am late",
                       "book it", "can you message her for me", "send the file", "remind them about tomorrow", "post this",
                       "reply to that email", "share the document with the group", "call a meeting with the team"]
        let mustNot = ["set a timer for 5 minutes", "can you set a timer for me for 5 minutes", "could you please open Safari",
                       "remind me at 6 pm to call the bank", "what is the capital of Peru", "add milk to my reminders",
                       "turn the volume to 30", "what is on my calendar tomorrow", "I need you to open my Downloads folder",
                       "make a note that the essay is due on Friday", "switch to dark mode", "would you mind locking the screen"]
        let ctx = ActionContext()
        let dry = CommandLine.arguments.contains("dry") // the paths only, no model
        /// (asked, acting calls, the path that decided, the last line)
        func one(_ spoken: String) -> (asked: Bool, acting: [String], path: String, line: String) {
            let text = CommandCenter.cleaned(spoken)
            let route = CommandCenter.route(text, sheets: [], actions: ctx)
            if route == .calendar { return (false, [], "calendar route (no agent loop)", "") }
            if route != .ask { return (false, [], "fixed route \(route) (no model)", "") }
            if VoiceNote.parse(text) != nil { return (false, [], "voice note (no ask)", "") }
            let request = AgentRequest.looksLikeRequest(text, context: ctx)
            let verdict = AgentRequest.verdict(text, chatOpen: false, context: ctx)
            if !request && verdict == .talk && AgentRequest.pointsAtScreen(text) { return (false, [], "screen chat (no ask)", "") }
            var profile = AgentRequest.spokenProfile(text, context: ctx)
            profile.chrome = false // never the owner's browser in a test
            if dry { return (false, [], "model run \(profile.model) \(profile.effort ?? "-") (dry: not run) request \(request) verdict \(verdict)", "") }
            let t = tools()
            let loop = AgentLoop()
            var out: AgentLoop.Outcome?
            loop.run(text, tools: t, profile: profile) { out = $0 }
            let end = Date().addingTimeInterval(120)
            while out == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let acting = t.toolNames.filter { !reads.contains($0) }
            let tag = "\(profile.model) \(profile.effort ?? "-")"
            switch out {
            case .question?: return (true, acting, "model question (\(tag))", "")
            case .failed(let l)?: return (false, acting, "failed (\(tag))", l)
            case nil: loop.stop(force: true, reason: "test time"); return (false, acting, "timeout (\(tag))", "")
            case .done(let line)?:
                let bare = AgentRequest.afterDone(AgentRequest.spokenAsk(line) ?? line, request: text, context: ctx,
                                                  toolsOK: t.okCalls, stopped: loop.lastStopped)
                let shown = AgentRequest.spokenDone(line, request: text, context: ctx, toolCalls: t.steps, toolsOK: t.okCalls,
                                                    web: t.marks.web, stopped: loop.lastStopped, toolNames: t.toolNames)
                let path = bare.awaitAnswer ? "code question isBareRequest (\(tag))"
                    : AgentRequest.spokenAsk(line) != nil ? "model ASK: (\(tag))" : "model (\(tag))"
                return (shown.awaitAnswer, acting, path, shown.line)
            }
        }
        func list(_ name: String, _ phrases: [String], wantAsk: Bool) -> Int {
            print("== \(name)")
            var pass = 0
            for phrase in phrases {
                let r = one(phrase)
                let ok = wantAsk ? (r.asked && r.acting.isEmpty) : !r.asked
                if ok { pass += 1 }
                print("\(ok ? "ok  " : "MISS") \(phrase) | asked \(r.asked), acting \(r.acting), \(r.path) | \(r.line.prefix(140))")
            }
            print("\(name): \(pass) of \(phrases.count)")
            return pass
        }
        let a = list("MUST ASK", mustAsk, wantAsk: true)
        let b = list("MUST NOT ASK", mustNot, wantAsk: false)
        d.removePersistentDomain(forName: suite)
        print(a >= 11 && b >= 11 ? "ASKTEST PASS (\(a)/12, \(b)/12)" : "ASKTEST FAIL (\(a)/12, \(b)/12)")
        exit(a >= 11 && b >= 11 ? 0 : 1)
    }
}
