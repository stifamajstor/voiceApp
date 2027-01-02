# Try VoiceApp on your Mac

**Start with [#5](#5-correction-suggestions).** Try one step at a time. Stop if anything unexpected happens. A reply like “#5A — no timer icon in TextEdit” is enough.

Use a blank document and made-up text. Put settings back when you finish.

| Test | When to try it |
| --- | --- |
| [#5 · Correction suggestions](#5-correction-suggestions) | Now |
| [#3 · Voice notes](#3-voice-notes) | Now |
| [#20 · Selection + voice](#20-selection--voice) | After [#55](https://github.com/stifamajstor/voiceApp/pull/55) ships |
| [#50 · Reminder recovery](#50-reminder-recovery) | Developer check only |

## 5. Correction suggestions

**Set up once.** Open TextEdit. In VoiceApp → **Settings → Learning**, turn on **Suggest dictionary fixes after paste**. Approve only TextEdit. If it’s blocked by a cloud exclusion, leave the exclusion in place and skip this test.

### A. Does VoiceApp ask first?

1. Dictate “Please check Lantern today” into TextEdit.
2. Within 10 seconds, change just **Lantern** to **Lanturn**. Wait a second.
3. Click the book in the menu bar → **Review dictionary correction…** → **Dismiss**.

**Pass** — VoiceApp offers the change once. Nothing is added to the dictionary.

No timer icon after pasting? Stop here and report the editor name. Some editors don’t expose the pasted text.

<details>
<summary>B. Does saving work?</summary>


1. Repeat A. This time click **Save to dictionary**.
2. Dictate the same sentence again.

**Pass** — You get “Please check Lanturn today.”

</details>

**Finish** — Remove any test entry and the test approval. Restore your Learning setting.

<details>
<summary>Optional · Check when suggestions stop</summary>

Try just one variation at a time, before saving the correction.

- Undo the edit immediately → no suggestion.
- Wait more than 10 seconds before editing → no suggestion.
- Switch to another app → the timer disappears.
- Dictate in an unapproved app → no timer icon.
- If the editor can’t be observed, try **Learning → Correct a term manually…** → review appears before saving.

</details>

## 3. Voice notes

**Set up once.** In **Settings → Shortcuts**, choose a key for **Note — toggle**. Open a blank document.

### A. Save a note

1. Press the note shortcut once.
2. Say “Call the dentist tomorrow.” Press the shortcut again.
3. Open VoiceApp → **Notes** and search for “dentist”.

**Pass** — One note appears with the source app. Your document stays blank.

<details>
<summary>B. Get a reminder</summary>


1. On the test note, click **Remind me…**. Choose a time a few minutes ahead.
2. Quit and reopen VoiceApp before that time.
3. Click the notification when it arrives.

**Pass** — You get one alert. It opens the dentist note.

If notifications are disabled or Focus hides banners, skip B and say so.

</details>

<details>
<summary>Optional · More note checks</summary>

- Try **Note — push to talk** with dictation history off → a note still saves and the clipboard stays unchanged.
- Edit the test note → search finds the new wording. **Copy** copies it.
- Move a reminder to a later time → no alert at the original time.
- Remove a reminder or mark its note done → no alert.
- Delete only the test note → it disappears from search.

</details>

## 20. Selection + voice

**Use two apps.** Start in TextEdit. Keep a blank document open in another editor for the paste.

### A. Make a preview

1. Select both lines of this example in TextEdit.

   ```text
   Example
       print("Hello")
   ```

2. Press **Selection + voice — toggle** once. Wait for **Listening**.
3. Say “Explain this code.” **After you finish speaking**, press the same shortcut once more.

**Pass** — The preview shows your instruction and the two lines separately. The original stays unchanged.

**No readable selection?** Stop and note the app or browser name.

**No spoken instruction?** Click **Retry with selection**. Say “Explain this code” when you see **Listening**. Press the shortcut once to finish. The same two lines should still be there.

<details>
<summary>B. Paste the preview</summary>


1. Leave the preview open. Click inside the blank document in the other app.
2. Click **Choose focused destination** in the preview.

   Nothing should appear in the document yet.

3. Click **Paste preview** once.

**Pass** — The combined prompt appears once. The original two lines are still there in TextEdit.

</details>

<details>
<summary>C. Cancel safely</summary>


1. Make another preview using A.
2. Click **Cancel**.

**Pass** — Neither document changes. The preview disappears.

</details>

<details>
<summary>Optional · Test a webpage or a changed destination</summary>

- Repeat A on a public webpage. Select a different sentence on the second attempt → each preview shows only the current selection.
- Start with no selection → no old text appears. Voice-only recording requires your choice.
- Choose the original field as the destination → VoiceApp refuses it.
- Choose a destination, then switch fields → the old destination is no longer valid.
- Press paste twice → only one copy appears.
- Copy `clipboard-check` before A with **Keep transcript on clipboard after pasting** off. After B, press ⌘V in a scratch document → you get `clipboard-check`. The selection should also stay out of History.

</details>

## 50. Reminder recovery

**Skip this on your working Mac.** The automated checks use a temporary database. The remaining check needs a separate macOS test account.

<details>
<summary>Developer checks · Notifications, permissions and recovery</summary>

### [#50](https://github.com/stifamajstor/voiceApp/issues/50) · Retry a failed read

Run `test-queue swift test --filter ReminderReviewFindingsTests` on the shared development Mac. The tests simulate notifications and cover repeated locks, more than 60 reminders and edits during recovery.

For real alerts use a disposable macOS account named `voiceappqa` with an empty VoiceApp profile. Never lock a working database.

1. Disable VoiceApp notifications. Set reminders A and B one minute apart.
2. Turn notifications back on without pressing Refresh. Leave Notes open.
3. About five seconds before A, run this in the test account. The lock lasts 18 seconds and writes no rows.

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

4. Look for a scheduling error. If it never appeared, the run is inconclusive.
5. Without editing, waking, refreshing or relaunching, check that the error clears within a minute. Expect one catch-up for A and one alert for B.
6. Wake and relaunch afterward. Check for duplicates. Record due and delivery times, macOS and build versions and the test IDs from `sqlite3 -readonly "$db" 'SELECT recordID, text FROM noteState;'`.

### [#3](https://github.com/stifamajstor/voiceApp/issues/3) · Other notification checks

- With notifications off, wait for a new reminder to become overdue. Restore notifications and use **Refresh notifications** if visible → one catch-up, even after relaunch.
- Sleep across a due time. Separately, toggle notification permission off and back on before delivery. Record actual banners separately from scheduled requests.
- Check a forward clock jump only in an isolated VM.

### [#5](https://github.com/stifamajstor/voiceApp/issues/5) and [#20](https://github.com/stifamajstor/voiceApp/issues/20) · Privacy

- In a disposable account, check denied or revoked Accessibility access and secure fields with synthetic text only. Expect no observation or automatic selection capture.
- Put markers around the pasted span. Use instrumented tests to verify the app reads only the confirmed span. Check that observed text and selections stay out of history, logs and network requests.

</details>

<details>
<summary>Completed · #14 cleanup, #39 dictionary and #16 shortcuts</summary>

- [#14](https://github.com/stifamajstor/voiceApp/issues/14) — Cleanup passed. After [#52](https://github.com/stifamajstor/voiceApp/pull/52) ships, say “I need, I need to check my notes.” Expect “I need to check my notes.” Use **History → Copy original** to see whether the recognizer captured both starts.
- [#39](https://github.com/stifamajstor/voiceApp/issues/39) — Dictionary edits passed.
- [#16](https://github.com/stifamajstor/voiceApp/issues/16) — Cancel, re-paste and microphone checks passed.

</details>

<details>
<summary>Later · Quick examples for other Now issues</summary>

Save these for a build that includes the relevant change. The developer runs the benchmarks.

| Issue | Try once | Look for |
| --- | --- | --- |
| [#53 · Numbers](https://github.com/stifamajstor/voiceApp/issues/53) | Say “Send version three point five.” | “Send version 3.5.” |
| [#2 · Vocabulary](https://github.com/stifamajstor/voiceApp/issues/2) | Dictate a technical name you use every day. | The name is right. Nearby words stay intact. |
| [#6 · Context](https://github.com/stifamajstor/voiceApp/issues/6) | If you already use cloud correction, say “I think maybe we should not restart the Mac.” | “Mac”, “maybe” and “not” all survive. |
| [#11 · Speed](https://github.com/stifamajstor/voiceApp/issues/11) | Dictate “Please send the final report.” Release the key after “report”. | The last word arrives with the rest. Mention any noticeable delay. |

</details>
