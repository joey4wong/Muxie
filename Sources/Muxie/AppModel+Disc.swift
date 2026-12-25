// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

extension AppModel {
    func detachAllISO() {
        for mount in isoMounts.values { BluRayISO.detach(mount) }
        isoMounts = [:]
    }
    func detachQueueISO(jobID: UUID) {
        for mount in (queueISOMounts.removeValue(forKey: jobID) ?? [:]).values { BluRayISO.detach(mount) }
    }
    func ensureQueueISOMounted(jobID: UUID, sources: inout [MediaSource]) async throws {
        for index in sources.indices {
            guard let iso = sources[index].originURL, iso.pathExtension.lowercased() == "iso", queueISOMounts[jobID]?[sources[index].id] == nil else { continue }
            let sourceID = sources[index].id
            let mount = try await Task.detached(priority: .userInitiated) { try BluRayISO.attach(iso: iso) }.value
            queueISOMounts[jobID, default: [:]][sourceID] = mount
            sources[index].url = mount.mediaURL
            sources[index].byteSize = mount.inputBytes
            sources[index].appendedParts = mount.extraParts
            sources[index].dvd = mount.dvd
        }
    }
}
