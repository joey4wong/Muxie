// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Text subtitles of an MP4 (Mux to MP4 and Compress) carry words and times only. Fonts, sizes, colours, positions,
/// karaoke and drawings of ASS, WebVTT and tagged SRT are removed before FFmpeg or HandBrake sees them: both would
/// otherwise copy part of that styling into the MP4's timed text. An MKV keeps its subtitles as they are.
enum PlainSubtitles {
    struct Cue: Equatable { var start: Int; var end: Int; var text: String }
    enum Format { case ass, webVTT, srt }
    struct Track { var format: Format; var cues: [Cue] }

    // MARK: Text

    static func plainText(_ raw: String, format: Format) -> String {
        var text = raw
        switch format {
        case .ass:
            // Matroska event: ReadOrder, Layer, Style, Name, MarginL, MarginR, MarginV, Effect, Text.
            let fields = raw.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { return "" }
            text = withoutOverrides(String(fields[8]))
            text = text.replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
        case .webVTT:
            text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: character)
            }
        case .srt:
            // Only real tags: "1 < 2" and "{note}" are words.
            text = text.replacingOccurrences(of: "</?(?:b|i|u|s|font)(?:\\s[^>]*)?/?>", with: "", options: [.regularExpression, .caseInsensitive])
            text = text.replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
        }
        // A blank line would end an SRT cue early.
        return text.replacingOccurrences(of: "\0", with: "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Removes `{...}` blocks (tags and comments) and the vector drawings between `\p1` and `\p0`.
    private static func withoutOverrides(_ text: String) -> String {
        var result = "", drawing = false
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            if !drawing { result += rest[..<open] }
            let block = String(rest[open...close])
            if let last = lastDrawingTag(block) {
                drawing = Int(block[last].dropFirst(2)) != 0
            }
            rest = rest[rest.index(after: close)...]
        }
        if !drawing { result += rest }
        return result
    }

    /// The last `\p<number>` of a block (`\pos` and `\pbo` are other tags).
    private static func lastDrawingTag(_ block: String) -> Range<String.Index>? {
        var found: Range<String.Index>?
        var from = block.startIndex
        while let next = block.range(of: "\\\\p[0-9]+", options: .regularExpression, range: from..<block.endIndex) { found = next; from = next.upperBound }
        return found
    }

    // MARK: Times

    /// MP4 shows one cue at a time, so lines on screen together become one cue with several lines. Lines that only
    /// touch by a few frames are trimmed instead, and layers that repeat the same words count once.
    static func flattened(_ cues: [Cue]) -> [Cue] {
        let sorted = cues.enumerated().filter { !$0.element.text.isEmpty && $0.element.end > $0.element.start }
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        var result: [Cue] = [], group: [Cue] = [], groupEnd = Int.min
        func flush() {
            let edges = Set(group.flatMap { [$0.start, $0.end] }).sorted()
            for (start, end) in zip(edges, edges.dropFirst()) {
                var lines: [String] = []
                for cue in group where cue.start <= start && cue.end >= end && !lines.contains(cue.text) { lines.append(cue.text) }
                guard !lines.isEmpty else { continue }
                let text = lines.joined(separator: "\n")
                if let last = result.last, last.end == start, last.text == text, group.count > 1 { result[result.count - 1].end = end }
                else { result.append(Cue(start: start, end: end, text: text)) }
            }
            group = []
        }
        for cue in sorted {
            if group.count == 1, groupEnd > cue.start, groupEnd - cue.start <= 100, group[0].start < cue.start, cue.end > groupEnd {
                group[0].end = cue.start
                groupEnd = cue.start
            }
            if cue.start >= groupEnd { flush(); groupEnd = cue.end }
            group.append(cue)
            groupEnd = max(groupEnd, cue.end)
        }
        flush()
        return result
    }

    static func srt(_ cues: [Cue]) -> String {
        func time(_ ms: Int) -> String { String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000) }
        return cues.enumerated().map { "\($0.offset + 1)\n\(time($0.element.start)) --> \(time($0.element.end))\n\($0.element.text)\n" }.joined(separator: "\n")
    }

    // MARK: Matroska

    /// Reads the subtitle tracks, in order, of a small MKV that mkvmerge wrote with subtitles only and no compression.
    static func read(matroska data: Data) throws -> [Track] {
        let b = [UInt8](data)
        struct Entry { var number = 0; var format = Format.srt; var cues: [(startTicks: Int, durationTicks: Int?, raw: String)] = [] }
        var entries: [Entry] = [], scale = 1_000_000, cluster = 0
        let damaged = MuxError.message("The subtitles could not be read. No output was saved.")

        func number(_ range: Range<Int>) -> Int { range.reduce(0) { ($0 << 8) | Int(b[$1]) } }
        /// An EBML number at `at`; ids keep their length marker, sizes do not.
        func variable(_ at: Int, _ end: Int, keepsMarker: Bool) throws -> (value: Int, next: Int) {
            guard at < end, b[at] != 0 else { throw damaged }
            let length = b[at].leadingZeroBitCount + 1
            guard at + length <= end else { throw damaged }
            var value = keepsMarker ? Int(b[at]) : Int(b[at]) & ((1 << (8 - length)) - 1)
            for i in 1..<length { value = (value << 8) | Int(b[at + i]) }
            return (value, at + length)
        }
        func children(_ range: Range<Int>, _ body: (Int, Range<Int>) throws -> Void) throws {
            var at = range.lowerBound
            while at < range.upperBound {
                let id = try variable(at, range.upperBound, keepsMarker: true)
                let size = try variable(id.next, range.upperBound, keepsMarker: false)
                guard size.value <= range.upperBound - size.next else { throw damaged }
                try body(id.value, size.next..<(size.next + size.value))
                at = size.next + size.value
            }
        }
        func block(_ range: Range<Int>, duration: Int?) throws {
            let track = try variable(range.lowerBound, range.upperBound, keepsMarker: false)
            guard track.next + 3 <= range.upperBound else { throw damaged }
            let relative = Int(Int16(truncatingIfNeeded: number(track.next..<track.next + 2)))
            guard let index = entries.firstIndex(where: { $0.number == track.value }) else { return }
            entries[index].cues.append((cluster + relative, duration, String(decoding: b[(track.next + 3)..<range.upperBound], as: UTF8.self)))
        }
        try children(0..<b.count) { id, segment in
            guard id == 0x18538067 else { return }
            try children(segment) { id, element in
                switch id {
                case 0x1549A966: try children(element) { if $0 == 0x2AD7B1 { scale = number($1) } }
                case 0x1654AE6B:
                    try children(element) { id, track in
                        guard id == 0xAE else { return }
                        var entry = Entry()
                        try children(track) { id, value in
                            if id == 0xD7 { entry.number = number(value) }
                            if id == 0x86 {
                                let codec = String(decoding: b[value], as: UTF8.self).uppercased()
                                entry.format = codec.contains("ASS") || codec.contains("SSA") ? .ass : codec.contains("WEBVTT") ? .webVTT : .srt
                            }
                        }
                        entries.append(entry)
                    }
                case 0x1F43B675:
                    try children(element) { id, value in
                        if id == 0xE7 { cluster = number(value) }
                        if id == 0xA3 { try block(value, duration: nil) }
                        if id == 0xA0 {
                            var payload: Range<Int>?, duration: Int?
                            try children(value) { if $0 == 0xA1 { payload = $1 }; if $0 == 0x9B { duration = number($1) } }
                            if let payload { try block(payload, duration: duration) }
                        }
                    }
                default: break
                }
            }
        }
        func ms(_ ticks: Int) -> Int { Int((Double(ticks) * Double(scale) / 1_000_000).rounded()) }
        return entries.map { entry in
            Track(format: entry.format, cues: entry.cues.map { cue in
                // Every subtitle has a duration; two seconds stand in for a damaged one.
                Cue(start: max(0, ms(cue.startTicks)), end: cue.durationTicks.map { ms(cue.startTicks + $0) } ?? ms(cue.startTicks) + 2000, text: plainText(cue.raw, format: entry.format))
            })
        }
    }

    // MARK: Export

    /// Replaces every checked text subtitle by a plain SRT file with the same name, language, flags and delay. Returns
    /// the plan to export and the temporary folder to delete afterwards.
    static func materialize(plan: ExportPlan, mkvmerge: URL, job: RunningJob, progress: @escaping @Sendable (Double) -> Void = { _ in }) throws -> (ExportPlan, URL?) {
        func isText(_ track: MediaTrack) -> Bool { track.enabled && track.kind == .subtitles && MP4Remux.subtitleSupported(codec: track.codec) }
        let affected = plan.sources.filter { source in plan.tracks.contains { $0.sourceID == source.id && isText($0) } }
        guard !affected.isEmpty else { return (plan, nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Muxie subtitles \(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var sources = plan.sources, tracks = plan.tracks.filter { !isText($0) }
            for (index, source) in affected.enumerated() {
                let originals = plan.tracks.filter { $0.sourceID == source.id && isText($0) }
                // The delay stays with the track and is applied once, in the remux that follows.
                let undelayed = originals.map { track in
                    var copy = track
                    copy.delayMs = 0; copy.syncDriftNumerator = nil; copy.syncDriftDenominator = nil
                    return copy
                }
                let extracted = folder.appendingPathComponent("source-\(index).mks")
                let part = ExportPlan(sources: [source], tracks: undelayed)
                let result = try job.run(engine: mkvmerge, arguments: part.stagingArguments(output: extracted, wanted: undelayed, uncompressed: true)) {
                    progress((Double(index) + $0.value) / Double(affected.count))
                }
                guard result.0 <= 1 else { throw MuxError.message(String(decoding: result.1, as: UTF8.self)) }
                let read = try read(matroska: Data(contentsOf: extracted))
                guard read.count == originals.count else { throw MuxError.message("The subtitles could not be read. No output was saved.") }
                for (number, (track, content)) in zip(originals, read).enumerated() {
                    let url = folder.appendingPathComponent("subtitle-\(index)-\(number).srt")
                    var cues = flattened(content.cues)
                    // mkvmerge refuses an empty SRT; a track of drawings only keeps its place with an invisible cue.
                    if cues.isEmpty { cues = [Cue(start: 0, end: 1, text: "\u{200B}")] }
                    try Data(("\u{FEFF}" + srt(cues)).utf8).write(to: url)
                    let added = MediaSource(id: UUID(), url: url, container: "SRT", byteSize: 0)
                    sources.append(added)
                    var moved = track
                    moved.sourceID = added.id; moved.trackID = 0; moved.codec = "SubRip/SRT"; moved.subtitleCharset = nil
                    tracks.append(moved)
                }
            }
            var result = plan
            result.sources = sources
            result.tracks = tracks
            return (result, folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}
