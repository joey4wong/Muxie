# Muxie

A native Mac app for choosing which video, audio and subtitle tracks go into an MKV, naming them, setting language / default / forced flags, and exporting without re-encoding. SwiftUI with Liquid Glass; macOS 26 or later, Apple Silicon.

Source: https://github.com/joey4wong/Muxie

## Features

- **Track editor for MKV.** Open a video, add audio from another file, add SRT subtitle tracks or tracks from another video, choose which tracks go in, and edit each track's name, language, default flag and forced flag.
- **WMV import.** Opens `.wmv` files by stream-copying their tracks into a temporary MKV, then uses the usual track editor and Mux/Compress workflows. The original is untouched; unsupported tracks cause a clear import error rather than silent loss. Temporary copies need free disk space and are cleaned up when the source is removed or a queued job ends.
- **Mux (lossless).** Copies tracks into a new MKV without re-encoding. Chapters, tags and attachments from the first file are kept, plus subtitle fonts from added files. Subtitles stay soft subtitles.
- **MP4 (lossless).** Remuxes into an **MP4** without re-encoding, for players that do not take MKV (iPhone, iPad, Apple TV, QuickTime, browsers). Video (H.264, HEVC tagged `hvc1`, AV1) and audio (AAC, AC-3, E-AC-3, MP3, ALAC, FLAC) are copied bit for bit; SRT, ASS and WebVTT subtitles become plain MP4 text subtitles (words and times only: no fonts, sizes, colours or positions). Names, languages, default and forced flags and chapters are kept, and the index goes at the front for streaming. Tracks MP4 cannot carry (DTS, TrueHD, PCM, Opus, picture subtitles) are left out with a note; use Mux to keep them in an MKV or Compress to turn the audio into AAC. MP4 is offered only when a checked video track is H.264, HEVC or AV1.
- **Compress.** Re-encodes video to H.265 10-bit to make large files (for example a 22 to 30 GB Blu-ray) much smaller, and writes an **MP4** that plays natively on iPhone, iPad, Apple TV, QuickTime and in browsers (HEVC tagged `hvc1`, index at the front for streaming). AAC audio is copied, other audio becomes AAC, the default audio track comes first, chapters are kept, and SRT/ASS subtitles become MP4 text subtitles (words and times only: no fonts, sizes, colours or positions, whatever the source had). Picture subtitles (Blu-ray PGS, DVD VobSub) cannot go into MP4 and are left out with a note; use Mux to keep them in an MKV. Pick the encoder with the bolt button in the window toolbar (shown when Compress is selected):
  - **x265 (software, Best):** the default; slower, usually the smallest files and the best detail and film grain.
  - **Hardware (Apple VideoToolbox, Fast):** bolt on; uses the Mac's media engine. Much quicker and quieter, files come out larger.
  - 1080p sources stay 1080p, 1440p stay 1440p and 4K stay 4K (including 4096-wide DCI 4K), source frame timestamps preserved (including variable frame rate), black bars kept, HDR10 preserved. Every checked audio track becomes AAC with the same channel layout (mono 96 kbps, stereo 192 kbps, 3 to 6 channels 384 kbps; 7.1 becomes 5.1). AAC tracks up to 5.1 are copied as they are. Checked subtitles are kept with their forced flags. Audio tracks without a name are named after their channel layout.
  - Compress is hidden when the video is already HEVC 10-bit at 1080p or below.
- **Blu-ray and DVD ISO.** Drop a disc image. Blu-ray: Muxie mounts it and uses the main feature (the longest playlist). DVD: Muxie reads the disc's navigation (IFO) files like a player does, picks the longest title, and copies exactly the cells that title plays straight from the image, so overlapping or damaged VOB files do not matter. Chapters, audio languages and DVD subtitles (VobSub) come along; multi-angle titles use angle 1. Encrypted (CSS) DVD images are not supported.
- **Export queue.** Queue several exports and watch their progress at the top of the main window. Quitting stops them and saves the queue; **Continue Queue** runs it again after the next launch.
- **Safe by design.** Originals are never modified and existing files are never overwritten. Muxie prevents idle system sleep while exporting. No decryption or DRM handling.
- **Settings.** **Muxie > Settings…** sets the group tag at the end of suggested file names (default `Joey`, empty to leave it off), the subtitle languages checked automatically on import (default `en, zh`), and the appearance (dark, light or the system setting).
- **Updates.** **Muxie > Check for Updates…** (manual only).

## How to use

1. Open a video (**File > Open Video…**, Cmd+O, or drop it into the window). A Blu-ray or DVD ISO works too.
2. Add tracks with **Add Tracks** (an audio file, a subtitle file or another video). Imported tracks start unchecked.
3. Check the tracks to include. Click a row to edit its name, language, default and forced flags.
4. Choose **Mux**, **MP4** or **Compress** with the switch above the Export button. For Compress, turn on the toolbar bolt for **Fast** (hardware) or leave it off for **Best** (x265). Each queued job keeps the encoder it was queued with.
5. Click **Export** (Cmd+E) and choose a new filename. Exports are queued and run one after another; you can keep adding jobs.

Unnamed tracks are labeled Video / Audio / Subtitle (numbered per type when there are several); these labels are not written into the file.

## Requirements

macOS 26 or later, Apple Silicon. Nothing else needs to be installed: Muxie.app contains its own copies of `mkvmerge`, `ffmpeg` and `HandBrakeCLI` in `Contents/Resources/bin`.

## Open-source software Muxie builds on

| Project | Used for | License |
| --- | --- | --- |
| [MKVToolNix](https://mkvtoolnix.download/) (`mkvmerge`) | Reading tracks and writing the MKV in Mux mode | GPL-2.0 |
| [FFmpeg](https://ffmpeg.org/) (`ffmpeg`, minimal LGPL build) | Lossless MP4 export and temporary WMV/ASF import | LGPL-2.1-or-later |
| [HandBrake](https://handbrake.fr/) (`HandBrakeCLI`) | Compress: video and audio re-encoding and writing the MP4 | GPL-2.0 |
| [x265](https://www.x265.org/) (inside HandBrake) | Software H.265 encoder | GPL-2.0 |
| Apple VideoToolbox | Hardware H.265 encoder (system framework, reached through HandBrake) | Apple system API |
| [Sparkle](https://sparkle-project.org/) | In-app update checks | MIT |

MKVToolNix, FFmpeg and HandBrake run as separate processes. Muxie is independent and is not an official MKVToolNix, FFmpeg or HandBrake product. Versions, sources and license texts are in `THIRD-PARTY-NOTICES.md`.

## Help and contact

There is no separate help manual. For questions or problems, use **Help > Contact Developer** in the app (opens this repository), or open an issue on GitHub.

## Updates

**Muxie > Check for Updates…** looks for a newer version on GitHub Releases. Checks are manual only: there are no background checks and no prompts. The item is disabled while an import or export is running. Updates are signed with an EdDSA key and verified before they are unpacked; Muxie then replaces itself and relaunches. Update archives contain the bundled `mkvmerge`, `ffmpeg` and `HandBrakeCLI`. See `RELEASING.md` to publish one.

## Build and test

Xcode with the macOS 26 SDK is required.

```sh
./build.sh          # dist/Muxie.app, with the Sparkle framework embedded
./package-dmg.sh    # dist/Muxie-<version>-arm64.dmg
./test.sh           # integration tests (ffmpeg is needed only to generate fixtures)
./unit-test.sh      # fast pure-logic checks; also runs on Linux with a Swift toolchain (CI job unit-linux)
```

`build.sh` downloads Sparkle, MKVToolNix and HandBrake CLI at pinned versions and refuses them unless their SHA-256 matches published checksums. It builds a minimal, static, LGPL-only `ffmpeg` from the FFmpeg 8.1.4 source tag (commit checked), with ASF/Matroska demuxers, Matroska/MP4 muxers, stream-copy parsers and text subtitle conversion. Builds are ad-hoc signed unless `SIGN_IDENTITY` is set; `release.sh` notarizes only when `NOTARY_PROFILE` is also set (see `RELEASING.md`). `TESTING.md` records what has been verified and what has not.

## License and third-party software

Muxie's own source is licensed under **GPL-2.0-only** (see `LICENSE`). It embeds Sparkle (MIT) and bundles `mkvmerge` (MKVToolNix) and `HandBrakeCLI` (HandBrake), both GPL-2.0, and `ffmpeg` (FFmpeg, LGPL-2.1-or-later), all run as separate processes; corresponding sources are linked in `THIRD-PARTY-NOTICES.md`. Muxie is not an official MKVToolNix or HandBrake product. Details are in `THIRD-PARTY-NOTICES.md`.
