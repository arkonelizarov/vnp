import Foundation

/// Configs the extension could not delete at the time, such as when it did not answer. They hold keys, so VNP tries
/// again at the next start. Only their random numbers are noted here.
@MainActor
public struct Leftovers {
    private let defaults: UserDefaults
    private let key = "leftovers"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var all: [String] { defaults.object(forKey: key) as? [String] ?? [] }

    public func note(_ id: String) { defaults.set(all + [id], forKey: key) }

    /// Never touches a config that a server still uses.
    public func clean(inUse: [String], client: some ConfigKeeping) async {
        for id in all {
            if !inUse.contains(id) {
                do { try await client.remove(id: id) } catch {
                    Problem.note(error, while: "An old config could not be deleted yet.")
                    continue
                }
            }
            defaults.set(all.filter { $0 != id }, forKey: key)
        }
    }
}
