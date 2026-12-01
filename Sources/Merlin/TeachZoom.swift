import AppKit
import AVKit
import SwiftUI

/// The LARGE VIEW of a teaching visual: a click on a still, an interactive graph or a video in the chat opens it about 900 pt wide in
/// ONE panel (a new one replaces the old). Esc, the close button, or a click anywhere outside closes it. It is its own window: it never
/// touches the chat's saved size or position, and it works the same when the card sits in the Library.
/// - still: the SVG in the same web view as the card (vector, so it stays sharp at any size);
/// - graph: the live `GraphView`, its sliders usable (a new one: the card's slider values are not carried over);
/// - video: an AVPlayer that goes on from the card's time and hands its time back to the card on close.
/// The size rule (`windowSize`) is pure and tested; the panel is built by `makePanel` without ordering it in (the tests do that).
enum TeachZoom {
    enum Content {
        case still(url: URL, folder: URL)
        case graph(source: String, still: URL)
        case video(url: URL, seconds: Double, playing: Bool)

        /// The file whose removal (its chat was deleted) closes the window.
        var watched: URL {
            switch self {
            case .still(let url, _): return url
            case .graph(_, let still): return still
            case .video(let url, _, _): return url
            }
        }
    }

    // MARK: - Size (pure)

    /// The wanted width, the space kept free on every side of the screen's visible frame, and the narrowest the window gets.
    static let preferredWidth: CGFloat = 900
    static let screenMargin: CGFloat = 48
    static let minWidth: CGFloat = 360

    /// The window size for a picture of `aspect` (width ÷ height): `preferredWidth` wide, or narrower on a small screen; the height
    /// follows the aspect and is capped to the visible frame minus the margin (the width then shrinks with it). A very tall picture keeps at
    /// least `minWidth` (or the screen) so it stays usable; it is letterboxed inside.
    static func windowSize(aspect: CGFloat, visible: CGRect, preferredWidth: CGFloat = preferredWidth, margin: CGFloat = screenMargin) -> CGSize {
        let a = max(aspect, 0.05)
        let maxW = max(visible.width - 2 * margin, 200), maxH = max(visible.height - 2 * margin, 150)
        var w = min(preferredWidth, maxW)
        var h = w / a
        if h > maxH {
            h = maxH
            w = h * a
        }
        w = max(w, min(minWidth, maxW))
        return CGSize(width: w.rounded(), height: h.rounded())
    }

    /// The window's aspect for a graph: the drawing at the window's width, plus the title row, the sliders, the caption and the padding
    /// (about 36 pt for the title row and gaps, 26 pt a slider, 44 pt for a caption, 44 pt of padding).
    static func graphAspect(_ spec: GraphSpec, width: CGFloat = preferredWidth) -> CGFloat {
        let canvas = (width - 44) * max(spec.aspect, 0.2)
        let extra: CGFloat = 36 + 26 * CGFloat(spec.sliders.count) + (spec.caption == nil ? 0 : 44) + 44
        return width / (canvas + extra)
    }

    /// The aspect the window gets for this content.
    static func aspect(of content: Content) -> CGFloat {
        switch content {
        case .still(let url, _): return TeachVisuals.svgAspect(at: url)
        case .graph(let source, let still):
            if let spec = GraphCache.spec(for: source) { return graphAspect(spec) }
            return TeachVisuals.svgAspect(at: still)
        case .video: return 16.0 / 9.0
        }
    }

    // MARK: - The panel

    /// The window: a floating panel above the chat (which is at the status-bar level), able to take the keyboard for Esc and the player.
    final class Panel: FloatingPanel {
        var onEscape: (() -> Void)?

        init(size: CGSize) {
            super.init(size: size, canKey: true)
            level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            appearance = NSAppearance(named: .darkAqua)
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        }

        override func cancelOperation(_ sender: Any?) { onEscape?() }
    }

    /// What `makePanel` returns: the panel (never ordered in), its size, and the video player when the content is a video.
    struct Built {
        let panel: Panel
        let size: CGSize
        let player: AVPlayer?
    }

    /// Builds the window for `content` on a screen whose visible frame is `visible`, centred in it. Nothing is shown and no monitor or timer is started.
    @MainActor
    static func makePanel(_ content: Content, visible: CGRect, close: @escaping () -> Void = {}) -> Built {
        let size = windowSize(aspect: aspect(of: content), visible: visible)
        var player: AVPlayer?
        if case .video(let url, let seconds, let playing) = content {
            let p = AVPlayer(url: url)
            if seconds > 0 { p.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
            if playing { p.play() }
            player = p
        }
        let panel = Panel(size: size)
        let host = NSHostingView(rootView: TeachZoomView(content: content, size: size, player: player, close: close))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height), display: false)
        return Built(panel: panel, size: size, player: player)
    }

    // MARK: - Open and close (one at a time)

    @MainActor
    private final class Session {
        let built: Built
        var onClose: ((_ seconds: Double, _ playing: Bool) -> Void)?
        var monitors: [Any] = []
        var timer: Timer?
        var previousKey: NSWindow?
        init(_ built: Built) { self.built = built }
    }

    @MainActor private static var current: Session?

    /// Whether the large view is open (the tests and the chat ask).
    @MainActor static var isOpen: Bool { current != nil }

    /// Opens `content` large; an open one is replaced. `activity` is called every second while it is open (so the chat that holds the card
    /// does not fade as idle). `onClose` gets the video's time and whether it was playing, to hand back to the card.
    @MainActor
    static func show(_ content: Content, activity: @escaping () -> Void = {}, onClose: ((_ seconds: Double, _ playing: Bool) -> Void)? = nil) {
        if let old = current { end(old, animated: false) }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let built = makePanel(content, visible: visible, close: { TeachZoom.close() })
        let session = Session(built)
        session.onClose = onClose
        session.previousKey = NSApp.keyWindow
        current = session
        built.panel.onEscape = { [weak session] in if let session { end(session, animated: true) } }

        // Esc, and a click anywhere outside the panel (the click still reaches what is under it: the monitor only watches).
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak session] event in
            guard let session else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53, event.window === session.built.panel {
                    end(session, animated: true)
                    return nil
                }
            } else if event.window !== session.built.panel {
                end(session, animated: true, restoreKey: false)
            }
            return event
        }) { session.monitors.append(m) }
        // A click in another app closes it too (global monitors never see this app's own windows).
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak session] _ in
            if let session { MainActor.assumeIsolated { end(session, animated: true, restoreKey: false) } }
        }) { session.monitors.append(m) }
        // Keeps the chat awake, and closes the window when its picture or chat is deleted (the file is gone).
        let watched = content.watched
        session.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak session] _ in
            MainActor.assumeIsolated {
                guard let session else { return }
                if !FileManager.default.fileExists(atPath: watched.path) { end(session, animated: true) } else { activity() }
            }
        }

        let panel = built.panel
        let still = Motion.still
        panel.alphaValue = still ? 1 : 0
        panel.makeKeyAndOrderFront(nil)
        if !still {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = Motion.easeOut
                panel.animator().alphaValue = 1
            }
            // From 0.96, a critically damped spring (no bounce); under Reduce Motion `popIn` skips and only the fade stays.
            if let view = panel.contentView { Motion.popIn(view, from: 0.96, response: 0.25, damping: 1) }
        }
        DispatchQueue.main.async { panel.invalidateShadow() }
    }

    /// Closes the open window, if any.
    @MainActor
    static func close() {
        if let s = current { end(s, animated: true) }
    }

    @MainActor
    private static func end(_ session: Session, animated: Bool, restoreKey: Bool = true) {
        guard current === session else { return } // already closed (a monitor and a button can both fire)
        current = nil
        session.monitors.forEach(NSEvent.removeMonitor)
        session.monitors.removeAll()
        session.timer?.invalidate()
        session.timer = nil
        if let player = session.built.player {
            let seconds = player.currentTime().seconds, playing = player.timeControlStatus != .paused
            player.pause()
            session.onClose?(seconds.isFinite ? seconds : 0, playing)
        }
        let panel = session.built.panel
        panel.onEscape = nil
        // The chat gets the keyboard back (it was key when the card was clicked), but only when no click moved it elsewhere:
        // not after an outside click (the clicked window takes the key itself, or another app did).
        if restoreKey, panel.isKeyWindow, let key = session.previousKey, key !== panel, key.isVisible, key.canBecomeKey { key.makeKey() }
        session.previousKey = nil
        guard animated, !Motion.still else {
            panel.orderOut(nil)
            panel.contentView = nil
            return
        }
        if let view = panel.contentView { Motion.shrinkOut(view, to: 0.97, duration: 0.16) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = Motion.easeIn
            panel.animator().alphaValue = 0
        }, completionHandler: {
            // This panel only (a newer one may be open by now): it is a separate object, so nothing of the new window is touched.
            panel.orderOut(nil)
            panel.contentView = nil
        })
    }
}

// MARK: - The content

private struct TeachZoomView: View {
    let content: TeachZoom.Content
    let size: CGSize
    let player: AVPlayer?
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                switch content {
                case .still(let url, let folder):
                    SVGWebView(url: url, readAccess: folder)
                case .graph(let source, _):
                    ScrollView(.vertical, showsIndicators: false) {
                        GraphView(source: source).padding(12)
                    }
                case .video:
                    ZoomPlayerView(player: player)
                }
            }
            .frame(width: size.width, height: size.height)
            ZoomCloseButton(action: close).padding(10)
        }
        .frame(width: size.width, height: size.height)
        .background(teachVisualBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.container, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.container, style: .continuous).strokeBorder(Theme.hairlineStrong.color, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}

/// The player in the large view: the same inline controls as the card, without the full-screen button (the window is already large).
private struct ZoomPlayerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// The close button, in the style of the chat's header buttons (a 22 pt chip, a hairline wash on hover), on a dark wash so it reads over any picture.
private struct ZoomCloseButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.geist(10.5, .semibold))
                .foregroundStyle(Theme.ink.color.opacity(hovering ? 1 : 0.8))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.black.opacity(hovering ? 0.62 : 0.42)))
                .overlay(Circle().strokeBorder(Theme.hairlineStrong.color, lineWidth: 1))
        }
        .buttonStyle(ZoomPressStyle())
        .onHover { h in withAnimation(Motion.still ? nil : Motion.animation(Motion.small)) { hovering = h } }
        .help("Close (Esc)")
    }
}

private struct ZoomPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.reduceMotion && !Motion.still ? 0.92 : 1)
            .animation(Motion.still ? nil : Motion.animation(Motion.small), value: configuration.isPressed)
    }
}

/// The small "expand" glyph that shows over a card on hover (a still or a video); a click opens the large view.
struct ZoomExpandGlyph: View {
    let shown: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.geist(10.5, .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.black.opacity(0.5)))
        }
        .buttonStyle(ZoomPressStyle())
        .padding(8)
        .opacity(shown ? 1 : 0)
        .animation(Motion.still ? nil : Motion.animation(Motion.small), value: shown)
        .allowsHitTesting(shown)
        .help("Open large")
    }
}
