# merlin_kit API (Manim CE, Text only, no LaTeX)
Header: `from manim import *` then `from merlin_kit import *`. Scene class is `TeachScene(Scene)`. Colours: K_INK K_DIM K_BLUE K_GREEN K_YELLOW K_RED K_PURPLE K_ORANGE.
Frame x ±6.6, y ±3.6. Maths goes in Text as Unicode: x² √ π Δ → ≈ ≤ ≥ × ÷ λ θ Ω v₁ CO₂.

## Basics
kit_setup(scene) -> sets dark background; first line of construct()
title(text) -> VGroup at the top of the frame (one line, shrinks to fit)
caption(text) -> Text at the bottom of the frame (wraps to 2 lines)
fit(m) -> m scaled/shifted back inside the frame
highlight(m, color=K_YELLOW) -> Animation (pulse)
label_arrow(target, text, side="up", color=K_YELLOW) -> VGroup(.arrow, .label); side up/down/left/right
reveal_items(part) -> Animation fading in part.items in turn (compare, timeline, tree, superpose, vector_sum)

## Graphs (maths, economics, physics)
axes(x_range=(0,10,2), y_range=(0,10,2), x_label=None, y_label=None, ticks=True, size=(8.8,4.0)) -> ax (ticks=False hides numbers)
ax.plot(fn, color=K_BLUE, label=None, x_range=None) -> curve (.line .label .fn); label sits at the curve end
ax.point(x, y, label=None, color=K_YELLOW, side="up") -> VGroup(.dot .label)
ax.area_under(curve, x0=None, x1=None, color=K_BLUE, base=0) -> shaded Polygon; base = number or another curve
ax.vline(x, y=None, label=None) -> dashed guide from the x axis up to y, value label under the axis
ax.hline(y, x=None, label=None) -> dashed guide from the y axis across to x, value label left of the axis
ax.c2p(x, y) -> scene point
move_along(curve, x_from, x_to, label_fn=None, color=K_YELLOW, run_time=3) -> Animation, dot + live label; label_fn(x, y) -> str
shift_curve(ax, curve, dx=0, dy=0, color=K_ORANGE, label=None) -> (new_curve, Animation); economics shifts D₁ -> D₂
equilibrium(ax, a, b, p_label="P*", q_label="Q*", color=K_YELLOW) -> VGroup(.x .y .dot) with dashed guides
vector_arrow(ax_or_point, components, label=None, color=K_BLUE, start=(0,0)) -> VGroup(.arrow .label .tail .tip)
vector_sum(ax, [(components, label, color), ...], sum_label="Sum") -> tip-to-tail chain + resultant; .items for reveal_items
number_line(x_min=-5, x_max=5, step=1, marks=[(value, label, color)]) -> nl with Text ticks and labelled dots
interval(nl, a, b, closed_a=True, closed_b=True, color=K_YELLOW) -> thick segment; a or b None = to infinity
equation_steps(lines, notes=None) -> stacked lines (max 7) aligned on "=", note i at the right of line i
reveal_steps(st) -> LIST of Animations, one per line, current line yellow
bar_chart(labels, values, colors=None, y_label=None, value_labels=True) -> chart (max 8 bars, negatives allowed)
grow_bars(chart, run_time=1.5) -> Animation: axes and labels fade in, bars grow

## Diagrams (science, humanities)
flow(labels, direction="right"|"down", colors=None) -> boxes + arrows (max 6; right snakes into 2 rows)
reveal_flow(f) -> LIST of Animations: box, then arrow + next box
cycle(labels, center=None, colors=None) -> 3-8 nodes in a clockwise loop with curved arrows
reveal_cycle(c) -> LIST of Animations, one per node
highlight_step(c, i) -> Animation: node i and its outgoing arrow turn yellow
tree(root, children) -> hierarchy; children = {"A": ["a1","a2"], "B": {}} or a list; max ~12 nodes; .items
timeline(events=[(when, text), ...]) -> up to 8 events; .items
compare(left_title, left_items, right_title, right_items) -> two columns; .items
triangle_points(a, b, c) -> 3 vertices from side lengths (a = BC, b = CA, c = AB)
triangle(points, vertex_labels=("A","B","C"), side_labels=None, angle_labels=None, right_at=None) -> side_labels[i] is opposite vertex i

## Physics, chemistry, biology
force_diagram(body_label="Block", forces=[(name, degrees, magnitude, colour)]) -> .body .arrows .labels; 0 = right, 90 = up
resultant(fd, unit="N") -> corner banner with the net force and a small arrow for its direction
circuit(components=["cell","resistor","bulb","switch","open_switch","ammeter"], voltmeter=None) -> series loop; item or (kind, "label"); voltmeter=index
current_flow(c, run_time=3) -> Animation: dots circulate round the loop
ray_diagram(kind="convex"|"concave"|"mirror", focal_length=2, object_distance=5, object_height=1) -> .setup .object .rays .image
reveal_rays(r) -> LIST of Animations: axis + object, each ray, image
wave(amplitude=1, wavelength=2, n_cycles=2, label_parts=True, color=K_BLUE) -> .line .markers .axis
travel(w, run_time=3, cycles=1) -> Animation: wave moves right, markers fade out
superpose(wavelengths=(2,3), amplitudes=(1,1)) -> wave 1, wave 2 and their sum in three rows; .items
particles(n=30, kind="gas"|"liquid"|"solid", box=(6,3.4), color=K_BLUE, color2=None) -> box of dots; color2 colours half
agitate(p, run_time=3) -> Animation: gas bounces, liquid wobbles, solid vibrates
surface_plot(fn, x_range=(-2,2), y_range=(-2,2), z_scale=1) -> Surface for ThreeDScene (set_camera_orientation first; add title with add_fixed_in_frame_mobjects)

## Rules
1. Never use MathTex, Tex, DecimalNumber, Integer, include_numbers or axis labels from Manim; every label is Text via the kit.
2. One idea per scene, 8 items or fewer, labels of 1-4 words; keep the total run time under about 12 s.
3. Functions that return a LIST (reveal_*) are played one by one: `for a in reveal_flow(f): self.play(a)`.
4. Add static parts with self.add or Create, then animate only changes; swap a caption with `self.play(Transform(cap, caption("new")))`.
5. FadeOut the old picture and its title before the next one. Move or scale axes and number_line BEFORE plotting or marking on them, or group them first (`VGroup(ax, curve)`); then call fit(part).
6. Never loop with updaters or add_updater; use move_along, travel, agitate, current_flow for motion.
