// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Lossless MP4: the chosen tracks are copied into an MP4 without re-encoding, so it plays natively on iPhone, iPad,
/// Apple TV, QuickTime and in browsers. mkvmerge first writes an MKV with exactly those tracks (names, languages, flags,
/// delays, chapters), then Muxie's own FFmpeg copies its packets into the MP4. Only text subtitles change form
/// (SRT/ASS/WebVTT become MP4 timed text); every video and audio packet is kept bit for bit.
enum MP4Remux {
    /// Video that MP4 carries and Apple devices play: H.264, HEVC (written as hvc1) and AV1.
    static func videoSupported(codec: String) -> Bool {
        CodecName.isHEVC(codec) || CodecName.isAVC(codec) || CodecName.isAV1(codec)
    }

    /// Audio that MP4 carries and Apple devices play. DTS, TrueHD, PCM, Opus, Vorbis and MP2 are left out.
    static func audioSupported(codec: String) -> Bool {
        let c = codec.uppercased()
        if c.contains("TRUEHD") || c.contains("MLP") || c.contains("DTS") { return false }
        return c.contains("AAC") || c.contains("AC-3") || c.contains("AC3") || c == "MP3" || c.contains("LAYER III")
            || c.contains("ALAC") || c.contains("FLAC")
    }

    /// Text subtitles that become MP4 timed text (tx3g). Picture subtitles (PGS, VobSub, DVB) cannot go into MP4.
    static func subtitleSupported(codec: String) -> Bool {
        let c = codec.uppercased()
        return c.contains("SUBRIP") || c.contains("SRT") || c.contains("SUBSTATIONALPHA") || c.contains("SSA") || c.contains("ASS")
            || c.contains("WEBVTT") || c.contains("TIMED TEXT")
    }

    static func supports(_ track: MediaTrack) -> Bool {
        switch track.kind {
        case .video: return videoSupported(codec: track.codec)
        case .audio: return audioSupported(codec: track.codec)
        case .subtitles: return subtitleSupported(codec: track.codec)
        }
    }

    /// Arguments for FFmpeg: copy every stream of the staging MKV (already in output order), text subtitles to timed
    /// text, chapters kept, HEVC tagged hvc1 for Apple players, index first so playback can start before a download ends.
    static func ffmpegArguments(input: URL, output: URL, tracks: [MediaTrack]) -> [String] {
        var args = ["-nostdin", "-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1",
                    "-i", input.path,
                    "-map", "0", "-map_chapters", "0",
                    "-c", "copy", "-c:s", "mov_text"]
        if tracks.first(where: { $0.kind == .video }).map({ CodecName.isHEVC($0.codec) }) == true { args += ["-tag:v", "hvc1"] }
        for (index, track) in tracks.enumerated() {
            // Names go into the track's udta name and its handler name; players read one or the other.
            if !track.name.isEmpty {
                args += ["-metadata:s:\(index)", "title=\(track.name)", "-metadata:s:\(index)", "handler_name=\(track.name)"]
            }
            var disposition: [String] = []
            if track.isDefault { disposition.append("default") }
            if track.isForced && track.kind == .subtitles { disposition.append("forced") }
            args += ["-disposition:\(index)", disposition.isEmpty ? "0" : disposition.joined(separator: "+")]
        }
        // "unofficial" lets FFmpeg write the Dolby Vision configuration box (dvcC/dvvC).
        args += ["-strict", "unofficial", "-movflags", "+faststart", "-f", "mp4", output.path]
        return args
    }

    /// Microseconds of output written, from an FFmpeg `-progress` line ("out_time_us=12345678").
    static func progressMicroseconds(_ line: String) -> Int64? {
        guard let range = line.range(of: "out_time_us=") else { return nil }
        return Int64(line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension ExportPlan {
    /// The tracks of an MP4 export, in output order: the first checked video, then the checked audio MP4 can carry
    /// with the default track first (MP4 players start with the first audio track), then the checked text subtitles.
    var mp4Tracks: [MediaTrack] {
        let ordered = orderedTracks.filter(MP4Remux.supports)
        let video = ordered.filter { $0.kind == .video }.prefix(1)
        let audio = ordered.filter { $0.kind == .audio }
        let subtitles = ordered.filter { $0.kind == .subtitles }
        return Array(video) + audio.filter(\.isDefault) + audio.filter { !$0.isDefault } + subtitles
    }
    /// Checked tracks an MP4 cannot take (shown as a note after the export).
    var mp4LeftOut: [MediaTrack] {
        let kept = Set(mp4Tracks.map(\.id))
        return orderedTracks.filter { !kept.contains($0.id) }
    }
}

extension Engine {
    static var ffmpegCandidates: [URL] {
        var paths: [String] = []
        if let root = ProcessInfo.processInfo.environment["MUXIE_BIN_DIR"] { paths.append((root as NSString).appendingPathComponent("ffmpeg")) }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("bin/ffmpeg").path { paths.append(bundled) }
        return paths.map { URL(fileURLWithPath: $0) }
    }
    static let ffmpegExecutable: URL? = ffmpegCandidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }

    /// The note for checked tracks that an MP4 cannot hold.
    static func mp4LeftOutNote(_ tracks: [MediaTrack]) -> String? {
        guard !tracks.isEmpty else { return nil }
        let list = tracks.map { "\($0.kindName) (\($0.codec))" }.joined(separator: ", ")
        return L10n.format("Left out because MP4 cannot carry them: %@. Use Mux to keep every track in an MKV, or Compress to convert the audio to AAC.", list)
    }

    static func exportMP4(plan: ExportPlan, output: URL, mkvmerge: URL, ffmpeg: URL, job: RunningJob, progress: @escaping @Sendable (JobProgress) -> Void) throws -> String? {
        let fm = FileManager.default
        try checkOutput(output, mode: .mp4, plan: plan)
        let destination = output.deletingLastPathComponent()
        let base = output.deletingPathExtension().lastPathComponent
        let tag = String(UUID().uuidString.prefix(6))
        // A DVD title is first copied out of the disc image.
        let discShare = plan.sources.contains { $0.dvd != nil } ? 0.30 : 0
        let (plan, discFolder, discNote) = try DVDExtract.materialize(plan: plan, destination: destination, base: base, job: job) { value in
            var update = JobProgress.fraction(value * discShare)
            update.phase = .prepare
            progress(update)
        }
        defer {
            if let discFolder {
                TempFileRegistry.unregister(discFolder)
                try? fm.removeItem(at: discFolder)
            }
        }
        let wanted = plan.mp4Tracks
        guard let video = wanted.first, video.kind == .video else {
            throw MuxError.message(L10n.string("MP4 needs a checked H.264, HEVC or AV1 video track."))
        }
        let remuxStaging = destination.appendingPathComponent("Muxie temp - \(base) (remux \(tag)).partial.mkv")
        let mp4Staging = destination.appendingPathComponent("Muxie temp - \(base) (mp4 \(tag)).partial.mp4")
        for url in [remuxStaging, mp4Staging] { TempFileRegistry.register(url) }
        defer {
            for url in [remuxStaging, mp4Staging] {
                TempFileRegistry.unregister(url)
                try? fm.removeItem(at: url)
            }
        }
        // Half of the remaining work is the MKV remux, half the copy into MP4 (both just move bytes).
        let remuxEnd = discShare + (1 - discShare) * 0.5
        let remuxResult = try job.run(engine: mkvmerge, arguments: plan.stagingArguments(output: remuxStaging, wanted: wanted, uncompressed: true)) { update in
            var scaled = update
            scaled.value = discShare + update.value * (remuxEnd - discShare)
            scaled.phase = .prepare
            scaled.etaSeconds = nil
            progress(scaled)
        }
        guard remuxResult.0 <= 1 else { throw MuxError.message(String(decoding: remuxResult.1, as: UTF8.self)) }
        if job.cancelled { throw CancellationError() }
        let staged = try identify(remuxStaging, engine: mkvmerge, job: job)
        let durationNs = staged.container.properties?.duration ?? 0
        let result = try job.runFFmpeg(engine: ffmpeg, arguments: MP4Remux.ffmpegArguments(input: remuxStaging, output: mp4Staging, tracks: wanted), durationNs: durationNs) { update in
            var scaled = update
            scaled.value = remuxEnd + update.value * (1 - remuxEnd)
            scaled.phase = .finalize
            progress(scaled)
        }
        guard result.0 == 0, fm.fileExists(atPath: mp4Staging.path) else {
            let tail = result.1.components(separatedBy: .newlines).suffix(8).joined(separator: "\n")
            throw MuxError.message(L10n.string("FFmpeg could not write the MP4.") + "\n" + tail)
        }
        if job.cancelled { throw CancellationError() }
        let notes = try verifyMP4(output: mp4Staging, wanted: wanted, staged: staged, engine: mkvmerge, job: job)
        if job.cancelled { throw CancellationError() }
        try job.commit { try fm.moveItem(at: mp4Staging, to: output) }
        let all = [discNote, mp4LeftOutNote(plan.mp4LeftOut)].compactMap { $0 } + notes
        return all.isEmpty ? nil : all.joined(separator: "\n\n")
    }

    /// Reads the MP4 back: every planned track is there, in order, with the same codec and language. A name or flag that
    /// MP4 stores differently only adds a note: the streams themselves are what matter.
    static func verifyMP4(output: URL, wanted: [MediaTrack], staged: Probe, engine: URL, job: RunningJob) throws -> [String] {
        let probe = try identify(output, engine: engine, job: job)
        let container = (probe.container.type ?? "").uppercased()
        guard container.contains("MP4") || container.contains("QUICKTIME") else {
            throw MuxError.message(L10n.string("The output is not an MP4. No output was saved."))
        }
        let tracks = probe.tracks.filter { $0.kind != nil }
        guard tracks.count == wanted.count else {
            throw MuxError.message(L10n.string("Output track count verification failed. No output was saved."))
        }
        var notes: [String] = []
        for (index, pair) in zip(tracks, wanted).enumerated() {
            let (actual, want) = pair
            let codecOK: Bool
            switch want.kind {
            case .video: codecOK = CodecName.isHEVC(actual.codec) == CodecName.isHEVC(want.codec) && CodecName.isAVC(actual.codec) == CodecName.isAVC(want.codec)
            case .audio: codecOK = actual.codec.uppercased() == want.codec.uppercased() || (CodecName.isAAC(actual.codec) && CodecName.isAAC(want.codec))
            case .subtitles: codecOK = true
            }
            guard actual.kind == want.kind, codecOK else {
                throw MuxError.message(L10n.string("Output track verification failed. No output was saved."))
            }
            guard want.kind == .video || LanguageTag.matches(wanted: want.language, ietf: actual.properties.language_ietf, legacy: actual.properties.language) else {
                throw MuxError.message(L10n.string("Output track language verification failed. No output was saved."))
            }
            if let actualName = actual.properties.track_name, !want.name.isEmpty, actualName != want.name {
                notes.append(L10n.format("Output track %lld is named \"%@\" instead of \"%@\" in the MP4. The track itself is unchanged.", index + 1, actualName, want.name))
            }
        }
        if let videoTrack = wanted.first(where: { $0.kind == .video }), let profile = videoTrack.dolbyVisionProfile,
           VideoHDR.dolbyVisionProfile(fileURL: output) == nil {
            if profile == 5 {
                notes.append(L10n.string("Dolby Vision Profile 5 was not kept, so the colours in this file will be wrong. Use Mux for this video."))
            } else {
                notes.append(L10n.format("The Dolby Vision (Profile %lld) configuration was not written to the MP4. Players show the HDR10 or SDR base layer.", profile))
            }
        }
        if wanted.contains(where: { $0.kind == .subtitles && !$0.codec.uppercased().contains("SUBRIP") && !$0.codec.uppercased().contains("SRT") && !$0.codec.uppercased().contains("TIMED TEXT") }) {
            notes.append(L10n.string("ASS and WebVTT subtitles were converted to MP4 timed text; their styling was not kept."))
        }
        return notes
    }
}

extension RunningJob {
    /// Runs FFmpeg with `-progress pipe:1`: progress on standard output, messages on standard error (kept for errors).
    func runFFmpeg(engine: URL, arguments: [String], durationNs: Int64, progress: @escaping @Sendable (JobProgress) -> Void) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = engine
        p.arguments = arguments
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        lock.lock()
        if wasCancelled { lock.unlock(); throw CancellationError() }
        do { try p.run(); process = p; if isPaused { kill(p.processIdentifier, SIGSTOP) }; lock.unlock() } catch { lock.unlock(); throw error }
        let log = LogTailBuffer()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            while true {
                let data = errPipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                log.append(data)
            }
            readGroup.leave()
        }
        let started = Date()
        var scanner = ProgressLineScanner(marker: "out_time_us=")
        func report(_ line: String) {
            guard durationNs > 0, let us = MP4Remux.progressMicroseconds(line) else { return }
            let value = min(1, max(0, Double(us) * 1000 / Double(durationNs)))
            var update = JobProgress.fraction(value)
            if value >= 0.02 { update.etaSeconds = Date().timeIntervalSince(started) * (1 - value) / value }
            progress(update)
        }
        while true {
            let data = outPipe.fileHandleForReading.availableData
            if data.isEmpty { break }
            if let line = scanner.feed(data) { report(line) }
        }
        if let line = scanner.finish() { report(line) }
        p.waitUntilExit()
        readGroup.wait()
        lock.lock()
        process = nil
        let cancelled = wasCancelled
        lock.unlock()
        if cancelled { throw CancellationError() }
        return (p.terminationStatus, log.text)
    }
}
