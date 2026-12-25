import Flutter
import Security
import UIKit
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {

  func testIncomingCopyReadsProviderAccessorURLBeforeCoordinationEnds() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let placeholder = root.appendingPathComponent("cloud-only.bbk")
    let readable = root.appendingPathComponent("materialized.bbk")
    let bytes = Data((0..<(64 * 1024 + 731)).map { UInt8($0 % 251) })
    let destination = root.appendingPathComponent("incoming")
    let coordinator = MaterializingCoordinator(placeholder: placeholder, readable: readable)
    coordinator.materialize = { try bytes.write(to: readable) }
    coordinator.accessEnded = {
      let files = self.copiedFiles(in: destination)
      XCTAssertEqual(files.count, 1)
      XCTAssertEqual(try Data(contentsOf: files[0]), bytes)
    }
    let copied = try IncomingFileCopy.copy(placeholder, into: destination, coordinator: coordinator)
    XCTAssertTrue(coordinator.accessed)
    XCTAssertEqual(try Data(contentsOf: copied), bytes)
    XCTAssertFalse(FileManager.default.fileExists(atPath: placeholder.path))
  }

  func testFailedCoordinatedCopyLeavesNoPartialFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("missing.bs")
    let destination = root.appendingPathComponent("incoming")
    let coordinator = MaterializingCoordinator(placeholder: missing, readable: missing)
    XCTAssertThrowsError(try IncomingFileCopy.copy(missing, into: destination, coordinator: coordinator))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
  }

  func testCoordinationErrorAfterStreamingDeletesNonemptyDestination() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("original.bbk")
    let bytes = Data(repeating: 0x42, count: 64 * 1024 + 31)
    try bytes.write(to: source)
    let destination = root.appendingPathComponent("incoming")
    let coordinator = MaterializingCoordinator(placeholder: source, readable: source)
    coordinator.accessEnded = {
      let files = self.copiedFiles(in: destination)
      XCTAssertEqual(files.count, 1)
      XCTAssertEqual(try Data(contentsOf: files[0]), bytes)
      throw CocoaError(.fileReadUnknown)
    }
    XCTAssertThrowsError(try IncomingFileCopy.copy(source, into: destination, coordinator: coordinator))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
    XCTAssertEqual(try Data(contentsOf: source), bytes)
  }

  func testCoordinationWithoutAccessorRejectsCopyWithoutLeavingOutput() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("original.bs")
    try Data([1, 2, 3]).write(to: source)
    let destination = root.appendingPathComponent("incoming")
    let coordinator = MaterializingCoordinator(placeholder: source, readable: source)
    coordinator.skipAccess = true
    XCTAssertThrowsError(try IncomingFileCopy.copy(source, into: destination, coordinator: coordinator))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])
  }

  /// DATA-46 line 7: a backup opened in Buddy keeps its name, in a folder of
  /// its own, so the Restore page shows the user's file, not `<UUID>.bbk`.
  func testIncomingBackupKeepsItsNameForRestore() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Sicherung 2026-11-11.bbk")
    let bytes = Data("BDY3 backup".utf8)
    try bytes.write(to: source)
    let destination = root.appendingPathComponent("incoming")
    let coordinator = MaterializingCoordinator(placeholder: source, readable: source)
    let first = try IncomingFileCopy.copy(source, into: destination, coordinator: coordinator)
    let second = try IncomingFileCopy.copy(source, into: destination, coordinator: coordinator)
    for copied in [first, second] {
      XCTAssertEqual(copied.lastPathComponent, "Sicherung 2026-11-11.bbk")
      XCTAssertEqual(
        copied.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path,
        destination.standardizedFileURL.path)
      XCTAssertEqual(try Data(contentsOf: copied), bytes)
    }
    XCTAssertNotEqual(first, second)
  }

  /// The files a copy made under `directory`, in a folder of their own or not.
  private func copiedFiles(in directory: URL) -> [URL] {
    let items = FileManager.default.enumerator(
      at: directory, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
    return items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
  }

  func testBackupExclusionCreatesContainersAndReappliesForExistingData() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var support = root.appendingPathComponent("Application Support")
    let cache = root.appendingPathComponent("Caches")
    try BuddyPrivateStorage.excludeContainers([support, cache])
    for directory in [support, cache] {
      XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
      XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
    let model = support.appendingPathComponent("speech_models/test/model.onnx")
    try FileManager.default.createDirectory(at: model.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: model)
    var values = URLResourceValues()
    values.isExcludedFromBackup = false
    try support.setResourceValues(values)
    try BuddyPrivateStorage.excludeContainers([support, cache])
    XCTAssertEqual(try support.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    XCTAssertEqual(try Data(contentsOf: model), Data([1, 2, 3]))
  }

  func testKeyMigrationFailurePreservesAllSecretsAndCanResume() throws {
    func item(_ name: String, _ reference: UInt8, _ value: String) -> [String: Any] {
      [kSecAttrAccount as String: name,
       kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
       kSecValuePersistentRef as String: Data([reference]),
       kSecValueData as String: Data(value.utf8)]
    }
    var items = [item("buddy.secret.first", 1, "first key"),
                 item("buddy.secret.second", 2, "second key"),
                 item("foreign", 3, "foreign key")]
    var calls = 0
    let update: (CFDictionary, CFDictionary) -> OSStatus = { query, attributes in
      calls += 1
      if calls == 2 { return errSecInteractionNotAllowed }
      let query = query as NSDictionary
      let attributes = attributes as NSDictionary
      let reference = query[kSecValuePersistentRef as String] as! Data
      let index = Int(reference[0]) - 1
      XCTAssertEqual(attributes[kSecValueData as String] as? Data, items[index][kSecValueData as String] as? Data)
      items[index][kSecAttrAccessible as String] = attributes[kSecAttrAccessible as String]
      return errSecSuccess
    }
    XCTAssertThrowsError(try BuddyPrivateStorage.migrateKeys(in: items, update: update))
    XCTAssertEqual(items[0][kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    XCTAssertEqual(items[1][kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlocked as String)
    XCTAssertEqual(items.map { $0[kSecValueData as String] as! Data },
                   [Data("first key".utf8), Data("second key".utf8), Data("foreign key".utf8)])
    try BuddyPrivateStorage.migrateKeys(in: items, update: update)
    XCTAssertEqual(calls, 3, "Resume skips the completed key and foreign account")
    XCTAssertEqual(items[1][kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    XCTAssertEqual(items[2][kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlocked as String)
  }

  func testRealKeychainMigrationResavesSameKeyWithDeviceOnlyAccessibility() throws {
    let account = "buddy.secret.test-\(UUID().uuidString)"
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "flutter_secure_storage_service",
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: false,
    ]
    defer { SecItemDelete(query as CFDictionary) }
    let secret = Data("existing key".utf8)
    var original = query
    original[kSecValueData as String] = secret
    original[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
    XCTAssertEqual(SecItemAdd(original as CFDictionary, nil), errSecSuccess)
    var read = query
    read[kSecReturnAttributes as String] = true
    read[kSecReturnData as String] = true
    read[kSecReturnPersistentRef as String] = true
    var result: CFTypeRef?
    XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess)
    let item = try XCTUnwrap(result as? [String: Any])
    try BuddyPrivateStorage.migrateKeys(in: [item])
    result = nil
    XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess)
    let migrated = try XCTUnwrap(result as? [String: Any])
    XCTAssertEqual(migrated[kSecValueData as String] as? Data, secret)
    XCTAssertEqual(migrated[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
  }

}

private class MaterializingCoordinator: NSFileCoordinator {
  let placeholder: URL
  let readable: URL
  var materialize: (() throws -> Void)?
  var accessEnded: (() throws -> Void)?
  var accessed = false
  var skipAccess = false

  init(placeholder: URL, readable: URL) {
    self.placeholder = placeholder
    self.readable = readable
    super.init(filePresenter: nil)
  }

  override func coordinate(
    readingItemAt url: URL, options: NSFileCoordinator.ReadingOptions,
    error outError: NSErrorPointer, byAccessor reader: (URL) -> Void
  ) {
    XCTAssertEqual(url, placeholder)
    XCTAssertEqual(options, [])
    if skipAccess { return }
    do {
      try materialize?()
      accessed = true
      reader(readable)
      try accessEnded?()
    } catch {
      outError?.pointee = error as NSError
    }
  }
}
