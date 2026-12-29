// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// The forced flag of MP4 text subtitles: a `kind` box ("forced-subtitle", DASH role scheme) in the track's `udta`.
/// HandBrake writes that box on the default subtitle and ignores the source's forced flag, so Compress corrects it here.
/// Only the index (`moov`) changes; the video, audio and subtitle data stay byte for byte the same.
enum MP4ForcedFlags {
    enum Failure: Error { case unreadable }

    private struct Box { var type: String; var start: Int; var body: Int; var end: Int }
    private struct SubtitleTrack { var trak: Box; var udta: Box?; var forcedKind: Box? }

    private static let marker = Data("forced-subtitle".utf8)
    static let kindBox: Data = {
        let payload = Data([0, 0, 0, 0]) + Data("urn:mpeg:dash:role:2011".utf8) + [0] + marker + [0]
        return bigEndian(UInt64(payload.count + 8), bytes: 4) + Data("kind".utf8) + payload
    }()

    /// Makes the forced flags of `file` match `forced` (one entry per subtitle track, in order) and returns the file to use.
    /// Removing a flag is done in place. Adding one makes the index longer, so the result is written to `scratch`.
    static func apply(_ forced: [Bool], to file: URL, scratch: URL, isCancelled: () -> Bool = { false }) throws -> URL {
        let (offset, moov) = try readMoov(file)
        guard let edited = try edit(moov: moov, forced: forced) else { return file }
        if edited.count == moov.count {
            let handle = try FileHandle(forUpdating: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            try handle.write(contentsOf: edited)
            return file
        }
        guard FileManager.default.createFile(atPath: scratch.path, contents: nil) else { throw Failure.unreadable }
        let input = try FileHandle(forReadingFrom: file), output = try FileHandle(forWritingTo: scratch)
        defer { try? input.close(); try? output.close() }
        if offset > 0 { try output.write(contentsOf: input.read(upToCount: Int(offset)) ?? Data()) }
        try output.write(contentsOf: edited)
        try input.seek(toOffset: offset + UInt64(moov.count))
        while try autoreleasepoolIfAvailable({
            if isCancelled() { throw CancellationError() }
            guard let chunk = try input.read(upToCount: 8 << 20), !chunk.isEmpty else { return false }
            try output.write(contentsOf: chunk)
            return true
        }) {}
        return scratch
    }

    /// Writes three-letter language codes (such as "yue") into the tracks of `file`, in order; nil leaves a track alone.
    /// HandBrake only knows the older codes. The language is two bytes in `mdhd`, so this is done in place.
    static func setLanguages(_ codes: [String?], in file: URL) throws {
        guard codes.contains(where: { $0 != nil }) else { return }
        let (offset, moov) = try readMoov(file)
        var bytes = [UInt8](moov)
        for (trak, code) in zip(try tracks(bytes), codes) {
            guard let code else { continue }
            guard code.utf8.count == 3, let mdia = child(bytes, trak, "mdia"), let mdhd = child(bytes, mdia, "mdhd") else { throw Failure.unreadable }
            let at = mdhd.body + (bytes[mdhd.body] == 1 ? 32 : 20)
            guard at + 2 <= mdhd.end else { throw Failure.unreadable }
            let packed = code.utf8.reduce(0) { ($0 << 5) | (Int($1) - 0x60) }
            bytes[at] = UInt8(packed >> 8)
            bytes[at + 1] = UInt8(packed & 0xFF)
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data(bytes))
    }

    /// The forced flag of each subtitle track, in order.
    static func read(_ file: URL) throws -> [Bool] { try flags(moov: readMoov(file).data) }

    static func flags(moov: Data) throws -> [Bool] { try subtitleTracks([UInt8](moov)).map { $0.forcedKind != nil } }

    /// The edited `moov` box, or nil when its flags are already right.
    static func edit(moov: Data, forced: [Bool]) throws -> Data? {
        var bytes = [UInt8](moov)
        let tracks = try subtitleTracks(bytes)
        guard tracks.count == forced.count else { throw Failure.unreadable }
        var changed = false
        var inserts: [(at: Int, data: Data)] = []
        var growth: [(boxAt: Int, by: Int)] = []
        for (track, wanted) in zip(tracks, forced) where wanted != (track.forcedKind != nil) {
            changed = true
            if let kind = track.forcedKind {
                // A `free` box is skipped by every reader and keeps all sizes and offsets as they are.
                bytes.replaceSubrange((kind.start + 4)..<(kind.start + 8), with: Array("free".utf8))
            } else if let udta = track.udta {
                growth += [(udta.start, kindBox.count), (track.trak.start, kindBox.count)]
                inserts.append((udta.end, kindBox))
            } else {
                let udta = bigEndian(UInt64(kindBox.count + 8), bytes: 4) + Data("udta".utf8) + kindBox
                growth.append((track.trak.start, udta.count))
                inserts.append((track.trak.end, udta))
            }
        }
        guard changed else { return nil }
        let delta = inserts.reduce(0) { $0 + $1.data.count }
        if delta > 0 {
            // The index comes first (`--optimize`), so all media data moves back by `delta`. This walks the boxes, so it
            // must run while their sizes still match the bytes: before any size grows.
            try shiftChunkOffsets(&bytes, by: UInt64(delta))
            for box in growth + [(0, delta)] { try grow(&bytes, boxAt: box.boxAt, by: box.by) }
            for insert in inserts.sorted(by: { $0.at > $1.at }) { bytes.insert(contentsOf: insert.data, at: insert.at) }
        }
        return Data(bytes)
    }

    // MARK: Boxes

    private static func autoreleasepoolIfAvailable<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    /// The `moov` box. It must come before the media data: that is what the offset correction relies on.
    private static func readMoov(_ file: URL) throws -> (offset: UInt64, data: Data) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        while true {
            try handle.seek(toOffset: offset)
            guard let header = try handle.read(upToCount: 8), header.count == 8 else { throw Failure.unreadable }
            let size = number([UInt8](header), at: 0, bytes: 4)
            let type = String(decoding: header.suffix(4), as: UTF8.self)
            guard type != "mdat", size >= 8 else { throw Failure.unreadable }
            if type == "moov" {
                try handle.seek(toOffset: offset)
                guard let data = try handle.read(upToCount: Int(size)), data.count == Int(size) else { throw Failure.unreadable }
                return (offset, data)
            }
            offset += size
        }
    }

    private static func children(_ b: [UInt8], _ range: Range<Int>) -> [Box] {
        var boxes: [Box] = []
        var i = range.lowerBound
        while i + 8 <= range.upperBound {
            let size = Int(number(b, at: i, bytes: 4))
            guard size >= 8, i + size <= range.upperBound else { break }
            boxes.append(Box(type: String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self), start: i, body: i + 8, end: i + size))
            i += size
        }
        return boxes
    }

    private static func child(_ b: [UInt8], _ parent: Box, _ type: String) -> Box? {
        children(b, parent.body..<parent.end).first { $0.type == type }
    }

    private static func tracks(_ b: [UInt8]) throws -> [Box] {
        guard let moov = children(b, 0..<b.count).first, moov.type == "moov", moov.end == b.count else { throw Failure.unreadable }
        return children(b, moov.body..<moov.end).filter { $0.type == "trak" }
    }

    /// Subtitle tracks have the handler `sbtl`; the chapter track is `text` and is left alone.
    private static func subtitleTracks(_ b: [UInt8]) throws -> [SubtitleTrack] {
        try tracks(b).compactMap { trak in
            guard let mdia = child(b, trak, "mdia"), let hdlr = child(b, mdia, "hdlr"), hdlr.body + 12 <= hdlr.end,
                  String(decoding: b[(hdlr.body + 8)..<(hdlr.body + 12)], as: UTF8.self) == "sbtl" else { return nil }
            let udta = child(b, trak, "udta")
            let kind = udta.flatMap { box in
                children(b, box.body..<box.end).first { $0.type == "kind" && Data(b[$0.body..<$0.end]).range(of: marker) != nil }
            }
            return SubtitleTrack(trak: trak, udta: udta, forcedKind: kind)
        }
    }

    private static func shiftChunkOffsets(_ b: inout [UInt8], by delta: UInt64) throws {
        for trak in try tracks(b) {
            guard let mdia = child(b, trak, "mdia"), let minf = child(b, mdia, "minf"), let stbl = child(b, minf, "stbl") else { throw Failure.unreadable }
            for table in children(b, stbl.body..<stbl.end) where table.type == "stco" || table.type == "co64" {
                let width = table.type == "stco" ? 4 : 8
                guard table.body + 8 <= table.end else { throw Failure.unreadable }
                let count = Int(number(b, at: table.body + 4, bytes: 4))
                guard table.body + 8 + count * width <= table.end else { throw Failure.unreadable }
                for n in 0..<count {
                    let at = table.body + 8 + n * width
                    try store(number(b, at: at, bytes: width) + delta, in: &b, at: at, bytes: width)
                }
            }
        }
    }

    private static func grow(_ b: inout [UInt8], boxAt at: Int, by delta: Int) throws {
        try store(number(b, at: at, bytes: 4) + UInt64(delta), in: &b, at: at, bytes: 4)
    }

    private static func number(_ b: [UInt8], at: Int, bytes: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in at..<(at + bytes) { value = value << 8 | UInt64(b[i]) }
        return value
    }

    private static func store(_ value: UInt64, in b: inout [UInt8], at: Int, bytes: Int) throws {
        guard bytes == 8 || value <= UInt64(UInt32.max) else { throw Failure.unreadable }
        for i in 0..<bytes { b[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * (bytes - 1 - i))) }
    }

    private static func bigEndian(_ value: UInt64, bytes: Int) -> Data {
        Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * (bytes - 1 - $0))) })
    }
}
