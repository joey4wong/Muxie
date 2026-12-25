// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Release-style name for a compressed film, e.g. Title.Year.1080p.BluRay.x265.10bit.AAC.Group.mp4
/// (4K or 1440p in place of 1080p for larger pictures). Nil when no year can be found in the source file name.
struct ReleaseName {
    var baseName: String
    var videoHeight: Int
    var videoWidth: Int? = nil
    var hdr: HDRBadge?
    var hasAudio: Bool
    var encoder: CompressEncoder
    var fromISO = false
    var fromDVD = false
    /// Group tag, the last dot-separated part of the name (spaces removed); empty leaves it off.
    var group: String

    var fileName: String? {
        let cleaned = baseName.replacingOccurrences(of: "-compressed", with: "").replacingOccurrences(of: "-muxie", with: "")
        let words = cleaned.split(whereSeparator: { " ._()[]".contains($0) }).map(String.init)
        guard let yearIndex = words.lastIndex(where: Self.isYear), yearIndex > 0 else { return nil }
        let title = words[..<yearIndex].map(Self.clean).filter { !$0.isEmpty }.joined(separator: ".")
        guard !title.isEmpty else { return nil }
        var parts = [title, words[yearIndex], resolution]
        if let sourceTag { parts.append(sourceTag) }
        if let hdrTag { parts.append(hdrTag) }
        parts += [encoder == .hardware ? "HEVC" : "x265", "10bit"]
        if hasAudio { parts.append("AAC") }
        let tag = Self.clean(group.filter { !$0.isWhitespace })
        if !tag.isEmpty { parts.append(tag) }
        return parts.joined(separator: ".") + ".mp4"
    }

    static func isYear(_ word: String) -> Bool {
        word.count == 4 && word.allSatisfy(\.isNumber) && (word.hasPrefix("19") || word.hasPrefix("20"))
    }
    private static let unsafe = CharacterSet(charactersIn: "/:\\*?\"<>|,'\u{2019}!")
    static func clean(_ word: String) -> String { String(word.unicodeScalars.filter { !unsafe.contains($0) }) }

    var resolution: String {
        switch CompressProfile(height: videoHeight, width: videoWidth) {
        case .uhd: return "4K"
        case .qhd: return "1440p"
        case .hd:
            // Letterboxed pictures have fewer lines than their class: 1920 × 800 is 1080p, 1280 × 536 is 720p.
            let width = videoWidth ?? 0
            if videoHeight > 720 || width > 1280 { return "1080p" }
            return videoHeight > 576 || width > 1024 ? "720p" : "\(videoHeight)p"
        }
    }

    var hdrTag: String? {
        switch hdr {
        case .dolbyVision: return "DV"
        case .hdr10Plus, .hdr10: return "HDR"
        case .hlg: return "HLG"
        case nil: return nil
        }
    }

    var sourceTag: String? {
        if fromISO { return fromDVD ? "DVD" : "BluRay" }
        let upper = baseName.uppercased()
        if upper.contains("WEB-DL") || upper.contains("WEBDL") { return "WEB-DL" }
        if upper.contains("WEBRIP") { return "WEBRip" }
        if upper.contains("HDTV") { return "HDTV" }
        if upper.contains("BLURAY") || upper.contains("BLU-RAY") { return "BluRay" }
        return nil
    }
}
