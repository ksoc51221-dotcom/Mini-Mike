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

    func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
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
        var error: NSDictionary?
        let result = NSAppleScript(source: Self.fetchSource)?.executeAndReturnError(&error).stringValue
        if let code = (error?[NSAppleScript.errorNumber] as? NSNumber)?.intValue {
            return code == -1743 ? .denied : .stopped
        }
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

    func isInstalled() -> Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil }

    /// `activates = false` and `hides = true`: Spotify starts with no window in front. Never in a test run.
    func launchHidden() {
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
        var error: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&error)
    }
}

// MARK: - Focus guard (a song from the mini player never brings Spotify to the front)

/// Spotify brings itself to the front when it gets `play track` (Merlin's script has no `activate`). The guard notes the
/// front app before the command. If Spotify comes to the front in the next `window` seconds, the guard hides Spotify
/// (macOS then fronts the app that was in front) and asks that app to come back. It does not rely on `activate()` alone:
/// macOS 14 ignores `activate()` from an app that is not in front (Merlin's dock is not), and that was the fault.
/// After a give-back, a third app can take the front late (macOS fronts "the next app" after the hide): within
/// `reclaimWindow` the guard gives the front back once more, unless the user clicked or typed since the give-back.
/// Cost: Spotify can show for a moment, and a Spotify window that was open behind other apps is hidden too.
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

    /// The app that just came to the front, as the guard sees it.
    enum Activated: Equatable {
        case spotify
        /// The app that was in front before the command (its own return after a give-back).
        case before
        /// Any other app.
        case other
    }

    /// How long after the command a Spotify activation still counts as caused by it (the guard listens all this time).
    static let window: TimeInterval = 2
    /// At most this many repairs for one command (Spotify can come forward twice; never a fight with the user).
    static let maxRepairs = 3
    /// When the log notes the front app after the command.
    static let checkpoints: [TimeInterval] = [0.1, 0.5, 1.5]
    /// A third app that comes to the front at most this long after a give-back is taken back from (seen live: WhatsApp at
    /// +0.53 s after Chrome got the front back at +0.28 s). Later, it counts as the user's own switch.
    static let reclaimWindow: TimeInterval = 1
    /// A click or key this much (or more) after the give-back is the user's own: no reclaim (Spotify is still given back:
    /// a double click on a row or typing during a cold start must not switch the guard off).
    static let inputSlack: TimeInterval = 0.05

    /// The repair for an app that just came to the front, with Spotify or not (`repairs` done so far, `sinceRepair` since
    /// the last one, nil before the first). A real click or key since the last give-back (`userInput`) stops the reclaim.
    static func step(_ before: Before, activated: Activated, sinceRepair: TimeInterval?, userInput: Bool,
                     repairs: Int) -> Repair {
        guard !before.spotifyWasFront, repairs < maxRepairs else { return .none }
        switch activated {
        case .spotify:
            return .giveBack(to: before.front)
        case .before:
            return .none
        case .other:
            guard !userInput, let pid = before.front, let since = sinceRepair, since >= 0, since <= reclaimWindow else { return .none }
            return .reclaim(to: pid)
        }
    }

    /// The repair for an app that just came to the front (the first activation after arming, no input).
    static func repair(_ before: Before, activatedIsSpotify: Bool) -> Repair {
        step(before, activated: activatedIsSpotify ? .spotify : .other, sinceRepair: nil, userInput: false, repairs: 0)
    }

    /// The user clicked or typed after a moment `sinceMark` seconds ago (the give-back): the newest click or key
    /// (`lastInputAgo` seconds ago) is newer than it.
    static func userActed(sinceMark: TimeInterval, lastInputAgo: TimeInterval) -> Bool {
        lastInputAgo + inputSlack < sinceMark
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
    /// Called on the main thread just before `play track` is sent: guard for `SpotifyFocusGuard.window` seconds.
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

/// The live guard: one `NSWorkspace` activation observer for `SpotifyFocusGuard.window` seconds after each song.
/// Each song writes a few lines to `~/Library/Logs/Merlin/spotify-focus.log` (app bundle IDs and times only).
final class LiveSpotifyFocus: SpotifyFocusKeeping {
    static let logger = Logger(subsystem: "com.kien.merlin", category: "spotify")
    private var observer: NSObjectProtocol?
    private var token = 0

    private var armedUntil = Date.distantPast
    private var before: SpotifyFocusGuard.Before?
    private var repairs = 0
    private var armedAt = Date()
    private var lastRepairAt: Date?

    func keepFocus() { keepFocus(for: SpotifyFocusGuard.window) }

    func keepFocus(for seconds: TimeInterval) {
        let ws = NSWorkspace.shared
        token += 1
        let mine = token
        if observer == nil || Date() >= armedUntil {
            // A new guard: note the front app now.
            let front = ws.frontmostApplication
            before = SpotifyFocusGuard.Before(front: front?.processIdentifier,
                                              spotifyWasFront: front?.bundleIdentifier == LiveSpotifyBackend.bundleID)
            repairs = 0
            armedAt = Date()
            lastRepairAt = nil
            Self.write("armed; front before: \(Self.name(front))")
            if let observer { ws.notificationCenter.removeObserver(observer) }
            observer = ws.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                                         queue: .main) { [weak self] note in self?.activated(note) }
        } else {
            Self.write("still armed; the front before stays \(before?.front.map(String.init) ?? "none")")
        }
        armedUntil = Date().addingTimeInterval(seconds)
        for t in SpotifyFocusGuard.checkpoints where t < seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                Self.write("+\(t) s: front is \(Self.name(NSWorkspace.shared.frontmostApplication))")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.stop(mine) }
    }

    func release() {
        guard observer != nil else { return }
        Self.write("released (Open Spotify)")
        token += 1
        stop(token)
    }

    private func activated(_ note: Notification) {
        guard let before else { return }
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let kind: SpotifyFocusGuard.Activated = app?.bundleIdentifier == LiveSpotifyBackend.bundleID ? .spotify
            : (app?.processIdentifier != nil && app?.processIdentifier == before.front ? .before : .other)
        let t = String(format: "%.2f", Date().timeIntervalSince(armedAt))
        let input = kind == .other && lastRepairAt.map { userActed(since: $0) } == true
        let repair = SpotifyFocusGuard.step(before, activated: kind, sinceRepair: lastRepairAt.map { Date().timeIntervalSince($0) },
                                            userInput: input, repairs: repairs)
        switch repair {
        case .none:
            Self.write("+\(t) s: \(Self.name(app)) came to the front; no repair\(input ? " (user input since the give-back)" : "")")
            return
        case .giveBack(let pid):
            Self.write("+\(t) s: Spotify came to the front; hide it, give the front back to pid \(pid.map(String.init) ?? "none")")
            Self.logger.notice("spotify focus: Spotify came to the front after play track; hidden, front given back")
            // Hiding works from a background app; macOS then fronts the next app (often the one in front before).
            NSRunningApplication.runningApplications(withBundleIdentifier: LiveSpotifyBackend.bundleID).first?.hide()
            if let pid { giveFront(to: pid) }
        case .reclaim(let pid):
            Self.write("+\(t) s: \(Self.name(app)) took the front right after the give-back; give it back to pid \(pid)")
            giveFront(to: pid)
        }
        repairs += 1
        lastRepairAt = Date()
    }

    /// A real click or key since `mark` (no permission needed to read the time of the last event).
    private func userActed(since mark: Date) -> Bool {
        let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        let last = types.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
        return SpotifyFocusGuard.userActed(sinceMark: Date().timeIntervalSince(mark), lastInputAgo: last)
    }

    /// `activate()` first (macOS 14 can ignore it from a background app); if the app is still not in front a moment
    /// later, open it through the workspace, which a background app may do.
    private func giveFront(to pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
        app.activate()
        let mine = token, asked = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !app.isTerminated, let url = app.bundleURL else { return }
            let open = SpotifyFocusGuard.shouldOpen(frontIsBefore: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                                                    beforeHasWindow: Self.hasOnScreenWindow(pid),
                                                    stillGuarding: mine == self.token && self.observer != nil,
                                                    userInput: self.userActed(since: asked))
            guard open else { return }
            Self.write("activate() was not enough; open \(Self.name(app)) through the workspace")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            config.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
        }
    }

    /// The app shows a normal window on screen (window owner and layer only; no titles, no permission needed).
    private static func hasOnScreenWindow(_ pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }

    private func stop(_ mine: Int) {
        guard mine == token, let observer else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        self.observer = nil
        armedUntil = .distantPast
    }

    private static func name(_ app: NSRunningApplication?) -> String { app?.bundleIdentifier ?? "none" }

    /// `~/Library/Logs/Merlin/spotify-focus.log`; the probe sets `MERLIN_FOCUS_LOG` to write elsewhere.
    private static let logURL: URL = {
        if let path = ProcessInfo.processInfo.environment["MERLIN_FOCUS_LOG"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Merlin/spotify-focus.log")
    }()

    /// `Merlin --spotifyfocusprobe <seconds>`: arms this live guard (the app's own `keepFocus()`), sends no Apple event,
    /// runs the app's run loop as an accessory app (as Merlin runs), then prints the front app's bundle id and exits.
    /// The test harness sends `play track` itself. No window.
    @MainActor static func runProbe(seconds: TimeInterval) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let guardian = LiveSpotifyFocus()
        guardian.keepFocus()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            let front = name(NSWorkspace.shared.frontmostApplication)
            write("probe end: front is \(front)")
            logQueue.sync {}
            print("front: \(front)")
            withExtendedLifetime(guardian) {}
            exit(0)
        }
        app.run()
        exit(0)
    }

    private static let logQueue = DispatchQueue(label: "merlin.spotify.focuslog", qos: .utility)
    private static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        logQueue.async {
            let url = logURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data("\(stamp) \(line)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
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
        let whole = Self.launchLimit + 2 * launchSettle + SpotifyFocusGuard.window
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
