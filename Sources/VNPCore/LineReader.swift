import Foundation

/// Reads messages that end with a line break. However long a line is, no more than `limit` bytes of it are kept.
public final class LineReader {
    public enum Line: Equatable, Sendable { case text(Data), tooLong }

    private let limit: Int
    /// Waits for the next bytes. Nothing means the end.
    private let read: () -> Data
    private var buffer = Data()
    private var isSkipping = false

    public init(limit: Int = 65_536, read: @escaping () -> Data) {
        self.limit = limit
        self.read = read
    }

    /// Nil at the end. What came without a line break was cut off, so it does not count.
    public func next() -> Line? {
        while true {
            if let end = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[(end + 1)...])
                defer { isSkipping = false }
                return isSkipping || line.count > limit ? .tooLong : .text(line)
            }
            if buffer.count > limit { isSkipping = true }
            if isSkipping { buffer = Data() }
            let new = read()
            guard !new.isEmpty else { return nil }
            buffer += new
        }
    }
}
