from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Eight events"))
        t = timeline([(str(1900 + 10 * i), "Something notable happened here") for i in range(8)])
        self.add(t)
        self.wait(1)
        self.wait(2.2)
        check(self)
