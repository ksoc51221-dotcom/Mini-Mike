from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Classification"))
        t = tree("Animals", {"Vertebrates": ["Mammals", "Birds", "Fish"], "Invertebrates": {"Insects": ["Ants", "Bees"], "Molluscs": []}})
        self.play(reveal_items(t), run_time=2.5)
        self.wait(0.3)
        self.wait(0.5)
        check(self)
