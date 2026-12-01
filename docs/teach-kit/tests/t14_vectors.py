from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Adding vectors"), caption("Resultant = 3 right and 4 up"))
        ax = axes((0, 6, 1), (0, 5, 1), "x", "y")
        self.add(ax)
        vs = vector_sum(ax, [((3, 1), "a", K_BLUE), ((1, 3), "b", K_ORANGE)], "a + b")
        self.play(reveal_items(vs), run_time=2)
        self.play(FadeIn(vector_arrow(ax, (2, 1), "c", K_GREEN, start=(3, 0))))
        self.wait(0.3)
        check(self)
