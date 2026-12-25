// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

struct TempFileRecord: Codable, Equatable {
    var path: String
    var pid: Int32
}

enum TempFileRegistry {
    private static let fileName = "temp-files.json"
    private static let fm = FileManager.default

    static var supportDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["MUXIE_APP_SUPPORT"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Muxie", isDirectory: true)
    }

    static var registryURL: URL { supportDirectory.appendingPathComponent(fileName) }

    static func isManagedPartialFileName(_ name: String) -> Bool {
        (name.hasPrefix(".muxie-") || name.hasPrefix("Muxie temp - ")) && (name.hasSuffix(".partial.mkv") || name.hasSuffix(".partial.mp4") || name.hasSuffix(".partial.dvd"))
    }

    static func register(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard isManagedPartialFileName(url.lastPathComponent) else { return }
        update { records in
            records.removeAll { $0.path == path }
            records.append(TempFileRecord(path: path, pid: ProcessInfo.processInfo.processIdentifier))
        }
    }

    static func unregister(_ url: URL) {
        let path = url.standardizedFileURL.path
        update { $0.removeAll { $0.path == path } }
    }

    /// Exports and imports register files from several threads: each change reads and writes the list as one step.
    private static let lock = NSLock()
    private static func update(_ change: (inout [TempFileRecord]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var records = load()
        change(&records)
        save(records)
    }

    /// Deletes a temporary file or folder, then forgets it (a record left by a crash in between is cleaned up later).
    static func discard(_ url: URL) {
        try? fm.removeItem(at: url)
        unregister(url)
    }

    static func load() -> [TempFileRecord] {
        guard let data = try? Data(contentsOf: registryURL),
              let records = try? JSONDecoder().decode([TempFileRecord].self, from: data) else { return [] }
        return records
    }

    static func save(_ records: [TempFileRecord]) {
        try? fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: registryURL, options: .atomic)
    }

    static func isProcessRunning(pid: Int32) -> Bool {
        if pid == ProcessInfo.processInfo.processIdentifier { return true }
        return kill(pid, 0) == 0
    }

    /// Deletes files left by a run that did not end normally. Files on a disk that is not connected are kept for later.
    static func cleanupStale() {
        var gone = Set<String>()
        for record in load() where !isProcessRunning(pid: record.pid) {
            let url = URL(fileURLWithPath: record.path)
            if fm.fileExists(atPath: record.path) {
                guard isManagedPartialFileName(url.lastPathComponent) else { continue }
                try? fm.removeItem(at: url)
                if !fm.fileExists(atPath: record.path) { gone.insert(record.path) }
            } else if isVolumeConnected(url) {
                gone.insert(record.path)
            }
        }
        update { $0.removeAll { gone.contains($0.path) } }
    }

    /// False for a path on an external disk (/Volumes/<name>/...) that is not mounted now.
    static func isVolumeConnected(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return true }
        return fm.fileExists(atPath: "/Volumes/" + parts[2])
    }
}
