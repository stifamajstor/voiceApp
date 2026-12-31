import AppKit
import Combine
import Foundation
import OSLog

@MainActor
public final class DictationHistory: ObservableObject {
    public struct Recent: Identifiable, Equatable {
        public let id: UUID
        public let text: String
        public let date: Date
    }

    @Published public private(set) var notes: [VoiceNote] = []
    @Published public private(set) var noteDeleteError: String?
    @Published public private(set) var noteSearchError: String?
    @Published public private(set) var noteError: String?
    @Published public private(set) var noteFeedback: String?
    @Published public private(set) var reminderAuthorization: NoteNotificationAuthorization = .authorized
    public var reminderAccessDenied: Bool { reminderAuthorization == .denied }
    @Published public private(set) var pendingNoteOperations = 0
    @Published public private(set) var isSearchingNotes = false
    @Published public private(set) var hasMoreNotes = false
    @Published public var noteQuery = "" {
        didSet {
            focusedNoteID = nil
            noteLimit = Self.pageSize
            searchNotes(debounced: true)
        }
    }
    @Published public private(set) var noteToDelete: VoiceNote?
    @Published public var isNoteDeleteConfirmationPresented = false
    private var noteLimit = pageSize
    private var noteSearchGeneration = 0
    private var pendingNoteSearch: Task<Void, Never>?
    private var noteFeedbackTask: Task<Void, Never>?
    private let reminders: NoteReminderScheduler
    private let notificationEvents: NotificationCenter
    private let wakeEvents: NotificationCenter
    private let reminderTimer: any ReminderTimer
    private var nextReminderWake: Date?
    private var clockObservers: [NSObjectProtocol] = []
    private var wakeObservers: [NSObjectProtocol] = []
    /// Wake a moment after the due time. A timer that fires a hair early finds the due time not reached
    /// yet and is armed again, so no reminder waits for an outside event.
    static let reminderWakeDelay: TimeInterval = 1
    /// How many times reminders were reconciled. Tests wait on it for events that arrive asynchronously.
    private(set) var reminderPasses = 0
    private let now: () -> Date
    @Published public private(set) var notificationError: String?
    @Published public var focusedNoteID: UUID?
    @Published public var remindersOnly = false {
        didSet { focusedNoteID = nil; noteLimit = Self.pageSize; searchNotes(debounced: false) }
    }

    public static let saveEnabledKey = "saveDictationHistory"
    @Published public var saveEnabled: Bool {
        didSet {
            guard saveEnabled != oldValue else { return }
            defaults.set(saveEnabled, forKey: Self.saveEnabledKey)
            updateRecent()
            if saveEnabled { Task { await refreshRecent() } }
        }
    }
    @Published public private(set) var isOpening = true
    @Published public private(set) var storeError: String?
    @Published public private(set) var saveError: String?
    @Published public private(set) var recent: [Recent] = []
    @Published public private(set) var results: [MemoryRecord] = []
    @Published public private(set) var isSearching = false
    @Published public private(set) var isDeleting = false
    @Published public private(set) var deleteError: String?
    @Published public private(set) var searchError: String?
    @Published public private(set) var hasMore = false
    @Published public private(set) var needsDeleteAllConfirmation = false
    @Published public private(set) var needsDeleteSelectedConfirmation = false
    public var isDeleteConfirmationPresented: Bool {
        needsDeleteAllConfirmation || needsDeleteSelectedConfirmation
    }
    @Published private var storedCount = 0
    @Published private var pendingDictations: Set<UUID> = []
    private var selectedDeletionIDs: Set<UUID> = []

    public var savingDisclosure: String {
        if storeError != nil || saveError != nil {
            return "Dictation history is not being saved. Dictation still works. The cause is in the log."
        }
        return saveEnabled
            ? "Dictations are saved on this Mac. Turn off in Settings → Dictation."
            : "New dictations are not saved. Turn on in Settings → Dictation."
    }

    public var deleteConfirmationTitle: String {
        let count = needsDeleteAllConfirmation ? deleteAllCount : selectedDeleteCount
        return "Delete \(count) \(count == 1 ? "dictation" : "dictations")?"
    }

    public var selectedDeleteCount: Int { selectedDeletionIDs.count }
    public var deleteAllCount: Int { storedCount + pendingDictations.count }
    @Published public var selection: Set<UUID> = []
    @Published public var query = "" {
        didSet {
            resultLimit = Self.pageSize
            requestSearch(debounced: true)
        }
    }

    private static let pageSize = 100
    private let repository: any HistoryRepository
    private let defaults: UserDefaults
    private let debounce: @Sendable (Duration) async throws -> Void
    private let log: (String) -> Void
    private var openingTask: Task<Void, Never>?
    private(set) var pendingSave: Task<Void, Never>?
    private var saveGeneration = 0
    public private(set) var pendingDeletion: Task<Void, Never>?
    private(set) var deleteFailures = 0
    private(set) var pendingSearch: Task<Void, Never>?
    private var sessionRecent: [Recent] = []
    private var storedRecent: [Recent] = []
    private var includeStoredRecent = true
    private var searchGeneration = 0
    private var recentGeneration = 0
    private var resultLimit = pageSize

    private nonisolated static let defaultDebounce: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    public init(repository: any HistoryRepository = SQLiteHistoryRepository(),
                notifications: (any NoteNotificationCenter)? = nil, notificationEvents: NotificationCenter = .default,
                wakeEvents: NotificationCenter = NSWorkspace.shared.notificationCenter,
                reminderTimer: (any ReminderTimer)? = nil, reminderLimit: Int = NoteReminderScheduler.pendingLimit,
                now: @escaping () -> Date = { .now }, defaults: UserDefaults = .standard,
                debounce: (@Sendable (Duration) async throws -> Void)? = nil,
                log: @escaping (String) -> Void = {
                    Logger(subsystem: "com.local.voiceapp", category: "History").error("\($0, privacy: .private)")
                }) {
        self.repository = repository
        self.reminders = NoteReminderScheduler(center: notifications ?? SystemNoteNotificationCenter(), limit: reminderLimit)
        self.notificationEvents = notificationEvents
        self.wakeEvents = wakeEvents
        self.reminderTimer = reminderTimer ?? SystemReminderTimer()
        self.now = now
        self.defaults = defaults
        self.debounce = debounce ?? Self.defaultDebounce
        self.log = log
        saveEnabled = defaults.object(forKey: Self.saveEnabledKey) as? Bool ?? true
        // Calendar triggers are local wall-clock times, so a zone or clock change moves every pending request.
        clockObservers = [Notification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange].map { name in
            notificationEvents.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.reconcileReminders(resubmit: .all) }
            }
        }
        // A Mac that slept through a due time looks at its reminders as soon as it wakes.
        wakeObservers = [wakeEvents.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reconcileReminders() }
        }]
    }

    deinit {
        for observer in clockObservers { notificationEvents.removeObserver(observer) }
        for observer in wakeObservers { wakeEvents.removeObserver(observer) }
    }

    @discardableResult
    public func start() -> Task<Void, Never> {
        if let openingTask { return openingTask }
        let task = Task {
            do {
                try await repository.open()
                storedCount = try await repository.count()
                await restoreReminderNotifications(afterLaunch: true)
                isOpening = false
                await refreshRecent()
            } catch {
                isOpening = false
                storeError = error as? MemoryStore.StoreError == .migrationLockTimeout
                    ? "Opening dictation history timed out. History is not being saved; dictation still works. The cause is in the log. Relaunch VoiceApp to try opening it again."
                    : "Could not open dictation history. History is not being saved; dictation still works. The cause is in the log."
                log("Could not open dictation history: \(error.localizedDescription)")
            }
        }
        openingTask = task
        return task
    }

    /// Paste completes independently of opening, saving, searching, or deleting history.
    public func deliver(_ dictation: CompletedDictation, destination: CaptureDestination = .dictation, paste: (String) async throws -> Void) async rethrows {
        if destination == .note {
            enqueueNoteOperation {
                try await self.repository.appendNote(dictation)
                self.noteFeedbackTask?.cancel()
                self.noteFeedback = "Note saved"
                self.noteFeedbackTask = Task {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    self.noteFeedback = nil
                }
            }
            return
        }
        let entry = Recent(id: dictation.id, text: dictation.finalText, date: dictation.createdAt)
        sessionRecent.insert(entry, at: 0)
        sessionRecent = Array(sessionRecent.prefix(3))
        updateRecent()
        let enabled = saveEnabled
        var delivered = dictation
        defer {
            if enabled { save(delivered) }
        }
        do {
            try await paste(dictation.finalText)
        } catch is DictationDelivery.TargetChanged {
            delivered.appBundleID = nil
            delivered.appName = "Clipboard"
            throw DictationDelivery.TargetChanged()
        }
    }

    private func save(_ dictation: CompletedDictation) {
        pendingDictations.insert(dictation.id)
        saveGeneration += 1
        let generation = saveGeneration
        let previous = pendingSave
        let opening = start()
        pendingSave = Task {
            defer {
                pendingDictations.remove(dictation.id)
                if generation == saveGeneration { pendingSave = nil }
            }
            await previous?.value
            await opening.value
            guard storeError == nil else { return }
            do {
                _ = try await repository.append(dictation)
                storedCount += 1
                pendingDictations.remove(dictation.id)
                saveError = nil
                await refreshRecent()
                requestSearch(debounced: false)
            } catch {
                saveError = "Could not save this dictation. History is not being saved; dictation still works. The cause is in the log."
                log("Could not save dictation history: \(error.localizedDescription)")
            }
        }
    }

    public func clearRecent() {
        includeStoredRecent = false
        sessionRecent = []
        storedRecent = []
        updateRecent()
    }

    public struct RepasteUnavailable: LocalizedError {
        public init() {}
        public var errorDescription: String? { "No dictation available to re-paste. Finish a dictation first, and wait for any history deletion to complete." }
    }

    public func repasteCandidate() throws -> Recent {
        guard !isDeleting, let entry = recent.first else { throw RepasteUnavailable() }
        return entry
    }

    /// Recheck after the paste path's modifier wait so deletion cannot deliver stale text.
    public func validateRepaste(_ id: UUID) throws {
        guard !isDeleting, recent.first?.id == id else { throw RepasteUnavailable() }
    }

    public func refreshRecent() async {
        guard !isOpening, storeError == nil, saveEnabled, includeStoredRecent else { return }
        recentGeneration += 1
        let generation = recentGeneration
        do {
            let records = try await repository.records(query: "", limit: 3)
            guard generation == recentGeneration, saveEnabled, includeStoredRecent else { return }
            storedRecent = records.map(Self.recent)
            updateRecent()
        } catch {
            log("Could not read recent dictations: \(error.localizedDescription)")
        }
    }

    private func updateRecent() {
        let sessionIDs = Set(sessionRecent.map(\.id))
        let stored = saveEnabled && includeStoredRecent ? storedRecent.filter { !sessionIDs.contains($0.id) } : []
        recent = Array((sessionRecent + stored).prefix(3))
    }

    private static func recent(_ record: MemoryRecord) -> Recent {
        Recent(id: record.id, text: record.finalText, date: record.createdAt)
    }

    public func refresh() async {
        requestSearch(debounced: false)
        await pendingSearch?.value
    }

    public func loadMore() async {
        guard hasMore, !isSearching, !isDeleting else { return }
        resultLimit += Self.pageSize
        await refresh()
    }

    private func requestSearch(debounced: Bool) {
        pendingSearch?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let query = query
        let limit = resultLimit
        isSearching = true
        pendingSearch = Task {
            do {
                if debounced { try await debounce(.milliseconds(250)) }
                await start().value
                guard !Task.isCancelled, generation == searchGeneration else { return }
                guard storeError == nil else {
                    isSearching = false
                    return
                }
                let records = try await repository.records(query: query, limit: limit + 1)
                guard !Task.isCancelled, generation == searchGeneration else { return }
                results = Array(records.prefix(limit))
                hasMore = records.count > limit
                selection.formIntersection(results.map(\.id))
                searchError = nil
                isSearching = false
            } catch {
                guard !Task.isCancelled, generation == searchGeneration else { return }
                results = []
                hasMore = false
                selection = []
                searchError = "Could not search dictation history. Try again. The cause is in the log."
                log("Could not search dictation history: \(error.localizedDescription)")
                isSearching = false
            }
        }
    }

    public func requestDeleteSelected() {
        guard !isDeleting, !isSearching, !isOpening, storeError == nil else { return }
        cancelDeleteAll()
        selectedDeletionIDs = selection.intersection(results.map(\.id))
        needsDeleteSelectedConfirmation = !selectedDeletionIDs.isEmpty
    }

    public func cancelPendingDeletion() {
        if needsDeleteAllConfirmation { cancelDeleteAll() }
        if needsDeleteSelectedConfirmation { cancelDeleteSelected() }
    }

    public func cancelDeleteSelected() {
        needsDeleteSelectedConfirmation = false
        selectedDeletionIDs = []
    }

    @discardableResult
    public func deleteSelected() -> Task<Void, Never>? {
        guard needsDeleteSelectedConfirmation else { return nil }
        let ids = Array(selectedDeletionIDs)
        cancelDeleteSelected()
        return delete(ids: ids)
    }

    public func requestDeleteAll() {
        guard !isDeleting, !isOpening, storeError == nil else { return }
        cancelDeleteSelected()
        needsDeleteAllConfirmation = true
    }

    public func cancelDeleteAll() {
        needsDeleteAllConfirmation = false
    }

    @discardableResult
    public func confirmDeleteAll() -> Task<Void, Never>? {
        guard needsDeleteAllConfirmation else { return nil }
        cancelDeleteAll()
        return delete(ids: nil)
    }

    private func delete(ids: [UUID]?) -> Task<Void, Never>? {
        guard !isDeleting, !isOpening, storeError == nil else { return nil }
        isDeleting = true
        deleteError = nil
        saveGeneration += 1
        let generation = saveGeneration
        let previous = pendingSave
        let recentIDs = Set(sessionRecent.map(\.id))
        let deletion = Task {
            defer {
                isDeleting = false
                pendingDeletion = nil
                if generation == saveGeneration { pendingSave = nil }
            }
            await previous?.value
            do {
                if let ids { try await repository.delete(ids: ids) }
                else { try await repository.deleteAll() }
                storedCount = ids.map { max(0, storedCount - $0.count) } ?? 0
                let deletedIDs = ids.map(Set.init) ?? recentIDs
                sessionRecent.removeAll { deletedIDs.contains($0.id) }
                storedRecent.removeAll { ids == nil || deletedIDs.contains($0.id) }
                selection = []
                updateRecent()
                await refreshRecent()
                await refresh()
            } catch {
                deleteFailures += 1
                deleteError = "Could not delete dictation history. Try again. The cause is in the log."
                log("Could not delete dictation history: \(error.localizedDescription)")
            }
        }
        // Later saves must follow the delete, including its menu refresh.
        pendingSave = deletion
        pendingDeletion = deletion
        return deletion
    }

    public func refreshNotes() async {
        searchNotes(debounced: false)
        await pendingNoteSearch?.value
    }

    public func loadMoreNotes() async {
        guard hasMoreNotes, !isSearchingNotes else { return }
        noteLimit += Self.pageSize
        await refreshNotes()
    }

    private func searchNotes(debounced: Bool) {
        pendingNoteSearch?.cancel()
        noteSearchGeneration += 1
        let generation = noteSearchGeneration
        let query = noteQuery
        let remindersOnly = remindersOnly
        let limit = noteLimit
        isSearchingNotes = true
        pendingNoteSearch = Task {
            defer { if generation == noteSearchGeneration { isSearchingNotes = false } }
            do {
                if debounced { try await debounce(.milliseconds(250)) }
                await start().value
                guard !Task.isCancelled, generation == noteSearchGeneration, storeError == nil else { return }
                let result = try await repository.notes(query: query, remindersOnly: remindersOnly, limit: limit + 1)
                guard !Task.isCancelled, generation == noteSearchGeneration else { return }
                var visible = Array(result.prefix(limit))
                if query.isEmpty, !remindersOnly, let id = focusedNoteID,
                   !visible.contains(where: { $0.id == id }), let focused = try await repository.note(id: id) {
                    visible.append(focused)
                }
                guard !Task.isCancelled, generation == noteSearchGeneration else { return }
                notes = visible
                hasMoreNotes = result.count > limit
                noteSearchError = nil
            } catch {
                guard !Task.isCancelled, generation == noteSearchGeneration else { return }
                notes = []
                hasMoreNotes = false
                noteSearchError = "Could not search notes. Try again."
                log("Could not search notes: \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    public func editNote(id: UUID, text: String, completion: ((String?) -> Void)? = nil) -> Task<Void, Never> {
        enqueueNoteOperation(completion: completion) {
            try await self.repository.editNote(id: id, text: text)
            guard try await self.repository.note(id: id)?.hasActiveReminder == true else { return }
            await self.restoreReminderNotifications(resubmit: .notes([id]))
        }
    }

    @discardableResult
    public func setNoteDone(id: UUID, isDone: Bool) -> Task<Void, Never> {
        enqueueNoteOperation {
            let hadReminder = try await self.repository.note(id: id)?.hasActiveReminder == true
            try await self.repository.setNoteDone(id: id, isDone: isDone)
            if hadReminder { await self.restoreReminderNotifications() }
        }
    }

    public func requestDeleteNote(_ note: VoiceNote) {
        noteToDelete = note
        isNoteDeleteConfirmationPresented = true
    }
    public func cancelDeleteNote() {
        noteToDelete = nil
        isNoteDeleteConfirmationPresented = false
    }

    @discardableResult
    public func confirmDeleteNote() -> Task<Void, Never>? {
        guard let note = noteToDelete else { return nil }
        cancelDeleteNote()
        return enqueueNoteOperation(isDeletion: true) {
            let hadReminder = try await self.repository.note(id: note.id)?.hasActiveReminder == true
            try await self.repository.delete(ids: [note.id])
            await self.reminders.remove(id: note.id)
            if hadReminder { await self.restoreReminderNotifications() }
        }
    }

    @discardableResult
    public func remindNote(id: UUID, date: Date) -> Task<Void, Never> {
        enqueueNoteOperation {
            let note = try await self.currentNote(id: id)
            guard !note.isDone else { return }
            try await self.repository.setNoteReminder(id: id, date: date)
            // A new set starts the reminder over, so nothing of an earlier alert stays behind to be mistaken for it.
            await self.reminders.remove(id: id)
            await self.restoreReminderNotifications(requestAuthorization: true)
        }
    }

    @discardableResult
    public func removeNoteReminder(id: UUID) -> Task<Void, Never> {
        enqueueNoteOperation {
            let hadReminder = try await self.repository.note(id: id)?.hasActiveReminder == true
            try await self.repository.setNoteReminder(id: id, date: nil)
            await self.reminders.remove(id: id)
            if hadReminder { await self.restoreReminderNotifications() }
        }
    }

    /// macOS presented the request `requestID`, or the user clicked it.
    @discardableResult
    public func reminderDidAlert(requestID: String) -> Task<Void, Never> {
        enqueueNoteOperation {
            if let id = NoteNotification.noteID(for: requestID), let due = NoteNotification.dueDate(for: requestID),
               let note = try await self.repository.note(id: id) {
                let next = ReminderStateMachine.next(note.reminder, .delivered(due))
                if next != note.reminder {
                    _ = try await self.repository.transitionNoteReminder(id: id, from: note.reminder, to: next)
                }
            }
            // A delivery frees a slot under the 60-request cap, so top up.
            await self.restoreReminderNotifications()
        }
    }

    public func openNote(id: UUID) async {
        noteQuery = ""
        remindersOnly = false
        await refreshNotes()
        if !notes.contains(where: { $0.id == id }), let note = try? await repository.note(id: id) {
            notes.append(note)
        }
        focusedNoteID = id
    }

    @discardableResult
    public func reconcileReminders(requestAuthorization: Bool = false, resubmit: ReminderResubmit = .none) -> Task<Void, Never> {
        enqueueNoteOperation {
            await self.restoreReminderNotifications(requestAuthorization: requestAuthorization, resubmit: resubmit)
        }
    }

    private func restoreReminderNotifications(requestAuthorization: Bool = false, afterLaunch: Bool = false,
                                              resubmit: ReminderResubmit = .none) async {
        defer { reminderPasses += 1 }
        do {
            // Only notes that carry a reminder matter here, however many notes exist.
            let notes: [VoiceNote]
            do {
                notes = try await repository.notes(query: "", remindersOnly: true, limit: .max)
            } catch {
                // A failed refresh must not postpone an earlier wake that is still pending.
                let retry = now().addingTimeInterval(30)
                armReminderTimer(at: min(nextReminderWake ?? retry, retry))
                throw error
            }
            notificationError = nil
            let active = notes.filter(\.hasActiveReminder)
            guard !active.isEmpty else {
                reminderAuthorization = .authorized
                armReminderTimer(at: nil)
                await reminders.removeOrphans(notes: active)
                return
            }
            var failure: (any Error)?
            let status: NoteNotificationAuthorization
            do {
                status = try await reminders.authorization(requestIfNeeded: requestAuthorization)
            } catch {
                failure = error
                status = (try? await reminders.authorization(requestIfNeeded: false)) ?? .notDetermined
            }
            reminderAuthorization = status
            let result = await reminders.reconcile(notes: active, now: now(), authorized: status == .authorized,
                afterLaunch: afterLaunch, resubmit: resubmit) { id, from, to in
                try await self.repository.transitionNoteReminder(id: id, from: from, to: to)
            }
            // The timer follows the saved states, whatever the notification settings are.
            armReminderTimer(at: result.nextWake)
            if let error = failure ?? result.error { throw error }
        } catch {
            notificationError = "The reminder is saved in Notes, but its notification could not be scheduled. Try refreshing notifications."
            log("Could not reconcile reminder notifications: \(error.localizedDescription)")
        }
    }

    /// One timer for the next due time. It tops up the 60-request window, alerts for a reminder macOS was
    /// never given, and keeps running whether or not notifications are on.
    private func armReminderTimer(at next: Date?) {
        nextReminderWake = next
        guard let next else {
            reminderTimer.cancel()
            return
        }
        reminderTimer.arm(at: next.addingTimeInterval(Self.reminderWakeDelay)) { [weak self] in
            self?.nextReminderWake = nil
            self?.reconcileReminders()
        }
    }

    private func currentNote(id: UUID) async throws -> VoiceNote {
        guard let note = try await repository.note(id: id)
        else { throw NoteError.notFound }
        return note
    }

    @discardableResult
    private func enqueueNoteOperation(isDeletion: Bool = false, completion: ((String?) -> Void)? = nil,
                                      _ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        let previous = pendingSave
        let opening = start()
        saveGeneration += 1
        let generation = saveGeneration
        pendingNoteOperations += 1
        let task = Task {
            var failure: String?
            defer {
                completion?(failure)
                pendingNoteOperations -= 1
                if generation == saveGeneration { pendingSave = nil }
            }
            await previous?.value
            await opening.value
            guard storeError == nil else {
                let message = "Could not open the notes store. Relaunch VoiceApp to try again."
                failure = message
                if isDeletion { deleteFailures += 1; noteDeleteError = message }
                else { noteError = message }
                return
            }
            do {
                try await operation()
                noteError = nil
                if isDeletion { noteDeleteError = nil }
                await refreshNotes()
            } catch {
                let message = error is NoteError
                    ? error.localizedDescription
                    : "Could not update notes. Try again. The cause is in the log."
                failure = message
                if isDeletion { deleteFailures += 1; noteDeleteError = message }
                else { noteError = message }
                log("Could not update notes: \(error.localizedDescription)")
            }
        }
        pendingSave = task
        return task
    }
}
