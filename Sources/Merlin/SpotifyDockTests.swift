import AppKit
import Combine
import SwiftUI

private final class FakeSpotify: SpotifyBackend, @unchecked Sendable {
    var running = true
    var result: SpotifyState = .stopped
    var sent: [SpotifyCommand] = []
    var fetches = 0
    func isRunning() -> Bool { running }
    func fetch() -> SpotifyState { fetches += 1; return result }
    func send(_ command: SpotifyCommand) { sent.append(command) }
}

private final class FakeFocus: SpotifyFocusKeeping {
    var calls = 0
    func keepFocus() { calls += 1 }
}

private struct FakeLoader: DockImageLoader {
    var image: NSImage?
    func load(_ url: URL, completion: @escaping (NSImage?) -> Void) { completion(image) }
}

private func solid(_ color: NSColor) -> NSImage {
    let img = NSImage(size: NSSize(width: 40, height: 40))
    img.lockFocus(); color.setFill(); NSRect(x: 0, y: 0, width: 40, height: 40).fill(); img.unlockFocus()
    return img
}


/// A fake Mac for the live focus guard: who is in front, and what hide / activate / reopen do. On `play track` Spotify
/// fronts itself from another thread, with no notification and no main-thread work (the shapes measured live).
private final class FakeDesk: @unchecked Sendable {
    static let chrome: pid_t = 10, spotify: pid_t = 20, zalo: pid_t = 30
    private let lock = NSLock()
    private var current: pid_t? = chrome
    private var changes: [(Date, pid_t?)] = [(Date(), chrome)]
    /// The first `stuck` give-backs fail: hide() says no and Spotify stays in front (activate() is ignored).
    var stuck = 0
    private(set) var hides = 0, activations = 0, reopens = 0

    var front: pid_t? { lock.lock(); defer { lock.unlock() }; return current }
    func set(_ pid: pid_t?) {
        lock.lock()
        if pid == Self.spotify, current != Self.spotify { beneath = current; spotifyHidden = false; jumped = true }
        current = pid; changes.append((Date(), pid))
        if let pid { fronted.insert(pid) }
        let space = pid.map { spaceOf[$0] ?? 0 } ?? activeSpace
        let delay = pid == Self.spotify ? switchDelay : 0
        let moves = space != activeSpace
        lock.unlock()
        guard moves else { return }
        if delay > 0 { // macOS moves the Space a moment after the activation; an activation before that keeps the Space
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.lock.lock(); if self.current == pid { self.moveSpace(to: space) }; self.lock.unlock()
            }
        } else {
            lock.lock(); moveSpace(to: space); lock.unlock()
        }
    }
    /// Under `lock`.
    private func moveSpace(to space: Int) {
        guard space != activeSpace else { return }
        activeSpace = space; spaceChanges += 1
    }

    // Round 19 step 9 (G): Spaces and the hand-off. Every app is on Space 0 unless `spaceOf` says otherwise; an app that
    // takes the front on another Space moves the Space there (counted in `spaceChanges`).
    var spaceOf: [pid_t: Int] = [:]
    private(set) var activeSpace = 0, spaceChanges = 0
    /// Every pid that activate() or reopen() was asked for.
    private(set) var activated: [pid_t] = []
    /// Hides while Spotify was the active app (macOS then picks "the next app").
    private(set) var hidesWhileFront = 0
    /// Every app that came to the front.
    private(set) var fronted: Set<pid_t> = []
    /// activate() / the workspace open say yes and do nothing (a background app refused).
    var refuseActivate = false, refuseReopen = false
    /// false: the app in front before shows no window after Spotify's first jump (its windows are on the start Space).
    var windowAfterJump = true
    /// The app in front before shows a window at all (false: Finder with no window, a menu-bar app).
    var beforeWindow = true
    /// The fresh "active app" read answers (live: Accessibility); false: `.unknown`.
    var activeKnown = true
    /// After its first jump, Spotify's window stays the top window while it shows (the live `front` reads the top window first).
    var spotifyOnTop = false
    /// `front` is stale (live: `frontmostApplication` waits for the busy main run loop): Spotify active on another Space
    /// reads as the app before it until its window is on screen.
    var staleFront = false
    /// The Space moves this long after Spotify's activation (0: at once).
    var switchDelay: TimeInterval = 0
    /// Called (outside the lock) on each activate().
    var onActivate: (() -> Void)?
    private var spotifyHidden = false, jumped = false
    /// Spotify shows a window on the active Space.
    private var shows: Bool { !spotifyHidden && (spaceOf[Self.spotify] ?? 0) == activeSpace }
    /// What `front` reads (see `spotifyOnTop`, `staleFront`).
    private var seen: pid_t? {
        lock.lock(); defer { lock.unlock() }
        if spotifyOnTop, jumped, shows { return Self.spotify }
        if staleFront, current == Self.spotify, !shows { return beneath }
        return current
    }
    /// The app in front just before Spotify came forward (`nextAfterHide == nil` fronts it again on hide).
    private var beneath: pid_t?
    /// The app macOS fronts when Spotify hides: Zalo ("the next app", seen live), or nil: the app that was in front
    /// before Spotify (the usual order).
    var nextAfterHide: pid_t? = zalo
    /// Round 19 (S2): the user's own click on an app (a real click time, so "input since arming" reads it).
    private var clickedAt: Date?
    /// The newest click or key went to Merlin's own panels.
    var ownInput = false
    func click(_ pid: pid_t) { lock.lock(); clickedAt = Date(); lock.unlock(); set(pid) }
    /// A click that fronts no app (the pick's own mouse-down `ago` seconds back, or a click on the Dock).
    func markInput(ago: TimeInterval = 0) { lock.lock(); clickedAt = Date().addingTimeInterval(-ago); lock.unlock() }
    var lastInputAgo: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return clickedAt.map { Date().timeIntervalSince($0) } ?? inputAgo
    }
    func name(_ pid: pid_t?) -> String { pid == Self.chrome ? "Chrome" : pid == Self.spotify ? "Spotify" : pid == Self.zalo ? "Zalo" : "none" }

    /// The longest time Spotify stayed in front, and the total, in seconds.
    func spotifyFront() -> (longest: TimeInterval, total: TimeInterval) {
        lock.lock(); let list = changes + [(Date(), current)]; lock.unlock()
        var longest = 0.0, total = 0.0
        for i in 0..<(list.count - 1) where list[i].1 == Self.spotify {
            let d = list[i + 1].0.timeIntervalSince(list[i].0); total += d; longest = max(longest, d)
        }
        return (longest, total)
    }

    var desk: SpotifyDesk {
        SpotifyDesk(
            front: { [unowned self] in self.seen.map { SpotifyDesk.App(pid: $0, name: self.name($0), isSpotify: $0 == Self.spotify) } },
            hideSpotify: { [unowned self] in
                self.lock.lock(); self.hides += 1; let fail = self.stuck > 0; if fail { self.stuck -= 1 }
                if self.current == Self.spotify { self.hidesWhileFront += 1 }
                if !fail { self.spotifyHidden = true }
                self.lock.unlock()
                if fail { return false }
                if self.front == Self.spotify { // macOS fronts "the next app"
                    self.lock.lock(); let next = self.nextAfterHide ?? self.beneath; self.lock.unlock()
                    self.set(next)
                }
                return true
            },
            activate: { [unowned self] pid in
                self.lock.lock(); self.activations += 1; self.activated.append(pid)
                let ignored = self.refuseActivate || (self.ignoreNext && self.current == Self.spotify)
                if ignored, !self.refuseActivate { self.ignoreNext = false }; let hook = self.onActivate; self.lock.unlock()
                if !ignored { self.set(pid) }
                hook?()
                return true
            },
            reopen: { [unowned self] pid in
                self.lock.lock(); self.reopens += 1; self.activated.append(pid); let refused = self.refuseReopen; self.lock.unlock()
                if !refused { self.set(pid) }
                return true
            },
            hasWindow: { [unowned self] pid in
                self.lock.lock(); defer { self.lock.unlock() }
                return pid != Self.chrome || (self.beforeWindow && (self.windowAfterJump || !self.jumped))
            },
            lastInputAgo: { [unowned self] in self.lastInputAgo },
            inputIsOwn: { [unowned self] in self.ownInput },
            spotifyShows: { [unowned self] in self.lock.lock(); defer { self.lock.unlock() }; return self.shows },
            spotifyActive: { [unowned self] in
                self.lock.lock(); defer { self.lock.unlock() }
                guard self.activeKnown else { return .unknown }
                return self.current == Self.spotify ? .spotify(Self.spotify) : .other
            })
    }
    /// Seconds since the newest click or key (the user typing in the front app: about 0.1).
    var inputAgo: TimeInterval = .infinity
    /// The next activate() while Spotify is in front is ignored (macOS can ignore it from a background app).
    var ignoreNext = false

    /// A script runner: `play track` makes Spotify jump to the front after each delay in `jumps` (from another thread);
    /// `stall` blocks the main thread that long right after the send. Records every script.
    final class Runner: @unchecked Sendable {
        let lock = NSLock()
        var scripts: [String] = []
        var running: Bool
        var jumps: [TimeInterval] = [0.05]
        var stall: TimeInterval = 0
        weak var desk: FakeDesk?
        init(running: Bool) { self.running = running }
        func run(_ source: String) -> (value: String?, error: Int?) {
            lock.lock(); scripts.append(source); let jumps = jumps; let stall = stall; lock.unlock()
            if source.contains("play track") {
                for j in jumps { DispatchQueue.global().asyncAfter(deadline: .now() + j) { [weak self] in self?.desk?.set(FakeDesk.spotify) } }
                if stall > 0 { DispatchQueue.main.async { Thread.sleep(forTimeInterval: stall) } }
                return (nil, nil)
            }
            if source == LiveSpotifyBackend.fetchSource {
                return ("paused\u{1F}T\u{1F}A\u{1F}\u{1F}spotify:track:4uLU6hMCjMI75M1A2tKUQC", nil)
            }
            return (nil, nil)
        }
        var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
        func setRunning(_ v: Bool) { lock.lock(); running = v; lock.unlock() }
    }
}

extension FeatureTests {
    @MainActor
    static func spotifyDockChecks(_ check: (String, Bool) -> Void) {
        func wait(_ limit: TimeInterval = 2, _ cond: () -> Bool) {
            let end = Date().addingTimeInterval(limit)
            while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        // Every script must COMPILE. Compiling sends no event. It needs Spotify's dictionary, so it runs only while
        // Spotify is already open (a test never starts an app). The first poll script used `st`, an AppleScript
        // word, and never compiled: the fakes hid that, and no song ever showed in the real app.
        if LiveSpotifyBackend().isRunning() {
            var sources = [("poll", LiveSpotifyBackend.fetchSource)]
            let commands: [(String, SpotifyCommand)] = [
                ("play/pause", .playPause), ("play", .play), ("pause", .pause), ("next", .next), ("previous", .previous),
                ("stop", .stop), ("play track", .playTrack("spotify:track:5YBxGJYKJ7Se2Uq7S0pVOL")),
            ]
            for (name, command) in commands {
                if let s = LiveSpotifyBackend.source(for: command) { sources.append((name, s)) }
            }
            for (name, source) in sources {
                var error: NSDictionary?
                let ok = NSAppleScript(source: source)?.compileAndReturnError(&error) ?? false
                check("spotify script compiles: \(name)", ok && error == nil)
            }
        } else {
            print("  [skip] spotify script compile checks: Spotify is not open")
        }
        // The mini window controls Spotify in the background: no script may bring it forward or start it.
        let every: [SpotifyCommand] = [.playPause, .play, .pause, .next, .previous, .stop, .playTrack("spotify:track:5YBxGJYKJ7Se2Uq7S0pVOL")]
        let scripts = [LiveSpotifyBackend.fetchSource] + every.compactMap(LiveSpotifyBackend.source(for:))
        check("spotify scripts: none activates, opens a location or launches Spotify (\(scripts.count) scripts)",
              scripts.count == 8 && scripts.allSatisfy { s in
                  let l = s.lowercased()
                  return !l.contains("activate") && !l.contains("open location") && !l.contains("launch") && !l.contains("reopen")
              })

        let url = URL(string: "https://i.scdn.co/image/abc")
        let playing = SpotifyTrack(title: "T", artist: "A", artworkURL: url, isPlaying: true)

        // The focus guard: Spotify comes to the front on `play track`; Merlin gives the front back.
        do {
            typealias G = SpotifyFocusGuard
            let finder: pid_t = 501
            let fromApp = G.Before(front: finder, spotifyWasFront: false)
            check("spotify focus: Spotify jumps in front of another app -> Spotify is hidden and that app gets the front back",
                  G.repair(fromApp, activatedIsSpotify: true) == .giveBack(to: finder))
            check("spotify focus: no app was in front -> Spotify is still hidden",
                  G.repair(G.Before(front: nil, spotifyWasFront: false), activatedIsSpotify: true) == .giveBack(to: nil))
            check("spotify focus: Spotify was already in front -> nothing changes",
                  G.repair(G.Before(front: 7, spotifyWasFront: true), activatedIsSpotify: true) == .none)
            check("spotify focus: another app comes to the front (the user's own click) -> nothing changes",
                  G.repair(fromApp, activatedIsSpotify: false) == .none)
            let T = G.Timing.live
            check("spotify focus: the guard looks every 20 ms, for at least 6 s after the last send (a cold Spotify came forward at 3.2 s), at most 12 s",
                  T.poll == 0.02 && T.window == 6 && T.ceiling == 12 && T.quiet == 1.5)
            check("spotify focus: it ends only after the window AND a quiet 1.5 s without Spotify in front, or at the ceiling",
                  !G.shouldEnd(sinceSend: 5.9, spotifyOutFor: 5.9) && G.shouldEnd(sinceSend: 6, spotifyOutFor: 1.5)
                  && !G.shouldEnd(sinceSend: 8, spotifyOutFor: 1.0) && G.shouldEnd(sinceSend: 12, spotifyOutFor: 0)
                  && !G.shouldEnd(sinceSend: 10, extra: 19, spotifyOutFor: 10))

            // A third app after the give-back (seen live: Chrome back at +0.28 s, WhatsApp in front at +0.53 s and kept it).
            check("spotify focus: a third app takes the front 0.25 s after the give-back -> the front goes back once more",
                  G.step(fromApp, activated: .other, sinceRepair: 0.25, userInput: false, reclaims: 0) == .reclaim(to: finder))
            check("spotify focus: the app in front before comes back -> nothing more",
                  G.step(fromApp, activated: .before, sinceRepair: 0.1, userInput: false, reclaims: 0) == .none)
            check("spotify focus: a third app 1.5 s after the give-back is the user's own switch -> nothing changes",
                  G.step(fromApp, activated: .other, sinceRepair: 1.5, userInput: false, reclaims: 0) == .none)
            check("spotify focus: a third app before any give-back -> nothing changes",
                  G.step(fromApp, activated: .other, sinceRepair: nil, userInput: false, reclaims: 0) == .none)
            check("spotify focus: a click or key after the give-back stops the reclaim; Spotify is still given back",
                  G.step(fromApp, activated: .other, sinceRepair: 0.2, userInput: true, reclaims: 0) == .none
                  && G.step(fromApp, activated: .spotify, sinceRepair: nil, userInput: true, reclaims: 0) == .giveBack(to: finder))
            check("spotify focus: Spotify is given back every time (no count); third-app reclaims stay bounded",
                  G.step(fromApp, activated: .spotify, sinceRepair: 0.3, userInput: false, reclaims: 9) == .giveBack(to: finder)
                  && G.step(fromApp, activated: .other, sinceRepair: 0.3, userInput: false, reclaims: G.maxReclaims) == .none
                  && G.step(fromApp, activated: .other, sinceRepair: 0.3, userInput: false, reclaims: G.maxReclaims - 1) == .reclaim(to: finder))
            check("spotify focus: no app in front before -> a third app is left alone",
                  G.step(G.Before(front: nil, spotifyWasFront: false), activated: .other, sinceRepair: 0.2, userInput: false,
                         reclaims: 0) == .none)
            check("spotify focus: a click before the give-back is not user input; a click after it is",
                  !G.userActed(sinceMark: 0.4, lastInputAgo: 0.45) && !G.userActed(sinceMark: 0.4, lastInputAgo: 0.38)
                  && G.userActed(sinceMark: 0.4, lastInputAgo: 0.1))
            // Round 19 (S2): the user took over (a click or key outside Merlin after arming): Spotify is only hidden.
            check("spotify focus: after the user took over, Spotify in front is only hidden (no app gets the front back)",
                  G.step(fromApp, activated: .spotify, sinceRepair: nil, userInput: false, reclaims: 0, tookOver: true) == .giveBack(to: nil)
                  && G.step(fromApp, activated: .spotify, sinceRepair: 0.3, userInput: false, reclaims: 0, tookOver: false) == .giveBack(to: finder))
            check("spotify focus: after the user took over, a third app is never taken back from (not even just after a hide)",
                  G.step(fromApp, activated: .other, sinceRepair: 0.2, userInput: false, reclaims: 0, tookOver: true) == .none)
            check("spotify focus: the user takes over only with a click or key after arming that did not go to Merlin's own panels",
                  G.userTookOver(sinceArm: 1.0, lastInputAgo: 0.2, inputIsOwn: false)
                  && !G.userTookOver(sinceArm: 1.0, lastInputAgo: 0.2, inputIsOwn: true)
                  && !G.userTookOver(sinceArm: 1.0, lastInputAgo: 1.2, inputIsOwn: false)
                  && !G.userTookOver(sinceArm: 1.0, lastInputAgo: .infinity, inputIsOwn: false))
            check("spotify focus: the workspace open is used only when activate() failed, the app shows a window, and no input",
                  G.shouldOpen(frontIsBefore: false, beforeHasWindow: true, stillGuarding: true, userInput: false)
                  && !G.shouldOpen(frontIsBefore: true, beforeHasWindow: true, stillGuarding: true, userInput: false)
                  && !G.shouldOpen(frontIsBefore: false, beforeHasWindow: false, stillGuarding: true, userInput: false)
                  && !G.shouldOpen(frontIsBefore: false, beforeHasWindow: true, stillGuarding: false, userInput: false)
                  && !G.shouldOpen(frontIsBefore: false, beforeHasWindow: true, stillGuarding: true, userInput: true))

            let player = FakeSpotify(), focus = FakeFocus()
            let guarded = SpotifyService(backend: player, loader: FakeLoader(image: nil), focus: focus)
            guarded.play("spotify:track:4uLU6hMCjMI75M1A2tKUQC")
            wait { player.sent.count == 1 }
            check("spotify focus: a saved song arms the guard once and sends one play track",
                  focus.calls == 1 && player.sent == [.playTrack("spotify:track:4uLU6hMCjMI75M1A2tKUQC")])
            for c: SpotifyCommand in [.playPause, .play, .pause, .next, .previous, .stop] { guarded.send(c) }
            wait { player.sent.count == 7 }
            check("spotify focus: play/pause, next, previous and stop never arm it", focus.calls == 1 && player.sent.count == 7)
            guarded.play("not a uri")
            check("spotify focus: a bad URI arms nothing and sends nothing", focus.calls == 1)
            player.running = false
            guarded.play("spotify:track:4uLU6hMCjMI75M1A2tKUQC")
            wait(0.4) { player.sent.count > 7 }
            check("spotify focus: Spotify closed -> the guard arms, and no play track goes out while Spotify is not running",
                  focus.calls == 2 && player.sent.count == 7)
        }

        // The live guard through a real tapSong: the fake Mac says who is in front before and after (no real app).
        do {
            var timing = SpotifyFocusGuard.Timing.live
            timing.window = 0.8; timing.quiet = 0.3; timing.ceiling = 2.5; timing.poll = 0.01
            timing.repairGap = 0.05; timing.reclaimWindow = 0.3; timing.fallbackDelay = 0.05
            timing.handoffWait = 0.05; timing.lastResortAfter = 0.3
            func pick(running: Bool, trigger: Bool = false, afterTap: @escaping (FakeDesk) -> Void = { _ in },
                      onActivate: ((LiveSpotifyFocus, FakeDesk) -> Void)? = nil, configure: (FakeDesk, FakeDesk.Runner) -> Void)
                -> (before: String, after: String, longest: TimeInterval, desk: FakeDesk, runner: FakeDesk.Runner, ws: FixtureDockWorkspace,
                    guarding: Bool) {
                let desk = FakeDesk(), runner = FakeDesk.Runner(running: running)
                runner.desk = desk
                configure(desk, runner)
                let backend = LiveSpotifyBackend(runScript: { runner.run($0) }, running: { runner.isRunning },
                                                 launcher: { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { runner.setRunning(true) } },
                                                 installed: { true })
                let log = SpotifyFocusLog(url: FileManager.default.temporaryDirectory
                    .appendingPathComponent("merlin-focus-test-\(UUID().uuidString).log"))
                let focus = LiveSpotifyFocus(desk: desk.desk, timing: timing, log: log)
                if let onActivate { desk.onActivate = { [unowned focus, unowned desk] in onActivate(focus, desk) } }
                let service = SpotifyService(backend: backend, loader: FakeLoader(image: nil), focus: focus)
                service.launchSettle = 0.2
                service.refresh()
                wait { running ? service.state != .notRunning : true }
                let ws = FixtureDockWorkspace()
                let (d, n) = EdgeDockFixtures.defaults()
                defer { EdgeDockFixtures.forget(n) }
                let model = EdgePanelModel(apps: EdgeDockFixtures.appStore(ws, defaults: d), spotify: service, songs: SpotifySongs(folder: nil))
                let before = desk.name(desk.front)
                if trigger { desk.markInput(ago: 0.1) } // the pick's own mouse-down, just before the row's action (mouse-up)
                model.tapSong(SpotifySong(uri: "spotify:track:4uLU6hMCjMI75M1A2tKUQC", name: "S", artist: "A", artworkURL: nil,
                                          lastPlayed: Date(), starred: false))
                afterTap(desk)
                wait(running ? 4 : 6) { !focus.isGuarding && !runner.scripts.filter { $0.contains("play track") }.isEmpty }
                let guarding = focus.isGuarding
                try? FileManager.default.removeItem(at: log.url)
                return (before, desk.name(desk.front), desk.spotifyFront().longest, desk, runner, ws, guarding)
            }

            // Spotify in the background: it jumps at +0.05 s and again at +0.5 s; the main thread stalls 0.5 s right after
            // the send (seen live: up to 1.7 s); the first give-back fails (hide says no, activate is ignored).
            let bg = pick(running: true) { desk, runner in
                runner.jumps = [0.05, 0.5]; runner.stall = 0.5; desk.stuck = 1; desk.ignoreNext = true
            }
            check("spotify focus live: Spotify in the background -> tapSong leaves the app in front before in front (\(bg.before) -> \(bg.after))",
                  bg.before == "Chrome" && bg.after == "Chrome")
            check(String(format: "spotify focus live: Spotify in the background -> Spotify is in front at most 0.15 s each time, even with the main thread stalled and a failed first give-back (longest %.0f ms)", bg.longest * 1000),
                  bg.longest < 0.15 && bg.desk.hides >= 2)
            check("spotify focus live: Spotify in the background -> the guard ends by itself; no workspace open of Spotify, no activate in a script",
                  !bg.guarding && bg.ws.opened.isEmpty && bg.runner.scripts.allSatisfy { !$0.contains("activate") && !$0.contains("open location") })

            // Spotify closed: started hidden, `play track` after the settle, a retry 0.2 s later, and the jump comes late
            // (0.6 s after the first send, after the retry: seen live at 3.2 s, after the old guard had ended).
            let cold = pick(running: false) { _, runner in runner.jumps = [0.6] }
            check("spotify focus live: Spotify closed -> tapSong leaves the app in front before in front (\(cold.before) -> \(cold.after))",
                  cold.before == "Chrome" && cold.after == "Chrome")
            check(String(format: "spotify focus live: Spotify closed -> the late jump is given back within 0.15 s (longest %.0f ms), the retry keeps the first front app",
                         cold.longest * 1000),
                  cold.longest < 0.15 && cold.desk.hides >= 1 && cold.runner.scripts.filter { $0.contains("play track") }.count == 2)
            check("spotify focus live: Spotify closed -> the guard ends by itself; no workspace open of Spotify",
                  !cold.guarding && cold.ws.opened.isEmpty)

            // The user keeps typing in the front app during the cold start. Round 19 (S2): a key press outside Merlin ends
            // the give-back part, so the late jump is hidden only; the front app comes back by macOS's own order (cost: if
            // macOS fronts another app after the hide, the guard leaves it there).
            let typing = pick(running: false) { desk, runner in runner.jumps = [0.6]; desk.inputAgo = 0.1; desk.nextAfterHide = nil }
            check(String(format: "spotify focus live: typing in the front app during a cold start -> the late jump is hidden only, no activate (%@ -> %@, longest %.0f ms)",
                         typing.before, typing.after, typing.longest * 1000),
                  typing.before == "Chrome" && typing.after == "Chrome" && typing.longest < 0.15 && typing.desk.hides >= 1
                  && typing.desk.activations == 0 && typing.desk.reopens == 0)

            // Round 19 (S2): the user clicks another app 1 s after a pick (scaled: 0.2 s): that app stays in front.
            func clickZalo(_ desk: FakeDesk) {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { desk.click(FakeDesk.zalo) }
            }
            let clicked = pick(running: true, afterTap: clickZalo) { desk, runner in runner.jumps = []; desk.nextAfterHide = nil }
            check("spotify focus live: the user clicks another app 1 s after a pick -> that app stays in front (\(clicked.before) -> \(clicked.after))",
                  clicked.after == "Zalo" && clicked.desk.activations == 0 && clicked.desk.reopens == 0 && !clicked.guarding)
            // Then Spotify raises itself: it is hidden, and the user's app stays (no activate of the app in front before).
            let raised = pick(running: true, afterTap: clickZalo) { desk, runner in runner.jumps = [0.5]; desk.nextAfterHide = nil }
            check(String(format: "spotify focus live: the user clicked another app, then Spotify raises itself -> hidden, the user's app stays (%@ -> %@, longest %.0f ms)",
                         raised.before, raised.after, raised.longest * 1000),
                  raised.after == "Zalo" && raised.desk.hides >= 1 && raised.desk.activations == 0 && raised.desk.reopens == 0
                  && raised.longest < 0.15)
            // A click on Merlin's own panel (a second click on the mini player) is not a take-over: the give-back stays.
            let own = pick(running: true, afterTap: { desk in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { desk.ownInput = true; desk.click(FakeDesk.chrome) }
            }) { _, runner in runner.jumps = [0.5] }
            check("spotify focus live: a click in Merlin's own panel, then Spotify raises itself -> the app in front before gets the front back (\(own.before) -> \(own.after))",
                  own.after == "Chrome" && own.desk.hides >= 1 && own.desk.activations >= 1)

            // Round 19 step 9 (G): the hand-off. Chrome (the app in front before) is on Space 0; Spotify and Zalo can sit
            // on other Spaces. The guard hands the front back first and hides Spotify only after it left the front.
            let C = FakeDesk.chrome, S = FakeDesk.spotify, Z = FakeDesk.zalo
            // R1: Spotify on Space 1, Zalo (macOS's "next app" after a hide) on Space 2.
            let r1 = pick(running: true) { desk, _ in desk.spaceOf = [S: 1, Z: 2] }
            check("spotify guard R1: Spotify on another Space -> there and back only (2 Space changes, start Space, Zalo never fronted, no hide while Spotify is active) (\(r1.desk.spaceChanges) changes, \(r1.after))",
                  r1.after == "Chrome" && r1.desk.spaceChanges == 2 && r1.desk.activeSpace == 0 && !r1.desk.fronted.contains(Z)
                  && r1.desk.hidesWhileFront == 0)
            // B: after the hand-back Spotify shows no window on this Space: no hide (a hide lets macOS front an app elsewhere).
            check("spotify guard B: Spotify with no window on this Space -> no hide at all (\(r1.desk.hides) hides)", r1.desk.hides == 0)
            // R2: all on one Space: the hide comes after Chrome is back.
            let r2 = pick(running: true) { _, _ in }
            check("spotify guard R2: one Space -> no Space change, Spotify hidden only after Chrome is back (\(r2.desk.hides) hides, \(r2.desk.hidesWhileFront) while active)",
                  r2.desk.spaceChanges == 0 && r2.desk.hides >= 1 && r2.desk.hidesWhileFront == 0 && r2.after == "Chrome")
            // R3: activate() is refused and Chrome shows no window on Spotify's Space: the arm-time note still opens it.
            let r3 = pick(running: true) { desk, _ in desk.refuseActivate = true; desk.windowAfterJump = false; desk.spaceOf = [S: 1, Z: 2] }
            check("spotify guard R3: activate() refused after the Space moved -> the workspace open of Chrome (window noted at the click) brings the start Space back (\(r3.desk.reopens) opens, \(r3.after), Space \(r3.desk.activeSpace))",
                  r3.desk.reopens >= 1 && r3.after == "Chrome" && r3.desk.activeSpace == 0 && !r3.desk.fronted.contains(Z))
            // R4: activate() and the open are both refused: the last resort (hide first) after 3 fails AND lastResortAfter.
            let r4 = pick(running: true) { desk, runner in
                desk.refuseActivate = true; desk.refuseReopen = true; desk.nextAfterHide = nil; runner.jumps = [0.05, 0.3, 0.6, 0.9]
            }
            check("spotify guard R4: every hand-off refused -> the last resort gives Chrome the front, the guard ends, only Chrome is ever activated (\(r4.after))",
                  r4.after == "Chrome" && !r4.guarding && r4.desk.hides >= 1 && !r4.desk.activated.isEmpty && r4.desk.activated.allSatisfy { $0 == C })
            // R4t: three fast refused hand-offs are not yet the last resort: it also waits lastResortAfter (here 1.5 s).
            final class Seen { var at: [(TimeInterval, Int)] = []; let lock = NSLock() }
            let seen4 = Seen(), t4 = Date()
            timing.lastResortAfter = 1.5
            let r4t = pick(running: true, onActivate: { _, desk in
                seen4.lock.lock(); seen4.at.append((Date().timeIntervalSince(t4), desk.hides)); seen4.lock.unlock()
            }) { desk, runner in desk.refuseActivate = true; desk.refuseReopen = true; desk.nextAfterHide = nil; runner.jumps = [0.05] }
            timing.lastResortAfter = 0.3
            let early4 = seen4.at.filter { $0.0 - (seen4.at.first?.0 ?? 0) < 1.0 }
            check("spotify guard R4t: 3 fast refused hand-offs -> no last resort (no hide) before lastResortAfter (\(early4.count) activates in 1 s, \(early4.map(\.1).max() ?? 0) hides)",
                  early4.count >= 4 && early4.allSatisfy { $0.1 == 0 } && r4t.desk.activated.allSatisfy { $0 == C })
            // R5: Spotify was in front at the click: nothing to give back.
            let r5 = pick(running: true) { desk, _ in desk.set(S) }
            check("spotify guard R5: Spotify in front at the click -> no hide, no activate, no Space change",
                  r5.desk.hides == 0 && r5.desk.activated.isEmpty && r5.desk.spaceChanges == 0
                  && r5.runner.scripts.allSatisfy { !$0.contains("activate") && !$0.contains("open location") && !$0.contains("reopen") })
            // R6: Chrome has no window (Finder with none) and the active app cannot be read: Spotify's window stays on top,
            // so the hide follows a working activate() at once.
            let r6 = pick(running: true) { desk, _ in desk.beforeWindow = false; desk.activeKnown = false; desk.spotifyOnTop = true }
            check(String(format: "spotify guard R6: the app in front before has no window -> activate, then the hide at once, no open (longest %.0f ms)", r6.longest * 1000),
                  r6.desk.hides >= 1 && r6.desk.hidesWhileFront == 0 && r6.longest < 0.15 && r6.desk.reopens == 0 && r6.after == "Chrome")
            // R7: "Open Spotify" (release) during the hand-off: no open of Chrome and no hide after it.
            let r7 = pick(running: true, onActivate: { focus, _ in focus.release() }) { desk, _ in desk.refuseActivate = true }
            check("spotify guard R7: release() during the hand-off -> no workspace open and no hide after it (\(r7.desk.reopens) opens, \(r7.desk.hides) hides)",
                  r7.desk.activations == 1 && r7.desk.reopens == 0 && r7.desk.hides == 0 && !r7.guarding)
            // R8: a click (on the Dock: no app fronted yet) during the hand-off: no more activate or open after it.
            let r8 = pick(running: true, onActivate: { _, desk in desk.markInput() }) { desk, runner in
                desk.refuseActivate = true; desk.nextAfterHide = nil; runner.jumps = [0.2] // the click is well after the arm
            }
            check("spotify guard R8: a click during the hand-off -> no workspace open and no second activate (\(r8.desk.activations) activates, \(r8.desk.reopens) opens)",
                  r8.desk.activations == 1 && r8.desk.reopens == 0 && r8.after == "Chrome")
            // A: Spotify activates on Space 1 and the front read is stale until the Space moved (live: the busy main run
            // loop); the Space moves 0.1 s after the activation. The fresh active-app read hands the front back first.
            let stale = pick(running: true) { desk, _ in desk.spaceOf = [S: 1]; desk.staleFront = true; desk.switchDelay = 0.1; desk.nextAfterHide = nil }
            check("spotify guard A: Spotify active on another Space with a stale front read -> handed back before the Space moves (\(stale.desk.spaceChanges) changes, \(stale.after))",
                  stale.desk.spaceChanges == 0 && stale.desk.activeSpace == 0 && stale.after == "Chrome" && stale.desk.activations >= 1)
            // The pick's own click (its mouse-down comes before the row's action) is not a take-over.
            let trig = pick(running: true, trigger: true) { _, _ in }
            check("spotify guard: the pick's own click is not a take-over -> Chrome gets the front back (\(trig.after), \(trig.desk.activations) activates)",
                  trig.after == "Chrome" && trig.desk.activations >= 1 && trig.desk.hides >= 1)
            // A later click on another app still stands the guard down, also after the pick's own click.
            let later = pick(running: true, trigger: true, afterTap: clickZalo) { desk, runner in runner.jumps = [0.5]; desk.nextAfterHide = nil }
            check("spotify guard: a later click on another app still ends the give-back -> Zalo stays, no activate, no open (\(later.after))",
                  later.after == "Zalo" && later.desk.activations == 0 && later.desk.reopens == 0 && later.desk.hides >= 1)
        }

        let fake = FakeSpotify()
        let svc = SpotifyService(backend: fake, loader: FakeLoader(image: solid(.red)))
        check("spotify: starts notRunning + emerald", svc.state == .notRunning && svc.palette == .standard && svc.cover == nil)

        fake.result = .track(playing)
        svc.refresh()
        wait { svc.cover != nil }
        check("spotify: playing track maps through the service", svc.state == .track(playing))
        check("spotify: cover loaded and palette changed", svc.cover != nil && svc.palette != .standard)

        var paused = playing; paused.isPlaying = false
        fake.result = .track(paused)
        svc.refresh()
        wait { svc.state == .track(paused) }
        check("spotify: paused keeps the cover's palette", svc.state == .track(paused) && svc.palette != .standard
              && svc.palette == DockPalette.from(image: solid(.red)))

        fake.result = .denied
        svc.refresh()
        wait { svc.state == .denied }
        check("spotify: denied maps and has no cover", svc.state == .denied && svc.cover == nil && svc.palette == .standard)

        fake.running = false
        svc.refresh()
        wait { svc.state == .notRunning }
        check("spotify: not running -> no cover, emerald", svc.state == .notRunning && svc.cover == nil && svc.palette == .standard)

        fake.running = true
        fake.result = .stopped
        let before = fake.fetches
        svc.send(.next)
        wait { svc.state == .stopped }
        check("spotify: send calls backend then refreshes", fake.sent == [.next] && fake.fetches > before && svc.state == .stopped)

        fake.running = false
        fake.sent = []
        svc.send(.playPause)
        wait { fake.fetches > before + 1 || svc.state == .notRunning }
        check("spotify: service does not send when not running", fake.sent.isEmpty || fake.sent == [])

        // Palette.
        let red = DockPalette.from(image: solid(NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)))
        let ra = red.accent.usingColorSpace(.sRGB)!
        check("spotify: red cover gives reddish accent", ra.redComponent > ra.greenComponent && ra.redComponent > ra.blueComponent)
        check("spotify: red palette contrast", DockPalette.contrast(red.ink, red.base) >= 7 && DockPalette.contrast(red.accent, red.base) >= 3)
        let grey = DockPalette.from(image: solid(NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)))
        check("spotify: grey palette contrast", DockPalette.contrast(grey.ink, grey.base) >= 7 && DockPalette.contrast(grey.accent, grey.base) >= 3)
        let e = DockPalette.standard
        check("spotify: emerald contrast", DockPalette.contrast(e.ink, e.base) >= 7 && DockPalette.contrast(e.accent, e.base) >= 3)

        // Guards: every kind of cover keeps the ink at 4.5:1 on the flat path's solid base, the accent at 3:1 on the base,
        // the text on an accent fill at 4.5:1, and two accents that differ (hue gap or tone gap). Text on the glass is not
        // here: the system picks it (hierarchical styles), checked only on a real screen.
        let covers: [(String, NSImage)] = [
            ("bright pastel", EdgeDockFixtures.coverBright()), ("bright yellow", solid(NSColor(srgbRed: 1, green: 1, blue: 0.2, alpha: 1))),
            ("white", solid(.white)), ("dark", EdgeDockFixtures.coverDark()), ("black", solid(.black)),
            ("grey", EdgeDockFixtures.coverGrey()), ("pale grey", solid(NSColor(srgbRed: 0.52, green: 0.5, blue: 0.5, alpha: 1))),
            ("one colour", EdgeDockFixtures.coverSingle()), ("one blue", solid(NSColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1))),
            ("blue", EdgeDockFixtures.coverBlue()),
        ]
        var worstInk = CGFloat.infinity, worstAccent = CGFloat.infinity, failed: [String] = []
        for (name, image) in covers {
            let p = DockPalette.from(image: image)
            let ink = DockPalette.contrast(p.ink, p.base)
            let acc = min(DockPalette.contrast(p.accent, p.base), DockPalette.contrast(p.accent2, p.base))
            worstInk = min(worstInk, ink); worstAccent = min(worstAccent, acc)
            if ink < DockPalette.minInkContrast || acc < 3 || !DockPalette.accentsDiffer(p.accent, p.accent2) { failed.append(name) }
        }
        check("spotify: every cover kind keeps flat ink 4.5:1 (worst \(String(format: "%.2f", worstInk))), accents 3:1 (worst \(String(format: "%.2f", worstAccent))) and two different accents (failed: \(failed))",
              failed.isEmpty)
        // Text on an accent fill (play-pause, Done, Add): emerald, every cover kind above, and solid covers at 12 hues x
        // 3 saturations x 3 brightnesses plus greys.
        var fills: [(String, DockPalette)] = [("standard", .standard)] + covers.map { ($0.0, DockPalette.from(image: $0.1)) }
        for h in 0..<12 { for s in [0.3, 0.65, 1.0] { for b in [0.35, 0.7, 1.0] {
            fills.append(("h\(h) s\(s) b\(b)", DockPalette.from(image: solid(NSColor(hue: CGFloat(h) / 12, saturation: CGFloat(s),
                                                                                     brightness: CGFloat(b), alpha: 1)))))
        } } }
        for g in [0.0, 0.25, 0.5, 0.75, 1.0] {
            fills.append(("grey \(g)", DockPalette.from(image: solid(NSColor(srgbRed: g, green: g, blue: g, alpha: 1)))))
        }
        let onAccent = fills.map { ($0.0, DockPalette.contrast($0.1.onAccent, $0.1.accent)) }
        let worstFill = onAccent.min { $0.1 < $1.1 }!
        check("spotify: text on the accent fill keeps 4.5:1 for \(fills.count) palettes (worst \(String(format: "%.2f", worstFill.1)) at \(worstFill.0))",
              worstFill.1 >= DockPalette.minInkContrast)
        check("spotify: text on a fill is black on a light fill, white on a dark one",
              DockPalette.onFill(.white) == NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
              && DockPalette.onFill(NSColor(srgbRed: 0.05, green: 0.1, blue: 0.6, alpha: 1)) == NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        let greyP = DockPalette.from(image: EdgeDockFixtures.coverGrey())
        let blueP = DockPalette.from(image: EdgeDockFixtures.coverBlue())
        check("spotify: the grey cover gets a tone gap of \(String(format: "%.2f", DockPalette.contrast(greyP.accent, greyP.accent2))) between its accents",
              DockPalette.contrast(greyP.accent, greyP.accent2) >= DockPalette.minToneContrast)
        // One accent per cover (2026-11-26): the second colour is a near-grey of the same hue, told apart by tone.
        let single = DockPalette.from(image: EdgeDockFixtures.coverSingle())
        check("spotify: the single colour cover's second colour is a grey told apart by tone (\(String(format: "%.2f", DockPalette.contrast(single.accent, single.accent2))):1)",
              DockPalette.accentsDiffer(single.accent, single.accent2) && DockPalette.contrast(single.accent, single.accent2) >= DockPalette.minToneContrast)
        check("spotify: a blue cover gives a bluish palette, a grey cover a neutral one",
              blueP.base.usingColorSpace(.sRGB)!.blueComponent > blueP.base.usingColorSpace(.sRGB)!.redComponent
              && abs(greyP.base.usingColorSpace(.sRGB)!.redComponent - greyP.base.usingColorSpace(.sRGB)!.blueComponent) < 0.01)

        // No flash between two songs: the shown palette stays until the next cover has loaded, and when it never loads.
        final class HeldLoader: DockImageLoader {
            var held: [(URL, (NSImage?) -> Void)] = []
            func load(_ url: URL, completion: @escaping (NSImage?) -> Void) { held.append((url, completion)) }
        }
        let held = HeldLoader()
        let songA = SpotifyTrack(title: "A", artist: "x", artworkURL: URL(string: "https://i.scdn.co/image/a"), isPlaying: true)
        let songB = SpotifyTrack(title: "B", artist: "x", artworkURL: URL(string: "https://i.scdn.co/image/b"), isPlaying: true)
        let songC = SpotifyTrack(title: "C", artist: "x", artworkURL: URL(string: "https://i.scdn.co/image/c"), isPlaying: true)
        let fb = FakeSpotify()
        let flip = SpotifyService(backend: fb, loader: held)
        var seen: [DockPalette] = []
        let watch = flip.$palette.sink { seen.append($0) }
        func settle(_ track: SpotifyTrack, loads: Int) {
            fb.result = .track(track)
            flip.refresh()
            wait { flip.state == .track(track) && held.held.count == loads }
        }
        settle(songA, loads: 1)
        held.held[0].1(solid(NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)))
        let paletteA = flip.palette
        check("spotify: song A's cover sets its palette", paletteA != .standard)
        seen = []
        settle(songB, loads: 2)
        check("spotify: while song B's cover loads the palette stays A's", flip.palette == paletteA && !seen.contains(.standard))
        held.held[1].1(solid(NSColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1)))
        let paletteB = flip.palette
        check("spotify: song B's cover then replaces it in one step, never through emerald",
              paletteB != paletteA && paletteB != .standard && !seen.contains(.standard) && seen == [paletteB])
        seen = []
        settle(songC, loads: 3)
        held.held[2].1(nil)
        check("spotify: a cover that fails to load keeps the previous palette", flip.palette == paletteB && !seen.contains(.standard))
        fb.result = .track(SpotifyTrack(title: "C", artist: "x", artworkURL: songC.artworkURL, isPlaying: false))
        flip.refresh()
        wait { flip.state == .track(SpotifyTrack(title: "C", artist: "x", artworkURL: songC.artworkURL, isPlaying: false)) }
        check("spotify: paused keeps the palette shown (no reset)", flip.palette == paletteB)
        fb.running = false
        flip.refresh()
        wait { flip.palette == .standard }
        check("spotify: Spotify closed returns exactly the default palette", flip.palette == .standard)
        watch.cancel()
        check("spotify: the palette crossfade is one 0.4 s token", Motion.edgePalette == Animation.easeInOut(duration: 0.4))

        // Loader and parsing.
        check("spotify: loader accepts spotify https hosts",
              LiveDockImageLoader.isAllowed(URL(string: "https://i.scdn.co/x")!) && LiveDockImageLoader.isAllowed(URL(string: "https://a.spotifycdn.com/x")!))
        check("spotify: loader rejects other host and http",
              !LiveDockImageLoader.isAllowed(URL(string: "https://evil.com/x")!) && !LiveDockImageLoader.isAllowed(URL(string: "https://evilscdn.co/x")!)
              && !LiveDockImageLoader.isAllowed(URL(string: "http://i.scdn.co/x")!))
        let d = LiveSpotifyBackend.delimiter
        check("spotify: parse playing", LiveSpotifyBackend.parse("playing\(d)T\(d)A\(d)https://i.scdn.co/a") ==
              .track(SpotifyTrack(title: "T", artist: "A", artworkURL: URL(string: "https://i.scdn.co/a"), isPlaying: true)))
        check("spotify: parse stopped", LiveSpotifyBackend.parse("stopped") == .stopped)

        // Round 19 S3: the Space probe (pure parts only; no row runs it, sends a script or opens a URL).
        typealias P = SpotifyProbe
        let ok = ["MERLIN_FOCUS_LOG": "/tmp/merlin-probe/probe-S1.log"]
        check("probe: refuses with no MERLIN_FOCUS_LOG, an empty or blank one, a relative one, or one in Application Support",
              P.refusal(env: [:]) != nil && P.refusal(env: ["MERLIN_FOCUS_LOG": ""]) != nil && P.refusal(env: ["MERLIN_FOCUS_LOG": "  "]) != nil
              && P.refusal(env: ["MERLIN_FOCUS_LOG": "probe.log"]) != nil
              && P.refusal(env: ["MERLIN_FOCUS_LOG": "/Users/x/Library/Application Support/Merlin/spotify-focus.log"]) != nil
              && P.refusal(env: ok) == nil && P.config(env: [:]).config == nil)
        let ceiling = SpotifyFocusGuard.Timing.live.ceiling
        check("probe: the gap between picks is the guard ceiling + 1 s after the send (13 s live; V3 + its 1 s hide); a cold pick also waits for the launch",
              P.gap(for: .v1, ceiling: ceiling) == ceiling + 1 && P.gap(for: .v1, ceiling: 12) == 13
              && P.gap(for: .v2, ceiling: 12) == 13 && P.gap(for: .v3, ceiling: 12) == 14
              && P.gap(for: .cold, ceiling: 12) == SpotifyService.launchLimit + 4 + 13)
        check("probe: its own end time is max(seconds, delay + picks * gap + ceiling + 1)",
              P.endTime(seconds: 3, delay: 3, picks: 3, gap: 13, ceiling: 12) == 55
              && P.endTime(seconds: 100, delay: 3, picks: 3, gap: 13, ceiling: 12) == 100
              && P.endTime(seconds: 3, delay: 3, gaps: [13, 13, 13], ceiling: 12) == 55
              && P.endTime(seconds: 3, delay: 0, gaps: [], ceiling: 12) == 13)
        let full = P.config(env: ok.merging(["MERLIN_PROBE_MODE": "guard", "MERLIN_PROBE_SEND": "v1,v2,v3", "MERLIN_PROBE_PICKS": "2",
                                             "MERLIN_PROBE_DELAY": "4", "MERLIN_PROBE_ROW": "S2; rm"]) { $1 }).config
        check("probe: the settings read mode, variants, picks, delay and a clean row label; no MERLIN_PROBE_SEND sends nothing",
              full?.mode == .guarded && full?.variants == [.v1, .v2, .v3] && full?.picks == 2 && full?.delay == 4 && full?.row == "S2rm"
              && full?.sends == [.v1, .v1, .v2, .v2, .v3, .v3]
              && P.config(env: ok).config?.variants == [] && P.config(env: ok).config?.mode == .observe
              && P.config(env: ok.merging(["MERLIN_PROBE_SEND": "1"]) { $1 }).config?.variants == [.v1]
              && P.config(env: ok.merging(["MERLIN_PROBE_SEND": "v1,open"]) { $1 }).config == nil
              && P.config(env: ok.merging(["MERLIN_PROBE_MODE": "fix"]) { $1 }).config == nil
              && P.config(env: ok.merging(["MERLIN_PROBE_PICKS": "50"]) { $1 }).config?.picks == 5)
        check("probe: the one fixed URI is a valid track URI, and V1 is today's play track script",
              SpotifyTrackURI.isValid(P.probeURI)
              && LiveSpotifyBackend.source(for: .playTrack(P.probeURI)) == "tell application id \"com.spotify.client\" to play track \"\(P.probeURI)\"")
        check("probe: a pick line names only running and the error; -1743 or not running stops the row",
              P.pickLine(1, .v1, running: true, error: nil) == "pick 1 (V1): running true, error none"
              && P.pickLine(2, .v2, running: false, error: -1743) == "pick 2 (V2): running false, error -1743"
              && P.aborts(running: true, error: -1743) && P.aborts(running: false, error: nil) && !P.aborts(running: true, error: nil)
              && !P.aborts(running: true, error: -1728))
        check("probe: a defaults value is one short word, unset when missing",
              P.shortValue(nil) == "unset" && P.shortValue("1\n") == "1" && P.shortValue("") == "unset" && P.shortValue("0; x") == "0")
        let probeSrc = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("SpotifyProbe.swift"), encoding: .utf8)) ?? ""
        // Round 19 S3, P2 (probe repair): pure parts only; no row sends, opens a URL or plays music.
        check("probe P2: a pick with Spotify in front, Spotify active or off the start Space is unclean and skipped",
              P.isClean(onStartSpace: true, spotifyInFront: false, spotifyActive: false)
              && !P.isClean(onStartSpace: true, spotifyInFront: false, spotifyActive: true)
              && !P.isClean(onStartSpace: true, spotifyInFront: true, spotifyActive: false)
              && !P.isClean(onStartSpace: false, spotifyInFront: false, spotifyActive: false)
              && P.uncleanText == "UNCLEAN, pick skipped")
        check("probe P2: observe mode runs one variant per process; guard mode may run several",
              P.config(env: ok.merging(["MERLIN_PROBE_SEND": "v1,v2"]) { $1 }).config == nil
              && P.config(env: ok.merging(["MERLIN_PROBE_SEND": "v1,v2"]) { $1 }).refusal?.contains("one variant") == true
              && P.config(env: ok.merging(["MERLIN_PROBE_SEND": "v2"]) { $1 }).config?.variants == [.v2]
              && P.config(env: ok.merging(["MERLIN_PROBE_SEND": "v1,v2", "MERLIN_PROBE_MODE": "guard"]) { $1 }).config?.variants == [.v1, .v2])
        check("probe P2: a failed send stops the row: V2 on any open error or a closed Spotify, V1/V3 on -1743",
              P.aborts(.v2, running: true, error: -10814) && P.aborts(.v2, running: false, error: nil) && !P.aborts(.v2, running: true, error: nil)
              && P.aborts(.v1, running: true, error: -1743) && !P.aborts(.v1, running: true, error: -1728) && P.aborts(.v3, running: false, error: nil))
        check("probe P2: the player check aborts on -1743 or a closed Spotify, and a cold pick also when the probe track does not play",
              P.playerAborts(.v1, running: true, error: -1743, plays: false) && P.playerAborts(.v1, running: false, error: nil, plays: false)
              && !P.playerAborts(.v1, running: true, error: -1728, plays: false) && !P.playerAborts(.v2, running: true, error: nil, plays: false)
              && P.playerAborts(.cold, running: true, error: nil, plays: false) && !P.playerAborts(.cold, running: true, error: nil, plays: true)
              && P.playerLine(2, plays: true, error: nil) == "pick 2: plays the probe track true, error none")
        let checkSrc = P.playerCheckSource
        check("probe P2: the player check compares the URI inside the script and returns one boolean (no track URI comes back)",
              checkSrc.contains("is \"\(P.probeURI)\"") && checkSrc.contains("considering case") && checkSrc.contains("player state is playing")
              && !checkSrc.contains("&") && !checkSrc.contains("as text")
              && !probeSrc.contains("components(separatedBy: \"|\")") && probeSrc.contains("booleanValue"))
        check("probe P2: the Application Support refusal ignores case (APFS)",
              P.refusal(env: ["MERLIN_FOCUS_LOG": "/Users/x/library/application SUPPORT/Merlin/x.log"]) != nil
              && P.refusal(env: ["MERLIN_FOCUS_LOG": "/Users/x/Library/Logs/merlin-probe/S1.log"]) == nil)
        let spot = P.WindowOwner(pid: 700, name: "Spotify", layer: 0), edit = P.WindowOwner(pid: 701, name: "TextEdit", layer: 0)
        check("probe R7: a Spotify window on the active Space is an on-screen layer-0 window of its pid (owner only, never a title)",
              P.spotifyWindowOnSpace([edit, spot], spotifyPID: 700) && !P.spotifyWindowOnSpace([edit], spotifyPID: 700)
              && !P.spotifyWindowOnSpace([P.WindowOwner(pid: 700, name: "Spotify", layer: 25)], spotifyPID: 700)
              && P.spotifyWindowOnSpace([P.WindowOwner(pid: 700, name: nil, layer: 0)], spotifyPID: 700)
              && P.spotifyWindowLine(2, onSpace: false) == "pick 2: Spotify window on the active Space false"
              && !probeSrc.contains("kCGWindowName"))
        let merlins: [(pid: pid_t, bundle: String?, name: String?)] = [(10, "app.merlin", "Merlin"), (11, "app.merlin", "Merlin"), (12, "x.other", "Other")]
        check("probe R7: another Merlin (not this probe) gives one confound line; none gives no line",
              P.otherMerlins(merlins, me: 10, bundle: "app.merlin") == 1 && P.otherMerlins(Array(merlins.prefix(1)), me: 10, bundle: "app.merlin") == 0
              && P.otherMerlins(merlins, me: 99, bundle: nil) == 2
              && P.confoundLine(1)?.hasPrefix("confound: ") == true && P.confoundLine(0) == nil)
        check("probe P2: the log names who started the probe (launchd parent = LaunchServices)",
              P.startedBy(parentPID: 1) == "launchservices" && P.startedBy(parentPID: 4242) == "terminal"
              && probeSrc.contains("started by: "))
        check("probe: it reads the Mission Control keys with defaults read only, and never reads the library",
              !probeSrc.isEmpty && probeSrc.contains("[\"read\"] + args") && !probeSrc.contains("\"write\"")
              && !probeSrc.contains("SpotifySongs") && !probeSrc.contains("saved track") && !probeSrc.contains("fetchSource"))
    }
}
