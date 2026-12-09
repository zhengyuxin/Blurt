# Deliver final dictation text once

A dictation result is finalized before a single insertion into the target
authorized when recording began; insertion hands the text over to the user.
We reject provisional external insertion followed by automatic replacement
because the user may edit, move focus, or submit before refinement arrives,
while target-specific undo behavior cannot be assumed.
Latency must therefore be met through final delivery, and an invalid target
or unfinished result is held for explicit handling rather than used to
justify retargeting, late writes, or silent raw-transcript fallback.
