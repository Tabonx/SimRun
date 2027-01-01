// NetTest — what an app sees of the network and prints of it: NWPathMonitor, SCNetworkReachability, URLSession,
// Network.framework, a web view. Its lines are print()'s, never flushed. Scripts reach it as objc.send("Net", …).
import Network
import SwiftUI
import SystemConfiguration
import WebKit
import os

func describe(_ path: NWPath) -> String {
  let reason = path.status == .unsatisfied ? " \(path.unsatisfiedReason)" : ""
  return "\(path.status)\(reason), \(path.availableInterfaces.isEmpty ? "no" : "some") interfaces, v4 \(path.supportsIPv4), dns \(path.supportsDNS)"
}

final class Waiting: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
    print("waits for connectivity")
  }
}

final class Staying: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

@objc(Net) @MainActor final class Net: NSObject, WKNavigationDelegate {
  static let shared = Net()
  static let monitor = NWPathMonitor()
  static var reachability: SCNetworkReachability?
  static var connection: NWConnection?
  static let web = WKWebView()
  static let patient = {
    let c = URLSessionConfiguration.default
    c.waitsForConnectivity = true
    return URLSession(configuration: c, delegate: Waiting(), delegateQueue: nil)
  }()

  static let staying = URLSession(configuration: .default, delegate: Staying(), delegateQueue: nil)

  static func start() {
    monitor.pathUpdateHandler = { print("path: \(describe($0))") }
    monitor.start(queue: .main)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    reachability = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { SCNetworkReachabilityCreateWithAddress(nil, $0) }
    }
    SCNetworkReachabilitySetCallback(reachability!, { _, flags, _ in print("reachable: \(flags.contains(.reachable))") }, nil)
    SCNetworkReachabilitySetDispatchQueue(reachability!, .main)
    web.navigationDelegate = shared
  }

  static func load(_ url: String, with session: URLSession, policy: URLRequest.CachePolicy = .reloadIgnoringLocalCacheData) {
    Task {
      do {
        let (data, response) = try await session.data(for: URLRequest(url: URL(string: url)!, cachePolicy: policy))
        print("loaded \((response as! HTTPURLResponse).statusCode), \(data.count) bytes")
      } catch {
        print("failed \((error as NSError).domain) \((error as NSError).code)")
      }
    }
  }
  @objc static func load(_ url: String) { load(url, with: .shared) }
  @objc static func loadCached(_ url: String) { load(url, with: .shared, policy: .useProtocolCachePolicy) }
  @objc static func loadPatiently(_ url: String) { load(url, with: patient) }
  @objc static func loadUnredirected(_ url: String) { load(url, with: staying) }
  @objc static func show(_ url: String) { web.load(URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData)) }
  @objc static func complain(_ times: Int) {
    for i in 0..<times {
      Logger(subsystem: "com.example.net", category: "test").notice("not an error")
      Logger(subsystem: "com.example.net", category: "test").fault("number \(i) \(String(repeating: "🧨", count: 200))")
    }
  }
  // Connects to a port of its own, for its number.
  @objc static func connect(by call: String) -> UInt16 {
    let server = socket(AF_INET, SOCK_STREAM, 0), client = socket(AF_INET, SOCK_STREAM, 0)
    var to = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
    to.sin_len = UInt8(size)
    to.sin_family = sa_family_t(AF_INET)
    to.sin_addr.s_addr = inet_addr("127.0.0.1")
    withUnsafeMutablePointer(to: &to) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        precondition(bind(server, $0, size) == 0 && listen(server, 1) == 0 && getsockname(server, $0, &size) == 0)
        if call == "connectx" {
          var ends = sa_endpoints_t(sae_srcif: 0, sae_srcaddr: nil, sae_srcaddrlen: 0, sae_dstaddr: $0, sae_dstaddrlen: size)
          precondition(connectx(client, &ends, sae_associd_t(SAE_ASSOCID_ANY), 0, nil, 0, nil, nil) == 0)
        } else {
          typealias Connect = @convention(c) (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
          precondition(unsafeBitCast(dlsym(dlopen(nil, RTLD_NOW), call), to: Connect.self)(client, $0, size) == 0)
        }
      }
    }
    return to.sin_port.bigEndian
  }
  // As .NET does, to the IPv4 address in an IPv6 socket: 0 or the error.
  @objc static func connectMapped(_ host: String, port: Int) -> Int32 {
    let client = socket(AF_INET6, SOCK_STREAM, 0), size = socklen_t(MemoryLayout<sockaddr_in6>.size)
    defer { close(client) }
    var no: Int32 = 0, to = sockaddr_in6()
    setsockopt(client, IPPROTO_IPV6, IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size))
    to.sin6_len = UInt8(size)
    to.sin6_family = sa_family_t(AF_INET6)
    to.sin6_port = in_port_t(port).bigEndian
    precondition(inet_pton(AF_INET6, "::ffff:\(host)", &to.sin6_addr) == 1)
    typealias Connect = @convention(c) (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
    let connect = unsafeBitCast(dlsym(dlopen(nil, RTLD_NOW), "connect$NOCANCEL"), to: Connect.self)
    return withUnsafePointer(to: &to) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, size) == 0 ? 0 : errno }
    }
  }
  @objc static func path() -> String { describe(monitor.currentPath) }
  @objc static func write(_ lines: Int) {
    let start = Date()
    for i in 0..<lines { print("line \(i) of a log that has some words in it") }
    NSLog("%d lines took %.1f ms", lines, Date().timeIntervalSince(start) * 1000)
  }
  @objc static func connect(_ host: String, port: Int) {
    let c = NWConnection(host: .init(host), port: .init(rawValue: UInt16(port))!, using: .tcp)
    c.stateUpdateHandler = { print("connection: \($0)") }
    c.viabilityUpdateHandler = { print("viable: \($0)") }
    c.start(queue: .main)
    connection = c
  }
  @objc static func open(_ url: String, after seconds: Double) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
      UIApplication.shared.open(URL(string: url)!) { print("opened \(url): \($0)") }
    }
  }

  func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { print("page loaded") }
  func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    print("page failed \((error as NSError).domain) \((error as NSError).code)")
  }
}

// Has the Objective-C runtime write a warning at launch, with its lock held: "implemented in both".
@objc(NSMassFormatter) final class Duplicate: NSObject {}

struct Page: UIViewRepresentable {
  func makeUIView(context: Context) -> WKWebView { Net.web }
  func updateUIView(_ web: WKWebView, context: Context) {}
}

@main struct NetTest: App {
  init() { Net.start() }
  var body: some Scene {
    WindowGroup {
      VStack {
        Link("Privacy", destination: URL(string: "https://example.com/privacy")!)
        Page()
      }
    }
  }
}
