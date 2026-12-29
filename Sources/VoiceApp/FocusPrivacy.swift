import AppKit
import ApplicationServices

@MainActor
enum FocusPrivacy {
    static func isSecure(_ element: AXUIElement) -> Bool {
        guard let subrole = attribute(element, kAXSubroleAttribute) as? String else {
            // Text areas often omit a subrole. Secure event input remains an independent guard.
            return (attribute(element, kAXRoleAttribute) as? String) != kAXTextAreaRole
        }
        return subrole == kAXSecureTextFieldSubrole
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func intendedScreen() -> NSRect {
        // Prefer the focused window's display without reading any document content.
        if AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication {
            let application = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 0.15)
            if let window = elementAttribute(application, kAXFocusedWindowAttribute),
               let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
               let size = attribute(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() {
                var point = CGPoint.zero
                var dimensions = CGSize.zero
                if AXValueGetValue(position as! AXValue, .cgPoint, &point),
                   AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
                   let primary = NSScreen.screens.first {
                    let rect = NSRect(x: point.x, y: primary.frame.maxY - point.y - dimensions.height,
                                      width: dimensions.width, height: dimensions.height)
                    if let screen = NSScreen.screens.max(by: {
                        intersectionArea(rect, $0.frame) < intersectionArea(rect, $1.frame)
                    }), intersectionArea(rect, screen.frame) > 0 { return screen.visibleFrame }
                }
            }
        }
        return NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
    }

    private static func intersectionArea(_ lhs: NSRect, _ rhs: NSRect) -> CGFloat {
        let rect = lhs.intersection(rhs)
        return rect.isNull ? 0 : rect.width * rect.height
    }
}
