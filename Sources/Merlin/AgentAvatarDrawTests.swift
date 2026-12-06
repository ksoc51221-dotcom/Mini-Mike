import AppKit
import SwiftUI

// MARK: Round 17, slice B: the avatar drawing ("soft-lit pebbles")

extension FeatureTests {
    @MainActor static func agentR17AvatarDrawChecks(_ check: (String, Bool) -> Void) {
        typealias L = AgentAvatarLook
        typealias D = AgentAvatarDrawing

        // 1. The colour pairs and inks, exactly as the table gives them; the same in both themes.
        func hex(_ c: NSColor) -> UInt32 {
            guard let s = c.usingColorSpace(.sRGB) else { return 0 }
            func ch(_ v: CGFloat) -> UInt32 { UInt32((v * 255).rounded()) }
            return ch(s.redComponent) << 16 | ch(s.greenComponent) << 8 | ch(s.blueComponent)
        }
        let table: [L.Colour: [UInt32]] = [
            .lime: [0xDDF285, 0xA6D23C, 0x1F2A12], .mint: [0x93EDC4, 0x3CC68A, 0x10291F], .teal: [0x86E4EA, 0x27B1BF, 0x0E2629],
            .blue: [0x9BBCFF, 0x4E78EE, 0x141E3A], .violet: [0xC6AAFF, 0x8A5BEF, 0x22153D], .pink: [0xFFB0D7, 0xE558A4, 0x3A1328],
            .coral: [0xFFB59E, 0xEF6548, 0x3A1710], .amber: [0xFFD887, 0xEEA22C, 0x3A2508]]
        check("r17b: every colour's top, bottom and ink match the table", L.Colour.allCases.allSatisfy { c in
            table[c] == [hex(c.top), hex(c.bottom), hex(c.deep)] })
        check("r17b: a colour's flat body colour is the same in both themes and lies between its top and bottom",
              L.Colour.allCases.allSatisfy { c in
                  let m = hex(c.fill(dark: false)), t = hex(c.top), b = hex(c.bottom)
                  return m == hex(c.fill(dark: true)) && [16, 8, 0].allSatisfy { sh in
                      let v = (m >> UInt32(sh)) & 0xFF, lo = min((t >> UInt32(sh)) & 0xFF, (b >> UInt32(sh)) & 0xFF)
                      return v >= lo && v <= max((t >> UInt32(sh)) & 0xFF, (b >> UInt32(sh)) & 0xFF) } })
        let darkCanvas = Theme.canvas.dark
        check("r17b: the eyes are 3:1 on the top and the bottom of every body", L.Colour.allCases.allSatisfy { c in
            AccentTheme.contrast(c.deep, c.top) >= 3 && AccentTheme.contrast(c.deep, c.bottom) >= 3 })
        check("r17b: every body's bottom is 3:1 on the dark window", L.Colour.allCases.allSatisfy { c in
            AccentTheme.contrast(c.bottom, darkCanvas) >= 3 })
        check("r17b: the top-left light is white at 16 % (one constant)", D.highlightOpacity == 0.16)

        // 2. The size rules: fine detail goes below 36 pt; band and shadow from 48 pt; the rim never under 0.75 pt.
        let d28 = D.detail(side: 28), d32 = D.detail(side: 32), d36 = D.detail(side: 36), d48 = D.detail(side: 48), d96 = D.detail(side: 96)
        check("r17b: at 28 and 32 pt no ink lines (no glasses bridge or lens fill), wide eyes drawn as bright, eyes on whole points",
              [d28, d32].allSatisfy { !$0.lines && $0.wideAsBright && $0.snap && !$0.band && !$0.shadow })
        check("r17b: from 36 pt the lines and the wide eyes come back; band and shadow only from 48 pt",
              d36.lines && !d36.wideAsBright && !d36.snap && !d36.band && !d36.shadow && d48.band && d48.shadow && d96.lines)
        check("r17b: the rim is 0.75 pt at 28 pt, 1 pt at 32 pt and 2.2 units at 96 pt",
              d28.rim == 0.75 && d32.rim == 1 && abs(d96.rim - 2.112) < 0.001)

        // 3. One family: every body sits in the same band of the tile, its eyes inside it at the table's heights.
        let shapes = L.Shape.allCases
        let S: CGFloat = 100
        check("r17b: every body is 66 to 80 % of the tile wide, its middle at 52 to 58 %, inside the tile", shapes.allSatisfy { sh in
            let r = D.body(sh, in: D.box(L(shape: sh, colour: .teal, eyes: .dots, accessory: .none), side: S)).cgPath.boundingBoxOfPath
            return r.width >= 65.9 && r.width <= 80.1 && r.midY >= 52 && r.midY <= 58 && r.minY >= 10 && r.maxY <= 95 && r.minX >= 10 && r.maxX <= 90 })
        check("r17b: the box does not move or shrink for an accessory", L.Accessory.allCases.allSatisfy { a in
            D.box(L(shape: .round, colour: .lime, eyes: .dots, accessory: a), side: 96) == D.box(.plain, side: 96) })
        let eyeTable: [L.Shape: CGFloat] = [.round: 55, .square: 55, .pill: 52, .peak: 62, .cat: 60, .bear: 58, .hex: 56]
        check("r17b: the eyes sit at the table's height for each shape, 24 units apart, one size for all", shapes.allSatisfy { sh in
            let b = D.box(.plain, side: S), f = D.face(sh)
            return abs(b.minY + f.y * b.width - (eyeTable[sh] ?? 0)) < 0.01 && abs(2 * f.gap * b.width - 24) < 0.01
                && abs(f.eye * b.width - 6.2) < 0.01 })
        check("r17b: both glossy ovals are fully inside every body", shapes.allSatisfy { sh in
            let b = D.box(.plain, side: S), f = D.face(sh), path = D.body(sh, in: b)
            let y = b.minY + f.y * b.width
            return [-1.0, 1.0].allSatisfy { (m: CGFloat) in
                let x = b.midX + m * f.gap * b.width
                return [CGPoint(x: x - 6.2, y: y), CGPoint(x: x + 6.2, y: y), CGPoint(x: x, y: y - 8.6), CGPoint(x: x, y: y + 8.6)].allSatisfy { path.contains($0) } } })

        // 4. The data stays: old stored looks decode unchanged; Merlin's fixed look is the same.
        let json = #"{"shape":"cat","colour":"violet","eyes":"wide","accessory":"glasses"}"#
        let old = try? JSONDecoder().decode(L.self, from: Data(json.utf8))
        check("r17b: a stored look from round 16 decodes to the same parts",
              old == L(shape: .cat, colour: .violet, eyes: .wide, accessory: .glasses))
        check("r17b: Merlin's own look stays round, lime, bright eyes and a sprout",
              L.merlin == L(shape: .round, colour: .lime, eyes: .bright, accessory: .sprout))

        // 5. Pixels: no dark outline at the body's edge; at 28 pt the eyes are dark and the body between them is light.
        func bitmap(_ l: L, size: CGFloat, dark: Bool) -> NSBitmapImageRep? {
            let r = ImageRenderer(content: AgentAvatar(look: l, size: size).environment(\.colorScheme, dark ? .dark : .light))
            r.scale = 2
            return r.cgImage.map { NSBitmapImageRep(cgImage: $0) }
        }
        func level(_ rep: NSBitmapImageRep?, _ x: CGFloat, _ y: CGFloat) -> (lum: CGFloat, alpha: CGFloat) {
            guard let c = rep?.colorAt(x: Int(x * 2), y: Int(y * 2))?.usingColorSpace(.sRGB) else { return (0, 0) }
            return (0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent, c.alphaComponent)
        }
        var edgeOK = true, faceOK = true, weakest = ""
        for c in L.Colour.allCases {
            for dark in [false, true] {
                let l = L(shape: .round, colour: c, eyes: .dots, accessory: .none)
                // Just inside the left edge of the round body (x 12.5 units), at its middle.
                let big = bitmap(l, size: 96, dark: dark)
                let edge = level(big, 12.6 * 0.96, 55 * 0.96)
                if edge.alpha < 0.9 || edge.lum < 0.18 { edgeOK = false; weakest = "\(c) \(dark ? "dark" : "light") edge \(edge)" }
                let small = bitmap(l, size: 28, dark: dark)
                // The left eye (snapped to whole points) and the body between the eyes.
                let eye = level(small, (38 * 0.28).rounded() + 0.25, (55 * 0.28).rounded() + 0.25)
                let between = level(small, 14.25, 55 * 0.28)
                if !(eye.alpha > 0.9 && between.alpha > 0.9 && between.lum - eye.lum > 0.2) {
                    faceOK = false; weakest = "\(c) \(dark ? "dark" : "light") eye \(eye) body \(between)"
                }
            }
        }
        if !weakest.isEmpty { print("r17b pixels: \(weakest)") }
        check("r17b: no dark outline: the body just inside its edge is the body's light, every colour, light and dark", edgeOK)
        check("r17b: at 28 pt the eyes are dark on a lighter body, every colour, light and dark", faceOK)
    }
}
