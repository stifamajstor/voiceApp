import AppKit

/// Mouse actions work, but neither displaying nor clicking this panel can take keyboard focus.
final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .none
    }
}

enum HUDPosition: String, CaseIterable, Identifiable {
    case bottom, top, bottomLeading, bottomTrailing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottom: return "Bottom center"
        case .top: return "Top center"
        case .bottomLeading: return "Bottom left"
        case .bottomTrailing: return "Bottom right"
        }
    }

    func frame(size: NSSize, in screen: NSRect) -> NSRect {
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        let inset = min(24, max(0, (screen.width - width) / 2))
        let x: CGFloat
        switch self {
        case .bottom, .top: x = screen.midX - width / 2
        case .bottomLeading: x = screen.minX + inset
        case .bottomTrailing: x = screen.maxX - width - inset
        }
        let y = self == .top ? screen.maxY - height - min(24, max(0, screen.height - height))
            : screen.minY + min(24, max(0, screen.height - height))
        return NSRect(x: x, y: y, width: width, height: height)
    }
}
