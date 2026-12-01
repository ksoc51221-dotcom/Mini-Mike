from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Balanced forces"))
        fd = force_diagram("Book", [("Weight", 270, 5), ("Normal", 90, 5)])
        self.add(fd)
        self.play(FadeIn(resultant(fd)))
        self.wait(0.5)
        self.wait(1.8)
        check(self)
