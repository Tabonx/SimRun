import CloudKit
import Foundation
import Security

func saveRecord(db: CKDatabase, name: String, title: String, rating: Int, changeTag: String? = nil) -> Result<CKRecord, Error> {
    let rec = CKRecord(recordType: "Movie", recordID: CKRecord.ID(recordName: name))
    rec["title"] = title as CKRecordValue
    rec["rating"] = rating as CKRecordValue
    if let changeTag {
        let sel = NSSelectorFromString("setEtag:")
        if rec.responds(to: sel) {
            rec.perform(sel, with: changeTag)
        }
    }
    let sem = DispatchSemaphore(value: 0)
    var res: Result<CKRecord, Error>!
    let op = CKModifyRecordsOperation(recordsToSave: [rec], recordIDsToDelete: nil)
    op.perRecordSaveBlock = { _, r in res = r }
    op.modifyRecordsResultBlock = { _ in sem.signal() }
    db.add(op)
    sem.wait()
    return res
}

func fetchChanges(db: CKDatabase, since token: CKServerChangeToken?) -> ([CKRecord], CKServerChangeToken?) {
    let sem = DispatchSemaphore(value: 0)
    var recs: [CKRecord] = []
    var newTok: CKServerChangeToken?
    let zid = CKRecordZone.default().zoneID
    let cfg = CKFetchRecordZoneChangesOperation.ZoneConfiguration(previousServerChangeToken: token)
    let op = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zid], configurationsByRecordZoneID: [zid: cfg])
    op.recordWasChangedBlock = { _, r in if case .success(let rec) = r { recs.append(rec) } }
    op.recordZoneFetchCompletionBlock = { _, tok, _, _, _ in newTok = tok }
    op.fetchRecordZoneChangesResultBlock = { _ in sem.signal() }
    db.add(op)
    sem.wait()
    return (recs, newTok)
}

// 1. Test Virtual Keychain (ZERO prompts!)
let role = CommandLine.arguments[1]
let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.simrun.kc", kSecAttrAccount as String: role, kSecValueData as String: "token-\(role)".data(using: .utf8)!]
let addStatus = SecItemAdd(q as CFDictionary, nil)
var out: AnyObject?
let getStatus = SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.simrun.kc", kSecAttrAccount as String: role, kSecReturnData as String: true] as CFDictionary, &out)
let kcVal = (out as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? "nil"
print("[\(role)] Virtual Keychain: add=\(addStatus) get=\(getStatus) val=\"\(kcVal)\"")

// 2. Test 2-Device CloudKit Sync & Conflict!
let db = CKContainer.default().privateCloudDatabase
if role == "DeviceA" {
    let r1 = saveRecord(db: db, name: "movie-dune", title: "Dune", rating: 8)
    print("[DeviceA] Save v1 -> \(try! r1.get().recordChangeTag ?? "?") title=\(try! r1.get()["title"] ?? "")")
    // Now edit offline to rating=9 (v2)
    let r2 = saveRecord(db: db, name: "movie-dune", title: "Dune (Director Cut)", rating: 9, changeTag: "1")
    print("[DeviceA] Save v2 -> \(try! r2.get().recordChangeTag ?? "?") title=\(try! r2.get()["title"] ?? "")")
} else if role == "DeviceB" {
    let (recs, tok) = fetchChanges(db: db, since: nil)
    print("[DeviceB] Fetched \(recs.count) record(s): \(recs.map { "\($0.recordID.recordName)=\($0["title"] ?? "") (tag=\($0.recordChangeTag ?? "?"))" })")
    // Simulate Device B editing STALE v1 ("tag=1") -> triggers REAL CKError.serverRecordChanged!
    let rStale = saveRecord(db: db, name: "movie-dune", title: "Dune (B offline edit)", rating: 10, changeTag: "1")
    if case .failure(let err as CKError) = rStale, err.code == .serverRecordChanged, let srv = err.serverRecord {
        print("[DeviceB] CAUGHT REAL CKError.serverRecordChanged! serverTitle=\"\(srv["title"] ?? "")\" serverTag=\(srv.recordChangeTag ?? "?")")
        // Resolve conflict by saving against server's changeTag!
        let rResolved = saveRecord(db: db, name: "movie-dune", title: "Dune (Merged A+B)", rating: 10, changeTag: srv.recordChangeTag)
        print("[DeviceB] Resolved conflict -> v\(try! rResolved.get().recordChangeTag ?? "?") title=\"\(try! rResolved.get()["title"] ?? "")\"")
    }
    let (delta, _) = fetchChanges(db: db, since: tok)
    print("[DeviceB] Delta fetch since token -> \(delta.count) record(s): \(delta.map { $0["title"] ?? "" })")
}
