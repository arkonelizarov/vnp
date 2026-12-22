import Foundation

public enum Update {
    /// Installs once VNP is not in use, or not at all if auto-update is turned off meanwhile.
    @MainActor
    public static func whenUnused(isEnabled: @MainActor () -> Bool, mayRestart: @MainActor () -> Bool, pause: Duration = .seconds(1),
                                  check: @MainActor () async throws -> Void, install: @MainActor () throws -> Void) async throws {
        while isEnabled() {
            if mayRestart() {
                // Once more, because the wait may have been long: what is installed must be what was checked.
                try await check()
                // That took a moment too, and someone may have opened the window or turned auto-update off.
                if isEnabled(), mayRestart() { return try install() }
            }
            try await Task.sleep(for: pause)
        }
    }

    /// The app in an unpacked release. Nothing else may be there: what VNP did not expect, it does not trust.
    public static func app(named name: String, in folder: URL) throws -> URL {
        guard names(in: folder) == [name], let app = Unpack.app(named: name, in: folder) else {
            throw TunnelError("The download holds something other than \(name).")
        }
        return app
    }

    /// Not `FileManager`: it does not tell about files named “._something”.
    private static func names(in folder: URL) -> [String]? {
        guard let directory = opendir(folder.path) else { return nil }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// What is installed now. The copy that runs may be older: someone may have put a newer one in its place.
    public static func info(of installed: URL) throws -> AppInfo {
        guard let info = AppInfo(app: installed) else { throw TunnelError("VNP is no longer where it was opened.") }
        return info
    }

    /// Swaps the app in one step, if `app` is still newer than what is there in both version and build.
    /// If that fails, the installed copy stays as it was.
    public static func replace(_ installed: URL, with app: URL) throws {
        let now = try info(of: installed)
        guard let new = AppInfo(app: app) else { throw TunnelError("The download is not the expected version.") }
        guard now.version < new.version, now.build < new.build else { throw TunnelError("A newer version is already installed.") }
        _ = try FileManager.default.replaceItemAt(installed, withItemAt: app)
    }
}
