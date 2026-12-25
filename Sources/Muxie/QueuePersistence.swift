// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

struct PersistedQueue: Codable, Equatable {
    var jobs: [PersistedQueueJob]
    var hold: Bool
    var resumePending: Bool
}

struct PersistedQueueJob: Codable, Equatable {
    var job: QueueJob
    var wasInterrupted: Bool
}

enum QueuePersistence {
    static var fileURL: URL { TempFileRegistry.supportDirectory.appendingPathComponent("queue.json") }

    static func save(jobs: [QueueJob], hold: Bool, resumePending: Bool) {
        guard !jobs.isEmpty else { clear(); return }
        try? FileManager.default.createDirectory(at: TempFileRegistry.supportDirectory, withIntermediateDirectories: true)
        let persisted = PersistedQueue(jobs: jobs.map { PersistedQueueJob(job: $0, wasInterrupted: $0.isRunning || $0.isPaused) }, hold: hold, resumePending: resumePending)
        guard let data = try? JSONEncoder().encode(persisted) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// The saved queue. A job saved as running or paused was cut off by a quit or a crash: no process is behind it any
    /// more, so it comes back as a waiting job marked as interrupted.
    static func load() -> PersistedQueue? {
        guard let data = try? Data(contentsOf: fileURL), var queue = try? JSONDecoder().decode(PersistedQueue.self, from: data) else { return nil }
        for index in queue.jobs.indices where queue.jobs[index].job.isRunning || queue.jobs[index].job.isPaused {
            queue.jobs[index].wasInterrupted = true
            queue.jobs[index].job.state = .queued
            queue.jobs[index].job.progressPhase = nil
            queue.jobs[index].job.progressFPS = nil
            queue.jobs[index].job.progressETA = nil
        }
        return queue
    }

    static func clear() { try? FileManager.default.removeItem(at: fileURL) }
}
