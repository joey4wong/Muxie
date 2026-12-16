// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// A run of 2048-byte sectors in the disc image, counted from the start of the image.
struct DVDExtent: Codable, Equatable, Sendable {
    var sector: Int64
    var count: Int64
}

struct DVDAudioStream: Codable, Equatable, Sendable {
    /// MPEG stream id: 0xBD (private stream 1: AC-3, DTS, LPCM) or 0xC0 + n (MPEG audio).
    var streamID: Int
    /// Sub-stream id inside private stream 1 (0x80 + n AC-3, 0x88 + n DTS, 0xA0 + n LPCM), nil for MPEG audio.
    var subStreamID: Int?
    var language: String
    var name: String
}

struct DVDSubtitleStream: Codable, Equatable, Sendable {
    /// Sub-stream id inside private stream 1: 0x20 + n.
    var subStreamID: Int
    var language: String
    var name: String
    var forced: Bool
}

/// The main title of a DVD-Video disc image, read from its IFO navigation data rather than from VOB file sizes:
/// the cells that are actually played, in order, as sector runs inside the image.
struct DVDTitlePlan: Codable, Equatable, Sendable {
    var isoPath: String
    var titleNumber: Int
    var extents: [DVDExtent]
    var seconds: Double
    /// Chapter start times in seconds, the first one at 0.
    var chapters: [Double]
    var audio: [DVDAudioStream]
    var subtitles: [DVDSubtitleStream]
    /// Subpicture colour lookup table as 0xRRGGBB.
    var palette: [UInt32]
    var width: Int
    var height: Int
    /// Frame duration in 90 kHz ticks (3003 NTSC, 3600 PAL).
    var frameTicks: Int64
    var bytes: Int64 { extents.reduce(Int64(0)) { $0 + $1.count } * Int64(DVDVideo.sectorSize) }

    /// Track id given to a DVD subtitle stream in Muxie's track list (mkvmerge does not read VobSub from a VOB).
    static func subtitleTrackID(subStreamID: Int) -> Int { 1000 + subStreamID }
    static func subStreamID(subtitleTrackID: Int) -> Int? { (1000 + 0x20...1000 + 0x3F).contains(subtitleTrackID) ? subtitleTrackID - 1000 : nil }
}

/// Random access to the sectors of a disc image file.
final class DVDImageReader {
    let handle: FileHandle
    let sectorCount: Int64
    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        let size: Int64
        if let known = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { size = Int64(known) } else { size = Int64(try handle.seekToEnd()) }
        sectorCount = size / Int64(DVDVideo.sectorSize)
    }
    deinit { try? handle.close() }
    func read(sector: Int64, count: Int) throws -> [UInt8] {
        guard sector >= 0, count > 0, sector + Int64(count) <= sectorCount else { throw MuxError.message(L10n.string("The disc image is incomplete: a title points past the end of the file.")) }
        try handle.seek(toOffset: UInt64(sector) * UInt64(DVDVideo.sectorSize))
        let data = try handle.read(upToCount: count * DVDVideo.sectorSize) ?? Data()
        guard data.count == count * DVDVideo.sectorSize else { throw MuxError.message(L10n.string("The disc image could not be read.")) }
        return [UInt8](data)
    }
}

enum DVDVideo {
    static let sectorSize = 2048

    struct Cell: Equatable {
        var category: UInt8
        var seconds: Double
        /// Sectors relative to the start of the title set's title VOBs.
        var first: Int64
        var last: Int64
        var blockMode: Int { Int(category >> 6) }
        var blockType: Int { Int((category >> 4) & 3) }
        var interleaved: Bool { category & 0x04 != 0 }
        /// Cells of the second and later angles of an angle block are skipped (the first angle plays).
        var isFirstAngleOrNormal: Bool { blockType != 1 || blockMode == 1 }
    }
    struct PGC {
        var seconds: Double
        var audioControl: [Int]
        var subpictureControl: [UInt32]
        var palette: [UInt32]
        var programEntryCells: [Int]
        var cells: [Cell]
    }
    struct AudioAttributes { var coding: Int; var language: String; var ext: Int }
    struct SubpictureAttributes { var language: String; var ext: Int }
    struct TitleSet {
        var titleVOBSector: Int64
        var ptts: [[(pgcn: Int, pgn: Int)]]
        var pgcs: [PGC]
        var audio: [AudioAttributes]
        var subpictures: [SubpictureAttributes]
        var isPAL: Bool
        var isWide: Bool
    }
    struct TitleEntry: Equatable { var number: Int; var angles: Int; var vts: Int; var ttn: Int; var vtsStartSector: Int64 }

    // MARK: Byte helpers

    struct Bytes {
        let b: [UInt8]
        func u8(_ o: Int) throws -> Int { guard o >= 0, o < b.count else { throw bad }; return Int(b[o]) }
        func u16(_ o: Int) throws -> Int { guard o >= 0, o + 2 <= b.count else { throw bad }; return Int(b[o]) << 8 | Int(b[o + 1]) }
        func u32(_ o: Int) throws -> Int64 {
            guard o >= 0, o + 4 <= b.count else { throw bad }
            return Int64(b[o]) << 24 | Int64(b[o + 1]) << 16 | Int64(b[o + 2]) << 8 | Int64(b[o + 3])
        }
        func ascii(_ o: Int, _ n: Int) -> String {
            guard o >= 0, o + n <= b.count else { return "" }
            return String(bytes: b[o..<(o + n)], encoding: .ascii) ?? ""
        }
        var bad: MuxError { MuxError.message(L10n.string("The DVD navigation data (IFO) is damaged.")) }
    }

    static func bcd(_ v: Int) -> Int { (v >> 4) * 10 + (v & 0x0F) }

    /// DVD playback time: BCD hours, minutes, seconds, then frame rate (2 bits) and BCD frames.
    static func playbackSeconds(_ bytes: Bytes, _ o: Int) throws -> Double {
        let h = bcd(try bytes.u8(o)), m = bcd(try bytes.u8(o + 1)), s = bcd(try bytes.u8(o + 2))
        let f = try bytes.u8(o + 3)
        let fps: Double = (f >> 6) == 1 ? 25 : (f >> 6) == 3 ? 30_000.0 / 1001 : 0
        let frames = Double(bcd(f & 0x3F))
        return Double(h * 3600 + m * 60 + s) + (fps > 0 ? frames / fps : 0)
    }

    static func languageCode(_ raw: String) -> String {
        let code = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "" }
        return code
    }

    // MARK: IFO parsing

    static func parseVMG(_ data: [UInt8]) throws -> [TitleEntry] {
        let b = Bytes(b: data)
        guard b.ascii(0, 12) == "DVDVIDEO-VMG" else { throw MuxError.message(L10n.string("VIDEO_TS.IFO is not a DVD-Video manager file.")) }
        let table = Int(try b.u32(0xC4)) * sectorSize
        let count = try b.u16(table)
        var titles: [TitleEntry] = []
        for i in 0..<count {
            let o = table + 8 + i * 12
            guard o + 12 <= data.count else { break }
            titles.append(TitleEntry(number: i + 1, angles: max(1, try b.u8(o + 1)), vts: try b.u8(o + 6), ttn: try b.u8(o + 7), vtsStartSector: try b.u32(o + 8)))
        }
        return titles
    }

    static func parseVTS(_ data: [UInt8]) throws -> TitleSet {
        let b = Bytes(b: data)
        guard b.ascii(0, 12) == "DVDVIDEO-VTS" else { throw MuxError.message(L10n.string("A DVD title set file (VTS IFO) is damaged.")) }
        let titleVOB = try b.u32(0xC4)
        let pttTable = Int(try b.u32(0xC8)) * sectorSize
        let pgciTable = Int(try b.u32(0xCC)) * sectorSize
        let video = try b.u8(0x200)
        let isPAL = (video >> 4) & 3 == 1
        let isWide = (video >> 2) & 3 == 3
        var audio: [AudioAttributes] = []
        for i in 0..<min(8, try b.u16(0x202)) {
            let o = 0x204 + i * 8
            let first = try b.u8(o)
            audio.append(AudioAttributes(coding: first >> 5, language: (first >> 2) & 3 == 1 ? languageCode(b.ascii(o + 2, 2)) : "", ext: try b.u8(o + 5)))
        }
        var subs: [SubpictureAttributes] = []
        for i in 0..<min(32, try b.u16(0x254)) {
            let o = 0x256 + i * 6
            subs.append(SubpictureAttributes(language: try b.u8(o) & 3 == 1 ? languageCode(b.ascii(o + 2, 2)) : "", ext: try b.u8(o + 5)))
        }
        // Part-of-title table: per title, its chapters as (PGC number, program number).
        let titleCount = try b.u16(pttTable)
        let pttEnd = Int(try b.u32(pttTable + 4))
        var offsets: [Int] = []
        for i in 0..<titleCount { offsets.append(Int(try b.u32(pttTable + 8 + i * 4))) }
        var ptts: [[(pgcn: Int, pgn: Int)]] = []
        for (i, start) in offsets.enumerated() {
            let end = i + 1 < offsets.count ? offsets[i + 1] : pttEnd + 1
            var list: [(pgcn: Int, pgn: Int)] = []
            var o = start
            while o + 4 <= end {
                list.append((try b.u16(pttTable + o), try b.u16(pttTable + o + 2)))
                o += 4
            }
            ptts.append(list)
        }
        // Program chains.
        let pgcCount = try b.u16(pgciTable)
        var pgcs: [PGC] = []
        for i in 0..<pgcCount {
            let base = pgciTable + Int(try b.u32(pgciTable + 8 + i * 8 + 4))
            pgcs.append(try parsePGC(b, base: base))
        }
        return TitleSet(titleVOBSector: titleVOB, ptts: ptts, pgcs: pgcs, audio: audio, subpictures: subs, isPAL: isPAL, isWide: isWide)
    }

    static func parsePGC(_ b: Bytes, base: Int) throws -> PGC {
        let programCount = try b.u8(base + 2)
        let cellCount = try b.u8(base + 3)
        let seconds = try playbackSeconds(b, base + 4)
        let audioControl = try (0..<8).map { try b.u16(base + 0x0C + $0 * 2) }
        let subControl = try (0..<32).map { UInt32(try b.u32(base + 0x1C + $0 * 4)) }
        let palette = try (0..<16).map { i -> UInt32 in
            let o = base + 0xA4 + i * 4
            return rgb(y: try b.u8(o + 1), cr: try b.u8(o + 2), cb: try b.u8(o + 3))
        }
        let programMap = try b.u16(base + 0xE6)
        let cellTable = try b.u16(base + 0xE8)
        var entries: [Int] = []
        if programMap > 0 { for i in 0..<programCount { entries.append(try b.u8(base + programMap + i)) } }
        var cells: [Cell] = []
        if cellTable > 0 {
            for i in 0..<cellCount {
                let o = base + cellTable + i * 24
                cells.append(Cell(category: UInt8(try b.u8(o)), seconds: try playbackSeconds(b, o + 4), first: try b.u32(o + 8), last: try b.u32(o + 20)))
            }
        }
        return PGC(seconds: seconds, audioControl: audioControl, subpictureControl: subControl, palette: palette, programEntryCells: entries, cells: cells)
    }

    static func rgb(y: Int, cr: Int, cb: Int) -> UInt32 {
        func clamp(_ v: Double) -> UInt32 { UInt32(max(0, min(255, v.rounded()))) }
        let yy = Double(y), r = Double(cr) - 128, bb = Double(cb) - 128
        return clamp(yy + 1.402 * r) << 16 | clamp(yy - 0.344136 * bb - 0.714136 * r) << 8 | clamp(yy + 1.772 * bb)
    }

    // MARK: Titles

    struct Candidate {
        var entry: TitleEntry
        var cells: [(cell: Cell, chapterStart: Bool)]
        var pgc: PGC
        var titleSet: TitleSet
        var vtsAbsoluteStart: Int64
        /// Running time counting each distinct cell once (looping decoy titles repeat cells).
        var uniqueSeconds: Double
        var uniqueSectors: Int64
    }

    /// The cells a title plays, in order, with chapter marks. Only the first angle of an angle block is kept,
    /// and a cell that repeats an earlier one exactly is dropped.
    static func titleCells(entry: TitleEntry, titleSet: TitleSet) -> (cells: [(cell: Cell, chapterStart: Bool)], pgc: PGC)? {
        guard entry.ttn >= 1, entry.ttn <= titleSet.ptts.count else { return nil }
        let ptts = titleSet.ptts[entry.ttn - 1]
        guard !ptts.isEmpty else { return nil }
        var pgcOrder: [Int] = []
        for ptt in ptts where !pgcOrder.contains(ptt.pgcn) { pgcOrder.append(ptt.pgcn) }
        var result: [(cell: Cell, chapterStart: Bool)] = []
        var seen = Set<[Int64]>()
        var firstPGC: PGC?
        for pgcn in pgcOrder {
            guard pgcn >= 1, pgcn <= titleSet.pgcs.count else { continue }
            let pgc = titleSet.pgcs[pgcn - 1]
            if firstPGC == nil { firstPGC = pgc }
            let programs = ptts.filter { $0.pgcn == pgcn }.map(\.pgn)
            let chapterCells = Set(programs.compactMap { pgn -> Int? in
                pgn >= 1 && pgn <= pgc.programEntryCells.count ? pgc.programEntryCells[pgn - 1] : nil
            })
            let startCell = max(1, chapterCells.min() ?? 1)
            var pendingChapter = false
            for (index, cell) in pgc.cells.enumerated() where index + 1 >= startCell {
                if chapterCells.contains(index + 1) { pendingChapter = true }
                guard cell.isFirstAngleOrNormal, cell.last >= cell.first else { continue }
                guard seen.insert([cell.first, cell.last]).inserted else { continue }
                result.append((cell, pendingChapter))
                pendingChapter = false
            }
        }
        guard let pgc = firstPGC, !result.isEmpty else { return nil }
        return (result, pgc)
    }

    /// The sector runs of one cell, absolute in the image. An interleaved cell (multi-angle or seamless branching)
    /// holds units of several paths; follow the DSI packets from unit to unit so only this path is read.
    static func cellExtents(_ cell: Cell, vobStart: Int64, reader: DVDImageReader) throws -> [DVDExtent] {
        let first = vobStart + cell.first, last = vobStart + cell.last
        let whole = [DVDExtent(sector: first, count: last - first + 1)]
        guard cell.interleaved else { return whole }
        var units: [DVDExtent] = []
        var position = first
        var guardCount = 0
        while position <= last, guardCount < 1_000_000 {
            guardCount += 1
            guard let dsi = try? navigationDSI(reader.read(sector: position, count: 1)) else { return units.isEmpty ? whole : units }
            guard dsi.category & 0x4000 != 0, dsi.unitEnd > 0 || dsi.next != 0 else { return units.isEmpty ? whole : units }
            let end = min(last, position + dsi.unitEnd)
            units.append(DVDExtent(sector: position, count: end - position + 1))
            guard dsi.next != 0, dsi.next != 0x7FFF_FFFF else { break }
            position += dsi.next
        }
        return units.isEmpty ? whole : units
    }

    struct DSIInfo { var category: Int; var unitEnd: Int64; var next: Int64 }

    /// Seamless-playback fields of a navigation pack's DSI packet (pack header, system header, PCI, then DSI at 0x400).
    static func navigationDSI(_ sector: [UInt8]) -> DSIInfo? {
        guard sector.count >= sectorSize, sector[0] == 0, sector[1] == 0, sector[2] == 1, sector[3] == 0xBA,
              sector[0x400] == 0, sector[0x401] == 0, sector[0x402] == 1, sector[0x403] == 0xBF, sector[0x406] == 0x01 else { return nil }
        let b = Bytes(b: sector)
        guard let category = try? b.u16(0x427), let end = try? b.u32(0x429), let next = try? b.u32(0x42D) else { return nil }
        return DSIInfo(category: category, unitEnd: end, next: next)
    }

    /// Finds the main title: the longest one counting each cell once, ties broken by the amount of distinct data.
    /// Titles whose cells point outside the image are ignored. `readTitleSetIFO` returns the n-th VTS IFO file.
    static func mainTitle(iso: URL, vmg: [UInt8], readTitleSetIFO: (Int) -> [UInt8]?) throws -> DVDTitlePlan {
        let reader = try DVDImageReader(url: iso)
        let entries = try parseVMG(vmg)
        var titleSets: [Int: (TitleSet, Int64)?] = [:]
        func titleSet(_ entry: TitleEntry) -> (TitleSet, Int64)? {
            if let cached = titleSets[entry.vts] { return cached }
            var loaded: (TitleSet, Int64)?
            if let file = readTitleSetIFO(entry.vts), file.count >= sectorSize, let parsed = try? parseVTS(file),
               let start = locate(ifo: file, expected: entry.vtsStartSector, reader: reader) {
                loaded = (parsed, start)
            }
            titleSets[entry.vts] = loaded
            return loaded
        }
        var best: Candidate?
        for entry in entries {
            guard let (set, start) = titleSet(entry), let (cells, pgc) = titleCells(entry: entry, titleSet: set) else { continue }
            let vobStart = start + set.titleVOBSector
            guard cells.allSatisfy({ vobStart + $0.cell.last < reader.sectorCount }) else { continue }
            let seconds = cells.reduce(0) { $0 + $1.cell.seconds }
            var covered: [(Int64, Int64)] = cells.map { ($0.cell.first, $0.cell.last) }.sorted { $0.0 < $1.0 }
            var sectors: Int64 = 0, reach: Int64 = -1
            for (a, z) in covered { let from = max(a, reach + 1); if z >= from { sectors += z - from + 1 }; reach = max(reach, z) }
            covered.removeAll()
            let candidate = Candidate(entry: entry, cells: cells, pgc: pgc, titleSet: set, vtsAbsoluteStart: start, uniqueSeconds: seconds, uniqueSectors: sectors)
            if let current = best {
                if abs(candidate.uniqueSeconds - current.uniqueSeconds) > 1 ? candidate.uniqueSeconds > current.uniqueSeconds : candidate.uniqueSectors > current.uniqueSectors { best = candidate }
            } else { best = candidate }
        }
        guard let main = best else { throw MuxError.message(L10n.string("No playable DVD title was found in this disc image.")) }
        let vobStart = main.vtsAbsoluteStart + main.titleSet.titleVOBSector
        var extents: [DVDExtent] = []
        var chapters: [Double] = []
        var elapsed = 0.0
        for item in main.cells {
            if item.chapterStart || chapters.isEmpty { if chapters.last.map({ elapsed - $0 > 0.5 }) ?? true { chapters.append(elapsed) } }
            for run in try cellExtents(item.cell, vobStart: vobStart, reader: reader) {
                if let last = extents.last, last.sector + last.count == run.sector { extents[extents.count - 1].count += run.count }
                else { extents.append(run) }
            }
            elapsed += item.cell.seconds
        }
        let set = main.titleSet
        var audio: [DVDAudioStream] = []
        for (i, attributes) in set.audio.enumerated() where i < main.pgc.audioControl.count {
            let control = main.pgc.audioControl[i]
            guard control & 0x8000 != 0 else { continue }
            let n = (control >> 8) & 7
            let ids: (Int, Int?)
            switch attributes.coding {
            case 0: ids = (0xBD, 0x80 + n)
            case 6: ids = (0xBD, 0x88 + n)
            case 4: ids = (0xBD, 0xA0 + n)
            case 2, 3: ids = (0xC0 + n, nil)
            default: continue
            }
            let name = [2: "Visually Impaired", 3: "Director's Comments", 4: "Alternate Director's Comments"][attributes.ext] ?? ""
            audio.append(DVDAudioStream(streamID: ids.0, subStreamID: ids.1, language: attributes.language, name: name))
        }
        var subtitles: [DVDSubtitleStream] = []
        for (i, attributes) in set.subpictures.enumerated() where i < main.pgc.subpictureControl.count {
            let control = main.pgc.subpictureControl[i]
            guard control & 0x8000_0000 != 0 else { continue }
            let n = Int(set.isWide ? (control >> 16) & 0x1F : (control >> 24) & 0x1F)
            guard !subtitles.contains(where: { $0.subStreamID == 0x20 + n }) else { continue }
            let name: String
            switch attributes.ext {
            case 5, 6, 7: name = "Closed Captions"
            case 9: name = "Forced"
            case 13, 14, 15: name = "Director's Comments"
            default: name = ""
            }
            subtitles.append(DVDSubtitleStream(subStreamID: 0x20 + n, language: attributes.language, name: name, forced: attributes.ext == 9))
        }
        return DVDTitlePlan(isoPath: iso.path, titleNumber: main.entry.number, extents: extents, seconds: elapsed, chapters: chapters, audio: audio, subtitles: subtitles, palette: main.pgc.palette, width: 720, height: set.isPAL ? 576 : 480, frameTicks: set.isPAL ? 3600 : 3003)
    }

    /// The image sector where a title set's IFO starts. The manager's table says where; check that the bytes there
    /// really are that IFO, and search the image for it if they are not (damaged or deliberately misleading tables).
    static func locate(ifo: [UInt8], expected: Int64, reader: DVDImageReader) -> Int64? {
        let head = Array(ifo.prefix(sectorSize))
        if let found = try? reader.read(sector: expected, count: 1), found == head { return expected }
        let chunk = 2048
        var sector: Int64 = 0
        while sector < reader.sectorCount {
            let count = Int(min(Int64(chunk), reader.sectorCount - sector))
            guard let bytes = try? reader.read(sector: sector, count: count) else { return nil }
            for i in 0..<count {
                let o = i * sectorSize
                if bytes[o] == head[0], bytes[o + 9] == head[9], bytes[o + 11] == head[11], Array(bytes[o..<(o + sectorSize)]) == head { return sector + Int64(i) }
            }
            sector += Int64(count)
        }
        return nil
    }
}
