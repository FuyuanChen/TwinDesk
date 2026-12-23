import AppKit

// Independent witness: sample the foreground from before LaunchServices starts
// the app until after it exits. Never activate an app or record its identity.
@main
struct FocusWitness {
    static func main() throws {
        let workspace = NSWorkspace.shared
        guard let original = workspace.frontmostApplication?.processIdentifier,
              original > 0, original != getpid() else {
            print("SKIP: no foreground application to observe")
            exit(77)
        }
        var changed = false
        var samples = 0
        let center = workspace.notificationCenter
        let token = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                       object: nil, queue: .main) { note in
            let target = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if target?.processIdentifier != original { changed = true }
        }
        defer { center.removeObserver(token) }
        func observe() {
            samples += 1
            if workspace.frontmostApplication?.processIdentifier != original { changed = true }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        for _ in 0..<20 { observe() }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        child.arguments = ["probe.sh", "focus-check"]
        try child.run()
        while child.isRunning { autoreleasepool { observe() } }
        child.waitUntilExit()
        for _ in 0..<40 { observe() }
        let ok = !changed && samples > 60 && child.terminationReason == .exit && child.terminationStatus == 0
        print("\(ok ? "PASS" : "FAIL"): independent foreground witness samples=\(samples) changed=\(changed) launch_to_exit=true")
        if !ok { exit(1) }
    }
}
