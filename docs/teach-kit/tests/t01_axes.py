from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Supply and demand"), caption("Price falls as quantity rises"))
        ax = axes((0, 10, 2), (0, 10, 2), "Quantity", "Price")
        d = ax.plot(lambda x: 9 - 0.8 * x, K_BLUE, "D")
        s = ax.plot(lambda x: 1 + 0.8 * x, K_ORANGE, "S")
        self.play(Create(ax), run_time=0.8)
        self.play(Create(d.line), Create(s.line), FadeIn(d.label), FadeIn(s.label))
        pt = ax.point(5, 5, "E", K_YELLOW)
        self.play(FadeIn(pt), Create(ax.vline(5, 5, "Q*")), Create(ax.hline(5, 5, "P*")))
        self.play(FadeIn(ax.area_under(d, 0, 5, K_GREEN, base=5)))
        self.add(Text("surplus", font_size=24).move_to(ax.c2p(1.6, 6.5)))
        self.wait(0.5)
        check(self)
