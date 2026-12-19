import AppKit
import Security
import VNPCore

/// Installs new releases from GitHub by itself. A download is used only if it is signed with the
/// same team's Developer ID, notarized by Apple and newer than this copy; otherwise it is ignored.
@MainActor
final class Updater {
    /// Tells the new copy that no person opened it, so its window stays closed.
    static let quietly = "--quietly"
    private let repository: String
    private let team: String
    private let bundleID = Bundle.main.bundleIdentifier ?? ""
    private let current = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? Version("0")!
    private let session: URLSession = {
        // Keeps no cache or cookies on the Mac.
        let configuration = URLSessionConfiguration.ephemeral
        // However slowly the answer comes, a check ends.
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()
    private var isRunning = false
    private var clearing: Task<Void, Never>?
    private var isEnabled: @MainActor () -> Bool = { false }
    private var mayRestart: @MainActor () -> Bool = { false }
    /// What the updater is doing, in a few words, or nil when there is nothing to say.
    var onNote: (String?) -> Void = { _ in }

    init(repository: String, team: String) {
        self.repository = repository
        self.team = team
    }

    /// Checks a minute after launch and then every hour, while `isEnabled` says so.
    func start(isEnabled: @escaping @MainActor () -> Bool, mayRestart: @escaping @MainActor () -> Bool) {
        self.isEnabled = isEnabled
        self.mayRestart = mayRestart
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while let self {
                await self.check()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Looks for a newer release right now and installs it.
    func check() async {
        guard !repository.isEmpty, !team.isEmpty, isEnabled(), !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        clearing?.cancel()
        onNote("Checking…")
        let folder = FileManager.default.temporaryDirectory.appending(path: "VNP-update-" + UUID().uuidString)
        defer { Unpack.remove(folder) }
        do {
            let release = try await latestRelease()
            if current < release.version {
                // Also when macOS runs a fresh download from a read-only place.
                guard FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path) else {
                    onNote("Move VNP to Applications to update")
                    return
                }
                onNote("Updating to \(release.version)…")
                let app = try await download(release, to: folder)
                try await verify(app, version: release.version)
                try await Update.whenUnused(isEnabled: isEnabled, mayRestart: mayRestart) {
                    try await self.verify(app, version: release.version)
                } install: {
                    try self.install(app, downloadedTo: folder)
                }
                onNote(nil)
                return
            }
            onNote("Up to date · \(current)")
        } catch {
            // Tried again at the next check; nothing the user must do.
            NSLog("VNP update failed: %@", error.localizedDescription)
            onNote("Could not update")
        }
        // The result stays for a moment; a new check does not have to wait for it.
        clearing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.onNote(nil) }
        }
    }

    private func latestRelease() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return try Release(json: try await session.fetch(request, limit: 1_000_000))
    }

    /// Off the main thread, like `verify`: both take a while.
    nonisolated private func download(_ release: Release, to folder: URL) async throws -> URL {
        let zip = try await session.fetch(URLRequest(url: release.zip), limit: release.size)
        guard zip.count == release.size else { throw TunnelError("The download failed.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "VNP.zip")
        try zip.write(to: file)
        let unpacked = folder.appending(path: "unpacked")
        // VNP takes about 4 MB. Anything far larger is not VNP.
        try await Unpack.zip(file, to: unpacked, maxSize: 200_000_000)
        guard let app = Unpack.app(named: "VNP.app", in: unpacked) else { throw TunnelError("The download is not a VNP app.") }
        return app
    }

    /// Same identifier, same team, Developer ID, notarized, every nested part intact, and the version
    /// the release promised.
    nonisolated private func verify(_ app: URL, version: Version) async throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let text = Signature.requirement(identifier: bundleID, team: team)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw TunnelError("Could not check the download.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw TunnelError("The download is not signed by VNP's developer.")
        }
        guard let info = AppInfo(app: app), info.identifier == bundleID, info.version == version else {
            throw TunnelError("The download is not the expected version.")
        }
    }

    /// Swaps the app in place and opens the new copy quietly, once this one is gone. The new copy
    /// then updates the network extension.
    private func install(_ app: URL, downloadedTo folder: URL) throws {
        let installed = Bundle.main.bundleURL
        try Update.replace(installed, with: app)
        let reopen = Process()
        reopen.executableURL = URL(filePath: "/bin/sh")
        reopen.arguments = ["-c", Reopen.script(), installed.path, String(ProcessInfo.processInfo.processIdentifier), Self.quietly]
        try reopen.run()
        // Quitting skips the usual cleanup.
        Unpack.remove(folder)
        NSApp.terminate(nil)
    }
}
