import Foundation
import os
import Security
import Testing
@testable import VNPCore

@Suite struct UpdateTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "vnp-" + UUID().uuidString)

    private func make(_ name: String, holding text: String) throws -> URL {
        let app = folder.appending(path: name)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try text.write(to: app.appending(path: "version"), atomically: true, encoding: .utf8)
        return app
    }

    private func write(_ version: String, build: String = "31", identifier: String = "com.example.vnp", into app: URL) throws {
        let info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleVersion": build]
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
    }

    @Test func takesOnlyTheAppThatWasPromised() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try make("VNP.test", holding: "new"), promised = try #require(Version("1.2.3"))
        #expect(!AppInfo.isExpected(app, identifier: "com.example.vnp", version: promised, after: 30))
        try write("1.2.3", into: app)
        #expect(AppInfo.isExpected(app, identifier: "com.example.vnp", version: promised, after: 30))
        #expect(!AppInfo.isExpected(app, identifier: "com.example.other", version: promised, after: 30))
        try write("1.2.2", into: app)
        #expect(!AppInfo.isExpected(app, identifier: "com.example.vnp", version: promised, after: 30))
        // The promised version with an old build number is an old build passed off as new.
        for old in ["31", "30", "1"] {
            try write("1.2.3", build: old, into: app)
            #expect(!AppInfo.isExpected(app, identifier: "com.example.vnp", version: promised, after: 31), "\(old)")
        }
        // Without a plain build number it is not known to be newer.
        for odd in ["", "0", "-32", "032", "32.1", "32 ", "abc"] {
            try write("1.2.3", build: odd, into: app)
            #expect(!AppInfo.isExpected(app, identifier: "com.example.vnp", version: promised, after: 31), "\(odd)")
        }
        try write("1.2.3", build: "32", into: app)
        #expect(AppInfo.isExpected(app, identifier: "com.example.vnp", version: promised, after: 31))
    }

    @Test func writesTheVersionLikeApple() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try make("VNP.test", holding: "new")
        try write("1.0.2", build: "12", into: app)
        #expect(AppInfo(app: app)?.label == "1.0.2 (12)" && AppInfo(app: app)?.build == 12)
        #expect(AppInfo.label(version: "1.0.0", build: 31) == "1.0.0 (31)")
        #expect(AppInfo.build("31") == 31 && AppInfo.build("0") == nil && AppInfo.build("+31") == nil && AppInfo.build("99999999999999999999") == nil)
    }

    @Test func takesNothingThatComesWithSomethingElse() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: (any Error).self) { try Update.app(named: "VNP.test", in: folder) }
        let app = try make("VNP.test", holding: "new")
        #expect(try Update.app(named: "VNP.test", in: folder).path == app.path)
        for name in ["._VNP.test", ".hidden", "Read me.txt"] {
            let extra = folder.appending(path: name)
            try Data().write(to: extra)
            #expect(throws: TunnelError.self, "\(name)") { try Update.app(named: "VNP.test", in: folder) }
            try FileManager.default.removeItem(at: extra)
        }
        #expect(throws: TunnelError.self) { try Update.app(named: "Other.test", in: folder) }
    }

    private func version(_ app: URL) -> String? { try? String(contentsOf: app.appending(path: "version"), encoding: .utf8) }

    @Test func takesOnlyANewerVersion() throws {
        let current = try #require(Version("0.5.4"))
        for newer in ["v0.5.5", "v0.5.10", "v0.6.0", "v1.0.0"] { #expect(try current < #require(Version(newer))) }
        for other in ["v0.5.4", "v0.5.3", "v0.4.9", "v0.0.0"] { #expect(try !(current < #require(Version(other)))) }
        #expect(Version("99999999999999999999") == nil && Version("1.2.3.4.5") == nil && Version("0.6.0-beta") == nil)
    }

    /// Only what can be tried without our certificate: Apple's own apps and unsigned ones must not pass.
    @Test func acceptsNobodyElsesSignature() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func check(_ app: String, _ text: String) throws -> OSStatus {
            var code: SecStaticCode?
            var requirement: SecRequirement?
            try #require(SecStaticCodeCreateWithPath(URL(filePath: app) as CFURL, [], &code) == errSecSuccess)
            try #require(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
            let file = try #require(code)
            return SecStaticCodeCheckValidity(file, [], requirement)
        }
        let apple = "/usr/bin/true", identifier = "com.apple.true"
        // Apple's own tool is sound and has this name, so what is refused below is the signer.
        #expect(try check(apple, "anchor apple generic and identifier \"\(identifier)\"") == errSecSuccess)
        #expect(try check(apple, Signature.requirement(identifier: identifier, team: "ABCDE12345")) == errSecCSReqFailed)
        let unsigned = try make("VNP.app", holding: "new").appending(path: "version").path
        #expect(try check(unsigned, Signature.requirement(identifier: "com.example.vnp", team: "ABCDE12345")) == errSecCSUnsigned)
    }

    @Test func asksForEverythingAtOnce() {
        let text = Signature.requirement(identifier: "com.example.vnp", team: "ABCDE12345")
        #expect(text.components(separatedBy: " and ") == [
            "anchor apple generic", "identifier \"com.example.vnp\"", "certificate leaf[subject.OU] = \"ABCDE12345\"",
            "certificate 1[field.1.2.840.113635.100.6.2.6] exists", "notarized",
        ])
    }

    @Test func replacesTheAppOrLeavesTheOldOne() throws {
        // Not called .app: macOS would remember such a copy as a real one.
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.appending(path: "locked").path)
            try? FileManager.default.removeItem(at: folder)
        }
        let installed = try make("VNP.test", holding: "old"), new = try make("new/VNP.test", holding: "new")
        try write("1.0.1", build: "32", into: new)
        // Without a version of its own it is not known to be older.
        #expect(throws: TunnelError.self) { try Update.replace(installed, with: new) }
        try write("1.0.0", into: installed)
        #expect(throws: (any Error).self) { try Update.replace(installed, with: folder.appending(path: "missing.test")) }
        #expect(version(installed) == "old")
        // A folder where nothing can be changed.
        let locked = try make("locked/VNP.test", holding: "old")
        try write("1.0.0", into: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.appending(path: "locked").path)
        #expect(throws: (any Error).self) { try Update.replace(locked, with: new) }
        #expect(version(locked) == "old" && version(new) == "new")
        // Someone has put this or a newer version there by hand, while the old one was still running.
        for already in ["1.0.1", "1.1.0"] {
            try write(already, into: installed)
            #expect(throws: TunnelError.self) { try Update.replace(installed, with: new) }
            #expect(version(installed) == "old" && version(new) == "new")
        }
        // An older version with this or a higher build number: one of the two did not grow.
        for already in ["32", "40"] {
            try write("1.0.0", build: already, into: installed)
            #expect(throws: TunnelError.self) { try Update.replace(installed, with: new) }
            #expect(version(installed) == "old" && version(new) == "new")
        }
        // A download without a plain build number of its own is not known to be newer.
        try write("1.0.0", into: installed)
        for odd in ["", "032", "abc"] {
            try write("1.0.1", build: odd, into: new)
            #expect(throws: TunnelError.self, "\(odd)") { try Update.replace(installed, with: new) }
            #expect(version(installed) == "old" && version(new) == "new")
        }
        try write("1.0.1", build: "32", into: new)
        try Update.replace(installed, with: new)
        #expect(version(installed) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["VNP.test", "locked", "new"])
    }

    @Test @MainActor func installsOnlyWhileAutoUpdateIsOn() async throws {
        var looks = 0, checks = 0, installs = 0
        // In use for a while, then free.
        try await Update.whenUnused(isEnabled: { true }, mayRestart: { looks += 1; return looks > 3 }, pause: .zero, check: { checks += 1 }, install: { installs += 1 })
        #expect(checks == 1 && installs == 1)
        // Turned off while it waits.
        looks = 0
        try await Update.whenUnused(isEnabled: { looks < 3 }, mayRestart: { looks += 1; return false }, pause: .zero, check: { checks += 1 }, install: { installs += 1 })
        #expect(checks == 1 && installs == 1)
        // Turned off during the last check.
        var isOn = true
        try await Update.whenUnused(isEnabled: { isOn }, mayRestart: { true }, pause: .zero, check: { isOn = false }, install: { installs += 1 })
        #expect(installs == 1)
        // The window is opened during the last check: it waits again and checks again.
        var isFree = true
        checks = 0
        try await Update.whenUnused(isEnabled: { true }, mayRestart: { defer { isFree = true }; return isFree }, pause: .zero,
                                    check: { checks += 1; isFree = checks > 1 }, install: { installs += 1 })
        #expect(checks == 2 && installs == 2)
        // What no longer passes is not installed.
        await #expect(throws: TunnelError.self) {
            try await Update.whenUnused(isEnabled: { true }, mayRestart: { true }, pause: .zero, check: { throw TunnelError("Changed.") }, install: { installs += 1 })
        }
        #expect(installs == 2)
    }

    @Test func keepsADownloadInItsFolder() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let inner = folder.appending(path: "inner"), zip = folder.appending(path: "up.zip"), out = folder.appending(path: "a/b")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try "x".write(to: folder.appending(path: "outside"), atomically: true, encoding: .utf8)
        try run("/usr/bin/zip", "-q", zip.path, "../outside", in: inner)
        // Refused or put inside: either is fine, as long as it does not get out.
        try? await Unpack.zip(zip, to: out, maxSize: 1_000_000)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "a/outside").path))

        // A link in place of the app could lead to anything on this Mac.
        let link = inner.appending(path: "VNP.app"), linked = folder.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        try run("/usr/bin/zip", "-q", "-y", folder.appending(path: "link.zip").path, "VNP.app", in: inner)
        try await Unpack.zip(folder.appending(path: "link.zip"), to: linked, maxSize: 1_000_000)
        #expect(FileManager.default.fileExists(atPath: linked.appending(path: "VNP.app").path))
        #expect(Unpack.app(named: "VNP.app", in: linked) == nil)
        #expect(Unpack.app(named: "Other.app", in: linked) == nil)
        _ = try make("real/VNP.app", holding: "new")
        #expect(Unpack.app(named: "VNP.app", in: folder.appending(path: "real")) != nil)
    }

    @Test func refusesAndRemovesALockedFolder() async throws {
        defer { Unpack.remove(folder) }
        let inner = folder.appending(path: "inner"), locked = inner.appending(path: "locked"), zip = folder.appending(path: "locked.zip")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(count: 100_000).write(to: locked.appending(path: "large"))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: locked.path)
        // Named one by one, because the folder cannot be listed.
        try run("/usr/bin/zip", "-q", zip.path, "locked", "locked/large", in: inner)
        let out = folder.appending(path: "out")
        await #expect(throws: Unpack.Failure.damaged) { try await Unpack.zip(zip, to: out, maxSize: 1000) }
        let mode = try FileManager.default.attributesOfItem(atPath: out.appending(path: "locked").path)[.posixPermissions] as? Int
        #expect(mode == 0o300)
        Unpack.remove(out)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        // A link inside does not lead the removal outside.
        let other = folder.appending(path: "other"), links = folder.appending(path: "links")
        for made in [other, links] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: other.path)
        try FileManager.default.createSymbolicLink(at: links.appending(path: "link"), withDestinationURL: other)
        Unpack.remove(links)
        #expect(!FileManager.default.fileExists(atPath: links.path))
        #expect(try FileManager.default.attributesOfItem(atPath: other.path)[.posixPermissions] as? Int == 0o500)
    }

    @Test func countsHiddenDataAndIgnoresRulesOfTheArchive() async throws {
        let inner = folder.appending(path: "inner"), file = inner.appending(path: "file"), zip = folder.appending(path: "hidden.zip"), out = folder.appending(path: "out")
        defer {
            try? run("/bin/chmod", "-R", "-N", folder.path)
            Unpack.remove(folder)
        }
        try FileManager.default.createDirectory(at: inner.appending(path: "kept"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        try Data("x".utf8).write(to: inner.appending(path: "kept/file"))
        try Data(count: 3_000_000).write(to: file.appending(path: "..namedfork/rsrc"))
        try run("/bin/chmod", "+a", "everyone deny delete,delete_child,writesecurity", inner.appending(path: "kept").path)
        try run("/usr/bin/ditto", "-c", "-k", "--rsrc", "--acl", "--sequesterRsrc", inner.path, zip.path)
        await #expect(throws: Unpack.Failure.tooLarge) { try await Unpack.zip(zip, to: out, maxSize: 1_000_000) }
        Unpack.remove(out)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        // Without the limit in the way, the rules must not survive either.
        try await Unpack.zip(zip, to: out, maxSize: 10_000_000)
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "kept/file").path))
        Unpack.remove(out)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    /// `FileManager` does not tell about files with such names.
    @Test func countsAndRemovesWhatMacOSDoesNotShow() async throws {
        defer { Unpack.remove(folder) }
        let inner = folder.appending(path: "inner"), out = folder.appending(path: "out")
        try FileManager.default.createDirectory(at: inner.appending(path: "._locked"), withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: inner.appending(path: "._large"))
        try Data("x".utf8).write(to: inner.appending(path: "._locked/file"))
        let large = folder.appending(path: "large.zip"), locked = folder.appending(path: "locked.zip")
        try run("/usr/bin/zip", "-q", large.path, "._large", in: inner)
        await #expect(throws: Unpack.Failure.tooLarge) { try await Unpack.zip(large, to: out, maxSize: 1_000_000) }
        try await Unpack.zip(large, to: out, maxSize: 3_000_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: inner.appending(path: "._locked").path)
        try run("/usr/bin/zip", "-q", locked.path, "._locked", "._locked/file", in: inner)
        await #expect(throws: Unpack.Failure.damaged) { try await Unpack.zip(locked, to: out, maxSize: 3_000_000) }
        Unpack.remove(out)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    /// It once hung now and then although the tool had long been stopped, and then VNP looked for no more updates.
    @Test func alwaysComesBackAfterStopping() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Nobody ever writes to this pipe, so every try has to be stopped.
        let pipe = folder.appending(path: "Never.zip")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let (stopped, continuation) = AsyncStream<Bool>.makeStream()
        // One thread stays free, so that the test can end even if all others hang.
        let lanes = max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 1)), tries = 400 / lanes
        let tasks = (0..<lanes).map { lane in
            Task.detached { [folder] in
                for number in 0..<tries where !Task.isCancelled {
                    do { try await Unpack.zip(pipe, to: folder.appending(path: "\(lane)-\(number)"), maxSize: 1000, timeout: .milliseconds(1)) } catch {
                        continuation.yield(error as? Unpack.Failure == .tooSlow)
                    }
                }
            }
        }
        defer { tasks.forEach { $0.cancel() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { continuation.finish() }
        var count = 0
        for await isRight in stopped {
            #expect(isRight)
            count += 1
            if count == lanes * tries { break }
        }
        #expect(count == lanes * tries)
    }

    @Test func readsOnlyAVersionOfItsOwnRepository() throws {
        let good = try Release(repository: "a/b", location: "https://github.com/a/b/releases/tag/v0.6.10")
        #expect(good.version == Version("0.6.10") && good.zip.absoluteString == "https://github.com/a/b/releases/download/v0.6.10/VNP.zip")
        for bad in ["http://github.com/a/b/releases/tag/v0.6.0", "https://example.com/a/b/releases/tag/v0.6.0", "https://github.com.example.com/a/b/releases/tag/v0.6.0",
                    "https://me@github.com/a/b/releases/tag/v0.6.0", "https://github.com:443/a/b/releases/tag/v0.6.0", "https://github.com/x/b/releases/tag/v0.6.0",
                    "https://github.com/a/x/releases/tag/v0.6.0", "/a/b/releases/tag/v0.6.0", "https://github.com/a/b/releases", "https://github.com/a/b/releases/tag/",
                    "https://github.com/a/b/releases/tag/v"] { #expect(throws: TunnelError.self, "\(bad)") { try Release(repository: "a/b", location: bad) } }
        for bad in ["", "v0.6.0", "0.6.0/", "0.6.0/../v0.7.0", "0.6.0?a", "0.6.0#a", "0.6.0 ", "0.6.0-beta", "0.6.", ".6", "0..6", "-1.0", "+1.0", "01.0", "1.2.3.4.5", "٣.0", "99999999999999999999"] {
            #expect(throws: TunnelError.self, "\(bad)") { try Release(repository: "a/b", location: "https://github.com/a/b/releases/tag/v" + bad) }
        }
    }

    private func session(_ answer: @escaping FakeInternet.Answering) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral, id = UUID().uuidString
        FakeInternet.answers.withLock { $0[id] = answer }
        configuration.protocolClasses = [FakeInternet.self]
        configuration.httpAdditionalHeaders = [FakeInternet.name: id]
        return URLSession(configuration: configuration)
    }

    @Test func asksForTheNewestVersion() async throws {
        let page = "https://github.com/a/b/releases/tag/v0.6.0"
        func latest(_ status: Int, _ headers: [String: String]) async throws -> Release {
            try await Release.latest(of: "a/b", in: session { request in
                let isRight = request.url?.absoluteString == "https://github.com/a/b/releases/latest" && request.httpMethod == "HEAD" && !request.httpShouldHandleCookies
                // Whoever goes there finds a page, not an answer.
                return isRight ? .init(status: status, headers: headers) : .init(status: request.url?.absoluteString == page ? 200 : 400)
            })
        }
        #expect(try await latest(302, ["Location": page]).version == Version("0.6.0"))
        for status in [200, 301, 303, 307, 308, 403, 404, 429, 500] { await #expect(throws: TunnelError.self, "\(status)") { try await latest(status, ["Location": page]) } }
        await #expect(throws: TunnelError.self) { try await latest(302, [:]) }
        await #expect(throws: TunnelError.self) { try await latest(302, ["Location": "https://github.com/x/b/releases/tag/v0.6.0"]) }
        await #expect(throws: URLError.self) { try await Release.latest(of: "a/b", in: session { _ in nil }) }
    }

    @Test func downloadsExactlyWhatWasAnnounced() async throws {
        let release = try Release(repository: "a/b", location: "https://github.com/a/b/releases/tag/v0.6.0")
        func download(_ length: String?, _ body: String = "hello", status: Int = 200) async throws -> Data {
            try await release.download(in: session { request in
                guard request.url == release.zip else { return .init(status: 400) }
                return .init(status: status, headers: length.map { ["Content-Length": $0] } ?? [:], body: Data(body.utf8))
            })
        }
        #expect(try await download("5") == Data("hello".utf8))
        for length in [nil, "0", "-5", "five", String(Release.maxSize + 1)] {
            await #expect(throws: TunnelError("The download has a wrong size."), "\(length ?? "none")") { try await download(length) }
        }
        await #expect(throws: TunnelError("The answer is too long.")) { try await download("4") }
        await #expect(throws: TunnelError("The download failed.")) { try await download("6") }
        await #expect(throws: TunnelError("GitHub did not answer.")) { try await download("5", status: 404) }
        // GitHub keeps the files elsewhere. Only https may lead there.
        func download(from place: String) async throws -> Data {
            try await release.download(in: session { request in
                request.url == release.zip ? .init(status: 302, headers: ["Location": place]) : .init(status: 200, headers: ["Content-Length": "5"], body: Data("hello".utf8))
            })
        }
        #expect(try await download(from: "https://example.com/file") == Data("hello".utf8))
        await #expect(throws: TunnelError("GitHub did not answer.")) { try await download(from: "http://example.com/file") }
        let offline = await #expect(throws: URLError.self) { try await release.download(in: session { _ in nil }) }
        #expect(offline?.code == .notConnectedToInternet)
    }

    @Test func followsOnlyWhereItMay() async throws {
        let from = try #require(URL(string: "https://github.com/a")), session = URLSession(configuration: .ephemeral), task = session.dataTask(with: from)
        let answer = try #require(HTTPURLResponse(url: from, statusCode: 302, httpVersion: nil, headerFields: nil))
        func follows(_ areFollowed: Bool, _ to: String) async throws -> Bool {
            await Redirects(areFollowed: areFollowed).urlSession(session, task: task, willPerformHTTPRedirection: answer, newRequest: URLRequest(url: try #require(URL(string: to)))) != nil
        }
        #expect(try await follows(true, "https://example.com/VNP.zip"))
        #expect(try await !follows(true, "http://example.com/VNP.zip"))
        #expect(try await !follows(true, "file:///etc/hosts"))
        #expect(try await !follows(false, "https://example.com/VNP.zip"))
    }

    @Test func passesOnABrokenConnection() async {
        let answer = AsyncThrowingStream<UInt8, any Error> { stream in
            stream.yield(7)
            stream.finish(throwing: URLError(.networkConnectionLost))
        }
        await #expect(throws: URLError.self) { try await Data(answer, limit: 10) }
    }
}

/// Answers instead of the real network.
private final class FakeInternet: URLProtocol {
    struct Answer { var status: Int, headers: [String: String] = [:], body = Data() }
    /// Nothing means that there is no internet.
    typealias Answering = @Sendable (URLRequest) -> Answer?
    static let name = "X-Test", answers = OSAllocatedUnfairLock<[String: Answering]>(initialState: [:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.name) ?? ""
        guard let answer = Self.answers.withLock({ $0[id] })?(request), let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if [301, 302, 303, 307, 308].contains(answer.status), let place = answer.headers["Location"].flatMap(URL.init) {
            // The same question at another place. Whether it is asked there is up to the app.
            var next = request
            next.url = place
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct StoredConfigTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "vnp-" + UUID().uuidString), id = UUID().uuidString

    /// The same happens when the disk is full: the new file cannot be written.
    @Test func keepsTheOldConfigWhenTheNewOneCannotBeWritten() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = ConfigStore(folder: folder)
        try store.save(conf(), id: id)
        let old = try store.load(id: id)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(throws: TunnelError.self) { try store.save(conf(interface: "MTU = 1380"), id: id) }
        #expect(throws: (any Error).self) { try store.remove(id: id) }
        #expect(try store.load(id: id) == old)
    }

    @Test func neitherUsesNorDeletesADamagedFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigStore(folder: folder), file = folder.appending(path: id + ".conf"), addresses = folder.appending(path: id + ".addresses")
        try store.save(conf(), id: id)
        try Data("{\"vpn.exa".utf8).write(to: addresses)
        #expect(try store.addresses(id: id).isEmpty)
        #expect(try store.remember(["vpn.example.com": "192.0.2.7"], id: id))
        for damage in [Data(), Data([0xFF, 0xFE]), Data(conf().utf8.prefix(40))] {
            try damage.write(to: file)
            #expect(throws: (any Error).self) { try store.load(id: id) }
            #expect(try Data(contentsOf: file) == damage)
        }
    }
}

/// Plays the extension and notes what reached it.
private final class FakeService: NSObject, NSXPCListenerDelegate, ConfigServiceProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var noted: [String] = []
    private var connections: [NSXPCConnection] = []
    /// Takes every question and never answers.
    var isSilent = false
    var calls: [String] { lock.withLock { noted } }
    /// Hangs up, so that a client that waits for ever fails its test instead of holding up all the others.
    func hangUp(after time: Duration) -> Task<Void, any Error> {
        Task {
            try await Task.sleep(for: time)
            for connection in lock.withLock({ connections }) { connection.invalidate() }
        }
    }
    private func note(_ call: String) { lock.withLock { noted.append(call) } }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ConfigServiceProtocol.self)
        connection.exportedObject = self
        lock.withLock { connections.append(connection) }
        connection.resume()
        return true
    }

    func hello(reply: @escaping @Sendable () -> Void) { note("hello"); if !isSilent { reply() } }
    func save(_ config: String, id: String, reply: @escaping @Sendable (String?) -> Void) { note("save"); reply(nil) }
    func remove(id: String, reply: @escaping @Sendable (String?) -> Void) { note("remove"); reply("It is stuck.") }
    func routesAllTraffic(id: String, reply: @escaping @Sendable (Bool, String?) -> Void) { note("routesAllTraffic"); reply(true, nil) }
    func hosts(id: String, reply: @escaping @Sendable ([String], String?) -> Void) { note("hosts"); reply(["vpn.example.com"], nil) }
    func remember(_ addresses: [String: String], id: String, reply: @escaping @Sendable (Bool, String?) -> Void) { note("remember"); reply(!addresses.isEmpty, nil) }
}

/// The test itself plays a program that is not signed by VNP's team, on either side.
@Suite struct StrangerTests {
    private static let vnp = ConfigClient.requirement(identifier: "com.example.vnp", team: "ABCDE12345")
    private let service = FakeService(), listener = NSXPCListener.anonymous()

    /// The app's side, talking to the fake extension. Without `requirement` it trusts anybody.
    private func client(_ requirement: String? = nil, app: String? = nil, limit: Duration = .seconds(10)) throws -> ConfigClient {
        listener.delegate = service
        if let app { listener.setConnectionCodeSigningRequirement(app) }
        listener.resume()
        let endpoint = Endpoint(listener.endpoint)
        return try ConfigClient(requirement: requirement ?? Self.anybody(), limit: limit) { NSXPCConnection(listenerEndpoint: endpoint.value) }
    }

    private struct Endpoint: @unchecked Sendable {
        let value: NSXPCListenerEndpoint
        init(_ value: NSXPCListenerEndpoint) { self.value = value }
    }

    /// Met by the program that runs the tests and by nothing else.
    private static func anybody() throws -> String {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        try #require(SecCodeCopySelf([], &code) == errSecSuccess)
        try #require(SecCodeCopyStaticCode(#require(code), [], &file) == errSecSuccess)
        try #require(SecCodeCopySigningInformation(#require(file), [], &info) == errSecSuccess)
        let name = try #require((info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String)
        return "identifier \"\(name)\""
    }

    @Test func getsThroughOnlyWithTheRightSignature() async throws {
        defer { listener.invalidate() }
        let client = try client()
        try await client.save(TunnelConfig(parsing: conf()), id: "")
        #expect(try await client.routesAllTraffic(id: ""))
        #expect(try await client.hosts(id: "") == ["vpn.example.com"])
        #expect(try await !client.remember([:], id: ""))
        await #expect(throws: TunnelError("It is stuck.")) { try await client.remove(id: "") }
        #expect(service.calls == ["save", "routesAllTraffic", "hosts", "remember", "remove"].flatMap { ["hello", $0] })
    }

    @Test(.timeLimit(.minutes(1))) func doesNotWaitForEverForAnAnswer() async throws {
        defer { listener.invalidate() }
        service.isSilent = true
        let client = try client(limit: .milliseconds(100)), start = ContinuousClock.now, rescue = service.hangUp(after: .seconds(30))
        defer { rescue.cancel() }
        await #expect(throws: TunnelError.self) { try await client.hosts(id: "") }
        #expect(ContinuousClock.now - start < .seconds(25))
        // Nothing but the greeting, which may not even have arrived in time.
        #expect(service.calls.allSatisfy { $0 == "hello" })
    }

    @Test func stopsWaitingWhenNobodyWantsTheAnswer() async throws {
        defer { listener.invalidate() }
        service.isSilent = true
        let client = try client(limit: .seconds(60)), start = ContinuousClock.now, rescue = service.hangUp(after: .seconds(30))
        defer { rescue.cancel() }
        let question = Task { try await client.hosts(id: "") }
        while service.calls.isEmpty, ContinuousClock.now - start < .seconds(4) { try await Task.sleep(for: .milliseconds(5)) }
        let cancelled = ContinuousClock.now
        question.cancel()
        await #expect(throws: (any Error).self) { try await question.value }
        #expect(ContinuousClock.now - cancelled < .seconds(25))
    }

    @Test func isRefusedByTheExtension() async throws {
        defer { listener.invalidate() }
        let client = try client(app: Self.vnp)
        await #expect(throws: TunnelError.self) { try await client.save(TunnelConfig(parsing: conf()), id: "") }
        #expect(service.calls.isEmpty)
    }

    @Test func getsNoConfigFromTheApp() async throws {
        defer { listener.invalidate() }
        let client = try client(Self.vnp)
        await #expect(throws: TunnelError.self) { try await client.save(TunnelConfig(parsing: conf()), id: "") }
        #expect(service.calls == ["hello"])
    }
}
