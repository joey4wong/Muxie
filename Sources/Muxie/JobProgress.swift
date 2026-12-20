// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

enum ExportPhase: String, Sendable, Codable {
    case prepare, encode, finalize, mux
}

struct JobProgress: Sendable {
    var value: Double
    var phase: ExportPhase?
    var fps: Double?
    var etaSeconds: TimeInterval?

    static func fraction(_ value: Double) -> JobProgress { JobProgress(value: value, phase: nil, fps: nil, etaSeconds: nil) }

    /// This step's progress as the share `start...end` of the whole job, relabelled with `phase` when one is given.
    func scaled(_ start: Double, _ end: Double, phase: ExportPhase? = nil) -> JobProgress {
        var copy = self
        copy.value = start + value * (end - start)
        if let phase { copy.phase = phase }
        return copy
    }
}
