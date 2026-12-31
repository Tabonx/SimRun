import Foundation

nonisolated struct ServerStatus: Decodable, Sendable {
  let runtime: String
}

nonisolated struct RunList: Decodable, Sendable {
  struct Run: Decodable, Sendable {
    var launchID: String?
    var app: String?
    var bundleID: String?
    var profile: String?
    var platform: String?
  }

  var instances: [Run]?
}

/// Whether what was asked for was done, and why not.
nonisolated struct ServerReply: Decodable, Sendable {
  struct Exit: Decodable, Sendable {
    var reason: String?
  }

  var error: String?
  var code: String?
  var launchID: String?
  var exit: Exit?
  var shown: Bool?   // its window says what the error is
}

/// The socket of the SkyRoom that the interface belongs to.
nonisolated let ownSocket: String = {
  var path = [CChar](repeating: 0, count: 1024)
  skyroomd_socket_path(&path, path.count)
  return path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}()

/// What the SkyRoom at `socket` answers, or nil if that isn't a `Reply`.
func askServer<Reply: Decodable & Sendable>(
  _ request: [String: any Sendable], at socket: String = ownSocket, timeout: TimeInterval = 5, for reply: Reply.Type = Reply.self
) async -> Reply? {
  await withCheckedContinuation { continuation in
    DispatchQueue.global(qos: .userInitiated).async {
      let answer = SRAskServer(socket, request, timeout)
      let data = try? PropertyListSerialization.data(fromPropertyList: answer, format: .binary, options: 0)
      continuation.resume(returning: data.flatMap { try? PropertyListDecoder().decode(Reply.self, from: $0) })
    }
  }
}

/// The same of the own SkyRoom, which starts if it doesn't run.
func askOwnServer(_ request: [String: any Sendable], timeout: TimeInterval) async -> ServerReply {
  if let problem = await startOwnServer() {
    return ServerReply(error: problem, code: "no_server")
  }
  return await askServer(request, timeout: timeout) ?? ServerReply(error: "SkyRoom’s answer can’t be read.", code: "no_answer")
}

/// Why it can't start, or nil.
func startOwnServer() async -> String? {
  await withCheckedContinuation { continuation in
    SRSkyroom(["runtimes"]) { continuation.resume(returning: $0) }
  }
}
