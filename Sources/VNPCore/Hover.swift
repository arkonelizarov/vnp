/// What the pointer is on, and whether its tooltip shows. Pressing hides the tooltip until the pointer comes back, so that
/// it does not cover what the press has brought up.
public struct Hover<Item: Equatable> {
    public private(set) var item: Item?
    private var isPressed = false
    public var tip: Item? { isPressed ? nil : item }

    public init(_ item: Item? = nil) { self.item = item }

    public mutating func move(_ item: Item, inside: Bool) {
        if inside {
            // Told once more about the same place, the pointer has not left it.
            if self.item != item { self = Hover(item) }
        } else if self.item == item {
            self = Hover()
        }
    }

    /// The keyboard presses too, with the pointer elsewhere.
    public mutating func press(_ item: Item) {
        if self.item == item { isPressed = true }
    }
}
