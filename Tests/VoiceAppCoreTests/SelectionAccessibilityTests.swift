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

    func capture() throws -> SelectionSource {
        let access = SelectionAccessibility.Access(
            trusted: { self.trusted }, secureInput: { self.secureInput },
            frontmostApplication: { (self.pid, "Browser") },
            attribute: { _, name in
                switch name {
                case kAXFocusedUIElementAttribute: return self.focus
                case kAXRoleAttribute: return self.role as CFString
                case kAXSubroleAttribute: return self.subrole as CFString?
                case kAXSelectedTextAttribute: return self.text as CFString?
                default:
                    XCTFail("Unexpected attribute read: \(name)")
                    return nil
                }
            }
        )
        return try SelectionAccessibility.captureSelection(using: access)
    }
}
