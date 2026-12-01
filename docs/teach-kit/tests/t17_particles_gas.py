from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("States of matter: gas"))
        p = particles(36, "gas")
        self.add(p)
        self.play(agitate(p, 2.5))
        self.wait(0.7)
        check(self)
