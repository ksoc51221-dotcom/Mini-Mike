import Foundation

/// One question to Claude with no conversation (naming chats and screenshots, summaries, reading a request). No tools, no settings files, no saved session, and the answer comes back as text with its token count.
enum ClaudeOneShot {
    struct Reply {
        var text: String
        var usage: ClaudeSession.Usage
        /// What the call used, all told (cached input counted in full).
        var tokens: Int { usage.inputTokens + usage.cacheCreationTokens + usage.cacheReadTokens + usage.outputTokens }
    }

    enum Failure: LocalizedError {
        case cliNotFound, failed(String), timedOut

        var errorDescription: String? {
            switch self {
            case .cliNotFound: return ClaudeSession.StartError.cliNotFound.errorDescription
            case .failed(let m): return m
            case .timedOut: return "Claude didn't answer in time."
            }
        }
    }

    /// Runs on a background queue; `completion` is called on the main queue.
    static func run(_ prompt: String, system: String, model: ModelChoice, modelID: String? = nil, effort: String? = nil,
                    timeout: TimeInterval = 180, completion: @escaping (Result<Reply, Failure>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = runSync(prompt, system: system, model: model, modelID: modelID, effort: effort, timeout: timeout)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Blocks until the answer is in. Never call it on the main thread.
    static func runSync(_ prompt: String, system: String, model: ModelChoice, modelID: String? = nil, effort: String? = nil,
                        timeout: TimeInterval = 180) -> Result<Reply, Failure> {
        guard let cli = ClaudeSession.claudePath else { return .failure(.cliNotFound) }
        let p = ClaudeSession.cliProcess(cli, arguments: launchArguments(system: system, model: model, modelID: modelID, effort: effort))
        let (inPipe, outPipe, errPipe) = p.attachPipes()
        do { try p.run() } catch { return .failure(.failed(error.localizedDescription)) }

        // Read the output while it runs (a full pipe would stall the process).
        let outBox = DataBox(), errBox = DataBox()
        let readers = DispatchGroup()
        for (pipe, box) in [(outPipe, outBox), (errPipe, errBox)] {
            readers.enter()
            DispatchQueue.global().async {
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                readers.leave()
            }
        }
        try? inPipe.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
        try? inPipe.fileHandleForWriting.close()

        let deadline = DispatchTime.now() + timeout
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        if done.wait(timeout: deadline) == .timedOut {
            end(p, exited: done)
            return .failure(.timedOut)
        }
        _ = readers.wait(timeout: .now() + 5)
        return parse(outBox.data, stderr: String(decoding: errBox.data, as: UTF8.self), exit: p.terminationStatus)
    }

    /// Round 18 (F5): a stalled call's process is ended BEFORE the caller hears `.timedOut` (so a retry never runs beside
    /// it): SIGTERM, up to `grace` seconds to exit, then SIGKILL. `exited` is signalled once the process has exited.
    static func end(_ p: Process, exited: DispatchSemaphore, grace: TimeInterval = 1) {
        guard p.isRunning else { return }
        p.terminate()
        if exited.wait(timeout: .now() + grace) == .timedOut {
            kill(p.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + grace)
        }
    }

    /// The CLI arguments for one call: no tools, no settings files (so no user skills, hooks or CLAUDE.md), no MCP, no saved session.
    static func launchArguments(system: String, model: ModelChoice, modelID: String? = nil, effort: String? = nil) -> [String] {
        var args = ["-p", "--output-format", "json", "--model", modelID ?? model.rawValue, "--tools", "",
                    "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence", "--system-prompt", system]
        if let effort { args += ["--effort", effort] }
        return args
    }

    static func parse(_ data: Data, stderr: String = "", exit: Int32 = 0) -> Result<Reply, Failure> {
        // `--output-format json` prints one JSON object (older versions: an array whose last item is the result).
        var object = try? JSONSerialization.jsonObject(with: data)
        if let list = object as? [[String: Any]] { object = list.last(where: { $0["type"] as? String == "result" }) ?? list.last }
        guard let obj = object as? [String: Any] else {
            let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.failed(tail.isEmpty ? "Claude returned nothing (code \(exit))." : String(tail.suffix(300))))
        }
        if (obj["is_error"] as? Bool) == true || (obj["subtype"] as? String).map({ $0 != "success" }) == true {
            return .failure(.failed((obj["result"] as? String) ?? "Claude returned an error."))
        }
        let text = (obj["result"] as? String) ?? ""
        let u = obj["usage"] as? [String: Any] ?? [:]
        func int(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
        let usage = ClaudeSession.Usage(inputTokens: int("input_tokens"), cacheCreationTokens: int("cache_creation_input_tokens"),
                                        cacheReadTokens: int("cache_read_input_tokens"), outputTokens: int("output_tokens"),
                                        costUSD: (obj["total_cost_usd"] as? NSNumber)?.doubleValue ?? 0,
                                        apiSeconds: ((obj["duration_api_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000)
        return .success(Reply(text: text, usage: usage))
    }

    // MARK: - Streamed (the text arrives while Claude writes)

    /// How a streamed call can be stopped from outside: `attach` registers the running CLI process (false = cancelled
    /// already, so it is not started), `detach` forgets it when it ends. `TeachVisuals.CancelHandle` fits both.
    struct StreamCancel {
        var attach: (Process) -> Bool
        var detach: (Process) -> Void
    }

    /// Every raw stream-json line of a streamed call, as it arrives (the live test records them with their times). Any queue.
    nonisolated(unsafe) static var streamTap: ((String) -> Void)?

    /// Like `run`, but the reply streams in: `onText` gets the WHOLE text so far (not a delta), at most every 150 ms or when
    /// a line ends, and once more with the final text just before `completion`. Both are called on the main queue.
    /// `completion` gets the same Reply as `run` (the result line's text, usage and cost). Same no-tools, no-settings call.
    static func runStreaming(_ prompt: String, system: String, model: ModelChoice, modelID: String? = nil, effort: String? = nil,
                             timeout: TimeInterval = 180, cancel: StreamCancel? = nil, onText: @escaping (String) -> Void,
                             completion: @escaping (Result<Reply, Failure>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let box = TextBox()
            let result = streamSync(prompt, system: system, model: model, modelID: modelID, effort: effort, timeout: timeout,
                                    cancel: cancel) { text in
                // Throttle: a finished line, or 150 ms since the last update.
                let now = Date()
                guard box.shouldSend(text, at: now) else { return }
                DispatchQueue.main.async { onText(text) }
            }
            let final: String
            switch result {
            case .success(let r): final = r.text.isEmpty ? box.latest : r.text
            case .failure: final = box.latest
            }
            DispatchQueue.main.async {
                if final != box.sent { onText(final) }
                completion(result)
            }
        }
    }

    /// The streamed call, blocking. `grew` is called on a reader queue with the whole text after each chunk that added text.
    static func streamSync(_ prompt: String, system: String, model: ModelChoice, modelID: String? = nil, effort: String? = nil,
                           timeout: TimeInterval = 180, cancel: StreamCancel? = nil, grew: @escaping (String) -> Void) -> Result<Reply, Failure> {
        guard let cli = ClaudeSession.claudePath else { return .failure(.cliNotFound) }
        let p = ClaudeSession.cliProcess(cli, arguments: streamingArguments(system: system, model: model, modelID: modelID, effort: effort))
        let (inPipe, outPipe, errPipe) = p.attachPipes()
        if let cancel, !cancel.attach(p) { return .failure(.failed("Cancelled.")) }
        defer { cancel?.detach(p) }
        do { try p.run() } catch { return .failure(.failed(error.localizedDescription)) }

        let reader = LockedReader(), errBox = DataBox()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global().async {
            let h = outPipe.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                if let text = reader.feed(chunk) { grew(text) }
            }
            if let text = reader.finish() { grew(text) }
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global().async { errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile(); readers.leave() }
        try? inPipe.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
        try? inPipe.fileHandleForWriting.close()

        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            return .failure(.timedOut)
        }
        _ = readers.wait(timeout: .now() + 5)
        return reader.reply(stderr: String(decoding: errBox.data, as: UTF8.self), exit: p.terminationStatus)
    }

    /// `launchArguments` with stream-json output, verbose (the CLI needs it for stream-json in -p) and partial messages.
    static func streamingArguments(system: String, model: ModelChoice, modelID: String? = nil, effort: String? = nil) -> [String] {
        var args = launchArguments(system: system, model: model, modelID: modelID, effort: effort)
        if let i = args.firstIndex(of: "--output-format"), i + 1 < args.count { args[i + 1] = "stream-json" }
        args.insert(contentsOf: ["--verbose", "--include-partial-messages"], at: 1)
        return args
    }

    /// Reads stream-json output (pure, so it is unit-tested): bytes in, in any chunks (a line or a multi-byte character may
    /// be split across reads); out: the text so far (from `text_delta` events) and, once the `result` line is in, the Reply.
    /// Lines that are not JSON, and events it does not need, are ignored.
    struct StreamReader {
        private var buffer = Data()
        /// The assistant text so far (the partial deltas, joined).
        private(set) var text = ""
        /// The `result` line, once it arrived.
        private(set) var resultLine: Data?
        /// Lines read (any kind) and text deltas read: the live test times the first of each.
        private(set) var lines = 0
        private(set) var deltas = 0

        /// Feeds a chunk; true when the text grew.
        mutating func feed(_ chunk: Data) -> Bool {
            buffer.append(chunk)
            var grew = false
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                if read(line) { grew = true }
            }
            return grew
        }

        /// The last line when the output ends without a newline.
        mutating func finish() -> Bool {
            guard !buffer.isEmpty else { return false }
            let line = buffer
            buffer = Data()
            return read(line)
        }

        private mutating func read(_ line: Data) -> Bool {
            guard !line.isEmpty else { return false }
            ClaudeOneShot.streamTap?(String(decoding: line, as: UTF8.self))
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
            lines += 1
            switch obj["type"] as? String {
            case "stream_event":
                guard let event = obj["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
                      let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let piece = delta["text"] as? String, !piece.isEmpty else { return false }
                deltas += 1
                text += piece
                return true
            case "result":
                resultLine = line
                return false
            default:
                return false
            }
        }

        /// The Reply from the result line (the same parse as `run`); its text falls back to the streamed text when empty.
        func reply(stderr: String = "", exit: Int32 = 0) -> Result<Reply, Failure> {
            guard let resultLine else {
                let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(.failed(tail.isEmpty ? "Claude stopped before it finished (code \(exit))." : String(tail.suffix(300))))
            }
            switch ClaudeOneShot.parse(resultLine, stderr: stderr, exit: exit) {
            case .success(var r):
                if r.text.isEmpty { r.text = text }
                return .success(r)
            case .failure(let f): return .failure(f)
            }
        }
    }

    private final class LockedReader: @unchecked Sendable {
        private let lock = NSLock()
        private var reader = StreamReader()
        /// The whole text when this chunk added some, else nil.
        func feed(_ chunk: Data) -> String? { lock.lock(); defer { lock.unlock() }; return reader.feed(chunk) ? reader.text : nil }
        func finish() -> String? { lock.lock(); defer { lock.unlock() }; return reader.finish() ? reader.text : nil }
        func reply(stderr: String, exit: Int32) -> Result<Reply, Failure> { lock.lock(); defer { lock.unlock() }; return reader.reply(stderr: stderr, exit: exit) }
    }

    /// The throttle for `onText`: what was sent last and when.
    private final class TextBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _sent = "", _latest = "", at = Date.distantPast
        var sent: String { lock.lock(); defer { lock.unlock() }; return _sent }
        var latest: String { lock.lock(); defer { lock.unlock() }; return _latest }
        func shouldSend(_ text: String, at now: Date) -> Bool {
            lock.lock(); defer { lock.unlock() }
            _latest = text
            let newLine = text.count > _sent.count && text.dropFirst(_sent.count).contains("\n")
            guard newLine || now.timeIntervalSince(at) >= 0.15 else { return false }
            _sent = text
            at = now
            return true
        }
    }

    /// Pulls a JSON value out of an answer that may have a code fence or a sentence around it.
    static func json(from text: String) -> Any? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fence = s.range(of: #"```(?:json)?\s*([\s\S]*?)```"#, options: .regularExpression) {
            s = String(s[fence]).replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let v = try? JSONSerialization.jsonObject(with: Data(s.utf8)) { return v }
        // From the first [ or { to the matching last one.
        for (open, close) in [("[", "]"), ("{", "}")] {
            if let a = s.firstIndex(of: Character(open)), let b = s.lastIndex(of: Character(close)), a < b,
               let v = try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) { return v }
        }
        return nil
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }
}
