import XCTest
@testable import VoiceAppCore

final class ShortcutValidationTests: XCTestCase {
    func testEscapeCannotBeAssignedAndClearingAReservedShortcutStillWorks() {
        let rejected = ShortcutValidation.resolve(candidate: "escape", previous: "command-3", others: [],
            isReserved: { $0 == "escape" })
        XCTAssertEqual(rejected.value, "command-3")
        XCTAssertEqual(rejected.message, "Escape is reserved for cancelling a recording. Choose a different key.")
        let cleared = ShortcutValidation.resolve(candidate: nil, previous: "escape", others: [],
            isReserved: { $0 == "escape" })
        XCTAssertNil(cleared.value)
        XCTAssertNil(cleared.message)
    }

    func testEveryNoteDictationPairRejectsConflictInBothDirectionsAndKeepsPrevious() {
        // Dictation hold/toggle, note hold/toggle, and re-paste.
        let bindings = ["option-space", "option-shift-space", "command-1", "command-2", "command-3"]
        for changed in bindings.indices {
            for other in bindings.indices where changed != other {
                let result = ShortcutValidation.resolve(candidate: bindings[other], previous: bindings[changed],
                    others: bindings.indices.filter { $0 != changed }.map { bindings[$0] })
                XCTAssertEqual(result.value, bindings[changed])
                XCTAssertEqual(result.message, "That shortcut is already used. Choose a different combination.")
            }
        }
        XCTAssertEqual(ShortcutValidation.resolve(candidate: "new", previous: "old", others: ["other"]).value, "new")
        let cleared = ShortcutValidation.resolve(candidate: nil, previous: "old", others: ["other", nil])
        XCTAssertNil(cleared.value)
        XCTAssertNil(cleared.message)
    }

    func testDuplicateSavedByAnEarlierBuildIsFoundForBothRecorders() {
        let saved: [String?] = ["option-space", "option-space", nil, nil]
        XCTAssertEqual(ShortcutValidation.conflicts(of: 0, in: saved), [1])
        XCTAssertEqual(ShortcutValidation.conflicts(of: 1, in: saved), [0])
        XCTAssertEqual(ShortcutValidation.conflicts(of: 2, in: saved), [], "unbound recorders never conflict")
        XCTAssertEqual(ShortcutValidation.conflicts(of: 3, in: saved), [])
        XCTAssertEqual(ShortcutValidation.conflicts(of: 0, in: ["a", "b", "c", nil]), [])
        XCTAssertEqual(ShortcutValidation.conflicts(of: 9, in: saved), [])
    }
}
