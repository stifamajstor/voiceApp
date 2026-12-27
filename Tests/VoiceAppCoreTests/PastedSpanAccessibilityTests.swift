import AppKit
import ApplicationServices
import XCTest
@testable import VoiceApp
@testable import VoiceAppCore

@MainActor
final class PastedSpanAccessibilityTests: XCTestCase {
    func testUnrelatedChangeAndWrongDocumentLengthCannotAuthorizeARead() {
        let fixture = SpanAccessibilityFixture()
        let observer = PastedSpanAccessibility(access: fixture.access)
        defer { observer.stop() }
        XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
        fixture.selected.location += fixture.paste.utf16.count
        fixture.event?(.textChanged)
        XCTAssertFalse(observer.confirmPaste(fixture.paste))
        XCTAssertTrue(fixture.reads.isEmpty)
    }

    func testFieldSwitchDuringFinalSelectionCheckDoesNotReadTheOldField() {
        let fixture = SpanAccessibilityFixture()
        let observer = verifiedObserver(fixture)
        defer { observer.stop() }
        var selections = 0
        fixture.metadataRead = { name in
            guard name == kAXSelectedTextRangeAttribute else { return }
            selections += 1
            if selections == 3 { fixture.focused = AXUIElementCreateApplication(789) }
        }
        fixture.event?(.textChanged)
        XCTAssertEqual(observer.poll(), .unavailable)
        XCTAssertEqual(fixture.reads.count, 1)
    }

    func testPreparedPasteRequiresTheSameFieldAndSelectionAtDispatch() {
        let fixture = SpanAccessibilityFixture()
        let observer = PastedSpanAccessibility(access: fixture.access)
        defer { observer.stop() }
        XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
        XCTAssertTrue(observer.preparedTargetIsCurrent())
        fixture.selected.location += 1
        XCTAssertFalse(observer.preparedTargetIsCurrent())
        fixture.selected.location -= 1
        fixture.focused = AXUIElementCreateApplication(789)
        XCTAssertFalse(observer.preparedTargetIsCurrent())
        XCTAssertTrue(fixture.reads.isEmpty)
    }

    func testMovingCaretOverUnrelatedTextIsNotProofOfPaste() {
        let fixture = SpanAccessibilityFixture()
        let observer = PastedSpanAccessibility(access: fixture.access)
        defer { observer.stop() }
        XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
        fixture.selected.location += fixture.paste.utf16.count
        XCTAssertFalse(observer.confirmPaste(fixture.paste))
        XCTAssertTrue(fixture.reads.isEmpty)
    }

    func testLostFocusStopsEvenIfNoEditEventArrives() {
        let fixture = SpanAccessibilityFixture()
        let observer = verifiedObserver(fixture)
        defer { observer.stop() }
        fixture.focused = AXUIElementCreateApplication(789)
        XCTAssertEqual(observer.poll(), .unavailable)
        XCTAssertEqual(fixture.reads.count, 1)
    }

    func testReadsOnlyVerifiedPasteBetweenCanariesAndSupportsTrackedLengthChanges() throws {
        let fixture = SpanAccessibilityFixture()
        let observer = PastedSpanAccessibility(access: fixture.access)
        defer { observer.stop() }
        XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
        XCTAssertTrue(fixture.reads.isEmpty)
        fixture.landPaste()
        XCTAssertTrue(observer.confirmPaste(fixture.paste))
        fixture.editPaste("Use MacBook today")
        XCTAssertEqual(observer.poll(), .text("Use MacBook today"))
        XCTAssertEqual(fixture.reads.map(\.location), [fixture.prefix.utf16.count, fixture.prefix.utf16.count])
        XCTAssertEqual(fixture.reads.map(\.length), [fixture.paste.utf16.count, "Use MacBook today".utf16.count])
        XCTAssertFalse(fixture.attributes.contains(kAXValueAttribute))
        XCTAssertFalse(fixture.attributes.contains(kAXSelectedTextAttribute))
        let reads = fixture.reads.count
        XCTAssertEqual(observer.poll(), .unchanged)
        XCTAssertEqual(fixture.reads.count, reads)
    }

    func testSecureInaccessibleAndUntrackedFieldsAreSkippedWithoutTextRead() {
        for scenario in 0..<4 {
            let fixture = SpanAccessibilityFixture()
            switch scenario {
            case 0: fixture.subrole = kAXSecureTextFieldSubrole
            case 1: fixture.trusted = false
            case 2: fixture.supportsMarkers = false
            default: fixture.editable = false
            }
            let observer = PastedSpanAccessibility(access: fixture.access)
            XCTAssertFalse(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
            XCTAssertTrue(fixture.reads.isEmpty)
            XCTAssertNil(fixture.event)
        }
    }

    func testFocusPermissionSecureStateAndRangeLossStopBeforeAnyFurtherRead() {
        for scenario in 0..<6 {
            let fixture = SpanAccessibilityFixture()
            let observer = verifiedObserver(fixture)
            defer { observer.stop() }
            let reads = fixture.reads.count
            switch scenario {
            case 0: fixture.frontmost = 456
            case 1: fixture.trusted = false
            case 2: fixture.subrole = kAXSecureTextFieldSubrole
            case 3: fixture.markersValid = false
            case 4: fixture.focused = AXUIElementCreateApplication(789)
            default: fixture.selected = CFRange(location: 0, length: 0)
            }
            fixture.event?(.textChanged)
            XCTAssertEqual(observer.poll(), .unavailable)
            XCTAssertEqual(fixture.reads.count, reads)
        }
    }

    func testStaleEndMarkerAndUnrelatedDocumentEditsDoNotReadCanary() {
        for change in ["prefix", "suffix", "stale end"] {
            let fixture = SpanAccessibilityFixture()
            let observer = verifiedObserver(fixture)
            defer { observer.stop() }
            let reads = fixture.reads.count
            switch change {
            case "prefix": fixture.document = "X" + fixture.document
            case "suffix": fixture.document += "X"
            default: fixture.document = fixture.prefix + "Use Ma today" + fixture.suffix
            }
            fixture.event?(.textChanged)
            XCTAssertEqual(observer.poll(), .unavailable)
            XCTAssertEqual(fixture.reads.count, reads)
        }
    }

    func testFocusNotificationUnregistersImmediatelyAndReleasesRange() {
        let fixture = SpanAccessibilityFixture()
        let observer = verifiedObserver(fixture)
        var invalidations = 0
        observer.invalidated = { invalidations += 1 }
        fixture.event?(.invalidated)
        XCTAssertEqual(invalidations, 1)
        XCTAssertEqual(fixture.cancellations, 1)
        XCTAssertNil(fixture.event)
        XCTAssertEqual(observer.poll(), .unavailable)
    }

    func testPasteMustLandAtExpectedSelectionAndMatchExactText() {
        for wrongSelection in [true, false] {
            let fixture = SpanAccessibilityFixture()
            let observer = PastedSpanAccessibility(access: fixture.access)
            defer { observer.stop() }
            XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
            fixture.landPaste()
            if wrongSelection { fixture.selected.location += 1 }
            else { fixture.document = fixture.prefix + "Use XYZ today" + fixture.suffix }
            XCTAssertFalse(observer.confirmPaste(fixture.paste))
            if wrongSelection { XCTAssertTrue(fixture.reads.isEmpty) }
            XCTAssertEqual(observer.poll(), .unavailable)
        }
    }

    func testExpiredWindowAndSlowMetadataCannotIssueAnotherTextRead() {
        for slowMetadata in [false, true] {
            let fixture = SpanAccessibilityFixture()
            var clock: TimeInterval = 0
            let observer = PastedSpanAccessibility(access: fixture.access, uptime: { clock })
            defer { observer.stop() }
            XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
            fixture.landPaste()
            XCTAssertTrue(observer.confirmPaste(fixture.paste))
            let reads = fixture.reads.count
            if slowMetadata {
                fixture.metadataRead = { name in if name == kAXNumberOfCharactersAttribute { clock = 10 } }
            } else { clock = 10 }
            fixture.event?(.textChanged)
            XCTAssertEqual(observer.poll(), .unavailable)
            XCTAssertEqual(fixture.reads.count, reads)
        }
    }

    func testFocusPermissionAndSecureChangesDuringMetadataRejectThePendingRead() {
        for scenario in 0..<3 {
            let fixture = SpanAccessibilityFixture()
            let observer = verifiedObserver(fixture)
            defer { observer.stop() }
            let reads = fixture.reads.count
            fixture.metadataRead = { [weak fixture] name in
                guard name == kAXNumberOfCharactersAttribute, let fixture else { return }
                switch scenario {
                case 0: fixture.frontmost = 456
                case 1: fixture.trusted = false
                default: fixture.subrole = kAXSecureTextFieldSubrole
                }
            }
            fixture.event?(.textChanged)
            XCTAssertEqual(observer.poll(), .unavailable)
            XCTAssertEqual(fixture.reads.count, reads)
        }
    }

    func testSlowContextRecheckCannotReadAfterDeadline() {
        let fixture = SpanAccessibilityFixture()
        var clock: TimeInterval = 0
        let observer = PastedSpanAccessibility(access: fixture.access, uptime: { clock })
        defer { observer.stop() }
        XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
        fixture.landPaste()
        XCTAssertTrue(observer.confirmPaste(fixture.paste))
        let reads = fixture.reads.count
        var selections = 0
        fixture.metadataRead = { name in
            guard name == kAXSelectedTextRangeAttribute else { return }
            selections += 1
            if selections == 2 { clock = 10 }
        }
        fixture.event?(.textChanged)
        XCTAssertEqual(observer.poll(), .unavailable)
        XCTAssertEqual(fixture.reads.count, reads)
    }

    private func verifiedObserver(_ fixture: SpanAccessibilityFixture) -> PastedSpanAccessibility {
        let observer = PastedSpanAccessibility(access: fixture.access)
        XCTAssertTrue(observer.prepare(processID: 123, utf16Length: fixture.paste.utf16.count))
        fixture.landPaste()
        XCTAssertTrue(observer.confirmPaste(fixture.paste))
        return observer
    }
}

@MainActor
private final class SpanAccessibilityFixture {
    let prefix = "PRIVATE PREFIX: "
    let suffix = " :PRIVATE SUFFIX"
    let paste = "Use Meg today"
    var document: String
    var selected: CFRange
    var focused = AXUIElementCreateApplication(9876)
    var trusted = true
    var frontmost: pid_t = 123
    var editable = true
    var subrole = ""
    var markersValid = true
    var supportsMarkers = true
    var reads: [CFRange] = []
    var attributes: [String] = []
    var event: ((SpanAccessibilityAccess.Event) -> Void)?
    var cancellations = 0
    var metadataRead: ((String) -> Void)?
    private var positions: [UInt8: Int] = [:]

    init() {
        document = prefix + suffix
        selected = CFRange(location: prefix.utf16.count, length: 0)
    }

    func landPaste() {
        document = prefix + paste + suffix
        selected = CFRange(location: prefix.utf16.count + paste.utf16.count, length: 0)
        event?(.textChanged)
    }

    func editPaste(_ replacement: String) {
        document = prefix + replacement + suffix
        positions[2] = prefix.utf16.count + replacement.utf16.count
        selected = CFRange(location: positions[2]!, length: 0)
        event?(.textChanged)
    }

    var access: SpanAccessibilityAccess {
        SpanAccessibilityAccess(trusted: { self.trusted }, frontmostProcessID: { self.frontmost },
            attribute: { _, name in
                self.attributes.append(name)
                self.metadataRead?(name)
                switch name {
                case kAXFocusedUIElementAttribute: return self.focused
                case kAXRoleAttribute: return kAXTextAreaRole as CFString
                case kAXSubroleAttribute: return self.subrole as CFString
                case kAXSelectedTextRangeAttribute:
                    var selection = self.selected
                    return AXValueCreate(.cfRange, &selection)
                case kAXNumberOfCharactersAttribute: return NSNumber(value: self.document.utf16.count)
                default:
                    XCTFail("Unexpected attribute read: \(name)")
                    return nil
                }
            }, parameter: { _, name, value in
                switch name {
                case kAXTextMarkerForIndexParameterizedAttribute:
                    guard self.supportsMarkers else { return nil }
                    var byte = UInt8(self.positions.count + 1)
                    self.positions[byte] = (value as! NSNumber).intValue
                    return AXTextMarkerCreate(nil, &byte, 1)
                case kAXTextMarkerIsValidParameterizedAttribute:
                    return NSNumber(value: self.markersValid)
                case kAXIndexForTextMarkerParameterizedAttribute:
                    return NSNumber(value: self.position(value as! AXTextMarker))
                case kAXLengthForTextMarkerRangeParameterizedAttribute:
                    return NSNumber(value: self.range(value as! AXTextMarkerRange).length)
                case kAXStringForTextMarkerRangeParameterizedAttribute:
                    let range = self.range(value as! AXTextMarkerRange)
                    self.reads.append(range)
                    return (self.document as NSString).substring(with: NSRange(location: range.location, length: range.length)) as CFString
                default:
                    XCTFail("Unexpected parameterized read: \(name)")
                    return nil
                }
            }, editable: { _ in self.editable }, watch: { _, _, callback in
                self.event = callback
                return { self.cancellations += 1; self.event = nil }
            })
    }

    private func position(_ marker: AXTextMarker) -> Int { positions[AXTextMarkerGetBytePtr(marker).pointee]! }

    private func range(_ markers: AXTextMarkerRange) -> CFRange {
        let start = position(AXTextMarkerRangeCopyStartMarker(markers))
        let end = position(AXTextMarkerRangeCopyEndMarker(markers))
        return CFRange(location: start, length: end - start)
    }
}
