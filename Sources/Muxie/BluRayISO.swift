// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

private final class PipeDataBox: @unchecked Sendable { var data = Data() }

struct BluRayMount: Sendable, Equatable {
    var isoURL: URL
    var mountPoint: URL
    var device: String
    /// First clip of the main title. mkvmerge identifies this file; it must be a `.m2ts`, not the `.mpls` playlist:
    /// given a playlist, mkvmerge reports only the video track and chapters, so audio and subtitles would be lost.
    var mediaURL: URL
    /// The remaining clips of the main title, in playback order (appended to `mediaURL` with `+`).
    var extraParts: [URL] = []
    var inputBytes: Int64
    var isDVD = false
    /// DVD main title read from the IFO files; `mediaURL` is then a short probe copy of its start.
    var dvd: DVDTitlePlan? = nil
    var probeFolder: URL? = nil
}

enum BluRayISO {
    private static let persistenceKey = "isoMounts"
    private static let fm = FileManager.default

    /// Disc images are shared: attaching one that is already attached returns the same device, so each device counts its
    /// users and is ejected when the last one is done. The lock also covers the saved records.
    private static let mountLock = NSLock()
    private static var mountUsers: [String: Int] = [:]

    /// Ejects images left attached by a crash.
    static func recoverStaleMounts() {
        mountLock.lock(); defer { mountLock.unlock() }
        let records = storedRecords().filter { mountUsers[$0.device] == nil }
        guard !records.isEmpty, let info = try? runHdiutil(["info", "-plist"]) else { return }
        let stale = attachedDevices(records.map { ($0.device, $0.isoPath) }, hdiutilInfo: info)
        for record in records {
            if stale.contains(record.device) { ejectDevice(record.device) } else { forget(device: record.device) }
        }
    }

    /// The devices that still hold the image they were recorded with. macOS reuses disk numbers, so after a restart the
    /// recorded one can belong to another disk, which must be left alone.
    static func attachedDevices(_ records: [(device: String, isoPath: String)], hdiutilInfo: Data) -> Set<String> {
        guard let root = try? PropertyListSerialization.propertyList(from: hdiutilInfo, format: nil) as? [String: Any],
              let images = root["images"] as? [[String: Any]] else { return [] }
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        var imagePaths: [String: String] = [:]
        for image in images {
            guard let path = image["image-path"] as? String, let entities = image["system-entities"] as? [[String: Any]] else { continue }
            for device in entities.compactMap({ $0["dev-entry"] as? String }) { imagePaths[device] = resolved(path) }
        }
        return Set(records.filter { imagePaths[$0.device] == resolved($0.isoPath) }.map(\.device))
    }

    private static func mountImage(_ iso: URL) throws -> (device: String, mountPoint: URL) {
        mountLock.lock(); defer { mountLock.unlock() }
        let data = try runHdiutil(["attach", "-readonly", "-nobrowse", "-noverify", "-plist", iso.path])
        let attached = try parseAttachOutput(data, isoName: iso.lastPathComponent)
        mountUsers[attached.device, default: 0] += 1
        saveRecords(storedRecords().filter { $0.device != attached.device } + [Persisted(device: attached.device, isoPath: iso.path)])
        return attached
    }

    private static func release(_ device: String) {
        mountLock.lock(); defer { mountLock.unlock() }
        if let users = mountUsers[device], users > 1 { mountUsers[device] = users - 1; return }
        mountUsers[device] = nil
        ejectDevice(device)
    }

    /// Picks the largest `.mpls` file in `BDMV/PLAYLIST` (main-feature heuristic). Exposed for unit tests.
    static func longestPlaylist(under mount: URL) throws -> URL? {
        let playlist = mount.appendingPathComponent("BDMV/PLAYLIST", isDirectory: true)
        guard fm.fileExists(atPath: playlist.path) else { return nil }
        let entries = try fm.contentsOfDirectory(at: playlist, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
        return entries.compactMap { url -> (URL, Int64)? in
            guard url.pathExtension.lowercased() == "mpls" else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return (url, size)
        }.max(by: { lhs, rhs in
            // Longest running time wins; file size only breaks ties and covers playlists that cannot be parsed.
            let l = playlistSeconds(lhs.0), r = playlistSeconds(rhs.0)
            return l != r ? l < r : lhs.1 < rhs.1
        })?.0
    }

    struct PlayItem: Equatable {
        var clip: String
        var seconds: Double
    }

    /// Reads the PlayItems of an MPLS file: clip name (5 digits) and running time (45 kHz ticks). Returns nil if it is not a playlist.
    static func parsePlayItems(_ data: Data) -> [PlayItem]? {
        let b = [UInt8](data)
        guard b.count >= 12, Array(b[0..<4]) == Array("MPLS".utf8) else { return nil }
        func u32(_ o: Int) -> Int { (Int(b[o]) << 24) | (Int(b[o + 1]) << 16) | (Int(b[o + 2]) << 8) | Int(b[o + 3]) }
        func u16(_ o: Int) -> Int { (Int(b[o]) << 8) | Int(b[o + 1]) }
        let start = u32(8)
        guard start + 10 <= b.count else { return nil }
        let count = u16(start + 6)
        var p = start + 10
        var items: [PlayItem] = []
        for _ in 0..<count {
            guard p + 22 <= b.count else { return nil }
            let length = u16(p)
            guard length >= 20, let clip = String(bytes: b[(p + 2)..<(p + 7)], encoding: .ascii) else { return nil }
            let inTime = u32(p + 14), outTime = u32(p + 18)
            items.append(PlayItem(clip: clip, seconds: Double(max(0, outTime - inTime)) / 45_000))
            p += length + 2
        }
        return items.isEmpty ? nil : items
    }

    static func playlistSeconds(_ mpls: URL) -> Double {
        guard let data = try? Data(contentsOf: mpls), let items = parsePlayItems(data) else { return 0 }
        return items.reduce(0) { $0 + $1.seconds }
    }

    /// The `.m2ts` clips of the main title in playback order. Uses the main playlist when every clip it names exists and
    /// no clip repeats (a repeat would need in/out trimming, which appending cannot do); otherwise the largest clip.
    static func mainClips(under mount: URL) throws -> [URL] {
        let stream = mount.appendingPathComponent("BDMV/STREAM", isDirectory: true)
        if let mpls = try longestPlaylist(under: mount), let data = try? Data(contentsOf: mpls), let items = parsePlayItems(data) {
            let urls = items.map { stream.appendingPathComponent($0.clip + ".m2ts") }
            if Set(urls).count == urls.count, urls.allSatisfy({ fm.fileExists(atPath: $0.path) }) { return urls }
        }
        if let feature = try largestM2TS(under: mount) { return [feature.url] }
        return []
    }

    static func attach(iso: URL) throws -> BluRayMount {
        let (device, mountPoint) = try mountImage(iso)
        let layout = classifyVolume(at: mountPoint)
        let clips: [URL]
        var dvd: DVDTitlePlan?
        var probeFolder: URL?
        do {
            switch layout {
            case .unknown:
                throw MuxError.message("Unrecognized disc image.")
            case .dvd:
                let plan = try dvdMainTitle(iso: iso, mount: mountPoint)
                let folder = fm.temporaryDirectory.appendingPathComponent("Muxie DVD probe \(UUID().uuidString)", isDirectory: true)
                probeFolder = folder
                // mkvmerge identifies the tracks from the start of the title; the full title is copied at export.
                let head = try DVDExtract.extract(plan: plan, folder: folder, limitBytes: 48 << 20)
                if head.scrambledPackets > 0 { throw MuxError.message("This DVD image is encrypted (CSS). Muxie does not decrypt discs.") }
                dvd = plan
                clips = [head.vob]
            case .bluRay:
                clips = try mainClips(under: mountPoint)
                if clips.isEmpty { throw MuxError.message("No Blu-ray playlist or feature file was found on this disc image.") }
            }
        } catch {
            if let probeFolder { try? fm.removeItem(at: probeFolder) }
            release(device)
            throw error
        }
        if let dvd {
            return BluRayMount(isoURL: iso, mountPoint: mountPoint, device: device, mediaURL: clips[0], inputBytes: dvd.bytes, isDVD: true, dvd: dvd, probeFolder: probeFolder)
        }
        let clipBytes = clips.reduce(Int64(0)) { $0 + fileBytes($1) }
        let isoBytes = (try? iso.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return BluRayMount(isoURL: iso, mountPoint: mountPoint, device: device, mediaURL: clips[0], extraParts: Array(clips.dropFirst()), inputBytes: clipBytes > 0 ? clipBytes : isoBytes)
    }

    private static func fileBytes(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }

    /// The DVD main title, chosen and laid out from the IFO navigation files (as a DVD player or MakeMKV does),
    /// never from VOB file sizes: those can overlap or point past the end of the image.
    static func dvdMainTitle(iso: URL, mount: URL) throws -> DVDTitlePlan {
        guard let videoTS = childDirectory(named: "VIDEO_TS", in: mount) else { throw MuxError.message("No DVD title was found on this disc image.") }
        func read(_ name: String) -> [UInt8]? {
            guard let file = childFile(named: name, in: videoTS) ?? childFile(named: name.replacingOccurrences(of: ".IFO", with: ".BUP"), in: videoTS),
                  let data = try? Data(contentsOf: file) else { return nil }
            return [UInt8](data)
        }
        guard let vmg = read("VIDEO_TS.IFO") else { throw MuxError.message("VIDEO_TS.IFO cannot be read from this disc image.") }
        return try DVDVideo.mainTitle(iso: iso, vmg: vmg) { read(String(format: "VTS_%02d_0.IFO", $0)) }
    }

    private static func childFile(named name: String, in folder: URL) -> URL? {
        guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return entries.first { $0.lastPathComponent.uppercased() == name }
    }

    private static func childDirectory(named name: String, in folder: URL) -> URL? {
        guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return entries.first { $0.lastPathComponent.uppercased() == name }
    }

    /// `hdiutil attach -plist` prints a dictionary whose `system-entities` array lists the whole disk and
    /// every partition/volume; only the volume entity carries `mount-point`. Older/odd outputs may be a bare array.
    static func parseAttachOutput(_ data: Data, isoName: String) throws -> (device: String, mountPoint: URL) {
        let root = try? PropertyListSerialization.propertyList(from: data, format: nil)
        let entities: [[String: Any]]
        if let dict = root as? [String: Any], let list = dict["system-entities"] as? [[String: Any]] { entities = list }
        else if let list = root as? [[String: Any]] { entities = list }
        else { throw MuxError.message(String(format: "Could not mount %@.", isoName)) }
        let devices = entities.compactMap { ($0["dev-entry"] as? String) ?? ($0["device"] as? String) }
        let wholeDisk = devices.min(by: { $0.count < $1.count })
        let mountPath = entities.compactMap { $0["mount-point"] as? String }.first
        guard let wholeDisk, let mountPath else {
            if let wholeDisk, mountUsers[wholeDisk] == nil { ejectDevice(wholeDisk) }
            throw MuxError.message(String(format: "Could not mount %@.", isoName))
        }
        return (wholeDisk, URL(fileURLWithPath: mountPath, isDirectory: true))
    }

    static func detach(_ mount: BluRayMount) {
        if let folder = mount.probeFolder { try? fm.removeItem(at: folder) }
        release(mount.device)
    }

    private enum VolumeKind { case bluRay, dvd, unknown }

    private static func classifyVolume(at mount: URL) -> VolumeKind {
        let bdmv = mount.appendingPathComponent("BDMV")
        let stream = bdmv.appendingPathComponent("STREAM")
        if fm.fileExists(atPath: stream.path) { return .bluRay }
        if childDirectory(named: "VIDEO_TS", in: mount) != nil { return .dvd }
        return .unknown
    }

    private static func largestM2TS(under mount: URL) throws -> (url: URL, bytes: Int64)? {
        let stream = mount.appendingPathComponent("BDMV/STREAM")
        let entries = try fm.contentsOfDirectory(at: stream, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
        return entries.compactMap { url -> (URL, Int64)? in
            guard url.pathExtension.lowercased() == "m2ts" else { return nil }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return (url, size)
        }.max(by: { $0.1 < $1.1 }).map { ($0.0, $0.1) }
    }

    private static func runHdiutil(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ["/usr/bin/hdiutil", "/usr/sbin/hdiutil"].first { fm.isExecutableFile(atPath: $0) } ?? "/usr/bin/hdiutil")
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Drain both pipes before waiting: a child blocked on a full pipe never exits.
        let errorBox = PipeDataBox()
        let errorRead = DispatchGroup()
        errorRead.enter()
        DispatchQueue.global(qos: .utility).async {
            errorBox.data = err.fileHandleForReading.readDataToEndOfFile()
            errorRead.leave()
        }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        errorRead.wait()
        process.waitUntilExit()
        let errorText = String(decoding: errorBox.data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MuxError.message(detail.isEmpty ? "hdiutil failed." : detail)
        }
        return output
    }

    private static func ejectDevice(_ device: String) {
        _ = try? runHdiutil(["detach", device, "-force"])
        forget(device: device)
    }

    private struct Persisted: Codable {
        var device: String
        var isoPath: String
    }

    private static func storedRecords() -> [Persisted] {
        guard let data = UserDefaults.standard.data(forKey: persistenceKey),
              let records = try? JSONDecoder().decode([Persisted].self, from: data) else { return [] }
        return records
    }

    private static func saveRecords(_ records: [Persisted]) {
        let data = try? JSONEncoder().encode(records)
        UserDefaults.standard.set(data, forKey: persistenceKey)
    }

    private static func forget(device: String) {
        saveRecords(storedRecords().filter { $0.device != device })
    }

    static func bytesDescription(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
