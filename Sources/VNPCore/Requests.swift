import Foundation

/// Does what the user asks of the servers, one thing at a time. The last press wins: it stops whatever is still under way.
@MainActor
public final class Requests {
    /// What is being done now.
    public private(set) var current: Server.Request?
    private var task: Task<Void, Never>?
    private let onChange: () -> Void
    private let limit: Duration

    /// `limit` is how long macOS may take to show that a request has begun.
    public init(limit: Duration = .seconds(3), onChange: @escaping () -> Void) {
        self.limit = limit
        self.onChange = onChange
    }

    /// `isDone` says whether macOS already shows what was asked for. Only then does the status speak for itself again;
    /// before that, the switch would jump back for a moment.
    public func start(_ request: Server.Request, action: @escaping @MainActor () async throws -> Void,
                      isDone: @escaping @MainActor () -> Bool, failed: @escaping @MainActor (any Error) async -> Void) {
        let previous = task
        previous?.cancel()
        current = request
        task = Task { [limit, onChange] in
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await action()
                let end = ContinuousClock.now + limit
                while !isDone(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
            } catch {
                // Stopped by a newer request, which says by itself how it went.
                guard !Task.isCancelled else { return }
                await failed(error)
            }
            guard !Task.isCancelled else { return }
            current = nil
            onChange()
        }
        onChange()
    }

    /// Waits until nothing is being done any more, also when something newer comes meanwhile.
    public func finish() async {
        while current != nil { await task?.value }
    }
}
