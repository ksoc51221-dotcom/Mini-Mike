from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("A very long title that must shrink to fit inside the frame width without clipping at all"))
        self.add(caption("A long caption line that wraps onto a second line because it is much too long to fit on one line of the frame"))
        x = Square(1).shift(RIGHT * 9 + UP * 4)
        self.add(fit(x))
        self.play(highlight(x))
        self.wait(2.2)
        check(self)
