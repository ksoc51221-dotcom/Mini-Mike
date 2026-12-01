import AppKit
import Foundation
import SwiftUI

extension FeatureTests {
    /// The readable stills (one 480-wide canvas, text of 17 and up = 12.5 pt in the 354 pt chat card) and the large view's size rule.
    /// Pure checks first; then the large window built offscreen for each kind (never ordered in, no monitor, no timer).
    static func teachZoomChecks(_ check: (String, Bool) -> Void) {
        // MARK: The size rule
        let width = Double(VisualPlan.canvasWidth)
        let minFont = SVGLayout.minFontSize(viewBoxWidth: width)
        check("readable stills: the canvas is 480 wide and the smallest font is 17, which shows at 12.5 pt in the 354 pt card (16 would show 11.8 pt)",
              VisualPlan.canvasWidth == 480 && minFont == 17 && TeachBriefs.minFont == 17
              && SVGLayout.displayedSize(fontSize: minFont, viewBoxWidth: width) >= SVGLayout.minDisplayedPoints
              && SVGLayout.displayedSize(fontSize: 16, viewBoxWidth: width) < SVGLayout.minDisplayedPoints
              && abs(SVGLayout.displayedSize(fontSize: 17, viewBoxWidth: 480) - 12.54) < 0.01)

        // MARK: The canvas table: every form, every panel count
        var heightsOK = true, boxesOK = true, readableOK = true, budgetOK = true, text = ""
        for form in VisualForm.allCases {
            for panels in 1...3 {
                let plan = VisualPlan(form: form, medium: .diagram, focus: "", panels: panels)
                let h = plan.canvasHeight
                // Every canvas: a known height, shown at the card width without the height cap shrinking it.
                if ![270, 360, 496, 588].contains(h) { heightsOK = false; text += " height(\(form),\(panels))=\(h)" }
                let shown = SVGLayout.displayedSize(fontSize: minFont, canvasWidth: width, canvasHeight: Double(h))
                if shown < 12 { readableOK = false; text += " readable(\(form),\(panels))=\(shown)" }
                // The panel boxes: the right count, inside the padding, not overlapping, below the title.
                let boxes = plan.panelBoxes
                if boxes.count != panels { boxesOK = false; text += " count(\(form),\(panels))" }
                for (i, b) in boxes.enumerated() {
                    if b.x < VisualPlan.padding || b.maxX > VisualPlan.canvasWidth - VisualPlan.padding || b.y < VisualPlan.contentTop
                        || b.maxY > h - VisualPlan.padding || b.w < 200 || b.h < 140 { boxesOK = false; text += " box(\(form),\(panels),\(i))" }
                    for other in boxes[(i + 1)...] where !(b.maxX <= other.x || other.maxX <= b.x || b.maxY <= other.y || other.maxY <= b.y) {
                        boxesOK = false; text += " overlap(\(form),\(panels))"
                    }
                }
                // The budget: 9 on the short canvas, more on a taller one, and each panel keeps at least 6 lines.
                if plan.labelBudget < 9 || plan.labelBudget > 22 || (panels > 1 && plan.panelBudget < 6) || (h == 270 && plan.labelBudget != 9) { budgetOK = false; text += " budget(\(form),\(panels))" }
            }
        }
        check("readable stills: every form and panel count has a canvas of 270, 360, 496 or 588 high, and text of 17 shows at 12 pt or more on all of them (\(text))", heightsOK && readableOK)
        check("readable stills: the panel boxes stay inside the 24 padding, below the title, apart from each other (\(text))", boxesOK)
        check("readable stills: the text-line budgets are 9 on the 270 canvas and 14-22 on the taller ones (\(text))", budgetOK)
        func plan(_ f: VisualForm, _ p: Int = 1) -> VisualPlan { VisualPlan(form: f, medium: .diagram, focus: "", panels: p) }
        check("canvas table: 270 one plain figure, 360 a rich figure or a comparison's two columns, 496 two stacked panels, 588 three rows",
              plan(.functionGraph).canvasHeight == 270 && plan(.algebraSteps).canvasHeight == 270
              && [VisualForm.processFlow, .cycle, .causeEffect, .timeline, .hierarchy, .physicsSetup, .economics, .dataChart, .comparison, .geometryProof, .vectors, .threeD]
                  .allSatisfy { plan($0).canvasHeight == 360 }
              && plan(.comparison, 2).canvasHeight == 360 && plan(.comparison, 2).sideBySide && !plan(.economics, 2).sideBySide
              && plan(.economics, 2).canvasHeight == 496 && plan(.functionGraph, 2).canvasHeight == 496
              && plan(.processFlow, 3).canvasHeight == 588 && plan(.comparison, 3).canvasHeight == 588)
        check("canvas table: exact panel boxes (24 padding, title baseline 36, first panel at y 52)",
              plan(.economics, 2).panelBoxes == [.init(x: 24, y: 52, w: 432, h: 200), .init(x: 24, y: 272, w: 432, h: 200)]
              && plan(.comparison, 2).panelBoxes == [.init(x: 24, y: 52, w: 208, h: 284), .init(x: 248, y: 52, w: 208, h: 284)]
              && plan(.processFlow, 3).panelBoxes == [.init(x: 24, y: 52, w: 432, h: 160), .init(x: 24, y: 228, w: 432, h: 160), .init(x: 24, y: 404, w: 432, h: 160)]
              && plan(.functionGraph).panelBoxes == [.init(x: 24, y: 52, w: 432, h: 194)]
              && plan(.cycle).panelBoxes == [.init(x: 24, y: 52, w: 432, h: 284)])
        check("canvas table: budgets 9 / 18 / 14 side by side / 20 stacked / 22 rows",
              plan(.functionGraph).labelBudget == 9 && plan(.cycle).labelBudget == 18 && plan(.comparison, 2).labelBudget == 14
              && plan(.economics, 2).labelBudget == 20 && plan(.processFlow, 3).labelBudget == 22 && plan(.economics, 2).panelBudget == 10)

        // MARK: The brief and every form's guidance agree with the canvas
        let sample = TeachBriefs.diagram
        check("brief: the canvas is 480, the example is 270 high, nothing of the old 640 canvas is left",
              sample.contains("Width is always 480") && sample.contains("viewBox=\"0 0 480 270\"") && !sample.contains("640") && !sample.contains("÷ 40")
              && sample.contains("1–3 words") && sample.contains("legend"))
        var guidanceOK = true, guidanceText = ""
        let rangeRegex = try! NSRegularExpression(pattern: "([xy]) (\\d+)–(\\d+)")
        for form in VisualForm.allCases {
            let g = form.diagramGuidance + " " + form.panelGuidance(2) + " " + form.panelGuidance(3)
            // No coordinate or size of the old 640 canvas, and every "x a–b" / "y a–b" range lies on the canvas.
            for old in ["640", "608", "304", "272 wide", "32–"] where g.contains(old) { guidanceOK = false; guidanceText += " \(form):\(old)" }
            let ns = g as NSString
            for m in rangeRegex.matches(in: g, range: NSRange(location: 0, length: ns.length)) {
                let axis = ns.substring(with: m.range(at: 1)), from = Int(ns.substring(with: m.range(at: 2))) ?? 0, to = Int(ns.substring(with: m.range(at: 3))) ?? 0
                if to > (axis == "x" ? 480 : 588) || from >= to { guidanceOK = false; guidanceText += " \(form):\(ns.substring(with: m.range))" }
            }
        }
        check("guidance: no form's text names a coordinate of the old canvas, and every range it gives lies on the new one (\(guidanceText))", guidanceOK)
        // Capacity at 17 (9.35 units a character, a box is the text + 32): the caps each form's guidance gives fit the space it gives.
        func fits(_ chars: Int, in box: Double, size: Double = 17) -> Bool { Double(chars) * 0.55 * size + 32 <= box + 0.5 }
        check("guidance: the label caps fit their boxes (process 9 per line in 120 and 20 in 240, cause 20 in 224, cycle 8 in 112, tree 10 in 128, comparison 18 in 208)",
              fits(9, in: 120) && fits(20, in: 240) && fits(20, in: 224) && fits(8, in: 112) && fits(10, in: 128) && fits(18, in: 208))
        check("guidance: the vertical timeline holds 8 marks (272 high, 38 apart) with dates left of x=100 and events from x=128; the tree 12 boxes; the cycle 6 nodes",
              (328.0 - 56) / 7 >= 1.3 * 17 && 100 - 8 * 0.55 * 17 >= 24 && 128 + 30 * 0.55 * 17 <= 456
              && 3 * 128 + 2 * 24 == 432
              && VisualForm.timeline.diagramGuidance.contains("8 marks") && VisualForm.hierarchy.diagramGuidance.contains("12 boxes")
              && VisualForm.cycle.diagramGuidance.contains("3–6"))
        check("guidance: comparison is two columns of 208, a timeline is vertical, a process is 3 in a row or a column, 'right third' is gone",
              VisualForm.comparison.diagramGuidance.contains("208 wide") && VisualForm.timeline.diagramGuidance.contains("vertical")
              && VisualForm.processFlow.diagramGuidance.contains("one column") && !VisualForm.functionGraph.diagramGuidance.contains("third"))
        let fallback = TeachGraph.fallbackSVG(title: String(repeating: "W", count: 60), caption: String(repeating: "m", count: 80))
        check("canvas: the interactive graph's fallback still is 480 × 270 and passes the layout check with the longest title and caption",
              SVGLayout.check(fallback).isClean && SVGLayout.check(fallback).viewBox == CGRect(x: 0, y: 0, width: 480, height: 270))

        // The live samples (Merlin --visuallive): each plans by the rules alone (no classifier call) to the canvas the live check is about.
        var planned: [String: VisualPlan] = [:], sources: [String: TeachPlanner.Source] = [:]
        for (name, request) in [("economics", TeachPlanner.Request.diagram), ("forces", .diagram), ("photosyn", .steps), ("quadratic", .diagram),
                                ("parabola", .diagram), ("timeline", .diagram)] {
            guard let sample = visualLiveSamples[name] else { continue }
            TeachPlanner.plan(request: request, question: sample.question, answer: sample.answer, selection: sample.selection, manimAvailable: false,
                              classify: { _, _, done in done(.failure(.timedOut)) }) { p, src in planned[name] = p; sources[name] = src }
        }
        func line(_ n: String) -> String { planned[n].map { "\($0.form.rawValue)/\($0.medium.rawValue)/\($0.panels)/\($0.canvasHeight)/\(sources[n]?.rawValue ?? "?")" } ?? "none" }
        check("live samples: economics 2 stacked panels (496), forces set-up + graph (496), photosynthesis steps 3 rows (588), a timeline 360 (\(line("economics")) \(line("forces")) \(line("photosyn")) \(line("quadratic")) \(line("parabola")) \(line("timeline")))",
              line("economics") == "economics/diagram/2/496/rules" && line("forces") == "physicsSetup/diagram/2/496/rules"
              && line("photosyn") == "processFlow/diagram/3/588/rules" && line("timeline") == "timeline/diagram/1/360/rules")

        // MARK: The card's height
        let tall = SVGLayout.cardSize(aspect: 480.0 / 588.0), wide = SVGLayout.cardSize(aspect: 16.0 / 9.0), sliver = SVGLayout.cardSize(aspect: 0.2)
        check("card: a 16:9 picture is the full 354 pt (199 high); the tallest planner canvas (480 × 588) is 434 pt and is not shrunk; a very tall one stops at 440 pt",
              abs(wide.width - 354) < 0.01 && abs(wide.height - 199.1) < 0.2 && abs(tall.width - 354) < 0.01 && tall.height < 440 && abs(tall.height - 433.6) < 0.5
              && abs(sliver.height - 440) < 0.01 && sliver.width < 100)

        // MARK: The large window's size (pure)
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let video = TeachZoom.windowSize(aspect: 16.0 / 9.0, visible: screen)
        let portrait = TeachZoom.windowSize(aspect: 480.0 / 588.0, visible: screen)
        let sliverWindow = TeachZoom.windowSize(aspect: 0.1, visible: screen)
        let small = TeachZoom.windowSize(aspect: 16.0 / 9.0, visible: CGRect(x: 0, y: 0, width: 800, height: 600))
        let tiny = TeachZoom.windowSize(aspect: 16.0 / 9.0, visible: CGRect(x: 0, y: 0, width: 320, height: 240))
        check("large view: a 16:9 picture is 900 × 506 on a normal screen",
              video == CGSize(width: 900, height: 506))
        check("large view: a tall picture is capped to the screen's visible height minus 48 on each side (the width shrinks with it)",
              portrait.height == 779 && abs(portrait.width / portrait.height - 480.0 / 588.0) < 0.01 && portrait.width < 900)
        check("large view: a very tall picture keeps the narrowest width, 360, and the capped height",
              sliverWindow.width == 360 && sliverWindow.height == 779)
        check("large view: a small screen takes the width minus the margins, and a tiny one stays inside the screen",
              small == CGSize(width: 704, height: 396) && tiny.width <= 320 && tiny.height <= 240)
        let graphSpec = GraphSpec.parse("{\"title\":\"t\",\"x\":{\"min\":-5,\"max\":5},\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":2,\"value\":1}],\"plots\":[{\"y\":\"a*x\"}],\"caption\":\"c\"}")
        let graphAspect = graphSpec.map { TeachZoom.graphAspect($0) } ?? 0
        check("large view: a graph's aspect adds its title, slider and caption to the drawing (wider than tall for the default drawing)",
              graphSpec != nil && graphAspect > 0.9 && graphAspect < 2.2
              && TeachZoom.windowSize(aspect: graphAspect, visible: screen).height <= 779)

        // MARK: The window, built offscreen (never ordered in)
        MainActor.assumeIsolated {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("merlin-zoom-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            let svgURL = dir.appendingPathComponent("1.svg")
            try? "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 480 360\"><rect width=\"480\" height=\"360\" fill=\"#17181B\"/></svg>".write(to: svgURL, atomically: true, encoding: .utf8)
            let videoURL = dir.appendingPathComponent("2.mp4")
            let kinds: [(String, TeachZoom.Content, CGSize)] = [
                ("still", .still(url: svgURL, folder: dir), TeachZoom.windowSize(aspect: 480.0 / 360.0, visible: screen)),
                ("graph", .graph(source: "{\"title\":\"t\",\"x\":{\"min\":-5,\"max\":5},\"sliders\":[{\"name\":\"a\",\"min\":0,\"max\":2,\"value\":1}],\"plots\":[{\"y\":\"a*x\"}],\"caption\":\"c\"}", still: svgURL),
                 TeachZoom.windowSize(aspect: graphAspect, visible: screen)),
                ("video", .video(url: videoURL, seconds: 3, playing: false), video),
            ]
            for (name, content, expected) in kinds {
                let built = TeachZoom.makePanel(content, visible: screen)
                let f = built.panel.frame
                check("large view: the \(name) window is built offscreen at \(Int(expected.width)) × \(Int(expected.height)), centred, not ordered in, above the chat's level",
                      f.size == expected && !built.panel.isVisible && abs(f.midX - screen.midX) < 1 && abs(f.midY - screen.midY) < 1
                      && built.panel.level.rawValue > NSWindow.Level.statusBar.rawValue && built.panel.canBecomeKey
                      && built.panel.contentView != nil && (name == "video") == (built.player != nil))
                built.player?.pause()
            }
            check("large view: nothing is open after the build-only checks (no monitor, no timer, no window)", !TeachZoom.isOpen)

            // The still card in the chat: never taller than 440 pt plus its action row, however tall the picture is (not in a window, no screen).
            func cardHeight(_ viewBox: String) -> CGFloat {
                let file = "card-\(UUID().uuidString).svg"
                try? "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(viewBox)\"><rect width=\"10\" height=\"10\"/></svg>".write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
                let host = NSHostingView(rootView: TeachVisualView(kind: .diagram, file: file).environment(\.visualsFolder, dir).frame(width: 354))
                host.frame = NSRect(x: 0, y: 0, width: 354, height: 3000)
                host.layoutSubtreeIfNeeded()
                return host.fittingSize.height
            }
            let normalCard = cardHeight("0 0 480 270"), tallCard = cardHeight("0 0 480 588"), sliverCard = cardHeight("0 0 480 3000")
            check("card: a 480 × 270 still is about 199 pt plus its action row; the tallest planner canvas about 434 pt; a 480 × 3000 picture stops at 440 pt (plus the row)",
                  abs(normalCard - 199 - 20) < 12 && abs(tallCard - 434 - 20) < 12 && sliverCard <= 440 + 30 && sliverCard >= 440)
        }
    }
}
