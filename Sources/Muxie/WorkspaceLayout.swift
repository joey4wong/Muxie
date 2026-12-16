// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

enum WorkspaceLayout {
    static let rowHeight: CGFloat = 60
    static let rowSpacing: CGFloat = 8
    static let filterHeight: CGFloat = 32
    static let listInsets: CGFloat = 36
    static let filterGap: CGFloat = 12
    /// Top of the inspector card = top of the first track row (list padding + filter bar + gap).
    static var inspectorTopInset: CGFloat { listInsets / 2 + filterHeight + filterGap }
    static let paginationHeight: CGFloat = 32
    static let exportHeight: CGFloat = 138
    static let activityHeight: CGFloat = 72
    static let chromeAllowance: CGFloat = 60
    /// Height the side inspector needs for a track's fields (padding 18 + header 41, then 14-point gaps between
    /// Name 43, Language 43, divider, Default 18; audio and subtitles add the delay/drift block 94, subtitles Forced 18).
    /// Shorter windows show the inspector as a sheet instead.
    static func inspectorHeight(kind: TrackKind?) -> CGFloat {
        // Typed one step at a time: a single literal sum took the type checker too long.
        let header: CGFloat = 36 + 41
        let fields: CGFloat = (14 + 43) + (14 + 43)
        let flags: CGFloat = (14 + 1) + (14 + 18)
        let common = header + fields + flags
        let sync: CGFloat = 14 + 94
        let forced: CGFloat = 14 + 18
        switch kind {
        case .audio: return common + sync
        case .subtitles: return common + sync + forced
        default: return common
        }
    }

    static func trackSectionHeight(rows: Int, pagination: Bool = false) -> CGFloat {
        let count = max(1, rows)
        return listInsets + filterHeight + filterGap
            + CGFloat(count) * rowHeight + CGFloat(count - 1) * rowSpacing
            + (pagination ? paginationHeight : 0)
    }
    static func minimumContentHeight(rows: Int, pagination: Bool = false) -> CGFloat {
        trackSectionHeight(rows: rows, pagination: pagination) + exportHeight + activityHeight
    }
    static func pageCapacity(screenHeight: CGFloat, pagination: Bool = false) -> Int {
        let fixed = minimumContentHeight(rows: 1, pagination: pagination) - rowHeight + chromeAllowance
        return max(1, Int(floor((screenHeight - fixed + rowSpacing) / (rowHeight + rowSpacing))))
    }
}
