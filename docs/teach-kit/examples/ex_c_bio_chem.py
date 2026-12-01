from manim import *
from merlin_kit import *


class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        t = title("The carbon cycle")
        self.add(t)
        c = cycle(["Photosynthesis", "Plants and animals", "Respiration", "Atmospheric CO₂"], center="Carbon cycle")
        for a in reveal_cycle(c):
            self.play(a, run_time=0.4)
        cap = caption("Carbon moves between the air and living things")
        self.add(cap)
        for i in range(4):
            self.play(highlight_step(c, i), run_time=0.5)
            self.wait(0.4)
        self.play(FadeOut(c), FadeOut(t), Transform(cap, caption("Where the carbon is stored")))
        self.add(title("Carbon stores (GtC)"))
        b = bar_chart(["Atmosphere", "Plants", "Soil", "Fossil fuels"], [830, 560, 1500, 4000], y_label="Gigatonnes of carbon")
        self.play(grow_bars(b))
        self.wait(2.5)
