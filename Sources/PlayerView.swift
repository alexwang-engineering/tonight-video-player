import Cocoa
import AVKit
import AVFoundation
import UniformTypeIdentifiers

/// The whole window. Before a video: Tonight, the evening drawn as a line.
/// While a video is on: the picture, with its own light filling the window around it.
final class RootView: NSView {
    let player = AVPlayer()
    private let sky = SkyView()
    private let tonight = TonightView()
    private let field = LightField()
    private let playerView = AVPlayerView()
    private let subtitleText = NSTextField(wrappingLabelWithString: "")
    private let nextUp = NextUpPanel()
    private let titleLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let dropRing = NSView()

    private let resume = ResumeStore()
    private let subtitleChoices = SubtitleChoices()
    private let recent = RecentFiles()
    private let ambient = AmbientSampler()
    private(set) var currentURL: URL?
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private(set) var speed: Float = 1.0
    private(set) var subtitleFile: URL?
    private(set) var sleepChoice = 0
    private var sleepRemaining = 0.0
    private var sleepLastTick: TimeInterval?
    private var volumeBeforeFade: Float?
    private var cues: [SubtitleCue] = []
    private var currentCueText: String?
    private var subtitleDelay = 0.0
    /// The soundtrack picked in a folder, by name, so the next episode starts in the same language.
    private let audioLanguages = SubtitleChoices(name: "chosenAudio")
    /// And its speed, so a lecture series at 1.5× does not start slow, nor the next film fast.
    private let speeds = Playback.savedSpeeds
    /// The same for the subtitles stored inside the videos.
    private let innerSubtitles = SubtitleChoices(name: "chosenVideoSubtitles")
    /// How far each subtitle file was shifted, so it is in step the next time too.
    private let subtitleDelays = SubtitleChoices(name: "subtitleDelays")
    private var statusObservation: NSKeyValueObservation?
    private var playingObservation: NSKeyValueObservation?
    private var volumeObservation: NSKeyValueObservation?
    private var clockObserver: Any?
    private var lastAutosave = Date.distantPast
    private var jumps = JumpBack()
    private var brokeOff = false
    private var endObserver: NSObjectProtocol?
    private var breakObserver: NSObjectProtocol?
    private var idleTimer: Timer?
    private var nowPlaying: NowPlaying?
    private var audioDevice: AudioDevice?
    private var noteTimer: Timer?
    private var occlusionObserver: NSObjectProtocol?
    private var downloadTimer: Timer?
    private var downloadQuery: NSMetadataQuery?
    private var downloadObservers: [NSObjectProtocol] = []
    private var waitingForDownload: URL?
    private var downloadPercent: Double?
    private var downloadGeneration = 0
    private var chromeShown = true
    /// The folder Subtitles Off was chosen in, so its next episode doesn't switch them on again
    /// by itself. A video from another folder gets its subtitles as usual.
    private var subtitlesOffIn: URL?
    private var isFullScreen = false
    private var videoSize = CGSize(width: 16, height: 9)
    private var sleepObserver: NSObjectProtocol?

    var hasVideo: Bool { currentURL != nil }
    var isWaitingForDownload: Bool { waitingForDownload != nil }
    /// "This video could not be played", say, in place of the unfinished videos.
    var showsMessage: Bool { !hasVideo && tonight.showsMessage }
    private var isPlaying: Bool { player.timeControlStatus != .paused }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let clockObserver { player.removeTimeObserver(clockObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let breakObserver { NotificationCenter.default.removeObserver(breakObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        downloadTimer?.invalidate()
        downloadQuery?.stop()
        downloadObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Building the window

    private func build() {
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        registerForDraggedTypes([.fileURL])

        tonight.onOpen = { [weak self] path in self?.loadVideo(URL(fileURLWithPath: path)) }
        tonight.onRemove = { [weak self] path in
            guard let self else { return }
            self.resume.remove(path, undoManager: self.window?.undoManager) { [weak self] in self?.showStart() }
        }
        tonight.onWatched = { [weak self] path in self?.watched(path) }
        tonight.onBack = { [weak self] in self?.closeVideo() }
        tonight.onChoose = { [weak self] in self?.openVideoPanel() }

        // the volume carries over between launches; KVO also catches the slider in the controls
        player.volume = Playback.startVolume(saved: UserDefaults.standard.double(forKey: Prefs.volume))
        volumeObservation = player.observe(\.volume, options: [.new]) { [weak self] player, _ in
            guard self?.volumeBeforeFade == nil else { return }   // the sleep timer turning it down is not your choice
            UserDefaults.standard.set(Double(player.volume), forKey: Prefs.volume)
        }
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.videoGravity = .resizeAspect
        playerView.allowsPictureInPicturePlayback = true
        playerView.wantsLayer = true
        playerView.layer?.backgroundColor = NSColor.clear.cgColor
        playerView.layer?.shadowColor = NSColor.black.cgColor
        playerView.layer?.shadowOpacity = 0.35
        playerView.layer?.shadowRadius = 40

        subtitleText.alignment = .center
        subtitleText.maximumNumberOfLines = 6   // two languages of two lines each, and a little over
        subtitleText.isHidden = true

        titleLabel.font = Typeface.text(15, .semibold)
        titleLabel.textColor = Palette.rgb(0xFFFFFF, 0.82)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.font = Typeface.figures(13)
        infoLabel.textColor = Palette.rgb(0xFFFFFF, 0.62)
        infoLabel.alignment = .center
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setAccessibilityLabel("Status")

        dropRing.wantsLayer = true
        dropRing.layer?.borderColor = Palette.now.cgColor
        dropRing.layer?.borderWidth = 3
        dropRing.layer?.cornerRadius = 10
        dropRing.isHidden = true

        nextUp.onPlay = { [weak self] in self?.playNextEpisode() }
        nextUp.onCancel = { [weak self] in self?.note("Finished. Press Space to watch it again.") }

        for view in [sky, tonight, field, playerView, subtitleText, titleLabel, infoLabel, nextUp, dropRing] as [NSView] {
            addSubview(view)
        }

        clockObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            // an indefinite time (around a seek or a new item) would trap in tick's Int(_:)
            if time.seconds.isFinite { self?.tick(time.seconds) }
        }
        // The player's clock stands still while paused, but "ends 21:46" moves on with the real one.
        let pausedClock = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self, self.hasVideo, !self.isPlaying else { return }
            self.updateInfo()
        }
        pausedClock.tolerance = 2
        playingObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.playingChanged() }
        }
        ambient.onFrame = { [weak self] image in self?.field.show(image, animated: true) }
        // Closing the lid or sleeping the Mac pauses, so the video does not carry on by itself on waking.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pauseWhileAway()
        }
        // The same when the screen is locked or another user takes over: the sound would go on behind it.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pauseWhileAway()
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.pauseWhileAway()
        }

        NotificationCenter.default.addObserver(forName: ResumeStore.nextIsWaiting, object: nil, queue: .main) { [weak self] _ in self?.refreshTonight() }
        // a disk plugged in or taken out: its videos come and go
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshTonight() }
        }

        showStart()
        nowPlaying = NowPlaying(player: player, root: self)
        audioDevice = AudioDevice { [weak self] in self?.soundDeviceGone() }
    }

    func soundDeviceGone() {
        guard hasVideo, isPlaying else { return }
        togglePlay()
        note("Paused, as the headphones or speaker went away. Space plays on.")
    }

    func pauseWhileAway() {
        guard hasVideo else { return }
        nextUp.hide()   // and no countdown to the next episode while nobody is there
        if isPlaying { togglePlay() }   // pauses and saves the place
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        sky.frame = bounds
        tonight.frame = bounds
        field.frame = bounds
        dropRing.frame = bounds.insetBy(dx: 6, dy: 6)

        // The picture keeps its own shape and sits in the middle; the light fills the rest.
        let top: CGFloat = isFullScreen ? 0 : 64
        let bottom: CGFloat = isFullScreen ? 0 : 40
        let sides: CGFloat = isFullScreen ? 0 : 40
        let room = NSRect(x: sides, y: top, width: bounds.width - 2 * sides, height: bounds.height - top - bottom)
        let fills = isFullScreen && Prefs.flag(Prefs.fillScreen)   // a wide film without its black bars
        playerView.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        playerView.frame = fills ? bounds : AVMakeRect(aspectRatio: videoSize, insideRect: room).integral

        titleLabel.frame = NSRect(x: 90, y: 12, width: bounds.width - 180, height: 20)
        infoLabel.frame = NSRect(x: 90, y: 34, width: bounds.width - 180, height: 18)

        nextUp.layoutSubtreeIfNeeded()
        let panel = nextUp.fittingSize
        // Top right of the picture: at the end of a video the system playback bar takes the bottom.
        nextUp.frame = NSRect(x: playerView.frame.maxX - panel.width - 24, y: playerView.frame.minY + 24,
                              width: panel.width, height: panel.height)
        renderSubtitle(currentCueText)
    }

    /// Samples the picture for the room light only while it can be seen: playing, light on,
    /// and the window not minimised or covered (sound keeps playing then, the light work does not).
    private func updateAmbient() {
        let visible = window?.occlusionState.contains(.visible) ?? false
        if hasVideo && isPlaying && Prefs.flag(Prefs.roomLight) && visible { ambient.start() } else { ambient.stop() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateAmbient()
            }
        }
        guard window != nil else {
            // The window has gone, so nothing is waiting to play any more.
            cancelDownloadWait()
            return
        }
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
        if !hasVideo { showStart() }
        // Start with nothing selected, so no row carries a focus ring until the keyboard is used (Tab).
        window?.initialFirstResponder = self
        window?.makeFirstResponder(self)
    }

    // MARK: Light

    /// Playing: the light of the picture fills the window. Paused or finished: it stays, dimmed, and the words come back.
    private func playingChanged() {
        guard hasVideo else { return }
        // Playing again from the player's own controls or the scrubber cancels the next-episode countdown.
        if isPlaying { nextUp.hide() }
        let lit = Prefs.flag(Prefs.roomLight)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = isPlaying ? 1.2 : 0.5
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            field.animator().alphaValue = lit ? (isPlaying ? 1 : 0.55) : 0
        }
        updateAmbient()
        updateInfo()
        if isPlaying { scheduleChromeHide() } else { showChrome() }
    }

    /// Settings changed in the menus.
    func preferencesChanged() {
        playingChanged()
        renderSubtitle(currentCueText)
        needsLayout = true
        tonight.needsLayout = true
        tonight.needsDisplay = true
    }

    // MARK: Words around the picture fade while you watch

    private var chromeViews: [NSView] { [titleLabel, infoLabel] }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard hasVideo else { return }
        showChrome()
        if isPlaying { scheduleChromeHide() }
    }

    private func showChrome() {
        idleTimer?.invalidate()
        guard !chromeShown else { return }
        chromeShown = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            chromeViews.forEach { $0.animator().alphaValue = 1 }
        }
    }

    private func scheduleChromeHide() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            guard let self, self.isPlaying, self.hasVideo else { return }
            self.chromeShown = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.8
                self.chromeViews.forEach { $0.animator().alphaValue = 0 }
            }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    /// "7 min left · ends 21:46", or a short note that replaces it for a few seconds.
    private func updateInfo() {
        guard noteTimer == nil, let item = player.currentItem, item.status == .readyToPlay else { return }
        let position = player.currentTime().seconds
        let duration = item.duration.seconds
        // a stream, or a file that reports no length: how far in, not "Stopped at"
        var text = duration.isFinite && duration > 0 ? timeLeftLabel(position: position, duration: duration) : formatTime(position)
        if duration.isFinite && duration > 0 {
            let rate = Double(max(speed, 0.1))
            text += " · ends \(Tonight.clock(Date().addingTimeInterval(max(0, duration - position) / rate)))"
        }
        if sleepChoice > 0 { text += " · pauses in \(Int((sleepRemaining / 60).rounded(.up))) min" }
        if sleepChoice < 0 { text += " · pauses at the end" }
        if !isPlaying { text = "Paused · " + text }
        infoLabel.stringValue = text
    }

    func note(_ message: String) {
        infoLabel.stringValue = message
        // VoiceOver reads it out too ("Volume 50%", "Went to 12:30"), which otherwise only shows for 4 s
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            self?.noteTimer = nil
            self?.updateInfo()
            if self?.isFullScreen == true { self?.infoLabel.isHidden = true }
        }
        showChrome()
        if isPlaying { scheduleChromeHide() }
        if isFullScreen && hasVideo { infoLabel.isHidden = false }   // full screen hides the status line, but a note should still be seen
    }

    // MARK: Full screen

    func setFullScreen(_ on: Bool) {
        isFullScreen = on
        // the title and status line belong to a playing video, never to the Tonight screen
        chromeViews.forEach { $0.isHidden = on || !hasVideo }
        needsLayout = true
    }

    // MARK: The start screen

    private func refreshTonight() {
        guard !hasVideo, !isWaitingForDownload, !tonight.showsMessage else { return }
        tonight.reload(entries: resume.entries())
    }

    /// Tonight: the unfinished videos as bars on a clock, or a message when something went wrong.
    /// Going back to this screen cancels any iCloud download we were waiting for, unless the
    /// message is that download's own progress.
    func showStart(message: (String, String)? = nil, keepingDownloadWait: Bool = false) {
        if !keepingDownloadWait { cancelDownloadWait() }
        statusObservation = nil
        ambient.detach()
        player.replaceCurrentItem(with: nil)
        currentURL = nil
        cues = []
        subtitleFile = nil
        renderSubtitle(nil)
        nextUp.hide()
        noteTimer?.invalidate()
        noteTimer = nil
        idleTimer?.invalidate()
        window?.title = "Tonight"

        if message == nil { resume.followMovedFiles() }
        tonight.reload(entries: message == nil ? resume.entries() : [], message: message)
        if message == nil {
            let keep = resume.entries().map(\.path)
            DispatchQueue.global(qos: .utility).async { Thumbnails.prune(keeping: keep) }
        }
        tonight.isHidden = false
        sky.isHidden = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            field.animator().alphaValue = 0
            tonight.animator().alphaValue = 1
            sky.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            guard let self, !self.hasVideo else { return }
            self.field.isHidden = true
        })
        playerView.isHidden = true
        chromeViews.forEach { $0.isHidden = true }
        field.show(nil, animated: false)
        chromeShown = true
        chromeViews.forEach { $0.alphaValue = 1 }
    }

    /// Seen to the end elsewhere: off the list, and the next episode waits in its place.
    func watched(_ path: String) {
        resume.remove(path, undoManager: window?.undoManager, named: "Mark as Watched") { [weak self] in self?.showStart() }
        resume.waitForNext(after: URL(fileURLWithPath: path))
    }

    // MARK: Opening a video

    @objc func openVideoPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open a video"
        panel.prompt = "Open"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = VideoKind.all.sorted().compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url { loadVideo(url) }
    }

    func loadVideo(_ url: URL) {
        let url = VideoKind.resolved(url)
        guard url.isFileURL else {
            if hasVideo { note("This player only opens files that are on your Mac.") }
            return
        }
        guard VideoKind.isVideo(url) else {
            if hasVideo { note("That is not a video this player knows.") } else {
                showStart(message: ("That is not a video", "“\(url.lastPathComponent)” is not a file this player knows. Try an MP4, MOV or M4V file."))
            }
            return
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            // Keep playing what is open (as for "not a video" above) rather than dropping it unsaved.
            if hasVideo { note("“\(url.lastPathComponent)” could not be found."); return }
            showStart(message: ("This video could not be found", "“\(url.lastPathComponent)” may have been moved or deleted."))
            return
        }

        // Opening this video replaces whatever download was being waited for.
        cancelDownloadWait()
        // A video that is still only in iCloud looks readable but has no bytes on this Mac,
        // so an AVPlayerItem made now would sit black until the download finished.
        if ICloudDownload.isOnlyInICloud(url) {
            waitForDownload(url)
            return
        }

        // Opened again while it is on (from Finder, say): carry on, rather than start over from the saved place.
        if url == currentURL, !brokeOff, let item = player.currentItem, item.status == .readyToPlay,
           !NextUpPanel.isAtEnd(position: player.currentTime().seconds, duration: item.duration.seconds) {
            nextUp.hide()
            player.rate = speed
            return
        }

        rememberPosition()
        brokeOff = false
        if sleepChoice < 0 { sleepChoice = 0 }   // "End of This Video" was about the one you left
        nextUp.hide()
        currentURL = url
        jumps = JumpBack()
        speed = Playback.savedSpeed(for: url)
        player.defaultRate = speed

        let item = AVPlayerItem(url: url)
        ambient.attach(to: item)
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async { self?.itemStatusChanged(item) }
        }
        if let breakObserver { NotificationCenter.default.removeObserver(breakObserver) }
        breakObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            self?.videoBrokeOff()
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            self?.videoFinished()
            self?.sleepAtEnd()
        }
        player.appliesMediaSelectionCriteriaAutomatically = true
        player.replaceCurrentItem(with: item)
        audioGroup = nil
        subtitleGroup = nil
        Task { @MainActor [weak self] in
            let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard let self, self.player.currentItem === item else { return }
            self.audioGroup = group
            self.subtitleGroup = subtitles
            self.carryOverTracks(from: Series.home(of: url))
        }

        cues = []
        subtitleFile = nil
        renderSubtitle(nil)
        // A subtitle file still only in iCloud is skipped rather than downloaded here.
        if subtitlesOffIn != url.deletingLastPathComponent(),
           let sidecar = Subtitles.sidecars(for: url).first(where: { !ICloudDownload.isOnlyInICloud($0) }) {
            useSubtitles(sidecar, announce: false)
        }

        if subtitleChoices.isOff(for: url) { cues = []; subtitleFile = nil; renderSubtitle(nil) }   // you turned them off for this video
        else if let chosen = subtitleChoices.file(for: url) { useSubtitles(chosen, announce: false) }   // one you picked before wins
        // Light the window with the frame where this video stopped, before the first new frame arrives.
        let start = resume.position(for: url) ?? 0
        Thumbnails.load(path: ResumeStore.key(url), position: start) { [weak self] image in
            guard let self, self.currentURL == url, let image, let soft = AmbientSampler.field(from: image) else { return }
            self.field.show(soft, animated: true)
        }

        titleLabel.stringValue = displayName(url)
        infoLabel.stringValue = "Opening…"
        window?.title = url.lastPathComponent
        chromeViews.forEach { $0.isHidden = isFullScreen; $0.alphaValue = 1 }
        playerView.isHidden = false
        playerView.alphaValue = 0
        field.isHidden = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            tonight.animator().alphaValue = 0
            sky.animator().alphaValue = 0
            field.animator().alphaValue = Prefs.flag(Prefs.roomLight) ? 0.55 : 0
            playerView.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            guard let self, self.hasVideo else { return }
            self.tonight.isHidden = true
            self.sky.isHidden = true
        })
    }

    // MARK: Waiting for an iCloud download

    /// Stays on the start screen while macOS downloads the video, then opens it as usual.
    /// The file itself is never read to make the download happen.
    private func waitForDownload(_ url: URL) {
        rememberPosition()
        nextUp.hide()
        showStart(message: ("Downloading from iCloud",
                            ICloudDownload.message(fileName: url.lastPathComponent, percentDownloaded: nil)))
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            showStart(message: ("This video could not be downloaded",
                                "Check your internet connection and try again."))
            return
        }

        downloadGeneration += 1
        let generation = downloadGeneration
        waitingForDownload = url
        downloadPercent = nil
        watchDownloadPercent(for: url, generation: generation)
        downloadTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkDownload(url, generation: generation)
        }
    }

    /// Once a second: has the video arrived, or has the download failed?
    private func checkDownload(_ url: URL, generation: Int) {
        guard generation == downloadGeneration, waitingForDownload == url else { return }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let values = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey,
                                                           .ubiquitousItemDownloadingStatusKey,
                                                           .ubiquitousItemDownloadingErrorKey,
                                                           .ubiquitousItemIsDownloadingKey])
        guard let values else {
            // The file has gone from where it was, so there is nothing left to wait for.
            if !FileManager.default.fileExists(atPath: url.path) {
                cancelDownloadWait()
                showStart(message: ("This video could not be downloaded",
                                    "Check your internet connection and try again."))
            }
            return
        }
        switch ICloudDownload.state(isUbiquitousItem: values.isUbiquitousItem,
                                    status: values.ubiquitousItemDownloadingStatus,
                                    hasDownloadingError: values.ubiquitousItemDownloadingError != nil,
                                    isDownloading: values.ubiquitousItemIsDownloading == true) {
        case .waiting:
            break
        case .ready:
            cancelDownloadWait()
            loadVideo(url)
        case .failed:
            cancelDownloadWait()
            showStart(message: ("This video could not be downloaded",
                                "Check your internet connection and try again."))
        }
    }

    /// The percentage, when macOS reports one. This is only for the words on screen:
    /// whether the video has arrived is decided by `checkDownload`, so a file the
    /// metadata query cannot see still opens, just without a percentage.
    private func watchDownloadPercent(for url: URL, generation: Int) {
        let query = NSMetadataQuery()
        query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemURLKey, url as NSURL)
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope,
                              NSMetadataQueryUbiquitousDataScope,
                              NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope]
        query.notificationBatchingInterval = 1
        query.operationQueue = .main
        downloadQuery = query
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                self?.downloadPercentChanged(url: url, generation: generation)
            }
            downloadObservers.append(observer)
        }
        query.start()
    }

    private func downloadPercentChanged(url: URL, generation: Int) {
        guard generation == downloadGeneration, waitingForDownload == url, let query = downloadQuery else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        let item = query.results.compactMap { $0 as? NSMetadataItem }.first { item in
            guard let itemURL = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { return false }
            return itemURL.path == url.path
                || itemURL.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        }
        guard let percent = (item?.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? NSNumber)?.doubleValue,
              percent.isFinite else { return }
        let shown = Int(min(100, max(0, percent)))
        if let downloadPercent, Int(min(100, max(0, downloadPercent))) == shown {
            self.downloadPercent = percent
            return
        }
        downloadPercent = percent
        showStart(message: ("Downloading from iCloud",
                            ICloudDownload.message(fileName: url.lastPathComponent, percentDownloaded: percent)),
                  keepingDownloadWait: true)
    }

    /// Stops waiting, so a download that finishes later never starts playing over
    /// whatever the user has moved on to. macOS may still finish the download itself.
    private func cancelDownloadWait() {
        downloadGeneration += 1
        downloadTimer?.invalidate()
        downloadTimer = nil
        downloadQuery?.stop()
        downloadQuery = nil
        downloadObservers.forEach { NotificationCenter.default.removeObserver($0) }
        downloadObservers = []
        waitingForDownload = nil
        downloadPercent = nil
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem, let url = currentURL else { return }
        switch item.status {
        case .readyToPlay:
            recent.note(url)   // only videos that really play go into Open Recent
            let size = item.presentationSize
            if size.width > 0, size.height > 0 { videoSize = size; needsLayout = true }
            var message = ""
            if let position = resume.position(for: url), position > 0, item.duration.seconds.isFinite, !ResumeStore.isWorthKeeping(position: position, duration: item.duration.seconds) {
                resume.forget(url)   // the file is now shorter than where you stopped (a new cut, a re-download): start at the beginning
            } else if let position = resume.position(for: url), position > 0 {
                // Exact, so a file with few key frames does not jump far past where you stopped.
                player.seek(to: CMTime(seconds: resume.startPoint(position, for: url), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                message = "Carried on from \(formatTime(position))"
            }
            if let subtitleFile { message += (message.isEmpty ? "" : " · ") + "subtitles from \(subtitleFile.lastPathComponent)" }
            player.rate = speed
            if message.isEmpty { updateInfo() } else { note(message) }
            warnIfPictureCannotPlay(item)
        case .failed:
            let needsDecoder = VideoKind.mayWork.contains(url.pathExtension.lowercased())
            showStart(message: ("This video could not be played",
                                needsDecoder
                                    ? "macOS cannot read what is inside this \(url.pathExtension.uppercased()) file. MP4, MOV and M4V files work best."
                                    : "The file may be damaged or unfinished. Try another video."))
        default:
            break
        }
    }

    /// A file whose sound macOS can play but whose picture it cannot (VP9 in MP4, for example) plays as
    /// sound behind a blank picture. Say so, rather than leave it looking broken.
    private func warnIfPictureCannotPlay(_ item: AVPlayerItem) {
        Task { @MainActor [weak self] in
            let tracks = (try? await item.asset.loadTracks(withMediaType: .video)) ?? []
            var canShow = tracks.isEmpty
            for track in tracks where (try? await track.load(.isPlayable)) == true { canShow = true }
            guard !canShow, let self, item === self.player.currentItem else { return }
            self.note("macOS cannot show the picture in this file, so only the sound plays. Video in H.264 or HEVC works best.")
            self.noteTimer?.fireDate = Date().addingTimeInterval(12)   // a longer note, time to read it
        }
    }

    /// The file stopped being readable part-way: its disk was unplugged, or the rest of it is damaged.
    private func videoBrokeOff() {
        guard let url = currentURL else { return }
        brokeOff = true
        player.pause()
        rememberPosition()
        note(FileManager.default.fileExists(atPath: url.path)
             ? "Playback stopped: the rest of this file cannot be read. Your place is kept."
             : "Playback stopped: the disk with this video is no longer there. Your place is kept.")
        noteTimer?.fireDate = Date().addingTimeInterval(12)   // time to read it
    }

    private func videoFinished() {
        guard let url = currentURL else { return }
        resume.forget(url)
        Thumbnails.forget(path: ResumeStore.key(url))
        resume.waitForNext(after: url)
        if let next = Series.next(after: url) {
            nextUp.show(next: next, seconds: Prefs.flag(Prefs.autoNext) ? 8 : 0)
            needsLayout = true
            note("Finished \(displayName(url))")
        } else {
            note("Finished. Press Space to watch it again, or ⌘⌫ to go back to Tonight.")
        }
    }

    private func playNextEpisode() {
        guard let url = currentURL, let next = Series.next(after: url) else { return }
        loadVideo(next)
    }

    @objc func playNextInFolder() {
        guard let url = currentURL else { return }
        if let next = Series.next(after: url) { loadVideo(next) } else { note("This is the last video in its folder.") }
    }

    var hasNextInFolder: Bool { currentURL.flatMap { Series.nextForMenu(after: $0) } != nil }

    @objc func playPreviousInFolder() {
        guard let url = currentURL else { return }
        if let previous = Series.previous(before: url) { loadVideo(previous) } else { note("This is the first video in its folder.") }
    }

    var hasPreviousInFolder: Bool { currentURL.flatMap(Series.previous(before:)) != nil }

    /// Saves where the current video is, so it can carry on from there next time.
    func rememberPosition() {
        guard let url = currentURL, let item = player.currentItem, item.status == .readyToPlay else { return }
        let position = player.currentTime().seconds, duration = item.duration.seconds
        resume.save(position: position, duration: duration, for: url)
        // stopped in the credits: watched, so the next episode is what is left
        if position >= 5, duration.isFinite, !ResumeStore.isWorthKeeping(position: position, duration: duration) { resume.waitForNext(after: url) }
    }

    /// Back to Tonight. Also gives up waiting for an iCloud download.
    @objc func closeVideo() {
        guard hasVideo || isWaitingForDownload || showsMessage else { return }
        player.pause()
        endSleepFade()
        rememberPosition()
        showStart()
    }

    // MARK: Subtitles

    private func tick(_ seconds: Double) {
        sleepTick()
        jumps.tick(seconds)
        if !cues.isEmpty {
            let text = Subtitles.cue(at: seconds - subtitleDelay, in: cues)?.text
            if text != currentCueText { renderSubtitle(text) }
        }
        if Int(seconds * 10) % 10 == 0 { updateInfo() }
        // Save the place every 15 s while playing, so a crash or forced restart loses little.
        // Not in the first second: a video just opened has not yet been moved to its saved
        // place, and saving 0 there would forget it.
        if isPlaying, seconds >= 1, Date().timeIntervalSince(lastAutosave) >= 15 {
            lastAutosave = Date()
            rememberPosition()
        }
    }

    private func renderSubtitle(_ text: String?) {
        currentCueText = text
        let text = Prefs.flag(Prefs.hideSounds) ? text.map(Subtitles.withoutSounds) : text
        guard let text, !text.isEmpty, hasVideo else {
            subtitleText.isHidden = true
            return
        }
        let scale = CGFloat(UserDefaults.standard.double(forKey: Prefs.subtitleScale))
        let size = max(17, min(46, playerView.frame.height * 0.056)) * (scale > 0 ? scale : 1)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.95)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        subtitleText.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor.white,
            .shadow: shadow,
            .paragraphStyle: style,
        ])
        let width = playerView.frame.width * 0.82
        let fit = subtitleText.sizeThatFits(NSSize(width: width, height: 400))
        let bottomGap = max(36, playerView.frame.height * 0.1)
        subtitleText.frame = NSRect(x: playerView.frame.midX - width / 2, y: playerView.frame.maxY - bottomGap - fit.height,
                                    width: width, height: fit.height)
        subtitleText.isHidden = false
    }

    /// Moves every subtitle a tenth of a second later or earlier, for files that are out of step.
    /// Only subtitles read from a file can be shifted (the timing of ones inside the video is the video's).
    var canShiftSubtitles: Bool { !cues.isEmpty }

    func shiftSubtitles(later: Bool) {
        guard canShiftSubtitles else { return }
        subtitleDelay = Subtitles.steppedDelay(subtitleDelay, later: later)
        renderSubtitle(Subtitles.cue(at: player.currentTime().seconds - subtitleDelay, in: cues)?.text)
        if let subtitleFile { subtitleDelays.set(subtitleDelay == 0 ? nil : String(subtitleDelay), for: subtitleFile) }
        note(Subtitles.delayLabel(subtitleDelay))
    }

    /// What did they say? Plays the last subtitle line again.
    func repeatLine() {
        guard hasVideo, let start = Subtitles.lineStart(before: player.currentTime().seconds - subtitleDelay, in: cues) else { return }
        nextUp.hide()
        player.seek(to: CMTime(seconds: max(0, start + subtitleDelay), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.rate = speed
    }

    /// The subtitle files that belong to this video ("Film.en.srt", "Film.zh.srt"), with the one showing marked.
    var sidecarChoices: [(name: String, showing: Bool)] {
        sidecars.map { ($0.lastPathComponent, $0.path == subtitleFile?.path) }
    }

    private var sidecars: [URL] { currentURL.map(Subtitles.sidecars(for:)) ?? [] }

    func chooseSidecar(_ index: Int) {
        let files = sidecars
        if files.indices.contains(index) { useSubtitles(files[index], announce: true) }
    }

    private func useSubtitles(_ file: URL, announce: Bool) {
        guard !ICloudDownload.isOnlyInICloud(file) else {
            note("“\(file.lastPathComponent)” is still in iCloud, so its subtitles were not opened.")
            return
        }
        guard let loaded = Subtitles.load(file) else {
            note("“\(file.lastPathComponent)” has no subtitles this player can read.")
            return
        }
        if announce { subtitlesOffIn = nil }   // only a file you chose turns them back on, not one picked for you
        cues = loaded
        subtitleFile = file
        subtitleDelay = subtitleDelays.value(for: file).flatMap(Double.init) ?? 0
        renderSubtitle(Subtitles.cue(at: player.currentTime().seconds - subtitleDelay, in: cues)?.text)
        if announce {
            embeddedSubtitlesOff()   // one set of subtitles at a time
            note("Subtitles from \(file.lastPathComponent)")
        }
        if announce, let currentURL {
            subtitleChoices.remember(file, for: currentURL)
            innerSubtitles.set(nil, for: Series.home(of: currentURL))
        }
    }

    @objc func chooseSubtitleFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose a subtitle file"
        panel.prompt = "Use"
        panel.allowedContentTypes = Subtitles.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = currentURL?.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { useSubtitles(url, announce: true) }
    }

    @objc func subtitlesOff() {
        subtitlesOffIn = currentURL?.deletingLastPathComponent()
        embeddedSubtitlesOff()   // also ones turned on in the playback bar
        cues = []
        subtitleFile = nil
        renderSubtitle(nil)
        if let currentURL {
            subtitleChoices.turnOff(for: currentURL)
            innerSubtitles.set(nil, for: Series.home(of: currentURL))
        }
        note("Subtitles off")
    }

    func changeSubtitleSize(by step: Double) {
        let now = UserDefaults.standard.double(forKey: Prefs.subtitleScale)
        let next = min(1.8, max(0.6, (now > 0 ? now : 1) + step))
        UserDefaults.standard.set(next, forKey: Prefs.subtitleScale)
        renderSubtitle(currentCueText)
        note("Subtitle size \(Int((next * 100).rounded()))%")
    }

    // MARK: Playback commands (used by the Playback menu and its keys)

    @objc func togglePlay() {
        guard let item = player.currentItem else { return }
        nextUp.hide()
        if player.rate == 0 {
            let duration = item.duration.seconds
            if duration.isFinite, player.currentTime().seconds >= duration - 0.5 { player.seek(to: .zero) }
            player.rate = speed
        } else {
            player.pause()
            rememberPosition()
        }
    }

    func skip(by seconds: Double) {
        guard let item = player.currentItem else { return }
        let target = Playback.skipTarget(from: player.currentTime().seconds, by: seconds, duration: item.duration.seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        nextUp.hide()
        note("\(seconds < 0 ? "Back" : "Forward") to \(formatTime(target))")
    }

    /// For a video that carried on somewhere in the middle when you wanted all of it.
    @objc func startOver() {
        guard hasVideo else { return }
        nextUp.hide()
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        player.rate = speed
        note("From the beginning")
    }

    var canGoBackToBeforeJump: Bool { hasVideo && jumps.origin != nil }

    @objc func backToBeforeJump() {
        guard hasVideo, let target = jumps.takeBack(from: player.currentTime().seconds) else { return }
        nextUp.hide()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        note("Back at \(formatTime(target))")
    }

    @objc func skipBack() { skip(by: -Playback.skipSeconds) }
    @objc func skipForward() { skip(by: Playback.skipSeconds) }

    // MARK: Sleep timer

    func setSleep(_ choice: Int) {
        endSleepFade()
        sleepChoice = choice
        sleepRemaining = Double(max(choice, 0)) * 60
        sleepLastTick = nil
        note(choice == 0 ? "Sleep timer off"
             : choice < 0 ? "Pauses at the end of this video" : "Pauses after \(choice) minutes of watching")
    }

    /// "End of This Video": no countdown to the next one.
    private func sleepAtEnd() {
        guard sleepChoice < 0 else { return }
        sleepChoice = 0
        nextUp.hide()
        note("Sleep timer: stopped at the end. Good night.")
    }

    /// Puts back the volume a fade lowered. Also on leaving a video or quitting mid-fade,
    /// or the lowered volume would stay (and be remembered for the next launch).
    func endSleepFade() {
        guard let volume = volumeBeforeFade else { return }
        player.volume = volume
        volumeBeforeFade = nil
    }

    /// Counts down only while the video plays, fades the sound over the last seconds, then pauses.
    private func sleepTick() {
        guard sleepChoice > 0 else { return }
        let now = CACurrentMediaTime()
        defer { sleepLastTick = now }
        guard isPlaying, let last = sleepLastTick else { return }
        sleepRemaining -= min(now - last, 0.5)
        if sleepRemaining <= SleepTimer.fadeSeconds {
            if volumeBeforeFade == nil { volumeBeforeFade = player.volume }
            player.volume = (volumeBeforeFade ?? 1) * SleepTimer.volumeFactor(remaining: sleepRemaining)
        }
        guard sleepRemaining <= 0 else { return }
        player.pause()
        rememberPosition()
        endSleepFade()
        sleepChoice = 0
        note("Sleep timer: paused. Good night.")
    }

    func changeVolume(up: Bool) {
        endSleepFade()
        player.isMuted = false
        player.volume = Playback.steppedVolume(player.volume, up: up)
        note("Volume \(Int((player.volume * 100).rounded()))%")
    }

    @objc func volumeUp() { changeVolume(up: true) }
    @objc func volumeDown() { changeVolume(up: false) }

    func setSpeed(_ newSpeed: Float) {
        speed = newSpeed
        if let currentURL { speeds.set(newSpeed == 1 ? nil : String(newSpeed), for: Series.home(of: currentURL)) }
        // play() from the player's own controls uses defaultRate, so it keeps the chosen speed.
        player.defaultRate = newSpeed
        if player.rate != 0 { player.rate = newSpeed }
        note("Speed \(Playback.speedLabel(newSpeed))")
    }

    // MARK: Frame by frame

    /// One frame on or back, for finding a moment exactly; pauses first.
    func stepFrame(by count: Int) {
        guard let item = player.currentItem, canStepFrames else { return }
        if player.rate != 0 { togglePlay() }
        item.step(byCount: count)
    }

    var canStepFrames: Bool {
        guard let item = player.currentItem, item.status == .readyToPlay else { return false }
        return item.canStepForward || item.canStepBackward
    }

    // MARK: Drag and drop (a subtitle file can be dropped on a playing video too)

    /// `hovering`: only whether the drop would be taken, so a big folder isn't put in order on every drag.
    private func droppedFile(_ pasteboard: NSPasteboard, hovering: Bool = false) -> URL? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        // a video and its subtitle file dropped together: the video, whichever came first
        // (a subtitle file with the same name next to it is then picked up by itself)
        for url in Series.inOrder(urls) {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if hovering, let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
                    if names.contains(where: VideoKind.isVideoName) { return url }
                } else if let video = video(in: url) { return video }
            } else if VideoKind.isVideo(url) {
                return url
            }
        }
        return hasVideo ? urls.first { Subtitles.extensions.contains($0.pathExtension.lowercased()) } : nil
    }

    /// A folder dropped on the window: the episode to carry on with there, or else its first video.
    private func video(in folder: URL) -> URL? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        let saved = Set(resume.entries().map(\.path))   // read once: this runs while a drag hovers
        let started = Set(names.filter { saved.contains(ResumeStore.key(folder.appendingPathComponent($0))) })
        return Series.startingPoint(in: names, started: started).map { folder.appendingPathComponent($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = droppedFile(sender.draggingPasteboard, hovering: true) != nil
        dropRing.isHidden = !accepted
        return accepted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { dropRing.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropRing.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropRing.isHidden = true
        guard let url = droppedFile(sender.draggingPasteboard) else { return false }
        if VideoKind.isVideo(url) { loadVideo(url) } else { useSubtitles(url, announce: true) }
        return true
    }

    // MARK: Audio tracks (a film with a dubbed and an original soundtrack, say)

    /// The soundtracks to choose from, with the one playing marked; empty when there is only one.
    var audioChoices: [(name: String, playing: Bool)] {
        guard let group = audioGroup, group.options.count > 1, let item = player.currentItem else { return [] }
        let playing = item.currentMediaSelection.selectedMediaOption(in: group)
        return group.options.enumerated().map { i, option in (Self.trackName(option, number: i + 1), option == playing) }
    }

    func chooseAudio(_ index: Int) {
        guard let group = audioGroup, group.options.indices.contains(index), let item = player.currentItem else { return }
        item.select(group.options[index], in: group)
        let name = Self.trackName(group.options[index], number: index + 1)
        if let currentURL { audioLanguages.set(name, for: Series.home(of: currentURL)) }
        note("Audio: \(name)")
    }

    /// The language picked for another video of this series, when this one has it too.
    private func carryOverTracks(from series: URL) {
        guard let item = player.currentItem else { return }
        if let group = audioGroup, let wanted = audioLanguages.value(for: series),
           let i = group.options.indices.first(where: { Self.trackName(group.options[$0], number: $0 + 1) == wanted }) {
            item.select(group.options[i], in: group)
        }
        guard let currentURL, !subtitleChoices.isOff(for: currentURL), subtitleChoices.file(for: currentURL) == nil else { return }
        let tracks = subtitleOptions
        if let wanted = innerSubtitles.value(for: series), let i = tracks.indices.first(where: { Self.trackName(tracks[$0], number: $0 + 1) == wanted }) {
            player.appliesMediaSelectionCriteriaAutomatically = false   // or macOS picks its own language once the video is ready
            showEmbeddedSubtitles(i)
        }
    }

    private static func trackName(_ option: AVMediaSelectionOption, number: Int) -> String {
        let name = option.displayName(with: .current)
        return name.isEmpty ? "Track \(number)" : name
    }

    // MARK: Subtitles inside the video file

    /// AVFoundation also lists a "Forced" copy of each language (only signs and foreign speech): not a choice here.
    private var subtitleOptions: [AVMediaSelectionOption] {
        guard let group = subtitleGroup else { return [] }
        return AVMediaSelectionGroup.mediaSelectionOptions(from: group.options, withoutMediaCharacteristics: [.containsOnlyForcedSubtitles])
    }

    /// The subtitle tracks stored in the video itself, with the one showing marked.
    var embeddedSubtitleChoices: [(name: String, showing: Bool)] {
        guard let group = subtitleGroup, let item = player.currentItem else { return [] }
        let showing = item.currentMediaSelection.selectedMediaOption(in: group)
        let fromVideo = subtitleFile == currentURL
        return subtitleOptions.enumerated().map { i, option in (Self.trackName(option, number: i + 1), fromVideo && option == showing) }
    }

    /// Shows one of them in this player's own subtitle style (so Bigger and Smaller work too).
    func chooseEmbeddedSubtitles(_ index: Int) {
        guard let currentURL, subtitleOptions.indices.contains(index) else { return }
        let name = Self.trackName(subtitleOptions[index], number: index + 1)
        innerSubtitles.set(name, for: Series.home(of: currentURL))
        subtitleChoices.remember(nil, for: currentURL)   // instead of a file picked before, or Off
        subtitlesOffIn = nil
        showEmbeddedSubtitles(index)
        note("Subtitles: \(name)")
    }

    private func showEmbeddedSubtitles(_ index: Int) {
        let options = subtitleOptions
        guard let group = subtitleGroup, options.indices.contains(index), let item = player.currentItem else { return }
        cues = []
        subtitleFile = currentURL   // the subtitles come from the video itself
        renderSubtitle(nil)
        if !item.outputs.contains(where: { $0 is AVPlayerItemLegibleOutput }) {
            let output = AVPlayerItemLegibleOutput()
            output.suppressesPlayerRendering = true
            output.setDelegate(self, queue: .main)
            item.add(output)
        }
        item.select(options[index], in: group)
    }

    private func embeddedSubtitlesOff() {
        guard let group = subtitleGroup, let item = player.currentItem,
              item.currentMediaSelection.selectedMediaOption(in: group) != nil else { return }
        item.select(nil, in: group)
    }

    // MARK: Picture of the window (for the README and CI)

    /// Draws this view into a PNG without showing a window.
    func pngSnapshot() -> Data? {
        layoutSubtreeIfNeeded()
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

extension RootView: AVPlayerItemLegibleOutputPushDelegate {
    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                                   nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map(\.string).joined(separator: "\n")
        MainActor.assumeIsolated { self.showEmbeddedCue(text, from: output) }
    }

    private func showEmbeddedCue(_ text: String, from output: AVPlayerItemLegibleOutput) {
        guard let item = player.currentItem, item.outputs.contains(output), let group = subtitleGroup,
              item.currentMediaSelection.selectedMediaOption(in: group) != nil else { return }
        // a subtitle file chosen since, or Subtitles Off, replaces the video's own
        guard subtitleFile == currentURL, cues.isEmpty else { embeddedSubtitlesOff(); return }
        renderSubtitle(text.isEmpty ? nil : text)
    }
}
