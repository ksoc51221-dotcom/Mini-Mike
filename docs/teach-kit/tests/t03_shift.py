from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Demand shifts right"), caption("A rise in income raises demand at every price"))
        ax = axes((0, 10, 2), (0, 10, 2), "Quantity", "Price", ticks=False)
        d1 = ax.plot(lambda q: 9 - 0.8 * q, K_BLUE, "D₁")
        s = ax.plot(lambda q: 1 + 0.8 * q, K_ORANGE, "S")
        self.add(ax, d1, s)
        e1 = equilibrium(ax, d1, s, "P₁", "Q₁")
        self.add(e1)
        d2, anim = shift_curve(ax, d1, dx=2, color=K_GREEN, label="D₂")
        self.play(anim)
        e2 = equilibrium(ax, d2, s, "P₂", "Q₂", K_RED)
        self.play(FadeIn(e2))
        self.wait(0.3)
        self.wait(0.5)
        check(self)
