// Usage: screenshot OUTPUT.png NUMBER_OF_SERVERS [off] [tip]. Draws the panel in light mode with a soft shadow.
import AppKit
import SwiftUI

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    NSApp.appearance = NSAppearance(named: .aqua)
    AppModel.count = Int(CommandLine.arguments[2]) ?? 1
    AppModel.connected = !CommandLine.arguments.contains("off")
    let view = NSHostingView(rootView: PanelView(model: AppModel(), hover: Hover(CommandLine.arguments.contains("tip") ? .update : nil)).environment(\.controlActiveState, .key))
    view.frame = NSRect(origin: .zero, size: view.fittingSize)
    // Into memory, so nothing appears on the screen.
    view.appearance = NSApp.appearance
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let size = view.bounds.size
    func bitmap(_ s: NSSize) -> NSBitmapImageRep {
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s.width * 2), pixelsHigh: Int(s.height * 2), bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        r.size = s
        return r
    }
    let shot = bitmap(size)
    view.cacheDisplay(in: view.bounds, to: shot)
    let margin = 60.0
    let out = bitmap(NSSize(width: size.width + 2 * margin, height: size.height + 2 * margin))
    let context = NSGraphicsContext(bitmapImageRep: out)!
    NSGraphicsContext.current = context
    let rect = NSRect(x: margin, y: margin, width: size.width, height: size.height)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14)
    context.cgContext.saveGState()
    context.cgContext.setShadow(offset: CGSize(width: 0, height: -16), blur: 40, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.windowBackgroundColor.set()
    shape.fill()
    context.cgContext.restoreGState()
    context.cgContext.saveGState()
    shape.addClip()
    shot.draw(in: rect)
    context.cgContext.restoreGState()
    NSColor.black.withAlphaComponent(0.15).set()
    shape.lineWidth = 0.5
    shape.stroke()
    try! out.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]))
}
