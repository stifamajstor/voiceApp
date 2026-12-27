# Dictation HUD and selection preview

The goal is visible dictation feedback without focus changes, and an explicit selection workflow that never borrows context during normal dictation.

## Design

The rejected shape added selection state to `DictationDelivery` and used one interactive window for progress and prompt editing. That would expose context to correction/history and make focus changes part of ordinary dictation.

The chosen shape has two owners. `DictationHUDController` owns transient progress and result review. `SelectionPreviewController` owns an in-memory selection, spoken instruction and an explicitly chosen destination. Both use a panel that cannot become key or main. Selection capture has a separate recorder and shortcuts, with a shared busy check at the controller boundary. It never calls dictionary, cloud correction or history delivery.

The selection source is captured once, at explicit invocation. Selection text stays verbatim. Destination validation uses focused AX element identity, a collapsed caret range and change notifications. It never reads full field values. An editor that cannot provide the necessary notifications is refused. The source element is always refused as a destination. Paste revalidates after modifier release and immediately before posting, consumes the command before awaiting, and uses the existing clipboard restoration path.

The HUD offers Copy original. It never sends Undo because the current delivery API has no verifiable inserted-span receipt. Secure input, secure fields, unavailable privacy metadata and excluded apps receive status without transcript text. No selected-text attribute is read on this path.

## Verification boundary

Tests use synthetic data, injected permissions/focus, private pasteboards, temporary defaults and non-activating panels. They do not launch or access the installed app, real user text, real clipboard or user settings.

Physical microphone response, full-screen behavior, two physical displays, editor-specific AX notification support and end-to-end keyboard delivery require separate acceptance. The tests do not establish those outcomes.

## Integration

The only shared changes are lifecycle calls in `DictationController` and `App`, an optional delivery review callback, a read-only microphone level, settings sections and an optional final target validator in `TextInserter`. The parent integration owns reconciliation with issues 16, 6 and 14.

The selection shortcuts are unbound until configured in Settings. Selection + voice toggles recording. Choose preview destination snapshots a focused, unselected caret. Paste preview consumes the reviewed prompt once. Cancel preview clears the in-memory draft. The preview stays visible when another application becomes active.

Canceled instruction transcription keeps the shared capture boundary busy until inference actually settles. Late results are discarded. Paste checks the destination before and after modifier release and immediately before posting; it also refuses an intervening clipboard change. A new destination choice is required after any refusal.

Issue 16 integration must route Escape to both feature controllers and apply pinned-microphone configuration to the selection recorder if the configuration is not resolved inside AudioRecorder itself.
