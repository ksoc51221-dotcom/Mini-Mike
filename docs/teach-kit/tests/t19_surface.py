from manim import *
from merlin_kit import *
from common import check

class TeachScene(ThreeDScene):
    def construct(self):
        kit_setup(self)
        self.set_camera_orientation(phi=65 * DEGREES, theta=-50 * DEGREES)
        self.add_fixed_in_frame_mobjects(title("z = x² + y²"))
        self.play(Create(surface_plot(lambda x, y: 0.4 * (x * x + y * y) - 1.5)), run_time=1.5)
        self.wait(1)
        self.wait(0.7)
