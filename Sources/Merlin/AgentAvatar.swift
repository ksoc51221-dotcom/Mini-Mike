import AppKit
import SwiftUI

// Round 16, slice 1: each agent's picture. A simple shape with eyes and one small accessory, in one colour. Merlin
// picks it in the agent's sheet; until then a steady default comes from the agent's id. It is only a picture: no tool,
// suggestion, routine, group or prompt reads or changes it (only `AgentBots.setLook`, called by the sheet).

/// The four choices of an agent's picture. Saved as strings in agents.json (`AgentBot.look`); an unknown string loads as
/// that part of the default.
struct AgentAvatarLook: Codable, Equatable, Hashable {
    enum Shape: String, CaseIterable, Codable {
        // Order matters: `derived` picks by index, so a new case takes an old one's place, never a new place.
        case round, square, pill, peak, cat, bear, hex

        /// Earlier names of a shape, still read from older agents.json files (round 16, repair 1 renamed the 4th shape).
        static let oldNames: [String: Shape] = ["ghost": .peak]
        /// A saved string: today's name, or an earlier one.
        init?(saved: String) {
            guard let s = Shape(rawValue: saved) ?? Self.oldNames[saved] else { return nil }
            self = s
        }
    }
    enum Colour: String, CaseIterable, Codable { case lime, mint, teal, blue, violet, pink, coral, amber }
    enum Eyes: String, CaseIterable, Codable { case dots, bright, sleepy, happy, wide, wink }
    enum Accessory: String, CaseIterable, Codable { case none, sprout, antenna, crown, glasses, bow, headphones }

    var shape: Shape
    var colour: Colour
    var eyes: Eyes
    var accessory: Accessory

    enum CodingKeys: String, CodingKey { case shape, colour, eyes, accessory }

    init(shape: Shape, colour: Colour, eyes: Eyes, accessory: Accessory) {
        self.shape = shape; self.colour = colour; self.eyes = eyes; self.accessory = accessory
    }

    /// The saved strings, each read on its own (a bad one is nil).
    struct Raw: Decodable {
        var shape, colour, eyes, accessory: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func s(_ k: CodingKeys) -> String? { (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil }
            shape = s(.shape); colour = s(.colour); eyes = s(.eyes); accessory = s(.accessory)
        }
    }

    /// Each known string kept; each missing or unknown one taken from `fallback`.
    init(raw: Raw, fallback: AgentAvatarLook) {
        shape = raw.shape.flatMap(Shape.init(saved:)) ?? fallback.shape
        colour = raw.colour.flatMap(Colour.init(rawValue:)) ?? fallback.colour
        eyes = raw.eyes.flatMap(Eyes.init(rawValue:)) ?? fallback.eyes
        accessory = raw.accessory.flatMap(Accessory.init(rawValue:)) ?? fallback.accessory
    }

    init(from decoder: Decoder) throws {
        self.init(raw: try Raw(from: decoder), fallback: .plain)
    }

    static let plain = AgentAvatarLook(shape: .round, colour: .lime, eyes: .dots, accessory: .none)

    /// The default "Merlin" agent's fixed look (repair 1): round, in the accent family, bright eyes, a small sprout. So a
    /// fresh install never opens on a random colour. A look Merlin saves in the sheet still wins.
    static let merlin = AgentAvatarLook(shape: .round, colour: .lime, eyes: .bright, accessory: .sprout)

    /// The default of an agent with no saved look: the fixed one for the default agent, else the steady one from its id.
    static func standard(id: UUID, name: String) -> AgentAvatarLook {
        name == AgentBot.defaultName ? merlin : derived(from: id)
    }

    /// The steady default of an agent: from the 16 bytes of its id (FNV-1a, then mixed), never `hashValue` (which
    /// changes each launch). Each part reads its own bits.
    static func derived(from id: UUID) -> AgentAvatarLook {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        withUnsafeBytes(of: id.uuid) { for b in $0 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01B3 } }
        h ^= h >> 30; h = h &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 27; h = h &* 0x94D0_49BB_1331_11EB
        h ^= h >> 31
        func pick<T: CaseIterable>(_ shift: UInt64, _: T.Type) -> T {
            let all = Array(T.allCases)
            return all[Int((h >> shift) % UInt64(all.count))]
        }
        return AgentAvatarLook(shape: pick(0, Shape.self), colour: pick(13, Colour.self), eyes: pick(26, Eyes.self),
                               accessory: pick(39, Accessory.self))
    }

    /// A new random look (never the same as this one).
    func randomized<G: RandomNumberGenerator>(using g: inout G) -> AgentAvatarLook {
        var next = self
        while next == self {
            next = AgentAvatarLook(shape: Shape.allCases.randomElement(using: &g)!, colour: Colour.allCases.randomElement(using: &g)!,
                                   eyes: Eyes.allCases.randomElement(using: &g)!, accessory: Accessory.allCases.randomElement(using: &g)!)
        }
        return next
    }
    /// This look with one part changed.
    func with<T>(_ part: WritableKeyPath<AgentAvatarLook, T>, _ value: T) -> AgentAvatarLook { var l = self; l[keyPath: part] = value; return l }
    func randomized() -> AgentAvatarLook { var g = SystemRandomNumberGenerator(); return randomized(using: &g) }
}

extension AgentAvatarLook.Shape { var title: String { rawValue.capitalized } }
extension AgentAvatarLook.Eyes { var title: String { rawValue.capitalized } }
extension AgentAvatarLook.Accessory { var title: String { rawValue.capitalized } }

/// The colours: hues of the accent family (Settings → Appearance), so they sit with Merlin's own accent.
extension AgentAvatarLook.Colour {
    var title: String { rawValue.capitalized }

    var hue: Double {
        switch self {
        case .lime: return AccentTheme.limeHue
        case .mint: return 0.40
        case .teal: return 0.50
        case .blue: return 0.62
        case .violet: return 0.75
        case .pink: return 0.90
        case .coral: return 0.015
        case .amber: return 0.11
        }
    }

    private func hsb(_ s: Double, _ b: Double) -> NSColor {
        NSColor(colorSpace: .sRGB, hue: CGFloat(hue), saturation: CGFloat(s), brightness: CGFloat(b), alpha: 1)
    }
    /// The body: bright on dark; a touch deeper on light (the deep rim gives the edge there).
    func fill(dark: Bool) -> NSColor { dark ? hsb(0.58, 0.96) : hsb(0.70, 0.96) }
    /// Accessory fills: the body colour mixed with white, so an accessory reads on the body and on the window.
    func tint(dark: Bool) -> NSColor {
        let f = fill(dark: dark)
        return f.blended(withFraction: dark ? 0.50 : 0.55, of: .white) ?? f
    }
    /// The rim, the eyes and the small solid parts: a near-black of the same hue (both themes).
    var deep: NSColor { hsb(0.80, 0.24) }
    /// Text and marks in this colour (a name, a step line, a chip): 4.5:1 on the window in both themes.
    /// Made once for each colour, so the same agent always gives the same colour value.
    var text: NSColor { Self.texts[self] ?? .labelColor }
    private static let texts: [Self: NSColor] = Dictionary(uniqueKeysWithValues: allCases.map { c in
        (c, NSColor(name: nil) { a in AccentTheme(hue: c.hue).text(dark: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua) })
    })
}

extension AgentBot {
    /// The picture this agent shows: the one Merlin saved in its sheet, else its default (`standard`).
    var avatar: AgentAvatarLook { look ?? .standard(id: id, name: name) }
}

// MARK: Drawing

/// An agent's picture at any size: the drawn character (vector, drawn each time), or the user's own picture in a
/// circle (slice 3). A still picture (`Motion.still`) always draws the character.
struct AgentAvatar: View {
    let look: AgentAvatarLook
    var size: CGFloat = 30
    /// Where the eyes look, a blink, the done face (slice 2); `.rest` is the plain picture.
    var pose: AgentAvatarPose = .rest
    /// The user's own picture for this agent (slice 3), nil: the drawn character.
    var photo: NSImage? = nil
    @Environment(\.colorScheme) private var scheme

    /// The one rule for drawing the user's picture: there is one, and this is not a still picture.
    static func showsPhoto(_ photo: NSImage?, still: Bool = Motion.still) -> Bool { photo != nil && !still }
    /// The picture's circle: centred, a little inside the frame (the waiting ring fits round it).
    static func photoCircle(side S: CGFloat) -> CGRect {
        let d = S * 0.9
        return CGRect(x: (S - d) / 2, y: (S - d) / 2, width: d, height: d)
    }

    var body: some View {
        let dark = scheme == .dark
        Group {
            if let photo, Self.showsPhoto(photo) {
                let d = Self.photoCircle(side: size).width
                Image(nsImage: photo).resizable().interpolation(.high).scaledToFill()
                    .frame(width: d, height: d)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Ink.outline.opacity(dark ? 0.45 : 0.3), lineWidth: max(0.5, size * 0.015)))
            } else {
                Canvas { ctx, sz in
                    if AgentLiveAvatar.counting { AgentLiveAvatar.draws += 1 }
                    AgentAvatarDrawing.draw(look, in: &ctx, side: min(sz.width, sz.height), dark: dark, pose: pose)
                }
            }
        }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

enum AgentAvatarDrawing {
    /// Where the face sits in the body's box (fractions of its side), the half gap between the eyes, the top of the head
    /// at its middle (for the accessories), and the half width of the head at eye height (for the headphones).
    struct Face { let x, y, gap, crown, half: CGFloat; var eye: CGFloat = 0.085 }

    static func face(_ shape: AgentAvatarLook.Shape) -> Face {
        switch shape {
        case .round: return Face(x: 0.5, y: 0.52, gap: 0.19, crown: 0.01, half: 0.49)
        case .square: return Face(x: 0.5, y: 0.50, gap: 0.20, crown: 0.03, half: 0.47)
        case .pill: return Face(x: 0.5, y: 0.40, gap: 0.15, crown: 0.0, half: 0.37, eye: 0.078)
        case .peak: return Face(x: 0.5, y: 0.62, gap: 0.17, crown: 0.06, half: 0.45)
        case .cat: return Face(x: 0.5, y: 0.62, gap: 0.18, crown: 0.24, half: 0.46)
        case .bear: return Face(x: 0.5, y: 0.62, gap: 0.17, crown: 0.17, half: 0.42)
        case .hex: return Face(x: 0.5, y: 0.52, gap: 0.19, crown: 0.06, half: 0.49)
        }
    }

    /// Where the bow tie sits: low on the body, inside its outline (fraction of the box).
    static func bottomOf(_ shape: AgentAvatarLook.Shape) -> CGFloat {
        switch shape {
        case .peak: return 0.84
        case .pill: return 0.78
        case .round, .bear: return 0.84
        default: return 0.83
        }
    }

    /// The waiting ring: a circle round the body's box with a small gap (its centre follows the body, which sits lower
    /// under an accessory on top). It may pass the picture's frame by a few hundredths at the bottom (nothing clips it).
    static func ring(_ look: AgentAvatarLook, side S: CGFloat) -> CGRect {
        let b = box(look, side: S), d = b.width * 1.2
        return CGRect(x: b.midX - d / 2, y: b.midY - d / 2, width: d, height: d)
    }
    static func ringLine(side S: CGFloat) -> CGFloat { max(1.2, S * 0.04) }

    /// An accessory that sits above the head (the body moves down to make room).
    static func onTop(_ a: AgentAvatarLook.Accessory) -> Bool { [.sprout, .antenna, .crown, .headphones].contains(a) }

    /// The body's box inside a square of side `S`.
    static func box(_ look: AgentAvatarLook, side S: CGFloat) -> CGRect {
        let s = S * 0.74
        let y = onTop(look.accessory) ? S - s - S * 0.03 : (S - s) / 2 + S * 0.02
        return CGRect(x: (S - s) / 2, y: y, width: s, height: s)
    }

    static func body(_ shape: AgentAvatarLook.Shape, in b: CGRect) -> Path {
        let s = b.width, cx = b.midX
        switch shape {
        case .round:
            return Path(ellipseIn: b.insetBy(dx: s * 0.01, dy: s * 0.01))
        case .square:
            return Path(roundedRect: b.insetBy(dx: s * 0.03, dy: s * 0.03), cornerRadius: s * 0.30, style: .continuous)
        case .pill:
            return Path(roundedRect: CGRect(x: cx - s * 0.37, y: b.minY, width: s * 0.74, height: s), cornerRadius: s * 0.37, style: .circular)
        case .peak:
            // A soft triangle on a flat base (a rice-ball outline): wide, steady, unlike every other shape in the set.
            // The corner points sit outside the box; the large round corners bring the outline back inside it (top
            // about 0.05, sides about 0.04), so the shape fills its box as the others do.
            let pts = [CGPoint(x: cx, y: b.minY - s * 0.28), CGPoint(x: b.maxX + s * 0.14, y: b.maxY - s * 0.03),
                       CGPoint(x: b.minX - s * 0.14, y: b.maxY - s * 0.03)]
            return rounded(pts, radius: s * 0.28)
        case .cat:
            let head = Path(roundedRect: CGRect(x: b.minX + s * 0.04, y: b.minY + s * 0.22, width: s * 0.92, height: s * 0.78),
                            cornerRadius: s * 0.36, style: .continuous)
            func ear(_ m: CGFloat) -> Path {
                let pts = [CGPoint(x: cx - m * s * 0.42, y: b.minY + s * 0.50), CGPoint(x: cx - m * s * 0.36, y: b.minY + s * 0.01),
                           CGPoint(x: cx - m * s * 0.04, y: b.minY + s * 0.30)]
                return rounded(pts, radius: s * 0.06)
            }
            return head.union(ear(1)).union(ear(-1))
        case .bear:
            let head = Path(ellipseIn: CGRect(x: cx - s * 0.42, y: b.minY + s * 0.16, width: s * 0.84, height: s * 0.84))
            let r = s * 0.15
            var ears = Path()
            ears.addEllipse(in: CGRect(x: cx - s * 0.33 - r, y: b.minY + s * 0.21 - r, width: 2 * r, height: 2 * r))
            ears.addEllipse(in: CGRect(x: cx + s * 0.33 - r, y: b.minY + s * 0.21 - r, width: 2 * r, height: 2 * r))
            return head.union(ears)
        case .hex:
            // Flat top and bottom, points left and right; corners rounded.
            let h = s * 0.90, top = b.midY - h / 2, bottom = b.midY + h / 2
            let pts = [CGPoint(x: b.minX + s * 0.25, y: top), CGPoint(x: b.maxX - s * 0.25, y: top), CGPoint(x: b.maxX, y: b.midY),
                       CGPoint(x: b.maxX - s * 0.25, y: bottom), CGPoint(x: b.minX + s * 0.25, y: bottom), CGPoint(x: b.minX, y: b.midY)]
            return rounded(pts, radius: s * 0.13)
        }
    }

    /// A closed polygon with round corners.
    static func rounded(_ pts: [CGPoint], radius: CGFloat) -> Path {
        var p = Path()
        let n = pts.count
        let start = CGPoint(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2)
        p.move(to: start)
        for i in 0..<n { p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: radius) }
        p.closeSubpath()
        return p
    }

    static func draw(_ look: AgentAvatarLook, in ctx: inout GraphicsContext, side S: CGFloat, dark: Bool, pose: AgentAvatarPose = .rest) {
        let fill = Color(nsColor: look.colour.fill(dark: dark))
        let tint = Color(nsColor: look.colour.tint(dark: dark))
        let deep = Color(nsColor: look.colour.deep)
        let lw = max(1, S * 0.036 + 0.2)
        let b = box(look, side: S)
        let s = b.width
        let f = face(look.shape)
        let shape = body(look.shape, in: b)
        let line = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        ctx.fill(shape, with: .color(fill))
        ctx.stroke(shape, with: .color(deep), style: line)
        let c = CGPoint(x: b.minX + f.x * s, y: b.minY + f.y * s)
        let r = f.eye * s
        let wideR = r * 1.55
        if pose.cheeks {
            // The done face: two soft cheeks under the eyes (a second cue, for agents whose own eyes are already happy).
            // Rose on most bodies; on the warm pink and coral bodies (where rose vanishes) a soft shade of the body's own deep colour.
            let warm = look.colour == .pink || look.colour == .coral
            let cheek = warm ? deep.opacity(0.3) : Color(red: 1, green: 0.42, blue: 0.48).opacity(dark ? 0.55 : 0.5)
            let w = r * 2.0, h = r * 1.15, y = c.y + r * 1.75
            for m in [-1.0, 1.0] as [CGFloat] {
                let x = c.x + m * (f.gap * s + r * 0.55)
                ctx.fill(Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)), with: .color(cheek))
            }
        }
        eyes(pose.happy ? .happy : look.eyes, in: &ctx, left: CGPoint(x: c.x - f.gap * s, y: c.y), right: CGPoint(x: c.x + f.gap * s, y: c.y),
             r: r, wideR: wideR, line: lw, deep: deep, shift: CGSize(width: pose.dx * s, height: pose.dy * s), lid: pose.lid)
        // Lines that stand out of the body (a stem, the band) are light on dark, where the deep colour would vanish.
        accessory(look, in: &ctx, box: b, face: f, eyeY: c.y, eyeGap: f.gap * s, r: r, wideR: wideR, line: line,
                  tint: tint, deep: deep, outside: dark ? tint : deep)
    }

    /// The two eyes (also drawn alone, larger, on the sheet's Eyes chips).
    /// `shift` moves the eyes (wide eyes: only the pupils, so they stay inside their whites); `lid` 1 shuts them (a blink).
    static func eyes(_ style: AgentAvatarLook.Eyes, in ctx: inout GraphicsContext, left: CGPoint, right: CGPoint, r: CGFloat,
                     wideR: CGFloat, line: CGFloat, deep: Color, shift: CGSize = .zero, lid: CGFloat = 0) {
        for (i, base) in [left, right].enumerated() {
            let p = style == .wide ? base : CGPoint(x: base.x + shift.width, y: base.y + shift.height)
            var g = ctx
            if lid > 0 {
                g.translateBy(x: p.x, y: p.y)
                g.scaleBy(x: 1, y: max(0.12, 1 - lid))
                g.translateBy(x: -p.x, y: -p.y)
            }
            let ctx = g
            func dot(_ p: CGPoint) { ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(deep)) }
            func arc(_ p: CGPoint) {
                let R = r * 1.25
                var a = Path()
                a.move(to: CGPoint(x: p.x - R, y: p.y + R * 0.45))
                a.addCurve(to: CGPoint(x: p.x + R, y: p.y + R * 0.45), control1: CGPoint(x: p.x - R, y: p.y - R * 0.95),
                           control2: CGPoint(x: p.x + R, y: p.y - R * 0.95))
                ctx.stroke(a, with: .color(deep), style: StrokeStyle(lineWidth: max(1, r * 0.95), lineCap: .round))
            }
            switch style {
            case .dots: dot(p)
            case .bright:
                let w = r * 1.7, h = r * 2.5
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)), with: .color(deep))
                let g = r * 0.5
                ctx.fill(Path(ellipseIn: CGRect(x: p.x + r * 0.05, y: p.y - h / 2 + r * 0.35, width: g, height: g)), with: .color(.white))
            case .sleepy:
                // The lower half of a disc under a flat lid.
                let R = r * 1.25, y = p.y - r * 0.15
                var half = Path()
                half.move(to: CGPoint(x: p.x - R, y: y))
                half.addCurve(to: CGPoint(x: p.x + R, y: y), control1: CGPoint(x: p.x - R, y: y + R * 1.33),
                              control2: CGPoint(x: p.x + R, y: y + R * 1.33))
                half.closeSubpath()
                ctx.fill(half, with: .color(deep))
                var lid = Path()
                lid.move(to: CGPoint(x: p.x - R * 1.12, y: y)); lid.addLine(to: CGPoint(x: p.x + R * 1.12, y: y))
                ctx.stroke(lid, with: .color(deep), style: StrokeStyle(lineWidth: max(1, r * 0.6), lineCap: .round))
            case .happy: arc(p)
            case .wide:
                let white = Path(ellipseIn: CGRect(x: p.x - wideR, y: p.y - wideR, width: 2 * wideR, height: 2 * wideR))
                ctx.fill(white, with: .color(.white))
                ctx.stroke(white, with: .color(deep), lineWidth: max(0.9, line * 0.85))
                let pr = r * 0.82, q = CGPoint(x: p.x + shift.width * 0.8, y: p.y + shift.height * 0.8)
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - pr, y: q.y - pr + r * 0.18, width: 2 * pr, height: 2 * pr)), with: .color(deep))
            case .wink: i == 0 ? dot(p) : arc(p)
            }
        }
    }

    static func accessory(_ look: AgentAvatarLook, in ctx: inout GraphicsContext, box b: CGRect, face f: Face, eyeY: CGFloat,
                          eyeGap: CGFloat, r: CGFloat, wideR: CGFloat, line: StrokeStyle, tint: Color, deep: Color, outside: Color) {
        let s = b.width, cx = b.minX + f.x * s
        let top = b.minY + f.crown * s
        let lw = line.lineWidth
        func filled(_ p: Path) { ctx.fill(p, with: .color(tint)); ctx.stroke(p, with: .color(deep), style: line) }
        switch look.accessory {
        case .none:
            break
        case .sprout:
            var stem = Path()
            stem.move(to: CGPoint(x: cx, y: top + s * 0.03)); stem.addLine(to: CGPoint(x: cx, y: top - s * 0.13))
            ctx.stroke(stem, with: .color(outside), style: line)
            for m in [-1.0, 1.0] as [CGFloat] {
                var leaf = ctx
                leaf.translateBy(x: cx + m * s * 0.115, y: top - s * 0.15)
                leaf.rotate(by: .degrees(Double(m) * 24))
                let p = Path(ellipseIn: CGRect(x: -s * 0.115, y: -s * 0.06, width: s * 0.23, height: s * 0.12))
                leaf.fill(p, with: .color(tint)); leaf.stroke(p, with: .color(deep), style: line)
            }
        case .antenna:
            var stem = Path()
            stem.move(to: CGPoint(x: cx, y: top + s * 0.02)); stem.addLine(to: CGPoint(x: cx, y: top - s * 0.14))
            ctx.stroke(stem, with: .color(outside), style: line)
            let br = s * 0.07
            filled(Path(ellipseIn: CGRect(x: cx - br, y: top - s * 0.17 - br, width: 2 * br, height: 2 * br)))
        case .crown:
            let base = top + s * 0.05, peak = top - s * 0.17, valley = top - s * 0.06, half = s * 0.18
            var p = Path()
            p.move(to: CGPoint(x: cx - half, y: base))
            p.addLine(to: CGPoint(x: cx - half - s * 0.01, y: peak + s * 0.02))
            p.addLine(to: CGPoint(x: cx - half * 0.5, y: valley))
            p.addLine(to: CGPoint(x: cx, y: peak - s * 0.01))
            p.addLine(to: CGPoint(x: cx + half * 0.5, y: valley))
            p.addLine(to: CGPoint(x: cx + half + s * 0.01, y: peak + s * 0.02))
            p.addLine(to: CGPoint(x: cx + half, y: base))
            p.closeSubpath()
            filled(p)
        case .glasses:
            let lr = max(r * 2.05, (look.eyes == .wide ? wideR : r * 1.3) + r * 0.65)
            let w = max(1, lw * 0.95)
            for x in [cx - eyeGap, cx + eyeGap] {
                ctx.stroke(Path(ellipseIn: CGRect(x: x - lr, y: eyeY - lr, width: 2 * lr, height: 2 * lr)), with: .color(deep), lineWidth: w)
            }
            var bridge = Path()
            bridge.move(to: CGPoint(x: cx - eyeGap + lr, y: eyeY - lr * 0.15))
            bridge.addLine(to: CGPoint(x: cx + eyeGap - lr, y: eyeY - lr * 0.15))
            ctx.stroke(bridge, with: .color(deep), style: StrokeStyle(lineWidth: w, lineCap: .round))
        case .bow:
            // A bow tie at the bottom of the body (clear of ears and of anything on the head).
            // Solid, so at list size it reads as a tie (an outlined one read as a grin).
            let y = b.minY + bottomOf(look.shape) * s, wx = s * 0.19, wy = s * 0.10
            for m in [-1.0, 1.0] as [CGFloat] {
                let wing = rounded([CGPoint(x: cx, y: y), CGPoint(x: cx + m * wx, y: y - wy), CGPoint(x: cx + m * wx, y: y + wy)], radius: s * 0.03)
                ctx.fill(wing, with: .color(deep)); ctx.stroke(wing, with: .color(deep), style: line)
            }
            let k = s * 0.045
            let knot = Path(roundedRect: CGRect(x: cx - k, y: y - k, width: 2 * k, height: 2 * k), cornerRadius: k * 0.6, style: .continuous)
            ctx.fill(knot, with: .color(tint)); ctx.stroke(knot, with: .color(deep), lineWidth: max(0.8, lw * 0.7))
        case .headphones:
            let half = f.half * s
            var band = Path()
            band.move(to: CGPoint(x: cx - half, y: eyeY - s * 0.02))
            band.addCurve(to: CGPoint(x: cx + half, y: eyeY - s * 0.02),
                          control1: CGPoint(x: cx - half, y: top - s * 0.24), control2: CGPoint(x: cx + half, y: top - s * 0.24))
            ctx.stroke(band, with: .color(outside), style: StrokeStyle(lineWidth: lw * 1.5, lineCap: .round))
            let w = s * 0.15, h = s * 0.28
            for x in [cx - half, cx + half] {
                filled(Path(roundedRect: CGRect(x: x - w / 2, y: eyeY - h * 0.35, width: w, height: h), cornerRadius: w * 0.45, style: .continuous))
            }
        }
    }
}

// MARK: State motion (round 16, slice 2)

/// What an agent's picture shows. Only the roster row, the chat header and the group header animate it
/// (`AgentMark(live: true)`); the chat bubbles keep the still picture.
enum AgentAvatarState: String, CaseIterable, Equatable {
    /// No job, or a job that stopped or failed: still, with a rare blink.
    case idle
    /// The job runs, or is queued (waiting for a free place, so it never looks idle): the eyes glance around, the body breathes.
    case working
    /// A yes/no dialog of the job is open: the eyes look up at Merlin, a soft orange ring pulses; the body is still.
    case waiting
    /// The job just ended well: one small hop, happy eyes and cheeks, then rest.
    case done

    /// The state of one job (the pool's state; a queued job shows as working; stopped and failed show no motion).
    static func of(_ job: AgentJobView?) -> AgentAvatarState {
        switch job?.state {
        case .working?, .queued?: return .working
        case .waiting?: return .waiting
        case .done?: return .done
        case nil, .stopped?, .failed?: return .idle
        }
    }

    /// How long after a job ended well the picture still counts as done (the hop plays once in this time).
    static let settleWindow: TimeInterval = 1.5

    /// The running job wins; else the agent's last ended job (`pool.history`) is done for `settleWindow` after it ended.
    /// (The pool drops a job from `jobs` when it ends, so a running job is never done.)
    static func current(running: AgentJobView?, ended: AgentJobView?, now: Date = Date()) -> AgentAvatarState {
        if let running { return of(running) }
        if let e = ended, e.state == .done, let t = e.ended {
            let age = now.timeIntervalSince(t)
            if age >= 0 && age < settleWindow { return .done }
        }
        return .idle
    }

    /// The chat header's one tooltip (its Edit button): "Edit Physics tutor", and with a job its step
    /// ("Edit Physics tutor · Reading: example.com"). The picture inside the button has no tooltip of its own.
    static func editHelp(name: String, job: AgentJobView?) -> String {
        let edit = "Edit \(name)"
        guard let job else { return edit }
        let step = job.state == .waiting ? "Waiting for your yes" : job.step
        return step.isEmpty ? edit : "\(edit) · \(step)"
    }

    /// The hover text of the picture: the job's current step, or the agent's role line when it has no job.
    static func hoverText(job: AgentJobView?, role: String) -> String {
        if let job {
            if job.state == .waiting { return "Waiting for your yes" }
            if !job.step.isEmpty { return job.step }
        }
        return role.isEmpty ? "Your agent" : role
    }
}

/// The parts of the face that move: drawn by `AgentAvatarDrawing.draw`.
struct AgentAvatarPose: Equatable {
    /// Where the eyes look, in fractions of the body's side (negative dy: up).
    var dx: CGFloat = 0, dy: CGFloat = 0
    /// 0 open, 1 shut (a blink).
    var lid: CGFloat = 0
    /// Closed happy eyes and soft cheeks: the done face.
    var happy = false, cheeks = false
    static let rest = AgentAvatarPose()
}

/// One frame of the picture: the face, plus the breath of the body and the waiting ring (around the picture).
struct AgentAvatarFrame: Equatable {
    var pose = AgentAvatarPose.rest
    /// The body's breath: 0 at rest; it grows up from its base by this fraction (and a half of it narrower).
    var breathe: CGFloat = 0
    /// The waiting ring's opacity (0: no ring) and size (at most 1: its full size round the body).
    var ring: Double = 0
    var ringScale: CGFloat = 1
}

enum AgentAvatarMotion {
    static let glancePeriod = 4.0
    static let breathPeriod = 2.4

    /// The frame of a state at time `t` (seconds). `still`: the frame for Reduce Motion and pictures, one per state,
    /// each different (working looks aside, waiting looks up with the ring, done shows the happy face).
    static func frame(_ s: AgentAvatarState, t: Double, still: Bool) -> AgentAvatarFrame {
        switch s {
        case .idle:
            return AgentAvatarFrame()
        case .done:
            return AgentAvatarFrame(pose: AgentAvatarPose(happy: true, cheeks: true))
        case .working:
            if still { return AgentAvatarFrame(pose: AgentAvatarPose(dx: 0.07, dy: -0.025)) }
            let (dx, dy) = glance(t)
            return AgentAvatarFrame(pose: AgentAvatarPose(dx: dx, dy: dy, lid: blink(t, period: glancePeriod, at: 3.05)),
                                    breathe: 0.03 * wave(t, period: breathPeriod))
        case .waiting:
            if still { return AgentAvatarFrame(pose: AgentAvatarPose(dy: -0.07), ring: 0.75, ringScale: 1) }
            let w = wave(t, period: breathPeriod)
            return AgentAvatarFrame(pose: AgentAvatarPose(dy: -0.07, lid: blink(t, period: 4.8, at: 4.2)),
                                    ring: 0.3 + 0.45 * Double(w), ringScale: 0.95 + 0.05 * w)
        }
    }

    /// 0 → 1 → 0 once per period (a soft sine).
    static func wave(_ t: Double, period: Double) -> CGFloat { CGFloat(0.5 - 0.5 * cos(2 * .pi * t / period)) }

    /// A 0.14 s blink at `at` seconds into each period.
    static func blink(_ t: Double, period: Double, at: Double) -> CGFloat {
        let u = t.truncatingRemainder(dividingBy: period) - at
        guard u >= 0, u < 0.14 else { return 0 }
        return CGFloat(1 - abs(u / 0.07 - 1))
    }

    /// The working glance: hold, a quick eased move (0.18 s), hold. Right, left, up-right (thinking), back to the middle.
    static func glance(_ t: Double) -> (CGFloat, CGFloat) {
        let keys: [(at: Double, x: CGFloat, y: CGFloat)] = [(0, 0, 0), (0.7, 0.07, 0), (1.7, -0.07, 0), (2.6, 0.05, -0.05), (3.4, 0, 0)]
        let u = t.truncatingRemainder(dividingBy: glancePeriod)
        var i = 0
        for k in keys.indices where keys[k].at <= u { i = k }
        let to = keys[i], from = keys[(i + keys.count - 1) % keys.count]
        let a = min(1, max(0, (u - to.at) / 0.18))
        let k = CGFloat(a * a * (3 - 2 * a))
        return (from.x + (to.x - from.x) * k, from.y + (to.y - from.y) * k)
    }
}

/// A picture that shows its agent's state. Working and waiting draw from one clock (a `TimelineView` at 30 frames a
/// second at most) that exists only in those states and pauses while the window is hidden (`AgentShownProbe`). Idle has
/// no clock: one sleeping task blinks every 6 to 12 s (the gaps come from the agent's id). Done is one hop (a keyframe
/// run on a trigger). Reduce Motion (read live from the environment, so a change stops or restarts the motion at once)
/// and pictures (`Motion.still`) draw one still frame per state.
struct AgentLiveAvatar: View {
    let look: AgentAvatarLook
    let state: AgentAvatarState
    var size: CGFloat = 28
    /// From the agent's id: the clock's phase and the blink gaps, so two agents never move in step.
    var seed: UInt64 = 0
    /// The user's own picture (slice 3): no eyes, so no blink, no glance and no breath; the waiting ring and the done
    /// hop stay.
    var photo: NSImage? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotionSetting

    /// Tests: treat the picture as on screen (an off-screen test window never counts as shown).
    nonisolated(unsafe) static var assumeShown = false
    /// Tests: count body evaluations and canvas draws (the idle cost check).
    nonisolated(unsafe) static var counting = false
    nonisolated(unsafe) static var bodies = 0
    nonisolated(unsafe) static var draws = 0

    @State private var shown = false
    @State private var settling = false
    @State private var hops = 0
    @State private var lid: CGFloat = 0

    /// A steady number from an id's bytes (FNV-1a), never `hashValue`.
    static func seed(_ id: UUID) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        withUnsafeBytes(of: id.uuid) { for b in $0 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01B3 } }
        return h
    }

    /// The gaps between idle blinks: 6 to 12 s, from the seed (SplitMix64).
    static func blinkGaps(seed: UInt64, count: Int) -> [Double] {
        var x = seed
        return (0..<count).map { _ in nextGap(&x) }
    }

    /// One blink gap (6 to 12 s); steps the generator.
    static func nextGap(_ x: inout UInt64) -> Double {
        x &+= 0x9E37_79B9_7F4A_7C15
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return 6 + Double(z % 6001) / 1000
    }

    /// The one "draw still" rule: Reduce Motion (live) or a picture (`Motion.still`).
    static func isStill(reduceMotion: Bool, picture: Bool = Motion.still) -> Bool { reduceMotion || picture }

    /// The blink task's id: any change (state, shown, Reduce Motion, picture) restarts or stops the task.
    struct BlinkKey: Hashable {
        var idle: Bool, on: Bool, still: Bool
        var blinks: Bool { idle && on && !still }
    }
    /// `photo`: the user's own picture shows (it has no eyes to blink).
    static func blinkKey(_ s: AgentAvatarState, on: Bool, reduceMotion: Bool, picture: Bool = Motion.still, photo: Bool = false) -> BlinkKey {
        BlinkKey(idle: s == .idle, on: on, still: isStill(reduceMotion: reduceMotion, picture: picture) || photo)
    }
    /// Working and waiting run the clock unless the picture is still. With the user's own picture only waiting does
    /// (its ring); working has nothing to move.
    static func animates(_ s: AgentAvatarState, reduceMotion: Bool, picture: Bool = Motion.still, photo: Bool = false) -> Bool {
        !isStill(reduceMotion: reduceMotion, picture: picture) && (photo ? s == .waiting : (s == .working || s == .waiting))
    }

    /// The idle blink loop: blinks until the task is cancelled (no fixed count). `sleep` and `blink` are given so the
    /// loop can be tested without waiting.
    static func runBlinks(seed: UInt64, sleep: (Double) async -> Void, blink: () async -> Void) async {
        var x = seed
        while !Task.isCancelled {
            await sleep(nextGap(&x))
            if Task.isCancelled { return }
            await blink()
        }
    }

    private static func count() { if counting { bodies += 1 } }

    var body: some View {
        let _ = Self.count()
        let reduce = reduceMotionSetting
        let picture = Motion.still
        let still = Self.isStill(reduceMotion: reduce, picture: picture)
        let on = shown || Self.assumeShown
        // Done shows only while it settles (a picture shows it at once); afterwards the picture rests.
        let shownState: AgentAvatarState = state == .done && !(settling || picture) ? .idle : state
        let phase = Double(seed % 997) / 997 * AgentAvatarMotion.glancePeriod
        let hasPhoto = AgentAvatar.showsPhoto(photo, still: picture)
        let blinkKey = Self.blinkKey(shownState, on: on, reduceMotion: reduce, picture: picture, photo: hasPhoto)
        ZStack {
            if Self.animates(shownState, reduceMotion: reduce, picture: picture, photo: hasPhoto) {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !on)) { ctx in
                    face(AgentAvatarMotion.frame(shownState, t: ctx.date.timeIntervalSinceReferenceDate + phase, still: false))
                }
            } else {
                face(stillFrame(shownState))
            }
        }
        .keyframeAnimator(initialValue: CGFloat(0), trigger: hops) { content, lift in
            content.offset(y: lift * size)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-0.07, duration: 0.14)
                SpringKeyframe(0, duration: 0.45, spring: Spring(duration: 0.45, bounce: 0.35))
            }
        }
        .frame(width: size, height: size)
        .background {
            // Only where motion can play: a picture (ImageRenderer) can't draw an AppKit view.
            if !still { AgentShownProbe { shown = $0 } }
        }
        .onChange(of: state, initial: true) { _, new in
            guard new == .done else { return }
            settling = true
            if !Self.isStill(reduceMotion: reduceMotionSetting) { hops += 1 }
        }
        .task(id: state == .done && settling) {
            guard state == .done, settling else { return }
            try? await Task.sleep(for: .seconds(1.1))
            if !Task.isCancelled { settling = false }
        }
        .task(id: blinkKey) {
            defer { lid = 0 }
            guard blinkKey.blinks else { return }
            await Self.runBlinks(seed: seed &+ UInt64(Date().timeIntervalSince1970)) { gap in
                try? await Task.sleep(for: .seconds(gap))
            } blink: {
                lid = 1
                try? await Task.sleep(for: .milliseconds(120))
                lid = 0
            }
        }
    }

    /// The waiting ring round the user's picture: its circle with a small gap.
    static func photoRing(side S: CGFloat) -> CGRect {
        let c = AgentAvatar.photoCircle(side: S), d = c.width * 1.18
        return CGRect(x: c.midX - d / 2, y: c.midY - d / 2, width: d, height: d)
    }

    /// The still frame, with the idle blink.
    private func stillFrame(_ s: AgentAvatarState) -> AgentAvatarFrame {
        var f = AgentAvatarMotion.frame(s, t: 0, still: true)
        if s == .idle { f.pose.lid = lid }
        return f
    }

    private func face(_ f: AgentAvatarFrame) -> some View {
        let hasPhoto = AgentAvatar.showsPhoto(photo)
        return AgentAvatar(look: look, size: size, pose: f.pose, photo: photo)
            .scaleEffect(x: 1 - (hasPhoto ? 0 : f.breathe) * 0.5, y: 1 + (hasPhoto ? 0 : f.breathe), anchor: .bottom)
            .background(alignment: .topLeading) {
                if f.ring > 0 {
                    let r = hasPhoto ? Self.photoRing(side: size) : AgentAvatarDrawing.ring(look, side: size)
                    Circle().strokeBorder(Color.orange.opacity(f.ring), lineWidth: AgentAvatarDrawing.ringLine(side: size))
                        .frame(width: r.width, height: r.height)
                        .scaleEffect(f.ringScale)
                        .offset(x: r.minX, y: r.minY)
                }
            }
    }
}

// MARK: The sheet's picker

/// The top of the agent's sheet: the picture large, Randomize under it, and one row each for Shape, Colour, Eyes and
/// Accessory (each choice a small drawn button). The only place that changes a look.
struct AgentLookEditor: View {
    @Binding var look: AgentAvatarLook
    /// Slice 3: the user's own picture shown large (nil: the drawn one), and the two picture buttons (nil: none).
    var photo: NSImage? = nil
    var choosePhoto: (() -> Void)? = nil
    var removePhoto: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    static let chooseLabel = "Choose picture…"
    static let removeLabel = "Remove picture"

    static let cell: CGFloat = 28

    /// "Shape: Round", "Colour: Teal", "Eyes: Sleepy", "Accessory: None".
    static func label(_ part: String, _ title: String) -> String { "\(part): \(title)" }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 6) {
                AgentAvatar(look: look, size: 96, photo: photo)
                    .frame(width: 104, height: 104)
                    .background(Ink.container, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityElement()
                    .accessibilityLabel(AgentAvatar.showsPhoto(photo) ? "Picture: your own picture"
                                        : "Picture: \(look.colour.title) \(look.shape.title), \(look.eyes.title) eyes"
                                        + (look.accessory == .none ? "" : ", \(look.accessory.title)"))
                Button { look = look.randomized() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "dice").font(.system(size: 10.5, weight: .semibold))
                        Text("Randomize").font(Font.geist(11.5, .medium))
                    }
                    .foregroundStyle(Ink.onSurface)
                    .frame(width: 104, height: 24)
                    .background(Ink.container, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(AgentPressStyle())
                .help("Randomize")
                .accessibilityLabel("Randomize")
                if let choosePhoto {
                    Button(action: choosePhoto) {
                        // Text only: with an icon the label would not fit the 104 pt column.
                        Text(Self.chooseLabel).font(Font.geist(11.5, .medium)).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(Ink.onSurface)
                        .frame(width: 104, height: 24)
                        .background(Ink.container, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(AgentPressStyle())
                    .help("Use your own picture for this agent")
                    .accessibilityLabel(Self.chooseLabel)
                }
                if let removePhoto, photo != nil {
                    // Quieter than Choose: a text button (it only takes the picture away; Cancel keeps it).
                    Button(action: removePhoto) {
                        Text(Self.removeLabel).font(Font.geist(11, .medium)).lineLimit(1).fixedSize()
                            .foregroundStyle(Ink.onVariant)
                            .frame(width: 104, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AgentPressStyle())
                    .help("Show the drawn picture again")
                    .accessibilityLabel(Self.removeLabel)
                    .transition(.opacity)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                row(AgentAvatarLook.Shape.allCases, selected: look.shape, label: { Self.label("Shape", $0.title) }) { v in
                    AgentAvatar(look: look.with(\.shape, v).with(\.accessory, .none), size: 26)
                } pick: { look.shape = $0 }
                row(AgentAvatarLook.Colour.allCases, selected: look.colour, label: { Self.label("Colour", $0.title) }) { v in
                    Circle().fill(Color(nsColor: v.fill(dark: scheme == .dark)))
                        .overlay(Circle().strokeBorder(Color(nsColor: v.deep).opacity(scheme == .dark ? 0 : 0.85), lineWidth: 1))
                        .frame(width: 18, height: 18)
                } pick: { look.colour = $0 }
                row(AgentAvatarLook.Eyes.allCases, selected: look.eyes, label: { Self.label("Eyes", $0.title) }) { v in
                    AgentEyesChip(look: look, eyes: v)
                } pick: { look.eyes = $0 }
                row(AgentAvatarLook.Accessory.allCases, selected: look.accessory, label: { Self.label("Accessory", $0.title) }) { v in
                    AgentAvatar(look: look.with(\.accessory, v), size: 26)
                } pick: { look.accessory = $0 }
            }
        }
    }

    private func row<T: Hashable, Face: View>(_ all: [T], selected: T, label: @escaping (T) -> String,
                                              @ViewBuilder face: @escaping (T) -> Face, pick: @escaping (T) -> Void) -> some View {
        HStack(spacing: 3) {
            ForEach(all, id: \.self) { v in
                AgentLookChip(on: v == selected, label: label(v)) { pick(v) } face: { face(v) }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// One choice: its drawing on a quiet cell; the chosen one sits on a raised cell with a hairline.
private struct AgentLookChip<Face: View>: View {
    let on: Bool
    let label: String
    let action: () -> Void
    @ViewBuilder let face: () -> Face
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            face()
                .frame(width: AgentLookEditor.cell, height: AgentLookEditor.cell)
                .background(on ? Ink.high : (hover ? Ink.container : Color.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? Ink.outline.opacity(0.5) : Color.clear, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(AgentPressStyle())
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The Eyes row's chip: the eyes alone, large, on a patch of the body colour.
private struct AgentEyesChip: View {
    let look: AgentAvatarLook
    let eyes: AgentAvatarLook.Eyes
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        Canvas { ctx, sz in
            let side: CGFloat = 22
            let rect = CGRect(x: (sz.width - side) / 2, y: (sz.height - side) / 2, width: side, height: side)
            let patch = Path(roundedRect: rect, cornerRadius: 7, style: .continuous)
            let deep = Color(nsColor: look.colour.deep)
            ctx.fill(patch, with: .color(Color(nsColor: look.colour.fill(dark: dark))))
            ctx.stroke(patch, with: .color(deep), lineWidth: 1)
            let r: CGFloat = 2.1, gap: CGFloat = 5
            AgentAvatarDrawing.eyes(eyes, in: &ctx, left: CGPoint(x: rect.midX - gap, y: rect.midY), right: CGPoint(x: rect.midX + gap, y: rect.midY),
                                    r: r, wideR: r * 1.55, line: 1, deep: deep)
        }
        .frame(width: 26, height: 26)
    }
}
