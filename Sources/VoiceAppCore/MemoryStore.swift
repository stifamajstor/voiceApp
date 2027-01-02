import Darwin
import Foundation
import GRDB

public final class MemoryStore: Sendable {
    public enum StoreError: LocalizedError, Equatable {
        case invalidAudioExtension
        case invalidDuration
        case missingDeviceID
        case migrationLockTimeout

        public var errorDescription: String? {
            switch self {
            case .invalidAudioExtension:
                return "The audio file extension is invalid."
            case .invalidDuration:
                return "The recording duration must be finite and nonnegative."
            case .missingDeviceID:
                return "The history store is missing its device identity."
            case .migrationLockTimeout:
                return "Timed out waiting for another process to open the history store. Relaunch VoiceApp to try again."
            }
        }
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VoiceApp/store", directoryHint: .isDirectory)
    }

    public let directory: URL
    public let deviceID: UUID
    private let database: DatabaseQueue

    public init(directory: URL = MemoryStore.defaultDirectory, busyTimeout: TimeInterval = 5) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        // GRDB reads migration state before taking its write lock, so first opens must serialize migrations.
        let migrationLock = open(self.directory.appending(path: "store.lock").path,
            O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard migrationLock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(migrationLock) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(busyTimeout))
        while flock(migrationLock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard ContinuousClock.now < deadline else { throw StoreError.migrationLockTimeout }
            Thread.sleep(forTimeInterval: 0.01)
        }
        var configuration = Configuration()
        configuration.busyMode = .timeout(busyTimeout)
        configuration.prepareDatabase { db in
            // Setting this on an existing file takes a write lock, even when the mode is unchanged.
            // FULL must be set before migration so free pages are truncated on every commit.
            if try Int.fetchOne(db, sql: "PRAGMA page_count") == 0 {
                try db.execute(sql: "PRAGMA auto_vacuum = FULL")
            }
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        database = try DatabaseQueue(path: self.directory.appending(path: "store.sqlite").path, configuration: configuration)
        try Self.migrator.migrate(database)
        deviceID = try database.read { db in
            guard let id = try UUID.fetchOne(db, sql: "SELECT deviceID FROM storeMetadata WHERE singleton = 1")
            else { throw StoreError.missingDeviceID }
            return id
        }
    }

    public func close() throws {
        try database.close()
    }

    @discardableResult
    public func append(
        id: UUID = UUID(),
        kind: RecordKind = .dictation,
        createdAt: Date = .now,
        rawText: String,
        finalText: String? = nil,
        appBundleID: String? = nil,
        appName: String? = nil,
        project: String? = nil,
        modelID: String? = nil,
        durationSeconds: Double? = nil,
        audioExtension: String? = nil,
        correctionInputText: String? = nil,
        correctionProvider: String? = nil,
        correctionModel: String? = nil,
        correctionStatus: String? = nil,
        correctionReason: String? = nil,
        correctionMilliseconds: Int? = nil
    ) throws -> MemoryRecord {
        if let durationSeconds, !durationSeconds.isFinite || durationSeconds < 0 {
            throw StoreError.invalidDuration
        }
        let audioPath = try audioExtension.map { "audio/\(id.uuidString).\(try Self.validatedAudioExtension($0))" }
        // Match the timestamp precision restored from SQLite's Unix-epoch REAL.
        let record = MemoryRecord(
            id: id, deviceID: deviceID, kind: kind,
            createdAt: Date(timeIntervalSince1970: createdAt.timeIntervalSince1970),
            rawText: rawText, finalText: finalText ?? rawText, appBundleID: appBundleID,
            appName: appName, project: project, modelID: modelID,
            durationSeconds: durationSeconds, audioPath: audioPath, deletedAt: nil,
            correctionInputText: correctionInputText,
            correctionProvider: correctionProvider,
            correctionModel: correctionModel,
            correctionStatus: correctionStatus,
            correctionReason: correctionReason,
            correctionMilliseconds: correctionMilliseconds
        )
        return try database.write { db in
            try record.insert(db)
            return record
        }
    }

    public func count(kind: RecordKind) throws -> Int {
        try database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM records WHERE kind = ? AND deletedAt IS NULL",
                             arguments: [kind.rawValue]) ?? 0
        }
    }

    // SELECT * would recompute the virtual search columns for every result and sort candidate.
    private static let recordColumns = """
        records.id, records.deviceID, records.kind, records.createdAt, records.rawText, records.finalText,
        records.appBundleID, records.appName, records.project, records.modelID, records.durationSeconds,
        records.audioPath, records.deletedAt, records.correctionInputText, records.correctionProvider,
        records.correctionModel, records.correctionStatus, records.correctionReason, records.correctionMilliseconds
        """

    public func fetch(id: UUID) throws -> MemoryRecord? {
        try database.read { db in
            try MemoryRecord.fetchOne(db,
                sql: "SELECT \(Self.recordColumns) FROM records WHERE id = ? AND deletedAt IS NULL",
                arguments: [id.uuidString])
        }
    }

    public func listRecent(kind: RecordKind? = nil, limit: Int = 50) throws -> [MemoryRecord] {
        guard limit > 0 else { return [] }
        return try database.read { db in
            try MemoryRecord.fetchAll(db, sql: """
                SELECT \(Self.recordColumns) FROM records
                WHERE deletedAt IS NULL AND (? IS NULL OR kind = ?)
                ORDER BY createdAt DESC, records.rowid DESC LIMIT ?
                """, arguments: [kind?.rawValue, kind?.rawValue, limit])
        }
    }

    private static func searchPattern(_ query: String, in db: Database) throws -> String {
        // Match the virtual columns in search.foldLetters without changing the displayed text.
        let folded = query.replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "ẞ", with: "SS")
        let tokens = try db.makeTokenizer(.unicode61()).tokenize(query: folded)
        // Quoting tokens prevents typed text from becoming FTS operators or column selectors.
        return tokens.enumerated().map { index, token in
            let quoted = "\"" + token.token.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return quoted + (index == tokens.count - 1 ? "*" : "")
        }.joined(separator: " AND ")
    }

    public func search(_ query: String, kind: RecordKind? = nil, limit: Int = 50) throws -> [MemoryRecord] {
        guard limit > 0 else { return [] }
        return try database.read { db in
            let pattern = try Self.searchPattern(query, in: db)
            guard !pattern.isEmpty else { return [] }
            return try MemoryRecord.fetchAll(db, sql: """
                SELECT \(Self.recordColumns) FROM records
                JOIN recordsFTS ON recordsFTS.rowid = records.rowid
                WHERE recordsFTS MATCH ? AND deletedAt IS NULL AND (? IS NULL OR kind = ?)
                ORDER BY createdAt DESC, records.rowid DESC LIMIT ?
                """, arguments: [pattern, kind?.rawValue, kind?.rawValue, limit])
        }
    }

    public func notes(query: String = "", remindersOnly: Bool = false, limit: Int = 100) throws -> [VoiceNote] {
        try fetchNotes(query: query, remindersOnly: remindersOnly, limit: limit, id: nil)
    }

    public func note(id: UUID) throws -> VoiceNote? {
        try fetchNotes(query: "", remindersOnly: false, limit: 1, id: id).first
    }

    private func fetchNotes(query: String, remindersOnly: Bool, limit: Int, id: UUID?) throws -> [VoiceNote] {
        guard limit > 0 else { return [] }
        return try database.read { db in
            let pattern = try Self.searchPattern(query, in: db)
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pattern.isEmpty { return [] }
            let rows = try Row.fetchAll(db, sql: """
                SELECT \(Self.recordColumns), noteState.text AS noteText, noteState.isDone,
                    noteState.reminderDate, noteState.reminderPhase
                FROM records JOIN noteState ON noteState.recordID = records.id
                WHERE records.deletedAt IS NULL AND records.kind = 'note'
                    AND (? IS NULL OR records.id = ?)
                    AND (? = 0 OR noteState.reminderDate IS NOT NULL)
                    AND (? = '' OR noteState.rowid IN
                        (SELECT rowid FROM notesFTS WHERE notesFTS MATCH ?))
                ORDER BY records.createdAt DESC, records.rowid DESC LIMIT ?
                """, arguments: [id?.uuidString, id?.uuidString, remindersOnly, pattern, pattern.isEmpty ? "\"\"" : pattern, limit])
            return try rows.map { row in
                VoiceNote(record: try MemoryRecord(row: row), text: row["noteText"], isDone: row["isDone"],
                    reminder: ReminderState(
                        dueAt: (row["reminderDate"] as Double?).map(Date.init(timeIntervalSince1970:)),
                        phase: row["reminderPhase"]))
            }
        }
    }

    public func editNote(id: UUID, text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteError.emptyText }
        try updateNote(id: id, sql: "UPDATE noteState SET text = ? WHERE recordID = ?", values: [text])
    }

    /// Marking done is the `done` event: the reminder goes back to `idle`. Marking undone does not bring it back.
    public func setNoteDone(id: UUID, isDone: Bool) throws {
        try updateNote(id: id, sql: """
            UPDATE noteState SET isDone = ?,
                reminderDate = CASE WHEN ? THEN NULL ELSE reminderDate END,
                reminderPhase = CASE WHEN ? THEN NULL ELSE reminderPhase END WHERE recordID = ?
            """, values: [isDone, isDone, isDone])
    }

    /// The user sets (`date`) or removes (`nil`) the reminder. Either way the state starts over.
    public func setNoteReminder(id: UUID, date: Date?) throws {
        let state = ReminderStateMachine.next(.idle, date.map(ReminderEvent.set) ?? .remove)
        try updateNote(id: id, sql: "UPDATE noteState SET reminderDate = ?, reminderPhase = ? WHERE recordID = ?",
                       values: [state.dueAt?.timeIntervalSince1970, state.phase])
    }

    /// Saves `to` only if the note is still in state `from`. Returns whether it was saved.
    /// A due time without a phase reads as scheduled here, as it does in `ReminderState(dueAt:phase:)`.
    public func transitionNoteReminder(id: UUID, from: ReminderState, to: ReminderState) throws -> Bool {
        try database.write { db in
            try db.execute(sql: """
                UPDATE noteState SET reminderDate = ?, reminderPhase = ?
                WHERE recordID = ? AND reminderDate IS ?
                    AND COALESCE(reminderPhase, 'scheduled') IS COALESCE(?, 'scheduled')
                """, arguments: [to.dueAt?.timeIntervalSince1970, to.phase, id.uuidString,
                                 from.dueAt?.timeIntervalSince1970, from.phase])
            return db.changesCount == 1
        }
    }

    private func updateNote(id: UUID, sql: String, values: [(any DatabaseValueConvertible)?]) throws {
        try database.write { db in
            try db.execute(sql: sql, arguments: StatementArguments(values + [id.uuidString]))
            guard db.changesCount == 1 else { throw NoteError.notFound }
        }
    }

    public func tombstone(id: UUID) throws -> RecordTombstone? {
        try database.read { db in
            guard let row = try Row.fetchOne(db,
                sql: "SELECT id, deviceID, deletedAt FROM records WHERE id = ? AND deletedAt IS NOT NULL",
                arguments: [id.uuidString]) else { return nil }
            return try RecordTombstone(id: row.decode(forColumn: "id"), deviceID: row.decode(forColumn: "deviceID"),
                deletedAt: Date(timeIntervalSince1970: row.decode(Double.self, forColumn: "deletedAt")))
        }
    }

    public func delete(id: UUID) throws { try delete(ids: [id]) }

    public func delete(ids: [UUID]) throws {
        try database.write { db in
            var deleted = false
            for id in ids {
                guard let record = try MemoryRecord.fetchOne(db,
                    sql: "SELECT \(Self.recordColumns) FROM records WHERE id = ? AND deletedAt IS NULL",
                    arguments: [id.uuidString]) else { continue }
                if let audio = audioURL(for: record) { try removeAudio(at: audio) }
                try db.execute(sql: """
                    UPDATE records SET kind = NULL, createdAt = NULL, rawText = NULL, finalText = NULL,
                        appBundleID = NULL, appName = NULL, project = NULL, modelID = NULL,
                        durationSeconds = NULL, audioPath = NULL,
                        correctionInputText = NULL, correctionProvider = NULL, correctionModel = NULL,
                        correctionStatus = NULL, correctionReason = NULL, correctionMilliseconds = NULL,
                        deletedAt = ?
                    WHERE id = ?
                    """, arguments: [Date.now.timeIntervalSince1970, id.uuidString])
                deleted = true
            }
            if deleted {
                // An FTS5 delete leaves the deleted words in the index until a rebuild.
                try db.execute(sql: "INSERT INTO recordsFTS(recordsFTS) VALUES('rebuild')")
                try db.execute(sql: "INSERT INTO notesFTS(notesFTS) VALUES('rebuild')")
            }
        }
    }

    @discardableResult
    public func addTerm(text: String, aliases: [String] = []) throws -> DictionaryTerm {
        let trimmedText = DictionaryTerm.trimEdgeWhitespace(text)
        let trimmedAliases = DictionaryTerm.normalizeAliases(aliases, matchingText: trimmedText).aliases
        return try database.write { db in
            try Self.validateTerm(text: trimmedText, aliases: trimmedAliases, excluding: nil, in: db)
            let term = DictionaryTerm(text: trimmedText, aliases: trimmedAliases, deviceID: deviceID)
            try term.insert(db)
            return term
        }
    }

    @discardableResult
    public func updateTerm(id: UUID, text: String, aliases: [String]) throws -> DictionaryTerm {
        let trimmedText = DictionaryTerm.trimEdgeWhitespace(text)
        let trimmedAliases = DictionaryTerm.normalizeAliases(aliases, matchingText: trimmedText).aliases
        return try database.write { db in
            guard var term = try DictionaryTerm.fetchOne(db,
                sql: "SELECT * FROM dictionaryTerms WHERE id = ? AND deletedAt IS NULL",
                arguments: [id.uuidString]) else { throw DictionaryError.termNotFound(id) }
            try Self.validateTerm(text: trimmedText, aliases: trimmedAliases, excluding: id, in: db)
            term.text = trimmedText
            term.aliases = trimmedAliases
            term.updatedAt = Self.nextTermDate(after: term.updatedAt)
            term.deviceID = deviceID
            try term.update(db)
            return term
        }
    }

    public func deleteTerm(id: UUID) throws {
        try database.write { db in
            guard var term = try DictionaryTerm.fetchOne(db,
                sql: "SELECT * FROM dictionaryTerms WHERE id = ? AND deletedAt IS NULL",
                arguments: [id.uuidString]) else { return }
            term.updatedAt = Self.nextTermDate(after: term.updatedAt)
            term.deletedAt = term.updatedAt
            term.deviceID = deviceID
            term.text = ""
            term.aliases = []
            try term.update(db)
        }
    }

    public func listTerms() throws -> [DictionaryTerm] {
        try database.read { db in
            try DictionaryTerm.fetchAll(db,
                sql: "SELECT * FROM dictionaryTerms WHERE deletedAt IS NULL ORDER BY id")
        }
    }

    public func dictionaryTerm(id: UUID) throws -> DictionaryTerm? {
        try database.read { db in
            try DictionaryTerm.fetchOne(db, key: id.uuidString)
        }
    }

    private static func nextTermDate(after previous: Date) -> Date {
        // Keep rapid edits ordered even if the wall clock moves backwards.
        Date(timeIntervalSince1970: max(Date.now.timeIntervalSince1970, previous.timeIntervalSince1970 + 0.000001))
    }

    private static func validateTerm(text: String, aliases: [String], excluding id: UUID?, in db: Database) throws {
        guard !DictionaryTerm.matchKey(text).isEmpty else { throw DictionaryError.emptyText }
        guard !DictionaryTerm.exceedsLengthLimit(text) else {
            throw DictionaryError.textTooLong(limit: DictionaryTerm.maximumLength)
        }
        for alias in aliases where DictionaryTerm.exceedsLengthLimit(alias) {
            throw DictionaryError.aliasTooLong(value: alias, limit: DictionaryTerm.maximumLength)
        }
        let existing = try DictionaryTerm.fetchAll(db,
            sql: "SELECT * FROM dictionaryTerms WHERE deletedAt IS NULL ORDER BY id")
        var owners: [String: UUID] = [:]
        for term in existing where term.id != id {
            for value in [term.text] + term.aliases {
                let key = DictionaryTerm.matchKey(value)
                if !key.isEmpty { owners[key] = owners[key] ?? term.id }
            }
        }
        for value in [text] + aliases {
            if let owner = owners[DictionaryTerm.matchKey(value)] {
                throw DictionaryError.conflict(value: value, termID: owner)
            }
        }
    }

    public func audioURL(for record: MemoryRecord) -> URL? {
        guard let path = record.audioPath,
              let ext = try? Self.validatedAudioExtension((path as NSString).pathExtension),
              path == "audio/\(record.id.uuidString).\(ext)" else { return nil }
        return directory.appending(path: path)
    }

    private static func validatedAudioExtension(_ value: String) throws -> String {
        guard (1...10).contains(value.utf8.count), value.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { throw StoreError.invalidAudioExtension }
        return value.lowercased()
    }

    private func removeAudio(at url: URL) throws {
        // Directory descriptors prevent a replaced audio folder from redirecting deletion outside the store.
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(root) }
        let audio = openat(root, "audio", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard audio >= 0 else {
            if errno == ENOENT || errno == ENOTDIR || errno == ELOOP { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(audio) }
        var info = stat()
        let name = url.lastPathComponent
        guard fstatat(audio, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFLNK else { return }
        guard unlinkat(audio, name, 0) == 0 else {
            if type == S_IFLNK || errno == ENOENT || errno == EISDIR { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("memoryStore.createRecords") { db in
            let uuidChecks = ["id", "deviceID"].map { column in
                """
                CHECK (typeof(\(column)) = 'text' AND length(CAST(\(column) AS BLOB)) = 36
                    AND length(replace(\(column), '-', '')) = 32
                    AND substr(\(column), 9, 1) = '-' AND substr(\(column), 14, 1) = '-'
                    AND substr(\(column), 19, 1) = '-' AND substr(\(column), 24, 1) = '-'
                    AND \(column) NOT GLOB '*[^0-9A-F-]*')
                """
            }.joined(separator: ",\n")
            try db.execute(sql: """
                CREATE TABLE storeMetadata (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    deviceID TEXT NOT NULL
                );
                CREATE TABLE records (
                    id TEXT PRIMARY KEY NOT NULL,
                    deviceID TEXT NOT NULL,
                    kind TEXT CHECK (kind IS NULL OR typeof(kind) = 'text'),
                    createdAt REAL,
                    rawText TEXT,
                    finalText TEXT,
                    appBundleID TEXT,
                    appName TEXT,
                    project TEXT,
                    modelID TEXT,
                    durationSeconds REAL,
                    audioPath TEXT,
                    deletedAt REAL CHECK (deletedAt IS NULL OR typeof(deletedAt) IN ('real', 'integer')),
                    \(uuidChecks),
                    CHECK (
                        (deletedAt IS NULL AND kind IS NOT NULL AND createdAt IS NOT NULL
                            AND rawText IS NOT NULL AND finalText IS NOT NULL)
                        OR (deletedAt IS NOT NULL AND kind IS NULL AND createdAt IS NULL
                            AND rawText IS NULL AND finalText IS NULL AND appBundleID IS NULL
                            AND appName IS NULL AND project IS NULL AND modelID IS NULL
                            AND durationSeconds IS NULL AND audioPath IS NULL)
                    )
                );
                CREATE TRIGGER records_positive_rowid AFTER INSERT ON records WHEN NEW.rowid < 1
                BEGIN SELECT RAISE(ABORT, 'record rowids must be positive'); END;
                CREATE TRIGGER records_no_replace BEFORE INSERT ON records
                WHEN EXISTS (SELECT 1 FROM records WHERE id = NEW.id OR rowid = NEW.rowid)
                BEGIN
                    SELECT RAISE(ABORT, 'records cannot be replaced');
                END;
                CREATE TRIGGER records_no_delete BEFORE DELETE ON records
                BEGIN
                    SELECT RAISE(ABORT, 'records must be retained as tombstones');
                END;
                CREATE TRIGGER records_immutable BEFORE UPDATE ON records
                WHEN OLD.deletedAt IS NOT NULL OR NEW.deletedAt IS NULL
                    OR NEW.id IS NOT OLD.id OR NEW.deviceID IS NOT OLD.deviceID
                    OR NEW.rowid IS NOT OLD.rowid
                BEGIN
                    SELECT RAISE(ABORT, 'records can only transition to tombstones');
                END;
                CREATE INDEX records_recent ON records (createdAt) WHERE deletedAt IS NULL;
                """)
            try db.execute(sql: "INSERT INTO storeMetadata (singleton, deviceID) VALUES (1, ?)",
                arguments: [UUID().uuidString])
        }
        migrator.registerMigration("memoryStore.indexRecordText") { db in
            try db.create(virtualTable: "recordsFTS", using: FTS5()) { table in
                table.synchronize(withTable: "records")
                table.tokenizer = .unicode61()
                table.column("rawText")
                table.column("finalText")
            }
        }
        migrator.registerMigration("dictionary.createTerms") { db in
            try db.execute(sql: """
                CREATE TABLE dictionaryTerms (
                    id TEXT PRIMARY KEY NOT NULL,
                    text TEXT NOT NULL,
                    aliases TEXT NOT NULL,
                    updatedAt REAL NOT NULL,
                    deviceID TEXT NOT NULL,
                    deletedAt REAL,
                    CHECK (typeof(updatedAt) IN ('real', 'integer')),
                    CHECK (deletedAt IS NULL OR typeof(deletedAt) IN ('real', 'integer')),
                    CHECK (deletedAt IS NULL OR (text = '' AND aliases = '[]'))
                );
                """)
        }
        migrator.registerMigration("notes.createState") { db in
            try db.execute(sql: """
                CREATE TABLE noteState (
                    recordID TEXT PRIMARY KEY NOT NULL REFERENCES records(id),
                    text TEXT NOT NULL,
                    isDone INTEGER NOT NULL DEFAULT 0 CHECK (isDone IN (0, 1)),
                    reminderID TEXT,
                    reminderDate REAL,
                    CHECK ((reminderID IS NULL) = (reminderDate IS NULL))
                );
                INSERT INTO noteState (recordID, text)
                    SELECT id, finalText FROM records WHERE kind = 'note' AND deletedAt IS NULL;
                CREATE TRIGGER notes_insert AFTER INSERT ON records WHEN NEW.kind = 'note'
                BEGIN INSERT INTO noteState (recordID, text) VALUES (NEW.id, NEW.finalText); END;
                CREATE TRIGGER notes_delete AFTER UPDATE ON records WHEN NEW.deletedAt IS NOT NULL
                BEGIN DELETE FROM noteState WHERE recordID = NEW.id; END;
                """)
            try db.create(virtualTable: "notesFTS", using: FTS5()) { table in
                table.synchronize(withTable: "noteState")
                table.tokenizer = .unicode61()
                table.column("text")
            }
        }
        migrator.registerMigration("notes.localReminders") { db in
            let triggers = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'noteState'")
            for trigger in triggers {
                try db.execute(sql: "DROP TRIGGER \(trigger.quotedDatabaseIdentifier)")
            }
            try db.execute(sql: """
                DROP TABLE notesFTS;
                DROP TRIGGER notes_insert;
                DROP TRIGGER notes_delete;
                ALTER TABLE noteState RENAME TO previousNoteState;
                CREATE TABLE noteState (
                    recordID TEXT PRIMARY KEY NOT NULL REFERENCES records(id),
                    text TEXT NOT NULL,
                    isDone INTEGER NOT NULL DEFAULT 0 CHECK (isDone IN (0, 1)),
                    reminderDate REAL,
                    reminderNotifiedAt REAL
                );
                INSERT INTO noteState (recordID, text, isDone, reminderDate)
                    SELECT recordID, text, isDone, CASE WHEN isDone THEN NULL ELSE reminderDate END FROM previousNoteState;
                DROP TABLE previousNoteState;
                CREATE TRIGGER notes_insert AFTER INSERT ON records WHEN NEW.kind = 'note'
                BEGIN INSERT INTO noteState (recordID, text) VALUES (NEW.id, NEW.finalText); END;
                CREATE TRIGGER notes_delete AFTER UPDATE ON records WHEN NEW.deletedAt IS NOT NULL
                BEGIN DELETE FROM noteState WHERE recordID = NEW.id; END;
                """)
            try db.create(virtualTable: "notesFTS", using: FTS5()) { table in
                table.synchronize(withTable: "noteState")
                table.tokenizer = .unicode61()
                table.column("text")
            }
        }
        migrator.registerMigration("notes.reminderHandoff") { db in
            try db.execute(sql: "ALTER TABLE noteState ADD COLUMN reminderScheduledFor REAL")
        }
        migrator.registerMigration("correction.addMetadata") { db in
            try db.execute(sql: """
                ALTER TABLE records ADD COLUMN correctionInputText TEXT;
                ALTER TABLE records ADD COLUMN correctionProvider TEXT;
                ALTER TABLE records ADD COLUMN correctionModel TEXT;
                ALTER TABLE records ADD COLUMN correctionStatus TEXT;
                ALTER TABLE records ADD COLUMN correctionReason TEXT;
                CREATE TRIGGER records_correction_tombstone_insert BEFORE INSERT ON records
                WHEN NEW.deletedAt IS NOT NULL AND (
                    NEW.correctionInputText IS NOT NULL
                    OR NEW.correctionProvider IS NOT NULL
                    OR NEW.correctionModel IS NOT NULL
                    OR NEW.correctionStatus IS NOT NULL
                    OR NEW.correctionReason IS NOT NULL
                )
                BEGIN
                    SELECT RAISE(ABORT, 'tombstones cannot retain correction metadata');
                END;
                CREATE TRIGGER records_correction_tombstone_update BEFORE UPDATE ON records
                WHEN NEW.deletedAt IS NOT NULL AND (
                    NEW.correctionInputText IS NOT NULL
                    OR NEW.correctionProvider IS NOT NULL
                    OR NEW.correctionModel IS NOT NULL
                    OR NEW.correctionStatus IS NOT NULL
                    OR NEW.correctionReason IS NOT NULL
                )
                BEGIN
                    SELECT RAISE(ABORT, 'tombstones cannot retain correction metadata');
                END;
                """)
        }
        // One explicit state per reminder replaces the two timestamps it used to be inferred from.
        migrator.registerMigration("notes.reminderState") { db in
            try db.execute(sql: """
                ALTER TABLE noteState ADD COLUMN reminderPhase TEXT;
                UPDATE noteState SET reminderPhase = CASE
                    WHEN reminderDate IS NULL THEN NULL
                    WHEN reminderNotifiedAt IS NOT NULL THEN 'alerted'
                    WHEN reminderScheduledFor = reminderDate THEN 'handed'
                    ELSE 'scheduled' END;
                ALTER TABLE noteState DROP COLUMN reminderNotifiedAt;
                ALTER TABLE noteState DROP COLUMN reminderScheduledFor;
                """)
        }
        migrator.registerMigration("search.foldLetters") { db in
            // Virtual columns keep FTS rebuilds, edits and tombstones on the same folding rules.
            for (source, index, columns) in [
                ("records", "recordsFTS", ["rawText", "finalText"]),
                ("noteState", "notesFTS", ["text"])
            ] {
                try db.dropFTS5SynchronizationTriggers(forTable: index)
                try db.drop(table: index)
                for column in columns {
                    try db.execute(sql: """
                        ALTER TABLE \(source) ADD COLUMN \(column)Folded TEXT AS (
                            replace(replace(replace(replace(\(column), 'đ', 'd'), 'Đ', 'D'), 'ß', 'ss'), 'ẞ', 'SS')
                        ) VIRTUAL
                        """)
                }
                try db.create(virtualTable: index, using: FTS5()) { table in
                    table.synchronize(withTable: source)
                    table.tokenizer = .unicode61()
                    for column in columns { table.column(column + "Folded") }
                }
            }
        }
        migrator.registerMigration("correction.addMilliseconds") { db in
            try db.execute(sql: """
                ALTER TABLE records ADD COLUMN correctionMilliseconds INTEGER
                CHECK (correctionMilliseconds IS NULL OR (
                    deletedAt IS NULL AND kind = 'dictation'
                    AND typeof(correctionMilliseconds) = 'integer' AND correctionMilliseconds >= 0
                ))
                """)
        }
        return migrator
    }
}
