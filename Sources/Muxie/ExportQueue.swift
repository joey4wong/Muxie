// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

enum QueueJobState: Equatable, Codable {
    case queued
    case running(progress: Double)
    case paused(progress: Double)
    case done
    case failed(String)
    case cancelled

    enum CodingKeys: String, CodingKey { case kind, progress, message }
    enum Kind: String, Codable { case queued, running, paused, done, failed, cancelled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .queued: self = .queued
        case .running: self = .running(progress: try c.decode(Double.self, forKey: .progress))
        case .paused: self = .paused(progress: try c.decode(Double.self, forKey: .progress))
        case .done: self = .done
        case .failed: self = .failed(try c.decode(String.self, forKey: .message))
        case .cancelled: self = .cancelled
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .queued: try c.encode(Kind.queued, forKey: .kind)
        case .running(let value): try c.encode(Kind.running, forKey: .kind); try c.encode(value, forKey: .progress)
        case .paused(let value): try c.encode(Kind.paused, forKey: .kind); try c.encode(value, forKey: .progress)
        case .done: try c.encode(Kind.done, forKey: .kind)
        case .failed(let text): try c.encode(Kind.failed, forKey: .kind); try c.encode(text, forKey: .message)
        case .cancelled: try c.encode(Kind.cancelled, forKey: .kind)
        }
    }
}

struct QueueJob: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    let sources: [MediaSource]
    let tracks: [MediaTrack]
    let mode: ExportMode
    let output: URL
    var state: QueueJobState
    var warning: String?
    var progressPhase: ExportPhase? = nil
    var progressFPS: Double? = nil
    var progressETA: TimeInterval? = nil
    var interruptedNote: String? = nil
    var encoder: CompressEncoder? = nil
    var quality: CompressQuality? = nil

    var isRunning: Bool { if case .running = state { return true }; return false }
    var isPaused: Bool { if case .paused = state { return true }; return false }
    var isPending: Bool { state == .queued || isRunning || isPaused }
    var progress: Double {
        switch state {
        case .running(let value), .paused(let value): return value
        default: return 0
        }
    }

    static func snapshot(sources: [MediaSource], tracks: [MediaTrack], mode: ExportMode, output: URL, quality: CompressQuality? = nil) -> QueueJob {
        let snapSources = sources.map { source -> MediaSource in
            guard let iso = source.originURL, iso.pathExtension.lowercased() == "iso" else {
                if let original = source.originURL, WMVImport.isWMV(original) {
                    var copy = source
                    copy.url = original // Remux anew when the queued job runs, including after relaunch.
                    return copy
                }
                return source
            }
            var copy = source
            copy.url = iso
            copy.originURL = iso
            copy.appendedParts = []
            copy.dvd = nil
            return copy
        }
        return QueueJob(id: UUID(), sources: snapSources, tracks: tracks, mode: mode, output: output, state: .queued, warning: nil, progressPhase: nil, progressFPS: nil, progressETA: nil, interruptedNote: nil, encoder: mode == .compress ? CompressEncoder.current : nil, quality: mode == .compress ? quality : nil)
    }

    var statusTitle: String {
        switch state {
        case .queued: return L10n.string(interruptedNote == nil ? "Queued" : "Queued (interrupted)")
        case .running: return L10n.string("Running")
        case .paused: return L10n.string("Paused")
        case .done: return L10n.string("Done")
        case .failed: return L10n.string("Failed")
        case .cancelled: return L10n.string("Cancelled")
        }
    }

    var statusSubtitle: String {
        var parts = [mode.displayLabel, phaseLabel]
        if let encoder {
            parts.append(encoder.technology)
            if let summary = quality?.summary(encoder: encoder) { parts.append(summary) }
        }
        if let progressFPS { parts.append(String(format: "%.0f fps", progressFPS)) }
        if let progressETA, progressETA > 0 { parts.append(L10n.format("ETA %@", Self.formatETA(progressETA))) }
        return parts.joined(separator: " · ")
    }

    private var phaseLabel: String {
        switch progressPhase {
        case .prepare: return L10n.string("Preparing")
        case .encode: return L10n.string("Encoding")
        case .finalize: return L10n.string("Finalizing")
        case .mux: return L10n.string("Muxing")
        case .none: return statusTitle
        }
    }

    private static func formatETA(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

/// Two modes in the window, Mux and Compress. Mux has two containers the user picks for every file: `.mux` writes MKV with
/// mkvmerge, `.mp4` copies the same streams into an MP4 without re-encoding (mkvmerge, then FFmpeg). `.compress`
/// re-encodes the video to H.265 into an MP4 (HandBrake).
enum ExportMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case mux, mp4, compress
    var id: String { rawValue }
    /// English name (stable, used in tests); `displayLabel` is the translated one.
    var label: String {
        switch self {
        case .mux: return "Mux"
        case .mp4: return "MP4"
        case .compress: return "Compress"
        }
    }
    var displayLabel: String { L10n.string(label) }
    var fileExtension: String { self == .mux ? "mkv" : "mp4" }
    /// Mux and MP4 are both a remux (streams copied); they differ only in the container.
    var isRemux: Bool { self != .compress }
    /// The top-level switch: Mux (either container) or Compress.
    var primary: ExportMode { isRemux ? .mux : .compress }
    /// Name of the container a remux writes, shown in the MKV | MP4 choice under Mux.
    var containerLabel: String { fileExtension.uppercased() }
}
