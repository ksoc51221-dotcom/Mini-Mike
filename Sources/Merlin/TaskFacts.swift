import Foundation

// Round 19 build 5, C2: durable facts from the owner's own words (Merlin/Tasks/facts.json): who a role or a nickname
// is, which calendar or account "my" means, the format the owner prefers, and an explicit correction. Pure code
// patterns, no model call. A value comes only from the owner's words (`ownWordsOnly`), never from a result, a tool, a
// chat, a note or a stored entry.

/// One fact. `key` is one word (a-z, 0-9); `value` is the owner's own text.
struct TaskFact: Codable, Identifiable, Equatable {
    /// An unknown kind (a later build) decodes as `.other`, so the fact is not lost.
    enum Kind: String, Codable {
        case who, which, format, correction, other
        init(from decoder: Decoder) throws {
            let raw = try? decoder.singleValueContainer().decode(String.self)
            self = raw.flatMap(Kind.init(rawValue:)) ?? .other
        }
    }
    var id: UUID
    var key: String
    var value: String
    var kind: Kind
    var date: Date
    var lastUsed: Date
    var seen: Int
    /// The value this one replaced (`TaskMemory.undoReplace`); cleared after 30 days.
    var was: String?
    var wasDate: Date?
    var taskID: UUID?
}

enum TaskFacts {
    static let maxKey = 40
    static let maxValue = 120

    /// Must-fix 8: the closed list of roles ("my flight is Tuesday" is no fact).
    static let roles = ["mum", "mom", "mother", "dad", "father", "wife", "husband", "partner", "girlfriend", "boyfriend",
                        "boss", "manager", "brother", "sister", "son", "daughter", "friend", "best friend", "tutor", "teacher",
                        "doctor", "dentist", "grandma", "grandmother", "grandpa", "grandfather", "aunt", "uncle", "cousin",
                        "flatmate", "roommate", "landlord", "colleague", "coach", "therapist", "neighbour", "neighbor"]
    /// The things "my <x> <noun>" can name.
    static let nouns = ["calendar", "account", "list", "folder", "notebook", "note", "playlist", "mail"]
    static let formats = ["bullet points", "a table", "one line", "short", "markdown", "russian", "english"]
    /// Words that are never a name (a pronoun, a sentence opener, a day or a month).
    static let notNames: Set<String> = [
        "i", "he", "she", "it", "they", "we", "you", "this", "that", "there", "here", "who", "what", "which", "where", "when",
        "so", "and", "but", "or", "well", "yes", "no", "oh", "ok", "okay", "also", "just", "hey", "hi", "please", "remember",
        "note", "btw", "now", "then", "today", "tomorrow", "yesterday", "tonight", "merlin", "the", "a", "an", "my", "your",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "mon", "tue", "tues", "wed", "thu",
        "thur", "thurs", "fri", "sat", "sun", "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept",
        "oct", "nov", "dec", "christmas", "easter",
    ]
    /// Words that are never a which-value ("no, the other calendar" has no value).
    static let notValues: Set<String> = ["other", "same", "that", "this", "usual", "right", "wrong", "correct", "a", "an", "the",
                                         "my", "your", "it", "one", "new", "different"]

    private static let name = #"(?<![\p{L}\p{N}'’])(\p{Lu}[\p{Ll}'’\-]+(?:\s+\p{Lu}[\p{Ll}'’\-]+){0,2})"#
    /// The end of a clause: the end, or a mark. Never "'s", so "Tom is my boss's son" gives nothing.
    private static let end = #"(?=\s*$|\s*[,.!?;:)])"#
    private static let word = #"[\p{L}\p{N}][\p{L}\p{N}'’\-]*"#
    /// A word of letters only (M1-R 2: a "by <x> I mean <y>" value).
    private static let letters = #"\p{L}[\p{L}'’\-]*"#
    /// The leading cue of a correction; its "not that" is no negation (M1-R 3).
    private static let fixCue = #"^\W*(?i:no|not\s+that|i\s+meant|wrong)[,\s]+"#
    /// M1-R 2: keys that name a secret ("by wifi I mean ..." is a password, not a nickname).
    static let secretKeys: Set<String> = ["wifi", "router", "key", "token", "login", "account", "bank", "iban", "sort", "code",
                                          "password", "pin"]
    /// M1-R 3: a negation ("don't call me Bob"). M1-R 4: a hypothetical ("If Sam is my boss").
    private static let negation = #"\b(?:not|never|dont|do\s+not|no\s+longer|stop)\b|n't\b"#
    private static let hypothetical = #"\b(?:if|whether|suppose|supposing|imagine)\b"#

    /// The facts in the owner's words (each value checked by `ownWordsOnly`). Nothing for words that hold a secret.
    static func learn(ownWords: String, now: Date = Date(), taskID: UUID? = nil) -> [TaskFact] {
        guard !AgentMemory.holdsSecret(ownWords), !AgentMemory.typedHoldsSecret(ownWords) else { return [] }
        var out: [TaskFact] = []
        func add(_ key: String, _ value: String, _ kind: TaskFact.Kind) {
            let k = keyOf(key)
            let v = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            guard !k.isEmpty, !v.isEmpty, v.count <= maxValue, !AgentMemory.holdsSecret(v), !v.contains("#"),
                  ownWordsOnly(v, in: ownWords), !out.contains(where: { $0.key == k }) else { return }
            out.append(TaskFact(id: UUID(), key: k, value: v, kind: kind, date: now, lastUsed: now, seen: 1, was: nil, wasDate: nil, taskID: taskID))
        }
        let roleAlt = roles.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let nounAlt = nouns.joined(separator: "|")
        for (s, mark) in sentences(ownWords) {
            // M1-R 4: a question states no fact ("Is it true that Tom is my boss?").
            guard mark != "?" else { continue }
            // M1-R 3 and 4: a match with a negation or a hypothetical cue before its end states no fact.
            func matches(_ pattern: String, _ text: String, cue: String? = nil) -> [[String]] {
                hits(pattern, text).filter { !denied(text, upTo: $0.end, cue: cue) }.map(\.groups)
            }
            // WHO: "<Name> is my <role>", "my <role> is <Name>", "by <x> I mean <y>", "call me <Name>".
            for m in matches(name + #"\s+(?i:is\s+my)\s+(?i:("# + roleAlt + "))" + end, s) {
                if let n = cleanName(m[0]) { add(m[1], n, .who) }
            }
            for m in matches(#"(?i:\bmy\s+("# + roleAlt + #")\s+is)\s+"# + name + end, s) {
                if let n = cleanName(m[1]) { add(m[0], n, .who) }
            }
            // M1-R 2: the value is letter words only (no digit, at most 4 words), and a key that names a secret is refused,
            // so "by wifi I mean Sunflower42" stores nothing.
            for m in matches(#"(?i:\bby\s+)("# + word + #")(?i:\s+i\s+mean\s+)("# + letters + #"(?:\s+"# + letters + "){0,3})" + end, s) {
                if !notNames.contains(m[0].lowercased()), !secretKeys.contains(keyOf(m[0])), !m[1].contains(where: \.isNumber) {
                    add(m[0], m[1], .who)
                }
            }
            for m in matches(#"(?i:\bcall\s+me\s+)"# + name + end, s) {
                if let n = cleanName(m[0]) { add("name", n, .who) }
            }
            // WHICH: "(always|from now on|by default) (use|put it in|send to) my <x> <noun>".
            let verb = #"(?:use|put\s+(?:it|them|things|events)\s+in(?:to)?|send\s+(?:it\s+|them\s+)?to|add\s+(?:it|them|things|events)\s+to)"#
            let which = #"(?i:\b(?:always|from\s+now\s+on|by\s+default)[,\s]+(?:please\s+)?"# + verb + #"\s+my\s+)("# + word
                + #"(?:\s+"# + word + #"){0,2}?)(?i:\s+("# + nounAlt + #"))\b"#
            for m in matches(which, s) where valueOK(m[0]) { add(m[1], m[0], .which) }
            // CORRECTION: a correction cue and an explicit value ("no, use Home calendar").
            let fix = fixCue + #"(?i:(?:use|put\s+it\s+in|send\s+(?:it\s+)?to|in|on|it'?s|it\s+is)\s+)(?i:(?:my|the)\s+)?("#
                + word + #"(?:\s+"# + word + #"){0,2}?)(?i:\s+("# + nounAlt + #"))\b"#
            for m in matches(fix, s, cue: fixCue) where valueOK(m[0]) { add(m[1], m[0], .correction) }
            // FORMAT: "(always|from now on|i prefer|next time) ... (in|as) <format>".
            let formatAlt = formats.map { $0.replacingOccurrences(of: " ", with: #"\s+"#) }.joined(separator: "|")
            for m in matches(#"(?i)\b(?:always|from\s+now\s+on|i\s+prefer|next\s+time)\b[^.!?;]*?\b(?:in|as)\s+("# + formatAlt + #")\b"#, s) {
                let v = m[0].lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                add(v == "russian" || v == "english" ? "language" : "format", m[0], .format)
            }
        }
        return out
    }

    /// The key as it is stored: lower case, ASCII letters and digits only.
    static func keyOf(_ key: String) -> String {
        String(key.lowercased().filter { ($0.isLetter || $0.isNumber) && $0.isASCII }.prefix(maxKey))
    }

    /// The sentences of the words, each with its end mark ("" for none). M1-R 4: the mark is kept, so a question can
    /// be skipped.
    static func sentences(_ text: String) -> [(text: String, mark: String)] {
        let marks: Set<Character> = [".", "!", "?", ";", "\n", "\r", "\u{2028}", "\u{2029}"]
        var out: [(String, String)] = [], cur = ""
        func flush(_ mark: String) {
            let t = cur.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append((t, mark)) }
            cur = ""
        }
        for ch in text {
            // "\r\n" is one Character in Swift: it ends a sentence too.
            if marks.contains(ch) || ch == "\r\n" { flush(String(ch)) } else { cur.append(ch) }
        }
        flush("")
        return out
    }

    /// True when the sentence, from its start (after the correction cue, when one is given) to `upTo`, holds a
    /// negation or a hypothetical cue.
    private static func denied(_ s: String, upTo: Int, cue: String?) -> Bool {
        let ns = s as NSString
        var head = ns.substring(to: min(upTo, ns.length))
        if let cue, let r = head.range(of: cue, options: .regularExpression) { head = String(head[r.upperBound...]) }
        let t = head.lowercased().replacingOccurrences(of: "’", with: "'")
        return t.range(of: negation, options: .regularExpression) != nil || t.range(of: hypothetical, options: .regularExpression) != nil
    }

    /// True when the value is the owner's own text: it stands in the words (case aside), and every word of it is a
    /// word of them.
    static func ownWordsOnly(_ value: String, in words: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return false }
        let fold: (String) -> String = { $0.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) }
        guard fold(words).contains(fold(v)) else { return false }
        func tokens(_ s: String) -> Set<String> {
            Set(fold(s).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        }
        let own = tokens(words), mine = tokens(v)
        return !mine.isEmpty && mine.isSubset(of: own)
    }

    /// A name with leading opener words dropped ("Remember Anna" → "Anna"); nil when a word is no name.
    private static func cleanName(_ raw: String) -> String? {
        var parts = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        while let f = parts.first, notNames.contains(f.lowercased()) { parts.removeFirst() }
        guard !parts.isEmpty, !parts.contains(where: { notNames.contains($0.lowercased()) }) else { return nil }
        return parts.joined(separator: " ")
    }

    private static func valueOK(_ value: String) -> Bool {
        let parts = value.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return !parts.isEmpty && !parts.contains(where: notValues.contains)
    }

    /// The capture groups of each match (an empty string for a group that took no part), and where the match ends.
    private static func hits(_ pattern: String, _ text: String) -> [(groups: [String], end: Int)] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            ((1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) },
             NSMaxRange(m.range))
        }
    }
}
