// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Builds small DVD-Video disc images byte by byte: VMG and VTS IFO files plus VOB data made by ffmpeg.
enum DVDFixture {
    static let sector = 2048

    static func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 255), UInt8(v & 255)] }
    static func be32(_ v: Int64) -> [UInt8] { [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
    static func put(_ d: inout [UInt8], _ o: Int, _ bytes: [UInt8]) { for (i, b) in bytes.enumerated() { d[o + i] = b } }
    static func bcdTime(seconds: Int) -> [UInt8] {
        func bcd(_ v: Int) -> UInt8 { UInt8((v / 10) << 4 | (v % 10)) }
        return [bcd(seconds / 3600), bcd(seconds / 60 % 60), bcd(seconds % 60), 0xC0]
    }
    static func padded(_ d: [UInt8]) -> [UInt8] { d + [UInt8](repeating: 0, count: (sector - d.count % sector) % sector) }

    struct Cell { var category: UInt8 = 0; var seconds: Int; var first: Int64; var last: Int64 }
    struct PGC { var programs: [Int]; var cells: [Cell] }
    struct Title { var pgcn: Int; var pgns: [Int] }

    static func pgcBytes(_ pgc: PGC, seconds: Int) -> [UInt8] {
        let programMap = 0xEC
        let cellTable = programMap + ((pgc.programs.count + 1) & ~1)
        var d = [UInt8](repeating: 0, count: cellTable + pgc.cells.count * 24)
        d[2] = UInt8(pgc.programs.count); d[3] = UInt8(pgc.cells.count)
        put(&d, 4, bcdTime(seconds: seconds))
        put(&d, 0x0C, be16(0x8000)); put(&d, 0x0E, be16(0x8000 | 1 << 8))
        put(&d, 0x1C, be32(0x8000_0000)); put(&d, 0x20, be32(0x8000_0000 | 1 << 24))
        // Palette: entry 1 white (Y 235), entry 2 black, entry 3 mid grey; Cr and Cb neutral.
        for i in 0..<16 { put(&d, 0xA4 + i * 4, [0, i == 1 ? 235 : i == 2 ? 16 : 128, 128, 128]) }
        put(&d, 0xE6, be16(programMap)); put(&d, 0xE8, be16(cellTable))
        for (i, entry) in pgc.programs.enumerated() { d[programMap + i] = UInt8(entry) }
        for (i, cell) in pgc.cells.enumerated() {
            let o = cellTable + i * 24
            d[o] = cell.category
            put(&d, o + 4, bcdTime(seconds: cell.seconds))
            put(&d, o + 8, be32(cell.first)); put(&d, o + 20, be32(cell.last))
        }
        return d
    }

    /// A title set IFO with two AC-3 streams (en, ja director's comments) and two subtitles (en, zh).
    static func vtsIFO(titles: [Title], pgcs: [PGC], titleVOBSector: Int64) -> [UInt8] {
        var ptt: [UInt8] = []
        var entries: [[UInt8]] = titles.map { title in title.pgns.flatMap { be16(title.pgcn) + be16($0) } }
        let header = 8 + titles.count * 4
        var offsets: [Int] = []
        var position = header
        for e in entries { offsets.append(position); position += e.count }
        ptt += be16(titles.count) + [0, 0] + be32(Int64(position - 1))
        for o in offsets { ptt += be32(Int64(o)) }
        for e in entries { ptt += e }
        entries.removeAll()
        var pgci: [UInt8] = be16(pgcs.count) + [0, 0] + [0, 0, 0, 0]
        let bodies = pgcs.map { pgc in pgcBytes(pgc, seconds: pgc.cells.reduce(0) { $0 + $1.seconds }) }
        var at = 8 + pgcs.count * 8
        for (i, body) in bodies.enumerated() { pgci += be32(Int64(0x8000_0000 | (i + 1) << 24)) + be32(Int64(at)); at += body.count }
        for body in bodies { pgci += body }
        put(&pgci, 4, be32(Int64(pgci.count - 1)))
        let pttSectors = padded(ptt), pgciSectors = padded(pgci)
        var mat = [UInt8](repeating: 0, count: sector)
        put(&mat, 0, Array("DVDVIDEO-VTS".utf8))
        let ifoSectors = 1 + pttSectors.count / sector + pgciSectors.count / sector
        put(&mat, 0x1C, be32(Int64(ifoSectors - 1)))
        put(&mat, 0xC4, be32(titleVOBSector))
        put(&mat, 0xC8, be32(1))
        put(&mat, 0xCC, be32(Int64(1 + pttSectors.count / sector)))
        mat[0x200] = 0x00 // NTSC 4:3
        put(&mat, 0x202, be16(2))
        put(&mat, 0x204, [0x04, 0x01] + Array("en".utf8) + [0, 1, 0, 0])
        put(&mat, 0x20C, [0x04, 0x01] + Array("ja".utf8) + [0, 3, 0, 0])
        put(&mat, 0x254, be16(2))
        put(&mat, 0x256, [0x01, 0] + Array("en".utf8) + [0, 1])
        put(&mat, 0x25C, [0x01, 0] + Array("zh".utf8) + [0, 1])
        return mat + pttSectors + pgciSectors
    }

    static func vmgIFO(titles: [(angles: Int, vts: Int, ttn: Int, start: Int64)]) -> [UInt8] {
        var mat = [UInt8](repeating: 0, count: sector)
        put(&mat, 0, Array("DVDVIDEO-VMG".utf8))
        put(&mat, 0xC4, be32(1))
        var table = be16(titles.count) + [0, 0] + be32(Int64(8 + titles.count * 12 - 1))
        for t in titles { table += [1, UInt8(t.angles)] + be16(2) + [0, 0, UInt8(t.vts), UInt8(t.ttn)] + be32(t.start) }
        return mat + padded(table)
    }

    // MARK: Subtitle packets

    static func readPTS(_ s: [UInt8], _ o: Int) -> Int64 { DVDExtract.pts(s, o) }

    static func ptsBytes(_ p: Int64) -> [UInt8] {
        [UInt8(0x21 | ((p >> 29) & 0x0E)), UInt8((p >> 22) & 0xFF), UInt8(((p >> 14) & 0xFE) | 1), UInt8((p >> 7) & 0xFF), UInt8(((p << 1) & 0xFE) | 1)]
    }

    /// One subtitle picture: a 16x4 white bar, shown for about 2.3 s.
    static func spu() -> [UInt8] {
        let rle: [UInt8] = [0, 1, 0, 1, 0, 1, 0, 1]
        let control1 = 4 + rle.count
        let commands: [UInt8] = [0x03, 0x01, 0x23, 0x04, 0xFF, 0xF0, 0x05, 0x06, 0x40, 0x73, 0x19, 0x01, 0x93, 0x06] + be16(4) + be16(8) + [0x01, 0xFF]
        let control2 = control1 + 4 + commands.count
        let body = rle + be16(0) + be16(control2) + commands + be16(200) + be16(control2) + [0x02, 0xFF]
        return be16(4 + body.count) + be16(control1) + body
    }

    /// Inserts subtitle packs into a VOB stream: (sub-stream id, seconds after the first video timestamp).
    static func injectSubtitles(_ vob: [UInt8], _ items: [(Int, Double)]) -> [UInt8] {
        let n = vob.count / sector
        var videoPTS: [(Int, Int64)] = []
        for i in 0..<n {
            let s = Array(vob[(i * sector)..<((i + 1) * sector)])
            for p in DVDExtract.packets(s) where p.streamID == 0xE0 { if let t = p.pts { videoPTS.append((i, t)) } }
        }
        guard let base = videoPTS.first?.1 else { return vob }
        var inserts: [Int: [[UInt8]]] = [:]
        for (sub, seconds) in items {
            let target = base + Int64(seconds * 90_000)
            let at = videoPTS.first { $0.1 >= target - 45_000 }?.0 ?? n - 1
            let packHeader = Array(vob[(at * sector)..<(at * sector + 14)])
            let payload = [UInt8(sub)] + spu()
            let pesHeader: [UInt8] = [0x81, 0x80, 5] + ptsBytes(target)
            let pes: [UInt8] = [0, 0, 1, 0xBD] + be16(pesHeader.count + payload.count) + pesHeader + payload
            let pad = sector - 14 - pes.count
            inserts[at, default: []].append(packHeader + pes + [0, 0, 1, 0xBE] + be16(pad - 6) + [UInt8](repeating: 0xFF, count: pad - 6))
        }
        var out: [UInt8] = []
        out.reserveCapacity(vob.count + items.count * sector)
        for i in 0..<n {
            for pack in inserts[i] ?? [] { out += pack }
            out += vob[(i * sector)..<((i + 1) * sector)]
        }
        return out
    }

    /// Sectors of navigation packs (VOBU starts).
    static func navSectors(_ vob: [UInt8]) -> [Int] {
        (0..<(vob.count / sector)).filter { i in DVDExtract.packets(Array(vob[(i * sector)..<((i + 1) * sector)])).contains { $0.streamID == 0xBF && $0.subStreamID == 0 } }
    }

    /// Splits a VOB into units of whole VOBUs starting at navigation packs, about `perUnit` VOBUs each.
    static func units(_ vob: [UInt8], perUnit: Int) -> [[UInt8]] {
        let navs = navSectors(vob)
        var starts = stride(from: 0, to: navs.count, by: perUnit).map { navs[$0] }
        if starts.first != 0 { starts[0] = 0 }
        let n = vob.count / sector
        return starts.enumerated().map { i, start in Array(vob[(start * sector)..<((i + 1 < starts.count ? starts[i + 1] : n) * sector)]) }
    }
}

extension DVDFixture {
    /// DVD disc image checks. Fixture VOBs from test.sh: dvd-main1.vob (6 s), dvd-main2.vob (4 s, its timestamps
    /// restart), dvd-angle2.vob (6 s, a second camera angle).
    @MainActor static func runChecks(fixture: URL, run: URL, engine: URL, check: (Bool, String) throws -> Void) throws {
        let fm = FileManager.default
        func bytes(_ name: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: fixture.appendingPathComponent(name))) }
        let main1 = injectSubtitles(try bytes("dvd-main1.vob"), [(0x20, 1.0), (0x21, 2.0)])
        let main2 = injectSubtitles(try bytes("dvd-main2.vob"), [(0x20, 1.0)])
        let decoy = try bytes("dvd-main2.vob") + [UInt8](repeating: 0x55, count: 6000 * sector)
        let n1 = Int64(main1.count / sector), n2 = Int64(main2.count / sector), nd = Int64(try bytes("dvd-main2.vob").count / sector)

        // Title 1: the film, two cells (6 s + 4 s), two chapters. Title 2: a decoy that loops the first cell five times.
        // Title 3 (second title set): 4 s, followed by far more VOB data than the film has.
        let pgcFilm = PGC(programs: [1, 2], cells: [Cell(seconds: 6, first: 0, last: n1 - 1), Cell(seconds: 4, first: n1, last: n1 + n2 - 1)])
        let pgcLoop = PGC(programs: [1], cells: Array(repeating: Cell(seconds: 6, first: 0, last: n1 - 1), count: 5))
        let titles1 = [Title(pgcn: 1, pgns: [1, 2]), Title(pgcn: 2, pgns: [1])]
        let ifoLength1 = Int64(vtsIFO(titles: titles1, pgcs: [pgcFilm, pgcLoop], titleVOBSector: 0).count / sector)
        let vts1 = vtsIFO(titles: titles1, pgcs: [pgcFilm, pgcLoop], titleVOBSector: ifoLength1)
        let pgcDecoy = PGC(programs: [1], cells: [Cell(seconds: 4, first: 0, last: nd - 1)])
        let ifoLength2 = Int64(vtsIFO(titles: [Title(pgcn: 1, pgns: [1])], pgcs: [pgcDecoy], titleVOBSector: 0).count / sector)
        let vts2 = vtsIFO(titles: [Title(pgcn: 1, pgns: [1])], pgcs: [pgcDecoy], titleVOBSector: ifoLength2)
        let vts1Start: Int64 = 32
        let vts2Start = vts1Start + ifoLength1 + n1 + n2
        // The manager's table gives a wrong start for title set 1, as some damaged or protected discs do.
        let vmg = vmgIFO(titles: [(1, 1, 1, 17), (1, 1, 2, 17), (1, 2, 1, vts2Start)])
        var image = [UInt8](repeating: 0, count: 16 * sector) + vmg
        image += [UInt8](repeating: 0, count: Int(vts1Start) * sector - image.count)
        image += vts1 + main1 + main2 + vts2 + decoy
        let iso = run.appendingPathComponent("dvd fixture.iso")
        try Data(image).write(to: iso)
        let plan = try DVDVideo.mainTitle(iso: iso, vmg: vmg) { $0 == 1 ? vts1 : $0 == 2 ? vts2 : nil }
        try check(plan.titleNumber == 1 && plan.extents == [DVDExtent(sector: vts1Start + ifoLength1, count: n1 + n2)], "DVD main title comes from the IFO cells, not the biggest VOB data or a looping decoy")
        try check(plan.seconds == 10 && plan.chapters == [0, 6], "DVD title running time and chapter starts come from the program chain")
        try check(plan.audio.map(\.language) == ["en", "ja"] && plan.audio.map(\.name) == ["", "Director's Comments"] && plan.audio.map(\.subStreamID) == [0x80, 0x81], "DVD audio languages, names and stream ids from the IFO")
        try check(plan.subtitles.map(\.language) == ["en", "zh"] && plan.subtitles.map(\.subStreamID) == [0x20, 0x21] && plan.palette[1] == 0xEBEBEB, "DVD subtitle streams and palette from the IFO")
        try check(plan.bytes == (n1 + n2) * Int64(sector) && plan.bytes < Int64(image.count), "DVD title size is the played data, never more than the disc image")

        // Import as Muxie does: probe the start of the title, then add IFO languages and the subtitle streams.
        let probeFolder = run.appendingPathComponent("dvd-probe")
        let head = try DVDExtract.extract(plan: plan, folder: probeFolder, limitBytes: 48 << 20)
        let probe = try Engine.identify(head.vob, engine: engine)
        let sourceID = UUID()
        var tracks = probe.tracks.filter { [TrackKind.video, .audio].contains($0.kind) }.map { MediaTrack(sourceID: sourceID, trackID: $0.id, kind: $0.kind!, codec: $0.codec, name: "", language: "und", isDefault: false, isForced: false, enabled: true, detail: "") }
        tracks = AppModel.dvdTracks(tracks, plan: plan, probe: probe, sourceID: sourceID)
        for i in tracks.indices { tracks[i].enabled = true }
        try check(tracks.map(\.kind.rawValue) == ["video", "audio", "audio", "subtitles", "subtitles"] && tracks.filter { $0.kind == .audio }.map(\.language) == ["en", "ja"], "DVD import lists video, IFO-labelled audio and the subtitle streams")
        let source = MediaSource(id: sourceID, url: head.vob, originURL: iso, container: "DVD-Video", byteSize: plan.bytes, dvd: plan)
        try check(ExportSpace.requiredBytes(mode: .mux, plan: ExportPlan(sources: [source], tracks: tracks)) == plan.bytes * 2, "DVD export space counts the title copy")
        let output = run.appendingPathComponent("dvd title.mkv")
        let note = try Engine.export(plan: ExportPlan(sources: [source], tracks: tracks), output: output, engine: engine, job: RunningJob()) { _ in }
        let result = try RunningJob().run(engine: engine, arguments: ["--ui-language", "en_US", "-J", output.path])
        let json = try JSONSerialization.jsonObject(with: result.1) as? [String: Any] ?? [:]
        let outTracks = json["tracks"] as? [[String: Any]] ?? []
        let types = outTracks.map { $0["type"] as? String ?? "" }
        let codecs = outTracks.map { $0["codec"] as? String ?? "" }
        let languages = outTracks.map { ($0["properties"] as? [String: Any])?["language"] as? String ?? "" }
        let duration = Double(((json["container"] as? [String: Any])?["properties"] as? [String: Any])?["duration"] as? Int64 ?? 0) / 1e9
        let chapterCount = ((json["chapters"] as? [[String: Any]])?.first?["num_entries"] as? Int) ?? 0
        try check(note == nil && types == ["video", "audio", "audio", "subtitles", "subtitles"] && codecs.suffix(2).allSatisfy { $0 == "VobSub" }, "DVD export keeps video, both audio tracks and both VobSub subtitles")
        try check(languages == ["und", "eng", "jpn", "eng", "chi"] && chapterCount == 2 && abs(duration - 10) < 0.3, "DVD export writes IFO languages, two chapters and the full 10 s (\(duration) s)")
        if let ffmpeg = ProcessInfo.processInfo.environment["FFMPEG"] {
            func times(_ stream: String) throws -> [Double] {
                let p = Process(); p.executableURL = URL(fileURLWithPath: ffmpeg)
                p.arguments = ["-nostdin", "-v", "error", "-i", output.path, "-map", stream, "-c", "copy", "-f", "framecrc", "-"]
                let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
                try p.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                let text = String(decoding: data, as: UTF8.self)
                let base = text.components(separatedBy: .newlines).first { $0.hasPrefix("#tb") }.flatMap { $0.split(separator: "/").last }.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 1000
                return text.components(separatedBy: .newlines).filter { !$0.hasPrefix("#") && !$0.isEmpty }.compactMap { line in
                    let fields = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    return fields.count > 2 ? Double(fields[2]).map { $0 / base } : nil
                }
            }
            let english = try times("0:s:0"), chinese = try times("0:s:1"), video = try times("0:v:0")
            let secondCell = video.sorted().dropFirst(180).first ?? 6
            try check(english.count == 2 && abs(english[0] - 1.0) < 0.15 && abs(english[1] - (secondCell + 1.0)) < 0.15 && chinese.count == 1 && abs(chinese[0] - 2.0) < 0.15, "DVD subtitles stay in sync across a timestamp reset (en \(english), zh \(chinese))")
        }
        let leftovers = try fm.contentsOfDirectory(atPath: run.path).filter { $0.hasSuffix(".partial.dvd") || $0.hasSuffix(".partial.mkv") }
        try check(leftovers.isEmpty, "DVD export removes its temporary title copy")

        // Two interleaved camera angles: only angle 1's units are read, by following the DSI unit pointers.
        let angleA = units(try bytes("dvd-main1.vob"), perUnit: 2), angleB = units(try bytes("dvd-angle2.vob"), perUnit: 2)
        let pairs = min(angleA.count, angleB.count)
        var unitsA = Array(angleA.prefix(pairs))
        let unitsB = Array(angleB.prefix(pairs))
        var region: [UInt8] = []
        for i in 0..<pairs {
            let lenA = Int64(unitsA[i].count / sector), lenB = Int64(unitsB[i].count / sector)
            guard DVDVideo.navigationDSI(Array(unitsA[i].prefix(sector))) != nil else { throw MuxError.message("FAIL: fixture angle units must start with a navigation pack") }
            put(&unitsA[i], 0x427, be16(0x4000 | 0x2000 | 0x1000))
            put(&unitsA[i], 0x429, be32(lenA - 1))
            put(&unitsA[i], 0x42D, be32(i + 1 < pairs ? lenA + lenB : 0x7FFF_FFFF))
            region += unitsA[i] + unitsB[i]
        }
        let regionEnd = Int64(region.count / sector) - 1
        let pgcAngles = PGC(programs: [1], cells: [Cell(category: 0x54, seconds: 6, first: 0, last: regionEnd), Cell(category: 0xD4, seconds: 6, first: Int64(unitsA[0].count / sector), last: regionEnd)])
        let ifoLength3 = Int64(vtsIFO(titles: [Title(pgcn: 1, pgns: [1])], pgcs: [pgcAngles], titleVOBSector: 0).count / sector)
        let vts3 = vtsIFO(titles: [Title(pgcn: 1, pgns: [1])], pgcs: [pgcAngles], titleVOBSector: ifoLength3)
        let vmg3 = vmgIFO(titles: [(2, 1, 1, 32)])
        var angleImage = [UInt8](repeating: 0, count: 16 * sector) + vmg3
        angleImage += [UInt8](repeating: 0, count: 32 * sector - angleImage.count)
        angleImage += vts3 + region
        let angleISO = run.appendingPathComponent("dvd angles.iso")
        try Data(angleImage).write(to: angleISO)
        let anglePlan = try DVDVideo.mainTitle(iso: angleISO, vmg: vmg3) { $0 == 1 ? vts3 : nil }
        let angleOut = try DVDExtract.extract(plan: anglePlan, folder: run.appendingPathComponent("dvd-angle"))
        let extracted = [UInt8](try Data(contentsOf: angleOut.vob))
        try check(pairs >= 2 && anglePlan.seconds == 6 && anglePlan.extents.count == pairs && extracted == unitsA.flatMap { $0 }, "DVD multi-angle title reads angle 1 only (\(pairs) interleaved units)")
        try? fm.removeItem(at: probeFolder)
    }
}

extension DVDFixture {
    /// A mountable UDF disc image with VIDEO_TS files; the IFO sector fields are patched to where hdiutil put the files.
    @MainActor static func mountedImageCheck(fixture: URL, run: URL, check: (Bool, String) throws -> Void) async throws {
        let fm = FileManager.default
        let main1 = injectSubtitles([UInt8](try Data(contentsOf: fixture.appendingPathComponent("dvd-main1.vob"))), [(0x20, 1.0)])
        let n1 = Int64(main1.count / sector)
        let pgc = PGC(programs: [1], cells: [Cell(seconds: 6, first: 0, last: n1 - 1)])
        let vtsPlaceholder = vtsIFO(titles: [Title(pgcn: 1, pgns: [1])], pgcs: [pgc], titleVOBSector: 0x0BAD_F00D)
        let vmg = vmgIFO(titles: [(1, 1, 1, 0x0BAD_BEEF)])
        let folder = run.appendingPathComponent("dvd-disc/VIDEO_TS", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(vmg).write(to: folder.appendingPathComponent("VIDEO_TS.IFO"))
        try Data(vtsPlaceholder).write(to: folder.appendingPathComponent("VTS_01_0.IFO"))
        try Data(main1).write(to: folder.appendingPathComponent("VTS_01_1.VOB"))
        let iso = run.appendingPathComponent("mounted dvd.iso")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-udf", "-udf-volume-name", "MUXIE_DVD", "-o", iso.path, folder.deletingLastPathComponent().path]
        try p.run(); p.waitUntilExit()
        var image = [UInt8](try Data(contentsOf: iso))
        func find(_ head: [UInt8]) -> Int? { stride(from: 0, to: image.count - sector, by: sector).first { Array(image[$0..<($0 + head.count)]) == head }.map { $0 / sector } }
        guard let ifoSector = find(Array(vtsPlaceholder.prefix(sector))), let vobSector = find(Array(main1.prefix(sector))) else { throw MuxError.message("FAIL: hdiutil layout") }
        put(&image, ifoSector * sector + 0xC4, be32(Int64(vobSector - ifoSector)))
        try Data(image).write(to: iso)
        try Data(image[(ifoSector * sector)..<((ifoSector * sector) + vtsPlaceholder.count)]).write(to: folder.appendingPathComponent("VTS_01_0.IFO"))
        // The files as the mounted volume shows them; the VMG's start sector is wrong, so the image is searched.
        let viaFolder = try BluRayISO.dvdMainTitle(iso: iso, mount: folder.deletingLastPathComponent())
        try check(viaFolder.extents == [DVDExtent(sector: Int64(vobSector), count: n1)] && viaFolder.subtitles.count == 2, "DVD title found from the volume's IFO files and located in the image")
        let model = AppModel()
        await model.importFiles([iso])
        if let error = model.error, error.contains("attach failed") || error.contains("Device not configured") {
            print("SKIP: hdiutil cannot attach disc images here (\(error.components(separatedBy: .newlines).last ?? ""))")
            return
        }
        try check(model.sources.count == 1 && model.sources[0].dvd != nil && model.tracks.map(\.kind.rawValue) == ["video", "audio", "audio", "subtitles", "subtitles"], "DVD ISO opens through a mount: IFO title, audio and subtitle tracks (\(model.error ?? ""))")
        for i in model.tracks.indices { model.tracks[i].enabled = model.tracks[i].kind != .subtitles || model.tracks[i].language == "en" }
        let out = run.appendingPathComponent("mounted dvd.mkv")
        let exported = await model.export(to: out)
        let probe = try Engine.identify(out, engine: Engine.executable!)
        try check(exported?.state == .done && probe.tracks.map(\.type) == ["video", "audio", "audio", "subtitles"] && model.isoMounts.isEmpty, "DVD ISO export through the app model writes the title and detaches (\(model.error ?? ""))")
        model.reset()
        // Both uses of one image share its device: the first to finish must not eject it.
        let first = try BluRayISO.attach(iso: iso), second = try BluRayISO.attach(iso: iso)
        BluRayISO.detach(first)
        let stillThere = fm.fileExists(atPath: second.mountPoint.appendingPathComponent("VIDEO_TS").path)
        BluRayISO.detach(second)
        try check(first.device == second.device && stillThere && !fm.fileExists(atPath: second.mountPoint.appendingPathComponent("VIDEO_TS").path), "A disc image used twice is ejected only after its last use")
    }
}
extension DVDFixture {
    @MainActor static func compressCheck(fixture: URL, run: URL, engine: URL, check: (Bool, String) throws -> Void) throws {
        let iso = run.appendingPathComponent("dvd fixture.iso")
        let image = [UInt8](try Data(contentsOf: iso))
        func ifo(_ start: Int, _ magic: String) -> [UInt8] {
            let s = stride(from: start, to: image.count, by: sector).first { String(bytes: image[$0..<($0 + 12)], encoding: .ascii) == magic }!
            return Array(image[s..<(s + 8 * sector)])
        }
        let vmg = ifo(16 * sector, "DVDVIDEO-VMG"), vts1 = ifo(32 * sector, "DVDVIDEO-VTS")
        let plan = try DVDVideo.mainTitle(iso: iso, vmg: vmg) { $0 == 1 ? vts1 : nil }
        let head = try DVDExtract.extract(plan: plan, folder: run.appendingPathComponent("dvd-probe-c"), limitBytes: 48 << 20)
        let probe = try Engine.identify(head.vob, engine: engine)
        let sourceID = UUID()
        var tracks = probe.tracks.filter { [TrackKind.video, .audio].contains($0.kind) }.map { MediaTrack(sourceID: sourceID, trackID: $0.id, kind: $0.kind!, codec: $0.codec, name: "", language: "und", isDefault: false, isForced: false, enabled: true, detail: "", audioChannels: $0.properties.audio_channels, isAAC: false, pixelHeight: 480) }
        tracks = AppModel.dvdTracks(tracks, plan: plan, probe: probe, sourceID: sourceID)
        for i in tracks.indices { tracks[i].enabled = true }
        let source = MediaSource(id: sourceID, url: head.vob, originURL: iso, container: "DVD-Video", byteSize: plan.bytes, dvd: plan)
        let out = run.appendingPathComponent("dvd compressed.mp4")
        let note = try Engine.exportCompressed(plan: ExportPlan(sources: [source], tracks: tracks), output: out, mkvmerge: engine, handbrake: Engine.handbrakeExecutable!, job: RunningJob()) { _ in }
        let outProbe = try Engine.identify(out, engine: engine)
        try check(outProbe.tracks.first?.codec.contains("HEVC") == true && outProbe.tracks.filter { $0.kind == .audio }.map { $0.properties.language ?? "" } == ["eng", "jpn"] && outProbe.tracks.filter { $0.kind == .subtitles }.isEmpty && (note ?? "").contains("Picture subtitles left out (2, VobSub)"), "DVD compress to MP4: audio languages kept, DVD picture subtitles left out with a note")
    }
}
