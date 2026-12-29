// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

// Fast checks of Muxie's pure logic. Foundation only, so they also run on Linux (./unit-test.sh).
// With MUXIE_BIN_DIR naming a folder with mkvmerge and ffmpeg, and FFMPEG set, they also run a real MP4 export.

import Foundation

final class Checks {
    var passed = 0
    var failed: [String] = []
    func check(_ condition: @autoclosure () throws -> Bool, _ name: String) {
        let ok = (try? condition()) ?? false
        if ok { passed += 1; print("PASS: " + name) } else { failed.append(name); print("FAIL: " + name) }
    }
}

final class ProgressSeen: @unchecked Sendable {
    private let lock = NSLock(); private var value = false
    func mark() { lock.lock(); value = true; lock.unlock() }
    var seen: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

@main struct UnitTests {
    static func main() throws {
        let c = Checks()
        languageAndTracks(c)
        syncDrift(c)
        releaseNames(c)
        compressRules(c)
        forcedFlags(c)
        progressParsing(c)
        mp4Planning(c)
        plainSubtitles(c)
        spaceAndLayout(c)
        try leftovers(c)
        wmvImport(c)
        englishOnly(c)
        try mp4Export(c)
        try plainSubtitleExport(c)
        print("\n\(c.passed) checks passed, \(c.failed.count) failed.")
        if !c.failed.isEmpty { print("Failed:\n" + c.failed.joined(separator: "\n")); exit(1) }
    }

    static func track(_ kind: TrackKind, _ codec: String, source: UUID = UUID(), id: Int = 0, name: String = "", language: String = "und", isDefault: Bool = false, enabled: Bool = true) -> MediaTrack {
        MediaTrack(sourceID: source, trackID: id, kind: kind, codec: codec, name: name, language: language, isDefault: isDefault, isForced: false, enabled: enabled, detail: "")
    }

    static func languageAndTracks(_ c: Checks) {
        c.check(LanguageTag.base("chi") == "zh" && LanguageTag.base("zh-Hans") == "zh" && LanguageTag.base("und") == nil && LanguageTag.base("eng") == "en", "Language tags reduce to two-letter base languages")
        c.check(LanguageTag.matches(wanted: "zh-Hans", ietf: nil, legacy: "chi") && !LanguageTag.matches(wanted: "en", ietf: "ja", legacy: nil), "Language matching across IETF and ISO 639-2")
        // Saved queues from earlier versions store the kind as a string; the enum must read them.
        let old = #"{"sourceID":"7C1A7F43-1E7F-4C3B-9A51-8F0E5E2E9A10","trackID":1,"kind":"subtitles","codec":"SubRip/SRT","name":"","language":"en","isDefault":false,"isForced":false,"enabled":true,"detail":"","delayMs":0,"id":"0B7E9D7A-6E56-4C2E-8E0B-1B2A3C4D5E6F"}"#
        let decoded = try? JSONDecoder().decode(MediaTrack.self, from: Data(old.utf8))
        c.check(decoded?.kind == .subtitles, "Track kind decodes from the string form saved by earlier versions")
        let reencoded = (try? JSONEncoder().encode(decoded!)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        c.check(reencoded.contains(#""kind":"subtitles""#), "Track kind is saved as the same string")
        let mixed = [track(.video, "AVC"), track(.audio, "AAC"), track(.subtitles, "SubRip/SRT"), track(.audio, "AC-3")]
        c.check(mixed.filter(TrackFilter.audio.includes).count == 2 && mixed.filter(TrackFilter.all.includes).count == 4 && mixed.filter(TrackFilter.subtitles.includes).count == 1, "Track filters")
        c.check(Preferences.parseLanguages("en, zh-Hans; ja chi") == ["en", "zh", "ja"] && Preferences.parseLanguages("") == [], "Subtitle language setting parsing")
        c.check(Preferences.parseLanguages("chs, English\u{FF0C}cht\u{3001}Japanese") == ["zh", "en", "ja"] && Preferences.unrecognizedLanguages("\u{4E2D}\u{6587}") == ["\u{4E2D}\u{6587}"], "Subtitle language setting accepts common names and tags")
        c.check(Preferences.parseLanguages("xx, en, foo") == ["en"] && Preferences.unrecognizedLanguages("xx, en, foo") == ["xx", "foo"] && Preferences.unrecognizedLanguages("en, zh") == [], "Unrecognized subtitle languages are skipped and listed")
        var tracks = [track(.video, "AVC", enabled: false), track(.audio, "AC-3", enabled: false), track(.audio, "TrueHD Atmos", enabled: false),
                      track(.subtitles, "SubRip/SRT", language: "en", enabled: false), track(.subtitles, "SubRip/SRT", language: "ja", enabled: false), track(.subtitles, "SubRip/SRT", language: "zh", enabled: false)]
        TrackAutoSelect.apply(&tracks, subtitleLanguages: ["ja"])
        c.check(tracks[0].enabled && tracks[2].enabled && tracks[2].isDefault && !tracks[1].enabled, "Auto-select checks the video and the best audio")
        c.check(!tracks[3].enabled && tracks[4].enabled && !tracks[5].enabled, "Auto-select checks subtitles only in the chosen languages")
        c.check(TrackKind.allCases.map(\.rawValue) == ["video", "audio", "subtitles"] && TrackKind.audio.label == "Audio", "Track kind names")
    }

    static func syncDrift(_ c: Checks) {
        func pair(_ text: String) -> [Int]? { SyncDrift(text).map { [$0.numerator, $0.denominator] } }
        c.check(pair("25/24") == [25, 24] && pair("25/23.976") == [25_000, 23_976] && pair(" 23.976 / 25 ") == [23_976, 25_000] && pair("24000/1001") == [24_000, 1_001], "Drift accepts whole and decimal frame rates")
        c.check(["", "25", "25/", "25/23.", "25/0", "a/b", "25/24/23", "-25/24", "1e3/2"].allSatisfy { SyncDrift($0) == nil }, "Drift ignores text that is not a ratio")
    }

    static func fails<T>(_ body: () throws -> T) -> Bool { do { _ = try body(); return false } catch { return true } }

    static func compressRules(_ c: Checks) {
        c.check(CompressProfile(height: 1072, width: 2560) == .qhd && CompressProfile(height: 1080, width: 2048) == .hd && CompressProfile.hd.maxWidth == 2048 && CompressProfile(height: 1080) == .hd, "Wide pictures are not scaled down to 1920")
        c.check([3, 4, 5].allSatisfy { CompressSettings.acceptsOutputChannels(6, sourceChannels: $0, copied: false) } && CompressSettings.acceptsOutputChannels(2, sourceChannels: 3, copied: false)
                && !CompressSettings.acceptsOutputChannels(1, sourceChannels: 5, copied: false) && !CompressSettings.acceptsOutputChannels(6, sourceChannels: 5, copied: true) && CompressSettings.acceptsOutputChannels(5, sourceChannels: 5, copied: true)
                && !CompressSettings.acceptsOutputChannels(2, sourceChannels: 6, copied: false) && CompressSettings.acceptsOutputChannels(6, sourceChannels: 8, copied: false), "Output channel counts: 3.0 to 5.0 may become 5.1 or stereo, others must match")
        c.check(CompressProfile(height: 1080, width: 1920) == .hd && CompressProfile(height: 1440, width: 2560) == .qhd && CompressProfile(height: 1392, width: 3840) == .uhd && CompressProfile(height: 1440) == .uhd && CompressProfile(height: 2160, width: 4096) == .uhd, "Compress profiles: 1080p, 1440p, wide 4K, unknown width, DCI 4K")
        c.check(CompressProfile.qhd.rf == 22 && CompressProfile.qhd.quality == 63 && CompressProfile.uhd.maxWidth == 4096, "1440p has its own quality; DCI 4K keeps its width")
        c.check(CompressSettings.audioName("", sourceChannels: 8) == "5.1" && CompressSettings.audioName("", sourceChannels: 2) == "Stereo" && CompressSettings.audioName("", sourceChannels: 1) == "Mono" && CompressSettings.audioName("Director", sourceChannels: 6) == "Director", "Unnamed audio is named after its output layout")
        c.check(fails { try Engine.dolbyVisionNote(source: 5, encoded: nil) } && !fails { try Engine.dolbyVisionNote(source: 5, encoded: 5) } && (try? Engine.dolbyVisionNote(source: 7, encoded: nil)) != nil, "Losing Dolby Vision Profile 5 is an error, Profile 7 a note")
    }

    static func forcedFlags(_ c: Checks) {
        func be(_ n: Int, _ bytes: Int = 4) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: n >> (8 * (bytes - 1 - $0))) }) }
        func box(_ type: String, _ body: Data) -> Data { be(body.count + 8) + Data(type.utf8) + body }
        func trak(_ handler: String, table: Data, udta: Data?) -> Data {
            let mdia = box("hdlr", be(0) + be(0) + Data(handler.utf8) + be(0)) + box("minf", box("stbl", table))
            return box("trak", box("mdia", mdia) + (udta.map { box("udta", $0) } ?? Data()))
        }
        let stco = box("stco", be(0) + be(2) + be(1000) + be(2000)), co64 = box("co64", be(0) + be(1) + be(5_000_000_000, 8))
        let moov = box("moov", trak("vide", table: stco, udta: nil) + trak("sbtl", table: stco, udta: MP4ForcedFlags.kindBox) + trak("sbtl", table: co64, udta: nil) + trak("sbtl", table: stco, udta: box("name", Data("x".utf8))) + trak("text", table: stco, udta: nil))
        c.check((try? MP4ForcedFlags.flags(moov: moov)) == [true, false, false], "Forced flags are read per subtitle track, chapters skipped")
        c.check(!fails { try MP4ForcedFlags.edit(moov: moov, forced: [true, false, false]) } && (try? MP4ForcedFlags.edit(moov: moov, forced: [true, false, false])) == nil, "Right forced flags change nothing")
        let cleared = try? MP4ForcedFlags.edit(moov: moov, forced: [false, false, false])
        c.check(cleared?.count == moov.count && (try? MP4ForcedFlags.flags(moov: cleared ?? Data())) == [false, false, false], "Clearing a forced flag keeps the index size")
        let set = (try? MP4ForcedFlags.edit(moov: moov, forced: [false, true, true])) ?? Data()
        let delta = set.count - moov.count
        c.check(delta == 2 * MP4ForcedFlags.kindBox.count + 8 && set.prefix(4) == be(set.count) && (try? MP4ForcedFlags.flags(moov: set)) == [false, true, true], "Setting forced flags adds the boxes and grows their parents")
        c.check(set.range(of: be(1000 + delta) + be(2000 + delta)) != nil && set.range(of: be(5_000_000_000 + delta, 8)) != nil && set.range(of: be(1000) + be(2000)) == nil, "Setting forced flags moves every chunk offset")
        c.check(fails { try MP4ForcedFlags.edit(moov: moov, forced: [true]) }, "A subtitle count mismatch is refused")
    }

    static func leftovers(_ c: Checks) throws {
        // macOS reuses disk numbers: only a device that still holds the recorded image may be ejected.
        let info: [String: Any] = ["images": [
            ["image-path": "/films/a.iso", "system-entities": [["dev-entry": "/dev/disk4", "mount-point": "/Volumes/A"]]],
            ["image-path": "/films/other.dmg", "system-entities": [["dev-entry": "/dev/disk5"], ["dev-entry": "/dev/disk5s1"]]]]]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let records = [(device: "/dev/disk4", isoPath: "/films/a.iso"), (device: "/dev/disk5", isoPath: "/films/b.iso"), (device: "/dev/disk6", isoPath: "/films/c.iso")]
        c.check(BluRayISO.attachedDevices(records, hdiutilInfo: plist) == ["/dev/disk4"] && BluRayISO.attachedDevices(records, hdiutilInfo: Data()).isEmpty, "Only devices still holding the recorded disc image are ejected")
        let previous = ProcessInfo.processInfo.environment["MUXIE_APP_SUPPORT"]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxie-unit-\(UUID().uuidString)")
        setenv("MUXIE_APP_SUPPORT", folder.path, 1)
        defer {
            if let previous { setenv("MUXIE_APP_SUPPORT", previous, 1) } else { unsetenv("MUXIE_APP_SUPPORT") }
            try? FileManager.default.removeItem(at: folder)
        }
        let away = TempFileRecord(path: "/Volumes/Muxie not connected/Muxie temp - film (ABC).partial.mp4", pid: 2_000_000_001)
        TempFileRegistry.save([away, TempFileRecord(path: folder.path + "/Muxie temp - gone (DEF).partial.mp4", pid: 2_000_000_001)])
        TempFileRegistry.cleanupStale()
        c.check(TempFileRegistry.load() == [away], "Leftovers on a disconnected disk are remembered, deleted files forgotten")
        QueuePersistence.save(jobs: [], hold: false, resumePending: false)
        c.check(QueuePersistence.load() == nil, "An empty queue leaves no saved file")
    }

    static func releaseNames(_ c: Checks) {
        func resolution(_ width: Int, _ height: Int) -> String { ReleaseName(baseName: "Film.1999", videoHeight: height, videoWidth: width, hdr: nil, hasAudio: true, encoder: .software, group: "").resolution }
        c.check(resolution(1280, 720) == "720p" && resolution(1280, 536) == "720p" && resolution(960, 720) == "720p" && resolution(1920, 800) == "1080p" && resolution(1440, 1080) == "1080p" && resolution(720, 576) == "576p" && resolution(2560, 1072) == "1440p", "Release name: 720p and letterboxed pictures get their own class")
        var name = ReleaseName(baseName: "The.Film.1968.1080p.BluRay.x264", videoHeight: 1080, hdr: nil, hasAudio: true, encoder: .software, group: "Joey")
        c.check(name.fileName == "The.Film.1968.1080p.BluRay.x265.10bit.AAC.Joey.mp4", "Release name: title, year, resolution, source, codec, group")
        name.group = ""
        c.check(name.fileName == "The.Film.1968.1080p.BluRay.x265.10bit.AAC.mp4", "Release name without a group tag")
        name.group = " My Group "
        c.check(name.fileName == "The.Film.1968.1080p.BluRay.x265.10bit.AAC.MyGroup.mp4", "Release name: spaces removed from the group tag")
        name = ReleaseName(baseName: "Movie (2021) [WEB-DL]", videoHeight: 2160, hdr: .dolbyVision, hasAudio: false, encoder: .hardware, group: "A/B")
        c.check(name.fileName == "Movie.2021.4K.WEB-DL.DV.HEVC.10bit.AB.mp4", "Release name: 4K, Dolby Vision, hardware, no audio, unsafe characters removed")
        name.videoHeight = 1440; name.videoWidth = 2560
        c.check(name.resolution == "1440p", "Release name: 1440p is not called 4K")
        name = ReleaseName(baseName: "disc", videoHeight: 480, hdr: nil, hasAudio: true, encoder: .software, fromISO: true, fromDVD: true, group: "")
        c.check(name.fileName == nil, "No release name without a year")
        name.baseName = "Old Film 1950-compressed"
        c.check(name.fileName == "Old.Film.1950.480p.DVD.x265.10bit.AAC.mp4", "Release name: DVD source and SD resolution")
    }

    static func progressParsing(_ c: Checks) {
        var mkv = ProgressLineScanner(marker: "#GUI#progress ")
        let first = mkv.feed(Data("#GUI#progress 10%\n#GUI#progress 2".utf8))
        let second = mkv.feed(Data("5%\n".utf8))
        c.check(first.flatMap(RunningJob.mkvmergeProgress) == 0.10 && second.flatMap(RunningJob.mkvmergeProgress) == 0.25, "mkvmerge progress lines are scanned as bytes, also when split")
        c.check(RunningJob.mkvmergeProgress("#GUI#progress 150%") == 1 && RunningJob.mkvmergeProgress("Progress: 3%") == nil, "mkvmerge progress is clamped and other lines ignored")
        var ff = ProgressLineScanner(marker: "out_time_us=")
        let line = ff.feed(Data("frame=10\nout_time_us=2500000\nprogress=continue\n".utf8))
        c.check(line.flatMap(MP4Remux.progressMicroseconds) == 2_500_000 && MP4Remux.progressMicroseconds("out_time_us=N/A") == nil, "FFmpeg progress lines")
        var hb = HandBrakeProgressScanner()
        c.check(hb.feed(Data("Encoding: task 1 of 1, 50.00 %\r".utf8)).flatMap { Engine.parseHandBrakeEncodingLine($0)?.percent } == 50, "HandBrake scanner still finds Encoding lines")
    }

    static func plainSubtitles(_ c: Checks) {
        c.check(LanguageTag.threeLetterCode("yue") == "yue" && ["zh-Hans", "en", "chi", "eng", "und", ""].allSatisfy { LanguageTag.threeLetterCode($0) == nil }, "Only languages without a two-letter code need their own MP4 code")
        c.check(LanguageTag.matches(wanted: "yue", ietf: nil, legacy: "chi") && !LanguageTag.matches(wanted: "yue", ietf: nil, legacy: "eng") && !LanguageTag.matches(wanted: "ja", ietf: nil, legacy: "chi"), "Cantonese may read back as Chinese, nothing else")
        func ass(_ text: String) -> String { PlainSubtitles.plainText("0,0,Default,,0,0,0,," + text, format: .ass) }
        c.check(ass("{\\an8\\fs30\\c&H00FF00&}第一行\\N{\\i1}second, line{\\i0}") == "第一行\nsecond, line" && ass("a\\hb{note}") == "a b", "Plain subtitles: ASS tags and comments go, commas and line breaks stay")
        c.check(ass("{\\pos(1,2)\\p1}m 0 0 l 100 0{\\p0}words") == "words" && ass("{\\p1}m 0 0 l 100 0") == "" && ass("{\\k20}ka{\\k30}ra") == "kara", "Plain subtitles: ASS drawings are not text")
        c.check(PlainSubtitles.plainText("<font color=\"#ff0000\" size=\"40\"><b>red</b></font> <I>it</I>\r\n{\\an8}top", format: .srt) == "red it\ntop"
                && PlainSubtitles.plainText("1 < 2 & {note} <3", format: .srt) == "1 < 2 & {note} <3", "Plain subtitles: SRT tags go, other signs stay")
        c.check(PlainSubtitles.plainText("<v Ann><c.red>Hi</c> &amp; bye", format: .webVTT) == "Hi & bye", "Plain subtitles: WebVTT tags and entities")
        func cue(_ s: Int, _ e: Int, _ t: String) -> PlainSubtitles.Cue { .init(start: s, end: e, text: t) }
        c.check(PlainSubtitles.flattened([cue(0, 1000, "中"), cue(0, 1000, "en"), cue(0, 1000, "中"), cue(1000, 2000, "b")]) == [cue(0, 1000, "中\nen"), cue(1000, 2000, "b")], "Plain subtitles: simultaneous lines share a cue, repeated layers count once")
        c.check(PlainSubtitles.flattened([cue(0, 2000, "a"), cue(1000, 3000, "b")]) == [cue(0, 1000, "a"), cue(1000, 2000, "a\nb"), cue(2000, 3000, "b")]
                && PlainSubtitles.flattened([cue(0, 1040, "a"), cue(1000, 2000, "b")]) == [cue(0, 1000, "a"), cue(1000, 2000, "b")], "Plain subtitles: overlaps keep every line, tiny ones are trimmed")
        c.check(PlainSubtitles.srt([cue(3_723_004, 3_724_000, "a")]) == "1\n01:02:03,004 --> 01:02:04,000\na\n", "Plain subtitles: SRT layout")
    }

    /// Styled ASS and tagged SRT through a real MP4 export: the words arrive, no styling does.
    static func plainSubtitleExport(_ c: Checks) throws {
        guard let mkvmerge = Engine.executable, let ffmpeg = Engine.ffmpegExecutable, let generator = ProcessInfo.processInfo.environment["FFMPEG"] else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("muxie-plain-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func run(_ arguments: [String]) throws -> String {
            let p = Process(); p.executableURL = URL(fileURLWithPath: generator); p.arguments = ["-nostdin", "-v", "error"] + arguments
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            try p.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: data, as: UTF8.self)
        }
        let video = dir.appendingPathComponent("v.mkv"), ass = dir.appendingPathComponent("a.ass"), srt = dir.appendingPathComponent("b.srt"), shapes = dir.appendingPathComponent("c.ass")
        _ = try run(["-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24", "-f", "lavfi", "-i", "sine", "-t", "4", "-c:v", "libx264", "-c:a", "ac3", video.path])
        let header = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,黑体,80,&H0000FFFF,&H000000FF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
        try Data((header + "Dialogue: 0,0:00:00.50,0:00:01.50,Default,,0,0,0,,{\\an8\\fs30}第一行\nDialogue: 0,0:00:00.50,0:00:01.50,Default,,0,0,0,,{\\i1}second, line\nDialogue: 0,0:00:02.00,0:00:02.50,Default,,0,0,0,,{\\p1}m 0 0 l 9 9{\\p0}\n").utf8).write(to: ass)
        try Data((header + "Dialogue: 0,0:00:02.00,0:00:02.50,Default,,0,0,0,,{\\p1}m 0 0 l 9 9{\\p0}\n").utf8).write(to: shapes)
        try Data("1\n00:00:00,500 --> 00:00:01,500\n<font size=\"40\"><b>big</b></font>\n".utf8).write(to: srt)
        var sources: [MediaSource] = [], tracks: [MediaTrack] = []
        for url in [video, ass, srt, shapes] {
            let source = MediaSource(id: UUID(), url: url, container: "", byteSize: 1)
            sources.append(source)
            for t in try Engine.identify(url, engine: mkvmerge).tracks {
                guard let kind = t.kind else { continue }
                var track = MediaTrack(probed: t, kind: kind, sourceID: source.id, isPrimary: url == video, fileDVProfile: nil, mp4HEVCConfiguration: { nil }, subtitleCharset: nil)
                track.enabled = true
                if kind == .audio { track.language = "yue" }
                if url == ass { track.name = "特效"; track.language = "zh-Hans"; track.delayMs = 250 }
                tracks.append(track)
            }
        }
        let out = dir.appendingPathComponent("o.mp4")
        let note = try Engine.exportMP4(plan: ExportPlan(sources: sources, tracks: tracks), output: out, mkvmerge: mkvmerge, ffmpeg: ffmpeg, job: RunningJob()) { _ in }
        let result = try Engine.identify(out, engine: mkvmerge).tracks
        c.check(result.count == 5 && result[1].properties.language == "yue", "MP4 export: Cantonese audio stays Cantonese (\(result.map { $0.properties.language ?? "-" }))")
        // Ubuntu's older mkvmerge does not report MP4 track names, and its FFmpeg writes line breaks inside a cue as CRLF.
        #if os(macOS)
        let nameKept = result.count == 5 && result[2].properties.track_name == "特效"
        #else
        let nameKept = true
        #endif
        c.check(note == nil && result.count == 5 && nameKept && result[2].properties.language == "chi", "Plain MP4 subtitles: names and languages kept, no warning (\(note ?? "no note"), \(result.map { "\($0.codec) \($0.properties.track_name ?? "-") \($0.properties.language ?? "-")" }))")
        let first = try run(["-i", out.path, "-map", "0:s:0", "-f", "srt", "-"]).replacingOccurrences(of: "\r\n", with: "\n"), second = try run(["-i", out.path, "-map", "0:s:1", "-f", "srt", "-"])
        c.check(first == "1\n00:00:00,750 --> 00:00:01,750\n第一行\nsecond, line\n\n", "Plain MP4 subtitles: ASS words only, delay applied once (\(first.debugDescription))")
        c.check(second == "1\n00:00:00,500 --> 00:00:01,500\nbig\n\n", "Plain MP4 subtitles: SRT tags removed (\(second.debugDescription))")
        let bytes = try Data(contentsOf: out)
        c.check(bytes.range(of: Data("styl".utf8)) == nil && bytes.range(of: Data("黑体".utf8)) == nil, "Plain MP4 subtitles: no style boxes or fonts in the file")
    }

    static func mp4Planning(_ c: Checks) {
        c.check(MP4Remux.videoSupported(codec: "HEVC/H.265/MPEG-H") && MP4Remux.videoSupported(codec: "AVC/H.264/MPEG-4p10") && MP4Remux.videoSupported(codec: "AV1")
                && !MP4Remux.videoSupported(codec: "VC-1") && !MP4Remux.videoSupported(codec: "MPEG-1/2") && !MP4Remux.videoSupported(codec: "VP9"), "MP4 video codecs: H.264, HEVC, AV1")
        c.check(["AAC", "AC-3", "E-AC-3", "MP3", "ALAC", "FLAC"].allSatisfy(MP4Remux.audioSupported) && !["DTS", "DTS-HD Master Audio", "TrueHD Atmos", "PCM", "Opus", "Vorbis"].contains(where: MP4Remux.audioSupported), "MP4 audio codecs")
        c.check(["SubRip/SRT", "SubStationAlpha", "WebVTT", "Timed Text"].allSatisfy(MP4Remux.subtitleSupported) && !["HDMV PGS", "VobSub", "DVBSUB"].contains(where: MP4Remux.subtitleSupported), "MP4 subtitle codecs: text only")
        let main = UUID(), extra = UUID()
        let source = MediaSource(id: main, url: URL(fileURLWithPath: "/m/film.mkv"), container: "Matroska", byteSize: 1_000)
        let extraSource = MediaSource(id: extra, url: URL(fileURLWithPath: "/m/extra.mka"), container: "Matroska", byteSize: 500)
        let tracks = [track(.video, "HEVC/H.265/MPEG-H", source: main, id: 0, name: "Main"),
                      track(.audio, "TrueHD Atmos", source: main, id: 1, isDefault: true),
                      track(.audio, "AC-3", source: main, id: 2, name: "Stereo"),
                      track(.audio, "E-AC-3", source: main, id: 3, isDefault: true),
                      track(.subtitles, "HDMV PGS", source: main, id: 4),
                      track(.subtitles, "SubRip/SRT", source: extra, id: 0, name: "中文"),
                      track(.audio, "AAC", source: main, id: 5, enabled: false)]
        let plan = ExportPlan(sources: [source, extraSource], tracks: tracks)
        c.check(plan.mp4Tracks.map(\.trackID) == [0, 3, 2, 0] && plan.mp4Tracks.last?.sourceID == extra, "MP4 tracks: video, default audio first, other audio, text subtitles")
        c.check(plan.mp4LeftOut.map(\.codec) == ["TrueHD Atmos", "HDMV PGS"], "MP4 leaves out what it cannot carry (and unchecked tracks are not mentioned)")
        c.check(Engine.mp4LeftOutNote(plan.mp4LeftOut)?.contains("TrueHD Atmos") == true && Engine.mp4LeftOutNote([]) == nil, "Left-out note names the tracks")
        let staging = plan.stagingArguments(output: URL(fileURLWithPath: "/t/s.mkv"), wanted: plan.mp4Tracks, uncompressed: true)
        c.check(staging.suffix(2) == ["--track-order", "0:0,0:3,0:2,1:0"] && staging.contains("--no-attachments") && staging.filter { $0 == "--compression" }.count == 4, "Staging remux keeps the MP4 order, without attachments or compression")
        let args = MP4Remux.ffmpegArguments(input: URL(fileURLWithPath: "/t/s.mkv"), output: URL(fileURLWithPath: "/t/o.mp4"), tracks: plan.mp4Tracks)
        func value(after flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        c.check(value(after: "-c") == "copy" && value(after: "-c:s") == "mov_text" && value(after: "-tag:v") == "hvc1" && value(after: "-movflags") == "+faststart", "FFmpeg copies streams, tags HEVC hvc1 and puts the index first")
        c.check(value(after: "-disposition:1") == "default" && value(after: "-disposition:2") == "0" && args.contains("title=中文") && args.contains("handler_name=Stereo") && !args.contains("-map_metadata"), "FFmpeg sets names and default flags, keeps languages and chapters")
        let avcArgs = MP4Remux.ffmpegArguments(input: URL(fileURLWithPath: "/a"), output: URL(fileURLWithPath: "/b"), tracks: [track(.video, "AVC/H.264/MPEG-4p10")])
        c.check(!avcArgs.contains("-tag:v"), "H.264 keeps its avc1 tag")
    }

    /// The interface is English only: no translation tables and no other declared localizations.
    static func englishOnly(_ c: Checks) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let support = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Support").path)) ?? []
        let plist = (try? Data(contentsOf: root.appendingPathComponent("Support/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        c.check(!support.isEmpty && !support.contains(where: { $0.hasSuffix(".lproj") }) && plist?["CFBundleLocalizations"] as? [String] == ["en"], "English-only interface: no .lproj tables, only en declared")
    }

    static func wmvImport(_ c: Checks) {
        c.check(WMVImport.isWMV(URL(fileURLWithPath: "/m/a.WMV")) && WMVImport.isWMV(URL(fileURLWithPath: "/m/b.asf")) && !WMVImport.isWMV(URL(fileURLWithPath: "/m/c.wma")), "WMV import accepts .wmv and .asf")
        let ffmpeg = "  Duration: 01:02:03.50, start: 0.000000, bitrate: 900 kb/s\n  Stream #0:0: Video: wmv3"
        c.check(WMVImport.parseDuration(ffmpeg) == 3_723_500_000_000 && WMVImport.parseDuration("  Duration: N/A, bitrate: N/A") == nil && WMVImport.parseDuration("no header") == nil, "FFmpeg duration line parses to nanoseconds")
        let input = URL(fileURLWithPath: "/m/a.wmv"), output = URL(fileURLWithPath: "/t/a.mkv")
        let full = WMVImport.remuxArguments(input: input, output: output, probe: false)
        let probe = WMVImport.remuxArguments(input: input, output: output, probe: true)
        let maps = full.indices.filter { full[$0] == "-map" }.map { full[$0 + 1] }
        c.check(maps == ["0:V?", "0:a?", "0:s?"] && !full.contains("0") && full.contains("copy") && !full.contains("-t"), "WMV remux copies video (not cover art), audio and subtitles, skipping data streams")
        c.check(probe.firstIndex(of: "-t").map { probe[$0 + 1] } == String(WMVImport.probeSeconds) && probe.last == output.path && probe.contains("pipe:1"), "Opening a WMV copies only its first seconds, with progress on standard output")
    }

    static func spaceAndLayout(_ c: Checks) {
        let source = MediaSource(id: UUID(), url: URL(fileURLWithPath: "/m/a.mkv"), container: "Matroska", byteSize: 10_000_000)
        let plan = ExportPlan(sources: [source], tracks: [track(.video, "AVC", source: source.id)])
        c.check(ExportSpace.requiredBytes(mode: .mux, plan: plan) == 10_000_000 && ExportSpace.requiredBytes(mode: .mp4, plan: plan) == 20_000_000, "Space: Mux needs the input size, MP4 twice (staging and output)")
        c.check(ExportSpace.requiredBytes(mode: .compress, plan: plan) == 17_000_000 && ExportSpace.requiredBytes(mode: .compress, plan: plan, compressTarget: 1_000_000) == 10_000_000 + 1_050_000 + 2_000_000, "Space: Compress uses the target size when one is set")
        c.check(WorkspaceLayout.inspectorHeight(kind: .video) == 238 && WorkspaceLayout.inspectorHeight(kind: .audio) == 346 && WorkspaceLayout.inspectorHeight(kind: .subtitles) == 378, "Inspector heights unchanged")
        c.check(ExportMode.allCases.map(\.fileExtension) == ["mkv", "mp4", "mp4"] && ExportMode.mp4.label == "MP4", "Export modes and file types")
        c.check(ExportMode.allCases.map(\.primary) == [.mux, .mux, .compress] && ExportMode.mux.containerLabel == "MKV" && ExportMode.mp4.containerLabel == "MP4", "MKV and MP4 are both Mux; Compress stands alone")
    }

    /// A real MP4 export with mkvmerge and FFmpeg, when both are available.
    static func mp4Export(_ c: Checks) throws {
        guard let mkvmerge = Engine.executable, let ffmpeg = Engine.ffmpegExecutable, let generator = ProcessInfo.processInfo.environment["FFMPEG"] else {
            print("SKIP: MP4 export (set MUXIE_BIN_DIR with mkvmerge and ffmpeg, and FFMPEG)")
            return
        }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("muxie-unit-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func run(_ tool: String, _ arguments: [String]) throws -> Data {
            let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            try p.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return data
        }
        // HEVC with B-frames, AAC stereo, AC-3 5.1 and DTS (which MP4 cannot take), plus an SRT file.
        let src = dir.appendingPathComponent("源 film.mkv")
        _ = try run(generator, ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24", "-f", "lavfi", "-i", "sine=frequency=440", "-f", "lavfi", "-i", "sine=frequency=660", "-f", "lavfi", "-i", "sine=frequency=880",
                                "-t", "3", "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-c:v", "libx265", "-x265-params", "bframes=4:log-level=error", "-pix_fmt", "yuv420p10le",
                                "-c:a:0", "aac", "-c:a:1", "ac3", "-ac:a:1", "6", "-c:a:2", "dca", "-strict", "-2", "-metadata:s:a:1", "language=eng", src.path])
        let srt = dir.appendingPathComponent("zh.srt")
        try Data("1\n00:00:00,500 --> 00:00:02,000\n你好\n".utf8).write(to: srt)
        let probe = try Engine.identify(src, engine: mkvmerge)
        let srtProbe = try Engine.identify(srt, engine: mkvmerge)
        let main = UUID(), sub = UUID()
        var tracks = probe.tracks.compactMap { t in t.kind.map { MediaTrack(probed: t, kind: $0, sourceID: main, isPrimary: true, fileDVProfile: nil, mp4HEVCConfiguration: { nil }, subtitleCharset: nil) } }
        tracks += srtProbe.tracks.compactMap { t in t.kind.map { MediaTrack(probed: t, kind: $0, sourceID: sub, isPrimary: false, fileDVProfile: nil, mp4HEVCConfiguration: { nil }, subtitleCharset: nil) } }
        for i in tracks.indices {
            tracks[i].enabled = true
            if tracks[i].codec == "AC-3" { tracks[i].name = "Surround 5.1"; tracks[i].isDefault = true }
            if tracks[i].codec == "AAC" { tracks[i].name = "Stereo"; tracks[i].isDefault = false; tracks[i].language = "ja" }
            if tracks[i].kind == .subtitles { tracks[i].name = "简体中文"; tracks[i].language = "zh-Hans" }
        }
        let sources = [MediaSource(id: main, url: src, container: "Matroska", byteSize: 1), MediaSource(id: sub, url: srt, container: "SRT", byteSize: 1)]
        let plan = ExportPlan(sources: sources, tracks: tracks)
        let out = dir.appendingPathComponent("输出 film.mp4")
        let witness = ProgressSeen()
        let note = try Engine.exportMP4(plan: plan, output: out, mkvmerge: mkvmerge, ffmpeg: ffmpeg, job: RunningJob()) { _ in witness.mark() }
        let result = try Engine.identify(out, engine: mkvmerge)
        let kinds = result.tracks.compactMap(\.kind)
        let audio = result.tracks.filter { $0.kind == .audio }
        c.check(kinds == [.video, .audio, .audio, .subtitles] && audio.map(\.codec) == ["AC-3", "AAC"], "MP4 export: video, default AC-3 first, AAC, subtitle; DTS left out")
        c.check(audio.map { $0.properties.language ?? "" } == ["eng", "jpn"] && result.tracks.last?.codec == "Timed Text", "MP4 export: languages kept, SRT as timed text")
        c.check(note?.contains("DTS") == true && witness.seen, "MP4 export: a note names the DTS track, progress was reported")
        let bytes = Engine.fileEnds(out)
        let moov = bytes.range(of: Data("moov".utf8))?.lowerBound ?? .max, mdat = bytes.range(of: Data("mdat".utf8))?.lowerBound ?? 0
        c.check(bytes.range(of: Data("hvc1".utf8)) != nil && moov < mdat, "MP4 export: hvc1 and index first")
        func md5(_ url: URL, _ map: String, decode: Bool = false) throws -> String {
            String(decoding: try run(generator, ["-nostdin", "-v", "error", "-i", url.path, "-map", map] + (decode ? [] : ["-c", "copy"]) + ["-f", "md5", "-"]), as: UTF8.self)
        }
        // Audio packets are compared as they are. mkvmerge adds the HEVC parameter sets to the first keyframe (as in
        // Mux), so the video is compared frame by frame after decoding: every picture must be identical.
        c.check(try md5(src, "0:a:1") == md5(out, "0:a:0") && md5(src, "0:a:0") == md5(out, "0:a:1"), "MP4 export: audio packets are bit-identical to the source")
        c.check(try md5(src, "0:v:0", decode: true) == md5(out, "0:v:0", decode: true), "MP4 export: every video frame decodes identically to the source")
        c.check(!(try fm.contentsOfDirectory(atPath: dir.path)).contains { $0.contains("partial") }, "MP4 export: no temporary files left")
        do {
            _ = try Engine.exportMP4(plan: plan, output: out, mkvmerge: mkvmerge, ffmpeg: ffmpeg, job: RunningJob()) { _ in }
            c.check(false, "MP4 export refuses an existing output")
        } catch { c.check(!(error is CancellationError), "MP4 export refuses an existing output") }
        let cancelled = dir.appendingPathComponent("cancelled.mp4")
        let job = RunningJob()
        do {
            _ = try Engine.exportMP4(plan: plan, output: cancelled, mkvmerge: mkvmerge, ffmpeg: ffmpeg, job: job) { _ in job.cancel() }
            c.check(false, "MP4 export cancellation")
        } catch is CancellationError {
            let leftovers = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            c.check(!fm.fileExists(atPath: cancelled.path) && !leftovers.contains { $0.contains("partial") }, "MP4 export cancellation leaves nothing behind")
        }
    }
}
