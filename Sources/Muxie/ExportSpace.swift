// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

enum ExportSpace {
    /// Conservative compressed output size as a fraction of checked input bytes (tunable).
    static let compressOutputRatio: Double = 0.5

    static func checkedInputBytes(plan: ExportPlan) -> Int64 {
        let active = Set(plan.tracks.filter(\.enabled).map(\.sourceID))
        return plan.sources.filter { active.contains($0.id) }.reduce(Int64(0)) { $0 + $1.byteSize }
    }

    /// Free space an export needs on the output's disk. `compressTarget` is the Compress target size, when one is set:
    /// the output is then about that size instead of the conservative estimate.
    static func requiredBytes(mode: ExportMode, plan: ExportPlan, compressTarget: Int64? = nil) -> Int64 {
        // A DVD title is copied out of the disc image next to the output before mkvmerge reads it.
        let discCopy = plan.sources.filter { $0.dvd != nil }.reduce(Int64(0)) { $0 + $1.byteSize }
        let input = checkedInputBytes(plan: plan) + discCopy
        switch mode {
        case .mux:
            return input
        case .mp4:
            // The MKV staging copy and the MP4 exist side by side until the MP4 is verified.
            return input * 2
        case .compress:
            let estimate = compressTarget.map { Int64(Double($0) * 1.05) } ?? Int64((Double(input) * compressOutputRatio).rounded(.up))
            let staging = Int64((Double(input) * 0.20).rounded(.up))
            return input + max(estimate, 1) + staging
        }
    }

    static func spaceErrorMessage(required: Int64, available: Int64) -> String {
        String(format: "This export needs about %@ free on this disk; %@ is available.", BluRayISO.bytesDescription(required), BluRayISO.bytesDescription(available))
    }

    static func verifySpace(mode: ExportMode, plan: ExportPlan, destination: URL, compressTarget: Int64? = nil) throws {
        let fsAttrs = try FileManager.default.attributesOfFileSystem(forPath: destination.path)
        let freeBytes = (fsAttrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let required = requiredBytes(mode: mode, plan: plan, compressTarget: compressTarget)
        guard freeBytes >= required else {
            throw MuxError.message(spaceErrorMessage(required: required, available: freeBytes))
        }
    }
}
