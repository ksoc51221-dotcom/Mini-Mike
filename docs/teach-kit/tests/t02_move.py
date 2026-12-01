import math
from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Speed up, then steady"), caption("Speed rises until the drag balances the push"))
        ax = axes((0, 8, 2), (0, 12, 3), "Time (s)", "v (m/s)")
        c = ax.plot(lambda t: 12 * (1 - math.exp(-0.5 * t)), K_GREEN, "v")
        self.add(ax, c)
        self.play(move_along(c, 0, 8, lambda x, y: f"v = {y:.1f} m/s", run_time=2.5))
        self.wait(0.3)
        self.wait(0.5)
        check(self)
