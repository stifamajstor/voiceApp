import ApplicationServices
import XCTest
@testable import VoiceApp

@MainActor
final class SelectionAccessibilityTests: XCTestCase {
    func testFocusedWebAreaReturnsOnlyItsVerbatimSelection() throws {
        let fixture = SelectionFixture()
        fixture.text = "\tselected 🐦\n"
        let source = try fixture.capture()
        XCTAssertEqual(source.text, "\tselected 🐦\n")
        XCTAssertEqual(source.field, SelectionField(processID: 123, appName: "Browser",
                                                    identity: .accessibility(fixture.focus)))
    }

    func testWebAreaResolvesOnlyItsSelectedMarkerRange() throws {
        let fixture = SelectionFixture()
        fixture.markerEnd = 8
        fixture.markerText = "snippet"
        XCTAssertEqual(try fixture.capture().text, "snippet")
        fixture.markerEnd = nil
        fixture.assertFailure(.unavailable)
    }

    func testEmptySelectionDoesNotReuseMarkersOrPreviousText() throws {
        let fixture = SelectionFixture()
        fixture.text = "first"
        fixture.markerEnd = 8
        fixture.markerText = "old"
        XCTAssertEqual(try fixture.capture().text, "first")
        fixture.text = ""
        fixture.assertFailure(.noSelection)
        XCTAssertEqual(fixture.markerReads, 0)
    }

    func testRejectsSecureOrUntrustedFocusBeforeReadingAnySelection() {
        for role in ["AXWebArea", kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole] {
            let fixture = SelectionFixture()
            fixture.role = role
            fixture.subrole = kAXSecureTextFieldSubrole
            fixture.assertFailure(.secureInput)
            XCTAssertEqual(fixture.selectionReads, 0)
        }
        let fixture = SelectionFixture()
        fixture.secureInput = true
        fixture.assertFailure(.secureInput)
        fixture.secureInput = false
        fixture.trusted = false
        fixture.assertFailure(.permission)
        XCTAssertEqual(fixture.selectionReads, 0)
    }

    func testUnknownFieldSubroleOrUnrelatedFocusCannotUseWebSelection() {
        let fixture = SelectionFixture()
        fixture.text = "private"
        for role in [kAXTextFieldRole, kAXComboBoxRole] {
            fixture.role = role
            fixture.assertFailure(.secureInput)
        }
        for role in [kAXButtonRole, kAXStaticTextRole] {
            fixture.role = role
            fixture.assertFailure(.unavailable)
        }
        XCTAssertEqual(fixture.selectionReads, 0)
    }

    func testEditorStillRequiresDirectSelection() throws {
        let fixture = SelectionFixture()
        fixture.role = kAXTextAreaRole
        fixture.text = "code"
        XCTAssertEqual(try fixture.capture().text, "code")
        fixture.text = nil
        fixture.markerEnd = 5
        fixture.markerText = "code"
        fixture.assertFailure(.unavailable)
        XCTAssertEqual(fixture.markerReads, 0)
    }

    func testRejectsChangedFocusOrSecureInputDuringCapture() {
        let fixture = SelectionFixture()
        fixture.text = "old"
        fixture.onRead = { [unowned fixture] in fixture.focus = AXUIElementCreateApplication(9877) }
        fixture.assertFailure(.unavailable)
        fixture.onRead = { [unowned fixture] in fixture.pid += 1 }
        fixture.assertFailure(.unavailable)
        fixture.onRead = { [unowned fixture] in fixture.secureInput = true }
        fixture.assertFailure(.secureInput)
    }

    func testRejectsChangedMarkerSelection() {
        let fixture = SelectionFixture()
        fixture.markerEnd = 8
        fixture.markerText = "snippet"
        fixture.onRead = { [unowned fixture] in fixture.markerEnd = 9 }
        fixture.assertFailure(.unavailable)
    }

    func testSecureInputStartingDuringMarkerLookupPreventsTextRead() {
        let fixture = SelectionFixture()
        fixture.markerEnd = 8
        fixture.onMarkerLookup = { [unowned fixture] in fixture.secureInput = true }
        fixture.onRead = { XCTFail("Read text after secure input started") }
        fixture.assertFailure(.secureInput)
    }

    func testSizeLimitUsesUTF16ForDirectAndMarkerSelections() throws {
        let fixture = SelectionFixture()
        let limit = String(repeating: "🐦", count: 32_000)
        fixture.text = limit
        XCTAssertEqual(try fixture.capture().text, limit)
        fixture.text = limit + "a"
        fixture.assertFailure(.tooLarge)
        fixture.text = nil
        fixture.markerEnd = 8
        fixture.markerText = limit + "a"
        fixture.assertFailure(.tooLarge)
    }
}

@MainActor
private final class SelectionFixture {
    var trusted = true
    var secureInput = false
    var pid: pid_t = 123
    var focus = AXUIElementCreateApplication(9876)
    var role = "AXWebArea"
    var subrole: String?
    var text: String?
    var markerEnd: UInt8?
    var markerText: String?
    private var selectedRange: AXTextMarkerRange?
    var selectionReads = 0
    var markerReads = 0
    var onMarkerLookup: (() -> Void)?
    var onRead: (() -> Void)?

    func assertFailure(_ expected: SelectionAccessError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try capture(), file: file, line: line) {
            XCTAssertEqual($0 as? SelectionAccessError, expected, file: file, line: line)
        }
    }

    func capture() throws -> SelectionSource {
        let access = SelectionAccessibility.Access(
            trusted: { self.trusted }, secureInput: { self.secureInput },
            frontmostApplication: { (self.pid, "Browser") },
            attribute: { element, name in
                if name == kAXFocusedUIElementAttribute { return self.focus }
                XCTAssertTrue(CFEqual(element, self.focus))
                switch name {
                case kAXRoleAttribute: return self.role as CFString
                case kAXSubroleAttribute: return self.subrole as CFString?
                case kAXSelectedTextAttribute:
                    self.selectionReads += 1
                    if self.text != nil { self.onRead?() }
                    return self.text as CFString?
                case kAXSelectedTextMarkerRangeAttribute:
                    self.selectionReads += 1
                    self.markerReads += 1
                    guard var end = self.markerEnd else { return nil }
                    var start: UInt8 = 1
                    self.selectedRange = AXTextMarkerRangeCreateWithBytes(nil, &start, 1, &end, 1)
                    self.onMarkerLookup?()
                    return self.selectedRange
                default:
                    XCTFail("Unexpected attribute read: \(name)")
                    return nil
                }
            },
            parameter: { element, name, value in
                XCTAssertTrue(CFEqual(element, self.focus))
                XCTAssertEqual(name, kAXStringForTextMarkerRangeParameterizedAttribute)
                XCTAssertTrue(value === self.selectedRange)
                self.onRead?()
                return self.markerText as CFString?
            }
        )
        return try SelectionAccessibility.captureSelection(using: access)
    }
}
