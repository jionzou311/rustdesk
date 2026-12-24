// Pointer and key input for the macOS runner e2e, posted as HID events from the job shell.
//   inp pos | move X Y | click X Y | key CODE | cmdw | win PID...
import CoreGraphics
import Foundation

let a = CommandLine.arguments
func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap) }
func point(_ i: Int) -> CGPoint { CGPoint(x: Double(a[i]) ?? 0, y: Double(a[i + 1]) ?? 0) }
func key(_ code: UInt16, _ flags: CGEventFlags) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        if !flags.isEmpty { e?.flags = flags }
        post(e)
        usleep(60000)
    }
}

switch a.count > 1 ? a[1] : "" {
case "pos":
    let p = CGEvent(source: nil)?.location ?? .zero
    print("\(Int(p.x)) \(Int(p.y))")
case "move":
    post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point(2), mouseButton: .left))
case "click":
    post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point(2), mouseButton: .left))
    usleep(60000)
    post(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point(2), mouseButton: .left))
case "key":
    key(UInt16(a[2]) ?? 0, [])
case "cmdw":
    key(13, .maskCommand)
case "win":
    // The largest on-screen window of the given processes: "x y width height", or nothing.
    let pids = Set(a.dropFirst(2).compactMap { Int($0) })
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    var best = ""
    var area = 0.0
    for w in list {
        guard let pid = w[kCGWindowOwnerPID as String] as? Int, pids.contains(pid),
              (w[kCGWindowLayer as String] as? Int) == 0,
              let b = w[kCGWindowBounds as String] as? [String: Any],
              let x = b["X"] as? Double, let y = b["Y"] as? Double,
              let width = b["Width"] as? Double, let height = b["Height"] as? Double else { continue }
        if width * height > area {
            area = width * height
            best = "\(Int(x)) \(Int(y)) \(Int(width)) \(Int(height))"
        }
    }
    print(best)
default:
    exit(2)
}
