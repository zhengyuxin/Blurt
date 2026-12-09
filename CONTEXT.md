# Blurt

A domain vocabulary for turning speech into written text while preserving the
speaker's meaning and not inventing new content.

## Language

### Speech and meaning

**Dictation**:
Conversion of a speaker's utterance into written text that preserves its meaning.
It does not infer executable commands from an intended operation or invent
unspecified parameters.
_Avoid_: Command generation, intent completion

**Active dictation**:
A dictation currently being recorded, finalized, or delivered.
An ended dictation retained as a held transcript or history entry is not an
active dictation.
_Avoid_: Transcript history, pending user review

**Normalization**:
Meaning-preserving changes limited to repairing technical-term recognition
errors and restoring punctuation.
Filler words, spoken self-repairs, and spoken punctuation or control words are
retained as dictated content, not removed, summarized, or expanded as commands.
_Avoid_: Semantic rewriting, command generation

**Spoken self-repair**:
A correction or reversal the speaker expresses during the same dictation.
It remains part of the utterance rather than being collapsed into an inferred
final intention.
_Avoid_: Term correction, post-delivery edit, permission to summarize

**Spoken alias**:
A spoken expression the user explicitly authorizes to be replaced with a fixed
written form.
Its substitution does not infer an operation or add unspecified arguments.
_Avoid_: Recognition alias, synonym, inferred command

**Recognition alias**:
A recorded textual form produced when a recognizer misidentifies a particular
term.
It is evidence for a possible correction, not authorization to replace a
correctly dictated expression.
_Avoid_: Spoken alias, synonym

**Term correction**:
Repair of a recognition error to recover the technical term the speaker
actually said.
_Avoid_: Synonym substitution, translation

**Spoken reference**:
A human annotation of what was actually spoken, before applying authorized
textual normalization.
It is not a reconstruction of a command or action the speaker might have
intended.
_Avoid_: Expected transcript, inferred intent

**Expected transcript**:
The text a spoken reference should produce after only the explicitly permitted
normalization.
_Avoid_: Verbatim reference, idealized command, unrestricted rewrite

**Critical transcription error**:
A change that reverses a negation, alters a specified quantity or critical
identifier, invents unsupported content, or otherwise changes the requested
action or its authority.
Its significance does not depend on whether it originated in recognition or
normalization.
_Avoid_: Harmless formatting difference, average error allowance

**Command generation**:
Production of executable command syntax from a description of an intended
operation, rather than from dictation of the command itself.
_Avoid_: Dictation, normalization

### Transcripts and delivery

**Draft transcript**:
A transcription candidate that may still change and has not been delivered to
another application.
The live dictation window may replace or withdraw this read-only hypothesis
while recording. It is not editable final review, confirmed history, or an
implicit clipboard export.
_Avoid_: Final transcript, delivered text

**Final transcript**:
The completed text selected for delivery, with no automatic revision pending.
Finality describes the text's stability, not a guarantee of perfect recognition.
_Avoid_: Draft transcript, first visible text

**Unfinished transcript**:
A transcript whose agreed normalization is incomplete.
It is not eligible for automatic delivery; the user may explicitly choose to
use it as-is.
_Avoid_: Final transcript, automatic fallback

**Delivery**:
The one-time insertion of a final transcript into its authorized dictation target.
After delivery, the text belongs to the user and is not automatically revised
by Blurt.
_Avoid_: Preview, provisional insertion, progressive replacement

**Delivery attempt**:
A request to insert a final transcript into its authorized dictation target.
Starting an attempt does not by itself establish that delivery occurred.
_Avoid_: Delivery, insertion confirmation

**Uncertain delivery**:
A delivery attempt whose outcome at the target cannot be confirmed.
It is not a known non-delivery and does not authorize an automatic retry.
_Avoid_: Definitely not inserted, safe to retry

**Automatic-delivery window**:
The interval after the user ends a dictation during which Blurt may initiate
automatic delivery.
A result arriving after this window is held for explicit use rather than
automatically inserted.
_Avoid_: Inference target, unlimited waiting

**Final-delivery latency**:
The elapsed time from the user ending a dictation to the complete final
transcript being inserted into its authorized target.
Draft appearance or a transcript merely becoming ready does not constitute
delivery.
_Avoid_: ASR latency, time to first character, inference latency

**Dictation target**:
The input location within an input surface authorized by the user when starting
a dictation.
A focus change, an edit at that location, or inability to confirm the location
invalidates it for automatic delivery.
_Avoid_: Current focus, completion-time target

**Input surface**:
A specific editable region with its own text-entry, submission, and undo
behavior.
Support for one surface does not imply support for every surface in the same
application.
_Avoid_: Application name, bundle ID, all text fields

**Message composer**:
An input surface for preparing a message to an agent or conversation.
It is distinct from a shell command prompt even when both appear in a terminal
window.
_Avoid_: Terminal window, shell command prompt

**Message submission**:
The user's explicit act of sending the composed message to its recipient.
Dictation delivery populates the composer but does not perform submission.
_Avoid_: Delivery, transcript export, newline

**Suspended delivery**:
A delivery withheld because its dictation target is invalid or unconfirmed,
or the required normalization could not be completed.
It cannot resume without explicit user action.
_Avoid_: Cancellation, automatic retargeting

**Held transcript**:
A transcript kept available within Blurt when automatic delivery has not occurred.
It is not implicitly copied to the clipboard or inserted elsewhere.
_Avoid_: Clipboard backup, delivery history

### Data and context

**Transcript history**:
A retained local record of dictation text, distinct from source recordings
and captured application context.
Entries are subject to a retention period and user-requested deletion rather
than permanent archival.
_Avoid_: Audio archive, context archive, diagnostic log

**Transcript export**:
The user's explicit transfer of a transcript from Blurt to the system clipboard.
The exported copy is then subject to the system's and receiving applications'
handling, rather than Blurt's local processing boundary.
In the current review-and-copy flow, the user may edit the confirmation text
before exporting it. Those edits do not overwrite the stored recognition
original, and copying does not constitute delivery or message submission.
The Local edition's explicit Insert action also exports the reviewed text, then
requests one paste into the original editor. A paste request alone is not
confirmed delivery, and never constitutes message submission.
The explicitly approved window-compatibility mode binds the original frontmost
window, not a verified unchanged caret. Paste uses that window's current editing
position and may replace its current selection.
_Avoid_: Automatic backup, local result retention

**Dictation data**:
Audio, transcripts, captured application context, and personal vocabulary
associated with a user's dictation.
Publicly distributed model files and domain packs are not dictation data.
_Avoid_: Public assets, anonymous model input

**Local processing**:
Collection and processing of dictation data entirely on the user's current Mac,
without Blurt transmitting that data to another device or remote service.
Installing public models or domain packs does not constitute remote processing
of dictation data.
_Avoid_: Local by default, remote self-hosting, private-cloud processing

**Cloud text processing**:
The user's explicit opt-in to sending completed dictation text to configured
remote translation and polishing services. Speech recognition remains local;
cloud text processing is not local processing of that text.
_Avoid_: Cloud speech recognition, automatic cloud fallback

**Bilingual polished result**:
Chinese and English transformations of a completed dictation, retained separately
from the recognition original for the user to review and explicitly export.
Generation alone neither delivers text nor revises a previously delivered text.
_Avoid_: Recognition original, confirmed translation accuracy, automatic delivery

**Target context**:
Information needed to identify and validate the authorized dictation target.
Its purpose is delivery validation, not enriching a transcript or learning
vocabulary.
Geometry used to place Blurt's own dictation window is presentation only. A
window under the mouse is not thereby an authorized dictation target or a source
of language context.
_Avoid_: Language context, prompt input

**Language context**:
Additional linguistic information supplied to help interpret the spoken
utterance.
It is distinct from information used solely to validate a dictation target.
_Avoid_: Target context, delivery authorization

**Enabled vocabulary**:
The terms and recognition-alias entries the user deliberately makes available
for dictation.
Enabling vocabulary supplies correction clues, not permission to substitute
spoken control words or correctly dictated synonyms.
_Avoid_: All observed text, automatically harvested vocabulary
