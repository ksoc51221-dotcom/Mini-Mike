from manim import *
def check(scene, name=""):
    """Test helper: assert every visible mobject point is inside x +-6.6, y +-3.6."""
    bad = []
    for m in scene.get_mobject_family_members():
        if m.get_num_points() == 0:
            continue
        if isinstance(m, VMobject) and m.get_fill_opacity() == 0 and m.get_stroke_opacity() == 0:
            continue
        p = m.get_all_points()
        lo, hi = p.min(axis=0), p.max(axis=0)
        if lo[0] < -6.6 or hi[0] > 6.6 or lo[1] < -3.6 or hi[1] > 3.6:
            bad.append((type(m).__name__, lo[:2].round(2), hi[:2].round(2)))
    assert not bad, f"OUT OF FRAME {name}: {bad[:3]}"
