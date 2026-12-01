from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("The water cycle"))
        c = cycle(["Evaporation", "Condensation", "Precipitation", "Collection"], center="Water cycle")
        for a in reveal_cycle(c):
            self.play(a, run_time=0.4)
        self.play(highlight_step(c, 2))
        self.wait(0.3)
        self.wait(0.5)
        check(self)
