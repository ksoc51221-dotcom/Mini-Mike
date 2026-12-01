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
        func reply(_ n: Int, prose: Bool = false) -> String {
            (1...n).map { i in
                (prose ? "Here is scene \(i), it shows a thing.\n\n" : "") + "### SCENE \(i): Caption \(i)\n```python\n# s\(i)\n\(scene)\n```"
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
        check("scenes brief: the format, 7–12 s, 25–45 lines, scenes stand alone, continuity, overrides one block",
              lesson3.contains("### SCENE 3: <caption>") && !lesson3.contains("SCENE 4") && lesson3.contains("7–12 seconds")
              && lesson3.contains("25–45 lines") && lesson3.contains("share no objects") && lesson3.contains("where scene N−1 ended")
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
              t1 == "Writing 3 scenes…" && t2 == "Rendering scene 1 of 3…" && t3 == "Fixing scene 2…" && t4 == "Scene 1 ready, 2 more…")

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
              ok.stages.first?.text == "Writing 3 scenes…" && ok.stages.contains { $0.text == "Rendering scene 1 of 3…" }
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
