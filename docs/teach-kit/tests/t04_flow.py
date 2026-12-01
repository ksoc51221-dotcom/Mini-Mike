from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("From sunlight to sugar"))
        f = flow(["Light hits the leaf", "Chlorophyll absorbs it", "Water splits", "Glucose is made"])
        for a in reveal_flow(f):
            self.play(a)
        self.wait(0.3)
        check(self)
