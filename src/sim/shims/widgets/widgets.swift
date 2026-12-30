// widgets.dylib — in a widget extension that the app's system module spawned (app/system/widgets.m): asks the extension
// for its widgets and their timelines, as chronod does over XPC, and draws the entries into PNG files.
//
// WidgetBundle.main() keeps the extension's widgets in WidgetKit and hands an object for each of the host's connections
// to ExtensionFoundation, which waits for the host. bootstrap.m takes its place: requests come in as JSON, and the
// object WidgetKit would export to the host answers them in this process. What it writes for a timeline is an archive
// of views, which WidgetKit reads back here as SpringBoard's process would.
import ChronoServices
import Intents
import SwiftUI
import UIKit
import WidgetKit

@objc protocol Extension {   // WidgetKit.HostToExtensionXPCInterface
  func getAllCurrentDescriptors(completion: @escaping (DescriptorFetchResult) -> Void)
  @objc(getTimelinesWithRequests:isPreview:completion:)
  func getTimelines(requests: [TimelineRequest], isPreview: Bool, completion: @escaping (Error?) -> Void)
}

@_silgen_name("SRWidgetsRegisterDecoders") func registerDecoders()

struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

struct Request: Decodable {
  struct Family: Decodable {
    let name: String
    let width, height, radius, margin: Double
  }
  var kind: String?
  var families: [Family]?      // to draw; none: only say what there is
  var directory: String?
  var limit: Int?              // of entries
  var dark: Bool?
  var scale: Double?
}
struct Widget: Encodable {
  struct Entry: Encodable {
    let date: Date
    let path: String
  }
  struct Timeline: Encodable {
    let family: String
    let entries: [Entry]
    let count: Int
    let error: String?
  }
  let kind: String
  let name, description: String?
  let families: [String]
  let timelines: [Timeline]?
}

// CHSWidgetFamily
let kFamilies = [1: "small", 2: "medium", 3: "large", 4: "extraLarge", 10: "circular", 11: "rectangular", 12: "inline"]

@MainActor final class Host {
  let server: Extension

  init(_ exported: AnyObject) {
    server = unsafeBitCast(exported, to: Extension.self)
    registerDecoders()
  }

  func answer(_ request: Request) async throws -> [Widget] {
    let all = await withCheckedContinuation { done in
      server.getAllCurrentDescriptors { done.resume(returning: $0.widgetDescriptors) }
    }
    var widgets: [Widget] = []
    for d in all where request.kind == nil || request.kind == d.kind {
      let supported = kFamilies.keys.sorted().filter { d.supportedFamilies & (1 << $0) != 0 }.map { kFamilies[$0]! }
      var timelines: [Widget.Timeline] = []
      for family in request.families ?? [] where supported.contains(family.name) {
        do {
          timelines.append(try await timeline(of: d, family, request))
        } catch {
          timelines.append(.init(family: family.name, entries: [], count: 0, error: error.localizedDescription))
        }
      }
      widgets.append(Widget(kind: d.kind, name: d.displayName, description: d.widgetDescription, families: supported,
                            timelines: request.families == nil ? nil : timelines))
    }
    guard !widgets.isEmpty else {
      throw Failure(request.kind == nil ? "The extension has no widgets" : "The extension has no widget \(request.kind!)")
    }
    guard request.families == nil || widgets.contains(where: { !$0.timelines!.isEmpty }) else {
      throw Failure("No widget comes in the family \(request.families!.map(\.name).joined(separator: ", "))")
    }
    return widgets
  }

  // A widget just added to the Home Screen, that nobody has configured: an intent with the defaults of its parameters.
  func configuration(of d: CHSWidgetDescriptor) -> INIntent? {
    guard let type = d.intentType else {
      return nil
    }
    let prefix = "appintent:"
    guard type.hasPrefix(prefix) else {
      return (NSClassFromString(type) as? INIntent.Type)?.init()
    }
    return INAppIntent(appBundleIdentifier: Bundle.main.bundleIdentifier!, appIntentIdentifier: String(type.dropFirst(prefix.count)),
                       serializedParameters: [:])
  }

  func timeline(of d: CHSWidgetDescriptor, _ family: Request.Family, _ request: Request) async throws -> Widget.Timeline {
    let id = CHSWidgetFamily(rawValue: kFamilies.first { $1 == family.name }!.key)
    var values = EnvironmentValues()
    values.colorScheme = request.dark == true ? .dark : .light
    values.displayScale = request.scale ?? 3
    values.locale = .current
    values._widgetFamily = InternalWidgetFamily(id)
    let margins = UIEdgeInsets(top: family.margin, left: family.margin, bottom: family.margin, right: family.margin)
    values._widgetMetrics = CHSWidgetMetrics(size: CGSize(width: family.width, height: family.height), cornerRadius: family.radius,
                                             scaleFactor: 1, fontStyle: 0, safeAreaInsets: .zero, layoutInsets: .zero,
                                             contentMargins: margins, supportsDynamicText: true)
    values._showsWidgetBackground = true

    let archive = FileManager.default.temporaryDirectory.appendingPathComponent("timeline.skyroom")
    guard FileManager.default.createFile(atPath: archive.path, contents: nil) else {   // empties the one of the last timeline
      throw Failure("\(archive.path) can't be written")
    }
    let file = try FileHandle(forUpdating: archive)
    let widget = d.widget(for: id, intent: d.defaultIntentReference ?? d.defaultIntent ?? configuration(of: d))
    let timelineRequest = TimelineRequest(widget: widget, environment: WidgetEnvironment(from: values), fileHandle: file)
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
      server.getTimelines(requests: [timelineRequest], isPreview: false) { error in
        if let error { done.resume(throwing: error) } else { done.resume() }
      }
    }
    let views = try WidgetArchiver.unarchive(from: Data(contentsOf: archive))
    let count = views.entries.count
    var entries: [Widget.Entry] = []
    for i in 0..<min(count, request.limit ?? count) {
      guard let entry = try views.viewableEntry(for: i, in: values, ignoringEnvironmentKeys: []) else {
        throw Failure("entry \(i) of the timeline has no view")
      }
      let renderer = ImageRenderer(content: entry.view
        .frame(width: family.width, height: family.height)
        .background(family.margin > 0 ? Color(uiColor: .systemBackground) : .clear)   // the Lock Screen's have none
        .clipShape(RoundedRectangle(cornerRadius: family.radius, style: .continuous))
        .environment(\.self, values))
      renderer.scale = request.scale ?? 3
      guard let png = renderer.uiImage?.pngData() else {
        throw Failure("entry \(i) of the timeline can't be drawn")
      }
      let path = "\(request.directory!)/\(d.kind)-\(family.name)-\(i).png"
      try png.write(to: URL(fileURLWithPath: path))
      entries.append(.init(date: entry.date, path: path))
    }
    return .init(family: family.name, entries: entries, count: count, error: nil)
  }
}

@_cdecl("SRWidgetsAnswer")
public func answer(_ exported: AnyObject?, _ json: NSData, _ reply: @escaping @convention(block) (NSData?, NSString?) -> Void) {
  Task { @MainActor in
    do {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      guard let exported else {
        throw Failure("the extension doesn't take a host")
      }
      let widgets = try await Host(exported).answer(JSONDecoder().decode(Request.self, from: json as Data))
      reply(try encoder.encode(["widgets": widgets]) as NSData, nil)
    } catch {
      reply(nil, error.localizedDescription as NSString)
    }
  }
}
