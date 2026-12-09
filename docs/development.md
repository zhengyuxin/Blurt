# Developing Blurt

Building, testing and releasing from source. Start with the short version in the
[README](../README.md#build-from-source).

## Build and run

Use Xcode 26.6 / Swift 6.3 with a macOS 26.5-or-newer target. Apple recognition
uses AVFoundation and Speech. Native Qwen recognition uses the pinned
`mlx-audio-swift` v0.1.3 revision and MLX Swift 0.31.4; resolved transitive
versions are retained in the package lockfiles. No Python runtime or local
HTTP server is used by the application.
Upstream copyright and license notices are bundled in
`Blurt/Resources/ThirdPartyNotices.txt`.

Xcode's Metal compiler is required for the application and Qwen probe. If Xcode
reports a missing Metal Toolchain, install that build component explicitly:

```sh
xcodebuild -downloadComponent MetalToolchain
```

```sh
./scripts/test-core.sh
./scripts/test-sandbox-storage.sh
./scripts/build.sh
```

The GPU-backed Qwen/VAD regressions need Xcode's compiled Metal resources and are
skipped by the SwiftPM runner. Run them explicitly as well:

```sh
root="$PWD"
(cd Packages/BlurtCore && xcodebuild -scheme BlurtCore-Package \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$root/build/SpeechRepairTests" \
  -clonedSourcePackagesDirPath "$root/build/QwenStorageFix/SourcePackages" \
  -only-testing:BlurtQwenTests test)
```

The build entry points use a scoped Git adapter for older SwiftPM versions:
only this repository's dependency caches, or an explicitly supplied build cache,
receive an explicit `--git-dir`. For Xcode's fixed Git executable, locked
dependency caches receive standard Git-directory reference files after resolution.
The `safe.bareRepository` policy and global Git settings are not relaxed.
The adapter's regression check is `python3 scripts/tests/test_swiftpm_git.py`.

The headless entry point enables actor runtime checks and invokes the actual
microphone callback from an audio worker thread. Audio callbacks are created
outside `MainActor`; only presentation updates return to the main actor.

The separate sandbox-storage check signs a small command-line test executable
with App Sandbox and runs the real create/stage/hash/publish/load-validation/
remove flow on tiny synthetic files in its own container. It does not open a
window, use the microphone, download models, or change the normal app's data.
Ordinary command-line tests alone are not proof that container access works.

The build uses the signing settings configured in `Blurt.xcodeproj` and does
not launch the app. Open `build/DerivedData/Build/Products/Debug/Blurt.app`
explicitly. The script refuses to overwrite that app while it is running.
For a separate build, set `BLURT_DERIVED_DATA_PATH` to an absolute directory.

To build the corrected Qwen app without replacing a running older build:

```sh
BLURT_DERIVED_DATA_PATH="$PWD/build/QwenStorageFix" ./scripts/build.sh
```

The artifact is `build/QwenStorageFix/Build/Products/Debug/Blurt.app`. Building does
not switch an already running Blurt instance to this executable.

In Blurt Settings:

1. Explicitly allow microphone access.
2. Choose a recognition candidate and language, then explicitly prepare its
   model assets. Preparation may download public assets.
3. For global push-to-talk, grant Input Monitoring and enable **held Fn**.
   Hold Fn / Globe for 0.2 seconds to start, keep holding while speaking, and
   release to finish. Short taps do not start recording.

Normal Fn monitoring observes modifier changes only, not ordinary key presses,
clicks, other-app focus or typed characters. It does not suppress or change the system Fn / Globe action. If
that action opens emoji or switches input sources, adjust it yourself in
System Settings > Keyboard.

The on-screen hold control remains available without global Fn monitoring.
No recording is started automatically after a permission prompt or model download.

### Features in development

Unfinished features are compiled but hidden unless a build opts in through the
`BLURT_FEATURE_CONDITIONS` build setting. Set it in your git-ignored
`Configuration/Signing.local.xcconfig`:

```text
BLURT_FEATURE_CONDITIONS = BLURT_MEETING_TRANSCRIPTION
```

| Condition | Feature |
| --- | --- |
| `BLURT_MEETING_TRANSCRIPTION` | Record + Transcribe (menu items, session window, settings) |

GitHub release builds do not set it.

## Release a distributable build

`scripts/release.sh` builds the Release, re-signs it with Developer ID
(Hardened Runtime, secure timestamp, without `get-task-allow`), packages a DMG,
notarizes and staples it, and verifies the result with Gatekeeper.

One-time setup: store notarization credentials in the login Keychain (an
app-specific password for the Apple ID; the script never sees it):

```sh
xcrun notarytool store-credentials blurt-notary \
  --apple-id "<Apple ID>" --team-id "<Team ID>"
```

For each release, commit your work, then run one command with the new version:

```sh
bash scripts/release.sh 1.2
```

It sets `MARKETING_VERSION` to 1.2, increments `CURRENT_PROJECT_VERSION`,
commits that change, tags `v1.2`, and then builds, signs, notarizes and
packages. If a later step fails, fix the cause and run `bash scripts/release.sh`
(no version) to rebuild the already-tagged version.

The output is `build/dist/<version>/Blurt-<version>.dmg` with a `.sha256` file.
The version and team are read from the built app; the signing identity is the
valid Developer ID Application certificate for that team that expires last
(override with `BLURT_SIGN_IDENTITY`). The script refuses an uncommitted tree
(`--allow-dirty` overrides) and warns when `v<version>` is missing or not at
HEAD. `--skip-build` reuses the existing build; `--skip-notarize` stops after a
signed DMG. On rejection it saves the notary log next to the DMG.

Pushing a `v<version>` tag to GitHub does the same in GitHub Actions and
publishes the DMG as a GitHub Release; see [docs/releasing.md](releasing.md)
for the repository secrets it needs.

Developer ID signing changes the app's code identity compared with local
Apple Development builds, so macOS may ask again for microphone, system audio
and Accessibility access after switching an installed copy to the release build.

## Installed icon refresh

After installing a signed Release at `~/Applications/BlurtLocal.app`, refresh
that bundle's icon registration:

```sh
bash scripts/refresh-local-icon.sh
bash scripts/test-installed-icon.sh --require-running
```

The refresh updates only the outer application directory's timestamp and its
Launch Services registration. It does not change signed contents, permissions,
settings or credentials. If System Settings was already displaying Blurt's old
placeholder, quit and reopen System Settings normally to reload that view.

## Teams read-only experiment

Automatic Teams draft insertion and message submission are not enabled by
model download or vocabulary import. A separately scoped, read-only assistive
probe can be built with:

```sh
./scripts/build-teams-probe.sh
```

Its artifact is
`build/TeamsProbe/Build/Products/Debug/BlurtTeamsProbe.app`, with bundle identity
`sea5star.Blurt.TeamsProbe`. Only this experimental build omits App Sandbox;
Hardened Runtime remains enabled. It has no recording, clipboard, typing or
send operation. Its own Accessibility grant must be made explicitly by the
user. The normal application remains sandboxed.

The probe can inspect the focused Teams element's roles, writability flags,
text length and selection range without displaying or persisting message
content. Such metadata is not proof of safe insertion. Actual writing remains
subject to a separately authorized controlled empty-draft experiment.

## Project layout

```text
.
|-- Blurt.xcodeproj/
|-- Blurt/
|   |-- App/
|   |   `-- BlurtApp.swift
|   |-- Features/
|   |   `-- MainWindow/
|   |       `-- ContentView.swift
|   |-- Models/
|   |   `-- Item.swift
|   `-- Resources/
|       `-- Assets.xcassets/
|-- BlurtTests/
|-- BlurtUITests/
|-- Configuration/
|-- Packages/
|   `-- BlurtCore/
|       |-- Sources/BlurtCore/
|       |-- Sources/BlurtSpeech/
|       `-- Tests/
|-- scripts/
|-- CONTEXT.md
`-- docs/
    |-- guide.md
    |-- development.md
    |-- releasing.md
    `-- adr/
        |-- 0001-single-final-delivery.md
        |-- 0002-explicit-clipboard-export.md
        `-- 0003-engineering-before-delivery-qualification.md
```

## File placement

| Location | Responsibility |
| --- | --- |
| `Blurt/App/` | App entry point, scenes, and app-wide dependency composition. |
| `Blurt/Features/<Feature>/` | A user-facing feature's views, state, and feature-specific helpers, kept together. |
| `Blurt/Models/` | Legacy starter data model; active records live in the local core package. |
| `Blurt/Resources/` | Asset catalogs, localized strings, and other bundled read-only resources. |
| `BlurtTests/` | Unit tests in the existing unit-test target; mirror source feature folders as tests grow. |
| `BlurtUITests/` | UI and launch tests in the existing UI-test target. |
| `Packages/BlurtCore/` | Headless-testable data/session/review logic and native speech adapters. |
| `Configuration/` | Code-signing entitlements, separate from bundled resources. |
| `scripts/` | Existing-toolchain build and headless test entry points. |
| `CONTEXT.md` | Canonical domain vocabulary, separate from implementation details. |
| `docs/` | Product and technical documentation, excluded from app and test targets. |

Keep feature-specific code inside its feature instead of creating global
`Views`, `ViewModels`, or `Utilities` buckets. Add folders only when there are
files to put in them; extract shared services or Swift packages when a concrete
need arises, not as empty scaffolding.

The app and test targets use Xcode file-system-synchronized folders. Put files
under the matching target's directory so the navigator follows the on-disk
layout. Keep documentation and local build outputs outside `Blurt/` so they
are not bundled with the app. Existing target names and signing/deployment
defaults remain. The `BLURT_*` experimental-build settings affect only the app
target, not dependency product names, signing identities or resource bundles.

## Open the project

Open `Blurt.xcodeproj`, select the `Blurt` scheme, and use the `My Mac`
destination. The project retains its existing signing and deployment settings.
