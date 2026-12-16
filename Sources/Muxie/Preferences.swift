// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// User settings (Muxie > Settings…), stored in the app's defaults.
enum Preferences {
    static let releaseGroupKey = "releaseGroup"
    static let subtitleLanguagesKey = "autoSubtitleLanguages"
    static let appearanceKey = "appearance"
    /// The defaults keep Muxie's behaviour before these became settings.
    static let defaultReleaseGroup = "Joey"
    static let defaultSubtitleLanguages = "en, zh"

    /// Group tag at the end of a release-style file name (Title.Year...AAC.<tag>.mp4); empty leaves it off.
    static var releaseGroup: String {
        get { UserDefaults.standard.string(forKey: releaseGroupKey) ?? defaultReleaseGroup }
        set { UserDefaults.standard.set(newValue, forKey: releaseGroupKey) }
    }

    /// Subtitle languages checked automatically when a video is opened, in order (one track per language).
    static var subtitleLanguages: [String] { parseLanguages(UserDefaults.standard.string(forKey: subtitleLanguagesKey) ?? defaultSubtitleLanguages) }

    /// "en, zh-Hans; ja" -> ["en", "zh", "ja"]: two-letter base languages, duplicates removed.
    static func parseLanguages(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " })
            .compactMap { LanguageTag.base(String($0)) }
            .filter { seen.insert($0).inserted }
    }

    /// Light, dark or the system setting.
    enum Appearance: String, CaseIterable, Identifiable {
        case dark, light, system
        var id: String { rawValue }
        var label: String {
            switch self {
            case .dark: return L10n.string("Dark")
            case .light: return L10n.string("Light")
            case .system: return L10n.string("Use System Setting")
            }
        }
    }
}
