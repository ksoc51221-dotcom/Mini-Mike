import Foundation

extension FeatureTests {
    /// The merlin_kit helper library (`TeachKit`): the embedded source, the names the brief and the form guidance promise,
    /// the scene check around `from merlin_kit import *`, and the kit file next to the scene at render time.
    /// Unit tests need no Manim; `kitRenderTest` (VISUAL_KITRENDER) is the one that renders for real.
    static func teachKitChecks(_ check: (String, Bool) -> Void) {
        let fm = FileManager.default
        let source = TeachKit.source
        let defined = TeachKit.definedNames()
        let exported = Set(TeachKit.exportedNames())
        let imports = source.components(separatedBy: .newlines).filter { $0.hasPrefix("import ") || $0.hasPrefix("from ") }

        check("kit: embedded source is the pinned file (SHA-256), has __all__ and imports only manim, numpy and math",
              source.count > 40_000 && TeachKit.sha256 == "321a392c8e0f3b31bcdac6d005c9636c74852249314fe07a2baedc4f92ecdb91" && source.contains("__all__ = [")
              && imports == ["from manim import *", "import numpy as np", "import math"])
        check("kit: __all__ exports only public names the kit defines (no np, math, os, sys, private helpers)",
              !exported.isEmpty && exported.allSatisfy { !$0.hasPrefix("_") && !["np", "math", "os", "sys", "subprocess", "config"].contains($0) }
              && defined.functions.isSubset(of: exported)
              && exported.subtracting(defined.functions).isSubset(of: ["K_INK", "K_DIM", "K_BLUE", "K_GREEN", "K_YELLOW", "K_RED", "K_PURPLE", "K_ORANGE", "K_BG"])
              && !source.contains("import os") && !source.contains("import sys") && !source.contains("subprocess"))

        // The brief names only functions the kit has, and every kit function is in the brief.
        let calledInAPI = Set(matches(#"\b([a-z_][a-z0-9_]*)\("#, in: TeachBriefs.kitAPI))
        let known = defined.functions.union(defined.methods)
        check("kit brief: every name( in the API text is a kit function or axes method (no drift)",
              !calledInAPI.isEmpty && calledInAPI.isSubset(of: known))
        check("kit brief: every public kit function and axes method is named in the API text",
              defined.functions.allSatisfy { calledInAPI.contains($0) } && defined.methods.allSatisfy { calledInAPI.contains($0) })
        let brief = TeachBriefs.manim(latex: false)
        check("kit brief: the video brief carries the API, kit_setup first, compose-first and the new limits; LaTeX variants differ",
              brief.contains(TeachBriefs.kitAPI) && brief.contains("kit_setup(self)") && brief.contains("write raw Manim only for what the kit lacks")
              && brief.contains("10–18 seconds") && brief.contains("at most 10 self.play calls") && brief.contains("two kit parts")
              && TeachBriefs.manim(latex: true).contains("LaTeX works but is slow") && !brief.contains("MathTex(r"))

        // Every form's guidance names its kit parts, and the kit has every one of them.
        var formsOK = true, formNote = ""
        for form in VisualForm.allCases {
            for part in form.kitParts {
                let name = part.hasPrefix("ax.") ? String(part.dropFirst(3)) : part
                let inKit = part.hasPrefix("ax.") ? defined.methods.contains(name) : exported.contains(name)
                if !inKit || !form.videoGuidance.contains(part) { formsOK = false; formNote += " \(form.rawValue):\(part)" }
            }
        }
        check("kit forms: every form's video guidance names its kit parts and each part exists in the kit\(formNote)",
              formsOK && VisualForm.allCases.allSatisfy { !$0.kitParts.isEmpty })
        check("kit forms: economics, physics, cycle, algebra and data charts name the parts the plan asked for",
              Set(["axes", "ax.plot", "shift_curve", "equilibrium", "ax.area_under"]).isSubset(of: VisualForm.economics.kitParts)
              && Set(["force_diagram", "circuit", "ray_diagram", "wave", "move_along"]).isSubset(of: VisualForm.physicsSetup.kitParts)
              && Set(["cycle", "highlight_step"]).isSubset(of: VisualForm.cycle.kitParts)
              && Set(["equation_steps", "reveal_steps"]).isSubset(of: VisualForm.algebraSteps.kitParts)
              && Set(["bar_chart", "grow_bars"]).isSubset(of: VisualForm.dataChart.kitParts)
              && VisualForm.threeD.kitParts == ["surface_plot"])

        // MARK: checkScene around the kit
        let head = "from manim import *\nfrom merlin_kit import *\n\n"
        let body = "class TeachScene(Scene):\n    def construct(self):\n        kit_setup(self)\n        self.add(title(\"x\"))\n"
        func rejects(_ code: String) -> Bool { TeachVisuals.checkScene(code) != nil }
        check("kit check: a scene with `from merlin_kit import *` passes (also with a comment, and the word in a label)",
              TeachVisuals.checkScene(head + body) == nil
              && TeachVisuals.checkScene("from manim import *\nfrom merlin_kit import *  # kit\n\n" + body) == nil
              && TeachVisuals.checkScene(head + body + "        self.add(Text(\"merlin_kit and os.system\"))\n") == nil)
        check("kit check: other forms of importing the kit fail (alias, names, nesting, __import__, importlib)",
              rejects("from manim import *\nimport merlin_kit\n\n" + body)
              && rejects("from manim import *\nimport merlin_kit as k\n\n" + body)
              && rejects("from manim import *\nfrom merlin_kit import os\n\n" + body)
              && rejects("from manim import *\nfrom merlin_kit import title\n\n" + body)
              && rejects("from manim import *\nfrom merlin_kit import *, os\n\n" + body)
              && rejects("from manim import *\nif True: from merlin_kit import *\n\n" + body)
              && rejects("from manim import *\nfrom merlin_kit import *; import os\n\n" + body)
              && rejects(head + body + "        m = __import__(\"merlin_kit\")\n")
              && rejects(head + body + "        import importlib\n"))
        check("kit check: the kit module and its internals cannot be reached (merlin_kit.os, __dict__, __globals__, __class__)",
              rejects(head + body + "        x = merlin_kit.os\n")
              && rejects(head + body + "        x = merlin_kit.__dict__\n")
              && rejects(head + body + "        x = title.__globals__\n")
              && rejects(head + body + "        x = title.__globals__[\"os\"]\n")
              && rejects(head + body + "        f = title.__globals__['__builtins__']['open']\n")
              && rejects(head + body + "        x = ().__class__.__base__.__subclasses__()\n")
              && rejects(head + body + "        x = f\"{merlin_kit.os}\"\n")
              && rejects(head + body + "        x = title.__code__\n")
              && rejects(head + body + "        os.system(\"ls\")\n")
              && rejects(head + body + "        sys.exit()\n")
              && rejects(head + body + "        open(\"/etc/passwd\")\n"))
        check("kit check: every other rule still holds, and a kit import needs the manim import and the class name",
              rejects("from merlin_kit import *\n\n" + body) && rejects(head + "class Other(Scene):\n    pass\n")
              && rejects(head + body + "        eval(\"1\")\n") && rejects(head + body + "        subprocess.run([])\n")
              && TeachVisuals.checkScene("from manim import *\n\nclass TeachScene(Scene):\n    def __init__(self, **kw):\n        super().__init__(**kw)\n    def construct(self):\n        self.add(Dot())\n") == nil)
        let briefExample = TeachVisuals.fencedBlock(brief, language: "python") ?? ""
        check("kit check: the brief's example uses the kit, passes checkScene and calls only exported kit names",
              briefExample.contains("from merlin_kit import *") && TeachVisuals.checkScene(briefExample) == nil
              && Set(matches(#"\b(equilibrium|shift_curve|axes|caption|title|kit_setup)\("#, in: briefExample)).isSubset(of: exported))
        check("kit check: the three kit example scenes pass checkScene",
              kitExamples.allSatisfy { TeachVisuals.checkScene($0.source) == nil })

        // MARK: The kit file next to the scene, with the fake render hook
        let dir = fm.temporaryDirectory.appendingPathComponent("merlin-kit-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let savedRun = TeachVisuals.claudeRun, savedRender = TeachVisuals.renderRun, savedFind = TeachVisuals.findManim
        defer { TeachVisuals.claudeRun = savedRun; TeachVisuals.renderRun = savedRender; TeachVisuals.findManim = savedFind }
        TeachVisuals.findManim = { "/fake/manim" }
        let scene = head + body + "        self.play(FadeIn(Dot()))\n"
        TeachVisuals.claudeRun = { _, _, _, done in done(fakeReply("```python\n\(scene)```")) }
        var atRender: (kit: Data?, scene: String?, number: Int)?
        var folderSeen: URL?
        TeachVisuals.renderRun = { r, _, _ in
            folderSeen = r.folder
            atRender = (fm.contents(atPath: r.folder.appendingPathComponent("merlin_kit.py").path), try? String(contentsOf: r.folder.appendingPathComponent("\(r.number).py"), encoding: .utf8), r.number)
            try? Data("x".utf8).write(to: r.folder.appendingPathComponent("__pycache__.txt"))
            let url = r.folder.appendingPathComponent("\(r.number).mp4")
            fm.createFile(atPath: url.path, contents: Data("mp4".utf8))
            return .video(url)
        }
        var result: Result<String, TeachVisuals.Failure>?
        TeachVisuals.make(.init(kind: .video, chat: UUID(), library: dir, selection: "s", question: "q", answer: "a"), stage: { _ in }) { result = $0 }
        pump(5) { result != nil }
        let leftover = Set((folderSeen.flatMap { try? fm.contentsOfDirectory(atPath: $0.path) }) ?? [])
        check("kit file: merlin_kit.py is written next to 1.py while the render runs, with the embedded bytes",
              result == .success("1.mp4") && atRender?.kit == TeachKit.fileData && atRender?.scene?.trimmingCharacters(in: .whitespacesAndNewlines) == scene.trimmingCharacters(in: .whitespacesAndNewlines) && atRender?.number == 1)
        check("kit file: it is removed after the render, so the folder holds only the scene and the video",
              !leftover.contains("merlin_kit.py") && !leftover.contains("__pycache__") && leftover.isSuperset(of: ["1.py", "1.mp4"]))

        // Overlapping renders in one folder share the file; the last one out removes it.
        let shared = dir.appendingPathComponent("shared", isDirectory: true)
        try? fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let kitFile = shared.appendingPathComponent("merlin_kit.py").path
        var insideOuter = false, insideInner = false, afterInner = false
        TeachKit.withKit(in: shared) {
            TeachKit.withKit(in: shared) { insideInner = fm.fileExists(atPath: kitFile) }
            afterInner = fm.fileExists(atPath: kitFile)
            insideOuter = true
        }
        check("kit file: two overlapping renders share the file (stage 3: the file lives until the last one ends)",
              insideInner && afterInner && insideOuter && !fm.fileExists(atPath: kitFile))
    }

    /// Every capture of group 1.
    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// The three composite example scenes of the kit (economics, physics, biology/chemistry).
    static let kitExamples: [(name: String, source: String)] = [
        ("a_economics", #"""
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
"""#),
        ("b_physics", #"""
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
"""#),
        ("c_bio_chem", #"""
from manim import *
from merlin_kit import *


class TeachScene(Scene):
    def construct(self):
        kit_setup(self)
        t = title("The carbon cycle")
        self.add(t)
        c = cycle(["Photosynthesis", "Plants and animals", "Respiration", "Atmospheric CO₂"], center="Carbon cycle")
        for a in reveal_cycle(c):
            self.play(a, run_time=0.4)
        cap = caption("Carbon moves between the air and living things")
        self.add(cap)
        for i in range(4):
            self.play(highlight_step(c, i), run_time=0.5)
            self.wait(0.4)
        self.play(FadeOut(c), FadeOut(t), Transform(cap, caption("Where the carbon is stored")))
        self.add(title("Carbon stores (GtC)"))
        b = bar_chart(["Atmosphere", "Plants", "Soil", "Fossil fuels"], [830, 560, 1500, 4000], y_label="Gigatonnes of carbon")
        self.play(grow_bars(b))
        self.wait(2.5)
"""#),
    ]

    /// `VISUAL_KITRENDER=1 Merlin --visuallive <dir>`: renders the three kit examples and the brief's example through the app's
    /// real pipeline (checkScene, the kit file, sandbox-exec, manim -ql). No model call. `VISUAL_KITRENDER=<folder of .py files>`
    /// renders those scenes instead (e.g. a scene a live run produced). The videos are copied to <dir> as kit-<name>.mp4.
    static func kitRenderTest(directory: String, source: String) -> Never {
        guard let manim = TeachVisuals.findManim() else { print("FAIL manim not found: \(TeachVisuals.notInstalledMessage)"); exit(1) }
        let fm = FileManager.default
        let out = URL(fileURLWithPath: directory, isDirectory: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)
        // The job folder is under the home folder, like the Library, so the sandbox's read ban on HOME is really exercised.
        let folder = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/merlin kit rendertest \(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        var scenes = kitExamples
        scenes.append(("brief_example", TeachVisuals.fencedBlock(TeachBriefs.manim(latex: false), language: "python") ?? ""))
        if source != "1" {
            let files = ((try? fm.contentsOfDirectory(atPath: source)) ?? []).filter { $0.hasSuffix(".py") }.sorted()
            scenes = files.compactMap { f in (try? String(contentsOfFile: "\(source)/\(f)", encoding: .utf8)).map { (String(f.dropLast(3)), $0) } }
        }
        var failed = false
        for (index, scene) in scenes.enumerated() {
            let n = index + 1
            if let problem = TeachVisuals.checkScene(scene.source) { failed = true; print("FAIL \(scene.name): checkScene: \(problem)"); continue }
            try? Data(scene.source.utf8).write(to: folder.appendingPathComponent("\(n).py"))
            let start = Date()
            let outcome = TeachVisuals.renderWithKit(.init(manim: manim, folder: folder, number: n), handle: TeachVisuals.CancelHandle())
            let secs = String(format: "%.1f", Date().timeIntervalSince(start))
            if case .video(let url) = outcome, let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000 {
                let copy = out.appendingPathComponent("kit-\(scene.name).mp4")
                try? fm.removeItem(at: copy)
                try? fm.copyItem(at: url, to: copy)
                print("ok   kit render \(scene.name): \(size) bytes, \(secs) s -> \(copy.path)")
            } else { failed = true; print("FAIL kit render \(scene.name) after \(secs) s: \(outcome)") }
        }
        let leftovers = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let clean = Set(leftovers).subtracting((1...max(1, scenes.count)).flatMap { ["\($0).py", "\($0).mp4"] }).isEmpty
        print("\(clean ? "ok  " : "FAIL") job folder afterwards holds only scenes and videos: \(leftovers)")
        exit(failed || !clean ? 1 : 0)
    }
}
