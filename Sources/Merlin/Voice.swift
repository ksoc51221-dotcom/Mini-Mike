import AppKit
import AVFoundation
import SwiftUI

/// Where a spoken (or typed) command goes. Decided here, on this Mac, by rules, so routing costs nothing.
enum CommandCenter {
    enum Route: Equatable {
        /// "Add … to my calendar": understood on this Mac and shown as a card.
        case calendar
        /// "Summarize this video", "listen along": the video summarizer.
        case video(VideoIntent)
        /// "Open microeconomics note", "show my physics terms" (a sheet with that exact name): opens the sheet.
        case openNote(String)
        /// "Add this to my macro note": the newest answer goes into the sheet.
        case addToNote(String)
        /// "Make a new note called macro terms".
        case newNote(String)
        /// "Show my chats" / "show my notes": the edge panel, pinned.
        case openChats
        case openNotes
        /// "Add Notion to the dock", "remind me in 25 minutes", "pause": one fixed action (see `ActionCommand`).
        case act(LibraryAssistant.Action)
        /// Anything else is a question for Claude.
        case ask

        /// One of the commands that act and open no chat (`NoteCommand` and `ActionCommand`).
        var isNoteCommand: Bool {
            switch self {
            case .openNote, .addToNote, .newNote, .openChats, .openNotes, .act: return true
            case .calendar, .video, .ask: return false
            }
        }
    }

    /// Takes the wake-up words off the front ("Hey Merlin, …"). "Margin" still works: it was the app's old name.
    static func cleaned(_ spoken: String) -> String {
        var s = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: #"^\s*(?:(?:hey|hi|okay|ok)[ ,]+(?:merlin|margin)\b|merlin\b|margin\s*(?:[,.:!]|$))[ ,.:!]*"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"^\s*(?:hey|hi|okay|ok)[ ,]+"#, with: "", options: [.regularExpression, .caseInsensitive])
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `sheets`: the names of the sheets (named notes), so "show my physics terms" can open one. `actions`: the apps, songs
    /// and routines the fixed actions may name. A fixed action comes first, with strict anchors ("add Calendar to the dock"
    /// would read as a calendar request otherwise), but "open X" opens a sheet called X before an app called X. Then
    /// calendar and video, exactly as before; a note command is checked last and only with strict rules (`NoteCommand`).
    /// Round 19 (S2): the plain form first (every earlier route stays). Only when it is a question for Claude, the exact
    /// rules read the words again without the wake and polite parts (`ruleWords`): "can you set a timer for ten minutes".
    /// Calendar and video read only the plain form. The words that go on (to the agent loop, a chat, the own-words
    /// checks) are never changed: this is for matching only.
    static func route(_ text: String, now: Date = Date(), sheets: [String] = [], actions: ActionContext = ActionContext()) -> Route {
        if let a = actionRoute(text, sheets: sheets, actions: actions) { return a }
        // The exact fixed actions on the plain words come before the calendar card ("can you remind me in ten minutes").
        let plain = ruleWords(text)
        let stripped = !plain.isEmpty && plain != text.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped, let a = actionRoute(plain, sheets: sheets, actions: actions) { return a }
        if CalendarIntent.looksLikeRequest(text, now: now) { return .calendar }
        if let video = VideoIntent.parse(text) { return .video(video) }
        if let note = NoteCommand.parse(text, sheets: sheets) { return note }
        if stripped, let note = NoteCommand.parse(plain, sheets: sheets), note.isNoteCommand { return note }
        return .ask
    }

    /// The fixed action (or, for "open X", a sheet called X) these exact words name.
    private static func actionRoute(_ text: String, sheets: [String], actions: ActionContext) -> Route? {
        guard let a = ActionCommand.parse(text, context: actions) else { return nil }
        if a.type == "app_open", let note = NoteCommand.parse(text, sheets: sheets) { return note }
        return .act(a)
    }

    /// Round 19 (S2): wake and polite parts in front, in any stack ("hey merlin, can you please …", "i need you to …",
    /// "would you mind …"), and "please", "for me", "thanks" at the end.
    static let leadParts = #"^[\s,.:;!]*(?:(?:hey|hi|ok|okay)[\s,]+(?:merlin|margin)|merlin|please|would you mind|(?:can|could|would|will) you|i (?:need|want) you to|i['’]d like you to|i would like you to|go ahead and)\b[\s,.:;!]*"#
    static let tailParts = #"[\s,.:;!]*\b(?:please|for me|thanks|thank you)[\s,.:;!?]*$"#

    /// Round 19 (S2): the one normaliser before the exact rules, for every spoken and typed entry: the words without the
    /// wake and polite parts (`leadParts`, `tailParts`), case kept. For matching only.
    static func ruleWords(_ text: String) -> String {
        var s = cleaned(text)
        while true {
            let next = s.replacingOccurrences(of: leadParts, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: tailParts, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if next == s { return s }
            s = next
        }
    }
}

/// Hold the talk key (Tab + Q unless changed) and talk; let go and Merlin acts on it.
/// Your voice is turned into text by one of two engines (Settings → General → Voice):
/// - "On this Mac" (the default): Apple's speech model. The sound never leaves this Mac.
/// - "Groq Whisper" (only with a saved Groq key): when you let go, the sound of that one press is made into a WAV in
///   memory and sent once to Groq (api.groq.com) to be turned into text. Apple's live words still show while you talk,
///   and are used instead if Groq fails, is slow, or refuses the key. With the sound goes a short `prompt`: Merlin's name
///   and the text of your last few presses that Groq itself made (see `SpeechContext`), so Groq gets nothing new.
/// Either way the sound is held in memory only, is never saved to disk, and is dropped once the text is ready.
/// The resulting text goes on, and only to Claude if it's a question for Claude.
///
/// It starts listening the instant you press (see `Dictation`): there's no "getting ready".
final class VoiceController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working(String)
        case listening
        /// Apple's English speech model isn't ready. Only `.notOnMac` asks to download; the other two offer Try again.
        case needsModel(String, Dictation.ModelProblem = .notOnMac)
        case micDenied
        case message(String)
    }

    @Published var phase: Phase = .idle
    /// What's been heard so far.
    @Published var text = ""
    @Published var level: Float = 0
    /// Which engine made the last text (shown under it for a moment as the orb leaves).
    @Published var engine: VoiceEngine?
    /// The pill is on screen (drives its appear / leave motion).
    @Published var presented = false
    /// A press started (bumped on each press; the orb's ripple ring follows it).
    @Published var pressCount = 0
    /// A finished command, as text.
    var onCommand: ((String) -> Void)?

    /// Where the Groq key is read, how Groq is reached, and which engine is chosen. Tests swap all three.
    var keys: GroqKeyStore = GroqKeys.shared
    var transport: GroqTransport = GroqTranscriber.liveTransport
    var settings: Settings = .shared
    /// What Groq heard lately, sent back to it as a hint (memory only: see `SpeechContext`).
    private(set) var speechContext = SpeechContext()
    /// The "Groq refused the key" line has been shown this run.
    private var toldBadKey = false
    /// Bumped by every press and by dismiss: a slow Groq answer for an older press is then thrown away.
    private var session = 0

    private let pill = VoicePill()
    private var dictation: Dictation?
    /// The talk keys are down.
    private var held = false
    private var limit: Timer?
    private var hideWork: DispatchWorkItem?
    /// Shown once per run when Groq refuses the key (the on-device text is still used).
    static let groqSilentMessage = "Groq did not answer. Try again."
    static let groqRefusedMessage = "Groq refused the key. Check it in Settings."
    static let badKeyMessage = "Groq key refused. Used this Mac's text."
    /// Longest a single command can be.
    private static let maxSeconds: TimeInterval = 45

    init() { pill.attach(self) }

    var isBusy: Bool { phase != .idle }

    /// Loads the speech model in the background (call once at launch) so the first press is as quick as the rest.
    func warmUp() {
        Task.detached(priority: .utility) { await Dictation.warmUp() }
    }

    // MARK: Hold to talk

    func talkStart() {
        guard dictation == nil, !held else { return }
        hideWork?.cancel()
        held = true
        session += 1
        text = ""
        level = 0
        engine = nil
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            listen()
        case .notDetermined: // the very first press: macOS asks once
            phase = .working("Allow the microphone…")
            pill.show()
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !granted { self.held = false; self.phase = .micDenied }
                    else if self.held { self.listen() }
                    else { self.show("Microphone is on. Hold \(KeybindStore.shared.current.chord(.talk).display) and speak.") }
                }
            }
        default:
            phase = .micDenied
            pill.show()
        }
    }

    /// The pill is up and the microphone is on, all at once.
    private func listen() {
        let d = Dictation()
        dictation = d
        d.onText = { [weak self] words in self?.text = words }
        d.onLevel = { [weak self] value in self?.level = value }
        d.onFailure = { [weak self] error in self?.listeningFailed(error) }
        // With Groq chosen and a key saved, a missing Apple model is no reason to stop: record, and let Groq make the text.
        d.recordOnlyIfNoModel = VoiceDecision.usesGroq(choice: settings.voiceEngine, keys: keys)
        phase = .listening
        pressCount += 1
        pill.show()
        d.start()
        limit?.invalidate()
        limit = Timer.scheduledTimer(withTimeInterval: Self.maxSeconds, repeats: false) { [weak self] _ in self?.talkEnd() }
    }

    private func listeningFailed(_ error: Error) {
        limit?.invalidate()
        dictation = nil
        held = false
        level = 0
        if case Dictation.Failure.notInstalled = error {
            claimModel()
        } else {
            show("Couldn't listen: \(error.localizedDescription)")
        }
    }

    func talkEnd() {
        guard held else { return }
        held = false
        guard let d = dictation else { return }
        dictation = nil
        limit?.invalidate()
        let mine = session
        Task { await finish(d, session: mine) }
    }

    /// You let go: Apple's text, then (when chosen and a key is saved) Groq's, which replaces it. Any Groq problem falls
    /// back to Apple's text. A tap shorter than 0.4 s, or one where Apple heard no words, is dropped.
    @MainActor
    private func finish(_ d: Dictation, session mine: Int) async {
        let choice = settings.voiceEngine
        phase = .working(choice == .groq ? "Transcribing…" : "Got it…")
        let spoken = (await d.finish()).trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = d.clip
        d.releaseClip()
        guard mine == session else { return } // a new press, or dismissed, while this one finished
        level = 0
        if !spoken.isEmpty { text = spoken }
        let result = await VoiceDecision.resolve(appleText: spoken, clip: clip, choice: choice, keys: keys, transport: transport,
                                                 prompt: speechContext.whisperPrompt)
        guard mine == session else { return } // a slow Groq answer for an older press
        switch result {
        case .discard:
            show("Didn't catch that. Hold \(KeybindStore.shared.current.chord(.talk).display) and speak.")
        case .noAnswer(let badKey):
            show(badKey ? Self.groqRefusedMessage : Self.groqSilentMessage) // no text from anyone: no chat opens
        case let .deliver(final, used, badKey):
            text = final
            engine = used
            speechContext.remember(final, sentToGroq: used == .groq)
            if VoiceDecision.shouldTellBadKey(badKey, alreadyTold: toldBadKey) {
                toldBadKey = true
                show(Self.badKeyMessage)
            } else {
                phase = .idle
                pill.hide(after: 0.9) // long enough to read which engine made the text; the chat opens at once
            }
            onCommand?(final)
        }
    }

    /// A press found no ready model. The model is often on this Mac and only needs claiming for Merlin: do that
    /// without asking. Only a model that truly isn't here gets the Download prompt (that download needs your OK).
    /// Every step goes to ~/Library/Logs/Merlin/voice.log, so the cause can be read after the fact.
    func claimModel() {
        phase = .working(Self.claimingText)
        pill.show()
        let mine = session
        Task { @MainActor in
            let probe = await Dictation.probe()
            Dictation.log("press found no ready model: \(probe.line)")
            guard mine == self.session, self.phase == .working(Self.claimingText) else { return }
            if probe.problem == .notOnMac {
                self.phase = .needsModel("English", .notOnMac)
                self.pill.show()
                return
            }
            // It normally takes about 15 seconds. If macOS never answers, stop waiting and say so (no Download).
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
                guard let self, mine == self.session, self.phase == .working(Self.claimingText) else { return }
                Dictation.log("claim still running after 45 s")
                self.phase = .needsModel("English", probe.problem)
                self.pill.show()
            }
            let ready = await Dictation.allocateIfOnThisMac()
            // A claim that ends after the 45 s prompt still counts: the prompt then turns into "Ready".
            guard mine == self.session, Self.acceptsLateResult(self.phase) else { return }
            if ready {
                Task.detached(priority: .utility) { await Dictation.warmUp() }
                self.show("Ready. Hold \(KeybindStore.shared.current.chord(.talk).display) to talk, let go to send.")
            } else {
                let after = await Dictation.probe()
                Dictation.log("claim failed: \(after.line)")
                guard mine == self.session, Self.acceptsLateResult(self.phase) else { return }
                self.phase = .needsModel("English", after.problem)
                self.pill.show()
            }
        }
    }

    static let claimingText = "Getting the voice model ready…"

    /// Whether the end of a model claim may still change the pill: while it waits, or while it shows the "not ready"
    /// prompt that the 45 s timer put up. Never over a new press, a message, or the Download prompt.
    static func acceptsLateResult(_ phase: Phase) -> Bool {
        switch phase {
        case .working(let s): return s == claimingText
        case .needsModel(_, let problem): return problem != .notOnMac
        default: return false
        }
    }

    /// "Try again" on the "not ready" prompt: claim the model again.
    func retryModel() {
        session += 1
        claimModel()
    }

    /// The pill's words for each model fault. Only `notOnMac` says the model is missing.
    static func modelCaption(_ lang: String, _ problem: Dictation.ModelProblem) -> String {
        switch problem {
        case .notOnMac: return "Get the \(lang) voice model?"
        case .notReady: return "The \(lang) voice model isn't ready yet"
        case .noLocale: return "macOS didn't answer about the voice model"
        }
    }

    static func modelHint(_ problem: Dictation.ModelProblem) -> String {
        switch problem {
        case .notOnMac: return "Apple's speech model isn't on this Mac. Download it, or use a Groq key instead."
        case .notReady: return "It's on this Mac, but macOS hasn't set it up for Merlin. Try again, or use a Groq key."
        case .noLocale: return "macOS gave no English model this time. Try again, or use a Groq key."
        }
    }

    // MARK: The download prompt

    /// The pill's Download button: this is the consent to download. Apple's model comes down once, then works offline.
    /// (When the model is already on this Mac, Merlin claims it without this prompt: see `listeningFailed`.)
    func downloadModel() {
        phase = .working("Downloading the English speech model… 0%")
        Task { @MainActor in
            do {
                try await Dictation.installModel { [weak self] fraction in
                    self?.phase = .working("Downloading the English speech model… \(Int(fraction * 100))%")
                }
                Task.detached(priority: .utility) { await Dictation.warmUp() }
                show("Ready. Hold \(KeybindStore.shared.current.chord(.talk).display) to talk, let go to send.")
            } catch {
                show("Couldn't download it: \(error.localizedDescription)")
            }
        }
    }

    /// "Use a Groq key" on the model prompt: Settings → General, where the Groq key field is.
    var onOpenGroqSettings: (() -> Void)? = { LibraryWindow.shared.showSettings(section: .general) }
    func openGroqKeySettings() {
        dismiss()
        onOpenGroqSettings?()
    }

    func dismiss() {
        session += 1
        cueLine = nil
        dictation?.cancel()
        dictation = nil
        held = false
        limit?.invalidate()
        phase = .idle
        pill.hide(after: 0)
    }

    /// One line of result for a command that acted ("Opened Microeconomics terms"). It hides by itself, like any message.
    /// Listening or turning a new press into text: a late result line must not cover it.
    var isTalking: Bool { Self.talking(phase, cue: cueLine) }

    /// R1 (fault 2): listening, or turning a press into text. The route model's thinking cue (`cue`, F3) is not talking:
    /// another run's last line or question shows over it (`endThinking` then leaves that line alone).
    static func talking(_ phase: Phase, cue: String?) -> Bool {
        switch phase {
        case .working(let line): return cue == nil || line != cue
        case .listening: return true
        default: return false
        }
    }

    /// The line the thinking cue shows while it is up (nil when no cue).
    private var cueLine: String?

    func say(_ line: String) {
        hideWork?.cancel()
        show(line)
    }

    /// Round 18 (F3): the thinking cue while a route model call runs: the working orb with the tool loop's own line.
    func thinking(_ line: String) {
        hideWork?.cancel()
        cueLine = line
        phase = .working(line)
        pill.show()
    }

    /// Removes that cue, only if it still shows (a new press, a result line or an error is never covered).
    func endThinking(_ line: String) {
        cueLine = nil
        guard phase == .working(line) else { return }
        phase = .idle
        pill.hide(after: 0)
    }

    private func show(_ message: String) {
        phase = .message(message)
        pill.show()
        scheduleHide()
    }

    private func scheduleHide() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, case .message = self.phase else { return }
            self.phase = .idle
            self.pill.hide(after: 0)
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    /// For the demo: a state without any audio.
    func debugSet(_ phase: Phase, text: String = "", level: Float = 0) {
        self.phase = phase
        self.text = text
        self.level = level
        presented = true // the view is visible without `show()` (demo pictures)
    }
    var debugPill: VoicePill { pill }
}

// MARK: - The listening orb

final class VoicePill {
    /// The panel: room for the orb, its rings and ripple, and the caption card under it. Everything outside them is clear.
    static let size = NSSize(width: 320, height: 290)
    private let panel = FloatingPanel(size: VoicePill.size, canKey: false)
    private var host: NSHostingView<ThemedRoot<VoicePillView>>?
    private weak var voice: VoiceController?

    func attach(_ voice: VoiceController) {
        self.voice = voice
        let view = NSHostingView(rootView: ThemedRoot { VoicePillView(voice: voice) })
        view.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = view
        panel.hasShadow = false // the orb draws its own glow, the card its own shadow
        panel.ignoresMouseEvents = true
        host = view
    }

    /// Near the mouse, clear of the screen's edges.
    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panel.frame.size
        var origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y + 20)
        origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - size.width - 8)
        origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - size.height - 8)
        panel.setFrameOrigin(origin)
        panel.alphaValue = 1 // the view fades and scales itself in
        if !panel.isVisible { panel.orderFrontRegardless() }
        voice?.presented = true
    }

    func hide(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let voice = self.voice, voice.phase == .idle else { return }
            voice.presented = false // the view fades and scales itself out
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if voice.phase == .idle && !voice.presented { self.panel.orderOut(nil) }
            }
        }
    }

    /// Only the Download / Open Settings states have buttons to click.
    func setClickable(_ on: Bool) { panel.ignoresMouseEvents = !on }

    var debugImage: CGImage? {
        return host?.snapshotRep()?.cgImage
    }
}

private let accent = Theme.accent.color

/// The orb, with one caption line (the words so far, or what's happening) and one small hint line under it.
struct VoicePillView: View {
    @ObservedObject var voice: VoiceController
    @State private var scale: CGFloat = 0.95
    @State private var opacity: Double = 0

    var body: some View {
        VStack(spacing: -14) { // the canvas has room for the ripple; pull the card up under the orb
            VoiceOrb(mood: mood, level: voice.level, pressCount: voice.pressCount)
            card
        }
        .frame(width: VoicePill.size.width, height: VoicePill.size.height, alignment: .bottom)
        .scaleEffect(Motion.still || Motion.reduceMotion ? 1 : scale, anchor: .bottom)
        .opacity(Motion.still ? 1 : opacity)
        .onChange(of: voice.presented) { _, on in
            let reduce = Motion.reduceMotion
            if on { // in: opacity 0 → 1, scale 0.95 → 1, 0.3 s
                withAnimation(reduce ? .easeOut(duration: 0.12) : .easeOut(duration: 0.3)) { scale = 1; opacity = 1 }
            } else { // out: scale → 0.97, opacity → 0
                withAnimation(reduce ? .easeOut(duration: 0.12) : Motion.exit, completionCriteria: .logicallyComplete) {
                    scale = 0.97; opacity = 0
                } completion: {
                    if !voice.presented { scale = 0.95 } // the next appear starts at 0.95 again
                }
            }
        }
        .onChange(of: voice.phase) { _, phase in
            switch phase {
            case .needsModel, .micDenied: voice.debugPill.setClickable(true)
            default: voice.debugPill.setClickable(false)
            }
        }
    }

    private var mood: VoiceOrb.Mood {
        switch voice.phase {
        case .listening: return .listening
        case .working: return .working
        default: return .calm
        }
    }

    private var card: some View {
        VStack(spacing: 3) {
            Text(caption)
                .font(.mUI.weight(.semibold)).foregroundStyle(Theme.ink.color)
                .lineLimit(2).truncationMode(voice.phase == .listening ? .head : .tail).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let hint {
                Text(hint)
                    .font(.mMeta).foregroundStyle(Theme.inkSecondary.color)
                    .lineLimit(2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action.padding(.top, 5)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: 296)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            .fill(Motion.still ? AnyShapeStyle(Theme.surface.color) : AnyShapeStyle(.regularMaterial)))
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.surfaceTint.color))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.hairline.color, lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        .padding(.bottom, 10)
        .opacity(caption.isEmpty ? 0 : 1)
    }

    private var caption: String {
        switch voice.phase {
        case .listening: return voice.text.isEmpty ? "Listening…" : voice.text
        case .working(let s): return s
        case .needsModel(let lang, let problem): return VoiceController.modelCaption(lang, problem)
        case .micDenied: return "Microphone is off for Merlin"
        case .message(let m): return m
        case .idle: return voice.text // the finished text, for the moment the orb takes to leave
        }
    }

    private var hint: String? {
        switch voice.phase {
        case .listening: return "Let go of \(KeybindStore.shared.current.chord(.talk).display) to send"
        case .needsModel(_, let problem): return VoiceController.modelHint(problem)
        case .micDenied: return "Allow it in System Settings → Privacy & Security → Microphone."
        case .idle: return voice.engine?.title
        default: return nil
        }
    }

    @ViewBuilder
    private var action: some View {
        switch voice.phase {
        case .needsModel(_, let problem):
            HStack(spacing: 8) {
                Button("Use a Groq key") { voice.openGroqKeySettings() }.buttonStyle(QuietPillAction())
                if problem == .notOnMac {
                    Button("Download") { voice.downloadModel() }.buttonStyle(PillAction(fill: accent))
                } else {
                    Button("Try again") { voice.retryModel() }.buttonStyle(PillAction(fill: accent))
                }
            }
        case .micDenied:
            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                voice.dismiss()
            }.buttonStyle(PillAction(fill: accent))
        default:
            EmptyView()
        }
    }
}

/// The second, quiet choice next to a filled one: text on a hairline outline.
private struct QuietPillAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.geist(12, .medium))
            .foregroundStyle(Theme.ink.color.opacity(configuration.isPressed ? 0.6 : 1))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).strokeBorder(Theme.hairlineStrong.color, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }
}

/// A filled accent button for the voice pill. The system's prominent style draws grey here, because the pill's
/// panel never becomes the key window.
private struct PillAction: ButtonStyle {
    let fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.geist(12, .semibold))
            .foregroundStyle(Theme.onAccent.color)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(fill.opacity(configuration.isPressed ? 0.75 : 1)))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }
}
