import SwiftUI

// The agent arc (Round 19 S3): one glowing arc round the dock's cog (and later round each task circle) while a task
// runs. One pure model (`AgentArcModel.of`, all the tests use it) and one small view. Zero idle cost: with no active
// task, or a hidden view, the model says `animates == false` and the view builds no TimelineView at all.
// Motion: motion.dev patterns translated to SwiftUI (a linear 1.4 s turn, a calm one-shot settle ring 1.0 -> 1.35 for
// done, a short fade for failed); nothing animates from scale 0, nothing animates a shadow radius.

/// The owner's one tuning place for the arc: speed, shape, glow, colours and the strip sizes.
enum AgentArcStyle {
    /// Seconds per turn while a task runs.
    static let period: Double = 1.4
    /// Seconds per turn while a task waits for a yes.
    static let waitPeriod: Double = 3.2
    /// Seconds per breath of the waiting track ring (its opacity goes 0.55 to 1.0 and back).
    static let breath: Double = 1.6
    static let breathLow: Double = 0.55
    /// The part of the circle the arc covers (0...1).
    static let arcLength: Double = 0.28
    /// The arc's line on the dock and on a strip circle.
    static let lineWidth: CGFloat = 2.5
    static let stripLineWidth: CGFloat = 2
    /// Room between the button and the arc: the arc's diameter is the button size + 2 * gap (the dock stays at size + 7).
    static let gap: CGFloat = 3.5
    /// The glow: a fixed shadow on the arc (never animated; keep the radius under 20 pt).
    static let glowRadius: CGFloat = 6
    static let stripGlowRadius: CGFloat = 4
    static let glowOpacity: Double = 0.55
    /// A queued task: a static dim ring (no clock).
    static let queuedOpacity: Double = 0.35
    /// Reduce Motion: a static ring at this opacity plus one dot at 12 o'clock.
    static let stillOpacity: Double = 0.35
    static let dotSize: CGFloat = 4
    /// The arc's resting place when it cannot move (the view is hidden or the pictures run): a share of a turn.
    static let restPhase: Double = 0.1
    /// Done: one settle ring (scale 1.0 -> settleScale, opacity 0.5 -> 0) over `settle` seconds, then off.
    static let settle: Double = 0.6
    static let settleScale: CGFloat = 1.35
    /// Failed: a short red ring, gone after `failFlash` seconds.
    static let failFlash: Double = 1.2
    /// The cog shows its check this long after a task ended done (as before).
    static let doneHold: Double = 10
    /// Frames per second at most while the arc turns.
    static let fps: Double = 30
    /// Colours: running = the palette's accent; waiting = amber; failed = failRed.
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.25)
    static let failRed = Color(red: 1.0, green: 0.36, blue: 0.33)
    /// Round 20 (A2): the done seal's fill, one calm green that reads on the dock in light and dark.
    static let doneGreen = Color(red: 0.19, green: 0.62, blue: 0.40)
    /// Round 20 (A2): the declined and stopped grey.
    static let endGrey = Color(white: 0.62)
    /// The top-right strip: circle size and the space between circles.
    static let stripCircle: CGFloat = 30
    static let stripSpacing: CGFloat = 8
}

/// What one arc shows.
enum AgentArcPhase: Equatable { case idle, queued, running, waiting, done, failed }

/// The arc's picture for one moment: pure, so the tests read it with no window.
struct AgentArcModel: Equatable {
    enum Tint: Equatable { case accent, amber, red }
    /// none: nothing; track: a static dim ring (queued); arc: the turning arc; staticRingWithDot: Reduce Motion;
    /// settlePulse: done's one-shot ring; flash: failed's short red ring.
    enum Ring: Equatable { case none, track, arc, staticRingWithDot, settlePulse, flash }

    var ring: Ring = .none
    /// A clock (TimelineView) runs. False: no clock exists.
    var animates = false
    /// Seconds per turn (nil: the arc does not turn).
    var period: Double? = nil
    var trim: Double = AgentArcStyle.arcLength
    var lineWidth: CGFloat = AgentArcStyle.lineWidth
    var tint: Tint = .accent
    var glow: CGFloat = AgentArcStyle.glowRadius
    /// The waiting track ring breathes.
    var breathes = false
    /// When a one-shot ring (settle or flash) is over.
    var expires: Date? = nil
    /// Reduce Motion: one-shot rings only cross-fade.
    var reduceMotion = false

    /// The model for a phase. `live`: the view shows and may move (the dock is revealed, the pictures are off).
    /// `small`: a strip circle (thinner line, smaller glow, the same speed).
    static func of(phase: AgentArcPhase, endedAt: Date? = nil, now: Date = Date(), live: Bool, reduceMotion: Bool,
                   small: Bool = false) -> AgentArcModel {
        var m = AgentArcModel()
        m.lineWidth = small ? AgentArcStyle.stripLineWidth : AgentArcStyle.lineWidth
        m.glow = small ? AgentArcStyle.stripGlowRadius : AgentArcStyle.glowRadius
        m.reduceMotion = reduceMotion
        switch phase {
        case .idle:
            break
        case .queued:
            m.ring = .track
        case .running, .waiting:
            let waiting = phase == .waiting
            m.tint = waiting ? .amber : .accent
            if reduceMotion {
                m.ring = .staticRingWithDot
            } else {
                m.ring = .arc
                m.period = waiting ? AgentArcStyle.waitPeriod : AgentArcStyle.period
                m.breathes = waiting
                m.animates = live
            }
        case .done, .failed:
            let failed = phase == .failed
            guard let endedAt else { break }
            let length = failed ? AgentArcStyle.failFlash : AgentArcStyle.settle
            guard now.timeIntervalSince(endedAt) < length else { break }
            m.ring = failed ? .flash : .settlePulse
            m.tint = failed ? .red : .accent
            m.expires = endedAt.addingTimeInterval(length)
        }
        return m
    }

    /// The dock cog's model from the hub. A hub that works with no running task (queued only) gets the static ring.
    static func of(hub: DockAgents.Hub, now: Date = Date(), live: Bool, reduceMotion: Bool) -> AgentArcModel {
        switch hub.state {
        case .idle: return of(phase: .idle, now: now, live: live, reduceMotion: reduceMotion)
        case .working: return of(phase: hub.running > 0 ? .running : .queued, now: now, live: live, reduceMotion: reduceMotion)
        case .waiting: return of(phase: .waiting, now: now, live: live, reduceMotion: reduceMotion)
        case .done:
            return of(phase: .done, endedAt: hub.flashUntil?.addingTimeInterval(-AgentArcStyle.doneHold), now: now,
                      live: live, reduceMotion: reduceMotion)
        case .failed:
            return of(phase: .failed, endedAt: hub.flashUntil?.addingTimeInterval(-AgentArcStyle.failFlash), now: now,
                      live: live, reduceMotion: reduceMotion)
        }
    }

    /// The share of a turn (0..<1) at a date: from the reference date, so every arc copy (dock, strip) is in step.
    static func phase(at date: Date, period: Double) -> Double {
        guard period > 0 else { return 0 }
        let p = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let q = p < 0 ? p + 1 : p
        return q < 1 ? q : 0
    }
}

extension AgentJobView {
    /// The arc for a task: queued = a static dim ring (no clock); working = the turning arc; waiting = the slow amber
    /// arc; done and failed = their one-shot ring; stopped = nothing.
    var arcPhase: AgentArcPhase {
        switch state {
        case .queued: return .queued
        case .working: return .running
        case .waiting: return .waiting
        case .done: return .done
        case .failed: return .failed
        case .stopped: return .idle
        }
    }
}

/// The arc round a button of `size`. It draws only what the model says; a TimelineView exists only while it animates.
struct AgentArcView: View {
    let model: AgentArcModel
    let palette: DockPalette
    let size: CGFloat

    var body: some View {
        let d = size + 2 * AgentArcStyle.gap
        content(d)
            .frame(width: d, height: d)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch model.tint {
        case .accent: return palette.accentColor
        case .amber: return AgentArcStyle.amber
        case .red: return AgentArcStyle.failRed
        }
    }

    @ViewBuilder private func content(_ d: CGFloat) -> some View {
        switch model.ring {
        case .none:
            EmptyView()
        case .track:
            Circle().stroke(color.opacity(AgentArcStyle.queuedOpacity), lineWidth: model.lineWidth)
        case .staticRingWithDot:
            ZStack {
                Circle().stroke(color.opacity(AgentArcStyle.stillOpacity), lineWidth: model.lineWidth)
                Circle().fill(color).frame(width: AgentArcStyle.dotSize, height: AgentArcStyle.dotSize).offset(y: -d / 2)
            }
        case .arc:
            if model.animates, let period = model.period {
                TimelineView(.animation(minimumInterval: 1.0 / AgentArcStyle.fps)) { ctx in
                    turning(turn: AgentArcModel.phase(at: ctx.date, period: period),
                            breath: AgentArcModel.phase(at: ctx.date, period: AgentArcStyle.breath))
                }
            } else {
                turning(turn: AgentArcStyle.restPhase, breath: 0.5)
            }
        case .settlePulse:
            AgentArcPulse(color: color, lineWidth: model.lineWidth, fadeOnly: model.reduceMotion)
        case .flash:
            AgentArcFlash(color: color, lineWidth: model.lineWidth)
        }
    }

    /// One frame: the (waiting) track ring, then the arc and its glow in one composited group under the rotation, so
    /// a frame turns the composited result and the glow is not drawn again.
    private func turning(turn: Double, breath: Double) -> some View {
        ZStack {
            if model.breathes {
                let b = (1 - cos(breath * 2 * .pi)) / 2
                Circle().stroke(color.opacity(AgentArcStyle.stillOpacity), lineWidth: model.lineWidth)
                    .opacity(AgentArcStyle.breathLow + (1 - AgentArcStyle.breathLow) * b)
            }
            Circle().trim(from: 0, to: model.trim)
                .stroke(AngularGradient(colors: [color.opacity(0.25), color], center: .center,
                                        startAngle: .degrees(0), endAngle: .degrees(360 * model.trim)),
                        style: StrokeStyle(lineWidth: model.lineWidth, lineCap: .round))
                .shadow(color: color.opacity(AgentArcStyle.glowOpacity), radius: model.glow)
                .compositingGroup()
                .rotationEffect(.degrees(turn * 360 - 90))
        }
    }
}

/// Done: one calm ring that grows from the arc's own size (never from 0) and fades out, once. It ends at opacity 0, so
/// it needs no redraw when it is over. Reduce Motion: a cross-fade only.
private struct AgentArcPulse: View {
    let color: Color
    let lineWidth: CGFloat
    let fadeOnly: Bool
    @State private var gone = false

    var body: some View {
        Circle().stroke(color, lineWidth: lineWidth)
            .scaleEffect(gone && !fadeOnly ? AgentArcStyle.settleScale : 1)
            .opacity(gone ? 0 : 0.5)
            .onAppear {
                guard !Motion.still else { gone = true; return }
                withAnimation(fadeOnly ? .easeOut(duration: 0.2) : .easeOut(duration: AgentArcStyle.settle)) { gone = true }
            }
    }
}

/// Failed: a red ring fades in (0.2 s), holds, and fades out (0.3 s) by `failFlash`. A fade only, so Reduce Motion
/// gets the same.
private struct AgentArcFlash: View {
    let color: Color
    let lineWidth: CGFloat
    @State private var on = false

    var body: some View {
        Circle().stroke(color, lineWidth: lineWidth)
            .opacity(on ? 1 : 0)
            .onAppear {
                guard !Motion.still else { on = true; return }
                withAnimation(.easeOut(duration: 0.2)) { on = true } completion: {
                    withAnimation(.easeOut(duration: 0.3).delay(max(0, AgentArcStyle.failFlash - 0.5))) { on = false }
                }
            }
    }
}
