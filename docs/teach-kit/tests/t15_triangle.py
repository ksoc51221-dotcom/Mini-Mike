from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Pythagoras"), caption("a² + b² = c²  →  3² + 4² = 5²"))
        t = triangle(triangle_points(3, 4, 5), ("A", "B", "C"), ("3", "4", "5"), angle_labels=[None, "θ", None], right_at=2)
        self.play(Create(t.tri), run_time=1)
        self.add(t)
        self.wait(1)
        self.wait(1.3)
        check(self)
