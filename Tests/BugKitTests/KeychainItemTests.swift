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

@Test func anItemIsNamedByServiceAccountAndGroup() {
  let shared = KeychainItem(
    service: "com.example.shared", account: "deepgram", accessGroup: "group.com.example",
    accessibility: .afterFirstUnlock, backend: MemoryKeychain())
  #expect(shared.query[KeychainKey.service] as? String == "com.example.shared")
  #expect(shared.query[KeychainKey.account] as? String == "deepgram")
  #expect(shared.query[KeychainKey.accessGroup] as? String == "group.com.example")
  #expect(shared.query[KeychainKey.useDataProtectionKeychain] as? Bool == true)
  let own = KeychainItem(service: "s", account: "a", dataProtectionKeychain: false, backend: MemoryKeychain())
  #expect(own.query[KeychainKey.accessGroup] == nil)
  #expect(own.query[KeychainKey.useDataProtectionKeychain] == nil)
}

@Test func writeAddsThenUpdatesAndReadReturnsIt() throws {
  let memory = MemoryKeychain()
  let item = KeychainItem(service: "s", account: "a", backend: memory)
  #expect(item.read() == nil)
  try item.write(string: "first")
  #expect(item.readString() == "first")
  try item.write(string: "second")
  #expect(item.readString() == "second")
  #expect(memory.added.count == 1)  // the second write updated in place
  let stored = memory.attributes(service: "s", account: "a")
  #expect(stored?[KeychainKey.accessible] as? String == KeychainKey.accessibleValue(.afterFirstUnlockThisDeviceOnly))
}

@Test func theAccessibilityChosenReachesTheKeychain() throws {
  let memory = MemoryKeychain()
  let item = KeychainItem(
    service: "s", account: "a", accessGroup: "g", accessibility: .afterFirstUnlock, backend: memory)
  try item.write(string: "v")
  #expect(
    memory.attributes(service: "s", account: "a", group: "g")?[KeychainKey.accessible] as? String
      == KeychainKey.accessibleValue(.afterFirstUnlock))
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
  try item.write(string: "v")
  try item.write(string: nil)
  #expect(item.read() == nil)
}

@Test func itemsInDifferentGroupsAreDifferentItems() throws {
  let memory = MemoryKeychain()
  try KeychainItem(service: "s", account: "a", accessGroup: "g1", backend: memory).write(string: "one")
  try KeychainItem(service: "s", account: "a", accessGroup: "g2", backend: memory).write(string: "two")
  #expect(KeychainItem(service: "s", account: "a", accessGroup: "g1", backend: memory).readString() == "one")
  #expect(KeychainItem(service: "s", account: "a", accessGroup: "g2", backend: memory).readString() == "two")
}

#if canImport(Security)
  @Test func bugKitsStoresKeepTheirItemsAndErrors() throws {
    let memory = MemoryKeychain()
    let devices = KeychainCockpitDeviceStore(accessGroup: "T.com.idvorkin.paired-device", backend: memory)
    let device = CockpitDevice(deviceID: "d1", label: "Phone", cockpit: nil)
    #expect(try devices.insert(device))
    #expect(try !devices.insert(device))
    #expect(devices.load()?.deviceID == "d1")
    #expect(
      memory.attributes(
        service: "com.idvorkin.cockpit-device", account: "device", group: "T.com.idvorkin.paired-device") != nil)

    let keys = KeychainCockpitKeyStore(backend: memory)
    memory.refuse("update", with: -25308)
    #expect(throws: CockpitStoreFailed(call: "SecItemUpdate", status: -25308)) {
      try keys.save(
        CockpitKey(
          keyID: "k1", key: "secret", scopes: [], expiresAt: Date(), hardExpiresAt: Date(), services: [:]),
        app: "grabber")
    }

    let paired = KeychainPairedDeviceStore(accessGroup: nil, backend: memory)
    #expect(paired.load() == nil)
    paired.remove()
  }
#endif
