import AppKit
import Combine

// Round 19 S3: the task tray (pure rows: no window, no real agent, no disk), and later the work window and the strip.

extension FeatureTests {
    @MainActor
    static func taskTrayChecks(_ check: (String, Bool) -> Void) {
        let now = Date()
        func job(_ name: String, _ state: AgentJobView.State, started: TimeInterval? = 60, ended: TimeInterval? = nil,
                 result: String? = nil, steps: [String]? = nil, bot: UUID? = nil) -> AgentJobView {
            var j = AgentJobView(id: UUID(), name: name, task: name.lowercased(), state: state, step: "step of \(name)",
                                 started: started.map { now - $0 }, ended: ended.map { now - $0 }, tokens: 0, costUSD: nil,
                                 resultNote: nil, result: result, botID: bot)
            j.steps = steps
            return j
        }

        // The pool: seen active, then finished from its history copy.
        do {
            let tray = TaskTray(source: nil)
            var working = job("Price sources", .working)
            tray.sync(jobs: [working], history: [])
            check("tray: a pool job seen working gives one running pool item",
                  tray.items.count == 1 && tray.items.first?.phase == .running && tray.items.first?.source == .pool)
            working.state = .done
            working.ended = now
            working.result = "Five sources found."
            working.steps = ["Reading: econlib.org", "Wrote in the note"]
            tray.sync(jobs: [], history: [working])
            check("tray: the job left the pool and its history says done: finished, with the history's result and steps",
                  tray.items.count == 1 && tray.items.first?.phase == .done && tray.items.first?.job.result == "Five sources found."
                  && tray.items.first?.job.steps?.count == 2)
            tray.sync(jobs: [], history: [])
            check("tray: the pool's own trim of its history keeps an unclicked finished circle", tray.items.count == 1)
            let old = job("Old launch", .done, ended: 100)
            tray.sync(jobs: [], history: [old, working])
            check("tray: a history job never seen active (an old launch) gives no item", !tray.items.contains { $0.id == old.id })
            tray.seen(working.id)
            tray.sync(jobs: [], history: [working])
            check("tray: seen on a finished item removes it, and the same history does not bring it back", tray.items.isEmpty)
            let running = job("Still going", .working)
            tray.sync(jobs: [running], history: [])
            tray.seen(running.id)
            check("tray: seen on a running item keeps it", tray.items.count == 1 && tray.items.first?.isActive == true)
            tray.sync(jobs: [], history: [])
            check("tray: an active job that left the pool with no record is dropped", tray.items.isEmpty)
        }

        // The cap: 12 circles, the oldest finished one goes first; active ones always stay.
        do {
            let tray = TaskTray(source: nil)
            let finished = (0..<14).map { job("Done \($0)", .working, started: Double(400 + $0)) }
            tray.sync(jobs: finished, history: [])
            let ended = finished.enumerated().map { i, j -> AgentJobView in
                var d = j; d.state = .done; d.ended = now - Double(i * 10); return d
            }
            tray.sync(jobs: [], history: ended)
            check("tray: with 14 finished items, the newest 12 stay",
                  tray.items.count == 12 && tray.items.map(\.id) == ended.prefix(12).map(\.id))
            let active = (0..<11).map { job("Active \($0)", .working, started: Double(100 - $0)) }
            tray.sync(jobs: active, history: ended)
            check("tray: with 11 active and 12 finished, all 11 active stay and the newest finished one fills the 12th place",
                  tray.items.count == 12 && tray.items.filter(\.isActive).count == 11 && tray.items.last?.id == ended[0].id)
            check("tray: order: active by start time (oldest first), then finished newest first",
                  tray.items.prefix(11).map(\.id) == active.map(\.id))
        }

        // A spoken or typed run.
        do {
            let tray = TaskTray(source: nil)
            var stops = 0
            let id = tray.beginRun(task: "find five sources on price ceilings", stop: { stops += 1 })
            check("tray run: beginRun gives a running run item", tray.items.first?.phase == .running && tray.items.first?.source == .run
                  && tray.items.first?.job.name == AgentPool.name(for: "find five sources on price ceilings"))
            tray.runStep(id, "Reading: econlib.org")
            tray.runStep(id, "Reading: econlib.org")
            for i in 0..<20 { tray.runStep(id, "step \(i)") }
            let steps = tray.items.first?.job.steps ?? []
            check("tray run: runStep adds a step, drops a repeat of the last one, keeps 12 at most",
                  steps.count == AgentJobView.maxSteps && steps.last == "step 19" && tray.items.first?.job.step == "step 19")
            tray.runAsking(id, true)
            let asking = tray.items.first?.phase == .asking
            tray.runAsking(id, false)
            check("tray run: runAsking true asks, false works again", asking && tray.items.first?.phase == .running)
            tray.stop(id)
            tray.stop(id)
            check("tray run: Stop calls the run's own closure exactly once", stops == 1)
            tray.endRun(id, TaskTray.runEnd(.done("Stopped: you stopped it."), stopped: true))
            check("tray run: endRun gives a finished item", tray.items.first?.phase == .stopped && tray.items.first?.job.ended != nil)
            let before = tray.items
            tray.runStep(id, "a late step")
            check("tray run: a runStep after endRun changes nothing", tray.items == before)
            tray.runAsking(id, false)
            tray.runAsking(id, true)
            check("tray run: endRun, then a late runAsking(false) (or true): the item stays finished",
                  tray.items == before && tray.items.first?.isActive == false)
            tray.endRun(id, .done("again"))
            check("tray run: a second endRun changes nothing", tray.items == before)
            tray.seen(id)
            check("tray run: seen clears a finished run", tray.items.isEmpty)
            let other = UUID()
            tray.runStep(other, "x"); tray.runAsking(other, true); tray.endRun(other, .done("x"))
            check("tray run: an unknown id changes nothing", tray.items.isEmpty)
            let poolJob = job("Pool job", .working)
            tray.sync(jobs: [poolJob], history: [])
            tray.runStep(poolJob.id, "x"); tray.runAsking(poolJob.id, true); tray.endRun(poolJob.id, .failed("x"))
            check("tray run: run calls never change a pool item", tray.items.first?.job == poolJob)
        }

        // The run end mapping (pure).
        check("tray: runEnd maps done+stopped to stopped, failed to failed, a question to done",
              TaskTray.runEnd(.done("Stopped: x"), stopped: true) == .stopped("Stopped: x")
              && TaskTray.runEnd(.done("ok"), stopped: false) == .done("ok")
              && TaskTray.runEnd(.failed("no"), stopped: false) == .failed("no")
              && TaskTray.runEnd(.question, stopped: false) == .done("Continued as a question to you."))

        // A pool fixture: stop by exact id, and its changes reach the tray.
        do {
            let fx = FixtureDockAgents.sample()
            let tray = TaskTray(source: fx)
            check("tray: a pool fixture's active jobs become items; its old history does not",
                  tray.items.count == fx.jobs.count && tray.items.allSatisfy(\.isActive))
            let first = fx.jobs[0].id
            tray.stop(first)
            check("tray: Stop on a pool item reaches the pool with its exact id", fx.stopped == [first])
            var changes = 0
            let sink = tray.objectWillChange.sink { changes += 1 }
            fx.jobs = Array(fx.jobs.dropLast())
            _ = EdgeDockFixtures.waitUntil(0.5) { changes > 0 }
            check("tray: a pool change reaches the tray within 0.5 s", changes > 0 && tray.items.count == fx.jobs.count)
            sink.cancel()
        }

        // The dock's cog: a run lights it too.
        do {
            let (d, name) = EdgeDockFixtures.defaults()
            defer { EdgeDockFixtures.forget(name) }
            let am = EdgePanelModel(apps: EdgeDockFixtures.appStore(FixtureDockWorkspace(), defaults: d),
                                    spotify: EdgeDockFixtures.spotify(FixtureSpotifyBackend(.stopped)), songs: SpotifySongs(folder: nil))
            let tray = TaskTray(source: nil)
            am.taskTray = tray
            let id = tray.beginRun(task: "turn the volume down", stop: {})
            check("tray: the dock with one active run and no pool job shows the working cog", am.agentHub.state == .working
                  && am.agentHub.running == 1)
            tray.endRun(id, .done("Done."))
            check("tray: a run that just ended done shows the check", am.agentHub.state == .done)
        }

        check("tray: the tests never reach the app's tray", TaskTray.live() == nil)
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        func src(_ f: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)) ?? "" }
        let traySrc = src("TaskTray.swift")
        check("tray source: not main-actor bound, each mutator checks the main queue, nothing goes to disk",
              !traySrc.isEmpty && !traySrc.contains("@MainActor")
              && traySrc.components(separatedBy: "dispatchPrecondition(condition: .onQueue(.main))").count - 1 == 11 // R20: + resumeRun, endAsking, reply
              && !traySrc.contains("UserDefaults") && !traySrc.contains("FileManager") && !traySrc.contains("write(to"))
        let edgeSrc = src("EdgeAgents.swift")
        check("tray source: DockAgents.hub stays pure (no tray inside it)", !edgeSrc.isEmpty && !edgeSrc.contains("TaskTray"))
        taskWorkWindowChecks(check, src: src)
        taskStripChecks(check, src: src, job: job)
        taskRunWiringChecks(check, src: src)
    }

    /// The run wiring (commit 6): a spoken or typed run gets one circle after every early return; a chat hand-off none.
    private static func taskRunWiringChecks(_ check: (String, Bool) -> Void, src: (String) -> String) {
        let m = src("main.swift")
        let body = m.components(separatedBy: "private func runAgent(").dropFirst().first?
            .components(separatedBy: "    /// A quick answer, unless").first ?? ""
        func at(_ s: String) -> String.Index? { body.range(of: s)?.lowerBound }
        let cap = at("guard spokenLoops.count < Self.maxSpokenRuns"), gate = at("SpokenLimits.gate(wide: profile.wide")
        let route = at("bots.route(text)"), loop = at("let loop = AgentLoop(), key = ObjectIdentifier(loop)")
        let begin = at("TaskTray.live()?.beginRun(task: text, stop: { [weak loop] in loop?.stop(force: false, reason: \"you stopped it\") })")
        let onStep = at("tools.onStep = { line in step(line + \"…\") }"), run = at("loop.run(text, tools: tools")
        let ordered = [route, gate, cap, loop, begin, onStep, run].compactMap { $0 }
        check("tray wiring: the loop and its circle come after the route, the spend gate and the runs cap, before the steps and the run",
              ordered.count == 7 && ordered == ordered.sorted())
        check("tray wiring: a chat hand-off gets no circle", body.contains("let trayID = onEvent == nil"))
        check("tray wiring: steps and dialogs reach the circle on the main queue",
              body.contains("DispatchQueue.main.async { TaskTray.live()?.runStep(trayID, line) }")
              && body.contains("tools.onAsk = { asking in DispatchQueue.main.async { TaskTray.live()?.runAsking(trayID, asking) } }"))
        let finish = body.components(separatedBy: "chatSoFar: chatSoFar, pastTasks: past) { [weak self] outcome in\n").dropFirst().first ?? ""
        // R20 A1: the end is the closure's first defer (after the armed-question slot), so the branches below set what it shows.
        let lines = finish.components(separatedBy: "\n")
        check("tray wiring: the run's end is the finish closure's first defer, not behind self",
              lines.count > 2 && lines[0].hasPrefix("            var armedQuestion: String?")
              && lines[1].hasPrefix("            defer { if let trayID { TaskTray.live()?.endRun(trayID, TaskTray.runEnd(outcome, stopped: loop.lastStopped, declined: tools.declined, armed: armedQuestion != nil, shown: armedQuestion"))
    }

    /// The work window (commit 4): its held card is the old card's copy, and it has no other path to a yes.
    private static func taskWorkWindowChecks(_ check: (String, Bool) -> Void, src: (String) -> String) {
        let w = src("TaskWorkWindow.swift")
        func count(_ s: String, _ of: String) -> Int { s.components(separatedBy: of).count - 1 }
        check("work window: the held card's two buttons call the store's answer with the message id, and nothing else answers",
              !w.isEmpty && w.contains("bots.answer(m.id, yes: false)") && w.contains("bots.answer(m.id, yes: true)")
              && count(w, "answer(") == 2)
        check("work window: no hold, waiter, dialog or approval code, and no key",
              ["AgentHoldWaiter", ".give(", "holds[", "setOutcome", "AgentDialog", "AgentApproval(", "keyboardShortcut"]
                .allSatisfy { !w.contains($0) })
        let no = w.range(of: "Text(\"Don't allow\")"), yes = w.range(of: "Text(\"Allow\")")
        check("work window: the fixed labels, No before Yes, neither button can take the focus",
              no != nil && yes != nil && (no?.lowerBound ?? w.endIndex) < (yes?.lowerBound ?? w.startIndex)
              && !w.contains("a.yes") && !w.contains("a.no)") && count(w, ".focusable(false)") >= 2
              && !w.contains(".focusable()") && !w.contains(".focusable(true)"))
        check("work window: the countdown runs only while the card waits, the elapsed clock only while the task is active",
              w.contains("if live {\n                        TimelineView(.periodic(from: .now, by: 1))")
              && w.contains("if item.isActive {\n                    TimelineView(.periodic(from: .now, by: 1))")
              && count(w, "TimelineView(") == 2)
        check("work window: Cancel is the routines store's own cancel; no other routine write",
              w.contains("_ = schedules.cancel(s.id)") && !w.contains(".add(") && !w.contains("save("))
        check("work window: after makePanel a normal level, a small floor, and a strongly held close watcher as the delegate",
              w.contains("p.level = .normal") && w.contains("p.minSize = minSize") && w.contains("closers[key] = closer")
              && w.contains("p.delegate = closer") && TaskWorkWindow.minSize.width <= 440 && TaskWorkWindow.minSize.height <= 380)
        check("work window: the content scales in from 0.96, never from 0",
              w.contains("? 1 : 0.96)") && !w.contains("scaleEffect(0") && !w.contains("scale: 0)"))
        // The screen pick (pure): the dock's screen wins, else the first (menu-bar) screen.
        let one = (frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visible: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let two = (frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080), visible: NSRect(x: 1440, y: 0, width: 1920, height: 1050))
        check("work window: a dock on the second screen centres the window there; no dock: the first screen",
              TaskScreen.visible(for: two.frame, screens: [one, two]) == two.visible
              && TaskScreen.visible(for: nil, screens: [one, two]) == one.visible
              && two.visible.contains(TaskScreen.centred(TaskWorkWindow.size, in: two.visible)))
    }

    /// The strip (commit 5): the layout, the screen, the modes, no motion with nothing active, and the entry points.
    private static func taskStripChecks(_ check: (String, Bool) -> Void, src: (String) -> String,
                                        job: (String, AgentJobView.State, TimeInterval?, TimeInterval?, String?, [String]?, UUID?) -> AgentJobView) {
        func count(_ s: String, _ of: String) -> Int { s.components(separatedBy: of).count - 1 }
        // The layout (pure): label room on the left, glow room on every side, inside the visible frame.
        let visible = NSRect(x: 0, y: 0, width: 1512, height: 944) // a notched screen: the visible frame is below the notch
        let three = TaskStrip.frame(count: 3, visible: visible)
        let d = AgentArcStyle.stripCircle, gap = AgentArcStyle.stripSpacing
        check("strip: the frame keeps about 190 pt of label room and at least 10 pt of glow room",
              TaskStrip.labelRoom >= 190 && TaskStrip.glowInset >= 10
              && abs(three.width - (TaskStrip.labelRoom + 3 * d + 2 * gap + 2 * TaskStrip.glowInset)) < 0.5
              && abs(three.height - (d + 2 * TaskStrip.glowInset)) < 0.5)
        check("strip: the frame sits at the top right, inside the visible frame (below the menu bar and the notch)",
              visible.contains(three) && abs(three.maxX - (visible.maxX - TaskStrip.margin + TaskStrip.glowInset)) < 0.5
              && abs(three.maxY - (visible.maxY - TaskStrip.margin + TaskStrip.glowInset)) < 0.5)
        let nine = TaskStrip.frame(count: 9, visible: visible)
        check("strip: nine circles make two rows of at most eight",
              TaskStrip.perRow == 8 && abs(nine.height - (2 * d + gap + 2 * TaskStrip.glowInset)) < 0.5
              && abs(nine.width - TaskStrip.frame(count: 8, visible: visible).width) < 0.5)
        let empty = TaskStrip.frame(count: 0, visible: visible), pill = TaskStrip.frame(count: 0, visible: visible, routines: true)
        check("strip: the empty strip has room for its line, and the Routines pill adds one row",
              empty.width >= TaskStrip.labelRoom + TaskStrip.emptyWidth && abs(pill.height - empty.height - gap - TaskStrip.pillHeight) < 0.5)
        // The screen: the dock's screen wins.
        let one = (frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visible: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let two = (frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080), visible: NSRect(x: 1440, y: 0, width: 1920, height: 1050))
        let onTwo = TaskScreen.visible(for: two.frame, screens: [one, two]).map { TaskStrip.frame(count: 2, visible: $0) }
        check("strip: a dock on the second screen puts the strip on that screen", onTwo.map { two.visible.contains($0) } == true
              && onTwo.map { one.visible.intersects($0) } == false)
        // R7: the dock gives its screen to the strip when it shows (not only on a cog click).
        let fresh = TaskStrip()
        fresh.setDock(two.frame)
        let edge = src("EdgePanel.swift")
        let present = edge.components(separatedBy: "private func present(section:").dropFirst().first?
            .components(separatedBy: "refreshNotes()").first ?? ""
        check("strip R7: the dock's screen reaches the strip when the dock shows, so the orb opens there before any cog click",
              fresh.dockScreen == two.frame && present.contains("self.screen = screen") && present.contains("DockAgents.dockScreen?(screen)")
              && src("main.swift").contains("DockAgents.dockScreen = { screen in TaskStrip.shared.setDock(screen) }")
              && TaskScreen.visible(for: fresh.dockScreen, screens: [one, two]) == two.visible)
        // R7: only the circles, the orb and the pill take a click; the label room and the glow room let it through.
        let size3 = three.size
        let hit3 = TaskStrip.solidRects(mode: .strip, count: 3, routines: false, pillWidth: 100, size: size3)
        let local3 = NSRect(origin: .zero, size: size3)
        check("strip R7: three circles give three circle-sized solid parts, flush top right inside the glow room",
              hit3.count == 3 && hit3.allSatisfy { abs($0.width - d) < 0.5 && abs($0.height - d) < 0.5 && local3.contains($0) }
              && abs((hit3.map(\.maxX).max() ?? 0) - (size3.width - TaskStrip.glowInset)) < 0.5
              && hit3.allSatisfy { abs($0.maxY - (size3.height - TaskStrip.glowInset)) < 0.5 }
              && abs((hit3.map(\.minX).min() ?? 0) - TaskStrip.labelRoom - TaskStrip.glowInset) < 0.5
              && hit3.allSatisfy { TaskStrip.takesClick(NSPoint(x: $0.midX, y: $0.midY), rects: hit3) }
              && hit3[0].minX < hit3[1].minX && hit3[1].minX < hit3[2].minX // the tray's order, left to right
              && (0..<3).allSatisfy { TaskStrip.hitIndex(NSPoint(x: hit3[$0].midX, y: hit3[$0].midY), rects: hit3) == $0 })
        check("strip R7: a point in the label room or the glow room takes no click",
              !TaskStrip.takesClick(NSPoint(x: 20, y: size3.height / 2), rects: hit3)
              && !TaskStrip.takesClick(NSPoint(x: TaskStrip.labelRoom - 10, y: size3.height / 2), rects: hit3)
              && !TaskStrip.takesClick(NSPoint(x: size3.width - 1, y: 1), rects: hit3)
              && !hit3.contains { $0.intersects(NSRect(x: 0, y: 0, width: TaskStrip.labelRoom, height: size3.height)) })
        let size9 = TaskStrip.frame(count: 9, visible: visible, routines: true).size
        let hit9 = TaskStrip.solidRects(mode: .strip, count: 9, routines: true, pillWidth: 96, size: size9)
        let pillRect = hit9.last ?? .zero
        check("strip R7: nine circles fill two rows flush right; the pill sits below them, flush right, inside the frame",
              hit9.count == 10 && Set(hit9.prefix(9).map { Int($0.minY.rounded()) }).count == 2
              && hit9.prefix(9).filter { $0.minY < hit9[0].minY - 1 }.count == 1
              && abs(pillRect.width - 96) < 0.5 && abs(pillRect.height - TaskStrip.pillHeight) < 0.5
              && abs(pillRect.maxX - (size9.width - TaskStrip.glowInset)) < 0.5 && abs(pillRect.minY - TaskStrip.glowInset) < 0.5
              && hit9.prefix(9).allSatisfy { $0.minY >= pillRect.maxY + gap - 0.5 }
              && abs(hit9[8].maxX - (size9.width - TaskStrip.glowInset)) < 0.5 && hit9[8].minY < hit9[7].minY - 1 // the ninth: row two, flush right
              && TaskStrip.hitIndex(NSPoint(x: pillRect.midX, y: pillRect.midY), rects: hit9) == 9)
        let sizeOrb = TaskStrip.frame(count: 1, visible: visible).size
        let orb = TaskStrip.solidRects(mode: .orb, count: 5, routines: true, pillWidth: 100, size: sizeOrb)
        check("strip R7: the orb is one solid circle at the top right; a hidden strip and an empty strip's line take no click",
              orb.count == 1 && abs(orb[0].maxX - (sizeOrb.width - TaskStrip.glowInset)) < 0.5
              && TaskStrip.solidRects(mode: .hidden, count: 3, routines: true, pillWidth: 100, size: sizeOrb).isEmpty
              && TaskStrip.solidRects(mode: .strip, count: 0, routines: false, pillWidth: 100, size: empty.size).isEmpty)
        // The modes (pure).
        check("strip: an open strip always shows; else the orb only while a task is active and not on a full-screen Space",
              TaskStrip.mode(expanded: true, active: 0, fullScreen: true) == .strip
              && TaskStrip.mode(expanded: false, active: 1, fullScreen: false) == .orb
              && TaskStrip.mode(expanded: false, active: 0, fullScreen: false) == .hidden
              && TaskStrip.mode(expanded: false, active: 2, fullScreen: true) == .hidden)
        let screenSize = CGSize(width: 1440, height: 900)
        check("strip: a full-screen Space is another app's normal window the size of a screen",
              TaskStrip.isFullScreen([.init(layer: 0, size: screenSize, own: false)], screens: [screenSize])
              && !TaskStrip.isFullScreen([.init(layer: 0, size: screenSize, own: true)], screens: [screenSize])
              && !TaskStrip.isFullScreen([.init(layer: 25, size: screenSize, own: false)], screens: [screenSize])
              && !TaskStrip.isFullScreen([.init(layer: 0, size: CGSize(width: 800, height: 600), own: false)], screens: [screenSize]))
        // No motion with nothing active, and none while hidden.
        let finished = [job("Done one", .done, 120, 30, "ok", nil, nil), job("Failed one", .failed, 120, 60, nil, nil, nil)]
        let doneItems = finished.map { TaskTray.Item(job: $0, source: .run) }
        check("strip: with zero active tasks no arc animates (the orb and the finished circles)",
              !TaskOrb.arc(doneItems, live: true).animates
              && finished.allSatisfy { !TaskCircle.arc($0, live: true).animates })
        let working = job("Working", .working, 30, nil, nil, nil, nil)
        check("strip: a hidden strip moves nothing, even for an active task",
              !TaskCircle.arc(working, live: false).animates
              && !TaskOrb.arc([TaskTray.Item(job: working, source: .run)], live: false).animates)
        // The source: the published flag, the dock's hover, a panel that never takes the keyboard.
        let s = src("TaskStrip.swift")
        // R7: the hover comes from the strip's own pointer watch (the panel ignores the mouse off the solid parts).
        check("strip source: a published read-only shown, the strip's own pointer watch for the hover, a panel that cannot take the keyboard",
              !s.isEmpty && s.contains("@Published private(set) var shown") && s.contains("@Published private(set) var pointerIndex")
              && s.contains("panel.ignoresMouseEvents = !on") && !s.contains(".edgeHover")
              && !s.contains(".onHover") && s.contains("canKey: false") && s.contains("Motion.still"))
        // The hold path: in the new files the only answer calls are the held card's two, with the message id.
        let all = ["TaskTray.swift", "TaskWorkWindow.swift", "TaskStrip.swift"].map(src)
        check("strip source: across the tray, the work window and the strip, the only answers are the held card's two",
              all.allSatisfy { !$0.isEmpty } && all.map { count($0, "answer(") }.reduce(0, +) == 2
              && count(all[1], "bots.answer(m.id, yes: ") == 2)
        // The entry points: nothing but its own file opens the old window.
        let needle = "AgentsWindow" + ".open("
        let files = (try? FileManager.default.contentsOfDirectory(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().path)) ?? []
        let openers = files.filter { $0.hasSuffix(".swift") && !$0.hasSuffix("Tests.swift") && $0 != "AgentsWindow.swift" && src($0).contains(needle) }
        check("strip source: no file but AgentsWindow.swift opens the old window", files.count > 20 && openers.isEmpty)
        let m = src("main.swift")
        check("strip source: the app wires the cog and the Test menu to the strip",
              m.contains("DockAgents.toggleTasks = { screen in TaskStrip.shared.toggle(on: screen) }")
              && m.contains("TaskStrip.shared.start()") && m.contains("case \"Show Tasks\": TaskStrip.shared.toggle(on: nil)")
              && !m.contains("\"Open " + "Agents\""))
    }
}
