// An in-memory keychain with the handful of calls KeychainStore makes.
import Foundation
public typealias CFTypeRef = Any
public typealias CFDictionary = [String: Any]
public typealias CFString = String
public typealias OSStatus = Int32
public let errSecSuccess: OSStatus = 0, errSecItemNotFound: OSStatus = -25300
public let kSecClass = "class", kSecClassGenericPassword = "genp", kSecAttrService = "svce", kSecAttrAccount = "acct", kSecAttrAccessGroup = "agrp"
public let kSecAttrAccessible = "pdmn", kSecAttrAccessibleAfterFirstUnlock = "ck", kSecReturnData = "r_Data", kSecReturnAttributes = "r_Attributes"
public let kSecMatchLimit = "m_Limit", kSecMatchLimitOne = "m_LimitOne", kSecMatchLimitAll = "m_LimitAll", kSecValueData = "v_Data"
public let kSecUseDataProtectionKeychain = "nleg"
public let errSecMissingEntitlement: OSStatus = -34018, errSecInteractionNotAllowed: OSStatus = -25308, errSecNotAvailable: OSStatus = -25291, errSecNoSuchKeychain: OSStatus = -25294
private let lock = NSLock()
nonisolated(unsafe) private var items: [String: [String: Data]] = [:]
public func SecItemCopyMatching(_ q: CFDictionary, _ out: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    let service = items[q[kSecAttrService] as? String ?? ""] ?? [:]
    if q[kSecReturnAttributes] != nil {
        guard !service.isEmpty else { return errSecItemNotFound }
        out?.pointee = service.keys.map { [kSecAttrAccount: $0] as [String: Any] }; return errSecSuccess
    }
    guard let d = service[q[kSecAttrAccount] as? String ?? ""] else { return errSecItemNotFound }
    out?.pointee = d; return errSecSuccess
}
public func SecItemDelete(_ q: CFDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    return items[q[kSecAttrService] as! String]?.removeValue(forKey: q[kSecAttrAccount] as! String) == nil ? errSecItemNotFound : errSecSuccess
}
public func SecItemUpdate(_ q: CFDictionary, _ u: CFDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    let s = q[kSecAttrService] as! String, a = q[kSecAttrAccount] as! String
    guard items[s]?[a] != nil else { return errSecItemNotFound }
    items[s]![a] = (u[kSecValueData] as! Data); return errSecSuccess
}
public func SecItemAdd(_ q: CFDictionary, _ out: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    items[q[kSecAttrService] as! String, default: [:]][q[kSecAttrAccount] as! String] = (q[kSecValueData] as! Data); return errSecSuccess
}
