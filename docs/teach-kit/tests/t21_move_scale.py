import math
from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Parts still work after move and scale"))
        ax = axes((0, 8, 2), (0, 8, 2), "x", "y")
        c = ax.plot(lambda x: math.sqrt(x) * 2.4, K_GREEN, "√x")
        g = VGroup(ax, c).scale(0.55).to_edge(LEFT, buff=0.8).shift(UP * 0.3)
        self.add(g, ax.point(4, 4.8, "P", K_YELLOW))
        self.play(move_along(c, 0, 12, lambda x, y: f"{y:.1f}", run_time=2))
        nl = number_line(0, 4, 1, [(1, "one", K_RED), (3, "three", K_GREEN)])
        nl.scale(0.5).move_to([3.3, 1.8, 0])
        self.add(nl, interval(nl, 1, 3, False, True))
        w = wave(1, 2, 2, False).scale(0.5).shift(RIGHT * 3.2 + DOWN * 0.5)
        p = particles(14, "gas", (5.2, 3.2)).scale(0.5).shift(RIGHT * 3.2 + DOWN * 2.0)
        ci = circuit(["cell", "bulb"]).scale(0.4).shift(LEFT * 3.4 + DOWN * 2.2)
        self.add(w, p, ci)
        self.play(travel(w, 2), agitate(p, 2), current_flow(ci, 2))
        self.wait(0.5)
        check(self)
