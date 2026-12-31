// What an app that keeps its library in iCloud asks at its start and later (tests/checks/mac-icloud.sh).
import AppKit
import CloudKit
import CoreData
import Security

private let containerID = "iCloud.com.example.skyroom.mactest"

@objc(Cloud) @MainActor final class Cloud: NSObject, CKSyncEngineDelegate {
  static let shared = Cloud()
  static var kept: [Any] = []
  static var answers: [String: String] = [:]
  @objc static func answer(_ question: String) -> String {
    answers[question] ?? "none yet"
  }

  private static func ask(_ question: String, _ body: @escaping () async throws -> String) {
    Task {
      do {
        answers[question] = try await body()
      } catch {
        answers[question] = said(error)
      }
    }
  }
  private static func said(_ error: Error) -> String {
    let e = error as NSError
    return "\(e.domain) \(e.code)"
  }

  // ---- its signature
  @objc static func entitlement(_ name: String) -> String {
    "\(SecTaskCopyValueForEntitlement(SecTaskCreateFromSelf(nil)!, name as CFString, nil) ?? "nil" as CFString)"
  }
  // Asks the same in a program that the app starts.
  @objc static func entitlementOfHelper(_ name: String) -> String {
    let helper = Process(), output = Pipe()
    helper.executableURL = Bundle.main.executableURL
    helper.arguments = ["--entitlement", name]
    helper.standardOutput = output
    try! helper.run()
    return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
  }
  @objc static func signature() -> String {
    var own: SecCode?, code: SecStaticCode?, info: CFDictionary?
    SecCodeCopySelf([], &own)
    SecCodeCopyStaticCode(own!, [], &code)
    SecCodeCopySigningInformation(code!, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
    let found = info as! [String: Any], entitlements = found[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
    return "\(found[kSecCodeInfoIdentifier as String] ?? "nil"): \(entitlements.keys.sorted().joined(separator: ","))"
  }

  // ---- CloudKit
  @objc static func askCloudKit() {
    let container = CKContainer(identifier: containerID), database = container.privateCloudDatabase
    let id = CKRecord.ID(recordName: "one"), zone = CKRecordZone(zoneName: "Library")
    ask("account") { "\(try await container.accountStatus().rawValue)" }
    ask("user") { "\(try await container.userRecordID())" }
    ask("fetch") { "\(try await database.record(for: id))" }
    ask("save") { "\(try await database.save(CKRecord(recordType: "Movie", recordID: id)))" }
    ask("query") { "\(try await database.records(matching: CKQuery(recordType: "Movie", predicate: NSPredicate(value: true))))" }
    ask("zone") { "\(try await database.save(zone))" }
    ask("changes") { "\(try await database.databaseChanges(since: nil))" }
    ask("zoneChanges") { "\(try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: nil))" }
    let subscription = CKDatabaseSubscription(subscriptionID: "all"), silent = CKSubscription.NotificationInfo()
    silent.shouldSendContentAvailable = true
    subscription.notificationInfo = silent
    ask("subscribe") { "\(try await database.save(subscription))" }
    ask("public") { "\(try await container.publicCloudDatabase.record(for: id))" }
    ask("permission") { "\(try await container.applicationPermissionStatus(for: .userDiscoverability).rawValue)" }
    ask("longLived") { "\(try await container.allLongLivedOperationIDs().count)" }
    ask("share") { "\(try await container.shareMetadata(for: URL(string: "https://www.icloud.com/share/0a1BcDeFgHiJkLmNoPqRsTuVw#Library")!))" }
    let modify = CKModifyRecordsOperation(recordsToSave: [CKRecord(recordType: "Movie", recordID: id)])
    modify.qualityOfService = .background
    modify.modifyRecordsResultBlock = { result in
      Task { @MainActor in
        if case .failure(let error) = result {
          answers["operation"] = said(error)
        } else {
          answers["operation"] = "saved"
        }
      }
    }
    database.add(modify)
  }

  // ---- what syncs by itself
  @objc static func syncEngine() {
    let engine = CKSyncEngine(.init(database: CKContainer(identifier: containerID).privateCloudDatabase, stateSerialization: nil, delegate: shared))
    kept.append(engine)
    engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneName: "Library"))])
    ask("engineFetch") {
      try await engine.fetchChanges()
      return "fetched"
    }
    ask("engineSend") {
      try await engine.sendChanges()
      return "sent"
    }
  }
  nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    print("sync engine: \(event)")
  }
  nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
    nil
  }
  // Adds a movie to a store that Core Data mirrors into iCloud, and says how many there are.
  @objc static func openStore() {
    let name = NSAttributeDescription(), movie = NSEntityDescription(), model = NSManagedObjectModel()
    name.name = "name"
    name.attributeType = .stringAttributeType
    name.isOptional = true
    movie.name = "Movie"
    movie.properties = [name]
    model.entities = [movie]
    let container = NSPersistentCloudKitContainer(name: "Library", managedObjectModel: model)
    container.persistentStoreDescriptions[0].cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: containerID)
    kept.append(container)
    kept.append(NotificationCenter.default.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: container, queue: .main) { n in
      let event = n.userInfo![NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as! NSPersistentCloudKitContainer.Event
      MainActor.assumeIsolated {
        if event.endDate != nil {
          answers["mirror"] = event.error.map(said) ?? "succeeded"
        }
      }
    })
    container.loadPersistentStores { _, error in
      MainActor.assumeIsolated {
        do {
          if let error {
            throw error
          }
          NSEntityDescription.insertNewObject(forEntityName: "Movie", into: container.viewContext).setValue("Up", forKey: "name")
          try container.viewContext.save()
          answers["store"] = "\(try container.viewContext.count(for: NSFetchRequest<NSManagedObject>(entityName: "Movie")))"
        } catch {
          answers["store"] = said(error)
        }
      }
    }
  }
  @objc static func keyValue(_ value: String?) -> String {
    let store = NSUbiquitousKeyValueStore.default
    if let value {
      store.set(value, forKey: "mine")
    }
    _ = store.synchronize()
    return store.string(forKey: "mine") ?? "nil"
  }
  @objc static func keyValueOfTypes() -> String {
    let store = NSUbiquitousKeyValueStore.default
    store.set(true, forKey: "bool")
    store.set(Int64(3), forKey: "integer")
    store.set(0.5, forKey: "double")
    return "\(store.bool(forKey: "bool")) \(store.longLong(forKey: "integer")) \(store.double(forKey: "double"))"
  }
  @objc static func identityToken() -> String {
    "\(FileManager.default.ubiquityIdentityToken.map { "\($0)" } ?? "nil"), folder \(FileManager.default.url(forUbiquityContainerIdentifier: nil)?.path ?? "nil")"
  }
  @objc static func registerForPush() {
    NSApp.registerForRemoteNotifications()
  }
}
