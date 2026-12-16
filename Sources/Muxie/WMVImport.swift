// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Windows Media (ASF) files: mkvmerge cannot read them, so the bundled FFmpeg copies their tracks into a temporary MKV
/// without re-encoding. Opening a file copies only its first seconds, enough to list the tracks; a queued export copies
/// the whole file when it runs.
enum WMVImport {
    static let extensions: Set<String> = ["wmv", "asf"]
    /// Seconds copied when a file is opened. The track list comes from the ASF header, so a short copy has every track.
    static let probeSeconds = 10

    static func isWMV(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// The same bundled FFmpeg the MP4 export uses; never one installed elsewhere on the Mac.
    static var ffmpegExecutable: URL? { Engine.ffmpegExecutable }

    static func stagingURL() throws -> URL {
        let directory = TempFileRegistry.supportDirectory.appendingPathComponent("WMV", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(".muxie-wmv-\(UUID().uuidString).partial.mkv")
    }

    /// Check the cache volume before writing any large staging files. When the export shares that volume,
    /// reserve its estimated output/staging space too, rather than discovering a shortage after remuxing.
    static func verifySpace(inputs: [URL], outputDirectory: URL? = nil, exportBytes: Int64 = 0) throws {
        guard !inputs.isEmpty else { return }
        let fm = FileManager.default
        let cache = TempFileRegistry.supportDirectory.appendingPathComponent("WMV", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let cacheAttrs = try fm.attributesOfFileSystem(forPath: cache.path)
        let inputBytes = inputs.reduce(Int64(0)) { total, url in
            let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return total.addingReportingOverflow(bytes).overflow ? Int64.max : total + bytes
        }
        let overhead = max(inputBytes / 20, 16 * 1024 * 1024)
        let sameVolume: Bool
        if let outputDirectory {
            let outputAttrs = try fm.attributesOfFileSystem(forPath: outputDirectory.path)
            sameVolume = (cacheAttrs[.systemNumber] as? NSNumber) == (outputAttrs[.systemNumber] as? NSNumber)
        } else {
            sameVolume = false
        }
        let (remuxNeed, remuxOverflow) = inputBytes.addingReportingOverflow(overhead)
        let (combined, combinedOverflow) = remuxNeed.addingReportingOverflow(sameVolume ? exportBytes : 0)
        let required = remuxOverflow || combinedOverflow ? Int64.max : combined
        let available = (cacheAttrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard available >= required else {
            throw MuxError.message("WMV import needs about \(BluRayISO.bytesDescription(required)) free on the temporary storage disk; \(BluRayISO.bytesDescription(available)) is available.")
        }
    }

    /// Video (not cover art), audio and subtitle streams. ASF data streams such as script commands are not tracks and
    /// MKV cannot hold them, so they are left out instead of failing the import.
    static func remuxArguments(input: URL, output: URL, probe: Bool) -> [String] {
        var args = ["-nostdin", "-hide_banner", "-loglevel", "error", "-i", input.path,
                    "-map", "0:V?", "-map", "0:a?", "-map", "0:s?", "-c", "copy"]
        if probe { args += ["-t", String(probeSeconds)] }
        return args + ["-progress", "pipe:1", "-nostats", "-y", output.path]
    }

    /// Only changes the container. A source track MKV cannot hold fails the import rather than being re-encoded or dropped.
    /// `probe` copies just the first seconds (for listing tracks when a file is opened).
    static func remux(_ input: URL, to output: URL, probe: Bool = false, job: RunningJob = RunningJob(), progress: @escaping @Sendable (JobProgress) -> Void = { _ in }) throws {
        guard let ffmpeg = ffmpegExecutable else { throw MuxError.message("The bundled FFmpeg is missing. Reinstall Muxie to open WMV files.") }
        if !probe { try verifySpace(inputs: [input]) }
        let durationNs = probe ? 0 : self.durationNs(of: input, ffmpeg: ffmpeg, job: job)
        TempFileRegistry.register(output)
        do {
            let result = try job.runFFmpeg(engine: ffmpeg, arguments: remuxArguments(input: input, output: output, probe: probe), durationNs: durationNs, progress: progress)
            guard result.0 == 0, FileManager.default.fileExists(atPath: output.path) else {
                let detail = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
                throw MuxError.message("Cannot import \(input.lastPathComponent) without changing its tracks.\n\(detail)")
            }
        } catch {
            remove(output)
            throw error
        }
    }

    /// Length of the file from FFmpeg's header summary, for remux progress; 0 when it cannot be read.
    static func durationNs(of input: URL, ffmpeg: URL, job: RunningJob) -> Int64 {
        guard let result = try? job.runFFmpeg(engine: ffmpeg, arguments: ["-nostdin", "-hide_banner", "-i", input.path], durationNs: 0, progress: { _ in }) else { return 0 }
        return parseDuration(result.1) ?? 0
    }

    /// "  Duration: 01:02:03.45, start: ..." -> nanoseconds.
    static func parseDuration(_ text: String) -> Int64? {
        guard let range = text.range(of: "Duration: ") else { return nil }
        let token = text[range.upperBound...].prefix { $0 != "," && !$0.isNewline }
        let parts = token.split(separator: ":")
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
        let seconds = h * 3600 + m * 60 + s
        return seconds > 0 ? Int64(seconds * 1_000_000_000) : nil
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        TempFileRegistry.unregister(url)
    }

    static func removeImports(_ sources: [MediaSource]) {
        for source in sources where source.originURL.map(isWMV) == true && source.url != source.originURL {
            remove(source.url)
        }
    }
}
