# Correction learning

1. In **Settings → Learning**, enable **Suggest dictionary fixes after paste**. Choose **Approve app…** and select an editor. Both observation and app approval are off by default.
2. Dictate into the editor. A timer icon in the menu bar means VoiceApp can check the text it pasted. Open the menu to see the countdown or stop early.
3. Within ten seconds, fix one word, including its capitalization if needed. Leave the change in place for a second.
4. When the icon changes to a book, open **Review dictionary correction…**. Check both words and choose **Save to dictionary** or **Dismiss**. Closing the review also discards the proposal.

The proposal stays in memory across subsequent dictations. VoiceApp pauses new observations until you resolve it. A saved correction applies to future matching dictations across apps. An approved editor only determines where VoiceApp may observe edits.

An excluded app, clipboard-only delivery or a voice note never starts observation. If an editor cannot verify the pasted range, use **Correct a dictionary term…** in the menu for manual review.

## Observation boundary

`CorrectionLearning` owns the session and holds observed text only in memory. It gives the
Accessibility adapter a process ID and the paste's length immediately before posting paste.
Only a successful paste event starts verification. The first check waits one polling interval
so the destination can process the event. An unverified paste ends observation without recovery.

`PastedSpanAccessibility` requires an editable text field or text area, skips secure fields,
and observes notifications only for the pasted field and its application's focus. It requires
valid text markers, a change notification, the expected change in document length after replacing
any selection, the expected post-paste caret, and an exact match to the pasted text.
Pastes longer than 4,096 UTF-16 units use manual review.
Later reads use only that marker range. The adapter checks focus, permission, marker validity,
selection bounds, and that changes in document character count agree with the tracked span's
length. It rejects shifted starts, stale ends, and inconsistent metadata before reading text.
Idle polls check permission, foreground process, focused field and selection bounds without reading text. Notifications mark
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
