import AVFoundation
import CoreVideo
import Foundation

extension FeatureTests {
    /// Videos of several scenes (`TeachScenes`): the reply parser, the scene-count rule, the parallel job with a fake model
    /// and a fake renderer (order, early first scene, repairs, skips, cancel, folders, numbering), the join on tiny
    /// generated clips, and the player's order. Never calls Claude or Manim.
    static func teachSceneChecks(_ check: (String, Bool) -> Void) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("merlin-scenes-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let scene = TeachVisuals.fencedBlock(TeachBriefs.manim(latex: false), language: "python") ?? ""

        // MARK: Parser
        /// The brief's example with every string made scene-specific, so the scenes differ (the repeat check keeps them).
        func variant(_ i: Int) -> String {
            guard let re = try? NSRegularExpression(pattern: #""([^"\n]*)""#) else { return scene }
            return re.stringByReplacingMatches(in: scene, range: NSRange(location: 0, length: (scene as NSString).length),
                                               withTemplate: "\"$1 v\(i)\"")
        }
        func reply(_ n: Int, prose: Bool = false) -> String {
            (1...n).map { i in
                (prose ? "Here is scene \(i), it shows a thing.\n\n" : "") + "### SCENE \(i): Caption \(i)\n```python\n# s\(i)\n\(variant(i))\n```"
            }.joined(separator: "\n\n") + (prose ? "\n\nHope this helps!" : "")
        }
        let p1 = TeachScenes.parse(reply(1)), p3 = TeachScenes.parse(reply(3)), p4 = TeachScenes.parse(reply(4, prose: true))
        check("scenes parse: 1, 3 and 4 scenes, captions and code in order, prose ignored",
              p1.count == 1 && p3.map(\.caption) == ["Caption 1", "Caption 2", "Caption 3"] && p3[2].code.hasPrefix("# s3")
              && p4.count == 4 && p4[3].caption == "Caption 4" && !p4[3].code.contains("Hope"))
        check("scenes parse: more than 4 keeps the first 4", TeachScenes.parse(reply(6)).map(\.caption) == (1...4).map { "Caption \($0)" })
        let missing = "### SCENE 1: Set-up\n```python\n\(scene)\n```\n### SCENE 2: The change\nI forgot the code.\n### SCENE 3: Result\n```python\n# three\n\(scene)\n```"
        check("scenes parse: a scene without a code block is dropped", TeachScenes.parse(missing).map(\.caption) == ["Set-up", "Result"])
        check("scenes parse: no headers but one block = one scene; nothing = none",
              TeachScenes.parse("```python\n\(scene)\n```").count == 1 && TeachScenes.parse("Sorry, no.").isEmpty)
        check("scenes parse: header variants (## Scene 2 — x, **caption**)",
              TeachScenes.parse("## Scene 1 — **Start**\n```python\na\n```\n#### SCENE 2. End\n```python\nb\n```").map(\.caption) == ["Start", "End"])

        // MARK: Scene count
        func count(_ form: VisualForm, _ answer: String, medium: VisualPlan.Medium = .video, steps: Bool = false) -> Int {
            TeachPlanner.sceneCount(form: form, medium: medium, stepByStep: steps, answer: answer)
        }
        let samples = visualLiveSamples
        let econ = samples["economics"]!.answer, forces = samples["forces"]!.answer, cell = samples["biology"]!.answer
        let algebra = samples["algebra"]!.answer, bars = samples["databar"]!.answer
        let longChain = "First the light hits the chlorophyll. Then water is split, which releases oxygen. Next the energy is stored as ATP. "
            + "After that the Calvin cycle fixes carbon dioxide. As a result glucose is made. Finally the glucose is used or stored as starch, "
            + "so the plant grows. This repeats every day while light reaches the leaf and the leaf keeps its water."
        let counts = [
            count(.economics, econ), count(.physicsSetup, forces), count(.cycle, cell), count(.processFlow, longChain),
            count(.algebraSteps, algebra), count(.dataChart, bars), count(.economics, econ, medium: .diagram),
            count(.algebraSteps, algebra, steps: true), count(.functionGraph, "The graph of y = x² is a U-shaped parabola."),
            count(.comparison, longChain), count(.physicsSetup, "A ball is at rest on the floor. The forces are balanced, weight down and the normal force up, both 5 N."),
        ]
        check("scenes count: a change or chain gets 2–4, a single idea, a still, Steps and one-picture forms get 1 (\(counts))",
              (2...3).contains(counts[0]) && (2...3).contains(counts[1]) && (2...3).contains(counts[2]) && counts[3] == 4
              && counts[4] == 2 && counts[5] == 1 && counts[6] == 1 && counts[7] == 1 && counts[8] == 1 && counts[9] == 1 && counts[10] == 1)
        var planned: VisualPlan?
        TeachPlanner.plan(request: .video, question: samples["economics"]!.question, answer: econ, manimAvailable: true,
                          classify: { _, _, done in done(fakeReply("economics\nFOCUS: demand shifts right")) }) { p, _ in planned = p }
        pump(2) { planned != nil }
        var stepsPlan: VisualPlan?
        TeachPlanner.plan(request: .steps, question: "Solve it", answer: algebra, manimAvailable: true) { p, _ in stepsPlan = p }
        pump(2) { stepsPlan != nil }
        check("scenes count: the plan carries it (video economics > 1, Steps = 1)", (planned?.scenes ?? 0) > 1 && stepsPlan?.scenes == 1)

        // MARK: Brief and progress text
        let lesson3 = TeachBriefs.lessonSection(scenes: 3)
        check("scenes brief: the format, scene 1 first and short, 7–12 s, scenes stand alone, a different view each, overrides one block",
              lesson3.contains("### SCENE 3: <caption>") && !lesson3.contains("SCENE 4") && lesson3.contains("7–12 seconds")
              && lesson3.contains("25–45 lines") && lesson3.contains("share no objects") && lesson3.contains("Write scene 1 FIRST")
              && lesson3.contains("7–9 seconds") && lesson3.contains("25–35 lines") && lesson3.contains("DIFFERENT view")
              && lesson3.contains("a zoom on the key") && lesson3.contains("only a highlight") && !lesson3.contains("where scene N−1 ended")
              && lesson3.contains("replaces the brief's \"exactly one fenced block\"") && TeachBriefs.lessonSection(scenes: 4).contains("recap"))
        var pr = TeachScenes.Progress(total: 3, writing: true)
        let t1 = pr.text
        pr.writing = false; pr.states = [.rendering, .rendering, .rendering]
        let t2 = pr.text
        pr.states = [.ready, .fixing, .rendering]
        let t3 = pr.text
        pr.states = [.ready, .rendering, .rendering]
        pr.clips = [TeachScenes.Clip(scene: 1, url: dir, caption: "")]
        let t4 = pr.text
        check("scenes stage text: writing, rendering, fixing, ready (\(t1) | \(t2) | \(t3) | \(t4))",
              t1 == "Writing scene 1 of 3…" && t2 == "Rendering scene 1 of 3…" && t3 == "Fixing scene 2…" && t4 == "Scene 1 ready, 2 more…")

        // MARK: Tiny real clips (AVAssetWriter, no Manim)
        let clipA = dir.appendingPathComponent("a.mp4"), clipB = dir.appendingPathComponent("b.mp4")
        let madeA = writeClip(clipA, frames: 8, gray: 40), madeB = writeClip(clipB, frames: 8, gray: 200)
        func duration(_ url: URL) -> Double {
            var d: Double?
            Task { d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? -1 }
            pump(5) { d != nil }
            return d ?? -1
        }
        let joinTarget = dir.appendingPathComponent("joined.mp4")
        var joinError: String?? = .none
        TeachScenes.concatenate([clipA, clipB], to: joinTarget) { joinError = .some($0) }
        pump(20) { joinError != nil }
        let joined = duration(joinTarget), one = duration(clipA)
        check("scenes join: two generated clips become one file as long as both (\(String(format: "%.2f", joined)) s)",
              madeA && madeB && joinError == .some(nil) && one > 0.4 && abs(joined - 2 * one) < 0.15)

        // MARK: The job, with a fake model and a fake renderer
        let savedRun = TeachVisuals.claudeRun, savedRender = TeachVisuals.renderRun, savedFind = TeachVisuals.findManim
        defer { TeachVisuals.claudeRun = savedRun; TeachVisuals.renderRun = savedRender; TeachVisuals.findManim = savedFind }
        TeachVisuals.findManim = { "/fake/manim" }

        final class Log: @unchecked Sendable {
            let lock = NSLock()
            var requests: [TeachVisuals.RenderRequest] = []
            var attempts: [Int: Int] = [:]
            var running = 0, maxRunning = 0
            func begin(_ r: TeachVisuals.RenderRequest) -> Int {
                lock.lock(); defer { lock.unlock() }
                requests.append(r); running += 1; maxRunning = max(maxRunning, running)
                attempts[r.number, default: 0] += 1
                return attempts[r.number]!
            }
            func end() { lock.lock(); running -= 1; lock.unlock() }
        }
        /// `fails(scene, attempt)` says whether that render fails; `delay(scene)` how long it takes.
        func fakeRender(_ log: Log, delay: @escaping (Int) -> Double = { _ in 0.05 }, fails: @escaping (Int, Int) -> Bool = { _, _ in false }) {
            TeachVisuals.renderRun = { r, handle, _ in
                let attempt = log.begin(r)
                defer { log.end() }
                let until = Date().addingTimeInterval(delay(r.number))
                while Date() < until { if handle.isCancelled { return .cancelled }; Thread.sleep(forTimeInterval: 0.01) }
                if fails(r.number, attempt) { return .failed("Traceback\nTypeError: scene \(r.number) broke") }
                let url = r.folder.appendingPathComponent("\(r.number).mp4")
                try? FileManager.default.copyItem(at: r.number % 2 == 1 ? clipA : clipB, to: url)
                return .video(url)
            }
        }
        var prompts: [String] = []
        func fakeModel(_ scenes: Int) {
            prompts = []
            TeachVisuals.claudeRun = { prompt, _, _, done in
                prompts.append(prompt)
                DispatchQueue.main.async { done(fakeReply(prompts.count == 1 ? reply(scenes) : "```python\n# fixed\n\(scene)\n```")) }
            }
        }
        struct Run {
            var result: Result<String, TeachVisuals.Failure>?
            var stages: [TeachVisuals.Stage] = []
            var firstClipAt: Date?
            var doneAt: Date?
            var handle: TeachVisuals.CancelHandle?
        }
        func run(chat: UUID, scenes: Int, cancelAfter: Double? = nil) -> Run {
            var r = Run()
            let plan = VisualPlan(form: .economics, medium: .video, focus: "demand", scenes: scenes)
            r.handle = TeachVisuals.make(.init(kind: .video, chat: chat, library: dir, selection: "s", question: "Q", answer: "A", plan: plan),
                                         stage: { st in
                                             r.stages.append(st)
                                             if case .scenes(let p) = st, !p.clips.isEmpty, r.firstClipAt == nil { r.firstClipAt = Date() }
                                         }) { r.result = $0; r.doneAt = Date() }
            if let cancelAfter { let h = r.handle; DispatchQueue.main.asyncAfter(deadline: .now() + cancelAfter) { h?.cancel() } }
            pump(30) { r.result != nil }
            return r
        }
        func clipLists(_ r: Run) -> [[Int]] {
            var out: [[Int]] = []
            for st in r.stages { if case .scenes(let p) = st, out.last != p.clips.map(\.scene) { out.append(p.clips.map(\.scene)) } }
            return out
        }

        // 1. Three scenes, scene 1 slow: delivered in order, scene 1 early, joined into one file; numbering after a diagram.
        let okChat = UUID()
        let okFolder = TeachVisuals.folder(chat: okChat, library: dir)
        try? fm.createDirectory(at: okFolder, withIntermediateDirectories: true)
        fm.createFile(atPath: okFolder.appendingPathComponent("1.svg").path, contents: Data("<svg/>".utf8))
        let okLog = Log()
        fakeModel(3)
        fakeRender(okLog, delay: { $0 == 1 ? 0.6 : ($0 == 2 ? 0.1 : 1.6) })
        let ok = run(chat: okChat, scenes: 3)
        let lists = clipLists(ok)
        let folders = Set(okLog.requests.map { $0.folder.standardizedFileURL.path })
        let okLeft = ((try? fm.contentsOfDirectory(atPath: okFolder.path)) ?? []).sorted()
        check("scenes job: 3 scenes → one model call, one joined 2.mp4 after 1.svg, scene folders removed (\(okLeft))",
              ok.result == .success("2.mp4") && prompts.count == 1 && prompts[0].contains("LESSON:") && okLeft == ["1.svg", "2.mp4", "2.py"]
              && abs(duration(okFolder.appendingPathComponent("2.mp4")) - 3 * one) < 0.2 && TeachVisuals.nextNumber(in: okFolder) == 3)
        check("scenes job: clips arrive as an ordered prefix (\(lists)), scene 1 shows before the end",
              lists.filter { !$0.isEmpty } == [[1, 2], [1, 2, 3]] && ok.firstClipAt != nil && ok.doneAt != nil
              && ok.doneAt!.timeIntervalSince(ok.firstClipAt!) > 0.6)
        check("scenes job: each scene renders in its own folder (own media and cache), numbered 1–3, in parallel",
              folders.count == 3 && Set(okLog.requests.map(\.number)) == [1, 2, 3] && okLog.maxRunning >= 2
              && okLog.requests.allSatisfy { $0.folder.path.contains("/2-scenes/\($0.number)") })
        check("scenes job: stages say Writing, Rendering, Scene ready, Joining",
              ok.stages.first?.text == "Writing scene 1 of 3…" && ok.stages.contains { $0.text == "Rendering scene 1 of 3…" }
              && ok.stages.contains { $0.text == "2 scenes ready, 1 more…" } && ok.stages.contains { $0.text == "Joining 3 scenes…" })

        // 2. At most 3 renders at a time.
        let capLog = Log()
        fakeModel(4)
        fakeRender(capLog, delay: { _ in 0.3 })
        let capped = run(chat: UUID(), scenes: 4)
        check("scenes job: 4 scenes, never more than 3 renders at once (max \(capLog.maxRunning))",
              capped.result == .success("1.mp4") && capLog.maxRunning == 3 && capLog.requests.count == 4)

        // 3. Scene 2 fails once: one fix call for that scene only, then it renders.
        let fixLog = Log()
        fakeModel(3)
        fakeRender(fixLog, fails: { n, attempt in n == 2 && attempt == 1 })
        let fixed = run(chat: UUID(), scenes: 3)
        check("scenes repair: a failed scene gets one fix call with its error, the single-scene format, and renders",
              fixed.result == .success("1.mp4") && prompts.count == 2 && prompts[1].contains("TypeError: scene 2 broke")
              && prompts[1].contains("scene 2 of 3") && prompts[1].contains(TeachBriefs.fixRequest) && !prompts[1].contains("LESSON:")
              && fixed.stages.contains { $0.text == "Fixing scene 2…" } && fixed.stages.contains { $0.text == "Scene 1 ready, 2 more…" }
              && fixLog.requests.count == 4)

        // 4. Scene 2 always fails: fixed once, then skipped; the video has scenes 1 and 3.
        let skipLog = Log()
        let skipChat = UUID()
        fakeModel(3)
        fakeRender(skipLog, fails: { n, _ in n == 2 })
        let skipped = run(chat: skipChat, scenes: 3)
        check("scenes skip: a scene that fails twice is skipped, the rest are joined",
              skipped.result == .success("1.mp4") && prompts.count == 2
              && abs(duration(TeachVisuals.folder(chat: skipChat, library: dir).appendingPathComponent("1.mp4")) - 2 * one) < 0.2
              && clipLists(skipped).last == [1, 3])

        // 5. Three of four fail: only two fix calls in all; one scene left.
        fakeModel(4)
        fakeRender(Log(), fails: { n, _ in n != 1 })
        let mostly = run(chat: UUID(), scenes: 4)
        check("scenes repair cap: at most 2 fix calls per video (\(prompts.count - 1))", mostly.result == .success("1.mp4") && prompts.count == 3)

        // 6. All fail: the video fails, nothing left but the record.
        let allChat = UUID()
        fakeModel(2)
        fakeRender(Log(), fails: { _, _ in true })
        let all = run(chat: allChat, scenes: 2)
        let allLeft = (try? fm.contentsOfDirectory(atPath: TeachVisuals.folder(chat: allChat, library: dir).path)) ?? []
        if case .failure(.render(let m)) = all.result {
            check("scenes all failed: the video fails with the last error (\(allLeft))", m.contains("None of the 2 scenes") && m.contains("TypeError")
                  && prompts.count == 3 && allLeft == ["1.py"])
        } else { check("scenes all failed: the video fails with the last error", false) }

        // 7. Cancel while rendering: every render stops, partial files go.
        let cancelChat = UUID()
        let cancelLog = Log()
        fakeModel(3)
        fakeRender(cancelLog, delay: { _ in 20 })
        let started = Date()
        let cancelled = run(chat: cancelChat, scenes: 3, cancelAfter: 0.4)
        let cancelLeft = (try? fm.contentsOfDirectory(atPath: TeachVisuals.folder(chat: cancelChat, library: dir).path)) ?? []
        check("scenes cancel: every render stops, no files left (\(cancelLeft))",
              cancelled.result == .failure(.cancelled) && Date().timeIntervalSince(started) < 5 && cancelLog.running == 0
              && cancelLog.requests.count == 3 && cancelLeft.isEmpty)

        // 8. Cancel stops every real process of a job.
        let h = TeachVisuals.CancelHandle()
        let sleepers = (0..<3).map { _ -> Process in
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["30"]; return p
        }
        for p in sleepers { _ = h.attach(p); try? p.run() }
        let attached = h.running
        h.cancel()
        for p in sleepers { p.waitUntilExit(); h.detach(p) }
        let late = Process(); late.executableURL = URL(fileURLWithPath: "/bin/sleep")
        check("scenes cancel: one Cancel terminates all 3 running processes, later ones are refused",
              attached == 3 && sleepers.allSatisfy { !$0.isRunning && $0.terminationReason == .uncaughtSignal } && h.running == 0 && !h.attach(late))

        // 9. One scene planned: the single-scene path as before.
        fakeModel(1)
        fakeRender(Log())
        let single = run(chat: UUID(), scenes: 1)
        check("scenes: a one-scene plan keeps the single-scene path", single.result == .success("1.mp4") && single.stages.first == .writingScene
              && !prompts[0].contains("LESSON:"))

        // MARK: Player order
        var ps = TeachScenes.PlaylistState()
        let a1 = ps.update(count: 0, expected: 3), a2 = ps.update(count: 1, expected: 3), a3 = ps.itemEnded()
        let a4 = ps.update(count: 2, expected: 3), a5 = ps.update(count: 3, expected: 3), a6 = ps.itemEnded(), a7 = ps.itemEnded()
        var ps2 = TeachScenes.PlaylistState()
        _ = ps2.update(count: 1, expected: 2)
        let b1 = ps2.itemEnded(), b2 = ps2.update(count: 1, expected: 1)
        check("scenes player: plays scene 1 at once, holds when the next isn't ready, goes on when it is, stops after the last",
              a1 == .none && a2 == .play(0) && a3 == .hold && ps.finished && a4 == .play(1) && a5 == .none && a6 == .play(2) && a7 == .stop
              && b1 == .hold && b2 == .stop)
        let handoffURL = dir.appendingPathComponent("7.mp4")
        TeachScenes.Handoff.record(handoffURL, seconds: 12.5, playing: true)
        let taken = TeachScenes.Handoff.take(handoffURL)
        check("scenes player: the joined video goes on from where the scenes were, once",
              taken?.seconds == 12.5 && taken?.playing == true && TeachScenes.Handoff.take(handoffURL) == nil)
        check("scenes player: hand-over position counts each earlier scene once, holds at the end of the current one",
              TeachScenes.handoffSeconds(durations: [8, 9], current: 1, time: 3) == 11
              && TeachScenes.handoffSeconds(durations: [8], current: 0, time: 8.2) == 8      // held on the last frame
              && TeachScenes.handoffSeconds(durations: [8], current: 0, time: 2) == 2        // scene 1 replayed while waiting
              && TeachScenes.handoffSeconds(durations: [], current: 0, time: 4) == 4)

        // MARK: Stream reader (stream-json lines, any chunks)
        let lines = [
            ####"{"type":"system","subtype":"init","model":"claude-sonnet"}"####,
            ####"{"type":"stream_event","event":{"type":"message_start","message":{}}}"####,
            // Real shapes from a recorded Sonnet stream at medium effort: thinking comes first and adds no text.
            ####"{"type":"system","subtype":"status","status":"requesting","session_id":"x"}"####,
            ####"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}}"####,
            ####"{"type":"system","subtype":"thinking_tokens","estimated_tokens":50,"estimated_tokens_delta":50}"####,
            ####"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"","estimated_tokens":50}}}"####,
            ####"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"### SCENE 1: Ré"}}}"####,
            "this is not json",
            ####"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"sumé\n```python\nx = 1\n```\n"}}}"####,
            ####"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{}"}}}"####,
            ####"{"type":"assistant","message":{"content":[{"type":"text","text":"ignored here"}]}}"####,
            ####"{"type":"result","subtype":"success","is_error":false,"result":"### SCENE 1: Résumé\n```python\nx = 1\n```\n","usage":{"input_tokens":12,"cache_read_input_tokens":3000,"output_tokens":40},"total_cost_usd":0.0123,"duration_api_ms":4200}"####,
        ]
        let bytes = Data(lines.joined(separator: "\n").utf8)   // no newline after the last line
        var sr = ClaudeOneShot.StreamReader()
        var grewCount = 0
        // Chunks of 7 bytes: lines and the two-byte "é" are split across reads.
        var at = 0
        while at < bytes.count { if sr.feed(bytes.subdata(in: at..<min(at + 7, bytes.count))) { grewCount += 1 }; at += 7 }
        let beforeFinish = sr.resultLine == nil
        _ = sr.finish()
        let streamed = sr.reply()
        if case .success(let r) = streamed {
            check("stream reader: deltas joined across split reads (UTF-8 intact), garbage and other events ignored, result line → Reply",
                  sr.text == "### SCENE 1: Résumé\n```python\nx = 1\n```\n" && grewCount == 2 && sr.deltas == 2 && beforeFinish
                  && r.text == sr.text && r.usage.outputTokens == 40 && r.usage.cacheReadTokens == 3000 && abs(r.usage.costUSD - 0.0123) < 1e-9)
        } else { check("stream reader: result line → Reply", false) }
        var cut = ClaudeOneShot.StreamReader()
        _ = cut.feed(Data((lines.first { $0.contains("1: Ré\"") }! + "\n").utf8))
        var errLine = ClaudeOneShot.StreamReader()
        _ = errLine.feed(Data(#"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"boom"}"#.utf8 + [0x0A]))
        if case .failure = cut.reply(), case .failure(.failed(let m)) = errLine.reply() {
            check("stream reader: no result line or an error result = failure (\(m))", m == "boom" && cut.text == "### SCENE 1: Ré")
        } else { check("stream reader: no result line or an error result = failure", false) }
        let sArgs = ClaudeOneShot.streamingArguments(system: "S", model: .sonnet, effort: "medium")
        let jArgs = ClaudeOneShot.launchArguments(system: "S", model: .sonnet, effort: "medium")
        check("stream args: stream-json, verbose, partial messages, still no tools/settings; the one-shot keeps json",
              sArgs.contains("stream-json") && sArgs.contains("--verbose") && sArgs.contains("--include-partial-messages")
              && sArgs.contains("--strict-mcp-config") && sArgs.contains("--no-session-persistence") && sArgs.first == "-p"
              && jArgs[jArgs.firstIndex(of: "--output-format")! + 1] == "json" && !jArgs.contains("--verbose"))

        // MARK: Incremental scene parser
        var prefixOK = true, halfBlock = false, everSeen = 0
        for full in [reply(3), reply(4, prose: true), missing] {
            let final = TeachScenes.parse(full)
            var last = 0
            for k in stride(from: 0, through: full.count, by: 3) {
                let part = TeachScenes.completeScenes(String(full.prefix(k)))
                if Array(final.prefix(part.count)) != part { prefixOK = false }
                if part.count < last { prefixOK = false }   // never takes a scene back
                last = part.count
                everSeen = max(everSeen, part.count)
            }
            if TeachScenes.completeScenes(full) != final { prefixOK = false }
        }
        // A block cut before its closing fence is never returned.
        let open3 = reply(3).components(separatedBy: "### SCENE 3").first! + "### SCENE 3: Caption 3\n```python\nfrom manim import *\n"
        halfBlock = TeachScenes.completeScenes(open3).count != 2 || TeachScenes.completeScenes(open3 + "``").count != 2
        check("scenes incremental: every prefix gives a prefix of the final parse, never a half block, the same at the end",
              prefixOK && !halfBlock && everSeen == 4)

        // MARK: Repeated pictures
        let ring = """
        from manim import *
        from merlin_kit import *
        class TeachScene(Scene):
            def construct(self):
                kit_setup(self)
                self.add(title("The cell cycle"))
                c = cycle(["G1", "S", "G2", "Mitosis"], colors=[K_BLUE, K_GREEN, K_ORANGE, K_RED])
                for a in reveal_cycle(c):
                    self.play(a)
                self.play(highlight_step(c, 1))
                label_arrow(c, "DNA copied", side="right")
                cap = caption("S: the DNA is copied")
                self.wait(1)
        """
        let ringAgain = ring.replacingOccurrences(of: "highlight_step(c, 1)", with: "highlight_step(c, 3)")
            .replacingOccurrences(of: "self.add(title(\"The cell cycle\"))", with: "self.add(title('The cycle again'))")
        let forcesScene = """
        from manim import *
        from merlin_kit import *
        class TeachScene(Scene):
            def construct(self):
                kit_setup(self)
                fd = force_diagram("Block", [("Push", 0, 30, K_BLUE), ("Friction", 180, 10, K_RED)])
                self.play(FadeIn(fd))
                self.play(resultant(fd, unit="N"))
                self.wait(1)
        """
        let graphScene = """
        from manim import *
        from merlin_kit import *
        class TeachScene(Scene):
            def construct(self):
                kit_setup(self)
                ax = axes((0, 3, 1), (0, 12, 2), "Time (s)", "Velocity (m/s)")
                v = ax.plot(lambda t: 5 * t, K_GREEN, "v = 5t")
                self.play(Create(ax), Create(v.line))
                self.play(FadeIn(ax.point(2, 10, "10 m/s at 2 s")))
                self.wait(1)
        """
        // A likelier real repeat: the highlight moves AND the arrow's label changes with it.
        let ringMoved = ringAgain.replacingOccurrences(of: "\"DNA copied\"", with: "\"Chromosomes pulled apart\"")
        let simMoved = TeachScenes.similarity(ring, ringMoved)
        // Known limit (reported): this scores about 0.64, under the 0.8 threshold, so it is KEPT; a real lesson's distinct
        // scenes scored 0.37–0.53, so a lower threshold would have little margin. The brief is the main guard.
        check("scenes repeat: highlight moved and its arrow relabelled scores \(String(format: "%.2f", simMoved)) (known: under the threshold, kept)",
              simMoved > 0.5 && simMoved < TeachScenes.repeatThreshold)
        let simRing = TeachScenes.similarity(ring, ringAgain), simForces = TeachScenes.similarity(forcesScene, graphScene)
        let s3 = [TeachScenes.Script(caption: "ring", code: ring), .init(caption: "again", code: ringAgain), .init(caption: "v-t", code: graphScene)]
        let s2 = [TeachScenes.Script(caption: "ring", code: ring), .init(caption: "again", code: ringAgain)]
        check("scenes repeat: the same ring with only the highlight moved is rejected (\(String(format: "%.2f", simRing))), forces vs graph kept (\(String(format: "%.2f", simForces)))",
              simRing >= TeachScenes.repeatThreshold && simForces < 0.2
              && TeachScenes.dropRepeats(s3).map(\.caption) == ["ring", "v-t"]
              && TeachScenes.dropRepeats(s2).map(\.caption) == ["ring", "again"]       // a plan of 2 keeps both
              && TeachScenes.dropRepeats([.init(caption: "f", code: forcesScene), .init(caption: "g", code: graphScene)]).count == 2)
        let plainCycle = "The water cycle goes round and round. Water evaporates from the sea and rises as vapour, then it cools into clouds. "
            + "Then rain falls back to the ground and flows to the sea, and after that the cycle starts again in the same way."
        check("scenes count: a cycle gets 2 only when a step is worth a zoom (cell: \(count(.cycle, cell)), plain ring: \(count(.cycle, plainCycle)))",
              count(.cycle, cell) == 2 && count(.cycle, plainCycle) == 1)

        // MARK: Streamed lesson: scene 1 renders while the model still writes
        final class Times: @unchecked Sendable {
            let lock = NSLock()
            var renderStart: [Int: Date] = [:]
            func mark(_ n: Int) { lock.lock(); if renderStart[n] == nil { renderStart[n] = Date() }; lock.unlock() }
            func at(_ n: Int) -> Date? { lock.lock(); defer { lock.unlock() }; return renderStart[n] }
        }
        func timedRender(_ times: Times, delay: Double = 0.05) {
            TeachVisuals.renderRun = { r, handle, _ in
                times.mark(r.number)
                let until = Date().addingTimeInterval(delay)
                while Date() < until { if handle.isCancelled { return .cancelled }; Thread.sleep(forTimeInterval: 0.01) }
                let url = r.folder.appendingPathComponent("\(r.number).mp4")
                try? FileManager.default.copyItem(at: clipA, to: url)
                return .video(url)
            }
        }
        /// A fake stream: the reply in `cuts` pieces 0.3 s apart (the last onText may stop short of the end: `shownUpTo`),
        /// then done with the whole reply. `streamEnd` is when done was called.
        var streamEnd: Date?
        func fakeStream(_ full: String, pieces: Int, shownUpTo: Int? = nil, fail: Bool = false) {
            streamEnd = nil
            TeachVisuals.claudeStream = { prompt, _, _, _, onText, done in
                prompts.append(prompt)
                let shown = shownUpTo ?? full.count
                for k in 1...pieces {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Double(k)) { onText(String(full.prefix(shown * k / pieces))) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Double(pieces + 1)) {
                    streamEnd = Date()
                    done(fail ? .failure(.failed("network dropped")) : fakeReply(full))
                }
            }
        }
        prompts = []
        TeachVisuals.claudeRun = { p, _, _, done in prompts.append(p); done(fakeReply("```python\n\(scene)\n```")) }
        let early = Times()
        timedRender(early)
        fakeStream(reply(3), pieces: 6)
        let streamedRun = run(chat: UUID(), scenes: 3)
        check("scenes stream: scene 1 renders before the stream ends, all 3 join, stage says Writing scene k of 3",
              streamedRun.result == .success("1.mp4") && early.at(1) != nil && streamEnd != nil && early.at(1)! < streamEnd!
              && early.at(2)! < streamEnd! && prompts.count == 1
              && streamedRun.stages.contains { $0.text == "Writing scene 1 of 3…" } && streamedRun.firstClipAt! < streamEnd!)

        // Reconcile: the stream's last onText stops before scene 3's fence; the final reply has it, so it starts at the end.
        let lateTimes = Times()
        timedRender(lateTimes)
        let full3 = reply(3)
        let upToScene3 = (full3.range(of: "### SCENE 3")!.lowerBound).utf16Offset(in: full3) + 10
        fakeStream(full3, pieces: 3, shownUpTo: upToScene3)
        let reconciled = run(chat: UUID(), scenes: 3)
        check("scenes stream: a scene complete only in the final reply starts at the end (reconcile)",
              reconciled.result == .success("1.mp4") && lateTimes.at(3) != nil && lateTimes.at(3)! >= streamEnd! && lateTimes.at(1)! < streamEnd!)

        // Fewer scenes than planned: the plan shrinks, nothing hangs.
        fakeStream(reply(2), pieces: 2)
        timedRender(Times())
        let fewer = run(chat: UUID(), scenes: 3)
        check("scenes stream: 2 written of 3 planned → a 2-scene video, no hang",
              fewer.result == .success("1.mp4") && clipLists(fewer).last == [1, 2])

        // The stream fails after scene 1: scene 1 is kept.
        let partial = reply(3).components(separatedBy: "### SCENE 2").first!
        fakeStream(partial, pieces: 2, fail: true)
        timedRender(Times())
        let broken = run(chat: UUID(), scenes: 3)
        check("scenes stream: the model fails after scene 1 → scene 1 alone is the video",
              broken.result == .success("1.mp4") && clipLists(broken).last == [1])

        // A stream that repeats scene 1's picture as scene 2 (of 3): scene 2 is dropped, never rendered.
        let repeatReply = "### SCENE 1: Ring\n```python\n\(ring)\n```\n### SCENE 2: Again\n```python\n\(ringAgain)\n```\n### SCENE 3: Graph\n```python\n\(graphScene)\n```"
        let dropTimes = Times()
        timedRender(dropTimes)
        fakeStream(repeatReply, pieces: 3)
        let dropped = run(chat: UUID(), scenes: 3)
        check("scenes stream: a repeated picture is dropped before it renders",
              dropped.result == .success("1.mp4") && dropTimes.at(2) == nil && dropTimes.at(3) != nil && clipLists(dropped).last == [1, 3])

        // Cancel while the model streams: the model process and every render stop, no files left.
        let modelProc = Process(); modelProc.executableURL = URL(fileURLWithPath: "/bin/sleep"); modelProc.arguments = ["30"]
        TeachVisuals.claudeStream = { _, _, _, handle, onText, done in
            guard handle.attach(modelProc), (try? modelProc.run()) != nil else { return done(.failure(.failed("cancelled"))) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { onText(reply(1)) }
            DispatchQueue.global().async {
                modelProc.waitUntilExit()
                handle.detach(modelProc)
                DispatchQueue.main.async { done(.failure(.failed("terminated"))) }
            }
        }
        let cancelStreamLog = Log()
        fakeRender(cancelStreamLog, delay: { _ in 20 })
        let csChat = UUID()
        let t0 = Date()
        let cancelledStream = run(chat: csChat, scenes: 3, cancelAfter: 0.5)
        let csLeft = (try? fm.contentsOfDirectory(atPath: TeachVisuals.folder(chat: csChat, library: dir).path)) ?? []
        check("scenes stream cancel: stops the model process and the scene 1 render, no files left (\(csLeft))",
              cancelledStream.result == .failure(.cancelled) && !modelProc.isRunning && cancelStreamLog.requests.count == 1
              && cancelStreamLog.running == 0 && csLeft.isEmpty && Date().timeIntervalSince(t0) < 5)
    }

    /// A tiny H.264 clip of solid gray frames at 15 fps (for the join test; no Manim).
    static func writeClip(_ url: URL, frames: Int, gray: UInt8, width: Int = 160, height: Int = 96) -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        for f in 0..<frames {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return false }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, Int32(gray), CVPixelBufferGetDataSize(buffer)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 15))
        }
        input.markAsFinished()
        var finished = false
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: 15))
        writer.finishWriting { finished = true }
        pump(10) { finished }
        return writer.status == .completed
    }
}
