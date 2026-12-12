import AppKit
import OSLog
import Combine

// MARK: - Model

struct SpotifyTrack: Equatable {
    var title: String
    var artist: String
    var artworkURL: URL?
    var isPlaying: Bool
    /// The track's `spotify url`, only when it is a valid `spotify:track:` URI (else nil).
    var uri: String? = nil
}

enum SpotifyState: Equatable {
    case notRunning, denied, stopped, track(SpotifyTrack)
}

extension SpotifyState {
    /// A short name for `DockPerf` lines.
    var perfName: String {
        switch self {
        case .notRunning: return "closed"
        case .denied: return "denied"
        case .stopped: return "stopped"
        case .track(let t): return t.isPlaying ? "playing" : "paused"
        }
    }
}

enum SpotifyCommand: Equatable { case playPause, play, pause, next, previous, stop, playTrack(String) }

protocol SpotifyBackend {
    func isRunning() -> Bool
    func fetch() -> SpotifyState          // blocking; called off the main thread
    func send(_ command: SpotifyCommand)  // blocking; called off the main thread
    /// Starts Spotify hidden in the background (no window, not in front). Only `SpotifyService.play` calls it.
    func launchHidden()
    /// Spotify is on this Mac (it can be started).
    func isInstalled() -> Bool
}

extension SpotifyBackend {
    func launchHidden() {}
    func isInstalled() -> Bool { true }
}

// MARK: - Live backend (Apple Events; launches Spotify only hidden, for a song from the card)

struct LiveSpotifyBackend: SpotifyBackend {
    static let bundleID = "com.spotify.client"
    static let delimiter = "\u{1F}"

    /// Runs one script: its text value and the error number (nil: no error).
    typealias ScriptRunner = (String) -> (value: String?, error: Int?)
    /// Seams for the tests (nil: the real Apple Event, process list and hidden launch). A test that sets them sends no
    /// real event and starts no app.
    var runScript: ScriptRunner? = nil
    var running: (() -> Bool)? = nil
    var launcher: (() -> Void)? = nil
    var installed: (() -> Bool)? = nil

    private func run(_ source: String) -> (value: String?, error: Int?) {
        if let runScript { return runScript(source) }
        var error: NSDictionary?
        let value = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
        return (value, (error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue)
    }

    func isRunning() -> Bool {
        if let running { return running() }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    /// The poll script. Constant: nothing from outside goes into it. The names are long on purpose: `st` is an
    /// AppleScript word (as in "1st"), and with it the script did not compile, so no song ever showed.
    static let fetchSource = """
    tell application id "\(bundleID)"
        set playerState to player state as text
        if playerState is "stopped" then return playerState
        set theTrack to current track
        set sep to (ASCII character 31)
        return playerState & sep & (name of theTrack) & sep & (artist of theTrack) & sep & (artwork url of theTrack) & sep & (spotify url of theTrack)
    end tell
    """

    func fetch() -> SpotifyState {
        guard isRunning() else { return .notRunning }
        let (result, code) = run(Self.fetchSource)
        if let code { return code == -1743 ? .denied : .stopped }
        return Self.parse(result)
    }

    static func parse(_ raw: String?) -> SpotifyState {
        guard let raw, !raw.isEmpty else { return .stopped }
        let parts = raw.components(separatedBy: delimiter)
        guard parts.count >= 3, parts[0] != "stopped" else { return .stopped }
        let art = parts.count > 3 ? URL(string: parts[3]) : nil
        let uri = parts.count > 4 && SpotifyTrackURI.isValid(parts[4]) ? parts[4] : nil
        return .track(SpotifyTrack(title: parts[1], artist: parts[2], artworkURL: art,
                                   isPlaying: parts[0].lowercased().contains("playing"), uri: uri))
    }

    /// The script for a command: constant text (only the bundle id goes in), never song or user text, except the one
    /// track URI of `playTrack`, checked again here: a value that is not exactly `spotify:track:` + 22 ASCII letters or
    /// digits builds no script (nil).
    /// Spotify has no stop command: stop is `pause`, then `player position` (read-write in its dictionary) back to 0.
    static func source(for command: SpotifyCommand) -> String? {
        switch command {
        case .playTrack(let uri):
            guard SpotifyTrackURI.isValid(uri) else { return nil }
            return "tell application id \"\(bundleID)\" to play track \"\(uri)\""
        case .playPause: return "tell application id \"\(bundleID)\" to playpause"
        case .play: return "tell application id \"\(bundleID)\" to play"
        case .pause: return "tell application id \"\(bundleID)\" to pause"
        case .next: return "tell application id \"\(bundleID)\" to next track"
        case .previous: return "tell application id \"\(bundleID)\" to previous track"
        case .stop:
            return """
            tell application id "\(bundleID)"
                pause
                set player position to 0
            end tell
            """
        }
    }

    func isInstalled() -> Bool {
        if let installed { return installed() }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil
    }

    /// `activates = false` and `hides = true`: Spotify starts with no window in front. Never in a test run.
    func launchHidden() {
        if let launcher { if !isRunning() { launcher() }; return }
        guard !LiveURLOpener.blocked, !isRunning(),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
    }

    func send(_ command: SpotifyCommand) {
        guard isRunning(), let source = Self.source(for: command) else { return }
        _ = run(source)
    }
}

// MARK: - Focus guard (a song from the mini player never brings Spotify to the front)

/// Spotify brings itself to the front when it gets `play track` (Merlin's script has no `activate`). The guard notes the
/// front app at the click and then LOOKS at the front app every `poll` seconds, on its own queue (not the main thread:
/// live, the main thread was up to 1.7 s late after a pick, and a repair queued there came that late). Whenever Spotify
/// is in front, it hides Spotify and gives the front back to the app in front before, again and again if Spotify comes
/// back (no repair count; `ceiling` bounds it). It runs at least `window` seconds after the last `play track` (seen live:
/// a cold Spotify came forward 3.2 s after the send, after the old 2 s guard had ended), then ends once Spotify has stayed
/// out of the front for `quiet` seconds. One front app per pick: a later send (the cold start's retry) never notes a new one.
/// After a give-back, a third app can take the front late (macOS fronts "the next app" after the hide): within
/// `reclaimWindow` the guard gives the front back once more, unless the user clicked or typed since the give-back.
/// Round 19 (S2): the user takes over. A click or key outside Merlin's own panels after the guard armed (a click on
/// another app, Cmd+Tab, a key press, a Dock click) ends the give-back part at once: from then on, Spotify in front is
/// only hidden (no `activate()`, no reclaim, no workspace open), so the app the user went to stays in front.
/// Round 19 step 9 (G): the hand-off. Spotify in front: the guard first asks the app in front before to come back
/// (`activate()`, then a workspace open if that app showed a window at the click), waits up to `handoffWait` each time for
/// Spotify to stop being the active app, and only then hides Spotify, and only when Spotify shows a window on this Space
/// (so macOS never picks "the next app", which can sit on a third Space). Spotify active on another Space is seen through
/// a fresh read of the active app (`SpotifyDesk.spotifyActive`), not only through its window on top: `frontmostApplication`
/// is refreshed by the main run loop, which is busy after a pick. The old order (hide, then activate) is the last resort,
/// after `maxHandoffTries` failed hand-offs that also lasted `lastResortAfter`, and the path after the user took over.
/// Cost: Spotify can show for a moment (one hand-off can take 2 x `handoffWait`), and a Spotify window that was open
/// behind other apps on this Space is hidden too.
enum SpotifyFocusGuard {
    /// What was true just before the command.
    struct Before: Equatable {
        /// The app in front (its process id), nil when none.
        let front: pid_t?
        /// Spotify itself was in front: nothing to give back.
        let spotifyWasFront: Bool
    }

    enum Repair: Equatable {
        case none
        /// Hide Spotify, then ask this app (the one in front before) to come back.
        case giveBack(to: pid_t?)
        /// A third app took the front just after a give-back (macOS fronts "the next app" late after the hide): ask the
        /// app in front before to come back again. Nothing is hidden.
        case reclaim(to: pid_t)
    }

    /// The app in front, as the guard sees it.
    enum Activated: Equatable {
        case spotify
        /// The app that was in front before the command (its own return after a give-back).
        case before
        /// Any other app.
        case other
    }

    /// The guard's times (shorter in the tests).
    struct Timing: Equatable {
        /// The guard runs at least this long after the last `play track`.
        var window: TimeInterval = 6
        /// After `window`, it ends once Spotify has been out of the front this long.
        var quiet: TimeInterval = 1.5
        /// It always ends this long after the last `play track` (never a long fight with the user).
        var ceiling: TimeInterval = 12
        /// How often it looks at the front app.
        var poll: TimeInterval = 0.02
        /// Spotify still in front this long after a give-back: give it back again.
        var repairGap: TimeInterval = 0.08
        /// A third app in front at most this long after a give-back is taken back from (seen live: WhatsApp at +0.53 s
        /// after Chrome got the front back at +0.28 s). Later, it counts as the user's own switch.
        var reclaimWindow: TimeInterval = 1
        /// The workspace open is tried this long after `activate()`, if the app in front before is still not in front.
        var fallbackDelay: TimeInterval = 0.08
        /// One hand-off step (after `activate()`, after the workspace open) waits at most this long for Spotify to stop
        /// being the active app.
        var handoffWait: TimeInterval = 0.1
        /// The last resort (hide first) needs Spotify in front this long after the first failed hand-off, as well as
        /// `maxHandoffTries` failed hand-offs (three quick fails can sit inside one Space-switch animation).
        var lastResortAfter: TimeInterval = 1
        static let live = Timing()
    }

    /// Failed hand-offs (Spotify still the active app) before the last resort can run (see `Timing.lastResortAfter`).
    static let maxHandoffTries = 3

    /// At most this many reclaims (third apps) for one pick. Spotify itself is always given back.
    static let maxReclaims = 3
    /// A click or key this much (or more) after a mark is the user's own (see `userActed`).
    static let inputSlack: TimeInterval = 0.05
    /// A click or key this long (or more) after the last `play track`, then Spotify in front: the user's own switch to
    /// Spotify; the guard ends. (A double click on a row is sooner.)
    static let userSwitchAfter: TimeInterval = 0.5

    /// The repair for the app now in front (`reclaims` done so far, `sinceRepair` since the last give-back, nil before the
    /// first). Spotify is always given back. A real click or key since the last give-back (`userInput`) stops a reclaim.
    /// `tookOver` (Round 19, S2): the user clicked or typed outside Merlin since the guard armed: Spotify is only hidden
    /// (`.giveBack(to: nil)`) and a third app is never taken back from.
    static func step(_ before: Before, activated: Activated, sinceRepair: TimeInterval?, userInput: Bool,
                     reclaims: Int, tookOver: Bool = false, timing: Timing = .live) -> Repair {
        guard !before.spotifyWasFront else { return .none }
        switch activated {
        case .spotify:
            return .giveBack(to: tookOver ? nil : before.front)
        case .before:
            return .none
        case .other:
            guard !tookOver, reclaims < maxReclaims, !userInput, let pid = before.front, let since = sinceRepair,
                  since >= 0, since <= timing.reclaimWindow else { return .none }
            return .reclaim(to: pid)
        }
    }

    /// The repair for an app that just came to the front (the first one after arming, no input).
    static func repair(_ before: Before, activatedIsSpotify: Bool) -> Repair {
        step(before, activated: activatedIsSpotify ? .spotify : .other, sinceRepair: nil, userInput: false, reclaims: 0)
    }

    /// The guard ends: `sinceSend` seconds after the last `play track` (or after arming for a cold start, with `extra`
    /// seconds more for the launch), with Spotify out of the front for `spotifyOutFor` seconds.
    static func shouldEnd(sinceSend: TimeInterval, extra: TimeInterval = 0, spotifyOutFor: TimeInterval,
                          timing: Timing = .live) -> Bool {
        sinceSend >= timing.ceiling + extra || (sinceSend >= timing.window + extra && spotifyOutFor >= timing.quiet)
    }

    /// The user clicked or typed after a moment `sinceMark` seconds ago: the newest click or key (`lastInputAgo` seconds
    /// ago) is newer than it.
    static func userActed(sinceMark: TimeInterval, lastInputAgo: TimeInterval) -> Bool {
        lastInputAgo + inputSlack < sinceMark
    }

    /// Round 19 (S2): the user took over: the newest click or key came after the guard armed (`sinceArm` seconds ago;
    /// the pick's own click is older) and did not go to Merlin's own panels (`inputIsOwn`: a second click on the mini
    /// player, a new pick).
    static func userTookOver(sinceArm: TimeInterval, lastInputAgo: TimeInterval, inputIsOwn: Bool) -> Bool {
        userActed(sinceMark: sinceArm, lastInputAgo: lastInputAgo) && !inputIsOwn
    }

    /// After `activate()` the app in front before is still not in front: open it through the workspace (works from a
    /// background app) only when it shows a window (so a reopen makes no new Finder or browser window), the guard is
    /// still on and the user did nothing.
    static func shouldOpen(frontIsBefore: Bool, beforeHasWindow: Bool, stillGuarding: Bool, userInput: Bool) -> Bool {
        !frontIsBefore && beforeHasWindow && stillGuarding && !userInput
    }
}

/// Watches one command's focus (a fake in the tests: nothing here touches a real app there).
protocol SpotifyFocusKeeping: AnyObject {
    /// Called on the main thread just before `play track` is sent: guard until `window` seconds after it.
    func keepFocus()
    /// Guard for `seconds` (a cold start of Spotify for a song). A call while the guard is on keeps the first front app
    /// and only moves the end.
    func keepFocus(for seconds: TimeInterval)
    /// The guard stops now ("Open Spotify": the user wants Spotify in front).
    func release()
}

extension SpotifyFocusKeeping {
    func keepFocus(for seconds: TimeInterval) { keepFocus() }
    func release() {}
}

/// What the guard reads and does on the Mac. `live` is the real one; the tests pass a fake desk.
struct SpotifyDesk {
    struct App: Equatable {
        var pid: pid_t
        var name: String
        var isSpotify: Bool
    }
    /// The app in front now. Called off the main thread.
    var front: () -> App?
    /// Hides Spotify; the result of `hide()` (false: Spotify was not running or said no).
    var hideSpotify: () -> Bool
    /// `activate()` on that app; its result.
    var activate: (pid_t) -> Bool
    /// Opens that app through the workspace (front). False: no such app.
    var reopen: (pid_t) -> Bool
    /// That app shows a normal window on screen.
    var hasWindow: (pid_t) -> Bool
    /// Seconds since the newest click or key.
    var lastInputAgo: () -> TimeInterval
    /// The front app noted at the click (nil: `front`). Live: `frontmostApplication` only (read on the main thread, fresh
    /// there): a Spotify window on top behind another app in front must not count as "Spotify was in front".
    var baseline: (() -> App?)? = nil
    /// Round 19 (S2): the newest click or key went to Merlin's own panels (not to another app). Called off the main thread.
    var inputIsOwn: () -> Bool = { false }
    /// Round 19 step 9 (G): Spotify shows a normal window on this Space (not hidden). Only then is it hidden.
    var spotifyShows: () -> Bool = { true }
    /// Round 19 step 9 (G): is Spotify the active app now? A fresh read off the main thread (live: the Accessibility
    /// focused app); `.unknown` when it cannot be read.
    var spotifyActive: () -> Active = { .unknown }

    enum Active: Equatable {
        case spotify(pid_t)
        case other
        case unknown
    }

    static let live = SpotifyDesk(
        front: {
            let spotify = NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).first
            // `frontmostApplication` can be stale off the main thread; Spotify's window on top of the others counts too.
            if let spotify, topWindowOwner() == spotify.processIdentifier {
                return App(pid: spotify.processIdentifier, name: "Spotify", isSpotify: true)
            }
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return App(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "?",
                       isSpotify: app.bundleIdentifier == LiveSpotifyBackend.bundleID)
        },
        hideSpotify: {
            NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).first?.hide() ?? false
        },
        activate: { pid in NSRunningApplication(processIdentifier: pid)?.activate() ?? false },
        reopen: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, let url = app.bundleURL else { return false }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            config.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
            return true
        },
        hasWindow: { pid in showsWindow(pid) },
        lastInputAgo: {
            let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
            return types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
        },
        baseline: {
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return App(pid: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "?",
                       isSpotify: app.bundleIdentifier == LiveSpotifyBackend.bundleID)
        },
        inputIsOwn: { SpotifyDesk.liveInputIsOwn() },
        spotifyShows: {
            guard let spotify = NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).first,
                  !spotify.isHidden else { return false }
            return showsWindow(spotify.processIdentifier) // fresh: a hidden Spotify has no window on screen
        },
        spotifyActive: {
            guard let spotify = NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).first else {
                return .other
            }
            guard let pid = focusedAppPid() else { return .unknown }
            return pid == spotify.processIdentifier ? .spotify(pid) : .other
        })

    /// That app shows a normal (layer 0) window on this Space (window owner and layer only; no titles).
    static func showsWindow(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }

    /// Round 19 step 9 (G): the process id of the app with the keyboard focus, from the Accessibility system-wide element
    /// (a call to the system, not a value that Merlin's main run loop refreshes). nil without the Accessibility permission.
    static func focusedAppPid() -> pid_t? {
        guard AXIsProcessTrusted() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(value as! AXUIElement, &pid) == .success && pid > 0 ? pid : nil
    }

    /// Round 19 (S2): the newest click or key went to Merlin itself. A key: Merlin is the app in front (keys go to the
    /// front app's key window). A click: the top window under the pointer is Merlin's (window owner, layer and bounds
    /// only; no titles, no permission; a see-through or screen-sized window is skipped). No main thread.
    static func liveInputIsOwn() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        let clicks: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let click = clicks.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
        let key = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if key < click { return NSWorkspace.shared.frontmostApplication?.processIdentifier == me }
        guard let at = CGEvent(source: nil)?.location else { return false }
        let screen = CGDisplayBounds(CGMainDisplayID())
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary), rect.contains(at) else { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { continue }
            if rect.width >= screen.width * 0.9 && rect.height >= screen.height * 0.9 { continue }
            return (w[kCGWindowOwnerPID as String] as? pid_t) == me
        }
        return false
    }

    /// The owner of the top normal window on screen (window owner and layer only; no titles, no permission needed).
    static func topWindowOwner() -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.first { ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowOwnerPID as String] as? pid_t
    }
}

/// The focus log: app NAMES and times around each pick (no song, no title), in the app's own folder
/// (Application Support/Merlin/spotify-focus.log). At `cap` bytes it moves to `spotify-focus.log.1` (one old file kept).
final class SpotifyFocusLog {
    static let cap = 32 * 1024
    /// `MERLIN_FOCUS_LOG` writes elsewhere (the probe).
    static let live: SpotifyFocusLog = {
        if let path = ProcessInfo.processInfo.environment["MERLIN_FOCUS_LOG"], !path.isEmpty {
            return SpotifyFocusLog(url: URL(fileURLWithPath: path))
        }
        return SpotifyFocusLog(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Merlin", isDirectory: true).appendingPathComponent("spotify-focus.log"))
    }()

    let url: URL
    let cap: Int
    private let queue = DispatchQueue(label: "merlin.spotify.focuslog", qos: .utility)
    init(url: URL, cap: Int = SpotifyFocusLog.cap) { self.url = url; self.cap = cap }

    func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let url = url, cap = cap
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data("\(stamp) \(line)\n".utf8)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size + data.count > cap {
                let old = url.appendingPathExtension("1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// Waits for the lines so far (tests, probe).
    func flush() { queue.sync {} }
}

/// The live guard: a timer on its own queue looks at the front app every `timing.poll` seconds while a pick is guarded.
final class LiveSpotifyFocus: SpotifyFocusKeeping {
    static let logger = Logger(subsystem: "com.kien.merlin", category: "spotify")
    let desk: SpotifyDesk
    let timing: SpotifyFocusGuard.Timing
    let log: SpotifyFocusLog?
    private let queue = DispatchQueue(label: "merlin.spotify.focus", qos: .userInteractive)
    /// hide() and activate() run here, not on `queue`: live, they waited for a stalled main thread (a tick 990 ms late),
    /// and the guard must keep looking meanwhile.
    private let actions = DispatchQueue(label: "merlin.spotify.focus.actions", qos: .userInteractive)
    private var acting = false
    /// Round 19 (S2): the user took over (`SpotifyFocusGuard.userTookOver`). Read on `actions` too, just before an
    /// `activate()`, so a give-back already queued never fires after the user's click.
    private let overLock = NSLock()
    private var over = false
    private var tookOver: Bool {
        get { overLock.lock(); defer { overLock.unlock() }; return over }
        set { overLock.lock(); over = newValue; overLock.unlock() }
    }
    /// Round 19 step 9 (G): the generation of the guard that is on (nil: off; `end()` clears it). Read on `actions`, so a
    /// hand-off after "Open Spotify" (`release()`) neither opens the app in front before nor hides Spotify.
    private var onGen: Int?
    private func stillGuarding(_ gen: Int) -> Bool { overLock.lock(); defer { overLock.unlock() }; return onGen == gen }
    private func setOn(_ gen: Int?) { overLock.lock(); onGen = gen; overLock.unlock() }

    // Only on `queue`.
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private var before: SpotifyFocusGuard.Before?
    private var beforeName = "none"
    private var armedAt = Date()
    private var sendAt = Date()
    private var extra: TimeInterval = 0
    private var lastFront: pid_t?
    private var lastRepairAt: Date?
    private var reclaims = 0
    private var repairs = 0
    private var spotifyOutSince: Date?
    private var spotifyIn: Date?
    private var spotifyTotal: TimeInterval = 0
    private var spotifyLongest: TimeInterval = 0
    private var lastTick: Date?
    private var maxLate: TimeInterval = 0
    /// Round 19 step 9 (G): one number per guard (a late hand-off of an ended guard changes nothing in the next one).
    private var generation = 0
    /// The app in front before showed a window at the click (noted on the start Space, before any jump).
    private var beforeHadWindow = false
    /// Hand-offs in a row that left Spotify the active app, and when the first of them started.
    private var handoffFails = 0
    private var failSince: Date?

    init(desk: SpotifyDesk = .live, timing: SpotifyFocusGuard.Timing = .live, log: SpotifyFocusLog? = .live) {
        self.desk = desk
        self.timing = timing
        self.log = log
    }

    /// The guard is on (tests).
    var isGuarding: Bool { queue.sync { timer != nil } }

    func keepFocus() { queue.sync { arm(extra: 0) } }

    func keepFocus(for seconds: TimeInterval) { queue.sync { arm(extra: max(0, seconds - timing.window)) } }

    func release() {
        queue.sync {
            guard timer != nil else { return }
            write("released (Open Spotify)")
            end()
        }
    }

    private func write(_ line: String) { log?.write(line) }
    private func t(_ d: Date = Date()) -> String { String(format: "+%.2f s", d.timeIntervalSince(armedAt)) }

    private func arm(extra: TimeInterval) {
        let now = Date()
        sendAt = now
        self.extra = extra
        guard timer == nil else {
            write("\(t(now)): play track again; the front before stays \(beforeName)")
            return
        }
        // A new guard: note the front app now (once per pick).
        let front = (desk.baseline ?? desk.front)()
        before = SpotifyFocusGuard.Before(front: front?.pid, spotifyWasFront: front?.isSpotify == true)
        beforeName = front?.name ?? "none"
        armedAt = now
        lastFront = front?.pid
        lastRepairAt = nil
        tookOver = false
        beforeHadWindow = front.map { !$0.isSpotify && desk.hasWindow($0.pid) } ?? false
        handoffFails = 0; failSince = nil
        generation += 1
        setOn(generation)
        reclaims = 0; repairs = 0
        spotifyOutSince = front?.isSpotify == true ? nil : now
        spotifyIn = front?.isSpotify == true ? now : nil
        spotifyTotal = 0; spotifyLongest = 0
        lastTick = nil; maxLate = 0
        write("armed; front before: \(beforeName)")
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                         reason: "Spotify focus guard")
        let source = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        source.schedule(deadline: .now(), repeating: timing.poll, leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    private func tick() {
        guard let before else { return }
        let now = Date()
        if let lastTick { maxLate = max(maxLate, now.timeIntervalSince(lastTick) - timing.poll) }
        lastTick = now
        var app = desk.front()
        // Round 19 step 9 (G): Spotify active on another Space has no window on screen here yet, and `frontmostApplication`
        // waits for the main run loop (busy after a pick): the fresh read sees it before macOS moves the Space.
        if app?.isSpotify != true, case .spotify(let pid) = desk.spotifyActive() {
            app = SpotifyDesk.App(pid: pid, name: "Spotify", isSpotify: true)
        }
        let isSpotify = app?.isSpotify == true
        if isSpotify {
            if spotifyIn == nil { spotifyIn = now }
            spotifyOutSince = nil
        } else {
            if let since = spotifyIn {
                let run = now.timeIntervalSince(since)
                spotifyTotal += run; spotifyLongest = max(spotifyLongest, run)
                spotifyIn = nil
            }
            if spotifyOutSince == nil { spotifyOutSince = now }
        }
        let changed = app?.pid != lastFront
        lastFront = app?.pid
        if changed { write("\(t(now)): front \(app?.name ?? "none")") }
        // Round 19 (S2): a click or key outside Merlin since arming ends the give-back part (latched for this pick).
        if !tookOver, !before.spotifyWasFront,
           SpotifyFocusGuard.userActed(sinceMark: now.timeIntervalSince(armedAt), lastInputAgo: desk.lastInputAgo()),
           SpotifyFocusGuard.userTookOver(sinceArm: now.timeIntervalSince(armedAt), lastInputAgo: desk.lastInputAgo(),
                                          inputIsOwn: desk.inputIsOwn()) {
            tookOver = true
            write("\(t(now)): a click or key outside Merlin; no more give-backs, Spotify is only hidden")
        }

        if isSpotify, !before.spotifyWasFront {
            // The user's own switch to Spotify (a click or key well after the send), once the minimum window is over (a
            // user who keeps typing in the front app must not switch the guard off before a late jump): the guard ends.
            let sinceSend = now.timeIntervalSince(sendAt)
            if sinceSend >= timing.window + extra,
               SpotifyFocusGuard.userActed(sinceMark: sinceSend - SpotifyFocusGuard.userSwitchAfter, lastInputAgo: desk.lastInputAgo()) {
                write("\(t(now)): Spotify in front after a click or key; the user's own switch, guard ends")
                end()
                return
            }
            if let last = lastRepairAt, now.timeIntervalSince(last) < timing.repairGap { return }
            giveBack(at: now)
        } else if changed, let app, !isSpotify {
            let kind: SpotifyFocusGuard.Activated = app.pid == before.front ? .before : .other
            let input = kind == .other && lastRepairAt.map { SpotifyFocusGuard.userActed(sinceMark: now.timeIntervalSince($0),
                                                                                       lastInputAgo: desk.lastInputAgo()) } == true
            let repair = SpotifyFocusGuard.step(before, activated: kind, sinceRepair: lastRepairAt.map { now.timeIntervalSince($0) },
                                                userInput: input, reclaims: reclaims, tookOver: tookOver, timing: timing)
            if case .reclaim(let pid) = repair, !acting {
                reclaims += 1
                acting = true
                let desk = desk, name = beforeName, line = "\(t(now)): \(app.name) took the front right after the give-back"
                actions.async { [weak self] in
                    let skip = self?.tookOver ?? true
                    let ok = skip ? nil : desk.activate(pid)
                    self?.queue.async {
                        guard let self else { return }
                        self.acting = false
                        self.write(line + (ok.map { "; activate \(name) -> \($0)" } ?? "; the user took over, no activate"))
                        if ok != nil, self.timer != nil { self.fallback(to: pid) }
                    }
                }
            }
        }

        let outFor = spotifyOutSince.map { now.timeIntervalSince($0) } ?? 0
        if SpotifyFocusGuard.shouldEnd(sinceSend: now.timeIntervalSince(sendAt), extra: extra, spotifyOutFor: outFor, timing: timing) {
            end()
        }
    }

    private func giveBack(at now: Date) {
        guard let before, !acting else { return } // one give-back at a time (the last one may wait for the main thread)
        // Round 19 (S2): after the user took over, Spotify is only hidden (`step` gives back to nil).
        guard case .giveBack(let target) = SpotifyFocusGuard.step(before, activated: .spotify, sinceRepair: nil, userInput: false,
                                                                  reclaims: 0, tookOver: tookOver, timing: timing) else { return }
        repairs += 1
        lastRepairAt = now
        acting = true
        let desk = desk, name = beforeName, stamp = t(now), gen = generation, wait = timing.handoffWait
        let hadWindow = beforeHadWindow
        // The old order (hide first) only after the user took over (target nil), or as the last resort: Spotify stayed the
        // active app through `maxHandoffTries` hand-offs AND for `lastResortAfter` seconds since the first of them.
        let lastResort = handoffFails >= SpotifyFocusGuard.maxHandoffTries
            && failSince.map { now.timeIntervalSince($0) >= timing.lastResortAfter } == true
        guard let pid = target, !lastResort else {
            actions.async { [weak self] in
                let hid = (self?.stillGuarding(gen) ?? false) && desk.spotifyShows() ? desk.hideSpotify() : false
                let pid = (self?.tookOver ?? true) ? nil : target
                let ok = pid.map { desk.activate($0) }
                let took = String(format: "%.0f ms", Date().timeIntervalSince(now) * 1000)
                self?.queue.async {
                    guard let self else { return }
                    self.write("\(stamp): Spotify in front; " + (lastResort ? "last resort; " : "") + "hide -> \(hid)"
                               + (ok.map { ", activate \(name) -> \($0)" } ?? "") + " (\(took))")
                    guard self.generation == gen else { return }
                    self.acting = false
                    self.lastRepairAt = Date()
                    self.handoffFails = 0; self.failSince = nil
                    if let pid, self.timer != nil { self.fallback(to: pid) }
                }
            }
            if repairs == 1 { Self.logger.notice("spotify focus: Spotify came to the front after play track; hidden") }
            return
        }
        actions.async { [weak self] in
            // The hand-off: the app in front before first. `tookOver` is read fresh before each step (a click during the
            // hand-off stops it).
            let mark = Date()
            let ok: Bool? = (self?.tookOver ?? true) ? nil : desk.activate(pid)
            var out: Bool
            if ok == nil {
                out = Self.isOut(desk)
            } else if ok == true, !hadWindow, desk.spotifyActive() == .unknown {
                // No window of the app in front before (Finder with no window, a menu-bar app): Spotify's window can stay
                // the top one, so with no fresh read of the active app the hide follows at once (Spotify is not active).
                out = true
            } else {
                out = Self.waitOut(desk, wait)
            }
            var opened: Bool?
            if !out {
                let input = (self?.tookOver ?? true)
                    || SpotifyFocusGuard.userActed(sinceMark: Date().timeIntervalSince(mark), lastInputAgo: desk.lastInputAgo())
                if SpotifyFocusGuard.shouldOpen(frontIsBefore: false, beforeHasWindow: hadWindow,
                                                stillGuarding: self?.stillGuarding(gen) ?? false, userInput: input) {
                    opened = desk.reopen(pid)
                    out = Self.waitOut(desk, wait)
                }
            }
            // Spotify is hidden only once it is not the active app (macOS picks no next app), only while the guard is on,
            // and only when it shows a window on this Space (an already hidden Spotify, or one on its own Space, is left).
            let hid = out && (self?.stillGuarding(gen) ?? false) && desk.spotifyShows() ? desk.hideSpotify() : false
            let took = String(format: "%.0f ms", Date().timeIntervalSince(now) * 1000)
            self?.queue.async {
                guard let self else { return }
                self.write("\(stamp): Spotify in front; activate \(name) -> " + (ok.map { "\($0)" } ?? "skipped (the user took over)")
                           + (opened.map { ", open through the workspace -> \($0)" } ?? "") + ", out \(out), hide -> \(hid) (\(took))")
                guard self.generation == gen else { return }
                self.acting = false
                self.lastRepairAt = Date() // the next try waits `repairGap` after this hand-off ended
                if out {
                    self.handoffFails = 0; self.failSince = nil
                } else {
                    self.handoffFails += 1
                    if self.failSince == nil { self.failSince = now }
                }
            }
        }
        if repairs == 1 { Self.logger.notice("spotify focus: Spotify came to the front after play track; front handed back") }
    }

    /// Spotify is not the active app: the fresh read when there is one, else Spotify does not own the top window.
    static func isOut(_ desk: SpotifyDesk) -> Bool {
        switch desk.spotifyActive() {
        case .spotify: return false
        case .other: return true
        case .unknown: return desk.front()?.isSpotify != true
        }
    }

    /// Polls `isOut` every 10 ms for at most `limit` seconds; the last result.
    static func waitOut(_ desk: SpotifyDesk, _ limit: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(limit)
        while !isOut(desk) {
            if Date() >= end { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    /// If the app in front before is still not in front a moment after `activate()`, open it through the workspace.
    private func fallback(to pid: pid_t) {
        let asked = Date()
        queue.asyncAfter(deadline: .now() + timing.fallbackDelay) { [weak self] in
            guard let self else { return }
            let frontIsBefore = self.desk.front()?.pid == pid
            // The window note from the click: after a Space move the app in front before has no window on screen here.
            let open = SpotifyFocusGuard.shouldOpen(frontIsBefore: frontIsBefore, beforeHasWindow: self.beforeHadWindow,
                                                    stillGuarding: self.timer != nil,
                                                    userInput: self.tookOver || SpotifyFocusGuard.userActed(sinceMark: Date().timeIntervalSince(asked),
                                                                                           lastInputAgo: self.desk.lastInputAgo()))
            guard open, !self.acting else { return }
            self.acting = true
            let desk = self.desk, line = "\(self.t()): activate() was not enough; open \(self.beforeName) through the workspace"
            self.actions.async { [weak self] in
                let fired = (self?.tookOver ?? true) ? false : desk.reopen(pid)
                self?.queue.async { self?.acting = false; self?.write(line + " -> \(fired)") }
            }
        }
    }

    private func end() {
        let now = Date()
        if let since = spotifyIn {
            let run = now.timeIntervalSince(since)
            spotifyTotal += run; spotifyLongest = max(spotifyLongest, run)
            spotifyIn = nil
        }
        timer?.cancel()
        timer = nil
        setOn(nil)
        acting = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        write(String(format: "ended %@: front %@; Spotify in front %.0f ms (longest %.0f ms); give-backs %d, reclaims %d; latest tick %.0f ms late",
                     t(now), desk.front()?.name ?? "none", spotifyTotal * 1000, spotifyLongest * 1000, repairs, reclaims, maxLate * 1000))
        before = nil
    }

    /// `Merlin --spotifyfocusprobe <seconds>` (Round 19 S3): the Space probe in SpotifyProbe.swift. It refuses (exit 2)
    /// unless MERLIN_FOCUS_LOG names a scratch log, sends only when MERLIN_PROBE_SEND names a variant, computes its own
    /// end time (at least `seconds`), and writes only to that log. The owner starts it from Terminal; no test runs it.
    @MainActor static func runProbe(seconds: TimeInterval) -> Never {
        SpotifyProbe.run(seconds: seconds)
    }
}

// MARK: - Cover loading

protocol DockImageLoader { func load(_ url: URL, completion: @escaping (NSImage?) -> Void) }

struct LiveDockImageLoader: DockImageLoader {
    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return ["scdn.co", "spotifycdn.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func load(_ url: URL, completion: @escaping (NSImage?) -> Void) {
        guard Self.isAllowed(url) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let image = data.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async { completion(image) }
        }.resume()
    }
}

// MARK: - Palette

struct DockPalette: Equatable {
    var base: NSColor
    var rim: NSColor
    var accent: NSColor
    var accent2: NSColor
    var ink: NSColor

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    // Pure colour helpers for the glass drawing (no state).
    /// The base lifted toward white (the disc's lit top-left).
    var baseLight: NSColor { (base.usingColorSpace(.sRGB) ?? base).blended(withFraction: 0.22, of: .white) ?? base }
    /// The base pushed toward black (item wells, card glass, shadows).
    var baseDark: NSColor { (base.usingColorSpace(.sRGB) ?? base).blended(withFraction: 0.55, of: .black) ?? base }
    /// A light tint of the rim (rim lights and hairlines).
    var rimTint: NSColor { (rim.usingColorSpace(.sRGB) ?? rim).blended(withFraction: 0.6, of: .white) ?? rim }
    /// Text on an accent fill: black or white, whichever contrasts more with `accent` (always at least about 4.58:1).
    var onAccent: NSColor { Self.onFill(accent) }

    static func onFill(_ fill: NSColor) -> NSColor {
        let black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        return contrast(black, fill) >= contrast(white, fill) ? black : white
    }

    /// The default (no song; 2026-11-26): 60 % light grey (`rim`: the rims, the ring's light and the glass lines),
    /// 30 % dark charcoal (`base`: the wells and fills), 10 % electric cyan #00E5FF (`accent`: the ring line, the strings,
    /// the play button, an open item). `accent2` is a mid grey (the stop button, the breathing dot). No orange.
    static let standard = DockPalette(base: rgb(0x232529), rim: rgb(0xC9CED4), accent: rgb(0x00E5FF),
                                      accent2: rgb(0x8C939B), ink: rgb(0xF4F5F2))
    /// The electric cyan: the default accent everywhere in Merlin.
    static let cyan = rgb(0x00E5FF)

    // WCAG relative luminance and contrast ratio.
    private static func luminance(_ c: NSColor) -> CGFloat {
        let s = c.usingColorSpace(.sRGB) ?? c
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(s.redComponent) + 0.7152 * lin(s.greenComponent) + 0.0722 * lin(s.blueComponent)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func hsb(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat) -> NSColor {
        var x = h.truncatingRemainder(dividingBy: 1)
        if x < 0 { x += 1 }
        return NSColor(hue: x, saturation: s, brightness: b, alpha: 1)
    }

    // MARK: Guards (pure; the tests read the same numbers)

    /// Two accents count as different when their hues are at least this far apart (0...0.5 of the circle, 0.08 = 29 degrees)...
    static let minHueGap: CGFloat = 0.08
    /// ...or, when either is nearly grey, when their contrast ratio is at least this.
    static let minToneContrast: CGFloat = 1.6
    /// The ink on the flat path's solid base, and the text on an accent fill, keep at least this. (On the glass the system
    /// picks the text colour; that is checked only on a real screen.)
    static let minInkContrast: CGFloat = 4.5

    /// The hue distance of two colours on the circle (0 same, 0.5 opposite).
    static func hueGap(_ a: NSColor, _ b: NSColor) -> CGFloat {
        var ha: CGFloat = 0, hb: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, al: CGFloat = 0
        (a.usingColorSpace(.sRGB) ?? a).getHue(&ha, saturation: &s, brightness: &v, alpha: &al)
        (b.usingColorSpace(.sRGB) ?? b).getHue(&hb, saturation: &s, brightness: &v, alpha: &al)
        let d = abs(ha - hb)
        return min(d, 1 - d)
    }

    private static func saturation(_ c: NSColor) -> CGFloat {
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, al: CGFloat = 0
        (c.usingColorSpace(.sRGB) ?? c).getHue(&h, saturation: &s, brightness: &v, alpha: &al)
        return s
    }

    /// Whether accent and accent2 look different: a clear hue gap between two coloured accents, else a clear tone gap.
    static func accentsDiffer(_ a: NSColor, _ b: NSColor) -> Bool {
        if saturation(a) >= 0.25 && saturation(b) >= 0.25 && hueGap(a, b) >= minHueGap { return true }
        return contrast(a, b) >= minToneContrast
    }

    /// The second accent: `wanted`, moved around the hue circle (then in tone) until it differs from `accent`.
    private static func distinct(_ wanted: NSColor, from accent: NSColor, on base: NSColor, hue: CGFloat, sat: CGFloat) -> NSColor {
        if accentsDiffer(accent, wanted) { return wanted }
        for step: CGFloat in [0.12, -0.12, 0.18, -0.18, 0.25, -0.25] {
            let c = ensure(hsb(hue + step, max(0.55, sat), 0.9), on: base, ratio: 3)
            if accentsDiffer(accent, c) { return c }
        }
        for c in [ensure(hsb(hue, max(0.5, sat), 0.55), on: base, ratio: 3), hsb(hue, 0.1, 0.98)] where accentsDiffer(accent, c) {
            return c
        }
        return wanted
    }

    /// Lightens a colour until it reaches `ratio` against `base`.
    private static func ensure(_ c: NSColor, on base: NSColor, ratio: CGFloat) -> NSColor {
        var color = (c.usingColorSpace(.sRGB) ?? c)
        var n = 0
        while contrast(color, base) < ratio && n < 40 {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            color = NSColor(hue: h, saturation: max(0, s - 0.02), brightness: min(1, b + 0.03), alpha: 1)
            n += 1
        }
        return color
    }

    static func from(image: NSImage) -> DockPalette {
        let side = 24
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = ctx.data else { return .standard }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        let px = data.bindMemory(to: UInt8.self, capacity: side * side * 4)

        let buckets = 12
        var weight = [CGFloat](repeating: 0, count: buckets)
        var sx = [CGFloat](repeating: 0, count: buckets), sy = sx
        var satSum = [CGFloat](repeating: 0, count: buckets)
        for i in 0..<(side * side) {
            let a = CGFloat(px[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            let c = NSColor(srgbRed: CGFloat(px[i * 4]) / 255 / a, green: CGFloat(px[i * 4 + 1]) / 255 / a,
                            blue: CGFloat(px[i * 4 + 2]) / 255 / a, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &b, alpha: &al)
            guard s > 0.25, b > 0.2 else { continue }
            let k = min(buckets - 1, Int(h * CGFloat(buckets)))
            let w = s * b
            weight[k] += w
            sx[k] += cos(h * 2 * .pi) * w; sy[k] += sin(h * 2 * .pi) * w
            satSum[k] += s * w
        }
        func hue(_ k: Int) -> CGFloat {
            var h = atan2(sy[k], sx[k]) / (2 * .pi)
            if h < 0 { h += 1 }
            return h
        }
        guard let top = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[top] > 0.5 else {
            // Grey cover: neutral dark palette.
            let ink = hsb(0, 0, 0.97)
            let base = hsb(0, 0, 0.15)
            let accent = ensure(hsb(0, 0, 0.82), on: base, ratio: 3)
            let accent2 = distinct(ensure(hsb(0, 0, 0.55), on: base, ratio: 3), from: accent, on: base, hue: 0, sat: 0)
            return DockPalette(base: base, rim: hsb(0, 0, 0.6), accent: accent, accent2: accent2, ink: ink)
        }
        let h1 = hue(top)
        let s1 = min(1, max(0.55, satSum[top] / weight[top]))
        // Second hue: at least two buckets (60 degrees) away and reasonably present.
        var second: Int?
        for k in weight.indices {
            let d = min(abs(k - top), buckets - abs(k - top))
            if d >= 2 && weight[k] > weight[top] * 0.15 && (second == nil || weight[k] > weight[second!]) { second = k }
        }
        let h2 = second.map(hue) ?? (h1 + 0.12)

        // The same 60-30-10 as `standard`, from the cover: a light grey with a touch of the cover's hue (60 %), a
        // charcoal with a little more of it (30 %), and the cover's dominant colour as the accent (10 %).
        let ink = hsb(h1, 0.04, 0.98)
        let base = hsb(h1, min(0.35, s1 * 0.4), 0.17)
        let rim = ensure(hsb(h1, 0.14, 0.86), on: base, ratio: 3)
        // The accent is light enough to read on the dark base (4.5:1, so a deep crimson cover still gives a visible line).
        let accent = ensure(hsb(h1, s1, 0.9), on: base, ratio: 4.5)
        // One accent per cover: the second colour is a neutral grey with a touch of the same hue (no second hue).
        _ = h2
        // Tone only, never another hue: the darkest near-grey that still reads on the base (3:1) and stays 1.6:1 from
        // the accent; lighter if the accent is dark.
        var accent2 = hsb(h1, 0.06, 0.6)
        for b in stride(from: 0.62, through: 0.98, by: 0.02) {
            let g = hsb(h1, 0.06, CGFloat(b))
            if contrast(g, base) >= 3 { accent2 = g; break }
        }
        if contrast(accent, accent2) < minToneContrast {
            for b in stride(from: 0.98, through: 0.6, by: -0.02) {
                let g = hsb(h1, 0.06, CGFloat(b))
                if contrast(g, base) >= 3 && contrast(accent, g) >= minToneContrast { accent2 = g; break }
            }
        }
        return DockPalette(base: base, rim: rim, accent: accent, accent2: accent2, ink: ink)
    }
}

// MARK: - Service

final class SpotifyService: ObservableObject {
    static let shared = SpotifyService(focus: LiveSpotifyFocus())
    static let notificationName = Notification.Name("com.spotify.client.PlaybackStateChanged")

    @Published private(set) var state: SpotifyState = .notRunning
    @Published private(set) var cover: NSImage?
    @Published private(set) var palette: DockPalette = .standard

    private let backend: SpotifyBackend
    private let loader: DockImageLoader
    /// Gives the front back after a song starts (nil: no guard; only the shared live service has one).
    private let focus: SpotifyFocusKeeping?
    private let queue = DispatchQueue(label: "merlin.spotify", qos: .userInitiated)
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var coverURL: URL?
    private var coverPalette: DockPalette?
    /// The beat behind the strings round the record (one for the disc and the mini window).
    let beat: SpotifyBeat
    /// The dock shows (between `start` and `stop`).
    private(set) var shown = false
    private var motionObserver: NSObjectProtocol?

    init(backend: SpotifyBackend = LiveSpotifyBackend(), loader: DockImageLoader = LiveDockImageLoader(),
         beat: SpotifyBeat = SpotifyBeat(), focus: SpotifyFocusKeeping? = nil) {
        self.backend = backend
        self.loader = loader
        self.focus = focus
        self.beat = beat
    }

    func start() {
        shown = true
        updateBeat()
        if motionObserver == nil {
            motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.updateBeat() // Reduce Motion on: the tap stops; off: it may start
            }
        }
        refresh()
        if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(
                forName: Self.notificationName, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
        motionObserver = nil
        shown = false
        updateBeat()
    }

    /// The beat listens only while the dock shows, Spotify runs and a song plays (and motion is on).
    private func updateBeat() {
        var playing = false, paused = false, song: String?
        if case .track(let t) = state {
            playing = t.isPlaying
            paused = !t.isPlaying
            song = t.uri ?? (t.title + "\u{1F}" + t.artist)
        }
        beat.update(shown: shown, running: state != .notRunning, playing: playing, paused: paused, song: song)
    }

    func refresh() {
        let backend = backend
        queue.async { [weak self] in
            let s = backend.isRunning() ? backend.fetch() : .notRunning
            DispatchQueue.main.async { self?.apply(s) }
        }
    }

    func send(_ command: SpotifyCommand) {
        let backend = backend
        // Spotify brings itself to the front on `play track` (the mini player's songs and the assistant's "play X"):
        // `focus` gives the front back (`SpotifyFocusGuard`). The other commands leave the front alone.
        if case .playTrack = command, let focus {
            if Thread.isMainThread { focus.keepFocus() } else { DispatchQueue.main.sync { focus.keepFocus() } }
        }
        queue.async { [weak self] in
            if backend.isRunning() { backend.send(command) }
            let s = backend.isRunning() ? backend.fetch() : .notRunning
            DispatchQueue.main.async { self?.apply(s) }
        }
    }

    /// Plays one saved song (`play track`). A URI that is not a valid `spotify:track:` URI sends nothing. Spotify closed:
    /// it is started hidden in the background (`launchHidden`), and the song plays once Spotify runs.
    func play(_ uri: String) {
        guard SpotifyTrackURI.isValid(uri) else { return }
        guard !backend.isRunning() else { send(.playTrack(uri)); return }
        guard backend.isInstalled() else { return }
        // One guard from the click until 2 s after `play track` (that send moves the end; the first front app stays).
        let whole = Self.launchLimit + 2 * launchSettle + SpotifyFocusGuard.Timing.live.window
        if let focus {
            if Thread.isMainThread { focus.keepFocus(for: whole) } else { DispatchQueue.main.sync { focus.keepFocus(for: whole) } }
        }
        let backend = backend
        queue.async { backend.launchHidden() }
        playAfterLaunch(uri, waited: 0)
    }

    /// Spotify is on this Mac (a closed one can be started for a song).
    var isInstalled: Bool { backend.isInstalled() }
    /// "Open Spotify": the focus guard stops, so Spotify can come to the front.
    func releaseFocus() { focus?.release() }

    /// How often `play` checks that Spotify runs after a launch, and for how long at most.
    static let launchStep: TimeInterval = 0.25
    static let launchLimit: TimeInterval = 15
    /// The wait between "Spotify runs" and `play track` (a cold Spotify ignores a command for a moment). 0 in the tests.
    var launchSettle: TimeInterval = 2

    private func playAfterLaunch(_ uri: String, waited: TimeInterval) {
        queue.asyncAfter(deadline: .now() + Self.launchStep) { [weak self] in
            guard let self else { return }
            guard self.backend.isRunning() else {
                if waited < Self.launchLimit { self.playAfterLaunch(uri, waited: waited + Self.launchStep) }
                return
            }
            let settle = self.launchSettle
            self.queue.asyncAfter(deadline: .now() + settle) { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async { self.send(.playTrack(uri)) }
                guard settle > 0 else { return }
                // One more try if Spotify was not ready for the first one.
                self.queue.asyncAfter(deadline: .now() + settle) { [weak self] in
                    guard let self else { return }
                    if case .track(let t) = self.backend.fetch(), t.isPlaying { return } // a song plays: no restart
                    DispatchQueue.main.async { self.send(.playTrack(uri)) }
                }
            }
        }
    }

    private func apply(_ new: SpotifyState) {
        if state != new { state = new }
        updateBeat()
        var url: URL?
        if case .track(let t) = new { url = t.artworkURL }
        if url != coverURL {
            coverURL = url
            cover = nil
            coverPalette = nil // `updatePalette` keeps the shown palette until the new cover has one
            if let url {
                loader.load(url) { [weak self] image in
                    guard let self, self.coverURL == url, let image else { return } // a failed load changes nothing
                    self.cover = image
                    self.coverPalette = DockPalette.from(image: image)
                    self.updatePalette()
                }
            }
        }
        updatePalette()
    }

    /// The default (off-white, charcoal, cyan) unless a song is loaded. With a song, playing OR paused, the cover's palette
    /// once it exists; until then (or if the cover never loads) the palette already shown stays, so two songs never pass
    /// through the default. Spotify closed, or open with no song: the default.
    private func updatePalette() {
        var target = DockPalette.standard
        if case .track = state { target = coverPalette ?? palette }
        if target != palette { palette = target }
        // The theme follows the music in the lens glass and in the rest of Merlin (its accent).
        EdgeLensRenderer.shared.setTint(palette.accent)
        ThemeStore.shared.setMusicAccent(palette == .standard ? nil : palette.accent)
    }
}
