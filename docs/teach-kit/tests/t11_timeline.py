from manim import *
from merlin_kit import *
from common import check

class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        self.add(title("World War II"))
        t = timeline([("1939", "Germany invades Poland"), ("1940", "Battle of Britain"), ("1941", "Pearl Harbor; USA joins"),
                      ("1942", "Battle of Stalingrad begins"), ("1944", "D-Day landings in Normandy"), ("1945", "Germany and Japan surrender")])
        self.play(reveal_items(t), run_time=2.5)
        self.wait(0.5)
        self.wait(0.3)
        check(self)
