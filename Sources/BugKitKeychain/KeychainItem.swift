// One generic-password Keychain item: the shape every app of Igor's repeats (a pairing key, a paired device, a
// cloud key an extension reads). Its own product, Foundation and Security only, so a keyboard extension, which must
// not link BugKit (bug-kit#26, its 20 MB budget), can read a shared item too.
//
// Never log or describe an item's data: errors carry the Keychain call and its status, nothing else.

import Foundation

#if canImport(Security)
  import Security
#endif

/// When the item can be read.
public enum KeychainAccessibility: Sendable, Equatable {
  /// After the first unlock since boot; may move to a new device in an encrypted backup.
  case afterFirstUnlock
  /// After the first unlock since boot; never leaves this device.
  case afterFirstUnlockThisDeviceOnly
}

/// The Keychain refused a call: which call and its status. Never the item's data.
public struct KeychainError: Error, Equatable, Sendable, CustomStringConvertible {
  public let call: String
  public let status: Int32
  public init(call: String, status: Int32) {
    self.call = call
    self.status = status
  }
  public var description: String { "\(call) \(status)" }
}

/// The Keychain operations and default access group. Queries use the `kSec…` attribute names.
public protocol KeychainBackend: AnyObject, Sendable {
  func defaultAccessGroup() throws -> String
  func copyData(_ query: [String: Any]) -> (status: Int32, data: Data?)
  func add(_ attributes: [String: Any]) -> Int32
  func update(_ query: [String: Any], _ changes: [String: Any]) -> Int32
  func delete(_ query: [String: Any]) -> Int32
}

/// Status codes, as `Security` defines them (spelled out so the type compiles where `Security` is absent).
public enum KeychainStatus {
  public static let success: Int32 = 0  // errSecSuccess
  public static let itemNotFound: Int32 = -25300  // errSecItemNotFound
  public static let duplicateItem: Int32 = -25299  // errSecDuplicateItem
}

/// One item: `service` + `account`, in `accessGroup` (nil: the app's default group).
public struct KeychainItem: Sendable {
  public let service: String
  public let account: String
  public let accessGroup: String?
  public let accessibility: KeychainAccessibility
  private let backend: KeychainBackend

  public init(
    service: String, account: String, accessGroup: String? = nil,
    accessibility: KeychainAccessibility = .afterFirstUnlockThisDeviceOnly,
    backend: KeychainBackend
  ) {
    self.service = service
    self.account = account
    self.accessGroup = accessGroup
    self.accessibility = accessibility
    self.backend = backend
  }

  #if canImport(Security)
    public init(
      service: String, account: String, accessGroup: String? = nil,
      accessibility: KeychainAccessibility = .afterFirstUnlockThisDeviceOnly
    ) {
      self.init(
        service: service, account: account, accessGroup: accessGroup, accessibility: accessibility,
        backend: SystemKeychain.shared)
    }
  #endif

  private func query() throws -> [String: Any] {
    let group = try accessGroup ?? backend.defaultAccessGroup()
    return [
      KeychainKey.secClass: KeychainKey.genericPassword,
      KeychainKey.service: service,
      KeychainKey.account: account,
      KeychainKey.accessGroup: group,
      KeychainKey.useDataProtectionKeychain: true,
    ]
  }

  private func valueAttributes(_ data: Data) -> [String: Any] {
    [KeychainKey.valueData: data, KeychainKey.accessible: KeychainKey.accessibleValue(accessibility)]
  }

  /// The item's data, or nil when it is absent or unreadable (locked, no entitlement, no Full Access).
  public func read() -> Data? {
    guard var lookup = try? query() else { return nil }
    lookup[KeychainKey.returnData] = true
    let (status, data) = backend.copyData(lookup)
    return status == KeychainStatus.success ? data : nil
  }

  /// The item's data as UTF-8 text.
  public func readString() -> String? { read().flatMap { String(data: $0, encoding: .utf8) } }

  /// Makes the item hold `data`: updates it in place, so a refused write leaves the old value; adds it when absent.
  public func write(_ data: Data) throws {
    let query = try query()
    let values = valueAttributes(data)
    let updated = backend.update(query, values)
    if updated == KeychainStatus.success { return }
    guard updated == KeychainStatus.itemNotFound else { throw KeychainError(call: "SecItemUpdate", status: updated) }
    let added = backend.add(query.merging(values) { $1 })
    if added != KeychainStatus.success { throw KeychainError(call: "SecItemAdd", status: added) }
  }

  /// `write` for text; an empty string removes the item.
  public func write(string: String) throws {
    guard !string.isEmpty else { return try remove() }
    try write(Data(string.utf8))
  }

  /// Adds the item only if it is absent: true when added, false when one was already there.
  public func insertIfAbsent(_ data: Data) throws -> Bool {
    let added = backend.add(try query().merging(valueAttributes(data)) { $1 })
    if added == KeychainStatus.duplicateItem { return false }
    if added != KeychainStatus.success { throw KeychainError(call: "SecItemAdd", status: added) }
    return true
  }

  /// Removes the item; absent is not an error.
  public func remove() throws {
    let deleted = backend.delete(try query())
    guard deleted == KeychainStatus.success || deleted == KeychainStatus.itemNotFound else {
      throw KeychainError(call: "SecItemDelete", status: deleted)
    }
  }
}

/// The `kSec…` attribute names, as strings, so the memory backend and the tests share them with the real one.
public enum KeychainKey {
  public static let secClass = "class"  // kSecClass
  public static let genericPassword = "genp"  // kSecClassGenericPassword
  public static let service = "svce"  // kSecAttrService
  public static let account = "acct"  // kSecAttrAccount
  public static let accessGroup = "agrp"  // kSecAttrAccessGroup
  public static let accessible = "pdmn"  // kSecAttrAccessible
  public static let valueData = "v_Data"  // kSecValueData
  public static let returnData = "r_Data"  // kSecReturnData
  public static let returnAttributes = "r_Attributes"  // kSecReturnAttributes
  public static let useDataProtectionKeychain = "nleg"  // kSecUseDataProtectionKeychain
  public static func accessibleValue(_ a: KeychainAccessibility) -> String {
    switch a {
    case .afterFirstUnlock: return "ck"  // kSecAttrAccessibleAfterFirstUnlock
    case .afterFirstUnlockThisDeviceOnly: return "cku"  // kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    }
  }
}

#if canImport(Security)
  /// The real Keychain.
  public final class SystemKeychain: KeychainBackend, @unchecked Sendable {
    public static let shared = SystemKeychain()

    public func defaultAccessGroup() throws -> String {
      var probe: [String: Any] = [
        KeychainKey.secClass: KeychainKey.genericPassword,
        KeychainKey.service: "BugKitKeychain.defaultAccessGroup",
        KeychainKey.account: UUID().uuidString,
        KeychainKey.useDataProtectionKeychain: true,
      ]
      let attributes = probe.merging([
        KeychainKey.valueData: Data([0]),
        KeychainKey.accessible: KeychainKey.accessibleValue(.afterFirstUnlockThisDeviceOnly),
        KeychainKey.returnAttributes: true,
      ]) { $1 }
      var result: CFTypeRef?
      let added = SecItemAdd(attributes as CFDictionary, &result)
      guard added == errSecSuccess else { throw KeychainError(call: "SecItemAdd", status: added) }
      guard let group = (result as? [String: Any])?[KeychainKey.accessGroup] as? String, !group.isEmpty else {
        throw KeychainError(call: "SecItemAdd", status: errSecMissingEntitlement)
      }
      probe[KeychainKey.accessGroup] = group
      let deleted = delete(probe)
      guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
        throw KeychainError(call: "SecItemDelete", status: deleted)
      }
      return group
    }

    public func copyData(_ query: [String: Any]) -> (status: Int32, data: Data?) {
      var item: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &item)
      return (status, item as? Data)
    }
    public func add(_ attributes: [String: Any]) -> Int32 { SecItemAdd(attributes as CFDictionary, nil) }
    public func update(_ query: [String: Any], _ changes: [String: Any]) -> Int32 {
      SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }
    public func delete(_ query: [String: Any]) -> Int32 { SecItemDelete(query as CFDictionary) }
  }
#endif

/// A Keychain in memory, keyed by service, account and access group: for tests and previews. `refuse` makes the
/// next call of a kind fail with a status, to test a refused write.
public final class MemoryKeychain: KeychainBackend, @unchecked Sendable {
  private struct Key: Hashable {
    let service: String
    let account: String
    let group: String
  }
  private let defaultGroup: String
  private let lock = NSLock()
  private var items: [Key: Data] = [:]
  private var refusals: [String: Int32] = [:]

  public init(defaultAccessGroup: String = "memory.default") {
    defaultGroup = defaultAccessGroup
  }

  public func defaultAccessGroup() -> String { defaultGroup }

  /// The next `call` ("add", "update", "delete", "copy") returns `status` instead.
  public func refuse(_ call: String, with status: Int32) { lock.withLock { refusals[call] = status } }

  private func key(_ q: [String: Any]) -> Key {
    Key(
      service: q[KeychainKey.service] as? String ?? "", account: q[KeychainKey.account] as? String ?? "",
      group: q[KeychainKey.accessGroup] as? String ?? defaultGroup)
  }

  private func refused(_ call: String) -> Int32? { refusals.removeValue(forKey: call) }

  public func copyData(_ query: [String: Any]) -> (status: Int32, data: Data?) {
    lock.withLock {
      if let s = refused("copy") { return (s, nil) }
      guard let item = items[key(query)] else { return (KeychainStatus.itemNotFound, nil) }
      return (KeychainStatus.success, item)
    }
  }

  public func add(_ attributes: [String: Any]) -> Int32 {
    lock.withLock {
      if let s = refused("add") { return s }
      let k = key(attributes)
      if items[k] != nil { return KeychainStatus.duplicateItem }
      guard let data = attributes[KeychainKey.valueData] as? Data else { return -50 }  // errSecParam
      items[k] = data
      return KeychainStatus.success
    }
  }

  public func update(_ query: [String: Any], _ changes: [String: Any]) -> Int32 {
    lock.withLock {
      if let s = refused("update") { return s }
      let k = key(query)
      guard items[k] != nil else { return KeychainStatus.itemNotFound }
      if let data = changes[KeychainKey.valueData] as? Data { items[k] = data }
      return KeychainStatus.success
    }
  }

  public func delete(_ query: [String: Any]) -> Int32 {
    lock.withLock {
      if let s = refused("delete") { return s }
      return items.removeValue(forKey: key(query)) == nil ? KeychainStatus.itemNotFound : KeychainStatus.success
    }
  }
}
