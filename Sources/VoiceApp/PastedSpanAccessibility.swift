import AppKit
import ApplicationServices
import Carbon.HIToolbox
import VoiceAppCore

@MainActor
struct SpanAccessibilityAccess {
    enum Event { case textChanged, selectionChanged, invalidated }

    var trusted: () -> Bool
    var frontmostProcessID: () -> pid_t?
    var attribute: (AXUIElement, String) -> CFTypeRef?
    var parameter: (AXUIElement, String, CFTypeRef) -> CFTypeRef?
    var editable: (AXUIElement) -> Bool
    var watch: (pid_t, AXUIElement, @escaping (Event) -> Void) -> (() -> Void)?

    static var live: Self {
        Self(trusted: { AXIsProcessTrusted() && !IsSecureEventInputEnabled() },
            frontmostProcessID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            attribute: { element, name in
                guard AXUIElementSetMessagingTimeout(element, 0.1) == .success else { return nil }
                var result: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, name as CFString, &result)
                if name == kAXSubroleAttribute, status == .attributeUnsupported || status == .noValue {
                    return "" as CFString
                }
                guard status == .success else { return nil }
                return result
            }, parameter: { element, name, parameter in
                guard AXUIElementSetMessagingTimeout(element, 0.1) == .success else { return nil }
                var result: CFTypeRef?
                guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &result) == .success else { return nil }
                return result
            }, editable: { element in
                guard AXUIElementSetMessagingTimeout(element, 0.1) == .success else { return false }
                var settable = DarwinBoolean(false)
                return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
            }, watch: { processID, element, callback in
                guard let notifications = SpanAccessibilityNotifications(processID: processID, element: element, callback: callback) else { return nil }
                return { notifications.stop() }
            })
    }
}

/// Reads only a confirmed marker range. Missing or stale markers always end observation.
@MainActor
final class PastedSpanAccessibility: PastedSpanObserving {
    var invalidated: (() -> Void)?

    private struct Prepared {
        let processID: pid_t
        let element: AXUIElement
        let start: Int
        let length: Int
        let selectionLength: Int
        let expectedDocumentLength: Int
        let anchor: AXTextMarker
    }

    private struct Verified {
        let prepared: Prepared
        let markers: AXTextMarkerRange
        let documentLength: Int
    }

    private let access: SpanAccessibilityAccess
    private let uptime: () -> TimeInterval
    private var deadline: TimeInterval?
    private var prepared: Prepared?
    private var verified: Verified?
    private var cancelNotifications: (() -> Void)?
    private var changed = false

    init(access: SpanAccessibilityAccess? = nil,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.access = access ?? .live
        self.uptime = uptime
    }

    deinit { cancelNotifications?() }

    func prepare(processID: Int32, utf16Length: Int) -> Bool {
        stop()
        deadline = uptime() + CorrectionLearning.observationSeconds
        guard processID > 0, utf16Length > 0, utf16Length <= CorrectionLearning.maximumSpanUTF16Length,
              access.trusted(), access.frontmostProcessID() == processID,
              let element = focusedElement(processID), safeField(element),
              let selection = selection(element), selection.location >= 0,
              let before = documentLength(element), selection.location <= before,
              selection.length >= 0, selection.length <= before - selection.location,
              before - selection.length <= Int.max - utf16Length,
              let anchor = marker(element, at: selection.location), valid(anchor, in: element),
              index(anchor, in: element) == selection.location else { stop(); return false }
        let prepared = Prepared(processID: processID, element: element,
            start: selection.location, length: utf16Length,
            selectionLength: selection.length, expectedDocumentLength: before - selection.length + utf16Length, anchor: anchor)
        self.prepared = prepared
        cancelNotifications = access.watch(processID, element) { [weak self] event in
            guard let self else { return }
            switch event {
            case .textChanged: self.changed = true
            case .selectionChanged:
                if self.verified != nil, !self.contextIsSafe() { self.invalidate() }
            case .invalidated: self.invalidate()
            }
        }
        guard cancelNotifications != nil else { stop(); return false }
        return true
    }

    func preparedTargetIsCurrent() -> Bool {
        guard let prepared, !changed,
              selection(prepared.element) == NSRange(location: prepared.start, length: prepared.selectionLength)
        else { return false }
        return contextIsSafe()
    }

    func confirmPaste(_ text: String) -> Bool {
        guard changed, let prepared, text.utf16.count == prepared.length,
              contextIsSafe(), valid(prepared.anchor, in: prepared.element),
              index(prepared.anchor, in: prepared.element) == prepared.start,
              selection(prepared.element) == NSRange(location: prepared.start + prepared.length, length: 0),
              let end = marker(prepared.element, at: prepared.start + prepared.length),
              valid(end, in: prepared.element), index(end, in: prepared.element) == prepared.start + prepared.length,
              let documentLength = documentLength(prepared.element),
              documentLength == prepared.expectedDocumentLength else { return false }
        let markers = AXTextMarkerRangeCreate(nil, prepared.anchor, end)
        verified = Verified(prepared: prepared, markers: markers, documentLength: documentLength)
        guard let range = safeRange(), read(range: range) == text else { verified = nil; return false }
        changed = false
        return true
    }

    func poll() -> PastedSpanSample {
        guard verified != nil, contextIsSafe() else { return .unavailable }
        guard changed else { return .unchanged }
        guard let range = safeRange() else { return .unavailable }
        changed = false
        guard let text = read(range: range), safeRange() == range else { return .unavailable }
        return .text(text)
    }

    func stop() {
        cancelNotifications?()
        cancelNotifications = nil
        prepared = nil
        verified = nil
        changed = false
        deadline = nil
    }

    private func invalidate() {
        stop()
        invalidated?()
    }

    private func contextIsSafe() -> Bool {
        guard let prepared, withinWindow, access.trusted(), access.frontmostProcessID() == prepared.processID,
              let focused = focusedElement(prepared.processID), CFEqual(focused, prepared.element),
              safeField(focused) else { return false }
        guard let verified else { return true }
        let startMarker = AXTextMarkerRangeCopyStartMarker(verified.markers)
        let endMarker = AXTextMarkerRangeCopyEndMarker(verified.markers)
        guard let start = index(startMarker, in: focused), let end = index(endMarker, in: focused),
              let selection = selection(focused), selection.location >= start, selection.length >= 0,
              selection.location <= end, selection.length <= end - selection.location else { return false }
        return true
    }

    private func safeRange() -> NSRange? {
        guard let verified, contextIsSafe() else { return nil }
        let element = verified.prepared.element
        let startMarker = AXTextMarkerRangeCopyStartMarker(verified.markers)
        let endMarker = AXTextMarkerRangeCopyEndMarker(verified.markers)
        guard valid(startMarker, in: element), valid(endMarker, in: element),
              let start = index(startMarker, in: element), let end = index(endMarker, in: element),
              start == verified.prepared.start, end > start,
              end - start <= CorrectionLearning.maximumSpanUTF16Length,
              let length = access.parameter(element, kAXLengthForTextMarkerRangeParameterizedAttribute, verified.markers) as? NSNumber,
              length.intValue == end - start, let documentLength = documentLength(element), end <= documentLength,
              documentLength - verified.documentLength == end - start - verified.prepared.length,
              withinWindow else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func read(range: NSRange) -> String? {
        guard let verified, withinWindow, contextIsSafe(),
              let focused = focusedElement(verified.prepared.processID), CFEqual(focused, verified.prepared.element),
              access.trusted(), access.frontmostProcessID() == verified.prepared.processID, withinWindow,
              let text = access.parameter(verified.prepared.element, kAXStringForTextMarkerRangeParameterizedAttribute, verified.markers) as? String,
              text.utf16.count == range.length, withinWindow else { return nil }
        return text
    }

    private var withinWindow: Bool { deadline.map { uptime() < $0 } ?? false }

    private func focusedElement(_ processID: pid_t) -> AXUIElement? {
        guard let result = access.attribute(AXUIElementCreateApplication(processID), kAXFocusedUIElementAttribute),
              CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private func safeField(_ element: AXUIElement) -> Bool {
        let role = access.attribute(element, kAXRoleAttribute) as? String
        guard let subrole = access.attribute(element, kAXSubroleAttribute) as? String else { return false }
        return (role == kAXTextFieldRole || role == kAXTextAreaRole)
            && subrole != kAXSecureTextFieldSubrole && access.editable(element)
    }

    private func selection(_ element: AXUIElement) -> NSRange? {
        guard let raw = access.attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func documentLength(_ element: AXUIElement) -> Int? {
        guard let count = access.attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber,
              count.intValue >= 0 else { return nil }
        return count.intValue
    }

    private func marker(_ element: AXUIElement, at index: Int) -> AXTextMarker? {
        guard let result = access.parameter(element, kAXTextMarkerForIndexParameterizedAttribute, NSNumber(value: index)),
              CFGetTypeID(result) == AXTextMarkerGetTypeID() else { return nil }
        return (result as! AXTextMarker)
    }

    private func valid(_ marker: AXTextMarker, in element: AXUIElement) -> Bool {
        (access.parameter(element, kAXTextMarkerIsValidParameterizedAttribute, marker) as? NSNumber)?.boolValue == true
    }

    private func index(_ marker: AXTextMarker, in element: AXUIElement) -> Int? {
        (access.parameter(element, kAXIndexForTextMarkerParameterizedAttribute, marker) as? NSNumber)?.intValue
    }
}

@MainActor
private final class SpanAccessibilityNotifications {
    private var observer: AXObserver?
    private var registrations: [(AXUIElement, String)] = []
    private var workspaceObserver: NSObjectProtocol?
    private let callback: (SpanAccessibilityAccess.Event) -> Void

    init?(processID: pid_t, element: AXUIElement, callback: @escaping (SpanAccessibilityAccess.Event) -> Void) {
        self.callback = callback
        let result = AXObserverCreate(processID, { _, _, notification, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<SpanAccessibilityNotifications>.fromOpaque(context).takeUnretainedValue()
                switch notification as String {
                case kAXValueChangedNotification: owner.callback(.textChanged)
                case kAXSelectedTextChangedNotification: owner.callback(.selectionChanged)
                default: owner.callback(.invalidated)
                }
            }
        }, &observer)
        guard result == .success, let observer else { return nil }
        registrations = [(AXUIElementCreateApplication(processID), kAXFocusedUIElementChangedNotification),
                         (element, kAXValueChangedNotification), (element, kAXSelectedTextChangedNotification),
                         (element, kAXUIElementDestroyedNotification)]
        for (target, notification) in registrations {
            guard AXUIElementSetMessagingTimeout(target, 0.1) == .success,
                  AXObserverAddNotification(observer, target, notification as CFString,
                Unmanaged.passUnretained(self).toOpaque()) == .success else { stop(); return nil }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.callback(.invalidated) } }
    }

    func stop() {
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        workspaceObserver = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            for (target, notification) in registrations {
                AXObserverRemoveNotification(observer, target, notification as CFString)
            }
        }
        registrations = []
        observer = nil
    }
}
