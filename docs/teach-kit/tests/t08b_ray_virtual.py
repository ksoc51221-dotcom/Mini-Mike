from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Magnifying glass (object inside F)"))
        r = ray_diagram("convex", 3, 2, 0.8)
        self.play(*reveal_rays(r)[:2])
        for a in reveal_rays(r)[2:]:
            self.play(a, run_time=0.5)
        self.wait(0.3)
        self.wait(0.4)
        check(self)
