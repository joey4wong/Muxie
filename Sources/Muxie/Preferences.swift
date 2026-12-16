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

    /// "en, zh-Hans; ja" -> ["en", "zh", "ja"]: two-letter base languages, duplicates removed. Entries that are not a
    /// language code or one of the common names in `aliases` are skipped (see `unrecognizedLanguages`).
    static func parseLanguages(_ text: String) -> [String] {
        var seen = Set<String>()
        return languageEntries(text).compactMap(language(for:)).filter { seen.insert($0).inserted }
    }

    /// The entries `parseLanguages` skips, as typed, so Settings can point them out.
    static func unrecognizedLanguages(_ text: String) -> [String] {
        languageEntries(text).filter { language(for: $0) == nil }
    }

    private static func languageEntries(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\u{FF0C}" || $0 == "\u{3001}" || $0.isWhitespace }).map(String.init)
    }

    /// Two-letter language for one entry: an ISO 639 code (en, eng, chi, zh-Hans) or an English language name or a subtitle tag such as chs.
    static func language(for entry: String) -> String? {
        if let alias = aliases[entry.lowercased()] { return alias }
        guard let base = LanguageTag.base(entry), isoLanguages.contains(base) else { return nil }
        return base
    }

    /// Names and release tags people type for subtitle languages.
    private static let aliases: [String: String] = [
        "chs": "zh", "cht": "zh", "sc": "zh", "tc": "zh", "gb": "zh", "big5": "zh", "chinese": "zh", "mandarin": "zh", "cantonese": "zh",
        "english": "en", "japanese": "ja", "korean": "ko", "french": "fr", "german": "de", "spanish": "es", "russian": "ru",
        "italian": "it", "portuguese": "pt", "thai": "th", "arabic": "ar",
    ]

    /// ISO 639-1 two-letter codes.
    private static let isoLanguages: Set<String> = Set("""
        aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce ch co cr cs cu cv cy da de dv dz ee el en eo es \
        et eu fa ff fi fj fo fr fy ga gd gl gn gu gv ha he hi ho hr ht hu hy hz ia id ie ig ii ik io is it iu ja jv ka kg ki kj \
        kk kl km kn ko kr ks ku kv kw ky la lb lg li ln lo lt lu lv mg mh mi mk ml mn mr ms mt my na nb nd ne ng nl nn no nr nv \
        ny oc oj om or os pa pi pl ps pt qu rm rn ro ru rw sa sc sd se sg si sk sl sm sn so sq sr ss st su sv sw ta te tg th ti \
        tk tl tn to tr ts tt tw ty ug uk ur uz ve vi vo wa wo xh yi yo za zh zu
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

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
