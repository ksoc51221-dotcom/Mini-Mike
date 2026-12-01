import math
# run: PYTHONPATH=<kit> python tests/robust.py   (builds every part with odd inputs; no rendering)
from manim import *
from merlin_kit import *
cases = {
 "flow1": lambda: flow(["Only"]), "flow0": lambda: flow([]), "flow7": lambda: flow(list("abcdefg")),
 "cycle2": lambda: cycle(["a","b"]), "cycle9": lambda: cycle(list("abcdefghi")),
 "bars0": lambda: bar_chart(["a","b"],[0,0]), "bars1": lambda: bar_chart(["a"],[5]),
 "tl1": lambda: timeline([("1900","x")]), "tl0": lambda: timeline([]),
 "tree_list": lambda: tree("R", ["a","b"]), "tree_none": lambda: tree("R", None), "tree_dict_list": lambda: tree("R", [{"a":["x"]}, "b"]),
 "eq_noeq": lambda: equation_steps(["abc","def"]), "eq_notes": lambda: equation_steps(["a = b"], ["n1","n2"]),
 "vec_pt": lambda: vector_arrow((0,0),(1,1),"v"), "vec_zero": lambda: vector_arrow((0,0),(0,0),"v"),
 "part1": lambda: particles(1,"solid"), "part_l": lambda: particles(50,"liquid"), "part_g2": lambda: particles(20,"gas",color2=K_RED),
 "wave_half": lambda: wave(1,2,0.5), "wave_big": lambda: wave(5,1,3),
 "nl_none": lambda: number_line(0,1,0.25), "nl_marks": lambda: number_line(-3,3,1,[(0,"zero",K_RED)]),
 "ax_neg": lambda: axes((-5,5,1),(-5,5,1),"x","y"), "ax_float": lambda: axes((0,1,0.1),(0,100,25)), "ax_nolabel": lambda: axes(),
 "force0": lambda: force_diagram("B", []), "force_diag": lambda: force_diagram("", [("a",45,3)]),
 "circ_min": lambda: circuit(["cell"]), "circ6": lambda: circuit(["cell","resistor","bulb","switch","ammeter","open_switch"], voltmeter=1),
 "ray_u_eq_f": lambda: ray_diagram("convex",2,2,1), "ray_big": lambda: ray_diagram("mirror",1,20,3),
 "tri_pts": lambda: triangle([(0,0),(4,0),(1,3)]), "tri_all": lambda: triangle(triangle_points(5,6,7),side_labels=["a","b","c"],angle_labels=["α","β","γ"]),
 "compare_unequal": lambda: compare("A",["1"],"B",["1","2","3"]), "title_empty": lambda: title(""), "cap_empty": lambda: caption(""),
 "superpose": lambda: superpose((1,1.5),(2,0.5)),
 "res_empty": lambda: resultant(force_diagram("B", [])), "bars_empty": lambda: bar_chart([], []), "bars_short_labels": lambda: bar_chart(["a"], [1, 2, 3]),
 "cycle_empty": lambda: cycle([]), "reveal_cycle_empty": lambda: (reveal_cycle(cycle([])), VGroup())[1], "eq_empty": lambda: equation_steps([]),
 "grow_neg": lambda: (grow_bars(bar_chart(["a", "b"], [-1, 2])), VGroup())[1],
 "sqrt_move": lambda: (move_along(axes().plot(lambda x: math.sqrt(x - 3)), 0, 10), VGroup())[1],
 "area_outside": lambda: axes().area_under(axes().plot(lambda x: math.sqrt(x - 3)), 0, 10),
}
bad = 0
for k, f in cases.items():
    try:
        m = f()
        w = m.width; 
        print("ok  ", k, round(m.get_left()[0],1), round(m.get_right()[0],1), round(m.get_bottom()[1],1), round(m.get_top()[1],1))
    except Exception as e:
        bad += 1; print("FAIL", k, type(e).__name__, e)
ax = axes()
c = ax.plot(lambda x: 1/(x-5)); print("asym ok", c.xr)
c = ax.plot(lambda x: math.sqrt(x-3)); print("sqrt ok", c.xr)
c = ax.plot(lambda x: 100+x); print("outside ok", c.xr)
print(equilibrium(ax, ax.plot(lambda x: x), ax.plot(lambda x: 20 - x, x_range=(0, 1))).x)
for rng in ((0, 1, 0.2), (0, 0.01, 0.005)):
    a2 = axes(rng, rng); cv = a2.plot(lambda x: x); seen = []
    an = move_along(cv, rng[0], rng[1], lambda x, y: seen.append(x) or "t"); an.update_function(an.mobject, 1.0)
    print("move_along end", rng[1], seen[-1], "OK" if abs(seen[-1] - rng[1]) < 1e-9 else "FAIL"); bad += abs(seen[-1] - rng[1]) > 1e-9
a3 = axes(); lo_c = a3.plot(lambda x: x, x_range=(2, 6)); hi_c = a3.plot(lambda x: x + 2)
a3.area_under(hi_c, 0, 10, base=lo_c); print("area vs short base OK")
print("fails", bad)
