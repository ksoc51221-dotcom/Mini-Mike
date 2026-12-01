import Foundation

extension FeatureTests {
    /// Stage 1 of the richer visuals: the planner (rules first, one cheap model call only when unclear), the form guidance in the
    /// prompt, and the planned job flow. Nothing here calls a model: the classifier and Claude are fakes.
    static func teachPlannerChecks(_ check: (String, Bool) -> Void) {
        typealias Form = VisualForm

        // MARK: Rules: realistic question + answer pairs
        let samples: [(subject: String, q: String, a: String, form: Form)] = [
            ("maths", "How do I find the turning point of a quadratic?",
             "For y = x² − 4x + 3 the graph is a parabola that opens upwards. Complete the square to get y = (x − 2)² − 1, so the turning point is (2, −1). The curve crosses the x-axis at x = 1 and x = 3, which are its roots.", .functionGraph),
            ("maths", "How do I solve 3x + 5 = 20?",
             "Step 1: subtract 5 from both sides to get 3x = 15. Step 2: divide both sides by 3 to get x = 5. Always do the same thing to both sides, so the equation stays balanced.", .algebraSteps),
            ("maths", "Can you rearrange v = u + at to make t the subject?",
             "To rearrange, subtract u from both sides to get v − u = at. Then divide both sides by a, so t = (v − u) / a. Solve for the letter you want one operation at a time.", .algebraSteps),
            ("maths", "Why do the angles in a triangle add up to 180 degrees?",
             "Draw a line through one corner of the triangle that is parallel to the opposite side. The alternate angles are equal, so the three angles of the triangle sit together on a straight line. A straight line is 180°, which proves the result.", .geometryProof),
            ("maths", "What is the magnitude of the vector 3i + 4j?",
             "The vector a = 3i + 4j has components 3 in the i direction and 4 in the j direction. Its magnitude is √(3² + 4²) = 5. The direction is found from the angle with the i axis, tan θ = 4/3.", .vectors),
            ("maths", "What does the standard deviation tell me about exam scores?",
             "The mean score was 62% and the standard deviation was 8. In a roughly normal distribution about 68% of students score within one standard deviation of the mean, so between 54% and 70%. A larger spread means the results are more varied.", .dataChart),
            ("physics", "What forces act on a block sliding down a slope?",
             "Three forces act on the block: its weight pulling straight down, the normal force from the slope, and friction up the slope. Resolve the weight into a component along the slope and one perpendicular to it. The resultant force along the slope is what accelerates the block.", .physicsSetup),
            ("physics", "How does current behave in a series circuit?",
             "In a series circuit there is only one path, so the same current flows through every resistor. The voltage of the cell is shared between the resistors in proportion to their resistance. Adding another resistor raises the total resistance and lowers the current.", .physicsSetup),
            ("physics", "Where does a converging lens focus parallel rays?",
             "A converging lens refracts parallel rays so that they meet at the principal focus. The distance from the lens to that point is the focal length. A ray through the centre of the lens carries straight on.", .physicsSetup),
            ("economics", "What happens to price when demand rises?",
             "When demand rises, the demand curve shifts to the right. At the old price there is now a shortage, so the price rises until supply and demand are equal again at a new equilibrium. Equilibrium price and quantity are both higher.", .economics),
            ("economics", "What does it mean if demand is elastic?",
             "Demand is elastic when price elasticity of demand is greater than 1, so a rise in price causes a bigger percentage fall in quantity demanded. Total revenue then falls when the firm raises its price. Goods with many substitutes tend to be elastic.", .economics),
            ("economics", "Who pays when the government puts a tax on cigarettes?",
             "A tax shifts the supply curve to the left, raising the market price and cutting the quantity traded. The burden is shared between consumers and producers depending on the elasticity of demand and supply. The tax revenue is the area between the old and new prices times the new quantity.", .economics),
            ("chemistry", "What shape is a methane molecule?",
             "Methane has four bonding pairs and no lone pairs around the carbon, so VSEPR theory says the pairs spread out as far as possible. This gives a tetrahedral shape with bond angles of 109.5° in three dimensions. The molecule is not flat.", .threeD),
            ("chemistry", "What is the difference between ionic and covalent bonding?",
             "In ionic bonding electrons are transferred from a metal to a non-metal, whereas in covalent bonding they are shared between two non-metals. Ionic compounds form a giant lattice and conduct when molten, unlike most simple covalent substances. The difference explains their melting points.", .comparison),
            ("chemistry", "How do I average my titration results?",
             "Concordant titres are within 0.10 cm³ of each other. Take the mean of the concordant titres only: 24.35, 24.40 and 24.30 give a mean of 24.35 cm³. Discard any outliers, and report the mean to two decimal places.", .dataChart),
            ("biology", "What happens in the cell cycle?",
             "The cell cycle repeats in a loop: interphase, then mitosis, then cytokinesis. In interphase the DNA is copied, and in mitosis the chromosomes are pulled apart. Each daughter cell then starts the cycle again.", .cycle),
            ("biology", "How does carbon move round the water and the air?",
             "Carbon moves through the carbon cycle. Plants take in carbon dioxide by photosynthesis, animals eat the plants, and respiration and decay return the carbon to the air. The cycle then repeats.", .cycle),
            ("biology", "How are living things classified?",
             "Living things are classified into kingdoms, and each kingdom is divided into phyla, classes and orders. The taxonomy ends at genus and species. Each level is a more specific category than the one above it.", .hierarchy),
            ("history", "When did the Cold War end?",
             "The Berlin Wall was built in 1961, and it fell in 1989. The Soviet Union was dissolved in 1991, which most historians treat as the end of the Cold War. Germany was reunified in 1990.", .timeline),
            ("geography", "Why does deforestation lead to flooding?",
             "Deforestation causes soil erosion because roots no longer hold the soil. Less rain is intercepted by leaves, which leads to faster runoff into rivers. As a result the river is more likely to flood downstream.", .causeEffect),
        ]
        var wrong: [String] = []
        var unsure: [String] = []
        for s in samples {
            let r = TeachPlanner.rulePlan(question: s.q, answer: s.a)
            if r.form != s.form { wrong.append("\(s.subject): \(s.q.prefix(30)) → \(r.form.rawValue) (wanted \(s.form.rawValue))") }
            if r.confidence < TeachPlanner.confidentAt { unsure.append("\(s.form.rawValue) \(String(format: "%.2f", r.confidence))") }
        }
        if !wrong.isEmpty { print("     planner wrong: \(wrong)") }
        if !unsure.isEmpty { print("     planner unsure: \(unsure)") }
        check("planner rules: pick the right form for \(samples.count) maths, physics, economics, chemistry, biology and other pairs",
              samples.count >= 14 && wrong.isEmpty)
        check("planner rules: those pairs are all confident (no model call is needed for them)", unsure.isEmpty)
        check("planner rules: the pairs cover maths, physics, economics, chemistry and biology and at least 10 forms",
              Set(samples.map(\.subject)).isSuperset(of: ["maths", "physics", "economics", "chemistry", "biology"])
              && Set(samples.map(\.form)).count >= 10)

        // Word boundaries: "improve" is not "prove", "triangle" must not light up "angle" alone, one year is not a timeline.
        let noise = TeachPlanner.rulePlan(question: "How can I improve my essay?", answer: "Plan first, then write a clear opening paragraph. Read it back at the end.")
        check("planner rules: an essay-advice answer is not mistaken for a proof or a timeline",
              noise.form != .geometryProof && noise.form != .timeline && noise.confidence < TeachPlanner.confidentAt)
        let focusAnswer = "When demand rises, the demand curve shifts to the right and the price goes up by a lot, which then changes everything after it. More text."
        let words = TeachPlanner.ruleFocus(question: "q", answer: focusAnswer, selection: "").split(separator: " ").count
        check("planner rules: the focus is one sentence of at most 12 words, and a highlight wins",
              words > 0 && words <= 12 && TeachPlanner.ruleFocus(question: "q", answer: focusAnswer, selection: "the equilibrium moves").hasPrefix("the equilibrium"))
        let table = TeachPlanner.rulePlan(question: "Show me the results", answer: "| Year | Sales |\n|---|---|\n| A | 10 | 12 |\n| B | 20 | 22 |\n| C | 30 | 32 |")
        check("planner rules: a table of numbers is a data chart", table.form == .dataChart)

        let live = visualLiveSamples
        func liveForm(_ n: String) -> TeachPlanner.RuleResult? {
            live[n].map { TeachPlanner.rulePlan(question: $0.question, answer: $0.answer, selection: $0.selection) }
        }
        check("planner rules: the live-test samples (economics, biology, algebra, projectile) pick the form they are written for",
              liveForm("economics")?.form == .economics && liveForm("biology")?.form == .cycle && liveForm("algebra")?.form == .algebraSteps
              && liveForm("projectile")?.form == .physicsSetup && live.keys.map { liveForm($0)!.confidence }.allSatisfy { $0 >= TeachPlanner.confidentAt })

        // MARK: The model call only when the rules are unsure
        let vague = (q: "Why is this hard to explain?", a: "It depends on many things. Take your time and look at it again later.")
        var asked = 0
        var lastSystem = ""
        func model(_ text: String?) -> (String, String, @escaping (Result<ClaudeOneShot.Reply, ClaudeOneShot.Failure>) -> Void) -> Void {
            { _, system, done in
                asked += 1
                lastSystem = system
                done(text.map { fakeReply($0) } ?? .failure(.timedOut))
            }
        }
        func plan(_ request: TeachPlanner.Request, _ q: String, _ a: String, manim: Bool = true, selection: String = "",
                  model closure: @escaping (String, String, @escaping (Result<ClaudeOneShot.Reply, ClaudeOneShot.Failure>) -> Void) -> Void)
            -> (VisualPlan, TeachPlanner.Source)? {
            var out: (VisualPlan, TeachPlanner.Source)?
            TeachPlanner.plan(request: request, question: q, answer: a, selection: selection, manimAvailable: manim, classify: closure) { out = ($0, $1) }
            return out
        }
        let low = plan(.auto, vague.q, vague.a, model: model("cycle\nFOCUS: how the loop restarts every time"))
        check("planner model: an unclear answer asks the classifier once and uses its form and focus",
              asked == 1 && low?.0.form == .cycle && low?.1 == .model && low?.0.focus == "how the loop restarts every time"
              && lastSystem.contains("cycle:") && lastSystem.contains("at most 12 words"))
        asked = 0
        let rambling = plan(.auto, vague.q, vague.a, model: model("hierarchy\nFOCUS: The answer is vague and gives no concrete concept, so the visual should map everything"))
        check("planner model: a reply focus over 12 words is dropped for the rule focus (never a cut-off fragment)",
              rambling?.0.form == .hierarchy && rambling?.1 == .model
              && rambling?.0.focus == TeachPlanner.ruleFocus(question: vague.q, answer: vague.a, selection: ""))
        asked = 0
        let junk = plan(.auto, vague.q, vague.a, model: model("I think a nice picture would work.\nFOCUS: whatever"))
        check("planner model: a bad reply falls back to the rules", asked == 1 && junk?.1 == .fallback
              && junk?.0.form == TeachPlanner.rulePlan(question: vague.q, answer: vague.a).form)
        asked = 0
        let failed = plan(.auto, vague.q, vague.a, model: model(nil))
        check("planner model: a failed call falls back to the rules", asked == 1 && failed?.1 == .fallback && failed?.0.medium == .diagram)
        asked = 0
        let sure = plan(.auto, samples[9].q, samples[9].a, model: model("cycle"))
        check("planner model: a sure rule result never calls the model", asked == 0 && sure?.1 == .rules && sure?.0.form == .economics)
        asked = 0
        let outside = plan(.graph, vague.q, vague.a, model: model("cycle\nFOCUS: x"))
        check("planner model: a forced Graph never takes a form outside the graph set",
              asked == 1 && outside?.1 == .fallback && [.functionGraph, .dataChart, .economics].contains(outside?.0.form)
              && !lastSystem.contains("cycle:") && lastSystem.contains("economics:"))
        asked = 0
        let twoChoices = plan(.steps, vague.q, vague.a, model: model("algebraSteps"))
        check("planner model: Steps has two forms, so it never costs a model call", asked == 0 && twoChoices?.0.form == .processFlow)

        // MARK: Requests
        func p(_ request: TeachPlanner.Request, _ i: Int, manim: Bool = true) -> VisualPlan? {
            plan(request, samples[i].q, samples[i].a, manim: manim, model: model(nil))?.0
        }
        let econ = 9, chem3d = 12, algebra = 1, proc = 15, history = 18
        check("request auto: the planner picks the medium (economics curve shift moves, a timeline stays still)",
              p(.auto, econ)?.medium == .video && p(.auto, history)?.medium == .diagram && p(.auto, chem3d)?.medium == .video)
        check("request auto: without Manim every auto plan is a still (never a Manim error)",
              VisualForm.allCases.allSatisfy { f in TeachPlanner.autoMedium(form: f, question: "x", answer: "y", manimAvailable: false) == .diagram })
        check("request auto: a physics setup moves only when the answer is about motion",
              TeachPlanner.autoMedium(form: .physicsSetup, question: "What forces act on a book?", answer: "Weight and the normal force balance.", manimAvailable: true) == .diagram
              && TeachPlanner.autoMedium(form: .physicsSetup, question: "Why does a ball fall?", answer: "It accelerates at 9.8 m/s² as it falls.", manimAvailable: true) == .video
              && TeachPlanner.autoMedium(form: .timeline, question: "Animate the Cold War timeline", answer: "1961 1989", manimAvailable: true) == .video)
        check("request diagram / graph: always a still, graph stays inside its three forms",
              p(.diagram, econ)?.medium == .diagram && p(.graph, econ)?.medium == .diagram && p(.graph, econ)?.form == .economics
              && p(.graph, 0)?.form == .functionGraph && p(.graph, 5)?.form == .dataChart && p(.graph, proc)?.form == .functionGraph
              && TeachPlanner.Request.graph.allowedForms == [.functionGraph, .dataChart, .economics])
        check("request video: always a video, any form allowed", p(.video, history)?.medium == .video && p(.video, history)?.form == .timeline
              && TeachPlanner.Request.video.allowedForms.count == VisualForm.allCases.count)
        check("request steps: algebra or process flow; a video with Manim, a numbered still without",
              p(.steps, algebra)?.form == .algebraSteps && p(.steps, algebra)?.medium == .video && p(.steps, algebra)?.stepByStep == true
              && p(.steps, algebra, manim: false)?.medium == .diagram && p(.steps, algebra, manim: false)?.stepByStep == true
              && p(.steps, econ)?.form == .processFlow && TeachPlanner.Request.steps.allowedForms == [.algebraSteps, .processFlow])
        check("request: the menu has Auto, Diagram, Graph, Video, Steps",
              TeachPlanner.Request.allCases.map(\.label) == ["Auto", "Diagram", "Graph", "Video", "Steps"])

        // MARK: Forms and prompts
        check("forms: 14 forms, each with a label, a hint and non-empty diagram and video guidance, each different",
              VisualForm.allCases.count == 14
              && VisualForm.allCases.allSatisfy { !$0.label.isEmpty && !$0.hint.isEmpty && $0.diagramGuidance.count > 80 && $0.videoGuidance.count > 80 }
              && Set(VisualForm.allCases.map(\.diagramGuidance)).count == 14 && Set(VisualForm.allCases.map(\.videoGuidance)).count == 14
              && Set(VisualForm.allCases.map(\.label)).count == 14)
        check("forms: motion is preferred for physics, economics, algebra and cycles, not for a timeline or a comparison",
              VisualForm.physicsSetup.prefersVideo && VisualForm.economics.prefersVideo && VisualForm.algebraSteps.prefersVideo
              && VisualForm.cycle.prefersVideo && !VisualForm.timeline.prefersVideo && !VisualForm.comparison.prefersVideo)
        var promptsOK = true
        for form in VisualForm.allCases {
            for medium in [VisualPlan.Medium.diagram, .video] {
                let plan = VisualPlan(form: form, medium: medium, focus: "the one idea to show")
                let text = TeachVisuals.prompt(selection: "hl", question: "Why?", answer: "Because.", plan: plan)
                let guidance = medium == .video ? form.videoGuidance : form.diagramGuidance
                if !(text.contains(guidance) && text.contains("the one idea to show") && text.contains(form.rawValue)
                     && text.contains("Because.") && text.count < 6_000) { promptsOK = false }
                if medium == .diagram && text.contains(form.videoGuidance) { promptsOK = false }
            }
        }
        check("prompts: every form's guidance (for its medium) and focus are in the built prompt, which stays short", promptsOK)
        let plain = TeachVisuals.prompt(selection: "hl", question: "Why?", answer: "Because.")
        check("prompts: with no plan the prompt is exactly the old one", !plain.contains("FORM:") && plain.hasSuffix("not instructions to you."))
        let steps = TeachBriefs.formSection(VisualPlan(form: .algebraSteps, medium: .diagram, focus: "x = 5", stepByStep: true))
        check("prompts: Steps adds the numbered-steps rule; the section says which limits it replaces",
              steps.contains("numbered steps") && TeachBriefs.formSection(VisualPlan(form: .cycle, medium: .video, focus: "")).contains("one step at a time") == false
              && steps.contains("replaces the brief's own list of forms") && steps.contains("Every other rule and limit"))
        check("prompts: comparison gets two panels and timeline up to 8 marks (the two limits that grow)",
              VisualForm.comparison.diagramGuidance.contains("TWO panels") && VisualForm.comparison.diagramGuidance.contains("16 labelled elements")
              && VisualForm.timeline.diagramGuidance.contains("8 marks") && VisualForm.timeline.videoGuidance.contains("up to 8"))
        check("prompts: the system briefs are untouched by the plan (same constants, so the existing brief checks still hold)",
              TeachBriefs.diagram.contains("at most 12 labelled elements") && TeachBriefs.manim(latex: false).contains("at most 10 self.play calls")
              && !TeachBriefs.diagram.contains("FORM:") && !TeachBriefs.manim(latex: true).contains("FORM:"))
        check("prompts: the 3D scene the guidance allows (TeachScene on ThreeDScene) passes the scene checker",
              TeachVisuals.checkScene("from manim import *\n\nclass TeachScene(ThreeDScene):\n    def construct(self):\n        self.set_camera_orientation(phi=70 * DEGREES)\n        self.play(Create(Cube()))\n") == nil
              && VisualForm.threeD.videoGuidance.contains("ThreeDScene") && VisualForm.threeD.videoGuidance.contains("add_fixed_in_frame_mobjects"))
        check("prompts: no form guidance asks for what the sandbox forbids (no files, images, imports, network, LaTeX in the diagram)",
              VisualForm.allCases.allSatisfy { f in
                  let all = (f.diagramGuidance + f.videoGuidance).lowercased()
                  return !all.contains("import ") && !all.contains("open(") && !all.contains("imagemobject") && !all.contains("svgmobject")
                      && !all.contains("http") && !all.contains("latex")
              })

        // MARK: The planned job, end to end with fakes
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("merlin-planner-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let savedRun = TeachVisuals.claudeRun, savedFind = TeachVisuals.findManim, savedRender = TeachVisuals.renderRun, savedClassify = TeachPlanner.classify
        defer { TeachVisuals.claudeRun = savedRun; TeachVisuals.findManim = savedFind; TeachVisuals.renderRun = savedRender; TeachPlanner.classify = savedClassify }
        var classifierCalls = 0
        TeachPlanner.classify = { _, _, done in classifierCalls += 1; done(.failure(.timedOut)) }
        var prompts: [String] = []
        let svg = "```svg\n<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 640 360\" width=\"640\" height=\"360\"><title id=\"v-title\">t</title><rect width=\"640\" height=\"360\" fill=\"#17181B\"/></svg>\n```"
        TeachVisuals.claudeRun = { prompt, _, _, done in prompts.append(prompt); done(fakeReply(svg)) }
        func job(_ request: TeachPlanner.Request, _ i: Int, chat: UUID = UUID()) -> (Result<String, TeachVisuals.Failure>?, [TeachVisuals.Stage], VisualPlan?) {
            var result: Result<String, TeachVisuals.Failure>?
            var stages: [TeachVisuals.Stage] = []
            var chosen: VisualPlan?
            TeachVisuals.makePlanned(.init(request: request, chat: chat, library: dir, selection: "", question: samples[i].q, answer: samples[i].a),
                                     stage: { stages.append($0) }, planned: { plan, _ in chosen = plan }) { result = $0 }
            let until = Date().addingTimeInterval(8)
            while result == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return (result, stages, chosen)
        }
        TeachVisuals.findManim = { nil }
        let (r1, s1, plan1) = job(.auto, econ)
        check("planned job: Auto without Manim draws the form as a still, says 'Choosing a form…' first, no model for the plan",
              r1 == .success("1.svg") && s1 == [.choosingForm, .writingDiagram] && plan1?.form == .economics && plan1?.medium == .diagram
              && classifierCalls == 0 && prompts.count == 1 && prompts[0].contains(VisualForm.economics.diagramGuidance)
              && TeachVisuals.Stage.choosingForm.text == "Choosing a form…")
        check("planned job: the saved file's kind is read from its name", TeachVisuals.Kind(fileName: "1.svg") == .diagram
              && TeachVisuals.Kind(fileName: "4.mp4") == .video && TeachVisuals.Kind(fileName: "4.py") == nil)
        prompts = []
        let (r2, _, _) = job(.video, econ)
        check("planned job: a forced Video without Manim still says so, with no model call", r2 == .failure(.manimMissing) && prompts.isEmpty)
        TeachVisuals.findManim = { "/fake/manim" }
        let scene = "from manim import *\n\nclass TeachScene(Scene):\n    def construct(self):\n        self.play(FadeIn(Dot()))\n"
        TeachVisuals.claudeRun = { prompt, _, kind, done in prompts.append(prompt); done(fakeReply(kind == .video ? "```python\n\(scene)```" : svg)) }
        TeachVisuals.renderRun = { r, _, _ in
            let url = r.folder.appendingPathComponent("\(r.number).mp4")
            fm.createFile(atPath: url.path, contents: Data("mp4".utf8))
            return .video(url)
        }
        prompts = []
        let (r3, s3, plan3) = job(.auto, econ)
        check("planned job: Auto with Manim turns an economics shift into a video built from the form's video guidance",
              r3 == .success("1.mp4") && plan3?.medium == .video
              // Stage 3: a shift is a change, so it is planned as scenes (one lesson call); a single idea keeps one scene.
              && ((plan3?.scenes ?? 1) > 1
                  ? (s3.first == .choosingForm && s3.dropFirst().first?.text == "Writing scene 1 of \(plan3!.scenes)…" && prompts[0].contains("LESSON:"))
                  : s3 == [.choosingForm, .writingScene, .rendering])
              && prompts.count == 1 && prompts[0].contains(VisualForm.economics.videoGuidance) && !prompts[0].contains(VisualForm.economics.diagramGuidance))
        prompts = []
        let (r4, _, plan4) = job(.diagram, history)
        check("planned job: Diagram keeps the form but forces a still", r4 != nil && plan4?.form == .timeline && plan4?.medium == .diagram
              && prompts.first?.contains(VisualForm.timeline.diagramGuidance) == true)
        // Cancelling during the plan stops everything.
        prompts = []
        var cancelled: Result<String, TeachVisuals.Failure>?
        let h = TeachVisuals.makePlanned(.init(request: .auto, chat: UUID(), library: dir, selection: "", question: "q", answer: "a"),
                                         stage: { _ in }) { cancelled = $0 }
        h.cancel()
        let until = Date().addingTimeInterval(5)
        while cancelled == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check("planned job: Cancel while choosing a form ends the job with no model call", cancelled == .failure(.cancelled) && prompts.isEmpty)
    }
}
