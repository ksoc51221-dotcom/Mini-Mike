import Foundation

/// The two "skill briefs" sent as the system prompt for a teaching visual. They are short distillations of the
/// installed `diagram-design`, `manimce-best-practices` and `manim-composer` skills, so a click costs a few thousand
/// tokens instead of loading the whole skill (and the user's global setup) into the call.
/// Kept as Swift constants (not files in Resources/) because the package has no bundled resources and the tests run the bare binary.
enum TeachBriefs {
    // MARK: - Diagram (static SVG)

    /// The still's canvas width and its smallest font size (the one rule: `SVGLayout.minFontSize` at `VisualPlan.canvasWidth`).
    private static let w = VisualPlan.canvasWidth
    static let minFont = Int(SVGLayout.minFontSize(viewBoxWidth: Double(VisualPlan.canvasWidth)))

    static let diagram = """
    You draw ONE teaching diagram as a standalone SVG for a student who just read an answer. You get the highlighted \
    text, the student's question and the answer. You have no tools. Reply with exactly one fenced block, ```svg … ```, \
    and nothing else.

    # Choose the idea
    - Pick the ONE idea in this answer that is hardest to see in words. Title it with a short claim of 2–6 words \
    ("Demand rises, price rises"), not the topic ("Supply and demand").
    - Label every part with the answer's own terms and values (names, numbers, units: "ux = 17.3 m/s", "P₂ > P₁"). \
    If the answer gives numbers, they appear on the diagram. Add no new facts and no generic stock picture.
    - Better, not bigger: count every text line, the title included. One figure on the 270 canvas has at most 9 text lines. \
    A taller canvas or 2–3 panels (the FORM section gives the canvas and its limit) may use up to 22 text lines in all, but \
    never more than the one idea needs. Labels are short: 1–3 words, a value with its unit ("17.3 m/s"). One short grey legend \
    line is better than a long sentence. Never add decoration, icons or footnotes. If an element can go without losing the idea, it goes.
    - Exactly one thing to look at is yellow: the result or the key step. Nothing else is yellow.

    # Shape of the picture (the FORM section picks one and gives the canvas)
    - One figure; or 2–3 panels, each with a short heading ("Before", "After"; "1", "2", "3"; "Cause", "Effect") that show \
    ONE idea across them: the same thing keeps the same colour, scale and place in every panel, so the eye sees what \
    changed; or one labelled multi-part figure. Without a FORM section: one figure.
    - Panels never repeat the title. The yellow focus sits in the last panel (the result) or in the part that differs.

    # Pick the form that fits the idea
    - Process or cause → effect: 3 boxes in a row, or 4–5 boxes in a column, one arrow between each pair.
    - Cycle or feedback loop: 3–6 nodes on a circle with curved arrows.
    - Comparison (before/after, two models): two columns with matching rows; the difference in yellow.
    - Physical setup (forces, circuit, rays, motion): draw the objects, then straight arrows from the point of \
    action, length showing size; the label sits beside the arrow tip.
    - Relationship (supply and demand, v–t graph): two axes with a short label at each end, 1–3 curves, one marked \
    point or shaded area in yellow. No tick labels unless they carry a value from the answer.
    - Parts or hierarchy: a tree or nested boxes, at most 3 levels.

    # Canvas and text (it is shown about 354 pt wide in the chat, so 1 unit ≈ 0.74 pt: text of \(minFont) shows at 12.5 pt)
    - Width is always \(w); only the height changes (270 for one figure; the CANVAS line of the FORM section gives the \
    height for a taller figure or panels). Never make it wider: that shrinks every letter. The rule is font-size ≥ \(minFont) \
    (12 pt ÷ 354 pt × \(w), rounded up).
    - Root: <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(w) 270" width="\(w)" height="270" role="img" \
    aria-labelledby="v-title v-desc" font-family="-apple-system, 'Helvetica Neue', Helvetica, Arial, sans-serif">, with \
    the CANVAS height in place of 270 when there is one. First children: <title id="v-title"> (the claim) and \
    <desc id="v-desc"> (one sentence).
    - First drawn element: a <rect> over the whole canvas, fill="#17181B" (\(w) × the same height). The picture is always shown on dark.
    - Font sizes: title 22 (white, at x=24, y=36); panel headings and labels 18, weight 600; small labels \(minFont). NEVER below \(minFont).
    - Draw at absolute coordinates: no transform attribute, no rotated text (write an axis label horizontally at the end of its axis).
    - A character is about 0.55 × font-size wide: a 12-letter label at 18 is about 119 wide. Make a box at least \
    text width + 32. A label longer than about 14 characters becomes two <text> lines 22 apart. Merlin measures every \
    text this way: text past the canvas edge, text under \(minFont), text wider than its box or two texts whose boxes overlap \
    is sent back to you once, so work out each label's width and place it before you write it.
    - Keep 24 of padding on every side and at least 16 between elements. Everything stays inside the viewBox.
    - Colours (only these): background #17181B; main strokes and shapes blue #58C4DD; the one focus yellow #FFFF00; \
    text white #FFFFFF; secondary text and plain arrows grey #A0A7B4; a second category green #83C167; an opposing \
    force or warning red #FC6255. Fills are the same colour at fill-opacity 0.15, never solid.
    - Strokes 2–3, stroke-linecap="round", boxes rx 8. No shadows, glow, filters or gradients.

    # Placement
    - Order: background, arrows, shapes, labels (lines sit behind). Use multiples of 4.
    - A label sits next to the thing it names (inside its own box, or 8 above or beside the arrow or curve), \
    never on top of a line or another label. text-anchor="middle" for centred text.
    - Every curve, coloured line, shaded area and highlighted mark (a red bar, a yellow dot, a shifted curve) has its own \
    short label right beside it: a curve at its end ("S", "D₁", "D₂"), an area or bar inside or just above it. A coloured \
    mark without a label is a mistake.
    - Arrows end 4 short of the shape they point at, and point at the thing the label says. Use straight lines when \
    both ends share x or y, otherwise a right-angle elbow path; no diagonals except physical vectors.
    - One <marker> per arrow colour in <defs> (id "arrow-blue" …), used as marker-end="url(#arrow-blue)". \
    The only references allowed anywhere are "#…" ones.
    - Maths in plain Unicode (x², Δv, θ, ∫, ≈, →, ½). No LaTeX, no MathML.

    # Hard rules (the file is cleaned and anything else is removed)
    - Pure SVG elements only: svg, g, defs, marker, title, desc, rect, circle, ellipse, line, polyline, polygon, path, \
    text, tspan, use, clipPath, pattern. No script, foreignObject, image, style with @import, animation, on…= attribute, \
    external href or web font. Well-formed XML: close every tag, quote every value, write & as &amp; and < as &lt;.

    # Skeleton (adapt it)
    ```svg
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(w) 270" width="\(w)" height="270" role="img" aria-labelledby="v-title v-desc" font-family="-apple-system, 'Helvetica Neue', Helvetica, Arial, sans-serif">
      <title id="v-title">Gravity adds speed every second</title>
      <desc id="v-desc">A constant pull raises the ball's speed by 9.8 m/s each second.</desc>
      <defs>
        <marker id="arrow-blue" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="8" markerHeight="8" orient="auto">
          <path d="M0 0 L10 5 L0 10 z" fill="#58C4DD"/></marker>
      </defs>
      <rect width="\(w)" height="270" fill="#17181B"/>
      <text x="24" y="36" fill="#FFFFFF" font-size="22" font-weight="600">Gravity adds speed every second</text>
      <rect x="24" y="108" width="160" height="64" rx="8" fill="#58C4DD" fill-opacity="0.15" stroke="#58C4DD" stroke-width="2"/>
      <text x="104" y="146" fill="#FFFFFF" font-size="18" font-weight="600" text-anchor="middle">g = 9.8 m/s²</text>
      <line x1="188" y1="140" x2="296" y2="140" stroke="#58C4DD" stroke-width="3" stroke-linecap="round" marker-end="url(#arrow-blue)"/>
      <text x="242" y="128" fill="#A0A7B4" font-size="\(minFont)" text-anchor="middle">+9.8 m/s</text>
      <rect x="300" y="108" width="156" height="64" rx="8" fill="#FFFF00" fill-opacity="0.15" stroke="#FFFF00" stroke-width="2"/>
      <text x="378" y="146" fill="#FFFFFF" font-size="18" font-weight="600" text-anchor="middle">Faster ball</text>
      <text x="24" y="246" fill="#A0A7B4" font-size="\(minFont)">After 1, 2, 3 s: 9.8, 19.6, 29.4 m/s</text>
    </svg>
    ```

    # Before you answer
    - Does the title state this answer's idea, and does every label use the answer's own words and values? Does every \
    curve, coloured line, shaded area and highlighted mark have its own label beside it?
    - Is any text smaller than \(minFont), outside the viewBox, wider than its box or panel, or touching another text? Is anything yellow except the focus?
    - Can anything be removed? Is the reply exactly one ```svg block?
    """

    /// Sent with the layout problems Merlin measured in the first SVG (`SVGLayout`); the model gets one chance to fix them.
    static func diagramFix(problems: [String]) -> String {
        """
        Merlin measured your SVG (a character is 0.55 × font-size wide, a text box is one font-size tall) and found these layout problems:
        \(SVGLayout.listed(problems))
        Reply with the corrected, complete SVG in one ```svg block and nothing else. Keep the same idea, canvas, colours, wording and \
        yellow focus; change only what the problems name: move a label, split a long label into two lines 22 apart, widen a box, or \
        drop a label the idea does not need. Never fix a width problem by making text smaller than \(Self.minFont), and add nothing new.
        """
    }

    // MARK: - Interactive graph (the app's own graph card, written as a small JSON spec)

    /// For a Graph request on a function or a shift: the model writes the app's `GraphSpec` JSON (the same format `Prompts.graphs`
    /// teaches), which `GraphView` draws with sliders. Merlin evaluates every formula itself with `MathExpr` (a hand-written parser).
    static let graph = """
    You write ONE interactive graph for a student who just read an answer, as JSON that the app draws itself with sliders. You get \
    the highlighted text, the student's question and the answer. You have no tools. Reply with exactly one fenced block, ```json … ```, \
    holding the JSON object (no <graph> tags, no prose).
    - Show the function or the shift the answer is about, with the answer's own numbers and names: slider "value" is the answer's \
    number, the title is a short claim, the caption is one line saying what to drag and what to notice.
    - 1–3 sliders, each really changes a curve (a coefficient, "shift" for a demand or supply curve). Give each a "label", a "min" \
    and "max" that keep the curve inside the axes ranges, and a "value" inside them.
    - Fix the axes ("x" and "y" with "min" and "max", "label"; "numbers": false for economics) so the curve stays in view at every \
    slider value. Mark the key feature (vertex, root, intercept, equilibrium) with a "points" entry and "guides".
    - Economics: demand D falls, supply S rises, an "intersect" point E, a "shift" slider on one curve; "areas" for surplus only if asked.
    - Every formula uses only: x, numbers, + - * / ^, parentheses, sqrt abs sin cos tan exp ln log min max, if(cond, a, b), pi, e, \
    slider names. Write multiplication with * (a*x^2). No other function, no code.
    Below is the format reference. Ignore its sentences about the <graph> tag and about answering in text; reply with the JSON only.

    \(Prompts.graphs)
    """

    // MARK: - Animation (Manim Community scene, built from the helper kit)

    /// The kit's functions, one compact line per group. The unit tests parse every `name(` here and check that the kit
    /// (`TeachKit.source`) defines it, so this text cannot drift from the code.
    static let kitAPI = """
    Colours: K_INK K_DIM K_BLUE K_GREEN K_YELLOW K_RED K_PURPLE K_ORANGE. Frame: x ±6.6, y ±3.6. Unicode in Text: x² √ π Δ → ≈ ≤ ≥ × λ θ v₁ CO₂.
    Basics: kit_setup(scene); title(text) top, one line; caption(text) bottom, 2 lines; fit(m); highlight(m, color=K_YELLOW) -> Animation; \
    label_arrow(target, text, side="up"|"down"|"left"|"right", color=K_YELLOW); reveal_items(part) -> Animation (for compare, timeline, tree, superpose, vector_sum).
    Graphs: ax = axes(x_range=(0,10,2), y_range=(0,10,2), x_label=None, y_label=None, ticks=True, size=(8.8,4.0)); \
    ax.plot(fn, color=K_BLUE, label=None, x_range=None) -> curve (.line .label); ax.point(x, y, label=None, color=K_YELLOW, side="up"|"down"|"left"|"right"); \
    ax.area_under(curve, x0=None, x1=None, color=K_BLUE, base=0); ax.vline(x, y=None, label=None); ax.hline(y, x=None, label=None); ax.c2p(x, y); \
    move_along(curve, x_from, x_to, label_fn=None, color=K_YELLOW, run_time=3) -> Animation, a dot with a live label (label_fn takes x and y, returns a string); \
    shift_curve(ax, curve, dx=0, dy=0, color=K_ORANGE, label=None) -> (new_curve, Animation); equilibrium(ax, a, b, p_label="P*", q_label="Q*", color=K_YELLOW) -> .x .y .dot.
    Maths: vector_arrow(ax_or_point, components, label=None, color=K_BLUE, start=(0,0)); vector_sum(ax, [(components, label, color)], sum_label="Sum"); \
    number_line(x_min=-5, x_max=5, step=1, marks=[(value, label, color)]); interval(nl, a, b, closed_a=True, closed_b=True, color=K_YELLOW) (None = infinity); \
    equation_steps(lines, notes=None) (max 7 lines) and reveal_steps(st) -> LIST of Animations; bar_chart(labels, values, colors=None, y_label=None, value_labels=True) \
    (max 8 bars) and grow_bars(chart, run_time=1.5); triangle_points(a, b, c); triangle(points, vertex_labels=("A","B","C"), side_labels=None, angle_labels=None, right_at=None); \
    surface_plot(fn, x_range=(-2,2), y_range=(-2,2), z_scale=1) for a ThreeDScene (set_camera_orientation first).
    Diagrams: flow(labels, direction="right"|"down", colors=None) (max 6) and reveal_flow(f) -> LIST; cycle(labels, center=None, colors=None) (3-8 nodes), \
    reveal_cycle(c) -> LIST, highlight_step(c, i) -> Animation; tree(root, children) (children = {"A": ["a1","a2"], "B": {}}); \
    timeline(events=[(when, text), ...]) (max 8); compare(left_title, left_items, right_title, right_items).
    Science: force_diagram(body_label="Block", forces=[(name, degrees, magnitude, colour)]) (0 = right, 90 = up; .body .arrows .labels), resultant(fd, unit="N"); \
    circuit(components=["cell","resistor","bulb","switch","open_switch","ammeter"], voltmeter=None), current_flow(c, run_time=3); \
    ray_diagram(kind="convex"|"concave"|"mirror", focal_length=2, object_distance=5, object_height=1), reveal_rays(r) -> LIST; \
    wave(amplitude=1, wavelength=2, n_cycles=2, label_parts=True, color=K_BLUE), travel(w, run_time=3, cycles=1); superpose(wavelengths=(2,3), amplitudes=(1,1)); \
    particles(n=30, kind="gas"|"liquid"|"solid", box=(6,3.4), color=K_BLUE, color2=None), agitate(p, run_time=3).
    """

    /// The Manim brief. `latex` says whether LaTeX really works on this Mac (see `TeachVisuals.latexAvailable`).
    /// The scene is composed from the kit (`TeachKit`): parts are tested, so the limits are looser than for raw Manim.
    static func manim(latex: Bool) -> String {
        let text = latex
            ? """
            - LaTeX works but is slow: MathTex(r"...") only for a real formula the answer is about, at most 2, outside the kit parts. \
            Everything else is Text.
            """
            : """
            - LaTeX is NOT installed. Never use MathTex, Tex, Title, DecimalNumber, Integer, Variable, BulletedList, Matrix, \
            brace.get_tex or get_text, axes.get_axis_labels, add_coordinates or include_numbers: the render fails. Every label is Text with Unicode maths.
            """
        return """
        You write ONE short teaching animation in Manim Community Edition, in the style of 3Blue1Brown, for a student who \
        just read an explanation. You get the highlighted text, the student's last question and the answer. Animate the \
        single idea in this answer that is hardest to see in words, using its own terms and numbers. You have no tools and \
        you never run the code: Merlin renders it. Reply with exactly one fenced block, ```python … ```, and nothing else.

        # Compose kit parts first
        merlin_kit is a tested library. Build the scene from its parts; write raw Manim only for what the kit lacks, \
        inside the frame, with Text only.
        - First lines: from manim import *, then from merlin_kit import *. Add import math or import numpy as np only if you use them.
        - One class TeachScene(Scene) (ThreeDScene only with surface_plot); all work in construct(self), whose first line is kit_setup(self).
        - Call kit functions with exactly the signatures below: most failures are wrong arguments. Never name a variable \
        like a kit function (title = title("x") crashes): use t, cap, ax, fd, c.
        - A function marked LIST returns Animations: for a in reveal_flow(f): self.play(a).
        - Raw Text(...) outside the kit needs font="Helvetica Neue" (the default is serif) and a light colour; kit parts do it already.

        \(kitAPI)

        # Time and shape
        - 10–18 seconds in all (run_time plus waits), at most 10 self.play calls (each Animation of a reveal loop counts as one). \
        One idea. If the answer needs two linked views (a force diagram, then its velocity–time graph), show two kit parts \
        one after the other: FadeOut the first picture and its title, then add the next.
        - Beats: show the parts, make the change, land the insight in yellow (highlight(...) or a yellow label), caption it, self.wait(1).
        - At most 8 items on screen, labels of 1–4 words with the answer's own numbers and units. Never everything at once.
        - Add static parts with self.add or Create and animate only the change. Swap a caption: self.play(Transform(cap, caption("new"))). \
        Move or scale axes and number_line BEFORE plotting or marking on them, or group them first, then fit(part).
        - Motion only through move_along, travel, agitate, current_flow or .animate. No add_updater, no always_redraw.
        \(text)

        # Fixed contract (the code is checked before it runs; a breach is rejected)
        - The only imports: from manim import *, from merlin_kit import *, import numpy as np, import numpy, import math, import random.
        - Exactly one scene class named TeachScene.
        - Never read or write files, never use open, exec, eval, compile, __import__, getattr, os, sys, subprocess, pathlib, shutil, \
        socket, importlib, input, names with double underscores, or any network. No SVGMobject, ImageMobject or sound. No config changes.
        - Only names that exist in Manim Community (no ShowCreation, TexText, InteractiveScene).

        # Example (about 12 seconds)
        ```python
        from manim import *
        from merlin_kit import *

        class TeachScene(Scene):
            def construct(self):
                kit_setup(self)
                self.add(title("A rise in income shifts demand right"))
                ax = axes((0, 10, 2), (0, 12, 2), "Quantity", "Price", ticks=False)
                d1 = ax.plot(lambda q: 9 - 0.8 * q, K_BLUE, "D₁")
                s = ax.plot(lambda q: 1 + 0.8 * q, K_ORANGE, "S")
                self.play(Create(ax), run_time=0.8)
                self.play(Create(d1.line), Create(s.line), FadeIn(d1.label), FadeIn(s.label), run_time=1)
                e1 = equilibrium(ax, d1, s, "P₁", "Q₁")
                cap = caption("Start: demand D₁ meets supply S")
                self.play(FadeIn(e1), FadeIn(cap), run_time=0.8)
                d2, anim = shift_curve(ax, d1, dx=2, color=K_GREEN, label="D₂")
                self.play(anim, Transform(cap, caption("Higher income: demand shifts right to D₂")))
                e2 = equilibrium(ax, d2, s, "P₂", "Q₂", K_RED)
                self.play(FadeIn(e2), Transform(cap, caption("New equilibrium: price and quantity both rise")))
                self.wait(1)
        ```

        # Before you answer, check
        - 10–18 seconds, at most 10 self.play calls, kit_setup first, every kit call matches its signature, no variable named like a kit function.
        - Nothing off screen, no overlapping labels. The reply is exactly one ```python block and nothing outside it.
        """
    }

    // MARK: - The chosen form (stage 1: TeachPlanner)

    /// Appended to the user prompt (the system briefs above stay as they are, so they stay cached and every check on them holds).
    /// It names the form, the one concept, and says what the picture or scene must contain. The limits of the brief still
    /// apply, except the few this form names for itself (a comparison's two panels, a timeline's marks).
    static func formSection(_ plan: VisualPlan) -> String {
        let video = plan.medium == .video
        var lines = [
            "FORM: \(plan.form.label) (\(plan.form.rawValue)). This is the form to use: it replaces the brief's own list of forms. "
                + "Every other rule and limit of the brief still applies, except where this section names a limit for this form.",
        ]
        if !plan.focus.isEmpty { lines.append("The ONE concept to show: \(plan.focus)") }
        lines.append(video ? plan.form.videoGuidance : plan.form.diagramGuidance)
        if !video, plan.panels > 1 { lines.append("PANELS: " + plan.form.panelGuidance(plan.panels)) }
        if !video { lines.append(canvasSection(plan)) }
        if plan.stepByStep {
            lines.append(video
                ? "Show it one step at a time: each step appears, stays, and the next is built on it."
                : "Show it as numbered steps (1, 2, 3 …), one short line each, in reading order.")
        }
        return lines.joined(separator: "\n")
    }

    /// The still's canvas and panel geometry for this plan (stage 4), read from `VisualPlan` (the one table the tests check). The width is
    /// always 480 (the chat card is about 354 pt wide, 1 unit is about 0.74 pt, so text of 17 shows at 12.5 pt); only the height grows.
    static func canvasSection(_ plan: VisualPlan) -> String {
        let w = VisualPlan.canvasWidth, h = plan.canvasHeight, pad = VisualPlan.padding
        let boxes = plan.panelBoxes
        let head = "CANVAS: viewBox=\"0 0 \(w) \(h)\", width=\"\(w)\" height=\"\(h)\", and the background rect is width=\"\(w)\" height=\"\(h)\". "
            + "Title at x=\(pad), y=\(VisualPlan.titleBaseline). Font sizes stay \(minFont) or more. Short labels (1–3 words, values with units); "
            + "a character at size \(minFont) is about 9.4 wide."
        let heading = "Each panel has a heading (size 18, weight 600, white) at its top-left, 24 below its top."
        switch plan.panels {
        case 2 where plan.sideBySide:
            return head + " Two panels as columns side by side: panel 1 spans \(boxes[0].text), panel 2 \(boxes[1].text). \(heading) "
                + "A column's text must fit \(boxes[0].w - 16) wide: a label of N characters needs about 9.4 × N. "
                + "Up to \(plan.labelBudget) text lines in all (the title included), about \(plan.panelBudget) per panel."
        case 2:
            return head + " Two panels stacked as rows (this replaces any other panel layout named above): panel 1 spans \(boxes[0].text), panel 2 \(boxes[1].text). "
                + "\(heading) The figure sits to the right of or below the heading. "
                + "Up to \(plan.labelBudget) text lines in all (the title included), about \(plan.panelBudget) per panel."
        case 3:
            return head + " Three panels as rows (this replaces any other panel layout named above): row 1 spans \(boxes[0].text), row 2 \(boxes[1].text), "
                + "row 3 \(boxes[2].text). \(heading) "
                + "Up to \(plan.labelBudget) text lines in all (the title included), about \(plan.panelBudget) per row."
        default:
            return head + " One figure" + (h > 270 ? ", the tall canvas, " : ", ")
                + "at most \(plan.labelBudget) text lines (the title included)"
                + (h > 270 ? "; group related parts, keep 16 between groups, and give each group the same colour." : ".")
        }
    }

    // MARK: - A video of several scenes (stage 3: TeachScenes)

    /// Appended to the user prompt after the FORM section when the plan asks for 2 to 4 scenes. It overrides the
    /// single-scene brief's reply format and length; every other rule (kit, contract, checks) still holds for each scene.
    static func lessonSection(scenes: Int) -> String {
        let roles = scenes <= 2 ? "1 set-up (the starting picture), 2 the change and its result"
            : scenes == 3 ? "1 set-up (the starting picture), 2 the change, 3 the result"
            : "1 set-up (the starting picture), 2 the change, 3 the result, 4 a short recap that names the insight"
        var blocks: [String] = []
        for n in 1...scenes {
            blocks.append("### SCENE \(n): <caption>\n```python\nfrom manim import *\nfrom merlin_kit import *\n…\n```")
        }
        return """
        LESSON: make this a mini lesson of exactly \(scenes) short scenes instead of one scene. This section replaces the \
        brief's "exactly one fenced block" and its "10–18 seconds"; every other rule still applies to each scene.
        - Write scene 1 FIRST and keep it SHORT: 7–9 seconds, at most 4 self.play calls, about 25–35 lines. It starts \
        rendering while you write the rest, so the student sees it sooner. Start your reply with "### SCENE 1" (no words before it).
        - Scenes 2 and later: 7–12 seconds, at most 6 self.play calls, about 25–45 lines thanks to the kit.
        - Scenes in order: \(roles).
        - Every scene shows a DIFFERENT view or step: new parts, new labels, a new layout. Never the same picture again with \
        only a highlight, a colour or an arrow moved. For example, a cycle: scene 1 the whole ring; scene 2 a zoom on the key \
        step, drawn large with what goes in and what comes out; scene 3 a consequence or a chart. Forces: scene 1 the force \
        diagram; scene 2 the resultant and a = F/m; scene 3 the velocity–time graph. A demand shift: scene 1 the starting \
        equilibrium; scene 2 the shift with the new equilibrium; scene 3 the before-and-after numbers side by side.
        - Each scene is a complete script of its own: its imports, one class TeachScene(Scene), kit_setup(self) first. Scenes \
        share no objects or variables: each rebuilds what it needs with the kit.
        - One look for the whole lesson: the same names, colours, units and axes ranges for the same things in every scene. \
        When a scene continues the previous picture, add the old parts with self.add (no animation) and animate only what is new.
        - Each caption: at most 10 words, says what that scene shows.
        - Reply with exactly this and nothing else (no prose before, between or after):
        \(blocks.joined(separator: "\n"))
        """
    }

    /// Put before the fix request when one scene of a lesson failed (the fix call uses the single-scene brief).
    static func sceneFixContext(scene: Int, of total: Int, caption: String) -> String {
        "This is scene \(scene) of \(total) in a short lesson: \(caption). It must last 7–12 seconds and show only that."
    }

    /// Sent with the error when a render fails: the model gets one chance to fix its scene.
    static let fixRequest = """
    The scene failed to render. Here is the end of Manim's error output. Fix the scene so it renders. \
    Keep the same idea and all the rules above. Most failures are merlin_kit functions called with wrong arguments: \
    compare each call with its signature in the brief (names, order, types), and do not give a variable the name of a \
    kit function. Make the scene simpler if the error came from a complex part. Reply with exactly one ```python block and nothing else.
    """
}
