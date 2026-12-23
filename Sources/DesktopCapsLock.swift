import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem

// One instance per A-to-B connection. Keep B's logical Caps Lock across
// crossings, but sample A's own lock afresh each time control leaves A.
final class DesktopCapsLock {
    private let read: () -> Bool?
    private let write: (Bool) -> Bool
    private var original: Bool?
    private var observed = false
    private var initialized = false
    private var active = false
    private(set) var pending = false
    private var attempts = 0
    private(set) var remote = false
    private(set) var failed = false

    init(read: @escaping () -> Bool?, write: @escaping (Bool) -> Bool) {
        self.read = read
        self.write = write
    }

    convenience init() {
        let keyboard = KeyboardLock()
        self.init(read: keyboard.read, write: keyboard.write)
    }

    func begin(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        active = true
        original = read()
        observed = original ?? flags.contains(.capsLock)
        if !initialized { remote = observed; initialized = true }
        failed = false
        pending = false
        var result = flags
        if remote { result.insert(.capsLock) } else { result.remove(.capsLock) }
        return result
    }

    func receive(_ event: NSEvent) -> Bool {
        // A mouse sample, another modifier, or an echo from restoring A
        // must never undo B's choice. A short input-source switch with no
        // change in the lock bit is not a Caps Lock toggle.
        guard active, event.type == .flagsChanged, event.keyCode == kVK_CapsLock else { return remote }
        let next = event.modifierFlags.contains(.capsLock)
        guard next != observed else { return remote }
        observed = next
        if pending && next == original {
            pending = false
            // Two real transitions can be queued before the first timer
            // tick. Only a previously issued write can generate an echo.
            if attempts > 0 { return remote }
        }
        remote.toggle()
        guard let original else { failed = true; return remote }
        if next != original {
            attempts = 0
            pending = true
        }
        return remote
    }

    // Called on the existing control timer, outside the event tap. Check
    // the actual lock after a write; a successful call alone is insufficient.
    func tick() {
        guard pending, let original else { return }
        guard let current = read() else { return fail() }
        if current == original {
            // Without a write, the next physical toggle may have reached
            // the driver while its flagsChanged event is still queued.
            if attempts > 0 { observed = original }
            pending = false
            return
        }
        guard attempts < 2, write(original) else { return fail() }
        attempts += 1
    }

    private func fail() {
        failed = true
        pending = false
    }

    func end(allowRestore: Bool) {
        // Esc or disconnect may precede the first timer tick. Finish here
        // and never schedule a write that could outlive this crossing.
        if pending && allowRestore {
            tick()
            if pending && read() != original { failed = true }
        } else if pending {
            failed = true
        }
        active = false
        pending = false
        original = nil
    }
}

// Open a parameter connection only during a real desktop handoff on A.
// No device seizure, key remapping or synthetic Caps Lock key presses.
private final class KeyboardLock {
    private var handle: io_connect_t = 0
    private let selector = Int32(kIOHIDCapsLockState)

    func read() -> Bool? {
        if handle == 0 {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            var connection: io_connect_t = 0
            guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS
                else { return nil }
            handle = connection
        }
        var state = false
        guard IOHIDGetModifierLockState(handle, selector, &state) == KERN_SUCCESS else {
            IOServiceClose(handle)
            handle = 0
            return nil
        }
        return state
    }

    func write(_ state: Bool) -> Bool {
        handle != 0 && IOHIDSetModifierLockState(handle, selector, state) == KERN_SUCCESS
    }

    deinit {
        if handle != 0 { IOServiceClose(handle) }
    }
}
