#!/bin/bash
# Fast checks of Muxie's pure logic (Tests/Unit.swift). Runs on macOS and on Linux with a Swift toolchain: no app build,
# no fixtures. Set MUXIE_BIN_DIR to a folder with mkvmerge and ffmpeg, and FFMPEG to a full ffmpeg, to add a real MP4 export.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
# Foundation-only sources: everything except the SwiftUI/AppKit layer (app, views, model, notifications, updater).
CORE=(Engine Compress MP4ForcedFlags MP4Remux PlainSubtitles Tracks Preferences ReleaseName JobProgress TrackAutoSelect SubtitleCharset ExportSpace
      ExportQueue BluRayISO DVDVideo DVDExtract TempFileRegistry WMVImport VideoHDR QueuePersistence WorkspaceLayout)
FILES=()
for name in "${CORE[@]}"; do FILES+=("$ROOT/Sources/Muxie/$name.swift"); done
OUT="$(mktemp -d "${TMPDIR:-/tmp}/muxie-unit.XXXXXX")"
if [[ "$(uname)" == Darwin ]]; then
    xcrun swiftc -swift-version 5 -target arm64-apple-macosx26.0 "${FILES[@]}" "$ROOT/Tests/Unit.swift" -o "$OUT/unit"
else
    "${SWIFTC:-swiftc}" -swift-version 5 "${FILES[@]}" "$ROOT/Tests/Unit.swift" -o "$OUT/unit"
fi
"$OUT/unit"
