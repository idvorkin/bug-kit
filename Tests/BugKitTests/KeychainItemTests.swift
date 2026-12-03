// S4: one KeychainItem for every app's generic-password item. The attribute names are checked against Apple's own
// Security constants (the oracle); the behaviour runs against MemoryKeychain, which keeps what a real Keychain
// would and can refuse a call.

import BugKitKeychain
import Foundation
import Testing

@testable import BugKit

#if canImport(Security)
  import Security

  @Test func keychainKeysAreApplesConstants() {
    #expect(KeychainKey.secClass == kSecClass as String)
    #expect(KeychainKey.genericPassword == kSecClassGenericPassword as String)
    #expect(KeychainKey.service == kSecAttrService as String)
    #expect(KeychainKey.account == kSecAttrAccount as String)
    #expect(KeychainKey.accessGroup == kSecAttrAccessGroup as String)
    #expect(KeychainKey.accessible == kSecAttrAccessible as String)
    #expect(KeychainKey.valueData == kSecValueData as String)
    #expect(KeychainKey.returnData == kSecReturnData as String)
    #expect(KeychainKey.returnAttributes == kSecReturnAttributes as String)
    #expect(KeychainKey.useDataProtectionKeychain == kSecUseDataProtectionKeychain as String)
    #expect(KeychainKey.accessibleValue(.afterFirstUnlock) == kSecAttrAccessibleAfterFirstUnlock as String)
    #expect(
      KeychainKey.accessibleValue(.afterFirstUnlockThisDeviceOnly)
        == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    #expect(KeychainStatus.success == errSecSuccess)
    #expect(KeychainStatus.itemNotFound == errSecItemNotFound)
    #expect(KeychainStatus.duplicateItem == errSecDuplicateItem)
  }
#endif

private final class CheckingKeychain: KeychainBackend {
  private let memory = MemoryKeychain(defaultAccessGroup: "T.com.example.app")
  private let expectedGroup: String
  private let expectedAccessibility: String

  init(group: String, accessibility: String) {
    expectedGroup = group
    expectedAccessibility = accessibility
  }

  func defaultAccessGroup() -> String {
    #expect(expectedGroup == "T.com.example.app")
    return memory.defaultAccessGroup()
  }

  private func check(_ query: [String: Any]) {
    #expect(query["class"] as? String == "genp")
    #expect(query["svce"] as? String == "com.example.credentials")
    #expect(query["acct"] as? String == "deepgram")
    #expect(query["agrp"] as? String == expectedGroup)
    #expect(query["nleg"] as? Bool == true)
  }

  func copyData(_ query: [String: Any]) -> (status: Int32, data: Data?) {
    check(query)
    #expect(query["r_Data"] as? Bool == true)
    return memory.copyData(query)
  }

  func add(_ attributes: [String: Any]) -> Int32 {
    check(attributes)
    #expect(attributes["pdmn"] as? String == expectedAccessibility)
    return memory.add(attributes)
  }

  func update(_ query: [String: Any], _ changes: [String: Any]) -> Int32 {
    check(query)
    #expect(changes["pdmn"] as? String == expectedAccessibility)
    return memory.update(query, changes)
  }

  func delete(_ query: [String: Any]) -> Int32 {
    check(query)
    return memory.delete(query)
  }
}

@Test(arguments: [false, true]) func allKeychainCallsUseTheSameGroupAndDataProtection(shared: Bool) throws {
  let group = shared ? "group.com.example" : nil
  let backend = CheckingKeychain(group: group ?? "T.com.example.app", accessibility: shared ? "ck" : "cku")
  let item = KeychainItem(
    service: "com.example.credentials", account: "deepgram", accessGroup: group,
    accessibility: shared ? .afterFirstUnlock : .afterFirstUnlockThisDeviceOnly, backend: backend)
  try item.write(string: "first")
  try item.write(string: "second")
  #expect(item.readString() == "second")
  try item.write(string: "")
  #expect(try item.insertIfAbsent(Data("third".utf8)))
  try item.remove()
  #expect(item.read() == nil)
}

@Test func writeAddsThenUpdatesAndReadReturnsIt() throws {
  let memory = MemoryKeychain()
  let item = KeychainItem(service: "s", account: "a", backend: memory)
  #expect(item.read() == nil)
  try item.write(string: "first")
  #expect(item.readString() == "first")
  memory.refuse("add", with: -25308)
  try item.write(string: "second")
  #expect(item.readString() == "second")
}

@Test func aRefusedUpdateKeepsTheOldValueAndNamesOnlyTheCall() throws {
  let memory = MemoryKeychain()
  let item = KeychainItem(service: "s", account: "a", backend: memory)
  try item.write(string: "secret-old")
  memory.refuse("update", with: -25308)  // errSecInteractionNotAllowed: a locked device
  #expect(throws: KeychainError(call: "SecItemUpdate", status: -25308)) { try item.write(string: "secret-new") }
  #expect(item.readString() == "secret-old")
  do {
    memory.refuse("update", with: -25308)
    try item.write(string: "secret-new")
  } catch {
    #expect(!"\(error)".contains("secret"))
  }
}

@Test func insertIfAbsentNeverOverwrites() throws {
  let item = KeychainItem(service: "s", account: "a", backend: MemoryKeychain())
  #expect(try item.insertIfAbsent(Data("one".utf8)))
  #expect(try !item.insertIfAbsent(Data("two".utf8)))
  #expect(item.readString() == "one")
}

@Test func removeIsQuietWhenAbsentAndAnEmptyStringRemoves() throws {
  let item = KeychainItem(service: "s", account: "a", backend: MemoryKeychain())
  try item.remove()
  try item.write(string: "v")
  try item.write(string: "")
  #expect(item.read() == nil)
}

@Test func theDefaultGroupAndSharedGroupKeepSeparateValues() throws {
  let memory = MemoryKeychain(defaultAccessGroup: "T.com.example.app")
  let shared = KeychainItem(service: "s", account: "a", accessGroup: "group.com.example", backend: memory)
  let own = KeychainItem(service: "s", account: "a", backend: memory)
  let explicitDefault = KeychainItem(service: "s", account: "a", accessGroup: "T.com.example.app", backend: memory)
  try shared.write(string: "shared")
  #expect(own.read() == nil)
  try own.write(string: "first")
  #expect(explicitDefault.readString() == "first")
  try own.write(string: "second")
  #expect(explicitDefault.readString() == "second")
  #expect(shared.readString() == "shared")
  try own.remove()
  #expect(explicitDefault.read() == nil)
  #expect(shared.readString() == "shared")
}

#if canImport(Security)
  private func legacyQuery(service: String, account: String, group: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrAccessGroup as String: group,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  private func seedLegacyItem(_ memory: MemoryKeychain, query: [String: Any], json: String) throws {
    let values: [String: Any] = [
      kSecValueData as String: Data(json.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    try #require(memory.add(query.merging(values) { $1 }) == errSecSuccess)
  }

  @Test func cockpitDeviceStoreReadsAndUpdatesTheLegacyDevice() throws {
    let memory = MemoryKeychain()
    let group = "T.com.idvorkin.paired-device"
    let query = legacyQuery(service: "com.idvorkin.cockpit-device", account: "device", group: group)
    try seedLegacyItem(memory, query: query, json: #"{"device_id":"d1","label":"Phone"}"#)
    let devices = KeychainCockpitDeviceStore(accessGroup: group, backend: memory)
    var device = try #require(devices.load())
    #expect(device.deviceID == "d1")
    #expect(device.label == "Phone")
    device.label = "New name"
    #expect(try !devices.insert(device))
    try devices.replace(device)
    let data = try #require(memory.copyData(query).data)
    let stored = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(stored["device_id"] as? String == "d1")
    #expect(stored["label"] as? String == "New name")
  }

  @Test func cockpitKeyStoreReadsAndRemovesTheLegacyKey() throws {
    let group = "T.com.example.app"
    let memory = MemoryKeychain(defaultAccessGroup: group)
    let query = legacyQuery(service: "com.idvorkin.cockpit-key", account: "grabber", group: group)
    try seedLegacyItem(
      memory, query: query,
      json: #"{"key_id":"k1","key":"old","expires_at":"2026-12-02T00:00:00Z"}"#)
    let keys = KeychainCockpitKeyStore(backend: memory)
    let key = try #require(keys.load(app: "grabber"))
    #expect(key.keyID == "k1")
    #expect(key.key == "old")
    memory.refuse("update", with: -25308)
    #expect(throws: CockpitStoreFailed(call: "SecItemUpdate", status: -25308)) {
      try keys.save(
        CockpitKey(
          keyID: "k2", key: "new", scopes: [], expiresAt: key.expiresAt, hardExpiresAt: key.hardExpiresAt, services: [:]
        ),
        app: "grabber")
    }
    #expect(keys.load(app: "grabber") == key)
    keys.remove(app: "grabber")
    #expect(memory.copyData(query).status == errSecItemNotFound)
  }

  @Test func pairedDeviceStoreReadsAndRemovesTheLegacyDevice() throws {
    let memory = MemoryKeychain()
    let group = "T.com.idvorkin.paired-device"
    let query = legacyQuery(service: "com.idvorkin.paired-device", account: "device", group: group)
    try seedLegacyItem(
      memory, query: query,
      json: #"{"device_id":"d1","device_key":"old","name":"Phone","expires_at":"2026-12-02T00:00:00Z"}"#)
    let paired = KeychainPairedDeviceStore(accessGroup: group, backend: memory)
    let device = try #require(paired.load())
    #expect(device.deviceID == "d1")
    #expect(device.name == "Phone")
    paired.remove()
    #expect(memory.copyData(query).status == errSecItemNotFound)
  }
#endif
