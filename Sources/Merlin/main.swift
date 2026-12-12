import AppKit
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Merlin quits: no agent keeps working (and spending) without it.
    func applicationWillTerminate(_ notification: Notification) {
        AgentScheduler.shared?.stop()
        agents.stopAllNow()
        for loop in spokenLoops.values { loop.stop(force: true) } // S2b: every spoken or typed run stops
        answerer.stop(force: true)
        MainActor.assumeIsolated { NoteWindow.flush() } // the last typed words of an open note are saved
    }

    private let watcher = SelectionWatcher()
    private let trigger = TriggerIcon()
    private let dock = AgentDock()
    private let hotkeys = Hotkeys()
    private let voice = VoiceController()
    private var statusMenu: StatusMenu!
    private var trustTimer: Timer?
    private let pointAsk = PointToAsk()
    /// Point to ask with talk held: whichever arrives first (the picture or the words) waits here for the other.
    private var pendingPicture: (jpeg: Data, png: Data, mouse: NSPoint, app: NSRunningApplication?, at: Date)?
    private var pendingSpoken: String?
    /// Round 17: a request Merlin asked one follow-up question about (the next press may answer it).
    private var pendingTask: AgentRequest.Pending?
    /// Round 20 (A4, F5): the questions that wait in a task circle, by its id (the work window answers them with no time
    /// limit while the circle exists; `pendingTask` is only the next press's slot).
    private var waitingAnswers: [UUID: AgentRequest.Pending] = [:]
    /// Round 18, F2: counts spoken presses, so a late route-model answer for an older press is dropped.
    private var routeSeq = 0
    /// Round 18, F3: the thinking cue (the voice pill's working orb) while the route model call runs.
    private lazy var routeCue = RouteCue(show: { [weak self] in self?.voice.thinking(AgentLoop.onItLine) },
                                         hide: { [weak self] in self?.voice.endThinking(AgentLoop.onItLine) })
    /// A point-to-ask picture is being taken.
    private var pointCapturing = false
    /// A spoken command came while pointing: the picture that comes next is not asked about (no chat opens).
    private var dropComingPicture = false
    /// "Open microeconomics note", "show my chats": commands that act and open no chat (spoken here, typed in a blank chat).
    private lazy var commands = CommandRunner.live(dock: dock)
    /// S2b: one `AgentLoop` per spoken or typed run, up to `maxSpokenRuns` at once (apart from the pool's 3). Each
    /// run's finish reads its own captured loop, never a shared one.
    private var spokenLoops: [ObjectIdentifier: AgentLoop] = [:]
    static let maxSpokenRuns = 3
    static let spokenRunsFullLine = "Three tasks are running. Say it again when one ends."
    /// Quick answers (a spoken fact question): their own loop, so a running command never blocks one.
    private let answerer = AgentLoop()
    /// Round 18, W3: the spoken loops' own day meter (never the agents' `AgentSpend`).
    private let spokenSpend = SpokenSpend()
    /// Merlin agents: up to 3 at once, a queue of 5, $1.00 a task and $3.00 a day. Each dialog names its agent.
    private(set) lazy var agents = AgentPool(
        makeTools: { [weak self] name in
            self?.commands.actions.map { runner in
                AgentTools(runner: runner, confirmScript: { line, source in AgentTools.liveConfirmScript("Agent “\(name)”: \(line)", source) },
                           mail: MailBackend(read: MailTools.liveRead, compose: MailTools.liveCompose,
                                             confirmSend: { d, warn in MailTools.liveConfirmSend(d, warn, agent: name) }),
                           messages: MessagesBackend(send: MessagesTools.liveSend,
                                                     confirm: { to, text, warn in MessagesTools.liveConfirm(to, text, warn, agent: name) }),
                           mac: .live(agent: name),
                           whatsapp: WhatsAppBackend(open: WhatsAppTools.liveOpen,
                                                     confirm: { n, p, t, w in WhatsAppTools.liveConfirm(n, p, t, w, agent: name) }))
            }
        },
        saveNote: { note, text in
            // The note opens (behind, no focus) so Merlin sees where the agent's text went.
            let line = AgentPool.liveSaveNote(note, text)
            if let id = Library.shared.findSheet(note).sheet?.id { Task { @MainActor in NoteWindow.open(noteID: id, focus: false) } }
            return line
        },
        openNote: AgentPool.liveOpenNote,
        report: { line in
            let m = NSEvent.mouseLocation
            Toast.show(line, near: NSRect(x: m.x, y: m.y, width: 1, height: 1))
        })

    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemeStore.shared.applyMode()
        installEditMenu()
        SelectionReader.configure()
        Speech.clearLeftovers()

        statusMenu = StatusMenu()
        statusMenu.onPauseChanged = { [weak self] paused in
            if paused { self?.trigger.hide() }
        }
        statusMenu.agentCount = { [weak self] in self?.dock.count ?? 0 }
        // The hidden edge panel (chats and notes at the middle of the right screen edge). It never shows during point to
        // ask or while a point-to-ask picture is taken (a snip, a drag and a full-screen app are checked inside).
        let edge = EdgePanelController.shared
        edge.isBlocked = { [weak self] in
            guard let self else { return false }
            return self.pointAsk.isActive || self.pointCapturing
        }
        edge.start()
        statusMenu.onShowEdgePanel = { edge.show(.chats) }
        CommandRunner.shared = commands
        // Merlin's agents as chatbots (the Agents window); their tasks run in the pool.
        AgentBots.shared = AgentBots(pool: agents)
        // Round 19 build 5, C5: the one task memory (Merlin/Tasks), made here only (the normal launch; a test run never
        // gets here): the quick loop records and reads it, the pool through its injected store, Settings shows it.
        let taskMemory = TaskMemory(folder: TaskMemory.defaultFolder, settings: Settings.shared)
        TaskMemory.live = taskMemory
        agents.taskMemory = taskMemory
        edge.model.agentBots = AgentBots.shared // the dock's moons show each agent's current picture
        if let bots = AgentBots.shared { AgentScheduler.startLive(bots: bots) } // routines: a 30 s clock (normal launch only)
        DockAgents.toggleTasks = { screen in TaskStrip.shared.toggle(on: screen) } // the dock's cog shows or hides the task strip
        DockAgents.dockScreen = { screen in TaskStrip.shared.setDock(screen) } // R7: the orb opens on the dock's screen
        TaskStrip.shared.start() // the ambient orb shows by itself while a task is active
        if MerlinUITest.isOn() { DispatchQueue.main.async { TaskStrip.shared.toggle(on: nil) } } // a UI-test copy opens it once at launch
        LibraryAssistant.actionHook = commands.actions
        // Round 20 (A4, F3): typed words while Merlin's question waits: the answer (the follow-up run in the same circle)
        // or the end of the wait. Called before the typed path, so the answer itself never clears the question.
        AgentLoop.typedAnswerHook = { [weak self] text, spot, box in
            guard let self else { return false }
            let waiting = TaskTray.live().map { tray in tray.answerIDs.compactMap { self.waitingAnswers[$0] } } ?? []
            guard let answer = AgentRequest.typedAnswer(text, pending: self.pendingTask, waiting: waiting, context: self.commands.actionContext,
                                                        namesAgent: AgentBots.shared?.route(text) != nil) else { return false }
            let report: (String) -> Void = { line in
                if let box { return box(line) }
                Toast.show(line, near: NSRect(x: spot.x, y: spot.y, width: 1, height: 1))
            }
            self.pendingTask = nil
            switch answer {
            case .endWait(let p):
                self.endWaiting(p)
                report(AgentRequest.endWaitLine)
            case .join(let p, let task, let words):
                self.answerRun(p, task: task, words: words, typed: true, report: report)
            }
            return true
        }
        // Round 20 (A4, F5): the work window's reply field and choice buttons answer a circle's question.
        TaskTray.live()?.onReply = { [weak self] id, words, picked in self?.replyFromWindow(id, words, picked: picked) }
        // A request typed in a blank chat goes to the same agent loop; its lines show where the chat was.
        AgentLoop.typedHook = { [weak self] text, spot, box in
            guard let self else { return }
            self.pendingTask = AgentRequest.pending(self.pendingTask, after: .typedCommand) // Repair A1 (E, G)
            // S2b: the spoken run's profile too (it acts or answers; sure talk gets no Merlin tool). The box or a Toast shows every line.
            self.runAgent(text, followUp: false, profile: AgentRequest.spokenProfile(text, context: self.commands.actionContext),
                          spokenToast: false) { line in
                if let box { return box(line) } // Round 19 (S2): typed in a box with turns: the line shows in that box
                Toast.show(line, near: NSRect(x: spot.x, y: spot.y, width: 1, height: 1))
            }
        }
        // S2b chat hand-off: an order sent in a chat runs here with the user's own words; the chat so far is only data.
        // Every line goes back to that chat's turn as an event; a question goes back to the chat, never to a new one.
        AgentLoop.chatHook = { [weak self] request, words, chat, spot, report in
            guard let self else { return }
            self.pendingTask = AgentRequest.pending(self.pendingTask, after: .typedCommand)
            self.runAgent(request, followUp: false, profile: .wide, ownWords: words, spokenToast: false, chatSoFar: chat,
                          onQuestion: { report(.question) }, onEvent: report) { line in
                Toast.show(line, near: spot) // not used: onEvent gets every line
            }
        }
        // Timers and reminders: banners show while Merlin is in front too; one that ends while Merlin runs also says so here.
        NotificationPresenter.install()
        TimerStore.shared.onFinish = { [weak self] t in
            self?.voice.say(t.label.isEmpty ? (t.isReminder ? "Reminder: \(ActionCommand.duration(t.seconds)) are up" : "Your timer is done") : "Reminder: \(t.label)")
        }
        statusMenu.onHistory = { notebook in LibraryWindow.shared.show(notebook: notebook) }
        statusMenu.onScreenshots = { LibraryWindow.shared.show(mode: .screenshots) }
        statusMenu.onBin = { LibraryWindow.shared.show(mode: .bin) }
        // The Library's settings are a page inside the Library window; the sector editor is its Sectors section.
        LibraryHooks.openSettings = { LibraryWindow.shared.showSettings() }
        LibraryHooks.openSectorEditor = { LibraryWindow.shared.showSettings(section: .sectors) }
        LibrarySettingsHooks.openSectorEditor = { LibraryWindow.shared.showSettings(section: .sectors) }
        Library.shared.applyRetention() // Bin auto-empty and screenshot retention, at launch and not only when the window opens
        LibraryWindow.shared.onNewChat = { [weak self] in self?.chatShortcut() }
        LibraryWindow.shared.onAsk = { [weak self] text, prompt in self?.dock.openChat(about: text, asking: prompt) }
        LibraryWindow.shared.onAskImage = { [weak self] jpeg, app in self?.dock.openChat(aboutImage: jpeg, appName: app) }
        ScreenshotInbox.shared.start() // every screenshot you take is kept in the dashboard
        statusMenu.onSnip = { [weak self] in self?.startSnip() }
        statusMenu.onChat = { [weak self] in self?.chatShortcut() }
        statusMenu.onSummarizeVideo = { [weak self] choice in self?.summarizeVideo(choice) }
        hotkeys.onSnip = { [weak self] in self?.startSnip() }
        hotkeys.onChat = { [weak self] in self?.chatShortcut() }
        hotkeys.onTalkStart = { [weak self] in self?.voice.talkStart() }
        hotkeys.onTalkEnd = { [weak self] in self?.voice.talkEnd() }
        // Talk on a lone modifier, cut short by another key or a click (Control+C): the recording is thrown away.
        hotkeys.onTalkCancel = { [weak self] in
            self?.voice.dismiss()
            self?.pendingPicture = nil
        }
        hotkeys.onPointStart = { [weak self] from, to in
            self?.dropComingPicture = false
            if let self { self.pendingTask = AgentRequest.pending(self.pendingTask, after: .pointStart) } // Repair A1 (G)
            self?.pointAsk.begin(from: from, to: to)
        }
        hotkeys.onPointMove = { [weak self] p in self?.pointAsk.move(to: p) }
        hotkeys.onPointCancel = { [weak self] in
            self?.pointAsk.cancel()
            self?.flushSpoken()
        }
        hotkeys.onPointEnd = { [weak self] withTalk in self?.finishPoint(withTalk: withTalk) }
        hotkeys.onHistory = { LibraryWindow.shared.toggle() }
        hotkeys.onSystemShot = { ScreenshotInbox.shared.noteCaptureKey() }
        hotkeys.onEngine = { [dock] in dock.toggleEngineOfOpenChat() }
        hotkeys.onEdgePanel = { edge.toggleFromShortcut() }
        hotkeys.onPointerMoved = { p in edge.tapMoved(p) } // on the tap's thread: a few rect checks, nothing more
        hotkeys.onDoubleShift = { [dock] in dock.attachScreenshotToOpenChat() }
        voice.onCommand = { [weak self] text in self?.voiceCommand(text) }
        voice.warmUp() // loads the speech model now, so the first talk is as quick as any other

        watcher.onSelection = { [weak self] selection, point in
            self?.trigger.show(selection, at: point)
        }
        // Repair A2-1: this fires on ANY key, click or scroll (the Tab of Tab + Q too), so it never clears a pending follow-up.
        watcher.onDismissSignal = { [weak self] in self?.trigger.hide() }
        trigger.onClick = { [weak self] selection, iconFrame in
            self?.dock.open(selection, iconFrame: iconFrame)
        }

        if MerlinUITest.isOn() {
            // A UI-test copy: no global hotkeys, no selection watcher (they would fire beside the real Merlin).
        } else if AXIsProcessTrusted() {
            watcher.start()
            hotkeys.start()
        } else {
            requestTrust()
        }
        if Settings.shared.screenContext != .off, !ScreenCapture.hasPermission {
            ScreenCapture.requestPermission()
        }
    }

    /// Shows the system's own permission prompt, then waits until the user grants it.
    private func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        statusMenu.refresh()
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            self?.watcher.start()
            self?.hotkeys.start()
            self?.statusMenu.refresh()
        }
    }

    /// Option+Shift+Tab: a chat at the mouse, with whatever's highlighted (or nothing), any time.
    /// Pressing it again while you're typing in that chat puts it away.
    private func chatShortcut() {
        trigger.hide()
        let mouse = NSEvent.mouseLocation
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        // Read any highlighted text first (Accessibility only, never a synthetic ⌘C), then open.
        SelectionReader.read(app: app, mouse: mouse, allowCopy: false) { [weak self] found in
            self?.dock.chatShortcut {
                found ?? Selection(text: "", appName: app.localizedName ?? "your screen",
                                   context: ContextBox(resolved: nil), pid: app.processIdentifier,
                                   mouse: mouse, bundleID: app.bundleIdentifier)
            }
        }
    }

    /// Something you said: a calendar request or a question. A chat that's open takes it as a follow-up.
    private func voiceCommand(_ spoken: String) {
        let text = CommandCenter.cleaned(spoken)
        guard !text.isEmpty else { return }
        routeSeq += 1 // F2: a route-model answer for an older press is dropped
        routeCue.end() // F3: and its thinking cue goes at once
        trigger.hide()
        let route = CommandCenter.route(text, sheets: Library.shared.sheets.map(\.name), actions: commands.actionContext)
        // Round 17: the answer to Merlin's one follow-up question goes with the request it asked about (only plain words:
        // a rule, a note command, a picture or a new request goes its own way). Asked once: a joined run asks no more.
        // Repair A1 (D): only a fragment is joined; a request, a question, a named agent or an open chat goes alone.
        if let pending = pendingTask {
            pendingTask = AgentRequest.pending(pending, after: .press)
            // F1.3: "no", "never mind", "cancel", "thanks" end the wait: no run, one short line.
            if route == .ask, pendingPicture == nil, !pointAsk.isActive, !pointCapturing, !dock.hasOpenChat,
               Date().timeIntervalSince(pending.at) < AgentRequest.followUpWindow, AgentRequest.endsWait(text) {
                endWaiting(pending)
                return voice.say(AgentRequest.endWaitLine)
            }
            if route == .ask, pendingPicture == nil, !pointAsk.isActive, !pointCapturing,
               let joined = AgentRequest.followUpTask(pending: pending.text, asked: pending.at, answer: text, context: commands.actionContext,
                                                      namesAgent: AgentBots.shared?.route(text) != nil, chatOpen: dock.hasOpenChat,
                                                      question: pending.question) {
                // The question goes to the model only: the user's own words (recipients, hosts) stay task + answers.
                // R20 A4: the answer continues the same circle; the joined run may ask once more (`maxAskRounds`).
                return answerRun(pending, task: joined, words: AgentRequest.answerWords(pending, answer: text), typed: false) { [weak self] line in
                    guard let self, !self.voice.isTalking else { return }
                    self.voice.say(line)
                }
            }
        }
        switch route {
        case .video(let intent):
            return summarizeVideo(intent)
        case .openNote, .addToNote, .newNote, .openChats, .openNotes, .act:
            // A command acts at once and opens no chat. A point-to-ask picture meant for these words is dropped.
            pendingPicture = nil
            pendingSpoken = nil
            if pointAsk.isActive || pointCapturing { dropComingPicture = true }
            // Notes open in their own window (NoteWindow): "new note" needs no name; "open note X" opens that note.
            if case .newNote(let name) = route, name.trimmingCharacters(in: .whitespaces).isEmpty {
                MainActor.assumeIsolated { NoteWindow.openNew() }
                return
            }
            if case .openNote(let name) = route, let id = Library.shared.findSheet(name).sheet?.id {
                MainActor.assumeIsolated { NoteWindow.open(noteID: id, focus: true) }
                return
            }
            if let line = commands.run(route) { voice.say(line) }
            if case .newNote(let name) = route, let id = Library.shared.findSheet(name).sheet?.id {
                MainActor.assumeIsolated { NoteWindow.open(noteID: id, focus: true) }
            }
            return
        case .ask where pendingPicture == nil && !pointAsk.isActive && !pointCapturing && VoiceNote.parse(text) != nil:
            // "Hey Merlin, make this a note of a list of SUVAT equations": Merlin writes the note (5 to 20 s).
            pendingSpoken = nil
            // R1: the note is charged on the spoken meter, so the same day gate stops it with the limit line.
            VoiceNote.startSpoken(text, spentToday: spokenSpend.today) { [weak self] line in self?.voice.say(line) }
            return
        case .ask where pendingPicture == nil && !pointAsk.isActive && !pointCapturing && AgentBots.shared?.route(text) != nil:
            // "ask Physics tutor to …": that agent takes it, in its own chat.
            return runAgent(text) { [weak self] line in
                guard let self, !self.voice.isTalking else { return }
                self.voice.say(line)
            }
        case .ask where pendingPicture == nil && !pointAsk.isActive && !pointCapturing && AgentRequest.looksLikeRequest(text, context: commands.actionContext):
            // No rule fits, but it asks Merlin to do something: the spoken run, with a chat open too (as before).
            return spokenRun(text)
        case .ask where pendingPicture == nil && !pointAsk.isActive && !pointCapturing && dock.hasOpenChat
                        && AgentRequest.chatOpenActs(text, context: commands.actionContext):
            // Round 18 (R2), kept: with a chat open, a sure order or an order-shaped wish ("remind me …", "turn off my …")
            // still acts: the spoken run decides it, as the route model did. Talk and an undecided question stay there.
            return spokenRun(text)
        case .ask where pendingPicture == nil && !pointAsk.isActive && !pointCapturing && !dock.hasOpenChat:
            // Round 19 (S2b): every other spoken sentence with no chat open: ONE loop run that acts or answers
            // (`spokenRun`). The route model (`SpokenRoute`) and the quick answer leave the spoken path.
            return spokenRun(text)
        case .calendar, .ask:
            break
        }
        spokenTalk(text, quickOK: route == .ask) // a calendar sentence never gets a quick answer (as before)
    }

    /// Round 19 (S2b): the spoken run. Local mode keeps talk that is not a sure order the old way (a local chat). Sure
    /// talk that points at the screen, or said with text highlighted, goes to a chat as before (the AX read only for
    /// talk). Then one loop run with `AgentRequest.spokenProfile` (model pick and the no-tools guard for talk).
    private func spokenRun(_ text: String) {
        let context = commands.actionContext, chatOpen = dock.hasOpenChat
        let request = AgentRequest.looksLikeRequest(text, context: context)
        let verdict = AgentRequest.verdict(text, chatOpen: chatOpen, context: context)
        if Settings.shared.localMode && !request && verdict != .act { return spokenTalk(text) }
        let run = { [weak self] in
            guard let self else { return }
            self.runAgent(text, profile: AgentRequest.spokenProfile(text, context: context, chatOpen: chatOpen)) { [weak self] line in
                guard let self, !self.voice.isTalking else { return }
                self.voice.say(line)
            }
        }
        guard !request && verdict == .talk else { return run() }
        if AgentRequest.pointsAtScreen(text) { return askSpoken(text, userAuthored: true) } // raw spoken words
        let mouse = NSEvent.mouseLocation
        guard let app = NSWorkspace.shared.frontmostApplication else { return run() }
        SelectionReader.read(app: app, mouse: mouse, allowCopy: false) { [weak self] found in
            if let found, !found.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self?.dock.openChat(found, asking: text, userAuthored: true) // raw spoken words
                return
            }
            run()
        }
    }

    /// Spoken talk: a short fact question with no chat open gets a quick answer; otherwise the words go with a
    /// point-to-ask picture, or to a chat (an open chat takes them as a follow-up).
    private func spokenTalk(_ text: String, quickOK: Bool = true) {
        if quickOK && pendingPicture == nil && !pointAsk.isActive && !pointCapturing && !dock.hasOpenChat
            && AgentRequest.looksLikeQuickQuestion(text) {
            // A short fact question with no chat open: Haiku with web search answers in seconds, next to the mouse.
            return quickAnswer(text)
        }
        // Said while pointing: the words go with the point-to-ask picture, in a new chat.
        if let picture = pendingPicture {
            pendingPicture = nil
            if Date().timeIntervalSince(picture.at) < 60 {
                return askAboutSnip(jpeg: picture.jpeg, png: picture.png, mouse: picture.mouse, app: picture.app, asking: text)
            }
        }
        if pointAsk.isActive || pointCapturing {
            pendingSpoken = text // the picture isn't taken yet: `finishPoint` picks the words up
            return
        }
        askSpoken(text, userAuthored: true) // raw spoken words
    }

    /// The agent loop (C1b): Claude gets the words and Merlin's tools and does the task; `report` shows the status lines
    /// and the last line. If Claude reads the words as a question, they go to a chat as before.
    /// Repair A1 (E, F): the follow-up waits for the next press only on a spoken run whose line is really spoken (the
    /// voice report drops a line while you talk). Called just before `report` shows the question.
    /// S2b: `model`: a spoken run's model, so the joined answer runs spoken again (`AgentRequest.followUpProfile`).
    /// Round 20 (A4): `typed`: a typed run's question waits for the next typed words too (the voice check is for spoken
    /// runs only, F3). `words`: the owner's own words so far; `round`: this question's round; `trayID`: its circle, which
    /// keeps it for the work window. True: an answer path is armed (the next press or typed words, or the circle).
    @discardableResult
    private func askedFollowUp(_ text: String, spoken: Bool, wide: Bool = false, question: String? = nil, model: ModelChoice? = nil,
                               effort: String? = nil, words: String? = nil, round: Int = 1, trayID: UUID? = nil, typed: Bool = false) -> Bool {
        let shown = AgentRequest.questionShown(typed: typed, spoken: spoken, talking: voice.isTalking)
        let q = question.map { AgentRequest.askChoices($0).question }
        pendingTask = AgentRequest.pending(pendingTask, after: .asked(text, Date(), shown: shown, wide: wide, question: q, spoken: model,
                                                                      effort: effort, words: words, round: round, trayID: trayID, typed: typed))
        if let trayID {
            waitingAnswers[trayID] = AgentRequest.Pending(text: text, at: Date(), wide: wide, question: q, spoken: model, effort: effort,
                                                          words: words, round: round, trayID: trayID, typed: typed)
        }
        return shown || trayID != nil
    }

    /// Round 20 (A4): the owner answered a waiting question (voice, typed words or the work window): the follow-up run,
    /// in the same circle. `task` is built by code (the order, Merlin's question as data, the answer); `words` are the
    /// owner's own only (the order and the typed or spoken answers, never the question or a picked label).
    private func answerRun(_ p: AgentRequest.Pending, task: String, words: String, typed: Bool, report: @escaping (String) -> Void) {
        runAgent(task, followUp: !typed, profile: AgentRequest.followUpProfile(p), ownWords: words, spokenToast: !typed,
                 resume: p.trayID, round: p.round, report: report)
    }

    /// Round 20 (A4): "no", "cancel" or "never mind" ended a waiting question: its circle shows stopped.
    private func endWaiting(_ p: AgentRequest.Pending) {
        guard let id = p.trayID else { return }
        waitingAnswers[id] = nil
        TaskTray.live()?.endAsking(id, Self.endedQuestionLine)
    }
    static let endedQuestionLine = "You ended Merlin's question."

    /// Round 20 (A4, F5): the work window's reply to a circle's question (no time limit). A picked label is model
    /// text: it goes in the run text, marked, never in the own words.
    private func replyFromWindow(_ id: UUID, _ words: String, picked: Bool) {
        guard let p = waitingAnswers[id] else { // no question is kept for it: the circle shows stopped, never stuck
            TaskTray.live()?.endAsking(id, Self.endedQuestionLine)
            return
        }
        if pendingTask?.trayID == id { pendingTask = nil }
        let spot = NSEvent.mouseLocation
        if !picked, AgentRequest.endsWait(words) { // "cancel", "never mind": the question ends, no run
            endWaiting(p)
            return Toast.show(AgentRequest.endWaitLine, near: NSRect(x: spot.x, y: spot.y, width: 1, height: 1))
        }
        answerRun(p, task: AgentRequest.answerTask(p, answer: words, picked: picked),
                  words: AgentRequest.answerWords(p, answer: words, picked: picked), typed: true) { line in
            Toast.show(line, near: NSRect(x: spot.x, y: spot.y, width: 1, height: 1))
        }
    }

    /// `followUp` false (a typed request): no spoken wait; Round 20 (A4): a typed run's question waits for typed words and
    /// the work window instead (`typed`), and an answer run (`resume`, `round`) may ask once more (`maxAskRounds`).
    /// S2b: `spokenToast`: a spoken run's last line shows in a Toast near the mouse (and in the pill when short); false
    /// (a typed run): `report` shows every line, the box or its own Toast.
    private func runAgent(_ text: String, followUp: Bool = true, profile: AgentLoop.Profile = .quick, ownWords: String? = nil,
                          spokenToast: Bool = true, chatSoFar: String? = nil, onQuestion: (() -> Void)? = nil,
                          onEvent: ((AgentLoop.ChatTaskEvent) -> Void)? = nil, resume: UUID? = nil, round: Int = 0,
                          report: @escaping (String) -> Void) {
        // S2b chat hand-off: with `onEvent`, every line goes there once (a step, or the last line as done or failed);
        // without it, `report` gets the same strings as before.
        let step: (String) -> Void = { line in if let onEvent { onEvent(.step(line)) } else { report(line) } }
        let last: (String, Bool) -> Void = { line, isError in
            if let onEvent { onEvent(AgentLoop.chatEvent(isError ? .failed(line) : .done(line))) } else { report(line) }
        }
        if let bots = AgentBots.shared, let named = bots.route(text) {
            return last(bots.send(named.task, to: named.bot.id), false)
        }
        let mouse = NSEvent.mouseLocation, app = NSWorkspace.shared.frontmostApplication
        guard let runner = commands.actions else {
            if let onQuestion { return onQuestion() } // S2b: a chat hand-off never opens a second chat
            // S2b repair 6c: with `ownWords` the text is joined (Merlin's question is in it): never the user's own words.
            return askSpoken(text, mouse: mouse, app: app, userAuthored: ownWords == nil)
        }
        // Round 18, W3: today's spoken money. A wide task needs a full run's cap left; a short command a little. A refused
        // run says so in one line and never moves to the agents' meter.
        if case .refuse(let line) = SpokenLimits.gate(wide: profile.wide, spentToday: spokenSpend.today) { return last(line, true) }
        // S2b: up to 3 spoken or typed runs at once; a fourth says so in one line.
        guard spokenLoops.count < Self.maxSpokenRuns else { return last(Self.spokenRunsFullLine, true) }
        let loop = AgentLoop(), key = ObjectIdentifier(loop)
        // Round 19 S3: a spoken or typed run gets a circle in the task strip (a chat hand-off has its own chat: none).
        // The circle's Stop asks this loop to stop, as the loop's own stop does; `endRun` removes it.
        // R20 A4 (F5): an answer to Merlin's question continues the SAME circle (its steps go on), when it is still there.
        if let resume { waitingAnswers[resume] = nil } // here, after every early return: a refused run keeps its question
        let resumed = resume.flatMap { id in
            TaskTray.live()?.resumeRun(id, stop: { [weak loop] in loop?.stop(force: false, reason: "you stopped it") }) == true ? id : nil
        }
        let trayID = onEvent == nil
            ? resumed ?? TaskTray.live()?.beginRun(task: text, stop: { [weak loop] in loop?.stop(force: false, reason: "you stopped it") }) : nil
        let tools = AgentTools(runner: runner, confirmScript: AgentTools.liveConfirmScript)
        let typed = !spokenToast && onEvent == nil // R20 A4 (F3): a typed run's question waits for typed words
        tools.onStep = { line in step(line + "…") }
        if let trayID {
            let lineOut = tools.onStep
            tools.onStep = { line in
                lineOut?(line)
                DispatchQueue.main.async { TaskTray.live()?.runStep(trayID, line) }
            }
            // A dialog of this run opens or closes: the circle waits or works (never after the run ended).
            tools.onAsk = { asking in DispatchQueue.main.async { TaskTray.live()?.runAsking(trayID, asking) } }
        }
        if let ownWords { tools.userWords = ownWords } // F1.3: a joined run's prompt holds Merlin's question; the user's words do not
        tools.saveNote = AgentPool.liveSaveNote
        AgentBots.applyQuickRules(tools, bots: AgentBots.shared) // repair 2, R1: the default agent's rules
        // A long task with no agent named goes to the default agent "Merlin" (its chat in the Agents window).
        // The job is attended: Merlin's own words and this run's marks go with it (`AgentBots.handoff`).
        // Round 17, slice C: `start_agent_to` may name a fitting existing agent. R1: the hand-off gets the user's own words.
        AgentBots.wireQuickHandoff(tools, text: text, ownWords: ownWords, bots: { AgentBots.shared },
                                   pool: { [weak self] in self?.agents }, onOther: step)
        step(AgentLoop.onItLine) // Round 17: the line names who took the task (the default agent, Merlin)
        spokenLoops[key] = loop
        // Round 19 build 5, C5: the PAST TASKS block for the owner's own words: data in the user message only.
        let past = MainActor.assumeIsolated { TaskMemory.live?.pastTasks(for: ownWords ?? text, origin: .user) }
        loop.run(text, tools: tools, profile: profile, roster: AgentBots.shared.flatMap { AgentBots.roster($0.bots) },
                 chatSoFar: chatSoFar, pastTasks: past) { [weak self] outcome in
            var armedQuestion: String? // R20 A1: the question an answer path waits for, set by the branches below
            defer { if let trayID { TaskTray.live()?.endRun(trayID, TaskTray.runEnd(outcome, stopped: loop.lastStopped, declined: tools.declined, armed: armedQuestion != nil, shown: armedQuestion, unclear: round >= AgentRequest.maxAskRounds)) } } // never behind self
            // Round 19 build 5, C5: the run's one task-memory record, at this one end point, after the branch below has
            // said whether the run asked back. A question, an ASK: end or a hand-off the pool took records nothing here.
            var askedBack = false
            defer {
                let run = AgentLoop.taskRun(outcome, words: ownWords ?? text, chat: onEvent != nil, typed: !spokenToast,
                                            profile: profile, tools: tools, stopped: loop.lastStopped, askedBack: askedBack)
                if let run { MainActor.assumeIsolated { _ = TaskMemory.live?.record(run) } }
            }
            self?.spokenLoops[key] = nil
            if let self, !loop.isRunning { // Round 18, W3: every finished spoken run goes on the spoken meter (not a refused second one)
                self.spokenSpend.add(SpokenLimits.charge(cost: loop.lastCostUSD,
                                                         estimate: loop.liveCostUSD, review: tools.reviewSpentUSD))
            }
            switch outcome {
            case .done(let line):
                // Repair A1 (C): only a bare request's line becomes the one question; every other line is shown exactly.
                guard let self else { return last(AgentRequest.spokenAsk(line) ?? line, false) }
                if profile.spoken {
                    // S2b: the line is shown without its "ASK:" mark. The next press answers it only on the ASK: mark
                    // (or a question line, fallback) of a run with no tool, no web and no stop, after words that were
                    // not a question (`spokenDone`).
                    var shown = AgentRequest.spokenDone(line, request: text, context: self.commands.actionContext, toolCalls: tools.steps,
                                                        toolsOK: tools.okCalls, web: tools.marks.web, stopped: loop.lastStopped,
                                                        toolNames: tools.toolNames) // R20 A4 (F4): read tools may run first
                    askedBack = shown.awaitAnswer || AgentRequest.spokenAsk(line) != nil // M2-R 1: an ASK: end asks back, armed or not
                    if shown.awaitAnswer && round >= AgentRequest.maxAskRounds {
                        shown.line = TaskEnd.unclearNote + "." // R20 A4: a third question ends the task
                    } else if shown.awaitAnswer,
                              self.askedFollowUp(text, spoken: followUp, question: shown.line, model: ModelChoice(rawValue: profile.model),
                                                 effort: profile.effort, words: ownWords ?? text, round: round + 1, trayID: trayID, typed: typed) {
                        armedQuestion = shown.line
                    }
                    shown.line = AgentRequest.askChoices(shown.line).question // the choices show in the circle's window
                    guard spokenToast else { return last(shown.line, false) }
                    let words = shown.line.split(separator: " ").count
                    Toast.show(shown.line, near: NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1), seconds: min(20, 3 + Double(words) / 3))
                    if words <= 12 { report(shown.line) }
                    return
                }
                if profile.wide {
                    // Round 18 (W1): the line is shown exactly. W1r (R1): only a question to the user (no tool, no web)
                    // makes the next press its answer; a full answer never waits.
                    // S2b: a chat hand-off's question is answered in its chat, never by the next press (no follow-up from it).
                    // C5: only a question whose next press answers it asks back (that follow-up records); a chat hand-off records once.
                    if onEvent == nil, round < AgentRequest.maxAskRounds,
                       AgentRequest.wideAwaitsAnswer(line: line, toolCalls: tools.steps, web: tools.marks.web, stopped: loop.lastStopped) {
                        askedBack = true
                        if self.askedFollowUp(text, spoken: followUp, wide: true, question: line, words: ownWords ?? text,
                                              round: round + 1, trayID: trayID, typed: typed) { armedQuestion = line }
                    }
                    return last(line, false)
                }
                let shown = AgentRequest.afterDone(line, request: text, context: self.commands.actionContext,
                                                   toolsOK: tools.okCalls, stopped: loop.lastStopped) // Repair A2-2
                askedBack = shown.awaitAnswer || AgentRequest.spokenAsk(line) != nil // M2-R 1: an ASK: end asks back, armed or not
                if shown.awaitAnswer, round < AgentRequest.maxAskRounds,
                   self.askedFollowUp(text, spoken: followUp, question: shown.line, words: ownWords ?? text, round: round + 1,
                                      trayID: trayID, typed: typed) { armedQuestion = shown.line }
                last(shown.line, false)
            case .failed(let line): last(line, true)
            case .question:
                // Repair A1 (B): a chat as before, except a bare request, which gets the one follow-up question.
                guard let self else { return }
                switch AgentRequest.afterQuestion(text, context: self.commands.actionContext) {
                case .ask(let line):
                    if let onQuestion { return onQuestion() } // S2b: a chat hand-off's question goes back to its chat
                    if round < AgentRequest.maxAskRounds,
                       self.askedFollowUp(text, spoken: followUp, question: line,
                                          model: profile.spoken ? ModelChoice(rawValue: profile.model) : nil, // S2b: joins spoken again
                                          effort: profile.spoken ? profile.effort : nil, words: ownWords ?? text, round: round + 1,
                                          trayID: trayID, typed: typed) { armedQuestion = line }
                    report(line)
                case .chat:
                    if let onQuestion { return onQuestion() } // S2b: never a second chat
                    self.askSpoken(text, mouse: mouse, app: app, userAuthored: ownWords == nil) // joined text: false
                }
            }
        }
    }

    /// A quick answer, unless text is highlighted (then the question is about it: a chat, as before). A question
    /// Claude says needs more, or a failure, goes to a chat too.
    private func quickAnswer(_ text: String) {
        let mouse = NSEvent.mouseLocation, app = NSWorkspace.shared.frontmostApplication
        guard let app, !answerer.isRunning, let runner = commands.actions else { return askSpoken(text, mouse: mouse, app: app, userAuthored: true) }
        // Round 18, W3: with today's spoken money used, the question goes to a chat instead (not a spoken run).
        guard SpokenLimits.gate(wide: false, spentToday: spokenSpend.today) == .run else { return askSpoken(text, mouse: mouse, app: app, userAuthored: true) }
        SelectionReader.read(app: app, mouse: mouse, allowCopy: false) { [weak self] found in
            guard let self else { return }
            if let found, !found.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return self.dock.openChat(found, asking: text, userAuthored: true) // raw spoken words
            }
            self.voice.say("Looking it up…")
            let tools = AgentTools(runner: runner, confirmScript: { _, _ in false })
            self.answerer.run(text, tools: tools, profile: .answer) { [weak self] outcome in
                guard let self else { return }
                // F1.2: a second answer refused while the first still runs ("still working") never charges the first one's cost again.
                if !self.answerer.isRunning {
                    self.spokenSpend.add(SpokenLimits.charge(cost: self.answerer.lastCostUSD, estimate: self.answerer.liveCostUSD, review: 0))
                }
                if case .done(let line) = outcome, !line.hasPrefix("Stopped:") {
                    let words = Double(line.split(separator: " ").count)
                    Toast.show(line, near: NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1), seconds: min(20, 3 + words / 3))
                } else {
                    self.askSpoken(text, mouse: mouse, app: app, userAuthored: true) // raw spoken words
                }
            }
        }
    }

    /// A spoken question with no picture: to the open chat, or a new one about what's highlighted.
    /// `mouse` and `app`: read when the words came (the agent loop hands a question back seconds later).
    /// `userAuthored` (S2b repair 6c): true only when `text` is the user's raw spoken or typed words (a chat may then
    /// hand the words to Merlin's tools); a joined follow-up or any other text passes false.
    private func askSpoken(_ text: String, mouse: NSPoint = NSEvent.mouseLocation,
                           app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication, userAuthored: Bool = false) {
        guard let app else { return }
        SelectionReader.read(app: app, mouse: mouse, allowCopy: false) { [weak self] found in
            let selection = found ?? Selection(text: "", appName: app.localizedName ?? "your screen",
                                               context: ContextBox(resolved: nil), pid: app.processIdentifier,
                                               mouse: mouse, bundleID: app.bundleIdentifier)
            self?.dock.openChat(selection, asking: text, userAuthored: userAuthored)
        }
    }

    /// Tab+\ (or the menu item): box an area you can't highlight and ask about it.
    private func startSnip() {
        guard !Settings.shared.paused, !Snipper.isActive else { return }
        trigger.hide()
        guard canCapture() else { return }
        let app = NSWorkspace.shared.frontmostApplication
        dock.prepareForSnip() // open chats step aside for a moment so they aren't in the picture
        Snipper.run(finished: { [weak self] in self?.dock.finishSnip() }) { [weak self] jpeg, png, mouse in
            self?.askAboutSnip(jpeg: jpeg, png: png, mouse: mouse, app: app)
        }
    }

    /// Screen Recording is allowed; if not, asks for it and says why.
    private func canCapture() -> Bool {
        guard ScreenCapture.hasPermission else {
            let mouse = NSEvent.mouseLocation
            ScreenCapture.requestPermission()
            Toast.show("Snipping needs Screen Recording permission. Turn Merlin on in System Settings → Privacy & Security → Screen Recording.",
                       near: NSRect(x: mouse.x, y: mouse.y - 10, width: 1, height: 1))
            return false
        }
        return true
    }

    /// A snip (or point-to-ask picture) is taken: keep it, then open a chat about it (asking `question` if one was spoken).
    private func askAboutSnip(jpeg: Data, png: Data, mouse: NSPoint, app: NSRunningApplication?, asking question: String? = nil,
                              source: ScreenshotRecord.Source = .snip) {
        // Every snip is kept in the dashboard, whether or not there's a free chat to ask about it.
        ScreenshotInbox.shared.addSnip(png: png, app: app, source: source)
        guard dock.hasRoom else {
            Toast.show("Saved to your screenshots. " + AgentDock.fullMessage, near: NSRect(x: mouse.x, y: mouse.y - 10, width: 1, height: 1))
            return
        }
        dock.openSnip(jpeg: jpeg, mouse: mouse, app: app, asking: question)
    }

    /// Point to ask: Shift was let go. Takes the area around the trail and asks about it, like a snip. With talk held,
    /// the picture waits for the spoken question (or takes the one already heard).
    private func finishPoint(withTalk: Bool) {
        guard let rect = pointAsk.end() else { return flushSpoken() }
        guard !Settings.shared.paused, !Snipper.isActive, canCapture() else { return flushSpoken() }
        trigger.hide()
        let app = NSWorkspace.shared.frontmostApplication
        pointCapturing = true
        dock.prepareForSnip()
        var taken = false
        Snipper.run(rect: rect, afterHiding: pointAsk.overlayWindowNumber, finished: { [weak self] in
            self?.dock.finishSnip()
        }) { [weak self] jpeg, png, mouse in
            guard let self else { return }
            taken = true
            self.pointCapturing = false
            if self.dropComingPicture {
                self.dropComingPicture = false // the words were a command; it already ran, and the picture is dropped
            } else if let spoken = self.pendingSpoken {
                self.pendingSpoken = nil
                self.askAboutSnip(jpeg: jpeg, png: png, mouse: mouse, app: app, asking: spoken, source: .point)
            } else if withTalk && self.voice.isBusy {
                self.pendingPicture = (jpeg, png, mouse, app, Date()) // the words are still on their way
            } else {
                self.askAboutSnip(jpeg: jpeg, png: png, mouse: mouse, app: app, source: .point)
            }
        }
        // `finished` runs before the picture is read; if no picture came, the words (if any) go on without it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, !taken, self.pointCapturing else { return }
            self.pointCapturing = false
            self.dropComingPicture = false
            self.flushSpoken()
        }
    }

    /// Words spoken while pointing, when no picture is coming after all: ask them as usual.
    private func flushSpoken() {
        guard let text = pendingSpoken else { return }
        pendingSpoken = nil
        askSpoken(text, userAuthored: true) // raw spoken words
    }

    /// "Summarize this video" said aloud: the same summarizer as the menu's.
    private func summarizeVideo(_ intent: VideoIntent) {
        switch intent {
        case .youtube(let id?): dock.openVideo(.youtube(id: id), near: NSEvent.mouseLocation)
        case .youtube(nil): summarizeVideo(.youtubeTab)
        case .listenAlong: summarizeVideo(.listen)
        }
    }

    /// Menu bar → Summarize Video.
    private func summarizeVideo(_ choice: VideoMenuChoice) {
        let mouse = NSEvent.mouseLocation
        let near = NSRect(x: mouse.x, y: mouse.y - 10, width: 1, height: 1)
        switch choice {
        case .youtubeTab:
            // Opening Merlin's menu (or speaking) doesn't change the front app, so this is the browser you were in.
            switch VideoIntent.locate() {
            case .video(let id): dock.openVideo(.youtube(id: id), near: mouse)
            case let problem: Toast.show(VideoIntent.explain(problem), near: near)
            }
        case .listen:
            guard ScreenCapture.hasPermission else {
                ScreenCapture.requestPermission()
                return Toast.show("Listening needs Screen & System Audio Recording permission.", near: near)
            }
            dock.openVideo(.listen, near: mouse)
        case .file:
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.movie, .audio, .audiovisualContent]
            panel.message = "Choose a video or audio file to summarize"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            dock.openVideo(.file(url), near: mouse)
        }
    }

    /// Menu-less apps don't get ⌘C/⌘V/⌘A in text fields without an Edit menu.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        if MerlinUITest.isOn() { main.addItem(testMenuItem()) }
        NSApp.mainMenu = main
    }

    /// A UI-test copy only (`MERLIN_UI_TEST=1`): a "Test" menu that opens each window through its existing entry point,
    /// since that copy has no global hotkeys and its dock panels are not in the accessibility window list.
    private func testMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Test")
        for (title, action) in MerlinUITest.menuTitles.map({ ($0, #selector(testMenuAction(_:))) }) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            i.target = self
        }
        item.submenu = menu
        return item
    }

    @objc private func testMenuAction(_ sender: NSMenuItem) {
        switch sender.title {
        case "Show Tasks": TaskStrip.shared.toggle(on: nil)
        case "New Note": MainActor.assumeIsolated { NoteWindow.openNew() }
        case "Open Library": LibraryWindow.shared.show()
        case "Open Ask": chatShortcut()
        case "Open Settings": LibraryWindow.shared.showSettings()
        default: break
        }
    }
}

Migration.runIfNeeded() // first of all: copies the old Margin settings and data folder, once. Skips every test/shot flag.
if CommandLine.arguments.contains("--mcp") { MCPServer.runStdio() } // before any UI/font setup: stdout is protocol-only
MerlinFonts.register()
let arguments = CommandLine.arguments

/// The word right after the flag at `arguments[i]`, if there is one.
func argument(after i: Int) -> String? { arguments.indices.contains(i + 1) ? arguments[i + 1] : nil }
if arguments.contains("--selftest") { SelfTest.claudeRoundTrip() }
if let i = arguments.firstIndex(of: "--spotifyfocusprobe") { MainActor.assumeIsolated { LiveSpotifyFocus.runProbe(seconds: Double(argument(after: i) ?? "") ?? 3) } }
// Headless: sends one request through the Library Assistant's real path (prompt, Haiku, parse) and prints what came back. Runs nothing.
if let i = arguments.firstIndex(of: "--assistantcheck"), i + 1 < arguments.count {
    MainActor.assumeIsolated {
        let assistant = LibraryAssistant()
        let prompt = assistant.userPrompt(arguments[i + 1], history: [])
        switch ClaudeOneShot.runSync(prompt, system: LibraryAssistant.systemPrompt, model: .haiku, effort: "low", timeout: 90) {
        case .failure(let failure): print("FAILURE: \(failure.localizedDescription)")
        case .success(let reply):
            print("REPLY: \(reply.text)")
            if let plan = LibraryAssistant.parse(reply.text) {
                print("PARSED say=\(plan.say) actions=\(plan.actions.map(\.type)) risk=\(LibraryAssistant.risk(of: plan))")
            } else { print("PARSE FAILED") }
        }
    }
    exit(0)
}
if let i = arguments.firstIndex(of: "--livecheck"), i + 1 < arguments.count { MainActor.assumeIsolated { LiveCheck.run(directory: arguments[i + 1]) } }
if let i = arguments.firstIndex(of: "--settingsshots"), arguments.indices.contains(i + 1) { MainActor.assumeIsolated { LibrarySettingsView.renderShots(to: URL(fileURLWithPath: arguments[i + 1])); LibrarySettingsView.renderShortcutShots(to: URL(fileURLWithPath: arguments[i + 1])) }; exit(0) }
if arguments.contains("--agenttest") {
    if arguments.contains("asks") { FeatureTests.askLiveTest() } // Round 20 A6: the two ask lists
    FeatureTests.agentLiveTest()
}
if arguments.contains("--workertest") { FeatureTests.workerLiveTest() }
if arguments.contains("--agentreview") { FeatureTests.agentReviewLive() }
if let i = arguments.firstIndex(of: "--agentsshot"), i + 1 < arguments.count { MainActor.assumeIsolated { AgentsWindow.renderShot(to: URL(fileURLWithPath: arguments[i + 1])) } }
if arguments.contains("--unittest") { SelfTest.unitTests() }
if let i = arguments.firstIndex(of: "--orbtest") { OrbTests.golden(path: argument(after: i) ?? "third_party/thinking-orbs/orbs-golden.json") }
if arguments.contains("--localtest") { LocalTests.live(withClaude: arguments.contains("claude")) }
if arguments.contains("--capturetest") { SelfTest.captureTest() }
if let i = arguments.firstIndex(of: "--calendardemo") {
    let dir = (argument(after: i) ?? NSTemporaryDirectory())
    MainActor.assumeIsolated { FeatureTests.calendarDemo(directory: dir) }
}
if let i = arguments.firstIndex(of: "--voicetest") { FeatureTests.voiceTest(phrase: argument(after: i)) }
if arguments.contains("--doctest") { FeatureTests.liveDocumentTest() }
if arguments.contains("--visualrendertest") { FeatureTests.visualRenderTest() }
if arguments.contains("--visualsandboxtest") { FeatureTests.visualSandboxTest() }
if let i = arguments.firstIndex(of: "--visualshots"), i + 2 < arguments.count {
    MainActor.assumeIsolated { FeatureTests.visualShots(svg: arguments[i + 1], directory: arguments[i + 2]) }
}
if let i = arguments.firstIndex(of: "--visuallive") { MainActor.assumeIsolated { FeatureTests.visualLiveTest(directory: argument(after: i) ?? NSTemporaryDirectory()) } }
if arguments.contains("--voicecheck") { FeatureTests.voiceCheck() }
if arguments.contains("--voicelag") { FeatureTests.voiceLag() }
if arguments.contains("--voicedictation") { FeatureTests.dictationTest() }
// `--loadcheck <dir>`: loads a COPY of a Library folder and prints what was read against what is on disk. Never point it at the real folder.
if let i = arguments.firstIndex(of: "--loadcheck"), let dir = argument(after: i) {
    let url = URL(fileURLWithPath: dir)
    func files(_ sub: String) -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(sub).path)) ?? []).filter { $0.hasSuffix(".json") }.count }
    let before = (files("chats"), files("notes"), files("screenshots"), files("bin"))
    let lib = Library(directory: url)
    print("on disk before: chats=\(before.0) notes=\(before.1) screenshots=\(before.2) bin=\(before.3)")
    print("loaded:         chats=\(lib.chats.count) notes=\(lib.notes.count) screenshots=\(lib.screenshots.count) bin=\(lib.binned.count) sheets=\(lib.sheets.count)")
    lib.flush()
    print("on disk after:  chats=\(files("chats")) notes=\(files("notes")) screenshots=\(files("screenshots")) bin=\(files("bin"))")
    exit(0)
}
if arguments.contains("--trailcheck") { PointToAsk.liveTrailCheck() }
if arguments.contains("--voicemodelcheck") { Dictation.printModelStatus() }
if arguments.contains("--namingtest") { FeatureTests.liveNamingTest() }
if arguments.contains("--videochattest") { FeatureTests.videoChatTest() }
if arguments.contains("--switchtest") { FeatureTests.liveSwitchTest() }
if arguments.contains("--historytest") { FeatureTests.liveHistoryTest() }
if arguments.contains("--bintest") { FeatureTests.liveBinTest() }
if arguments.contains("--screenshottest") { FeatureTests.liveScreenshotTest() }
if let i = arguments.firstIndex(of: "--pilldemo") {
    let dir = (argument(after: i) ?? NSTemporaryDirectory())
    MainActor.assumeIsolated { FeatureTests.pillDemo(directory: dir) }
}
if arguments.contains("--libtest") { FeatureTests.liveLibraryTest() }
if arguments.contains("--tokenbench") { FeatureTests.tokenBench() }
if let i = arguments.firstIndex(of: "--uishots"), i + 1 < arguments.count { MainActor.assumeIsolated { UIShots.run(directory: arguments[i + 1]) } }
// The edge dock's real Liquid Glass on the real screen, fixtures only: six pictures into the folder, then exit.
if let i = arguments.firstIndex(of: "--edgeglasscheck"), i + 1 < arguments.count { MainActor.assumeIsolated { FeatureTests.edgeGlassCheck(directory: arguments[i + 1]) } }
if let i = arguments.firstIndex(of: "--chromeshots"), i + 1 < arguments.count { MainActor.assumeIsolated { ChromeShots.run(directory: arguments[i + 1]) } }
if let i = arguments.firstIndex(of: "--orbshots"), i + 1 < arguments.count { MainActor.assumeIsolated { ThinkingOrb.renderShots(to: URL(fileURLWithPath: arguments[i + 1], isDirectory: true)) } }
if let i = arguments.firstIndex(of: "--glyphshots"), i + 1 < arguments.count { MainActor.assumeIsolated { GlyphGallery.renderShots(to: URL(fileURLWithPath: arguments[i + 1], isDirectory: true)); exit(0) } }
if let i = arguments.firstIndex(of: "--sectorshots"), i + 1 < arguments.count { MainActor.assumeIsolated { SectorEditorView.renderShots(to: URL(fileURLWithPath: arguments[i + 1], isDirectory: true)); exit(0) } }
if let i = arguments.firstIndex(of: "--libdemo") {
    let dir = (argument(after: i) ?? NSTemporaryDirectory())
    MainActor.assumeIsolated { FeatureTests.libraryDemo(directory: dir) }
}
if let i = arguments.firstIndex(of: "--sidebartest") {
    SelfTest.sidebarTest(outputDirectory: argument(after: i))
}
if let i = arguments.firstIndex(of: "--glowtest") {
    SelfTest.glowTest(outputDirectory: argument(after: i))
}
if let i = arguments.firstIndex(of: "--placetest") {
    SelfTest.placeTest(outputDirectory: argument(after: i))
}
if arguments.contains("--permtest") {
    // What macOS currently lets this copy of Merlin do (run via `open`, so it's checked as Merlin itself).
    print("accessibility: \(AXIsProcessTrusted())")
    print("screen recording: \(ScreenCapture.hasPermission)")
    exit(0)
}
if arguments.contains("--micprobe") {
    // Is the microphone quick to start? Needs the permission already granted (this never asks for it). Run via `open`.
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    guard status == .authorized else {
        print("microphone permission: \(["not asked yet", "restricted", "denied", "allowed"][status.rawValue]); nothing was recorded")
        exit(0)
    }
    setvbuf(stdout, nil, _IONBF, 0)
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task {
        print(await Dictation.probe(seconds: 1.5))
        exit(0)
    }
    NSApplication.shared.run()
}
if arguments.contains("--saytest") { SelfTest.sayTest() }
if let i = arguments.firstIndex(of: "--youtubetest") {
    SelfTest.youtubeTest(id: (argument(after: i) ?? "arj7oStGLkU"))
}
if let i = arguments.firstIndex(of: "--videodemo") {
    Demo.videos(outputDirectory: (argument(after: i) ?? NSTemporaryDirectory()))
}
if let i = arguments.firstIndex(of: "--graphtest") {
    let dir = argument(after: i)
    MainActor.assumeIsolated { SelfTest.graphTest(outputDirectory: dir) }
}
if let i = arguments.firstIndex(of: "--localdemo") {
    LocalTests.demo(outputDirectory: (argument(after: i) ?? NSTemporaryDirectory()))
}
if let i = arguments.firstIndex(of: "--summarydemo") {
    Demo.summaries(outputDirectory: (argument(after: i) ?? NSTemporaryDirectory()))
}
if let i = arguments.firstIndex(of: "--graphdemo") {
    let dir = (argument(after: i) ?? NSTemporaryDirectory())
    MainActor.assumeIsolated { Demo.graphs(outputDirectory: dir) } // top-level code runs on the main thread
}
if let i = arguments.firstIndex(of: "--voicedemo") {
    Demo.voice(outputDirectory: (argument(after: i) ?? NSTemporaryDirectory()))
}
if let i = arguments.firstIndex(of: "--render-icon"), arguments.indices.contains(i + 1) {
    ClaudeMark.renderIconset(to: arguments[i + 1])
}
if let i = arguments.firstIndex(of: "--demo") {
    Demo.run(outputDirectory: (argument(after: i) ?? NSTemporaryDirectory()))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(MerlinUITest.isOn() ? .regular : .accessory)
app.run()
