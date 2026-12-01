from manim import *
from merlin_kit import *


class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        t = title("Pushing a block")
        self.add(t)
        fd = force_diagram("Block", [("Weight 20 N", 270, 20, K_RED), ("Normal 20 N", 90, 20, K_GREEN),
                                     ("Push 30 N", 0, 30, K_BLUE), ("Friction 10 N", 180, 10, K_ORANGE)])
        cap = caption("Four forces act on the block")
        self.play(FadeIn(fd.body), LaggedStart(*[GrowArrow(a) for a in fd.arrows], lag_ratio=0.2), FadeIn(cap), run_time=1.5)
        self.play(*[FadeIn(l) for l in fd.labels], run_time=0.6)
        r = resultant(fd)
        self.play(FadeIn(r), Transform(cap, caption("Push minus friction leaves 20 N: the block accelerates")))
        self.wait(1)
        self.play(FadeOut(fd), FadeOut(r), FadeOut(t), Transform(cap, caption("Speed rises steadily while the resultant force acts")))
        self.add(title("Velocity–time graph"))
        ax = axes((0, 5, 1), (0, 10, 2), "t (s)", "v (m/s)")
        c = ax.plot(lambda x: 2 * x, K_GREEN, "v")
        self.play(Create(ax), Create(c.line), FadeIn(c.label), run_time=1)
        self.play(move_along(c, 0, 5, lambda x, y: f"v = {y:.1f} m/s", run_time=3))
        self.wait(1)
