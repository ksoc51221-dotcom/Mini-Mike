import AppKit
import AVKit
import SwiftUI
import WebKit

// MARK: - Where a chat's visuals are

private struct VisualsFolderKey: EnvironmentKey {
    static let defaultValue: URL? = nil
}

extension EnvironmentValues {
    /// The chat's Visuals folder (`TeachVisuals.folder`). An answer's <visual> tag names a file in it.
    var visualsFolder: URL? {
        get { self[VisualsFolderKey.self] }
        set { self[VisualsFolderKey.self] = newValue }
    }
}

/// The dark 3Blue1Brown background used only inside a visual.
/// The visual window's dark charcoal (the app's dark canvas, 60-30-10 since 2026-11-26).
let teachVisualBackground = Color(nsColor: Theme.canvas.dark)

/// A diagram or video from an answer's <visual> tag, full chat width.
struct TeachVisualView: View {
    let kind: TeachVisuals.Kind
    let file: String
    @Environment(\.visualsFolder) private var folder

    var body: some View {
        if let folder, FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path) {
            let url = folder.appendingPathComponent(file)
            switch kind {
            case .diagram: DiagramCard(url: url, folder: folder)
            case .video: VideoCard(url: url)
            }
        } else {
            Text(kind == .diagram ? "Diagram not found." : "Video not found.")
                .font(.geist(12)).foregroundStyle(Theme.inkTertiary.color)
        }
    }
}

// MARK: - Diagram

private struct DiagramCard: View {
    let url: URL
    let folder: URL
    @Environment(\.merlinActivity) private var activity
    @State private var hovering = false

    /// An interactive graph (stage 4): "<n>.graph.json" beside "<n>.svg". It is drawn by the app's own graph card (sliders and
    /// hover, no web view); the still beside it is only the fallback and what Save as PNG would use.
    private var graphSource: String? {
        guard let text = try? String(contentsOf: TeachGraph.specURL(forSVG: url), encoding: .utf8), GraphCache.spec(for: text) != nil else { return nil }
        return text
    }

    var body: some View {
        if let source = graphSource {
            // Sliders and hover are the card's own: no click on the card, only the "Expand" button opens the large view.
            VStack(alignment: .leading, spacing: 6) {
                GraphView(source: source)
                HStack(spacing: 14) {
                    Button("Expand") { TeachZoom.show(.graph(source: source, still: url), activity: activity) }
                }
                .buttonStyle(.plain)
                .font(.geist(12, .semibold))
                .foregroundStyle(Theme.inkSecondary.color)
            }
        } else {
            still
        }
    }

    private func expand() { TeachZoom.show(.still(url: url, folder: folder), activity: activity) }

    private var still: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Never taller than `SVGLayout.maxCardHeight`: a tall picture narrows (dark bars at the sides); the large view shows it whole and bigger.
            SVGWebView(url: url, readAccess: folder)
                .aspectRatio(TeachVisuals.svgAspect(at: url), contentMode: .fit)
                .frame(maxHeight: SVGLayout.maxCardHeight)
                .frame(maxWidth: .infinity)
                .background(teachVisualBackground)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                // The web view takes clicks; this plain button on top (the whole card) opens the large view.
                .overlay(Button(action: expand) {
                    Color.clear.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Open large"))
                .overlay(alignment: .topTrailing) { ZoomExpandGlyph(shown: hovering, action: expand) }
                .onHover { hovering = $0 }
            HStack(spacing: 14) {
                Button("Expand", action: expand)
                Button("Save as PNG") { TeachVisualActions.savePNG(svg: url) }
                Button("Open in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .buttonStyle(.plain)
            .font(.geist(12, .semibold))
            .foregroundStyle(Theme.inkSecondary.color)
        }
    }
}

/// A web view that shows one local SVG file: JavaScript off, every network load blocked by a content rule,
/// read access only to the chat's Visuals folder. It loads once; SwiftUI re-renders don't reload it.
struct SVGWebView: NSViewRepresentable {
    let url: URL
    let readAccess: URL

    final class Coordinator {
        var loaded: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = false
        view.allowsBackForwardNavigationGestures = false
        load(into: view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.loaded != url { load(into: view, context: context) }
    }

    private func load(into view: WKWebView, context: Context) {
        context.coordinator.loaded = url
        let url = url, folder = readAccess
        // Fail closed: nothing loads until the blocking rule is in place.
        TeachVisualActions.blockNetwork { rules in
            guard let rules else { return }
            view.configuration.userContentController.removeAllContentRuleLists()
            view.configuration.userContentController.add(rules)
            view.loadFileURL(url, allowingReadAccessTo: folder)
        }
    }
}

// MARK: - Video

private struct VideoCard: View {
    let url: URL
    @State private var player: AVPlayer?
    @State private var hovering = false
    @Environment(\.merlinActivity) private var activity

    /// Opens the large view from the card's time; while it is open the card is paused, and on close it goes on from where the large one got to.
    private func expand() {
        guard let player else { return }
        let seconds = player.currentTime().seconds, playing = player.timeControlStatus != .paused
        player.pause()
        TeachZoom.show(.video(url: url, seconds: seconds.isFinite ? seconds : 0, playing: playing), activity: activity) { seconds, playing in
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if playing { player.play() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The player's own controls take the clicks, so only the glyph (shown on hover) and the "Expand" button open the large view.
            PlayerView(player: player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(teachVisualBackground)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                .overlay(alignment: .topTrailing) { ZoomExpandGlyph(shown: hovering, action: expand) }
                .onHover { hovering = $0 }
            HStack(spacing: 14) {
                Button("Expand", action: expand)
                Button("Replay") {
                    player?.seek(to: .zero)
                    player?.play()
                }
                Button("Open in QuickTime") { TeachVisualActions.openInQuickTime(url) }
            }
            .buttonStyle(.plain)
            .font(.geist(12, .semibold))
            .foregroundStyle(Theme.inkSecondary.color)
        }
        .onAppear {
            guard player == nil else { return }
            let p = AVPlayer(url: url)
            player = p
            // Made of scenes that were just playing: go on from the same moment.
            if let from = TeachScenes.Handoff.take(url) {
                p.seek(to: CMTime(seconds: from.seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                if from.playing { p.play() }
            }
        }
        .onDisappear { player?.pause() }
    }
}

/// While a video of several scenes renders: plays the ready scenes in order with each one's caption below. When the
/// next scene isn't ready yet it holds the last frame ("Next scene…"); after the last one it stops.
private struct ScenePlaylistCard: View {
    let progress: TeachScenes.Progress
    @StateObject private var model = ScenePlaylistModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlayerView(player: model.player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(teachVisualBackground)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if model.state.waiting {
                        Text("Next scene…")
                            .font(.geist(11, .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.45), in: Capsule())
                            .padding(10)
                            .transition(.opacity)
                    }
                }
            if let caption = model.caption, !caption.isEmpty {
                Text("Scene \(model.scene) · \(caption)")
                    .font(.geist(12))
                    .foregroundStyle(Theme.inkSecondary.color)
                    .lineLimit(2)
            }
        }
        .onAppear { model.feed(progress) }
        .onChange(of: progress) { _, p in model.feed(p) }
        .onDisappear { model.stop() }
    }
}

@MainActor
private final class ScenePlaylistModel: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var state = TeachScenes.PlaylistState()
    @Published private(set) var caption: String?
    @Published private(set) var scene = 1
    private var clips: [TeachScenes.Clip] = []
    private var finalURL: URL?
    private var durations: [Double] = []   // each scene's length, known once it has played to its end
    private var endObserver: NSObjectProtocol?
    private var timeObserver: Any?

    init() {
        player.actionAtItemEnd = .pause
        player.isMuted = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.recordPosition(t) }
        }
    }

    func feed(_ p: TeachScenes.Progress) {
        clips = p.clips
        finalURL = p.finalURL
        apply(state.update(count: p.clips.count, expected: p.expected))
        recordPosition(player.currentTime())
    }

    private func apply(_ action: TeachScenes.PlaylistState.Action) {
        switch action {
        case .play(let i):
            guard clips.indices.contains(i) else { return }
            let item = AVPlayerItem(url: clips[i].url)
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.ended() }
            }
            player.replaceCurrentItem(with: item)
            player.play()
            caption = clips[i].caption
            scene = clips[i].scene
        case .hold, .stop, .none:
            break
        }
    }

    private func ended() {
        // Its real length, once: an end after a replay (the user played scene 1 again while waiting) changes nothing.
        if let c = state.current, let d = player.currentItem?.duration, d.isNumeric {
            if durations.count <= c { durations += Array(repeating: 0, count: c + 1 - durations.count) }
            durations[c] = d.seconds
        }
        apply(state.itemEnded())
    }

    private func recordPosition(_ t: CMTime) {
        guard let finalURL, let c = state.current else { return }
        let seconds = TeachScenes.handoffSeconds(durations: durations, current: c, time: t.isNumeric ? t.seconds : 0)
        TeachScenes.Handoff.record(finalURL, seconds: seconds, playing: !state.finished)
    }

    func stop() {
        recordPosition(player.currentTime())
        player.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

// MARK: - While a visual is being made

/// "Rendering…" with a Cancel button, or the last error (with the install command when Manim is missing).
struct TeachVisualStatus: View {
    let stage: TeachVisuals.Stage?
    let error: TeachVisuals.Failure?
    let cancel: () -> Void
    let dismiss: () -> Void

    var body: some View {
        if let stage {
            VStack(alignment: .leading, spacing: 8) {
                if case .scenes(let progress) = stage, !progress.clips.isEmpty {
                    ScenePlaylistCard(progress: progress)
                }
                HStack(spacing: 12) {
                    ShimmerText(text: stage.text)
                    Button("Cancel", action: cancel)
                        .buttonStyle(.plain)
                        .font(.geist(12, .semibold))
                        .foregroundStyle(Theme.inkSecondary.color)
                }
            }
        } else if let error, error != .cancelled {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if error == .manimMissing {
                        Text("Manim is not installed. Install it in Terminal, then try again:")
                        Text(TeachVisuals.installCommand).font(.geistMono(12)).textSelection(.enabled)
                    } else {
                        Text(error.message).textSelection(.enabled)
                    }
                }
                .font(.geist(12))
                .foregroundStyle(Theme.inkSecondary.color)
                Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.inkTertiary.color)
                    .help("Dismiss")
            }
        }
    }
}

// MARK: - Helpers

enum TeachVisualActions {
    @MainActor private static var compiled: WKContentRuleList?
    @MainActor private static var waiting: [(WKContentRuleList?) -> Void] = []

    /// Blocks every load except local files. Compiled once; nil if WebKit refuses it (then nothing is shown).
    nonisolated(unsafe) static var blockRules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}}]"#

    @MainActor static func blockNetwork(_ ready: @escaping (WKContentRuleList?) -> Void) {
        if let compiled { return ready(compiled) }
        waiting.append(ready)
        guard waiting.count == 1 else { return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "merlin-visuals-offline", encodedContentRuleList: blockRules) { list, _ in
            MainActor.assumeIsolated {
                compiled = list
                let all = waiting
                waiting = []
                all.forEach { $0(list) }
            }
        }
    }

    static func openInQuickTime(_ url: URL) {
        let app = URL(fileURLWithPath: "/System/Applications/QuickTime Player.app")
        if FileManager.default.fileExists(atPath: app.path) {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Draws the SVG 1920 px wide and saves it as a PNG where you choose.
    @MainActor static func savePNG(svg url: URL) {
        guard let png = pngData(svg: url) else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Diagram.png"
        if panel.runModal() == .OK, let target = panel.url { try? png.write(to: target) }
    }

    /// The SVG as PNG data, 1920 px wide on the dark background (nil if it can't be drawn).
    static func pngData(svg url: URL) -> Data? {
        guard let image = NSImage(contentsOf: url) else { return nil }
        let aspect = TeachVisuals.svgAspect(at: url)
        let size = NSSize(width: 1920, height: (1920 / max(aspect, 0.2)).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        Theme.canvas.dark.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
