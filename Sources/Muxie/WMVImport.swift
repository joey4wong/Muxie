// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

enum WMVImport {
    static func isWMV(_ url: URL) -> Bool { url.pathExtension.lowercased() == "wmv" }

    static var ffmpegExecutable: URL? {
        var candidates: [String] = []
        if let root = ProcessInfo.processInfo.environment["MUXIE_BIN_DIR"] {
            candidates.append((root as NSString).appendingPathComponent("ffmpeg"))
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("bin/ffmpeg").path {
            candidates.append(bundled)
        }
        // Developer builds can use a locally installed copy; releases include their own.
        candidates += ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        return candidates.map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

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

    /// Only changes the container. An unsupported source track fails rather than silently re-encoding or dropping it.
    static func remux(_ input: URL, to output: URL, job: RunningJob = RunningJob()) throws {
        guard let ffmpeg = ffmpegExecutable else { throw MuxError.message("The bundled FFmpeg is missing. Reinstall Muxie to open WMV files.") }
        try verifySpace(inputs: [input])
        TempFileRegistry.register(output)
        do {
            let result = try job.run(engine: ffmpeg, arguments: ["-nostdin", "-hide_banner", "-loglevel", "error", "-i", input.path, "-map", "0", "-c", "copy", "-y", output.path])
            guard result.0 == 0, FileManager.default.fileExists(atPath: output.path) else {
                let detail = String(decoding: result.1, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw MuxError.message("Cannot import \(input.lastPathComponent) without changing its tracks.\n\(detail)")
            }
        } catch {
            remove(output)
            throw error
        }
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
