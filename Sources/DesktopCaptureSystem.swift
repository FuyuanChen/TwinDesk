import AppKit
import Carbon.HIToolbox

/// System boundaries for the sender. The window integration test links an
/// in-memory implementation instead, without installing a tap or moving HID.
enum DesktopCaptureSystem {
    static func screens() -> [CaptureScreen] { CaptureScreen.current() }
    static func stillValid(_ screen: CaptureScreen) -> Bool {
        CGDisplayIsActive(screen.id) != 0 && CGDisplayBounds(screen.id) == screen.bounds
    }
    static let pointer = DesktopPointerLock.shared
    static var mouseLocation: CGPoint { NSEvent.mouseLocation }
    static var buttons: Int { NSEvent.pressedMouseButtons }
    static var secure: Bool { IsSecureEventInputEnabled() }
    static var blocker: DesktopHandoff.Failure? { DesktopHandoff.blocker }
    static func start(_ handoff: DesktopHandoff) -> DesktopHandoff.Failure? { handoff.start() }
    static func active(_ handoff: DesktopHandoff) -> Bool { handoff.active }

    static func anchor(on screen: CaptureScreen) -> DesktopCursorAnchor? {
        DesktopCursorAnchor(on: screen)
    }

    static func panel(on screen: CaptureScreen, at point: CGPoint) -> DesktopCursorPanel? {
        DesktopCursorPanel(on: screen, at: point)
    }

    static func hideUntilMoved(_ value: Bool) { NSCursor.setHiddenUntilMouseMoves(value) }
}
