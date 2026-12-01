from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Concave mirror"))
        r = ray_diagram("mirror", 2, 5, 1)
        self.add(r)
        self.wait(1)
        self.wait(2.2)
        check(self)
