from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Energy released per gram"), caption("Fat stores the most energy"))
        b = bar_chart(["Carbohydrate", "Protein", "Fat", "Alcohol"], [17, 17, 37, 29], y_label="kJ per gram")
        self.play(grow_bars(b))
        self.wait(0.3)
        self.wait(1.5)
        check(self)
