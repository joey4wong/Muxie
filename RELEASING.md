# Releasing an update

Muxie updates itself through Sparkle: **Muxie > Check for Updates…**. Checks are manual only. The feed is
`https://github.com/joey4wong/Muxie/releases/latest/download/appcast.xml`, so every release must contain a file named exactly `appcast.xml`.

## Steps

1. Edit `Support/Info.plist`: raise `CFBundleShortVersionString` (e.g. 1.4.1) and `CFBundleVersion` (a larger integer; Sparkle compares this one).
2. Run `./test.sh`.
3. In **Terminal.app** (not a sandboxed tool), run `./release.sh`. It builds the app, zips it, signs the zip with the EdDSA key from your login Keychain and writes `dist/release/Muxie-<version>.zip` and `dist/release/appcast.xml`.
4. Commit and push, then create a GitHub release tagged `v<version>` and attach **both** files.
5. Verify: `curl -sL https://github.com/joey4wong/Muxie/releases/latest/download/appcast.xml`, then run an older build and choose Check for Updates….

The update archive includes the bundled mkvmerge (MKVToolNix), ffmpeg (minimal LGPL build) and HandBrakeCLI; nothing else needs to be installed.

## Releasing from a tag (GitHub Actions)

`.github/workflows/release.yml` does steps 2 to 5 on a macOS runner when a tag `v<version>` is pushed: it checks the tag matches `CFBundleShortVersionString`, runs `./build.sh` and `./test.sh`, runs `./release.sh` with the key from the `SPARKLE_PRIVATE_KEY` repository secret (the exported key file's contents), publishes the release with both files, and checks the appcast. So after bumping the version on `main`: `git tag v<version> && git push origin v<version>`. Expect a larger download than remux-only releases.

## The signing key

The private EdDSA key lives only in your login Keychain (service `https://sparkle-project.org`, account `ed25519`). The public half is `SUPublicEDKey` in `Info.plist`.

- **Back it up.** Run `./.build/Sparkle-2.9.6/bin/generate_keys -x muxie-update-key` in Terminal, store that file in a password manager, then delete it. Never commit it.
- If the key is lost, installed copies cannot verify new updates and must be reinstalled manually, because key rotation needs Developer ID signing.

## Developer ID and notarization (opt-in, not yet used)

Builds are ad-hoc signed. With a Developer ID Application certificate in the Keychain, build with `SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./release.sh`. That path also enables the hardened runtime.

To notarize as well, save notarytool credentials once (`xcrun notarytool store-credentials muxie-notary --apple-id <id> --team-id <TEAMID>`, with an app-specific password), then run `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=muxie-notary ./release.sh`. It submits the app, waits for the result, staples the ticket and validates it before zipping. Without `NOTARY_PROFILE` nothing changes. This path has not been exercised yet.

## Updating Sparkle

Change `SPARKLE_VERSION` and `SPARKLE_SHA256` in `build.sh` together, after confirming the checksum from a source other than the download itself.
