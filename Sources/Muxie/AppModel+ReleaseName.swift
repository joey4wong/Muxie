// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

extension AppModel {
    /// Release-style file name for a Compress export (see ReleaseName); nil in other modes or without a year.
    func sceneName(from baseName: String) -> String? {
        guard exportMode == .compress else { return nil }
        let video = tracks.first { $0.kind == .video && $0.enabled }
        return ReleaseName(
            baseName: baseName,
            videoHeight: video?.pixelHeight ?? 1080,
            videoWidth: video?.pixelWidth,
            hdr: video?.hdrBadge,
            hasAudio: tracks.contains { $0.enabled && $0.kind == .audio },
            encoder: CompressEncoder.current,
            fromISO: sources.first?.originURL?.pathExtension.lowercased() == "iso",
            fromDVD: sources.first.flatMap { isoMounts[$0.id]?.isDVD } ?? false,
            group: Preferences.releaseGroup
        ).fileName
    }
}
