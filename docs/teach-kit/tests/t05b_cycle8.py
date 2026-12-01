from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Krebs cycle"))
        c = cycle(["Acetyl CoA joins", "Citrate", "Isocitrate", "α-Ketoglutarate", "Succinyl CoA", "Succinate", "Fumarate", "Malate"])
        self.add(c)
        self.play(highlight_step(c, 5))
        self.wait(2.7)
        check(self)
