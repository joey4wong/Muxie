// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

enum MuxError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}
struct Probe: Decodable {
    struct Container: Decodable {
        struct Properties: Decodable { var duration: Int64? }
        var recognized: Bool; var supported: Bool; var type: String?; var properties: Properties?
    }
    struct Track: Decodable {
        struct Properties: Decodable {
            var track_name: String?; var language: String?; var language_ietf: String?
            var default_track: Bool?; var forced_track: Bool?
            var pixel_dimensions: String?; var audio_channels: Int?; var audio_sampling_frequency: Double?
            var codec_private_data: String?; var minimum_timestamp: Int64?
            var color_primaries: Int?; var color_transfer_characteristics: Int?; var max_content_light: Int?
            var max_luminance: Double?
            /// MPEG program stream ids (DVD VOB): 0xBD private stream 1 with a sub-stream id, 0xC0+ MPEG audio, 0xE0 video.
            var stream_id: Int?; var sub_stream_id: Int?
        }
        var id: Int; var type: String; var codec: String; var properties: Properties
        /// The track type Muxie handles, or nil for buttons, data and other tracks it leaves alone.
        var kind: TrackKind? { TrackKind(rawValue: type) }
        var pixelWidth: Int? { properties.pixel_dimensions.flatMap { Int($0.split(separator: "x").first ?? "") } }
        var pixelHeight: Int? { properties.pixel_dimensions.flatMap { Int($0.split(separator: "x").last ?? "") } }
    }
    var container: Container; var tracks: [Track]; var errors: [String]?
}
enum LanguageTag {
    /// ISO 639-2/B codes that `Locale.LanguageCode` does not map to two letters.
    private static let bibliographic = ["chi": "zh", "ger": "de", "fre": "fr", "dut": "nl", "cze": "cs", "gre": "el", "per": "fa", "rum": "ro", "slo": "sk", "ice": "is", "mac": "mk", "may": "ms", "bur": "my", "alb": "sq", "arm": "hy", "baq": "eu", "geo": "ka", "tib": "bo", "wel": "cy", "mao": "mi"]
    /// Two-letter primary language, or nil for an empty or undetermined tag.
    static func base(_ code: String?) -> String? {
        guard let code else { return nil }
        let primary = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? ""
        if primary.isEmpty || ["und", "mul", "zxx", "mis"].contains(primary) { return nil }
        if let mapped = bibliographic[primary] { return mapped }
        if primary.count == 3, let alpha2 = Locale.LanguageCode(primary).identifier(.alpha2) { return alpha2 }
        return primary
    }
    static func matches(wanted: String, ietf: String?, legacy: String?) -> Bool {
        guard let wantedBase = base(wanted) else { return true }
        return (base(ietf) ?? base(legacy)) == wantedBase
    }
}
struct MediaTrack: Identifiable, Equatable, Sendable, Codable {
    var id = UUID(); var sourceID: UUID; var trackID: Int; var kind: TrackKind; var codec: String
    var name: String; var language: String; var isDefault: Bool; var isForced: Bool; var enabled: Bool
    var detail: String
    var audioChannels: Int? = nil
    var isAAC: Bool? = nil
    var pixelHeight: Int? = nil
    var pixelWidth: Int? = nil
    var codecPrivateHex: String? = nil
    var colorTransfer: Int? = nil
    var hdrBadge: HDRBadge? = nil
    /// Dolby Vision profile from the source container (nil when the video has no Dolby Vision).
    var dolbyVisionProfile: Int? = nil
    /// Character set of a text subtitle file that is not UTF-8 (passed to mkvmerge as --sub-charset).
    var subtitleCharset: String? = nil
    var delayMs: Int = 0
    var syncDriftNumerator: Int?
    var syncDriftDenominator: Int?
    var syncBadge: String? { delayMs == 0 && syncDriftNumerator == nil ? nil : "Sync" }
    var symbol: String { kind.symbol }
    var kindName: String { kind.label }
}
struct MediaSource: Identifiable, Equatable, Sendable, Codable {
    var id: UUID; var url: URL; var originURL: URL? = nil; var container: String; var byteSize: Int64
    /// Further files of the same source, appended after `url` (the extra clips of a Blu-ray main title).
    var appendedParts: [URL] = []
    /// The DVD main title of a disc image: read from the image at export time (see DVDExtract).
    var dvd: DVDTitlePlan? = nil
    var displayURL: URL { originURL ?? url }
}
struct ExportPlan: Sendable {
    var sources: [MediaSource]; var tracks: [MediaTrack]
    /// Chapters for the output (OGM text), from a DVD title's navigation data.
    var chapterFile: URL? = nil
    var orderedTracks: [MediaTrack] { sources.flatMap { source in tracks.filter { $0.sourceID == source.id && $0.enabled } } }
    func arguments(output: URL) -> [String] {
        buildArguments(output: output.path, includeChaptersFromPrimaryWhenEmpty: true)
    }

    func audioNeedsEncode(_ track: MediaTrack) -> Bool {
        guard track.kind == .audio else { return false }
        let channels = track.audioChannels ?? 2
        let aac = track.isAAC ?? track.codec.uppercased().contains("AAC")
        return !Engine.audioIsCopied(channels: channels, isAAC: aac)
    }

    /// MP4 carries text subtitles only; picture subtitles (Blu-ray PGS, DVD VobSub, DVB) cannot go into it.
    static func isPictureSubtitle(codec: String) -> Bool {
        let c = codec.uppercased()
        return c.contains("PGS") || c.contains("VOBSUB") || c.contains("DVB") || c.contains("HDMV") || c.contains("BITMAP")
    }

    /// The tracks of a Compress (MP4) output, in output order: the first checked video, then the checked audio with
    /// the default track first (MP4 players start with the first audio track), then the checked text subtitles.
    var compressTracks: [MediaTrack] {
        let ordered = orderedTracks
        let video = ordered.filter { $0.kind == .video }.prefix(1)
        let audio = ordered.filter { $0.kind == .audio }
        let audioOrdered = audio.filter(\.isDefault) + audio.filter { !$0.isDefault }
        let subtitles = ordered.filter { $0.kind == .subtitles && !Self.isPictureSubtitle(codec: $0.codec) }
        return Array(video) + audioOrdered + subtitles
    }
    var droppedPictureSubtitles: [MediaTrack] { orderedTracks.filter { $0.kind == .subtitles && Self.isPictureSubtitle(codec: $0.codec) } }

    /// The remux that feeds HandBrake: every track of `compressTracks` with its name, language, default flag and
    /// delay, plus the chapters of the first source (or the DVD chapter file).
    func handbrakeInputArguments(output: URL) -> [String] { stagingArguments(output: output, wanted: compressTracks) }

    /// An MKV holding exactly `wanted`, in that order, with Muxie's names, languages, flags and delays, plus the
    /// chapters of the first source (or the DVD chapter file). Compress and MP4 start from it.
    func stagingArguments(output: URL, wanted: [MediaTrack], uncompressed: Bool = false) -> [String] {
        var args = ["--ui-language", "en_US", "--gui-mode", "-o", output.path]
        if let chapterFile { args += ["--chapters", chapterFile.path] }
        var fileIndex = 0
        var order: [(Int, String)] = []
        for source in sources {
            let keep = wanted.filter { $0.sourceID == source.id }
            let isPrimary = source.id == sources.first?.id
            guard !keep.isEmpty || isPrimary else { continue }
            for (kind, select, none) in [(TrackKind.video, "--video-tracks", "--no-video"), (TrackKind.audio, "--audio-tracks", "--no-audio"), (TrackKind.subtitles, "--subtitle-tracks", "--no-subtitles")] {
                let ids = keep.filter { $0.kind == kind }.map { String($0.trackID) }
                if ids.isEmpty { args.append(none) } else { args += [select, ids.joined(separator: ",")] }
            }
            if !isPrimary || chapterFile != nil { args.append("--no-chapters") }
            args += ["--no-global-tags", "--no-attachments"]
            for track in keep {
                appendTrackMetadata(&args, track: track, trackID: track.trackID)
                appendSync(&args, track: track)
                // A reader without zlib (Muxie's FFmpeg) must be able to read every frame.
                if uncompressed { args += ["--compression", "\(track.trackID):none"] }
                order.append((wanted.firstIndex(of: track) ?? 0, "\(fileIndex):\(track.trackID)"))
            }
            args.append(source.url.path)
            for part in source.appendedParts { args += ["+", part.path] }
            fileIndex += 1
        }
        let sorted = order.sorted { $0.0 < $1.0 }.map(\.1)
        if !sorted.isEmpty { args += ["--track-order", sorted.joined(separator: ",")] }
        return args
    }

    private func buildArguments(output: String, includeChaptersFromPrimaryWhenEmpty: Bool) -> [String] {
        var args = ["--ui-language", "en_US", "--gui-mode", "-o", output]
        if let chapterFile { args += ["--chapters", chapterFile.path] }
        var order: [String] = []
        var fileIndex = 0
        for source in sources {
            let keep = tracks.filter { $0.sourceID == source.id && $0.enabled }
            guard !keep.isEmpty || (includeChaptersFromPrimaryWhenEmpty && source.id == sources.first?.id) else { continue }
            for (kind, select, none) in [(TrackKind.video, "--video-tracks", "--no-video"), (TrackKind.audio, "--audio-tracks", "--no-audio"), (TrackKind.subtitles, "--subtitle-tracks", "--no-subtitles")] {
                let ids = keep.filter { $0.kind == kind }.map { String($0.trackID) }
                if ids.isEmpty { args.append(none) } else { args += [select, ids.joined(separator: ",")] }
            }
            if source.id != sources.first?.id {
                args += ["--no-chapters", "--no-global-tags"]
                if !keep.contains(where: { $0.kind == .subtitles }) { args.append("--no-attachments") }
            }
            for track in keep {
                appendTrackMetadata(&args, track: track, trackID: track.trackID)
                appendSync(&args, track: track)
                order.append("\(fileIndex):\(track.trackID)")
            }
            args.append(source.url.path)
            for part in source.appendedParts { args += ["+", part.path] }
            fileIndex += 1
        }
        args += ["--track-order", order.joined(separator: ",")]
        return args
    }

    private func appendTrackMetadata(_ args: inout [String], track: MediaTrack, trackID: Int) {
        args += ["--track-name", "\(trackID):\(track.name)", "--language", "\(trackID):\(track.language.isEmpty ? "und" : track.language)", "--default-track-flag", "\(trackID):\(track.isDefault ? "yes" : "no")", "--forced-display-flag", "\(trackID):\(track.isForced ? "yes" : "no")"]
        if track.kind == .subtitles, let charset = track.subtitleCharset { args += ["--sub-charset", "\(trackID):\(charset)"] }
    }

    private func appendSync(_ args: inout [String], track: MediaTrack) {
        guard track.delayMs != 0 || (track.syncDriftNumerator != nil && track.syncDriftDenominator != nil) else { return }
        var token = "\(track.trackID):\(track.delayMs)"
        if let num = track.syncDriftNumerator, let den = track.syncDriftDenominator, den != 0 { token += ",\(num)/\(den)" }
        args += ["--sync", token]
    }
}
final class RunningJob: @unchecked Sendable {
    // Internal (not private): RunningJob.runHandBrake lives in Compress.swift and shares this state.
    let lock = NSLock(); var process: Process?; var wasCancelled = false; private var committed = false
    /// Pause stops the running tool (SIGSTOP); a tool launched while paused is stopped right after it starts.
    var isPaused = false
    func pause() { lock.lock(); defer { lock.unlock() }; isPaused = true; if let p = process, p.isRunning { kill(p.processIdentifier, SIGSTOP) } }
    func resume() { lock.lock(); defer { lock.unlock() }; isPaused = false; if let p = process, p.isRunning { kill(p.processIdentifier, SIGCONT) } }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        guard !committed else { return }
        wasCancelled = true
        if let p = process, p.isRunning {
            p.terminate()
            // A stopped process only sees SIGTERM once it continues.
            if isPaused { kill(p.processIdentifier, SIGCONT) }
        }
    }
    func commit(_ action: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        if wasCancelled { throw CancellationError() }
        try action(); committed = true
    }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return wasCancelled }
    var paused: Bool { lock.lock(); defer { lock.unlock() }; return isPaused }
    /// The fraction done in an mkvmerge `--gui-mode` progress line ("#GUI#progress 42%").
    static func mkvmergeProgress(_ line: String) -> Double? {
        guard let range = line.range(of: "#GUI#progress ") else { return nil }
        let token = line[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " %\r\n"))
        return Double(token).map { min(1, max(0, $0 / 100)) }
    }
    /// A tool process with standard input closed and English messages (Muxie parses some of them).
    static func makeProcess(engine: URL, arguments: [String]) -> Process {
        let p = Process(); p.executableURL = engine; p.arguments = arguments; p.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment; environment["LC_ALL"] = "en_US.UTF-8"; p.environment = environment
        return p
    }
    /// Starts a tool for this job. Serialized with cancellation so a cancelled job cannot launch later; a tool launched
    /// while paused is stopped right after it starts.
    func launch(_ p: Process) throws {
        lock.lock(); defer { lock.unlock() }
        if wasCancelled { throw CancellationError() }
        try p.run(); process = p
        if isPaused { kill(p.processIdentifier, SIGSTOP) }
    }
    /// Waits for the tool to exit and returns its status; throws CancellationError if the job was cancelled meanwhile.
    func finish(_ p: Process) throws -> Int32 {
        p.waitUntilExit()
        lock.lock(); process = nil; let cancelled = wasCancelled; lock.unlock()
        if cancelled { throw CancellationError() }
        return p.terminationStatus
    }
    /// Reads a pipe until the tool closes it, handing over each chunk as it arrives.
    static func drain(_ pipe: Pipe, _ body: (Data) -> Void) {
        while true {
            let data = pipe.fileHandleForReading.availableData
            if data.isEmpty { return }
            body(data)
        }
    }
    func run(engine: URL, arguments: [String], progress: @escaping @Sendable (JobProgress) -> Void = { _ in }) throws -> (Int32, Data) {
        let p = Self.makeProcess(engine: engine, arguments: arguments)
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try launch(p)
        let mkvMergeStarted = Date()
        // Read as bytes (see ProgressLineScanner): only the newest "#GUI#progress" line of each chunk is decoded.
        var all = Data()
        var scanner = ProgressLineScanner(marker: "#GUI#progress ")
        func report(_ line: String, final: Bool) {
            guard let value = Self.mkvmergeProgress(line) else { return }
            var update = JobProgress.fraction(value)
            if !final {
                update.phase = .mux
                if value >= 0.02 { update.etaSeconds = Date().timeIntervalSince(mkvMergeStarted) * (1 - value) / value }
            }
            progress(update)
        }
        Self.drain(pipe) { data in
            all.append(data)
            if let line = scanner.feed(data) { report(line, final: false) }
        }
        if let line = scanner.finish() { report(line, final: true) }
        return (try finish(p), all)
    }
}
enum Engine {
    /// Where a tool is looked for: `MUXIE_BIN_DIR`, then the app's bundled copy, then `fallbacks` (installed copies
    /// that developer builds can use; releases bundle their own).
    static func candidates(_ tool: String, fallbacks: [String] = []) -> [URL] {
        var paths: [String] = []
        if let root = ProcessInfo.processInfo.environment["MUXIE_BIN_DIR"] { paths.append((root as NSString).appendingPathComponent(tool)) }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("bin/\(tool)").path { paths.append(bundled) }
        return (paths + fallbacks).map { URL(fileURLWithPath: $0) }
    }
    /// The first executable copy of a tool (see `candidates`), or nil.
    static func locate(_ tool: String, fallbacks: [String] = []) -> URL? {
        candidates(tool, fallbacks: fallbacks).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    static let executable = locate("mkvmerge", fallbacks: ["/Applications/MKVToolNix.app/Contents/MacOS/mkvmerge", NSHomeDirectory() + "/Applications/MKVToolNix.app/Contents/MacOS/mkvmerge", "/opt/homebrew/bin/mkvmerge", "/usr/local/bin/mkvmerge"])
    /// A temporary file next to the output, named so that leftovers are found and removed (see TempFileRegistry).
    static func stagingURL(for output: URL, label: String = "", tag: String, extension ext: String) -> URL {
        let base = output.deletingPathExtension().lastPathComponent
        return output.deletingLastPathComponent().appendingPathComponent("Muxie temp - \(base) (\(label.isEmpty ? "" : label + " ")\(tag)).partial.\(ext)")
    }
    static func identify(_ url: URL, engine: URL, job: RunningJob = RunningJob()) throws -> Probe {
        let result = try job.run(engine: engine, arguments: ["--ui-language", "en_US", "-J", url.path])
        guard result.0 <= 1 else { throw MuxError.message(L10n.format("Cannot read %@:", url.lastPathComponent) + "\n" + String(decoding: result.1, as: UTF8.self)) }
        let probe = try JSONDecoder().decode(Probe.self, from: result.1)
        guard probe.container.recognized && probe.container.supported else { throw MuxError.message(L10n.format("Unsupported file: %@", url.lastPathComponent)) }
        return probe
    }
    /// Checks shared by every export: the output is new, is not one of the sources, and its disk has room.
    static func checkOutput(_ output: URL, mode: ExportMode, plan: ExportPlan, compressTarget: Int64? = nil) throws {
        let target = output.standardizedFileURL.resolvingSymlinksInPath()
        guard !plan.sources.contains(where: { $0.url.standardizedFileURL.resolvingSymlinksInPath() == target }) else {
            throw MuxError.message(L10n.string("The output cannot be a source file. Choose a different name."))
        }
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw MuxError.message(L10n.string("The output already exists. Choose a different name."))
        }
        try ExportSpace.verifySpace(mode: mode, plan: plan, destination: output.deletingLastPathComponent(), compressTarget: compressTarget)
    }
    /// Whether an output track (as mkvmerge reads it back) carries what the plan asked for.
    static func outputTrackMatches(_ actual: Probe.Track, _ wanted: MediaTrack) -> Bool {
        let p = actual.properties
        return actual.kind == wanted.kind
            && actual.codec == wanted.codec
            && (p.track_name ?? "") == wanted.name
            && (p.default_track ?? false) == wanted.isDefault
            && (p.forced_track ?? false) == wanted.isForced
    }
    /// Reads back an output's tracks against the plan, in order: the count, each track's kind plus whatever `matches`
    /// adds, and the language (of video tracks too only when `checkVideoLanguage`). Throws on the first difference.
    static func verifyTracks(_ actual: [Probe.Track], expected: [MediaTrack], checkVideoLanguage: Bool, matches: (Probe.Track, MediaTrack) -> Bool = { _, _ in true }) throws {
        guard actual.count == expected.count else { throw MuxError.message(L10n.string("Output track count verification failed. No output was saved.")) }
        for (track, wanted) in zip(actual, expected) {
            guard track.kind == wanted.kind, matches(track, wanted) else {
                throw MuxError.message(L10n.string("Output track verification failed. No output was saved."))
            }
            guard (!checkVideoLanguage && wanted.kind == .video) || LanguageTag.matches(wanted: wanted.language, ietf: track.properties.language_ietf, legacy: track.properties.language) else {
                throw MuxError.message(L10n.string("Output track language verification failed. No output was saved."))
            }
        }
    }
    static func export(plan: ExportPlan, output: URL, engine: URL, job: RunningJob, progress: @escaping @Sendable (JobProgress) -> Void) throws -> String? {
        let fm = FileManager.default
        try checkOutput(output, mode: .mux, plan: plan)
        let destination = output.deletingLastPathComponent()
        // A DVD title is first copied out of the disc image (about the first half of the work).
        let hasDisc = plan.sources.contains { $0.dvd != nil }
        let discShare = hasDisc ? 0.45 : 0
        let discStarted = Date()
        let (plan, discFolder, discNote) = try DVDExtract.materialize(plan: plan, destination: destination, base: output.deletingPathExtension().lastPathComponent, job: job) { value in
            var update = JobProgress.fraction(value * discShare)
            update.phase = .prepare
            if value >= 0.02 { update.etaSeconds = Date().timeIntervalSince(discStarted) * (1 - value) / value * 2 }
            progress(update)
        }
        defer { discFolder.map(TempFileRegistry.discard) }
        let staging = stagingURL(for: output, tag: String(UUID().uuidString.prefix(6)), extension: "mkv")
        TempFileRegistry.register(staging)
        defer { TempFileRegistry.discard(staging) }
        let result = try job.run(engine: engine, arguments: plan.arguments(output: staging)) { progress($0.scaled(discShare, 1)) }
        guard result.0 <= 1 else { throw MuxError.message(String(decoding: result.1, as: UTF8.self)) }
        if job.cancelled { throw CancellationError() }
        let probe = try identify(staging, engine: engine, job: job)
        try verifyTracks(probe.tracks, expected: plan.orderedTracks, checkVideoLanguage: true, matches: outputTrackMatches)
        if job.cancelled { throw CancellationError() }
        try job.commit { try fm.moveItem(at: staging, to: output) }
        let notes = [discNote, result.0 == 1 ? String(decoding: result.1, as: UTF8.self) : nil].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }
}
