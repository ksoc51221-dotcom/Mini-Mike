import Foundation

// Chrome, stage 2: the pure rules for clicks and typing in the user's Chrome (no UI, no state). The gate itself is
// `AgentTools.chromeAct`; this file reads the page text Chrome gives back and sorts elements, clicks and keys.
// Everything a page sends is hostile: names and attributes come from the page's author.

/// One element of a page, as read_page or find described it. `role` nil: Merlin can't tell what it is.
struct ChromeElement: Equatable {
    var role: String?
    var name: String
    /// A password, a code, a payment field or a CAPTCHA: Merlin never clicks, fills or types in it.
    var secret: Bool
    /// type=submit (a click sends the form).
    var submit = false
    /// The link's address, when the page text gave one.
    var href: String?
}

enum AgentChrome {
    static let computer = AgentTools.chromePrefix + "computer"
    static let formInput = AgentTools.chromePrefix + "form_input"
    /// The two acting tools: only with both switches on, and every call goes through `AgentTools.chromeAct`.
    static let actTools = [computer, formInput]
    /// At most this many refs are kept for a run.
    static let maxRefs = 2000

    // MARK: Reading the page text

    /// The text of a tool response: an array of {type, text}, an object with "content", or a plain string.
    static func responseText(_ response: Any?) -> String {
        switch response {
        case let s as String: return s
        case let a as [Any]: return a.map(responseText).filter { !$0.isEmpty }.joined(separator: "\n")
        case let d as [String: Any]:
            if let t = d["text"] as? String { return t }
            if let c = d["content"] { return responseText(c) }
            return ""
        default: return ""
        }
    }

    static let roles: [String: String] = {
        var m: [String: String] = [:]
        for r in ["button", "link", "textbox", "searchbox", "combobox", "listbox", "option", "checkbox", "radio", "menuitem", "tab",
                  "switch", "slider", "spinbutton", "heading", "img", "generic", "group", "dialog", "alertdialog", "form", "navigation",
                  "listitem", "row", "cell", "gridcell", "columnheader", "rowheader", "region", "article", "paragraph", "statictext",
                  "treeitem", "menu", "menubar", "toolbar", "banner", "iframe", "separator", "progressbar", "tablist", "tabpanel",
                  "radiogroup", "image", "input", "select", "textarea"] { m[r] = r }
        m["menuitemcheckbox"] = "checkbox"; m["menuitemradio"] = "radio"; m["textarea"] = "textbox"; m["select"] = "combobox"
        m["image"] = "img"
        return m
    }()

    /// Roles where a person types text.
    static let textRoles: Set<String> = ["textbox", "searchbox", "combobox"]
    /// Roles a click changes nothing with until a commit step (a field, a choice, a tab).
    static let freeRoles: Set<String> = ["textbox", "searchbox", "combobox", "listbox", "option", "checkbox", "radio", "tab", "treeitem"]
    /// Roles that act like a button.
    static let buttonRoles: Set<String> = ["button", "menuitem"]

    /// The elements in read_page / find text: ref → element. Any line with `ref_<digits>` outside quotes is one element;
    /// its role is the first known role word outside quotes; its name the first quoted string that is not an attribute
    /// value (else the rest of the line). Two refs outside quotes on a line, or one ref on two lines that differ: unknown.
    static func parse(_ text: String) -> [String: ChromeElement] {
        var out: [String: ChromeElement] = [:]
        var clash: Set<String> = []
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).prefix(20_000) {
            guard let (ref, e) = element(String(raw)) else { continue }
            if let old = out[ref], old != e {
                clash.insert(ref)
                out[ref] = ChromeElement(role: nil, name: "", secret: old.secret || e.secret)
            } else if !clash.contains(ref) {
                out[ref] = e
            }
            if out.count >= maxRefs { break }
        }
        return out
    }

    /// One line → (ref, element), or nil when the line has no ref outside quotes.
    static func element(_ line: String) -> (String, ChromeElement)? {
        guard line.contains("ref_") else { return nil }
        // 1. Mask the quoted strings ("…" with escapes, '…', “…”): the page writes them.
        var quoted: [String] = []
        var skeleton = ""
        var i = line.startIndex
        while i < line.endIndex {
            let c = line[i]
            let close: Character? = c == "\"" ? "\"" : c == "“" ? "”" : nil
            if let close {
                var j = line.index(after: i), body = ""
                var ended = false
                while j < line.endIndex {
                    let d = line[j]
                    if d == "\\" && close == "\"", line.index(after: j) < line.endIndex {
                        body.append(line[line.index(after: j)]); j = line.index(j, offsetBy: 2); continue
                    }
                    if d == close { ended = true; break }
                    body.append(d); j = line.index(after: j)
                }
                quoted.append(body)
                skeleton += " \u{1}\(quoted.count - 1)\u{2} "
                i = ended ? line.index(after: j) : line.endIndex
            } else {
                skeleton.append(c); i = line.index(after: i)
            }
        }
        func unmask(_ s: String) -> String {
            guard s.hasPrefix("\u{1}"), let n = Int(s.dropFirst().prefix { $0 != "\u{2}" }), quoted.indices.contains(n) else { return s }
            return quoted[n]
        }
        // 2. Attributes (key=value) outside quotes; the value may be a masked string.
        var attrs: [String: String] = [:]
        var usedQuotes: Set<String> = []
        let attrRE = #"([A-Za-z][A-Za-z0-9_-]*)\s*=\s*(\x{01}\d+\x{02}|'[^']*'|[^\s\]\)\[,]+)"#
        var rest = skeleton
        while let r = rest.range(of: attrRE, options: .regularExpression) {
            let m = String(rest[r])
            let eq = m.firstIndex(of: "=")!
            let key = m[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var value = m[m.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\u{1}") { usedQuotes.insert(value); value = unmask(value) }
            else if value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            // `ref=ref_12` keeps its ref in the line; any other attribute leaves it.
            rest.replaceSubrange(r, with: key == "ref" ? " \(value) " : " ")
            if key != "ref", attrs[key] == nil { attrs[key] = value }
        }
        // 3. The ref: exactly one outside quotes.
        let refs = matches(#"ref_\d+"#, in: rest)
        guard let ref = refs.first else { return nil }
        let ambiguous = Set(refs).count > 1
        // 4. The name: the first quoted string that is not an attribute's value.
        let masks = matches(#"\x{01}\d+\x{02}"#, in: rest).filter { !usedQuotes.contains($0) }
        let words = rest.replacingOccurrences(of: #"\x{01}\d+\x{02}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"ref_\d+"#, with: " ", options: .regularExpression)
        // 5. The role: the first known role word outside quotes; an attribute `role=` wins.
        let tokens = words.lowercased().split { !$0.isLetter }.map(String.init)
        // A role word on the line wins; `role=` counts only on a line without one (an unquoted name could carry it).
        var role = tokens.lazy.compactMap { roles[$0] }.first ?? attrs["role"].flatMap { roles[$0.lowercased()] }
        var name: String
        if let first = masks.first { name = unmask(first) } else {
            var w = words
            if let rw = tokens.first(where: { roles[$0] != nil }), let rr = w.range(of: rw, options: .caseInsensitive) { w.removeSubrange(rr) }
            name = w.trimmingCharacters(in: CharacterSet.alphanumerics.inverted.union(.whitespaces))
        }
        if name.isEmpty, let v = attrs["value"] ?? attrs["aria-label"] ?? attrs["placeholder"] ?? attrs["title"] { name = v }
        name = String(name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).prefix(200))
        let type = attrs["type"]?.lowercased()
        var submit = type == "submit" || type == "image"
        if role == "input" || role == nil && type != nil {
            switch type ?? "text" {
            case "submit", "button", "reset", "image": role = "button"
            case "checkbox": role = "checkbox"
            case "radio": role = "radio"
            case "hidden", "file", "range", "color": role = nil
            default: role = "textbox"
            }
        }
        if role == "input" { role = nil }
        if role == "button" && type == "submit" { submit = true }
        let all = ([role ?? "", name] + attrs.map { "\($0.key)=\($0.value)" } + [words]).joined(separator: " ")
        var e = ChromeElement(role: ambiguous ? nil : role, name: ambiguous ? "" : name, secret: false, submit: submit, href: attrs["href"])
        e.secret = isSecret(all, role: role)
        return (ref, e)
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    // MARK: Blocked elements

    /// Words that block an element of any role: a password, a code, a payment field, a CAPTCHA.
    private static let secretAny = #"\b(?:password|passwords|passwort|passcode|passphrase|one[- ]?time[- ](?:code|password|passcode|pin)|otp|2fa|mfa|totp|verification code|verify code|security code|auth(?:entication)? code|confirmation code|access code|card ?number|card details|cc-(?:number|csc|exp|name)|cvv2?|cvc2?|csc|iban|account number|acct number|sort code|routing number|bsb|swift code|captcha|recaptcha|hcaptcha|i'?m not a robot|i am not a robot|i am human|i'?m human|verify (?:that )?you(?:'re| are) (?:a )?human|are you a robot|current-password|new-password|one-time-code)\b"#
    /// Words that block a field (a place to type), not a button: a PIN, an expiry, a bare "code".
    private static let secretField = #"\b(?:pin|pins|expiry|expiration|exp date|valid thru|mm ?/ ?yy|security number|code)\b"#
    private static let harmlessCode = #"\b(?:zip|postal|post|promo|discount|coupon|voucher|country|area|source|qr|course|class|module|product|tracking|referral)[ -]?code\b"#

    static func isSecret(_ text: String, role: String?) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        if t.range(of: secretAny, options: .regularExpression) != nil { return true }
        guard role == nil || textRoles.contains(role!) || role == "spinbutton" else { return false }
        let cleaned = t.replacingOccurrences(of: harmlessCode, with: " ", options: .regularExpression)
        return cleaned.range(of: secretField, options: .regularExpression) != nil
    }

    static let blockedReason = "Merlin never fills a password, a code, a CAPTCHA or a payment field. The user must do this step."

    // MARK: Clicks

    enum Click: Equatable {
        case free
        /// Ask the user first: the question's title.
        case ask(String)
        case blocked
    }

    /// Words of a step that sends, buys, books, deletes, saves or changes something (whole words, any case).
    private static let commitRE = #"\b(?:send|submit|post|publish|reply|comment|share|pay|buy|purchase|order|checkout|check out|book|reserve|subscribe|donate|transfer|delete|remove|discard|cancel subscription|unsubscribe|confirm|agree|accept|allow|authori[sz]e|grant|save|apply|update|change|sign|sign up|signup|register|log ?in|login|log ?out|logout|sign out|turn in|hand in|mark as done|upload|invite|add to (?:cart|basket|bag)|place|finish|done|yes|ok|okay|continue|proceed|enrol|enroll|join|install|follow|archive|block|report|close account|deactivate)\b"#
    /// A button is free only when EVERY word of its name is one of these (or a number).
    static let safeWords: Set<String> = ["search", "find", "next", "previous", "prev", "back", "forward", "more", "less", "show", "hide",
                                         "expand", "collapse", "open", "view", "close", "cancel", "dismiss", "menu", "filter", "filters",
                                         "sort", "load", "refresh", "today", "calendar", "page", "results", "all", "see", "details",
                                         "options", "the", "a", "an", "of", "to", "go", "and", "older", "newer", "month", "week", "day"]

    static func isCommit(_ name: String) -> Bool {
        name.lowercased().replacingOccurrences(of: "’", with: "'").range(of: commitRE, options: .regularExpression) != nil
    }

    static func isSafeButtonName(_ name: String) -> Bool {
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return !words.isEmpty && words.allSatisfy { safeWords.contains($0) || $0.allSatisfy(\.isNumber) }
    }

    static func unknownTitle(_ host: String) -> String { "Click something on \(host) that Merlin can't identify?" }
    static func clickTitle(_ name: String, _ host: String) -> String { "Click “\(short(name, 80))” on \(host)?" }

    /// A click on an element (nil: a ref Merlin never saw). Blocked → deny; COMMIT, a submit, a button not on the SAFE
    /// list, an unnamed button, or any other role → ask; links, tabs, fields, choices and SAFE buttons → free.
    static func click(_ e: ChromeElement?, host: String) -> Click {
        guard let e else { return .ask(unknownTitle(host)) }
        if e.secret { return .blocked }
        guard let role = e.role else { return .ask(unknownTitle(host)) }
        let named = !e.name.trimmingCharacters(in: .whitespaces).isEmpty
        let ask: Click = named ? .ask(clickTitle(e.name, host)) : .ask(unknownTitle(host))
        if e.submit { return ask }
        if role == "link" { return isCommit(e.name) ? ask : .free }
        if buttonRoles.contains(role) {
            if !named || isCommit(e.name) { return ask }
            return isSafeButtonName(e.name) ? .free : ask
        }
        if freeRoles.contains(role) { return .free }
        return ask
    }

    /// A text field `type` may write in: a known textbox, searchbox or combobox that is not blocked.
    static func isTextField(_ e: ChromeElement?) -> Bool {
        guard let e, let r = e.role else { return false }
        return textRoles.contains(r) && !e.secret
    }

    /// A field `form_input` may set: a text field, or a checkbox, radio or select that is not blocked (not a switch:
    /// a switch can change a setting at once, so it is clicked, and that click asks).
    static func isFormField(_ e: ChromeElement?) -> Bool {
        guard let e, let r = e.role, !e.secret else { return false }
        return textRoles.contains(r) || ["checkbox", "radio", "listbox", "option"].contains(r)
    }

    // MARK: Keys

    enum Key: Equatable {
        case free
        /// Free, and the focus moves (Tab, Escape): `type` needs a new click first.
        case freeMovesFocus
        case ask
        case deny
    }

    static let enterKeys: Set<String> = ["return", "enter", "kp_enter", "\\n", "\n"]
    static let freeKeys: Set<String> = ["arrowup", "arrowdown", "arrowleft", "arrowright", "up", "down", "left", "right", "backspace",
                                        "delete", "home", "end", "pageup", "pagedown", "page_up", "page_down", "prior", "next"]
    static let focusKeys: Set<String> = ["tab", "escape", "esc"]
    static let modifierWords: Set<String> = ["cmd", "command", "ctrl", "control", "alt", "option", "opt", "meta", "win", "windows",
                                             "super", "fn", "hyper"]

    /// `key`'s text (space-separated keys, like "Tab Tab Return"): one combination with cmd/ctrl/alt/meta/win, or one key
    /// outside the lists → deny; Return (or Space on a non-text focus) → ask, unless the focus is a search field.
    static func key(_ text: String, focus: ChromeElement?) -> Key {
        var tokens = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { String($0).lowercased() }
        if text.contains("\n") || text.contains("\r") {
            tokens = tokens.map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty } + ["return"]
        }
        guard !tokens.isEmpty else { return .deny }
        let searchFocus = focus.map { $0.role == "searchbox" || $0.name.lowercased().contains("search") } ?? false
        var result = Key.free
        for t in tokens {
            var k = t
            if t.contains("+") && t != "+" {
                let parts = t.split(separator: "+").map(String.init)
                if parts.contains(where: { modifierWords.contains($0) }) { return .deny }
                guard parts.count == 2, parts[0] == "shift", parts[1] == "tab" else { return .deny }
                k = "tab"
            }
            if enterKeys.contains(k) {
                if !searchFocus { result = .ask }
            } else if k == "space" || k == " " || k == "delete" || k == "backspace" {
                // Outside a text field, Space presses the focused control and Delete can remove the selected item.
                if !isTextField(focus) { result = .ask }
            } else if focusKeys.contains(k) {
                if result == .free { result = .freeMovesFocus }
            } else if !freeKeys.contains(k) {
                return .deny
            }
        }
        return result
    }

    /// True when the key text presses Return (the form may be sent, a new page may load).
    static func pressesReturn(_ text: String) -> Bool {
        text.contains("\n") || text.split(whereSeparator: { $0 == " " }).contains { enterKeys.contains(String($0).lowercased()) }
    }

    // MARK: Hosts

    /// True when the user's own words name the host: the whole host (without www.), or its first label or its main
    /// label ("teams" or "microsoft" for teams.microsoft.com), as a whole word.
    static func hostNamed(_ host: String, in words: String) -> Bool {
        let h = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        let w = words.lowercased()
        if w.contains(h) { return true }
        var labels = h.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return false }
        labels.removeLast() // the top-level domain
        if labels.count >= 2, ["co", "com", "org", "net", "ac", "edu", "gov", "sch"].contains(labels.last!) { labels.removeLast() }
        let candidates = Set([labels.first!, labels.last!]).filter { $0.count >= 3 }
        return candidates.contains { c in
            w.range(of: "\\b" + NSRegularExpression.escapedPattern(for: c) + "\\b", options: .regularExpression) != nil
        }
    }

    static func short(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }

    /// A tab id as text (the hook sends numbers), or nil.
    static func tabKey(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s.isEmpty ? nil : s
        case let n as NSNumber: return n.stringValue
        case let i as Int: return String(i)
        default: return nil
        }
    }

    /// A form value as text (a string, a number, true or false).
    static func valueText(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        case nil: return ""
        default: return String(describing: v!)
        }
    }
}
