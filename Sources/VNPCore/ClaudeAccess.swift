import Foundation
import Security

/// Whether Claude may turn the VPN on and off. Off until the person turns it on in the window.
///
/// Kept in the keychain and not in the settings: any program can change those, but only an app with VNP's signature can
/// write to this keychain group.
public struct ClaudeAccess {
    /// The keychain of macOS, something made up in the tests.
    struct Keychain {
        var copy: (CFDictionary) -> (OSStatus, Data?) = { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query, &result)
            return (status, result as? Data)
        }
        var add: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
        var delete: (CFDictionary) -> OSStatus = { SecItemDelete($0) }
    }

    private static let yes = Data("on".utf8)
    private let item: [CFString: Any]
    private let keychain: Keychain

    public init(team: String, bundleID: String) { self.init(group: "\(team).\(bundleID)", keychain: Keychain()) }

    init(group: String, keychain: Keychain) {
        item = [kSecClass: kSecClassGenericPassword, kSecAttrService: "Claude access", kSecAttrAccount: "VNP",
                kSecAttrAccessGroup: group, kSecUseDataProtectionKeychain: true]
        self.keychain = keychain
    }

    /// Anything but a clear yes is a no.
    public var isOn: Bool {
        let (status, data) = keychain.copy(item.merging([kSecReturnData: true]) { $1 } as CFDictionary)
        return status == errSecSuccess && data == Self.yes
    }

    public func set(_ isOn: Bool) throws {
        let status = keychain.delete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
        guard isOn else { return }
        // Stays on this Mac.
        let new: [CFString: Any] = [kSecValueData: Self.yes, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                    kSecAttrSynchronizable: false]
        try check(keychain.add(item.merging(new) { $1 } as CFDictionary))
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}
