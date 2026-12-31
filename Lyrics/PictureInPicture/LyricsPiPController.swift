#if os(iOS)
import AVFoundation
import AVKit
import Combine
import OSLog
import SwiftUI
import UIKit

private let logger = Logger(subsystem: "Lyrics", category: "PictureInPicture")

/// Shows the synced lyrics in a Picture in Picture window that floats over other apps.
///
/// Picture in Picture only shows video, so the lyrics are drawn as frames (`LyricsPiPCard`) and
/// fed to a sample buffer display layer, a new one only when the line changes. The window's own
/// play and skip buttons control Spotify. While the window is up the app keeps polling Spotify
/// and plays silent audio mixed with Spotify's, so iOS doesn't suspend it and the lyrics keep
/// moving.
@MainActor
final class LyricsPiPController: NSObject, ObservableObject {
    static let shared = LyricsPiPController()

    /// The floating window is up.
    @Published private(set) var isActive = false
    /// The system can show the window now.
    @Published private(set) var isPossible = false
    /// Shows Now Playing as the window goes back into the app; set by the app shell, and gone
    /// once nobody is signed in.
    var onRestore: (() -> Void)?

    let displayLayer = AVSampleBufferDisplayLayer()
    private var pictureInPicture: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    /// The window's clock, which drives its progress bar.
    private var clock: CMTimebase?
    private var tickTask: Task<Void, Never>?
    /// The song the window's progress bar was last set up for.
    private var timelineTrackID: String?
    private var sources = LyricsPiPSources()
    /// Bridges a button tap to AVKit's will-start or failure callback. Automatic starts
    /// go straight to will-start, where isActive takes over through the end of restore.
    private var isStarting = false
    private var keepAlive: AVAudioPlayer?
    private var interruptionObserver: (any NSObjectProtocol)?
    private var cancellables = Set<AnyCancellable>()
    private let coordinator = PlaybackCoordinator.shared
    /// Keeps the window's close button from pausing the song: see `LyricsPiPPauseHold`.
    private var pauseHold = LyricsPiPPauseHold()

    /// Playing, as the window shows it: paused already while a pause from it waits.
    private var showsPlaying: Bool {
        coordinator.isPlaying && !pauseHold.isPausePending
    }

    private override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        clock = timebase
        displayLayer.controlTimebase = timebase
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                self?.handleAudioInterruption(typeRaw: rawType, optionsRaw: rawOptions)
            }
        }

        // Unlocked: draw the line being sung now, rather than at the next slow tick.
        SpotifyPlayerService.shared.$isScreenLocked
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] isLocked in
                if !isLocked { self?.restartTicking() }
            }
            .store(in: &cancellables)

        // Logged out, or Spotify ended the session.
        SpotifyAuthService.shared.$isAuthenticated
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] isAuthenticated in
                guard !isAuthenticated, !Self.isDemo else { return }
                // The shell it goes back to is on its way out.
                self?.onRestore = nil
                self?.closeIfSignedOut(isSignedIn: false, isAppActive: UIApplication.shared.applicationState == .active)
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIScene.didActivateNotification)
            .sink { [weak self] _ in
                self?.closeIfSignedOut(isSignedIn: Self.isSignedIn, isAppActive: true)
            }
            .store(in: &cancellables)
    }

    private static var isSignedIn: Bool {
        SpotifyAuthService.shared.isAuthenticated || isDemo
    }

    /// The demo song plays without signing in.
    private static var isDemo: Bool {
        #if DEBUG
        DemoSong.isActive
        #else
        false
        #endif
    }

    // MARK: Starting and stopping

    func toggle() {
        guard let pictureInPicture else { return }
        if pictureInPicture.isPictureInPictureActive {
            pictureInPicture.stopPictureInPicture()
        } else if !isStarting, !isActive {
            isStarting = true
            startTicking()
            forcesDraw = true
            tick()
            pictureInPicture.startPictureInPicture()
        }
    }

    /// Puts the window away once nobody is signed in, as soon as iOS lets the app: see
    /// `LyricsPiPSignOut`.
    private func closeIfSignedOut(isSignedIn: Bool, isAppActive: Bool) {
        switch LyricsPiPSignOut.step(isWindowUp: isActive, isSignedIn: isSignedIn, isAppActive: isAppActive) {
        case .nothing:
            break
        case .closeWindow:
            pictureInPicture?.stopPictureInPicture()
        case .stopKeepingAwake:
            SpotifyPlayerService.shared.keepsPollingInBackground = false
            stopKeepAlive()
        }
    }

    /// Shows the lyrics the window was floating, for when its return button opens the app.
    func restoreInterface() {
        onRestore?()
    }

    /// A source view came on screen: get the window ready to start, from the button or when the
    /// app leaves the screen.
    fileprivate func sourceAppeared(_ id: UUID, visible: Bool) {
        sources.appeared(id, visible: visible)
        setUpIfNeeded()
        if pictureInPicture != nil { activateAudioSession() }
        updateTicking()
    }

    fileprivate func setSourceVisible(_ visible: Bool, for id: UUID) {
        sources.setVisible(visible, for: id)
        updateTicking()
    }

    fileprivate func sourceDisappeared(_ id: UUID) {
        sources.disappeared(id)
        stopIfIdle()
    }

    private func setUpIfNeeded() {
        guard pictureInPicture == nil else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            logger.info("Picture in Picture isn't supported here")
            return
        }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        // Leaving the app with the lyrics on screen floats them, as a video would.
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor in self?.isPossible = possible }
        }
        pictureInPicture = controller
    }

    private func updateTicking() {
        if sources.needsFrames(isStarting: isStarting, isActive: isActive) {
            startTicking()
            return
        }
        tickTask?.cancel()
        tickTask = nil
    }

    /// Only unmounting a source or closing the window can release the audio session.
    private func stopIfIdle() {
        updateTicking()
        guard tickTask == nil, sources.isEmpty, pictureInPicture != nil else { return }
        stopKeepAlive()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Frames

    private var animator = LyricsPiPAnimator()
    /// The last image drawn, sent again for the heartbeat.
    private var lastImage: CGImage?
    private let source = LyricsPiPSource.shared
    /// Set to draw on the next tick even if nothing changed (a resized window).
    private var forcesDraw = false

    private func startTicking() {
        guard tickTask == nil else { return }
        animator.reset()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let animating = self.tick()
                try? await Task.sleep(for: self.pace.interval(isAnimating: animating))
            }
        }
    }

    /// Ticks now rather than when the loop next would, if it's running.
    private func restartTicking() {
        guard tickTask != nil else { return }
        tickTask?.cancel()
        tickTask = nil
        startTicking()
    }

    private var pace: LyricsPiPPace {
        let player = SpotifyPlayerService.shared
        return .current(isWindowUp: isActive, isScreenLocked: player.isScreenLocked, isInBackground: player.isInBackground)
    }

    /// Draws whatever is due; true while a transition plays.
    @discardableResult
    private func tick() -> Bool {
        let now = Date()
        let pace = self.pace
        // Asked for behind the lock screen too, so a new song's background and translations are
        // there once it's unlocked.
        let target = source.target()
        guard pace != .locked else {
            // The line shown before is out of date by the time it's seen again.
            animator.reset()
            syncTimeline()
            return false
        }
        animator.animates = pace == .full
        animator.reduceMotion = UIAccessibility.isReduceMotionEnabled
        let step = animator.step(to: target, at: now, force: forcesDraw)
        forcesDraw = false

        switch step {
        case .wait:
            break
        case .resend:
            if let lastImage {
                enqueue(lastImage)
            }
        case let .draw(shown):
            draw(LyricsPiPScene(frame: shown.frame, backdrop: source.backdrop(for: shown.backdrop)))
        case let .animate(transition, from, to, progress):
            draw(LyricsPiPScene(
                frame: to.frame,
                backdrop: source.backdrop(for: to.backdrop),
                transition: .init(from: transition.from, fromBackdrop: source.backdrop(for: from), kind: transition.kind, progress: progress)
            ))
        }
        syncTimeline()
        return animator.isAnimating
    }

    private func draw(_ scene: LyricsPiPScene) {
        let renderer = ImageRenderer(content: scene)
        renderer.scale = 2
        guard let image = renderer.cgImage else {
            logger.error("Couldn't draw a lyrics frame")
            return
        }
        lastImage = image
        enqueue(image)
        #if DEBUG
        dump(image)
        #endif
    }

    private func enqueue(_ image: CGImage) {
        guard let sample = Self.sampleBuffer(for: image, at: clock.map(CMTimebaseGetTime) ?? .zero) else {
            logger.error("Couldn't make a sample buffer")
            return
        }
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed {
            logger.error("Display layer failed: \(renderer.error?.localizedDescription ?? "unknown", privacy: .public)")
            renderer.flush()
        }
        renderer.enqueue(sample)
    }

    #if DEBUG
    private var dumpedFrames = 0

    /// With `-PiPFrameDump <folder>`, saves each frame drawn as a PNG there, so the window can
    /// be looked at where Picture in Picture can't run (the simulator).
    private func dump(_ image: CGImage) {
        guard let folder = UserDefaults.standard.string(forKey: "PiPFrameDump"),
              let data = UIImage(cgImage: image).pngData() else { return }
        dumpedFrames += 1
        let name = String(format: "frame-%05d-%.3f.png", dumpedFrames, Date().timeIntervalSinceReferenceDate)
        try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
    #endif

    /// Wraps `image` in a sample buffer that shows as soon as it's enqueued.
    private static func sampleBuffer(for image: CGImage, at time: CMTime) -> CMSampleBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, image.width, image.height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        guard context != nil else { return nil }

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        )
        guard let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }

    // MARK: Progress bar

    /// Sets the window's clock to the song's position when it has drifted, and tells the window
    /// when the song or play state changed so its progress bar and play button follow.
    private func syncTimeline() {
        guard let clock else { return }
        let trackChanged = timelineTrackID != coordinator.track?.id
        let resync = LyricsPiPTimeline.needsResync(
            clockSeconds: CMTimebaseGetTime(clock).seconds,
            clockRate: CMTimebaseGetRate(clock),
            progressMs: coordinator.clock.progressMs,
            isPlaying: showsPlaying
        )
        guard trackChanged || resync else { return }
        timelineTrackID = coordinator.track?.id
        CMTimebaseSetTime(clock, time: CMTime(value: CMTimeValue(coordinator.clock.progressMs), timescale: 1000))
        CMTimebaseSetRate(clock, rate: showsPlaying ? 1 : 0)
        pictureInPicture?.invalidatePlaybackState()
    }

    // MARK: Staying awake

    /// Playback that mixes with Spotify's rather than interrupting it. Picture in Picture needs
    /// an active playback session.
    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            logger.error("Audio session failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Plays silence on a loop, so iOS treats the app as playing audio and doesn't suspend it
    /// while the window is up.
    private func startKeepAlive() {
        activateAudioSession()
        if keepAlive == nil {
            keepAlive = try? AVAudioPlayer(data: Self.silence)
            keepAlive?.numberOfLoops = -1
            keepAlive?.volume = 0
        }
        keepAlive?.play()
    }

    private func stopKeepAlive() {
        keepAlive?.stop()
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        if type == .ended, isActive, Self.isSignedIn {
            let options = optionsRaw.map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if options.contains(.shouldResume) || keepAlive?.isPlaying == false {
                startKeepAlive()
            }
        }
    }

    /// One second of silent 16-bit mono WAV.
    private static let silence: Data = {
        let sampleRate: UInt32 = 8000
        let dataSize = sampleRate * 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }()

    private func windowStarted() {
        isStarting = false
        isActive = true
        pauseHold.windowOpened()
        // Keep the lyrics in step with Spotify while the app is off screen.
        SpotifyPlayerService.shared.keepsPollingInBackground = true
        startKeepAlive()
        startTicking()
    }

    /// Pauses the song for a pause from the window that waited out its grace period, unless the
    /// window began closing meanwhile, which means it was the close button's.
    private func commitPause(_ request: Int) {
        let pauses = pauseHold.commit(request)
        logger.debug("Pause from the window \(pauses ? "taken" : "dropped", privacy: .public)")
        if pauses, coordinator.isPlaying, SpotifyAuthService.shared.canControlPlayback {
            coordinator.togglePlayPause()
        }
        syncTimeline()
        pictureInPicture?.invalidatePlaybackState()
    }

    private func windowStopped() {
        isStarting = false
        isActive = false
        pauseHold.windowClosing()
        SpotifyPlayerService.shared.keepsPollingInBackground = false
        stopKeepAlive()
        stopIfIdle()
    }
}

// MARK: - Picture in Picture delegates

extension LyricsPiPController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { windowStarted() }
    }

    /// Comes as the close button is tapped, and as the window goes back into the app, so a pause
    /// the close button asked for just before is dropped.
    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { pauseHold.windowClosing() }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { windowStopped() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        logger.error("Picture in Picture failed to start: \(error.localizedDescription, privacy: .public)")
        MainActor.assumeIsolated { windowStopped() }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated { restoreInterface() }
        completionHandler(true)
    }
}

extension LyricsPiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    /// The window's play and pause button. The close button pauses through here too, just before
    /// the window goes, so a pause waits a moment and is dropped if the window starts closing.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated {
            logger.debug("Window asked to \(playing ? "play" : "pause", privacy: .public)")
            guard SpotifyAuthService.shared.canControlPlayback else {
                syncTimeline()
                pictureInPicture?.invalidatePlaybackState()
                return
            }
            if playing {
                pauseHold.playRequested()
                if !coordinator.isPlaying {
                    coordinator.togglePlayPause()
                }
            } else if let request = pauseHold.pauseRequested() {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: LyricsPiPPauseHold.grace)
                    self?.commitPause(request)
                }
            }
            syncTimeline()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            guard let duration = coordinator.track?.durationMs, duration > 0 else {
                // Nothing playing: a live stream's range, which hides the progress bar.
                return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
            }
            return CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue(duration), timescale: 1000))
        }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { !showsPlaying }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        MainActor.assumeIsolated {
            guard tickTask != nil else { return }
            forcesDraw = true
            tick()
        }
    }

    /// The window's skip buttons go to the next or previous song rather than 15 seconds on or back.
    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        MainActor.assumeIsolated {
            guard SpotifyAuthService.shared.canControlPlayback else { return }
            if skipInterval.seconds > 0 {
                coordinator.skipToNext()
            } else {
                coordinator.skipToPrevious()
            }
        }
        completionHandler()
    }

    nonisolated func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ controller: AVPictureInPictureController) -> Bool {
        false
    }
}

// MARK: - Views

/// Hosts the display layer the window starts from. It has to be in the window hierarchy for
/// Picture in Picture to start, so it sits (tiny) behind the button.
private struct LyricsPiPSourceView: UIViewRepresentable {
    final class LayerView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            LyricsPiPController.shared.displayLayer.frame = bounds
        }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.isUserInteractionEnabled = false
        view.layer.addSublayer(LyricsPiPController.shared.displayLayer)
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {}
}

/// Floats the lyrics over other apps, or brings them back.
struct LyricsPiPButton: View {
    /// In a toolbar, which draws its own items, Picture in Picture's source can't go with the
    /// button: put `LyricsPiPLayerHost` on the screen beside the toolbar instead.
    let style: LyricsToolStyle
    @ObservedObject private var controller = LyricsPiPController.shared

    var body: some View {
        // Some devices can't float anything, so there it's not offered.
        if AVPictureInPictureController.isPictureInPictureSupported() { button }
    }

    @ViewBuilder
    private var button: some View {
        switch style {
        case .glass:
            Button {
                controller.toggle()
            } label: {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 24, minHeight: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .disabled(!controller.isPossible && !controller.isActive)
            .background { LyricsPiPLayerHost() }
            .accessibilityLabel(title)
        case .plain:
            Button {
                controller.toggle()
            } label: {
                PlayerIcon(symbol: symbol, isOn: controller.isActive)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(controller.isActive ? 1 : 0.75))
            .disabled(!controller.isPossible && !controller.isActive)
            .background { LyricsPiPLayerHost() }
            .accessibilityLabel(title)
        case .toolbar:
            Button(title, systemImage: symbol) { controller.toggle() }
                .disabled(!controller.isPossible && !controller.isActive)
        }
    }

    private var symbol: String { controller.isActive ? "pip.exit" : "pip.enter" }
    private var title: String { controller.isActive ? "Stop floating lyrics" : "Float lyrics over other apps" }
}

/// The view Picture in Picture floats the lyrics from, which has to be on screen to start it.
/// The glass button carries it; with the button in a toolbar, it goes elsewhere on the screen, under
/// something, as it isn't hidden itself: Picture in Picture may not start from a view that is.
struct LyricsPiPLayerHost: View {
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @State private var id = UUID()
    private let controller = LyricsPiPController.shared

    private var hostsLayer: Bool {
        #if DEBUG
        // Explicit frame dumps also run on simulators without PiP.
        if UserDefaults.standard.string(forKey: "PiPFrameDump") != nil { return true }
        #endif
        return AVPictureInPictureController.isPictureInPictureSupported()
    }

    var body: some View {
        if hostsLayer {
            let visible = navigation?.isNowPlayingShowing ?? true
            LyricsPiPSourceView()
                .frame(width: 2, height: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onAppear { controller.sourceAppeared(id, visible: visible) }
                .onChange(of: visible) { controller.setSourceVisible(visible, for: id) }
                .onDisappear { controller.sourceDisappeared(id) }
        }
    }
}
#endif
