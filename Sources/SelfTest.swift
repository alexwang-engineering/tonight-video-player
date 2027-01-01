import Foundation

/// Checks the plain logic in Library.swift. Run with `Tonight --self-test`;
/// build.sh runs it after every build and stops if anything fails.
enum SelfTest {
    static func run() -> Int32 {
        var failures = 0
        func check(_ condition: Bool, _ name: String) {
            if condition { print("  ok    \(name)") } else { failures += 1; print("  FAIL  \(name)") }
        }

        let defaults = MemoryDefaults.make()

        // File types
        check(VideoKind.isVideo(URL(fileURLWithPath: "/tmp/a.MP4")), "upper-case extension is accepted")
        for sample in Subtitles.encodingSamples() { check(sample.ok, sample.name) }
        check(VideoKind.isVideo(URL(fileURLWithPath: "/tmp/a.mkv")), "mkv is accepted")
        check(VideoKind.moreTypesSample(), "phone, DVD and camcorder files are accepted")
        check(!VideoKind.isVideo(URL(fileURLWithPath: "/tmp/a.txt")), "text file is refused")
        check(!VideoKind.isVideo(URL(string: "https://example.com/a.mp4")!), "web address is refused")

        // Chapters
        let parts = [Chapter(title: "Opening", start: 0), Chapter(title: "Middle", start: 240), Chapter(title: "End", start: 600)]
        check(Chapter.current(at: 0, in: parts) == 0 && Chapter.current(at: 239, in: parts) == 0, "the first chapter plays until the second starts")
        check(Chapter.current(at: 239.9, in: parts) == 1 && Chapter.current(at: 900, in: parts) == 2, "a jump that lands a hair early still counts as that chapter")
        check(Chapter.current(at: 5, in: []) == nil, "no chapters, none playing")

        // Time
        check(formatTime(0) == "0:00", "zero seconds")
        check(formatTime(123.9) == "2:03", "minutes and seconds")
        check(GoToTime.seconds(from: " 1:02:03 ") == 3723 && GoToTime.seconds(from: "12:30") == 750 && GoToTime.seconds(from: "90") == 90,
              "go to time reads h:mm:ss, m:ss and seconds")
        check([":", "1:75", "-5", "a:10", "1:2:3:4", "", "1::2"].allSatisfy { GoToTime.seconds(from: $0) == nil }, "go to time refuses what is not a time")
        check(GoToTime.seconds(from: "１２：３０") == 750 && GoToTime.seconds(from: "　1：02：03　") == 3723, "go to time reads full-width digits and colons")
        check(formatTime(3723) == "1:02:03", "hours")
        check(TonightRow.finderTarget("/System/Library/missing-\(UUID().uuidString)/a.mp4")?.path == "/System/Library"
              && TonightRow.finderTarget("/System")?.path == "/System", "show in finder falls back to the nearest folder still there")
        check(formatTime(.nan) == "0:00", "not-a-number is shown as zero")
        check(FloatOnTop.level(true) == .floating && FloatOnTop.level(false) == .normal, "float on top uses the floating window level")

        // Speed, volume and skipping
        check(Playback.speedLabel(1.0) == "Normal", "normal speed label")
        check(Playback.nextSpeed(from: 1, faster: true) == 1.25 && Playback.nextSpeed(from: 1, faster: false) == 0.75,
              "> and < step through the speeds")
        check(Playback.nextSpeed(from: 2, faster: true) == 2 && Playback.nextSpeed(from: 0.5, faster: false) == 0.5,
              "speed stays at the fastest and slowest")
        check(Playback.nextSpeed(from: 1.1, faster: true) == 1.25, "an in-between speed steps to the next in the list")
        check(Playback.speedLabel(1.5) == "1.5×", "faster speed label")
        check(Subtitles.subsFolderSample(), "subtitles in a Subs folder are found")
        check(Playback.steppedVolume(0.95, up: true) == 1.0, "volume stops at full")
        check(Playback.steppedVolume(0.05, up: false) == 0.0, "volume stops at silent")
        check(Playback.startVolume(saved: 0.3) == 0.3, "saved volume is used on the next launch")
        check(Playback.startVolume(saved: 0) == Playback.volumeStep, "a launch never starts silent")
        check(Playback.startVolume(saved: .nan) == 1 && Playback.startVolume(saved: 7) == 1, "an unreadable volume means full")
        check(Playback.skipTarget(from: 4, by: -10, duration: 100) == 0, "skip back stops at the start")
        check(Playback.skipTarget(from: 95, by: 10, duration: 100) == 100, "skip forward stops at the end")
        check(SleepTimer.volumeFactor(remaining: 20) == 1 && SleepTimer.volumeFactor(remaining: 5) == 0.5
              && SleepTimer.volumeFactor(remaining: -1) == 0, "the sleep timer fades over its last ten seconds")
        check(SleepTimer.label(0) == "Off" && SleepTimer.label(-1) == "End of This Video" && SleepTimer.label(30) == "30 Minutes",
              "sleep timer menu labels")

        // Now Playing
        let playing = NowPlaying.info(title: "E1", position: 61, duration: 1200, rate: 1)
        check(playing["title"] as? String == "E1" && playing["playbackDuration"] as? Double == 1200
              && playing["MPNowPlayingInfoPropertyElapsedPlaybackTime"] as? Double == 61, "Now Playing shows the name and the time")
        check(NowPlaying.info(title: "x", position: .nan, duration: .nan, rate: 0)["playbackDuration"] == nil,
              "Now Playing leaves out a length it does not know")

        // Resume
        check(!ResumeStore.isWorthKeeping(position: 3, duration: 600), "first seconds are not remembered")
        check(Series.nextSeasonSample(), "the next season folder follows the last episode")
        check(!ResumeStore.isWorthKeeping(position: 595, duration: 600), "the very end is not remembered")
        check(ResumeStore.isWorthKeeping(position: 120, duration: 600), "the middle is remembered")
        check(ResumeStore.creditsSample(), "stopping in the credits counts as finished")

        let store = ResumeStore(defaults: defaults)
        let film = URL(fileURLWithPath: "/tmp/film.mp4")
        store.save(position: 120, duration: 600, for: film)
        check(store.position(for: film) == 120, "saved position is read back")
        check(ResumeStore.leadInSample(), "carrying on starts 5 seconds back")
        store.save(position: 598, duration: 600, for: film)
        check(store.position(for: film) == nil, "finishing a video forgets its position")
        check(ResumeStore.undoRemoveSample(), "Undo puts a removed video back on Tonight")
        for i in 0..<(ResumeStore.limit + 5) {
            store.save(position: 60, duration: 600, for: URL(fileURLWithPath: "/tmp/v\(i).mp4"),
                       now: Date(timeIntervalSince1970: Double(i)))
        }
        check(store.position(for: URL(fileURLWithPath: "/tmp/v0.mp4")) == nil, "oldest positions are dropped at the limit")
        check(ResumeStore.badEntrySample(), "one bad saved entry does not lose the others")
        check(store.position(for: URL(fileURLWithPath: "/tmp/v\(ResumeStore.limit + 4).mp4")) == 60, "newest position is kept")
        check(VideoKind.aliasSample(), "an alias or link to a video opens it")

        // Recent files
        let recent = RecentFiles(defaults: defaults)
        for i in 0..<10 { recent.note(URL(fileURLWithPath: "/tmp/r\(i).mp4")) }
        check(recent.paths.count == RecentFiles.limit, "recent list is capped")
        check(Subtitles.overlapSample(), "overlapping subtitles all show")
        check(recent.paths.first == "/tmp/r9.mp4", "newest file is first")
        recent.note(URL(fileURLWithPath: "/tmp/r5.mp4"))
        check(recent.paths.first == "/tmp/r5.mp4" && recent.paths.filter { $0 == "/tmp/r5.mp4" }.count == 1,
              "reopening a file moves it to the top without a duplicate")
        recent.clear()
        check(recent.paths.isEmpty, "recent list can be cleared")
        check(RecentFiles.titles(for: ["/v/Season 1/E1.mp4", "/v/Season 2/E1.mp4", "/v/Film.mp4"])
              == ["E1.mp4 \u{2014} Season 1", "E1.mp4 \u{2014} Season 2", "Film.mp4"], "recent files with the same name show their folder")


        // Time left
        check(timeLeftLabel(position: 600, duration: 2000) == "23 min left", "minutes left")
        check(Subtitles.missingBlankLinesSample(), "cues with no blank line between them come apart")
        check(timeLeftLabel(position: 0, duration: 3900) == "1 hr 5 min left", "hours and minutes left")
        check(timeLeftLabel(position: 3570, duration: 3600) == "Under a minute left", "last minute")
        check(timeLeftLabel(position: 723, duration: 0) == "Stopped at 12:03", "unknown length")
        check(stableKey("/a/b.mp4") == stableKey("/a/b.mp4") && stableKey("/a/b.mp4") != stableKey("/a/c.mp4"), "stable key")
        let frames = ["\(stableKey("/v/a.mp4"))-120.jpg", "\(stableKey("/v/b.mp4"))-30.jpg", "\(stableKey("/v/a.mp4"))-600.jpg", "stray.jpg"]
        check(Thumbnails.stale(names: frames, keeping: ["/v/a.mp4"]) == [frames[1], frames[3]], "saved frames of videos no longer on Tonight are cleared")

        // Continue watching
        let shelfStore = ResumeStore(defaults: defaults)
        shelfStore.save(position: 100, duration: 1000, for: URL(fileURLWithPath: "/tmp/old.mp4"), now: Date(timeIntervalSince1970: 1_000_000))
        shelfStore.save(position: 200, duration: 1000, for: URL(fileURLWithPath: "/tmp/new.mp4"), now: Date(timeIntervalSince1970: 2_000_000))
        let shelf = shelfStore.entries()
        check(shelf.first?.path == "/tmp/new.mp4" && shelf.first?.duration == 1000, "most recent video comes first, with its length")
        check(ResumeStore.onDisk(shelf, exists: { $0 != "/tmp/new.mp4" }).map(\.path) == shelf.dropFirst().map(\.path), "a moved or deleted video is not shown")

        // Next episode
        let folder = ["Show S01E10.mp4", "Show S01E2.mp4", "Show S01E1.mp4", "notes.txt", ".hidden.mp4", "cover.jpg"]
        check(Series.next(after: "Show S01E1.mp4", in: folder) == "Show S01E2.mp4", "episode 2 follows episode 1")
        check(Series.startingPoint(in: folder, started: ["Show S01E2.mp4"]) == "Show S01E2.mp4", "a dropped folder carries on with the episode stopped part-way")
        check(Series.startingPoint(in: folder, started: []) == "Show S01E1.mp4", "otherwise a dropped folder starts at its first episode")
        check(Series.next(after: "Show S01E2.mp4", in: folder) == "Show S01E10.mp4", "episode 10 follows episode 2, not 1")
        for sample in Series.chineseSamples() { check(sample.ok, sample.name) }
        check(Series.next(after: "Show S01E10.mp4", in: folder) == nil, "nothing after the last episode")
        check(Series.previous(before: "Show S01E10.mp4", in: folder) == "Show S01E2.mp4", "episode 2 comes before episode 10")
        check(Series.previous(before: "Show S01E1.mp4", in: folder) == nil, "nothing before the first episode")

        // iCloud downloads
        check(ICloudDownload.isOnlyInICloud(isUbiquitousItem: true, status: .notDownloaded),
              "a video only in iCloud is recognised")
        check(!ICloudDownload.isOnlyInICloud(isUbiquitousItem: true, status: .current),
              "a downloaded iCloud video can play")
        check(!ICloudDownload.isOnlyInICloud(isUbiquitousItem: true, status: .downloaded),
              "a local copy of an iCloud video can play")
        check(!ICloudDownload.isOnlyInICloud(isUbiquitousItem: false, status: .notDownloaded),
              "an ordinary file is not treated as iCloud-only")
        check(!ICloudDownload.isOnlyInICloud(isUbiquitousItem: nil, status: nil),
              "a file with no iCloud status is not treated as iCloud-only")
        check(ICloudDownload.state(isUbiquitousItem: true, status: .notDownloaded, hasDownloadingError: false) == .waiting,
              "waiting while an iCloud video downloads")
        check(ICloudDownload.state(isUbiquitousItem: true, status: nil, hasDownloadingError: false) == .waiting,
              "still waiting when the status is briefly missing")
        check(ICloudDownload.state(isUbiquitousItem: true, status: .notDownloaded, hasDownloadingError: true) == .failed,
              "a download error with no local copy is a failure")
        check(ICloudDownload.state(isUbiquitousItem: true, status: .current, hasDownloadingError: true) == .ready,
              "an old error does not block a downloaded video")
        check(ICloudDownload.state(isUbiquitousItem: true, status: .notDownloaded,
                                   hasDownloadingError: true, isDownloading: true) == .waiting,
              "an old error does not end a download that is running")
        check(ICloudDownload.state(isUbiquitousItem: false, status: nil, hasDownloadingError: false) == .ready,
              "an ordinary file is ready at once")
        check(ICloudDownload.message(fileName: "Film.mp4", percentDownloaded: nil) == "“Film.mp4”",
              "download message without a percentage is just the file name")
        check(ICloudDownload.message(fileName: "Film.mp4", percentDownloaded: 42.9) == "“Film.mp4” · 42% downloaded",
              "download message shows the percentage")
        check(ICloudDownload.message(fileName: "Film.mp4", percentDownloaded: -3) == "“Film.mp4” · 0% downloaded",
              "download percentage stops at zero")
        check(ICloudDownload.message(fileName: "Film.mp4", percentDownloaded: 140) == "“Film.mp4” · 100% downloaded",
              "download percentage stops at a hundred")
        check(ICloudDownload.message(fileName: "Film.mp4", percentDownloaded: .nan) == "“Film.mp4”",
              "a not-a-number percentage is left out")

        // Subtitles
        let srt = "1\r\n00:00:01,000 --> 00:00:03,500\r\n<i>Hello</i> there\r\n\r\n2\r\n00:00:04,000 --> 00:00:05,000\r\nSecond line\r\nand more\r\n"
        let cues = Subtitles.parse(srt)
        check(cues.count == 2, "two cues read from an srt file")
        check(cues.first == SubtitleCue(start: 1, end: 3.5, text: "Hello there"), "times and tags handled")
        let escaped = Subtitles.parse("WEBVTT\n\n00:01.000 --> 00:02.000\nTom &amp; Jerry &lt;3 &quot;hi&quot;\n")
        check(escaped.first?.text == "Tom & Jerry <3 \"hi\"", "&amp; &lt; and &quot; shown as the characters")
        check(Subtitles.decodeEntities("&amp;lt;") == "&lt;", "an escaped ampersand is not decoded twice")
        check(Subtitles.cue(at: 2, in: cues)?.text == "Hello there", "cue shown inside its time")
        check(Subtitles.cue(at: 3.7, in: cues) == nil, "nothing shown between cues")
        // a delay of +1 s shows the 1–3.5 s line from 2 s to 4.5 s
        check(Subtitles.cue(at: 4.0 - 1.0, in: cues)?.text == "Hello there" && Subtitles.cue(at: 1.5 - 1.0, in: cues) == nil,
              "subtitle delay moves every line later")
        check(Subtitles.steppedDelay(0.2, later: false) == 0.1 && Subtitles.steppedDelay(59.95, later: true) == 60
              && Subtitles.steppedDelay(-0.05, later: true) == 0.1, "subtitle delay steps by a tenth, within a minute")
        check(Subtitles.delayLabel(0.3) == "Subtitles 0.3 s later" && Subtitles.delayLabel(-1) == "Subtitles 1.0 s earlier",
              "subtitle delay is said in plain words")
        check(Subtitles.cue(at: 4.5, in: cues)?.text == "Second line\nand more", "two-line cue")
        let vtt = "WEBVTT\n\n00:01.000 --> 00:02.000 align:start\n{\\an8}Top\n"
        check(Subtitles.parse(vtt).first == SubtitleCue(start: 1, end: 2, text: "Top"), "vtt file with settings")
        let spaced = "1\n00:00:01,000 --> 00:00:02,000\nOne\n \n2\n00:00:03,000 --> 00:00:04,000\nTwo\n"
        check(Subtitles.parse(spaced).map(\.text) == ["One", "Two"], "a blank line holding a space still ends a cue")
        check(Subtitles.stripTags("<b>a</b> < b {laughs} {\\an8}c") == "a < b {laughs} c"
              && Subtitles.stripTags("if a<b then stop") == "if a<b then stop", "only real tags are removed")
        let subtitleNames = ["Episode 1.mp4", "Episode 10.srt", "Episode 1.en.srt", "episode 1.SRT", "Episode 12.vtt", "Episode 1 notes.txt"]
        check(Subtitles.sidecarNames(for: "Episode 1", in: subtitleNames, preferring: ["de"]) == ["episode 1.SRT", "Episode 1.en.srt"], "episode 1 does not take episode 10's subtitles")
        check(Subtitles.sidecarNames(for: "Episode 2", in: subtitleNames).isEmpty, "no subtitles found when none match")
        let languages = ["Show.en.srt", "Show.srt", "Show.chs&eng.srt", "Show.fr.srt"]
        check(Subtitles.sidecarNames(for: "Show", in: languages, preferring: ["zh-Hans-GB", "en-GB"]) == ["Show.chs&eng.srt", "Show.en.srt", "Show.srt", "Show.fr.srt"],
              "subtitles in the languages you read come first, in your order")
        check(Subtitles.sidecarNames(for: "Show", in: languages, preferring: ["de"]).first == "Show.srt",
              "with none in your language, one with no language in its name comes first")
        check(Subtitles.sidecarNames(for: "Show", in: ["Show.English.srt", "Show.简体.srt"], preferring: ["en"]).first == "Show.English.srt",
              "a language written out in full is understood")
        let scripts = ["Film.繁體.srt", "Film.简体.srt", "Film.srt"]
        check(Subtitles.sidecarNames(for: "Film", in: scripts, preferring: ["zh-Hans-CN"]).first == "Film.简体.srt",
              "Simplified Chinese before Traditional for someone who reads Simplified")
        check(Subtitles.sidecarNames(for: "Film", in: scripts, preferring: ["zh-Hant-TW"]).first == "Film.繁體.srt",
              "Traditional Chinese before Simplified for someone who reads Traditional")
        check(Subtitles.sidecarNames(for: "Film", in: ["Film.srt", "Film.cht.srt"], preferring: ["zh-Hans-CN"]).first == "Film.cht.srt",
              "Chinese in the other script still comes before a file with no language")
        check(Subtitles.sidecarNames(for: "Film", in: ["Film.en.srt", "Film.日本語.srt"], preferring: ["ja-JP", "en"]).first == "Film.日本語.srt",
              "Japanese written as 日本語 is understood")
        check(Subtitles.sidecarNames(for: "Film", in: ["Film.zh-Hant.srt", "Film.zh-Hans.srt"], preferring: ["zh-Hans-CN"]).first == "Film.zh-Hans.srt"
              && Subtitles.sidecarNames(for: "Film", in: ["Film.zh-Hans.srt", "Film.zh-Hant.srt"], preferring: ["zh-Hant-TW"]).first == "Film.zh-Hant.srt",
              "zh-Hans and zh-Hant follow the script you read")
        check(Subtitles.sidecarNames(for: "Film", in: ["Film.srt", "Film.繁體中文.srt", "Film.简体中文.srt"], preferring: ["zh-Hans-CN"]) == ["Film.简体中文.srt", "Film.繁體中文.srt", "Film.srt"],
              "简体中文 and 繁體中文 are understood")
        let chinese = "1\n00:00:01,000 --> 00:00:02,000\n你好\n"
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let data = chinese.data(using: gb) {
            check(Subtitles.decode(data).map(Subtitles.parse)?.first?.text == "你好", "Chinese subtitles saved as GB18030")
        } else {
            check(false, "could not make a GB18030 sample")
        }
        let ass = """
        [Script Info]
        Title: Sample

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Comment: 0,0:00:00.00,0:00:09.00,Default,,0,0,0,,not shown
        Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,Later, with a comma
        Dialogue: 0,0:00:01.00,0:00:02.50,CN,,0,0,0,,{\\an8}你好\\N世界
        Dialogue: 0,0:00:01.00,0:00:02.50,EN,,0,0,0,,Hello {\\i1}world{\\i0}
        """
        let assCues = Subtitles.parse(ass)
        check(assCues.count == 2, "two cues read from an .ass file, comments left out")
        check(assCues.first == SubtitleCue(start: 1, end: 2.5, text: "你好\n世界\nHello world"), ".ass line breaks, tags and two languages at once")
        check(assCues.last?.text == "Later, with a comma", ".ass text may hold commas")
        check(Subtitles.parse(ass + "\nDialogue: 0,0:00:09.00,0:00:10.00,Default,,0,0,0,,{\\p1}m 0 0 l 100 0 100 50{\\p0}").count == 2, ".ass drawn shapes are not shown as text")

        // Room light from videos filmed on a phone (stored sideways, shown upright)
        check(AmbientSampler.orientation(of: .identity) == .up, "an ordinary video is sampled as it is")
        check(AmbientSampler.orientation(of: CGAffineTransform(rotationAngle: .pi / 2)) == .right, "a quarter-turned video is sampled turned")
        check(AmbientSampler.orientation(of: CGAffineTransform(rotationAngle: -.pi / 2)) == .left, "the other quarter turn too")
        check(AmbientSampler.orientation(of: CGAffineTransform(rotationAngle: .pi)) == .down, "and upside down")

        // The next episode waits on Tonight
        let waiting = ResumeStore(defaults: MemoryDefaults.make()), second = URL(fileURLWithPath: "/tmp/Show S01E02.mp4")
        waiting.wait(for: second, duration: 60)
        check(waiting.entries().isEmpty, "a short clip does not wait on Tonight")
        waiting.wait(for: second, duration: 2400)
        waiting.save(position: 2, duration: 2400, for: second)
        check(waiting.position(for: second) == 0, "the next episode waits on Tonight, also when only glanced at")
        waiting.save(position: 300, duration: 2400, for: second)
        waiting.wait(for: second, duration: 2400)
        check(waiting.position(for: second) == 300, "a video already started keeps its place")
        func same(_ a: String, _ b: String) -> Bool { Series.isSameSeries(URL(fileURLWithPath: a), URL(fileURLWithPath: b)) }
        check(same("/v/Show S01E01 - Pilot.mp4", "/v/Show S01E02 - Two.mp4") && same("/v/01 Pilot.mp4", "/v/02 Two.mp4") && same("/v/第一集.mp4", "/v/第二集.mp4")
              && !same("/v/Holiday.mp4", "/v/Lecture 2.mp4") && !same("/v/Alien 3.mp4", "/v/Blade 2.mp4"), "only a file that continues this one waits")

        // Names
        func shown(_ path: String) -> String { displayName(URL(fileURLWithPath: path)) }
        check(shown("/v/Planet Earth/01.mp4") == "Planet Earth · 01" && shown("/v/Show/Season 2/Episode 3.mp4") == "Show · Season 2 · Episode 3"
              && shown("/v/三体/第一集.mp4") == "三体 · 第一集" && shown("/v/Films/Alien 3.mp4") == "Alien 3", "a name that is only a number says of what")

        check(Subtitles.parse("1\n00:00:01,000 --> 00:00:02,000\nHello<br />there\\Nyou\n").first?.text == "Hello\nthere\nyou", "<br> and \\N in a subtitle start a new line")
        check(["Film_zh.srt", "Film-en.srt", "Film (English).srt", "Film [简体].srt", "Film.srt", "Film.en.srt"].allSatisfy { Subtitles.suffix(of: $0, after: "Film") != nil }
              && ["Film 2.srt", "Film_2.srt", "Film Noir.srt", "Films.srt"].allSatisfy { Subtitles.suffix(of: $0, after: "Film") == nil }, "a language after the name is this video's, another name is not")
        check(Series.firstVideo(of: ["Ep 10.mp4", "a.txt", "Ep 2.mp4"].map { URL(fileURLWithPath: "/tmp/" + $0) })?.lastPathComponent == "Ep 2.mp4", "several videos opened together start at the first")
        var jumps = JumpBack()
        let start = Date(timeIntervalSince1970: 0)
        jumps.tick(0, now: start); jumps.tick(600, now: start)
        check(jumps.origin == nil, "carrying on from the saved place is not a jump")
        var early = JumpBack()
        early.tick(0, now: start); early.tick(60, now: start); early.tick(200, now: start.addingTimeInterval(1))
        check(early.origin == 60, "a jump soon after opening can be taken back")
        jumps.tick(600.1, now: start.addingTimeInterval(10)); jumps.tick(900, now: start.addingTimeInterval(11)); jumps.tick(1500, now: start.addingTimeInterval(12))
        check(jumps.origin == 600.1, "a drag along the scrubber goes back to where it began")
        check(jumps.takeBack(from: 1500, now: start.addingTimeInterval(20)) == 600.1 && jumps.origin == 1500, "going back can itself be taken back")
        jumps.tick(610, now: start.addingTimeInterval(21))
        check(jumps.origin == 1500, "a ten-second skip is not a jump")
        // A renamed video, and one on a disk that is not there
        let moveFolder = FileManager.default.temporaryDirectory.appendingPathComponent("tonight-moved-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: moveFolder, withIntermediateDirectories: true)
        let before = moveFolder.appendingPathComponent("a.mp4"), after = moveFolder.appendingPathComponent("b.mp4")
        FileManager.default.createFile(atPath: before.path, contents: Data([1]))
        let moved = ResumeStore(defaults: MemoryDefaults.make())
        moved.save(position: 100, duration: 1000, for: before)
        try? FileManager.default.moveItem(at: before, to: after)
        moved.followMovedFiles()
        check(moved.position(for: after) == 100 && moved.entries().count == 1, "a renamed video keeps its place")
        try? FileManager.default.removeItem(at: moveFolder)
        check(ResumeStore.missingDisk("/Volumes/T7/a/b.mp4", exists: { _ in false }) == "T7" && ResumeStore.missingDisk("/Volumes/T7/a/b.mp4", exists: { _ in true }) == nil
              && ResumeStore.missingDisk("/Users/a/b.mp4", exists: { _ in false }) == nil, "a video on a disk that is not connected is recognised")

        check(Tonight.elsewhereLabel([]) == nil && Tonight.elsewhereLabel(["T7", "T7"]) == "2 more on “T7”, which is not connected."
              && Tonight.elsewhereLabel(["A", "B", "B"]) == "3 more on 2 disks that are not connected.", "videos on a disk that is not connected are mentioned")
        let lines = [SubtitleCue(start: 10, end: 12, text: "a"), SubtitleCue(start: 20, end: 22, text: "b")]
        check(Subtitles.lineStart(before: 24, in: lines) == 20 && Subtitles.lineStart(before: 20.4, in: lines) == 10 && Subtitles.lineStart(before: 5, in: lines) == nil, "the last line again, then the one before")
        check(shown("/v/Films/The.Show.S01E02.1080p.WEB-DL.x264-GRP.mkv") == "The Show S01E02" && shown("/v/Films/A Film (2019) [1080p] [BluRay].mp4") == "A Film (2019)"
              && shown("/v/Films/My trip 2.0.mp4") == "My trip 2.0" && shown("/v/Films/1080p test.mp4") == "1080p test", "names leave out how the file was made")
        check(Subtitles.parse("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nso<00:00:01.480><c> this</c> <3\n").first?.text == "so this <3", "the word times in YouTube captions are not shown")
        check(Subtitles.withoutSounds("[DOOR CREAKS]\nJOHN: Hello (sighs) you") == "JOHN: Hello you" && Subtitles.withoutSounds("- [music]") == "" && Subtitles.withoutSounds("...") == "...",
              "sound descriptions can be left out")
        check(Series.next(after: "E1.mkv", in: ["E1.mkv", "E1-sample.mkv", "E2.mkv", "sample.mkv"]) == "E2.mkv" && !Series.isSample("Free Sample Day.mp4"), "a sample is not the next episode")
        let twice = ["E1.mkv", "E1.mp4", "E2.mkv", "E2.mp4", "E3.mp4"]
        check(Series.next(after: "E1.mkv", in: twice) == "E2.mkv" && Series.next(after: "E2.mp4", in: twice) == "E3.mp4" && Series.previous(before: "E2.mp4", in: twice)?.hasPrefix("E1.") == true,
              "the same episode in another format is not the next one")
        // Tonight
        check(Tonight.pointsPerMinute(longest: 10, width: 700) == 14, "short bars keep the full scale")
        check(Tonight.pointsPerMinute(longest: 100, width: 700) == 7, "long bars shrink to fit the width")
        var london = Calendar(identifier: .gregorian)
        london.timeZone = TimeZone(identifier: "Europe/London")!
        let evening = london.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 21, minute: 37))!
        // Bedtime
        check(Tonight.bedtime(23 * 60, after: evening, calendar: london) == evening.addingTimeInterval(83 * 60), "bedtime is later this evening")
        check(Tonight.bedtime(30, after: evening, calendar: london) == evening.addingTimeInterval(173 * 60), "a bedtime after midnight is tomorrow's")
        check(Tonight.bedtime(-1, after: evening, calendar: london) == nil && Tonight.bedtime(21 * 60 + 30, after: evening, calendar: london) == nil, "no line when off or just past")
        check(Tonight.bedtimes.first == -1 && Tonight.bedtimes.last == 120 && Tonight.bedtimes.contains(0), "bedtimes run past midnight")
        let marks = Tonight.halfHours(after: evening, within: 60, calendar: london).map { london.component(.minute, from: $0) }
        check(marks == [0, 30], "half-hour marks after 21:37 are 22:00 and 22:30")
        check(Tonight.marks(after: evening, within: 120, spacing: 100, calendar: london).count == 4 && Tonight.marks(after: evening, within: 600, spacing: 20, calendar: london).map { london.component(.hour, from: $0) } == [22, 0, 2, 4, 6],
              "a long evening has fewer marks, so their times stay apart")
        let onTheHour = london.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 22, minute: 0))!
        check(Tonight.halfHours(after: onTheHour, within: 30, calendar: london).count == 1, "a mark exactly now is skipped")
        check(Tonight.clock(evening.addingTimeInterval(7 * 60), locale: Locale(identifier: "en_GB")).hasPrefix("21:44"), "ends at 21:44")
        check(Tonight.heading(at: evening, calendar: london) == "Tonight", "21:37 is tonight")
        check(Tonight.heading(at: evening.addingTimeInterval(-6 * 3600), calendar: london) == "This afternoon", "15:37 is this afternoon")
        check(Tonight.heading(at: evening.addingTimeInterval(4 * 3600), calendar: london) == "Tonight", "01:37 is still tonight")
        check(NextUpPanel.isAtEnd(position: 599, duration: 600) && !NextUpPanel.isAtEnd(position: 120, duration: 600),
              "moving back from the end stops the next-video countdown")
        check(Tonight.countLabel(1) == "1 video to finish" && Tonight.countLabel(4) == "4 videos to finish", "count wording")
        check(Tonight.visibleRows(count: 6, fit: 4, offset: 0) == 0..<4 && Tonight.visibleRows(count: 6, fit: 4, offset: 9) == 2..<6 && Tonight.visibleRows(count: 2, fit: 4, offset: 1) == 0..<2, "scrolling reaches every video and no further")
        check(Tonight.moreLabel(above: 0, below: 2) == "scroll for 2 more" && Tonight.moreLabel(above: 1, below: 1) == "1 above, 1 below" && Tonight.moreLabel(above: 0, below: 0) == nil, "the heading says what is off screen")

        // The same file reached through a symbolic link is one video, not two
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("tonight-selftest-\(ProcessInfo.processInfo.processIdentifier)")
        let real = base.appendingPathComponent("real"), link = base.appendingPathComponent("link")
        try? manager.createDirectory(at: real, withIntermediateDirectories: true)
        try? manager.createSymbolicLink(at: link, withDestinationURL: real)
        manager.createFile(atPath: real.appendingPathComponent("a.mp4").path, contents: Data())
        let linkStore = ResumeStore(defaults: MemoryDefaults.make())
        linkStore.save(position: 100, duration: 1000, for: link.appendingPathComponent("a.mp4"))
        check(linkStore.position(for: real.appendingPathComponent("a.mp4")) == 100, "position found through a linked folder")
        let choices = SubtitleChoices(defaults: defaults)
        let picked = real.appendingPathComponent("chosen.srt")
        manager.createFile(atPath: picked.path, contents: Data())
        choices.remember(picked, for: link.appendingPathComponent("a.mp4"))
        check(choices.file(for: real.appendingPathComponent("a.mp4"))?.path == picked.path, "a picked subtitle file is found again for its video")
        try? manager.removeItem(at: picked)
        check(choices.file(for: real.appendingPathComponent("a.mp4")) == nil, "a picked subtitle file that is gone is not used")
        manager.createFile(atPath: picked.path, contents: Data())
        choices.remember(nil, for: real.appendingPathComponent("a.mp4"))
        check(choices.file(for: real.appendingPathComponent("a.mp4")) == nil, "subtitles off forgets the picked file")
        choices.turnOff(for: real.appendingPathComponent("a.mp4"))
        check(choices.isOff(for: real.appendingPathComponent("a.mp4")) && choices.file(for: real.appendingPathComponent("a.mp4")) == nil,
              "subtitles off is remembered for the video")
        choices.remember(picked, for: real.appendingPathComponent("a.mp4"))
        check(!choices.isOff(for: real.appendingPathComponent("a.mp4")), "picking a file again turns them back on")
        linkStore.forget(real.appendingPathComponent("a.mp4"))
        check(linkStore.entries().isEmpty, "forgetting by the real path removes it")
        do {   // the menu's next-video check lists the folder at most every 10 s
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tonight-next-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in ["A.mp4", "B.mp4"] { FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data()) }
            let a = dir.appendingPathComponent("A.mp4"), now = Date()
            let first = Series.nextForMenu(after: a, now: now)?.lastPathComponent
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("B.mp4"))
            let soon = Series.nextForMenu(after: a, now: now.addingTimeInterval(1))?.lastPathComponent
            let later = Series.nextForMenu(after: a, now: now.addingTimeInterval(11))
            check(first == "B.mp4" && soon == "B.mp4" && later == nil, "the menu's next-video check is cached for 10 s, then looks again")
            try? FileManager.default.removeItem(at: dir)
        }
        UserDefaults.standard.removePersistentDomain(forName: "tonight-selftest-link")
        try? manager.removeItem(at: base)

        print(failures == 0 ? "Self-test passed." : "Self-test failed: \(failures) problem(s).")
        return failures == 0 ? 0 : 1
    }
}
