import Foundation

public struct BaristaConnectionConfig: Codable, Equatable, Sendable {
  public var host: String
  public var lanHost: String
  public var fallbackIP: String
  public var port: Int
  public var token: String
  public var defaultProvider: String
  public var defaultProject: String

  public static let defaultPort = 55270

  enum CodingKeys: String, CodingKey {
    case host, lanHost, fallbackIP, port, token, defaultProvider, defaultProject
  }

  public init(
    host: String = "",
    lanHost: String = "",
    fallbackIP: String = "",
    port: Int = defaultPort,
    token: String = "",
    defaultProvider: String = "auto",
    defaultProject: String = ""
  ) {
    self.host = host
    self.lanHost = lanHost
    self.fallbackIP = fallbackIP
    self.port = port
    self.token = token
    self.defaultProvider = defaultProvider
    self.defaultProject = defaultProject
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    host = (try? c.decodeIfPresent(String.self, forKey: .host)) ?? ""
    lanHost = (try? c.decodeIfPresent(String.self, forKey: .lanHost)) ?? ""
    fallbackIP = (try? c.decodeIfPresent(String.self, forKey: .fallbackIP)) ?? ""
    port = (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? Self.defaultPort
    token = (try? c.decodeIfPresent(String.self, forKey: .token)) ?? ""
    defaultProvider = (try? c.decodeIfPresent(String.self, forKey: .defaultProvider)) ?? "auto"
    defaultProject = (try? c.decodeIfPresent(String.self, forKey: .defaultProject)) ?? ""
  }

  public var isConfigured: Bool {
    (!host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
     !lanHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
     !fallbackIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) &&
    !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
    port > 0
  }

  public var candidateHosts: [String] {
    var list: [String] = []
    for raw in [host, lanHost, fallbackIP] {
      let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !clean.isEmpty, !list.contains(clean) {
        list.append(clean)
      }
    }
    return list
  }
}

public enum BaristaPairing {
  public struct Parsed: Equatable, Sendable {
    public let host: String
    public let lanHost: String
    public let fallbackIP: String
    public let port: Int
    public let token: String

    public init(host: String, lanHost: String = "", fallbackIP: String, port: Int, token: String) {
      self.host = host
      self.lanHost = lanHost
      self.fallbackIP = fallbackIP
      self.port = port
      self.token = token
    }
  }

  public static func isPrivateLANIPv4(_ candidate: String) -> Bool {
    let octets = ipv4Octets(candidate)
    guard octets.count == 4 else { return false }
    if octets[0] == 10 { return true }
    if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
    if octets[0] == 192 && octets[1] == 168 { return true }
    return false
  }

  public static func isTailscaleIPv4(_ candidate: String) -> Bool {
    let octets = ipv4Octets(candidate)
    guard octets.count == 4 else { return false }
    return octets[0] == 100 && (64...127).contains(octets[1])
  }

  public static func isLocalOrLANHost(_ candidate: String) -> Bool {
    let lower = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lower.isEmpty else { return false }
    if lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower.hasSuffix(".local") {
      return true
    }
    return isPrivateLANIPv4(lower)
  }

  private static func ipv4Octets(_ candidate: String) -> [Int] {
    let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
      return []
    }
    let octets = parts.compactMap { Int($0) }
    guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
      return []
    }
    return octets
  }

  /// Accepts `barista://pair?host=...&tailscale=...&ip=...&port=...&token=...` or Pocket Hub's
  /// HTTP URL (`http://<host>:<port>/?token=...`).
  public static func parse(uri raw: String) -> Parsed? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed) else { return nil }
    let items = comps.queryItems ?? []
    func query(_ name: String) -> String {
      items.first(where: { $0.name == name })?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    if comps.scheme?.lowercased() == "barista", comps.host?.lowercased() == "pair" {
      let rawHost = query("host")
      let tailscale = query("tailscale")
      let explicitLan = query("lan").isEmpty ? query("lan_host") : query("lan")
      let ip = query("ip")
      let token = query("token")
      let port = Int(query("port")) ?? BaristaConnectionConfig.defaultPort
      guard (!rawHost.isEmpty || !tailscale.isEmpty || !explicitLan.isEmpty || !ip.isEmpty), !token.isEmpty else {
        return nil
      }

      let resolvedHost: String
      let resolvedLanHost: String
      let resolvedFallbackIP: String
      if !tailscale.isEmpty {
        resolvedHost = tailscale
        if !explicitLan.isEmpty {
          resolvedLanHost = explicitLan
        } else if !rawHost.isEmpty && rawHost != tailscale && (isPrivateLANIPv4(rawHost) || rawHost.lowercased().hasSuffix(".local")) {
          resolvedLanHost = rawHost
        } else {
          resolvedLanHost = ""
        }
        if ip.isEmpty && !rawHost.isEmpty && isTailscaleIPv4(rawHost) {
          resolvedFallbackIP = rawHost
        } else {
          resolvedFallbackIP = ip
        }
      } else {
        resolvedHost = rawHost.isEmpty ? (!explicitLan.isEmpty ? explicitLan : ip) : rawHost
        resolvedLanHost = explicitLan
        resolvedFallbackIP = ip
      }
      return Parsed(host: resolvedHost, lanHost: resolvedLanHost, fallbackIP: resolvedFallbackIP, port: port, token: token)
    }

    if let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
       let host = comps.host, !host.isEmpty {
      let token = query("token")
      let port = comps.port ?? BaristaConnectionConfig.defaultPort
      guard !token.isEmpty else { return nil }
      return Parsed(host: host, lanHost: "", fallbackIP: "", port: port, token: token)
    }

    return nil
  }

  public static func makePairURI(
    host: String,
    lanHost: String = "",
    tailscale: String = "",
    ip: String = "",
    port: Int,
    token: String
  ) -> String {
    let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanLan = lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanTS = tailscale.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)

    let primaryHost = !cleanLan.isEmpty
      ? cleanLan
      : (cleanHost.isEmpty ? (cleanIP.isEmpty ? "127.0.0.1" : cleanIP) : cleanHost)
    let effectiveTS: String
    if !cleanTS.isEmpty {
      effectiveTS = cleanTS
    } else if !cleanLan.isEmpty && !cleanHost.isEmpty && cleanHost != cleanLan && !isLocalOrLANHost(cleanHost) && !isTailscaleIPv4(cleanHost) {
      effectiveTS = cleanHost
    } else {
      effectiveTS = ""
    }

    var comps = URLComponents()
    comps.scheme = "barista"
    comps.host = "pair"
    var items = [
      URLQueryItem(name: "host", value: primaryHost),
    ]
    if !effectiveTS.isEmpty {
      items.append(URLQueryItem(name: "tailscale", value: effectiveTS))
    }
    if !cleanIP.isEmpty {
      items.append(URLQueryItem(name: "ip", value: cleanIP))
    }
    items.append(URLQueryItem(name: "port", value: String(port)))
    items.append(URLQueryItem(name: "token", value: token))
    comps.queryItems = items
    return comps.string ?? "barista://pair"
  }
}

public struct WidgetSummary: Codable, Equatable, Sendable {
  public var hostname: String
  public var updatedAt: Date
  public var needsCount: Int
  public var workingCount: Int
  public var waitingCount: Int
  public var shownCount: Int
  public var headline: String
  public var detail: String
  public var todayTokens: Double

  public init(
    hostname: String = "Mac",
    updatedAt: Date = Date(),
    needsCount: Int = 0,
    workingCount: Int = 0,
    waitingCount: Int = 0,
    shownCount: Int = 0,
    headline: String = "All clear",
    detail: String = "No agents waiting on you",
    todayTokens: Double = 0
  ) {
    self.hostname = hostname
    self.updatedAt = updatedAt
    self.needsCount = needsCount
    self.workingCount = workingCount
    self.waitingCount = waitingCount
    self.shownCount = shownCount
    self.headline = headline
    self.detail = detail
    self.todayTokens = todayTokens
  }
}
