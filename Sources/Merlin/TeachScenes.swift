import AVFoundation
import Foundation

/// A video made of 2 to 4 short scenes (set-up, change, result, recap). One model call writes every scene; each is
/// checked (`checkScene`) and rendered in the same sandbox as a single scene, up to 3 at once, each in its own folder
/// (`<chat>/<n>-scenes/<i>/`, so Manim's media and cache folders never collide). Scenes are shown in order as soon as
/// they are ready (`Progress.clips`); at the end they are joined into one `<n>.mp4`, so a saved chat keeps one file.
/// A failed scene gets one fix call (at most 2 per video); if it fails again it is skipped. Only all failed = failure.
enum TeachScenes {
    static let maxScenes = 4
    static let maxFixes = 2
    static let concurrency = 3
    /// The lesson call's effort. Measured 2026-12-01: at medium, Sonnet thinks ~10 s (about 1,000 tokens) before the first
    /// word, which alone pushed the first picture past 20 s; the live test overrides it with VISUAL_STREAM_EFFORT.
    nonisolated(unsafe) static var lessonEffort = "low"

    // MARK: - The reply

    struct Script: Equatable {
        var caption: String
        var code: String
    }

    /// `### SCENE n: <caption>` then one ```python block, for each scene. A header without a code block is dropped;
    /// prose around the blocks is ignored; only the first 4 scenes are kept. No headers but one python block = one scene.
    static func parse(_ reply: String) -> [Script] {
        let header = try? NSRegularExpression(pattern: #"(?m)^[ \t]*#{2,4}[ \t]*SCENE[ \t]*(\d+)[ \t]*[:.\-–—]?[ \t]*(.*)$"#,
                                              options: [.caseInsensitive])
        let ns = reply as NSString
        let matches = header?.matches(in: reply, range: NSRange(location: 0, length: ns.length)) ?? []
        guard !matches.isEmpty else {
            return TeachVisuals.extractPython(reply).map { [Script(caption: "", code: $0)] } ?? []
        }
        var scripts: [Script] = []
        for (k, m) in matches.enumerated() {
            let start = m.range.location + m.range.length
            let end = k + 1 < matches.count ? matches[k + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: start, length: end - start))
            guard let code = TeachVisuals.extractPython(body) else { continue }
            var caption = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            caption = caption.trimmingCharacters(in: CharacterSet(charactersIn: "*_<>\"“” "))
            scripts.append(Script(caption: caption, code: code))
            if scripts.count == maxScenes { break }
        }
        return scripts
    }

    /// The saved record `<n>.py`: every scene, each under a comment with its caption.
    static func record(_ scripts: [Script]) -> String {
        scripts.enumerated().map { "# SCENE \($0.offset + 1): \($0.element.caption)\n\($0.element.code)" }.joined(separator: "\n\n")
    }

    /// The scenes whose code block is complete in a reply that is still arriving (closing fence seen): the same headers,
    /// order, captions and code as `parse` gives for the whole reply, so the result is always a prefix of the final parse.
    /// A header whose body has no code is dropped (as `parse` does) only once the next header shows it ended. The
    /// no-header fallback (one bare block) is left to the final parse.
    static func completeScenes(_ partial: String) -> [Script] {
        let header = try? NSRegularExpression(pattern: #"(?m)^[ \t]*#{2,4}[ \t]*SCENE[ \t]*(\d+)[ \t]*[:.\-–—]?[ \t]*(.*)$"#,
                                              options: [.caseInsensitive])
        let ns = partial as NSString
        let matches = header?.matches(in: partial, range: NSRange(location: 0, length: ns.length)) ?? []
        var scripts: [Script] = []
        for (k, m) in matches.enumerated() {
            let last = k + 1 == matches.count
            let start = m.range.location + m.range.length
            let end = last ? ns.length : matches[k + 1].range.location
            let body = ns.substring(with: NSRange(location: start, length: end - start))
            guard let code = TeachVisuals.extractPython(body) else {
                if last { break } else { continue }
            }
            var caption = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            caption = caption.trimmingCharacters(in: CharacterSet(charactersIn: "*_<>\"“” "))
            scripts.append(Script(caption: caption, code: code))
            if scripts.count == maxScenes { break }
        }
        return scripts
    }

    // MARK: - Scenes that repeat a picture

    /// Calls that only point at what is already there: a scene that differs from another only by these repeats its picture.
    private static let pointerCalls: Set<String> = ["highlight", "highlight_step", "Indicate", "Circumscribe", "Flash", "Wiggle",
                                                    "ApplyWave", "FocusOn", "ShowPassingFlash"]
    /// Calls that carry no content of their own (their inner calls are counted on their own).
    private static let wrapperCalls: Set<String> = ["play", "add", "remove", "wait", "Create", "FadeIn", "FadeOut", "Write",
                                                    "Transform", "ReplacementTransform", "AnimationGroup", "LaggedStart", "Succession",
                                                    "VGroup", "Group", "range", "len", "list", "zip", "enumerate"]

    /// What a scene shows, as tokens: each call with its arguments (whitespace and quote style removed) and each string it
    /// shows. Title, caption, kit_setup, import, class and def lines are ignored, and so are calls that only highlight.
    static func sceneTokens(_ code: String) -> Set<String> {
        var tokens = Set<String>()
        let skipLine = try? NSRegularExpression(pattern: #"\b(title|caption|kit_setup)\s*\(|^\s*(from|import|class|def)\b"#)
        let call = try? NSRegularExpression(pattern: #"([A-Za-z_][A-Za-z0-9_]*)\s*\("#)
        let string = try? NSRegularExpression(pattern: #""([^"\n]*)"|'([^'\n]*)'"#)
        func norm(_ s: String) -> String {
            s.replacingOccurrences(of: "\"", with: "'").components(separatedBy: .whitespacesAndNewlines).joined()
        }
        for line in code.components(separatedBy: .newlines) {
            let ns = line as NSString
            let all = NSRange(location: 0, length: ns.length)
            if skipLine?.firstMatch(in: line, range: all) != nil { continue }
            for m in call?.matches(in: line, range: all) ?? [] {
                let name = ns.substring(with: m.range(at: 1))
                if wrapperCalls.contains(name) || pointerCalls.contains(name) { continue }
                // The arguments up to the matching parenthesis (or the end of the line).
                var depth = 1, i = m.range.location + m.range.length
                let open = i
                while i < ns.length, depth > 0 {
                    let c = ns.character(at: i)
                    if c == 40 { depth += 1 } else if c == 41 { depth -= 1 }
                    i += 1
                }
                let args = ns.substring(with: NSRange(location: open, length: max(0, i - open - (depth == 0 ? 1 : 0))))
                // A pointer call nested in the arguments (highlight(x) inside a play) does not count either.
                if pointerCalls.contains(where: { args.contains($0 + "(") }) { continue }
                tokens.insert(name + "(" + norm(args) + ")")
            }
            for m in string?.matches(in: line, range: all) ?? [] {
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                let text = norm(ns.substring(with: r))
                if !text.isEmpty { tokens.insert("s:" + text) }
            }
        }
        return tokens
    }

    /// Jaccard similarity of two scenes' tokens (1 = the same picture).
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = sceneTokens(a), y = sceneTokens(b)
        let union = x.union(y).count
        return union == 0 ? 1 : Double(x.intersection(y).count) / Double(union)
    }

    /// Scenes this alike repeat a picture (only a highlight moved, the same labels).
    static let repeatThreshold = 0.8

    /// Decides one new scene against the scenes kept before it (in stream order): the index of the kept scene it repeats,
    /// or nil to keep it. It is dropped only when at least 2 scenes would still be left (`keptBefore` plus the planned
    /// scenes after it); otherwise it is kept (and the caller logs it).
    static func repeats(_ code: String, kept: [String], plannedAfter: Int) -> (index: Int, similarity: Double, drop: Bool)? {
        for (j, earlier) in kept.enumerated() {
            let sim = similarity(code, earlier)
            if sim >= repeatThreshold { return (j, sim, kept.count + plannedAfter >= 2) }
        }
        return nil
    }

    /// The same rule over a finished list (the tests): the scenes kept, in order.
    static func dropRepeats(_ scripts: [Script]) -> [Script] {
        var kept: [Script] = []
        for (i, s) in scripts.enumerated() {
            if let r = repeats(s.code, kept: kept.map(\.code), plannedAfter: scripts.count - i - 1), r.drop { continue }
            kept.append(s)
        }
        return kept
    }

    // MARK: - Progress (what the UI shows)

    enum SceneState: Equatable { case waiting, rendering, fixing, ready, skipped }

    struct Clip: Equatable {
        var scene: Int        // 1-based
        var url: URL
        var caption: String
    }

    struct Progress: Equatable {
        var total: Int
        /// The model is still writing (the stream is open).
        var writing = false
        /// Scenes the model has finished writing so far.
        var written = 0
        var joining = false
        var states: [SceneState] = []
        /// The ready scenes that can play now, in order: scene k is here only once every earlier scene is ready or skipped.
        var clips: [Clip] = []
        /// The final file ("3.mp4") in the chat folder, once the number is reserved.
        var finalURL: URL?

        /// Scenes still to come (not ready, not skipped).
        var pending: Int { states.filter { $0 != .ready && $0 != .skipped }.count }
        /// Scenes that will be in the video if every pending one renders.
        var expected: Int { states.isEmpty ? total : states.filter { $0 != .skipped }.count }

        var text: String {
            if joining { return "Joining \(clips.count) scenes…" }
            if let i = states.firstIndex(of: .fixing) { return "Fixing scene \(i + 1)…" }
            let of = max(total, states.count)
            // "Ready" counts the scenes that can play now (the ordered prefix), not one that waits for an earlier scene.
            if clips.isEmpty {
                if let i = states.firstIndex(of: .rendering) { return "Rendering scene \(i + 1) of \(of)…" }
                if writing { return "Writing scene \(min(written + 1, of)) of \(of)…" }
                let next = (states.firstIndex(where: { $0 != .skipped }) ?? 0) + 1
                return "Rendering scene \(next) of \(of)…"
            }
            let more = max(expected - clips.count, 0)
            let ready = clips.count == 1 ? "Scene \(clips[0].scene) ready" : "\(clips.count) scenes ready"
            return more == 0 ? ready + "…" : ready + ", \(more) more…"
        }
    }

    /// Optional trace for the live test (render start and end, repairs, join). Called on any queue.
    nonisolated(unsafe) static var trace: ((String) -> Void)?

    // MARK: - The job

    /// Writes the scenes in one STREAMED call and hands each one to a `Lesson` as soon as its code block closes, so scene 1
    /// renders while Claude still writes the rest. Called on the main queue from `TeachVisuals.make`.
    static func makeLesson(input: TeachVisuals.Input, plan: VisualPlan, prompt: String, system: String, manim: String,
                           folder: URL, handle: TeachVisuals.CancelHandle, stage: @escaping (TeachVisuals.Stage) -> Void,
                           finish: @escaping (Result<String, TeachVisuals.Failure>) -> Void) {
        let count = min(max(plan.scenes, 2), maxScenes)
        // The number is taken now (main queue) and held by `<n>.py`, so a second job cannot take it while this one streams.
        let n: Int
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            n = TeachVisuals.nextNumber(in: folder)
            try Data("# writing\n".utf8).write(to: folder.appendingPathComponent("\(n).py"), options: .atomic)
        } catch {
            return finish(.failure(.badReply("Couldn't save the scenes: \(error.localizedDescription)")))
        }
        let lesson = Lesson(number: n, folder: folder, manim: manim, system: system, fixPrompt: prompt, planned: count,
                            handle: handle, stage: stage, finish: finish)
        lesson.begin()
        trace?("model call start")
        var firstText = true
        TeachVisuals.claudeStream(prompt + "\n\n" + TeachBriefs.lessonSection(scenes: count), system, .video, handle, { text in
            if firstText, !text.isEmpty { firstText = false; trace?("first text") }
            lesson.receive(text)
        }, { result in
            lesson.streamEnded(result)
        })
    }

    /// One video's scenes, from the first block in the stream to the joined file. All state lives on the main queue; only
    /// the blocking renders (and the join) run elsewhere. It keeps itself alive until it finishes.
    final class Lesson {
        let number: Int
        let folder: URL
        let dir: URL
        let manim: String
        let system: String
        let fixPrompt: String
        let planned: Int
        private(set) var scripts: [Script] = []
        let handle: TeachVisuals.CancelHandle
        let stage: (TeachVisuals.Stage) -> Void
        let finish: (Result<String, TeachVisuals.Failure>) -> Void
        private(set) var progress: Progress
        private var fixed: [Bool] = []
        private var fixesUsed = 0
        private var busy = 0           // renders and fix calls still out
        private var streaming = true
        private var lastError = ""
        private var done = false
        private var keepAlive: Lesson?

        /// One shared limit for every lesson: at most 3 Manim processes at a time.
        static let slots = DispatchSemaphore(value: TeachScenes.concurrency)

        init(number: Int, folder: URL, manim: String, system: String, fixPrompt: String, planned: Int,
             handle: TeachVisuals.CancelHandle, stage: @escaping (TeachVisuals.Stage) -> Void,
             finish: @escaping (Result<String, TeachVisuals.Failure>) -> Void) {
            self.number = number
            self.folder = folder
            self.dir = folder.appendingPathComponent("\(number)-scenes", isDirectory: true)
            self.manim = manim
            self.system = system
            self.fixPrompt = fixPrompt
            self.planned = planned
            self.handle = handle
            self.stage = stage
            self.finish = finish
            // Every planned scene waits from the start, so the player knows more are coming while scene 1 plays.
            progress = Progress(total: planned, writing: true, states: Array(repeating: .waiting, count: planned),
                                finalURL: folder.appendingPathComponent("\(number).mp4"))
        }

        func begin() {
            keepAlive = self
            publish()
        }

        /// The reply so far: every scene whose block just closed is checked and starts rendering now.
        func receive(_ text: String) {
            guard streaming, !done else { return }
            let ready = TeachScenes.completeScenes(text)
            guard ready.count > scripts.count else { return }
            for script in ready[scripts.count...] { accept(script) }
        }

        /// The stream ended: reconcile with the final parse (scenes not yet started start now), drop the planned scenes
        /// the model never wrote, save the record, and settle.
        func streamEnded(_ result: Result<ClaudeOneShot.Reply, ClaudeOneShot.Failure>) {
            guard streaming else { return }
            streaming = false
            progress.writing = false
            if !handle.isCancelled {
                switch result {
                case .success(let reply):
                    let all = TeachScenes.parse(reply.text)
                    trace?("stream end: \(all.count) scene(s) in the reply")
                    if all.count > scripts.count { for script in all[scripts.count...] { accept(script) } }
                case .failure(let f):
                    lastError = f.errorDescription ?? "Claude failed."
                    trace?("stream failed after \(scripts.count) scene(s): \(lastError)")
                }
            }
            // Planned scenes that were never written leave the plan (they are not "skipped": nothing was made).
            if progress.states.count > scripts.count { progress.states.removeLast(progress.states.count - scripts.count) }
            progress.total = scripts.count
            progress.written = scripts.count
            if !scripts.isEmpty, !handle.isCancelled {
                try? Data(record(scripts).utf8).write(to: folder.appendingPathComponent("\(number).py"), options: .atomic)
                trace?("model wrote \(scripts.count) scene(s) as \(number).py")
            }
            if scripts.isEmpty, !handle.isCancelled {
                done = true
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(number).py"))
                try? FileManager.default.removeItem(at: dir)
                let failure: TeachVisuals.Failure
                if case .failure(let f) = result { failure = .model(f.errorDescription ?? "Claude failed.") }
                else { failure = .badReply("The scenes came back without code. Try again.") }
                finish(.failure(failure))
                keepAlive = nil
                return
            }
            refreshClips()
            publish()
            settle()
        }

        /// A new scene from the stream: a repeat of an earlier picture is dropped (when 2 scenes still remain), else rendered.
        private func accept(_ script: Script) {
            guard scripts.count < TeachScenes.maxScenes else { return }
            let i = scripts.count
            scripts.append(script)
            fixed.append(false)
            if i >= progress.states.count { progress.states.append(.waiting) }
            progress.total = max(progress.total, progress.states.count)
            progress.written = scripts.count
            trace?("scene \(i + 1) block complete")
            let keptBefore = scripts.indices.filter { $0 < i && progress.states[$0] != .skipped }
            if let r = TeachScenes.repeats(script.code, kept: keptBefore.map { scripts[$0].code },
                                           plannedAfter: max(planned - i - 1, 0)) {
                let other = keptBefore[r.index] + 1
                let how = String(format: "%.2f", r.similarity)
                if r.drop {
                    trace?("scene \(i + 1) dropped: repeats scene \(other) (similarity \(how))")
                    progress.states[i] = .skipped
                    refreshClips()
                    publish()
                    return
                }
                trace?("scene \(i + 1) repeats scene \(other) (similarity \(how)) but is kept: too few scenes left")
            }
            attempt(i)
        }

        /// The folder of scene i (0-based): its own job folder, so media/ and .cache/ are its own.
        func sceneFolder(_ i: Int) -> URL { dir.appendingPathComponent("\(i + 1)", isDirectory: true) }

        private func publish() { if !handle.isCancelled { stage(.scenes(progress)) } }

        private func attempt(_ i: Int) {
            if handle.isCancelled { return skip(i, "cancelled") }
            let code = scripts[i].code
            if let problem = TeachVisuals.checkScene(code) { return repair(i, problem) }
            let sub = sceneFolder(i)
            do {
                try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                try Data(code.utf8).write(to: sub.appendingPathComponent("\(i + 1).py"), options: .atomic)
            } catch { return skip(i, error.localizedDescription) }
            progress.states[i] = .rendering
            publish()
            busy += 1
            let request = TeachVisuals.RenderRequest(manim: manim, folder: sub, number: i + 1)
            let handle = handle
            DispatchQueue.global(qos: .userInitiated).async {
                Lesson.slots.wait()
                trace?("scene \(i + 1) render start")
                let outcome = handle.isCancelled ? .cancelled : TeachVisuals.renderWithKit(request, handle: handle)
                Lesson.slots.signal()
                trace?("scene \(i + 1) render end: \(Self.describe(outcome))")
                DispatchQueue.main.async { self.rendered(i, outcome) }
            }
        }

        static func describe(_ o: TeachVisuals.RenderOutcome) -> String {
            switch o {
            case .video: return "ok"
            case .cancelled: return "cancelled"
            case .timedOut: return "timed out"
            case .failed(let log): return "failed: " + (log.components(separatedBy: .newlines).last ?? "")
            }
        }

        private func rendered(_ i: Int, _ outcome: TeachVisuals.RenderOutcome) {
            busy -= 1
            switch outcome {
            case .video:
                progress.states[i] = .ready
                refreshClips()
                publish()
            case .cancelled: skip(i, "cancelled")
            case .timedOut: skip(i, "Scene \(i + 1) took longer than 2 minutes.")
            case .failed(let log): handle.isCancelled ? skip(i, "cancelled") : repair(i, log)
            }
            settle()
        }

        /// One fix call for this scene (at most `maxFixes` per video), else skip it.
        private func repair(_ i: Int, _ problem: String) {
            lastError = problem.components(separatedBy: .newlines).last(where: { !$0.isEmpty }) ?? problem
            guard !handle.isCancelled, !fixed[i], fixesUsed < TeachScenes.maxFixes else { return skip(i, problem) }
            fixed[i] = true
            fixesUsed += 1
            progress.states[i] = .fixing
            publish()
            trace?("scene \(i + 1) repair call (\(fixesUsed) of \(TeachScenes.maxFixes))")
            busy += 1
            let prompt = fixPrompt + "\n\n" + TeachBriefs.sceneFixContext(scene: i + 1, of: max(planned, scripts.count), caption: scripts[i].caption)
                + "\n\nYour scene:\n```python\n\(scripts[i].code)\n```\n\n" + TeachBriefs.fixRequest + "\n```\n\(problem)\n```"
            TeachVisuals.claudeRun(prompt, system, .video) { result in
                self.busy -= 1
                if case .success(let reply) = result, let code = TeachVisuals.extractPython(reply.text) {
                    self.scripts[i].code = code
                    self.attempt(i)
                } else {
                    self.skip(i, "the fix call failed")
                }
                self.settle()
            }
        }

        private func skip(_ i: Int, _ why: String) {
            if why != "cancelled" { trace?("scene \(i + 1) skipped: \(why.components(separatedBy: .newlines).last ?? why)") }
            progress.states[i] = .skipped
            refreshClips()
            publish()
        }

        private func refreshClips() {
            var clips: [Clip] = []
            for (i, s) in progress.states.enumerated() {
                if s == .skipped { continue }
                guard s == .ready else { break }
                clips.append(Clip(scene: i + 1, url: sceneFolder(i).appendingPathComponent("\(i + 1).mp4"), caption: scripts[i].caption))
            }
            progress.clips = clips
        }

        /// When nothing is out any more: join, fail, or clean up after Cancel.
        private func settle() {
            guard !done, !streaming, busy == 0, progress.pending == 0 else { return }
            done = true
            let fm = FileManager.default
            let end: (Result<String, TeachVisuals.Failure>) -> Void = { r in self.finish(r); self.keepAlive = nil }
            if handle.isCancelled {
                try? fm.removeItem(at: dir)
                try? fm.removeItem(at: folder.appendingPathComponent("\(number).py"))
                return end(.failure(.cancelled))
            }
            let clips = progress.clips.map(\.url)
            guard !clips.isEmpty else {
                try? fm.removeItem(at: dir)
                return end(.failure(.render("None of the \(scripts.count) scenes rendered." + (lastError.isEmpty ? "" : " \(lastError)"))))
            }
            progress.joining = true
            publish()
            let target = folder.appendingPathComponent("\(number).mp4")
            trace?("joining \(clips.count) scene(s)")
            TeachScenes.concatenate(clips, to: target) { error in
                if self.handle.isCancelled {
                    try? fm.removeItem(at: target)
                    try? fm.removeItem(at: self.dir)
                    try? fm.removeItem(at: self.folder.appendingPathComponent("\(self.number).py"))
                    return end(.failure(.cancelled))
                }
                try? fm.removeItem(at: self.dir)
                if let error { return end(.failure(.render("Couldn't join the scenes: \(error)"))) }
                trace?("joined \(target.lastPathComponent)")
                end(.success(target.lastPathComponent))
            }
        }
    }

    // MARK: - Joining the scenes

    /// Joins the clips, in order, into `target` (no ffmpeg: AVFoundation). One clip is simply moved. Passthrough first
    /// (Manim's clips share one format), a re-encode if that fails. `done` gets nil or an error text, on the main queue.
    static func concatenate(_ clips: [URL], to target: URL, done: @escaping (String?) -> Void) {
        let fm = FileManager.default
        func reply(_ e: String?) { DispatchQueue.main.async { done(e) } }
        guard !clips.isEmpty else { return reply("no scenes") }
        if clips.count == 1 {
            try? fm.removeItem(at: target)
            do { try fm.moveItem(at: clips[0], to: target); return reply(nil) } catch { return reply(error.localizedDescription) }
        }
        Task.detached {
            do {
                let composition = AVMutableComposition()
                guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    return reply("no video track")
                }
                var cursor = CMTime.zero
                for (k, url) in clips.enumerated() {
                    let asset = AVURLAsset(url: url)
                    guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
                    let range = try await source.load(.timeRange)
                    try track.insertTimeRange(range, of: source, at: cursor)
                    if k == 0 { track.preferredTransform = try await source.load(.preferredTransform) }
                    cursor = cursor + range.duration
                }
                let temp = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).joining.mp4")
                var lastError = "export failed"
                for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
                    try? fm.removeItem(at: temp)
                    guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
                    do {
                        try await session.export(to: temp, as: .mp4)
                        try? fm.removeItem(at: target)
                        try fm.moveItem(at: temp, to: target)
                        return reply(nil)
                    } catch { lastError = error.localizedDescription }
                }
                try? fm.removeItem(at: temp)
                reply(lastError)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    // MARK: - The player's order (pure, tested)

    /// Which scene plays: the first as soon as it is ready, the next at the end of each; when the next one isn't ready
    /// yet it holds the last frame and waits; after the last one it stops (as the single video does).
    struct PlaylistState: Equatable {
        enum Action: Equatable { case none, play(Int), hold, stop }

        var count = 0          // clips ready to play
        var expected = 1       // clips the video will have (shrinks when a scene is skipped)
        var current: Int?
        var waiting = false
        var finished = false

        mutating func update(count: Int, expected: Int) -> Action {
            self.count = count
            self.expected = max(expected, count)
            guard !finished else { return .none }
            if current == nil, count > 0 { current = 0; return .play(0) }
            guard waiting, let c = current else { return .none }
            if c + 1 < count { waiting = false; current = c + 1; return .play(c + 1) }
            if c + 1 >= self.expected { waiting = false; finished = true; return .stop }
            return .none
        }

        mutating func itemEnded() -> Action {
            guard let c = current, !finished else { return .none }
            if c + 1 < count { current = c + 1; return .play(c + 1) }
            if c + 1 < expected { waiting = true; return .hold }
            finished = true
            return .stop
        }
    }

    /// Where the scene player is in the joined video: the scenes before the current one in full (their real durations,
    /// so replaying a scene never counts it twice), plus the time in the current one (clamped to its length once known;
    /// a scene held on its last frame is at its end, which is where the next scene starts).
    static func handoffSeconds(durations: [Double], current: Int, time: Double) -> Double {
        let before = durations.prefix(current).reduce(0, +)
        let t = time.isFinite ? max(time, 0) : 0
        let here = current < durations.count && durations[current] > 0 ? min(t, durations[current]) : t
        return before + here
    }

    /// Where the scene player was, so the joined video can go on from the same moment when it replaces the player.
    enum Handoff {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var positions: [String: (seconds: Double, playing: Bool, at: Date)] = [:]

        static func record(_ file: URL, seconds: Double, playing: Bool) {
            lock.lock(); defer { lock.unlock() }
            positions[file.standardizedFileURL.path] = (seconds, playing, Date())
        }

        /// The position recorded in the last 15 s, once (the player records on every progress update and when it goes,
        /// not only while it plays, so a long hold on "Next scene…" still hands over the right moment).
        static func take(_ file: URL) -> (seconds: Double, playing: Bool)? {
            lock.lock(); defer { lock.unlock() }
            guard let p = positions.removeValue(forKey: file.standardizedFileURL.path), Date().timeIntervalSince(p.at) < 15 else { return nil }
            return (p.seconds, p.playing)
        }
    }
}
