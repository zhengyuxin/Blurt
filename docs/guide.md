# Blurt user guide

More detail on every feature. For a quick overview, see the [README](../README.md).

## Shortcut dictation behavior

- **Auto language mode (Qwen)**: When using Qwen3-ASR 0.6B or 1.7B, choose **Auto (Chinese / English)** in **Settings → Speech & Models** for automatic language detection and mixed-language dictation.
- **Explicit Discard / Dismiss**: When held edits block a new recording, the **Recording did not start** panel and main Dictation view show **Discard previous result**. Review cards expose explicit **Dismiss result** and **Restore original** buttons directly.
- **Multi-card review**: Copying or inserting any version (`Original`, `Simplified Chinese`, or `English`) clears the uncopied-edit block on sibling cards from the same dictation until edited again.
- **Text cleanup**: Dictation automatically collapses spaces between 2+ standalone uppercase ASCII letters (e.g., `A P I` → `API`) and removes a single trailing period (`。` or `.`) while preserving interior punctuation, `?`, `!`, ellipses, and dotted abbreviations (`U.S.A.`).
- **Recognition aliases**: Personal and pack `recognitionAliases` are supplied as spelling clues within Qwen's 8 KiB vocabulary context budget (after canonical terms). Azure OpenAI polishing has an opt-in **Include vocabulary hints** toggle (off by default).

## Record + Transcribe

> **In development.** This feature is hidden in release builds. To try it in your
> own build, set `BLURT_FEATURE_CONDITIONS = BLURT_MEETING_TRANSCRIPTION` in
> `Configuration/Signing.local.xcconfig`.

The menu-bar menu has **Record + Transcribe** for a separate continuous session:
system playback plus microphone, with source/time labels and local text
checkpoints. **Stop Transcription** stops capture and finishes queued text.
Closing this session window also stops capture; switching applications does not.
Ordinary dictation/model changes are unavailable while this session is active.

The first version uses the currently prepared local Qwen model. System audio uses
a private, nonmuting Core Audio process tap and requires separate macOS system
audio-recording permission; it never captures screen pixels. Microphone permission
is also required. Permission failure, output-device changes and bounded-queue
overflow are explicit interruptions, not successful complete transcripts.
Continuous transcription uses speech detection at the original audio level, with
no 64x quiet-speech retry, and passes your enabled vocabulary (including
recognition-alias clues) when available. Speak near the microphone. Ordinary
shortcut dictation retains its existing quiet-speech and vocabulary behavior.
Previously saved records are not automatically rewritten.
Pauses do not end a continuous session. A Qwen decode that reaches an end token
but returns neither text nor a partial draft is logged as an empty segment and skipped;
both sources remain active for subsequent speech, without saving a blank record.
Incomplete generation, token limits, model/detector failures and device errors
still interrupt explicitly. Ordinary shortcut dictation's empty-result handling
is unchanged.

Each source is converted to 16 kHz mono independently, so simultaneous sources
are not mixed into one waveform or presented as identified speakers. A 400 ms
quiet pause after nonquiet audio can close a segment once it contains at least
half a second. Quiet-only input does not repeatedly trigger this pause boundary:
it remains buffered up to the eight-second cap, or flushes when capture stops.
This prevents an idle microphone from filling the shared recognition queue with
half-second segments while system speech is being decoded. No samples are
discarded by this batching, and resumed speech still uses the short pause boundary.
Continuous speech is processed in chunks of up to eight seconds; when continuous
speech reaches eight seconds without a pause, the chunker looks for a low-energy
valley between 6.0 and 7.8 seconds to avoid splitting mid-syllable. New sessions
no longer display each processing chunk as a separate paragraph. Text updates as
each batch is recognized; uninterrupted speech extends the same card until a
detected pause, capture gap or stop. Pause detection carries across the eight-second
boundary and checks within input buffers, not only their ends. This is pause-based
paragraphing, not word-by-word streaming or grammatical sentence reconstruction.

New sessions conservatively hide microphone echo using acoustic evidence rather
than requiring identical ASR words. Direct waveform matching is supplemented by
four-band temporal alignment and spectral coherence, with short-window checks for
independent speech. This tolerates speaker/room coloration and microphone gain:
the same audio may be recognized as different words or numbers in the two tracks.
Confirmed echo prefers the system result; both original recognition results remain
available. Unmatched near-end speech and insufficient evidence remain visible.
Microphone capture is never muted during playback.

System audio remains an echo reference even when its recognition batch returns no
text. Such reference-only batches are not saved as blank transcripts or used as
nonexistent transcript IDs. Comparison runs locally with bounded ephemeral
evidence, not saved fingerprints. This is transcript deduplication, not a full
acoustic echo canceller. A microphone segment beginning before the system reference
is available can remain visible rather than risk hiding unpaired speech.

An opt-in regression replays user-exported speaker-only audio locally:
`BLURT_ECHO_REPLAY_PREFIX=/path/to/Blurt-export bash scripts/test-core.sh --filter MeetingEchoReplayTests`.
It expects matching `.srt`, `-system.m4a`, and `-microphone.m4a` exports; SRT must
include original segments and source labels. It checks covered speaker-only cues
and an intentionally mismatched reference. Default test runs do not open recordings.
The replay is bounded to ten minutes. When exported text omits leading or trailing
audio, supply `BLURT_ECHO_SYSTEM_OFFSET` and `BLURT_ECHO_MICROPHONE_OFFSET` from
the session's track start offsets rather than inferring them from SRT.
Exported AAC and millisecond timestamps approximate, rather than reproduce exactly,
the live PCM. Passing one recording is not universal room/device qualification.

**Show original segments** reveals the untouched recognition batches, including
hidden echo. Copy and TXT/Markdown export follow this choice; processed SRT hides
confirmed duplicates but preserves original batch timing. Export freezes the
chosen mode and text snapshot. Original text remains append-only, saved recordings
are unchanged, and existing sessions are not retroactively processed.

**Settings > Permissions & Privacy > Transcription optimization** provides
**Remove repeated fillers**, off by default. Each new meeting snapshots this
choice. When enabled, local conservative rules remove clearly repeated Chinese
fillers before substantive text, for example "额，额，我们开始" becomes "我们开始".
Single fillers, standalone replies, clear acknowledgments, quoted text, questions,
exclamations and ambiguous word boundaries are retained. The rules do not understand
every conversational context and do not remove repetitions spanning recognition
batches. Display, Copy and all transcript export formats apply the same cleanup;
**Show original segments** bypasses it. Changing the preference affects only new
sessions, not existing text, recordings, shortcut dictation or cloud consent.
The bounded queue and explicit interruption on genuine overload are unchanged.
By default only text is written to `meetings.json`, retained for
seven days; audio remains in bounded memory and is not archived.
**Settings > Permissions & Privacy > Record + Transcribe** adds **Save audio
during transcription**, off by default. When enabled, system audio and microphone
are saved as separate local M4A tracks. Set **Keep recording and transcript** to a
positive whole number of days (default 30). Each new recorded session snapshots
that duration; its audio and text expire together. Later preference changes
do not shorten existing sessions. Text-only and legacy sessions keep seven days.

Audio is streamed to local CAF staging files under `MeetingRecordings`, then
encoded to M4A when capture stops; the whole session is never held in memory.
Stopping may take longer while recordings finalize. Storage/encoding failures
are explicit interruptions, with saved text and recoverable audio preserved.
Interrupted staging is recovered on launch where possible; recovery does not
promise bytes that were not committed before a crash. Each session shows its
audio-saving choice, expiry and source-track start offsets. **Export audio...**
saves a finalized track through a native save dialog; partial sessions are
identified, and user-chosen exports are outside automatic retention.
There is no built-in playback or automatic mixing. This setting never records
shortcut dictation, uploads audio or adds another capture/permission path.

The session
does not automatically use cloud translation/polish, copy, paste or submit text.
Use **Open transcription sessions** to reopen saved text and explicitly Copy it.
An interrupted app launch marks an unfinished checkpoint as interrupted.

**Export...** beside **Copy transcript** exports the selected session as UTF-8
plain text (`.txt`), Markdown (`.md`), or SubRip subtitles (`.srt`), through a native
save dialog. Text and Markdown allow timestamps and audio-source labels to be
toggled independently. SRT always includes segment-level timestamps; overlapping
sources keep their original intervals rather than inventing word alignment.
Speaker identification is unavailable and its option is disabled.
Export takes an immutable snapshot when opened, so an active session keeps
recording and later segments are not included in that export. Partial sessions
are identified in the dialog and default filename. Cancel changes nothing;
export errors remain visible for retry. Original records are unchanged, and
user-chosen export files are outside the session's retention policy.

Headphones can still reduce ambiguous echo. Full speaker echo cancellation and
true speaker diarization are not qualified. The existing microphone shortcut path
and its latency measurement are unchanged.

## Compact results and configurable shortcuts

The dictation panel's **Polish** display switch defaults ON for polished-output
apps. Apps remembering **Original** start with the switch OFF and immediately
show only the completed local transcript; translation and polish continue
asynchronously when cloud processing is enabled. A selected, ready original can
be inserted with the double-tap shortcut and the panel closed without waiting
for bilingual results. Existing target validation still applies, and unavailable
polished text is never silently replaced by another version.

The local recognition original always remains at the top. ON additionally shows
the polished Simplified Chinese and English cards; OFF shows only the original.
Switching preserves each version's edits and makes no cloud
request. It does not enable cloud processing or fabricate a result while processing
is off, pending or failed. Cloud results stream as read-only previews, with the
default insertion language requested first. Preview updates are coalesced rather
than redrawing for every token. Copy, Insert and shortcut insertion remain disabled
for those previews until the complete response passes finish-marker and JSON
validation. Progress includes a timer; result details include first-preview and
complete processing duration.

In **Translation & Polish**, **Read available models** performs one explicit,
read-only Azure catalog request with the saved credential. It sends no dictation
text, creates no deployments and changes no configuration. Returned catalog IDs
are not verified deployment names. Timing diagnostics record request stages and
bounded provider model identifiers, never text, credentials or endpoint URLs.

Short results fit together; long text scrolls inside a capped editor.
Copy and Insert use icon buttons, secondary actions are in the ellipsis menu, and
model details and usage guidance are behind the info button. Cloud errors,
unfinished drafts and unsaved history remain visible. Clipboard and insertion
permissions are unchanged.

The panel uses its native close button instead of an extra **Close (Esc)** row.
Escape follows the same close lifecycle, including when its text editor is focused:
it cancels active dictation, preserves held results/edits and does not quit Blurt.
When the visible panel is not focused, a fresh unmodified Escape also closes it
without intercepting the original application's key. If input monitoring is
unavailable, the panel shows a notice to click it before using Escape.
If Escape is also configured as a global activation key, closing an already
visible dictation panel takes priority over starting another recording.

**Settings > Shortcuts > Key bindings** has a bolt toggle for **Fast mode** on each
hold shortcut. Fast mode starts recording on key-down with no hold filter (0 ms);
earlier 50/100 ms settings are read but now start immediately. To change a key,
remove it and add a new shortcut. Existing bindings keep their saved mode; **Hold + double tap** still
waits 200 ms, and **Press to toggle** is unchanged. Fast mode finishes on release.
When a review is held in the visible dictation panel, it retains a 200 ms gesture
window: double-tap inserts the reviewed result, while a long hold starts a new
recording. The first tap does not clear the review or its target, and unavailable
targets are not bypassed. With no held panel result, 0 ms starts immediately
without a hold filter; use it only for an intentionally dedicated shortcut.
Shorter waits increase accidental activation.
This only reduces gesture waiting, not hardware startup or the microphone
stability checks; wait for **Recording** before speaking.

Both dictation surfaces display **Key → recording: … ms** after capture is ready.
It uses the original system key-down timestamp and the audio device queue's
capture-ready timestamp, including hold detection, queued input, application setup,
hardware startup and stabilization. It is not timed from window appearance or UI
redraw, and excludes recognition/translation. The info button separates activation
and capture setup. On-screen starts are labelled **Start → recording** instead.
The value remains after release and clears on the next attempt; a cancelled or
failed startup does not publish a successful value. Invalid clocks explicitly
show timing unavailable. These measurements do not save audio or transcript text.

**Settings > Output & Apps > Default Insert** selects Original transcription,
Polished Chinese or Polished English
for applications without a saved output preference. Click any result card's
title to select the original or another language; the selected card is outlined.
The choice is remembered for the app where this dictation started, including
Copy-only apps. Switching Polish also remembers the effective selection.
New dictations restore that app's choice; changing focus after recording never
retargets it. **Per-app defaults** in Output & Apps lets you edit or reset these choices.
Only application identity/name and the output choice are stored, not window
titles or transcript text. This does not change cloud consent, processing or
insertion permissions. Recording inside Blurt uses the global fallback.
With a valid original editor,
double-tap a configured **Hold + double tap** or **Fast + double tap** shortcut (including Fn, Control or F18) to insert the selected version
and close the dictation panel after the paste request succeeds. Two short taps
must finish within 0.4 seconds; a long hold still records. Other typing/modifiers,
selection changes and stale targets invalidate the gesture. It never sends Enter
or falls back to a different text when the chosen result is unavailable.

**Settings > Shortcuts** has a shortcut list: use **Add shortcut** to keep Fn and add
another key, with **Hold to record** or **Press to toggle** selected per row.
Single keys, Escape, function keys, left/right modifier keys and combinations can
be recorded. Escape is now a valid choice; use the Cancel button to exit recording.
Ordinary keys use native macOS registration and stop their normal input while
enabled; reserved/conflicting keys report an error. Fn and modifier-only bindings
use a listen-only Input Monitoring path and preserve their system action. Caps Lock
supports Toggle, because it reports lock-state changes rather than physical release.
One shared activity monitor cancels partial double-tap sequences when other keys
intervene, without reading or storing typed characters. Double-tap insertion needs
Input Monitoring, including when activation uses a native registered function key.
Input Monitoring is serviced by a shared dedicated run loop rather than the UI
run loop. Event timing/order and subscription lifetimes are preserved across the
handoff to the main actor. Disabled monitors reject queued actions immediately;
timeouts and macOS/user disablement are reported separately without silently
re-enabling monitoring or granting permissions.
The recorder listens only in its own sheet. The binding that starts a recording
owns its stop/release; another binding cannot stop it accidentally. Existing single
shortcut settings migrate without losing the custom key, with Fn also retained.
Reset restores Fn/Hold.
The on-screen record control remains hold-to-record in either shortcut mode.
Fn examples elsewhere in this document describe the default configuration.

In **Settings > Permissions & Privacy**, **Allow access** for Input Monitoring
or reviewed insertion opens the corresponding System Settings page and a small,
movable drag guide. Drag the displayed, currently running Blurt application into
the system permission list, then turn on its switch yourself. **Show in Finder**
also reveals that same application for the system's add button. Authentication
stays in macOS; dragging alone never counts as permission. The guide checks actual
access while visible and when Blurt becomes active. It does not enable shortcuts,
grant new permission types or change microphone consent. Reopen Blurt if macOS
requests it.

## Recording waveforms

Settings lives in the main window, not a separate window. The sidebar has six
flat destinations: **Shortcuts**, **Speech & Models**, **Translation & Polish**,
**Output & Apps**, **Appearance**, and **Permissions & Privacy**. Speech & Models
combines recognition preferences and the former Models page. The menu's **Settings**
entry and Command-comma navigate to Shortcuts; **Open Blurt** returns to Dictate.
Both reuse the same main window, reopening or restoring it if needed.
Blurt starts in the menu bar without opening a window or appearing in the Dock.
Speech resources and configured shortcuts initialize independently of opening UI.
Opening the main window adds the Dock entry; it stays while that window is open,
including while minimized or viewing Dictate, History or Vocabulary. Closing it
returns to menu-bar-only mode. The floating dictation panel never adds a Dock entry.
Settings temporarily rises above the dictation panel
while in use, then returns to normal ordering when focus moves elsewhere or
you leave settings.

Explanatory details are hidden by default. Click the adjacent **info** icon for
a native popover, following AltMap's settings style. Permission states, errors,
progress and necessary warnings stay visible.
Settings pages show one heading in the content; their native visual title is
hidden while the logical window title and native controls remain intact. The
adjacent info button contains the page description. Settings and dictation share
adaptive neutral surfaces, subtle card borders and compact tool buttons
with soft grouping and restrained density.
The native sidebar, fields, pickers and keyboard behavior are preserved.

Dictate shows the current model without a selector; change models in
**Settings > Speech & Models**. The recording control stays compact, while model
metadata and shortcut guidance use info popovers. The floating dictation window pins
the captured application's icon and name above the results. It distinguishes a
bound insertion target from Copy-only, unavailable, and paste-requested states.
The indicator never follows focus to a different app or claims confirmed delivery.
Local on-screen recording still keeps its result in Blurt for explicit Copy.
The configured shortcut summary sits below the on-screen hold control, aligned
right; the menu uses the same compact keyboard-icon summary and marks disabled shortcuts.
The floating window shows only state-specific guidance: preparation/finish hints,
results, actions and actionable failures. Model and general shortcut explanations
live in its info popover; idle errors show **Needs attention**, not **Ready**.
Its default content size is 520 by 360 points and remains manually resizable.
An AppKit viewport owns the panel size; SwiftUI content cannot replace its window
size constraints. Result updates scroll internally rather than growing the window.
Recording uses one status/end-hint row and a shorter waveform without timeline
labels. The live draft uses compact spacing and an info popover for read-only
guidance; preview failures remain visible. Review does not automatically resize
the panel or move focus.
Qwen preview and final recognition first check speech presence using a bundled,
integrity-checked Silero VAD model (MIT, about 2.2 MB). A no-speech recording ends
with **No speech detected**, without a result, history entry or cloud processing.
Detection retries quiet input using a fixed-gain copy; the recognizer still receives
the complete, unmodified captured audio without trimming.
Missing or invalid detector assets produce an explicit error, never an unfiltered fallback.
Model verification/preparation overlaps microphone warmup. **Hold + double tap**
keeps its 200 ms threshold, but queued input no longer adds a second full wait after the key was
already held long enough. The microphone is not kept running between dictations.
The small detector is warmed during model setup so its first kernel compilation
does not sit on the first recording's critical path.
When another app retains keyboard focus, Esc closes the visible dictation popup
through Blurt's existing listen-only Input Monitoring path. This does not activate
Blurt or consume the other app's key. Closing, hiding for insertion, or disposing
the popup removes that subscription. If monitoring is unavailable, Blurt reports
it; click the popup before pressing Esc or use its native close button.

Model cards keep their names and actions visible. Expand a model heading to see
its provider, language, asset state and download size. Application rules instead
stay expanded: **Default application rule** selects Insert or Copy only for
ordinary apps without an override. Explicit per-app choices take precedence;
terminals and Teams still require individual opt-in, and protected processes
remain prohibited. Reset rules restores Insert and removes per-app overrides.

**Settings > Appearance > Recording waveform** offers Particle ribbon (default),
Aurora waves, Fine waveform, Mono bars and Rainbow bars, with a static preview.
The main recording view and floating panel share the chosen style. All styles
use the existing 10 Hz microphone meter and a bounded in-memory history; they
are level visualizations, not frequency spectra. No extra audio capture, FFT,
network request or recording storage is introduced. All styles have transparent
backgrounds. The horizontal axis is a fixed six-second window, from **6s ago**
on the left to **Now** on the right; height represents the timestamped volume.
New readings enter on the right and earlier readings scroll left without their
amplitudes changing. There is no centered taper, independent oscillation or
frequency analysis. The five styles only change how the same envelope is drawn.
Initial silence and low-level noise display a stationary flat line; later silence
adds flat readings without erasing earlier speech. A visual-only hysteresis gate
never filters recognition audio. Scrolling uses elapsed time at most 30 FPS,
pauses offscreen and respects Reduce Motion. Rendering stops updating continuously
once audible history has moved out of the window. Missing meter updates are not
extrapolated into a long signal.

## Optional Azure bilingual translation and polish

In **Settings > Translation & Polish**, configure Azure OpenAI (resource endpoint, deployment
name and API version) and save its API key to this Mac's Keychain. The default
route generates polished Simplified Chinese and English in one OpenAI request.
The alternative route uses Microsoft Translator first, then OpenAI to polish
both languages; configure and enable both services for that route. Translator
requires the resource region unless its resource is global.

The page groups Processing, Connection and Credentials into aligned compact
forms. **Advanced** contains API version and polish instructions and starts
collapsed. Saving configuration and verifying a connection remain separate,
explicit actions.

OpenAI supports Azure OpenAI and Foundry resource base URLs, including endpoints
ending in `/openai` or `/openai/v1`. Use `v1` or a dated API version supported by
your deployment. **Verify connection** sends a fixed test phrase, not a dictation;
it may incur charges and does not enable automatic processing.

Cloud text processing is **off by default**. Explicitly enable it and accept
the disclosure to automatically process future completed dictations. Only final
text is sent, never audio, history or editor context. Original recognition text
remains in local history. Chinese and English results are independent editable
review cards with explicit Copy and, in the Local edition, Insert; generation
never writes the clipboard or pastes automatically. Failure keeps the original
and offers explicit retry. Starting a new dictation or dismissing the result
cancels old work; uncopied edits remain protected. Generated variants are held
alongside the original in the same local history entry after generation completes.
Streaming prefixes and review edits are not saved as generated history.
All versions share the original entry's seven-day retention and deletion.
Older original-only entries remain readable; no cloud backfill is performed.
History reads schema versions 1 and 2 and writes version 2; older builds must not
rewrite these files. Failed generated-result saves remain visible and retryable
without another cloud request, and are protected from accidental dismissal on quit.

Keys are not stored in preferences or logs. Cloud requests have timeouts, reject
redirects and require supported HTTPS Azure hostnames. Arbitrary proxy URLs
and sovereign-cloud endpoints are not supported in this first edition.
Actual endpoint authentication and model behavior require verifying your own
deployment; fixture tests are not evidence of production translation quality.

### Quality, speed and optimized builds

**Settings > Translation & Polish > Preference** selects **Quality** or **Speed**. Each mode
uses its own configurable deployment; both stream bilingual polished output and
make one OpenAI request per dictation. Existing configurations retain their prior
deployment in the Speed slot, rather than silently changing models or enabling
cloud processing. Configure the Quality deployment and save before selecting it.
These labels are preferences, not guarantees of a model's accuracy or latency.

For normal use, build the optimized Local edition:

```sh
BLURT_BUILD_CONFIGURATION=Release \
BLURT_LOCAL_DERIVED_DATA_PATH="$PWD/build/PerformanceRelease" \
bash scripts/build-local.sh --confirm-local-nonsandbox
```

The artifact is `build/PerformanceRelease/Build/Products/Release/Blurt.app`.
Debug remains the script default for development and the offscreen UI probes.
Local builds disable code-coverage instrumentation; Release uses Swift `-O` and
whole-module optimization, not unchecked optimizations.

Local Debug builds are named `BlurtLocalDebug.app` / **Blurt Local Debug**, with
the separate `sea5star.Blurt.Debug` launch identity. Release keeps
the name **Blurt** and `sea5star.Blurt`, preserving its preferences and access.
The bundle and executable are both named `Blurt`; the Local feature flags remain enabled.
For a local install, put the signed Release at the fixed location
`~/Applications/BlurtLocal.app`; its visible name is still **Blurt**. Do not use old build-directory copies to grant
permissions: macOS can otherwise choose an older registered copy when reopening
the same application identity. **Settings**, the main-window Settings entry and
Command-comma all open the same Settings window in the current Release.

Model inventory checks reuse in-memory SHA-verified fingerprints when file
metadata is unchanged. Changed bytes/metadata are revalidated, unsafe paths are
still rejected, and every model-load validation still performs the complete
pinned-file hash checks. No plaintext credentials, recordings or transcript
caches are added by these optimizations.

Qwen limits MLX's reusable buffer cache to 512 MiB. The loaded model remains warm;
free buffers are trimmed after ten seconds without recognition work, and on
memory-pressure warnings. This is a cache budget, not a limit on the model's
active tensors or a guarantee of total process memory. New work cancels stale
idle cleanup, and model unload cancels its maintenance tasks.

Local `Performance` diagnostics record fixed stage names, random request IDs and
elapsed time for capture, recognition, cloud processing and insertion requests.
They never include transcripts, audio, vocabulary, app names, endpoints or keys.
They distinguish a finalized original from an unfinished draft; a paste request
is still not proof of delivery. These diagnostics are local and are not uploaded.

Audio-device construction, startup, restarts and teardown run on one serial
device executor. Release/cancel closes input acceptance immediately, and a new
recording remains excluded until old cleanup settles. The 250 ms stability gate,
capture-interruption checks and sample-format/ownership validation are unchanged.
Keychain reads run on a background dispatch queue; saved-key status explicitly
shows its loading state. Cancellation is rechecked after credential reads so
superseded text cannot start a stale cloud request.

## Reviewed Insert: local edition

The opt-in **Blurt Local** edition adds **held Fn -> release -> review/edit ->
click Insert**, without an input method or background bridge. The standard build
still uses App Sandbox and explicit Copy; **Local deliberately does not use App
Sandbox**. Both retain signing and Hardened Runtime.
This is a broader operating-system access boundary, not a change to local-only
recognition.

Build Local explicitly:

```sh
bash scripts/build-local.sh --confirm-local-nonsandbox
```

The artifact is `build/DefaultInsert/Build/Products/Debug/BlurtLocal.app`.
The script reuses the pinned SourcePackages cache; set
`BLURT_SOURCE_PACKAGES_PATH` if yours is elsewhere. It does not launch the app,
install anything, or grant permissions. Quit other Blurt builds before opening
Local. The editions share the existing bundle identity but have distinct
application names and build output paths.

1. In Settings > Permissions & Privacy, explicitly allow the required microphone, Input
   Monitoring and reviewed-insertion access. Accessibility/event-posting access
   is separate from listening for Fn. Check the chosen model in Speech & Models
   and enable held Fn in Shortcuts.
2. **Ordinary applications allow Insert by default.** Use **Settings > Output & Apps >
   Application rules** to set an exception to **Copy only**. Existing explicit
   Copy-only choices remain in force. Terminal applications and Teams keep a
   Copy-only default and can be enabled separately. The list contains running
   ordinary apps and explicitly saved rules, not scanned documents or a
   background usage history.
3. Put the intended application's ordinary text-input window in front, preferably
   with an empty caret. Start Fn there, not from Blurt's editor. Wait for Recording,
   speak and release. Keep that document, field, caret and selection unchanged.
4. Review/edit the text, then click **Insert into the application's name**. The panel
   relinquishes editing focus, the original frontmost window is rechecked, the reviewed
   text is explicitly copied, and one paste request is sent to that process.
   Copy remains available as a separate action.

Insert replaces the system clipboard. It does not save/restore unrelated
clipboard contents, synthesize Enter, insert live drafts automatically, or retry
an uncertain paste. The UI says **Paste requested**, not **delivered**: posting
events is not proof that an editor accepted the text. Check the result before
repeating any action.

**Window compatibility mode** exists because Sublime's AX focused-element/window reads can fail, even with a
longer timeout. Blurt no longer makes those unavailable caret APIs a prerequisite.
The generic edition records the chosen application's bundle identity, process,
launch time when available, and signed-code identifier/hash. It revalidates that
snapshot rather than accepting any process with the same display name. A
restart, code replacement or unavailable/invalid signature rejects the old
request. The original frontmost on-screen ordinary window is tracked using
WindowServer's front-to-back order. Multiple windows and
displays are allowed; a different window becoming frontmost rejects the old
request instead of retargeting it.

This deliberately does **not** prove that the original caret, selection or
document inside that window stayed unchanged. Paste uses the window's **current**
editing position, and can replace a selection. Keep an ordinary document active;
consoles, command palettes and other controls cannot be distinguished by window
metadata and must not be treated as ordinary text fields. New terminal and Teams
rules default to Copy-only for different reasons: terminals carry an execution
risk, while Teams preserves the user's earlier separate opt-in scope. Teams is
not technically prohibited and is not labelled as a terminal. Terminal warnings
explain that pasted newlines may execute commands or submit input without a
synthesized Enter. System authentication and Blurt's own processes cannot be enabled.
Detected secure keyboard input blocks insertion, but this is not a claim that
every password field or embedded console can be identified.
Missing permissions or a changed process/window retain the result for Copy.

Application overrides are versioned local preferences. The default change does
not overwrite saved rules. Re-enabling an explicit Copy-only rule or a default
exception requires confirmation, including removing an explicit disable by
selecting Default. Resetting rules removes overrides, enables ordinary apps and
restores terminal/Teams Copy-only defaults. Corrupt or ambiguous rules make all targets Copy-only with a visible
error until the user resets them. Changes affecting a bound application revoke
the old request. No application is automatically enabled by observing it.

Only process/window geometry and identifiers are queried; original document text,
selected text, window titles and AX caret fields are not read. The clipboard is
checked against the explicit export immediately
before a paste request; neither that text nor target metadata goes to the model.
History retains the recognition original and is not marked delivered by a paste
request.

Local reuses existing Blurt container data when present, without moving or
merging it. If no container exists it uses its normal Application Support
location. Conflicting populated locations block loading instead of picking one
silently. A process-lifetime data lock prevents simultaneous writers to the
chosen store. Keep only one Blurt edition running.

The core checks cover one-use requests, cancellation/reentrancy, changed reviews,
application rules, process identities and data ownership.
`scripts/test-clipboard-ownership.sh /absolute/path/to/app` tests the actual
exporter on a private named pasteboard, the caller's own signing identity, and
rules in an isolated preference domain. It never uses the general clipboard for
these checks. Sublime window-level insertion has been checked by hand; other application/control combinations still require manual checks, not a
universal compatibility claim.

The opt-in read-only diagnostic
`BLURT_READONLY_WINDOW_PROBE=1 ./scripts/test-core.sh --filter WindowInsertionTargetTests`
exercises the real window lookup for the running Sublime process without
activating it or reading text. It does not paste.

## Everyday workflow: sandbox edition

The normal app now uses **held Fn -> read-only live draft -> final review/edit ->
explicit Copy -> manual paste**. It does not depend on an input method or XPC helper.

1. Choose and prepare the local model in **Settings > Speech & Models**. In
   **Permissions & Privacy**, allow microphone/Input Monitoring explicitly;
   enable held Fn in **Shortcuts**.
2. Hold Fn for 0.2 seconds. A dictation window appears without taking keyboard
   focus; speak when it indicates recording. Live text is a draft and can revise
   earlier words while you continue speaking.
3. Release Fn and wait for the complete result in the same window, check/edit it, and click
   **Copy and close**. Switch to your application and paste with **Command + V**
   yourself. No text is copied, pasted or submitted automatically.

The result does not disappear after two seconds and is not subject to the old
three-second automatic-insertion window. Closing the window during recording or
recognition cancels that request; late callbacks cannot reopen or replace it.
The menu's **Open dictation window** restores the current review.

History retains the recognition original. Review edits are for the explicit
copy, not an automatic rewrite of history. Nonblank, uncopied edits remain in memory when
the review window closes or history is removed; copy, restore or dismiss them
before starting another dictation or quitting. A failed copy keeps the window
and edits available and does not claim clipboard success.
Clearing the review completely does not delete history or write the clipboard,
and does not block the next Fn recording. The window then says **Ready for next
dictation** instead of asking the user to copy empty text.

Build this version without replacing a running older app:

```sh
BLURT_DERIVED_DATA_PATH="$PWD/build/SandboxGeneric" ./scripts/build.sh
```

Open `build/SandboxGeneric/Build/Products/Debug/Blurt.app` yourself after quitting
the older Blurt instance. Use your normal system input source; no helper setup or
input-source change is needed.

### Microphone startup and interruption

Keep holding Fn while the status says **Starting microphone**; speak after it
changes to **Recording**. Input hardware can renegotiate its format while starting.
A captured native trace showed 48 kHz changing to 24 kHz before engine start, with
the configuration notification arriving roughly 90 ms after the start call.
The earlier implementation immediately classified that notification as a
recording interruption.

The app now keeps preparation separate from recording. It requires a running
engine, a fresh input buffer and 250 ms without startup/configuration changes
before enabling capture. Every start, including Fast mode, keeps up to 0.6 s of
audio heard during that gate and add it to the recording once the gate passes;
any configuration change during the gate discards it, so no audio from an unstable
format joins a recording. The startup latency is then measured to the first retained
frame. Fast mode (the bolt toggle on a hold shortcut) also starts the microphone
on key-down, overlapping hardware startup with hold detection; a release before
activation, a double tap, an intervening key or one second without activation stops
it without delivering any audio. The tap does not force the format read before
hardware startup; the recognizer receives the format actually observed when
capture becomes ready.

Qwen capture uses an AudioQueue input device with 256-frame buffer requests and
the default input device's current sample rate/channel count. Borrowed buffers
are copied before entering the existing bounded stream; warmup keeps only format
metadata. Device changes and callback/enqueue failures retain fail-closed behavior.
Apple recognition retains its AVAudioEngine input path. Both paths still use the
same 250 ms stability gate; preparation polls every 5 ms, then recording health
checks continue every 20 ms.

With microphone permission already granted, startup prepares CoreAudio device
metadata before enabling shortcuts. This does not create/start an audio queue,
record audio, or mark the microphone as recording. Each capture rechecks current
device metadata and disposes its audio queue at the end; the microphone is not
kept running between dictations (Fast mode only opens it from key-down).

Preparation is limited to three seconds from its start. A stopped engine may be
restarted at most twice within this preparation phase, with a fresh tap and fresh
input required. An already-stopped engine restarts without a pre-restart quiet
wait; the full 250 ms quiet interval still applies after restarting before capture.
Releasing Fn, cancelling or closing during preparation prevents
late activation. A genuine configuration change, format change or stopped engine
after **Recording** still interrupts the request; no automatic restart joins an
unknown gap into a supposedly complete transcript.
A detected input error cannot be overwritten by a concurrent normal stop.

The `AudioCapture` diagnostic category records lifecycle events and ready
sample-rate/channel counts only, never audio, text or device names. Synthetic
tests replay the startup timing through the actual tap callback and exercise
24/48 kHz conversion; they do not substitute for a live device/Fn check.

### Settings and dictation-window placement

Settings uses the main window's sidebar and detail pane, with no second window,
secondary sidebar or category tabs. The main window starts at 1000 x 720 points
and can resize down to 850 x 600. Longer explanations open from adjacent info
buttons; permission actions, model preparation and cancellation, status and
errors remain visible. Returning to Blurt refreshes the displayed permission
state without requesting access or enabling Fn automatically.
Each settings page uses the existing native titlebar for its title and page info;
there is no second in-content title block. **Application rules** keeps the default
rule visible and starts **Per-app rules** collapsed. Expanding it grows the page,
using only the outer settings scrollbar and aligned trailing picker edges.

**Appearance > Keep open when switching apps** is OFF by default. A switch to
another ordinary application closes only the dictation panel, using the normal
close lifecycle: active dictation is cancelled, but completed results and
uncopied review edits remain held. Interacting with Blurt does not close the panel.
Turn the setting ON to retain the panel across app switches; insertion-target
validation still applies and never retargets a different app. Changing the setting
affects subsequent switches, not the currently open window immediately.

**Appearance > Window placement** defaults to **Mouse window**. On each opening,
including subsequent Fn recordings, Blurt centers its panel over the frontmost
ordinary window under the mouse. For a window spanning displays, it uses the
portion on the mouse's display. The panel remains inside that display's usable
area; no suitable window or unavailable metadata falls back to the mouse display.
It does not continuously move while speaking.

Placement uses window rectangles, numeric identifiers, layer and opacity only.
It does not read titles, owner names, selections or document text, take screenshots,
request Screen Recording/Accessibility, move other windows or authorize insertion.
Microphone startup is initiated before this placement lookup; the panel can show
its preparation state while the device settles. Fn presentation still does not
take keyboard focus, and copying/pasting remains explicit.

The optional **Last position** mode retains the panel's position for the current
app session and recovers it onto an available display after a monitor disconnect.
The selected mode persists across launches; the exact panel frame does not.

After building the Debug app, the isolated native-layout probe can run with:

```sh
BLURT_SETTINGS_BUILD_PATH="$PWD/build/SandboxGeneric" bash scripts/test-settings-layout.sh
```

Set `BLURT_SETTINGS_BUILD_PATH` for another derived-data directory,
`BLURT_SETTINGS_APP_NAME=BlurtLocal` for the Local edition, and
`BLURT_SETTINGS_PACKAGES_PATH` when the build reused a separate SourcePackages
cache. The probe links the real app's Debug library using a separate signed,
sandboxed identity. It renders synthetic Settings views in unshown windows,
checks small/dark layouts, the shared Settings entry and visible actions, exercises preferences in
its own domain, and checks real geometry availability without printing window
metadata. It never starts dictation, shows or activates windows, requests privacy
grants, downloads assets, or reads the normal app's transcript/vocabulary stores.
Generated images are renders of these synthetic views, not desktop captures.
Synthetic 10 Hz audio-level replay checks intermediate frames, transparent
backgrounds and silent startup; a native window spy checks Settings activation,
delayed creation and temporary ordering without activating a real window.
These checks do not replace manual Fn/focus testing with the real app.

### Live draft versus final transcript

Qwen preview keeps microphone collection independent of inference. It offers the
first complete recorded prefix after one second of converted 16 kHz mono audio,
then checkpoints at 2, 4, 6 and 8 seconds. From 8 to 32 seconds, previews are
spaced four seconds apart; after 32 seconds they are six seconds apart
(38, 44 and later). This reduces repeated full-prefix work in long recordings
without dropping any samples from the final recognition.
This is rolling re-recognition through the pinned
native MLX runtime, not a claim that its token-output stream accepts live audio.
The draft replaces the previous hypothesis instead of blindly appending chunks.

At most one preview inference runs, with only the newest additional audio prefix
waiting. Long recordings can increase compute cost and reduce refresh frequency;
neither the first-preview threshold nor the refresh interval is a latency guarantee.
On release/cancellation,
speculative work is cancelled and settled before final recognition of the complete
audio. An in-flight native operation may still need to reach a cancellation check.
The 180-second recording and bounded-generation safeguards remain unchanged.

The live display is read-only, never copied automatically and never treated as
final history. The final result enables the existing editor/Copy flow. A preview
failure is shown separately while recording/final recognition remain available;
failed or invalid final recognition may retain an actual preview only as an
explicitly unfinished draft. Stale request updates cannot replace a new result.

The Apple candidates use native volatile results instead of Qwen's prefix
re-recognition. Confirmed and provisional time ranges are accumulated separately:
revisions replace overlapping provisional text, late hypotheses cannot overwrite
confirmed segments, and an unfinished volatile result is never promoted into a
completed transcript when the stream ends.

`BlurtQwenProbe --live-preview` replays an explicitly supplied public audio file
at its sample-clock rate and reports draft timestamps before recording ends,
followed by the full final transcript. It requires the same already-prepared
local model/audio arguments as the ordinary probe and never downloads.
Its `finalizationSeconds` measures release through the final result, including
preview cancellation/draining; `previewDrainSeconds` and `finalInferenceSeconds`
report those phases separately.

The first-draft tuning was checked against the same existing 0.6B public samples
with networking denied. In the repeat English comparison, first nonempty text
moved from approximately 2.19 s to 1.16 s; Chinese moved from 2.17 s to 1.14 s,
with unchanged final text. One initial new English run took 3.43 s, so timing
variation remains and this is not a promise that every run or the
1.7B model reaches those timings. The change adds one early opportunity rather
than doubling the ongoing preview rate.

## Choose and prepare models

The Dictate page and menu show the selected model explicitly. The **Models**
page lists two Apple system models and two Qwen candidates, with their provider,
language, installed/download state, vocabulary support and known limitations.
Choose **Use this model**, or **Use and download / prepare** when assets are missing.

| Candidate | Assets |
| --- | --- |
| Apple SpeechTranscriber | Managed by macOS; exact weight versions and sizes are not exposed. |
| Apple DictationTranscriber | Managed by macOS; experimental vocabulary hints and spoken-punctuation behavior. |
| Qwen3-ASR-0.6B (MLX 4-bit) | Pinned `mlx-community/Qwen3-ASR-0.6B-4bit` conversion, approximately 0.71 GB of files. |
| Qwen3-ASR-1.7B (MLX 4-bit) | Pinned `mlx-community/Qwen3-ASR-1.7B-4bit` conversion, approximately 1.61 GB of files. |

The Qwen choices are real local neural-model backends, not aliases for Apple
Speech or hosted Qwen APIs. They use community-converted, decoder-quantized
weights rather than claiming to be original full-precision checkpoints.
Downloads are confined to the explicit preparation path. Files are staged,
size/hash checked, and published only as complete installations in Blurt's
Application Support directory; cancellation or a failed check is not readiness.
Recognition loads that local directory and does not invoke a Hub model download.
Inventory receipts are not loading authorization: the app hashes the pinned
files again at the native acquisition boundary and rejects a changed directory.
The untrusted derived `tokenizer.json` cache is discarded at that boundary and
regenerated from verified vocabulary/configuration by the pinned runtime.
This repair does not redownload valid weights. Installed Qwen entries expose
**Verify / prepare** for an explicit recheck.

Model storage validates ancestor metadata and opens the permitted directory
directly before using descriptor-relative operations within it. It does not
require directory-read access to `/Users` or other ancestors outside the app's
grant. Link rejection, directory-identity checks and verified publication remain
enabled. Preparation failures retain their specific reason in the model status.

Qwen receives mono 16 kHz audio and enabled canonical phrases. This candidate
limits a recording to 180 seconds, context to 8 KiB, and generation
to 4096 tokens. These are explicit safety limits, not quality or speed claims.
The decoder requires an end token; exceeding a limit retains only an unfinished
draft when text exists. It does not silently truncate, remove repetitions, or
summarize spoken self-repairs. Cold loading can add latency.

Changing the model or language immediately clears the previous readiness and
installed label. A late availability result for an earlier selection cannot
mark the new selection ready.

While preparation is active, **Cancel preparation request** on the Models page
revokes Blurt's request. Each asynchronous preparation stage checks cancellation
before advancing, and a cancelled request cannot report readiness. Refresh
availability afterwards to inspect the files. Cancelling Apple preparation does
not promise to delete shared files or stop all system-managed download attempts.

New history entries record the recognition model identifier used for that
request. Older records remain readable and are labelled as having no recorded
model identity rather than being attributed to the current selection.

The headless tests cover asset state transitions, installation errors, progress
delivery and cancellation with a controlled asset provider. They do not download
real Apple assets or qualify recognition quality. Qwen's audio and generation
boundary checks likewise do not replace a real-model experiment.

### Headless Qwen validation

`./scripts/build-qwen-probe.sh` builds a separate command-line tool through Xcode
so the native Metal resources are present. It does not start an application or
record from a microphone. Supply an explicitly authorized mono 16 kHz audio file:

```sh
build/QwenProbe/Build/Products/Debug/BlurtQwenProbe \
  --model-directory /absolute/path/to/verified/qwen-model-files \
  --audio "$PWD/build/QwenValidation/asr-en-16k.wav" --language English
```

Prepare and verify that model directory explicitly before running the probe;
the probe itself never downloads. Either Qwen size can use the same native
runtime. The tool prints the supplied file's transcript and processing time; it is a
controlled validation tool, not background audio collection or a UI file-import
feature.

## Vocabulary collections and sharing

Vocabulary has a collection list on the left and terms on the right: **Personal**,
**All enabled**, and installed read-only packs. Existing personal words retain
their IDs, spelling, enable switches and observations; no source is inferred from
matching a starter pack. **Import > Starter packs** offers the existing Kubernetes,
Azure and Windows applications collections (95 terms total) as managed packs.
Windows application names do not add Windows platform support.

Use **Import > From file...**, or drop one `.blurt-vocab.json` / `.txt` file onto
Vocabulary. Every import has a preview and new packs default to disabled.
JSON retains the publishing ID, revision, terms and observations. TXT is UTF-8,
one literal term per line; blank lines are ignored and canonical duplicates are
reported. TXT creates a new pack with a user-confirmed name, not an update.
**Import > Paste personal terms...** retains the older personal-list merge flow.
Files are limited to 5 MiB / 10,000 entries; invalid input is rejected, not truncated.

Right-click a pack for **Enabled**, **View info**, **Export**, **Update from file**
or **Delete**. The same ID and higher revision opens an explicit added/removed/
changed-entry preview and preserves local enable state and priority. The same
revision with different contents is a conflict; older revisions cannot replace
newer ones. Stale previews must be refreshed. Catalog updates are atomic, separate
from `vocabulary.json`; deleting a pack never deletes personal words.

Personal words take priority, including disabled personal words: an enabled pack
cannot reactivate one. Otherwise the earliest installed enabled pack supplies a
canonical word, with each word included only once. **Copy to personal** opens an
editable draft and preserves current effectiveness; an existing personal match is
opened unchanged. Observations remain evidence, never automatic replacement rules.

**Export** forwards an original pack without local settings or personal overrides.
Exporting selected Personal / All enabled terms creates a new pack at revision 1;
personal observations are excluded unless explicitly selected. TXT export warns
that pack identity, versions and observations are lost. All exports freeze a
snapshot and use a native save dialog; no automatic sharing or network request occurs.

Example exchange file:

```json
{
  "format": "blurt.vocabulary-pack",
  "schemaVersion": 1,
  "pack": {
    "id": "919af06f-a8ab-4934-b6db-d4b85c1dfa80",
    "name": "Cloud Native",
    "revision": 1,
    "description": "Shared technical vocabulary"
  },
  "entries": [
    {"id": "kubernetes", "term": "Kubernetes", "recognitionAliases": []},
    {"id": "kubectl", "term": "kubectl", "recognitionAliases": []}
  ]
}
```

Keep package and entry IDs stable when publishing revisions. `schemaVersion`
describes the file format, while `pack.revision` describes package content.
Unknown fields/versions, duplicate JSON object keys, repeated entry IDs/canonical
terms and invalid text are rejected. Terms and observations use the existing
256-Unicode-scalar limit, with at most 64 observations per term.
Optional `pack.sourceURLs` are plain HTTPS provenance labels, not fetched or
treated as proof of identity. This format does not contain scripts, snippet
expansion keywords, local paths, usage history or credentials.

For each recording, Qwen selects whole canonical terms within its 8 KiB context
budget; experimental Apple vocabulary uses up to 100 hints per request.
Terms are considered in saved vocabulary order, skipping those that do not fit;
recognizer control-token spellings are excluded from Qwen context.
Partial coverage is reported in the recording UI. Saved entries are never
automatically deleted or disabled, and these context budgets do not block recording.
A rejected recording attempt shows **Recording did not start** and its reason
instead of stale result cards. The previous result and unexported edits remain
available through **View previous result**; hidden results cannot be quick-inserted.

Pack identity and version are retained separately from personal entries.
Importing a pack does not establish its publisher's identity or recognition quality.

## What is and is not enabled

| Area | Current behavior |
| --- | --- |
| Recording | In-memory microphone capture, bounded copied buffers, explicit cancellation and finalization. |
| Standard transcription | Local `SpeechTranscriber`; it does not consume saved vocabulary hints. |
| Experimental vocabulary candidate | Local `DictationTranscriber` with up to 100 canonical hints. It may interpret spoken punctuation and is not qualified for the literal-control-word contract. |
| Qwen candidates | Native MLX 0.6B/1.7B 4-bit local models, pinned public assets, explicit preparation, and canonical context. |
| History | Versioned local text storage, seven-day expiry, deletion, and explicit error reporting; no default recording archive. |
| Vocabulary | Manual entries and observed recognition mistakes; no background collection, automatic learning or string-replacement rules. |
| Live draft | Read-only provisional text while recording/finalizing; earlier words may change and drafts are not automatically exported. |
| Review | Editable only after final recognition or an explicitly unfinished failure result; uncopied edits are protected and do not overwrite the history original. |
| Clipboard | Written only after an explicit Copy action, using the reviewed text. No automatic paste transport. |
| External delivery | Disabled in the normal app. Paste manually into your chosen application. |

Failed or interrupted processing is not reported as a completed dictation.
Changing microphone configuration stops the request rather than silently
finalizing only its captured prefix. A second busy input cannot take ownership
of, or hide the indicator for, the active recording.

The app retains App Sandbox and Hardened Runtime. Microphone capabilities and
the explicitly approved outgoing-network entitlement support capture and public
model downloads and explicitly enabled cloud text processing. No incoming-network
entitlement is added. Audio and vocabulary databases are not uploaded; final
dictation text leaves the Mac only after cloud text processing is enabled.
OS privacy
permission grants remain the user's choice. The normal app no longer has a
Mach-lookup exception or an input-bridge connection. The Teams probe has neither the
microphone nor outgoing-network entitlement.
