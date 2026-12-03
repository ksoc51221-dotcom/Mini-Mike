import AppKit
import SwiftUI

// Merlin's shared motion helpers (round twelve, the motion list in ~/.claude/plans/merlin-motion-list.md). Owner: the
// Merlin assistant session; other sessions call these, they don't edit them. House rules: only opacity, offset, scale,
// blur and rotation move; nothing lasts over 0.4 s except the burst (0.45 s); an effect plays once per item; Reduce
// Motion keeps a 0.15 s fade and drops movement, scale and particles; headless pictures (`Motion.still`) draw the final
// frame; no clock runs while nothing is on screen.

enum AgentMotion {
    /// The house spring for arrivals and glides: response 0.32 s, critically damped (no bounce). Motion list rule 1.
    static let arrive = Animation.spring(response: 0.32, dampingFraction: 1)
    /// Hover, press and colour changes: ease-out 0.16 s. Motion list rule 2.
    static let hover = Animation.easeOut(duration: 0.16)
    /// The Reduce Motion fade that replaces movement.
    static let fade = Animation.easeOut(duration: 0.15)
    /// True when effects draw their final frame at once: Reduce Motion, or a headless picture.
    static var still: Bool { Motion.reduceMotion || Motion.still }
    /// The house spring, or the fade under Reduce Motion.
    static var arriveOrFade: Animation { Motion.reduceMotion ? fade : arrive }

    /// Which items already played their one-time effect (a class, so recording it never redraws the view).
    final class Ledger {
        private(set) var seeded = false
        private var seen: Set<AnyHashable> = []
        /// The items on screen at the first look: they never play.
        func seed<S: Sequence>(_ ids: S) where S.Element: Hashable {
            guard !seeded else { return }
            seeded = true
            seen.formUnion(ids.map { AnyHashable($0) })
        }
        func played(_ id: AnyHashable) -> Bool { seen.contains(id) }
        func record(_ id: AnyHashable) { seen.insert(id) }
    }
}

// MARK: 1 + 2. Arrival with stagger

/// Entry 1 + 2: a fade, a 6 pt rise and a 4 pt blur to sharp, delayed 0.04 s x index (index capped at 6); once per view identity. Reduce Motion: fade only.
struct MerlinArrival: ViewModifier {
    let index: Int
    var play: Bool = true
    @State private var shown = false

    func body(content: Content) -> some View {
        let on = shown || !play || Motion.still
        let move = !Motion.reduceMotion && !on
        content
            .opacity(on ? 1 : 0)
            .offset(y: move ? 6 : 0)
            .blur(radius: move ? 4 : 0)
            .onAppear {
                guard !shown else { return }
                guard play, !Motion.still else { shown = true; return }
                let delay = 0.04 * Double(min(max(index, 0), 6))
                withAnimation(AgentMotion.arriveOrFade.delay(delay)) { shown = true }
            }
    }
}

extension View {
    /// Entry 1 + 2: the house arrival (fade, 6 pt rise, 4 pt blur to sharp), staggered by `index`; `play: false` shows it at once.
    func merlinArrival(index: Int = 0, play: Bool = true) -> some View { modifier(MerlinArrival(index: index, play: play)) }
    /// Entry 4: a soft light sweeps across this line once each 1.6 s while `active`. Reduce Motion: no sweep, accent colour.
    func stepSweep(active: Bool = true) -> some View { modifier(StepSweep(active: active)) }
    /// Entry 7: a border light that follows the pointer; brighter while `lit`. Reduce Motion: a steady accent border.
    func edgeLamp(cornerRadius: CGFloat, focused: Bool, lit: Bool) -> some View {
        modifier(EdgeLamp(cornerRadius: cornerRadius, focused: focused, lit: lit))
    }
    /// Entry 8: hover lift 1.02, press 0.98, a tilt of at most 4 degrees toward the pointer. Reduce Motion: a colour change only.
    func liftTilt(pressed: Bool = false, cornerRadius: CGFloat = 12) -> some View {
        modifier(LiftTilt(pressed: pressed, cornerRadius: cornerRadius))
    }
}

// MARK: 3. Word reveal

/// Entry 3: the words appear one after another (about 25 a second, all within 1.2 s); hidden words are drawn clear, so the size is final from the start. Reduce Motion: all at once.
struct WordReveal: View {
    let text: AttributedString
    /// Latched at the first look: a later redraw that says false doesn't cut a reveal short.
    @State private var play: Bool
    @State private var start: Date?
    @State private var done = false

    init(text: AttributedString, play: Bool) {
        self.text = text
        _play = State(initialValue: play)
    }

    static let wordsPerSecond = 25.0
    static let maxDuration = 1.2

    /// The character offset where each word ends.
    private var wordEnds: [Int] {
        var ends: [Int] = []
        var inWord = false
        for (i, c) in text.characters.enumerated() {
            if c.isWhitespace { if inWord { ends.append(i) }; inWord = false } else { inWord = true }
        }
        if inWord { ends.append(text.characters.count) }
        return ends
    }

    private var duration: Double { min(Self.maxDuration, Double(max(wordEnds.count, 1)) / Self.wordsPerSecond) }

    var body: some View {
        if !play || done || AgentMotion.still {
            Text(text)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                Text(revealed(at: ctx.date))
            }
            .onAppear {
                start = Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { done = true }
            }
        }
    }

    private func revealed(at now: Date) -> AttributedString {
        let ends = wordEnds
        guard let start, !ends.isEmpty else { return hidden(from: 0) }
        let shown = Self.shownCount(elapsed: now.timeIntervalSince(start), wordCount: ends.count, duration: duration)
        return shown >= ends.count ? text : hidden(from: ends[shown - 1])
    }

    /// How many words show after `elapsed` seconds: always in 1...wordCount (0 only when there are no words). The
    /// first timeline date can be older than `start` (set in onAppear), so a negative time shows the first word;
    /// NaN shows the first word, +infinity all of them. Inside the reveal it is the same count as before.
    static func shownCount(elapsed: Double, wordCount: Int, duration: Double) -> Int {
        guard wordCount >= 1 else { return 0 }
        let x = elapsed / (duration / Double(wordCount))
        guard x.isFinite else { return x > 0 ? wordCount : 1 }
        if x <= 0 { return 1 }
        if x >= Double(wordCount) { return wordCount }
        return min(wordCount, max(1, Int(x) + 1))
    }

    private func hidden(from offset: Int) -> AttributedString {
        var a = text
        let i = a.characters.index(a.startIndex, offsetBy: min(offset, a.characters.count))
        a[i..<a.endIndex].foregroundColor = Color.clear
        return a
    }
}

// MARK: 4. Step sweep

/// Entry 4: a soft light crosses the current step line, one sweep each 1.6 s; paused while the window is hidden. Reduce Motion: no sweep, accent colour.
struct StepSweep: ViewModifier {
    var active = true
    @State private var shown = true

    static let period = 1.6

    func body(content: Content) -> some View {
        if !active || Motion.still {
            content
        } else if Motion.reduceMotion {
            content.foregroundStyle(Ink.accent)
        } else {
            content
                .overlay {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !shown)) { ctx in
                        let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                        GeometryReader { g in
                            let band = max(40, g.size.width * 0.35)
                            LinearGradient(colors: [.white.opacity(0), .white.opacity(0.65), .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                                .frame(width: band)
                                .offset(x: -band + (g.size.width + band) * t)
                        }
                        .mask(content)
                        .blendMode(.plusLighter)
                    }
                    .allowsHitTesting(false)
                }
                .background(AgentShownProbe { shown = $0 })
        }
    }
}

// MARK: 5. Drawn tick

/// Entry 5: a tick whose two strokes draw in 0.3 s (ease-out), once. Reduce Motion: the full tick at once.
struct DrawnTick: View {
    let color: Color
    var size: CGFloat = 12
    var play: Bool = true
    @State private var progress: CGFloat = 0

    var body: some View {
        TickShape()
            .trim(from: 0, to: (!play || AgentMotion.still) ? 1 : progress)
            .stroke(color, style: StrokeStyle(lineWidth: max(1.4, size * 0.15), lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .onAppear {
                guard play, !AgentMotion.still, progress < 1 else { return }
                withAnimation(.easeOut(duration: 0.3)) { progress = 1 }
            }
            .accessibilityHidden(true)
    }

    struct TickShape: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX + r.width * 0.12, y: r.minY + r.height * 0.54))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.40, y: r.minY + r.height * 0.80))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.90, y: r.minY + r.height * 0.22))
            return p
        }
    }
}

// MARK: 6. Burst

/// Entry 6: six small dots fly 14 pt out and fade in 0.45 s, each time `trigger` changes (and on appear when it isn't 0); the clock ends itself. Reduce Motion: none.
struct Burst: View {
    let trigger: Int
    var color: Color = Ink.accent
    @State private var start: Date?

    static let duration = 0.45
    static let travel: CGFloat = 14

    var body: some View {
        ZStack {
            if let start {
                TimelineView(.animation) { ctx in
                    let t = min(1, ctx.date.timeIntervalSince(start) / Self.duration)
                    Canvas { g, size in
                        let c = CGPoint(x: size.width / 2, y: size.height / 2)
                        let eased = 1 - (1 - t) * (1 - t)
                        for i in 0..<6 {
                            let a = Double(i) / 6 * 2 * .pi - .pi / 2
                            let d = 6 + Self.travel * eased
                            let r = 2.2 * (1 - 0.4 * t)
                            let p = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
                            g.opacity = 1 - t
                            g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(color))
                        }
                    }
                }
            }
        }
        .frame(width: 2 * (Self.travel + 10), height: 2 * (Self.travel + 10))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { if trigger != 0 { fire() } }
        .onChange(of: trigger) { _, new in if new != 0 { fire() } }
    }

    private func fire() {
        guard !AgentMotion.still else { return }
        let now = Date()
        start = now
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.05) { if start == now { start = nil } }
    }
}

// MARK: 7. Edge lamp

/// Entry 7: a soft accent light on the border follows the pointer (angle from the centre, house spring); brighter while `lit`. Reduce Motion: a steady accent border.
struct EdgeLamp: ViewModifier {
    let cornerRadius: CGFloat
    let focused: Bool
    let lit: Bool
    @State private var size: CGSize = .zero
    @State private var angle: Double = -90
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay {
                if Motion.reduceMotion {
                    shape.strokeBorder(Ink.accent.opacity(focused ? 0.65 : 0.35), lineWidth: 1)
                } else {
                    ZStack {
                        shape.strokeBorder(focused ? Ink.accent.opacity(0.30) : Ink.outline.opacity(0.22), lineWidth: 1)
                        shape.strokeBorder(AngularGradient(gradient: Gradient(stops: [
                            .init(color: Ink.accent, location: 0), .init(color: Ink.accent.opacity(0), location: 0.09),
                            .init(color: Ink.accent.opacity(0), location: 0.91), .init(color: Ink.accent, location: 1)]),
                            center: .center, angle: .degrees(angle)), lineWidth: 1.5)
                            .opacity(lit ? 0.9 : (hovering ? 0.6 : 0))
                    }
                    .animation(AgentMotion.hover, value: hovering)
                    .animation(AgentMotion.hover, value: lit)
                    .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                guard !Motion.reduceMotion else { return }
                switch phase {
                case .active(let p):
                    hovering = true
                    var a = atan2(p.y - size.height / 2, p.x - size.width / 2) * 180 / .pi
                    while a - angle > 180 { a -= 360 }
                    while angle - a > 180 { a += 360 }
                    withAnimation(AgentMotion.arrive) { angle = a }
                case .ended:
                    hovering = false
                }
            }
    }
}

// MARK: 8. Lift and tilt

/// Entry 8: hover scale 1.02, press 0.98, a tilt of at most 4 degrees toward the pointer, ease-out 0.16 s. Reduce Motion: a soft tint only.
struct LiftTilt: ViewModifier {
    var pressed = false
    var cornerRadius: CGFloat = 12
    @State private var size: CGSize = .zero
    @State private var tilt = CGPoint.zero
    @State private var hovering = false

    static let maxTilt = 4.0

    func body(content: Content) -> some View {
        let reduce = Motion.reduceMotion
        let mag = min(1, hypot(tilt.x, tilt.y))
        content
            .overlay {
                if reduce {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Ink.onSurface.opacity(pressed ? 0.08 : (hovering ? 0.04 : 0)))
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(reduce ? 1 : (pressed ? 0.98 : (hovering ? 1.02 : 1)))
            .rotation3DEffect(.degrees(reduce || !hovering ? 0 : Self.maxTilt * mag),
                              axis: mag < 0.01 ? (x: 0, y: 1, z: 0) : (x: -tilt.y, y: tilt.x, z: 0), perspective: 0.6)
            .animation(.easeOut(duration: pressed ? 0.12 : 0.18), value: pressed)
            .animation(AgentMotion.hover, value: hovering)
            .animation(AgentMotion.hover, value: tilt)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hovering = true
                    guard size.width > 0, size.height > 0 else { return }
                    tilt = CGPoint(x: (p.x / size.width - 0.5) * 2, y: (p.y / size.height - 0.5) * 2)
                case .ended:
                    hovering = false
                    tilt = .zero
                }
            }
    }
}

/// Entry 8 as a button style: `LiftTilt` with the button's own press.
struct LiftTiltButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 12
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.liftTilt(pressed: configuration.isPressed, cornerRadius: cornerRadius)
    }
}

// MARK: Window probe

/// Tells its owner when its window is hidden (closed, minimised, fully covered) or shown, so repeating motion can pause (rule 7).
struct AgentShownProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView(onChange: onChange) }
    func updateNSView(_ view: ProbeView, context: Context) { view.onChange = onChange }

    final class ProbeView: NSView {
        var onChange: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []
        private var last: Bool?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { report(false); return }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                              NSWindow.didDeminiaturizeNotification]
            observers = names.map {
                NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.check() }
                }
            }
            check()
        }

        private func check() {
            guard let window else { return report(false) }
            report(window.occlusionState.contains(.visible) && !window.isMiniaturized)
        }

        private func report(_ shown: Bool) {
            guard shown != last else { return }
            last = shown
            let callback = onChange
            DispatchQueue.main.async { callback(shown) }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
