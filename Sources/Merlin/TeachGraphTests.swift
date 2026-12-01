import Foundation

extension FeatureTests {
    /// Stage 4 of the teaching visuals: the panel rule, the richer still brief, the layout checker (`SVGLayout`), the one-repair
    /// flow with a fake model, and the interactive graph spec check (`TeachGraph`). Never calls Claude.
    static func teachGraphChecks(_ check: (String, Bool) -> Void) {
        // MARK: The checker, on hand-made SVGs
        func svg(_ body: String, w: Int = 480, h: Int = 270) -> String {
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(w) \(h)\"><rect width=\"\(w)\" height=\"\(h)\" fill=\"#17181B\"/>\(body)</svg>"
        }
        func text(_ s: String, x: Int, y: Int, size: Int = 18, anchor: String? = nil) -> String {
            "<text x=\"\(x)\" y=\"\(y)\" font-size=\"\(size)\"\(anchor.map { " text-anchor=\"\($0)\"" } ?? "")>\(s)</text>"
        }
        let clean = SVGLayout.check(svg(text("Demand rises, price rises", x: 32, y: 44, size: 22)
            + "<rect x=\"32\" y=\"100\" width=\"200\" height=\"60\"/>" + text("Higher demand", x: 132, y: 136, anchor: "middle")
            + text("P₁", x: 400, y: 200) + text("P₂", x: 400, y: 240)))
        check("layout check: a clean picture has no problems; labels and shapes are counted (the background rect is not a shape)",
              clean.isClean && clean.labels == 4 && clean.shapes == 1 && clean.viewBox == CGRect(x: 0, y: 0, width: 480, height: 270))
        let overlap = SVGLayout.check(svg(text("P1", x: 40, y: 120) + text("P2", x: 44, y: 124)))
        check("layout check: two labels on top of each other are flagged, naming both and the place",
              overlap.problems.count == 1 && overlap.problems[0].contains("'P1' at (40, 120)") && overlap.problems[0].contains("'P2'")
              && overlap.problems[0].contains("overlaps"))
        let touching = SVGLayout.check(svg(text("First line", x: 40, y: 100) + text("Second line", x: 40, y: 122)
            + text("Left", x: 40, y: 200) + text("Right", x: 140, y: 200)))
        check("layout check: lines 22 apart and labels side by side are fine", touching.isClean)
        let past = SVGLayout.check(svg(text("Quantity demanded", x: 440, y: 250)))
        check("layout check: text past the right edge is flagged", past.problems.count == 1 && past.problems[0].contains("'Quantity demanded'")
              && past.problems[0].contains("right edge"))
        let left = SVGLayout.check(svg(text("Quantity demanded", x: 30, y: 200, anchor: "end")))
        check("layout check: text-anchor end runs past the left edge, and middle is measured from its centre",
              left.problems.count == 1 && left.problems[0].contains("left edge")
              && SVGLayout.check(svg(text("Quantity demanded", x: 240, y: 200, anchor: "middle"))).isClean
              && !SVGLayout.check(svg(text("Quantity demanded", x: 30, y: 200, anchor: "middle"))).isClean
              && SVGLayout.check(svg(text("Quantity demanded", x: 470, y: 200, anchor: "end"))).isClean)
        let bottom = SVGLayout.check(svg(text("Footer", x: 40, y: 276)))
        check("layout check: text below the canvas is flagged", bottom.problems.count == 1 && bottom.problems[0].contains("bottom edge"))
        let small = SVGLayout.check(svg(text("tiny", x: 40, y: 100, size: 12)))
        check("layout check: font-size under 17 (12 pt at the 354 pt card, 480 wide) is flagged; the rule follows the viewBox width",
              small.problems.count == 1 && small.problems[0].contains("font-size 12") && small.problems[0].contains("smallest allowed is 17")
              && SVGLayout.minFontSize(viewBoxWidth: 480) == 17 && SVGLayout.minFontSize(viewBoxWidth: 640) == 22 && SVGLayout.minFontSize(viewBoxWidth: 960) == 33
              && SVGLayout.check(svg(text("seventeen", x: 40, y: 100, size: 17), w: 480, h: 420)).isClean
              && !SVGLayout.check(svg(text("sixteen", x: 40, y: 100, size: 16), w: 480, h: 420)).isClean
              && !SVGLayout.check(svg(text("seventeen", x: 40, y: 100, size: 17), w: 960, h: 400)).isClean)
        check("layout check: the chat card is 354 pt wide, so 17 in a 480-wide picture shows at 12.5 pt (16 only 11.8); a wider picture shrinks it",
              abs(SVGLayout.displayedSize(fontSize: 17, viewBoxWidth: 480) - 12.54) < 0.01
              && SVGLayout.displayedSize(fontSize: 16, viewBoxWidth: 480) < 12
              && abs(SVGLayout.displayedSize(fontSize: 24, viewBoxWidth: 640) - 13.28) < 0.01
              && abs(SVGLayout.displayedSize(fontSize: 24, viewBoxWidth: 960, chatWidth: 520) - 13) < 0.01
              && SVGLayout.displayedSize(fontSize: 17, viewBoxWidth: 960) < 7)
        let inherited = SVGLayout.check(svg("<g font-size=\"14\" text-anchor=\"middle\">" + "<text x=\"240\" y=\"100\">inherited</text></g>"
            + "<text x=\"100\" y=\"200\" style=\"font-size:20px\">styled</text>"))
        check("layout check: font-size and text-anchor are inherited from a group, and a style attribute counts",
              inherited.problems.count == 1 && inherited.problems[0].contains("font-size 14") && inherited.labels == 2)
        let tspans = SVGLayout.check(svg("<text x=\"40\" y=\"100\" font-size=\"18\">Line one<tspan x=\"40\" dy=\"22\">Line two</tspan></text>"))
        let tight = SVGLayout.check(svg("<text x=\"40\" y=\"100\" font-size=\"18\">Line one<tspan x=\"40\" dy=\"8\">Line two</tspan></text>"))
        check("layout check: tspan lines are separate lines (22 apart is fine, 8 apart overlaps)", tspans.isClean && tspans.labels == 2
              && tight.problems.count == 1 && tight.problems[0].contains("overlaps"))
        let moved = SVGLayout.check(svg("<g transform=\"translate(300, 0)\">" + text("Quantity demanded", x: 300, y: 100) + "</g>"))
        check("layout check: a translate on a group moves the text box (and a rotated text is skipped, not guessed)",
              moved.problems.count == 1 && moved.problems[0].contains("right edge")
              && SVGLayout.check(svg("<g transform=\"rotate(-90 20 180)\">" + text("Price level goes here", x: 20, y: 180) + "</g>")).isClean)
        check("layout check: text inside defs, markers and title is not drawn text",
              SVGLayout.check(svg("<defs><marker id=\"m\"><text x=\"0\" y=\"0\">hidden one</text></marker></defs><title>A title</title>"
                  + text("Shown", x: 40, y: 100))).labels == 1)
        let boxed = SVGLayout.check(svg("<rect x=\"232\" y=\"100\" width=\"100\" height=\"50\"/>" + text("Equilibrium quantity", x: 282, y: 132, anchor: "middle")))
        check("layout check: a label wider than the box that holds it is flagged", boxed.problems.count == 1 && boxed.problems[0].contains("its box is 100 wide"))
        check("layout check: a label that fits its box, and the whole-canvas background, are not flagged",
              SVGLayout.check(svg("<rect x=\"232\" y=\"100\" width=\"220\" height=\"50\"/>" + text("Equilibrium quantity", x: 342, y: 132, anchor: "middle"))).isClean)
        let many = SVGLayout.check(svg((0..<12).map { text("Label \($0)", x: 40, y: 100) }.joined()))
        check("layout check: the list for the repair call is capped", many.problems.count > SVGLayout.maxListed
              && SVGLayout.listed(many.problems).components(separatedBy: "\n").count == SVGLayout.maxListed + 1
              && SVGLayout.listed(many.problems).contains("more of the same kind"))
        check("layout check: a repair is kept only when it has strictly fewer problems",
              SVGLayout.better(first: overlap, repaired: clean) && !SVGLayout.better(first: overlap, repaired: overlap)
              && !SVGLayout.better(first: overlap, repaired: SVGLayout.check(svg(text("P1", x: 40, y: 120) + text("P2", x: 44, y: 124) + text("P3", x: 46, y: 126))))
              && !SVGLayout.better(first: overlap, repaired: nil))
        let skeleton = TeachVisuals.extractSVG("```svg\n" + (TeachVisuals.fencedBlock(TeachBriefs.diagram, language: "svg") ?? "") + "\n```") ?? ""
        let skeletonReport = SVGLayout.check(skeleton)
        check("layout check: the brief's own example picture has no problems (the checker and the brief agree)",
              !skeleton.isEmpty && skeletonReport.isClean && skeletonReport.labels == 5 && skeletonReport.viewBox == CGRect(x: 0, y: 0, width: 480, height: 270))

        // MARK: The panel rule (pure)
        func panels(_ form: VisualForm, _ q: String, _ a: String, steps: Bool = false, medium: VisualPlan.Medium = .diagram) -> Int {
            TeachPlanner.panelCount(form: form, medium: medium, stepByStep: steps, question: q, answer: a)
        }
        let econShift = "When demand rises, the demand curve shifts right. The price rises to a new equilibrium."
        let econStatic = "Consumer surplus is the gap between what buyers would pay and what they pay."
        check("panels: economics gets before / after panels for a shift or a change, one figure for a static idea",
              panels(.economics, "What happens when demand rises?", econShift) == 2 && panels(.economics, "What is consumer surplus?", econStatic) == 1)
        check("panels: a comparison is two panels, or three when the answer names three things",
              panels(.comparison, "Mitosis vs meiosis?", "Mitosis makes two identical cells, whereas meiosis makes four different ones.") == 2
              && panels(.comparison, "What are the three types of rock?", "There are three types of rock: igneous, sedimentary and metamorphic, which differ in how they form.") == 3)
        check("panels: a physics set-up whose answer ends in a graph is set-up + graph; a plain set-up is one figure",
              panels(.physicsSetup, "Why does it speed up?", "The resultant force is 20 N, so a = 5 m/s². The velocity-time graph is a straight line.") == 2
              && panels(.physicsSetup, "What forces act on a block?", "Its weight pulls down and the normal force pushes up, so the resultant is zero.") == 1)
        check("panels: a quadratic with three root cases is three rows, a contrast of opening directions two panels, a single curve one",
              panels(.functionGraph, "How many roots?", "The discriminant decides: two real roots when it is positive, one repeated root when it is zero, and no real roots when it is negative.") == 3
              && panels(.functionGraph, "What does a do?", "If a > 0 the parabola opens upwards, and if a < 0 it opens downwards.") == 2
              && panels(.functionGraph, "Where is the turning point?", "The turning point of y = x² − 4x + 3 is (2, −1).") == 1)
        check("panels: steps become three rows only for a long enough process; before / after cause and effect is two",
              panels(.processFlow, "How does it work?", "First the cell copies its DNA. Then the copy is checked for errors. Finally the cell splits in two, and each half keeps one copy.", steps: true) == 3
              && panels(.processFlow, "How does it work?", "First copy, then check.", steps: true) == 1
              && panels(.processFlow, "How does it work?", "First the cell copies its DNA. Then the copy is checked. Finally the cell splits in two, each half keeping a copy.", steps: false) == 1
              && panels(.causeEffect, "What did the tax do?", "Before the tax, prices were stable. After the tax, firms raised prices and sales fell.") == 2)
        check("panels: a cycle, a timeline, a tree, algebra and a video are always one",
              panels(.cycle, "Cell cycle?", econShift) == 1 && panels(.timeline, "When?", econShift) == 1 && panels(.hierarchy, "Types?", econShift) == 1
              && panels(.algebraSteps, "Solve", econShift, steps: true) == 1 && panels(.economics, "Shift?", econShift, medium: .video) == 1)
        check("panels: data chart compared with another group is two panels",
              panels(.dataChart, "How did scores change?", "Scores in 2023 were 62 compared with 71 in 2024.") == 2 && panels(.dataChart, "Mean?", "The mean score was 62.") == 1)
        func canvas(_ form: VisualForm, _ panelCount: Int) -> Int { VisualPlan(form: form, medium: .diagram, focus: "", panels: panelCount).canvasHeight }
        check("panels: the canvas is 480 wide and grows only in height: 270 one figure, 360 a rich figure or a comparison's two columns, 496 two stacked panels, 588 three rows",
              canvas(.functionGraph, 1) == 270 && canvas(.algebraSteps, 1) == 270 && canvas(.cycle, 1) == 360 && canvas(.physicsSetup, 1) == 360
              && canvas(.comparison, 2) == 360 && canvas(.economics, 2) == 496 && canvas(.processFlow, 3) == 588 && canvas(.comparison, 3) == 588)

        // MARK: The brief and the form section
        let brief = TeachBriefs.diagram
        check("brief: it allows panels, up to 22 text lines in all, and keeps one figure at 9 text lines",
              brief.contains("2–3 panels") && brief.contains("up to 22 text lines") && brief.contains("at most 9 text lines")
              && brief.contains("never more than the one idea needs") && brief.contains("the CANVAS line"))
        check("brief: it states the text rule (12 pt at the 354 pt card: font-size ≥ 17, never below 17, 0.55 per character), width 480, no transforms, and that Merlin measures",
              brief.contains("font-size ≥ 17") && brief.contains("NEVER below 17") && brief.contains("0.55 × font-size") && !brief.contains("640")
              && brief.contains("Width is always 480") && brief.contains("viewBox=\"0 0 480 270\"") && brief.contains("no transform attribute") && brief.contains("Merlin measures every text"))
        let two = TeachBriefs.formSection(VisualPlan(form: .economics, medium: .diagram, focus: "demand shifts right", panels: 2))
        let three = TeachBriefs.formSection(VisualPlan(form: .processFlow, medium: .diagram, focus: "x", stepByStep: true, panels: 3))
        let rich = TeachBriefs.formSection(VisualPlan(form: .physicsSetup, medium: .diagram, focus: "x"))
        let one = TeachBriefs.formSection(VisualPlan(form: .cycle, medium: .diagram, focus: "x"))
        let cols = TeachBriefs.formSection(VisualPlan(form: .comparison, medium: .diagram, focus: "x", panels: 2))
        check("form section: each panel count names its canvas and panel coordinates (the plan's table) and its text-line limit",
              two.contains("viewBox=\"0 0 480 496\"") && two.contains("x 24–456, y 52–252") && two.contains("y 272–472") && two.contains("Two panels stacked")
              && two.contains("Up to 20 text lines") && two.contains("PANELS: Panel 1 \"Before\"")
              && cols.contains("viewBox=\"0 0 480 360\"") && cols.contains("x 24–232, y 52–336") && cols.contains("x 248–456") && cols.contains("Up to 14 text lines")
              && three.contains("viewBox=\"0 0 480 588\"") && three.contains("row 3 x 24–456, y 404–564") && three.contains("Up to 22 text lines")
              && rich.contains("viewBox=\"0 0 480 360\"") && rich.contains("at most 18 text lines") && rich.contains("Font sizes stay 17 or more")
              && one.contains("viewBox=\"0 0 480 360\"") && !TeachBriefs.formSection(VisualPlan(form: .functionGraph, medium: .diagram, focus: "x")).contains("PANELS")
              && TeachBriefs.formSection(VisualPlan(form: .functionGraph, medium: .diagram, focus: "x")).contains("viewBox=\"0 0 480 270\"")
              && TeachBriefs.formSection(VisualPlan(form: .functionGraph, medium: .diagram, focus: "x")).contains("at most 9 text lines")
              && !TeachBriefs.formSection(VisualPlan(form: .economics, medium: .video, focus: "x")).contains("CANVAS"))
        check("form section: economics before / after and a physics set-up + graph describe both panels",
              VisualForm.economics.panelGuidance(2).contains("Before") && VisualForm.economics.panelGuidance(2).contains("After")
              && VisualForm.physicsSetup.panelGuidance(2).contains("Graph") && VisualForm.comparison.panelGuidance(3).contains("three")
              && VisualForm.allCases.allSatisfy { $0.panelGuidance(2).count > 40 && $0.panelGuidance(3).count > 40 })
        check("brief: the diagram brief's fix request lists the problems, asks for one full svg block and never smaller text",
              TeachBriefs.diagramFix(problems: ["label 'P2' at (40, 120) overlaps 'P1'"]).contains("- label 'P2' at (40, 120) overlaps 'P1'")
              && TeachBriefs.diagramFix(problems: ["x"]).contains("```svg") && TeachBriefs.diagramFix(problems: ["x"]).contains("smaller than 17"))

        // MARK: The repair flow with a fake model
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("merlin-graph-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let savedRun = TeachVisuals.claudeRun, savedTrace = TeachVisuals.diagramTrace
        defer { TeachVisuals.claudeRun = savedRun; TeachVisuals.diagramTrace = savedTrace }
        func fenced(_ s: String) -> String { "```svg\n" + s + "\n```" }
        let bad = svg("<title>first</title>" + text("P1", x: 40, y: 120) + text("P2", x: 44, y: 124) + text("Quantity demanded", x: 400, y: 240))
        let good = svg("<title>second</title>" + text("P1", x: 40, y: 120) + text("P2", x: 40, y: 160) + text("Quantity demanded", x: 240, y: 240))
        let worse = svg("<title>worse</title>" + text("P1", x: 40, y: 120) + text("P2", x: 44, y: 124) + text("P3", x: 46, y: 126) + text("Quantity demanded", x: 400, y: 240))
        let same = svg("<title>same</title>" + text("P1", x: 40, y: 120) + text("P2", x: 44, y: 124) + text("Quantity demanded", x: 400, y: 240))
        var prompts: [String] = []
        var systems: [String] = []
        var trace: [String] = []
        TeachVisuals.diagramTrace = { trace.append($0) }
        func make(_ replies: [Result<ClaudeOneShot.Reply, ClaudeOneShot.Failure>], plan: VisualPlan? = nil) -> (Result<String, TeachVisuals.Failure>?, [TeachVisuals.Stage], String) {
            var queue = replies
            prompts = []; systems = []; trace = []
            TeachVisuals.claudeRun = { prompt, system, _, done in
                prompts.append(prompt); systems.append(system)
                done(queue.isEmpty ? fakeReply("```svg\n<svg/>\n```") : queue.removeFirst())
            }
            var result: Result<String, TeachVisuals.Failure>?
            var stages: [TeachVisuals.Stage] = []
            let chat = UUID()
            TeachVisuals.make(.init(kind: .diagram, chat: chat, library: dir, selection: "s", question: "Why?", answer: "Because.", plan: plan),
                              stage: { stages.append($0) }) { result = $0 }
            pump(5) { result != nil }
            var saved = ""
            if case .success(let file)? = result {
                saved = (try? String(contentsOf: TeachVisuals.folder(chat: chat, library: dir).appendingPathComponent(file), encoding: .utf8)) ?? ""
            }
            return (result, stages, saved)
        }
        let (r1, s1, saved1) = make([fakeReply(fenced(bad)), fakeReply(fenced(good))])
        check("repair: the first picture has problems, the second is clean → the second is saved (two calls, the repair stage shown)",
              r1 == .success("1.svg") && saved1.contains("second") && prompts.count == 2 && s1 == [.writingDiagram, .repairingDiagram]
              && prompts[1].contains("Your SVG:") && prompts[1].contains("overlaps") && prompts[1].contains("right edge") && prompts[1].contains("'P2' at (44, 124)")
              && systems[1] == TeachBriefs.diagram && TeachVisuals.Stage.repairingDiagram.text == "Tidying the layout…"
              && trace.contains(where: { $0.hasPrefix("first picture: 3 labels") }) && trace.contains("kept: the repair"))
        let (r2, _, saved2) = make([fakeReply(fenced(bad)), fakeReply(fenced(worse))])
        check("repair: a worse second picture is dropped, the first stays (still only two calls)", r2 == .success("1.svg") && saved2.contains("first") && prompts.count == 2)
        let (r3, _, saved3) = make([fakeReply(fenced(bad)), fakeReply(fenced(same))])
        check("repair: an equal second picture is dropped, the first stays", r3 == .success("1.svg") && saved3.contains("first") && prompts.count == 2)
        let (r4, s4, saved4) = make([fakeReply(fenced(good))])
        check("repair: a clean first picture is one call and no repair stage", r4 == .success("1.svg") && saved4.contains("second") && prompts.count == 1 && s4 == [.writingDiagram])
        let (r5, _, saved5) = make([fakeReply(fenced(bad)), .failure(.timedOut)])
        check("repair: when the repair call fails, the first picture is kept and the job still succeeds", r5 == .success("1.svg") && saved5.contains("first") && prompts.count == 2)
        let (r6, _, saved6) = make([fakeReply(fenced(bad)), fakeReply("sorry, I cannot")])
        check("repair: a repair reply that is not an SVG keeps the first picture", r6 == .success("1.svg") && saved6.contains("first") && prompts.count == 2)
        let (r7, _, _) = make([fakeReply(fenced(bad)), fakeReply(fenced(bad)), fakeReply(fenced(good))])
        check("repair: never more than one repair call, however bad the pictures are", r7 == .success("1.svg") && prompts.count == 2)

        // MARK: The interactive graph spec
        let quadratic = """
        {"title":"y = a(x − h)² + k","x":{"min":-6,"max":6},"y":{"min":-5,"max":10},"sliders":[{"name":"a","min":-2,"max":2,"value":1},{"name":"h","min":-4,"max":4,"value":1}],"plots":[{"name":"f","y":"a*(x-h)^2-2","label":"f(x)"}],"points":[{"label":"vertex","x":"h","y":"-2","guides":true}],"caption":"Drag h to move the vertex."}
        """
        let supply = """
        {"title":"Supply and demand","x":{"label":"Quantity","min":0,"max":10,"numbers":false},"y":{"label":"Price","min":0,"max":10,"numbers":false},"sliders":[{"name":"shift","label":"Demand shift","min":-2,"max":2,"value":0}],"plots":[{"name":"D","y":"8-0.7*x+shift","label":"D","color":"blue"},{"name":"S","y":"1+0.6*x","label":"S","color":"orange"}],"points":[{"name":"E","intersect":["D","S"],"label":"E","guides":["Q*","P*"]}]}
        """
        check("graph spec: a parabola with sliders and a supply-and-demand shift both pass", TeachGraph.validate(quadratic).ok && TeachGraph.validate(supply).ok)
        check("graph spec: malformed JSON, no slider, no plot and a slider that changes nothing are rejected",
              !TeachGraph.validate("{not json").ok
              && TeachGraph.validate("{\"x\":{\"min\":-5,\"max\":5},\"plots\":[{\"y\":\"x^2\"}]}").reasons.contains("no slider")
              && TeachGraph.validate("{\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":2,\"value\":1}],\"plots\":[]}").reasons.contains("no plot")
              && TeachGraph.validate("{\"x\":{\"min\":-5,\"max\":5},\"y\":{\"min\":-5,\"max\":25},\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":2,\"value\":1}],\"plots\":[{\"y\":\"x^2\"}]}")
                .reasons.contains("the sliders change nothing that is drawn"))
        check("graph spec: a formula that draws nothing, a skipped part or an unknown function are rejected",
              !TeachGraph.validate("{\"x\":{\"min\":1,\"max\":5},\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":2,\"value\":1}],\"plots\":[{\"y\":\"ln(0-x)*a\"}]}").ok
              && !TeachGraph.validate("{\"x\":{\"min\":-5,\"max\":5},\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":2,\"value\":1}],\"plots\":[{\"y\":\"system(a)\"}]}").ok
              && !TeachGraph.validate(String(repeating: "x", count: 30_000)).ok)
        // The slider really moves the curve: y = a·x reaches twice as high at a = 2 as at a = 1.
        if let spec = GraphSpec.parse("{\"x\":{\"min\":0,\"max\":5},\"y\":{\"min\":0,\"max\":30},\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":4,\"value\":1}],\"plots\":[{\"name\":\"f\",\"y\":\"a*x\"}]}") {
            func top(_ a: Double) -> Double {
                GraphScene.build(spec, values: ["a": a], plotSize: CGSize(width: 480, height: 300)).curves.flatMap { $0.segments.flatMap { $0 } }.map { Double($0.y) }.max() ?? -1
            }
            check("graph spec: the slider maps to the curve (a = 1 reaches 5, a = 2 reaches 10, a = 4 reaches 20)",
                  abs(top(1) - 5) < 0.05 && abs(top(2) - 10) < 0.05 && abs(top(4) - 20) < 0.05)
        } else { check("graph spec: the slider maps to the curve", false) }
        check("graph spec: the JSON is found in a fenced reply, a bare reply and a <graph> tag",
              TeachGraph.extractJSON("```json\n{\"a\":1}\n```") == "{\"a\":1}" && TeachGraph.extractJSON("Here: {\"a\":1} done") == "{\"a\":1}"
              && TeachGraph.extractJSON("```json\n<graph>{\"a\":1}</graph>\n```") == "{\"a\":1}" && TeachGraph.extractJSON("no json at all") == nil)
        check("graph spec: the sidecar is named beside the still", TeachGraph.specURL(forSVG: URL(fileURLWithPath: "/v/12.svg")).lastPathComponent == "12.graph.json"
              && TeachVisuals.Kind(fileName: "12.svg") == .diagram)
        let fallback = TeachGraph.fallbackSVG(title: "Parabola <a> & b", caption: "Drag h")
        check("graph spec: the fallback still passes the cleaner and the layout check",
              TeachVisuals.sanitizeSVG(fallback) != nil && SVGLayout.check(fallback).isClean && fallback.contains("&lt;a&gt; &amp; b"))

        // The interactive job: a valid spec is saved beside a still; a bad one falls back to a drawn still; the planner decides.
        let plan = VisualPlan(form: .functionGraph, medium: .diagram, focus: "the vertex moves with h", interactive: true)
        let (g1, gs1, _) = make([fakeReply("```json\n" + quadratic + "\n```")], plan: plan)
        var sidecarFound = false
        for chat in (try? fm.contentsOfDirectory(atPath: TeachVisuals.root(library: dir).path)) ?? [] {
            let files = (try? fm.contentsOfDirectory(atPath: TeachVisuals.root(library: dir).appendingPathComponent(chat).path)) ?? []
            if files.contains("1.graph.json") && files.contains("1.svg") { sidecarFound = true }
        }
        check("interactive job: a valid spec is one call, saved as <n>.graph.json beside a fallback <n>.svg, with the graph brief",
              g1 == .success("1.svg") && prompts.count == 1 && systems[0] == TeachBriefs.graph && gs1 == [.writingDiagram] && sidecarFound
              && !prompts[0].contains("FORM:") && prompts[0].contains("the vertex moves with h"))
        let (g2, _, g2svg) = make([fakeReply("```json\n{\"title\":\"x\"}\n```"), fakeReply(fenced(good))], plan: plan)
        check("interactive job: an invalid spec falls back to a still (two calls, the still brief, the still is saved)",
              g2 == .success("1.svg") && prompts.count == 2 && systems[1] == TeachBriefs.diagram && g2svg.contains("second")
              && trace.contains(where: { $0.contains("rejected") }) && prompts[1].contains("FORM:"))
        check("interactive brief: JSON only, the allowed functions, sliders that move the curve, and the app's own format reference",
              TeachBriefs.graph.contains("```json") && TeachBriefs.graph.contains("really changes a curve") && TeachBriefs.graph.contains("No other function, no code")
              && TeachBriefs.graph.contains("\"sliders\"") && TeachBriefs.graph.count < 9_000)
        func wants(_ r: TeachPlanner.Request, _ f: VisualForm, _ q: String, _ a: String, _ m: VisualPlan.Medium = .diagram) -> Bool {
            TeachPlanner.wantsInteractive(request: r, form: f, medium: m, question: q, answer: a)
        }
        check("interactive rule: only the Graph request, only a function or a shift, only as a still",
              wants(.graph, .functionGraph, "Turning point?", "y = x² − 4x + 3 has its turning point at (2, −1).")
              && wants(.graph, .economics, "What if demand rises?", econShift)
              && !wants(.graph, .economics, "What is surplus?", econStatic) && !wants(.auto, .functionGraph, "Turning point?", "y = x² − 4x + 3")
              && !wants(.graph, .dataChart, "Mean?", "The mean is 62 and y = 3") && !wants(.graph, .functionGraph, "x", "y = x²", .video))
        var chosen: [VisualPlan] = []
        TeachPlanner.plan(request: .graph, question: "What happens when demand rises?", answer: econShift, manimAvailable: true, classify: { _, _, done in done(.failure(.timedOut)) }) { p, _ in chosen.append(p) }
        TeachPlanner.plan(request: .diagram, question: "What happens when demand rises?", answer: econShift, manimAvailable: true, classify: { _, _, done in done(.failure(.timedOut)) }) { p, _ in chosen.append(p) }
        check("interactive rule: the plan carries it (Graph on a shift: interactive, one panel; Diagram on a shift: two panels)",
              chosen.count == 2 && chosen[0].interactive && chosen[0].panels == 1 && !chosen[1].interactive && chosen[1].panels == 2 && chosen[1].canvasHeight == 496)
    }
}
