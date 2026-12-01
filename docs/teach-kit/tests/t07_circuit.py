from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Series circuit"), caption("The same current flows through every part"))
        c = circuit(["cell", ("ammeter", None), ("resistor", "R = 4 Ω"), ("bulb", "Lamp"), "switch"], voltmeter=2)
        self.play(FadeIn(c))
        self.play(current_flow(c, run_time=2))
        self.wait(0.3)
        check(self)
