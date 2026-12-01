from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Parts of a wave"), caption("Wavelength is crest to crest"))
        w = wave(1, 2, 2)
        self.play(Create(w.axis), Create(w.line))
        self.play(FadeIn(w.markers))
        self.wait(0.5)
        self.play(travel(w, run_time=1.5))
        check(self)
