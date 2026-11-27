import CoreGraphics
import Foundation
// usage: winid <pid>  -> prints "windowID width height" for the pid's normal-layer on-screen windows
let pid = Int32(CommandLine.arguments[1])!
let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
if let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] {
    for w in list {
        guard let p = w[kCGWindowOwnerPID as String] as? Int32, p == pid,
              let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
              let id = w[kCGWindowNumber as String] as? Int else { continue }
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        print(id, b["Width"] ?? "?", b["Height"] ?? "?")
    }
}
