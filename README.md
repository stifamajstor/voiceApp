# VoiceApp

On-device dictation for macOS. Hold a shortcut, speak, and release to paste the transcript into the focused app. VoiceApp lives in the menu bar and supports Whisper and NVIDIA Parakeet models running locally through Core ML.

- Push-to-talk and toggle-to-talk, with configurable key combinations and single modifier keys.
- Download, switch, and delete speech models from Settings.
- Multilingual transcription with automatic language detection or a Whisper language hint.
- Clipboard restoration after automatic paste, with a manual-paste fallback.
- Local dictation history with search, copy, and deletion.
- Custom dictionary in Settings to replace spoken aliases and mishearings before pasting.
- Voice notes with separate shortcuts, editing, done state, and in-app reminders.
- Optional cloud correction in Settings using your own Anthropic or OpenAI API key (off by default).
- No VoiceApp account or cloud transcription service.

## Requirements

- **macOS 14 Sonoma or later**, on an **Apple Silicon Mac**. The packaging script builds for `arm64`.
- **Xcode with a Swift 6.2+ toolchain** for building from source. Select it with `xcode-select` if needed; check with `swift --version`. The local build toolchain is Swift 6.2.3.
- Internet access to fetch build dependencies, download a speech model, and populate its tokenizer cache on first load.
- Space for the build and downloaded models; sizes below are approximate and exclude additional caches.

## Build and launch

```sh
git clone https://github.com/stifamajstor/voiceApp.git
cd voiceApp
scripts/build-app.sh --run
```

This builds a release executable, assembles `build/VoiceApp.app` with its icon and dependency resource bundles, signs it locally, verifies the signature, and launches it. Look for the microphone icon in the menu bar; there is no Dock icon.

Other build options:

```sh
scripts/build-app.sh                 # Build build/VoiceApp.app
scripts/build-app.sh --install --run # Replace /Applications/VoiceApp.app and launch it
scripts/make-dmg.sh                  # Build and create build/VoiceApp-<version>.dmg
scripts/make-dmg.sh --skip-build      # Package the existing build/VoiceApp.app
```

The default signing identity is the **VoiceApp Local Signing** certificate, if present in your keychain; otherwise the script uses ad-hoc signing. To choose an identity explicitly:

```sh
SIGN_IDENTITY="Your Code Signing Identity" scripts/build-app.sh
```

These scripts do not notarize the app. A locally signed DMG shared with another Mac may need approval through **System Settings → Privacy & Security → Open Anyway**.

## First use

1. Click VoiceApp's menu bar icon and open **Settings…**.
2. Open **Speech models** and download a model. The default selection is **Whisper Large v3 Turbo**; smaller models are also available.
3. Click **Use** for the model you want, if it is not already selected. Wait for **Active** in Settings and **Ready to dictate** in the menu.
4. Grant **Microphone** and **Accessibility** in the Permissions section. Accessibility enables automatic paste and modifier-only shortcuts.
5. Focus a text field in another app, hold **right Option (⌥)**, speak, then release. VoiceApp captures the target app after transcription and sends **⌘V** only if that app is still frontmost when pasting.

The first model load can take longer while Core ML prepares it for your Mac. If the microphone prompt appears on your first shortcut press, answer it and press the shortcut again to record.

## Shortcuts

| Action | Default | Behavior |
|---|---|---|
| Push-to-talk, modifier key | Right ⌥ Option | Hold to record; release to transcribe |
| Push-to-talk, key combination | ⌥Space | Hold to record; release to transcribe |
| Toggle-to-talk, key combination | ⌥⇧Space | Press once to start; press again to transcribe |
| Toggle-to-talk, modifier key | None | Choose a key in Settings if desired |
| Note — push to talk, key combination | None | Hold to record a note; release to save without pasting |
| Note — toggle, key combination | None | Press to start a note; press again to save without pasting |
| Re-paste last dictation | None | Paste the latest recent dictation into the focused app without another correction or history entry |
| Cancel capture | Escape | Discard an active recording. Escape passes through when idle. |
| Selection + voice | None | Snapshot selected text and start recording. Press again to preview. |
| Choose preview destination | None | Remember the focused field and caret |
| Paste preview | None | Send the reviewed prompt once |
| Cancel preview | None | Discard the selection and spoken instruction |

Both the key combinations and modifier keys are configurable in Settings. A key combination already assigned to another action is rejected with a message and the previous value is kept. If ⌥Space conflicts with a launcher, record another combination. Key combinations work without Accessibility permission; single modifier keys require it when used outside VoiceApp.

Escape is reserved for cancellation and cannot be assigned to a configurable shortcut. Re-paste starts unbound. It uses the latest dictation in the recent list, never a note, and refuses while history is being deleted. Clearing recent dictations also makes re-paste unavailable. With Accessibility enabled, re-paste needs a focused, unselected caret in an editor that reports changes. Switching fields or moving the caret cancels the paste. It never creates another history entry or cloud request.

Choose **System default** or a named microphone in Settings. A named input is remembered by its stable device ID across launches. A missing input is shown as disconnected and cannot start recording until it reconnects or you choose another input. VoiceApp never substitutes a different device for a pinned microphone. Device changes during capture discard that recording with an error. The active input is displayed in Settings; changes to your selection apply to the next recording.

Modifier push-to-talk has a short hold delay. Combining that modifier with another key cancels the recording so ordinary Option-character typing does not produce a transcript. New modifier assignments reject duplicates. If an older configuration uses the same modifier twice, push-to-talk takes precedence.

Recordings shorter than **0.3 seconds** are discarded. Recording stops automatically after **5 minutes**. New recordings wait until the current transcription, correction and paste finish. During the cloud pass the menu shows **Correcting…**; a shortcut press gives the error sound (when feedback sounds are enabled). Note shortcuts follow the same busy rule.

## Speech cleanup and recording indicator

In **Settings → Dictation → Speech cleanup**, switch cleanup on independently for push-to-talk and toggle. Both start off. Cleanup runs locally after the dictionary and before optional cloud correction. It removes common hesitations and accidental repetitions. For example, “Ah, I still see um those those words” becomes “I still see those words”. It keeps quoted speech and emphasis such as “very, very”. It leaves notes alone. Cloud correction can use the current sentence to resolve a likely mishearing such as “open Finder on my make”. Both features can make mistakes.

The **Recording indicator** shows a small waveform that responds to the microphone and lets clicks pass through. It disappears when recording stops. Transcription, correction, and paste continue without a result popup. Move the waveform or turn it off in Settings. If history is enabled, use **History** → **Copy original** to recover the raw transcript.

## Use selected text with voice

1. Bind **Selection + voice** in Settings. Select text in an editor and press the shortcut. Speak your instruction, then press again.
2. Review the instruction and the verbatim selection. If selection access fails, cancel or explicitly choose **Continue with voice only**.
3. Focus an empty caret in a different field. Click **Choose focused destination**, then **Paste preview**, or use the corresponding shortcuts. Choosing the destination alone changes nothing.

This path bypasses cloud correction, learning and history. The draft stays in memory until you paste or cancel. It cannot replace the original selection. A focus or caret change requires choosing the destination again. Editors that cannot verify a destination are refused. Explicit paste borrows the clipboard even if you normally keep dictations on it.

## Learn from corrections

In **Settings → Learning**, turn on **Suggest dictionary fixes after paste** and approve an editor. When the timer appears in the menu bar, fix one word within ten seconds. Click the book to review your change. **Save to dictionary** applies it to future dictations. **Dismiss** forgets it. Cloud exclusions also block observation. For unsupported editors, use **Correct a dictionary term…** in the menu. [How observation and privacy work](docs/correction-learning.md).

## Models and languages

The catalog in [ModelCatalog.swift](Sources/VoiceApp/ModelCatalog.swift) currently offers:

| Model | Approximate download | Languages |
|---|---|---|
| Whisper Tiny (EN) | 150 MB | English |
| Whisper Base | 145 MB | Multilingual |
| Whisper Small | 485 MB | Multilingual |
| Distil-Whisper Large v3 Turbo | 610 MB | English |
| Whisper Large v3 Turbo | 645 MB | Multilingual; default selection |
| NVIDIA Parakeet TDT 0.6B v3 | 480 MB | 25 European languages; automatic detection |

The **Spoken language** setting supplies a hint to multilingual Whisper models, or you can leave it on **Auto-detect**. English-only models always use English. Parakeet detects the language itself and ignores this setting.

Model downloads and caches are stored under:

```text
~/Library/Application Support/VoiceApp/models
```

Use the trash button next to a downloaded model in Settings to remove it. Models are downloaded separately and are not included in the app or this repository.

## Privacy and permissions

Audio capture and speech inference run on your Mac. VoiceApp does not upload recordings for transcription. Network access is used for dependencies, model files, and tokenizer downloads; prepare the selected model and its first load before relying on offline use.

Cloud post-correction is off by default. When you enable it and add an API key, VoiceApp sends the transcript after local dictionary and any cleanup edits, your dictionary term names, and the target app name over HTTPS to the provider you selected (unless the focused app is excluded). OpenAI requests set `store: false` (abuse-monitoring logs may still be kept for up to 30 days); Anthropic does not retain prompts or outputs by default or train on API traffic (flagged content may be retained). API keys live in your login Keychain (`kSecClassGenericPassword`, non-synchronizable — never synced to iCloud, though file-based login keychain items ignore accessibility classes and may transfer with Migration Assistant) and are never stored in UserDefaults, the history database, or logs.

| Permission | Purpose |
|---|---|
| Microphone | Record audio while dictation is active |
| Accessibility | Send paste, monitor modifier shortcuts, check focus, read explicit selections and verify opted-in pasted spans |
| Notifications (requested on first reminder) | Show VoiceApp reminders when due |

Automatic paste temporarily places the transcript on the system clipboard. VoiceApp restores the previous clipboard contents after about **0.5 seconds**, unless another app or you changed the clipboard in the meantime. It marks automatic-paste entries as transient for clipboard managers that honor `org.nspasteboard.TransientType`; other managers may retain them.

For ordinary dictation, if the target app changes before paste, the transcript stays on the clipboard, history labels its destination **Clipboard**, and the menu reports **Copied to clipboard — the target app changed**.

Without Accessibility, the transcript stays on the clipboard and the menu reports **Copied to clipboard — grant Accessibility to auto-paste**. Paste it yourself with **⌘V**.

## Dictation history

**Save dictation history** is on by default in **Settings → Dictation**. Completed transcriptions,
including clipboard-only fallback, are stored locally in
`~/Library/Application Support/VoiceApp/store/store.sqlite`. Records include the raw and final text,
date, target app, selected model, and recording duration. Recording audio is not retained.
The database contains readable text; it is not encrypted by VoiceApp.

Open **History…** from the menu to search, copy, or delete dictations. Results are newest first;
the last search word matches prefixes. History and Notes find “đak” with “dak” and “Straße” with “strasse”. Copy preserves the original spelling. **Load more** shows results beyond the first 100.
Use **⌘-click** or **⇧-click** to select several rows, then **Delete selected** or press Delete.
Every deletion asks for confirmation with the number of dictations to remove and is permanent. Quitting with an unanswered confirmation cancels it.
**Delete all…** includes dictations outside the current search and those queued before confirmation;
dictations delivered after confirmation survive. Rows preview up to three lines; Copy copies the full text.
Search and deletion run in the background with a busy indicator; large deletes can take seconds.
Quitting from the menu or through macOS application termination (including logout and updater relaunch)
waits for an in-flight transcription, cloud corrections and their saves, plus queued saves and deletes, within one 30-second
deadline, then proceeds even if work remains. New recordings are ignored while quitting; dictation paste
may be skipped, but its history save still runs. While
waiting, the menu says it is finishing history work, disables Quit, and ignores a second menu Quit request.
A delete unfinished at the deadline is not applied, and nothing reports it on the next launch. A delete
that fails during the wait cancels quitting and brings History forward with the error; new dictations
can then run again. Force quit, a crash, or a forced system shutdown cannot wait.
Copy a transcript and paste it into the intended app yourself.

The menu keeps the latest three transcripts across relaunches when history is enabled. **Clear recent**
hides the menu's current list for this launch; it does not delete stored history. New dictations still appear.
A dictation delivered while history is on is saved even if you turn it off while paste or storage is
waiting. Turning history off stops saving dictations delivered from then on and stops loading saved
records into the menu; existing records stay available in History. The menu explains the current saving
setting and points to Settings → Dictation. An unavailable store or a failed latest save is disclosed as
not saving; a successful save restores the saved disclosure.
If the store cannot open or a save fails, Settings → Dictation shows recovery advice,
and dictation and paste continue. Recent transcripts remain available in memory for this launch.

## Custom dictionary

Add terms and optional comma-separated aliases in **Settings → Dictionary** (for example,
`Mac` with aliases `MEC, Meg`). Before pasting, VoiceApp replaces matching whole words
case-insensitively using an in-memory matcher rebuilt only when the dictionary changes, so
correction adds no store I/O to dictation or paste. Voice notes use the same correction before saving,
keeping both the raw transcript and corrected text without pasting.

Term text and aliases are limited to **100 characters and 100 Unicode scalars** each (after trimming edge whitespace).
Longer entries, duplicate terms, and conflicting aliases are rejected with plain-English messages;
pre-existing longer rows in SQLite remain visible and flagged in Settings. Oversized term text skips the
whole entry; oversized aliases alone skip only those aliases.
Blank and duplicate aliases within a term are collapsed, and aliases matching the term's own text are
dropped with a note. The matcher uses a thread-CPU budget of **50 ms plus 10 ms per 1,000 input
UTF-16 units**, so scheduling delays do not consume it. Deadline checks run throughout matching and
sorting, and each pass is capped at 32,768 candidates. Reaching a work or CPU-time limit discards all
corrections and logs a raw-transcript fallback. Deleting a term asks for confirmation. When the
dictionary has 8 or more terms, a search field filters by term or alias.

Terms are stored locally in the same `~/Library/Application Support/VoiceApp/store/store.sqlite`
database as dictation history. History records keep both the raw transcript and the corrected text,
and history search matches both. If the dictionary database is locked or cannot be opened at launch,
VoiceApp logs the cause, shows the status with a **Retry** button in **Settings → Dictionary**,
pastes the raw transcript immediately without blocking, and retries automatically with backoff (as well
as on the next dictation).

## Voice notes

Use **Notes…** in the menu to find voice notes. Configure **Note — push to talk** or
**Note — toggle** in Settings → Shortcuts; both start unbound. Notes are saved locally even
when dictation history is off, and never pasted or placed on the clipboard automatically.

Notes show the app active when recording began. Search, copy, edit, mark done, or delete with
confirmation. **Remind me…** stores a date and time on the note and schedules VoiceApp's own
macOS notification. Clicking it opens that note. **Remove reminder**, marking done, and deletion
cancel the notification. Editing updates its text. Notes show due/overdue dates and can filter to
notes with reminders. No dates are detected automatically. Notes and reminders stay inside VoiceApp.

Notification permission is requested when you first set a reminder, or when you choose
**Refresh notifications** if permission has not been asked yet. Launch never asks. Notes distinguishes
unasked permission from notifications turned off. If denied, the reminder stays in Notes with a link
to VoiceApp's notification settings. After enabling notifications, use **Refresh notifications**.
Notification previews may show note text according to macOS settings.

Each reminder alerts exactly once for every time you set it to. Setting a reminder starts it over:
the notification for the old time is withdrawn, so a banner still in Notification Center never hides
the new alert. If you set a reminder to a time that has already passed, you get one alert right away.

macOS shows the alert at the due time. Only the nearest 60 reminders are given to macOS. A reminder
macOS was never given (notifications were off or not yet allowed when you set it, or 60 earlier
reminders fill the window) gets one catch-up alert from VoiceApp at its due time while VoiceApp runs,
or the next time VoiceApp launches. If notifications are off at that time, the catch-up waits for the
next time VoiceApp looks with notifications on: the next reminder's due time, waking from sleep,
or **Refresh notifications**. Several at once produce one summary.
A reminder macOS held when its due time passed counts as alerted. If notifications were off at that
moment, macOS showed nothing and VoiceApp does not repeat it later, because it cannot tell that case
from one where you saw the alert and cleared it. It stays in Notes as overdue.

The original transcript stays immutable. A local `noteState` side table holds current edited text,
done state, due date, and one reminder state: *scheduled*, *handed to macOS*, *missed* or *alerted*,
for that due time. It changes only when something happens (you set, edit, finish or delete the note,
macOS accepts a request, a due time passes, macOS shows or you click an alert, a catch-up is posted),
never because of what Notification Center holds or whether notifications are on at the moment of a
check. An *alerted* reminder is never given to macOS or alerted again for that due time, whatever the
clock or the notification settings do afterwards. Note deletion scrubs both the transcript and side
state, retaining only the record tombstone. Notes share the history store actor and ordered write
queue, including quit draining. Future notifications are restored on launch using a stable ID per
note and due time, using calendar-date triggers in the current time zone, with repeated DST hours
disambiguated. Due times round up to a whole second; one a moment away uses an interval trigger.
Time-zone and clock changes reschedule future requests. A timer wakes VoiceApp just after the next
due time, whether or not notifications are on, so slots refill and nothing waits for a click. It is
set again after a Mac wakes from sleep. Edits touch only the changed notification.
SQLite and the notification service cannot commit atomically; launch reconciliation repairs pending
requests after interruption. A crash between notification handoff and saving its state can repeat an
alert. Setting the clock back within a second after a reminder fired, or while VoiceApp is closed, can
repeat it. Focus and OS settings can suppress visible delivery. The first permission dialog currently
holds the ordered store queue until answered; dictation paste remains independent of that queue.

## Cloud correction

Enable **Correct dictations with a cloud model** in **Settings → Cloud correction** to pass each
dictionary-corrected dictation once through your own **Anthropic** (`claude-haiku-5-5` default,
Messages API with thinking disabled and low effort) or **OpenAI** (`gpt-6-luna` default,
Responses API with `reasoning.effort: "none"` and `store: false`) model before pasting.

**Fast mode** requests [faster OpenAI processing](https://developers.openai.com/api/docs/guides/fast-mode) for dictations and connection tests. It costs more per token. The switch starts off and requests Standard explicitly, even if your project uses a different default. Neither mode extends the two-second dictation limit.

**Compare models** sends four paid sample sentences per configuration to your selected provider. It compares available Luna and Terra models at both Standard and Fast speeds, even with Fast mode off. For Anthropic, it tests the selected model and up to two others. No personal dictations, dictionary entries or app names are included. Stop the run at any time. It never switches your model.

- **Avg. time** averages replies, excluding failed requests and the five-second benchmark timeouts.
- **Under 2 s** shows which replies meet the live time budget. **Correct** counts exact matches after validation, including late replies. Two samples need a correction and two should stay unchanged. These four examples are a quick check, not an accuracy guarantee.
- **History** shows the actual time spent on cloud correction for each saved dictation, including the Keychain read and validation. Skipped and older entries have no timing.

- **Non-blocking deadline & Keychain reads:** Reading the API key from Keychain (`interactionNotAllowed`) and the network request both run off the main actor under a single 2-second wall-clock deadline (`CloudCorrectionConfig.requestDeadline`). Reads request no UI interaction. If the read fails or the deadline expires, VoiceApp delivers the local result and discards late responses. The current dictation stays busy through correction and paste. A hung system Keychain read cannot be cancelled: it can leave one worker thread blocked per attempted read until the system call returns; paste still meets the deadline. Suppression of legacy login-Keychain ACL/unlock dialogs has not been verified.
- **Short dictations:** Fewer than 3 words (using the validator’s Unicode word tokenizer) skip Keychain and network access, record `skipped: too short`, and do not affect the circuit breaker.
- **Circuit breaker:** After 3 consecutive request or validation failures, cloud correction pauses for 5 minutes and falls back to dictionary text without network calls.
- **Structured edit contract:** Models receive system instructions explicitly separating untrusted JSON user-message data (`target_app`, `dictionary_terms`, `transcript`) and return only targeted `{original, replacement}` edits via JSON schema, never a full rewrite. VoiceApp applies edits deterministically on whole Unicode words and extended grapheme clusters, protects dictionary-replaced words, rejects new format (Cf), default-ignorable, and braille blank (`U+2800`) scalars, non-space whitespace, leading combining marks/joiners, grapheme joins across edit edges, control characters/newlines, leading/trailing whitespace changes, or new shell characters (`> < | & ; $ \` \`), rejects ambiguous or overlapping spans, bounds per-edit length/word expansion, and requires dictations to have at least 3 words while capping changed words at `floor(totalWords * 0.40)` using a diff of the entire transcript’s word tokens. Existing invisible scalars must remain in identical graphemes.
- **Models and testing:** Settings populates the model picker from each provider's `GET /v1/models` endpoint (OpenAI is filtered to a short allowlist of fast `reasoning.effort: "none"` models: `gpt-6-luna`, `gpt-6.1-terra`) and includes a **Test** button that sends a short sample and displays latency or errors in plain words.
- **App exclusions and history:** Excluded apps (chosen from running apps or entered by bundle ID; empty by default) never send transcripts to the cloud. Voice notes (`RecordKind.note`) never run through this dictation pass; they save dictionary text with NULL cloud metadata and save without pasting. History records keep the text before and after the model along with provider, model, outcome status, and any fallback or skip reason.

## Troubleshooting

- **No Dock icon or window:** this is a menu bar app. Click its microphone icon to open Settings or quit.
- **No model ready:** download and select a model, then wait for loading to finish. If loading fails, inspect the message in Settings and use **Retry**. A Whisper model's first load may still need internet access for its tokenizer.
- **No recording:** check Microphone permission, wait for the model to become active, and try a key combination. Modifier-only shortcuts also need Accessibility.
- **Text is copied but not pasted:** enable VoiceApp under **System Settings → Privacy & Security → Accessibility**, then try again. Keep the intended text field focused until correction and paste finish; switching apps leaves the text on the clipboard.
- **Paste or modifier shortcuts stop working after a rebuild:** remove VoiceApp from Accessibility and add the current `.app` again. Ad-hoc signatures can invalidate the existing grant. A stable signing identity helps preserve it across builds.
- **Shortcut conflicts with another app:** rebind it in Settings. A modifier-only trigger is canceled if you type another key while holding it.
- **Disable start/stop sounds:** turn off **Play sounds when recording starts and stops** in Settings → Dictation.

To create a local signing identity, open **Keychain Access → Certificate Assistant → Create a Certificate**, name it **VoiceApp Local Signing**, and choose **Code Signing** as its certificate type.

## Updates

Choose **Check for Updates…** in the menu bar or **Settings → Updates**. When [Sparkle](https://sparkle-project.org) finds a newer signed release, choose **Install Update** and relaunch. You can turn automatic checks and downloads on or off separately. The default check interval is six hours.

Keep VoiceApp in Applications. Switching from an ad-hoc build to the signed release may require granting Accessibility again. Subsequent releases keep the same app identifier and signing certificate. A local build signed with `-` can break that continuity.

### Publishing

Open a pull request against `main`. Pull requests run tests and packaging without signing credentials. Every push to `main`, including a merged PR, runs both checks again. Once they pass, a clean macOS runner builds the merged commit, signs the app, verifies the disk image and Sparkle archive, and publishes the ZIP, DMG and update feed together on [GitHub Releases](https://github.com/stifamajstor/voiceApp/releases).

The first merge after `e26fe9b` is 0.3.0 (build 5). Each subsequent first-parent commit increments the patch and build numbers. A rerun of the same commit uses the same version. Rerun a failed release job on the original commit to resume its draft. There is no version bump commit to merge.

The GitHub environment `release` must allow only the `main` branch. It holds two environment secrets. Keep private backups of both.

- `VOICEAPP_P12` contains the base64-encoded VoiceApp Local Signing certificate and private key as PKCS#12 with an empty import password.
- `SPARKLE_PRIVATE_KEY` contains the Sparkle signing key matching the public key in the app.

On a Mac with both keys in the login Keychain, run `scripts/release.sh` from a full checkout to rehearse packaging locally. It writes to `build/release/` without creating a tag, publishing or changing the source plist. Only the main workflow publishes.

## Development

Use the [offline benchmark](Benchmarks/README.md) to compare a fixed synthetic corpus, score saved results, or measure local recognition and matching separately.

VoiceApp is a Swift package with a `VoiceApp` executable and a `VoiceAppCore` logic library. Its main dependencies are [WhisperKit](https://github.com/argmaxinc/WhisperKit), [FluidAudio](https://github.com/FluidInference/FluidAudio), [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts), [Sparkle](https://github.com/sparkle-project/Sparkle), and [GRDB](https://github.com/groue/GRDB.swift). `Package.resolved` records the resolved versions.

```sh
swift build                         # Compile for development
swift test                          # Run VoiceAppCore behavior tests
scripts/build-app.sh                 # Validate the packaged release app
codesign --verify --deep --strict build/VoiceApp.app
```

Use the packaged `.app` for permission and dictation checks. `swift run` does not provide the same app bundle, usage-description metadata, or permission identity.

| Path | Responsibility |
|---|---|
| `Sources/VoiceApp/App.swift` | App lifecycle and menu bar scene |
| `Sources/VoiceAppCore/` | SQLite store, background history repository, dictation delivery, custom dictionary and text correction, cloud correction providers and Keychain wrapper, search and deletion state |
| `Tests/VoiceAppCoreTests/` | Store, history, dictionary, text correction, and cloud correction tests |
| `ModelCatalog.swift`, `ModelManager.swift`, `ParakeetEngine.swift` | Model catalog, downloads, loading, and transcription |
| `DictationController.swift`, `AudioRecorder.swift` | Dictation state and microphone capture |
| `HotkeyManager.swift`, `ModifierHotkey.swift` | Global shortcuts |
| `TextInserter.swift`, `Permissions.swift` | Clipboard insertion and macOS permissions |
| `SettingsView.swift`, `MenuBarView.swift`, `HistoryView.swift`, `Theme.swift` | Settings, menu bar, and history interface |
| `Updater.swift` | Sparkle self-updates |
| `Resources/` | App metadata and icon |
| `scripts/` | App bundle, DMG packaging, and releases |

Bare Swift filenames in this table live under `Sources/VoiceApp/`. The build script adjusts generated SwiftPM resource accessors and copies dependency bundles into `Contents/Resources`, so the packaged app does not depend on the source checkout's `.build` directory.

`MemoryStore` defaults to `~/Library/Application Support/VoiceApp/store/store.sqlite`; tests inject temporary directories. It stores immutable records with string-backed kinds (including dictation, note, and prompt), indexes raw/final text with FTS5, and preserves payload-free deletion tombstones. Unknown kinds round-trip unchanged. SQLite rejects noncanonical record/device UUIDs, non-text kinds, nonnumeric deletion timestamps, nonpositive rowids, replacement inserts, and physical row deletion.

Callers can supply an optional 1–10 character ASCII alphanumeric audio extension; the store derives `audio/<record UUID>.<lowercase extension>`. Use `audioURL(for:)` to get the file location and create its parent directory before writing audio. Deletion removes the file or symlink itself without following symlinks, skips stored paths the store could not have produced, tolerates unexpected filesystem objects, and leaves the record live if its audio file cannot be removed; in a batch, the other records also stay live even if some of their audio is already removed, and a retry finishes the job.

Search treats the last word as a prefix and breaks timestamp ties by insertion order. Connections wait up to five seconds for another writer; a database-local file lock serializes migrations and fails with `StoreError.migrationLockTimeout` after five seconds of contention.

Connections enable `PRAGMA secure_delete = ON`. Every delete transaction rebuilds FTS to remove deleted terms and page-index prefixes on every SQLite version. Use `delete(ids:)` to tombstone a batch with one rebuild. Rebuilding costs more as history grows; it removes deleted text from store files after close, excluding filesystem snapshots and backups.

The app opens one store on a background actor. Dictation never waits for history I/O. The history coordinator lives in `VoiceAppCore` so delivery, preferences, debounce, stale-result rejection, and delete state can be tested without launching the app. Connections set FULL auto-vacuum only on an empty database, so reopening an existing store needs no write lock.

GitHub Actions runs `swift build` and `swift test` on pull requests and pushes to `main`, using macOS 26 and Xcode 26.2 (Swift 6.2). Before shipping a change, also check the packaged app's model download/load, both dictation modes, permissions, actual transcription, paste into another app, and clipboard restoration. Core tests and signature verification alone do not prove those flows.

[SPEC.md](SPEC.md) contains the original design and implementation contracts. For current shortcuts, dependencies, and packaging behavior, follow this README and the source.
