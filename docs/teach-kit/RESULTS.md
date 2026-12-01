# Results

Command (via `run_tests.sh`): `PYTHONPATH=<kit>:<kit>/tests <path> -ql --disable_caching --media_dir <kit>/media -o <name>.mp4 <file> TeachScene` (Manim CE 0.22.1).
Every test ends with `check(self)` (tests/common.py): all visible points must lie in x ±6.6, y ±3.6. `media/Tex` was never created, so no LaTeX ran.
`tests/robust.py` (run with the manim python and PYTHONPATH=<kit>) builds every part with odd inputs (empty lists, 1 item, 9 items, sqrt/1/x curves, no forces); 0 failures, including move_along ending exactly at x_to on 0-1 and 0-0.01 axes.

| part (test file) | render s | pass/fail | notes |
|---|---|---|---|
| t01_axes | 2.9 | pass | axes, plot, point, area_under, vline, hline, c2p, title, caption |
| t02_move | 2.7 | pass | move_along with live label; label sits below ascending curves |
| t03_shift | 3.0 | pass | shift_curve, equilibrium x2; guide labels P1/P2 auto-separate |
| t04_flow | 2.9 | pass | flow right, reveal_flow |
| t04b_flow6 | 3.2 | pass | 6 boxes snake into 2 rows |
| t04c_flowdown | 2.6 | pass | 6 boxes down |
| t05_cycle | 2.5 | pass | cycle 4 nodes, reveal_cycle, highlight_step |
| t05b_cycle8 | 2.4 | pass | 8 nodes; long label shrinks slightly |
| t06_forces | 2.6 | pass | force_diagram, resultant (banner + small arrow) |
| t06b_balanced | 2.9 | pass | balanced case |
| t07_circuit | 2.7 | pass | circuit with ammeter, resistor, bulb, switch, voltmeter, current_flow |
| t08_ray_convex | 2.5 | pass | real inverted image, reveal_rays |
| t08b_ray_virtual | 2.2 | pass | object inside F, virtual image |
| t08c_ray_concave | 2.6 | pass | concave lens |
| t08d_ray_mirror | 2.0 | pass | concave mirror; F label may sit under a ray |
| t09_wave | 2.6 | pass | wave, markers, travel |
| t09b_superpose | 2.3 | pass | superpose, reveal_items |
| t10_numberline | 2.3 | pass | number_line, marks, open-ended interval |
| t10b_open | 2.2 | pass | open/closed ends, staggered mark labels |
| t11_timeline | 2.8 | pass | 6 events, reveal_items |
| t11b_timeline8 | 2.4 | pass | 8 events (dense, 3-line labels) |
| t12_steps | 2.6 | pass | equation_steps aligned on =, notes, reveal_steps |
| t13_bars | 2.7 | pass | bar_chart, grow_bars |
| t13b_bars_neg | 2.5 | pass | negative bars grow downward |
| t13c_compare | 2.7 | pass | compare, reveal_items |
| t14_vectors | 2.3 | pass | vector_sum, vector_arrow |
| t15_triangle | 2.3 | pass | triangle_points, triangle, right angle, angle mark |
| t16_tree | 2.7 | pass | tree, 11 nodes |
| t17_particles_gas | 2.5 | pass | particles gas + agitate |
| t17_particles_liquid | 2.5 | pass | liquid |
| t17_particles_solid | 2.4 | pass | solid; last grid row is partial |
| t18_label | 2.4 | pass | label_arrow, highlight |
| t19_surface | 3.0 | pass | surface_plot in ThreeDScene (14x14, no camera motion) |
| t20_misc | 2.3 | pass | title shrink, caption wrap, fit |
| t21_move_scale | 2.9 | pass | axes+curve, number_line, wave, particles, circuit scaled/moved, then point/move_along/interval/travel/agitate/current_flow still land correctly |
| ex_a_economics | 3.3 | pass | composite (a): demand shift, new equilibrium, consumer surplus; 11.1 s video |
| ex_b_physics | 4.0 | pass | composite (b): forces + resultant, then v-t graph with moving point; 10.1 s video |
| ex_c_bio_chem | 3.2 | pass | composite (c): cycle with highlights, then bar chart; 10.7 s video |

Test videos are 3.2-4.5 s long, composites 10.1-11.1 s. Render time stays at 2-4 s because parts are plain Mobjects; the only updaters are UpdateFromAlphaFunc animations.
Parts dropped: none. surface_plot is kept (about 3 s, under the 20 s limit).
Not machine-checked: label overlap. Frames at start, middle and end were viewed by eye for the animated parts.
Known weak spots: 8-node cycles and 8-event timelines are dense; ray_diagram F marks can sit under a ray; resultant() shows the net force as a banner plus small arrow, not an arrow on the body; ax.plot keeps only the longest in-range piece of a curve (so 1/x shows one branch); the font is Helvetica Neue (macOS); axes/number_line/circuit/wave/particles follow .shift/.scale of the whole part through hidden anchor points, but text labels created later use fixed sizes.
