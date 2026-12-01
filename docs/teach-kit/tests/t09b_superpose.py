from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Superposition"), caption("Add the two waves point by point"))
        s = superpose((2, 3))
        self.play(reveal_items(s), run_time=2)
        self.wait(0.5)
        self.wait(0.8)
        check(self)
