import CryptoKit
import Foundation

/// The Python helper library the Manim brief teaches (`merlin_kit.py`): ready-made, LaTeX-free parts (axes, curves, force
/// diagrams, cycles, bar charts ...) so a scene composes them instead of drawing everything from raw Manim.
/// CANONICAL SOURCE: the string below. It is a Swift constant (not a bundle resource) so no lookup can fail in a debug
/// build, the release app or the bare test binary. `Merlin --visuallive` with VISUAL_KITDUMP=<folder> writes it out as
/// a file (to run the Python tests); `TeachKitTests` pins its SHA-256, so an edit must update the pin on purpose.
/// The kit is trusted code: it never passes through `TeachVisuals.checkScene`; scenes may only `from merlin_kit import *`.
enum TeachKit {
    static let fileName = "merlin_kit.py"

    static let source: String = #"""
"""merlin_kit: ready-made, LaTeX-free Manim parts. Every label is Text (Unicode maths: x², √, π, Δ, →)."""
from manim import *
import numpy as np
import math

K_INK, K_DIM = "#F2F2F7", "#9A9CA5"
K_BLUE, K_GREEN, K_YELLOW = "#5AC8FA", "#7DD17A", "#FFE600"
K_RED, K_PURPLE, K_ORANGE = "#FF6B5E", "#B58CFF", "#FFA94D"
K_BG, _PANEL, _FONT = "#17181C", "#26272E", "Helvetica Neue"
_CYCLE = [K_BLUE, K_ORANGE, K_GREEN, K_PURPLE, K_RED, K_YELLOW]
_BOX = (12.6, 5.2, (0.0, -0.15))  # content area: width, height, centre (below the title, above the caption)

class _Part(VGroup):
    """VGroup whose named sub-parts are attributes (.line, .boxes, ...)."""

def _wrap(s, n):
    lines = []
    for para in str(s).split("\n"):
        cur = ""
        for w in para.split():
            if cur and len(cur) + 1 + len(w) > n:
                lines.append(cur)
                cur = w
            else:
                cur = (cur + " " + w).strip()
        lines.append(cur)
    return "\n".join(lines)

def _n(v):
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s.replace("-", "−")

def _s(v):
    return v if isinstance(v, str) else _n(v)

def _txt(s, size=24, color=K_INK, w=None, bold=False, wrap=True):
    """Text that wraps and shrinks to max width w; never empty."""
    s = str(s).strip() or "·"
    if w and wrap:
        s = _wrap(s, max(4, int(w / (0.0068 * size))))
    t = Text(s, font=_FONT, font_size=size, color=color, weight=BOLD if bold else NORMAL, line_spacing=0.8)
    if w and t.width > w:
        t.scale_to_fit_width(w)
    return t

def _p(x, y=0.0):
    return np.array([x, y, 0.0])

def _unit(v):
    v = np.array(v, dtype=float)[:2]
    n = np.linalg.norm(v)
    return np.array([1.0, 0.0, 0.0]) if n < 1e-9 else np.array([v[0] / n, v[1] / n, 0.0])

def _label_at(p, direction, mob, gap=0.12):
    """Put mob just beyond point p in the given direction so its edge never covers p."""
    d = _unit(direction)
    half = abs(d[0]) * mob.width / 2 + abs(d[1]) * mob.height / 2
    return mob.move_to(np.array([p[0], p[1], 0.0]) + d * (gap + half))

def _live(g, a0, b0):
    """Add two hidden anchors to g; returns f(point built now) -> where that point is after g is moved or scaled."""
    A, B = VectorizedPoint(a0), VectorizedPoint(b0)
    g.add(A, B)
    return lambda p: A.get_center() + (np.array(p) - a0) * np.linalg.norm(B.get_center() - A.get_center()) / np.linalg.norm(b0 - a0)


def _fit_box(m, w=_BOX[0], h=_BOX[1], c=_BOX[2]):
    if m.width > w:
        m.scale_to_fit_width(w)
    if m.height > h:
        m.scale_to_fit_height(h)
    return m.move_to([c[0], c[1], 0])

def _box(label, size=24, color=K_BLUE, w=2.4, pad=0.3):
    """Rounded box with wrapped centred text; VGroup with .rect and .text."""
    t = _txt(label, size, K_INK, w - 0.3)
    r = RoundedRectangle(corner_radius=0.14, width=max(t.width + 0.4, 1.0), height=t.height + pad,
                         stroke_color=color, stroke_width=3, fill_color=color, fill_opacity=0.15)
    g = VGroup(r, t)
    g.rect, g.text = r, t
    return g

def _hit(m, d):
    """Point where a ray from the centre of rectangular mobject m in direction d leaves its border."""
    a, b = m.width / 2, m.height / 2
    t = min(a / abs(d[0]) if abs(d[0]) > 1e-9 else 1e9, b / abs(d[1]) if abs(d[1]) > 1e-9 else 1e9)
    return m.get_center() + d * t

def _edge(a, b, gap=0.06):
    """Start and end points on the borders of boxes a and b along the line between them."""
    d = _unit(b.get_center() - a.get_center())
    return _hit(a, d) + d * gap, _hit(b, -d) - d * gap

def _arrow(p, q, color=K_DIM, w=4):
    return Arrow(p, q, buff=0, color=color, stroke_width=w, tip_length=0.22, max_tip_length_to_length_ratio=0.5)

def _dashed(p, q, color=K_DIM):
    return DashedLine(p, q, color=color, stroke_width=3, dash_length=0.12)

def _poly(pts, color, w=4):
    return VMobject(stroke_color=color, stroke_width=w, fill_opacity=0).set_points_as_corners([_p(*q[:2]) for q in pts])

def kit_setup(scene):
    """Call first in construct(): sets the dark background."""
    scene.camera.background_color = K_BG

def title(text):
    """Top title (34 pt, auto-fits) with a small accent bar."""
    t = _txt(text, 34, K_INK, 12.2, True, False).move_to([0, 3.12, 0])
    return VGroup(t, RoundedRectangle(corner_radius=0.03, width=0.9, height=0.06, fill_color=K_BLUE,
                                      fill_opacity=1, stroke_width=0).move_to([0, 2.72, 0]))

def caption(text):
    """Bottom caption (26 pt, wraps to 2 lines, auto-fits)."""
    c = _txt(text, 26, K_DIM, 12.2)
    return c.move_to([0, -3.45 + c.height / 2, 0])

def fit(mobject):
    """Scale down and shift mobject so it sits inside the frame; returns it."""
    if mobject.width > 13:
        mobject.scale_to_fit_width(13)
    if mobject.height > 7.2:
        mobject.scale_to_fit_height(7.2)
    dx = min(0, 6.6 - mobject.get_right()[0]) + max(0, -6.6 - mobject.get_left()[0])
    dy = min(0, 3.6 - mobject.get_top()[1]) + max(0, -3.6 - mobject.get_bottom()[1])
    return mobject.shift([dx, dy, 0])

def highlight(mobject, color=K_YELLOW):
    """Pulse animation: briefly enlarge and tint the mobject."""
    return Indicate(mobject, color=color, scale_factor=1.15)

def label_arrow(target, text, side="up", color=K_YELLOW):
    """Label with a short arrow pointing at target from side ('up','down','left','right'); keeps inside frame."""
    d = {"up": UP, "down": DOWN, "left": LEFT, "right": RIGHT}[side]
    c = target.get_center()
    tip = c + d * (abs(d[0]) * target.width / 2 + abs(d[1]) * target.height / 2 + 0.1)
    tail = tip + d * 0.9
    lab = _label_at(tail, d, _txt(text, 26, color, 5.0), 0.08)
    arr = _arrow(tail, tip, color)
    g = VGroup(arr, lab)
    g.arrow, g.label = arr, lab
    return fit(g)

class _Axes(VGroup):
    """Labelled Text-only axes. Methods: plot, point, area_under, vline, hline, c2p."""

    def __init__(self, x_range, y_range, x_label, y_label, ticks, size):
        super().__init__()
        self.xr, self.yr = tuple(x_range), tuple(y_range)
        x0, x1, xs = self.xr
        y0, y1, ys = self.yr
        W, H = size
        self._o, self._t = VectorizedPoint(_p(0.35 - W / 2, -0.1 - H / 2)), VectorizedPoint(_p(0.35 + W / 2, -0.1 + H / 2))
        self.add(self._o, self._t)
        ax, ay = min(max(0, x0), x1), min(max(0, y0), y1)
        self.ax_pt = (ax, ay)
        xl = Line(self.c2p(x0, ay), self.c2p(x1, ay), color=K_DIM, stroke_width=3).add_tip(tip_length=0.2, tip_width=0.16)
        yl = Line(self.c2p(ax, y0), self.c2p(ax, y1), color=K_DIM, stroke_width=3).add_tip(tip_length=0.2, tip_width=0.16)
        self.add(xl, yl)
        self._guides = []
        self._padx, self._pady = 0.3, 0.3
        if ticks:
            wmax = 0.2
            for k, (r0, r1, st) in enumerate((self.xr, self.yr)):
                n = int(round((r1 - r0) / st)) + 1
                pos = (lambda v: self.c2p(v, ay)) if k == 0 else (lambda v: self.c2p(ax, v))
                perp, off = (UP, DOWN) if k == 0 else (RIGHT, LEFT)
                for i in range(n):
                    v = r0 + i * st
                    self.add(Line(pos(v) + 0.07 * perp, pos(v) - 0.07 * perp, color=K_DIM, stroke_width=3))
                    if i % (1 + n // (10 if k == 0 else 8)) == 0 and not (k and v == ay and ax == 0 and x0 == 0):
                        t = _txt(_n(v), 24, K_DIM)
                        self.add(t.move_to(pos(v) + off * (0.3 if k == 0 else 0.14 + t.width / 2)))
                        wmax = max(wmax, t.width if k else 0)
            self._padx, self._pady = 0.65, 0.2 + wmax + 0.15
        if x_label:
            t = _txt(x_label, 26, K_INK)
            t.next_to(self.c2p(x1, ay), RIGHT, buff=0.25)
            if t.get_right()[0] > 6.4:
                t.next_to(self.c2p(x1, ay), UP, buff=0.2).align_to(self.c2p(x1, ay), RIGHT)
            self.add(t)
        if y_label:
            t = _txt(y_label, 26, K_INK).next_to(self.c2p(ax, y1), UP, buff=0.4)
            t.shift(RIGHT * max(0, -6.3 - t.get_left()[0]))
            self.add(t)

    def c2p(self, x, y):
        """Data coordinates -> scene point."""
        o, t = self._o.get_center(), self._t.get_center()
        return o + _p((x - self.xr[0]) / (self.xr[1] - self.xr[0]) * (t[0] - o[0]), (y - self.yr[0]) / (self.yr[1] - self.yr[0]) * (t[1] - o[1]))

    def _avoid(self, t, vertical):
        """Nudge guide label t along its axis until it clears earlier guide labels."""
        i, j = (1, 0) if vertical else (0, 1)  # i = nudge axis, j = other axis
        lo = lambda m, k: m.get_critical_point(DOWN if k else LEFT)[k]
        hi = lambda m, k: m.get_critical_point(UP if k else RIGHT)[k]
        for o in self._guides:
            if lo(t, i) < hi(o, i) + 0.12 and hi(t, i) > lo(o, i) - 0.12 and lo(t, j) < hi(o, j) and hi(t, j) > lo(o, j):
                up = lo(t, i) + hi(t, i) >= lo(o, i) + hi(o, i)
                t.shift((UP if vertical else RIGHT) * ((hi(o, i) - lo(t, i) + 0.12) if up else -(hi(t, i) - lo(o, i) + 0.12)))
        self._guides.append(t)
        return t

    def _clip(self, y):
        return min(max(y, self.yr[0]), self.yr[1])

    def plot(self, fn, color=K_BLUE, label=None, x_range=None):
        """Plot fn(x) (the part inside the y range); returns a curve with .line/.label/.fn."""
        a, b = (x_range or self.xr)[:2]
        xs = np.linspace(a, b, 321)
        y0, y1 = self.yr[:2]

        def val(x):
            try:
                v = float(fn(x))
            except Exception:
                return None
            return v if math.isfinite(v) else None

        runs, cur = [], []
        for x in xs:
            v = val(x)
            if v is not None and y0 - 1e-6 <= v <= y1 + 1e-6:
                cur.append((x, v))
            else:
                runs.append(cur)
                cur = []
        pts = max(runs + [cur], key=len)
        if len(pts) < 2:
            pts = [(a, y0), (a + 1e-3, y0)]
        sc = [self.c2p(x, y) for x, y in pts]
        line = VMobject(stroke_color=color, stroke_width=5, fill_opacity=0).set_points_as_corners(sc)
        c = _Part(line)
        c.line, c.fn, c.ax, c.xr, c.color, c.label = line, fn, self, (pts[0][0], pts[-1][0]), color, None
        if label:
            k = int(0.9 * (len(sc) - 1))
            t = sc[min(k + 1, len(sc) - 1)] - sc[max(k - 1, 0)]
            nrm = _unit([-t[1], t[0]])
            if nrm[0] < 0 or (abs(nrm[0]) < 0.3 and nrm[1] < 0):
                nrm = -nrm
            lab = _label_at(sc[k], nrm, _txt(label, 26, color), 0.1)
            lo, hi = self.c2p(*[self.xr[0], y0])[:2], self.c2p(self.xr[1], y1)[:2]
            lab.shift(_p(max(0, lo[0] - lab.get_left()[0]) + min(0, hi[0] + 0.7 - lab.get_right()[0]),
                         max(0, lo[1] - lab.get_bottom()[1]) + min(0, hi[1] + 0.3 - lab.get_top()[1])))
            c.label = lab
            c.add(lab)
        return c

    def point(self, x, y, label=None, color=K_YELLOW, side="up"):
        """Dot at data (x, y) with optional label on side 'up','down','left','right','ur','ul','dr','dl'."""
        d = {"ur": (1, 1), "ul": (-1, 1), "dr": (1, -1), "dl": (-1, -1), "up": (0, 1), "down": (0, -1), "left": (-1, 0), "right": (1, 0)}.get(side, (0, 1))
        dot = Dot(self.c2p(x, y), radius=0.12, color=color)
        g = VGroup(dot)
        g.dot, g.label = dot, None
        if label:
            g.label = _label_at(self.c2p(x, y), d, _txt(label, 26, color), 0.14)
            g.add(g.label)
        return g

    def area_under(self, curve, x0=None, x1=None, color=K_BLUE, base=0):
        """Shaded area between curve and base (a number or another curve) from x0 to x1."""
        lims = [curve.xr] + ([base.xr] if hasattr(base, "xr") else [])
        lo, hi = max(r[0] for r in lims), min(r[1] for r in lims)
        a, b = [min(max(v, lo), hi) for v in (lo if x0 is None else x0, hi if x1 is None else x1)]
        xs = np.linspace(a, b, 48)
        bf = base.fn if hasattr(base, "fn") else (lambda x: base)
        top = [self.c2p(x, self._clip(curve.fn(x))) for x in xs]
        bot = [self.c2p(x, self._clip(bf(x))) for x in xs[::-1]]
        return Polygon(*(top + bot), stroke_width=0, fill_color=color, fill_opacity=0.4)

    def _guide(self, p, q, label, color, at, vertical):
        g = VGroup(_dashed(p, q, color))
        g.line, g.label = g[0], None
        if label is not None:
            t = _txt(_s(label), 26, color)
            g.label = self._avoid(t.move_to(at(t)), vertical)
            g.add(g.label)
        return g

    def vline(self, x, y=None, label=None, color=K_DIM):
        """Dashed guide from the x axis up to height y (default: top); label sits under the axis."""
        p = self.c2p(x, self.ax_pt[1])
        return self._guide(p, self.c2p(x, self.yr[1] if y is None else y), label, color, lambda t: p + DOWN * self._padx, False)

    def hline(self, y, x=None, label=None, color=K_DIM):
        """Dashed guide from the y axis across to x (default: right edge); label sits left of the axis."""
        p = self.c2p(self.ax_pt[0], y)
        return self._guide(p, self.c2p(self.xr[1] if x is None else x, y), label, color, lambda t: p + LEFT * (self._pady + t.width / 2 - 0.15), True)

def axes(x_range=(0, 10, 2), y_range=(0, 10, 2), x_label=None, y_label=None, ticks=True, size=(8.8, 4.0)):
    """Labelled axes (Text numbers when ticks=True); use ax.plot/point/area_under/vline/hline/c2p."""
    return _Axes(x_range, y_range, x_label, y_label, ticks, size)

def move_along(curve, x_from, x_to, label_fn=None, color=K_YELLOW, run_time=3):
    """Animation: a dot travels along curve; label_fn(x, y) -> text is shown live beside it."""
    ax = curve.ax
    dot, lab = Dot(radius=0.13, color=color), _txt("·", 26, color)
    g, last = VGroup(dot, lab), [None]

    def upd(m, a):
        lo, hi = curve.xr
        x = min(max(x_from + (x_to - x_from) * a, lo), hi)
        y = curve.fn(x)
        x2 = x + (hi - lo) * 1e-3 if x < hi else x - (hi - lo) * 1e-3
        p, q = ax.c2p(x, y), ax.c2p(x2, curve.fn(x2))
        rising = (q[1] - p[1]) * (1 if x2 > x else -1) >= 0
        m[0].move_to(p)
        if label_fn:
            s = str(label_fn(x, y))
            if s != last[0]:
                last[0] = s
                m[1].become(_txt(s, 26, color))
            _label_at(p, [1, -1] if rising else [1, 1], m[1], 0.16)
            m[1].shift(LEFT * max(0, m[1].get_right()[0] - 6.4))
        else:
            m[1].set_opacity(0)

    return UpdateFromAlphaFunc(g, upd, run_time=run_time, rate_func=smooth)

def shift_curve(ax, curve, dx=0, dy=0, color=K_ORANGE, label=None):
    """Returns (new_curve, animation): a copy of curve slides by (dx, dy) in data units and gets a label."""
    f = curve.fn
    new = ax.plot(lambda x: f(x - dx) + dy, color, label)
    parts = [ReplacementTransform(curve.line.copy(), new.line), curve.line.animate.set_stroke(opacity=0.4)]
    if new.label is not None:
        parts.append(FadeIn(new.label, shift=RIGHT * 0.3 * np.sign(dx or 1)))
    return new, AnimationGroup(*parts, run_time=1.5)

def equilibrium(ax, a, b, p_label="P*", q_label="Q*", color=K_YELLOW):
    """Where curves a and b cross: dot + dashed guides labelled on the axes; has .x, .y, .dot."""
    lo, hi = max(a.xr[0], b.xr[0]), min(a.xr[1], b.xr[1])
    xs = np.linspace(lo, hi, 400)
    d = [a.fn(x) - b.fn(x) for x in xs]
    k = next((i for i in range(399) if d[i] == 0 or d[i] * d[i + 1] < 0), int(np.argmin(np.abs(d))))
    l, h = xs[k], xs[min(k + 1, 399)]
    for _ in range(40):
        m = (l + h) / 2
        if (a.fn(l) - b.fn(l)) * (a.fn(m) - b.fn(m)) <= 0:
            h = m
        else:
            l = m
    x = (l + h) / 2
    y = a.fn(x)
    v, hz, dot = ax.vline(x, y, q_label, color), ax.hline(y, x, p_label, color), ax.point(x, y, None, color)
    g = VGroup(v, hz, dot)
    g.x, g.y, g.dot = x, y, dot
    return g

def flow(labels, direction="right", colors=None):
    """Up to 6 boxes joined by arrows, direction 'right' (snakes into 2 rows if >4) or 'down'."""
    labels = list(labels)[:6] or ["·"]
    n = len(labels)
    per = 1 if direction == "down" else (n if n <= 4 else 3)
    bw = 3.4 if direction == "down" else min(2.9, (12.0 - (per - 1) * 0.9) / per)
    boxes = [_box(t, 24, (colors or _CYCLE)[i % len(colors or _CYCLE)], bw, 0.2 if direction == "down" else 0.3) for i, t in enumerate(labels)]
    W, H = bw, max(b.rect.height for b in boxes)
    gx, gy = 0.9, (min(0.75, max(0.4, (5.0 - n * H) / max(n - 1, 1))) if direction == "down" else 0.8)
    for i, b in enumerate(boxes):
        b.rect.stretch_to_fit_width(W).stretch_to_fit_height(H)
        r, c = divmod(i, per)
        c = per - 1 - c if r % 2 else c
        b.move_to([(c - (per - 1) / 2) * (W + gx), -r * (H + gy), 0])
    _fit_box(VGroup(*boxes))
    arrows = [_arrow(*_edge(boxes[i], boxes[i + 1]), K_DIM) for i in range(n - 1)]
    f = _Part(*boxes, *arrows)
    f.boxes, f.arrows = VGroup(*boxes), VGroup(*arrows)  # mobjects, so self.add(f.arrows) works
    return f

def reveal_flow(f):
    """List of animations, one per step (play them in order): box, then arrow + next box."""
    out = [FadeIn(f.boxes[0], shift=UP * 0.2)]
    for a, b in zip(f.arrows, f.boxes[1:]):
        out.append(AnimationGroup(GrowArrow(a), FadeIn(b, shift=UP * 0.2), lag_ratio=0.4, run_time=0.7))
    return out

def cycle(labels, center=None, colors=None):
    """3-8 labelled nodes in a clockwise loop with curved arrows; optional centre text."""
    labels = list(labels)[:8] or ["·", "·", "·"]
    n = len(labels)
    bw = 2.6 if n <= 5 else 2.2
    nodes = []
    for i, t in enumerate(labels):
        b = _box(t, 24, (colors or _CYCLE)[i % len(colors or _CYCLE)], bw)
        b.col = (colors or _CYCLE)[i % len(colors or _CYCLE)]
        ang = math.radians(90 - 360 * i / n)
        nodes.append(b.move_to([4.5 * math.cos(ang), 2.05 * math.sin(ang) - 0.15, 0]))
    arrows = []
    for i in range(n):
        p, q = _edge(nodes[i], nodes[(i + 1) % n], 0.1)
        arrows.append(CurvedArrow(p, q, angle=-0.45, color=K_DIM, stroke_width=4, tip_length=0.22))
    c = _Part(*nodes, *arrows)
    c.nodes, c.arrows, c.centre = VGroup(*nodes), VGroup(*arrows), None
    if center:
        c.centre = _txt(center, 28, K_DIM, 3.4, True).move_to([0, -0.15, 0])
        c.add(c.centre)
    return c

def reveal_cycle(c):
    """List of animations (play in order): each node appears with the arrow that leads to it."""
    out = [FadeIn(c.nodes[0], shift=UP * 0.2)]
    if c.centre is not None:
        out[0] = AnimationGroup(out[0], FadeIn(c.centre))
    for i in range(1, len(c.nodes)):
        out.append(AnimationGroup(Create(c.arrows[i - 1]), FadeIn(c.nodes[i], shift=UP * 0.2), lag_ratio=0.4, run_time=0.7))
    out.append(Create(c.arrows[-1], run_time=0.6))
    return out

def highlight_step(c, i):
    """Animation: node i (and the arrow leaving it) lights up yellow, all others return to normal."""
    out = []
    for k, nd in enumerate(c.nodes):
        on = k == i % len(c.nodes)
        out.append(nd.rect.animate.set_stroke(K_YELLOW if on else nd.col).set_fill(K_YELLOW if on else nd.col, 0.35 if on else 0.15))
        out.append(c.arrows[k].animate.set_color(K_YELLOW if on else K_DIM))
    return AnimationGroup(*out, run_time=0.5)

def reveal_items(part):
    """Animation: fade in part.items one after another (compare, timeline, tree, superpose, vector_sum)."""
    st = getattr(part, "static", None)
    return LaggedStart(*[FadeIn(i, shift=UP * 0.15) for i in ([st] if st else []) + list(part.items)], lag_ratio=0.35)

def force_diagram(body_label="Block", forces=(), size=(2.0, 1.2)):
    """Box with labelled force arrows; forces=[(name, angle_degrees, magnitude, colour)], 0 = right, 90 = up."""
    fs = [tuple(f) + (K_BLUE,) if len(f) < 4 else tuple(f) for f in forces]
    rect = Rectangle(width=size[0], height=size[1], stroke_color=K_INK, stroke_width=4, fill_color=_PANEL, fill_opacity=1)
    body = VGroup(rect, _txt(body_label, 26, K_INK, size[0] - 0.2) if body_label else VGroup())
    body.rect = rect
    body.move_to([0, -0.1, 0])
    cs = [(abs(math.cos(math.radians(a))) * abs(m) + 1e-9, abs(math.sin(math.radians(a))) * abs(m) + 1e-9) for _, a, m, _ in fs]
    unit = min([2.6 / (max(abs(f[2]) for f in fs) or 1)] + [min(3.2 / c, 1.45 / s) for c, s in cs]) if fs else 1
    arrows, labels = [], []
    for name, deg, mag, col in fs:
        d = np.array([math.cos(math.radians(deg)), math.sin(math.radians(deg)), 0])
        p = _hit(rect, d)
        q = p + d * max(0.8, abs(mag) * unit)
        arrows.append(_arrow(p, q, col, 7))
        labels.append(_label_at(q, d, _txt(name, 26, col, 3.6), 0.1))
    g = _Part(body, *arrows, *labels)
    g.body, g.arrows, g.labels, g.forces, g.unit = body, VGroup(*arrows), VGroup(*labels), fs, unit
    return g

def resultant(fd, unit="N", color=K_PURPLE):
    """Corner banner 'Resultant: x N' plus a small arrow showing the net direction (0 = balanced)."""
    net = sum(m * np.array([math.cos(math.radians(a)), math.sin(math.radians(a))]) for _, a, m, _ in fd.forces)
    mag = float(np.linalg.norm(net))
    balanced = mag < 1e-9 + 0.02 * max([abs(f[2]) for f in fd.forces] + [0])
    ban = _txt("Resultant: 0 (balanced)" if balanced else f"Resultant: {_n(mag)} {unit}", 28, color, 6, True)
    ban.move_to([-6.3 + ban.width / 2, 2.4, 0])
    g = VGroup(ban)
    g.banner, g.arrow = ban, None
    if not balanced:
        p = ban.get_right() + RIGHT * 0.9
        g.arrow = _arrow(p, p + _unit(net) * 0.8, color, 7)
        g.add(g.arrow)
    return g

def circuit(components=("cell", "switch", "bulb"), voltmeter=None):
    """Series loop of 'cell','resistor','bulb','switch','open_switch','ammeter'; item or (kind, label); voltmeter=index to put V across."""
    W, H = 8.8, 3.4
    cs = [_p(-W / 2, H / 2 - 0.1), _p(W / 2, H / 2 - 0.1), _p(W / 2, -H / 2 - 0.1), _p(-W / 2, -H / 2 - 0.1)]
    edges = [(cs[i], cs[(i + 1) % 4], [W, H, W, H][i]) for i in range(4)]
    P = 2 * (W + H)
    cum = [0, W, W + H, 2 * W + H, P]

    def pt(s):
        s %= P
        for i, (a, b, L) in enumerate(edges):
            if s <= cum[i + 1] + 1e-9:
                return a + (b - a) * (s - cum[i]) / L
        return cs[0]

    def between(s0, s1):
        if s1 < s0:
            s1 += P
        return [pt(s0)] + [pt(c) for c in cum[:4] + [c + P for c in cum[:4]] if s0 < c < s1] + [pt(s1)]

    items = [(c, None) if isinstance(c, str) else c for c in components][:6]
    n = len(items)
    ss = []
    for i in range(n):
        s = (i + 0.5) * P / n
        for c in cum[:4]:
            if abs(s - c) < 1.1:
                s = c + 1.1 if s >= c else c - 1.1
        ss.append(s % P)
    parts, wires = [], []
    for i, ((kind, lab), s) in enumerate(zip(items, ss)):
        c = pt(s)
        t = _unit(pt(s + 0.1) - pt(s - 0.1))
        nr = np.array([-t[1], t[0], 0])
        M = lambda x, y=0: c + x * t + y * nr
        ln = lambda *q: Line(M(*q[:2]), M(*q[2:]), color=K_INK, stroke_width=4)
        meter = lambda txt, ctr: [Circle(0.3, color=K_INK, stroke_width=4, fill_color=_PANEL, fill_opacity=1).move_to(ctr), _txt(txt, 26, K_INK).move_to(ctr)]
        h = {"cell": 0.1, "bulb": 0.3, "ammeter": 0.3}.get(kind, 0.35)
        g = VGroup(ln(-0.5, 0, -h, 0), ln(h, 0, 0.5, 0))
        if kind == "cell":
            g.add(ln(-0.1, 0.17, -0.1, -0.17), ln(0.1, 0.32, 0.1, -0.32).set_stroke(width=8))
        elif kind == "resistor":
            g.add(Polygon(M(-.35, .16), M(.35, .16), M(.35, -.16), M(-.35, -.16), color=K_INK, stroke_width=4))
        elif kind == "bulb":
            g.add(Circle(0.3, color=K_YELLOW, stroke_width=4).move_to(c), ln(-.21, .21, .21, -.21), ln(-.21, -.21, .21, .21))
        elif kind == "ammeter":
            g.add(*meter("A", c))
        else:  # switch (closed) / open_switch
            g.add(ln(-0.35, 0, *((0.3, 0.38) if kind == "open_switch" else (0.35, 0))), Dot(M(-0.35), radius=0.06, color=K_INK), Dot(M(0.35), radius=0.06, color=K_INK))
        if lab:
            g.add(_label_at(c, nr, _txt(lab, 26, K_INK, 2.4), 0.4))
        if voltmeter == i:
            g.add(ln(-.5, 0, -.5, -1.15), ln(.5, 0, .5, -1.15), ln(-.5, -1.15, -.3, -1.15), ln(.3, -1.15, .5, -1.15), *meter("V", M(0, -1.15)))
        parts.append(g)
    order = sorted(range(n), key=lambda i: ss[i])
    for a, b in zip(order, order[1:] + order[:1]):
        wires.append(_poly(between(ss[a] + 0.5, ss[b] - 0.5), K_DIM, 4))
    g = _Part(*wires, *parts)
    f = _live(g, cs[0], cs[2])
    g.parts, g.length, g.pt = parts, P, lambda s: f(pt(s))
    return g

def current_flow(circ, run_time=3, n=10):
    """Animation: n yellow dots drift once round the loop (use closed 'switch', not 'open_switch')."""
    dots = VGroup(*[Dot(radius=0.08, color=K_YELLOW) for _ in range(n)])

    def upd(m, a):
        for k, d in enumerate(m):
            d.move_to(circ.pt((a + k / n) * circ.length))

    return UpdateFromAlphaFunc(dots, upd, run_time=run_time, rate_func=linear)

def ray_diagram(kind="convex", focal_length=2.0, object_distance=5.0, object_height=1.0):
    """Principal axis, 'convex'/'concave' lens or 'mirror' (concave), F marks, object, 3 standard rays, image."""
    f, u, h = abs(focal_length), object_distance, object_height
    if abs(u - f) < 0.08 * f:
        u = f * 1.1
    lens = kind != "mirror"
    v = -u * f / (u + f) if kind == "concave" else 1 / (1 / f - 1 / u)
    xi, hi = (v if lens else -v), -h * v / u
    ym = 1.3 * max(h, abs(hi))
    if kind == "convex":
        rays = [(h, (f, -h)), (0, (u, -h)), (-h * f / (u - f), (1, 0))]
    elif kind == "concave":
        rays = [(h, (f, h)), (0, (u, -h)), (h * f / (f + u), (1, 0))]
    else:
        rays = [(h, (-f, -h)), (-h * f / (u - f), (-1, 0)), (0, (-u, -h))]
    rays = [r for r in rays if abs(r[0]) <= ym][:3]
    xs = [-u, xi, f, -f, 0]
    span = max(xs) - min(xs)
    xend = max(xs) + 0.25 * span if lens else min(xs) - 0.25 * span
    xs.append(xend)
    sc = min(11.0 / (max(xs) - min(xs)), 4.0 / (2 * ym))
    mid = (max(xs) + min(xs)) / 2
    X = lambda x, y: _p((x - mid) * sc, -0.1 + y * sc)
    virtual = v < 0
    axis = Line(X(min(xs) - 0.3, 0), X(max(xs) + 0.3, 0), color=K_DIM, stroke_width=3)
    setup = VGroup(axis)
    if lens:
        ch = 0.25 * (1 if kind == "convex" else -1)
        for sg in (1, -1):
            tip = X(0, sg * ym)
            setup.add(_poly([tip + _p(-0.18, -sg * ch), tip, tip + _p(0.18, -sg * ch)], K_BLUE, 4))
        setup.add(Line(X(0, -ym), X(0, ym), color=K_BLUE, stroke_width=5))
    else:
        setup.add(Line(X(0, -ym), X(0, ym), color=K_BLUE, stroke_width=6))
        for k in range(-5, 5):
            y0 = X(0, ym * (k + 0.5) / 5)
            setup.add(Line(y0, y0 + _p(0.2, 0.2), color=K_BLUE, stroke_width=3))
    for fx in (f, -f) if lens else (-f,):
        fp = X(fx, 0)
        setup.add(Line(fp + 0.09 * UP, fp + 0.09 * DOWN, color=K_DIM, stroke_width=3), _txt("F", 24, K_DIM).move_to(fp + 0.4 * DOWN))
    obj = Arrow(X(-u, 0), X(-u, h), buff=0, color=K_BLUE, stroke_width=6, tip_length=0.2)
    obj_lab = _label_at(X(-u, h), LEFT, _txt("Object", 24, K_BLUE), 0.08)
    img = Arrow(X(xi, 0), X(xi, hi), buff=0, color=K_ORANGE, stroke_width=6, tip_length=0.2).set_stroke(opacity=0.6 if virtual else 1)
    img_lab = _txt("Image (virtual)" if virtual else "Image", 24, K_ORANGE)
    img_lab.move_to(X(xi, 0) + 0.8 * DOWN) if virtual else _label_at(X(xi, hi), DOWN if hi < 0 else UP, img_lab, 0.05)
    out = []
    for (yh, d), col in zip(rays, (K_YELLOW, K_GREEN, K_RED)):
        H = X(0, yh)
        g = VGroup(Line(X(-u, h), H, color=col, stroke_width=4))
        if virtual:
            k = xend / d[0]
            if d[1]:
                k = min(k, (math.copysign(1.2 * ym, d[1]) - yh) / d[1])
            g.add(Line(H, X(k * d[0], yh + d[1] * k), color=col, stroke_width=4), _dashed(H, X(xi, hi), col))
        else:
            g.add(Line(H, X(xi, hi), color=col, stroke_width=4))
        out.append(g)
    r = _Part(setup, obj, obj_lab, *out, img, img_lab)
    r.setup, r.object, r.rays, r.image, r.v, r.virtual = VGroup(setup, obj_lab), obj, out, VGroup(img, img_lab), v, virtual
    return r

def reveal_rays(r):
    """List of animations (play in order): axis + object, each ray, then the image."""
    return [AnimationGroup(FadeIn(r.setup), GrowArrow(r.object))] + [Create(g, run_time=1.0) for g in r.rays] + [FadeIn(r.image)]

def _sine(a, wl, x0, total, phase=0.0, n=160):
    xs = np.linspace(0, total, n)
    return [_p(x0 + x, a * math.sin(2 * math.pi * (x - phase) / wl)) for x in xs]

def wave(amplitude=1.0, wavelength=2.0, n_cycles=2, label_parts=True, color=K_BLUE):
    """Sine wave with dashed rest line; label_parts adds amplitude and wavelength markers."""
    wl = min(4.0, 9.0 / n_cycles)
    amp = min(1.2, max(0.4, wl * amplitude / wavelength))
    total, x0, cy = wl * n_cycles, -wl * n_cycles / 2, -0.2
    pts = [p + _p(0, cy) for p in _sine(amp, wl, x0, total)]
    line = VMobject(stroke_color=color, stroke_width=5, fill_opacity=0).set_points_as_corners(pts)
    axis = _dashed(_p(x0 - 0.2, cy), _p(x0 + total + 0.2, cy), K_DIM)
    mk = VGroup()
    if label_parts:
        cx = x0 + wl / 4
        mk.add(_dashed(_p(x0 - 0.3, cy + amp), _p(cx, cy + amp), K_DIM))
        mk.add(DoubleArrow(_p(x0 - 0.3, cy), _p(x0 - 0.3, cy + amp), buff=0, color=K_GREEN, stroke_width=4, tip_length=0.18))
        mk.add(_label_at(_p(x0 - 0.3, cy + amp / 2), LEFT, _txt("amplitude", 24, K_GREEN), 0.1))
        if n_cycles >= 1.25:
            yy = cy + amp + 0.5
            mk.add(_dashed(_p(cx, cy + amp), _p(cx, yy), K_DIM), _dashed(_p(cx + wl, cy + amp), _p(cx + wl, yy), K_DIM))
            mk.add(DoubleArrow(_p(cx, yy), _p(cx + wl, yy), buff=0, color=K_ORANGE, stroke_width=4, tip_length=0.18))
            mk.add(_label_at(_p(cx + wl / 2, yy), UP, _txt("wavelength λ", 24, K_ORANGE), 0.08))
    g = _Part(axis, line, mk)
    g.line, g.markers, g.axis, g.par, g.map = line, mk, axis, (amp, wl, x0, total, cy), _live(g, _p(x0, cy), _p(x0 + total, cy))
    return g

def travel(w, run_time=3, cycles=1):
    """Animation: the wave moves right by `cycles` wavelengths (markers fade out first)."""
    amp, wl, x0, total, cy = w.par

    def upd(m, a):
        m.set_points_as_corners([w.map(p + _p(0, cy)) for p in _sine(amp, wl, x0, total, a * wl * cycles)])

    return AnimationGroup(FadeOut(w.markers, run_time=0.4), UpdateFromAlphaFunc(w.line, upd, run_time=run_time, rate_func=linear))

def superpose(wavelengths=(2.0, 3.0), amplitudes=(1.0, 1.0)):
    """Three stacked traces: wave 1, wave 2 and their sum; .items = the three rows (for reveal_items)."""
    (w1, w2), (a1, a2) = wavelengths, amplitudes
    L = 3 * max(w1, w2)
    sx, sy = 9.4 / L, 0.75 / (a1 + a2)
    rows, lines = [], []
    for y, name, col, fn in ((1.55, "Wave 1", K_BLUE, lambda x: a1 * math.sin(2 * math.pi * x / w1)),
                             (0.0, "Wave 2", K_ORANGE, lambda x: a2 * math.sin(2 * math.pi * x / w2)),
                             (-1.55, "Sum", K_GREEN, lambda x: a1 * math.sin(2 * math.pi * x / w1) + a2 * math.sin(2 * math.pi * x / w2))):
        pts = [_p(-4.7 + x * sx, y + fn(x) * sy) for x in np.linspace(0, L, 200)]
        ln = VMobject(stroke_color=col, stroke_width=5, fill_opacity=0).set_points_as_corners(pts)
        lines.append(ln)
        rows.append(VGroup(_dashed(_p(-4.7, y), _p(4.7, y), K_DIM), _txt(name, 26, col).move_to(_p(-5.55, y)), ln))
    g = VGroup(*rows)
    g.a, g.b, g.sum, g.items = lines[0], lines[1], lines[2], rows
    return g

def number_line(x_min=-5, x_max=5, step=1, marks=()):
    """Horizontal number line with Text ticks; marks=[(value, label, colour)] drop labelled dots on it."""
    a0, b0 = VectorizedPoint(_p(-5.5, 0)), VectorizedPoint(_p(5.5, 0))
    c2p = lambda x: a0.get_center() + (x - x_min) / (x_max - x_min) * (b0.get_center() - a0.get_center())
    line = Line(c2p(x_min) + LEFT * 0.3, c2p(x_max) + RIGHT * 0.3, color=K_DIM, stroke_width=4).add_tip(tip_length=0.2, tip_width=0.16).add_tip(at_start=True, tip_length=0.2, tip_width=0.16)
    g = _Part(line, a0, b0)
    nt = int(round((x_max - x_min) / step)) + 1
    for i in range(nt):
        v = x_min + i * step
        g.add(Line(c2p(v) + 0.1 * UP, c2p(v) + 0.1 * DOWN, color=K_DIM, stroke_width=3))
        if i % (1 + nt // 14) == 0:
            g.add(_txt(_n(v), 24, K_DIM).move_to(c2p(v) + 0.4 * DOWN))
    last = -9
    for k, (v, lab, col) in enumerate(marks):
        hgt = 0.6 + (0.55 if abs(c2p(v)[0] - last) < 1.3 and k % 2 else 0)
        last = c2p(v)[0]
        g.add(Dot(c2p(v), radius=0.13, color=col), _label_at(c2p(v) + UP * hgt, UP, _txt(lab, 26, col), -0.15))
    g.line, g.c2p = line, c2p
    return g.move_to([0, g.get_center()[1], 0])

def interval(nl, a, b, closed_a=True, closed_b=True, color=K_YELLOW):
    """Thick segment from a to b on number line nl (None = runs off that end); closed ends are filled dots."""
    lo, hi = nl.c2p(a) if a is not None else nl.line.get_left() + RIGHT * 0.2, nl.c2p(b) if b is not None else nl.line.get_right() + LEFT * 0.2
    g = VGroup(Line(lo, hi, color=color, stroke_width=10))
    for v, closed in ((a, closed_a), (b, closed_b)):
        if v is not None:
            g.add(Circle(0.14, color=color, stroke_width=5, fill_color=color if closed else K_BG, fill_opacity=1).move_to(nl.c2p(v)))
    return g

def timeline(events):
    """Horizontal timeline of up to 8 (when, text) events with alternating up/down labels."""
    ev = list(events)[:8]
    n = len(ev)
    sp = 10.4 / max(n - 1, 1)
    w = min(3.6, 2 * sp - 0.3)
    base = Line([-6.0, -0.1, 0], [6.0, -0.1, 0], color=K_DIM, stroke_width=4)
    g = _Part(base)
    g.items, g.dots, g.static = [], [], base
    for i, (when, text) in enumerate(ev):
        x, sg, col = (-5.2 + i * sp if n > 1 else 0), (1 if i % 2 == 0 else -1), _CYCLE[i % 6]
        dot = Dot([x, -0.1, 0], radius=0.14, color=col)
        stem = Line([x, -0.1, 0], [x, -0.1 + sg * 0.5, 0], color=col, stroke_width=3)
        wt = _txt(when, 26, col, w, True)
        wt.move_to([x, -0.1 + sg * (0.5 + 0.08 + wt.height / 2), 0])
        tx = _txt(text, 24, K_INK, w)
        tx.move_to([x, wt.get_center()[1] + sg * (wt.height / 2 + 0.06 + tx.height / 2), 0])
        lab = VGroup(wt, tx)
        lab.shift(RIGHT * (min(0, 6.5 - lab.get_right()[0]) + max(0, -6.5 - lab.get_left()[0])))
        item = VGroup(stem, dot, lab)
        g.add(item)
        g.items.append(item)
        g.dots.append(dot)
    return g

def equation_steps(lines, notes=None):
    """Stacked Text lines (up to 7), aligned on the first '='; notes[i] appears to the right of line i."""
    lines, notes = list(lines)[:7] or ["·"], list(notes or [])
    n = len(lines)
    parts = []
    for ln in lines:
        i = ln.find("=")
        parts.append((_txt(ln[:i], 36), _txt(ln[i:], 36)) if i > 0 else (None, _txt(ln, 36)))
    x0 = max([a.width for a, _ in parts if a] + [0])
    sp = min(0.95, 4.6 / n)
    rows, nts = [], []
    for i, (a, b) in enumerate(parts):
        y = (n - 1) / 2 * sp - i * sp
        if a:
            row = VGroup(a.move_to([x0 - a.width / 2, y, 0]), b.move_to([x0 + 0.15 + b.width / 2, y, 0]))
        else:
            row = VGroup(b.move_to([b.width / 2, y, 0]))
        rows.append(row)
    right = max(r.get_right()[0] for r in rows)
    for i in range(n):
        nt = _txt(notes[i], 26, K_BLUE, 4.4) if i < len(notes) and notes[i] else None
        if nt:
            nt.move_to([right + 0.7 + nt.width / 2, rows[i].get_center()[1], 0])
        nts.append(nt)
    g = _Part(*rows, *[t for t in nts if t])
    _fit_box(g)
    g.rows, g.notes = rows, nts
    return g

def reveal_steps(st):
    """List of animations (play in order): each line appears in yellow and the previous one turns white."""
    for r in st.rows:
        r.set_color(K_YELLOW)
    out = []
    for i, r in enumerate(st.rows):
        a = [FadeIn(r, shift=DOWN * 0.2)] + ([FadeIn(st.notes[i], shift=LEFT * 0.2)] if st.notes[i] else [])
        if i:
            a.append(st.rows[i - 1].animate.set_color(K_INK))
        out.append(AnimationGroup(*a, run_time=0.8))
    return out

def bar_chart(labels, values, colors=None, y_label=None, value_labels=True):
    """Bar chart from Rectangles and Text (up to 8 bars, negatives allowed); no LaTeX."""
    labels, values = list(labels)[:8], [float(v) for v in values][:8] or [0.0]
    labels += [""] * (len(values) - len(labels))
    n = len(values)
    lo, hi = min(0, min(values)), max(0, max(values))
    u = 3.0 / ((hi - lo) or 1)
    zero = -1.5 + (-lo) * u
    slot = min(2.2, 10.4 / n)
    left = -slot * n / 2 + 0.3
    bars, vals, cats = [], [], []
    for i, (lab, v) in enumerate(zip(labels, values)):
        col = (colors or _CYCLE)[i % len(colors or _CYCLE)]
        x = left + (i + 0.5) * slot
        hgt = max(abs(v) * u, 0.03)
        b = Rectangle(width=slot * 0.6, height=hgt, stroke_width=0, fill_color=col, fill_opacity=1)
        b.up = v >= 0
        b.move_to([x, zero + (hgt / 2 if v >= 0 else -hgt / 2), 0])
        bars.append(b)
        cats.append(_txt(lab, 24, K_INK, slot - 0.1).move_to([x, -2.1 - (0.45 if lo < 0 else 0), 0]))
        if value_labels:
            t = _txt(_n(v), 26, col)
            vals.append(t.move_to([x, b.get_top()[1] + 0.3, 0] if v >= 0 else [x, b.get_bottom()[1] - 0.3, 0]))
    base = Line([left - 0.15, zero, 0], [left + slot * n + 0.15, zero, 0], color=K_DIM, stroke_width=3)
    yax = Line([left - 0.15, -1.5, 0], [left - 0.15, 1.5, 0], color=K_DIM, stroke_width=3)
    g = _Part(base, yax, *bars, *vals, *cats)
    if y_label:
        yl = _txt(y_label, 26, K_INK, 4).move_to([left - 0.15, 2.2, 0])
        yl.shift(RIGHT * max(0, -6.3 - yl.get_left()[0]))
        g.add(yl)
    g.bars, g.values, g.cats, g.static = VGroup(*bars), VGroup(*vals), VGroup(*cats), VGroup(base, yax, *cats, *g[-1:] if y_label else [])
    return g

def grow_bars(chart, run_time=1.5):
    """Animation: axes and labels fade in, bars grow from the baseline one after another."""
    items = []
    for i, b in enumerate(chart.bars):
        parts = [GrowFromEdge(b, DOWN if b.up else UP)] + ([FadeIn(chart.values[i], shift=UP * 0.2)] if len(chart.values) > i else [])
        items.append(AnimationGroup(*parts))
    return AnimationGroup(FadeIn(chart.static), LaggedStart(*items, lag_ratio=0.25), run_time=run_time)

def compare(left_title, left_items, right_title, right_items):
    """Two-column comparison with titles and bullet lists; .items = titles then bullets (for reveal_items)."""
    cols, items = [], []
    for x, t, its, col in ((-3.2, left_title, left_items, K_BLUE), (3.2, right_title, right_items, K_ORANGE)):
        head = _txt(t, 32, col, 5.4, True).move_to([x, 1.9, 0])
        bl = VGroup(*[_txt("• " + s, 26, K_INK, 5.4) for s in list(its)[:6]]).arrange(DOWN, buff=0.3, aligned_edge=LEFT)
        bl.next_to(head, DOWN, buff=0.45).align_to([x - 2.7, 0, 0], LEFT)
        cols.append((head, bl))
    g = VGroup(Line([0, 2.4, 0], [0, -2.4, 0], color=K_DIM, stroke_width=3))
    for h, b in cols:
        g.add(h, b)
    left, right = list(cols[0][1]), list(cols[1][1])
    g.items = [cols[0][0], cols[1][0]] + [x for k in range(max(len(left), len(right))) for x in left[k:k + 1] + right[k:k + 1]]
    g.static = g[0]
    return _fit_box(g)

def _vec_label(p, q, text, color, away=None):
    """Label beside arrow p->q on the side facing away from point `away` (default: up)."""
    mid = (p + q) / 2
    nrm = _unit([-(q - p)[1], (q - p)[0]])
    dp = float(np.dot(nrm[:2], ((mid - away) if away is not None else _p(0, 1))[:2]))
    if dp < -1e-9 or (abs(dp) < 1e-9 and nrm[0] < 0):
        nrm = -nrm
    return _label_at(mid, nrm, _txt(text, 26, color), 0.12)

def vector_arrow(where, components, label=None, color=K_BLUE, start=(0, 0)):
    """Arrow with optional label. where = axes (components/start in data units) or a scene point (scene units)."""
    if isinstance(where, _Axes):
        p, q = where.c2p(*start), where.c2p(start[0] + components[0], start[1] + components[1])
    else:
        p = _p(*where[:2])
        q = p + _p(*components[:2])
    a = _arrow(p, q, color, 7)
    g = VGroup(a)
    g.arrow, g.label, g.tail, g.tip = a, None, p, q
    if label:
        g.label = _vec_label(p, q, label, color)
        g.add(g.label)
    return g

def vector_sum(ax, vectors, sum_label="Sum", color=K_PURPLE):
    """Tip-to-tail chain of [(components, label, colour)] on axes ax, plus the resultant from the origin; .items for reveal_items."""
    pos, pts = (0.0, 0.0), [(0.0, 0.0)]
    for c, _, _ in vectors:
        pos = (pos[0] + c[0], pos[1] + c[1])
        pts.append(pos)
    cen = sum(ax.c2p(*p) for p in pts) / len(pts)
    items, cur = [], (0.0, 0.0)
    for (c, lab, col), nxt in zip(vectors, pts[1:]):
        v = vector_arrow(ax, c, None, col, cur)
        if lab:
            v.label = _vec_label(v.tail, v.tip, lab, col, cen)
            v.add(v.label)
        items.append(v)
        cur = nxt
    r = vector_arrow(ax, pos, None, color)
    if sum_label:
        r.label = _vec_label(r.tail, r.tip, sum_label, color, cen)
        r.add(r.label)
    g = VGroup(*items, r)
    g.items, g.resultant, g.vectors = items + [r], r, items
    return g

def triangle_points(a, b, c):
    """Vertices (A, B, C) of a triangle with side lengths a = BC, b = CA, c = AB."""
    x = (a * a + c * c - b * b) / (2 * a)
    return [(x, math.sqrt(max(c * c - x * x, 0))), (0, 0), (a, 0)]

def triangle(points, vertex_labels=("A", "B", "C"), side_labels=None, angle_labels=None, right_at=None):
    """Triangle from 3 points; side_labels[i] sits on the side opposite vertex i; angle_labels[i] marks vertex i; right_at=i gives a square mark."""
    raw = np.array([[*q[:2], 0.0] for q in points])
    sc = min(6.5 / max(np.ptp(raw[:, 0]), 1e-6), 3.6 / max(np.ptp(raw[:, 1]), 1e-6))
    P = [(q - (raw.max(0) + raw.min(0)) / 2) * sc + _p(0, -0.15) for q in raw]
    cen = sum(P) / 3
    tri = Polygon(*P, color=K_BLUE, stroke_width=5, fill_color=K_BLUE, fill_opacity=0.12)
    g = VGroup(tri)
    g.tri = tri
    for i in range(3):
        j, k = (i + 1) % 3, (i + 2) % 3
        if vertex_labels:
            g.add(_label_at(P[i], P[i] - cen, _txt(vertex_labels[i], 28, K_INK, bold=True), 0.12))
        if side_labels and side_labels[i]:
            mid = (P[j] + P[k]) / 2
            g.add(_label_at(mid, mid - cen, _txt(side_labels[i], 26, K_YELLOW), 0.1))
        u, v = _unit(P[j] - P[i]), _unit(P[k] - P[i])
        if right_at == i:
            s = 0.3
            g.add(_poly([P[i] + u * s, P[i] + (u + v) * s, P[i] + v * s], K_GREEN, 4))
        elif angle_labels and angle_labels[i]:
            a1 = math.atan2(u[1], u[0])
            dl = (math.atan2(v[1], v[0]) - a1 + math.pi) % (2 * math.pi) - math.pi
            g.add(Arc(radius=0.5, start_angle=a1, angle=dl, arc_center=P[i], color=K_GREEN, stroke_width=4))
            g.add(_label_at(P[i], u + v, _txt(angle_labels[i], 26, K_GREEN), 0.55))
    return g

def _norm(ch):
    if isinstance(ch, dict):
        return [(str(k), _norm(v)) for k, v in ch.items()]
    if isinstance(ch, (list, tuple)):
        return [x for c in ch for x in (_norm(c) if isinstance(c, dict) else [(str(c), [])])]
    return [] if ch is None else [(str(ch), [])]

def tree(root, children):
    """Hierarchy: children is a dict {label: children} or list of labels (up to ~12 nodes); .items for reveal_items."""
    kids = _norm(children)
    cnt, nodes, edges = [0], [], []

    def lay(label, ch, d):
        sub = [lay(l, c, d + 1) for l, c in ch]
        if sub:
            x = (sub[0][1] + sub[-1][1]) / 2
        else:
            x, cnt[0] = cnt[0], cnt[0] + 1
        rec = (label, x, d, sub)
        nodes.append(rec)
        return rec

    r = lay(str(root), kids, 0)
    depth = max(nd[2] for nd in nodes)
    sx = min(2.6, 11.6 / max(cnt[0], 1))
    sy = min(1.5, 4.0 / max(depth, 1))
    made = {}
    for lab, x, d, sub in nodes:
        made[(lab, x, d)] = _box(lab, 24, _CYCLE[d % 6], min(2.7, max(1.6, 0.17 * max(len(w) for w in lab.split()) + 0.5)), 0.2).move_to([(x - (cnt[0] - 1) / 2) * sx, 2.0 - d * sy, 0])
    g, items = VGroup(), [made[(r[0], r[1], 0)]]
    g.add(items[0])
    for lab, x, d, sub in sorted(nodes, key=lambda n: n[2]):
        for sl, sxx, sd, _ in sub:
            a, b = made[(lab, x, d)], made[(sl, sxx, sd)]
            e = Line(a.get_bottom(), b.get_top(), color=K_DIM, stroke_width=3)
            it = VGroup(e, b)
            g.add(e, b)
            items.append(it)
    _fit_box(g)
    g.items = items
    return g

def particles(n=30, kind="gas", box=(6.0, 3.4), color=K_BLUE, color2=None):
    """Box of n dots arranged as 'gas', 'liquid' or 'solid'; color2 colours half of them (mixing, diffusion)."""
    rng = np.random.default_rng(7)
    w, h = box
    rect = Rectangle(width=w, height=h, stroke_color=K_DIM, stroke_width=4).move_to([0, -0.1, 0])
    if kind == "solid":
        cols = max(1, round(math.sqrt(n * w / h)))
        rows = math.ceil(n / cols)
        sp = min((w - 0.6) / cols, (h - 0.6) / rows)
        base = np.array([[(c - (cols - 1) / 2) * sp, (r - (rows - 1) / 2) * sp] for r in range(rows) for c in range(cols)][:n])
    elif kind == "liquid":
        cols = max(1, int((w - 0.5) / 0.42))
        base = np.array([[(c - (cols - 1) / 2) * 0.42 + rng.uniform(-0.08, 0.08), -h / 2 + 0.3 + (i // cols) * 0.4 + rng.uniform(-.06, .06)] for i in range(n) for c in [i % cols]])
    else:
        base = np.column_stack([rng.uniform(-w / 2 + 0.2, w / 2 - 0.2, n), rng.uniform(-h / 2 + 0.2, h / 2 - 0.2, n)])
    dots = VGroup(*[Dot(_p(*(b + [0, -0.1])), radius=0.1, color=color2 if color2 and i % 2 else color) for i, b in enumerate(base)])
    g = _Part(rect, dots)
    g.box, g.dots, g.kind, g.base, g.size, g.map = rect, dots, kind, base, box, _live(g, rect.get_corner(DL), rect.get_corner(UR))
    g.vel, g.ph = rng.uniform(-1, 1, (n, 2)) * 1.6, rng.uniform(0, 6.28, (n, 2))
    return g

def agitate(p, run_time=3):
    """Animation: gas dots bounce around, liquid dots wobble and drift, solid dots vibrate in place."""
    w, h = p.size

    def bounce(x, lo, hi):
        y = (x - lo) % (2 * (hi - lo))
        return lo + (y if y <= hi - lo else 2 * (hi - lo) - y)

    def upd(m, a):
        t = a * run_time
        for i, d in enumerate(m):
            b, ph = p.base[i], p.ph[i]
            if p.kind == "gas":
                x, y = bounce(b[0] + p.vel[i][0] * t, -w / 2 + 0.2, w / 2 - 0.2), bounce(b[1] + p.vel[i][1] * t, -h / 2 + 0.2, h / 2 - 0.2)
            else:
                amp = 0.05 if p.kind == "solid" else 0.14
                x, y = b[0] + amp * math.sin(5 * t + ph[0]), b[1] + amp * math.cos(4 * t + ph[1])
            d.move_to(p.map(_p(x, y - 0.1)))

    return UpdateFromAlphaFunc(p.dots, upd, run_time=run_time, rate_func=linear)

def surface_plot(fn, x_range=(-2, 2), y_range=(-2, 2), z_scale=1.0):
    """For a ThreeDScene (call self.set_camera_orientation(phi=65*DEGREES, theta=-50*DEGREES) first): low-res coloured surface z = fn(x, y)."""
    s = Surface(lambda u, v: np.array([u, v, z_scale * fn(u, v)]), u_range=x_range, v_range=y_range, resolution=(14, 14),
                fill_opacity=0.9, checkerboard_colors=[K_BLUE, "#3A9BC4"], stroke_color=K_INK, stroke_width=0.6)
    return s


__all__ = [
    'K_INK', 'K_DIM', 'K_BLUE', 'K_GREEN', 'K_YELLOW', 'K_RED',
    'K_PURPLE', 'K_ORANGE', 'K_BG', 'kit_setup', 'title', 'caption',
    'fit', 'highlight', 'label_arrow', 'axes', 'move_along', 'shift_curve',
    'equilibrium', 'flow', 'reveal_flow', 'cycle', 'reveal_cycle', 'highlight_step',
    'reveal_items', 'force_diagram', 'resultant', 'circuit', 'current_flow', 'ray_diagram',
    'reveal_rays', 'wave', 'travel', 'superpose', 'number_line', 'interval',
    'timeline', 'equation_steps', 'reveal_steps', 'bar_chart', 'grow_bars', 'compare',
    'vector_arrow', 'vector_sum', 'triangle_points', 'triangle', 'tree', 'particles',
    'agitate', 'surface_plot',
]
"""#
}

extension TeachKit {
    /// The bytes of `merlin_kit.py` (the literal's closing delimiter swallows the last newline).
    static var fileData: Data { Data((source + "\n").utf8) }

    static var sha256: String { SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined() }

    /// Names in the module's `__all__` (what `from merlin_kit import *` gives a scene).
    static func exportedNames(_ python: String = source) -> [String] {
        guard let r = python.range(of: #"__all__\s*=\s*\[[^\]]*\]"#, options: .regularExpression) else { return [] }
        return python[r].components(separatedBy: "'").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    }

    /// Public top-level functions (`def name(` at column 0) and public methods of the kit's classes (indented `def`).
    static func definedNames(_ python: String = source) -> (functions: Set<String>, methods: Set<String>) {
        func names(_ pattern: String, in text: String? = nil) -> Set<String> {
            let text = text ?? python
            guard let re = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
            let ns = text as NSString
            return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
        }
        // Methods: only the axes class (nested helper functions inside kit functions are not API).
        var axesClass = python
        if let from = python.range(of: "class _Axes"), let to = python.range(of: "\ndef axes(", range: from.upperBound..<python.endIndex) {
            axesClass = String(python[from.lowerBound..<to.lowerBound])
        }
        return (names(#"^def ([a-z]\w*)\("#), names(#"^    def ([a-z]\w*)\("#, in: axesClass))
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var users: [String: Int] = [:]

    /// Runs `body` with `merlin_kit.py` next to the scenes in `folder` (Python finds it as the script's own folder). The file
    /// exists only while a render runs, so the Library holds the scene and the video and nothing else. Renders that overlap in
    /// one folder (several scenes of one video) share the file: the first writes it, the last one out removes it.
    static func withKit<T>(in folder: URL, _ body: () -> T) -> T {
        let file = folder.appendingPathComponent(fileName)
        lock.lock()
        let count = users[folder.path, default: 0]
        if count == 0 { try? fileData.write(to: file, options: .atomic) }
        users[folder.path] = count + 1
        lock.unlock()
        defer {
            lock.lock()
            let left = users[folder.path, default: 1] - 1
            if left <= 0 {
                users[folder.path] = nil
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("__pycache__"))
            } else { users[folder.path] = left }
            lock.unlock()
        }
        return body()
    }
}
