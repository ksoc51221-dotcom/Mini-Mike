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

    // MARK: - Progress (what the UI shows)

    enum SceneState: Equatable { case waiting, rendering, fixing, ready, skipped }

    struct Clip: Equatable {
        var scene: Int        // 1-based
        var url: URL
        var caption: String
    }

    struct Progress: Equatable {
        var total: Int
        var writing = false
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
            if writing { return "Writing \(total) scenes…" }
            if joining { return "Joining \(clips.count) scenes…" }
            if let i = states.firstIndex(of: .fixing) { return "Fixing scene \(i + 1)…" }
            // "Ready" counts the scenes that can play now (the ordered prefix), not one that waits for an earlier scene.
            if clips.isEmpty {
                let next = (states.firstIndex(where: { $0 != .skipped }) ?? 0) + 1
                return "Rendering scene \(next) of \(states.count)…"
            }
            let more = max(expected - clips.count, 0)
            let ready = clips.count == 1 ? "Scene \(clips[0].scene) ready" : "\(clips.count) scenes ready"
            return more == 0 ? ready + "…" : ready + ", \(more) more…"
        }
    }

    /// Optional trace for the live test (render start and end, repairs, join). Called on any queue.
    nonisolated(unsafe) static var trace: ((String) -> Void)?

    // MARK: - The job

    /// Writes all scenes in one call, then hands them to a `Lesson`. Called on the main queue from `TeachVisuals.make`.
    static func makeLesson(input: TeachVisuals.Input, plan: VisualPlan, prompt: String, system: String, manim: String,
                           folder: URL, handle: TeachVisuals.CancelHandle, stage: @escaping (TeachVisuals.Stage) -> Void,
                           finish: @escaping (Result<String, TeachVisuals.Failure>) -> Void) {
        let count = min(max(plan.scenes, 2), maxScenes)
        stage(.scenes(Progress(total: count, writing: true)))
        TeachVisuals.claudeRun(prompt + "\n\n" + TeachBriefs.lessonSection(scenes: count), system, .video) { result in
            guard !handle.isCancelled else { return finish(.failure(.cancelled)) }
            let reply: ClaudeOneShot.Reply
            switch result {
            case .failure(let f): return finish(.failure(.model(f.errorDescription ?? "Claude failed.")))
            case .success(let r): reply = r
            }
            let scripts = parse(reply.text)
            guard !scripts.isEmpty else { return finish(.failure(.badReply("The scenes came back without code. Try again."))) }
            let n: Int
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                n = TeachVisuals.nextNumber(in: folder)   // main queue: no other job takes the same number
                try Data(record(scripts).utf8).write(to: folder.appendingPathComponent("\(n).py"), options: .atomic)
            } catch {
                return finish(.failure(.badReply("Couldn't save the scenes: \(error.localizedDescription)")))
            }
            trace?("model wrote \(scripts.count) scene(s) as \(n).py")
            let lesson = Lesson(number: n, folder: folder, manim: manim, system: system, fixPrompt: prompt, scripts: scripts,
                                handle: handle, stage: stage, finish: finish)
            lesson.start()
        }
    }

    /// One video's scenes, from first render to the joined file. All state lives on the main queue; only the blocking
    /// renders (and the join) run elsewhere. It keeps itself alive until it finishes.
    final class Lesson {
        let number: Int
        let folder: URL
        let dir: URL
        let manim: String
        let system: String
        let fixPrompt: String
        var scripts: [Script]
        let handle: TeachVisuals.CancelHandle
        let stage: (TeachVisuals.Stage) -> Void
        let finish: (Result<String, TeachVisuals.Failure>) -> Void
        private(set) var progress: Progress
        private var fixed: [Bool]
        private var fixesUsed = 0
        private var busy = 0           // renders and fix calls still out
        private var lastError = ""
        private var done = false
        private var keepAlive: Lesson?

        /// One shared limit for every lesson: at most 3 Manim processes at a time.
        static let slots = DispatchSemaphore(value: TeachScenes.concurrency)

        init(number: Int, folder: URL, manim: String, system: String, fixPrompt: String, scripts: [Script],
             handle: TeachVisuals.CancelHandle, stage: @escaping (TeachVisuals.Stage) -> Void,
             finish: @escaping (Result<String, TeachVisuals.Failure>) -> Void) {
            self.number = number
            self.folder = folder
            self.dir = folder.appendingPathComponent("\(number)-scenes", isDirectory: true)
            self.manim = manim
            self.system = system
            self.fixPrompt = fixPrompt
            self.scripts = scripts
            self.handle = handle
            self.stage = stage
            self.finish = finish
            progress = Progress(total: scripts.count, states: Array(repeating: .waiting, count: scripts.count),
                                finalURL: folder.appendingPathComponent("\(number).mp4"))
            fixed = Array(repeating: false, count: scripts.count)
        }

        /// The folder of scene i (0-based): its own job folder, so media/ and .cache/ are its own.
        func sceneFolder(_ i: Int) -> URL { dir.appendingPathComponent("\(i + 1)", isDirectory: true) }

        func start() {
            keepAlive = self
            publish()
            for i in scripts.indices { attempt(i) }
            settle()
        }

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
            let prompt = fixPrompt + "\n\n" + TeachBriefs.sceneFixContext(scene: i + 1, of: scripts.count, caption: scripts[i].caption)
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
            guard !done, busy == 0, progress.pending == 0 else { return }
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

    /// Where the scene player was, so the joined video can go on from the same moment when it replaces the player.
    enum Handoff {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var positions: [String: (seconds: Double, playing: Bool, at: Date)] = [:]

        static func record(_ file: URL, seconds: Double, playing: Bool) {
            lock.lock(); defer { lock.unlock() }
            positions[file.standardizedFileURL.path] = (seconds, playing, Date())
        }

        /// The position recorded in the last 3 s, once.
        static func take(_ file: URL) -> (seconds: Double, playing: Bool)? {
            lock.lock(); defer { lock.unlock() }
            guard let p = positions.removeValue(forKey: file.standardizedFileURL.path), Date().timeIntervalSince(p.at) < 3 else { return nil }
            return (p.seconds, p.playing)
        }
    }
}
