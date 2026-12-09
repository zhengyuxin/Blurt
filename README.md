<div align="center">

<img src="Blurt/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-256@2x.png" width="128" alt="Blurt icon">

# Blurt

**Hold a key, speak, release. Your words are transcribed on your Mac.**

[![Download](https://img.shields.io/github/v/release/zhengyuxin/Blurt?label=download)](https://github.com/zhengyuxin/Blurt/releases/latest)
[![CI](https://github.com/zhengyuxin/Blurt/actions/workflows/ci.yml/badge.svg)](https://github.com/zhengyuxin/Blurt/actions/workflows/ci.yml)
![macOS 26.5+](https://img.shields.io/badge/macOS-26.5%2B-blue)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-required-lightgrey)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

</div>

Blurt is a native macOS push-to-talk dictation app. Recognition runs entirely on
your Mac, and nothing is typed for you until you review the text and choose Copy
or Insert.

## Features

- **Push-to-talk on any key**: Fn, F18, a modifier or a combination. Hold, toggle,
  or Fast mode, which starts recording on key-down.
- **On-device recognition**: Apple Speech, or Qwen3-ASR (0.6B / 1.7B) running
  locally with MLX. Audio never leaves your Mac for recognition.
- **Review before it lands**: a small panel shows the text; you copy or insert it.
- **Vocabulary**: personal terms and shareable vocabulary packs improve names and jargon.
- **Record + Transcribe**: turn a meeting's system audio and microphone into a
  local transcript.
- **Optional cloud polish**: off by default. Use your own Azure OpenAI or
  Microsoft Translator key, stored in the Keychain.
- **Private by default**: seven days of plain-text history; dictation audio is not kept.

## Install

1. Download the latest `Blurt-<version>.dmg` from
   [Releases](https://github.com/zhengyuxin/Blurt/releases/latest). It is signed and notarized.
2. Open it and drag **Blurt** to Applications.
3. On first launch, grant what Blurt asks for:

   | Permission | Needed for |
   | --- | --- |
   | Microphone | Dictation |
   | Input Monitoring | Global push-to-talk shortcuts |
   | Accessibility | Insert into other apps (optional; Copy works without it) |
   | System Audio Recording | Record + Transcribe (optional) |

4. In **Settings → Speech & Models**, pick a model. Qwen models are downloaded
   once from Hugging Face when you prepare them.

Requires an Apple Silicon Mac with macOS 26.5 or later.

## FAQ

**Does any audio go to the cloud?**
No. Recognition is local. Only the optional polish/translation feature sends
text, and only after you enable it with your own key.

**Which model should I use?**
Apple Speech needs no download. Qwen3-ASR 0.6B (about 0.7 GB) is lighter and
faster; 1.7B (about 1.6 GB) is larger and usually more accurate.

**Holding Fn opens the emoji picker.**
Change **System Settings → Keyboard → Press 🌐 key to** to "Do Nothing", or pick
another shortcut in Blurt.

More detail on every feature is in the [user guide](docs/guide.md).

## Build from source

```sh
cp Configuration/Signing.local.xcconfig.example Configuration/Signing.local.xcconfig
# set DEVELOPMENT_TEAM to your Apple Developer team ID
bash scripts/build.sh
bash scripts/test-core.sh
```

You need Xcode with the macOS 26.5 SDK. See [docs/development.md](docs/development.md)
for editions, model preparation and tests, and [docs/releasing.md](docs/releasing.md)
for releases.

## Contributing

Bug reports and focused pull requests are welcome; read
[CONTRIBUTING.md](CONTRIBUTING.md) first. Report security issues as described in
[SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Third-party notices are in
[ThirdPartyNotices.txt](Blurt/Resources/ThirdPartyNotices.txt). Qwen3-ASR weights
are Apache-2.0 and downloaded separately; the bundled Silero VAD model is MIT.
