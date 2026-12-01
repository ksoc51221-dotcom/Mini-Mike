from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Solve 2x + 3 = 11"))
        st = equation_steps(["2x + 3 = 11", "2x = 11 − 3", "2x = 8", "x = 4", "Check: 2(4) + 3 = 11 ✓"], ["", "subtract 3", "simplify", "divide by 2", ""])
        for a in reveal_steps(st):
            self.play(a)
        self.wait(0.3)
        check(self)
