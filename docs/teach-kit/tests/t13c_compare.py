from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Mitosis vs meiosis"))
        c = compare("Mitosis", ["Makes 2 cells", "Identical to parent", "Body growth and repair"], "Meiosis", ["Makes 4 cells", "Genetically different", "Gametes only", "Halves chromosomes"])
        self.play(reveal_items(c), run_time=2)
        self.wait(0.3)
        self.wait(1.0)
        check(self)
