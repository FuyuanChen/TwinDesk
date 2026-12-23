// A single test endpoint. No app entry point, HID monitor, Keychain store or live event sink.
// stdin carries the throwaway invitation and control messages. Emit fixed labels and memory totals.
#if !LAB_TESTING
#error("ProcessPeer must only be compiled with LAB_TESTING")
#endif
import Foundation
import CoreGraphics
import Darwin

@main
struct ProcessPeer {
    static var session: Session!
    static var ready = false
    static var held = false
    static var index = 0
    static var events: [CGEventType] = []
    static var cmd = false
    static let sink = DesktopOutput(sink: { event in
        if event.type == .flagsChanged { cmd = event.flags.contains(.maskCommand) }
        // Retain only the expected event types. A burst can contain many drag moves.
        if event.type != .leftMouseDragged { events.append(event.type) }
    })
    static let prefix: [Frame] = [.desktop(.move(40, 32)), .desktop(.modifiers(8)),
                                  .desktop(.key(0, true, false, 8)), .desktop(.button(0, true, 1))]

    static func report(_ label: String) {
        print("LAB " + label)
        fflush(stdout)
    }

    static func fail(_ cause: String) -> Never {
        report("FAIL_" + cause)
        exit(1)
    }

    static func release() {
        sink.releaseAll()
        sink.releaseAll() // Re-entrant teardown must not release anything twice.
        let expected: [CGEventType] = [.mouseMoved, .flagsChanged, .keyDown, .leftMouseDown,
                                       .keyUp, .leftMouseUp, .flagsChanged]
        guard held, events == expected, !cmd else { fail("RELEASE") }
        events.removeAll(keepingCapacity: true)
        held = false
        index = 0
    }

    static func received(_ frame: Frame) {
        guard ready, session.role == .receiver else { fail("EARLY") }
        if frame == .leave {
            release()
            report("ROUND")
            return
        }
        if index < prefix.count {
            guard frame == prefix[index] else { fail("ORDER") }
        } else {
            // Only the deliberately overfilled stream has moves after a held button.
            guard frame == .desktop(.move(UInt16(index - prefix.count), 33)) else { fail("STALE") }
        }
        guard case .desktop(let input) = frame, sink.apply(input) else { fail("INPUT") }
        index += 1
        if index == prefix.count {
            guard cmd, events == [.mouseMoved, .flagsChanged, .keyDown, .leftMouseDown] else { fail("HELD") }
            held = true
            report("HELD")
        }
    }

    static func command(_ line: String) {
        if line == "peak", ready {
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else { fail("RSS") }
            report("RSS \(usage.ru_maxrss)") // Darwin reports bytes.
            return
        }
        if line == "freeze", ready, session.role == .receiver, held {
            // Keep the receiver's main queue busy past the live heartbeat deadline.
            report("FROZEN")
            Thread.sleep(forTimeInterval: 5.5)
            return
        }
        guard ready, session.role == .sender else { fail("NOT_READY") }
        switch line {
        case "hold", "round":
            for frame in prefix { session.send(frame) }
            if line == "round" { session.send(.leave) }
        case "burst":
            // Deliberately keep write completions off the main queue during the burst.
            // This tests the bounded producer queue, not the USB link's throughput.
            for n in 0..<512 { session.send(.desktop(.move(UInt16(n), 33))) }
            fail("QUEUE_UNBOUNDED")
        case "release": session.send(.leave)
        case "stop": session.stop()
        default: fail("COMMAND")
        }
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, ["A", "B"].contains(args[1]),
              let port = UInt16(args[2]), port > 1024, let line = readLine(),
              let invitation = Invitation(raw: Array(line.utf8)) else { fail("ARGUMENTS") }
        let role: Role = args[1] == "A" ? .sender : .receiver
        DispatchQueue.main.async {
            session = Session(route: .loopback(port), role: role, mode: .desktop)
            session.update = { event in
                switch event {
                case .listening: report("LISTENING")
                case .pairing: break
                case .prompt: session.approveDesktop(width: 1440, height: 900)
                case .active:
                    guard !ready, session.desktopSize == CGSize(width: 1440, height: 900) else { fail("APPROVAL") }
                    ready = true
                    report("ACTIVE")
                case .display(let frame): received(frame)
                case .closed(let reason):
                    guard ready, session.rememberedPeer == nil else { fail("SESSION") }
                    if role == .receiver && held {
                        release()
                        report("RELEASED")
                    }
                    if reason.contains("队列已满") { report("QUEUE_LIMIT") }
                    else if reason.contains("无响应") { report("SILENCE") }
                    else { report("CLOSED") }
                    exit(0)
                }
            }
            session.start(invitation)
            DispatchQueue.global().async {
                while let line = readLine() {
                    DispatchQueue.main.async { command(line) }
                }
                exit(2) // parent disappeared
            }
        }
        dispatchMain()
    }
}
