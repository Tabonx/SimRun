// The photo library and the contacts, for `skyroom addmedia` and `skyroom privacy`, and the types of files.
import Contacts
import HealthKit
import MobileCoreServices
import Photos
import SwiftUI
import UniformTypeIdentifiers

enum Library {
  static func contacts() async {
    let store = CNContactStore()
    event("contacts status \(CNContactStore.authorizationStatus(for: .contacts).rawValue)")
    do {
      _ = try await store.requestAccess(for: .contacts)
      let request = CNContactFetchRequest(keysToFetch: [CNContactGivenNameKey as CNKeyDescriptor])
      var names: Set<String> = []
      try store.enumerateContacts(with: request) { contact, _ in names.insert(contact.givenName) }
      event("contacts: \(names.sorted())")
    } catch {
      event("no contacts: \((error as NSError).domain) \((error as NSError).code)")
    }
  }

  static func photos() async {
    event("photos status \(PHPhotoLibrary.authorizationStatus(for: .readWrite).rawValue)")
    event("photos allowed \(await PHPhotoLibrary.requestAuthorization(for: .readWrite).rawValue)")
    let options = PHFetchOptions()
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    let assets = PHAsset.fetchAssets(with: options)
    event("photos: \(assets.countOfAssets(with: .image)), videos: \(assets.countOfAssets(with: .video))")
    guard let last = assets.lastObject else {
      return
    }
    event("last: \(last.pixelWidth) x \(last.pixelHeight)")
    let how = PHImageRequestOptions()
    how.isSynchronous = true
    how.deliveryMode = .highQualityFormat
    PHImageManager.default().requestImage(for: last, targetSize: CGSize(width: 8, height: 8), contentMode: .aspectFill, options: how) { image, _ in
      event("image: \(image == nil ? "none" : "loaded")")
    }
  }

  static func save() async {
    let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { context in
      UIColor.red.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
    }
    do {
      try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: image) }
      event("saved")
    } catch {
      event("not saved: \((error as NSError).domain) \((error as NSError).code)")
    }
  }

  static func health(_ asks: Bool) async {
    if asks {
      event("health available: \(HKHealthStore.isHealthDataAvailable())")
      return
    }
    let store = HKHealthStore()
    let steps = HKQuantityType(.stepCount)
    let ten = HKQuantitySample(type: steps, quantity: HKQuantity(unit: .count(), doubleValue: 10), start: .now, end: .now)
    let requests: [(String, () async throws -> Void)] = [
      ("ask", { try await store.requestAuthorization(toShare: [steps], read: [steps]) }),
      ("save", { try await store.save(ten) }),
      ("read", { _ = try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: steps)], sortDescriptors: []).result(for: store) }),
      ("birthday", { _ = try store.dateOfBirthComponents() }),
    ]
    let start = Date.now
    for (name, request) in requests {
      do {
        try await request()
        event("health \(name): done")
      } catch {
        event("health \(name): \((error as? HKError)?.code == .errorHealthDataUnavailable)")
      }
    }
    event("health: \(Date.now.timeIntervalSince(start) < 1 ? "at once" : "late")")
  }

  static func types() {
    let jpg = UTType(filenameExtension: "jpg")
    let own = UTType("com.tabonx.skyroom.cake")
    let file = URL.temporaryDirectory.appending(path: "a.PDF")
    try? Data().write(to: file)
    let read = try? file.resourceValues(forKeys: [.contentTypeKey]).contentType
    event("types: \(jpg?.identifier ?? "-") \(jpg?.preferredMIMEType ?? "-") image \(jpg?.conforms(to: .image) ?? false) audio \(jpg?.conforms(to: .audio) ?? false)")
    let other = URL.temporaryDirectory.appending(path: "a.nothing-has-this")
    try? Data().write(to: other)
    event("types: \((try? other.resourceValues(forKeys: [.contentTypeKey]))?.contentType == UTType(filenameExtension: "nothing-has-this"))")
    event("types: \(read?.identifier ?? "-") \(UTType(mimeType: "text/html")?.identifier ?? "-") \(UTType.mpeg4Movie.isSubtype(of: .audiovisualContent))")
    let unknown = UTType(filenameExtension: "nothing-has-this")
    event("types: \(own?.identifier ?? "-") \(unknown?.identifier ?? "-") \(unknown?.isDynamic ?? false) \(unknown?.conforms(to: .data) ?? false)")
    let again = unknown.flatMap { UTType($0.identifier) }
    event("types: \(again?.preferredFilenameExtension ?? "-") \(UTType(filenameExtension: "not.one")?.identifier ?? "-")")
    event("types: \(UTType(filenameExtension: "cr2")?.identifier ?? "-") \(NSItemProvider(object: UIImage()).canLoadObject(ofClass: UIImage.self))")
    oldTypes()
  }

  // What apps and frameworks asked before there was UTType.
  @available(iOS, deprecated: 15)
  static func oldTypes() {
    func identifier(_ tag: String, _ supertype: CFString? = nil) -> CFString? {
      UTTypeCreatePreferredIdentifierForTag(kUTTagClassFilenameExtension, tag as CFString, supertype)?.takeRetainedValue()
    }
    let jpg = identifier("jpg") ?? "-" as CFString
    let unknown = identifier("not.one") ?? "-" as CFString
    let mime = UTTypeCopyPreferredTagWithClass(jpg, kUTTagClassMIMEType)?.takeRetainedValue()
    event("old types: \(jpg) \(mime ?? "-" as CFString) image \(UTTypeConformsTo(jpg, kUTTypeImage)) audio \(UTTypeConformsTo(jpg, kUTTypeAudio))")
    event("old types: \(unknown) \(UTTypeCopyPreferredTagWithClass(unknown, kUTTagClassFilenameExtension)?.takeRetainedValue() ?? "-" as CFString)")
    event("old types: \(identifier("jpg", kUTTypeText) ?? "-" as CFString)")
  }
}

struct LibraryButtons: View {
  var body: some View {
    Section {
      Button("Contacts") { Task.detached { await Library.contacts() } }
      Button("Photos") { Task.detached { await Library.photos() } }
      Button("Save a photo") { Task { await Library.save() } }
      Button("Types", action: Library.types)
      Button("Is there Health") { Task { await Library.health(true) } }
      Button("Use Health") { Task { await Library.health(false) } }
    }
  }
}
