# Contributing to Blurt

Thanks for your interest. Bug reports, focused fixes and well-scoped features are welcome.

## Reporting bugs

Open an issue with your macOS version, Mac model, Blurt version, the speech engine
(Apple or Qwen) and the steps to reproduce. Blurt logs performance and lifecycle events
under the `sea5star.Blurt` subsystem; you can attach output from
`log show --last 10m --predicate 'subsystem == "sea5star.Blurt"'`. These logs never
contain audio or transcript text, but check them before posting.

Security problems: please follow [SECURITY.md](SECURITY.md) instead of opening a public issue.

## Building

Requirements: Apple Silicon, macOS 26.5 or later, and the Xcode version that ships its SDK.

1. Signing: copy `Configuration/Signing.local.xcconfig.example` to
   `Configuration/Signing.local.xcconfig` and set your own `DEVELOPMENT_TEAM`.
   This file is git-ignored. Do not commit a team ID into `project.pbxproj`;
   if Xcode writes one there, revert that line (CI rejects it).
2. Build: `bash scripts/build.sh`, or open `Blurt.xcodeproj` in Xcode.
3. If you fork and distribute the app, also change the `sea5star.` bundle-identifier
   prefix to your own.

## Tests

Run the core package tests before opening a pull request:

```sh
bash scripts/test-core.sh
```

Run the app unit tests (`BlurtTests`) with `Cmd+U` in Xcode or:

```sh
xcodebuild test -project Blurt.xcodeproj -scheme Blurt -only-testing:BlurtTests
```

Format Swift code according to `.swift-format` (for example with `swift format`).
Add or update tests for behavior you change. UI layout checks live in
`scripts/test-settings-layout.sh` and need a signed Debug build.

## Pull requests

- Keep each pull request to one change, with a clear description of the user-visible effect.
- Follow the existing code style; prefer small, explicit types over large shared state.
- Update `README.md` when behavior or settings change.
- By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).

Please follow the [Code of Conduct](CODE_OF_CONDUCT.md).
