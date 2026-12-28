import Foundation

nonisolated struct ServerStatus: Decodable, Sendable {
  let runtime: String
}

/// What this checkout's server answers, or nil if it doesn't or says why it can't.
func askServer<Reply: Decodable & Sendable>(_ action: String, for reply: Reply.Type = Reply.self) async -> Reply? {
  await withCheckedContinuation { continuation in
    DispatchQueue.global(qos: .userInitiated).async {
      var path = [CChar](repeating: 0, count: 1024)
      simrund_socket_path(&path, path.count)
      let answer = SRAskServer(String(cString: &path), ["action": action], 5) as Any
      let data = try? PropertyListSerialization.data(fromPropertyList: answer, format: .binary, options: 0)
      continuation.resume(returning: data.flatMap { try? PropertyListDecoder().decode(Reply.self, from: $0) })
    }
  }
}
