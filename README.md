# Icecast Radio for iOS

A native SwiftUI internet radio player for configurable Icecast streams. A portfolio project connecting mobile development, streaming infrastructure and automated iOS builds.

## Features

- AVPlayer streaming, background audio, AirPlay and lock-screen media controls.
- Icecast status JSON or a compatible custom metadata API; optional artwork proxy.
- Current track, listener count and recent track history (in memory, up to 30 tracks).
- Configurable HTTPS endpoints, bounded metadata/artwork downloads and accessibility-aware animation.
- Manual GitHub Actions workflow for an unsigned arm64 iPhone IPA; no signing credentials in the repository.

## Run on a Mac

Open `IcecastRadio.xcodeproj` in Xcode. Select the `IcecastRadio` scheme and an iOS 16+ simulator or device. For a real device, select your signing team and replace `com.example.icecastplayer` with a unique bundle identifier. Build and run.

The app starts with empty endpoint settings; it does not contact a default server. In Settings, enter your own HTTPS endpoints, for example:

| Setting | Example (placeholder only) |
| --- | --- |
| Stream | `https://radio.example.com/radio.mp3` |
| Status (optional) | `https://radio.example.com/status-json.xsl` |
| Artwork proxy (optional) | `https://radio.example.com/artwork` |

Use a trusted TLS certificate and do not enter credentials or tokens in URLs. A metadata API may return `currentSong`, `currentArtist`, and `listeners`; artwork proxy responses follow the iTunes search format (`results[].artworkUrl100`). The proxy is optional and receives the currently playing track as a search term. This repository does not include or implement the radio server or proxy. Endpoints are stored locally in UserDefaults, not a credential vault.

## CI / build without a Mac

In GitHub, open **Actions → Build iPhone IPA → Run workflow**. Download the `IcecastRadio-IPA` artifact after the build succeeds. It is unsigned and must be signed with a suitable identity before installation on a physical iPhone. It is not an App Store distribution build. The same build can be started on macOS with `bash scripts/build-ipa.sh`.

## Security and attribution

The public edition removes private endpoints, server notes and original branded artwork; replacement artwork is geometric and generated for this edition. HTTPS is required in settings; ATS exceptions are not enabled. The native streaming stack handles audio delivery; metadata redirects are restricted to HTTPS. Do not publish private backend configuration or signing material.

The original MIT copyright notice is retained in `LICENSE-original.txt`. It applies to the original licensed material. No new license is asserted for later changes or other contributions; confirm ownership and add a license for your own code before permitting reuse.

This is a portfolio snapshot. A full Xcode build and real-device playback should be verified before distribution.

## Local checks

Run `bash tests/check-config.sh` with Swift installed to test the configuration validator. On macOS, use the Xcode build or the CI workflow to verify the complete application. The local validator test and Swift syntax parse are not a substitute for compiling against the iOS SDK or testing playback.

## Development Note

This project was built using an AI-assisted workflow (vibe coded), focusing on rapid prototyping and iterative prompting to achieve the desired functionality.
