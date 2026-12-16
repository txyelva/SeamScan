import AppKit
import SwiftUI

@main
struct SeamScanMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(appDelegate: appDelegate)
        } label: {
            Image(nsImage: Self.ribbon).accessibilityLabel("天衣无缝")
        }
        .commands { ImportFromDevicesCommands() }
    }

    private static let ribbon: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 16, y: 15))
            path.curve(to: NSPoint(x: 4, y: 10), controlPoint1: NSPoint(x: 14, y: 18),
                       controlPoint2: NSPoint(x: 1.5, y: 14))
            path.curve(to: NSPoint(x: 14, y: 6.5), controlPoint1: NSPoint(x: 6, y: 7),
                       controlPoint2: NSPoint(x: 12, y: 8.3))
            path.curve(to: NSPoint(x: 4, y: 3), controlPoint1: NSPoint(x: 16, y: 4.6),
                       controlPoint2: NSPoint(x: 9, y: 2))
            path.curve(to: NSPoint(x: 16, y: 9), controlPoint1: NSPoint(x: 1, y: 4.5),
                       controlPoint2: NSPoint(x: 20, y: 3.6))
            path.curve(to: NSPoint(x: 6, y: 12), controlPoint1: NSPoint(x: 14, y: 11),
                       controlPoint2: NSPoint(x: 9, y: 10.3))
            path.curve(to: NSPoint(x: 16, y: 15), controlPoint1: NSPoint(x: 2.5, y: 14),
                       controlPoint2: NSPoint(x: 18.5, y: 12.5))
            path.close()
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
