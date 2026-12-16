# Third-party notices

Muxie is an independent SwiftUI frontend, not an official MKVToolNix product.
Muxie's application source is licensed under GPL-2.0-only; see LICENSE.
The current icon is user-supplied artwork (Support/IconSource.png), converted without redrawing. No third-party authorship or ownership is asserted; the converter script's license does not claim ownership of its input image.

## Sparkle (bundled)

Muxie.app embeds the Sparkle update framework, version 2.9.6.
Website: https://sparkle-project.org/ , source: https://github.com/sparkle-project/Sparkle
License: MIT (with notices for the components Sparkle includes). The complete license text is shipped in the app at Contents/Resources/Licenses/Sparkle-LICENSE.txt.
The framework is embedded from the official release archive, verified against a published checksum before use. Changes: Sparkle's XPC services (unused by a non-sandboxed app) and its non-English localizations are removed, and the helper tools are re-signed.

## MKVToolNix (bundled)

Muxie.app embeds the `mkvmerge` command-line executable and its shared libraries from MKVToolNix, in Contents/Resources/bin. Muxie runs it as a separate process.
Copyright Moritz Bunkus and other contributors. GPL-2.0-only; the license text ships at Contents/Resources/Licenses/GPL-2.0.txt.
Bundled version: 103.0. Website: https://mkvtoolnix.download/ , corresponding source: https://codeberg.org/mbunkus/mkvtoolnix (tag `release-103.0`, matching `mkvmerge --version`). Muxie does not modify it.
Bundled libraries keep their own licenses; their sources are available from their upstream projects.

## FFmpeg (bundled)

Muxie.app embeds an `ffmpeg` command-line executable built from FFmpeg, in Contents/Resources/bin. Muxie runs it as a separate process for lossless MP4 export and temporary ASF/WMV-to-MKV import (stream copy; it encodes nothing but MP4 text subtitles).
Copyright the FFmpeg developers. LGPL-2.1-or-later; the license text ships at Contents/Resources/Licenses/FFmpeg-LGPL-2.1.txt.
Bundled version: 8.1.4. Website: https://ffmpeg.org/ , corresponding source: https://github.com/FFmpeg/FFmpeg (tag `n8.1.4`, commit `b591b1fc0f69af869a2462963b96ef8aeeb456b6`).
Built by `build.sh` without modification, statically, with no GPL or nonfree parts and no external libraries. The configure options are in `build.sh`: `--disable-everything --disable-autodetect --disable-network` plus the file and pipe protocols, the ASF and Matroska demuxers, the Matroska and MP4 muxers, the VC-1, H.264, HEVC, AV1, MPEG-4, AAC, AC-3, MPEG audio and FLAC parsers, the subtitle decoders SubRip, ASS, SSA, WebVTT and MOV text, the MOV text encoder, and the aac_adtstoasc and extract_extradata bitstream filters.

## HandBrake (bundled)

Muxie.app embeds the `HandBrakeCLI` command-line executable and its shared libraries from HandBrake, in Contents/Resources/bin. Muxie runs it as a separate process for optional H.265/AAC compress export only (no fdk-aac).
Copyright HandBrake Contributors. GPL-2.0; the license text ships at Contents/Resources/Licenses/GPL-2.0.txt.
Bundled version: 1.11.2. Website: https://handbrake.fr/ , source: https://github.com/HandBrake/HandBrake (tag `1.11.2`).
The DMG checksum is verified against https://handbrake.fr/checksums.php before use.

## x265 (inside HandBrake)

The bundled HandBrakeCLI includes the x265 H.265 software encoder, used when "x265" is chosen as the Compress encoder. Website: https://www.x265.org/ , source: https://bitbucket.org/multicoreware/x265_git . License: GPL-2.0.
The hardware encoder option uses Apple's VideoToolbox framework, which is part of macOS and is not redistributed.
