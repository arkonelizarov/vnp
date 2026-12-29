import Foundation

/// Messages that wait while one is dealt with. They are read ahead so that Claude can still take one back.
@MainActor
public final class Inbox {
    /// How many may wait. The rest stay in the pipe and not in memory.
    private let room: Int
    private var waiting: [LineReader.Line] = []
    private var isClosed = false
    private var current: MCPServer.ID?
    /// Claude has taken back the message that is being dealt with, and expects no answer any more.
    public private(set) var isCurrentTakenBack = false
    private var reader: CheckedContinuation<Void, Never>?
    private var worker: CheckedContinuation<Void, Never>?

    public init(room: Int = 16) { self.room = room }

    /// Returns once there is room for another one.
    public func put(_ line: LineReader.Line) async {
        if let id = MCPServer.takenBack(by: line) {
            waiting.removeAll { MCPServer.id(of: $0) == id }
            if id == current { isCurrentTakenBack = true }
            return
        }
        waiting.append(line)
        wake(&worker)
        while waiting.count >= room { await withCheckedContinuation { reader = $0 } }
    }

    /// There will be no more. Those that wait still count.
    public func close() {
        isClosed = true
        wake(&worker)
    }

    /// Nil at the end.
    public func next() async -> LineReader.Line? {
        current = nil
        isCurrentTakenBack = false
        while waiting.isEmpty {
            if isClosed { return nil }
            await withCheckedContinuation { worker = $0 }
        }
        let line = waiting.removeFirst()
        current = MCPServer.id(of: line)
        wake(&reader)
        return line
    }

    private func wake(_ one: inout CheckedContinuation<Void, Never>?) {
        one?.resume()
        one = nil
    }
}
