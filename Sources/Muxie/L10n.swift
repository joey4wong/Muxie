// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 Yunyi Tang. See LICENSE.

import Foundation

/// Looks up interface text in Localizable.strings (Support/<language>.lproj). The English text is the key, so a missing
/// translation shows English. Format keys use the specifiers SwiftUI generates for `Text` interpolation
/// (%@ for text, %lld for whole numbers), so one table serves both SwiftUI and the model.
enum L10n {
    static func string(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
