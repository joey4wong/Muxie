// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Copies a DVD title's sectors out of the disc image into one VOB stream for mkvmerge, and on the way collects
/// the DVD subtitle (VobSub) packets into .idx/.sub pairs, because mkvmerge does not read subtitles from a VOB.
enum DVDExtract {
    struct SubtitleOutput { var idx: URL; var pictures: Int }
    struct Output { var vob: URL; var subtitles: [Int: SubtitleOutput]; var chapters: URL?; var scrambledPackets = 0 }

    /// Subtitle timestamps follow mkvmerge's MPEG program stream timeline: time zero is the earliest audio or video
    /// timestamp, and a jump in the video timestamps (a new cell or VOB) continues one frame after the last frame.
    struct Timeline {
        var base: Int64
        var frameTicks: Int64
        var offset: Int64 = 0
        var lastVideo: Int64?
        var lastMappedEnd: Int64 = 0
        var segmentMin: Int64?
        var segmentFrames = 0
        mutating func video(_ pts: Int64) {
            if let last = lastVideo, pts < last - 90_000 || pts > last + 90_000 {
                offset = lastMappedEnd + frameTicks - (pts - base)
                segmentMin = pts; segmentFrames = 0
            } else if let low = segmentMin, segmentFrames < 16, pts < low {
                // B-frames shown before the first decoded picture of the new segment: keep the segment's earliest
                // picture on the frame that follows the previous segment.
                offset += low - pts
                segmentMin = pts
            }
            segmentFrames += 1
            lastVideo = pts
            lastMappedEnd = max(lastMappedEnd, map(pts))
        }
        mutating func navigation(start: Int64) {
            guard start > 0, let last = lastVideo, start < last - 90_000 || start > last + 90_000 else { return }
            offset = lastMappedEnd + frameTicks - (start - base)
            segmentMin = start; segmentFrames = 0
            lastVideo = start
        }
        func map(_ pts: Int64) -> Int64 { max(0, pts - base + offset) }
    }

    static func pts(_ s: [UInt8], _ o: Int) -> Int64 {
        Int64((s[o] >> 1) & 7) << 30 | Int64(s[o + 1]) << 22 | Int64(s[o + 2] >> 1) << 15 | Int64(s[o + 3]) << 7 | Int64(s[o + 4] >> 1)
    }

    struct Packet { var streamID: Int; var subStreamID: Int?; var pts: Int64?; var payload: Int; var scrambled = false }

    /// PES packets in one 2048-byte pack.
    static func packets(_ s: [UInt8]) -> [Packet] {
        guard s.count >= 14, s[0] == 0, s[1] == 0, s[2] == 1, s[3] == 0xBA else { return [] }
        var p: Int
        if s[4] & 0xC0 == 0x40 { p = 14 + Int(s[13] & 7) } else { p = 12 }
        var result: [Packet] = []
        while p + 6 <= s.count, s[p] == 0, s[p + 1] == 0, s[p + 2] == 1 {
            let id = Int(s[p + 3])
            let length = Int(s[p + 4]) << 8 | Int(s[p + 5])
            let next = p + 6 + length
            if id == 0xBB || id == 0xBE || id == 0xBF {
                if id == 0xBF { result.append(Packet(streamID: id, subStreamID: p + 6 < s.count ? Int(s[p + 6]) : nil, pts: nil, payload: p + 7)) }
            } else if (id == 0xBD || (0xC0...0xEF).contains(id)), p + 9 <= s.count, s[p + 6] & 0xC0 == 0x80 {
                let headerLength = Int(s[p + 8])
                let payload = p + 9 + headerLength
                let stamp: Int64? = s[p + 7] & 0x80 != 0 && p + 14 <= s.count ? pts(s, p + 9) : nil
                let sub: Int? = id == 0xBD && payload < s.count ? Int(s[payload]) : nil
                result.append(Packet(streamID: id, subStreamID: sub, pts: stamp, payload: payload, scrambled: s[p + 6] & 0x30 != 0))
            }
            if next <= p { break }
            p = next
        }
        return result
    }

    /// Writes the title (or its first `limitBytes`) to `vob`. Subtitles go next to it as `<name>-<id>.idx/.sub` for
    /// the sub-stream ids in `subtitleIDs`; chapters as `chapters.txt`.
    static func extract(plan: DVDTitlePlan, folder: URL, limitBytes: Int64? = nil, subtitleIDs: Set<Int> = [], job: RunningJob? = nil, progress: (Double) -> Void = { _ in }) throws -> Output {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let reader = try DVDImageReader(url: URL(fileURLWithPath: plan.isoPath))
        let vobURL = folder.appendingPathComponent("title.vob")
        _ = fm.createFile(atPath: vobURL.path, contents: nil)
        let vob = try FileHandle(forWritingTo: vobURL)
        defer { try? vob.close() }
        let wanted = limitBytes == nil ? subtitleIDs : []
        var subData: [Int: Data] = [:]
        var subIndex: [Int: [(Int64, Int)]] = [:]
        var timeline = Timeline(base: try timelineBase(plan: plan, reader: reader), frameTicks: plan.frameTicks)
        let total = Double(min(plan.bytes, limitBytes ?? .max))
        var written: Int64 = 0
        var scrambled = 0
        let chunkSectors = 512
        outer: for extent in plan.extents {
            var sector = extent.sector
            let end = extent.sector + extent.count
            while sector < end {
                if let job {
                    if job.cancelled { throw CancellationError() }
                    while job.paused && !job.cancelled { Thread.sleep(forTimeInterval: 0.2) }
                }
                var count = Int(min(Int64(chunkSectors), end - sector))
                if let limitBytes { count = min(count, Int((limitBytes - written) / Int64(DVDVideo.sectorSize))) }
                if count <= 0 { break outer }
                let bytes = try reader.read(sector: sector, count: count)
                try vob.write(contentsOf: Data(bytes))
                for i in 0..<count {
                    let s = Array(bytes[(i * DVDVideo.sectorSize)..<((i + 1) * DVDVideo.sectorSize)])
                    for packet in packets(s) {
                        if packet.scrambled { scrambled += 1 }
                        if packet.streamID == 0xBF, packet.subStreamID == 0, packet.payload + 0x14 <= s.count {
                            timeline.navigation(start: Int64(s[packet.payload + 0x0C]) << 24 | Int64(s[packet.payload + 0x0D]) << 16 | Int64(s[packet.payload + 0x0E]) << 8 | Int64(s[packet.payload + 0x0F]))
                        } else if (0xE0...0xEF).contains(packet.streamID), let stamp = packet.pts {
                            timeline.video(stamp)
                        } else if packet.streamID == 0xBD, let sub = packet.subStreamID, wanted.contains(sub) {
                            if let stamp = packet.pts { subIndex[sub, default: []].append((timeline.map(stamp), subData[sub]?.count ?? 0)) }
                            subData[sub, default: Data()].append(contentsOf: s)
                        }
                    }
                }
                sector += Int64(count)
                written += Int64(count * DVDVideo.sectorSize)
                if total > 0 { progress(min(1, Double(written) / total)) }
            }
        }
        var subtitles: [Int: SubtitleOutput] = [:]
        for id in wanted.sorted() {
            let entries = subIndex[id] ?? []
            guard !entries.isEmpty, let data = subData[id] else { continue }
            let stream = plan.subtitles.first { $0.subStreamID == id }
            let name = String(format: "subtitle-%02x", id)
            let idx = folder.appendingPathComponent(name + ".idx")
            try data.write(to: folder.appendingPathComponent(name + ".sub"))
            try vobSubIndex(plan: plan, language: stream?.language ?? "", entries: entries).write(to: idx, atomically: true, encoding: .utf8)
            subtitles[id] = SubtitleOutput(idx: idx, pictures: entries.count)
        }
        var chapters: URL?
        if limitBytes == nil, plan.chapters.count > 1 {
            let url = folder.appendingPathComponent("chapters.txt")
            try chapterText(plan.chapters).write(to: url, atomically: true, encoding: .utf8)
            chapters = url
        }
        return Output(vob: vobURL, subtitles: subtitles, chapters: chapters, scrambledPackets: scrambled)
    }

    /// The earliest audio or video timestamp near the start of the title (mkvmerge's time zero).
    static func timelineBase(plan: DVDTitlePlan, reader: DVDImageReader) throws -> Int64 {
        var low: Int64?
        var remaining = 1024
        for extent in plan.extents where remaining > 0 {
            let count = Int(min(Int64(remaining), extent.count))
            let bytes = try reader.read(sector: extent.sector, count: count)
            for i in 0..<count {
                for packet in packets(Array(bytes[(i * DVDVideo.sectorSize)..<((i + 1) * DVDVideo.sectorSize)])) {
                    guard let stamp = packet.pts else { continue }
                    let isAudio = (0xC0...0xDF).contains(packet.streamID) || (packet.streamID == 0xBD && (packet.subStreamID ?? 0) >= 0x80)
                    if isAudio || (0xE0...0xEF).contains(packet.streamID) { low = min(low ?? stamp, stamp) }
                }
            }
            remaining -= count
        }
        return low ?? 0
    }

    static func vobSubIndex(plan: DVDTitlePlan, language: String, entries: [(Int64, Int)]) -> String {
        var lines = [
            "# VobSub index file, v7 (do not modify this line!)",
            "size: \(plan.width)x\(plan.height)",
            "org: 0, 0", "scale: 100%, 100%", "alpha: 100%", "smooth: OFF", "fadein/out: 50, 50", "align: OFF at LEFT TOP",
            "time offset: 0", "forced subs: OFF",
            "palette: " + plan.palette.map { String(format: "%06x", $0) }.joined(separator: ", "),
            "custom colors: OFF, tridx: 0000, colors: 000000, 000000, 000000, 000000",
            "langidx: 0",
            "id: \(language.count == 2 ? language : "--"), index: 0",
        ]
        for (ticks, position) in entries {
            let ms = ticks / 90
            lines.append(String(format: "timestamp: %02lld:%02lld:%02lld:%03lld, filepos: %09llx", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000, Int64(position)))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func chapterText(_ starts: [Double]) -> String {
        starts.enumerated().map { i, start in
            let ms = Int64((start * 1000).rounded())
            let n = String(format: "%02d", i + 1)
            return String(format: "CHAPTER\(n)=%02lld:%02lld:%02lld.%03lld\nCHAPTER\(n)NAME=Chapter \(n)", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }.joined(separator: "\n") + "\n"
    }

    // MARK: Export

    static func temporaryFolder(destination: URL, base: String) -> URL {
        destination.appendingPathComponent("Muxie temp - \(base) (disc \(UUID().uuidString.prefix(6))).partial.dvd", isDirectory: true)
    }

    /// Replaces a DVD source by its extracted VOB plus one source per checked subtitle. Returns the plan to export,
    /// the temporary folder to delete afterwards, and a note for subtitles that had no pictures in this title.
    static func materialize(plan: ExportPlan, destination: URL, base: String, job: RunningJob, progress: @escaping (Double) -> Void) throws -> (ExportPlan, URL?, String?) {
        guard let index = plan.sources.firstIndex(where: { $0.dvd != nil }), let dvd = plan.sources[index].dvd else { return (plan, nil, nil) }
        let source = plan.sources[index]
        let folder = temporaryFolder(destination: destination, base: base)
        TempFileRegistry.register(folder)
        let subtitleTracks = plan.tracks.filter { $0.sourceID == source.id && $0.kind == .subtitles && $0.enabled }
        let wanted = Set(subtitleTracks.compactMap { DVDTitlePlan.subStreamID(subtitleTrackID: $0.trackID) })
        let output: Output
        do {
            output = try extract(plan: dvd, folder: folder, subtitleIDs: wanted, job: job, progress: progress)
        } catch {
            TempFileRegistry.unregister(folder)
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        var sources = plan.sources
        var replaced = source
        replaced.url = output.vob
        replaced.appendedParts = []
        replaced.dvd = nil
        replaced.byteSize = dvd.bytes
        sources[index] = replaced
        var tracks = plan.tracks.filter { !($0.sourceID == source.id && $0.kind == .subtitles) }
        var inserted: [MediaSource] = []
        var skipped: [String] = []
        for track in subtitleTracks {
            guard let id = DVDTitlePlan.subStreamID(subtitleTrackID: track.trackID), let sub = output.subtitles[id] else {
                skipped.append(track.name.isEmpty ? (track.language == "und" ? "a subtitle" : "the \(track.language) subtitle") : track.name)
                continue
            }
            let newSource = MediaSource(id: UUID(), url: sub.idx, container: "VobSub", byteSize: 0)
            inserted.append(newSource)
            var moved = track
            moved.sourceID = newSource.id
            moved.trackID = 0
            tracks.append(moved)
        }
        sources.insert(contentsOf: inserted, at: index + 1)
        var result = ExportPlan(sources: sources, tracks: tracks)
        if index == 0 { result.chapterFile = output.chapters }
        let note = skipped.isEmpty ? nil : String(format: "No subtitle pictures were found in this title for %@, so it was left out.", skipped.joined(separator: ", "))
        return (result, folder, note)
    }
}
