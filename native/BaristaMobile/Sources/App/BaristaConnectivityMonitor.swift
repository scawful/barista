import BaristaCore
import Combine
import Foundation
import Network

private final class HostSnapshotBox: @unchecked Sendable {
  private let lock = NSLock()
  private var hosts: [String] = []

  func get() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return hosts
  }

  func set(_ value: [String]) {
    lock.lock()
    hosts = value
    lock.unlock()
  }
}

private final class ConnectivityHandles: @unchecked Sendable {
  private let lock = NSLock()
  private var browser: NWBrowser?
  private var pathMonitor: NWPathMonitor?
  private var resolvers: [String: NWConnection] = [:]

  func setMonitor(_ monitor: NWPathMonitor?) {
    lock.lock()
    let previous = pathMonitor
    pathMonitor = monitor
    lock.unlock()
    previous?.cancel()
  }

  func setBrowser(_ newBrowser: NWBrowser?) {
    lock.lock()
    let previous = browser
    browser = newBrowser
    lock.unlock()
    previous?.cancel()
  }

  func hasResolver(for key: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return resolvers[key] != nil
  }

  func setResolver(_ connection: NWConnection, for key: String) {
    lock.lock()
    let previous = resolvers[key]
    resolvers[key] = connection
    lock.unlock()
    previous?.cancel()
  }

  func removeResolver(for key: String, matching connection: NWConnection? = nil) {
    lock.lock()
    let current = resolvers[key]
    let removed: NWConnection?
    if let connection, let current, current !== connection {
      removed = nil
    } else {
      removed = resolvers.removeValue(forKey: key)
    }
    lock.unlock()
    removed?.cancel()
  }

  func pruneResolvers(keeping activeKeys: Set<String>) {
    lock.lock()
    var stale: [NWConnection] = []
    for (key, conn) in resolvers where !activeKeys.contains(key) {
      stale.append(conn)
      resolvers.removeValue(forKey: key)
    }
    lock.unlock()
    for conn in stale {
      conn.cancel()
    }
  }

  func cancelAll() {
    lock.lock()
    let activeBrowser = browser
    let activeMonitor = pathMonitor
    let activeResolvers = Array(resolvers.values)
    browser = nil
    pathMonitor = nil
    resolvers.removeAll()
    lock.unlock()

    activeBrowser?.cancel()
    activeMonitor?.cancel()
    for conn in activeResolvers {
      conn.cancel()
    }
  }
}

@MainActor
final class BaristaConnectivityMonitor: ObservableObject {
  @Published private(set) var discoveredHosts: [String] = []
  @Published private(set) var networkAvailable: Bool = true

  var onNetworkOrDiscoveryChange: (() -> Void)?

  private nonisolated let hostSnapshotBox = HostSnapshotBox()
  private nonisolated let handles = ConnectivityHandles()
  private nonisolated let queue = DispatchQueue(label: "com.scawful.BaristaMobile.connectivity", qos: .utility)

  private var isStarted = false
  private var lastPathSignature: String?
  private var localHostnamesByKey: [String: String] = [:]
  private var resolvedHostsByKey: [String: String] = [:]

  nonisolated var currentHostsSnapshot: [String] {
    hostSnapshotBox.get()
  }

  deinit {
    handles.cancelAll()
  }

  func start() {
    guard !isStarted else { return }
    isStarted = true
    startPathMonitor()
    startBrowser()
  }

  func stop() {
    guard isStarted else { return }
    isStarted = false
    handles.cancelAll()
    lastPathSignature = nil
    localHostnamesByKey.removeAll()
    resolvedHostsByKey.removeAll()
    updateDiscoveredHosts(triggerCallback: false)
  }

  nonisolated static func sanitizeHost(_ raw: String) -> String {
    var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while host.hasSuffix(".") {
      host.removeLast()
    }
    host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty else { return "" }

    if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
      host = String(host.dropFirst().dropLast())
    }
    if let scopeIdx = host.firstIndex(of: "%") {
      host = String(host[..<scopeIdx])
    }
    if host.hasPrefix("[") {
      host.removeFirst()
    }
    if host.hasSuffix("]") {
      host.removeLast()
    }
    while host.hasSuffix(".") {
      host.removeLast()
    }
    host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    if host.lowercased().hasPrefix("fe80:") {
      return ""
    }
    return host
  }

  nonisolated static func localHostname(from serviceName: String) -> String? {
    var clean = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
    while clean.hasSuffix(".") {
      clean.removeLast()
    }
    clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return nil }
    if clean.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
      return nil
    }
    return clean.lowercased().hasSuffix(".local") ? clean : "\(clean).local"
  }

  private nonisolated static func extractHost(from endpoint: NWEndpoint?) -> String? {
    guard case .hostPort(let host, _) = endpoint else { return nil }
    let raw: String
    switch host {
    case .ipv4(let address):
      raw = "\(address)"
    case .ipv6(let address):
      raw = "\(address)"
    case .name(let hostname, _):
      raw = hostname
    @unknown default:
      raw = "\(host)"
    }
    let sanitized = sanitizeHost(raw)
    return sanitized.isEmpty ? nil : sanitized
  }

  private func startPathMonitor() {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      let available = (path.status == .satisfied)
      let interfaces = path.availableInterfaces
        .map { "\($0.name):\($0.type)" }
        .sorted()
        .joined(separator: ",")
      let signature = "\(path.status)|\(path.isExpensive)|\(path.isConstrained)|\(interfaces)"
      Task { @MainActor [weak self] in
        self?.handlePathUpdate(available: available, signature: signature)
      }
    }
    handles.setMonitor(monitor)
    monitor.start(queue: queue)
  }

  private func startBrowser() {
    let params = NWParameters.tcp
    params.includePeerToPeer = true
    let browser = NWBrowser(for: .bonjour(type: "_barista._tcp", domain: nil), using: params)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor [weak self] in
        self?.handleBrowseResults(results)
      }
    }
    browser.stateUpdateHandler = { [weak self] state in
      if case .failed = state {
        Task { @MainActor [weak self] in
          self?.restartBrowserAfterFailure()
        }
      }
    }
    handles.setBrowser(browser)
    browser.start(queue: queue)
  }

  private func restartBrowserAfterFailure() {
    guard isStarted else { return }
    handles.setBrowser(nil)
    queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isStarted else { return }
        self.startBrowser()
      }
    }
  }

  private func handlePathUpdate(available: Bool, signature: String) {
    guard isStarted else { return }
    let previousAvailable = networkAvailable
    let previousSignature = lastPathSignature
    networkAvailable = available
    lastPathSignature = signature

    if previousAvailable != available || (previousSignature != nil && previousSignature != signature) {
      if available {
        onNetworkOrDiscoveryChange?()
      }
    }
  }

  private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
    guard isStarted else { return }
    var activeKeys = Set<String>()
    var nextLocals: [String: String] = [:]

    for result in results {
      guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
      let key = "\(name)|\(type)|\(domain)"
      activeKeys.insert(key)
      if let localHost = Self.localHostname(from: name) {
        nextLocals[key] = localHost
      }
      if resolvedHostsByKey[key] == nil, !handles.hasResolver(for: key) {
        resolveService(endpoint: result.endpoint, key: key)
      }
    }

    localHostnamesByKey = nextLocals
    resolvedHostsByKey = resolvedHostsByKey.filter { activeKeys.contains($0.key) }
    handles.pruneResolvers(keeping: activeKeys)
    updateDiscoveredHosts(triggerCallback: true)
  }

  private func resolveService(endpoint: NWEndpoint, key: String) {
    let tcpOptions = NWProtocolTCP.Options()
    let params = NWParameters(tls: nil, tcp: tcpOptions)
    if let ipOptions = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
      ipOptions.version = .v4
    }

    let connection = NWConnection(to: endpoint, using: params)
    handles.setResolver(connection, for: key)

    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let self, let connection else { return }
      switch state {
      case .ready:
        let resolved = Self.extractHost(from: connection.currentPath?.remoteEndpoint)
        self.handles.removeResolver(for: key, matching: connection)
        guard let resolved else { return }
        Task { @MainActor [weak self] in
          guard let self, self.isStarted else { return }
          if self.resolvedHostsByKey[key] != resolved {
            self.resolvedHostsByKey[key] = resolved
            self.updateDiscoveredHosts(triggerCallback: true)
          }
        }
      case .failed, .cancelled:
        self.handles.removeResolver(for: key, matching: connection)
      default:
        break
      }
    }

    connection.start(queue: queue)

    queue.asyncAfter(deadline: .now() + 3.0) { [weak self, weak connection] in
      guard let self, let connection else { return }
      self.handles.removeResolver(for: key, matching: connection)
    }
  }

  private func updateDiscoveredHosts(triggerCallback: Bool) {
    let resolvedValues = resolvedHostsByKey.values.sorted()
    let lanIPv4s = resolvedValues.filter { BaristaPairing.isPrivateLANIPv4($0) }
    let otherResolved = resolvedValues.filter {
      !BaristaPairing.isPrivateLANIPv4($0) && !$0.lowercased().hasSuffix(".local")
    }
    let resolvedLocals = resolvedValues.filter { $0.lowercased().hasSuffix(".local") }
    let serviceLocals = localHostnamesByKey.values.sorted()

    var ordered: [String] = []
    var seen = Set<String>()
    for host in lanIPv4s + otherResolved + resolvedLocals + serviceLocals {
      let clean = host.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = clean.lowercased()
      if !clean.isEmpty, seen.insert(key).inserted {
        ordered.append(clean)
      }
    }

    let previous = discoveredHosts
    let previousLowerSet = Set(previous.map { $0.lowercased() })
    let addedNewHost = ordered.contains { !previousLowerSet.contains($0.lowercased()) }

    hostSnapshotBox.set(ordered)
    if ordered != previous {
      discoveredHosts = ordered
      if triggerCallback && addedNewHost {
        onNetworkOrDiscoveryChange?()
      }
    }
  }
}
