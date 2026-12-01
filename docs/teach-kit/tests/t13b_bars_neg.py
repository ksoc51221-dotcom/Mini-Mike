from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Profit and loss"))
        b = bar_chart(["Q1", "Q2", "Q3", "Q4"], [4.5, -2, 3, -1.25], colors=[K_GREEN, K_RED, K_GREEN, K_RED], y_label="£ million")
        self.play(grow_bars(b))
        self.wait(1)
        self.wait(0.7)
        check(self)
