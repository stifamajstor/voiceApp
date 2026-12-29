# Daily dictation verification

Local revision `507edab` compared with `e26fe9b` on macOS 26.6.2, Apple M1 Pro, 16 GB, Swift 6.2.3. See the [Now milestone](https://github.com/stifamajstor/voiceApp/milestone/2) for the acceptance criteria. This is a local candidate. Hosted CI, interaction review and real-device acceptance are still open.

The recording indicator changed after this test run. The [current design](hud-selection.md) replaces the result panel described below with a waveform that disappears on release.

## Trying the candidate

The local build shares the installed app’s settings and database. Opening it can migrate the search indexes. Use a disposable macOS profile for isolated testing. Ad-hoc signing can require granting Accessibility again. The build was packaged without installing it.

## What passed locally

- The full Swift run executed 318 tests with 314 passes and four opt-in skips. The three dictionary performance checks passed separately in release mode. The live provider test remained off. All 20 offline benchmark tests passed.
- Two successive release builds completed. The ad-hoc signed app passed strict signature verification before and after ZIP extraction. The extracted executable matched the original byte for byte. The resource relocation test built a disposable app twice and resolved its bundled resource after moving the app and hiding the build directory.
- The standalone AppKit checks used temporary SQLite stores, synthetic text, private pasteboards and a fake notification center. They did not install VoiceApp or access live documents.

| Issue | Evidence | Remaining acceptance |
| --- | --- | --- |
| [#50](https://github.com/stifamajstor/voiceApp/issues/50) Reminder retry | Reproduced a lost wake under a SQLite lock. A retry now preserves any earlier wake. Repeated failure, stale reminders and queue refill have regression tests. | Verify an actual alert after a failed read. |
| [#3](https://github.com/stifamajstor/voiceApp/issues/3) Voice notes | Existing capture, editing and scheduling tests passed. The reminder state tests ran 100 randomized sequences. | Test both global shortcuts, relaunch, wake, clock changes, denied permission, notification delivery and opening the correct note in a disposable profile. |
| [#44](https://github.com/stifamajstor/voiceApp/issues/44) Quit during deletion | With a confirmation visible, both menu Quit and an application termination event exited successfully. Reopening the disposable store preserved the unconfirmed row. Pending saves and failed confirmed deletions have regression coverage. | Review the new in-window confirmation and keyboard behavior. |
| [#30](https://github.com/stifamajstor/voiceApp/issues/30) Search | Migrated older fixtures. A harness hosting History and Notes found the same original spelling via four folded and original queries, transferred it through a private pasteboard and verified both deletions. | Check the physical search and copy controls in the packaged app. |
| [#39](https://github.com/stifamajstor/voiceApp/issues/39) Dictionary ranges | Fixed a replacement splitting a flag. Boundary, whitespace, reference and budget tests passed. A release stress run with 2,000 terms, 1,000 words and 20 competing processes had zero timeouts in 60 trials. | Repeat with spoken input and the Settings controls. |
| [#16](https://github.com/stifamajstor/voiceApp/issues/16) Capture controls | Tested cancellation, stale releases, device failure at stop, re-paste deletion and a same-app field switch. | Check real global keys and idle Escape, two editors, default and pinned microphones, unplug and reconnect. |
| [#4](https://github.com/stifamajstor/voiceApp/issues/4) Dictation panel | Synthetic SwiftUI panels showed recording and highlighted changes without becoming key. Copy original avoids changing a destination after later edits. | Test focus, cursor, screen changes, full screen and panel-on versus panel-off delivery time. |
| [#20](https://github.com/stifamajstor/voiceApp/issues/20) Selection preview | Synthetic multiline selection, draft preservation, cancellation, focus races, clipboard restoration and single-use paste passed. | Confirm Accessibility notifications and actual delivery in a text editor and a coding app. |
| [#5](https://github.com/stifamajstor/voiceApp/issues/5) Correction suggestions | A failed paste followed by caret movement previously read an unrelated range. Tests now require a change event and matching document length before reading. Canaries, focus, permission, expiry and explicit confirmation are covered. | Check real editor marker support, countdown, review and permission revocation in an explicitly approved test app. |
| [#14](https://github.com/stifamajstor/voiceApp/issues/14) Cleanup | Tested unpunctuated filler words, repeated words, restarts, meaningful German “um”, compounds, quoted contractions, protected dictionary terms and original recovery. With cleanup enabled only for push-to-talk, the controller delivered clean text for that shortcut and raw text for toggle. The panel and saved history matched both results and preserved the original. | Compare spoken clips with cleanup on and off and review any unintended edits. |
| [#6](https://github.com/stifamajstor/voiceApp/issues/6) Contextual correction | Replayed labelled replies for both providers. Rejected polarity changes and inappropriate “make” substitutions. Tested late, invalid and failed replies. | Measure live provider accuracy against the previous build. Replayed responses establish validation behavior only. |
| [#15](https://github.com/stifamajstor/voiceApp/issues/15) Benchmark | Rechecked the release worker, repeated scoring, private file mode and four saved experiments. Fixed free-form manifest notes appearing in output and incomplete repetitions being accepted. | The separate opt-in synthetic provider check is available but has not run. |
| [#2](https://github.com/stifamajstor/voiceApp/issues/2) Technical vocabulary | A harness hosted the Dictionary section and exercised its store methods. The next synthetic delivery reflected addition, edit and deletion. The edit survived relaunch. Both acoustic candidates were rejected. | Confirm actual Settings gestures and measure representative speech. |
| [#11](https://github.com/stifamajstor/voiceApp/issues/11) Speed | Warm-up did not beat run-to-run variation. No warm-up or second model was enabled. | Still open for actual key-release through editor-arrival measurements, Whisper, recorder preparation, streaming comparisons and device resource checks. |

## Comparison boundaries

On a disposable 10,000-row search fixture, a frequent prefix took 26.9 ms median CPU on the base, 57.9 ms when reading virtual search fields with every row and 26.1 ms after excluding them from results. The rare folded query took 1.25, 1.77 and 1.03 ms respectively. The indexed projection preserves the spelling returned to the user.

Five alternating pairs of optimized standalone matcher builds replayed the same 180 synthetic Parakeet outputs per run. Both matchers matched the expected output byte for byte. Median per-run CPU time was 0.056 ms on the base and 0.057 ms with the range fix. A separate ASCII folding experiment reduced this stage's CPU cost, but its median wall-time saving on the fixed corpus was smaller than the baseline spread. It was left out. Host load was high throughout. See the [speech experiments](../../Benchmarks/RESULTS.md) for term accuracy, false edits, latency and memory.

## Reproduction

Run from the repository root. The last performance test creates 20 temporary CPU workers. Run it on a machine where that load is acceptable.

```sh
swift test -j 2
python3 -m unittest discover -s Benchmarks -p 'test_*.py'
SIGN_IDENTITY=- scripts/build-app.sh
codesign --verify --deep --strict build/VoiceApp.app
SIGN_IDENTITY=- scripts/test-resource-overlay.sh
VOICEAPP_BENCHMARK=1 swift test -c release -j 2 --filter TextCorrectionPerformanceTests
VOICEAPP_DICTIONARY_LOAD=1 swift test -c release -j 2 --filter TextCorrectionPerformanceTests.testFiveMinuteDictationUnderTwentyBusyProcesses
```

[Benchmark commands](../../Benchmarks/README.md) include a separate provider check. Ordinary tests and the local corpus runner do not require provider credentials.
