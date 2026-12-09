# Treat clipboard writes as explicit transcript export

Writing a transcript to the system clipboard is an explicit user export,
not an internal transport or automatic failure-recovery mechanism.
An automatic write can replace unrelated copied content and expose the copy
to system or clipboard consumers, so v1 forbids both always-copy backups and
temporary overwrite/paste/restore.
Unsupported or uncertain delivery is retained for explicit handling rather
than bypassing this boundary; narrower automatic compatibility is accepted,
and receiving-app or system behavior after deliberate delivery or export
is outside Blurt's local-processing promise.

On 2026-09-11 the user chose explicit export as the normal product flow:
held Fn opens a dictation window, recognition remains local, the user reviews
or edits the result, then clicks Copy and pastes manually.
Review edits do not overwrite the saved recognition
original; uncopied edits remain protected until copied, restored or dismissed.
Neither recognition completion nor a delivery failure writes the clipboard.

On 2026-09-14 the user approved a separate local non-sandboxed edition with an
explicit Insert button after review. This button is an explicit clipboard export
followed by one paste request to the revalidated original editor; it is not a
background transport or recognition-completion fallback. Clipboard replacement is
disclosed, and previous clipboard contents are not saved/restored. The sandbox
edition stays Copy-only. A paste request does not establish insertion or message
submission, and an uncertain request is never retried automatically.

Later on 2026-09-14, after native AX reads failed for the user's Sublime instance,
the user explicitly accepted window-level compatibility. The original Sublime
process and frontmost ordinary window are checked, but the caret/selection and
document within that window are not verified. The user keeps the editing
position unchanged; a selection may be replaced. This is not a claim of precise
caret-bound delivery, and does not reinstate automatic completion-time writes.

The generic edition preserves that explicit window-level contract. Following the
user's later 2026-09-14 decision, ordinary applications allow Insert by default;
explicit Copy-only overrides remain intact. Terminals retain their execution-risk
opt-in, while Teams retains the earlier separate authorization scope rather than
being classified as a terminal. A generic signed-process
snapshot replaces the vendor-specific check, without discarding instance/window
validation. Secure input and protected system processes remain blocked, and
application opt-in is not a claim of control-level compatibility.

On 2026-09-14 the IMK/XPC experiment's source, package product and tooling were
removed at the user's request. A separate, verified local uninstall completed
the same day: no matching input source or broker launchd job remained, and the
current input source was unchanged.
