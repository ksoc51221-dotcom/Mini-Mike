from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("Highlight and label"))
        b = Circle(radius=1, color=K_BLUE, fill_opacity=0.2)
        self.add(b)
        la = label_arrow(b, "The nucleus", "right", K_YELLOW)
        self.play(FadeIn(la), highlight(b))
        self.play(FadeIn(label_arrow(b, "Membrane", "up", K_GREEN)))
        self.wait(1.3)
        check(self)
