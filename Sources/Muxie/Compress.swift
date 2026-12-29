// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Which H.265 encoder Compress uses. Chosen with the toolbar bolt toggle; the default is x265 (software).
enum CompressEncoder: String, CaseIterable, Identifiable, Codable, Sendable {
    case hardware, software
    var id: String { rawValue }
    static let defaultsKey = "compressEncoder"
    static var current: CompressEncoder {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(CompressEncoder.init(rawValue:)) ?? .software }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
    var label: String { self == .hardware ? "Hardware (Apple VideoToolbox)" : "Software (x265)" }
    var technology: String { self == .hardware ? "H.265 hardware acceleration (Apple)" : "x265 software encoding" }
    var handbrakeEncoder: String { self == .hardware ? "vt_h265_10bit" : "x265_10bit" }
}

enum CompressProfile {
    case hd, qhd, uhd
    /// Wide films have fewer lines than their class (3840 × 1392, 2560 × 1072), so the width counts too.
    /// Above 1080 lines an unknown width counts as 4K, which never scales the picture down.
    init(height: Int, width: Int? = nil) {
        if height <= 1080, (width ?? 0) <= CompressProfile.hd.maxWidth { self = .hd }
        else if height <= 1440, let width, width <= CompressProfile.qhd.maxWidth { self = .qhd }
        else { self = .uhd }
    }
    /// HandBrake VideoToolbox quality (0–100, higher is better); tuned by the owner after real-file tests.
    /// 1440p sits between the two tuned values.
    var quality: Int { switch self { case .hd: return 65; case .qhd: return 63; case .uhd: return 60 } }
    /// x265 constant quality (RF, lower is better).
    var rf: Int { switch self { case .hd: return 21; case .qhd: return 22; case .uhd: return 23 } }
    /// 2048 and 4096 keep DCI 2K (2048 × 1080) and DCI 4K (4096 × 2160) at their own size.
    var maxWidth: Int { switch self { case .hd: return 2048; case .qhd: return 2560; case .uhd: return 4096 } }
    var maxHeight: Int { switch self { case .hd: return 1080; case .qhd: return 1440; case .uhd: return 2160 } }
}

enum CompressSettings {
    static let x265Preset = "medium"
    // No tune: HandBrake's "None" means the option is omitted. Passing the word "none" makes x265 reject the preset.
    static let x265ExtraOptions = "aq-mode=3:no-sao=1"
    /// The VideoToolbox encoder offers `speed` and `quality`; quality is the better picture per bit.
    static let encoderPreset = "quality"
    /// Included when HandBrake lists main10 for vt_h265_10bit (`HandBrakeCLI --encoder-profile-list vt_h265_10bit`).
    static let encoderProfile = "main10"
    /// HandBrake av_aac is treated as unable to carry 7.1; sources above 6 channels encode as 5.1 (owner to verify 7point1 on HandBrake 1.11.2).
    static let maxAACChannels = 6

    static func audioBitrateKbps(channelCount: Int) -> Int {
        switch channelCount {
        case 1: return 96
        case 2: return 192
        default: return 384   // 3 to 6 channels; 7.1 sources are encoded as 5.1 and use the same rate
        }
    }

    static func encodedChannelCount(sourceChannels: Int) -> Int {
        min(max(sourceChannels, 1), maxAACChannels)
    }

    /// Whether an output track's channel count is right for its source. HandBrake has no 3.0, 4.0 or 5.0 AAC layout: it
    /// writes those as 5.1, and 2.1 as stereo. A copied track keeps its channels.
    static func acceptsOutputChannels(_ output: Int, sourceChannels: Int, copied: Bool) -> Bool {
        if !copied && (3...5).contains(sourceChannels) { return output == 2 || output == maxAACChannels }
        return output == encodedChannelCount(sourceChannels: sourceChannels)
    }

    /// The name of an output audio track: the chosen name, or its channel layout when it has none.
    /// Without a name HandBrake writes "Stereo", even on a 5.1 track.
    static func audioName(_ name: String, sourceChannels: Int) -> String {
        guard name.isEmpty else { return name }
        let channels = encodedChannelCount(sourceChannels: sourceChannels)
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        default: return "Surround"   // 3 to 5 channels: the output layout depends on the source's (see acceptsOutputChannels)
        }
    }

    static func handbrakeMixdown(sourceChannels: Int) -> String {
        if sourceChannels > maxAACChannels { return "5point1" }
        let channels = encodedChannelCount(sourceChannels: sourceChannels)
        switch channels {
        case 1: return "mono"
        case 2: return "stereo"
        default: return "none"
        }
    }
}

enum CompressRateMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard, quality, targetSize
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "Standard"
        case .quality: return "Quality"
        case .targetSize: return "Target Size"
        }
    }
}

/// How Compress sets the video rate. Standard uses the tuned per-resolution defaults of `CompressProfile`.
struct CompressQuality: Codable, Equatable, Sendable {
    var mode: CompressRateMode = .standard
    /// x265 RF chosen in Quality mode; nil means the profile default.
    var x265RF: Int? = nil
    /// VideoToolbox quality chosen in Quality mode; nil means the profile default.
    var vtQuality: Int? = nil
    var targetGB: Double = 4

    static let x265RFRange = 14...30
    static let vtQualityRange = 40...80
    static let targetGBRange = 0.5...200.0
    static let minimumVideoKbps = 300

    var targetBytes: Int64 { Int64((targetGB * 1_000_000_000).rounded()) }

    func value(for encoder: CompressEncoder, profile: CompressProfile) -> Int {
        switch (mode, encoder) {
        case (.quality, .software): return x265RF.map { min(max($0, Self.x265RFRange.lowerBound), Self.x265RFRange.upperBound) } ?? profile.rf
        case (.quality, .hardware): return vtQuality.map { min(max($0, Self.vtQualityRange.lowerBound), Self.vtQualityRange.upperBound) } ?? profile.quality
        default: return encoder == .software ? profile.rf : profile.quality
        }
    }

    func summary(encoder: CompressEncoder) -> String? {
        switch mode {
        case .standard: return nil
        case .quality:
            if encoder == .software { return x265RF.map { "RF \($0)" } }
            return vtQuality.map { "Quality \($0)" }
        case .targetSize: return String(format: "Target %.1f GB", targetGB)
        }
    }
}

extension Engine {
    static let handbrakeExecutable = locate("HandBrakeCLI", fallbacks: ["/usr/local/bin/HandBrakeCLI", "/opt/homebrew/bin/HandBrakeCLI"])

    /// Luma bit depth from an HEVCDecoderConfigurationRecord given as hex (as mkvmerge prints it), or nil if it cannot be read.
    static func hevcBitDepth(fromCodecPrivate hex: String?) -> Int? {
        guard let hex else { return nil }
        let chars = Array(hex)
        var bytes: [UInt8] = []
        var i = 0
        while i + 1 < chars.count, bytes.count < 19 {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            bytes.append(byte); i += 2
        }
        guard bytes.count >= 19, bytes[0] == 1 else { return nil }
        return Int(bytes[17] & 7) + 8
    }

    /// The first and last 16 MB of a file: an MP4 index (moov) sits at one end.
    static func fileEnds(_ url: URL, window: Int = 16 << 20) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        var data = (try? handle.read(upToCount: window)) ?? Data()
        if let size = try? handle.seekToEnd(), size > UInt64(window) {
            try? handle.seek(toOffset: max(UInt64(window), size - UInt64(window)))
            data.append((try? handle.readToEnd()) ?? Data())
        }
        return data
    }

    /// The HEVC decoder configuration record of an MP4 (its `hvcC` box) as hex, the form mkvmerge prints for MKV.
    /// mkvmerge reports no codec private data for MP4, so Muxie reads the box itself.
    static func mp4HEVCConfigurationHex(fileURL: URL) -> String? { mp4HEVCConfigurationHex(in: fileEnds(fileURL)) }

    /// `mp4HEVCConfigurationHex(fileURL:)` on bytes already read with `fileEnds`.
    static func mp4HEVCConfigurationHex(in data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            let b = raw.bindMemory(to: UInt8.self)
            let tag = Data("hvcC".utf8)
            var from = data.startIndex
            while let r = data.range(of: tag, in: from..<data.endIndex) {
                from = r.lowerBound + 1
                let i = r.lowerBound - data.startIndex
                guard i >= 4, i + 4 < b.count else { continue }
                let size = Int(b[i - 4]) << 24 | Int(b[i - 3]) << 16 | Int(b[i - 2]) << 8 | Int(b[i - 1])
                let end = i - 4 + size
                if size > 8 + 22, end <= b.count, b[i + 4] == 1 {
                    return b[(i + 4)..<end].map { String(format: "%02X", $0) }.joined()
                }
            }
            return nil
        }
    }

    /// MaxCLL and MaxFALL from an MP4's content light level box (`clli`), which mkvmerge does not report.
    static func mp4ContentLightLevel(fileURL: URL) -> (maxCLL: Int, maxFALL: Int)? { mp4ContentLightLevel(in: fileEnds(fileURL)) }

    static func mp4ContentLightLevel(in data: Data) -> (maxCLL: Int, maxFALL: Int)? {
        guard let range = data.range(of: Data("clli".utf8)), range.upperBound + 4 <= data.endIndex else { return nil }
        let o = range.upperBound
        return (Int(data[o]) << 8 | Int(data[o + 1]), Int(data[o + 2]) << 8 | Int(data[o + 3]))
    }

    /// Whether an MP4 carries HDR10 static metadata (mastering display or content light level boxes).
    static func mp4HasHDRMastering(fileURL: URL) -> Bool { mp4HasHDRMastering(in: fileEnds(fileURL)) }

    static func mp4HasHDRMastering(in data: Data) -> Bool {
        ["mdcv", "clli", "SmDm", "CoLL"].contains { data.range(of: Data($0.utf8)) != nil }
    }

    /// AAC sources with at most 5.1 channels are copied untouched (no generation loss, no encode time).
    static func audioIsCopied(channels: Int, isAAC: Bool) -> Bool { isAAC && channels <= CompressSettings.maxAACChannels }

    /// HandBrake writes the final MP4: `--optimize` puts the index first so browsers can start playing at once,
    /// text subtitles become MP4 timed text (tx3g), chapters are kept, and HEVC is tagged hvc1 for Apple players.
    static func handbrakeArguments(input: URL, output: URL, profile: CompressProfile, encoder: CompressEncoder = .hardware, quality: CompressQuality = CompressQuality(), videoBitrateKbps: Int? = nil, deinterlace: Bool = false, sourceAudioChannels: [Int], sourceAudioIsAAC: [Bool] = [], subtitleCount: Int = 0, defaultSubtitle: Int? = nil, audioNames: [String] = []) -> [String] {
        var args = [
            "--input", input.path,
            "--output", output.path,
            "--format", "av_mp4",
            "--optimize",
            "--markers",
            "--encoder", encoder.handbrakeEncoder,
            "--encoder-profile", CompressSettings.encoderProfile,
        ]
        if encoder == .hardware {
            // Decode on the media engine too: measured on an M4 with a 1080p H.264 clip, about 13% faster with 90% less CPU.
            // HandBrake falls back to software decoding for codecs the scan marks as unsupported (e.g. VC-1).
            // Not used with x265: the output is bit-identical and the CPU-bound encoder gains nothing.
            args += ["--enable-hw-decoding", "videotoolbox"]
            args += ["--encoder-preset", CompressSettings.encoderPreset]
        } else {
            args += ["--encoder-preset", CompressSettings.x265Preset, "--encopts", CompressSettings.x265ExtraOptions]
        }
        if let videoBitrateKbps {
            args += ["--vb", String(videoBitrateKbps)]
            // VideoToolbox has no multi-pass mode.
            if encoder == .software { args += ["--multi-pass", "--turbo"] }
        } else {
            args += ["--quality", String(quality.value(for: encoder, profile: profile))]
        }
        args += [
            "--maxWidth", String(profile.maxWidth),
            "--maxHeight", String(profile.maxHeight),
            // Preserve decoded frame timestamps. CFR without an explicit rate can trust a misleading
            // stream header (e.g. VC-1 marked 59.94 fps with frames actually ~29.97 fps) and double
            // the encoded frame count. HandBrake's VFR mode does not invent frames in that case.
            "--vfr",
            "--crop-mode", "none",
        ]
        if subtitleCount == 0 {
            args += ["--subtitle", "none"]
        } else {
            args += ["--subtitle", (1...subtitleCount).map(String.init).joined(separator: ",")]
            args.append(defaultSubtitle.map { "--subtitle-default=\($0)" } ?? "--subtitle-default=none")
        }
        if deinterlace { args += ["--comb-detect", "--decomb"] }
        if sourceAudioChannels.isEmpty {
            args += ["--audio", "none"]
        } else {
            args.append("--all-audio")
        }
        if !sourceAudioChannels.isEmpty {
            let bitrates = sourceAudioChannels.map { String(CompressSettings.audioBitrateKbps(channelCount: $0)) }.joined(separator: ",")
            let mixdowns = sourceAudioChannels.map { CompressSettings.handbrakeMixdown(sourceChannels: $0) }.joined(separator: ",")
            // One entry per audio track, in order. A copied track ignores its mixdown and bitrate entries.
            let encoders = sourceAudioChannels.enumerated().map { index, channels in
                audioIsCopied(channels: channels, isAAC: index < sourceAudioIsAAC.count && sourceAudioIsAAC[index]) ? "copy:aac" : "av_aac"
            }.joined(separator: ",")
            // The fallback matters: HandBrake's default fallback for a track that cannot be copied is AC-3.
            args += ["--aencoder", encoders, "--audio-fallback", "av_aac", "--mixdown", mixdowns, "--ab", bitrates]
            // HandBrake drops source names that look like a channel layout ("Stereo", "Mono", ...), so set the
            // names Muxie chose explicitly. --aname has no comma escape; with a comma in any name, leave naming to
            // HandBrake, which keeps such (non-generic) names by default.
            if audioNames.count == sourceAudioChannels.count, audioNames.contains(where: { !$0.isEmpty }), !audioNames.contains(where: { $0.contains(",") }) {
                args += ["--aname", audioNames.joined(separator: ",")]
            }
        }
        return args
    }

    /// Video bitrate that fills `targetBytes` over `seconds`, after an estimate for the audio and 2% container overhead.
    static func targetVideoBitrateKbps(targetBytes: Int64, seconds: Double, audioChannels: [Int]) -> Int? {
        guard seconds > 0, targetBytes > 0 else { return nil }
        let audioKbps = audioChannels.reduce(0) { $0 + CompressSettings.audioBitrateKbps(channelCount: CompressSettings.encodedChannelCount(sourceChannels: $1)) }
        let totalKbps = Double(targetBytes) * 8 * 0.98 / seconds / 1000
        let video = Int(totalKbps) - audioKbps
        return video >= CompressQuality.minimumVideoKbps ? video : nil
    }

    static func exportCompressed(plan: ExportPlan, output: URL, mkvmerge: URL, handbrake: URL, job: RunningJob, encoder: CompressEncoder = CompressEncoder.current, quality: CompressQuality = CompressQuality(), progress: @escaping @Sendable (JobProgress) -> Void) throws -> String? {
        let fm = FileManager.default
        try checkOutput(output, mode: .compress, plan: plan, compressTarget: quality.mode == .targetSize ? quality.targetBytes : nil)
        let tag = String(UUID().uuidString.prefix(6))
        // A DVD title is first copied out of the disc image (a small part of a compress job).
        let discShare = plan.sources.contains { $0.dvd != nil } ? 0.05 : 0
        let (discPlan, discFolder, discNote) = try DVDExtract.materialize(plan: plan, destination: output.deletingLastPathComponent(), base: output.deletingPathExtension().lastPathComponent, job: job) { value in
            var update = JobProgress.fraction(value * discShare)
            update.phase = .prepare
            progress(update)
        }
        defer { discFolder.map(TempFileRegistry.discard) }
        // Subtitles go in as words and times only (see PlainSubtitles). This is a short read next to the encode.
        let (plan, subtitleFolder) = try PlainSubtitles.materialize(plan: discPlan, mkvmerge: mkvmerge, job: job) { value in
            var update = JobProgress.fraction(discShare + value * 0.02)
            update.phase = .prepare
            progress(update)
        }
        defer { subtitleFolder.map { try? FileManager.default.removeItem(at: $0) } }
        let remuxStaging = stagingURL(for: output, label: "remux", tag: tag, extension: "mkv")
        let encodeStaging = stagingURL(for: output, label: "encode", tag: tag, extension: "mp4")
        let flagsStaging = stagingURL(for: output, label: "flags", tag: tag, extension: "mp4")
        let staging = [remuxStaging, encodeStaging, flagsStaging]
        staging.forEach(TempFileRegistry.register)
        defer { staging.forEach(TempFileRegistry.discard) }
        guard plan.orderedTracks.contains(where: { $0.kind == .video }) else {
            throw MuxError.message("Compress needs at least one enabled video track.")
        }
        let remuxResult = try job.run(engine: mkvmerge, arguments: plan.handbrakeInputArguments(output: remuxStaging)) { progress($0.scaled(discShare + 0.02, 0.10, phase: .prepare)) }
        guard remuxResult.0 <= 1 else { throw MuxError.message(String(decoding: remuxResult.1, as: UTF8.self)) }
        if job.cancelled { throw CancellationError() }
        let remuxProbe = try identify(remuxStaging, engine: mkvmerge, job: job)
        let sourceVideo = remuxProbe.tracks.first(where: { $0.kind == .video })
        let sourceHeight = sourceVideo?.pixelHeight ?? plan.tracks.first(where: { $0.kind == .video })?.pixelHeight ?? 1080
        let sourceWidth = sourceVideo?.pixelWidth ?? plan.tracks.first(where: { $0.kind == .video })?.pixelWidth
        let hdrSource = plan.tracks.first(where: { $0.kind == .video && $0.enabled })?.colorTransfer
        let sourceAudioTracks = remuxProbe.tracks.filter { $0.kind == .audio }
        let sourceAudioChannels = sourceAudioTracks.map { $0.properties.audio_channels ?? 2 }
        let sourceAudioIsAAC = sourceAudioTracks.map { CodecName.isAAC($0.codec) }
        let profile = CompressProfile(height: sourceHeight, width: sourceWidth)
        let sourceCodec = plan.orderedTracks.first(where: { $0.kind == .video })?.codec.uppercased() ?? ""
        let isMPEG2 = sourceCodec.contains("MPEG-1/2") || sourceCodec.contains("MPEG-2")
        var videoBitrate: Int? = nil
        if quality.mode == .targetSize {
            let seconds = Double(remuxProbe.container.properties?.duration ?? 0) / 1_000_000_000
            guard seconds > 0 else { throw MuxError.message("The running time of this video cannot be read, so a target size cannot be used. Choose Standard or Quality.") }
            let allAudioChannels = plan.orderedTracks.filter { $0.kind == .audio }.map { $0.audioChannels ?? 2 }
            guard let kbps = targetVideoBitrateKbps(targetBytes: quality.targetBytes, seconds: seconds, audioChannels: allAudioChannels) else {
                throw MuxError.message("The target size is too small for this video's running time. Choose a larger size.")
            }
            videoBitrate = kbps
        }
        let subtitleCount = remuxProbe.tracks.filter { $0.kind == .subtitles }.count
        let expected = plan.compressTracks
        let defaultSubtitle = expected.filter { $0.kind == .subtitles }.firstIndex(where: \.isDefault).map { $0 + 1 }
        let hbArgs = handbrakeArguments(input: remuxStaging, output: encodeStaging, profile: profile, encoder: encoder, quality: quality, videoBitrateKbps: videoBitrate, deinterlace: sourceHeight <= 576 && isMPEG2, sourceAudioChannels: sourceAudioChannels, sourceAudioIsAAC: sourceAudioIsAAC, subtitleCount: subtitleCount, defaultSubtitle: defaultSubtitle, audioNames: zip(sourceAudioTracks, sourceAudioChannels).map { CompressSettings.audioName($0.properties.track_name ?? "", sourceChannels: $1) })
        let hbResult = try job.runHandBrake(engine: handbrake, arguments: hbArgs) { progress($0.scaled(0.10, 0.98, phase: .encode)) }
        let hbLog = hbResult.1
        if let encoderError = Self.handBrakeMissingEncoderMessage(in: hbLog, encoder: encoder) {
            throw MuxError.message(encoderError)
        }
        guard hbResult.0 == 0 else { throw MuxError.message(hbLog) }
        if job.cancelled { throw CancellationError() }
        guard fm.fileExists(atPath: encodeStaging.path) else {
            let tail = hbLog.components(separatedBy: .newlines).suffix(6).joined(separator: "\n")
            throw MuxError.message("HandBrake did not produce an output file." + "\n" + tail)
        }
        // A language tag is not worth losing a finished encode over: without it the track says Chinese.
        try? MP4ForcedFlags.setLanguages(expected.map { LanguageTag.threeLetterCode($0.language) }, in: encodeStaging)
        let encodedProbe = try identify(encodeStaging, engine: mkvmerge, job: job)
        // The MP4 boxes that mkvmerge does not report (hvcC, HDR mastering, Dolby Vision) are read from these bytes once.
        let encodedEnds = fileEnds(encodeStaging)
        let dolbyVisionNote = try dolbyVisionNote(source: plan.orderedTracks.first(where: { $0.kind == .video })?.dolbyVisionProfile, encoded: VideoHDR.dolbyVisionProfile(containerBytes: encodedEnds))
        guard let video = encodedProbe.tracks.first(where: { $0.kind == .video }) else {
            throw MuxError.message("Compressed output has no video track.")
        }
        guard CodecName.isHEVC(video.codec) else {
            throw MuxError.message("Compressed output video codec verification failed.")
        }
        guard hevcBitDepth(fromCodecPrivate: video.properties.codec_private_data ?? mp4HEVCConfigurationHex(in: encodedEnds)) == 10 else {
            throw MuxError.message("Compressed output is not 10-bit.")
        }
        if let height = video.pixelHeight, height > profile.maxHeight {
            throw MuxError.message("Compressed output exceeds the target resolution.")
        }
        let audioTracks = encodedProbe.tracks.filter { $0.kind == .audio }
        let wantedEncodeAudio = plan.orderedTracks.contains { $0.kind == .audio && plan.audioNeedsEncode($0) }
        guard !wantedEncodeAudio || !audioTracks.isEmpty, audioTracks.allSatisfy({ CodecName.isAAC($0.codec) }) else {
            throw MuxError.message("Compressed output audio codec verification failed.")
        }
        if !sourceAudioChannels.isEmpty {
            let channelsOK = audioTracks.count == sourceAudioChannels.count && sourceAudioChannels.indices.allSatisfy { i in
                CompressSettings.acceptsOutputChannels(audioTracks[i].properties.audio_channels ?? 0, sourceChannels: sourceAudioChannels[i], copied: audioIsCopied(channels: sourceAudioChannels[i], isAAC: sourceAudioIsAAC[i]))
            }
            guard channelsOK else {
                throw MuxError.message("Compressed output audio channel layout verification failed.")
            }
        }
        if let transfer = hdrSource, transfer == 16 || transfer == 18,
           video.properties.color_transfer_characteristics != transfer {
            throw MuxError.message("Compressed output lost the HDR transfer characteristics.")
        }
        var notes: [String] = []
        if let discNote { notes.append(discNote) }
        let hadMastering = sourceVideo?.properties.max_luminance != nil || sourceVideo?.properties.max_content_light != nil
        let keptMastering = video.properties.max_luminance != nil || video.properties.max_content_light != nil || mp4HasHDRMastering(in: encodedEnds)
        if hdrSource == 16, hadMastering, !keptMastering {
            notes.append("The HDR10 mastering metadata (mastering display and MaxCLL) was not kept. Players fall back to default brightness mapping.")
        }
        // The video codec and every audio codec were checked above; this checks the order, kinds and languages.
        let outputTracks = encodedProbe.tracks.filter { $0.kind != nil }
        try verifyTracks(outputTracks, expected: expected, checkVideoLanguage: false)
        for (index, pair) in zip(outputTracks, expected).enumerated() {
            let (actual, wanted) = pair
            // A display name can change when HandBrake writes MP4 handler names.
            // The track itself was verified above; do not discard completed video over a label.
            let actualName = actual.properties.track_name ?? ""
            if wanted.kind != .video, !wanted.name.isEmpty, actualName != wanted.name {
                if actualName.isEmpty {
                    notes.append(String(format: "The name \"%@\" was not kept for output track %lld. The track is still in the MP4.", wanted.name, index + 1))
                } else {
                    notes.append(String(format: "Output track %lld was renamed from \"%@\" to \"%@\". The track is still in the MP4.", index + 1, wanted.name, actualName))
                }
            }
        }
        let dropped = plan.droppedPictureSubtitles
        if !dropped.isEmpty {
            let codecs = Set(dropped.map(\.codec)).sorted().joined(separator: ", ")
            notes.append(String(format: "Picture subtitles left out (%lld, %@): MP4 can only carry text subtitles such as SRT. Use Mux to keep them in an MKV.", dropped.count, codecs))
        }
        if let dolbyVisionNote { notes.append(dolbyVisionNote) }
        // HandBrake marks the default subtitle as forced and drops the real forced flags. A flag is not worth losing a
        // finished encode over: when it cannot be corrected, the file is saved with a note.
        var finished = encodeStaging
        let forced = expected.filter { $0.kind == .subtitles }.map(\.isForced)
        if !forced.isEmpty {
            do {
                // Adding a flag writes a second copy of the MP4; the remux is no longer needed, so free its space first.
                try? fm.removeItem(at: remuxStaging)
                let corrected = try MP4ForcedFlags.apply(forced, to: encodeStaging, scratch: flagsStaging, isCancelled: { job.cancelled })
                guard try MP4ForcedFlags.read(corrected) == forced else { throw MP4ForcedFlags.Failure.unreadable }
                finished = corrected
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                notes.append("The forced flags of the subtitles could not be corrected. The subtitles are still in the MP4.")
            }
        }
        if job.cancelled { throw CancellationError() }
        try job.commit { try fm.moveItem(at: finished, to: output) }
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }

    /// The note for Dolby Vision that was lost in the encode, nil when it was kept or there was none. Profile 5 has no
    /// HDR10 picture to fall back to: without its metadata the colours are wrong, so that is an error.
    static func dolbyVisionNote(source: Int?, encoded: Int?) throws -> String? {
        guard let source, encoded == nil else { return nil }
        if source == 5 {
            throw MuxError.message("Dolby Vision Profile 5 was not kept, so the colours would be wrong. No output was saved. Use Mux for this video.")
        }
        return String(format: "Dolby Vision (Profile %lld) was not kept. The file plays as HDR10.", source)
    }

    /// Overall fraction done across HandBrake passes ("task 1 of 2" is the first pass of a two-pass encode).
    static func handBrakeOverallFraction(percent: Double, task: Int?, taskCount: Int?) -> Double {
        let pass = min(1, max(0, percent / 100))
        guard let task, let taskCount, taskCount > 1, task >= 1 else { return pass }
        return min(1, (Double(min(task, taskCount) - 1) + pass) / Double(taskCount))
    }

    static func parseHandBrakeTask(_ line: String) -> (task: Int, count: Int)? {
        guard let range = line.range(of: #"task\s+\d+\s+of\s+\d+"#, options: .regularExpression) else { return nil }
        let numbers = line[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return numbers.count == 2 ? (numbers[0], numbers[1]) : nil
    }

    static func parseHandBrakeEncodingLine(_ line: String) -> (percent: Double, fps: Double?, avgFPS: Double?, etaSeconds: TimeInterval?)? {
        guard line.contains("Encoding:"), line.contains("%") else { return nil }
        guard let percentMatch = line.range(of: #"(\d+(?:\.\d+)?)\s*%"#, options: .regularExpression) else { return nil }
        let percentToken = String(line[percentMatch]).replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let percent = Double(percentToken) else { return nil }
        let fps = line.range(of: #"\((\d+(?:\.\d+)?)\s*fps"#, options: .regularExpression).flatMap { range -> Double? in
            let token = String(line[range]).replacingOccurrences(of: "(", with: "").replacingOccurrences(of: "fps", with: "").trimmingCharacters(in: .whitespaces)
            return Double(token)
        }
        let avgFPS = line.range(of: #"avg\s+(\d+(?:\.\d+)?)\s*fps"#, options: .regularExpression).flatMap { range -> Double? in
            let token = String(line[range]).replacingOccurrences(of: "avg", with: "").replacingOccurrences(of: "fps", with: "").trimmingCharacters(in: .whitespaces)
            return Double(token)
        }
        let etaSeconds: TimeInterval? = line.range(of: #"ETA\s+(\d{2})h(\d{2})m(\d{2})s"#, options: .regularExpression).flatMap { range -> TimeInterval? in
            let token = String(line[range]).replacingOccurrences(of: "ETA", with: "").trimmingCharacters(in: .whitespaces)
            let parts = token.split(separator: Character("h")).flatMap { $0.split(separator: Character("m")) }
            guard parts.count >= 3,
                  let h = Int(parts[0].filter(\.isNumber)),
                  let m = Int(parts[1].filter(\.isNumber)),
                  let s = Int(String(parts[2]).filter(\.isNumber)) else { return nil }
            return TimeInterval(h * 3600 + m * 60 + s)
        }
        return (percent, fps, avgFPS, etaSeconds)
    }

    /// One-line error when HandBrake does not offer the VideoToolbox H.265 10-bit encoder.
    static func handBrakeMissingEncoderMessage(in log: String, encoder: CompressEncoder = .hardware) -> String? {
        let upper = log.uppercased()
        guard upper.contains("INVALID VIDEO ENCODER") || upper.contains("UNKNOWN ENCODER") else { return nil }
        return "HandBrake does not support the \(encoder.label) H.265 10-bit encoder (\(encoder.handbrakeEncoder))."
    }
}

/// The last `limit` bytes of HandBrake's output, kept for error messages. Works on bytes: counting or slicing a large
/// String is linear in its length (and slower still with non-ASCII text such as a Chinese file name), and this is called
/// for every chunk HandBrake prints.
final class LogTailBuffer: @unchecked Sendable {
    private let limit: Int
    private var storage = Data()
    private let lock = NSLock()
    init(limit: Int = 65_536) { self.limit = limit }
    func append(_ data: Data) {
        lock.lock()
        storage.append(data)
        if storage.count > limit * 2 { storage = Data(storage.suffix(limit)) }
        lock.unlock()
    }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: storage.suffix(limit), as: UTF8.self) }
}

/// Finds the newest line that contains `marker` in a tool's raw output without decoding the whole stream.
/// HandBrake ends progress lines with \r and others with \n; only the newest progress line of a chunk matters.
struct ProgressLineScanner {
    private var pending = Data()
    private let marker: Data
    init(marker: String) { self.marker = Data(marker.utf8) }

    /// Adds output bytes; returns the newest complete progress line they finished, if any.
    mutating func feed(_ data: Data) -> String? {
        pending.append(data)
        guard let lastBreak = pending.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) else {
            if pending.count > 8_192 { pending.removeAll(keepingCapacity: true) }
            return nil
        }
        let complete = pending[pending.startIndex..<lastBreak]
        let rest = Data(pending[(lastBreak + 1)...])
        defer { pending = rest }
        for line in complete.split(whereSeparator: { $0 == 0x0A || $0 == 0x0D }).reversed() where line.range(of: marker) != nil {
            return String(decoding: line, as: UTF8.self)
        }
        return nil
    }

    /// The unfinished last line when the stream ends.
    mutating func finish() -> String? {
        defer { pending.removeAll() }
        return pending.range(of: marker) != nil ? String(decoding: pending, as: UTF8.self) : nil
    }
}

/// HandBrake's "Encoding: ..." progress lines.
struct HandBrakeProgressScanner {
    private var scanner = ProgressLineScanner(marker: "Encoding:")
    mutating func feed(_ data: Data) -> String? { scanner.feed(data) }
    mutating func finish() -> String? { scanner.finish() }
}

extension RunningJob {
    func runHandBrake(engine: URL, arguments: [String], progress: @escaping @Sendable (JobProgress) -> Void) throws -> (Int32, String) {
        let p = Self.makeProcess(engine: engine, arguments: arguments)
        let errPipe = Pipe()
        p.standardOutput = errPipe
        p.standardError = errPipe
        try launch(p)
        let log = LogTailBuffer()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            func report(_ line: String) {
                guard let parsed = Engine.parseHandBrakeEncodingLine(line) else { return }
                let task = Engine.parseHandBrakeTask(line)
                var update = JobProgress.fraction(Engine.handBrakeOverallFraction(percent: parsed.percent, task: task?.task, taskCount: task?.count))
                update.phase = .encode
                update.fps = parsed.avgFPS ?? parsed.fps
                // A pass's ETA covers only that pass; it is the job's ETA only on the last one.
                update.etaSeconds = (task.map { $0.task >= $0.count } ?? true) ? parsed.etaSeconds : nil
                progress(update)
            }
            var scanner = HandBrakeProgressScanner()
            RunningJob.drain(errPipe) { data in
                log.append(data)
                if let line = scanner.feed(data) { report(line) }
            }
            if let line = scanner.finish() { report(line) }
            readGroup.leave()
        }
        p.waitUntilExit()
        readGroup.wait()
        return (try finish(p), log.text)
    }
}
