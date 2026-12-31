# Changelog

All notable changes to Blurt are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- **Direct Discard / Dismiss controls**:
  - Added an explicit **Discard previous result** button on the `"Recording did not start"` panel and the main Dictation view when held edits block a new recording.
  - Replaced the hidden `...` overflow menu in review cards with explicit **Dismiss result** and **Restore original** buttons.
- **Qwen `Auto (Chinese / English)` language mode**: Local Qwen3-ASR models now support automatic language detection and bilingual code-switching, stripping Qwen's `language <Detected><asr_text>` output header.
- **Recognition aliases activated**:
  - Local Qwen injects valid `alias -> term` spelling clues into remaining 8 KiB vocabulary context budget without displacing canonical terms.
  - Optional **Include vocabulary hints** toggle (off by default) in Azure OpenAI cloud polish settings to send matched terms and aliases for technical-term repair.
- **Spaced uppercase acronym cleanup** (`SpacedUppercaseCleanup`): Collapses runs of 2+ standalone uppercase ASCII letters separated by spaces (e.g., `A P I` -> `API`, `P R` -> `PR`) while preserving single letters, dotted abbreviations (`U.S.A.`), and lists (`A, B, C`).
- **Trailing period cleanup** (`TrailingPeriodCleanup`): Removes a single trailing Chinese (`。`) or English (`.`) period at the end of dictations while preserving interior periods, `?`, `!`, ellipses, and dotted abbreviations.
- **Engineering & CI**: Added `.swift-format`, `.github/CODEOWNERS`, SwiftPM Dependabot checks, SHA-pinned GitHub Actions, SwiftPM caching, and ad-hoc `BlurtTests` build/test in CI.

### Changed
- **Performance**:
  - Warm Qwen dictations verify loaded model integrity via descriptor fingerprints (`verifyLoadedDirectory`) instead of re-hashing 0.7–1.6 GB weights and rebuilding `tokenizer.json` on every recording.
  - Enabled `asyncEval` GPU/CPU pipelining, immediate prefill-logits release, duration-scaled generation token limits, and a fast CPU silence check (`peak < 5e-5`) before invoking MLX `SileroVAD`.
  - Default **Hold** mode now prewarms the microphone on key-down to overlap hardware startup with hold detection.
  - Expanded AudioQueue ring buffer from `3x256` (~16 ms) to `6x512` (~64 ms) and removed redundant PCM buffer copies in the capture path.
  - Isolated 10 Hz waveform level updates into `RecordingWaveformSection`, precomputed static gradients, and checked speech model availability in parallel.
- **Recognition accuracy**:
  - Short Qwen utterances (< 1.0s) are padded to 1.0s after VAD passes to match Qwen3-ASR's encoder window.
  - Vocabulary context budgets now prioritize enabled personal terms (including CJK and `N–Z`) ahead of pack terms.
- **Review friction**: Copying or inserting any variant (`Original`, `Simplified Chinese`, or `English`) acknowledges sibling uncopied scratch edits for that same turn until edited again.
- **Record + Transcribe (in development)**: Added low-energy valley splitting (6.0–7.8s) to avoid cutting mid-syllable at 8.0s, enabled vocabulary/alias hints for continuous transcription, and coalesced disk checkpoints within 1.5s.

## [1.1] - 2026-11-21

### Added
- Native local macOS push-to-talk dictation with Apple Speech and Qwen3-ASR (0.6B / 1.7B, MLX 4-bit).
- Explicit review panel with Copy and optional Local-edition Insert.
- Personal vocabulary and shareable vocabulary packs.
- Opt-in Azure OpenAI / Microsoft Translator bilingual polishing with Keychain credentials.
- Signed, notarized DMG release workflow.
