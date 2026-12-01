from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Solve x² − 4 ≥ 0"), caption("x ≤ −2 or x ≥ 2"))
        nl = number_line(-5, 5, 1, [(-2, "−2", K_RED), (2, "2", K_GREEN)])
        self.play(Create(nl))
        self.play(Create(interval(nl, None, -2, closed_b=True)), Create(interval(nl, 2, None)))
        self.wait(0.5)
        self.wait(0.8)
        check(self)
