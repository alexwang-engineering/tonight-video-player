import AppKit
import AVFoundation

/// Still frames for the Tonight rows, saved in Application Support so they appear at once next time.
enum Thumbnails {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tonight/Thumbnails", isDirectory: true)
    }

    static func file(for path: String, position: Double) -> URL {
        folder.appendingPathComponent("\(stableKey(path))-\(Int(position)).jpg")
    }

    static func load(path: String, position: Double, completion: @escaping (CGImage?) -> Void) {
        let cached = file(for: path, position: position)
        if let image = NSImage(contentsOf: cached)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            completion(image)
            return
        }
        // Making a frame from a video that is still only in iCloud would download the
        // whole video just to draw this row, so an uncached row simply has no picture.
        guard !ICloudDownload.isOnlyInICloud(URL(fileURLWithPath: path)) else {
            completion(nil)
            return
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        generator.generateCGImageAsynchronously(for: CMTime(seconds: position, preferredTimescale: 600)) { image, _, _ in
            guard let image else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
            forget(path: path)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data?.write(to: cached)
            DispatchQueue.main.async { completion(image) }
        }
    }

    /// The saved frames that belong to none of `paths`: short clips, finished or
    /// pushed-out videos leave theirs behind otherwise, and the folder only grows.
    static func stale(names: [String], keeping paths: [String]) -> [String] {
        let kept = Set(paths.map { stableKey($0) + "-" })
        return names.filter { name in
            guard let dash = name.firstIndex(of: "-") else { return true }
            return !kept.contains(String(name[...dash]))
        }
    }

    static func prune(keeping paths: [String]) {
        let manager = FileManager.default
        for name in stale(names: (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [], keeping: paths) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    static func forget(path: String) {
        let prefix = stableKey(path) + "-"
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) {
            try? manager.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

/// One unfinished video: its frame and name on the left, and a bar that starts at "now"
/// and is as long as the time it has left. The next video in its folder, if any, follows as a dashed bar.
final class TonightRow: NSView {
    static let height: CGFloat = 96
    let entry: ResumeStore.Entry
    var onOpen: ((String) -> Void)?
    var onRemove: ((String) -> Void)?
    var onWatched: ((String) -> Void)?
    /// Minutes of the next video in the folder, once its length is known.
    private(set) var nextMinutes: Double?
    private(set) var nextName: String?
    var isFirst = false { didSet { refreshStyle() } }

    private let picture = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let stopped = NSTextField(labelWithString: "")
    private let bar = NSView()
    private let nextBar = CAShapeLayer()
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { needsDisplay = true } }
    private var axisX: CGFloat = 300
    private var fullLabel: NSAttributedString?
    private var shortLabel: NSAttributedString?
    private var scale: CGFloat = 14

    /// At the speed this series is watched at, so the clock time it ends is the real one.
    var minutesLeft: Double { max(0, entry.duration - entry.position) / 60 / Double(speed) }
    private let speed: Float
    private var fullName = ""
    var totalMinutes: Double { minutesLeft + (nextMinutes ?? 0) }

    init(entry: ResumeStore.Entry) {
        self.entry = entry
        speed = Playback.savedSpeed(for: URL(fileURLWithPath: entry.path))
        super.init(frame: .zero)
        wantsLayer = true

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 6
        picture.layer?.masksToBounds = true
        picture.layer?.backgroundColor = Palette.rgb(0xFFFFFF, 0.06).cgColor
        picture.layer?.contentsGravity = .resizeAspectFill
        fullName = displayName(URL(fileURLWithPath: entry.path))
        name.stringValue = fullName
        name.font = Typeface.text(16, .semibold)
        name.textColor = Palette.ink
        name.lineBreakMode = .byWordWrapping
        name.cell?.wraps = true
        name.toolTip = (entry.path as NSString).lastPathComponent   // the whole file name on hover
        stopped.stringValue = entry.position > 0 ? "Stopped at \(formatTime(entry.position))" : "Next episode"
        stopped.font = Typeface.figures(13)
        stopped.textColor = Palette.softInk
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 17
        nextBar.fillColor = nil
        nextBar.strokeColor = Palette.rgb(0xE9EDF3, 0.38).cgColor
        nextBar.lineWidth = 1.5
        nextBar.lineDashPattern = [5, 4]
        label.font = Typeface.figures(14, .semibold)
        label.lineBreakMode = .byClipping
        for view in [picture, name, stopped, bar, label] as [NSView] { addSubview(view) }
        layer?.addSublayer(nextBar)

        let remove = NSMenuItem(title: "Remove from Tonight", action: #selector(removeSelf), keyEquivalent: "")
        remove.target = self
        let watched = NSMenuItem(title: "Mark as Watched", action: #selector(watchedSelf), keyEquivalent: "")
        watched.target = self
        menu = NSMenu()
        menu?.addItem(watched)
        menu?.addItem(showInFinderItem())
        menu?.addItem(remove)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // VoiceOver: everything in the right-click menu
        setAccessibilityCustomActions((menu?.items ?? []).compactMap { item in
            item.action.map { NSAccessibilityCustomAction(name: item.title, target: self, selector: $0) }
        })
        refreshStyle()

        // not started yet: a frame from a little way in, as the first one is often black
        Thumbnails.load(path: entry.path, position: entry.position > 0 ? entry.position : entry.duration * 0.1) { [weak self] image in
            guard let self, let image else { return }
            self.picture.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        // The next video's length is only read when it is already on this Mac;
        // asking AVFoundation about an iCloud-only file would download it.
        if let next = Series.next(after: URL(fileURLWithPath: entry.path)), !ICloudDownload.isOnlyInICloud(next) {
            Task { [weak self] in
                guard let duration = try? await AVURLAsset(url: next).load(.duration), duration.seconds.isFinite else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.nextMinutes = duration.seconds / 60 / Double(self.speed)
                    self.nextName = next.deletingPathExtension().lastPathComponent
                    (self.superview as? TonightView)?.needsLayout = true
                    self.needsLayout = true
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: -8, dy: 2), xRadius: 10, yRadius: 10).fill() }

    private func refreshStyle() {
        bar.layer?.backgroundColor = (isFirst ? Palette.ink : Palette.barFill).cgColor
        picture.layer?.borderWidth = isFirst ? 2 : 0
        picture.layer?.borderColor = Palette.ink.cgColor
    }

    /// The width of "1 hr 20 min left · ends 23:10", which is what the row is for and is never cut off.
    var endsWidth: CGFloat { ceil(shortLabel?.size().width ?? 0) }

    /// `axisX` is where "now" is, in this row's own coordinates; `scale` is points per minute.
    func place(axisX: CGFloat, scale: CGFloat, now: Date) {
        self.axisX = axisX
        self.scale = scale
        let left = minutesLeft
        let ends = Tonight.clock(now.addingTimeInterval(left * 60))
        let text = NSMutableAttributedString(string: timeLeftLabel(position: 0, duration: left * 60) + (speed == 1 ? "" : " at \(Playback.speedLabel(speed))"),
                                             attributes: [.font: Typeface.figures(14, .semibold), .foregroundColor: Palette.ink])
        let soft: [NSAttributedString.Key: Any] = [.font: Typeface.figures(14), .foregroundColor: Palette.softInk]
        text.append(NSAttributedString(string: " · ends \(ends)", attributes: soft))
        shortLabel = NSAttributedString(attributedString: text)
        if let nextMinutes {
            text.append(NSAttributedString(string: ", next in folder by \(Tonight.clock(now.addingTimeInterval((left + nextMinutes) * 60)))", attributes: soft))
        }
        fullLabel = text
        label.attributedStringValue = text
        setAccessibilityLabel("Carry on with \(fullName). \(text.string).")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        picture.frame = NSRect(x: 0, y: (bounds.height - 72) / 2, width: 128, height: 72)
        let nameWidth = axisX - 156
        let twoLines = fitName(width: nameWidth) > 1
        name.frame = NSRect(x: 144, y: bounds.height / 2 - (twoLines ? 32 : 22), width: nameWidth, height: twoLines ? 42 : 21)
        stopped.frame = NSRect(x: 144, y: bounds.height / 2 + (twoLines ? 12 : 2), width: nameWidth, height: 18)
        let width = max(6, CGFloat(minutesLeft) * scale)
        bar.frame = NSRect(x: axisX, y: (bounds.height - 34) / 2, width: width, height: 34)
        bar.layer?.cornerRadius = min(17, width / 2)
        var labelX = bar.frame.maxX + 12
        if let nextMinutes {
            let rect = NSRect(x: bar.frame.maxX + 4, y: bar.frame.minY + 0.75, width: max(6, CGFloat(nextMinutes) * scale), height: 32.5)
            let corner = min(16, rect.width / 2)
            nextBar.path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
            labelX = rect.maxX + 12
        } else {
            nextBar.path = nil
        }
        if let fullLabel { label.attributedStringValue = fullLabel }
        label.sizeToFit()
        if label.frame.width > bounds.width - labelX, let shortLabel {
            label.attributedStringValue = shortLabel   // a narrow window: leave out the next video rather than cut a time in half
            label.sizeToFit()
        }
        label.frame = NSRect(x: labelX, y: (bounds.height - label.frame.height) / 2,
                             width: max(0, min(label.frame.width, bounds.width - labelX)), height: label.frame.height)
    }

    /// Long names take two lines. One longer still is cut in the middle, as its end often has the episode.
    private func fitName(width: CGFloat) -> Int {
        func lines(_ text: String) -> Int {
            name.stringValue = text
            return Int(((name.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 19) / 19).rounded())
        }
        name.maximumNumberOfLines = 0   // or it never measures more than two
        defer { name.maximumNumberOfLines = 2 }
        var count = lines(fullName)
        var keep = fullName.count / 2
        while count > 2, keep > 4 {
            keep -= 1
            count = lines(fullName.prefix(keep) + "…" + fullName.suffix(keep))
        }
        return count
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        Palette.rgb(0xFFFFFF, 0.05).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: -8, dy: 2), xRadius: 10, yRadius: 10).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { hovering = false; NSCursor.arrow.set() }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?(entry.path) }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49: onOpen?(entry.path)     // Return, Space
        case 51, 117: removeSelf()           // Delete, Forward Delete
        case 125, 126: focusNeighbour(below: event.keyCode == 125)   // Down, Up
        default: super.keyDown(with: event)
        }
    }

    /// Down and Up move between the rows, as in a list.
    private func focusNeighbour(below: Bool) {
        let rows = superview?.subviews.compactMap { $0 as? TonightRow } ?? []
        guard let index = rows.firstIndex(of: self) else { return }
        let next = index + (below ? 1 : -1)
        if rows.indices.contains(next) { window?.makeFirstResponder(rows[next]) } else { (superview as? TonightView)?.focusBeyond(below: below) }
    }
    override func accessibilityPerformPress() -> Bool { onOpen?(entry.path); return true }
    @objc private func watchedSelf() { onWatched?(entry.path) }
    @objc private func removeSelf() { onRemove?(entry.path) }
}

/// The start screen: this evening drawn as a line. Every unfinished video is a bar starting now,
/// as long as the time it has left, so you can see what fits before bed.
final class TonightView: NSView {
    var onOpen: ((String) -> Void)?
    var onRemove: ((String) -> Void)?
    var onWatched: ((String) -> Void)?
    var onChoose: (() -> Void)?
    var onBack: (() -> Void)?

    private let heading = NSTextField(labelWithString: "Tonight")
    private let clock = NSTextField(labelWithString: "")
    private let footnote = NSTextField(labelWithString: "Bars are as long as the time each video has left.")
    private let openButton = NSButton(title: "Open a video…", target: nil, action: nil)
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyHint = NSTextField(wrappingLabelWithString: "")
    private let emptyButton = NSButton(title: "Open a video…", target: nil, action: nil)
    private let backButton = NSButton(title: "Back to Tonight", target: nil, action: nil)
    private var rows: [TonightRow] = []
    private var entries: [ResumeStore.Entry] = []
    /// How many rows the list is scrolled down by, when there are more videos than fit.
    private var firstRow = 0
    private var scrollAccumulator: CGFloat = 0
    private var timer: Timer?
    private var message: (String, String)?
    /// Videos on a disk that is not connected, in words; nil when there are none.
    private var elsewhere: String?
    var now = Date()

    private let side: CGFloat = 56
    private let chartTop: CGFloat = 158
    private let nameColumn: CGFloat = 300
    private let footerHeight: CGFloat = 76

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heading.font = Typeface.serif(40)
        heading.textColor = Palette.ink
        clock.alignment = .right
        footnote.font = Typeface.text(13)
        footnote.textColor = Palette.softInk
        for button in [openButton, emptyButton] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.target = self
            button.action = #selector(choose)
        }
        backButton.bezelStyle = .rounded
        backButton.controlSize = .large
        backButton.keyEquivalent = "\u{1b}"
        backButton.target = self
        backButton.action = #selector(back)
        emptyTitle.font = Typeface.serif(28)
        emptyTitle.textColor = Palette.ink
        emptyTitle.alignment = .center
        emptyHint.font = Typeface.text(14)
        emptyHint.textColor = Palette.softInk
        emptyHint.alignment = .center
        emptyHint.maximumNumberOfLines = 3
        for view in [heading, clock, footnote, openButton, emptyTitle, emptyHint, emptyButton, backButton] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        guard window != nil else { return }
        // The bars are drawn from "now", so the clock and the end times move on while the window is open.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        guard !isHidden else { return }
        now = Date()
        needsLayout = true
        needsDisplay = true
    }

    /// Shows the unfinished videos, newest first, or a message when something went wrong.
    func reload(entries: [ResumeStore.Entry], message: (String, String)? = nil) {
        self.entries = ResumeStore.onDisk(entries).filter { $0.duration.isFinite && $0.duration > 0 }
        elsewhere = Tonight.elsewhereLabel(entries.compactMap { ResumeStore.missingDisk($0.path) })
        self.message = message
        now = Date()
        firstRow = min(firstRow, max(0, self.entries.count - 1))
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        needsLayout = true
        needsDisplay = true
    }

    private var bedtime: Date? { Tonight.bedtime(UserDefaults.standard.integer(forKey: Prefs.bedtime), after: now) }

    private var fittingRows: Int {
        max(1, Int((bounds.height - chartTop - 30 - footerHeight) / TonightRow.height))
    }

    var showsMessage: Bool { message != nil }
    private var showsChart: Bool { message == nil && !entries.isEmpty }

    private var visibleRange: Range<Int> { Tonight.visibleRows(count: entries.count, fit: fittingRows, offset: firstRow) }

    /// Down on the last row shown, or Up on the first: moves the list one on and selects the video that appears.
    func focusBeyond(below: Bool) {
        let range = Tonight.visibleRows(count: entries.count, fit: fittingRows, offset: visibleRange.lowerBound + (below ? 1 : -1))
        guard range != visibleRange else { return }
        firstRow = range.lowerBound
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let row = below ? rows.last : rows.first { window?.makeFirstResponder(row) }
    }

    /// The wheel or trackpad moves the list a row at a time when not every video fits.
    override func scrollWheel(with event: NSEvent) {
        guard showsChart, entries.count > fittingRows else { return super.scrollWheel(with: event) }
        scrollAccumulator -= event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * TonightRow.height / 3
        let step = TonightRow.height / 2
        guard abs(scrollAccumulator) >= step else { return }
        let rowsMoved = Int(scrollAccumulator / step)
        scrollAccumulator -= CGFloat(rowsMoved) * step
        let range = Tonight.visibleRows(count: entries.count, fit: fittingRows, offset: firstRow + rowsMoved)
        guard range.lowerBound != firstRow else { return }
        firstRow = range.lowerBound
        needsLayout = true
    }

    override func layout() {
        super.layout()
        heading.stringValue = Tonight.heading(at: now)
        heading.sizeToFit()
        heading.frame.origin = NSPoint(x: side, y: 58)
        let count = entries.count
        let clockText = NSMutableAttributedString(string: "It's ", attributes: [.font: Typeface.figures(17, .medium), .foregroundColor: Palette.softInk])
        clockText.append(NSAttributedString(string: Tonight.clock(now), attributes: [.font: Typeface.figures(17, .semibold), .foregroundColor: Palette.now]))
        if showsChart {
            clockText.append(NSAttributedString(string: " · \(Tonight.countLabel(count))", attributes: [.font: Typeface.figures(17, .medium), .foregroundColor: Palette.softInk]))
            if let bed = bedtime {
                let fitting = entries.filter { ($0.duration - $0.position) / Double(Playback.savedSpeed(for: URL(fileURLWithPath: $0.path))) <= bed.timeIntervalSince(now) }.count
                clockText.append(NSAttributedString(string: " · \(Tonight.fitLabel(fitting, of: count, bedtime: bed))", attributes: [.font: Typeface.figures(17, .medium), .foregroundColor: Palette.softInk]))
            }
            let range = visibleRange
            if let more = Tonight.moreLabel(above: range.lowerBound, below: count - range.upperBound) {
                clockText.append(NSAttributedString(string: " (\(more))", attributes: [.font: Typeface.figures(17, .medium), .foregroundColor: Palette.softInk]))
            }
        }
        clock.attributedStringValue = clockText
        clock.sizeToFit()
        if clock.frame.width > bounds.width - 2 * side - heading.frame.width - 24 {
            // no room beside "This afternoon" in a small window: under the heading instead of over it
            clock.frame.origin = NSPoint(x: bounds.width - side - clock.frame.width, y: heading.frame.maxY + 10)
        } else {
            clock.frame.origin = NSPoint(x: bounds.width - side - clock.frame.width, y: heading.frame.maxY - clock.frame.height - 8)
        }

        let chart = showsChart
        footnote.isHidden = !chart
        openButton.isHidden = !chart
        emptyTitle.isHidden = chart
        emptyHint.isHidden = chart
        emptyButton.isHidden = chart
        backButton.isHidden = message == nil

        openButton.sizeToFit()
        openButton.frame.origin = NSPoint(x: bounds.width - side - openButton.frame.width, y: bounds.height - 28 - openButton.frame.height)
        footnote.stringValue = elsewhere ?? "Bars are as long as the time each video has left."
        footnote.sizeToFit()
        footnote.frame.origin = NSPoint(x: side, y: openButton.frame.midY - footnote.frame.height / 2)

        if chart {
            layoutRows()
        } else {
            rows.forEach { $0.removeFromSuperview() }
            rows = []
            let (title, hint) = message ?? ("Nothing half-watched",
                                            "Open a video or drop one anywhere in this window. MP4, MOV and M4V work best, and subtitle files next to the video are picked up by themselves.")
            emptyTitle.stringValue = title
            emptyHint.stringValue = message == nil ? elsewhere ?? hint : hint
            emptyButton.title = message == nil ? "Open a video…" : "Open another video…"
            emptyTitle.sizeToFit()
            let hintWidth = min(480, bounds.width - 2 * side)
            emptyHint.preferredMaxLayoutWidth = hintWidth
            let hintSize = emptyHint.sizeThatFits(NSSize(width: hintWidth, height: 200))
            emptyButton.sizeToFit()
            let total = emptyTitle.frame.height + 10 + hintSize.height + 22 + emptyButton.frame.height
            var y = max(chartTop, (bounds.height - total) / 2)
            emptyTitle.frame = NSRect(x: side, y: y, width: bounds.width - 2 * side, height: emptyTitle.frame.height)
            y += emptyTitle.frame.height + 10
            emptyHint.frame = NSRect(x: (bounds.width - hintWidth) / 2, y: y, width: hintWidth, height: hintSize.height)
            y += hintSize.height + 22
            backButton.sizeToFit()
            let pair = emptyButton.frame.width + (message == nil ? 0 : 10 + backButton.frame.width)
            emptyButton.frame.origin = NSPoint(x: (bounds.width - pair) / 2, y: y)
            backButton.frame.origin = NSPoint(x: emptyButton.frame.maxX + 10, y: y)
        }
    }

    private func layoutRows() {
        let shown = Array(entries[visibleRange])
        if rows.map(\.entry) != shown {
            rows.forEach { $0.removeFromSuperview() }
            rows = shown.map { entry in
                let row = TonightRow(entry: entry)
                row.onOpen = { [weak self] in self?.onOpen?($0) }
                row.onRemove = { [weak self] in self?.onRemove?($0) }
                row.onWatched = { [weak self] in self?.onWatched?($0) }
                addSubview(row)
                return row
            }
            rows.first?.isFirst = true
        }
        let rowWidth = bounds.width - 2 * side
        rows.forEach { $0.place(axisX: nameColumn, scale: currentScale, now: now) }   // sets the words, which say how much room they need
        let labelRoom = max(rows.contains { $0.nextMinutes != nil } ? 330 : 190, (rows.map(\.endsWidth).max() ?? 0) + 26)
        let longest = rows.map(\.totalMinutes).max() ?? 0
        let scale = CGFloat(Tonight.pointsPerMinute(longest: longest, width: Double(rowWidth - nameColumn - labelRoom)))
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: side, y: chartTop + 34 + CGFloat(index) * TonightRow.height, width: rowWidth, height: TonightRow.height)
            row.place(axisX: nameColumn, scale: scale, now: now)
        }
        currentScale = scale
        needsDisplay = true
    }

    private var currentScale: CGFloat = 14

    /// The ruler: "Now" in amber, then a thin line at every half hour the bars reach.
    override func draw(_ dirtyRect: NSRect) {
        guard showsChart, !rows.isEmpty else { return }
        let axisX = side + nameColumn
        let top = chartTop
        let bottom = chartTop + 34 + CGFloat(rows.count) * TonightRow.height
        let span = Double((bounds.width - side - axisX) / currentScale)

        Palette.faint.setFill()
        for index in 1..<rows.count {
            NSRect(x: side, y: chartTop + 34 + CGFloat(index) * TonightRow.height, width: bounds.width - 2 * side, height: 1).fill()
        }
        let tickFont = Typeface.figures(13, .medium)
        let bed = bedtime
        for mark in Tonight.marks(after: now, within: span, spacing: 30 * Double(currentScale), bedtime: bed) {
            let x = axisX + CGFloat(mark.timeIntervalSince(now) / 60) * currentScale
            guard x < bounds.width - side - 30 else { continue }
            let isBedtime = bed.map { abs($0.timeIntervalSince(mark)) < 60 } ?? false
            (isBedtime ? Palette.rgb(0xE9EDF3, 0.4) : Palette.faint).setFill()   // behind the words on the bars, so not too bright
            NSRect(x: x, y: top + 16, width: isBedtime ? 2 : 1, height: bottom - top - 16).fill()
            ((isBedtime ? "Bed " : "") + Tonight.clock(mark) as NSString).draw(at: NSPoint(x: x + 7, y: top + 14),
                                                   withAttributes: [.font: tickFont, .foregroundColor: isBedtime ? Palette.ink : Palette.softInk])
        }
        Palette.now.setFill()
        NSRect(x: axisX, y: top, width: 2, height: bottom - top).fill()
        ("Now" as NSString).draw(at: NSPoint(x: axisX + 7, y: top - 2),
                                 withAttributes: [.font: Typeface.text(13, .semibold), .foregroundColor: Palette.now])
    }

    @objc private func back() { onBack?() }
    @objc private func choose() { onChoose?() }
}

/// The card at the end of a video: the next one in the folder starts by itself after a few seconds.
final class NextUpPanel: NSVisualEffectView {
    private let label = NSTextField(labelWithString: "Up next in this folder")
    private let name = NSTextField(labelWithString: "")
    private let countdown = NSTextField(labelWithString: "")
    private let playNow = NSButton(title: "Play now", target: nil, action: nil)
    private let stay = NSButton(title: "Not now", target: nil, action: nil)
    private var timer: Timer?
    private var secondsLeft = 0
    var onPlay: (() -> Void)?
    var onCancel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        appearance = NSAppearance(named: .darkAqua)

        label.font = Typeface.text(12, .medium)
        label.textColor = Palette.softInk
        name.font = Typeface.text(18, .semibold)
        name.textColor = Palette.ink
        name.lineBreakMode = .byTruncatingMiddle
        countdown.font = Typeface.figures(12)
        countdown.textColor = Palette.softInk
        playNow.bezelStyle = .rounded
        playNow.keyEquivalent = "\r"
        playNow.target = self
        playNow.action = #selector(playPressed)
        stay.bezelStyle = .rounded
        stay.keyEquivalent = "\u{1b}"
        stay.target = self
        stay.action = #selector(cancelPressed)

        let buttons = NSStackView(views: [playNow, stay])
        buttons.spacing = 8
        let stack = NSStackView(views: [label, name, countdown, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(12, after: countdown)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            widthAnchor.constraint(equalToConstant: 300),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(next url: URL, after current: URL? = nil, seconds: Int) {
        let folder = url.deletingLastPathComponent()
        let isNewSeason = current.map { $0.deletingLastPathComponent().path != folder.path } ?? false
        label.stringValue = isNewSeason ? "Up next, in \(folder.lastPathComponent)" : "Up next in this folder"
        name.stringValue = displayName(url)
        secondsLeft = seconds
        countdown.stringValue = seconds > 0 ? "Starts in \(seconds) seconds" : "Press Play now when you are ready"
        isHidden = false
        // VoiceOver: say that it appeared, since it may start the next video by itself
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Up next: \(name.stringValue). \(countdown.stringValue).", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Moved back from the end (the scrubber, a chapter, Go to Time, the media keys): no next video.
            if !self.stillAtEnd() { self.hide(); return }
            guard seconds > 0 else { return }   // no countdown: the card only waits
            self.secondsLeft -= 1
            if self.secondsLeft <= 0 { self.playPressed() } else {
                self.countdown.stringValue = self.secondsLeft == 1 ? "Starts in 1 second" : "Starts in \(self.secondsLeft) seconds"
            }
        }
    }

    /// Whether the video under the card is still at its end.
    private func stillAtEnd() -> Bool {
        guard let player = (superview as? RootView)?.player, let item = player.currentItem else { return true }
        return NextUpPanel.isAtEnd(position: player.currentTime().seconds, duration: item.duration.seconds)
    }

    static func isAtEnd(position: Double, duration: Double) -> Bool {
        !duration.isFinite || !position.isFinite || position >= duration - 2
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        isHidden = true
    }

    @objc private func playPressed() { hide(); onPlay?() }
    @objc private func cancelPressed() { hide(); onCancel?() }
}
