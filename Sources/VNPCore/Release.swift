import Foundation

extension Data {
    /// Collects an answer from the network and stops as soon as it is longer than it may be.
    public init<Bytes: AsyncSequence>(_ bytes: Bytes, limit: Int) async throws where Bytes.Element == UInt8 {
        self.init()
        for try await byte in bytes {
            guard count < limit else { throw TunnelError("The answer is too long.") }
            append(byte)
        }
    }
}

/// The newest release on GitHub. Its address comes from this app; GitHub's answer only names the version.
/// `api.github.com` is not asked: it allows 60 questions an hour for everybody behind one address.
public struct Release: Equatable, Sendable {
    public let version: Version
    public let zip: URL
    /// VNP is about 2 MB. Anything far larger is not VNP.
    public static let maxSize = 50_000_000

    /// `location` is where `releases/latest` leads. It must be exactly the page of a version in the same repository.
    public init(repository: String, location: String) throws {
        let releases = "https://github.com/\(repository)/releases"
        let page = releases + "/tag/v"
        let name = String(location.dropFirst(page.count))
        guard location.hasPrefix(page), let version = Version(name), version.description == name,
              let zip = URL(string: "\(releases)/download/v\(name)/VNP.zip") else { throw TunnelError("GitHub named no version.") }
        self.version = version
        self.zip = zip
    }

    /// Asks where the newest release is, without going there.
    public static func latest(of repository: String, in session: URLSession) async throws -> Release {
        guard let url = URL(string: "https://github.com/\(repository)/releases/latest") else { throw TunnelError("The address is wrong.") }
        var request = URLRequest(fresh: url)
        request.httpMethod = "HEAD"
        let (bytes, response) = try await session.bytes(for: request, delegate: Redirects(areFollowed: false))
        bytes.task.cancel()
        guard let response = response as? HTTPURLResponse, response.statusCode == 302,
              let location = response.value(forHTTPHeaderField: "Location") else { throw TunnelError("GitHub did not answer.") }
        return try Release(repository: repository, location: location)
    }

    /// The whole zip, exactly as long as GitHub says before it starts.
    public func download(in session: URLSession) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: URLRequest(fresh: zip), delegate: Redirects(areFollowed: true))
        // Leaving early, for any reason, also ends the download.
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TunnelError("GitHub did not answer.") }
        // Unknown is -1.
        guard (1...Int64(Self.maxSize)).contains(response.expectedContentLength) else { throw TunnelError("The download has a wrong size.") }
        let size = Int(response.expectedContentLength), data = try await Data(bytes, limit: size)
        guard data.count == size else { throw TunnelError("The download failed.") }
        return data
    }
}

private extension URLRequest {
    /// Without cookies, and not from a cache: there an answer may be a minute old.
    init(fresh url: URL) {
        self.init(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        httpShouldHandleCookies = false
        // Packed on the way, it would have another length.
        setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    }
}

/// Follows an answer that leads elsewhere only where that is wanted, and only to https.
final class Redirects: NSObject, URLSessionTaskDelegate {
    private let areFollowed: Bool
    init(areFollowed: Bool) { self.areFollowed = areFollowed }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        areFollowed && request.url?.scheme == "https" ? request : nil
    }
}

/// When an update may replace the app: not while someone uses its window.
public enum Idle {
    /// An open window that nobody has touched for this long does not hold back an update.
    public static let patience: TimeInterval = 300

    /// `untouched` is how long ago the window was used, `isAsking` whether a question such as a file dialog is open.
    public static func mayRestart(isWindowOpen: Bool, untouched: TimeInterval, isAsking: Bool) -> Bool {
        !isAsking && (!isWindowOpen || untouched >= patience)
    }
}
