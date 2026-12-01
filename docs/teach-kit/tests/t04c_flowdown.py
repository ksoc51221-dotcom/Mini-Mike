from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Food chain"))
        f = flow(["Sun", "Grass", "Rabbit", "Fox", "Decomposers", "Soil"], "down")
        self.add(f)
        self.wait(0.5)
        self.wait(2.8)
        check(self)
