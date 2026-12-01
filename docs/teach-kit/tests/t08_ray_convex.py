from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Convex lens: object beyond 2F"))
        r = ray_diagram("convex", 2, 5, 1)
        for a in reveal_rays(r):
            self.play(a, run_time=0.6)
        self.wait(0.3)
        check(self)
