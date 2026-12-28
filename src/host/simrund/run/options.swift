import Foundation

/// How a person runs an app: what the Run sheet sets, kept for each app and profile.
nonisolated struct RunOptions: Equatable {
  var runtime: String?   // a build; nil: the default one
  var device: String?   // an identifier; nil: the default one
  var arguments = ""   // as typed: words as in a shell
  var environment = ""   // as typed: a NAME=value on each line
  var variables: [String: String] = [:]   // those of docs/reference.md that the sheet has controls for
}

nonisolated extension RunOptions {
  private static let key = "SRRunOptions"   // { bundle ID: { profile, "default" for that one: the options } }

  /// Those of an app's profile (nil: the default one). One that has none starts with those of the default one.
  init(of app: String, profile: String?) {
    let kept = SRDefaults().dictionary(forKey: Self.key)?[app] as? [String: Any]
    let own = (kept?[profile ?? "default"] ?? kept?["default"]) as? [String: Any]
    runtime = own?["runtime"] as? String
    device = own?["device"] as? String
    arguments = own?["arguments"] as? String ?? ""
    environment = own?["environment"] as? String ?? ""
    variables = (own?["variables"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
  }

  func keep(for app: String, profile: String?) {
    var own: [String: Any] = ["arguments": arguments, "environment": environment, "variables": variables]
    own["runtime"] = runtime
    own["device"] = device
    Self.set(own, for: app, profile: profile)
  }

  static func forget(_ app: String, profile: String?) {
    set(nil, for: app, profile: profile)
  }

  private static func set(_ options: [String: Any]?, for app: String, profile: String?) {
    var all = SRDefaults().dictionary(forKey: key) ?? [:]
    var kept = all[app] as? [String: Any] ?? [:]
    kept[profile ?? "default"] = options
    all[app] = kept.isEmpty ? nil : kept
    SRDefaults().set(all, forKey: key)
  }

  var words: [String] {
    var words: [String] = []
    var word: String.UnicodeScalarView?
    var quote: Unicode.Scalar?
    var rest = arguments.unicodeScalars[...]
    while var scalar = rest.popFirst() {
      if scalar == quote {
        quote = nil
        continue
      }
      if quote == nil && scalar.properties.isWhitespace {
        words += word.map { [String($0)] } ?? []
        word = nil
        continue
      }
      word = word ?? .init()
      if quote == nil && (scalar == "\"" || scalar == "'") {
        quote = scalar
        continue
      }
      if scalar == "\\" && quote != "'", let escaped = rest.popFirst() {
        scalar = escaped
      }
      word?.append(scalar)
    }
    return words + (word.map { [String($0)] } ?? [])
  }

  var lines: [String: String] {
    environmentLines.reduce(into: [:]) { lines, line in
      if let (name, value) = Self.split(line) {
        lines[name] = value
      }
    }
  }

  /// A line of `environment` that isn't NAME=value.
  var wrongLine: String? {
    environmentLines.last { Self.split($0) == nil }
  }

  private var environmentLines: [String] {
    environment.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  private static func split(_ line: String) -> (name: String, value: String)? {
    guard let equals = line.firstIndex(of: "="), equals > line.startIndex else {
      return nil
    }
    return (String(line[..<equals]), String(line[line.index(after: equals)...]))
  }
}
