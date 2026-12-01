import CoreGraphics
import Foundation

/// STAGE 4 of the teaching visuals, part 1: a cheap, pure layout checker for the model's SVG (no model, no files).
/// A picture with 2 or 3 panels or up to 22 text lines can have text on top of text, labels past the edge or text under the
/// size rule. The checker finds those before the picture is shown, so `TeachVisuals` can ask for ONE repair.
/// It estimates each text's box as 0.55 × font-size × characters wide and one font-size tall (the brief teaches the
/// same estimate, so the model plans with the numbers the checker uses).
enum SVGLayout {
    /// What a check found.
    struct Report: Equatable {
        /// One line each, written for the model ("label 'P2' at (40, 120) overlaps 'P1' at (52, 122)").
        var problems: [String] = []
        /// Text lines drawn (the labelled elements).
        var labels = 0
        /// Drawn shapes: rect, circle, ellipse, line, polyline, polygon, path (not the full-canvas background).
        var shapes = 0
        var viewBox: CGRect?
        var isClean: Bool { problems.isEmpty }
    }

    /// One line of text with its estimated box, in the picture's own units.
    struct TextBox: Equatable {
        var text: String
        var x: Double
        var y: Double
        var fontSize: Double
        var anchor: String
        var left: Double, right: Double, top: Double, bottom: Double
    }

    /// 0.55 × font-size per character.
    static let charWidth = 0.55
    /// Text may overlap another text by this many units before it counts (units; boxes are font-size tall).
    static let overlapMargin = 4.0
    /// How far a box may cross the edge before it counts.
    static let edgeMargin = 2.0
    /// The cap on the problem lines sent to the model.
    static let maxListed = 8

    /// The card's width in the chat panel, in points (measured from the offscreen chat snapshots: the 380 pt panel minus its padding).
    static let chatCardWidth = 354.0

    /// The least size text may show at in the chat card, in points (decided 2026-12: a picture is drawn on a 480-wide canvas, not widened).
    static let minDisplayedPoints = 12.0

    /// The smallest font size for a picture of this width: the size that shows at `minDisplayedPoints` in the chat card, rounded up
    /// (12 × width ÷ 354: 17 at 480, which shows at 12.5 pt). A wider picture needs a bigger font, so it never shows smaller text.
    static func minFontSize(viewBoxWidth: Double) -> Double { (minDisplayedPoints * viewBoxWidth / chatCardWidth).rounded(.up) }

    /// The tallest a still's card may be in the chat, in points (a tall picture stays whole and shrinks no more than this; the large view shows it bigger).
    /// The tallest planner canvas (480 × 588) is 434 pt at card width, so the cap never shrinks a planned picture.
    static let maxCardHeight = 440.0

    /// The size a picture of `aspect` (width ÷ height) takes in the chat card: the full card width, or less when it would pass `maxCardHeight`.
    static func cardSize(aspect: Double, width: Double = chatCardWidth) -> CGSize {
        let a = max(aspect, 0.05)
        let w = min(width, maxCardHeight * a)
        return CGSize(width: w, height: w / a)
    }

    /// The points a picture of `width` units is shown at when the chat card is `chatWidth` points wide.
    static func displayedSize(fontSize: Double, viewBoxWidth: Double, chatWidth: Double = chatCardWidth) -> Double {
        fontSize * chatWidth / max(viewBoxWidth, 1)
    }

    /// The points a font size shows at in the chat card for a whole canvas (width AND the height cap: a tall canvas can shrink to fit it).
    static func displayedSize(fontSize: Double, canvasWidth: Double, canvasHeight: Double) -> Double {
        let card = cardSize(aspect: canvasWidth / max(canvasHeight, 1))
        return fontSize * Double(card.width) / max(canvasWidth, 1)
    }

    // MARK: - Reading the SVG

    private struct Style {
        var fontSize = 16.0
        var anchor = "start"
        var dx = 0.0
        var dy = 0.0
        /// Under a rotate, scale, skew or matrix: the box can't be estimated, so the text is skipped.
        var skewed = false
        var hidden = false
    }

    private static let skippedContainers: Set<String> = ["defs", "marker", "clippath", "pattern", "mask", "symbol", "title", "desc", "metadata", "style", "script"]
    private static let shapeNames: Set<String> = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path"]

    private struct Frame {
        var rect: CGRect
    }

    private struct Scan {
        var texts: [TextBox] = []
        var frames: [Frame] = []
        var shapes = 0
    }

    /// Checks the picture. Never throws: an SVG that doesn't parse gives an empty, clean report (the cleaner already rejected those).
    static func check(_ svg: String) -> Report {
        guard let doc = try? XMLDocument(xmlString: svg, options: [.nodeLoadExternalEntitiesNever]), let root = doc.rootElement(),
              (root.localName ?? root.name ?? "").lowercased() == "svg" else { return Report() }
        var report = Report()
        report.viewBox = viewBox(of: root)
        var scan = Scan()
        var rootStyle = Style()
        apply(root, to: &rootStyle, isRoot: true)
        walk(root, style: rootStyle, scan: &scan, canvas: report.viewBox)
        report.labels = scan.texts.count
        report.shapes = scan.shapes

        var found: [String] = []
        let canvas = report.viewBox
        let minFont = canvas.map { minFontSize(viewBoxWidth: Double($0.width)) } ?? minFontSize(viewBoxWidth: Double(VisualPlan.canvasWidth))
        // Font size under the rule.
        for t in scan.texts where t.fontSize < minFont - 0.01 {
            found.append("text '\(shortened(t.text))' at (\(n(t.x)), \(n(t.y))) is font-size \(n(t.fontSize)); the smallest allowed is \(n(minFont))")
        }
        // Outside the picture.
        if let c = canvas {
            for t in scan.texts {
                if t.right > Double(c.maxX) + edgeMargin {
                    found.append("text '\(shortened(t.text))' at (\(n(t.x)), \(n(t.y))) runs past the right edge (it ends near x=\(n(t.right)); the edge is \(n(Double(c.maxX))))")
                }
                if t.left < Double(c.minX) - edgeMargin {
                    found.append("text '\(shortened(t.text))' at (\(n(t.x)), \(n(t.y))) runs past the left edge (it starts near x=\(n(t.left)))")
                }
                if t.bottom > Double(c.maxY) + edgeMargin {
                    found.append("text '\(shortened(t.text))' at (\(n(t.x)), \(n(t.y))) runs past the bottom edge (the edge is \(n(Double(c.maxY))))")
                }
                if t.top < Double(c.minY) - edgeMargin {
                    found.append("text '\(shortened(t.text))' at (\(n(t.x)), \(n(t.y))) runs past the top edge")
                }
            }
        }
        // Text wider than the box it sits in (the smallest rect that holds the text's centre; never the whole picture).
        for t in scan.texts {
            let centre = CGPoint(x: (t.left + t.right) / 2, y: (t.top + t.bottom) / 2)
            let holders = scan.frames.filter { f in
                f.rect.contains(centre) && (canvas.map { f.rect.width < $0.width * 0.9 || f.rect.height < $0.height * 0.9 } ?? true)
            }
            guard let box = holders.min(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) else { continue }
            if t.left < Double(box.rect.minX) - edgeMargin || t.right > Double(box.rect.maxX) + edgeMargin {
                found.append("text '\(shortened(t.text))' at (\(n(t.x)), \(n(t.y))) needs about \(n(t.right - t.left)) wide but its box is \(n(Double(box.rect.width))) wide")
            }
        }
        // Text on text: the boxes cross by more than the margin in both directions.
        for i in 0..<scan.texts.count {
            for j in (i + 1)..<max(scan.texts.count, i + 1) {
                let a = scan.texts[i], b = scan.texts[j]
                let ox = min(a.right, b.right) - max(a.left, b.left)
                let oy = min(a.bottom, b.bottom) - max(a.top, b.top)
                guard ox > overlapMargin, oy > max(overlapMargin * 0.75, 0.2 * min(a.fontSize, b.fontSize)) else { continue }
                found.append("label '\(shortened(a.text))' at (\(n(a.x)), \(n(a.y))) overlaps '\(shortened(b.text))' at (\(n(b.x)), \(n(b.y)))")
            }
        }
        report.problems = found
        return report
    }

    /// The problem lines for the repair call: at most `maxListed`, then a count of the rest.
    static func listed(_ problems: [String]) -> String {
        var lines = problems.prefix(maxListed).map { "- " + $0 }
        if problems.count > maxListed { lines.append("- … and \(problems.count - maxListed) more of the same kind") }
        return lines.joined(separator: "\n")
    }

    /// Which of two pictures to keep after a repair: the repair only when it has strictly fewer problems.
    static func better(first: Report, repaired: Report?) -> Bool {
        guard let repaired else { return false }
        return repaired.problems.count < first.problems.count
    }

    // MARK: - The walk

    private static func walk(_ element: XMLElement, style: Style, scan: inout Scan, canvas: CGRect?) {
        for child in element.children ?? [] {
            guard let e = child as? XMLElement else { continue }
            let name = (e.localName ?? e.name ?? "").lowercased()
            if skippedContainers.contains(name) { continue }
            var s = style
            apply(e, to: &s, isRoot: false)
            if s.hidden { continue }
            switch name {
            case "text":
                collect(text: e, style: s, into: &scan)
            case "g", "a", "svg", "switch":
                walk(e, style: s, scan: &scan, canvas: canvas)
            default:
                if shapeNames.contains(name) {
                    if name == "rect", !s.skewed, let w = number(e.attribute(forName: "width")?.stringValue), let h = number(e.attribute(forName: "height")?.stringValue),
                       w > 0, h > 0 {
                        let x = (number(e.attribute(forName: "x")?.stringValue) ?? 0) + s.dx
                        let y = (number(e.attribute(forName: "y")?.stringValue) ?? 0) + s.dy
                        scan.frames.append(Frame(rect: CGRect(x: x, y: y, width: w, height: h)))
                        // The full-canvas background is not a drawn shape.
                        if let c = canvas, w >= Double(c.width) * 0.98, h >= Double(c.height) * 0.98 { continue }
                    }
                    scan.shapes += 1
                }
            }
        }
    }

    /// Reads the presentation attributes (and the style="…" attribute) that change the text box.
    private static func apply(_ e: XMLElement, to s: inout Style, isRoot: Bool) {
        var props: [String: String] = [:]
        for name in ["font-size", "text-anchor", "display", "visibility"] {
            if let v = e.attribute(forName: name)?.stringValue { props[name] = v }
        }
        if let css = e.attribute(forName: "style")?.stringValue {
            for decl in css.split(separator: ";") {
                let kv = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 { props[kv[0].lowercased()] = kv[1] }
            }
        }
        if let v = props["font-size"], let size = number(v) { s.fontSize = size }
        if let v = props["text-anchor"]?.lowercased(), ["start", "middle", "end"].contains(v) { s.anchor = v }
        if props["display"]?.lowercased() == "none" || props["visibility"]?.lowercased() == "hidden" { s.hidden = true }
        if !isRoot, let t = e.attribute(forName: "transform")?.stringValue {
            let calls = matches(#"([A-Za-z]+)\s*\(([^)]*)\)"#, in: t)
            for call in calls {
                let args = call.1.split(whereSeparator: { " ,".contains($0) }).compactMap { Double($0) }
                if call.0.lowercased() == "translate", !args.isEmpty {
                    s.dx += args[0]
                    s.dy += args.count > 1 ? args[1] : 0
                } else {
                    s.skewed = true
                }
            }
        }
    }

    private static func collect(text: XMLElement, style: Style, into scan: inout Scan) {
        var x = (firstNumber(text.attribute(forName: "x")?.stringValue) ?? 0)
        var y = (firstNumber(text.attribute(forName: "y")?.stringValue) ?? 0)
        if let dy = text.attribute(forName: "dy")?.stringValue, let d = length(dy, em: style.fontSize) { y += d }
        var buffer = ""
        var runStyle = style
        var runX = x, runY = y

        func flush() {
            let collapsed = buffer.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            buffer = ""
            guard !collapsed.isEmpty, !style.skewed else { return }
            let w = charWidth * runStyle.fontSize * Double(collapsed.unicodeScalars.count)
            let ax = runX + style.dx, ay = runY + style.dy
            let left: Double
            switch runStyle.anchor {
            case "middle": left = ax - w / 2
            case "end": left = ax - w
            default: left = ax
            }
            scan.texts.append(TextBox(text: collapsed, x: ax, y: ay, fontSize: runStyle.fontSize, anchor: runStyle.anchor,
                                      left: left, right: left + w, top: ay - 0.8 * runStyle.fontSize, bottom: ay + 0.2 * runStyle.fontSize))
        }

        func walkText(_ node: XMLElement, _ st: Style) {
            for child in node.children ?? [] {
                if child.kind == .text {
                    if buffer.isEmpty { runStyle = st; runX = x; runY = y }
                    buffer += child.stringValue ?? ""
                } else if let e = child as? XMLElement, (e.localName ?? e.name ?? "").lowercased() == "tspan" {
                    var inner = st
                    apply(e, to: &inner, isRoot: true)
                    if inner.hidden { continue }
                    let nx = firstNumber(e.attribute(forName: "x")?.stringValue)
                    let ny = firstNumber(e.attribute(forName: "y")?.stringValue)
                    let dyv = length(e.attribute(forName: "dy")?.stringValue ?? "", em: inner.fontSize)
                    if nx != nil || ny != nil || dyv != nil {
                        flush()
                        if let nx { x = nx }
                        if let ny { y = ny }
                        if let dyv { y += dyv }
                    }
                    walkText(e, inner)
                }
            }
        }
        walkText(text, style)
        flush()
    }

    // MARK: - Small helpers

    private static func viewBox(of root: XMLElement) -> CGRect? {
        guard let v = root.attribute(forName: "viewBox")?.stringValue else { return nil }
        let nums = v.split(whereSeparator: { " ,".contains($0) }).compactMap { Double($0) }
        guard nums.count == 4, nums[2] > 0, nums[3] > 0 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
    }

    /// A number such as "18", "18px" or "-4.5" (nil for "1em", "50%" and words).
    private static func number(_ s: String?) -> Double? {
        guard var t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.hasSuffix("px") { t.removeLast(2) }
        return Double(t)
    }

    private static func firstNumber(_ s: String?) -> Double? {
        s?.split(whereSeparator: { " ,".contains($0) }).first.flatMap { number(String($0)) }
    }

    /// A length in units; "1.2em" counts as 1.2 × font size.
    private static func length(_ s: String?, em: Double) -> Double? {
        guard let t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.hasSuffix("em"), let v = Double(t.dropLast(2)) { return v * em }
        return firstNumber(t)
    }

    private static func matches(_ pattern: String, in text: String) -> [(String, String)] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2)))
        }
    }

    private static func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.0f", v) }

    private static func shortened(_ s: String) -> String { s.count > 28 ? String(s.prefix(27)) + "…" : s }
}

// MARK: - Part 2: the interactive graph (the app's own graph card, fed by a small checked JSON spec)

/// The model returns the app's own `<graph>` JSON (`GraphSpec`: expressions in x, sliders, points, areas). Merlin draws it with
/// `GraphView`: native, no web view, no network, and every formula goes through `MathExpr` (a hand-written parser), never
/// through JavaScript or NSExpression. This enum only decides whether a spec is worth saving.
enum TeachGraph {
    /// The sidecar next to a still's file: "5.svg" → "5.graph.json".
    static func specURL(forSVG svg: URL) -> URL {
        svg.deletingPathExtension().appendingPathExtension("graph").appendingPathExtension("json")
    }

    /// The JSON object in a reply (a ```json fence, a bare fence, or the outermost braces).
    static func extractJSON(_ reply: String) -> String? {
        if let fenced = TeachVisuals.fencedBlock(reply, language: "json"), fenced.hasPrefix("{") || fenced.hasPrefix("<graph") {
            return strip(fenced)
        }
        guard let a = reply.firstIndex(of: "{"), let b = reply.lastIndex(of: "}"), a < b else { return nil }
        return strip(String(reply[a...b]))
    }

    private static func strip(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("<graph>") { t = String(t.dropFirst(7)) }
        if t.hasSuffix("</graph>") { t = String(t.dropLast(8)) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Verdict: Equatable {
        var ok: Bool
        var reasons: [String]
    }

    /// A spec is kept only when it parses, has no skipped parts, has at least one slider and one plot, draws a finite curve at the
    /// slider's smallest, default and largest value, and the slider really moves something.
    static func validate(_ source: String) -> Verdict {
        guard source.utf8.count <= 20_000 else { return Verdict(ok: false, reasons: ["spec is larger than 20 KB"]) }
        guard let spec = GraphSpec.parse(source) else { return Verdict(ok: false, reasons: ["not usable JSON"]) }
        var reasons: [String] = spec.problems.map { "skipped part: \($0)" }
        if spec.sliders.isEmpty { reasons.append("no slider") }
        if spec.plots.isEmpty { reasons.append("no plot") }
        guard !spec.sliders.isEmpty, !spec.plots.isEmpty else { return Verdict(ok: false, reasons: reasons) }
        let size = CGSize(width: 480, height: 300)
        let base = spec.initialValues
        var movedSomething = false
        for slider in spec.sliders {
            var shapes: [[CGPoint]] = []
            for value in [slider.min, slider.value, slider.max] {
                var values = base
                values[slider.name] = value
                let scene = GraphScene.build(spec, values: values, plotSize: size)
                let points = scene.curves.flatMap { $0.segments }
                if points.isEmpty || points.contains(where: { $0.count < 2 }) {
                    reasons.append("slider '\(slider.name)' = \(value) draws no curve")
                }
                if points.joined().contains(where: { !$0.x.isFinite || !$0.y.isFinite }) {
                    reasons.append("slider '\(slider.name)' = \(value) gives a value that is not a number")
                }
                shapes.append(Array(points.joined()) + scene.dots.map(\.at) + scene.regions.flatMap(\.polygon))
            }
            if let lo = shapes.first, let hi = shapes.last, lo != hi { movedSomething = true }
        }
        if !movedSomething { reasons.append("the sliders change nothing that is drawn") }
        return Verdict(ok: reasons.isEmpty, reasons: reasons)
    }

    /// The still saved beside the spec (so the file the chat names, "<n>.svg", always exists, and Save as PNG has something).
    static func fallbackSVG(title: String, caption: String?) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let t = esc(String(title.prefix(34))) // 22 units × 0.55 per character: 34 characters are 411 of the 432 free
        let c = caption.map { "<text x=\"24\" y=\"88\" fill=\"#A0A7B4\" font-size=\"17\">\(esc(String($0.prefix(44))))</text>" } ?? ""
        return """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 480 270" role="img" aria-labelledby="v-title" font-family="-apple-system, 'Helvetica Neue', Helvetica, Arial, sans-serif">\
        <title id="v-title">\(t)</title><rect width="480" height="270" fill="#17181B"/>\
        <text x="24" y="52" fill="#FFFFFF" font-size="22" font-weight="600">\(t)</text>\(c)\
        <text x="24" y="246" fill="#A0A7B4" font-size="17">Open it in Merlin to drag the slider.</text></svg>
        """
    }
}
