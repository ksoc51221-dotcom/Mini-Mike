import AppKit
import SwiftUI

// The note window: one window, the size and glass of a chat. A list of notes on the left (search, newest change first,
// "+", can collapse), the whole note on the right as plain Markdown you type into at once (no Edit button; it saves by
// itself 0.5 s after you stop typing and when you leave the note), and a box at the bottom where you tell Merlin how to
// change the note (one model call; Undo or ⌘Z puts the old text back). The rules live in NoteEditor.swift.

// MARK: - Opening it

@MainActor
enum NoteWindow {
    /// Tests and pictures never open the real window.
    static var suppressed: Bool {
        // The real app starts with no flags; every "--" flag is a test, a picture run or the MCP server.
        ProcessInfo.processInfo.environment["MERLIN_HEADLESS_TESTS"] != nil
            || CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
    }

    private(set) static var controller: NoteWindowController?

    private static func shared() -> NoteWindowController {
        if let controller { return controller }
        let c = NoteWindowController(library: .shared)
        controller = c
        return c
    }

    /// Shows this note. `focus: false` (a save from a chat, voice or an agent) brings the window forward without taking
    /// your typing from the chat; `focus: true` (you clicked) puts the cursor in the note.
    static func open(noteID: UUID, focus: Bool = false) {
        guard !suppressed else { return }
        shared().show(noteID: noteID, focus: focus)
    }

    /// A new, empty note with the cursor in it. No name is asked for.
    static func openNew() {
        guard !suppressed else { return }
        shared().showNew()
    }

    static var isOpen: Bool { controller?.panel.isVisible ?? false }

    /// Saves what is typed now (call it when the app quits).
    static func flush() { controller?.session.save() }
}

@MainActor
final class NoteWindowController {
    static let size = NSSize(width: 570, height: 560)

    let session: NoteSession
    let panel: ChatPanel
    private let hosting: NSView
    private var placed = false
    private var resignObserver: NSObjectProtocol?

    init(library: Library, canKey: Bool = true) {
        let session = NoteSession(library: library)
        self.session = session
        panel = ChatPanel(size: Self.size, canKey: canKey)
        let effect = NSVisualEffectView.popoverBackdrop(radius: Theme.Radius.container)
        let host = NSHostingView(rootView: ThemedRoot { NoteWindowView(session: session) })
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect
        host.frame = effect.bounds
        hosting = host
        session.onClose = { [weak self] in self?.close() }
        // Clicking away saves at once (no half second lost).
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak session] _ in
            MainActor.assumeIsolated { session?.save() }
        }
    }

    deinit { if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) } }

    func show(noteID: UUID, focus: Bool) {
        session.select(noteID)
        present(focus: focus)
    }

    func showNew() {
        session.newNote()
        present(focus: true)
    }

    /// Builds the content and puts the cursor in the note without ordering the window in (tests time this).
    func layoutAndFocus() -> Bool {
        if !placed { panel.setFrame(placement(), display: false) }
        hosting.layoutSubtreeIfNeeded()
        return panel.makeFirstResponder(session.textView)
    }

    private func present(focus: Bool) {
        if !panel.isVisible {
            if !placed { panel.setFrame(placement(), display: false); placed = true }
            hosting.layoutSubtreeIfNeeded()
        }
        if focus {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(session.textView)
        } else {
            panel.orderFrontRegardless()
        }
    }

    func close() {
        session.leave()
        panel.orderOut(nil)
    }

    /// The middle of the screen under the pointer.
    private func placement() -> NSRect {
        let mouse = NSEvent.mouseLocation
        let area = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let s = NSSize(width: Self.size.width, height: min(Self.size.height, area.height - 40))
        return NSRect(x: area.midX - s.width / 2, y: area.midY - s.height / 2, width: s.width, height: s.height)
    }
}

// MARK: - State

@MainActor
final class NoteSession: NSObject, ObservableObject, NSTextViewDelegate {
    let library: Library
    let scroll: NSScrollView
    let textView: NoteTextView

    @Published private(set) var noteID: UUID?
    @Published private(set) var title = ""
    @Published var nameDraft = ""
    @Published var query = "" { didSet { refreshList() } }
    @Published private(set) var list: [Note] = []
    @Published var listOpen = true
    /// The "Tell Merlin" box. Each note has its own unsent text (`drafts`, by note id); switching notes shows that
    /// note's own draft, and a sent instruction clears only its own note's draft.
    var instruction: String {
        get { drafts[draftKey] ?? "" }
        set { objectWillChange.send(); drafts[draftKey] = newValue.isEmpty ? nil : newValue }
    }
    private(set) var drafts: [UUID: String] = [:]
    /// The note whose instruction Merlin is working on (its draft is cleared when the edit lands).
    private var draftID: UUID?
    /// The key a draft typed with no note open is kept under.
    static let noNoteKey = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    private var draftKey: UUID { noteID ?? Self.noNoteKey }
    @Published private(set) var ai = NoteAIEdit()
    @Published var message: String?
    /// The name field has the cursor (a rename in progress is not overwritten).
    var renaming = false
    var onClose: (() -> Void)?

    /// The note's text as last loaded or saved (to keep what was added elsewhere meanwhile).
    private var base = ""
    private(set) var dirty = false
    private var lastEdit: Date?
    private var observer: NSObjectProtocol?
    /// The editor's own Undo history (not shared with the name, search and instruction fields; cleared per note).
    let undo = UndoManager()

    init(library: Library) {
        self.library = library
        (scroll, textView) = NoteTextView.make()
        super.init()
        textView.delegate = self
        observer = NotificationCenter.default.addObserver(forName: Library.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.libraryChanged() }
        }
        refreshList()
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    var canUndoAI: Bool { ai.canUndo(noteID: noteID, text: textView.string) }

    // MARK: Notes

    func refreshList() { list = NoteList.filter(library.sheets, query: query) }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func select(_ id: UUID) {
        guard id != noteID else { return }
        guard !ai.isWriting else { message = "Merlin is still writing this note."; return }
        leave()
        guard let s = library.sheet(id) else { refreshList(); return }
        noteID = id
        base = s.markup
        dirty = false
        lastEdit = nil
        if !ai.isWriting { ai = NoteAIEdit() }
        message = nil
        textView.load(s.markup)
        setTitle(s.name)
        refreshList()
    }

    func newNote() {
        guard !ai.isWriting else { message = "Merlin is still writing this note."; return }
        leave()
        let n = library.createBlankNote()
        select(n.id)
    }

    /// Saves the open note, and throws it away if it is empty and was never named.
    func leave() {
        save()
        if let id = noteID, library.discardIfEmpty(id) {
            // Repair 4a: a note thrown away takes its unsent "Tell Merlin" text with it.
            drafts[id] = nil
            objectWillChange.send()
            noteID = nil
            refreshList()
        }
    }

    func close() { onClose?() }

    func rename() {
        renaming = false
        guard let id = noteID else { return }
        let n = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != title else { nameDraft = title; return }
        save()
        if library.renameSheet(id, to: n) {
            setTitle(n)
        } else {
            message = "Another note already has that name."
            nameDraft = title
        }
    }

    private func setTitle(_ name: String) {
        title = name
        if !renaming { nameDraft = name }
    }

    // MARK: Typing and saving

    func textDidChange(_ notification: Notification) {
        if noteID == nil { // the open note was deleted elsewhere: what you type starts a new one
            // Repair 4a: text typed in the box with no note open is not carried to the note this typing starts.
            drafts[Self.noNoteKey] = nil
            objectWillChange.send()
            let n = library.createBlankNote()
            noteID = n.id
            base = ""
            setTitle(n.name)
        }
        if !textView.hasMarkedText() { textView.restyle() }
        dirty = true
        lastEdit = Date()
        if case .applied = ai.phase { objectWillChange.send() } // the Undo button may go
        DispatchQueue.main.asyncAfter(deadline: .now() + NoteAutosave.delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, NoteAutosave.isDue(lastEdit: self.lastEdit, now: Date()) else { return }
                self.save()
            }
        }
    }

    func save() {
        guard let id = noteID, dirty else { return }
        let text = textView.string
        let stored = library.sheet(id)?.markup ?? base
        let merged = NoteAutosave.merged(text: text, base: base, stored: stored)
        dirty = false
        lastEdit = nil
        base = merged
        if merged != text { textView.replaceAll(with: merged, actionName: "Update") }
        if let s = library.saveNoteText(id, merged) { setTitle(s.name) }
    }

    private func libraryChanged() {
        refreshList()
        guard let id = noteID else { return }
        guard let s = library.sheet(id) else {
            // Deleted elsewhere: show the newest note, or nothing.
            drafts[id] = nil
            noteID = nil
            base = ""
            dirty = false
            textView.load("")
            if let first = list.first { select(first.id) } else { setTitle("") }
            return
        }
        setTitle(s.name)
        if !dirty, !ai.isWriting, s.markup != base {
            let sel = textView.selectedRange()
            base = s.markup
            textView.load(s.markup)
            let len = (s.markup as NSString).length
            textView.setSelectedRange(NSRange(location: min(sel.location, len), length: 0))
        }
    }

    // MARK: Merlin edits the note

    func runAI() {
        guard let id = noteID else { return }
        save()
        let text = textView.string
        let instr = instruction
        draftID = id
        guard ai.start(noteID: id, text: text, instruction: instr) else { return }
        message = nil
        textView.isEditable = false
        NoteAI.run(NoteAI.prompt(note: text, instruction: instr), NoteAI.system) { [weak self] result in
            let finish: () -> Void = { MainActor.assumeIsolated { self?.aiDone(result) } }
            if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
        }
    }

    private func aiDone(_ result: Result<String, NoteAIError>) {
        textView.isEditable = true
        if let new = ai.finish(result, noteID: noteID, text: textView.string) {
            textView.replaceAll(with: new, actionName: "Merlin's Edit")
            if let d = draftID { drafts[d] = nil; objectWillChange.send() }
            save()
        } else if case .failed(let why) = ai.phase {
            message = why
        }
    }

    func undoAI() {
        guard let before = ai.undo(noteID: noteID, text: textView.string) else { return }
        textView.replaceAll(with: before, actionName: "Undo Merlin's Edit")
        save()
    }
}

// MARK: - Views

private let ink = Theme.ink.color
private let inkSecondary = Theme.inkSecondary.color
private let inkTertiary = Theme.inkTertiary.color
private let hair = Theme.hairline.color
private let hairStrong = Theme.hairlineStrong.color

struct NoteWindowView: View {
    @ObservedObject var session: NoteSession
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(hair).frame(height: 1)
            HStack(spacing: 0) {
                if session.listOpen {
                    NoteSidebar(session: session).frame(width: 176)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Rectangle().fill(hair).frame(width: 1)
                }
                VStack(spacing: 0) {
                    NoteEditorHost(scroll: session.scroll)
                    if let m = session.message {
                        Text(m).font(.geist(11.5)).foregroundStyle(inkSecondary).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14).padding(.bottom, 6)
                    }
                    aiBox
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: nameFocused) { _, f in
            session.renaming = f
            if !f { session.rename() }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            NoteHeaderButton(symbol: "sidebar.left", help: session.listOpen ? "Hide the list" : "Show the list") {
                withAnimation(Motion.animation(Motion.small)) { session.listOpen.toggle() }
            }
            TextField("Untitled note", text: $session.nameDraft)
                .textFieldStyle(.plain)
                .font(.geist(13, .semibold))
                .foregroundStyle(ink)
                .focused($nameFocused)
                .onSubmit { nameFocused = false }
                .help("The name follows the first line until you rename it here")
            Spacer(minLength: 6)
            NoteHeaderButton(symbol: "plus", help: "New note") { session.newNote() }
            NoteHeaderButton(symbol: "xmark", help: "Close") { session.close() }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
    }

    private var aiBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(.geist(11, .semibold)).foregroundStyle(inkTertiary)
            TextField("Tell Merlin: add the SUVAT equations, make this shorter…", text: $session.instruction)
                .textFieldStyle(.plain)
                .font(.geist(12.5))
                .foregroundStyle(ink)
                .disabled(session.ai.isWriting)
                .onSubmit { session.runAI() }
            if session.ai.isWriting {
                ProgressView().controlSize(.small)
                Text("Writing…").font(.geist(11.5, .semibold)).foregroundStyle(inkSecondary)
            } else if session.canUndoAI {
                Button("Undo") { session.undoAI() }
                    .buttonStyle(.plain).font(.geist(11.5, .semibold)).foregroundStyle(inkSecondary)
                    .help("Put back the text from before Merlin's edit (⌘Z works too)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(hair))
        .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 4)
    }
}

private struct NoteSidebar: View {
    @ObservedObject var session: NoteSession

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.geist(10.5, .semibold)).foregroundStyle(inkTertiary)
                TextField("Search notes", text: $session.query).textFieldStyle(.plain).font(.geist(12))
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(hair))
            .padding(.horizontal, 8).padding(.top, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(session.list, id: \.id) { n in
                        NoteRow(note: n, selected: n.id == session.noteID) { session.select(n.id) }
                    }
                    if session.list.isEmpty {
                        Text(session.query.isEmpty ? "No notes yet" : "No match")
                            .font(.geist(11.5)).foregroundStyle(inkTertiary).padding(10)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
    }
}

private struct NoteRow: View {
    let note: Note
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(note.name.isEmpty ? NoteTitle.untitled : note.name)
                    .font(.geist(12, .semibold)).foregroundStyle(ink).lineLimit(1)
                Text(snippet).font(.geist(11)).foregroundStyle(inkTertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                .fill(selected ? hairStrong : hovering ? hair : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var snippet: String {
        let lines = note.body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let rest = lines.first == note.name ? Array(lines.dropFirst()) : lines
        return rest.first ?? note.lastChanged.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct NoteHeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.geist(10.5, .semibold))
                .foregroundStyle(hovering ? ink : inkSecondary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(hovering ? hairStrong : Color.clear))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.animation(Motion.small)) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The session's own scroll view (it lives as long as the window, so the text and its Undo survive redraws).
private struct NoteEditorHost: NSViewRepresentable {
    let scroll: NSScrollView
    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        scroll.removeFromSuperview()
        scroll.frame = box.bounds
        scroll.autoresizingMask = [.width, .height]
        box.addSubview(scroll)
        return box
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
