from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Forces on a pushed block"), caption("Push beats friction, so the block speeds up"))
        fd = force_diagram("Block", [("Weight 20 N", 270, 20, K_RED), ("Normal 20 N", 90, 20, K_GREEN),
                                     ("Push 30 N", 0, 30, K_BLUE), ("Friction 10 N", 180, 10, K_ORANGE)])
        self.play(FadeIn(fd.body), *[GrowArrow(a) for a in fd.arrows], *[FadeIn(l) for l in fd.labels])
        r = resultant(fd)
        self.play(FadeIn(r))
        self.wait(0.5)
        self.wait(0.8)
        check(self)
