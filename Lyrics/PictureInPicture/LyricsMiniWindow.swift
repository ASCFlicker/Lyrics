#if os(macOS)
import AppKit
import SwiftUI

/// The Mac's floating lyrics: the iPhone Picture in Picture strip in a small window that stays
/// above other apps, on every Space and over full-screen apps. Unlike Picture in Picture it's a
/// live view, so it can be dragged, resized freely and used: hovering shows
/// playback buttons, a double-click opens the app, and right-clicking has the same commands.
///
/// It's a non-activating panel, so clicking its buttons controls Spotify without pulling the
/// app in front of whatever you're working in. Lines are only redrawn when they change, and at
/// 60 frames a second only while a transition plays.
@MainActor
final class LyricsMiniWindowController: NSObject, ObservableObject {
    static let shared = LyricsMiniWindowController()
    /// Whether the window was up when the app quit, so it comes back next time.
    static let shownKey = "showsFloatingLyrics"
    private static let frameName = "LyricsMiniWindow"

    @Published private(set) var isShown = false
    /// What the window shows; nil until the first tick.
    @Published private(set) var scene: LyricsPiPScene?
    /// Opens the main window when it's been closed; set by the main window once it's been open.
    var openMainWindow: (() -> Void)?

    private var panel: NSPanel?
    private var animator = LyricsPiPAnimator()
    private var tickTask: Task<Void, Never>?
    private var occlusionObserver: (any NSObjectProtocol)?
    private let source = LyricsPiPSource.shared
    private let coordinator = PlaybackCoordinator.shared

    // MARK: Showing and hiding

    func toggle() {
        isShown ? hide() : show()
    }

    func show() {
        let panel = panel ?? makePanel()
        if let screen = panel.screen ?? NSScreen.main {
            panel.setFrame(LyricsMiniWindowLayout.fitted(panel.frame, in: screen.visibleFrame), display: false)
        }
        isShown = true
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        // It opens on the line being sung now, rather than fading to it from the one it closed on.
        animator.reset()
        tick(force: true)
        panel.orderFrontRegardless()
        updateActivity()
    }

    /// Puts the window away. Closing it when it's all that's left of the app quits, as closing
    /// the main window does.
    func hide() {
        guard isShown else { return }
        isShown = false
        UserDefaults.standard.set(false, forKey: Self.shownKey)
        panel?.orderOut(nil)
        updateActivity()
        if !NSApp.isHidden, !hasOtherWindows {
            NSApp.terminate(nil)
        }
    }

    /// Brings the window back at launch if it was up when the app last quit.
    func restoreIfNeeded() {
        if UserDefaults.standard.bool(forKey: Self.shownKey) || ProcessInfo.processInfo.arguments.contains("-ShowFloatingLyrics") {
            show()
        }
    }

    /// Brings the app's main window forward, opening it again if it was closed.
    func showMainWindow() {
        NSApp.activate()
        if let window = mainWindows.first {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let openMainWindow {
            openMainWindow()
        } else {
            // It hasn't been open since the app started, so this does what a click in the Dock does.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    private var mainWindows: [NSWindow] {
        NSApp.windows.filter { $0 !== panel && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
    }

    private var hasOtherWindows: Bool { !mainWindows.isEmpty }

    private func makePanel() -> NSPanel {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = LyricsMiniPanel.make(
            contentRect: LyricsMiniWindowLayout.defaultFrame(in: visible),
            rootView: LyricsMiniWindowView(controller: self)
        )
        panel.delegate = self

        if !panel.setFrameUsingName(Self.frameName) {
            panel.setFrame(LyricsMiniWindowLayout.defaultFrame(in: visible), display: false)
        }
        panel.setFrameAutosaveName(Self.frameName)

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateActivity() }
        }
        self.panel = panel
        return panel
    }

    /// Back to the strip it first opened as, keeping its top-right corner.
    func resetSize() {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let size = LyricsMiniWindowLayout.size(width: LyricsMiniWindowLayout.defaultWidth)
        let frame = CGRect(x: panel.frame.maxX - size.width, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        panel.setFrame(LyricsMiniWindowLayout.fitted(frame, in: screen.visibleFrame), display: true, animate: true)
    }

    // MARK: Drawing

    /// Draws while the window can be seen. The Mac app stops polling Spotify when none of its
    /// windows can be seen, and the main window is often behind other apps or closed while this
    /// one is up, so it keeps polling, and the lyric clock running, while this window shows.
    private func updateActivity() {
        let isVisible = isShown && (panel?.occlusionState.contains(.visible) ?? false)
        SpotifyPlayerService.shared.keepsPollingInBackground = isVisible
        if isVisible {
            startTicking()
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    private func startTicking() {
        guard tickTask == nil else { return }
        // Back in sight, maybe after a while: straight to the line being sung now.
        animator.reset()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                let animating = self?.tick() ?? false
                // 60 frames a second while lines move; otherwise the coordinator's own pace,
                // with the view only redrawn when something changed.
                try? await Task.sleep(for: .milliseconds(animating ? 16 : 200))
            }
        }
    }

    /// Updates `scene` if something is due; true while a transition plays.
    @discardableResult
    private func tick(force: Bool = false) -> Bool {
        animator.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let laterLines = LyricsMiniWindowLayout.laterLines(for: panel?.frame.size ?? .zero)
        switch animator.step(to: source.target(laterLines: laterLines), at: Date(), force: force || scene == nil) {
        case .wait, .resend:
            // A live view keeps showing what it last drew.
            break
        case let .draw(shown):
            scene = LyricsPiPScene(frame: shown.frame, backdrop: source.backdrop(for: shown.backdrop))
            #if DEBUG
            dumpSoon()
            #endif
        case let .animate(transition, from, to, progress):
            scene = LyricsPiPScene(
                frame: to.frame,
                backdrop: source.backdrop(for: to.backdrop),
                transition: .init(from: transition.from, fromBackdrop: source.backdrop(for: from), kind: transition.kind, progress: progress)
            )
        }
        return animator.isAnimating
    }

    #if DEBUG
    private var dumpedFrames = 0

    /// With `-MiniWindowDump YES`, saves the window as a PNG in the app's temporary folder
    /// (logged) after each line change, for mockups without screen recording.
    private func dumpSoon() {
        guard UserDefaults.standard.bool(forKey: "MiniWindowDump") else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MiniWindowDump")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard let view = panel?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            dumpedFrames += 1
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(String(format: "mini-%04d.png", dumpedFrames))
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            if dumpedFrames == 1 { NSLog("Floating lyrics frames: %@", folder.path) }
        }
    }
    #endif

    // MARK: Playback

    var canControlPlayback: Bool {
        coordinator.track != nil && SpotifyAuthService.shared.canControlPlayback
    }

    func togglePlayPause() { coordinator.togglePlayPause() }
    func skipToNext() { coordinator.skipToNext() }
    func skipToPrevious() { coordinator.skipToPrevious() }
}

extension LyricsMiniWindowController: NSWindowDelegate {
    nonisolated func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Kept for next time rather than closed.
        MainActor.assumeIsolated { hide() }
        return false
    }
}

/// Becomes key only for keyboard shortcuts typed while it's in front, never just from a click.
final class LyricsMiniPanel: NSPanel {
    /// The floating panel showing `rootView`, sized only by the person and the app, never by
    /// its SwiftUI content.
    static func make(contentRect: CGRect, rootView: some View) -> LyricsMiniPanel {
        let panel = LyricsMiniPanel(
            contentRect: contentRect,
            styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Floating Lyrics"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        // On every Space, and over full-screen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Stays up when another app is in front, and when this one is hidden.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .utilityWindow
        panel.backgroundColor = .black
        // Resizes freely: taller shows more lines, and the smallest still fits the sung and
        // next lines.
        panel.minSize = LyricsMiniWindowLayout.minimumSize
        panel.maxSize = LyricsMiniWindowLayout.maximumSize
        panel.contentView = hostingContainer(for: rootView, size: contentRect.size)
        return panel
    }

    /// `rootView` in a hosting view inside a plain view that follows the window's size.
    ///
    /// The hosting view mustn't be the window's content view: SwiftUI then keeps the window
    /// within its content's size after every window layout, whatever `sizingOptions` says.
    /// Resizing the window changes the title bar's safe area, which invalidates that size, so
    /// a tall window could be resized again and again in one layout pass until AppKit threw
    /// ("more Update Constraints in Window passes than there are views in the window") and the
    /// app crashed. One level down, the hosting view only follows its container.
    static func hostingContainer(for rootView: some View, size: CGSize) -> NSView {
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        return container
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Escape and ⌘W put the window away, Space plays or pauses.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: LyricsMiniWindowController.shared.hide()
        case 49:
            if LyricsMiniWindowController.shared.canControlPlayback {
                LyricsMiniWindowController.shared.togglePlayPause()
            }
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
            LyricsMiniWindowController.shared.hide()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Views

/// The window's content: the strip, scaled to the window, with buttons that fade in on hover.
struct LyricsMiniWindowView: View {
    @ObservedObject var controller: LyricsMiniWindowController
    @ObservedObject private var coordinator = PlaybackCoordinator.shared
    @State private var isHovering = false
    #if DEBUG
    /// `-MiniWindowShowsControls` keeps the hover buttons up, for mockups.
    private let alwaysShowsControls = UserDefaults.standard.bool(forKey: "MiniWindowShowsControls")
    #else
    private let alwaysShowsControls = false
    #endif

    var body: some View {
        GeometryReader { geo in
            let scale = LyricsMiniWindowLayout.scale(for: geo.size)
            ZStack {
                if let scene = controller.scene {
                    sized(scene, to: geo.size)
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                } else {
                    Color.black
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .onTapGesture(count: 2) { controller.showMainWindow() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .overlay {
                if isHovering || alwaysShowsControls {
                    LyricsMiniWindowControls(controller: controller, isPlaying: coordinator.isPlaying, scale: scale)
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) { isHovering = hovering }
        }
        .contextMenu { menu }
        .environment(\.colorScheme, .dark)
    }

    /// The scene laid out for the window: the strip, with more lines below in a taller window.
    private func sized(_ scene: LyricsPiPScene, to size: CGSize) -> LyricsPiPScene {
        var scene = scene
        scene.size = LyricsMiniWindowLayout.layoutSize(for: size)
        return scene
    }

    @ViewBuilder
    private var menu: some View {
        Group {
            Button(coordinator.isPlaying ? "Pause" : "Play") { controller.togglePlayPause() }
            Button("Next") { controller.skipToNext() }
            Button("Previous") { controller.skipToPrevious() }
        }
        .disabled(!controller.canControlPlayback)
        Divider()
        Button("Open Lyrics") { controller.showMainWindow() }
        Button("Reset Size") { controller.resetSize() }
        Divider()
        Button("Close Floating Lyrics") { controller.hide() }
    }

    private var accessibilityText: String {
        guard let frame = controller.scene?.frame else { return "Floating lyrics" }
        switch frame.content {
        case let .lyrics(_, current, next):
            let sung = current.map(\.text).joined(separator: ", ")
            return sung.isEmpty ? (next.map { "Up next: \($0)" } ?? frame.title) : sung
        case let .instrumental(_, next, _):
            return "Instrumental. Up next: \(next)"
        case let .message(text):
            return text
        }
    }
}

/// Close and open-app buttons at the top left, playback at the bottom right, over a light
/// shade so they read against any art. Sized with the window, within limits.
private struct LyricsMiniWindowControls: View {
    @ObservedObject var controller: LyricsMiniWindowController
    let isPlaying: Bool
    let scale: CGFloat

    var body: some View {
        let size = min(1.3, max(0.85, scale * 1.4))
        ZStack {
            LinearGradient(colors: [.black.opacity(0.3), .clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack {
                HStack(spacing: 6 * size) {
                    roundButton("xmark", label: "Close Floating Lyrics", help: "Close", size: size) { controller.hide() }
                    roundButton("arrow.up.left.and.arrow.down.right", label: "Open Lyrics", help: "Open Lyrics", size: size) { controller.showMainWindow() }
                    Spacer()
                }
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 2 * size) {
                        playbackButton("backward.fill", label: "Previous", size: size) { controller.skipToPrevious() }
                        playbackButton(isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play", size: size, large: true) {
                            controller.togglePlayPause()
                        }
                        playbackButton("forward.fill", label: "Next", size: size) { controller.skipToNext() }
                    }
                    .padding(.horizontal, 6 * size)
                    .padding(.vertical, 3 * size)
                    .glassEffect(.regular, in: .capsule)
                    .opacity(controller.canControlPlayback ? 1 : 0.45)
                    .disabled(!controller.canControlPlayback)
                }
            }
            .padding(10 * size)
        }
    }

    private func roundButton(_ symbol: String, label: String, help: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10 * size, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 24 * size, height: 24 * size)
                .glassEffect(.regular, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(help)
    }

    private func playbackButton(_ symbol: String, label: String, size: CGFloat, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: (large ? 17 : 13) * size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30 * size, height: 28 * size)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Floats the lyrics in a small window over other apps, or puts it away.
struct LyricsMiniWindowButton: View {
    @ObservedObject private var controller = LyricsMiniWindowController.shared

    var body: some View {
        Button {
            controller.toggle()
        } label: {
            Image(systemName: controller.isShown ? "pip.exit" : "pip.enter")
                .font(.body.weight(.semibold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(controller.isShown ? "Close Floating Lyrics (⌥⌘L)" : "Float Lyrics over Other Apps (⌥⌘L)")
        .accessibilityLabel(controller.isShown ? "Close floating lyrics" : "Float lyrics over other apps")
    }
}

/// The Window menu's Floating Lyrics item.
struct LyricsMiniWindowCommand: View {
    @ObservedObject var controller: LyricsMiniWindowController

    var body: some View {
        Toggle("Floating Lyrics", isOn: Binding(get: { controller.isShown }, set: { $0 ? controller.show() : controller.hide() }))
            .keyboardShortcut("l", modifiers: [.command, .option])
    }
}
#endif
