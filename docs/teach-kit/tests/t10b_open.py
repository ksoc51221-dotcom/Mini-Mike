from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("1 < x ≤ 4"))
        nl = number_line(0, 6, 1, [(1, "1", K_BLUE), (1.5, "close", K_DIM), (4, "4", K_GREEN)])
        self.add(nl, interval(nl, 1, 4, closed_a=False, closed_b=True))
        self.wait(1)
        self.wait(2.2)
        check(self)
