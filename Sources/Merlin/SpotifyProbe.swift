import AppKit

// Round 19 S3, the Spotify Space probe (`Merlin --spotifyfocusprobe <seconds>`, run by the owner from Terminal only).
// It measures, with public API only, whether a pick makes Spotify the active app and how many Space changes follow,
// for three send variants. It is inert without MERLIN_FOCUS_LOG (it refuses and exits 2), sends only when
// MERLIN_PROBE_SEND names a variant, and writes only to that one log. It plays ONE fixed public track URI, never reads
// the library or saved songs, and logs no song name and no other URI. It reads two Mission Control keys with
// `defaults read` (read-only). The real send path (LiveSpotifyBackend.send/source, SpotifyService) does not change.
// P2: an unclean pick is skipped, observe mode runs one variant per process, a failed send stops the row, the player
// check returns only a boolean, and the log names who started the probe. The matrix runs from scripts/spotify-probe.sh.

enum SpotifyProbe {
    /// The one fixed public track. Nothing from the environment goes into a script.
    static let probeURI = "spotify:track:4uLU6hMCjMI75M1A2tKUQC"

    /// V1: today's `play track` script. V2: NSWorkspace opens the same URI with `activates = false`. V3: V1 after a
    /// hide of Spotify. cold: Spotify is closed and the real `SpotifyService.play` starts it (row S7).
    enum Variant: String, CaseIterable, Equatable { case v1, v2, v3, cold }
    /// observe: no guard (Spotify's own jump alone). guarded: the app's live focus guard runs as on a real pick.
    enum Mode: String, Equatable { case observe, guarded = "guard" }

    struct Config: Equatable {
        var log: URL
        var mode: Mode
        /// Empty: no send (the sanity run).
        var variants: [Variant]
        var delay: TimeInterval
        /// Picks per variant.
        var picks: Int
        /// A short row label for the log (S1 ... S8).
        var row: String
        /// One entry per send, in order.
        var sends: [Variant] { variants.flatMap { Array(repeating: $0, count: picks) } }
    }

    /// The refusal text when the probe must not run: MERLIN_FOCUS_LOG is unset, empty, not an absolute path, or in
    /// Application Support (the app's own data). nil: the probe may run.
    static func refusal(env: [String: String]) -> String? {
        let raw = (env["MERLIN_FOCUS_LOG"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "probe refused: set MERLIN_FOCUS_LOG to a scratch log path (for example in ~/Library/Logs)" }
        let path = (raw as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return "probe refused: MERLIN_FOCUS_LOG must be an absolute path" }
        // APFS is case-insensitive by default: "/library/application support/" is the same folder.
        guard !((path as NSString).standardizingPath + "/").lowercased().contains("/library/application support/") else {
            return "probe refused: MERLIN_FOCUS_LOG must not be in Application Support"
        }
        return nil
    }

    /// The time between two picks: the guard's ceiling + 1 s after the send, so every pick arms a fresh guard (12 s + 1 s
    /// live). V3 sends 1 s after its hide, so it gets 1 s more. A cold pick also waits for the launch
    /// (`SpotifyService.launchLimit`) and the two 2 s settles of `play`.
    static func gap(for variant: Variant = .v1, ceiling: TimeInterval) -> TimeInterval {
        switch variant {
        case .cold: return SpotifyService.launchLimit + 2 * 2 + ceiling + 1
        case .v3: return v3HideSettle + ceiling + 1
        case .v1, .v2: return ceiling + 1
        }
    }

    /// V3 sends this long after the hide.
    static let v3HideSettle: TimeInterval = 1

    /// When the probe ends (seconds after its start): never before every pick's guard is over.
    static func endTime(seconds: TimeInterval, delay: TimeInterval, picks: Int, gap: TimeInterval, ceiling: TimeInterval) -> TimeInterval {
        max(seconds, delay + Double(picks) * gap + ceiling + 1)
    }

    /// The same with one gap per send (the variants can differ).
    static func endTime(seconds: TimeInterval, delay: TimeInterval, gaps: [TimeInterval], ceiling: TimeInterval) -> TimeInterval {
        max(seconds, delay + gaps.reduce(0, +) + ceiling + 1)
    }

    /// The run's settings, or the refusal text. MERLIN_PROBE_MODE observe|guard (default observe), MERLIN_PROBE_SEND
    /// a comma list of v1, v2, v3, cold ("1" = v1; unset = no send), MERLIN_PROBE_DELAY (default 3 s, 0...30),
    /// MERLIN_PROBE_PICKS per variant (default 1, 1...5), MERLIN_PROBE_ROW (a label, letters and digits only).
    static func config(env: [String: String]) -> (config: Config?, refusal: String?) {
        if let r = refusal(env: env) { return (nil, r) }
        let path = ((env["MERLIN_FOCUS_LOG"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let modeText = (env["MERLIN_PROBE_MODE"] ?? "").lowercased()
        guard let mode = modeText.isEmpty ? .observe : Mode(rawValue: modeText) else {
            return (nil, "probe refused: MERLIN_PROBE_MODE is observe or guard")
        }
        var variants: [Variant] = []
        let sendText = (env["MERLIN_PROBE_SEND"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        if sendText == "1" {
            variants = [.v1]
        } else if !sendText.isEmpty {
            for word in sendText.split(separator: ",") {
                guard let v = Variant(rawValue: word.trimmingCharacters(in: .whitespaces)) else {
                    return (nil, "probe refused: MERLIN_PROBE_SEND is a comma list of v1, v2, v3, cold")
                }
                variants.append(v)
            }
        }
        // Observe mode has no guard to give the front back, so a second variant in the same process starts unclean.
        guard mode == .guarded || variants.count <= 1 else {
            return (nil, "probe refused: observe mode runs one variant per process")
        }
        let delay = min(max(Double(env["MERLIN_PROBE_DELAY"] ?? "") ?? 3, 0), 30)
        let picks = min(max(Int(env["MERLIN_PROBE_PICKS"] ?? "") ?? 1, 1), 5)
        let rowText = String((env["MERLIN_PROBE_ROW"] ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))
        return (Config(log: URL(fileURLWithPath: path), mode: mode, variants: variants, delay: delay, picks: picks,
                       row: rowText.isEmpty ? "-" : rowText), nil)
    }

    /// The per-pick send line: only "running" and the error number.
    static func pickLine(_ k: Int, _ variant: Variant, running: Bool, error: Int?) -> String {
        "pick \(k) (\(variant.rawValue.uppercased())): running \(running), error \(error.map(String.init) ?? "none")"
    }

    /// The row stops: Automation consent denied (-1743), or Spotify not running for a variant that needs it.
    static func aborts(running: Bool, error: Int?) -> Bool { !running || error == -1743 }

    /// The same per variant: V2's open has no consent prompt, so any open error is a failed send.
    static func aborts(_ variant: Variant, running: Bool, error: Int?) -> Bool {
        variant == .v2 ? (!running || error != nil) : aborts(running: running, error: error)
    }

    /// A clean start: the start Space, Spotify neither in front nor the active app. Else the pick is not measured.
    static func isClean(onStartSpace: Bool, spotifyInFront: Bool, spotifyActive: Bool) -> Bool {
        onStartSpace && !spotifyInFront && !spotifyActive
    }

    /// The log text of a pick that is not measured.
    static let uncleanText = "UNCLEAN, pick skipped"

    /// The player check: one constant script that compares the track URI inside Spotify and returns one boolean, so
    /// the owner's current track never enters the app. `considering case`: track ids are case-sensitive.
    static var playerCheckSource: String {
        """
        tell application id "\(LiveSpotifyBackend.bundleID)"
            considering case
                return (player state is playing) and ((spotify url of current track) is "\(probeURI)")
            end considering
        end tell
        """
    }

    /// The player check's line: only the boolean and the error number.
    static func playerLine(_ k: Int, plays: Bool, error: Int?) -> String {
        "pick \(k): plays the probe track \(plays), error \(error.map(String.init) ?? "none")"
    }

    /// The row stops after the player check: consent denied, Spotify not running, or (cold) the probe track does
    /// not play, because then the cold send failed. Another script error (-1728, no current track) reads as false.
    static func playerAborts(_ variant: Variant, running: Bool, error: Int?, plays: Bool) -> Bool {
        !running || error == -1743 || (variant == .cold && !plays)
    }

    /// R7: one on-screen window, by its owner only (the pid, the app name and the layer; never a title).
    struct WindowOwner { var pid: pid_t; var name: String?; var layer: Int }

    /// R7: Spotify has a normal (layer 0) window among the on-screen windows, that is on the active Space (pure).
    static func spotifyWindowOnSpace(_ windows: [WindowOwner], spotifyPID: pid_t?) -> Bool {
        windows.contains { w in w.layer == 0 && (spotifyPID.map { w.pid == $0 } ?? false || w.name == "Spotify") }
    }

    static func spotifyWindowLine(_ k: Int, onSpace: Bool, multiDisplay: Bool = false) -> String {
        "pick \(k): Spotify window on the active Space \(onSpace)" + (multiDisplay ? "; multi-display: line unreliable" : "")
    }

    /// R7: other Merlin processes than this probe (the same bundle id, or the name Merlin when there is none) (pure).
    static func otherMerlins(_ apps: [(pid: pid_t, bundle: String?, name: String?)], me: pid_t, bundle: String?) -> Int {
        apps.filter { a in a.pid != me && (bundle != nil ? a.bundle == bundle : a.name == "Merlin") }.count
    }

    /// R7: the line when another Merlin runs (its own focus changes can mix into the row), else nil.
    static func confoundLine(_ others: Int) -> String? {
        others > 0 ? "confound: \(others) other Merlin process(es) running; their focus changes can mix into this row" : nil
    }

    /// Who started this process: LaunchServices (`open -n`, parent is launchd, pid 1) or a shell (Terminal).
    static func startedBy(parentPID: pid_t) -> String { parentPID == 1 ? "launchservices" : "terminal" }

    /// A `defaults read` value as one short safe word ("unset" when the key is missing).
    static func shortValue(_ raw: String?) -> String {
        guard let raw else { return "unset" }
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return word.isEmpty ? "unset" : String(word.prefix(8))
    }

    /// The live run (never in the tests). Exits the process.
    @MainActor static func run(seconds: TimeInterval) -> Never {
        let (config, refused) = config(env: ProcessInfo.processInfo.environment)
        guard let config else {
            print(refused ?? "probe refused")
            exit(2)
        }
        let probe = SpotifyProbeRun(config: config, seconds: seconds)
        probe.start()
        NSApplication.shared.run()
        exit(0)
    }
}

/// One probe run on the main thread: observers, the marker window, the picks, the summary lines.
@MainActor
final class SpotifyProbeRun {
    let config: SpotifyProbe.Config
    let seconds: TimeInterval
    let log: SpotifyFocusLog
    private let ceiling = SpotifyFocusGuard.Timing.live.ceiling
    private var guardian: LiveSpotifyFocus?
    private var service: SpotifyService?
    private var marker: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var totalChanges = 0
    // The pick being measured.
    private var current: (k: Int, variant: SpotifyProbe.Variant)?
    private var changes = 0
    private var spotifyActive = false
    private var clean = false
    private var skipped = 0

    init(config: SpotifyProbe.Config, seconds: TimeInterval) {
        self.config = config
        self.seconds = seconds
        // One log for every line (a large cap, so a matrix row never moves to the .1 file).
        self.log = SpotifyFocusLog(url: config.log, cap: 1 << 20)
    }

    private var onStartSpace: Bool { marker?.isOnActiveSpace ?? false }
    private func frontName() -> String { SpotifyDesk.live.front()?.name ?? "none" }
    private func spotify() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).first
    }

    func start() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let sends = config.sends
        let gaps = sends.map { SpotifyProbe.gap(for: $0, ceiling: ceiling) }
        let end = SpotifyProbe.endTime(seconds: seconds, delay: config.delay, gaps: gaps, ceiling: ceiling)
        log.write("started by: \(SpotifyProbe.startedBy(parentPID: getppid()))")
        let apps = NSWorkspace.shared.runningApplications.map { (pid: $0.processIdentifier, bundle: $0.bundleIdentifier, name: $0.localizedName) }
        if let line = SpotifyProbe.confoundLine(SpotifyProbe.otherMerlins(apps, me: getpid(), bundle: Bundle.main.bundleIdentifier)) {
            log.write(line)
        }
        log.write("probe start: row \(config.row); mode \(config.mode.rawValue); sends \(sends.map(\.rawValue).joined(separator: ",").ifEmpty("none")); "
                  + "delay \(Int(config.delay)) s; gaps \(gaps.map { String(Int($0)) }.joined(separator: ",").ifEmpty("none")) s; end \(Int(end)) s")
        log.write("mission control: workspaces-auto-swoosh \(SpotifyProbe.shortValue(Self.defaultsRead(["com.apple.dock", "workspaces-auto-swoosh"]))); "
                  + "AppleSpacesSwitchOnActivate \(SpotifyProbe.shortValue(Self.defaultsRead(["-g", "AppleSpacesSwitchOnActivate"])))")
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.totalChanges += 1
                self.changes += 1
                self.log.write("space change \(self.totalChanges); front \(self.frontName()); on start Space \(self.onStartSpace)")
            }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = app?.localizedName ?? "?"
            let isSpotify = app?.bundleIdentifier == LiveSpotifyBackend.bundleID
            MainActor.assumeIsolated {
                guard let self else { return }
                if isSpotify { self.spotifyActive = true }
                self.log.write("activated \(name)")
            }
        })
        if config.mode == .guarded { guardian = LiveSpotifyFocus(log: log) }

        DispatchQueue.main.asyncAfter(deadline: .now() + config.delay) { [self] in
            MainActor.assumeIsolated { self.placeMarker(sends: sends, gaps: gaps) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + end) { [self] in
            MainActor.assumeIsolated { () -> Void in self.finish() }
        }
    }

    /// The marker: a 1x1 see-through window below the normal level (never the top layer-0 window, so the guard's front
    /// reading stays true), on this Space only. Its `isOnActiveSpace` says whether the user is on the start Space.
    private func placeMarker(sends: [SpotifyProbe.Variant], gaps: [TimeInterval]) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        w.collectionBehavior = [.ignoresCycle]
        w.orderFrontRegardless()
        marker = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            MainActor.assumeIsolated {
                let top = SpotifyDesk.topWindowOwner() == ProcessInfo.processInfo.processIdentifier
                self.log.write("marker is top: \(top)")
                if top { self.abort("the marker owns the top window", code: 3) }
                self.log.write("start: front \(self.frontName()); on start Space \(self.onStartSpace); mode \(self.config.mode.rawValue)")
                if !self.onStartSpace { self.log.write("marker unusable: use the count only") }
                var at: TimeInterval = 0
                for (i, v) in sends.enumerated() {
                    let k = i + 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + at) { [self] in
                        MainActor.assumeIsolated { self.pick(k, v) }
                    }
                    at += gaps[i]
                }
            }
        }
    }

    /// The pick's own start: a clean start is the start Space with Spotify neither in front nor the active app (else a
    /// variant's 0 changes says nothing).
    /// false: an unclean start; the pick is skipped (no send, no result line).
    private func beginMeasure(_ k: Int, _ v: SpotifyProbe.Variant) -> Bool {
        let front = SpotifyDesk.live.front()
        let active = spotify()?.isActive ?? false
        clean = SpotifyProbe.isClean(onStartSpace: onStartSpace, spotifyInFront: front?.isSpotify == true, spotifyActive: active)
        log.write("pick \(k) (\(v.rawValue.uppercased())) start: front \(front?.name ?? "none"); on start Space \(onStartSpace); "
                  + "Spotify active \(active); Spotify hidden \(spotify()?.isHidden ?? false); clean start \(clean)")
        log.write(SpotifyProbe.spotifyWindowLine(k, onSpace: spotifyWindowOnSpace(), multiDisplay: NSScreen.screens.count > 1))
        guard clean else {
            skipped += 1
            current = nil
            log.write("pick \(k) (\(v.rawValue.uppercased())): \(SpotifyProbe.uncleanText)")
            return false
        }
        current = (k, v)
        changes = 0
        spotifyActive = false
        return true
    }

    /// R7: the on-screen windows (this Space), read by owner only: the pid, the app name and the layer, never a title.
    private func spotifyWindowOnSpace() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let owners = list.map { d in
            SpotifyProbe.WindowOwner(pid: d[kCGWindowOwnerPID as String] as? pid_t ?? 0, name: d[kCGWindowOwnerName as String] as? String,
                                     layer: d[kCGWindowLayer as String] as? Int ?? -1)
        }
        return SpotifyProbe.spotifyWindowOnSpace(owners, spotifyPID: spotify()?.processIdentifier)
    }

    private func summary() {
        guard let c = current else { return }
        log.write("pick \(c.k) (\(c.variant.rawValue.uppercased())) result: Spotify became active \(spotifyActive); space changes \(changes); "
                  + "front \(frontName()); on start Space \(onStartSpace); clean start \(clean)")
        current = nil
    }

    private func pick(_ k: Int, _ v: SpotifyProbe.Variant, waited: TimeInterval = 0) {
        summary()
        // Each pick gets a fresh guard: wait (at most 3 s) until the last pick's guard is over.
        if guardian?.isGuarding == true {
            guard waited >= 3 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
                    MainActor.assumeIsolated { self.pick(k, v, waited: waited + 0.25) }
                }
                return
            }
            log.write("pick \(k): the guard of the last pick still runs")
        }
        let running = spotify() != nil
        switch v {
        case .cold:
            guard !running else {
                log.write(SpotifyProbe.pickLine(k, v, running: true, error: nil))
                abort("Spotify runs; the cold row needs it closed", code: 4)
            }
            guard beginMeasure(k, v) else { return }
            let s = SpotifyService(backend: LiveSpotifyBackend(), focus: guardian)
            service = s
            s.play(SpotifyProbe.probeURI)
            log.write(SpotifyProbe.pickLine(k, v, running: false, error: nil) + " (sent through the app's play())")
            // play() returns nothing: the player check is its result (no probe track playing aborts the row).
            checkPlayer(k, v, after: SpotifyService.launchLimit + 6)
        case .v1:
            guard running else { log.write(SpotifyProbe.pickLine(k, v, running: false, error: nil)); abort("Spotify is not running", code: 4) }
            guard beginMeasure(k, v) else { return }
            sendScript(k, v)
        case .v3:
            guard running, let app = spotify() else { log.write(SpotifyProbe.pickLine(k, v, running: false, error: nil)); abort("Spotify is not running", code: 4) }
            // R8: the window line is read before the hide (after it the line is always false) and logged as read.
            log.write("before hide: " + SpotifyProbe.spotifyWindowLine(k, onSpace: spotifyWindowOnSpace(), multiDisplay: NSScreen.screens.count > 1))
            let hid = app.hide()
            log.write("pick \(k) (V3): hide -> \(hid)")
            // The hide itself can move the front: measure from after it settles.
            DispatchQueue.main.asyncAfter(deadline: .now() + SpotifyProbe.v3HideSettle) { [self] in
                MainActor.assumeIsolated {
                    self.log.write("pick \(k) (V3): Spotify hidden \(self.spotify()?.isHidden ?? false)")
                    // The hide already ran; an unclean start after it is still not measured.
                    guard self.beginMeasure(k, v) else { return }
                    self.sendScript(k, v)
                }
            }
        case .v2:
            guard running, let url = URL(string: SpotifyProbe.probeURI) else {
                log.write(SpotifyProbe.pickLine(k, v, running: false, error: nil)); abort("Spotify is not running", code: 4)
            }
            guard beginMeasure(k, v) else { return }
            guardian?.keepFocus()
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.addsToRecentItems = false
            NSWorkspace.shared.open(url, configuration: cfg) { [weak self] _, error in
                let code = (error as NSError?)?.code
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        // A fresh read, not a constant: Spotify can quit between the send and this answer.
                        let running = self.spotify() != nil
                        self.log.write(SpotifyProbe.pickLine(k, v, running: running, error: code))
                        if SpotifyProbe.aborts(v, running: running, error: code) {
                            self.abort(running ? "the workspace open failed (error \(code.map(String.init) ?? "none"))" : "Spotify is not running", code: 4)
                        }
                    }
                }
            }
            checkPlayer(k, v, after: 4)
        }
    }

    /// V1 and V3: today's script text (`LiveSpotifyBackend.source`, unchanged), run here so its error number shows.
    /// Off the main thread, after `keepFocus()`, as a real pick.
    private func sendScript(_ k: Int, _ v: SpotifyProbe.Variant) {
        guard let source = LiveSpotifyBackend.source(for: .playTrack(SpotifyProbe.probeURI)) else { return }
        guardian?.keepFocus()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var error: NSDictionary?
            _ = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let code = (error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let running = self.spotify() != nil
                    self.log.write(SpotifyProbe.pickLine(k, v, running: running, error: code))
                    if SpotifyProbe.aborts(v, running: running, error: code) { self.abort(code == -1743 ? "Automation consent denied (-1743)" : "Spotify is not running", code: 4) }
                }
            }
        }
        checkPlayer(k, v, after: 4)
    }

    /// Whether Spotify plays the probe track. The URI is compared inside the script (`playerCheckSource`); only a
    /// boolean comes back, and only it and the error number are logged.
    private func checkPlayer(_ k: Int, _ v: SpotifyProbe.Variant, after: TimeInterval) {
        let source = SpotifyProbe.playerCheckSource
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + after) { [weak self] in
            // Checked first: `tell application id` would start a closed Spotify.
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).isEmpty
            var plays = false
            var code: Int?
            func read() {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                code = (error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                plays = error == nil && (result?.booleanValue ?? false)
            }
            if running {
                read()
                // R8: a slow start is not a failed send: one more read at 8 s before it logs false.
                if !plays, code == nil, after < 8 {
                    Thread.sleep(forTimeInterval: 8 - after)
                    read()
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.log.write(SpotifyProbe.playerLine(k, plays: plays, error: code) + (running ? "" : "; Spotify is not running"))
                    guard SpotifyProbe.playerAborts(v, running: running, error: code, plays: plays) else { return }
                    let why = !running ? "Spotify is not running at the player check"
                        : code == -1743 ? "Automation consent denied (-1743)" : "the probe track does not play"
                    self.abort(why, code: 4)
                }
            }
        }
    }

    private func abort(_ why: String, code: Int32) -> Never {
        summary()
        log.write("row aborted: \(why)")
        log.flush()
        print("row aborted: \(why)")
        exit(code)
    }

    private func finish() -> Never {
        summary()
        log.write("probe end: front \(frontName()); space changes \(totalChanges); skipped \(skipped); on start Space \(onStartSpace); "
                  + "Spotify hidden \(spotify()?.isHidden ?? false)")
        log.flush()
        print("probe end: space changes \(totalChanges); log \(config.log.path)")
        exit(0)
    }

    /// `defaults read` (read-only) of one key; nil when it is unset. Never `defaults write`.
    private static func defaultsRead(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["read"] + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}

private extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
