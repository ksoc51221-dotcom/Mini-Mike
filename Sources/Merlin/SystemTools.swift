import AppKit
import CoreWLAN
import IOKit.ps

// Round 18, W2: fixed system tools for the agent loop, so a common Mac job needs no script (and no script's yes):
// volume_set, appearance_set, mac_status, open_url, open_folder, screenshot, lock_screen (no yes), and files_folder
// (make a folder, move files into a folder, empty the Trash: each asks first and shows exactly what will happen).
// Every argument is typed (an enum, a number, a bool, a known folder, a plain folder name); no tool takes script or
// shell text. A tool that needs a macOS permission Merlin doesn't have fails with one plain line naming it; Merlin
// never clicks a macOS prompt, and never asks for or retries one. The live backend does nothing in a test process.

/// Whether Merlin may control an app (macOS Automation): `notAsked` lets macOS show its own prompt once.
enum SystemAccess { case granted, denied, notAsked }

/// What the tools do on the Mac. Tests and the review table use a stand-in that records calls.
struct SystemBackend {
    /// (action set|up|down|mute|unmute, level or step) → a line.
    var volume: (String, Int?) -> AgentToolResult
    var appearance: (Bool) -> AgentToolResult
    /// (battery|wifi|volume|all) → a line.
    var status: (String) -> AgentToolResult
    /// Opens an http(s) address in the default browser.
    var openURL: (URL) -> AgentToolResult
    /// Shows a folder in Finder, or selects a file in Finder (never opens it).
    var reveal: (URL) -> AgentToolResult
    /// Saves a picture of the screen to that file.
    var screenshot: (URL) -> AgentToolResult
    var lock: () -> AgentToolResult
    var makeFolder: (URL) -> AgentToolResult
    /// The visible plain files at the top of a folder; nil: the folder can't be read.
    var listFiles: (URL) -> [URL]?
    /// Moves exactly these files into that folder (made if needed); a file of the same name there is never replaced.
    var move: ([URL], URL) -> AgentToolResult
    /// How many items the Trash holds; nil: unknown.
    var trashCount: () -> Int?
    var emptyTrash: () -> AgentToolResult
    /// The yes/no dialog of `files_folder`.
    var confirm: (AgentQuestion) -> Bool
    var exists: (URL) -> (exists: Bool, isFolder: Bool)
    var isPackage: (URL) -> Bool
    /// Screen Recording, checked without a prompt.
    var screenAccess: () -> Bool
    /// Automation of an app by bundle id, checked without a prompt.
    var automation: (String) -> SystemAccess
    var home: URL

    static let live = SystemBackend(
        volume: { a, l in SystemTools.guarded { SystemTools.liveVolume(a, l) } },
        appearance: { d in SystemTools.guarded { SystemTools.liveAppearance(d) } },
        status: { w in SystemTools.guarded { SystemTools.liveStatus(w) } },
        openURL: { u in SystemTools.guarded { SystemTools.liveOpen(u) } },
        reveal: { u in SystemTools.guarded { SystemTools.liveReveal(u) } },
        screenshot: { u in SystemTools.guarded { SystemTools.liveScreenshot(u) } },
        lock: { SystemTools.guarded { SystemTools.liveLock() } },
        makeFolder: { u in SystemTools.guarded { SystemTools.liveMakeFolder(u) } },
        listFiles: { u in SystemTools.liveOff ? nil : SystemTools.liveList(u) },
        move: { us, to in SystemTools.guarded { SystemTools.liveMove(us, to) } },
        trashCount: { SystemTools.liveOff ? nil : SystemTools.liveTrashCount() },
        emptyTrash: { SystemTools.guarded { SystemTools.liveEmptyTrash() } },
        confirm: { q in SystemTools.liveOff ? false : AgentDialog.ask(q) },
        exists: { u in
            var dir: ObjCBool = false
            let e = FileManager.default.fileExists(atPath: u.path, isDirectory: &dir)
            return (e, e && dir.boolValue)
        },
        isPackage: { u in NSWorkspace.shared.isFilePackage(atPath: u.path) },
        screenAccess: { SystemTools.liveOff ? false : ScreenCapture.hasPermission },
        automation: { b in SystemTools.liveOff ? .denied : SystemTools.liveAutomation(b) },
        home: FileManager.default.homeDirectoryForCurrentUser)
}

enum SystemTools {
    static let names = ["volume_set", "appearance_set", "mac_status", "open_url", "open_folder", "screenshot", "lock_screen", "files_folder"]

    /// A test or review process (`--unittest`, `--agentreview`, `--agenttest`, `--workertest`): the live backend
    /// refuses every effect, whatever a test forgot to fake.
    static let liveOff: Bool = CommandLine.arguments.contains { ["--unittest", "--agentreview", "--agenttest", "--workertest"].contains($0) }
    static let testLine = "This is a test run: Merlin changes nothing on the Mac."
    static func guarded(_ work: () -> AgentToolResult) -> AgentToolResult {
        liveOff ? AgentToolResult(text: testLine, isError: true) : work()
    }

    /// Repair W2r, M2: the tools that act on the Mac work only in a run Merlin starts himself now (a user run that is
    /// not a hand-off): a routine, an event run, an asked agent or a `start_agent` job gets mac_status only.
    static let attendedOnly: Set<String> = Set(names).subtracting(["mac_status"])
    static let attendedOnlyLine = "This tool works only in a task you ask for yourself at the Mac, not in a routine, an event or an agent's own run."
    /// The longest address open_url takes (the rule check and its verdict memory see all of it).
    static let maxURL = 500

    static let screenRecordingLine = "Merlin needs Screen Recording permission: System Settings > Privacy & Security > Screen Recording."
    static let systemEventsLine = "Merlin needs permission to control System Events: System Settings > Privacy & Security > Automation."
    static let finderLine = "Merlin needs permission to control Finder: System Settings > Privacy & Security > Automation."
    static func filesLine(_ place: String) -> String {
        "Merlin needs access to your \(place) folder: System Settings > Privacy & Security > Files and Folders."
    }
    static let systemEventsID = "com.apple.systemevents"
    static let finderID = "com.apple.finder"

    static let volumeActions = ["set", "up", "down", "mute", "unmute"]
    static let statusKinds = ["battery", "wifi", "volume", "all"]
    static let folderNames = ["downloads", "desktop", "documents", "home", "applications", "pictures"]
    static let filePlaces = ["desktop", "documents", "downloads"]
    static let shotPlaces = ["desktop", "pictures"]
    static let engines = ["google", "duckduckgo", "bing", "youtube"]
    static let fileKinds = ["screenshots", "images", "pdfs", "videos", "audio", "archives", "documents"]
    /// At most this many files move in one step (every name shows in the yes dialog).
    static let maxMove = 50

    // MARK: Pure parts

    /// A number argument (a JSON number or its text), whole.
    static func number(_ v: Any?) -> Int? {
        // Repair W2r, M1: a value outside ±1,000,000 is refused before any conversion (Int(1e300) traps).
        let limit = 1_000_000
        // Round 18, F1.1: a range compare, never abs() (abs(Int.min) traps).
        let range = -limit...limit
        if let i = v as? Int { return range.contains(i) ? i : nil }
        if let d = v as? Double { return d.isFinite && d >= -Double(limit) && d <= Double(limit) ? Int(d.rounded()) : nil }
        if let s = v as? String, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return range.contains(i) ? i : nil }
        return nil
    }

    /// Round 18, F1.1: a model-given Double as a whole number inside ±`limit`, or nil (NaN, infinity and huge values
    /// never reach `Int(_:)`, which traps on them).
    static func whole(_ d: Double, limit: Int = 1_000_000) -> Int? {
        d.isFinite && d >= -Double(limit) && d <= Double(limit) ? Int(d.rounded()) : nil
    }

    /// A bool argument (true/false, or its text); nil for anything else.
    static func bool(_ v: Any?) -> Bool? {
        if let b = v as? Bool { return b }
        switch (v as? String)?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true"?: return true
        case "false"?: return false
        default: return nil
        }
    }

    /// Why a volume call is refused, or nil. set: a level 0 to 100; up/down: an optional step 1 to 100.
    static func volumeProblem(_ action: String, _ level: Int?) -> String? {
        guard volumeActions.contains(action) else { return "action must be set, up, down, mute or unmute." }
        if action == "set" {
            guard let level, (0...100).contains(level) else { return "set needs a level from 0 to 100." }
        }
        if action == "up" || action == "down", let level, !(1...100).contains(level) { return "The step must be 1 to 100." }
        return nil
    }

    /// An http or https address, or nil. A bare host ("youtube.com", maybe with a path) gets https. Every other scheme
    /// (shortcuts:, sms:, tel:, file:, javascript:, data:, …), a host:port with no scheme, an address with a user or
    /// password, spaces and an empty host are refused. The scheme is read from the parsed parts, never from a prefix.
    static func webURL(_ raw: String) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= maxURL, s.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        var text = s
        if s.range(of: "://") == nil {
            guard s.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(/.*)?$"#, options: .regularExpression) != nil else { return nil }
            text = "https://" + s
        }
        guard let c = URLComponents(string: text), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, let url = c.url else { return nil }
        return url
    }

    /// A search page's address, built from parts: the words are one encoded query item ("&", "=", "?" and "#" too).
    static func searchURL(_ query: String, engine: String) -> URL? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let e: (host: String, path: String, key: String)
        switch engine.lowercased() {
        case "google": e = ("www.google.com", "/search", "q")
        case "duckduckgo": e = ("duckduckgo.com", "/", "q")
        case "bing": e = ("www.bing.com", "/search", "q")
        case "youtube": e = ("www.youtube.com", "/results", "search_query")
        default: return nil
        }
        guard !q.isEmpty, q.count <= 300 else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/;:@$,'!*()")
        guard let value = q.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var c = URLComponents()
        c.scheme = "https"
        c.host = e.host
        c.path = e.path
        c.percentEncodedQueryItems = [URLQueryItem(name: e.key, value: value)]
        return c.url
    }

    /// Repair W2r, M3 (a): a host on this Mac or the local network, or an IP literal: localhost, *.localhost, *.local,
    /// a name with no dot, an IPv4 or IPv6 literal, a bare number (2130706433) or a hex part (0x7f.1).
    static func isLocalHost(_ raw: String) -> Bool {
        let h = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if h.isEmpty || h.contains(":") { return true }
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || !h.contains(".") { return true }
        // Round 18, F1.4: home-network names. A public name that resolves to a local address (a nip.io name such as
        // 10.0.0.5.nip.io) is a recorded limit: Merlin checks the name, never the address it resolves to.
        let homeNames = ["lan", "home", "internal", "intranet", "corp", "box", "localdomain", "home.arpa"]
        if homeNames.contains(where: { h == $0 || h.hasSuffix("." + $0) }) { return true }
        let last = h.split(separator: ".").last.map(String.init) ?? h
        return last.allSatisfy(\.isNumber) || h.split(separator: ".").contains { $0.hasPrefix("0x") }
    }

    /// Repair W2r, M3 (b): the whole host (without "www.") stands in the user's words as one name: "files.example.net"
    /// in "open files.example.net/papers" yes; "example.net" there, or "youtube.com" in "open YouTube", no.
    static func hostInWords(_ host: String, _ words: String) -> Bool {
        var h = host.lowercased()
        if h.hasPrefix("www.") { h = String(h.dropFirst(4)) }
        guard !h.isEmpty else { return false }
        // F1.4: a host right after "@" or the full-width "＠" ("email bob@evil.com") is part of an address, not a site Merlin named.
        return words.lowercased().range(of: "(?<![\\w.@＠-])(www\\.)?" + NSRegularExpression.escapedPattern(for: h) + "(?![\\w-]|\\.[\\w-])",
                                        options: .regularExpression) != nil
    }

    /// Repair W2r, L3: the file, or "name (2).ext", "name (3).ext", … the first that doesn't exist (never a replace).
    static func freeURL(_ u: URL, _ exists: (URL) -> Bool) -> URL {
        guard exists(u) else { return u }
        let dir = u.deletingLastPathComponent(), ext = u.pathExtension, base = u.deletingPathExtension().lastPathComponent
        for n in 2...999 {
            let c = dir.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : "." + ext))
            if !exists(c) { return c }
        }
        return dir.appendingPathComponent("\(base) \(UUID().uuidString)" + (ext.isEmpty ? "" : "." + ext))
    }

    /// Repair W2r, L4: the lock's line from what happened: the login call's result (0: locked; nil: no such call), and
    /// the display-sleep fallback's (nil: not tried).
    static func lockLine(call: Int32?, fallbackOK: Bool?) -> AgentToolResult {
        if call == 0 { return AgentToolResult(text: "The screen is locked.", isError: false) }
        if fallbackOK == true { return AgentToolResult(text: "The display is asleep; the Mac locks it if it asks for the password at once after sleep.", isError: false) }
        return AgentToolResult(text: "The screen didn't lock.", isError: true)
    }

    /// A known folder by its name, or nil.
    static func folder(_ name: String, home: URL) -> URL? {
        switch name.lowercased() {
        case "downloads": return home.appendingPathComponent("Downloads")
        case "desktop": return home.appendingPathComponent("Desktop")
        case "documents": return home.appendingPathComponent("Documents")
        case "pictures": return home.appendingPathComponent("Pictures")
        case "home": return home
        case "applications": return URL(fileURLWithPath: "/Applications")
        default: return nil
        }
    }

    /// The folder's name as the user sees it ("Desktop").
    static func label(_ name: String) -> String { name == "home" ? "home folder" : name.prefix(1).uppercased() + name.dropFirst().lowercased() }

    /// A plain folder name (1 to 80 characters, no "/", ":", no leading dot, no control character), trimmed; else nil.
    static func folderName(_ raw: String) -> String? {
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(n.count), !n.hasPrefix("."), !n.contains("/"), !n.contains(":"),
              n.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return n
    }

    static let packageExtensions: Set<String> = ["app", "bundle", "pkg", "mpkg", "framework", "plugin", "kext", "prefpane", "appex", "xpc",
                                                 "workflow", "action", "saver", "qlgenerator", "mdimporter", "photoslibrary", "musiclibrary", "component"]

    /// A path that is (or is inside) an app or another bundle, by its name.
    static func isPackagePath(_ path: String) -> Bool {
        URL(fileURLWithPath: path).pathComponents.contains { packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "tif", "webp", "bmp"]

    /// Whether a file's name is of that kind (and holds `contains`, any case, when given). An unknown kind: no file.
    static func matches(_ fileName: String, kind: String, contains: String) -> Bool {
        let n = fileName.lowercased(), ext = (n as NSString).pathExtension
        let c = contains.trimmingCharacters(in: .whitespaces).lowercased()
        if !c.isEmpty, !n.contains(c) { return false }
        switch kind {
        case "screenshots": return (n.hasPrefix("screenshot") || n.hasPrefix("screen shot")) && imageExtensions.contains(ext)
        case "images": return imageExtensions.contains(ext)
        case "pdfs": return ext == "pdf"
        case "videos": return ["mov", "mp4", "m4v", "avi", "mkv", "webm"].contains(ext)
        case "audio": return ["mp3", "m4a", "wav", "aac", "flac", "aiff", "aif"].contains(ext)
        case "archives": return ["zip", "rar", "7z", "tar", "gz", "tgz", "dmg"].contains(ext)
        case "documents": return ["doc", "docx", "pages", "txt", "rtf", "md", "key", "ppt", "pptx", "numbers", "xls", "xlsx", "csv", "odt"].contains(ext)
        default: return false
        }
    }

    static func screenshotName(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: d)).png"
    }

    /// A path as the user sees it (~ for home).
    static func say(_ u: URL, home: URL) -> String {
        u.path == home.path ? "~" : u.path.hasPrefix(home.path + "/") ? "~" + u.path.dropFirst(home.path.count) : u.path
    }

    /// The longest `search` open_url takes (the same limit `searchURL` keeps, checked before the rule check sees it).
    static let maxSearch = 300

    /// A rule's forced dialog: the step's own typed arguments. Round 18, F1.4: the address and its host come FIRST and are
    /// never cut (a long other argument cannot push them out); only the other arguments are cut.
    static func describe(_ args: [String: Any]) -> String {
        func text(_ v: Any?) -> String { v.map { "\($0)" } ?? "" }
        var head: [String] = []
        if let u = args["url"] {
            head.append("url: " + text(u))
            if let raw = u as? String, let host = webURL(raw)?.host { head.append("host: " + host) }
        }
        let rest = args.keys.sorted().filter { $0 != "url" }.map { "\($0): \(text(args[$0]))" }.joined(separator: ", ")
        return (head + (rest.isEmpty ? [] : [AgentChrome.short(rest, maxURL + 200)])).joined(separator: ", ")
    }

    // MARK: Live (never in a test process: `guarded`)

    /// Runs AppleScript in Merlin (on the main thread): its result, or the error number.
    static func appleScript(_ source: String) -> (text: String?, error: Int?) {
        let run = { () -> (String?, Int?) in
            var err: NSDictionary?
            guard let s = NSAppleScript(source: source) else { return (nil, -1) }
            let out = s.executeAndReturnError(&err)
            if let err { return (nil, (err[NSAppleScript.errorNumber] as? Int) ?? -1) }
            return (out.stringValue ?? "", nil)
        }
        return onMain(run)
    }

    static func onMain<T>(_ work: () -> T) -> T { Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work) }

    static func currentVolume() -> (level: Int?, muted: Bool) {
        let v = appleScript("output volume of (get volume settings)").text.flatMap { Int($0) }
        let m = appleScript("output muted of (get volume settings)").text == "true"
        return (v, m)
    }

    static func liveVolume(_ action: String, _ level: Int?) -> AgentToolResult {
        let script: String
        switch action {
        case "mute": script = "set volume with output muted"
        case "unmute": script = "set volume without output muted"
        case "set": script = "set volume without output muted\nset volume output volume \(min(max(level ?? 0, 0), 100))"
        default:
            guard let now = currentVolume().level else { return AgentToolResult(text: "This sound output has no volume Merlin can change.", isError: true) }
            let step = level ?? 10
            script = "set volume without output muted\nset volume output volume \(min(max(now + (action == "up" ? step : -step), 0), 100))"
        }
        if let e = appleScript(script).error { return AgentToolResult(text: "The volume didn't change (error \(e)).", isError: true) }
        let after = currentVolume()
        if after.muted { return AgentToolResult(text: "The sound is muted.", isError: false) }
        return AgentToolResult(text: after.level.map { "The volume is now \($0)%." } ?? "The volume changed.", isError: false)
    }

    static func liveAppearance(_ dark: Bool) -> AgentToolResult {
        let r = appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)")
        if r.error == -1743 { return AgentToolResult(text: systemEventsLine, isError: true) }
        if let e = r.error { return AgentToolResult(text: "The appearance didn't change (error \(e)).", isError: true) }
        return AgentToolResult(text: dark ? "Dark mode is on." : "Light mode is on.", isError: false)
    }

    static func liveBattery() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return "Merlin couldn't read the battery." }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0, max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            let pct = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return "Battery \(pct)%" + (charging ? ", charging." : onAC ? ", on power." : ", on battery.")
        }
        return "This Mac has no battery."
    }

    static func liveWiFi() -> String {
        // Power state only: no network name (that would need Location permission).
        guard let i = CWWiFiClient.shared().interface() else { return "This Mac has no Wi-Fi." }
        return i.powerOn() ? "Wi-Fi is on." : "Wi-Fi is off."
    }

    static func liveStatus(_ what: String) -> AgentToolResult {
        func vol() -> String {
            let v = currentVolume()
            return v.muted ? "The sound is muted." : v.level.map { "Volume \($0)%." } ?? "This sound output has no volume level."
        }
        let parts: [String]
        switch what {
        case "battery": parts = [liveBattery()]
        case "wifi": parts = [liveWiFi()]
        case "volume": parts = [vol()]
        default: parts = [liveBattery(), liveWiFi(), vol()]
        }
        return AgentToolResult(text: parts.joined(separator: " "), isError: false)
    }

    /// In the default browser, never in another app that claims the address.
    static func liveOpen(_ url: URL) -> AgentToolResult {
        let ok: Bool = onMain {
            guard let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return NSWorkspace.shared.open(url) }
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        return AgentToolResult(text: ok ? "Opened \(url.host ?? "the page") in the browser." : "The browser didn't open it.", isError: !ok)
    }

    /// A folder: shown in Finder. A file: selected in Finder. Nothing is opened or launched.
    static func liveReveal(_ u: URL) -> AgentToolResult {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { return AgentToolResult(text: "There is nothing at that path.", isError: true) }
        let ok: Bool = onMain {
            if dir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: u.path) {
                return NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: u.path)
            }
            NSWorkspace.shared.activateFileViewerSelecting([u])
            return true
        }
        return AgentToolResult(text: ok ? "Showing \(u.lastPathComponent) in Finder." : "Finder didn't show it.", isError: !ok)
    }

    static func liveScreenshot(_ u: URL) -> AgentToolResult {
        let r = MacTools.shell("/usr/sbin/screencapture", ["-x", u.path], timeout: 20)
        guard !r.isError, FileManager.default.fileExists(atPath: u.path) else { return AgentToolResult(text: "The screenshot wasn't saved.", isError: true) }
        return AgentToolResult(text: "Saved the screenshot as \(u.lastPathComponent) in \(u.deletingLastPathComponent().lastPathComponent).", isError: false)
    }

    /// The lock screen at once (the login framework's own call, as the menu's Lock Screen); else the display sleeps.
    static func liveLock() -> AgentToolResult {
        typealias Lock = @convention(c) () -> Int32
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            let f = unsafeBitCast(sym, to: Lock.self)
            let code = onMain { f() }
            if code == 0 { return lockLine(call: 0, fallbackOK: nil) }
            return lockLine(call: code, fallbackOK: !MacTools.shell("/usr/bin/pmset", ["displaysleepnow"], timeout: 10).isError)
        }
        return lockLine(call: nil, fallbackOK: !MacTools.shell("/usr/bin/pmset", ["displaysleepnow"], timeout: 10).isError)
    }

    static func liveMakeFolder(_ u: URL) -> AgentToolResult {
        do {
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
            return AgentToolResult(text: "Made the folder \(u.lastPathComponent) in \(u.deletingLastPathComponent().lastPathComponent).", isError: false)
        } catch {
            return AgentToolResult(text: "The folder wasn't made: \(error.localizedDescription)", isError: true)
        }
    }

    static func liveList(_ dir: URL) -> [URL]? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let all = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }
        return all.filter { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return v?.isRegularFile == true && v?.isSymbolicLink != true
        }
    }

    static func liveMove(_ files: [URL], _ into: URL) -> AgentToolResult {
        let fm = FileManager.default
        // Repair W2r, L2: never through a symlinked folder, never a symlinked file.
        func isLink(_ u: URL) -> Bool { (try? fm.attributesOfItem(atPath: u.path)[.type] as? FileAttributeType) == .typeSymbolicLink }
        if isLink(into) { return AgentToolResult(text: "\(into.lastPathComponent) is a link to another place: Merlin moves files only into a real folder.", isError: true) }
        var dir: ObjCBool = false
        if fm.fileExists(atPath: into.path, isDirectory: &dir) {
            guard dir.boolValue else { return AgentToolResult(text: "\(into.lastPathComponent) is a file, not a folder.", isError: true) }
        } else {
            do { try fm.createDirectory(at: into, withIntermediateDirectories: false) }
            catch { return AgentToolResult(text: "The folder wasn't made: \(error.localizedDescription)", isError: true) }
        }
        var moved = 0, kept = 0
        for f in files {
            let to = into.appendingPathComponent(f.lastPathComponent)
            if isLink(f) || fm.fileExists(atPath: to.path) || (try? fm.attributesOfItem(atPath: to.path)) != nil { kept += 1; continue }
            if (try? fm.moveItem(at: f, to: to)) != nil { moved += 1 } else { kept += 1 }
        }
        return AgentToolResult(text: "Moved \(moved) file\(moved == 1 ? "" : "s") into \(into.lastPathComponent)."
                               + (kept > 0 ? " \(kept) stayed where they were (the same name was there already, or the move failed)." : ""), isError: moved == 0)
    }

    /// Counted only when Merlin already controls Finder (never a prompt just to count).
    static func liveTrashCount() -> Int? {
        guard liveAutomation(finderID) == .granted else { return nil }
        return appleScript("tell application \"Finder\" to count items of trash").text.flatMap { Int($0) }
    }

    static func liveEmptyTrash() -> AgentToolResult {
        let r = appleScript("tell application \"Finder\" to empty trash")
        if r.error == -1743 { return AgentToolResult(text: finderLine, isError: true) }
        if let e = r.error { return AgentToolResult(text: "The Trash wasn't emptied (error \(e)).", isError: true) }
        return AgentToolResult(text: "The Trash is empty.", isError: false)
    }

    /// Automation state of an app, never with a prompt (like `AgentEvents.liveMailAccess(ask: false)`).
    static func liveAutomation(_ bundle: String) -> SystemAccess {
        var target = AEAddressDesc()
        let id = Array(bundle.utf8)
        let made = id.withUnsafeBufferPointer { AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, $0.count, &target) }
        guard made == noErr else { return .notAsked }
        defer { AEDisposeDesc(&target) }
        switch AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .notAsked
        }
    }
}
