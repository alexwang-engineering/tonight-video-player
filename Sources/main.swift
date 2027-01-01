import Cocoa
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, NSWindowDelegate {
    private var window: NSWindow?
    private var root: RootView?
    private lazy var chapters = ChaptersMenu { [weak self] in self?.root?.player }
    private let recent = RecentFiles()
    private var pendingFile: URL?
    private let floatOnTop = FloatOnTop()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Prefs.register()
        buildMenu()

        let root = RootView(frame: NSRect(x: 0, y: 0, width: 1160, height: 740))
        let window = NSWindow(contentRect: root.frame,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Tonight"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Palette.skyDeep
        window.minSize = NSSize(width: 820, height: 560)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = root
        window.delegate = self
        window.setFrameAutosaveName("TonightMainWindow")
        if !window.setFrameUsingName("TonightMainWindow") { window.center() }
        floatOnTop.apply(to: window)
        window.makeKeyAndOrderFront(nil)

        self.root = root
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        if let pendingFile { root.loadVideo(pendingFile) }
        pendingFile = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        root?.endSleepFade()
        root?.rememberPosition()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = Series.firstVideo(of: urls) else { return }
        if let root { root.loadVideo(url) } else { pendingFile = url }
    }

    // MARK: Menus

    /// Right-click on the Dock icon: carry on with an unfinished video without finding the window first.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for entry in ResumeStore.onDisk(ResumeStore().entries()).prefix(5) {
            let url = URL(fileURLWithPath: entry.path)
            let choice = item("\(displayName(url)) \u{2014} \(timeLeftLabel(position: entry.position, duration: entry.duration))", #selector(openRecent(_:)), "", [])
            choice.representedObject = entry.path
            menu.addItem(choice)
        }
        return menu
    }

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private func arrow(_ code: Int) -> String {
        String(Character(UnicodeScalar(code)!))
    }

    private func buildMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(item("About Tonight", #selector(showAbout)))
        appMenu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide Tonight", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(hide)
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Tonight", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        add(appMenu, to: main)

        let file = NSMenu(title: "File")
        file.addItem(item("Open Video…", #selector(openVideo), "o"))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        file.addItem(recentItem)
        file.addItem(item("Show in Finder", #selector(showInFinder), "r", [.command, .shift]))
        file.addItem(item("Back to Tonight", #selector(closeVideo), "\u{8}"))
        file.addItem(.separator())
        file.addItem(NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        add(file, to: main)

        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.addItem(.separator())
        edit.addItem(item("Copy Picture", #selector(copyFrame), "c"))
        add(edit, to: main)

        let playback = NSMenu(title: "Playback")
        playback.addItem(item("Play or Pause", #selector(togglePlay), " ", []))
        playback.addItem(item("Back 10 Seconds", #selector(skipBack), arrow(NSLeftArrowFunctionKey), []))
        playback.addItem(item("Forward 10 Seconds", #selector(skipForward), arrow(NSRightArrowFunctionKey), []))
        playback.addItem(item("Back 1 Minute", #selector(skipBackMinute), arrow(NSLeftArrowFunctionKey), [.shift]))
        playback.addItem(item("Forward 1 Minute", #selector(skipForwardMinute), arrow(NSRightArrowFunctionKey), [.shift]))
        playback.addItem(item("Start from the Beginning", #selector(startOver), arrow(NSHomeFunctionKey), []))
        playback.addItem(item("Back to Before the Jump", #selector(backToBeforeJump), "j", [.command, .shift]))
        playback.addItem(item("Next Frame", #selector(nextFrame), ".", []))
        playback.addItem(item("Previous Frame", #selector(previousFrame), ",", []))
        playback.addItem(.separator())
        playback.addItem(item("Volume Up", #selector(volumeUp), arrow(NSUpArrowFunctionKey), []))
        playback.addItem(item("Volume Down", #selector(volumeDown), arrow(NSDownArrowFunctionKey), []))
        let chaptersItem = NSMenuItem(title: "Chapters", action: nil, keyEquivalent: "")
        chaptersItem.submenu = chapters.menu
        playback.addItem(chaptersItem)
        playback.addItem(.separator())
        let speedItem = NSMenuItem(title: "Speed", action: nil, keyEquivalent: "")
        let speedMenu = NSMenu(title: "Speed")
        for (index, speed) in Playback.speeds.enumerated() {
            let entry = item(Playback.speedLabel(speed), #selector(chooseSpeed(_:)), "", [])
            entry.tag = index
            speedMenu.addItem(entry)
        }
        speedItem.submenu = speedMenu
        playback.addItem(speedItem)
        playback.addItem(item("Faster", #selector(faster), ">", []))
        playback.addItem(item("Slower", #selector(slower), "<", []))
        playback.addItem(.separator())
        playback.addItem(item("Next Video in Folder", #selector(playNextInFolder), arrow(NSRightArrowFunctionKey), [.command]))
        playback.addItem(item("Previous Video in Folder", #selector(playPreviousInFolder), arrow(NSLeftArrowFunctionKey), [.command]))
        playback.addItem(item("Play Next Episode Automatically", #selector(toggleAutoNext), "", []))
        let sleepItem = NSMenuItem(title: "Sleep Timer", action: nil, keyEquivalent: "")
        let sleepMenu = NSMenu(title: "Sleep Timer")
        for choice in SleepTimer.choices {
            let entry = item(SleepTimer.label(choice), #selector(chooseSleep(_:)), "", [])
            entry.tag = choice
            sleepMenu.addItem(entry)
        }
        sleepItem.submenu = sleepMenu
        playback.addItem(sleepItem)
        add(playback, to: main)

        let subtitles = NSMenu(title: "Subtitles")
        subtitles.addItem(item("Choose Subtitle File…", #selector(chooseSubtitles), "s", [.command, .shift]))
        subtitles.addItem(item("Subtitles Off", #selector(subtitlesOff), "", []))
        subtitles.addItem(.separator())
        subtitles.addItem(item("Play the Last Line Again", #selector(repeatLine), "r", []))
        subtitles.addItem(item("Show Subtitles Earlier", #selector(subtitlesEarlier), "[", [.command]))
        subtitles.addItem(item("Show Subtitles Later", #selector(subtitlesLater), "]", [.command]))
        subtitles.addItem(item("Show Subtitles as Timed in the File", #selector(resetShift), "", []))
        subtitles.addItem(.separator())
        subtitles.addItem(item("Hide Sound Descriptions", #selector(toggleSounds), "", []))
        subtitles.addItem(item("Bigger Subtitles", #selector(biggerSubtitles), "+", [.command, .shift]))
        subtitles.addItem(item("Smaller Subtitles", #selector(smallerSubtitles), "-", [.command, .shift]))
        subtitles.addItem(.separator())
        let besideItem = NSMenuItem(title: "Subtitle Files for This Video", action: nil, keyEquivalent: "")
        let beside = NSMenu(title: "Subtitle Files for This Video")
        beside.delegate = self
        besideItem.submenu = beside
        subtitles.addItem(besideItem)
        let embeddedItem = NSMenuItem(title: "Subtitles in the Video", action: nil, keyEquivalent: "")
        let embedded = NSMenu(title: "Subtitles in the Video")
        embedded.delegate = self
        embeddedItem.submenu = embedded
        subtitles.addItem(embeddedItem)
        add(subtitles, to: main)

        let audio = NSMenu(title: "Audio")
        audio.delegate = self
        add(audio, to: main)

        let view = NSMenu(title: "View")
        view.addItem(item("Fill the Window with the Picture's Light", #selector(toggleRoomLight), "", []))
        view.addItem(item("Crop to Fill the Full Screen", #selector(toggleFill), "", []))
        let bedItem = NSMenuItem(title: "Bedtime", action: nil, keyEquivalent: "")
        let bedMenu = NSMenu(title: "Bedtime")
        for minutes in Tonight.bedtimes {
            let entry = item(Tonight.bedtimeTitle(minutes), #selector(chooseBedtime(_:)), "", [])
            entry.tag = minutes
            bedMenu.addItem(entry)
        }
        bedItem.submenu = bedMenu
        view.addItem(bedItem)
        view.addItem(.separator())
        view.addItem(NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"))
        view.items.last?.keyEquivalentModifierMask = [.command, .control]
        // F alone too, as in other players
        let plainKey = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        plainKey.keyEquivalentModifierMask = []
        plainKey.isHidden = true
        plainKey.allowsKeyEquivalentWhenHidden = true
        view.addItem(plainKey)
        add(view, to: main)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(floatOnTop.menuItem())
        add(windowMenu, to: main)
        NSApp.windowsMenu = windowMenu
        GoToTime.install(in: main) { [weak self] in self?.root }

        NSApp.mainMenu = main
        MuteItem.install(in: main) { [weak self] in self?.root }
    }

    private func add(_ menu: NSMenu, to main: NSMenu) {
        let holder = NSMenuItem()
        holder.submenu = menu
        main.addItem(holder)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Audio" { fillAudio(menu); return }
        if menu.title == "Subtitles in the Video" { fillEmbeddedSubtitles(menu); return }
        if menu.title == "Subtitle Files for This Video" { fillSidecars(menu); return }
        guard menu.title == "Open Recent" else { return }
        menu.removeAllItems()
        let paths = recent.paths.filter { FileManager.default.fileExists(atPath: $0) }
        if paths.isEmpty {
            let none = NSMenuItem(title: "No recent videos", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for (path, title) in zip(paths, RecentFiles.titles(for: paths)) {
            let entry = item(title, #selector(openRecent(_:)), "", [])
            entry.representedObject = path
            entry.toolTip = path
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        menu.addItem(item("Clear Menu", #selector(clearRecent), "", []))
    }

    private func fillAudio(_ menu: NSMenu) {
        menu.removeAllItems()
        let choices = root?.audioChoices ?? []
        if choices.isEmpty {
            let none = NSMenuItem(title: root?.hasVideo == true ? "Only One Soundtrack" : "No Video Open", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for (i, choice) in choices.enumerated() {
            let entry = item(choice.name, #selector(chooseAudio(_:)), "", [])
            entry.tag = i
            entry.state = choice.playing ? .on : .off
            menu.addItem(entry)
        }
    }

    private func fillSidecars(_ menu: NSMenu) {
        menu.removeAllItems()
        let choices = root?.sidecarChoices ?? []
        if choices.isEmpty {
            let none = NSMenuItem(title: root?.hasVideo == true ? "None Next to This Video" : "No Video Open", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for (i, choice) in choices.enumerated() {
            let entry = item(choice.name, #selector(chooseSidecar(_:)), "", [])
            entry.tag = i
            entry.state = choice.showing ? .on : .off
            menu.addItem(entry)
        }
    }

    private func fillEmbeddedSubtitles(_ menu: NSMenu) {
        menu.removeAllItems()
        let choices = root?.embeddedSubtitleChoices ?? []
        if choices.isEmpty {
            let none = NSMenuItem(title: root?.hasVideo == true ? "None in This Video" : "No Video Open", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for (i, choice) in choices.enumerated() {
            let entry = item(choice.name, #selector(chooseEmbeddedSubtitles(_:)), "", [])
            entry.tag = i
            entry.state = choice.showing ? .on : .off
            menu.addItem(entry)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Back to Tonight also works while an iCloud download is being waited for.
        if menuItem.action == #selector(closeVideo) {
            return (root?.hasVideo ?? false) || (root?.isWaitingForDownload ?? false) || (root?.showsMessage ?? false)
        }
        let playbackActions: [Selector] = [#selector(togglePlay), #selector(skipBack), #selector(skipForward),
                                           #selector(chooseSubtitles), #selector(faster), #selector(slower), #selector(startOver), #selector(showInFinder),
                                           #selector(skipBackMinute), #selector(skipForwardMinute),
                                           #selector(volumeUp), #selector(volumeDown)]
        if let action = menuItem.action, playbackActions.contains(action) { return root?.hasVideo ?? false }
        switch menuItem.action {
        case #selector(backToBeforeJump): return root?.canGoBackToBeforeJump ?? false
        case #selector(playNextInFolder): return root?.hasNextInFolder ?? false
        case #selector(playPreviousInFolder): return root?.hasPreviousInFolder ?? false
        case #selector(subtitlesOff):
            menuItem.state = root?.subtitleFile == nil ? .on : .off
            return root?.hasVideo ?? false
        case #selector(subtitlesEarlier), #selector(subtitlesLater), #selector(repeatLine): return root?.canShiftSubtitles ?? false
        case #selector(toggleRoomLight): menuItem.state = Prefs.flag(Prefs.roomLight) ? .on : .off
        case #selector(nextFrame), #selector(previousFrame): return root?.canStepFrames ?? false
        case #selector(toggleFill): menuItem.state = Prefs.flag(Prefs.fillScreen) ? .on : .off
        case #selector(resetShift): return root?.canResetSubtitleShift ?? false
        case #selector(toggleSounds): menuItem.state = Prefs.flag(Prefs.hideSounds) ? .on : .off
        case #selector(toggleAutoNext): menuItem.state = Prefs.flag(Prefs.autoNext) ? .on : .off
        default: break
        }
        if menuItem.action == #selector(chooseSleep(_:)) {
            menuItem.state = menuItem.tag == (root?.sleepChoice ?? 0) ? .on : .off
        }
        if menuItem.action == #selector(chooseSpeed(_:)) {
            menuItem.state = Playback.speeds[menuItem.tag] == (root?.speed ?? 1) ? .on : .off
            return root?.hasVideo ?? false
        }
        if menuItem.action == #selector(chooseBedtime(_:)) {
            menuItem.state = menuItem.tag == UserDefaults.standard.integer(forKey: Prefs.bedtime) ? .on : .off
        }
        if menuItem.action == #selector(copyFrame) { return root?.hasVideo ?? false }
        return true
    }

    // MARK: Actions

    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "A video player for the evening. It shows what you can finish tonight, and while you watch, the picture\u{2019}s light fills the window. It only opens files on this Mac.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]),
        ])
    }

    @objc private func openVideo() { root?.openVideoPanel() }
    @objc private func copyFrame() { root?.copyFrame() }
    @objc private func openRecent(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { root?.loadVideo(URL(fileURLWithPath: path)) }
    }
    @objc private func clearRecent() { recent.clear() }
    @objc private func togglePlay() { root?.togglePlay() }
    @objc private func backToBeforeJump() { root?.backToBeforeJump() }
    @objc private func skipBackMinute() { root?.skip(by: -60) }
    @objc private func skipForwardMinute() { root?.skip(by: 60) }
    @objc private func showInFinder() {
        if let url = root?.currentURL, let target = TonightRow.finderTarget(url.path) { NSWorkspace.shared.activateFileViewerSelecting([target]) }
    }
    @objc private func startOver() { root?.startOver() }
    @objc private func skipBack() { root?.skipBack() }
    @objc private func skipForward() { root?.skipForward() }
    @objc private func nextFrame() { root?.stepFrame(by: 1) }
    @objc private func previousFrame() { root?.stepFrame(by: -1) }
    @objc private func volumeUp() { root?.volumeUp() }
    @objc private func volumeDown() { root?.volumeDown() }
    @objc private func faster() { root.map { $0.setSpeed(Playback.nextSpeed(from: $0.speed, faster: true)) } }
    @objc private func slower() { root.map { $0.setSpeed(Playback.nextSpeed(from: $0.speed, faster: false)) } }
    @objc private func chooseSpeed(_ sender: NSMenuItem) { root?.setSpeed(Playback.speeds[sender.tag]) }
    @objc private func chooseSleep(_ sender: NSMenuItem) { root?.setSleep(sender.tag) }
    @objc private func closeVideo() { root?.closeVideo() }
    @objc private func chooseAudio(_ sender: NSMenuItem) { root?.chooseAudio(sender.tag) }
    @objc private func chooseEmbeddedSubtitles(_ sender: NSMenuItem) { root?.chooseEmbeddedSubtitles(sender.tag) }
    @objc private func playNextInFolder() { root?.playNextInFolder() }
    @objc private func playPreviousInFolder() { root?.playPreviousInFolder() }
    @objc private func toggleAutoNext() { Prefs.toggle(Prefs.autoNext) }
    @objc private func toggleSounds() { Prefs.toggle(Prefs.hideSounds); root?.preferencesChanged() }
    @objc private func toggleFill() { Prefs.toggle(Prefs.fillScreen); root?.preferencesChanged() }
    @objc private func toggleRoomLight() { Prefs.toggle(Prefs.roomLight); root?.preferencesChanged() }
    @objc private func chooseBedtime(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: Prefs.bedtime)
        root?.preferencesChanged()
    }
    @objc private func chooseSubtitles() { root?.chooseSubtitleFile() }
    @objc private func chooseSidecar(_ sender: NSMenuItem) { root?.chooseSidecar(sender.tag) }
    @objc private func subtitlesOff() { root?.subtitlesOff() }
    @objc private func repeatLine() { root?.repeatLine() }
    @objc private func resetShift() { root?.resetSubtitleShift() }
    @objc private func subtitlesEarlier() { root?.shiftSubtitles(later: false) }
    @objc private func subtitlesLater() { root?.shiftSubtitles(later: true) }
    @objc private func biggerSubtitles() { root?.changeSubtitleSize(by: 0.1) }
    @objc private func smallerSubtitles() { root?.changeSubtitleSize(by: -0.1) }

    func windowWillEnterFullScreen(_ notification: Notification) { root?.setFullScreen(true) }
    func windowWillExitFullScreen(_ notification: Notification) { root?.setFullScreen(false) }
}

/// Writes a picture of the window to a PNG without opening it: `--snapshot out.png [--evening]`.
func writeSnapshot(to path: String, evening: Bool) -> Int32 {
    _ = NSApplication.shared
    Prefs.register()
    // `--evening` is still accepted; the app has one look now, the evening one.
    _ = evening
    let view = RootView(frame: NSRect(x: 0, y: 0, width: 1160, height: 740))
    guard let data = view.pngSnapshot() else {
        print("Could not draw the window.")
        return 1
    }
    do {
        try data.write(to: URL(fileURLWithPath: path))
        print("Wrote \(path)")
        return 0
    } catch {
        print("Could not write \(path): \(error.localizedDescription)")
        return 1
    }
}

let arguments = CommandLine.arguments
if arguments.contains("--self-test") {
    exit(SelfTest.run())
}
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    exit(writeSnapshot(to: arguments[index + 1], evening: arguments.contains("--evening")))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
