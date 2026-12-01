from manim import *
from merlin_kit import *


class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("A rise in income shifts demand right"))
        ax = axes((0, 10, 2), (0, 12, 2), "Quantity", "Price", ticks=False)
        d1 = ax.plot(lambda q: 9 - 0.8 * q, K_BLUE, "D₁")
        s = ax.plot(lambda q: 1 + 0.8 * q, K_ORANGE, "S")
        self.play(Create(ax), run_time=0.8)
        self.play(Create(d1.line), Create(s.line), FadeIn(d1.label), FadeIn(s.label), run_time=1)
        e1 = equilibrium(ax, d1, s, "P₁", "Q₁")
        cap = caption("Start: demand D₁ meets supply S")
        self.play(FadeIn(e1), FadeIn(cap), run_time=0.8)
        d2, anim = shift_curve(ax, d1, dx=2, color=K_GREEN, label="D₂")
        self.play(anim, Transform(cap, caption("Higher income: demand shifts right to D₂")))
        e2 = equilibrium(ax, d2, s, "P₂", "Q₂", K_RED)
        self.play(FadeIn(e2), Transform(cap, caption("New equilibrium: price and quantity both rise")))
        area = ax.area_under(d2, 0, e2.x, K_GREEN, base=e2.y)
        self.play(FadeIn(area), Transform(cap, caption("Shaded: consumer surplus at the new price")))
        self.wait(5)
