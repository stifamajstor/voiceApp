# Correction learning

Correction learning starts disabled with no approved applications. Enable it and enter an
application's bundle ID in Settings to approve observation after an automatic dictation paste.
Cloud correction exclusions also block observation. Voice notes and clipboard-only delivery
never start it.

A separate panel shows the remaining observation time and a Stop button. Observation ends
within ten seconds of the paste, or sooner on a stable term correction, focus loss, permission
loss, a disallowed app, an invalid range, or disabling the feature. Review shows the misheard
term and replacement. Save writes the replacement and alias through `UserDictionary`.
Dismiss and closing review discard the proposal. Dictionary validation rejects conflicts.

Use **Correct a dictionary term…** in the menu for manual correction, including when a field
cannot support observation. Enter both terms, choose Review, and then choose Save. Before
saving, the review explains that confirmed terms follow existing cloud correction settings.

## Observation boundary

`CorrectionLearning` owns the session and holds observed text only in memory. It gives the
Accessibility adapter a process ID and the paste's length immediately before posting paste.
Only a successful paste event starts verification. The first check waits one polling interval
so the destination can process the event. An unverified paste ends observation without recovery.

`PastedSpanAccessibility` requires an editable text field or text area, skips secure fields,
and observes notifications only for the pasted field and its application's focus. It requires
valid text markers, the expected post-paste selection, and an exact match to the pasted text.
Pastes longer than 4,096 UTF-16 units use manual review.
Later reads use only that marker range. The adapter checks focus, permission, marker validity,
selection bounds, and that changes in document character count agree with the tracked span's
length. It rejects shifted starts, stale ends, and inconsistent metadata before reading text.
Idle polls check permission and frontmost process without reading text. Notifications mark
the span dirty; only a dirty span can be read again.

Each Accessibility object uses a 100-millisecond messaging timeout. A separate monotonic
deadline guards the adapter before any text request, including after slow metadata calls.

The alternative was to recover a missing range from a whole field or infer its new boundaries
from total document length. That cannot establish which text belongs to the paste. The chosen
adapter instead requires markers and consistent range metadata. Unsupported applications use
manual review, even if they expose their complete document through Accessibility.

Only a single changed term with identical surrounding text can become a proposal. A change
must stay stable for 800 milliseconds; undo during that interval cancels it. Repeated terms,
multiple changed words, inserted sentences, and punctuation-only edits produce no proposal.
After a proposal, observation stops and the full observed span is released. The proposal keeps
only the two terms needed for review. Review never writes until Save is clicked. An undo after
observation has ended cannot be observed; review remains the user's decision.

Observed text has no history, logging, or network path. Only an explicitly saved dictionary
entry persists. Existing dictionary terms can be included in later cloud correction requests
according to the existing settings. No additional permission is requested by this feature.

## Verification

Run `swift test -j 2`. The new tests use fake Accessibility access, temporary SQLite stores,
isolated defaults, and a private test pasteboard. They do not inspect user applications,
request permissions, read the general clipboard, record audio, or call correction providers.

The local run on 2026-12-28 completed 256 tests with no failures. Three opt-in performance
tests were skipped. All 22 correction-learning and Accessibility adapter tests passed.

`PastedSpanAccessibilityTests` records every text request around synthetic private prefix and
suffix canaries. It exercises marker tracking, stale ends, outside edits, secure fields,
unreadable fields, focus changes, and permission loss. `CorrectionLearningTests` exercises
opt-in, approval, exclusions, failed paste, the ten-second deadline, review, undo before review,
dismissal, duplicate/conflict handling, manual fallback, storage isolation, and the next matching
dictation after approval.

Real application support remains unproven until an authorized packaged-app check verifies an
approved editor's text markers and notifications, the visible countdown and review interface,
the actual requested ranges around canaries, and permission revocation. A supported editor
must maintain valid markers across edits; invalid or unsupported markers must yield manual
fallback. No real application or private document was used for this implementation's tests.
