import Foundation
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

    private func version(_ app: URL) -> String? { try? String(contentsOf: app.appending(path: "version"), encoding: .utf8) }

    @Test func takesOnlyANewerVersion() throws {
        let current = try #require(Version("0.5.4"))
        for newer in ["v0.5.5", "v0.5.10", "v0.6.0", "v1"] { #expect(try current < #require(Version(newer))) }
        for other in ["v0.5.4", "v0.5.4.0", "v0.5.3", "v0.4.9", "v0"] { #expect(try !(current < #require(Version(other)))) }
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
        #expect(throws: (any Error).self) { try Update.replace(installed, with: folder.appending(path: "missing.test")) }
        #expect(version(installed) == "old")
        // A folder where nothing can be changed.
        let locked = try make("locked/VNP.test", holding: "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.appending(path: "locked").path)
        #expect(throws: (any Error).self) { try Update.replace(locked, with: new) }
        #expect(version(locked) == "old" && version(new) == "new")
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

    @Test func reportsWhyNothingCame() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeInternet.self]
        let session = URLSession(configuration: configuration)
        func fetch(_ path: String) async throws -> Data { try await session.fetch(URLRequest(url: #require(URL(string: "https://example.com/\(path)"))), limit: 5) }
        #expect(try await fetch("good") == Data("hello".utf8))
        let offline = await #expect(throws: URLError.self) { try await fetch("offline") }
        #expect(offline?.code == .notConnectedToInternet)
        await #expect(throws: TunnelError("GitHub did not answer.")) { try await fetch("missing") }
        await #expect(throws: TunnelError("The answer is too long.")) { try await fetch("long") }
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
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.lastPathComponent != "offline",
              let response = HTTPURLResponse(url: url, statusCode: url.lastPathComponent == "missing" ? 404 : 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((url.lastPathComponent == "long" ? "hello!" : "hello").utf8))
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
    var calls: [String] { lock.withLock { noted } }
    private func note(_ call: String) { lock.withLock { noted.append(call) } }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ConfigServiceProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func hello(reply: @escaping @Sendable () -> Void) { note("hello"); reply() }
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
    private func client(_ requirement: String? = nil, app: String? = nil) throws -> ConfigClient {
        listener.delegate = service
        if let app { listener.setConnectionCodeSigningRequirement(app) }
        listener.resume()
        let endpoint = Endpoint(listener.endpoint)
        return try ConfigClient(requirement: requirement ?? Self.anybody()) { NSXPCConnection(listenerEndpoint: endpoint.value) }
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
