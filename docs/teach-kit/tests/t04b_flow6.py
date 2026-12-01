from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Six steps, two shapes"))
        f = flow(["Mine ore", "Crush it", "Heat in furnace", "Pour the metal", "Roll into sheets", "Ship to factory"])
        self.play(*reveal_flow(f)[:1])
        for a in reveal_flow(f)[1:]:
            self.play(a, run_time=0.3)
        self.wait(0.2)
        self.wait(0.4)
        check(self)
