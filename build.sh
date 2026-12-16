#!/bin/bash
# Builds dist/Muxie.app: Muxie + the Sparkle updater framework. mkvmerge, HandBrakeCLI and a small FFmpeg are bundled.
# mkvmerge comes from the checksum-verified official MKVToolNix release (override with MKVMERGE_BIN).
# FFmpeg is built here from the official source at a pinned commit, with the components for MP4 export and WMV import (override with FFMPEG_BIN).
# Env: OUT_DIR (default ./dist), SIGN_IDENTITY (default "-" = ad-hoc).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT_DIR:-$ROOT/dist}"
BUILD="$ROOT/.build/local"
APP="$OUT/Muxie.app"
PLIST="$ROOT/Support/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

# Sparkle is pinned and verified against a checksum published independently (Homebrew cask record).
SPARKLE_VERSION=2.9.6
SPARKLE_SHA256=52bf9e88cdd972fc0c81501377a880e90d47031bd8ca5462488f843e2609e192
SPARKLE_DIR="$ROOT/.build/Sparkle-$SPARKLE_VERSION"

if [[ -e "$APP" ]]; then echo "Output already exists: $APP. Move it first, or choose a new OUT_DIR." >&2; exit 1; fi
if [[ "$(uname -m)" != arm64 ]]; then echo 'This build targets Apple Silicon.' >&2; exit 1; fi

if [[ ! -d "$SPARKLE_DIR/Sparkle.framework" ]]; then
    mkdir -p "$SPARKLE_DIR"
    curl -fsSL -o "$SPARKLE_DIR/Sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
    ACTUAL="$(shasum -a 256 "$SPARKLE_DIR/Sparkle.tar.xz" | awk '{print $1}')"
    if [[ "$ACTUAL" != "$SPARKLE_SHA256" ]]; then
        echo "Sparkle checksum mismatch (got $ACTUAL). Refusing to use it." >&2
        rm -rf "$SPARKLE_DIR"; exit 1
    fi
    tar -xf "$SPARKLE_DIR/Sparkle.tar.xz" -C "$SPARKLE_DIR"
    # Checksum-verified files only: drop a download quarantine flag that would stop the tools from running.
    xattr -dr com.apple.quarantine "$SPARKLE_DIR" 2>/dev/null || true
fi

mkdir -p "$BUILD" "$APP/Contents/MacOS" "$APP/Contents/Resources/Licenses" "$APP/Contents/Frameworks"
xcrun swiftc -disable-sandbox -swift-version 5 -O -target arm64-apple-macosx26.0 -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -F "$SPARKLE_DIR" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    "$ROOT"/Sources/Muxie/*.swift -o "$BUILD/Muxie"
cp "$BUILD/Muxie" "$APP/Contents/MacOS/Muxie"
cp "$PLIST" "$APP/Contents/Info.plist"
cp "$ROOT/Support/Knot.png" "$APP/Contents/Resources/"
# Interface translations (English is the key text in the source, so en needs no table).
for LPROJ in "$ROOT"/Support/*.lproj; do ditto "$LPROJ" "$APP/Contents/Resources/$(basename "$LPROJ")"; done
for STRINGS in "$APP"/Contents/Resources/*.lproj/*.strings; do plutil -lint -s "$STRINGS"; plutil -convert binary1 "$STRINGS"; done
# AppIcon.icon carries the default and dark appearances; actool also writes the AppIcon.icns fallback.
xcrun actool "$ROOT/Support/Assets.xcassets" "$ROOT/Support/AppIcon.icon" --app-icon AppIcon --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 --accent-color AccentColor --output-format human-readable-text --output-partial-info-plist "$BUILD/AssetInfo.plist" > "$BUILD/assets.log" 2>&1 || { cat "$BUILD/assets.log"; exit 1; }
cp "$ROOT/LICENSE" "$APP/Contents/Resources/Licenses/GPL-2.0.txt"
cp "$ROOT/THIRD-PARTY-NOTICES.md" "$APP/Contents/Resources/Licenses/"
cp "$SPARKLE_DIR/LICENSE" "$APP/Contents/Resources/Licenses/Sparkle-LICENSE.txt"

# Embed Sparkle (symlinks preserved). Muxie is not sandboxed, so the XPC services are not needed.
# Muxie's interface is in English and Simplified Chinese, so keep only Sparkle's strings for those.
FW="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$SPARKLE_DIR/Sparkle.framework" "$FW"
rm -rf "$FW/Versions/B/XPCServices" "$FW/XPCServices"
find "$FW/Versions/B/Resources" -maxdepth 1 -name '*.lproj' ! -name 'en.lproj' ! -name 'Base.lproj' ! -name 'zh_CN.lproj' -exec rm -rf {} +

if [[ "$SIGN_IDENTITY" == "-" ]]; then SIGN=(codesign --force --sign - --timestamp=none)
else SIGN=(codesign --force --sign "$SIGN_IDENTITY" --timestamp --options runtime); fi
MKVTOOLNIX_VERSION=103.0
MKVTOOLNIX_SHA256=05670ef070783a4afa23b9a289373472ac168112c83926dae17e29ab32198501
MKVTOOLNIX_DMG="$ROOT/.build/MKVToolNix-$MKVTOOLNIX_VERSION-1-arm64.dmg"
MKVMERGE_SRC="${MKVMERGE_BIN:-}"
if [[ -z "$MKVMERGE_SRC" ]]; then
    if [[ ! -f "$MKVTOOLNIX_DMG" ]]; then
        mkdir -p "$ROOT/.build"
        curl -fsSL -o "$MKVTOOLNIX_DMG" "https://mkvtoolnix.download/macos/releases/$MKVTOOLNIX_VERSION/MKVToolNix-$MKVTOOLNIX_VERSION-1-arm64.dmg"
    fi
    ACTUAL="$(shasum -a 256 "$MKVTOOLNIX_DMG" | awk '{print $1}')"
    if [[ "$ACTUAL" != "$MKVTOOLNIX_SHA256" ]]; then echo "MKVToolNix checksum mismatch (got $ACTUAL)." >&2; rm -f "$MKVTOOLNIX_DMG"; exit 1; fi
    MNT="$(mktemp -d)"; MKV_COPY="$ROOT/.build/MKVToolNix-$MKVTOOLNIX_VERSION"
    rm -rf "$MKV_COPY"; mkdir -p "$MKV_COPY"
    hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$MKVTOOLNIX_DMG" >/dev/null
    ditto "$MNT"/MKVToolNix*.app "$MKV_COPY/MKVToolNix.app"
    hdiutil detach "$MNT" >/dev/null
    xattr -dr com.apple.quarantine "$MKV_COPY" 2>/dev/null || true
    MKVMERGE_SRC="$MKV_COPY/MKVToolNix.app/Contents/MacOS/mkvmerge"
fi
[[ -x "$MKVMERGE_SRC" ]] || { echo "mkvmerge not found: $MKVMERGE_SRC" >&2; exit 1; }
BIN="$APP/Contents/Resources/bin"; LIBS="$APP/Contents/Resources/bin/lib"
mkdir -p "$BIN" "$LIBS"
cp "$MKVMERGE_SRC" "$BIN/mkvmerge"; chmod u+w "$BIN/mkvmerge"
# MKVToolNix DMG SHA-256 from https://mkvtoolnix.download/macos/releases/103.0/MKVToolNix-103.0-1-arm64.dmg.sha256
bundle_deps() {
    local target="$1" dep base real mkv_libs extra="${2:-}"
    mkv_libs="$(dirname "$MKVMERGE_SRC")/libs"
    while IFS= read -r dep; do
        case "$dep" in /usr/lib/*|/System/*|"") continue;; esac
        base="$(basename "$dep")"
        if [[ ! -f "$LIBS/$base" ]]; then
            if [[ -f "$dep" ]]; then real="$dep"
            else
                real="$(find "$mkv_libs" $extra "$(dirname "$MKVMERGE_SRC")" "$(dirname "$MKVMERGE_SRC")/.." /opt/homebrew/lib /usr/local/lib -name "$base" \( -type f -o -type l \) 2>/dev/null | head -1 || true)"
            fi
            [[ -n "$real" && -e "$real" ]] || { echo "Bundling failed: non-system dependency $dep (from $target) is not in the app or MKVToolNix bundle." >&2; exit 1; }
            cp -L "$real" "$LIBS/$base"; chmod u+w "$LIBS/$base"
            install_name_tool -id "@loader_path/lib/$base" "$LIBS/$base" 2>/dev/null || true
            bundle_deps "$LIBS/$base"
        fi
        if [[ "$target" == "$BIN/mkvmerge" || "$target" == "$BIN/HandBrakeCLI" ]]; then install_name_tool -change "$dep" "@executable_path/lib/$base" "$target"
        else install_name_tool -change "$dep" "@loader_path/$base" "$target"; fi
    done < <(otool -L "$target" | tail -n +2 | awk '{print $1}')
}
bundle_deps "$BIN/mkvmerge"
for f in "$LIBS"/*.dylib; do [[ -e "$f" ]] && "${SIGN[@]}" "$f"; done
"${SIGN[@]}" "$BIN/mkvmerge"
"$BIN/mkvmerge" --version

# HandBrake CLI SHA-256 from https://handbrake.fr/checksums.php (HandBrakeCLI-1.11.2.dmg)
HANDBRAKE_VERSION=1.11.2
HANDBRAKE_SHA256=14463aa81038aaa3ce421dc6cee65fd6c82fdabda040931541ccca38939299fa
HANDBRAKE_DMG="$ROOT/.build/HandBrakeCLI-$HANDBRAKE_VERSION.dmg"
HANDBRAKE_SRC="${HANDBRAKE_BIN:-}"
if [[ -z "$HANDBRAKE_SRC" ]]; then
    if [[ ! -f "$HANDBRAKE_DMG" ]]; then
        mkdir -p "$ROOT/.build"
        curl -fsSL -o "$HANDBRAKE_DMG" "https://github.com/HandBrake/HandBrake/releases/download/$HANDBRAKE_VERSION/HandBrakeCLI-$HANDBRAKE_VERSION.dmg"
    fi
    ACTUAL="$(shasum -a 256 "$HANDBRAKE_DMG" | awk '{print $1}')"
    if [[ "$ACTUAL" != "$HANDBRAKE_SHA256" ]]; then echo "HandBrake CLI checksum mismatch (got $ACTUAL)." >&2; rm -f "$HANDBRAKE_DMG"; exit 1; fi
    HB_MNT="$(mktemp -d)"
    hdiutil attach -nobrowse -readonly -mountpoint "$HB_MNT" "$HANDBRAKE_DMG" >/dev/null
    HB_FOUND="$(find "$HB_MNT" -name HandBrakeCLI \( -type f -o -type l \) 2>/dev/null | head -1 || true)"
    # Copy out before detaching: the file disappears with the mount.
    HANDBRAKE_SRC="$ROOT/.build/HandBrakeCLI-$HANDBRAKE_VERSION-bin"
    if [[ -n "$HB_FOUND" ]]; then cp -L "$HB_FOUND" "$HANDBRAKE_SRC"; fi
    hdiutil detach "$HB_MNT" >/dev/null
    [[ -n "$HB_FOUND" && -x "$HANDBRAKE_SRC" ]] || { echo "HandBrakeCLI not found in the DMG." >&2; exit 1; }
fi
# The official CLI is a universal binary; Muxie is Apple Silicon only. Keep just arm64: it halves the size, and otool -L on a
# fat file prints a second architecture header that bundle_deps would mistake for a dependency.
if lipo -archs "$HANDBRAKE_SRC" | grep -q x86_64; then lipo "$HANDBRAKE_SRC" -thin arm64 -output "$BIN/HandBrakeCLI"
else cp "$HANDBRAKE_SRC" "$BIN/HandBrakeCLI"; fi
chmod u+w "$BIN/HandBrakeCLI"
bundle_deps "$BIN/HandBrakeCLI" "$(dirname "$HANDBRAKE_SRC")"
# Libraries added for HandBrakeCLI must be signed again (install_name_tool invalidated them) before the executable is.
for f in "$LIBS"/*.dylib; do [[ -e "$f" ]] && "${SIGN[@]}" "$f"; done
"${SIGN[@]}" "$BIN/HandBrakeCLI"
"$BIN/HandBrakeCLI" --version | head -1

# FFmpeg for lossless MP4 export and WMV import: built from source with the ASF and Matroska readers, the MKV and MP4 writers, text subtitle
# conversion and the parsers stream copy needs. No GPL parts, no external libraries: the result is LGPL-2.1-or-later and
# links only system libraries. The git commit pins the exact source (git object IDs are content hashes).
FFMPEG_VERSION=8.1.4
FFMPEG_COMMIT=b591b1fc0f69af869a2462963b96ef8aeeb456b6
FFMPEG_DIR="$ROOT/.build/FFmpeg-$FFMPEG_VERSION"
FFMPEG_SRC_BIN="${FFMPEG_BIN:-}"
if [[ -z "$FFMPEG_SRC_BIN" ]]; then
    if [[ ! -x "$FFMPEG_DIR/ffmpeg" ]]; then
        rm -rf "$FFMPEG_DIR"; mkdir -p "$FFMPEG_DIR"
        git -c advice.detachedHead=false clone --quiet --depth 1 --branch "n$FFMPEG_VERSION" https://github.com/FFmpeg/FFmpeg.git "$FFMPEG_DIR/src"
        ACTUAL="$(git -C "$FFMPEG_DIR/src" rev-parse HEAD)"
        if [[ "$ACTUAL" != "$FFMPEG_COMMIT" ]]; then echo "FFmpeg source commit mismatch (got $ACTUAL)." >&2; rm -rf "$FFMPEG_DIR"; exit 1; fi
        (
            cd "$FFMPEG_DIR/src"
            ./configure --cc=clang --arch=arm64 \
                --extra-cflags=-mmacosx-version-min=26.0 --extra-ldflags=-mmacosx-version-min=26.0 \
                --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug \
                --disable-ffplay --disable-ffprobe --disable-avdevice --disable-shared --enable-static \
                --enable-protocol=file,pipe \
                --enable-demuxer=asf,matroska \
                --enable-muxer=matroska,mp4 \
                --enable-parser=vc1,h264,hevc,av1,mpeg4video,aac,ac3,mpegaudio,flac \
                --enable-decoder=h264,hevc,subrip,ass,ssa,webvtt,movtext \
                --enable-encoder=movtext \
                --enable-bsf=aac_adtstoasc,extract_extradata > "$FFMPEG_DIR/configure.log" 2>&1 \
                || { tail -30 "$FFMPEG_DIR/configure.log" >&2; exit 1; }
            grep -q 'License: LGPL version 2.1 or later' "$FFMPEG_DIR/configure.log" || { echo 'FFmpeg is not configured as LGPL.' >&2; exit 1; }
            make -j"$(sysctl -n hw.ncpu)" ffmpeg > "$FFMPEG_DIR/make.log" 2>&1 || { tail -30 "$FFMPEG_DIR/make.log" >&2; exit 1; }
        )
        cp "$FFMPEG_DIR/src/ffmpeg" "$FFMPEG_DIR/ffmpeg"
        cp "$FFMPEG_DIR/src/COPYING.LGPLv2.1" "$FFMPEG_DIR/LICENSE.txt"
        rm -rf "$FFMPEG_DIR/src"
    fi
    FFMPEG_SRC_BIN="$FFMPEG_DIR/ffmpeg"
fi
[[ -x "$FFMPEG_SRC_BIN" ]] || { echo "ffmpeg not found: $FFMPEG_SRC_BIN" >&2; exit 1; }
cp "$FFMPEG_SRC_BIN" "$BIN/ffmpeg"; chmod u+w "$BIN/ffmpeg"
# Configure ignores misspelled component names, so check the parts both features use are really in the binary.
FFMPEG_ENCODERS="$("$BIN/ffmpeg" -hide_banner -encoders 2>/dev/null)"
FFMPEG_FORMATS="$("$BIN/ffmpeg" -hide_banner -formats 2>/dev/null)"
grep -q ' mov_text ' <<<"$FFMPEG_ENCODERS" || { echo 'The bundled ffmpeg has no mov_text encoder.' >&2; exit 1; }
grep -qE ' D +asf' <<<"$FFMPEG_FORMATS" && grep -qE ' D +matroska' <<<"$FFMPEG_FORMATS" && \
    grep -qE ' E +matroska' <<<"$FFMPEG_FORMATS" && grep -qE ' E +mp4 ' <<<"$FFMPEG_FORMATS" \
    || { echo 'The bundled ffmpeg lacks ASF/Matroska demuxing or Matroska/MP4 muxing.' >&2; exit 1; }
if otool -L "$BIN/ffmpeg" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/)'; then
    echo 'The bundled ffmpeg links a library outside macOS.' >&2; exit 1
fi
cp "${FFMPEG_DIR}/LICENSE.txt" "$APP/Contents/Resources/Licenses/FFmpeg-LGPL-2.1.txt" 2>/dev/null || cp "$ROOT/Support/FFmpeg-LGPL-2.1.txt" "$APP/Contents/Resources/Licenses/FFmpeg-LGPL-2.1.txt"
"${SIGN[@]}" "$BIN/ffmpeg"
"$BIN/ffmpeg" -hide_banner -version | head -1

# Sign inside-out. Developer ID builds also get the hardened runtime and a secure timestamp.
"${SIGN[@]}" "$FW/Versions/B/Autoupdate"
"${SIGN[@]}" "$FW/Versions/B/Updater.app"
"${SIGN[@]}" "$FW"
"${SIGN[@]}" "$APP"
# Clear inherited extended attributes, including those on the framework's symlinks (xattr -r skips links).
xattr -cr "$APP" 2>/dev/null || true
find "$APP" -type l -exec xattr -s -c {} \; 2>/dev/null || true
codesign --verify --deep --strict "$APP"
echo "Built $APP (version $VERSION, build $BUILD_NUMBER, signed: $SIGN_IDENTITY)"
