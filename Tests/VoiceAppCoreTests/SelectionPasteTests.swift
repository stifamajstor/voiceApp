import AppKit
import XCTest
@testable import VoiceApp

@MainActor
final class SelectionPasteTests: XCTestCase {
    func testFailedPasteDoesNotLeaveASelectionOnTheClipboard() async {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("original", forType: .string)
        do {
            try await TextInserter.insert("sensitive source", targetProcessID: 42, pasteboard: pasteboard,
                frontmostProcessID: { 42 }, accessibilityGranted: { true }, waitForModifiers: {},
                sendPaste: { false }, validateTarget: { true })
            XCTFail("Expected failed event")
        } catch { XCTAssertEqual(error as? TextInserter.InsertError, .previewPasteFailed) }
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
    }

    func testFocusChangeDuringModifierWaitNeverWritesClipboardOrPostsPaste() async {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("synthetic prior clipboard", forType: .string)
        let count = pasteboard.changeCount
        var current = true
        var posts = 0
        do {
            try await TextInserter.insert("reviewed prompt", targetProcessID: 42, pasteboard: pasteboard,
                frontmostProcessID: { 42 }, accessibilityGranted: { true },
                waitForModifiers: { current = false }, sendPaste: { posts += 1; return true },
                validateTarget: { current })
            XCTFail("Stale field must be refused")
        } catch { XCTAssertTrue(error is TextInserter.InsertError) }
        XCTAssertEqual(posts, 0)
        XCTAssertEqual(pasteboard.string(forType: .string), "synthetic prior clipboard")
        XCTAssertEqual(pasteboard.changeCount, count)
    }

    func testLastMomentInvalidationRestoresPrivateClipboardAndNeverPosts() async {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("synthetic prior clipboard", forType: .string)
        var validations = 0
        var posts = 0
        do {
            try await TextInserter.insert("reviewed prompt", targetProcessID: 42, pasteboard: pasteboard,
                frontmostProcessID: { 42 }, accessibilityGranted: { true }, waitForModifiers: {},
                sendPaste: { posts += 1; return true }, validateTarget: { validations += 1; return validations < 3 })
            XCTFail("Last-moment change must be refused")
        } catch { XCTAssertTrue(error is TextInserter.InsertError) }
        XCTAssertEqual(posts, 0)
        XCTAssertEqual(pasteboard.string(forType: .string), "synthetic prior clipboard")
    }

    func testExplicitPasteUsesReviewedTextAndRestoresEveryClipboardRepresentation() async throws {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("synthetic prior clipboard", forType: .string)
        item.setData(Data([1, 2, 3]), forType: .init("com.voiceapp.synthetic"))
        pasteboard.writeObjects([item])
        var posted: [String?] = []
        try await TextInserter.insert("reviewed\n    prompt", targetProcessID: 42, pasteboard: pasteboard,
            frontmostProcessID: { 42 }, accessibilityGranted: { true }, waitForModifiers: {},
            sendPaste: { posted.append(pasteboard.string(forType: .string)); return true }, validateTarget: { true })
        XCTAssertEqual(posted, ["reviewed\n    prompt"])
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(pasteboard.string(forType: .string), "synthetic prior clipboard")
        XCTAssertEqual(pasteboard.data(forType: .init("com.voiceapp.synthetic")), Data([1, 2, 3]))
    }

    func testDeniedPermissionOrChangedAppWithValidatorLeavesClipboardUntouched() async {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("synthetic prior clipboard", forType: .string)
        let count = pasteboard.changeCount
        for permission in [false, true] {
            do {
                try await TextInserter.insert("reviewed prompt", targetProcessID: 42, pasteboard: pasteboard,
                    frontmostProcessID: { 99 }, accessibilityGranted: { permission }, waitForModifiers: {},
                    sendPaste: { XCTFail("Unexpected keystroke"); return true }, validateTarget: { true })
                XCTFail("Unsafe paste must be refused")
            } catch { XCTAssertTrue(error is TextInserter.InsertError) }
        }
        XCTAssertEqual(pasteboard.string(forType: .string), "synthetic prior clipboard")
        XCTAssertEqual(pasteboard.changeCount, count)
    }

    func testClipboardRacePreservesNewExternalContentsAndNeverPosts() async {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("synthetic prior clipboard", forType: .string)
        var validations = 0
        do {
            try await TextInserter.insert("reviewed prompt", targetProcessID: 42, pasteboard: pasteboard,
                frontmostProcessID: { 42 }, accessibilityGranted: { true }, waitForModifiers: {},
                sendPaste: { XCTFail("Clipboard race must not post a paste"); return true },
                validateTarget: {
                    validations += 1
                    if validations == 3 {
                        pasteboard.clearContents()
                        pasteboard.setString("synthetic external copy", forType: .string)
                    }
                    return true
                })
            XCTFail("A changed clipboard must be refused")
        } catch { XCTAssertEqual(error.localizedDescription, TextInserter.InsertError.clipboardChanged.localizedDescription) }
        XCTAssertEqual(pasteboard.string(forType: .string), "synthetic external copy")
    }
}
