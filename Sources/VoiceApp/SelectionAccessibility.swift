import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum SelectionAccessError: LocalizedError {
    case permission, secureInput, unavailable, noSelection, tooLarge, sourceDestination, selectedDestination, unobservable, stale

    var errorDescription: String? {
        switch self {
        case .permission: return "Accessibility permission is required to read an explicit selection."
        case .secureInput: return "Selection capture is unavailable in secure input."
        case .unavailable: return "This app does not expose a readable text selection."
        case .noSelection: return "No text is selected. Select text, or explicitly continue with voice only."
        case .tooLarge: return "The selection is too large. Select at most 64,000 UTF-16 units."
        case .sourceDestination: return "Choose a different field. VoiceApp will not paste over the selection source."
        case .selectedDestination: return "Choose an empty caret in the destination, without selecting text."
        case .unobservable: return "This field cannot report changes reliably. Choose a destination in another editor."
        case .stale: return "The destination changed. Focus the intended field and choose the destination again."
        }
    }
}

struct SelectionField: Equatable {
    enum Identity {
        case accessibility(AXUIElement)
        case synthetic(UUID)
    }

    let processID: pid_t
    let appName: String
    let identity: Identity

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.processID == rhs.processID else { return false }
        switch (lhs.identity, rhs.identity) {
        case (.accessibility(let a), .accessibility(let b)): return CFEqual(a, b)
        case (.synthetic(let a), .synthetic(let b)): return a == b
        default: return false
        }
    }
}

struct SelectionSource {
    let text: String
    let field: SelectionField
}

@MainActor
final class SelectionDestination {
    let field: SelectionField
    let range: CFRange
    private let validate: () -> Bool
    private let stopObserving: () -> Void
    private var canceled = false

    init(field: SelectionField, range: CFRange, validate: @escaping () -> Bool,
         stopObserving: @escaping () -> Void = {}) {
        self.field = field
        self.range = range
        self.validate = validate
        self.stopObserving = stopObserving
    }

    var isCurrent: Bool { !canceled && validate() }

    func cancel() {
        guard !canceled else { return }
        canceled = true
        stopObserving()
    }
}

@MainActor
enum SelectionAccessibility {
    private static let editorRoles = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole]

    @MainActor
    struct Access {
        var trusted: () -> Bool = { AXIsProcessTrusted() }
        var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
        var frontmostApplication: () -> (pid: pid_t, name: String)? = {
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return (app.processIdentifier, app.localizedName ?? "Selected app")
        }
        var attribute: (AXUIElement, String) throws -> CFTypeRef? = { element, name in
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
            case .success: return value
            case .attributeUnsupported, .noValue: return nil
            default: throw SelectionAccessError.unavailable
            }
        }
    }

    /// The only selected-text read in the app. Called exclusively by the selection shortcut.
    static func captureSelection() throws -> SelectionSource {
        try captureSelection(using: Access())
    }

    static func captureSelection(using access: Access) throws -> SelectionSource {
        let source = try focusedField(using: access)
        guard let text = try access.attribute(source.element, kAXSelectedTextAttribute) as? String else {
            throw SelectionAccessError.unavailable
        }
        guard !text.isEmpty else { throw SelectionAccessError.noSelection }
        guard text.utf16.count <= 64_000 else { throw SelectionAccessError.tooLarge }
        return SelectionSource(text: text, field: source.field)
    }

    static func chooseDestination(excluding source: SelectionField?) throws -> SelectionDestination {
        let (field, element, application) = try focusedField()
        guard source != field else { throw SelectionAccessError.sourceDestination }
        guard let range = selectedRange(element), range.location >= 0, range.length == 0 else {
            throw SelectionAccessError.selectedDestination
        }
        let observation = try DestinationObservation(processID: field.processID,
                                                     element: element, application: application)
        return SelectionDestination(field: field, range: range, validate: {
            guard observation.isValid, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
                  let (current, currentElement, _) = try? focusedField(), current == field,
                  let currentRange = selectedRange(currentElement) else { return false }
            return currentRange.location == range.location && currentRange.length == 0
        }, stopObserving: { observation.stop() })
    }

    private static func focusedField() throws -> (SelectionField, AXUIElement, AXUIElement) {
        let focus = try focusedField(using: Access())
        return (focus.field, focus.element, focus.application)
    }

    private static func focusedField(using access: Access) throws -> Focus {
        let focus = try focusedElement(using: access)
        guard editorRoles.contains(focus.role) else { throw SelectionAccessError.unavailable }
        guard !FocusPrivacy.isSecure(focus.element) else { throw SelectionAccessError.secureInput }
        return focus
    }

    private struct Focus {
        let field: SelectionField
        let element: AXUIElement
        let application: AXUIElement
        let role: String
    }

    private static func focusedElement(using access: Access) throws -> Focus {
        guard access.trusted() else { throw SelectionAccessError.permission }
        guard !access.secureInput() else { throw SelectionAccessError.secureInput }
        guard let app = access.frontmostApplication(),
              app.pid != ProcessInfo.processInfo.processIdentifier else {
            throw SelectionAccessError.unavailable
        }
        let application = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        guard let focused = try access.attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            throw SelectionAccessError.unavailable
        }
        let element = focused as! AXUIElement
        guard let role = try access.attribute(element, kAXRoleAttribute) as? String else {
            throw SelectionAccessError.unavailable
        }
        let field = SelectionField(processID: app.pid, appName: app.name, identity: .accessibility(element))
        return Focus(field: field, element: element, application: application, role: role)
    }

    private static func selectedRange(_ element: AXUIElement) -> CFRange? {
        guard let value = FocusPrivacy.attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }
}

/// A changed value, selection, focused field or foreground app invalidates the chosen destination.
/// No document value is read. Unsupported notifications fail closed.
@MainActor
private final class DestinationObservation {
    private(set) var isValid = true
    private var observer: AXObserver?
    private var workspaceObserver: NSObjectProtocol?
    private var registrations: [(AXUIElement, CFString)] = []

    init(processID: pid_t, element: AXUIElement, application: AXUIElement) throws {
        var observer: AXObserver?
        let result = AXObserverCreate(processID, { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<DestinationObservation>.fromOpaque(context).takeUnretainedValue().isValid = false
            }
        }, &observer)
        guard result == .success, let observer else { throw SelectionAccessError.unobservable }
        self.observer = observer
        let context = Unmanaged.passUnretained(self).toOpaque()
        for (target, name) in [(element, kAXValueChangedNotification),
                                (element, kAXSelectedTextChangedNotification),
                                (application, kAXFocusedUIElementChangedNotification)] {
            let notification = name as CFString
            guard AXObserverAddNotification(observer, target, notification, context) == .success else {
                stop()
                throw SelectionAccessError.unobservable
            }
            registrations.append((target, notification))
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isValid = false }
        }
    }

    func stop() {
        isValid = false
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        if let observer {
            for (element, name) in registrations { AXObserverRemoveNotification(observer, element, name) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        registrations = []
        observer = nil
    }
}
