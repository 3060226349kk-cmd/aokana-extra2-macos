// usage: swift screen_geometry.swift  -> exact frame / visibleFrame / safe area / notch areas / refresh of every screen.
import AppKit
for s in NSScreen.screens {
    let f = s.frame, v = s.visibleFrame, i = s.safeAreaInsets
    print(s.localizedName, "frame", f, "visible", v, "scale", s.backingScaleFactor)
    print("  safeArea top/left/bottom/right", i.top, i.left, i.bottom, i.right, "maxFPS", s.maximumFramesPerSecond)
    if #available(macOS 12.0, *) { print("  auxTopLeft", s.auxiliaryTopLeftArea ?? .zero, "auxTopRight", s.auxiliaryTopRightArea ?? .zero) }
    if let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID, let m = CGDisplayCopyDisplayMode(id) {
        print("  CGDisplayMode", m.width, "x", m.height, "pixels", m.pixelWidth, "x", m.pixelHeight, "refresh", m.refreshRate)
    }
}
print("menubar thickness", NSStatusBar.system.thickness)
