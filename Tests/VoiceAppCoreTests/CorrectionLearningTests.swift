import AppKit
import XCTest
@testable import VoiceApp
@testable import VoiceAppCore

@MainActor
final class CorrectionLearningTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var dictionary: UserDictionary!
    private var observer: FakePastedSpanObserver!
    private var learning: CorrectionLearning!
    private var clock: TimeInterval = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        suite = "CorrectionLearningTests.\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
        dictionary = UserDictionary(repository: SQLiteHistoryRepository(directory: directory))
        await dictionary.start().value
        observer = FakePastedSpanObserver()
        learning = CorrectionLearning(dictionary: dictionary, observer: observer, defaults: defaults,
            uptime: { [unowned self] in self.clock }, automaticallyPoll: false)
    }

    override func tearDown() async throws {
        learning.dismiss()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    func testObservationStartsOffWithNoApprovedAppsAndReadsNothing() {
        XCTAssertFalse(learning.isEnabled)
        XCTAssertEqual(learning.approvedApps, [])
        prepare()
        learning.pasteCompleted(true)
        learning.checkObservation()
        XCTAssertEqual(observer.preparations, 0)
        XCTAssertEqual(observer.confirmations, 0)
        XCTAssertEqual(observer.polls, 0)
        XCTAssertNil(learning.observationDeadline)
    }

    func testApprovalAndEnabledAreBothRequired() {
        learning.approveApp("com.example.editor")
        prepare()
        XCTAssertEqual(observer.preparations, 0)
        learning.isEnabled = true
        learning.prepareForPaste("Use Meg today", processID: 123, bundleID: "com.example.other")
        XCTAssertEqual(observer.preparations, 0)
        prepare()
        XCTAssertEqual(observer.preparations, 1)
        XCTAssertEqual(observer.confirmations, 0)
    }

    func testClipboardDeliveryAndUnverifiablePasteNeverReadLaterText() {
        enable()
        prepare()
        learning.pasteCompleted(false)
        learning.checkObservation()
        XCTAssertEqual(observer.confirmations, 0)
        XCTAssertEqual(observer.polls, 0)
        prepare()
        observer.canConfirm = false
        learning.pasteCompleted(true)
        learning.checkObservation()
        XCTAssertNil(learning.observationDeadline)
        XCTAssertEqual(observer.polls, 0)
    }

    func testTimeoutDisablingRemovalAndFocusInvalidationStopBeforeAnotherRead() {
        for action in 0..<4 {
            enable()
            start()
            let reads = observer.polls
            switch action {
            case 0: clock += 10
            case 1: learning.isEnabled = false
            case 2: learning.removeApp("com.example.editor")
            default: observer.invalidated?()
            }
            learning.checkObservation()
            XCTAssertNil(learning.observationDeadline)
            XCTAssertEqual(observer.polls, reads)
            XCTAssertNil(learning.suggestion)
        }
    }

    func testClearCorrectionIsReviewedAndOnlyConfirmationChangesNextDictation() async {
        enable()
        start()
        observer.next = .text("Use Mac today")
        learning.checkObservation()
        XCTAssertNil(learning.suggestion)
        clock += 0.9
        learning.checkObservation()
        XCTAssertNil(learning.observationDeadline)
        XCTAssertEqual(dictionary.correct("Use Meg today").text, "Use Meg today")
        guard let suggestion = learning.suggestion else { return XCTFail("Expected review") }
        XCTAssertEqual(suggestion.original, "Meg")
        XCTAssertEqual(suggestion.replacement, "Mac")
        await learning.confirm(id: suggestion.id)
        XCTAssertEqual(dictionary.correct("Use Meg today").text, "Use Mac today")
        XCTAssertEqual(dictionary.terms.count, 1)
        await learning.confirm(id: suggestion.id)
        XCTAssertEqual(dictionary.terms.count, 1)
    }

    func testPendingCorrectionSurvivesAnotherPasteUntilReviewed() async throws {
        enable()
        start()
        observer.next = .text("Use Mac today")
        learning.checkObservation()
        clock += 0.9
        learning.checkObservation()
        let pending = try XCTUnwrap(learning.suggestion)

        learning.prepareForPaste("Another dictation", processID: 123, bundleID: "com.example.editor")
        learning.pasteCompleted(true)
        learning.checkObservation()
        XCTAssertEqual(learning.suggestion, pending)
        XCTAssertNil(learning.observationDeadline)
        XCTAssertEqual(observer.preparations, 1)
        XCTAssertTrue(dictionary.terms.isEmpty)

        await learning.confirm(id: pending.id)
        XCTAssertEqual(dictionary.correct("Use Meg today").text, "Use Mac today")
        start()
    }

    func testCapitalizationFixRequiresConfirmationAndUsesCanonicalSpelling() async throws {
        enable()
        learning.prepareForPaste("Try github.", processID: 123, bundleID: "com.example.editor")
        learning.pasteCompleted(true)
        learning.checkObservation()
        observer.next = .text("Try GitHub.")
        learning.checkObservation()
        clock += 0.9
        learning.checkObservation()
        let pending = try XCTUnwrap(learning.suggestion)
        XCTAssertEqual(pending.original, "github")
        XCTAssertEqual(pending.replacement, "GitHub")
        XCTAssertEqual(dictionary.correct("Try github.").text, "Try github.")

        await learning.confirm(id: pending.id)
        XCTAssertEqual(dictionary.correct("Try github.").text, "Try GitHub.")
        XCTAssertEqual(dictionary.terms.first?.aliases, [])
    }

    func testUndoAndDismissalCannotSave() async {
        enable()
        start()
        observer.next = .text("Use Mac today")
        learning.checkObservation()
        clock += 0.3
        observer.next = .text("Use Meg today")
        learning.checkObservation()
        clock += 1
        learning.checkObservation()
        XCTAssertNil(learning.suggestion)
        learning.proposeManual(original: "Meg", replacement: "Mac")
        let id = learning.suggestion!.id
        learning.dismiss()
        await learning.confirm(id: id)
        XCTAssertTrue(dictionary.terms.isEmpty)
        XCTAssertNil(learning.suggestion)
    }

    func testManualFallbackWorksWithObservationDisabledAndNeverCallsAccessibility() async {
        learning.proposeManual(original: "  Meg  ", replacement: "Mac")
        let suggestion = learning.suggestion!
        XCTAssertEqual(observer.preparations, 0)
        XCTAssertEqual(observer.confirmations, 0)
        XCTAssertEqual(observer.polls, 0)
        XCTAssertTrue(dictionary.terms.isEmpty)
        await learning.confirm(id: suggestion.id)
        XCTAssertEqual(dictionary.correct("Meg").text, "Mac")
    }

    func testConflictingAndRepeatedProposalsCannotCreateDuplicateEntries() async throws {
        _ = try await dictionary.addTerm(text: "Mac", aliases: ["Meg"])
        learning.proposeManual(original: "Meg", replacement: "Mac")
        await learning.confirm(id: learning.suggestion!.id)
        XCTAssertEqual(dictionary.terms.count, 1)
        XCTAssertNotNil(learning.message)
        learning.proposeManual(original: "Meg", replacement: "Mack")
        await learning.confirm(id: learning.suggestion!.id)
        XCTAssertEqual(dictionary.terms.count, 1)
        XCTAssertEqual(dictionary.correct("Meg").text, "Mac")
    }

    func testOnlyApprovedEntryPersistsAndObservationIsNotRestored() async throws {
        enable()
        start()
        observer.next = .text("Use Mac today")
        learning.checkObservation()
        clock += 0.9
        learning.checkObservation()
        let reopened = CorrectionLearning(dictionary: dictionary, observer: FakePastedSpanObserver(), defaults: defaults,
            automaticallyPoll: false)
        XCTAssertTrue(reopened.isEnabled)
        XCTAssertEqual(reopened.approvedApps, ["com.example.editor"])
        XCTAssertNil(reopened.suggestion)
        XCTAssertNil(reopened.observationDeadline)
        let store = try MemoryStore(directory: directory)
        XCTAssertTrue(try store.search("", limit: 10).isEmpty)
        XCTAssertTrue(dictionary.terms.isEmpty)
    }

    func testRejectsUnrelatedAmbiguousAndUnsafeEdits() {
        for edited in ["Use Mac tomorrow", "Use Meg today!", "Use Meg today plus more", "Use  today", "Use M\u{200B}ac today"] {
            XCTAssertNil(LearnedCorrection.detect(original: "Use Meg today", edited: edited), edited)
        }
        XCTAssertNil(LearnedCorrection.detect(original: "Meg and Meg", edited: "Mac and Meg"))
        XCTAssertNil(LearnedCorrection.detect(original: "github and GitHub", edited: "GitHub and GitHub"))
        XCTAssertNil(LearnedCorrection(original: "Meg", replacement: " Meg "))
        XCTAssertNil(LearnedCorrection(original: "Meg", replacement: "two words"))
        XCTAssertNil(LearnedCorrection(original: "Meg", replacement: String(repeating: "a", count: 101)))
        XCTAssertEqual(LearnedCorrection.detect(original: "Use Meg today", edited: "Use MacBook today")?.replacement, "MacBook")
    }

    func testAppExclusionStopsAnActiveSessionAndPreventsNewObservation() {
        let correction = CloudCorrectionService(defaults: defaults)
        learning = CorrectionLearning(dictionary: dictionary, observer: observer, defaults: defaults,
            cloudCorrection: correction, uptime: { [unowned self] in self.clock }, automaticallyPoll: false)
        enable()
        start()
        let reads = observer.polls
        correction.addExcludedBundleID("com.example.editor")
        XCTAssertNil(learning.observationDeadline)
        learning.checkObservation()
        XCTAssertEqual(observer.polls, reads)
        let preparations = observer.preparations
        prepare()
        XCTAssertEqual(observer.preparations, preparations)
    }

    func testPasteWiringStartsObservationOnlyForSuccessfulAutoPaste() async throws {
        enable()
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        do {
            try await TextInserter.insert("Use Meg today", keepOnClipboard: true, targetProcessID: 123,
                appBundleID: "com.example.editor", correctionLearning: learning, pasteboard: pasteboard,
                frontmostProcessID: { 456 }, accessibilityGranted: { true }, waitForModifiers: {}, sendPaste: { XCTFail(); return true })
            XCTFail("Expected clipboard fallback")
        } catch { XCTAssertTrue(error is DictationDelivery.TargetChanged) }
        XCTAssertEqual(observer.preparations, 0)
        do {
            try await TextInserter.insert("Use Meg today", keepOnClipboard: true, targetProcessID: 123,
                appBundleID: "com.example.editor", correctionLearning: learning, pasteboard: pasteboard,
                frontmostProcessID: { 123 }, accessibilityGranted: { true }, waitForModifiers: {}, sendPaste: { false })
            XCTFail("Expected failed paste")
        } catch { XCTAssertNotNil(error as? TextInserter.InsertError) }
        learning.checkObservation()
        XCTAssertNil(learning.observationDeadline)
        XCTAssertEqual(observer.confirmations, 0)
        try await TextInserter.insert("Use Meg today", keepOnClipboard: true, targetProcessID: 123,
            appBundleID: "com.example.editor", correctionLearning: learning, pasteboard: pasteboard,
            frontmostProcessID: { 123 }, accessibilityGranted: { true }, waitForModifiers: {}, sendPaste: { true })
        XCTAssertNotNil(learning.observationDeadline)
        learning.checkObservation()
        XCTAssertEqual(observer.confirmations, 1)
    }

    func testAutomaticPollingStopsAtDeadlineWithoutReadingOrRestarting() async throws {
        learning = CorrectionLearning(dictionary: dictionary, observer: observer, defaults: defaults,
            uptime: { [unowned self] in self.clock })
        enable()
        prepare()
        learning.pasteCompleted(true)
        clock = 10
        let deadline = ContinuousClock.now + .seconds(2)
        while learning.observationDeadline != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(learning.observationDeadline)
        XCTAssertEqual(observer.confirmations, 0)
        XCTAssertEqual(observer.polls, 0)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(observer.confirmations, 0)
        XCTAssertEqual(observer.polls, 0)
    }

    private func enable() {
        learning.isEnabled = true
        learning.approveApp("com.example.editor")
    }

    private func prepare() {
        learning.prepareForPaste("Use Meg today", processID: 123, bundleID: "com.example.editor")
    }

    private func start() {
        prepare()
        learning.pasteCompleted(true)
        learning.checkObservation()
        XCTAssertNotNil(learning.observationDeadline)
    }
}

@MainActor
private final class FakePastedSpanObserver: PastedSpanObserving {
    var invalidated: (() -> Void)?
    var preparations = 0
    var confirmations = 0
    var polls = 0
    var canConfirm = true
    var next = PastedSpanSample.unchanged

    func prepare(processID: Int32, utf16Length: Int) -> Bool { preparations += 1; return true }
    func preparedTargetIsCurrent() -> Bool { true }
    func confirmPaste(_ text: String) -> Bool { confirmations += 1; return canConfirm }
    func poll() -> PastedSpanSample {
        polls += 1
        let result = next
        next = .unchanged
        return result
    }
    func stop() {}
}
