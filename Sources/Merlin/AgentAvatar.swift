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

    /// Round 17: each colour is a light pair (the body's top and bottom) and an ink. The same values in both themes.
    var pair: (top: UInt32, bottom: UInt32, ink: UInt32) {
        switch self {
        case .lime: return (0xDDF285, 0xA6D23C, 0x1F2A12)
        case .mint: return (0x93EDC4, 0x3CC68A, 0x10291F)
        case .teal: return (0x86E4EA, 0x27B1BF, 0x0E2629)
        case .blue: return (0x9BBCFF, 0x4E78EE, 0x141E3A)
        case .violet: return (0xC6AAFF, 0x8A5BEF, 0x22153D)
        case .pink: return (0xFFB0D7, 0xE558A4, 0x3A1328)
        case .coral: return (0xFFB59E, 0xEF6548, 0x3A1710)
        case .amber: return (0xFFD887, 0xEEA22C, 0x3A2508)
        }
    }
    static func srgb(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    /// The top of the body's light (the gradient's first stop).
    var top: NSColor { Self.srgb(pair.top) }
    /// The bottom of the body's light (the gradient's last stop).
    var bottom: NSColor { Self.srgb(pair.bottom) }
    /// The body as one flat colour (half way down its light), where a gradient does not fit. The same in both themes.
    func fill(dark: Bool) -> NSColor {
        let t = pair.top, b = pair.bottom
        func mid(_ shift: UInt32) -> CGFloat { CGFloat(((t >> shift) & 0xFF) + ((b >> shift) & 0xFF)) / 510 }
        return NSColor(srgbRed: mid(16), green: mid(8), blue: mid(0), alpha: 1)
    }
    /// Accessory parts in the body's own colour (the antenna ball, the ear cups): the top of the light.
    func tint(dark: Bool) -> NSColor { top }
    /// The ink: the eyes, the inner rim and the accessory lines. A near-black of the body's hue (both themes).
    var deep: NSColor { Self.srgb(pair.ink) }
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

/// Round 17: soft, lit bodies of equal mass with large glossy eyes and no dark outline. The tile is 100 units wide
/// (one unit is S / 100); the body's depth comes from a two-stop gradient, a soft top-left light and a thin inner rim.
enum AgentAvatarDrawing {
    /// The top-left light on every body: white at this opacity.
    static let highlightOpacity: Double = 0.16

    /// What a picture of side S draws. Fine detail goes below 36 pt, so a list of agents stays clean.
    struct Detail: Equatable {
        /// Accessory ink lines, the glasses' bridge and lens fill, the done cheeks (36 pt and up).
        var lines: Bool
        /// The headphones' band (48 pt and up).
        var band: Bool
        /// The soft shadow under the body (48 pt and up, light mode only).
        var shadow: Bool
        /// Wide eyes drawn as bright ones (white eyes turn to noise at list size).
        var wideAsBright: Bool
        /// Eye centres on whole points, so they stay sharp.
        var snap: Bool
        /// The inner rim's width in points.
        var rim: CGFloat
    }
    static func detail(side S: CGFloat) -> Detail {
        Detail(lines: S >= 36, band: S >= 48, shadow: S >= 48, wideAsBright: S < 36, snap: S < 36,
               rim: max(2.2 * S / 100, S < 30 ? 0.75 : 1))
    }

    /// The body's box in units: every body fills about this square (centre 50, 55); ears and accessories use the top.
    static let unitBox = CGRect(x: 12, y: 17, width: 76, height: 76)

    /// Eye height in units, for each shape.
    static func eyeLine(_ shape: AgentAvatarLook.Shape) -> CGFloat {
        switch shape {
        case .round, .square: return 55
        case .pill: return 52
        case .peak: return 62
        case .cat: return 60
        case .bear: return 58
        case .hex: return 56
        }
    }
    /// The top of the head at its middle, in units (the accessories sit on it).
    static func headTop(_ shape: AgentAvatarLook.Shape) -> CGFloat {
        switch shape {
        case .round: return 16
        case .square: return 17
        case .pill: return 14
        case .peak: return 18
        case .cat: return 26
        case .bear: return 20
        case .hex: return 18.5
        }
    }
    /// Half the head's width at eye height, in units (the ear cups sit there).
    static func halfAtEyes(_ shape: AgentAvatarLook.Shape) -> CGFloat {
        switch shape {
        case .round: return 39
        case .square, .cat: return 38
        case .pill: return 33
        case .peak: return 34
        case .bear: return 37
        case .hex: return 35.5
        }
    }

    /// Where the face sits in the body's box (fractions of its side), the half gap between the eyes, the top of the head
    /// at its middle (for the accessories), the half width of the head at eye height, and the eye's half width.
    struct Face { let x, y, gap, crown, half: CGFloat; var eye: CGFloat = 6.2 / 76 }

    static func face(_ shape: AgentAvatarLook.Shape) -> Face {
        let b = unitBox
        return Face(x: 0.5, y: (eyeLine(shape) - b.minY) / b.width, gap: 12 / b.width,
                    crown: (headTop(shape) - b.minY) / b.width, half: halfAtEyes(shape) / b.width)
    }

    /// The waiting ring: a circle round the body's box with a small gap. It may pass the picture's frame by a few
    /// hundredths at the bottom (nothing clips it); ears and accessories may cross it (it sits behind the body).
    static func ring(_ look: AgentAvatarLook, side S: CGFloat) -> CGRect {
        let b = box(look, side: S), d = b.width * 1.24
        return CGRect(x: b.midX - d / 2, y: b.midY - d / 2, width: d, height: d)
    }
    static func ringLine(side S: CGFloat) -> CGFloat { max(1.2, S * 0.04) }

    /// An accessory that sits above the head.
    static func onTop(_ a: AgentAvatarLook.Accessory) -> Bool { [.sprout, .antenna, .crown, .headphones].contains(a) }

    /// The body's box inside a square of side `S`: the same for every look (no accessory shrinks or moves the body).
    static func box(_ look: AgentAvatarLook, side S: CGFloat) -> CGRect {
        let k = S / 100, u = unitBox
        return CGRect(x: u.minX * k, y: u.minY * k, width: u.width * k, height: u.height * k)
    }

    /// The body's outline in units (one path: ears and head joined, so the rim and the light have no seams).
    static func unitBody(_ shape: AgentAvatarLook.Shape) -> Path {
        switch shape {
        case .round:
            return Path(ellipseIn: CGRect(x: 11, y: 16, width: 78, height: 78))
        case .square:
            return Path(roundedRect: CGRect(x: 12, y: 17, width: 76, height: 76), cornerRadius: 27, style: .continuous)
        case .pill:
            return Path(roundedRect: CGRect(x: 17, y: 14, width: 66, height: 80), cornerRadius: 33, style: .circular)
        case .peak:
            // A gumdrop: a narrow round top, a wide soft base.
            var p = Path()
            p.move(to: CGPoint(x: 50, y: 18))
            p.addCurve(to: CGPoint(x: 87, y: 72), control1: CGPoint(x: 69, y: 18), control2: CGPoint(x: 82, y: 48))
            p.addCurve(to: CGPoint(x: 50, y: 94), control1: CGPoint(x: 90, y: 89), control2: CGPoint(x: 79, y: 94))
            p.addCurve(to: CGPoint(x: 13, y: 72), control1: CGPoint(x: 21, y: 94), control2: CGPoint(x: 10, y: 89))
            p.addCurve(to: CGPoint(x: 50, y: 18), control1: CGPoint(x: 18, y: 48), control2: CGPoint(x: 31, y: 18))
            p.closeSubpath()
            return p
        case .cat:
            let head = Path(roundedRect: CGRect(x: 12, y: 26, width: 76, height: 68), cornerRadius: 28, style: .continuous)
            func ear(_ m: CGFloat) -> Path {
                // Short ears with round tips.
                var p = Path()
                p.move(to: CGPoint(x: 50 - m * 35, y: 50))
                p.addLine(to: CGPoint(x: 50 - m * 31, y: 16))
                p.addQuadCurve(to: CGPoint(x: 50 - m * 23, y: 14), control: CGPoint(x: 50 - m * 29, y: 10))
                p.addLine(to: CGPoint(x: 50 - m * 2, y: 32))
                p.closeSubpath()
                return p
            }
            return head.union(ear(1)).union(ear(-1))
        case .bear:
            var ears = Path()
            ears.addEllipse(in: CGRect(x: 12, y: 15, width: 24, height: 24))
            ears.addEllipse(in: CGRect(x: 64, y: 15, width: 24, height: 24))
            return Path(ellipseIn: CGRect(x: 13, y: 20, width: 74, height: 74)).union(ears)
        case .hex:
            // A hexagon with soft corners (a pebble with a hint of six sides).
            var p = Path()
            p.move(to: CGPoint(x: 37.9, y: 22))
            p.addQuadCurve(to: CGPoint(x: 62.1, y: 22), control: CGPoint(x: 50, y: 15))
            p.addLine(to: CGPoint(x: 73.4, y: 28.5))
            p.addQuadCurve(to: CGPoint(x: 85.5, y: 49.4), control: CGPoint(x: 85.5, y: 35.5))
            p.addLine(to: CGPoint(x: 85.5, y: 62.6))
            p.addQuadCurve(to: CGPoint(x: 73.4, y: 83.5), control: CGPoint(x: 85.5, y: 76.5))
            p.addLine(to: CGPoint(x: 62.1, y: 90))
            p.addQuadCurve(to: CGPoint(x: 37.9, y: 90), control: CGPoint(x: 50, y: 97))
            p.addLine(to: CGPoint(x: 26.6, y: 83.5))
            p.addQuadCurve(to: CGPoint(x: 14.5, y: 62.6), control: CGPoint(x: 14.5, y: 76.5))
            p.addLine(to: CGPoint(x: 14.5, y: 49.4))
            p.addQuadCurve(to: CGPoint(x: 26.6, y: 28.5), control: CGPoint(x: 14.5, y: 35.5))
            p.closeSubpath()
            return p
        }
    }

    /// The body's outline, placed so that `unitBox` fills `b`.
    static func body(_ shape: AgentAvatarLook.Shape, in b: CGRect) -> Path {
        let u = unitBox, k = b.width / u.width
        return unitBody(shape).applying(CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: b.minX - u.minX * k, ty: b.minY - u.minY * k))
    }

    static func draw(_ look: AgentAvatarLook, in ctx: inout GraphicsContext, side S: CGFloat, dark: Bool, pose: AgentAvatarPose = .rest) {
        let k = S / 100
        let d = detail(side: S)
        let colour = look.colour
        let ink = Color(nsColor: colour.deep)
        let b = box(look, side: S)
        let s = b.width
        let shape = body(look.shape, in: b)
        // 1. Dark: a faint white hairline just outside the body. Light, 48 pt and up: a soft shadow under it.
        if dark {
            var hair = ctx
            hair.clip(to: shape, options: .inverse)
            hair.stroke(shape, with: .color(.white.opacity(0.16)), lineWidth: 2 * max(k, 0.5))
        } else if d.shadow {
            var shade = ctx
            shade.addFilter(.blur(radius: 1.6 * k))
            shade.fill(Path(ellipseIn: CGRect(x: 20 * k, y: 93 * k, width: 60 * k, height: 6 * k)), with: .color(.black.opacity(0.14)))
        }
        // 2. The body: a vertical gradient from the top of the light to its bottom.
        let light = Gradient(colors: [Color(nsColor: colour.top), Color(nsColor: colour.bottom)])
        ctx.fill(shape, with: .linearGradient(light, startPoint: CGPoint(x: 50 * k, y: 10 * k), endPoint: CGPoint(x: 50 * k, y: 95 * k)))
        var inside = ctx
        inside.clip(to: shape)
        // 3. The top-left light: a soft oval that fades out at its edge, just under the top of the head.
        var glow = inside
        glow.translateBy(x: 40 * k, y: (headTop(look.shape) + 11) * k)
        glow.scaleBy(x: 1, y: 10.4 / 24)
        let gr = 24 * k
        let white = Color.white.opacity(highlightOpacity)
        let fade = Gradient(stops: [.init(color: white, location: 0), .init(color: white, location: 0.55), .init(color: white.opacity(0), location: 1)])
        glow.fill(Path(ellipseIn: CGRect(x: -gr, y: -gr, width: 2 * gr, height: 2 * gr)),
                  with: .radialGradient(fade, center: .zero, startRadius: 0, endRadius: gr))
        // 4. The inner rim: the ink at 22 %, just inside the edge (it gives the edge on a light window).
        inside.stroke(shape, with: .color(ink.opacity(0.22)), lineWidth: 2 * d.rim)

        // The face.
        let f = face(look.shape)
        let c = CGPoint(x: b.minX + f.x * s, y: b.minY + f.y * s)
        var left = CGPoint(x: c.x - f.gap * s, y: c.y), right = CGPoint(x: c.x + f.gap * s, y: c.y)
        if d.snap {
            left = CGPoint(x: left.x.rounded(), y: left.y.rounded())
            right = CGPoint(x: right.x.rounded(), y: right.y.rounded())
        }
        if pose.cheeks && (d.lines || look.eyes == .happy) {
            // The done face: two soft cheeks under the eyes. Below 36 pt only for eyes that are already happy (else
            // the happy eyes alone show it). Rose on most bodies; on pink and coral (where rose vanishes) the ink.
            let warm = colour == .pink || colour == .coral
            let cheek = warm ? ink.opacity(0.3) : Color(red: 1, green: 0.42, blue: 0.48).opacity(dark ? 0.55 : 0.5)
            let w = 11 * k, h = 6 * k
            for (p, m) in [(left, -1.0), (right, 1.0)] as [(CGPoint, CGFloat)] {
                let x = p.x + m * 6 * k, y = p.y + 11 * k
                ctx.fill(Path(ellipseIn: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)), with: .color(cheek))
            }
        }
        var style = pose.happy ? AgentAvatarLook.Eyes.happy : look.eyes
        if style == .wide && d.wideAsBright { style = .bright }
        // Below 36 pt the eyes behind glasses draw a fifth smaller, so each lens keeps a clear ring round its eye.
        let eyeK = look.accessory == .glasses && !d.lines ? k * 0.8 : k
        eyes(style, in: &ctx, left: left, right: right, k: eyeK, ink: ink,
             shift: CGSize(width: pose.dx * s, height: pose.dy * s), lid: pose.lid)
        accessory(look, in: &ctx, side: S, dark: dark, left: left, right: right, detail: d)
    }

    /// The two eyes (also drawn alone, larger, on the sheet's Eyes chips). `k`: points per unit.
    /// `shift` moves the eyes (wide eyes: only the pupils, so they stay inside their whites); `lid` 1 shuts them (a blink).
    static func eyes(_ style: AgentAvatarLook.Eyes, in ctx: inout GraphicsContext, left: CGPoint, right: CGPoint, k: CGFloat,
                     ink: Color, shift: CGSize = .zero, lid: CGFloat = 0) {
        for (i, base) in [left, right].enumerated() {
            let p = style == .wide ? base : CGPoint(x: base.x + shift.width, y: base.y + shift.height)
            var g = ctx
            if lid > 0 {
                g.translateBy(x: p.x, y: p.y)
                g.scaleBy(x: 1, y: max(0.12, 1 - lid))
                g.translateBy(x: -p.x, y: -p.y)
            }
            func oval(_ q: CGPoint, _ rx: CGFloat, _ ry: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: q.x - rx, y: q.y - ry, width: 2 * rx, height: 2 * ry))
            }
            func spot(_ q: CGPoint, _ r: CGFloat, in h: GraphicsContext) { h.fill(oval(q, r, r), with: .color(.white)) }
            // The glossy oval: ink, with a white spot at its top left (the same side as the body's light).
            func glossy(_ m: CGFloat) {
                g.fill(oval(p, 6.2 * k * m, 8.6 * k * m), with: .color(ink))
                spot(CGPoint(x: p.x - 2 * k * m, y: p.y - 3.4 * k * m), 2.5 * k * m, in: g)
            }
            func arc() {
                let w = 6.2 * k
                var a = Path()
                a.move(to: CGPoint(x: p.x - w, y: p.y + 2.5 * k))
                a.addCurve(to: CGPoint(x: p.x + w, y: p.y + 2.5 * k), control1: CGPoint(x: p.x - w, y: p.y - 6.5 * k),
                           control2: CGPoint(x: p.x + w, y: p.y - 6.5 * k))
                g.stroke(a, with: .color(ink), style: StrokeStyle(lineWidth: max(0.9, 4.5 * k), lineCap: .round))
            }
            switch style {
            case .dots:
                glossy(1)
            case .bright:
                glossy(1.15)
                spot(CGPoint(x: p.x - 2.6 * k, y: p.y + 4.8 * k), max(0.45, 1.2 * k), in: g)
            case .sleepy:
                // The oval under a flat lid: its top 40 % is cut away.
                let rx = 6.2 * k, ry = 8.6 * k, cut = p.y - ry + 0.8 * ry
                var h = g
                h.clip(to: Path(CGRect(x: p.x - rx - k, y: cut, width: 2 * rx + 2 * k, height: 2 * ry)))
                h.fill(oval(p, rx, ry), with: .color(ink))
                spot(CGPoint(x: p.x - 2 * k, y: cut + 2.6 * k), 1.8 * k, in: h)
                var line = Path()
                line.move(to: CGPoint(x: p.x - rx * 1.1, y: cut)); line.addLine(to: CGPoint(x: p.x + rx * 1.1, y: cut))
                g.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: max(0.8, 1.8 * k), lineCap: .round))
            case .happy:
                arc()
            case .wide:
                let sclera = oval(p, 9 * k, 9 * k)
                g.fill(sclera, with: .color(.white))
                g.stroke(sclera, with: .color(ink.opacity(0.35)), lineWidth: max(0.6, 1.2 * k))
                let q = CGPoint(x: p.x + shift.width * 0.6, y: p.y + shift.height * 0.6 + 0.8 * k)
                g.fill(oval(q, 5.5 * k, 5.5 * k), with: .color(ink))
                spot(CGPoint(x: q.x - 1.8 * k, y: q.y - 2 * k), 1.9 * k, in: g)
            case .wink:
                if i == 0 { glossy(1) } else { arc() }
            }
        }
    }

    /// Fixed accessory colours (their own, friendly; the same on every body).
    static let leafDark = Color(red: 0x7B / 255, green: 0xCB / 255, blue: 0x4A / 255)
    static let leafLight = Color(red: 0x9B / 255, green: 0xDD / 255, blue: 0x5E / 255)
    static let gold = Color(red: 0xFF / 255, green: 0xCE / 255, blue: 0x4A / 255)
    static let goldSmall = Color(red: 0xF0 / 255, green: 0xB4 / 255, blue: 0x29 / 255)
    static let goldLine = Color(red: 0x6B / 255, green: 0x4A / 255, blue: 0)
    static let bowPink = Color(red: 0xFF / 255, green: 0x8F / 255, blue: 0xB8 / 255)

    /// The accessory, built in units and drawn at side S. Below 36 pt the ink lines go and only the fills stay.
    static func accessory(_ look: AgentAvatarLook, in ctx: inout GraphicsContext, side S: CGFloat, dark: Bool,
                          left: CGPoint, right: CGPoint, detail d: Detail) {
        let k = S / 100
        let colour = look.colour
        let ink = Color(nsColor: colour.deep)
        let top = Color(nsColor: colour.top)
        // A part that stands off the body on a light window at list size: the deeper bottom colour, so it still reads.
        let own = d.lines || dark ? top : Color(nsColor: colour.bottom)
        // A line that stands out of the body: the ink on light; on dark the body's top colour (the ink would vanish).
        let stem = dark ? top : ink
        let t = headTop(look.shape), eyeY = eyeLine(look.shape)
        func place(_ p: Path, dx: CGFloat = 0, dy: CGFloat) -> Path {
            p.applying(CGAffineTransform(translationX: dx, y: dy).concatenating(CGAffineTransform(scaleX: k, y: k)))
        }
        func part(_ p: Path, _ fill: Color, line: Color? = nil, width: CGFloat = 1.6) {
            ctx.fill(p, with: .color(fill))
            if d.lines { ctx.stroke(p, with: .color(line ?? ink), style: StrokeStyle(lineWidth: width * k, lineJoin: .round)) }
        }
        func stroke(_ p: Path, _ colour: Color, _ width: CGFloat) {
            ctx.stroke(p, with: .color(colour), style: StrokeStyle(lineWidth: max(0.8, width * k), lineCap: .round))
        }
        switch look.accessory {
        case .none:
            break
        case .sprout:
            let dy = t - 16
            var line = Path()
            line.move(to: CGPoint(x: 50, y: 17)); line.addLine(to: CGPoint(x: 50, y: 8))
            stroke(place(line, dy: dy), stem, 3.2)
            for m in [-1.0, 1.0] as [CGFloat] {
                var leaf = Path()
                leaf.move(to: CGPoint(x: 50, y: 9))
                leaf.addCurve(to: CGPoint(x: 50 + m * 15, y: 9), control1: CGPoint(x: 50 + m * 6, y: 2), control2: CGPoint(x: 50 + m * 14, y: 4))
                leaf.addCurve(to: CGPoint(x: 50, y: 9), control1: CGPoint(x: 50 + m * 10, y: 12), control2: CGPoint(x: 50 + m * 4, y: 12))
                leaf.closeSubpath()
                part(place(leaf, dy: dy), m < 0 ? leafDark : leafLight)
            }
        case .antenna:
            let dy = t - 14
            var line = Path()
            line.move(to: CGPoint(x: 50, y: 15)); line.addLine(to: CGPoint(x: 50, y: 6))
            stroke(place(line, dy: dy), stem, 2.4)
            part(place(Path(ellipseIn: CGRect(x: 45.8, y: 0.8, width: 8.4, height: 8.4)), dy: dy), own)
        case .crown:
            var p = Path()
            p.move(to: CGPoint(x: 37, y: 21)); p.addLine(to: CGPoint(x: 35, y: 8)); p.addLine(to: CGPoint(x: 43, y: 14))
            p.addLine(to: CGPoint(x: 50, y: 5)); p.addLine(to: CGPoint(x: 57, y: 14)); p.addLine(to: CGPoint(x: 65, y: 8))
            p.addLine(to: CGPoint(x: 63, y: 21)); p.closeSubpath()
            // Tilted a little (−8°) round the middle of its base.
            let tilt = CGAffineTransform(translationX: -50, y: -16).concatenating(CGAffineTransform(rotationAngle: -8 * .pi / 180))
                .concatenating(CGAffineTransform(translationX: 50, y: 16))
            part(place(p.applying(tilt), dy: t - 18), d.lines || dark ? gold : goldSmall, line: goldLine)
        case .glasses:
            // Round lenses that frame the eyes (they do not hide them). Below 36 pt: frames only.
            let r = 11 * k, w = max(0.8, 2.4 * k)
            for e in [left, right] {
                let lens = Path(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r))
                if d.lines { ctx.fill(lens, with: .color(.white.opacity(0.22))) }
                ctx.stroke(lens, with: .color(ink), lineWidth: w)
            }
            if d.lines {
                var bridge = Path()
                bridge.move(to: CGPoint(x: left.x + r, y: left.y - 1 * k))
                bridge.addQuadCurve(to: CGPoint(x: right.x - r, y: right.y - 1 * k), control: CGPoint(x: (left.x + right.x) / 2, y: left.y - 3.5 * k))
                ctx.stroke(bridge, with: .color(ink), style: StrokeStyle(lineWidth: w, lineCap: .round))
            }
        case .bow:
            // A small hair bow at the top right of the head.
            var p = Path()
            for m in [-1.0, 1.0] as [CGFloat] {
                p.move(to: .zero); p.addLine(to: CGPoint(x: m * 11, y: -7))
                p.addQuadCurve(to: CGPoint(x: m * 11, y: 7), control: CGPoint(x: m * 14, y: 0)); p.closeSubpath()
            }
            p.addEllipse(in: CGRect(x: -3, y: -3, width: 6, height: 6))
            let at = look.shape == .peak ? CGPoint(x: 69, y: 40) : CGPoint(x: 74, y: 30)
            let turn = CGAffineTransform(rotationAngle: 18 * .pi / 180).concatenating(CGAffineTransform(translationX: at.x, y: at.y))
            part(place(p.applying(turn), dy: 0), bowPink)
        case .headphones:
            let half = halfAtEyes(look.shape)
            if d.band {
                // The band over the head: its middle a little above the top of the head.
                let cy = (t - 3 - 0.25 * eyeY) / 0.75
                var band = Path()
                band.move(to: CGPoint(x: 50 - half + 1, y: eyeY))
                band.addCurve(to: CGPoint(x: 50 + half - 1, y: eyeY), control1: CGPoint(x: 50 - half + 1, y: cy), control2: CGPoint(x: 50 + half - 1, y: cy))
                stroke(place(band, dy: 0), stem, 4)
            }
            for m in [-1.0, 1.0] as [CGFloat] {
                let cup = Path(roundedRect: CGRect(x: 50 + m * half - 6, y: eyeY - 9, width: 12, height: 20), cornerRadius: 6, style: .continuous)
                part(place(cup, dy: 0), own, width: 2)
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
                    Circle().fill(LinearGradient(colors: [Color(nsColor: v.top), Color(nsColor: v.bottom)], startPoint: .top, endPoint: .bottom))
                        .overlay(Circle().strokeBorder(scheme == .dark ? Color.white.opacity(0.16) : Color(nsColor: v.deep).opacity(0.22), lineWidth: 1))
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
            let light = Gradient(colors: [Color(nsColor: look.colour.top), Color(nsColor: look.colour.bottom)])
            ctx.fill(patch, with: .linearGradient(light, startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
            ctx.stroke(patch, with: .color(dark ? Color.white.opacity(0.16) : deep.opacity(0.22)), lineWidth: 1)
            // The eyes at 42 pt scale, so every style (Wide included) shows in full.
            let gap: CGFloat = 5.2
            AgentAvatarDrawing.eyes(eyes, in: &ctx, left: CGPoint(x: rect.midX - gap, y: rect.midY), right: CGPoint(x: rect.midX + gap, y: rect.midY),
                                    k: 0.42, ink: deep)
        }
        .frame(width: 26, height: 26)
    }
}
