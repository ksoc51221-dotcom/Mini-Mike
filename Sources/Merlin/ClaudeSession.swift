import Foundation

/// Whatever is answering a chat: Claude (`ClaudeSession`) or a model on this Mac (`LocalSession`).
protocol AnswerSession: AnyObject {
    /// Always delivered on the main queue.
    var onEvent: ((ClaudeSession.Event) -> Void)? { get set }
    var onUsage: ((ClaudeSession.Usage) -> Void)? { get set }
    var isAlive: Bool { get }
    func start() throws
    func send(_ text: String, images: [Data])
    func stop()
}

/// One `claude -p` process per popup, kept alive for the popup's lifetime so follow-ups
/// reuse the same conversation. Talks stream-json over stdin/stdout.
final class ClaudeSession: AnswerSession {
    enum Event {
        case delta(String)
        /// A tool (web search / fetch) started; any text so far was narration and should be dropped.
        case activity(String)
        case turnDone
        case error(String)
        /// The local model couldn't start this answer (Ollama off, model missing…); nothing was shown, so
        /// the question can go to Claude instead. Only `LocalSession` sends this.
        case unavailable(String)
    }

    enum StartError: LocalizedError {
        case cliNotFound

        var errorDescription: String? {
            "Couldn't find the `claude` command. Install Claude Code and run `claude` once in Terminal to log in."
        }
    }

    /// What a finished turn used (Claude reports it; the local model's counts are mapped onto it). Delivered just
    /// before `.turnDone`.
    struct Usage {
        var inputTokens = 0
        var cacheCreationTokens = 0
        var cacheReadTokens = 0
        var outputTokens = 0
        var costUSD = 0.0
        var apiSeconds = 0.0
    }

    /// Always delivered on the main queue.
    var onEvent: ((Event) -> Void)?
    var onUsage: ((Usage) -> Void)?

    private let model: ModelChoice
    /// A specific model id (instead of `model`'s name), how hard it thinks, and a system prompt of its own: the quick model.
    private let modelID: String?
    private let effort: String?
    private let systemPrompt: String?
    private let webSearch: Bool
    /// Which long parts of the system prompt this chat started with (a later question can add the rest).
    private(set) var features: Prompts.Features
    private var process: Process?
    /// Writes can block until the CLI reads stdin (it may still be starting), so keep them off main.
    private let writeQueue = DispatchQueue(label: "merlin.claude.stdin")
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var stderrTail = ""
    private var stopped = false
    private var lastTotalCost = 0.0
    private var lastTotalApi = 0.0

    /// S2b: this chat may hand an order to Merlin's tools (its prompt has `Prompts.handoffRule`). Fixed at start.
    let handoff: Bool

    init(model: ModelChoice, webSearch: Bool, features: Prompts.Features = .all,
         modelID: String? = nil, effort: String? = nil, system: String? = nil, handoff: Bool = false) {
        self.handoff = handoff
        self.model = model
        self.modelID = modelID
        self.effort = effort
        self.systemPrompt = system
        self.webSearch = webSearch
        self.features = features
    }

    /// A question needed a part of the prompt this chat started without; it was sent along with that question.
    func didSendExtra(_ added: Prompts.Features) { features.formUnion(added) }

    var isAlive: Bool { !stopped }

    /// The system prompt this session starts with. One passed in (the quick model's) already has Context and Rules.
    /// Fixed when the session starts, so later changes to Context, Rules or sectors don't change what it reports.
    var startingSystemPrompt: String { fixedSystemPrompt ?? currentSystemPrompt }
    private var fixedSystemPrompt: String?
    private var currentSystemPrompt: String {
        systemPrompt ?? Prompts.personalized(Prompts.system(webSearch: webSearch, sectors: Library.shared.sectorsForPrompt, sectorHints: Library.shared.sectorHintsForPrompt, features: features, handoff: handoff))
    }

    /// Settles the system prompt this session starts with (called by `start()`; tests call it without starting a process).
    @discardableResult
    func fixSystemPrompt() -> String {
        if let fixedSystemPrompt { return fixedSystemPrompt }
        let prompt = currentSystemPrompt
        fixedSystemPrompt = prompt
        return prompt
    }

    /// The tools this chat gets: the web ones when the chat has them, none otherwise.
    var toolNames: [String] { webSearch ? ["WebSearch", "WebFetch"] : [] }

    /// The `claude` arguments a chat starts with (tests read them to see which tools it was given).
    func launchArguments(systemPrompt: String) -> [String] {
        let tools = toolNames
        var args = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--model", modelID ?? model.rawValue,
            "--tools", tools.joined(separator: ","),
        ]
        if let effort { args += ["--effort", effort] }
        if !tools.isEmpty { args += ["--allowedTools"] + tools }
        args += [
            "--strict-mcp-config",
            "--setting-sources", "",
            "--no-session-persistence",
            "--system-prompt", systemPrompt,
        ] + Self.debugExtraArguments
        return args
    }

    func start() throws {
        guard let cli = Self.claudePath else { throw StartError.cliNotFound }
        let systemPrompt = fixSystemPrompt()

        let args = launchArguments(systemPrompt: systemPrompt)
        let p = Self.cliProcess(cli, longLived: true, arguments: args)
        let (inPipe, outPipe, errPipe) = p.attachPipes()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + text).suffix(600))
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.processExited(code: proc.terminationStatus) }
        }

        try p.run()
        process = p
        stdinHandle = inPipe.fileHandleForWriting
    }

    func send(_ text: String, images: [Data] = []) {
        guard let stdinHandle, !stopped else { return }
        var content: Any = text
        if !images.isEmpty {
            var blocks: [[String: Any]] = images.map { jpeg in
                ["type": "image",
                 "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]
            }
            blocks.append(["type": "text", "text": text])
            content = blocks
        }
        let message: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": content],
        ]
        guard var line = try? JSONSerialization.data(withJSONObject: message) else { return }
        line.append(0x0A)
        writeQueue.async { [weak self] in
            do {
                try stdinHandle.write(contentsOf: line)
            } catch {
                DispatchQueue.main.async {
                    self?.onEvent?(.error("Lost connection to Claude. Close this and try again."))
                }
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        try? stdinHandle?.close()
        if let process, process.isRunning { process.terminate() }
    }

    // MARK: - Output parsing

    private func consume(_ data: Data) {
        stdoutBuffer.append(data)
        while let nl = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[stdoutBuffer.startIndex..<nl]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...nl)
            if !line.isEmpty { handle(line: Data(line)) }
        }
    }

    /// Tests only (--livecheck): extra `claude` arguments, e.g. `--debug-file` to see every API request the CLI makes.
    nonisolated(unsafe) static var debugExtraArguments: [String] = []

    /// Tests only (--livecheck): sees every line the CLI prints, e.g. to read which model answered.
    var debugLineTap: ((Data) -> Void)?

    private func handle(line: Data) {
        debugLineTap?(line)
        guard !stopped,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "stream_event":
            guard let event = obj["event"] as? [String: Any] else { return }
            if event["type"] as? String == "content_block_start",
               let block = event["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use",
               let name = block["name"] as? String {
                onEvent?(.activity(Self.activityLabel(tool: name, input: nil)))
                return
            }
            guard event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return }
            onEvent?(.delta(text))

        case "assistant":
            // The complete tool call arrives here, with the query / URL filled in.
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in content where block["type"] as? String == "tool_use" {
                if let name = block["name"] as? String {
                    onEvent?(.activity(Self.activityLabel(tool: name, input: block["input"] as? [String: Any])))
                }
            }

        case "result":
            let isError = (obj["is_error"] as? Bool) == true || (obj["subtype"] as? String) != "success"
            if isError {
                let detail = (obj["result"] as? String)
                    ?? (obj["errors"] as? [String])?.joined(separator: " ")
                    ?? "Claude returned an error."
                onEvent?(.error(Self.friendly(detail)))
            } else {
                // Token counts are for this turn; cost and API time are running totals for the session, so take the difference.
                let u = obj["usage"] as? [String: Any] ?? [:]
                func int(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
                let totalCost = (obj["total_cost_usd"] as? NSNumber)?.doubleValue ?? 0
                let totalApi = ((obj["duration_api_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
                let usage = Usage(inputTokens: int("input_tokens"), cacheCreationTokens: int("cache_creation_input_tokens"),
                                  cacheReadTokens: int("cache_read_input_tokens"), outputTokens: int("output_tokens"),
                                  costUSD: max(0, totalCost - lastTotalCost), apiSeconds: max(0, totalApi - lastTotalApi))
                lastTotalCost = totalCost
                lastTotalApi = totalApi
                onUsage?(usage)
                onEvent?(.turnDone)
            }

        default:
            break
        }
    }

    private func processExited(code: Int32) {
        guard !stopped else { return }
        stopped = true
        let tail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = tail.isEmpty ? "Claude exited unexpectedly (code \(code))." : tail
        onEvent?(.error(Self.friendly(detail)))
    }

    static func activityLabel(tool: String, input: [String: Any]?) -> String {
        switch tool {
        case "WebSearch":
            if let q = input?["query"] as? String, !q.isEmpty { return "Searching “\(q)”" }
            return "Searching the web…"
        case "WebFetch":
            if let u = input?["url"] as? String, let host = URL(string: u)?.host {
                return "Reading " + (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
            }
            return "Reading a page…"
        default:
            return "Working…"
        }
    }

    static func friendly(_ detail: String) -> String {
        let lower = detail.lowercased()
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has(#"\blog ?in\b|/login|not logged in|api key|unauthori[sz]ed|authenticat|oauth|\b401\b"#) {
            return "Claude isn't logged in. Run `claude` in Terminal once and log in, then try again.\n\n(\(detail))"
        }
        if has(#"rate[ _-]?limit|usage limit|\b429\b|limit (?:reached|exceeded|hit)|(?:hit|reached) (?:your|the) [a-z ]*limit|quota"#) {
            return "You've hit a usage limit for now.\n\n(\(detail))"
        }
        return detail
    }

    // MARK: - Environment

    static let claudePath: String? = {
        let home = realHome()
        let candidates = [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.claude/local/claude",
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return hit
        }
        // Apps launched from Finder don't inherit the shell PATH, so ask a login shell.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v claude"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }()

    /// The environment a `claude` child gets: Merlin's own, minus what a Claude app or agent that launched Merlin leaves
    /// behind (CLAUDE*, AI_AGENT, BAGGAGE, COMPACT_PLUS*). Those made the CLI act as the Claude desktop app, which sends
    /// an extra ~13k-token status query after every answer, and passed on things like CLAUDE_EFFORT. So every chat runs
    /// as it would from a Finder-launched Merlin. ANTHROPIC_*, PATH, HOME and locale are kept.
    /// The UI-test switches (`CFFIXED_USER_HOME`, `MERLIN_UI_TEST`) are dropped too, so a test copy's `claude` uses
    /// the real HOME (the sign-in) and behaves as in the real app.
    static func childEnvironment(_ inherited: [String: String]) -> [String: String] {
        inherited.filter { key, _ in
            !(key.hasPrefix("CLAUDE") || key == "AI_AGENT" || key == "BAGGAGE" || key.hasPrefix("COMPACT_PLUS")
              || key == "CFFIXED_USER_HOME" || key == MerlinUITest.key)
        }
    }

    /// The user's real home for finding `claude`: `NSHomeDirectory()`, except in a test copy started with
    /// `CFFIXED_USER_HOME` (which moves `NSHomeDirectory()` to a scratch folder), where it is the `HOME` variable.
    static func realHome(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if env["CFFIXED_USER_HOME"] != nil, let h = env["HOME"], !h.isEmpty { return h }
        return NSHomeDirectory()
    }

    /// A `claude` process set up the way every call here wants it: an empty working folder, a clean environment
    /// (`childEnvironment`), and the usual install folders on PATH (Finder-launched apps get a bare one).
    /// `longLived` routes it through the local proxy when that is running (chats; not one-shots).
    static func cliProcess(_ cli: String, longLived: Bool = false, arguments: [String]) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = arguments
        p.currentDirectoryURL = workingDirectory
        var env = childEnvironment(ProcessInfo.processInfo.environment)
        let home = realHome()
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        if longLived { BiliProxy.apply(to: &env) }
        p.environment = env
        return p
    }

    /// An empty folder so no project CLAUDE.md gets picked up.
    static let workingDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Merlin", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
}

extension Process {
    /// Wires fresh pipes to stdin, stdout and stderr.
    func attachPipes() -> (stdin: Pipe, stdout: Pipe, stderr: Pipe) {
        let pipes = (stdin: Pipe(), stdout: Pipe(), stderr: Pipe())
        standardInput = pipes.stdin
        standardOutput = pipes.stdout
        standardError = pipes.stderr
        return pipes
    }
}

/// A test copy that the computer-use tools can drive: started with `MERLIN_UI_TEST=1`, it is a regular app (a Dock
/// icon and a menu bar) and registers no global hotkeys or selection watcher, so it never acts on keys meant for the
/// real Merlin. Off (and no change at all) when the variable is not set.
enum MerlinUITest {
    static let key = "MERLIN_UI_TEST"
    static func isOn(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool { env[key] == "1" }
    /// The "Test" menu's items (main.swift), in order.
    static let menuTitles = ["Open Agents", "New Note", "Open Library", "Open Ask", "Open Settings"]
}
