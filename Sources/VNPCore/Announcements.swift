/// Picks what VoiceOver should say by itself: a new state or a new message, and neither of them twice.
public struct Announcements {
    private var state: String?
    private var message: String?

    public init() {}

    /// `state` is nil until it is known. The first one is no news.
    public mutating func next(state: String?, message: String?) -> String? {
        var news: [String] = []
        if let state {
            if let last = self.state, last != state { news.append(state) }
            self.state = state
        }
        if let message, message != self.message { news.append(message) }
        self.message = message
        return news.isEmpty ? nil : news.joined(separator: ", ")
    }
}
