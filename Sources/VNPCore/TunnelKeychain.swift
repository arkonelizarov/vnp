import Foundation
import Security

/// Where VNP 0.2 kept its configs. Only used to move them to the system extension.
enum TunnelKeychain {
    static func load(reference: Data) throws -> String {
        var query = item(reference)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(query as CFDictionary, &result))
        guard let data = result as? Data else { throw TunnelError("Could not read the config.") }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(reference: Data) throws {
        let status = SecItemDelete(item(reference) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func item(_ reference: Data) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecValuePersistentRef: reference, kSecUseDataProtectionKeychain: true]
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}
