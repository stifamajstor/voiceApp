# Seven checks for VoiceApp on macOS

Use two blank documents in different editors and synthetic text. Record the VoiceApp build, macOS version, editor, input device and the first unexpected result. Note your settings so you can restore them. Use a disposable macOS account for permission changes and notification tests.

In **Settings → Dictation**, turn off **Keep transcript on clipboard after pasting** and turn on **Save dictation history**. Copy `clipboard-check` before each paste test. Paste into a scratch document afterward to check restoration. Use **Settings → Shortcuts** to assign distinct keys. Keep cloud correction off for the local tests.

## [#14](https://github.com/stifamajstor/voiceApp/issues/14) Speech cleanup

1. In **Settings → Dictation → Speech cleanup**, enable **Push to talk** and leave **Toggle to talk** off. Say “Um, I need need help with those those reports” with both shortcuts. Check the original recognition in **History → Copy original**. The first should remove the filler and stutters. The second should keep the recognized wording.
2. On a build with the comma fix, try “I need, I need to check my notes” and “I want to, I want to start again.” Expect each lead-in once. Repeat quietly and with background noise. If the original already omitted a restart, that attempt cannot establish whether cleanup removed it.
3. Check “very, very important”, “I think maybe we should not send version 3.5”, a quoted “um” and a number correction. Preserve emphasis, negation, quotes and numbers. Edit the destination before copying the original. It must remain untouched.

## [#39](https://github.com/stifamajstor/voiceApp/issues/39) Dictionary edits

1. Dictate “Please open Blue Lantern.” In **Settings → Dictionary**, add `  BlueLantern  ` with alias `  blue lantern  ` and a blank alias. Check that the spaces and blank entry disappear. Dictate again and expect “BlueLantern”.
2. Edit the same term to `BlueLanternQA`. Dictate again, quit and reopen VoiceApp, then repeat. Expect the new spelling both times. Delete only the test entry. Confirm the original spelling returns.

## [#16](https://github.com/stifamajstor/voiceApp/issues/16) Cancel, re-paste and microphone

1. Press Escape during hold, toggle and note recordings. Release any held key. Expect no paste, note or history entry. Verify the next recording works, idle Escape still reaches the editor and conflicting shortcuts are rejected.
2. Dictate once, then use **Re-paste last dictation** in the other editor. Expect one copy and no new history entry. Switch fields during the command and check for a stray paste. A note or deleted dictation must never be re-pasted.
3. In **Settings → Dictation → Microphone**, try **System default**, then choose a removable microphone. Relaunch and unplug it. Expect an unavailable warning and no silent switch. Reconnect and record successfully.

## [#20](https://github.com/stifamajstor/voiceApp/issues/20) Selection and voice

1. Select two indented lines with quotes. Press **Selection + voice — toggle**, say “Explain this”, then press it again. The preview should preserve both lines exactly, separate from the instruction. Check the source and clipboard before pasting.
2. Focus an empty field in the second app, click **Choose focused destination**, then **Paste preview**. Expect exactly one insertion even if pressed twice. Verify clipboard restoration and no History entry.
3. Repeat with Cancel, the original field, a field switch after choosing, no selection and denied Accessibility. Expect no accidental paste or reuse of old text. Voice-only mode should require an explicit choice.

## [#5](https://github.com/stifamajstor/voiceApp/issues/5) Correction suggestions

1. Verify observation starts off in a fresh profile. In **Settings → Learning**, enable **Suggest dictionary fixes after paste** and approve only a test editor. Cloud correction exclusions also block observation.
2. Between scratch markers `LEFT` and `RIGHT`, dictate “Please check Lantern today.” Within ten seconds change only “Lantern” to “Lanturn” and pause for a second. Choose **Review…**, then **Dismiss**. Confirm the dictionary is unchanged. Repeat and choose **Save dictionary correction**. The next matching dictation should use “Lanturn”.
3. Repeat with undo, a focus change, timeout and an unapproved app. No suggestion should persist. With Accessibility revoked, secure input or unsupported text markers, observation must stop or stay off. Never use real credentials. Check **Correct a term manually…** as the fallback. Remove the test entry and restore approval and observation settings.
4. An editor with no countdown may lack marker support. Record the editor and mark automatic suggestion delivery unverified. Only the instrumented range tests can establish which text the adapter requested.

## [#3](https://github.com/stifamajstor/voiceApp/issues/3) Voice notes and reminders

1. With history off, use both **Note — push to talk** and **Note — toggle**. Each should create one searchable note showing the originating app, with no paste or clipboard change. Check edit, copy, completion and deletion on test notes.
2. Allow VoiceApp notifications, turn off Focus for the test and choose **Remind me…** on a new note. Set it a few minutes ahead and relaunch. Record the due time, actual banner time and which note opens on click. Expect one alert. Repeat with a reschedule, removal and completion. No old alert should fire.
3. With notifications off, schedule a new note and wait until overdue. Turn notifications back on and use **Refresh notifications** if visible. Expect a single catch-up, even after relaunch. Also test sleeping across a due time and switching permission off and back on before a scheduled alert. Test jumping the clock forward only in an isolated VM. Record actual banners separately from scheduled requests.

## [#50](https://github.com/stifamajstor/voiceApp/issues/50) Reminder recovery after a failed read

The automated test uses a temporary database. From the repository root, run `swift test --filter ReminderReviewFindingsTests`. It covers a repeated lock, a queue larger than 60 and edits during recovery. The notification center is simulated.

For a real alert, use only a disposable macOS account named `voiceappqa` with an empty VoiceApp profile. Never lock a working database. Disable VoiceApp notifications, set test reminders A and B one minute apart, then turn notifications back on without pressing Refresh. Leave Notes open. About five seconds before A, run this in the test account's Terminal. It holds a lock for 18 seconds and writes no rows.

```sh
db="$HOME/Library/Application Support/VoiceApp/store/store.sqlite"
if [ "$(id -un)" = voiceappqa ] && [ -f "$db" ]; then
  /usr/bin/sqlite3 -bail "$db" <<'SQL'
BEGIN EXCLUSIVE;
.shell /bin/sleep 18
ROLLBACK;
SQL
fi
```

Look for the temporary scheduling error. Without editing, relaunching, waking or refreshing, expect it to clear within a minute of the failed read. A should catch up once and B should alert once. Wake and relaunch afterward to check for duplicates. If the error never appeared, record the run as inconclusive. Keep the due and delivery times with the test note IDs, available in the disposable account via `sqlite3 -readonly "$db" 'SELECT recordID, text FROM noteState;'`.
