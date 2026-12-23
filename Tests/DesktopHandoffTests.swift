import AppKit
import Carbon.HIToolbox

// Deliberately do not install an event tap or post any input. Exercise the
// routing decisions with locally constructed events through the B test sink.
@main
struct DesktopHandoffTests {
    static func testPointerLock() {
        let landing = CGPoint(x: -83, y: 120)
        var calls = [String]()
        var rejected = Set<String>()
        var retries = [() -> Void]()
        func attempt(_ operation: String) -> Bool {
            calls.append(operation)
            return !rejected.contains(operation)
        }
        let lock = DesktopPointerLock(
            setHidden: { attempt($0 ? "hide" : "show") },
            associate: { attempt($0 ? "connect" : "detach") },
            warp: { precondition($0 == landing); return attempt("warp") },
            schedule: { delay, retry in precondition(delay > 0); retries.append(retry) })

        lock.acquire()
        lock.acquire()
        precondition(lock.recover() && lock.hidden && lock.detached)
        precondition(lock.release(to: landing) && lock.release(to: landing))
        precondition(calls == ["hide", "detach", "warp", "connect", "show"] && retries.isEmpty)
        precondition(!lock.hidden && !lock.detached)

        calls = []
        lock.acquire(detach: false)
        precondition(lock.hidden && !lock.detached && lock.release(to: nil))
        precondition(calls == ["hide", "show"] && retries.isEmpty)

        // An inactive process can be refused both operations. No hide
        // count or explicit detachment is then owed to WindowServer.
        calls = []
        rejected = ["hide", "detach", "connect"]
        lock.acquire()
        precondition(!lock.hidden && !lock.detached && lock.release(to: landing))
        precondition(calls == ["hide", "detach", "warp", "connect"] && retries.isEmpty)

        calls = []
        rejected = ["connect"]
        lock.acquire()
        precondition(!lock.release(to: landing) && lock.detached && !lock.hidden)
        precondition(calls == ["hide", "detach", "warp", "connect", "show"] && retries.count == 3)
        let old = retries
        retries = []
        calls = []
        lock.acquire() // No fresh capture until the failed connection is restored.
        old[0]()
        rejected = []
        precondition(lock.recover() && calls == ["connect", "connect"])
        calls = []
        lock.acquire()
        old[1]()
        precondition(lock.recover() && calls == ["hide", "detach"])
        rejected = ["show"]
        precondition(!lock.release(to: nil) && lock.hidden && !lock.detached)
        old[2]() // Cannot retry a later session's failed show.
        precondition(calls == ["hide", "detach", "connect", "show"] && retries.count == 3)
        calls = []
        rejected = []
        for retry in retries { retry() }
        precondition(calls == ["show"] && lock.recover())

        // Even if the final warp fails, reconnect and show independently.
        calls = []
        retries = []
        rejected = ["warp", "connect", "show"]
        lock.acquire()
        precondition(!lock.release(to: landing) && lock.detached && lock.hidden)
        precondition(calls == ["hide", "detach", "warp", "connect", "show"])
        calls = []
        rejected = ["connect"]
        for retry in retries { retry() }
        precondition(calls == ["connect", "show", "connect", "connect"] && retries.count == 3)
        precondition(lock.detached && !lock.hidden && !lock.recover())
        rejected = []
        precondition(lock.recover() && !lock.detached)
        print("PASS: balanced pointer lock, bounded independent recovery, no repeated warp or stale retries")
    }

    static func testTransferReadiness() {
        for (foreground, canHide, canDetach) in [(false, true, true), (true, false, true),
                                                  (true, true, false), (true, false, false)] {
            var hidden = false, detached = false
            let lock = DesktopPointerLock(setHidden: { value in
                precondition(foreground)
                hidden = value && canHide
                return hidden == value
            }, associate: { connected in
                precondition(foreground)
                detached = !connected && canDetach
                return detached != connected
            }, warp: { _ in fatalError("no return warp before handoff") },
               schedule: { _, _ in fatalError("unexpected retry") })
            precondition(!lock.acquireForTransfer(foreground: foreground))
            precondition(!hidden && !detached && !lock.hidden && !lock.detached)
        }

        let source = CGEventSource(stateID: .privateState)!
        func mouse(_ type: CGEventType, _ x: Int64, _ y: Int64) -> NSEvent {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: .zero,
                            mouseButton: .left)!
            e.setIntegerValueField(.mouseEventDeltaX, value: x)
            e.setIntegerValueField(.mouseEventDeltaY, value: y)
            return NSEvent(cgEvent: e)!
        }
        var pending = DesktopPendingMotion(now: 5)
        precondition(pending.offset == .zero && pending.deadline > 5)
        precondition(pending.append(mouse(.mouseMoved, -14, 8)))
        precondition(pending.append(mouse(.mouseMoved, 3, -16)))
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "a",
                                   charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
        for e in [mouse(.leftMouseDown, 0, 0), mouse(.leftMouseDragged, 9, 5), key] {
            precondition(!pending.append(e) && pending.offset == CGPoint(x: -11, y: -8))
        }
        print("PASS: strict foreground lock; pending cursor handoff keeps only relative motion")
    }

    static func testPassiveCursorMotion(rate: Int) {
        let size = CGSize(width: 1440, height: 901)
        let box = CGRect(origin: .zero, size: size)
        let screen = CaptureScreen(id: 77, frame: box, bounds: box)
        let source = CGEventSource(stateID: .privateState)!
        for side: DesktopSide in [.left, .right] {
            let sign: Int64 = side == .left ? 1 : -1
            let entry = CGPoint(x: side == .left ? 0 : 1439, y: 450)
            let target = CGPoint(x: 720, y: 450)
            // Model a background app with no effective system hide or
            // detachment. Quartz reports the target even as the underlying
            // sprite moves. This tests placement, not the actual cursor image.
            var reported = entry, sprite = entry
            var pins = 0, returns = 0
            let lock = DesktopPointerLock(setHidden: { hide in
                precondition(hide, "no show owed after a refused hide")
                return false
            }, associate: { connect in
                precondition(connect, "background motion must not require detachment")
                return false
            }, warp: { point in
                returns += 1
                sprite = point
                return true
            }, schedule: { _, _ in fatalError("unexpected retry") })
            let anchor = DesktopCursorAnchor(on: screen, read: { reported }, warp: { point in
                precondition(point == target && returns == 0)
                pins += 1
                reported = point
                sprite = point
                return true
            })!
            let transfer = DesktopHandoff(cursor: anchor)
            precondition(transfer.parkCursor(at: target))
            lock.acquire(detach: false)
            precondition(!lock.hidden && !lock.detached && sprite == target)
            var now: TimeInterval = 0
            var stream = DesktopStream(size: size, verticalFraction: 0.5, now: now, side: side)
            var remote = [CGPoint]()
            let sink = DesktopOutput { remote.append($0.location) }
            func send(_ frames: [Frame]) {
                for frame in frames {
                    if case .desktop(let input) = frame { precondition(sink.apply(input)) }
                }
            }
            send(stream.begin([]))
            transfer.finish = { _ in fatalError("unexpected cursor error") }
            transfer.deliver = { [weak transfer] input in
                let frames = stream.handle(input, now: now)
                send(frames)
                if frames.contains(.leave) {
                    transfer?.stop()
                    if let edge = stream.edgeFrame { send([edge]) }
                    precondition(lock.release(to: stream.returnPoint(on: screen)))
                }
            }
            func travel(dx: Int64 = 0, dy: Int64 = 0) {
                let e = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                mouseCursorPosition: reported, mouseButton: .left)!
                e.setIntegerValueField(.mouseEventDeltaX, value: dx)
                e.setIntegerValueField(.mouseEventDeltaY, value: dy)
                e.flags = []
                sprite.x += CGFloat(dx)
                sprite.y += CGFloat(dy)
                transfer.forward(NSEvent(cgEvent: e)!)
            }
            // The timer and independent sample clock are half a frame apart.
            // Both mouse rates reach each end of the path on a timer tick.
            let interval = 6000 / rate
            for t in 1...(200 * interval) {
                now = Double(t) / 6000
                if t % interval == 0 {
                    travel(dy: t <= 100 * interval ? 2 : -2)
                    precondition(sprite == target && reported == target)
                }
                if t % 50 == 25 { precondition(sprite == target) }
                if t % 50 == 0 {
                    // A second update can arrive after the last hardware
                    // callback in a burst, without changing the readback.
                    if t == 200 * interval { sprite.y -= 2 }
                    precondition(transfer.checkCursor())
                    precondition(sprite == target)
                    send(stream.flush(now: now))
                }
            }
            precondition(rate == 125 ? remote.count == 201 : remote.count < 201)
            precondition(remote.map(\.y).max() == 650 && remote.last?.y == 450)
            let idle = pins
            for _ in 0..<10 { precondition(transfer.checkCursor() && pins == idle) }
            now += 0.008
            travel(dx: 18 * sign)
            precondition(sprite == target && remote.last?.x == (side == .left ? 1437 : 2))
            now += 0.008
            travel(dx: 10 * sign)
            precondition(stream.closed && stream.returnOverflow == 8)
            precondition(remote.last?.x == (side == .left ? size.width - 1 : 0))
            precondition(returns == 1 && sprite == CGPoint(x: entry.x + CGFloat(8 * sign), y: entry.y))
            let released = pins
            travel(dy: 3)
            precondition(!transfer.checkCursor() && pins == released && returns == 1 && sprite.y == entry.y + 3)
        }
        print("PASS: \(rate) Hz passive parking, stale readback and refused hide, 200 points on B then 2 + 8 return")
    }

    static func testCursorAnchor() {
        let source = CGEventSource(stateID: .privateState)
        let screen = CaptureScreen(id: 23, frame: CGRect(x: -1600, y: 400, width: 1600, height: 1000),
                                   bounds: CGRect(x: -1600, y: -500, width: 1600, height: 1000))
        func motion(_ type: CGEventType, at p: CGPoint, dx: Int64 = 0, dy: Int64) -> NSEvent {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
            e.setIntegerValueField(.mouseEventDeltaX, value: dx)
            e.setIntegerValueField(.mouseEventDeltaY, value: dy)
            e.flags = []
            return NSEvent(cgEvent: e)!
        }
        for side: DesktopSide in [.left, .right] {
            let entry = CGPoint(x: side == .left ? -1600 : -1, y: -120)
            var local = entry
            var warps = 0
            let anchor = DesktopCursorAnchor(on: screen, read: { local }, warp: { point in
                precondition(point == entry)
                warps += 1
                local = point
                return true
            })!
            let transfer = DesktopHandoff(cursor: anchor)
            var now = 0.0
            var stream = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5, now: now, side: side)
            var remote = [CGPoint]()
            let sink = DesktopOutput { remote.append($0.location) }
            func send(_ frames: [Frame]) {
                for frame in frames {
                    if case .desktop(let input) = frame { precondition(sink.apply(input)) }
                }
            }
            send(stream.begin([]))
            transfer.finish = { _ in fatalError("unexpected cursor error") }
            transfer.deliver = { [weak transfer] input in
                let frames = stream.handle(input, now: now)
                if frames.contains(.leave) {
                    transfer?.stop()
                    local = stream.returnPoint(on: screen)
                } else { send(frames) }
            }

            precondition(transfer.checkCursor() && warps == 0)
            for i in 0..<200 {
                now += 0.001
                let dy: Int64 = i < 100 ? 3 : -2
                local.y += CGFloat(dy)  // WindowServer moved A before the tap.
                transfer.forward(motion(.mouseMoved, at: local, dy: dy))
                precondition(local == entry && warps == i + 1)
            }
            send(stream.flush(now: now))
            precondition(remote.last == CGPoint(x: side == .left ? 1419 : 20, y: 550))
            precondition(remote.count < 201)   // A stays fixed even between coalesced moves.
            for type: CGEventType in [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged] {
                now += 0.01
                local.x += 9
                transfer.forward(motion(type, at: local, dy: -10))
                precondition(local == entry)
            }
            precondition(remote.last?.y == 520 && warps == 203)
            local.y += 18   // late cursor update after the last tap
            precondition(transfer.checkCursor() && local == entry && warps == 204)
            precondition(transfer.checkCursor() && warps == 204)

            now += 0.1
            transfer.forward(motion(.mouseMoved, at: .zero, dx: side == .left ? 40 : -40, dy: 0))
            let returned = screen.returnPoint(fraction: 520.0 / 900, side: side, overflow: 20)
            precondition(stream.returnOverflow == 20 && returned.x == (side == .left ? -1580 : -21))
            precondition(stream.closed && local == returned && warps == 204)
            transfer.stop()
            transfer.forward(motion(.mouseMoved, at: .zero, dy: 50))
            precondition(!transfer.checkCursor() && local == returned && warps == 204)
        }
        print("PASS: both edges keep A fixed across coalesced vertical motion, drags and late drift while B moves, then release once")

        // Model the displayed arrow separately from the absolute event and
        // Quartz readback. Both can still say "entry" during relative motion.
        for side: DesktopSide in [.left, .right] {
            let sign: Int64 = side == .left ? 1 : -1
            let entry = CGPoint(x: side == .left ? -1600 : -1, y: -120)
            for late in [false, true] {
                var arrow = entry
                var released = false
                var pins = 0
                let anchor = DesktopCursorAnchor(on: screen, read: { entry }, warp: { point in
                    precondition(!released && point == entry)
                    pins += 1
                    arrow = point
                    return true
                })!
                let transfer = DesktopHandoff(cursor: anchor)
                var now = 0.0
                var stream = DesktopStream(size: CGSize(width: 1440, height: 901),
                                           verticalFraction: 0.5, now: now, side: side)
                var lastMove = stream.begin([]).last
                transfer.finish = { _ in fatalError("unexpected interruption") }
                transfer.deliver = { [weak transfer] event in
                    let frames = stream.handle(event, now: now)
                    lastMove = frames.last ?? lastMove
                    if frames.contains(.leave) {
                        transfer?.stop()
                        precondition(DesktopCursorAnchor.restore(to: stream.returnPoint(on: screen),
                            detached: false, warp: { arrow = $0; return true },
                            associate: { precondition(!released); released = true; return true }))
                    }
                }
                func travel(_ dx: Int64, type: CGEventType = .mouseMoved) {
                    now += 0.001
                    arrow.x = min(screen.bounds.maxX - 1, max(screen.bounds.minX, arrow.x + CGFloat(dx)))
                    transfer.forward(motion(type, at: entry, dx: dx, dy: 0))
                }
                travel(-182 * sign) // Start the return 202 points from the seam.
                for i in 0..<100 {
                    travel(2 * sign, type: i == 50 ? .leftMouseDragged : .mouseMoved)
                    precondition(arrow == entry && !released)
                    if i % 8 == 7 { precondition(transfer.checkCursor()) }
                }
                let lastX: UInt16 = side == .left ? 1437 : 2
                lastMove = stream.flush(now: now).last ?? lastMove
                precondition(lastMove == .desktop(.move(lastX, 450)))
                if late {
                    arrow.x += CGFloat(2 * sign) // Update after the tap, with readback still at entry.
                    precondition(transfer.checkCursor() && arrow == entry)
                    let idle = pins
                    for _ in 0..<10 { precondition(transfer.checkCursor() && pins == idle) }
                }
                travel(10 * sign)
                precondition(released && stream.returnOverflow == 8 && !transfer.checkCursor())
                precondition(arrow.x == entry.x + CGFloat(8 * sign))
                transfer.forward(motion(.mouseMoved, at: entry, dx: sign, dy: 0))
                precondition(arrow.x == entry.x + CGFloat(8 * sign))
            }
        }
        print("PASS: stale absolute positions, 200 points on B with A still, then 2 on B and 8 on A")

        for side: DesktopSide in [.left, .right] {
            let sign: Int64 = side == .left ? 1 : -1
            let entry = CGPoint(x: side == .left ? -1600 : -1, y: -120)
            let target = CGPoint(x: entry.x + CGFloat(sign * 48), y: entry.y + 52)
            var local = entry
            var delivered = [CGPoint]()
            let anchor = DesktopCursorAnchor(on: screen, read: { local }, warp: { local = $0; return true })!
            let transfer = DesktopHandoff(cursor: anchor)
            transfer.deliver = { delivered.append(CGPoint(x: $0.deltaX, y: $0.deltaY)) }
            precondition(!transfer.parkCursor(at: .zero) && local == entry)
            transfer.forward(motion(.mouseMoved, at: entry, dx: -10 * sign, dy: 2))
            precondition(transfer.parkCursor(at: target) && local == target)
            transfer.forward(motion(.mouseMoved, at: target, dx: -3 * sign, dy: 0))
            let merged = motion(.mouseMoved, at: target, dx: 46 * sign, dy: 55)
            transfer.forward(merged)
            transfer.forward(merged) // Only one sample can contain the jump.
            precondition(delivered == [CGPoint(x: -10 * Int(sign), y: 2), CGPoint(x: -3 * Int(sign), y: 0),
                                       CGPoint(x: -2 * Int(sign), y: 3), CGPoint(x: 46 * Int(sign), y: 55)])
            transfer.stop()
            precondition(!transfer.parkCursor(at: entry) && local == target)
            local = entry
            let second = DesktopCursorAnchor(on: screen, read: { local }, warp: { local = $0; return true })!
            precondition(second.park(at: target))
            let fast = motion(.mouseMoved, at: target, dx: 48 * sign, dy: 52).cgEvent!
            fast.setDoubleValueField(.eventUnacceleratedPointerMovementX, value: Double(32 * sign))
            let real = NSEvent(cgEvent: fast)!
            precondition(second.remoteInput(real).deltaX == CGFloat(48 * sign))

            // The first coalesced event can report either the exact park
            // point or the point after the real push into B. Cover the
            // old short park and the longer diagonal move to the centre.
            for (distance, vertical, includesMotion): (Int64, Int64, Bool) in
                [(48, 0, false), (800, 120, true), (800, 120, false)] {
                local = entry
                let lock = DesktopCursorAnchor(on: screen, read: { local }, warp: { local = $0; return true })!
                let crossed = DesktopHandoff(cursor: lock)
                var stream = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5,
                                           now: 0, side: side)
                _ = stream.begin([])
                var time: TimeInterval = 0
                var last = [Frame]()
                crossed.deliver = { e in
                    time += 0.006
                    last = stream.handle(e, now: time)
                }
                crossed.forward(motion(.mouseMoved, at: entry, dx: -10 * sign, dy: 0))
                let parked = CGPoint(x: entry.x + CGFloat(sign * distance), y: entry.y + CGFloat(vertical))
                precondition(crossed.parkCursor(at: parked))
                var location = parked
                if includesMotion { location.x -= CGFloat(10 * sign) }
                let combined = motion(.mouseMoved, at: location, dx: (distance - 10) * sign, dy: vertical).cgEvent!
                combined.setDoubleValueField(.eventUnacceleratedPointerMovementX, value: Double(-10 * sign))
                combined.setDoubleValueField(.eventUnacceleratedPointerMovementY, value: 0)
                crossed.forward(NSEvent(cgEvent: combined)!)
                precondition(!stream.closed && last == [.desktop(.move(side == .left ? 1399 : 40, 450))])
                local.x += 5
                crossed.forward(motion(.mouseMoved, at: parked, dx: 38 * sign, dy: 0))
                precondition(!stream.closed && local == parked)
                crossed.forward(motion(.mouseMoved, at: parked, dx: 10 * sign, dy: 0))
                precondition(last == [.leave] && stream.returnOverflow == 8)
                crossed.stop()
            }
        }
        print("PASS: fast entry survives a reversed parking sample, drift and a 2 + 8 return")
        print("PASS: only remove a matched parking delta once, preserve physical motion in both directions")

        let manual = CGPoint(x: -650, y: 202.5)
        var position: CGPoint? = manual
        precondition(DesktopCursorAnchor(on: screen, read: { nil }) == nil)
        precondition(DesktopCursorAnchor(on: screen, read: { .zero }) == nil)
        // A successful warp alone does not establish that the cursor is
        // under our blank image. Require a matching cursor readback.
        let target = CGPoint(x: -800, y: 0)
        for reading: CGPoint? in [manual, nil, CGPoint(x: -790, y: 0)] {
            var readback: CGPoint? = manual
            let ignored = DesktopCursorAnchor(on: screen, read: { readback }, warp: { point in
                readback = point == target ? reading : point
                return true
            })!
            let transfer = DesktopHandoff(cursor: ignored)
            precondition(!transfer.parkCursor(at: target) && readback == manual)
            transfer.stop()
        }
        var parked = manual
        let lost = DesktopCursorAnchor(on: screen, read: { parked }, warp: { point in
            guard parked != target else { return false }
            parked = point
            return true
        })!
        let active = DesktopHandoff(cursor: lost)
        precondition(active.parkCursor(at: target))
        var interrupted = [DesktopHandoff.Route]()
        active.finish = { [weak active] in interrupted.append($0); active?.stop() }
        for _ in 0..<2 {
            active.forward(motion(.mouseMoved, at: target, dy: 4))
        }
        precondition(interrupted == [.unavailable(.cursor)] && !active.checkCursor())
        print("PASS: reject missing or inaccurate park readback; interrupt once on a refused motion pin")

        let refused = DesktopCursorAnchor(on: screen, read: { position }, warp: { _ in false })!
        let transfer = DesktopHandoff(cursor: refused)
        var failures = [DesktopHandoff.Route]()
        transfer.finish = { [weak transfer] in failures.append($0); transfer?.stop() }
        transfer.forward(motion(.mouseMoved, at: manual, dy: 0))
        precondition(failures.isEmpty)
        transfer.forward(motion(.mouseMoved, at: manual, dy: 4))
        precondition(failures == [.unavailable(.cursor)] && !transfer.checkCursor())

        let ignored = DesktopCursorAnchor(on: screen, read: { position }, warp: { $0 == manual })!
        position = CGPoint(x: -655, y: 305)
        for _ in 0..<3 { precondition(ignored.check()) }
        precondition(!ignored.check())
        position = manual
        precondition(ignored.check())
        // A moving cursor also counts as a failed correction, even when
        // every read is different from the previous one.
        var moving = false
        let drifting = DesktopCursorAnchor(on: screen, read: {
            if moving { position!.x += 2 }
            return position
        }, warp: { _ in true })!
        moving = true
        for _ in 0..<3 { precondition(drifting.check()) }
        precondition(!drifting.check())
        position = nil
        precondition(!ignored.check())
        print("PASS: manual entry, missing positions, wrong screen and refused or ineffective cursor corrections")
    }

    static func testReturnMotion() {
        // All 512 ways to divide ten whole points into consecutive samples.
        // Start two points from the seam. Once the tap stops, later samples
        // are native movement on A, modelled here without touching the OS.
        let box = CGRect(x: -1600, y: -100, width: 1600, height: 901)
        let screen = CaptureScreen(id: 1, frame: box, bounds: box)
        for side: DesktopSide in [.left, .right] {
            let direction: CGFloat = side == .left ? 1 : -1
            let border = side == .left ? box.minX : box.maxX - 1
            for gap in [0.001, 0.120] {
                for mask in 0..<512 {
                    var stream = DesktopStream(size: box.size, verticalFraction: 0.5, now: 0, side: side)
                    _ = stream.begin([])
                    _ = stream.move(dx: direction * 18, dy: 0, now: 1)
                    var point: CGPoint?
                    var connected = false
                    var last = 0
                    for i in 1...10 where i == 10 || mask & (1 << (i - 1)) != 0 {
                        let dx = direction * CGFloat(i - last)
                        last = i
                        if stream.closed {
                            precondition(connected)
                            point!.x += dx
                            continue
                        }
                        let frames = stream.move(dx: dx, dy: 0, now: 1 + gap + Double(i) * 0.001)
                        if frames == [.leave] {
                            precondition(DesktopCursorAnchor.restore(to: stream.returnPoint(on: screen), detached: false,
                                warp: { p in
                                    precondition(point == nil && !connected)
                                    point = p
                                    return true
                                }, associate: {
                                    precondition(point != nil && !connected)
                                    connected = true
                                    return true
                                }))
                        }
                    }
                    precondition(connected && point == CGPoint(x: border + 8 * direction, y: 350))
                }
            }
        }
        print("PASS: all 2048 split motions preserve 10 = 2 on B + 8 on A across immediate and paused returns")

        var calls = [String]()
        func restore(_ p: CGPoint?, detached: Bool, moved: Bool = true, reconnected: Bool = true) -> Bool {
            calls = []
            return DesktopCursorAnchor.restore(to: p, detached: detached,
                warp: { _ in calls.append("warp"); return moved },
                associate: { calls.append("associate"); return reconnected })
        }
        precondition(restore(nil, detached: false) && calls.isEmpty)
        precondition(restore(nil, detached: true) && calls == ["associate"])
        precondition(!restore(.zero, detached: false, moved: false) && calls == ["warp"])
        precondition(!restore(.zero, detached: true, moved: false) && calls == ["warp", "associate"])
        precondition(!restore(.zero, detached: true, reconnected: false) && calls == ["warp", "associate"])
        precondition(restore(.zero, detached: false, reconnected: false) && calls == ["warp", "associate"])
        precondition(restore(.zero, detached: true) && calls == ["warp", "associate"])
        print("PASS: pointer positioning followed immediately by association, unplug and failure handling")
    }

    static func testCapsLock() {
        func key(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code))!
        }
        let on = key(.flagsChanged, kVK_CapsLock, .capsLock)
        let off = key(.flagsChanged, kVK_CapsLock, [])
        for initial in [false, true] {
            var hardware = initial
            var writes = [Bool]()
            let caps = DesktopCapsLock(read: { hardware }, write: { value in
                writes.append(value)
                hardware = value
                return true
            })
            var stream = DesktopStream(size: CGSize(width: 1600, height: 900), verticalFraction: 0.5, now: 0)
            var events = [CGEvent]()
            let sink = DesktopOutput { events.append($0) }
            func send(_ frames: [Frame]) {
                for frame in frames {
                    guard case .desktop(let input) = Frame(frame.data) else { fatalError("bad frame") }
                    precondition(sink.apply(input))
                }
            }
            func sendEvent(_ event: NSEvent) {
                send(stream.handle(event, now: 1, capsLock: caps.receive(event)))
            }
            let original: NSEvent.ModifierFlags = initial ? .capsLock : []
            send(stream.begin(caps.begin(original)))
            sendEvent(initial ? on : off) // No lock change, e.g. a short input-source tap.
            precondition(caps.remote == initial && !caps.pending)
            hardware.toggle()
            sendEvent(initial ? off : on)
            sendEvent(initial ? off : on) // Duplicate before the timer.
            precondition(caps.remote != initial && writes.isEmpty)
            caps.tick()
            precondition(hardware == initial && writes == [initial])
            sendEvent(initial ? on : off) // Restoration echo.
            caps.tick()
            precondition(!caps.pending && caps.remote != initial)
            let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: original,
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            sendEvent(click)
            precondition(events.last!.flags.contains(.maskAlphaShift) != initial)
            sendEvent(key(.keyDown, kVK_ANSI_A, original))
            precondition(events.last!.type == .keyDown && events.last!.flags.contains(.maskAlphaShift) != initial)
            sendEvent(key(.keyUp, kVK_ANSI_A, original))
            sendEvent(key(.flagsChanged, kVK_Shift, original.union(.shift)))
            precondition(events.last!.flags.contains(.maskShift) && events.last!.flags.contains(.maskAlphaShift) != initial)
            sink.releaseAll()
            caps.end(allowRestore: true)
            precondition(!caps.failed && hardware == initial && writes.count == 1)
            precondition(caps.begin(original).contains(.capsLock) != initial)
            let other = DesktopCapsLock(read: { initial }, write: { _ in fatalError("unexpected write") })
            precondition(other.begin(original).contains(.capsLock) == initial)
            hardware.toggle()
            precondition(caps.receive(initial ? off : on) == initial)
            caps.end(allowRestore: true) // Esc before the next timer tick.
            caps.tick()
            precondition(!caps.failed && hardware == initial && writes == [initial, initial])
        }
        print("PASS: independent per-receiver Caps Lock, restoration echo, case on B, immediate Esc and re-entry")

        var writes = 0
        var local = false
        let caps = DesktopCapsLock(read: { local }, write: { _ in writes += 1; return true })
        _ = caps.begin([])
        precondition(caps.receive(on) && !caps.receive(off)) // Two real toggles before a write.
        caps.tick()
        precondition(!caps.pending && writes == 0)
        precondition(caps.receive(on))
        caps.tick() // The second physical press reached the driver before the event tap.
        precondition(!caps.receive(off) && writes == 0)
        local = true
        _ = caps.receive(on)
        for _ in 0..<12 { caps.tick() }
        precondition(caps.failed && writes == 2) // Device ignored a successful write.
        caps.end(allowRestore: true)
        _ = caps.begin(.capsLock)
        local = false
        _ = caps.receive(off)
        caps.end(allowRestore: false)
        _ = caps.receive(on)
        caps.tick()
        precondition(writes == 2 && !caps.pending)
        let missing = DesktopCapsLock(read: { nil }, write: { _ in fatalError("unknown original") })
        _ = missing.begin([])
        precondition(missing.receive(on) && missing.failed)
        missing.end(allowRestore: true)
        let denied = DesktopCapsLock(read: { local }, write: { _ in false })
        _ = denied.begin([])
        local = true
        _ = denied.receive(on)
        denied.tick()
        precondition(denied.failed && !denied.pending)
        print("PASS: fast double toggle, unknown lock, refusal, bounded verification and cancellation before losing control")
    }

    static func main() {
        testPointerLock()
        testTransferReadiness()
        testPassiveCursorMotion(rate: 125)
        testPassiveCursorMotion(rate: 1000)
        testCapsLock()
        testCursorAnchor()
        testReturnMotion()
        let a = DesktopCaptureLease(), b = DesktopCaptureLease()
        precondition(!a.acquire(background: false, foreground: false))
        precondition(a.acquire(background: true, foreground: false))
        precondition(!b.acquire(background: true, foreground: true))
        b.release() // teardown of the idle connection must not free a's lease
        precondition(!b.acquire(background: false, foreground: true))
        a.release()
        precondition(b.acquire(background: false, foreground: true))
        precondition(!a.acquire(background: true, foreground: false))
        b.release()
        print("PASS: only one foreground or background capture owns input across two sessions")
        func route(_ code: Int, _ flags: CGEventFlags = []) -> DesktopHandoff.Route {
            DesktopHandoff.route(.keyDown, code: Int64(code), flags: flags, secure: false)
        }
        precondition(route(kVK_Escape) == .returnLocal)
        precondition(route(kVK_ANSI_Period, [.maskControl,.maskAlternate,.maskCommand]) == .disconnect)
        precondition(route(kVK_ANSI_Q, [.maskControl,.maskCommand]) == .system)
        precondition(route(kVK_Escape, [.maskCommand,.maskAlternate]) == .system)
        precondition(DesktopHandoff.route(.tapDisabledByTimeout, code: 0, flags: [], secure: false) == .unavailable(.timeout))
        precondition(DesktopHandoff.route(.tapDisabledByUserInput, code: 0, flags: [], secure: false) == .unavailable(.disabled))
        precondition(DesktopHandoff.route(.keyDown, code: 0, flags: [], secure: true) == .unavailable(.secureInput))
        for type: CGEventType in [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel, .keyUp, .flagsChanged] {
            precondition(DesktopHandoff.route(type, code: 0, flags: [], secure: true) == .unavailable(.secureInput))
        }
        print("PASS: Esc, emergency stop, system safety shortcuts, secure input and disabled handoff")

        let source = CGEventSource(stateID: .privateState)
        let shortcuts: [(Int, CGEventFlags)] = [
            (kVK_ANSI_A, .maskCommand), (kVK_ANSI_C, .maskCommand), (kVK_ANSI_V, .maskCommand),
            (kVK_ANSI_W, .maskCommand), (kVK_ANSI_Q, .maskCommand), (kVK_Tab, .maskCommand),
            (kVK_Space, .maskCommand), (kVK_LeftArrow, .maskControl), (kVK_RightArrow, .maskControl)
        ]
        for (code, flags) in shortcuts {
            precondition(route(code, flags) == .forward)
            var events = [CGEvent]()
            let sink = DesktopOutput { events.append($0) }
            var stream = DesktopStream(size: CGSize(width: 1440, height: 900), verticalFraction: 0.5, now: 0)
            var frames = stream.begin([])
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)!
                key.flags = flags
                frames += stream.handle(NSEvent(cgEvent: key)!, now: 0.1)
            }
            for f in frames {
                guard case let .desktop(input) = Frame(f.data) else { fatalError("Invalid shortcut frame") }
                precondition(sink.apply(input))
            }
            sink.releaseAll()
            precondition(events.map(\.type) == [.mouseMoved, .flagsChanged, .keyDown, .keyUp, .flagsChanged])
            precondition(events[2].getIntegerValueField(.keyboardEventKeycode) == Int64(code))
            precondition(events[2].flags.contains(flags) && !events.last!.flags.contains(flags))
        }
        print("PASS: simulated Quartz shortcuts reach B once and release all modifiers")
        let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                            mouseCursorPosition: CGPoint(x: 1400, y: 30), mouseButton: .left)!
        event.setIntegerValueField(.mouseEventDeltaX, value: 16)
        event.setIntegerValueField(.mouseEventDeltaY, value: -6)
        var stream = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5, now: 0)
        _ = stream.begin([])
        let move = stream.handle(NSEvent(cgEvent: event)!, now: 0.01)
        precondition(move == [.desktop(.move(36, 444))])
        print("PASS: relative Quartz motion after crossing")
    }
}
