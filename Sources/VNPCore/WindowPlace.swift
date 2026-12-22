import CoreGraphics

/// Where the window goes: under the menu bar icon, or in the top right corner of the main screen when the icon
/// cannot be seen. macOS and the user may hide it.
public enum WindowPlace {
    public struct Screen: Sendable {
        let frame: CGRect
        /// Without the menu bar and the Dock.
        let visible: CGRect
        public init(frame: CGRect, visible: CGRect) {
            self.frame = frame
            self.visible = visible
        }
    }

    /// Always whole on one screen, as long as it fits. The first of the screens is the main one.
    public static func frame(for size: CGSize, under icon: CGRect?, on screens: [Screen]) -> CGRect {
        let found = icon.flatMap { icon in
            // Only in the menu bar: for a moment macOS puts a new icon in the bottom corner of the screen.
            screens.first { $0.frame.contains(CGPoint(x: icon.midX, y: icon.midY)) && icon.maxY >= $0.visible.maxY }.map { (icon, $0.visible) }
        }
        guard let area = found?.1 ?? screens.first?.visible else { return CGRect(origin: .zero, size: size) }
        let x = found.map { $0.0.midX - size.width / 2 } ?? .infinity
        let top = min(found?.0.minY ?? .infinity, area.maxY) - 6
        return CGRect(x: max(min(x, area.maxX - size.width - 8), area.minX + 8), y: max(top - size.height, area.minY),
                      width: size.width, height: size.height)
    }
}
