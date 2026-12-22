import Foundation

/// Configs without a server: adding one was interrupted, or the extension did not answer when it should delete one.
/// They hold keys, so VNP deletes them at the next start. Only their random numbers are noted here.
@MainActor
public struct Leftovers {
    private let defaults: UserDefaults
    private let key = "leftovers"
    /// What is noted after that may belong to a server that is just being added.
    private let fromLastTime: [String]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        fromLastTime = defaults.object(forKey: key) as? [String] ?? []
    }

    public var all: [String] { defaults.object(forKey: key) as? [String] ?? [] }

    public func note(_ id: String) { defaults.set(all + [id], forKey: key) }
    public func forget(_ id: String) { defaults.set(all.filter { $0 != id }, forKey: key) }

    /// Never touches a config that a server still uses.
    public func clean(inUse: [String], client: some ConfigKeeping) async {
        for id in fromLastTime where all.contains(id) {
            if !inUse.contains(id) {
                do { try await client.remove(id: id) } catch {
                    Problem.note(error, while: "An old config could not be deleted yet.")
                    continue
                }
            }
            forget(id)
        }
    }
}
