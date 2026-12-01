import AppKit

// The note window: title from the first line, list and search, autosave, Merlin's edit with Undo, check boxes, live
// styling ranges, storage (unique names, empty-note cleanup), and a window built offscreen (never ordered in).
extension FeatureTests {
    static func noteWindowChecks(_ check: (String, Bool) -> Void) {
        // MARK: Title
        check("note title: heading and bold marks go", NoteTitle.fromFirstLine("# **Forces** and motion\nmore") == "Forces and motion")
        check("note title: check box marks go", NoteTitle.fromFirstLine("- [ ] Buy milk") == "Buy milk")
        check("note title: empty note is Untitled note", NoteTitle.fromFirstLine("  \n\n") == "Untitled note")
        check("note title: first line with words", NoteTitle.fromFirstLine("\n\n   \nHello there") == "Hello there")
        let long = NoteTitle.fromFirstLine(String(repeating: "word ", count: 30))
        check("note title: at most 60 characters, cut at a word", long.count <= 60 && long.hasSuffix("…") && !long.contains("wor…"))
        check("note title: table header line", NoteTitle.fromFirstLine("| Term | Meaning |\n|---|---|") == "Term Meaning")
        check("note title: numbered copy is a variant", NoteTitle.isVariant("Physics 2", of: "Physics") && !NoteTitle.isVariant("Physics notes", of: "Physics"))
        check("note title: unique adds a number", NoteTitle.unique("Untitled note", among: ["Untitled note"]) == "Untitled note 2"
              && NoteTitle.unique("Untitled note", among: ["Untitled note", "untitled NOTE 2"]) == "Untitled note 3")
        check("note title: a name you set never follows", !NoteTitle.follows(name: "Microeconomics terms", saved: "| Term | Meaning |\n|---|---|"))
        check("note title: empty untouched note is thrown away", NoteTitle.shouldDiscard(markup: " \n", name: "Untitled note 2")
              && !NoteTitle.shouldDiscard(markup: "", name: "Shopping") && !NoteTitle.shouldDiscard(markup: "x", name: "Untitled note"))

        // MARK: Autosave
        let now = Date()
        check("note autosave: due 0.5 s after the last key", NoteAutosave.isDue(lastEdit: now.addingTimeInterval(-0.6), now: now)
              && !NoteAutosave.isDue(lastEdit: now.addingTimeInterval(-0.2), now: now) && !NoteAutosave.isDue(lastEdit: nil, now: now))
        check("note autosave: text added elsewhere is kept", NoteAutosave.merged(text: "a!", base: "a", stored: "a\nb") == "a!\nb")

        // MARK: List
        func sheet(_ name: String, _ markup: String, _ ago: TimeInterval) -> Note {
            var n = Note(kind: .sheet, title: name, sector: "Other", app: "", quote: "", question: name, body: "", name: name, markup: markup)
            n.updated = now.addingTimeInterval(-ago)
            return n
        }
        let notes = [sheet("Old", "x", 300), sheet("Élève", "French words", 100), sheet("Newest", "SUVAT v = u + at", 10)]
        check("note list: newest change first", NoteList.filter(notes, query: "").map(\.name) == ["Newest", "Élève", "Old"])
        check("note list: search ignores case and accents", NoteList.filter(notes, query: "ELEVE").map(\.name) == ["Élève"])
        check("note list: search reads the text too", NoteList.filter(notes, query: "suvat").map(\.name) == ["Newest"]
              && NoteList.filter(notes, query: "zzz").isEmpty)

        // MARK: Merlin's edit (state machine)
        let id = UUID(), other = UUID()
        var ai = NoteAIEdit()
        check("note ai: an empty instruction does nothing", !ai.start(noteID: id, text: "a", instruction: "  "))
        check("note ai: one call at a time", ai.start(noteID: id, text: "a", instruction: "shorter") && !ai.start(noteID: id, text: "a", instruction: "again") && ai.isWriting)
        let applied = ai.finish(.success("```\nb\n```"), noteID: id, text: "a")
        check("note ai: the reply replaces the note (fence removed)", applied == "b" && ai.canUndo(noteID: id, text: "b"))
        check("note ai: undo gives the old text back once", ai.undo(noteID: id, text: "b") == "a" && ai.undo(noteID: id, text: "b") == nil)
        _ = ai.start(noteID: id, text: "a", instruction: "x")
        check("note ai: a failure keeps the text", ai.finish(.failure(NoteAIError(message: "offline")), noteID: id, text: "a") == nil
              && { if case .failed = ai.phase { return true } else { return false } }())
        _ = ai.start(noteID: id, text: "a", instruction: "x")
        check("note ai: text changed meanwhile keeps yours", ai.finish(.success("b"), noteID: id, text: "a2") == nil)
        _ = ai.start(noteID: id, text: "a", instruction: "x")
        check("note ai: another note open keeps both", ai.finish(.success("b"), noteID: other, text: "a") == nil)
        _ = ai.start(noteID: id, text: "a", instruction: "x")
        _ = ai.finish(.success("b"), noteID: id, text: "a")
        check("note ai: no undo after you typed", !ai.canUndo(noteID: id, text: "b!") && ai.undo(noteID: id, text: "b!") == nil)
        check("note ai: the prompt holds the note and the instruction",
              NoteAI.prompt(note: "v = u + at", instruction: "add SUVAT").contains("v = u + at") && NoteAI.prompt(note: "", instruction: "x").contains("empty"))

        // MARK: Check boxes
        let boxes = "- [ ] a\n- [x] b\nplain"
        check("note checkbox: click ticks a box", NoteMarkdown.toggleCheckbox(boxes, at: 3) == "- [x] a\n- [x] b\nplain")
        check("note checkbox: click unticks a box", NoteMarkdown.toggleCheckbox(boxes, at: 11) == "- [ ] a\n- [ ] b\nplain")
        check("note checkbox: a click elsewhere does nothing", NoteMarkdown.toggleCheckbox(boxes, at: 7) == nil && NoteMarkdown.toggleCheckbox(boxes, at: 18) == nil)

        // MARK: Styling ranges
        let sample = "# Title\n**bold** text\n- item\n- [x] done\n| a | b |"
        let spans = NoteMarkdown.spans(sample)
        let ns = sample as NSString
        func has(_ kind: NoteMarkdown.Span.Kind, _ text: String) -> Bool {
            spans.contains { $0.kind == kind && ns.substring(with: $0.range).trimmingCharacters(in: .newlines) == text }
        }
        check("note style: heading and its marker", has(.heading(1), "# Title") && has(.marker, "# "))
        check("note style: bold and its marks", has(.bold, "bold") && spans.filter { $0.kind == .marker && ns.substring(with: $0.range) == "**" }.count == 2)
        check("note style: list marker, box, done text, table", has(.listMarker, "- ") && has(.checkbox(done: true), "[x]")
              && has(.doneText, " done") && has(.table, "| a | b |"))
        let ru = "# Привет 😀\n**жирный** и\n```\n# not a heading\n```"
        let ruSpans = NoteMarkdown.spans(ru)
        let rns = ru as NSString
        check("note style: UTF-16 ranges with Russian and emoji", ruSpans.contains { $0.kind == .bold && rns.substring(with: $0.range) == "жирный" }
              && ruSpans.contains { $0.kind == .heading(1) && rns.substring(with: $0.range).hasPrefix("# Привет 😀") })
        check("note style: code fences stay plain", ruSpans.filter { if case .heading = $0.kind { return true } else { return false } }.count == 1)

        // MARK: Storage (a throwaway Library)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("merlin-notewindow-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try? fm.createDirectory(at: dir.appendingPathComponent("notes", isDirectory: true), withIntermediateDirectories: true)
        try? fm.createDirectory(at: dir.appendingPathComponent("bin", isDirectory: true), withIntermediateDirectories: true)
        let lib = Library(directory: dir)
        let a = lib.createBlankNote(), b = lib.createBlankNote()
        check("note store: new notes need no name and stay unique", a.name == "Untitled note" && b.name == "Untitled note 2")
        lib.saveNoteText(a.id, "# Physics\nv = u + at")
        check("note store: the name follows the first line", lib.sheet(a.id)?.name == "Physics")
        check("note store: voice commands find it by that name", lib.findSheet("my physics notes").sheet?.id == a.id)
        lib.saveNoteText(b.id, "Physics")
        check("note store: a same first line gets a number", lib.sheet(b.id)?.name == "Physics 2")
        lib.saveNoteText(b.id, "Physics\nmore")
        check("note store: the number stays while the line is the same", lib.sheet(b.id)?.name == "Physics 2")
        lib.renameSheet(a.id, to: "Kinematics")
        lib.saveNoteText(a.id, "# Dynamics\nF = ma")
        check("note store: after a rename the name stays", lib.sheet(a.id)?.name == "Kinematics")
        let named = lib.createSheet(named: "Microeconomics terms", markup: "| Term | Meaning |\n|---|---|\n| MC | cost |")!
        lib.saveNoteText(named.id, "| Word | Meaning |\n|---|---|\n| MC | cost |")
        check("note store: an old named sheet keeps its name", lib.sheet(named.id)?.name == "Microeconomics terms")
        let empty = lib.createBlankNote()
        check("note store: an empty untouched note is deleted for good", lib.discardIfEmpty(empty.id) && lib.sheet(empty.id) == nil
              && !lib.binned.contains { $0.id == empty.id })
        check("note store: a note with text is kept", !lib.discardIfEmpty(b.id) && lib.sheet(b.id) != nil)

        check("note window: tests never open the real window", MainActor.assumeIsolated { NoteWindow.suppressed })

        // MARK: The window, built offscreen (never ordered in, so nothing shows on screen)
        MainActor.assumeIsolated {
            let start = Date()
            let c = NoteWindowController(library: lib, canKey: true)
            c.session.newNote()
            let focused = c.layoutAndFocus()
            let elapsed = Date().timeIntervalSince(start)
            check("note window: new note with the cursor ready in under 1 s (\(Int(elapsed * 1000)) ms, offscreen)",
                  focused && elapsed < 1 && c.panel.firstResponder === c.session.textView && !c.panel.isVisible)
            check("note window: same width as a chat", c.panel.frame.width == 570)
            let tv = c.session.textView
            tv.insertText("Lab list\n- [ ] goggles", replacementRange: NSRange(location: NSNotFound, length: 0))
            check("note window: typing marks the note to save", c.session.dirty)
            c.session.save()
            let nid = c.session.noteID
            check("note window: save stores the text and the name follows", nid.flatMap { lib.sheet($0) }.map { $0.markup == "Lab list\n- [ ] goggles" && $0.name == "Lab list" } ?? false
                  && c.session.title == "Lab list")
            check("note window: the list shows it first", c.session.list.first?.id == nid)

            let realRun = NoteAI.run
            defer { NoteAI.run = realRun }
            var sentPrompt = ""
            NoteAI.run = { prompt, _, done in sentPrompt = prompt; done(.success("Lab list\n- [x] goggles\n- [ ] coat")) }
            func turn() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) } // ends the event's undo group
            turn()
            c.session.instruction = "add a coat"
            c.session.runAI()
            turn()
            check("note window: Merlin's edit lands in the note and is saved", tv.string == "Lab list\n- [x] goggles\n- [ ] coat"
                  && nid.flatMap { lib.sheet($0)?.markup } == tv.string && sentPrompt.contains("add a coat") && c.session.instruction.isEmpty)
            if let um = tv.undoManager {
                um.undo() // ⌘Z: one step back to the text before Merlin's edit
                check("note window: ⌘Z undoes Merlin's edit in one step (\(tv.string.debugDescription))", tv.string == "Lab list\n- [ ] goggles")
                turn()
                um.redo()
                turn()
            } else {
                check("note window: ⌘Z has an undo manager", false)
            }
            check("note window: Undo puts the old text back", c.session.canUndoAI && { c.session.undoAI(); return tv.string == "Lab list\n- [ ] goggles" }()
                  && nid.flatMap { lib.sheet($0)?.markup } == "Lab list\n- [ ] goggles")
            turn()
            NoteAI.run = { _, _, done in done(.failure(NoteAIError(message: "offline"))) }
            let before = tv.string
            c.session.instruction = "shorter"
            c.session.runAI()
            check("note window: a failed edit keeps the text and says why", tv.string == before && tv.isEditable && (c.session.message ?? "").contains("unchanged"))

            // Undo stays with its note: typing in one, then switching, leaves the other unchanged on ⌘Z.
            let firstID = c.session.noteID
            c.session.newNote()
            let secondID = c.session.noteID
            tv.insertText("Second", replacementRange: NSRange(location: NSNotFound, length: 0))
            turn()
            c.session.save()
            if let firstID { c.session.select(firstID) }
            let shown = tv.string
            tv.undoManager?.undo()
            check("note window: ⌘Z never reaches into another note", tv.string == shown && tv.undoManager === c.session.undo
                  && secondID.flatMap { lib.sheet($0)?.markup } == "Second")
            c.session.newNote()
            let blank = c.session.noteID
            c.session.leave()
            check("note window: leaving an empty new note deletes it", blank.map { lib.sheet($0) == nil } ?? false)
            if let secondID { c.session.select(secondID) }
            NoteAI.run = { _, _, _ in } // never answers: the note stays locked while Merlin writes
            c.session.instruction = "longer"
            c.session.runAI()
            let lockedID = c.session.noteID
            if let firstID { c.session.select(firstID) }
            check("note window: no switching while Merlin writes", lockedID == secondID && c.session.noteID == secondID && c.session.ai.isWriting)
        }
    }
}
