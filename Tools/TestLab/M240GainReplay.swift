// Compile with Sources/DesktopM240Motion.swift only. No desktop framework,
// devices, permissions or event delivery. Replay a text file of synthetic
// numeric test vectors, one result per displacement.
import Foundation

@main struct M240GainReplay {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            fatalError("Expected a synthetic vector file")
        }
        var learned = M240SpeedProfile()
        for _ in 1...3 {
            learned.observe(speed: 125, gain: 0.75)
            learned.observe(speed: 1000, gain: 1.25)
            learned.observe(speed: 2000, gain: 2)
        }
        let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        var motion: M240Motion?
        var gain: CGFloat = 1
        for line in source.split(separator: "\n") {
            let columns = line.split(separator: " ")
            precondition(columns.count == 3)
            if columns[0] == "cold" || columns[0] == "fixture" {
                let curve = columns[0] == "cold" ? M240SpeedProfile() : learned
                motion = M240Motion(curve, entryTime: Double(columns[1])!)
                gain = CGFloat(Double(columns[2])!)
            } else {
                gain = motion!.scale(dx: Int(columns[1])!, dy: Int(columns[2])!,
                                     at: Double(columns[0])!, current: gain)
                print(Double(gain))
            }
        }
    }
}
