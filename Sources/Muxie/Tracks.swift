// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// The track types Muxie edits. The raw values are mkvmerge's `type` names, which also keeps saved queues readable.
enum TrackKind: String, Codable, Sendable, CaseIterable {
    case video, audio, subtitles
    var label: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Audio"
        case .subtitles: return "Subtitle"
        }
    }
    var symbol: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .subtitles: return "captions.bubble"
        }
    }
}

/// The filter buttons above the track list.
enum TrackFilter: String, CaseIterable, Identifiable, Sendable {
    case all, video, audio, subtitles
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "All"
        case .video: return "Video"
        case .audio: return "Audio"
        case .subtitles: return "Subtitles"
        }
    }
    func includes(_ track: MediaTrack) -> Bool {
        switch self {
        case .all: return true
        case .video: return track.kind == .video
        case .audio: return track.kind == .audio
        case .subtitles: return track.kind == .subtitles
        }
    }
}

/// Codec families, from mkvmerge's codec names ("HEVC/H.265/MPEG-H", "AVC/H.264/MPEG-4p10", "E-AC-3", ...).
enum CodecName {
    static func isHEVC(_ codec: String) -> Bool { let c = codec.uppercased(); return c.contains("HEVC") || c.contains("H.265") }
    static func isAVC(_ codec: String) -> Bool { let c = codec.uppercased(); return c.contains("AVC") || c.contains("H.264") }
    static func isAV1(_ codec: String) -> Bool { codec.uppercased().hasPrefix("AV1") }
    static func isAAC(_ codec: String) -> Bool { codec.uppercased().contains("AAC") }
}

/// A drift correction as mkvmerge takes it: timestamps are multiplied by numerator / denominator.
struct SyncDrift: Equatable, Sendable {
    var numerator: Int
    var denominator: Int

    /// Reads "25/24" or frame rates with decimals such as "25/23.976" (kept exactly, as 25000/23976).
    init?(_ text: String) {
        let sides = text.split(separator: "/", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard sides.count == 2, let left = Self.scaled(sides[0]), let right = Self.scaled(sides[1]) else { return nil }
        let places = max(left.places, right.places)
        numerator = left.digits * Self.power(places - left.places)
        denominator = right.digits * Self.power(places - right.places)
    }

    /// "23.976" as (23976, 3): the digits without the point, and how many follow it. Nil unless it is a positive number.
    private static func scaled(_ text: String) -> (digits: Int, places: Int)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = parts.first, !whole.isEmpty, whole.count <= 6 else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard parts.count == 1 || (1...6).contains(fraction.count), (whole + fraction).allSatisfy({ ("0"..."9").contains($0) }),
              let digits = Int(whole + fraction), digits > 0 else { return nil }
        return (digits, fraction.count)
    }
    private static func power(_ n: Int) -> Int { (0..<n).reduce(1) { value, _ in value * 10 } }
}

extension MediaTrack {
    /// A track as mkvmerge reports it. `fileDVProfile` is the Dolby Vision profile read from the file's container
    /// records, `mp4HEVCConfiguration` the hvcC box of an MP4 (mkvmerge prints no codec private data for MP4).
    init(probed t: Probe.Track, kind: TrackKind, sourceID: UUID, isPrimary: Bool, fileDVProfile: Int?, mp4HEVCConfiguration: () -> String?, subtitleCharset: String?) {
        let p = t.properties
        let detail: String
        if let dimensions = p.pixel_dimensions { detail = dimensions.replacingOccurrences(of: "x", with: " \u{00D7} ") }
        else if let channels = p.audio_channels { detail = "\(channels) ch" }
        else { detail = "" }
        self.init(sourceID: sourceID, trackID: t.id, kind: kind, codec: t.codec,
                  name: p.track_name ?? "", language: p.language_ietf ?? p.language ?? "und",
                  isDefault: isPrimary ? (p.default_track ?? false) : false, isForced: p.forced_track ?? false,
                  enabled: false, detail: detail)
        switch kind {
        case .video:
            pixelHeight = t.pixelHeight
            pixelWidth = t.pixelWidth
            codecPrivateHex = p.codec_private_data ?? (CodecName.isHEVC(t.codec) ? mp4HEVCConfiguration() : nil)
            colorTransfer = p.color_transfer_characteristics
            dolbyVisionProfile = fileDVProfile ?? VideoHDR.dolbyVisionProfile(codecPrivateHex: p.codec_private_data)
            hdrBadge = dolbyVisionProfile != nil ? .dolbyVision : VideoHDR.badge(transfer: p.color_transfer_characteristics, codecPrivateHex: p.codec_private_data)
        case .audio:
            audioChannels = p.audio_channels
            isAAC = CodecName.isAAC(t.codec)
        case .subtitles:
            self.subtitleCharset = subtitleCharset
        }
    }
}
