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

    /// Only changes the container. An unsupported source track fails rather than silently re-encoding or dropping it.
    static func remux(_ input: URL, to output: URL, job: RunningJob = RunningJob()) throws {
        guard let ffmpeg = ffmpegExecutable else { throw MuxError.message("The bundled FFmpeg is missing. Reinstall Muxie to open WMV files.") }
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
