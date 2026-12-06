import AppKit

// The note window's pure rules (title, list, autosave, the Merlin edit and its Undo, check boxes, live styling) and its
// text view. A note is a sheet (`Note.kind == .sheet`): plain Markdown in `markup`, drawn with light styling while you type.

// MARK: - Title

/// A note's name follows its first line until you rename it. No flag is stored for that: the name follows while it is
/// the name its last saved text gives (or a numbered copy of it, "Physics 2"), or an "Untitled note" name. So a sheet
/// you named yourself ("Microeconomics terms") never changes when you edit its first line.
enum NoteTitle {
    static let untitled = "Untitled note"
    static let maxLength = 60

    /// "# **Forces** and motion" → "Forces and motion". The first line with words in it; "Untitled note" when none.
    static func fromFirstLine(_ markup: String) -> String {
        for raw in markup.components(separatedBy: "\n") {
            var t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { continue }
            while t.hasPrefix("#") { t.removeFirst() }
            t = t.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(">") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if let r = t.range(of: #"^(?:[-*+]|\d+[.)])\s+"#, options: .regularExpression) { t.removeSubrange(r) }
            if let r = t.range(of: #"^\[[ xX]\]\s*"#, options: .regularExpression) { t.removeSubrange(r) }
            if t.hasPrefix("|") {
                let cells = t.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                t = cells.joined(separator: " ")
            }
            t = t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            t = t.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.allSatisfy({ "-=|:*_ ".contains($0) }) { continue }
            return shortened(t)
        }
        return untitled
    }

    /// At most `maxLength` characters, cut at a word.
    static func shortened(_ t: String) -> String {
        guard t.count > maxLength else { return t }
        let head = String(t.prefix(maxLength - 1))
        let cut = head.range(of: " ", options: .backwards).map { String(head[..<$0.lowerBound]) } ?? head
        return (cut.count >= maxLength / 2 ? cut : head).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// "Physics" or "Physics 2" for the base "Physics".
    static func isVariant(_ name: String, of base: String) -> Bool {
        if name == base { return true }
        guard name.hasPrefix(base + " ") else { return false }
        let rest = name.dropFirst(base.count + 1)
        return !rest.isEmpty && rest.allSatisfy(\.isNumber)
    }

    /// The name still follows the first line of the text it was last saved with.
    static func follows(name: String, saved markup: String) -> Bool {
        isVariant(name, of: fromFirstLine(markup)) || isVariant(name, of: untitled)
    }

    /// `base`, or "base 2", "base 3"… so no two notes read the same to `SheetNames` (voice commands find notes by name).
    static func unique(_ base: String, among names: [String]) -> String {
        let taken = Set(names.map(SheetNames.normalize))
        guard taken.contains(SheetNames.normalize(base)) else { return base }
        var n = 2
        while taken.contains(SheetNames.normalize("\(base) \(n)")) { n += 1 }
        return "\(base) \(n)"
    }

    /// An empty note whose name you never set is thrown away (not kept in the Bin) when you leave it.
    static func shouldDiscard(markup: String, name: String) -> Bool {
        markup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && isVariant(name, of: untitled)
    }
}

// MARK: - List

enum NoteList {
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// Newest change first; a search keeps the notes whose name or text holds every word of it (case and accents ignored).
    static func filter(_ notes: [Note], query: String) -> [Note] {
        let sorted = notes.filter(\.isSheet).sorted { $0.lastChanged > $1.lastChanged }
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return sorted }
        return sorted.filter { n in
            let hay = fold(n.name + "\n" + n.markup)
            return words.allSatisfy { hay.contains($0) }
        }
    }
}

// MARK: - Autosave

enum NoteAutosave {
    static let delay: TimeInterval = 0.5

    /// A save is due once `delay` passed since the last keystroke (a newer keystroke pushes it back).
    static func isDue(lastEdit: Date?, now: Date, delay: TimeInterval = delay) -> Bool {
        guard let lastEdit else { return false }
        return now.timeIntervalSince(lastEdit) >= delay - 0.001
    }

    /// What to store: your text, plus anything added to the note elsewhere (Save to note, voice) since it was loaded.
    static func merged(text: String, base: String, stored: String) -> String {
        SheetEdit.commit(draft: text, base: base, current: stored)
    }
}

// MARK: - Merlin edits the note

/// "Make this shorter": one model call on the whole note. The reply replaces the text only if the note is unchanged
/// since it was sent; one Undo puts the old text back while the note still holds the reply.
struct NoteAIEdit: Equatable {
    enum Phase: Equatable {
        case idle
        case writing(noteID: UUID, sent: String)
        case applied(noteID: UUID, before: String, after: String)
        case failed(String)
    }
    var phase: Phase = .idle

    var isWriting: Bool { if case .writing = phase { return true } else { return false } }

    /// False when the instruction is empty or a call is already out.
    mutating func start(noteID: UUID, text: String, instruction: String) -> Bool {
        guard !isWriting, !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        phase = .writing(noteID: noteID, sent: text)
        return true
    }

    /// The text to put in the editor, or nil (the note keeps its text; `phase` says why).
    mutating func finish(_ reply: Result<String, NoteAIError>, noteID: UUID?, text: String) -> String? {
        guard case let .writing(id, sent) = phase else { return nil }
        switch reply {
        case .failure(let e):
            phase = .failed("Merlin could not change the note (\(e.message)). Your note is unchanged.")
            return nil
        case .success(let raw):
            let new = SheetTidy.cleaned(raw)
            guard !new.isEmpty else { phase = .failed("Merlin sent back nothing. Your note is unchanged."); return nil }
            guard noteID == id, text == sent else {
                phase = .failed("The note changed while Merlin wrote, so your version stays.")
                return nil
            }
            phase = .applied(noteID: id, before: sent, after: new)
            return new
        }
    }

    func canUndo(noteID: UUID?, text: String) -> Bool {
        guard case let .applied(id, _, after) = phase else { return false }
        return id == noteID && text == after
    }

    /// The text from before Merlin's edit, while the note still holds that edit.
    mutating func undo(noteID: UUID?, text: String) -> String? {
        guard canUndo(noteID: noteID, text: text), case let .applied(_, before, _) = phase else { return nil }
        phase = .idle
        return before
    }
}

enum NoteAI {
    static let system = "You edit one note in a student's notebook. You get the note and an instruction. Reply with the full new note only, in Markdown: no preamble, no closing remark, no code fence around the whole note. Keep every part the instruction does not touch. Use # headings, - lists, - [ ] check boxes, **bold** and GitHub tables (header row, |---| row) where they fit."

    static func prompt(note: String, instruction: String) -> String {
        let body = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(the note is empty)" : note
        return "Instruction: \(instruction.trimmingCharacters(in: .whitespacesAndNewlines))\n\nThe note:\n\(body)"
    }

    /// How the model is reached (tests swap in a fake). One Sonnet call, low effort, like VoiceNote.
    nonisolated(unsafe) static var run: (_ prompt: String, _ system: String, _ done: @escaping (Result<String, NoteAIError>) -> Void) -> Void = { prompt, system, done in
        ClaudeOneShot.run(prompt, system: system, model: .sonnet, effort: "low", timeout: 120) { result in
            switch result {
            case .success(let reply):
                UsageLog.record(UsageLog.Entry(engine: "claude", lean: true, why: "edit note", first: false, usage: reply.usage, saved: 0))
                done(.success(reply.text))
            case .failure(let f): done(.failure(NoteAIError(message: f.localizedDescription)))
            }
        }
    }
}

// MARK: - Markdown while you type

enum NoteMarkdown {
    struct Span: Equatable {
        /// `table`: a line that starts with a pipe. A real table (header row + `|---|` row) also gets `tableHeader`,
        /// `tableRule`, `tablePipe` (one `|`) and `tablePad(n)`: n monospace characters (not always a whole number) of space to
        /// add after that one character, so the columns line up. The text itself never changes.
        enum Kind: Equatable { case heading(Int), marker, bold, listMarker, checkbox(done: Bool), doneText, table
            case tableHeader, tableRule, tablePipe, tablePad(CGFloat) }
        var kind: Kind
        var range: NSRange
    }

    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let headingRE = regex(#"^(#{1,6})\s+"#)
    private static let checkRE = regex(#"^(\s*[-*+]\s+)(\[[ xX]\])"#)
    private static let bulletRE = regex(#"^\s*(?:[-*+]|\d+[.)])\s+"#)
    private static let boldRE = regex(#"\*\*(?=\S)(.+?)(?<=\S)\*\*"#)

    /// The styled parts of `text`, in UTF-16 ranges (what NSTextStorage uses). Code fences are left plain.
    /// `width`: how wide a piece of table text is, in monospace characters (the default counts UTF-16 units; the editor
    /// measures, so an emoji or a wide letter still lines up). Its second value is true for a cell of the header row,
    /// which is drawn in the bold font.
    static func spans(_ text: String, width: (String, Bool) -> CGFloat = { s, _ in CGFloat(s.utf16.count) },
                      fit: CGFloat = .greatestFiniteMagnitude) -> [Span] {
        let ns = text as NSString
        var out: [Span] = []
        var inFence = false
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            let line = ns.substring(with: lineRange)
            let l = line as NSString
            let whole = NSRange(location: 0, length: l.length)
            func abs(_ r: NSRange) -> NSRange { NSRange(location: lineRange.location + r.location, length: r.length) }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle(); return }
            if inFence { return }
            if let m = headingRE.firstMatch(in: line, range: whole) {
                out.append(Span(kind: .heading(m.range(at: 1).length), range: lineRange))
                out.append(Span(kind: .marker, range: abs(m.range)))
            } else if let m = checkRE.firstMatch(in: line, range: whole) {
                let box = m.range(at: 2)
                let done = l.substring(with: box).lowercased() == "[x]"
                out.append(Span(kind: .listMarker, range: abs(m.range(at: 1))))
                out.append(Span(kind: .checkbox(done: done), range: abs(box)))
                let restStart = box.location + box.length
                if done, restStart < l.length {
                    out.append(Span(kind: .doneText, range: abs(NSRange(location: restStart, length: l.length - restStart))))
                }
            } else if let m = bulletRE.firstMatch(in: line, range: whole) {
                out.append(Span(kind: .listMarker, range: abs(m.range)))
            } else if trimmed.hasPrefix("|") {
                out.append(Span(kind: .table, range: lineRange))
                return
            }
            for m in boldRE.matches(in: line, range: whole) {
                out.append(Span(kind: .marker, range: abs(NSRange(location: m.range.location, length: 2))))
                out.append(Span(kind: .bold, range: abs(m.range(at: 1))))
                out.append(Span(kind: .marker, range: abs(NSRange(location: m.range.location + m.range.length - 2, length: 2))))
            }
        }
        return out + tableSpans(text, width: width, fit: fit)
    }

    /// The `|` positions of a line (UTF-16, a `\|` is not one).
    private static func pipes(_ line: NSString) -> [Int] {
        var out: [Int] = []
        for k in 0..<line.length where line.character(at: k) == 0x7C && (k == 0 || line.character(at: k - 1) != 0x5C) { out.append(k) }
        return out
    }

    /// Real tables (a header row, then a `|---|` row, then more rows starting with a pipe): the header, the rule row, every
    /// pipe, and the space each cell needs so the columns line up in a monospace font. Fenced code is left alone.
    /// `fit`: the most monospace characters a padded row may take (see `tableFit`). A table whose widest row is wider is
    /// not padded (it would wrap on every row): it keeps the header, rule and pipe styling only.
    static func tableSpans(_ text: String, width measure: (String, Bool) -> CGFloat = { s, _ in CGFloat(s.utf16.count) },
                           fit: CGFloat = .greatestFiniteMagnitude) -> [Span] {
        guard text.contains("|") else { return [] }
        let ns = text as NSString
        var lines: [(range: NSRange, text: String)] = []
        var inFence = false
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in
            let line = ns.substring(with: r)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); lines.append((r, "")); return }
            lines.append((r, inFence ? "" : line))
        }
        func isRow(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
        var out: [Span] = []
        var i = 0
        while i < lines.count {
            guard isRow(lines[i].text), i + 1 < lines.count, isRow(lines[i + 1].text), MarkdownTable.isDelimiter(lines[i + 1].text) else { i += 1; continue }
            var end = i + 2
            while end < lines.count, isRow(lines[end].text) { end += 1 }
            let rows = Array(lines[i..<end])
            // Cell widths: the widest cell of each column.
            var cells: [[(start: Int, length: Int, width: CGFloat)]] = [] // per row, per cell: offset, length, width
            var widths: [CGFloat] = []
            for (rowNo, row) in rows.enumerated() {
                let l = row.text as NSString
                let p = pipes(l)
                var rowCells: [(start: Int, length: Int, width: CGFloat)] = []
                for (n, k) in p.enumerated() {
                    let last = n + 1 == p.count
                    if last, l.substring(from: k + 1).trimmingCharacters(in: .whitespaces).isEmpty { break } // closing pipe
                    let len = (last ? l.length : p[n + 1]) - (k + 1)
                    rowCells.append((k + 1, len, measure(l.substring(with: NSRange(location: k + 1, length: len)), rowNo == 0)))
                }
                for (c, cell) in rowCells.enumerated() {
                    if c >= widths.count { widths.append(cell.width) } else { widths[c] = max(widths[c], cell.width) }
                }
                cells.append(rowCells)
            }
            let padded = widths.reduce(0, +) + CGFloat(widths.count + 1) <= fit
            for (r, row) in rows.enumerated() {
                let l = row.text as NSString
                if r < 2 { out.append(Span(kind: r == 0 ? .tableHeader : .tableRule, range: row.range)) }
                for k in pipes(l) { out.append(Span(kind: .tablePipe, range: NSRange(location: row.range.location + k, length: 1))) }
                for (c, cell) in cells[r].enumerated() where padded && c < widths.count && widths[c] - cell.width > 0.01 {
                    // The pad goes on the cell's last character (its trailing space), or on the pipe before an empty cell.
                    // A whole character, so an emoji is never split.
                    let at = cell.length > 0 ? cell.start + cell.length - 1 : cell.start - 1
                    let r1 = l.rangeOfComposedCharacterSequence(at: at)
                    out.append(Span(kind: .tablePad(widths[c] - cell.width), range: NSRange(location: row.range.location + r1.location, length: r1.length)))
                }
            }
            i = end
        }
        return out
    }

    /// Round 16, repair 4a: how many table characters fit on one line of a note view whose text is `usable` points wide
    /// (the text container's width, less its line-fragment padding), when one character is `unit` points wide.
    static func tableFit(usable: CGFloat, unit: CGFloat) -> CGFloat {
        unit > 0 ? max(0, usable / unit - 0.01) : 0
    }

    /// The "[ ]" or "[x]" box under a click at `offset` (UTF-16), with one character of slack around it.
    static func checkboxHit(_ text: String, at offset: Int) -> NSRange? {
        let ns = text as NSString
        guard offset >= 0, offset <= ns.length else { return nil }
        let lineRange = ns.lineRange(for: NSRange(location: min(offset, max(0, ns.length - 1)), length: 0))
        let line = ns.substring(with: lineRange)
        guard let m = checkRE.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
        let box = NSRange(location: lineRange.location + m.range(at: 2).location, length: 3)
        guard offset >= box.location - 1, offset <= box.location + box.length else { return nil }
        return box
    }

    /// "[ ]" ↔ "[x]".
    static func toggled(_ box: String) -> String { box.lowercased() == "[x]" ? "[ ]" : "[x]" }

    /// The whole text with the box at `offset` ticked or unticked (nil when no box is there).
    static func toggleCheckbox(_ text: String, at offset: Int) -> String? {
        guard let r = checkboxHit(text, at: offset) else { return nil }
        let ns = text as NSString
        return ns.replacingCharacters(in: r, with: toggled(ns.substring(with: r)))
    }
}

// MARK: - The text view

/// Plain Markdown with live styling. A click on a check box ticks it; ⌘Z / ⇧⌘Z work even when the panel's app is not
/// in front. Every change made by code (Merlin's edit, a tick) goes through `replace(_:with:)`, so one ⌘Z undoes it.
final class NoteTextView: NSTextView {
    var onEdited: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = characterIndexForInsertion(at: p)
        if isEditable, event.clickCount == 1, let box = NoteMarkdown.checkboxHit(string, at: i) {
            let now = (string as NSString).substring(with: box)
            replace(box, with: NoteMarkdown.toggled(now), actionName: "Tick")
            return
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if window?.firstResponder === self, isEditable, flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z",
           let um = undoManager {
            if flags.contains(.shift) { if um.canRedo { um.redo() } } else if um.canUndo { um.undo() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// An undoable change made by code.
    func replace(_ range: NSRange, with text: String, actionName: String) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        undoManager?.setActionName(actionName)
        breakUndoCoalescing()
    }

    func replaceAll(with text: String, actionName: String) {
        replace(NSRange(location: 0, length: (string as NSString).length), with: text, actionName: actionName)
    }

    /// New text with no Undo history (switching notes).
    func load(_ text: String) {
        string = text
        undoManager?.removeAllActions()
        restyle()
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    static let bodySize: CGFloat = 14
    /// One monospace character of a table row, in points (the 12.5 pt table font).
    static let tableCharWidth: CGFloat = ("0" as NSString).size(withAttributes: [.font: font(12.5, mono: true)]).width
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
        MerlinFonts.nsFont(mono ? .mono : .sans, size, weight)
            ?? (mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight))
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        p.paragraphSpacing = 4
        return [.font: Self.font(Self.bodySize), .foregroundColor: Theme.ink.ns, .paragraphStyle: p]
    }

    /// The width a line of text can use now, in points: the text container's width (it follows the view's width) less the
    /// padding at both ends of a line.
    var usableTextWidth: CGFloat {
        guard let c = textContainer else { return 0 }
        let w = c.widthTracksTextView ? frame.width - 2 * textContainerInset.width : c.size.width
        return max(0, w - 2 * c.lineFragmentPadding)
    }
    /// The width the last styling used: a table is aligned again when the view's width changes.
    private var lastTableWidth: CGFloat = -1
    /// Tests: how many times the note was styled in full, and a stand-in for `inLiveResize` (nil: AppKit's own value).
    private(set) var restyles = 0
    var liveResizeOverride: Bool?
    /// Repair 5a: a re-style waits for the next main-loop turn (never inside a layout pass), at most one at a time.
    private var restylePending = false
    private var widthRestyleDue: Bool { abs(usableTextWidth - lastTableWidth) > 0.5 && !hasMarkedText() && string.contains("|") }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Repair 5a: during a live resize nothing re-styles (viewDidEndLiveResize does it once); the note's text is untouched.
        guard widthRestyleDue, !(liveResizeOverride ?? inLiveResize), !restylePending else { return }
        restylePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.restylePending = false
            if self.widthRestyleDue, !(self.liveResizeOverride ?? self.inLiveResize) { self.restyle() }
        }
    }
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if widthRestyleDue { restyle() }
    }

    /// Styles the whole note again (notes are short; this is cheap).
    func restyle() {
        guard let storage = textStorage else { return }
        restyles += 1
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: all)
        // Repair 4a: a cell is measured as a whole string in the font it is drawn in (the header row is bold), so a
        // fallback font (Cyrillic, an emoji) is counted as it will really look; a table is padded when its widest row fits
        // the real text width of this view.
        let mono = Self.font(12.5, mono: true), monoBold = Self.font(12.5, .semibold, mono: true)
        let unit = Self.tableCharWidth
        let measure: (String, Bool) -> CGFloat = { ($0 as NSString).size(withAttributes: [.font: $1 ? monoBold : mono]).width / unit }
        lastTableWidth = usableTextWidth
        let fit = NoteMarkdown.tableFit(usable: usableTextWidth, unit: unit)
        for span in NoteMarkdown.spans(storage.string, width: measure, fit: fit) where NSMaxRange(span.range) <= storage.length {
            switch span.kind {
            case .heading(let level):
                let size: CGFloat = level == 1 ? 22 : level == 2 ? 18 : 15.5
                storage.addAttribute(.font, value: Self.font(size, .semibold), range: span.range)
            case .marker:
                storage.addAttribute(.foregroundColor, value: Theme.inkTertiary.ns, range: span.range)
            case .bold:
                storage.addAttribute(.font, value: Self.font(Self.bodySize, .semibold), range: span.range)
            case .listMarker:
                storage.addAttribute(.foregroundColor, value: Theme.inkTertiary.ns, range: span.range)
            case .checkbox(let done):
                storage.addAttributes([.font: Self.font(13, .semibold, mono: true),
                                       .foregroundColor: done ? Theme.accentText.ns : Theme.inkSecondary.ns,
                                       .cursor: NSCursor.pointingHand], range: span.range)
            case .doneText:
                storage.addAttributes([.foregroundColor: Theme.inkTertiary.ns,
                                       .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: span.range)
            case .table:
                storage.addAttribute(.font, value: Self.font(12.5, mono: true), range: span.range)
            case .tableHeader:
                storage.addAttribute(.font, value: Self.font(12.5, .semibold, mono: true), range: span.range)
            case .tableRule:
                // The dashes are drawn as one line (the pipes after this stay as they are).
                storage.addAttributes([.foregroundColor: NSColor.clear, .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                       .strikethroughColor: Theme.inkTertiary.ns], range: span.range)
            case .tablePipe:
                storage.addAttribute(.foregroundColor, value: Theme.inkTertiary.ns, range: span.range)
            case .tablePad(let n):
                storage.addAttribute(.kern, value: n * Self.tableCharWidth, range: span.range)
            }
        }
        storage.endEditing()
        typingAttributes = baseAttributes
    }

    static func make() -> (scroll: NSScrollView, text: NoteTextView) {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = NoteTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 14, height: 12)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.insertionPointColor = Theme.accent.ns
        tv.typingAttributes = tv.baseAttributes
        scroll.documentView = tv
        return (scroll, tv)
    }
}

/// Why Merlin's edit did not come back.
struct NoteAIError: Error, Equatable { var message: String }
