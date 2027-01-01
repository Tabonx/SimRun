// RepeatTest: what differs from run to run in an app: the time, timers, random numbers, the network and saved data.
// Its launch argument is the URL that Fetch asks for; "held-up" after it: holdUpDrawing and holdUpRenderServer. See tests/determinism.
import Metal
import Security
import Network
import UIKit

let group = "group.dev.cyan.repeattest"

final class Controller: UIViewController {
    let stack = UIStackView()
    let word = UITextField()
    let box = UIView()
    var race: [String] = []
    var started = Date.distantPast
    var frames = 0
    var connections: [NWConnection] = []
    let cancelled = DispatchSource.makeTimerSource()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        stack.axis = .vertical
        stack.spacing = 8
        stack.frame = CGRect(x: 16, y: 80, width: 360, height: 500)
        view.addSubview(stack)
        box.frame = CGRect(x: 16, y: 620, width: 40, height: 40)
        box.backgroundColor = .systemRed
        view.addSubview(box)
        word.borderStyle = .roundedRect
        word.accessibilityIdentifier = "word"
        stack.addArrangedSubview(word)
        for (title, action) in [("Tell the time", tellTime), ("Race", startRace), ("Draw lots", drawLots), ("Fetch", fetch), ("Connect", connect), ("Remember", remember)] {
            stack.addArrangedSubview(UIButton(configuration: .gray(), primaryAction: UIAction(title: title) { _ in action() }))
        }
        for name in ["time", "race", "lots", "response", "connections", "memory"] {
            let label = UILabel()
            label.numberOfLines = 0
            label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            label.accessibilityIdentifier = name
            stack.addArrangedSubview(label)
        }
        stack.addArrangedSubview(UIView())   // takes what height is left
        recall()
        cancelled.schedule(deadline: .now() + 3600)
        cancelled.activate()
        cancelled.cancel()
    }

    func show(_ name: String, _ text: String) {
        (stack.arrangedSubviews.first { $0.accessibilityIdentifier == name } as? UILabel)?.text = text
    }

    func tellTime() {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        show("time", format.string(from: Date()))
    }

    // Everything that waits, each a little longer than the one before.
    func startRace() {
        race = []
        show("race", "")
        started = Date()
        frames = 0
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { _ in self.arrive("Timer") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { self.arrive("asyncAfter") }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            self.arrive("Task.sleep")
        }
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 1.3)
            DispatchQueue.main.async { self.arrive("Thread.sleep") }
        }
        Thread.detachNewThread {
            _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 1.35)
            DispatchQueue.main.async { self.arrive("semaphore") }
        }
        UIView.animate(withDuration: 1.4) {
            self.box.frame.origin.x = 300
        } completion: { _ in
            self.box.frame.origin.x = 16
            link.invalidate()
            self.arrive("animate")
        }
    }

    // The main thread waits for another one, which sleeps for no time at all.
    @objc func waitForNap() {
        let awake = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            usleep(0)
            awake.signal()
        }
        awake.wait()
    }

    @objc func frame() {
        frames += 1
    }

    func arrive(_ name: String) {
        race.append(name + String(format: " %.3f", Date().timeIntervalSince(started)))
        if race.count == 6 {
            show("race", race.joined(separator: "\n") + "\n\(frames) frames")
        }
    }

    func drawLots() {
        let set = Set((0 ..< 5).map { "e\($0)" }).joined()
        show("lots", "\(Int.random(in: 0 ..< 1_000_000_000)) \(arc4random()) \(UUID().uuidString) \(Array(0 ..< 9).shuffled()) \(set)")
    }

    func fetch() {
        show("response", "…")
        var request = URLRequest(url: URL(string: CommandLine.arguments[1])!, timeoutInterval: 30)
        request.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        request.setValue("secret-key", forHTTPHeaderField: "X-Service-Api-Key")
        Task {
            do {
                let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
                let http = response as! HTTPURLResponse
                show("response", "\(http.statusCode) \(String(decoding: data, as: UTF8.self))" + (http.value(forHTTPHeaderField: "Link") ?? ""))
            } catch {
                show("response", "error \((error as NSError).code)")
            }
        }
    }

    // To this Mac, and to an address where nobody answers (RFC 5737).
    func connect() {
        let port = NWEndpoint.Port(rawValue: UInt16(URL(string: CommandLine.arguments[1])!.port!))!
        var states: [String: String] = [:]
        connections = ["127.0.0.1", "192.0.2.1"].map { host in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
            connection.stateUpdateHandler = { state in
                states[host] = "\(state)"
                self.show("connections", states.sorted { $0.key < $1.key }.map { "\($0): \($1)" }.joined(separator: "\n"))
            }
            connection.start(queue: .main)
            return connection
        }
    }

    // The word, everywhere an app keeps things.
    var file: URL { URL.documentsDirectory.appending(path: "word") }
    var shared: URL { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)!.appending(path: "word") }
    var item: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "RepeatTest", kSecAttrAccount: "word"] }

    func remember() {
        let text = word.text ?? "", data = Data(text.utf8)
        try! data.write(to: file)
        try! data.write(to: shared)
        UserDefaults.standard.set(text, forKey: "word")
        UserDefaults(suiteName: group)!.set(text, forKey: "word")
        SecItemDelete(item as CFDictionary)
        SecItemAdd(item.merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
        recall()
    }

    func recall() {
        var data: CFTypeRef?
        SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &data)
        let read = { (url: URL) in (try? String(contentsOf: url, encoding: .utf8)) ?? "-" }
        show("memory", ["file " + read(file), "group " + read(shared), "defaults " + (UserDefaults.standard.string(forKey: "word") ?? "-"),
                        "group defaults " + (UserDefaults(suiteName: group)!.string(forKey: "word") ?? "-"),
                        "keychain " + ((data as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "-")].joined(separator: ", "))
    }
}

// Every tenth frame waits while it is drawn, as for a lock that another thread holds on a busy Mac.
func holdUpDrawing() {
    let queue = MTLCreateSystemDefaultDevice()!.makeCommandQueue()! as AnyObject
    let selector = NSSelectorFromString("commandBuffer"), method = class_getInstanceMethod(type(of: queue), selector)!
    typealias Make = @convention(c) (AnyObject, Selector) -> AnyObject?
    let make = unsafeBitCast(method_getImplementation(method), to: Make.self)
    var made = 0
    let slow: @convention(block) (AnyObject) -> AnyObject? = { queue in
        made += 1
        if !Thread.isMainThread && made % 10 == 0 {
            poll(nil, 0, 20)
        }
        return make(queue, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(slow))
}

// CoreAnimation's render server waits at every seventh allocation, among them those on its way to asking for a frame.
let allocations = UnsafeMutablePointer<Int>.allocate(capacity: 1)   // counting in a variable would allocate
let renderServer: pthread_t? = {
    var threads: thread_act_array_t?, count: mach_msg_type_number_t = 0
    task_threads(mach_task_self_, &threads, &count)
    return (0 ..< Int(count)).lazy.compactMap { pthread_from_mach_thread_np(threads![$0]) }.first { thread in
        var name = [CChar](repeating: 0, count: 64)
        pthread_getname_np(thread, &name, name.count)
        return String(cString: name) == "com.apple.coreanimation.render-server"
    }
}()
func holdUpRenderServer() {
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    precondition(renderServer != nil)
    allocations.initialize(to: 0)
    dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger").assumingMemoryBound(to: Logger?.self).pointee = { _, _, _, _, _, _ in
        guard pthread_self() == renderServer else { return }
        allocations.pointee += 1
        if allocations.pointee % 7 == 0 {
            poll(nil, 0, 5)
        }
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if CommandLine.arguments.contains("held-up") {
            holdUpDrawing()
            holdUpRenderServer()
        }
        window = UIWindow(windowScene: scene as! UIWindowScene)
        window?.rootViewController = Controller()
        window?.makeKeyAndVisible()
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}
