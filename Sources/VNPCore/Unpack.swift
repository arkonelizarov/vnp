import Foundation

/// Unpacks a downloaded zip before its signature can be checked, so within limits of size and time.
public enum Unpack {
    public enum Failure: LocalizedError {
        case tooLarge, tooSlow, damaged

        public var errorDescription: String? {
            switch self {
            case .tooLarge: "The download is too large."
            case .tooSlow: "Unpacking the download took too long."
            case .damaged: "The download could not be unpacked."
            }
        }
    }

    /// `maxSize` is how many bytes the files may take together. After a failure the folder may hold a part of them.
    public static func zip(_ file: URL, to folder: URL, maxSize: Int, timeout: Duration = .seconds(60)) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", file.path, folder.path]
        try unzip.run()
        defer {
            // Nothing may be written any more once the caller removes the folder.
            if unzip.isRunning {
                kill(unzip.processIdentifier, SIGKILL)
                // Not `waitUntilExit`: here it sometimes never returned, although the process had ended.
                for _ in 0..<500 where unzip.isRunning { usleep(10_000) }
            }
        }
        let end = ContinuousClock.now + timeout
        while unzip.isRunning {
            guard try size(of: folder) <= maxSize else { throw Failure.tooLarge }
            guard .now < end else { throw Failure.tooSlow }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard unzip.terminationStatus == 0 else { throw Failure.damaged }
        guard try size(of: folder) <= maxSize else { throw Failure.tooLarge }
    }

    /// The app right inside the folder. A link with its name does not count: it could lead anywhere.
    public static func app(named name: String, in folder: URL) -> URL? {
        let app = folder.appending(path: name)
        let type = try? FileManager.default.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType
        return type == .typeDirectory ? app : nil
    }

    /// Removes what was unpacked, also folders that the archive made unreadable.
    public static func remove(_ folder: URL) {
        unlock(folder)
        try? FileManager.default.removeItem(at: folder)
    }

    private static func unlock(_ folder: URL) {
        // Links are not followed: they are not folders here.
        guard (try? FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType) == .typeDirectory else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] { unlock(folder.appending(path: name)) }
    }

    /// A folder that cannot be looked into could hold anything, so it counts as damaged.
    private static func size(of folder: URL) throws -> Int {
        var isHidden = false
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) { _, error in
            // Something that was just renamed or removed is no reason: the next look counts it.
            if (error as? CocoaError)?.code == .fileReadNoPermission { isHidden = true }
            return true
        }
        let size = files?.reduce(0) { $0 + ((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? 0
        guard !isHidden else { throw Failure.damaged }
        return size
    }
}
