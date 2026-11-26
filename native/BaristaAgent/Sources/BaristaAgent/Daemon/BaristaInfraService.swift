import BaristaCore
import Darwin
import Foundation

public enum BaristaInfraError: Error, LocalizedError {
  case notFound(String)
  case invalidRequest(String)

  public var errorDescription: String? {
    switch self {
    case .notFound(let msg), .invalidRequest(let msg):
      return msg
    }
  }
}

/// Probes training runs under `~/src/training/runs` and multi-machine GPU/model fleet status.
/// All SSH/HTTP probes run off-thread with short timeouts and a TTL cache so HTTP endpoints never stall.
public final class BaristaInfraService {
  public static let shared = BaristaInfraService()

  public struct MachineSpec: Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let os: String
    public let tailscaleHost: String
    public let lanHost: String?
    public let sshTarget: String?
    public let ollamaPort: Int?
  }

  public let localAI: BaristaLocalAIService
  public let homeRoot: URL
  public let runsRoot: URL
  public let modelsRoot: URL
  public let datasetsRoot: URL
  public let modelPlanURL: URL?
  public let modelCatalogURL: URL?
  public let cacheTTL: TimeInterval
  public var onMutation: (@Sendable (String, String?) -> Void)?

  private let fm = FileManager.default
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "dev.barista.infra.refresh", qos: .utility)
  private let probeQueue = DispatchQueue(label: "dev.barista.infra.probes", qos: .utility, attributes: .concurrent)
  private var cachedSnapshot: InfraSnapshotResponse?
  private var cachedAt: Date = .distantPast
  private var refreshInFlight = false
  private var waiters: [DispatchSemaphore] = []

  public static let defaultMachines: [MachineSpec] = [
    MachineSpec(
      id: "oracle-m5",
      name: "Oracle-M5",
      role: "Mac Control Plane",
      os: "macOS · Apple Silicon",
      tailscaleHost: "100.115.9.3",
      lanHost: "192.168.1.216",
      sshTarget: nil,
      ollamaPort: 11434
    ),
    MachineSpec(
      id: "medical-mechanica",
      name: "Medical-Mechanica",
      role: "Primary Trainer · RTX 5090",
      os: "Windows",
      tailscaleHost: "100.104.53.21",
      lanHost: "192.168.1.234",
      sshTarget: "medical-mechanica",
      ollamaPort: nil
    ),
    MachineSpec(
      id: "eva-02",
      name: "EVA-02",
      role: "Eval & Local LLM · RTX 5060 Ti",
      os: "Windows",
      tailscaleHost: "100.122.116.112",
      lanHost: "192.168.1.209",
      sshTarget: "eva-02",
      ollamaPort: 11434
    ),
    MachineSpec(
      id: "halext-nj",
      name: "halext-nj",
      role: "Tailscale VPS",
      os: "Linux",
      tailscaleHost: "100.91.157.21",
      lanHost: nil,
      sshTarget: "halext-nj",
      ollamaPort: 11434
    ),
  ]

  public init(
    localAI: BaristaLocalAIService = BaristaLocalAIService(),
    runsRoot: URL? = nil,
    cacheTTL: TimeInterval = 25.0,
    env: [String: String] = ProcessInfo.processInfo.environment,
    modelsRoot: URL? = nil,
    datasetsRoot: URL? = nil,
    modelPlanURL: URL? = nil,
    modelCatalogURL: URL? = nil
  ) {
    self.localAI = localAI
    self.cacheTTL = cacheTTL
    let resolvedHome = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? localAI.config.home
    let homeURL = URL(fileURLWithPath: resolvedHome, isDirectory: true)
    self.homeRoot = homeURL

    if let runsRoot {
      self.runsRoot = runsRoot
    } else if let override = env["BARISTA_TRAINING_RUNS_DIR"], !override.isEmpty {
      self.runsRoot = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
    } else {
      self.runsRoot = homeURL.appendingPathComponent("src/training/runs", isDirectory: true)
    }

    if let modelsRoot {
      self.modelsRoot = modelsRoot
    } else if let override = env["BARISTA_MODELS_DIR"], !override.isEmpty {
      self.modelsRoot = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
    } else {
      self.modelsRoot = homeURL.appendingPathComponent("models", isDirectory: true)
    }

    if let datasetsRoot {
      self.datasetsRoot = datasetsRoot
    } else if let override = env["BARISTA_DATASETS_DIR"], !override.isEmpty {
      self.datasetsRoot = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
    } else {
      self.datasetsRoot = homeURL.appendingPathComponent("src/training/datasets", isDirectory: true)
    }

    self.modelPlanURL = modelPlanURL ?? Self.discoverModelPlanURL(home: homeURL, env: env)
    self.modelCatalogURL = modelCatalogURL ?? Self.discoverModelCatalogURL(home: homeURL, env: env)
  }

  /// Returns the cached infra snapshot immediately when fresh; triggers background refresh when stale.
  public func snapshot(force: Bool = false) -> InfraSnapshotResponse {
    let now = Date()
    lock.lock()
    if !force, let cached = cachedSnapshot {
      let age = now.timeIntervalSince(cachedAt)
      if age < cacheTTL {
        lock.unlock()
        return cached
      }
      var staleCopy = cached
      staleCopy.stale = true
      let shouldKickoff = !refreshInFlight
      if shouldKickoff {
        refreshInFlight = true
      }
      lock.unlock()
      if shouldKickoff {
        queue.async { [weak self] in
          self?.performRefreshAndNotify()
        }
      }
      return staleCopy
    }

    let sem = DispatchSemaphore(value: 0)
    waiters.append(sem)
    let shouldStart = !refreshInFlight
    if shouldStart {
      refreshInFlight = true
    }
    lock.unlock()

    if shouldStart {
      queue.async { [weak self] in
        self?.performRefreshAndNotify()
      }
    }

    _ = sem.wait(timeout: .now() + 5.5)

    lock.lock()
    let resolved = cachedSnapshot
    lock.unlock()
    if let resolved {
      return resolved
    }
    // Cold timeout fallback: always return local trainings + oracle-m5 + registry/plan immediately rather than hanging.
    let localTrainings = Self.parseTrainingRuns(root: runsRoot)
    let oracleResult = probeOracleM5(nowISO: Self.isoNow())
    let datasetEntries = Self.loadTrainingDatasets(datasetsRoot: datasetsRoot)
    let planSlots = Self.loadModelPortfolioPlan(
      planURL: modelPlanURL,
      catalogURL: modelCatalogURL,
      trainings: localTrainings,
      registry: oracleResult.registry,
      datasets: datasetEntries
    )
    return InfraSnapshotResponse(
      ok: true,
      generatedAt: Self.isoNow(),
      stale: true,
      machines: [oracleResult.node],
      trainings: localTrainings,
      vastInstances: [],
      modelRegistry: oracleResult.registry,
      modelPlan: planSlots,
      datasets: datasetEntries,
      planSourcePath: modelPlanURL?.path,
      catalogSourcePath: modelCatalogURL?.path,
      registrySourcePath: oracleResult.registryPath
    )
  }

  /// Fast local-only list of training runs, sorted newest first.
  public func listTrainings(force: Bool = false) -> [TrainingRunEntry] {
    if !force {
      lock.lock()
      let cached = cachedSnapshot
      let fresh = Date().timeIntervalSince(cachedAt) < cacheTTL
      lock.unlock()
      if fresh, let cached {
        return cached.trainings
      }
    }
    return Self.parseTrainingRuns(root: runsRoot)
  }

  /// Reads the trailing `lines` from the primary log of `runID` (local or cached remote MECHANICA run).
  public func tailLog(runID: String, lines: Int = 120) throws -> TrainingLogResponse {
    let cleanID = runID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanID.isEmpty, !cleanID.contains("/"), !cleanID.contains("..") else {
      throw BaristaInfraError.invalidRequest("Invalid training run identifier")
    }
    let clampedLines = min(max(1, lines), 600)
    let runDir = runsRoot.appendingPathComponent(cleanID, isDirectory: true)
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: runDir.path, isDirectory: &isDir), isDir.boolValue {
      guard let logURL = Self.primaryLogURL(in: runDir) else {
        return TrainingLogResponse(ok: true, runID: cleanID, logPath: "", lines: [])
      }
      let raw = Self.readTailUTF8(url: logURL, maxBytes: 128 * 1024)
      let split = raw
        .replacingOccurrences(of: "\r\n", with: "\n")
        .components(separatedBy: "\n")
      let trimmed = split.last == "" ? Array(split.dropLast()) : split
      let tail = Array(trimmed.suffix(clampedLines))
      return TrainingLogResponse(ok: true, runID: cleanID, logPath: logURL.path, lines: tail)
    }

    lock.lock()
    let remoteRun = cachedSnapshot?.trainings.first { $0.id == cleanID && $0.isRemote }
    lock.unlock()
    if let remoteRun {
      guard let logPath = remoteRun.logPath, !logPath.isEmpty else {
        return TrainingLogResponse(ok: true, runID: cleanID, logPath: "", lines: [])
      }
      let sshTarget = Self.defaultMachines.first(where: { $0.id == remoteRun.host })?.sshTarget ?? remoteRun.host
      let escapedPath = logPath.replacingOccurrences(of: "'", with: "''")
      let ps = """
      $ProgressPreference='SilentlyContinue'
      $ErrorActionPreference='SilentlyContinue'
      [Console]::OutputEncoding=[System.Text.Encoding]::UTF8
      if (Test-Path -LiteralPath '\(escapedPath)') {
        Get-Content -LiteralPath '\(escapedPath)' -Tail \(clampedLines) -Encoding UTF8
      }
      """
      let encoded = (ps.data(using: .utf16LittleEndian) ?? Data()).base64EncodedString()
      let res = Self.runProcess(
        "/usr/bin/ssh",
        args: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "StrictHostKeyChecking=no", sshTarget,
               "powershell -NoProfile -EncodedCommand \(encoded)"],
        timeout: 4.5
      )
      guard res.exitCode == 0 else {
        let err = Self.cleanSSHError(res.stderr)
        throw BaristaInfraError.notFound(err.isEmpty ? "Unable to tail remote log '\(cleanID)'" : err)
      }
      let split = res.stdout
        .replacingOccurrences(of: "\r\n", with: "\n")
        .components(separatedBy: "\n")
      let trimmed = split.last == "" ? Array(split.dropLast()) : split
      return TrainingLogResponse(ok: true, runID: cleanID, logPath: logPath, lines: Array(trimmed.suffix(clampedLines)))
    }

    throw BaristaInfraError.notFound("Training run '\(cleanID)' not found")
  }

  // MARK: - Refresh Pipeline

  private func performRefreshAndNotify() {
    let fresh = buildFreshSnapshot()
    lock.lock()
    cachedSnapshot = fresh
    cachedAt = Date()
    refreshInFlight = false
    let pendingWaiters = waiters
    waiters.removeAll()
    lock.unlock()

    for sem in pendingWaiters {
      sem.signal()
    }
    onMutation?("infra_updated", nil)
  }

  private func buildFreshSnapshot() -> InfraSnapshotResponse {
    let now = Date()
    let nowISO = Self.isoNow()
    let group = DispatchGroup()
    let resLock = NSLock()

    var localTrainings: [TrainingRunEntry] = []
    var remoteTrainings: [TrainingRunEntry] = []
    var vastInstances: [VastInstanceEntry] = []
    var datasets: [TrainingDatasetEntry] = []
    var machineByID: [String: MachineNodeEntry] = [:]
    var macRegistry: [ModelRegistryEntry] = []
    var macRegistryPath: String?

    group.enter()
    probeQueue.async { [runsRoot] in
      let parsed = Self.parseTrainingRuns(root: runsRoot, now: now)
      resLock.lock()
      localTrainings = parsed
      resLock.unlock()
      group.leave()
    }

    group.enter()
    probeQueue.async { [weak self] in
      let parsed = self?.probeRemoteTrainings(sshTarget: "medical-mechanica", now: now) ?? []
      resLock.lock()
      remoteTrainings = parsed
      resLock.unlock()
      group.leave()
    }

    group.enter()
    probeQueue.async { [datasetsRoot] in
      let loaded = Self.loadTrainingDatasets(datasetsRoot: datasetsRoot)
      resLock.lock()
      datasets = loaded
      resLock.unlock()
      group.leave()
    }

    group.enter()
    probeQueue.async { [weak self] in
      let vast = self?.probeVastAI() ?? []
      resLock.lock()
      vastInstances = vast
      resLock.unlock()
      group.leave()
    }

    for spec in Self.defaultMachines {
      group.enter()
      probeQueue.async { [weak self] in
        guard let self else {
          group.leave()
          return
        }
        let node: MachineNodeEntry
        switch spec.id {
        case "oracle-m5":
          let result = self.probeOracleM5(nowISO: nowISO)
          node = result.node
          resLock.lock()
          macRegistry = result.registry
          macRegistryPath = result.registryPath
          resLock.unlock()
        case "medical-mechanica", "eva-02":
          node = self.probeWindowsHost(spec, nowISO: nowISO)
        case "halext-nj":
          node = self.probeLinuxHost(spec, nowISO: nowISO)
        default:
          node = MachineNodeEntry(id: spec.id, name: spec.name, role: spec.role, os: spec.os, host: spec.tailscaleHost, updatedAt: nowISO)
        }
        resLock.lock()
        machineByID[spec.id] = node
        resLock.unlock()
        group.leave()
      }
    }

    _ = group.wait(timeout: .now() + 6.0)

    let mergedTrainings = Self.mergeTrainingRuns(local: localTrainings, remote: remoteTrainings)
    let planSlots = Self.loadModelPortfolioPlan(
      planURL: modelPlanURL,
      catalogURL: modelCatalogURL,
      trainings: mergedTrainings,
      registry: macRegistry,
      datasets: datasets
    )

    let orderedMachines = Self.defaultMachines.map { spec in
      machineByID[spec.id] ?? MachineNodeEntry(
        id: spec.id,
        name: spec.name,
        role: spec.role,
        os: spec.os,
        host: spec.tailscaleHost,
        lanHost: spec.lanHost,
        online: false,
        route: "offline",
        error: "Probe timed out",
        updatedAt: nowISO
      )
    }

    return InfraSnapshotResponse(
      ok: true,
      generatedAt: nowISO,
      stale: false,
      machines: orderedMachines,
      trainings: mergedTrainings,
      vastInstances: vastInstances,
      modelRegistry: macRegistry,
      modelPlan: planSlots,
      datasets: datasets,
      planSourcePath: modelPlanURL?.path,
      catalogSourcePath: modelCatalogURL?.path,
      registrySourcePath: macRegistryPath
    )
  }

  // MARK: - Machine Probes

  private func probeOracleM5(nowISO: String) -> (node: MachineNodeEntry, registry: [ModelRegistryEntry], registryPath: String?) {
    let local = localAI.listModels()
    let hasMLXEmbed = Self.hasMLXEmbeddingsRuntime(homeRoot: homeRoot, modelsRoot: modelsRoot)
    let loadedRegistry = Self.loadModelRegistry(
      modelsRoot: modelsRoot,
      homeRoot: homeRoot,
      localModels: local.models,
      mlxEmbeddingsAvailable: hasMLXEmbed
    )

    var services: [String] = ["pocket-hub"]
    if local.lmStudioReachable { services.append("lm-studio") }
    if local.ollamaReachable { services.append("ollama") }
    if hasMLXEmbed { services.append("mlx-embeddings") }

    var models: [MachineModelEntry] = local.models.map { item in
      MachineModelEntry(
        id: item.id,
        name: item.displayName,
        backend: item.backend,
        format: item.quantization.isEmpty ? item.architecture : item.quantization,
        sizeBytes: item.sizeBytes > 0 ? item.sizeBytes : nil,
        loaded: item.loaded,
        path: nil
      )
    }

    let existingStems = Set(models.map { Self.canonicalModelStem($0.name) })
    for entry in loadedRegistry.entries where entry.existsOnDisk {
      let stem = Self.canonicalModelStem(entry.id)
      // Keep MLX entries distinct even when a GGUF variant exists in LM Studio, unless already listed under mlx.
      let backendTag = entry.format.lowercased() == "mlx" ? "mlx" : "gguf"
      let alreadyHasBackend = models.contains {
        $0.backend.lowercased() == backendTag && Self.canonicalModelStem($0.name) == stem
      }
      if alreadyHasBackend || (backendTag == "gguf" && existingStems.contains(stem)) {
        continue
      }
      models.append(MachineModelEntry(
        id: "registry:\(entry.id)",
        name: entry.id,
        backend: backendTag,
        format: entry.format,
        sizeBytes: entry.sizeBytes,
        loaded: entry.loaded,
        path: entry.path
      ))
    }

    let uptime = Self.localUptimeString()
    let node = MachineNodeEntry(
      id: "oracle-m5",
      name: "Oracle-M5",
      role: "Mac Control Plane",
      os: "macOS · Apple Silicon",
      host: BaristaTailscale.tailscaleIP() ?? "100.115.9.3",
      lanHost: BaristaTailscale.lanIPv4() ?? "192.168.1.216",
      online: true,
      route: "local",
      gpu: nil,
      uptime: uptime,
      services: services,
      models: models,
      modelCount: models.count,
      error: nil,
      updatedAt: nowISO
    )
    return (node, loadedRegistry.entries, loadedRegistry.registryPath)
  }

  private func probeWindowsHost(_ spec: MachineSpec, nowISO: String) -> MachineNodeEntry {
    guard let sshTarget = spec.sshTarget else {
      return MachineNodeEntry(id: spec.id, name: spec.name, role: spec.role, os: spec.os, host: spec.tailscaleHost, updatedAt: nowISO)
    }

    let psScript: String
    if spec.id == "medical-mechanica" {
      psScript = #"""
$ProgressPreference='SilentlyContinue'
$ErrorActionPreference='SilentlyContinue'
$gpu=(nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu,power.draw --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
$os=[Environment]::OSVersion.VersionString
$models=@()
foreach($dir in @('D:\models','D:\models\gguf','D:\models\hf','D:\models\hf-merged','D:\models\adapters','D:\models\checkpoints')){
  if(Test-Path $dir){
    $tag=Split-Path $dir -Leaf
    if($dir -eq 'D:\models'){ $tag='dir' }
    Get-ChildItem -LiteralPath $dir -Force | Select-Object -First 40 | ForEach-Object {
      $models += "$tag|$($_.Name)|$(if($_.PSIsContainer){0}else{$_.Length})|$($_.FullName)"
    }
  }
}
Write-Output ("GPU=" + $gpu)
Write-Output ("OS=" + $os)
foreach($m in $models){ Write-Output ("MODEL=" + $m) }
"""#
    } else {
      psScript = #"""
$ProgressPreference='SilentlyContinue'
$ErrorActionPreference='SilentlyContinue'
$gpu=(nvidia-smi --query-gpu=name,memory.used,memory.total,utilization.gpu,temperature.gpu,power.draw --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
$os=[Environment]::OSVersion.VersionString
$models=@()
foreach($dir in @('D:\models\gguf','C:\models\hf','C:\models\rsi-candidates','C:\Users\starw\.lmstudio\models')){
  if(Test-Path $dir){
    $tag=Split-Path $dir -Leaf
    if($dir -like '*lmstudio*'){ $tag='lmstudio' }
    Get-ChildItem -LiteralPath $dir -Force | Select-Object -First 40 | ForEach-Object {
      $models += "$tag|$($_.Name)|$(if($_.PSIsContainer){0}else{$_.Length})|$($_.FullName)"
    }
  }
}
Write-Output ("GPU=" + $gpu)
Write-Output ("OS=" + $os)
foreach($m in $models){ Write-Output ("MODEL=" + $m) }
"""#
    }

    let encoded = (psScript.data(using: .utf16LittleEndian) ?? Data()).base64EncodedString()
    let sshRes = Self.runProcess(
      "/usr/bin/ssh",
      args: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "StrictHostKeyChecking=no", sshTarget,
             "powershell -NoProfile -EncodedCommand \(encoded)"],
      timeout: 4.0
    )

    var services: [String] = []
    var ollamaModels: [MachineModelEntry] = []
    if let port = spec.ollamaPort {
      let hostsToTry = [spec.lanHost, spec.tailscaleHost].compactMap { $0 }
      for host in hostsToTry {
        if let data = Self.httpGetData("http://\(host):\(port)/api/tags", timeout: 1.2) {
          let psData = Self.httpGetData("http://\(host):\(port)/api/ps", timeout: 0.9)
          let parsed = BaristaLocalAIService.parseOllamaModels(tagsData: data, psData: psData)
          services.append("ollama")
          ollamaModels = parsed.map { item in
            MachineModelEntry(
              id: "ollama:\(item.id)",
              name: item.displayName,
              backend: "ollama",
              format: item.quantization.isEmpty ? item.architecture : item.quantization,
              sizeBytes: item.sizeBytes > 0 ? item.sizeBytes : nil,
              loaded: item.loaded,
              path: nil
            )
          }
          break
        }
      }
    }

    var gpu: MachineGPUInfo?
    var osLabel = spec.os
    var fsModels: [MachineModelEntry] = []
    var seenNames: Set<String> = Set(ollamaModels.map { $0.name.lowercased() })

    if sshRes.exitCode == 0 {
      services.insert("ssh", at: 0)
      let lines: [String] = sshRes.stdout.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
      for raw in lines {
        let line = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if line.hasPrefix("GPU=") {
          let csv = String(line.dropFirst(4)).trimmingCharacters(in: CharacterSet.whitespaces)
          gpu = Self.parseNvidiaSMILine(csv)
        } else if line.hasPrefix("OS=") {
          let val = String(line.dropFirst(3)).trimmingCharacters(in: CharacterSet.whitespaces)
          if !val.isEmpty { osLabel = val.contains("Windows") ? val : "Windows · \(val)" }
        } else if line.hasPrefix("MODEL=") {
          let parts = String(line.dropFirst(6)).components(separatedBy: "|")
          if parts.count >= 4 {
            let tag = parts[0].trimmingCharacters(in: CharacterSet.whitespaces)
            let name = parts[1].trimmingCharacters(in: CharacterSet.whitespaces)
            let size = Int64(parts[2].trimmingCharacters(in: CharacterSet.whitespaces))
            let path = parts[3].trimmingCharacters(in: CharacterSet.whitespaces)
            guard !name.isEmpty else { continue }
            let key = "\(tag):\(name)".lowercased()
            guard !seenNames.contains(key) else { continue }
            seenNames.insert(key)
            // Keep `dir` root folders concise by skipping noisy container directories when inner tags exist
            if tag == "dir", ["gguf", "hf", "hf-cache", "hf-merged", "adapters", "checkpoints", "misc", "modelfiles", "offload", "configs", "datasets-models", "training-models"].contains(name.lowercased()) {
              continue
            }
            let fmt = name.lowercased().hasSuffix(".gguf") ? "GGUF" : (tag == "adapters" ? "LoRA" : nil)
            fsModels.append(MachineModelEntry(
              id: "\(spec.id):\(tag):\(name)",
              name: name,
              backend: tag,
              format: fmt,
              sizeBytes: (size ?? 0) > 0 ? size : nil,
              loaded: false,
              path: path
            ))
          }
        }
      }
      if gpu != nil {
        services.append("cuda")
      }
    }

    let combinedModels = ollamaModels + fsModels
    let online = sshRes.exitCode == 0 || !ollamaModels.isEmpty
    let route = sshRes.exitCode == 0 ? "ssh" : (ollamaModels.isEmpty ? "offline" : "http")
    let errorMsg: String? = online ? nil : {
      let cleanErr = Self.cleanSSHError(sshRes.stderr)
      return cleanErr.isEmpty ? "Host unreachable" : cleanErr
    }()

    return MachineNodeEntry(
      id: spec.id,
      name: spec.name,
      role: spec.role,
      os: osLabel,
      host: spec.tailscaleHost,
      lanHost: spec.lanHost,
      online: online,
      route: route,
      gpu: gpu,
      uptime: nil,
      services: services,
      models: combinedModels,
      modelCount: combinedModels.count,
      error: errorMsg,
      updatedAt: nowISO
    )
  }

  private func probeLinuxHost(_ spec: MachineSpec, nowISO: String) -> MachineNodeEntry {
    guard let sshTarget = spec.sshTarget else {
      return MachineNodeEntry(id: spec.id, name: spec.name, role: spec.role, os: spec.os, host: spec.tailscaleHost, updatedAt: nowISO)
    }

    let cmd = "echo KERNEL=$(uname -sr); echo UPTIME=$(uptime -p 2>/dev/null || uptime | sed 's/.*up //; s/, *[0-9]* user.*//'); (command -v ollama >/dev/null && systemctl is-active --quiet ollama && echo SVC=ollama) || true"
    let sshRes = Self.runProcess(
      "/usr/bin/ssh",
      args: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "StrictHostKeyChecking=no", sshTarget, cmd],
      timeout: 3.5
    )

    var services: [String] = []
    var osLabel = spec.os
    var uptime: String?
    if sshRes.exitCode == 0 {
      services.append("ssh")
      for raw in sshRes.stdout.components(separatedBy: "\n") {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("KERNEL=") {
          let val = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
          if !val.isEmpty { osLabel = val }
        } else if line.hasPrefix("UPTIME=") {
          let val = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
          if !val.isEmpty { uptime = val }
        } else if line.hasPrefix("SVC=") {
          let svc = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
          if !svc.isEmpty { services.append(svc) }
        }
      }
    }

    var ollamaModels: [MachineModelEntry] = []
    if let port = spec.ollamaPort,
       let data = Self.httpGetData("http://\(spec.tailscaleHost):\(port)/api/tags", timeout: 1.0) {
      let parsed = BaristaLocalAIService.parseOllamaModels(tagsData: data, psData: nil)
      if !services.contains("ollama") { services.append("ollama") }
      ollamaModels = parsed.map { item in
        MachineModelEntry(
          id: "halext:ollama:\(item.id)",
          name: item.displayName,
          backend: "ollama",
          format: item.quantization.isEmpty ? nil : item.quantization,
          sizeBytes: item.sizeBytes > 0 ? item.sizeBytes : nil,
          loaded: item.loaded,
          path: nil
        )
      }
    }

    let online = sshRes.exitCode == 0
    return MachineNodeEntry(
      id: spec.id,
      name: spec.name,
      role: spec.role,
      os: osLabel,
      host: spec.tailscaleHost,
      lanHost: spec.lanHost,
      online: online,
      route: online ? "ssh" : "offline",
      gpu: nil,
      uptime: uptime,
      services: services,
      models: ollamaModels,
      modelCount: ollamaModels.count,
      error: online ? nil : "Host unreachable",
      updatedAt: nowISO
    )
  }

  private func probeVastAI() -> [VastInstanceEntry] {
    let candidates = [
      "/opt/homebrew/bin/vastai",
      "\(localAI.config.home)/.local/bin/vastai",
      "\(localAI.config.home)/src/training/.venv/bin/vastai",
      "\(localAI.config.home)/src/config/dotfiles/bin/vastai",
    ]
    guard let exe = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
      return []
    }
    let res = Self.runProcess(exe, args: ["show", "instances", "--raw"], timeout: 4.0)
    guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else { return [] }
    guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
    return arr.compactMap { row in
      let idVal = (row["id"] as? NSNumber)?.stringValue ?? (row["id"] as? String) ?? ""
      guard !idVal.isEmpty else { return nil }
      let label = (row["label"] as? String) ?? ""
      let gpu = (row["gpu_name"] as? String) ?? "GPU"
      let numGpus = (row["num_gpus"] as? NSNumber)?.intValue ?? 1
      let status = (row["actual_status"] as? String) ?? (row["cur_state"] as? String) ?? "unknown"
      let dph = (row["dph_total"] as? NSNumber)?.doubleValue
      let sshHost = row["ssh_host"] as? String
      let sshPort = (row["ssh_port"] as? NSNumber)?.intValue
      return VastInstanceEntry(
        id: idVal,
        label: label,
        gpuName: gpu,
        numGpus: numGpus,
        status: status,
        dphTotal: dph,
        sshHost: sshHost,
        sshPort: sshPort
      )
    }
  }

  // MARK: - Training Run Parsing

  public static func parseTrainingRuns(root: URL, limit: Int = 50, now: Date = Date()) -> [TrainingRunEntry] {
    let fm = FileManager.default
    guard let children = try? fm.contentsOfDirectory(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }

    let dirs = children.compactMap { url -> (URL, Date)? in
      guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
            values.isDirectory == true else { return nil }
      return (url, values.contentModificationDate ?? .distantPast)
    }
    .sorted { $0.1 > $1.1 }
    .prefix(max(1, limit))

    let entries = dirs.compactMap { url, _ -> (TrainingRunEntry, Date)? in
      guard let parsed = parseTrainingRun(at: url, now: now) else { return nil }
      let mtime = parseISO(parsed.updatedAt) ?? .distantPast
      return (parsed, mtime)
    }

    return entries
      .sorted { $0.1 > $1.1 }
      .map(\.0)
  }

  public static func parseTrainingRun(at dir: URL, now: Date = Date()) -> TrainingRunEntry? {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(
      at: dir,
      includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
      options: [.skipsHiddenFiles]
    ) else {
      return nil
    }

    let byName = Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent.lowercased(), $0) })
    let metricsURL = byName["metrics.jsonl"]
    let doneURL = files.first {
      let lower = $0.lastPathComponent.lowercased()
      return lower.hasPrefix("wave") && lower.hasSuffix("_done.txt")
    }
    let stateURL = byName["run_state.json"]
    let gpuURL = byName["gpu_samples.csv"]
    let logURL = primaryLogURL(in: dir)

    // Ignore non-training folders.
    guard metricsURL != nil || doneURL != nil || stateURL != nil || gpuURL != nil else {
      return nil
    }

    var host = "medical-mechanica"
    var backend = "local-rtx"
    var maxSteps: Int?
    var allPoints: [TrainingMetricPoint] = []
    var latestTimestamp: String?
    var peakAllocatedMiB: Int?
    var peakReservedMiB: Int?

    if let metricsURL,
       let raw = try? String(contentsOf: metricsURL, encoding: .utf8) {
      let clean = stripBOM(raw).replacingOccurrences(of: "\r\n", with: "\n")
      let parsedMetrics = parseMetricsLines(clean.components(separatedBy: "\n"), defaultHost: host)
      host = parsedMetrics.host
      maxSteps = parsedMetrics.maxSteps
      allPoints = parsedMetrics.points
      latestTimestamp = parsedMetrics.latestTimestamp
      peakAllocatedMiB = parsedMetrics.peakAllocatedMiB
      peakReservedMiB = parsedMetrics.peakReservedMiB
    }

    var gpuPeakVRAM: Int?
    var gpuPeakPower: Double?
    var gpuPeakTemp: Int?
    if let gpuURL,
       let rawGPU = try? String(contentsOf: gpuURL, encoding: .utf8) {
      let lines = stripBOM(rawGPU).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
      for raw in lines {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("timestamp") else { continue }
        let cols = trimmed.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard cols.count >= 6 else { continue }
        if let used = Int(cols[1]) { gpuPeakVRAM = max(gpuPeakVRAM ?? 0, used) }
        if let pwr = Double(cols[4]) { gpuPeakPower = max(gpuPeakPower ?? 0, pwr) }
        if let temp = Int(cols[5]) { gpuPeakTemp = max(gpuPeakTemp ?? 0, temp) }
      }
    }

    var doneKV: [String: String] = [:]
    if let doneURL,
       let rawDone = try? String(contentsOf: doneURL, encoding: .utf8) {
      doneKV = parseDoneKV(rawDone)
    }

    var stateObj: [String: Any]?
    if let stateURL,
       let data = try? Data(contentsOf: stateURL),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
      stateObj = obj
      if let ts = obj["updated_at"] as? String, latestTimestamp == nil {
        latestTimestamp = ts
      }
      if let finalDir = obj["final_dir"] as? String, finalDir.contains("C:\\") {
        host = "medical-mechanica"
      }
    }

    // Eval summaries from *.regraded.json (or *.json eval reports)
    let evalSummary = summarizeEvals(in: files)

    let latestModDate = [dir, metricsURL, doneURL, stateURL, gpuURL, logURL]
      .compactMap { $0 }
      .compactMap { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
      .max() ?? dirModificationDate(dir, fm: fm)

    let activeRecent = (metricsURL != nil || logURL != nil) && now.timeIntervalSince(latestModDate) < 180
    let updatedISO = latestTimestamp ?? isoString(from: latestModDate)
    if dir.lastPathComponent.lowercased().contains("vast") {
      backend = "vastai"
    }

    return assembleTrainingRun(
      id: dir.lastPathComponent,
      name: dir.lastPathComponent,
      host: host,
      backend: backend,
      isRemote: false,
      campaign: nil,
      stage: nil,
      isActiveProcess: false,
      activeRecent: activeRecent,
      maxSteps: maxSteps,
      allPoints: allPoints,
      peakAllocatedMiB: peakAllocatedMiB,
      peakReservedMiB: peakReservedMiB,
      gpuPeakVRAM: gpuPeakVRAM,
      gpuPeakPower: gpuPeakPower,
      gpuPeakTemp: gpuPeakTemp,
      doneKV: doneKV,
      stateObj: stateObj,
      evalSummary: evalSummary,
      path: dir.path,
      logPath: logURL?.path,
      updatedAt: updatedISO
    )
  }

  private static func parseMetricsLines(
    _ lines: [String],
    defaultHost: String
  ) -> (
    host: String,
    maxSteps: Int?,
    points: [TrainingMetricPoint],
    latestTimestamp: String?,
    peakAllocatedMiB: Int?,
    peakReservedMiB: Int?
  ) {
    var host = defaultHost
    var maxSteps: Int?
    var allPoints: [TrainingMetricPoint] = []
    var latestTimestamp: String?
    var peakAllocatedMiB: Int?
    var peakReservedMiB: Int?

    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty,
            let data = trimmed.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
      let kind = (obj["type"] as? String) ?? ""
      if let ts = obj["timestamp"] as? String, !ts.isEmpty {
        latestTimestamp = ts
      }
      if kind == "train_start" {
        if let total = (obj["total_steps"] as? NSNumber)?.intValue {
          maxSteps = total
        }
        if let gpuName = obj["gpu_name"] as? String {
          if gpuName.contains("5060") {
            host = "eva-02"
          } else if gpuName.contains("5090") {
            host = "medical-mechanica"
          }
        }
      } else if kind == "metrics" || (obj["step"] != nil && obj["loss"] != nil) {
        let step = (obj["step"] as? NSNumber)?.intValue ?? 0
        let loss = (obj["loss"] as? NSNumber)?.doubleValue ?? 0
        let epoch = (obj["epoch"] as? NSNumber)?.doubleValue
        let lr = (obj["learning_rate"] as? NSNumber)?.doubleValue
        let gradNorm = (obj["grad_norm"] as? NSNumber)?.doubleValue
        let alloc = (obj["max_mem_allocated_mib"] as? NSNumber)?.intValue
        let resv = (obj["max_mem_reserved_mib"] as? NSNumber)?.intValue
        let ts = obj["timestamp"] as? String
        if let alloc { peakAllocatedMiB = max(peakAllocatedMiB ?? 0, alloc) }
        if let resv { peakReservedMiB = max(peakReservedMiB ?? 0, resv) }
        allPoints.append(TrainingMetricPoint(
          step: step,
          epoch: epoch,
          loss: loss,
          learningRate: lr,
          gradNorm: gradNorm,
          vramAllocatedMiB: alloc,
          vramReservedMiB: resv,
          timestamp: ts
        ))
      }
    }
    return (host, maxSteps, allPoints, latestTimestamp, peakAllocatedMiB, peakReservedMiB)
  }

  private static func parseDoneKV(_ rawDone: String) -> [String: String] {
    var doneKV: [String: String] = [:]
    let tokens = stripBOM(rawDone)
      .components(separatedBy: CharacterSet.whitespacesAndNewlines)
      .filter { !$0.isEmpty }
    for token in tokens {
      let parts = token.split(separator: "=", maxSplits: 1)
      if parts.count == 2 {
        doneKV[String(parts[0])] = String(parts[1])
      }
    }
    return doneKV
  }

  private static func assembleTrainingRun(
    id: String,
    name: String,
    host: String,
    backend: String,
    isRemote: Bool,
    campaign: String?,
    stage: String?,
    isActiveProcess: Bool,
    activeRecent: Bool,
    maxSteps: Int?,
    allPoints: [TrainingMetricPoint],
    peakAllocatedMiB: Int?,
    peakReservedMiB: Int?,
    gpuPeakVRAM: Int?,
    gpuPeakPower: Double?,
    gpuPeakTemp: Int?,
    doneKV: [String: String],
    stateObj: [String: Any]?,
    evalSummary: String?,
    path: String,
    logPath: String?,
    updatedAt: String
  ) -> TrainingRunEntry {
    let status: String
    if !doneKV.isEmpty {
      let rcValues = doneKV.filter { $0.key.hasPrefix("rc") }.compactMap { Int($0.value) }
      let failed = rcValues.contains { $0 > 0 }
      let ranAny = rcValues.contains { $0 == 0 }
      if failed {
        status = "failed"
      } else if ranAny {
        status = "completed"
      } else {
        status = "stopped"
      }
    } else if isActiveProcess {
      status = "running"
    } else if let stateStatus = (stateObj?["status"] as? String)?.lowercased(), !stateStatus.isEmpty {
      if stateStatus == "running" && !activeRecent {
        status = "stopped"
      } else {
        status = stateStatus
      }
    } else if activeRecent {
      status = "running"
    } else if !allPoints.isEmpty {
      status = "stopped"
    } else {
      status = "unknown"
    }

    let step = allPoints.last?.step ?? 0
    let epoch = allPoints.last?.epoch
    let latestLoss = allPoints.last?.loss
    let minLoss = allPoints.map(\.loss).min()
    let downsampled = downsample(allPoints, maxCount: 80)

    let peakVramMiB = max(doneKV["peak_vram_mib"].flatMap(Int.init) ?? 0, max(peakReservedMiB ?? 0, gpuPeakVRAM ?? 0))
    let resolvedVRAM: Int? = peakVramMiB > 0 ? peakVramMiB : nil
    let peakPowerW = doneKV["peak_power_w"].flatMap(Double.init) ?? gpuPeakPower
    let peakTempC = doneKV["peak_temp_c"].flatMap(Int.init) ?? gpuPeakTemp
    let elapsedSec = doneKV["secs"].flatMap(Int.init)

    var summaryParts: [String] = []
    if let stateTask = stateObj?["task"] as? String, !stateTask.isEmpty {
      summaryParts.append(stateTask)
    }
    if step > 0 {
      summaryParts.append(maxSteps.map { "step \(step)/\($0)" } ?? "step \(step)")
    }
    if let latestLoss {
      summaryParts.append(String(format: "loss %.3f", latestLoss))
    }
    if let failedStage = doneKV.first(where: { $0.key.hasPrefix("rc") && (Int($0.value) ?? 0) > 0 }) {
      summaryParts.append("\(failedStage.key)=\(failedStage.value)")
    } else if let evalSummary {
      summaryParts.append(evalSummary)
    }
    if summaryParts.isEmpty {
      summaryParts.append(status.capitalized)
    }

    return TrainingRunEntry(
      id: id,
      name: name,
      host: host,
      backend: backend,
      status: status,
      step: step,
      maxSteps: maxSteps,
      epoch: epoch,
      latestLoss: latestLoss,
      minLoss: minLoss,
      lossHistory: downsampled,
      peakVramMiB: resolvedVRAM,
      peakPowerW: peakPowerW,
      peakTempC: peakTempC,
      elapsedSec: elapsedSec,
      summary: summaryParts.joined(separator: " · "),
      evalSummary: evalSummary,
      path: path,
      logPath: logPath,
      updatedAt: updatedAt,
      isRemote: isRemote,
      campaign: campaign,
      stage: stage
    )
  }

  /// Probes live and recent training campaign outputs on `medical-mechanica` over read-only SSH.
  private func probeRemoteTrainings(sshTarget: String, now: Date = Date()) -> [TrainingRunEntry] {
    let psScript = #"""
$ProgressPreference='SilentlyContinue';$ErrorActionPreference='SilentlyContinue'
$ac=(Get-CimInstance Win32_Process|?{$_.CommandLine -match 'train_zelda|run_somaria|somaria|unsloth|dpo'}|%{$_.CommandLine.ToLowerInvariant()}) -join "`n"
$cr='D:\src\training-campaigns'
$out=@()
if(Test-Path $cr){
foreach($c in (Get-ChildItem -LiteralPath $cr -Directory|Sort LastWriteTime -Desc|Select -First 5)){
$op=Join-Path $c.FullName 'output';if(!(Test-Path $op)){continue}
$ep=@();foreach($sh in (Get-ChildItem -LiteralPath $op -Directory -Filter 'shootout*')){foreach($jf in (Get-ChildItem -LiteralPath $sh.FullName -Filter '*.regraded.json'|Select -First 3)){$ep+=(Get-Content -LiteralPath $jf.FullName -Raw)}}
foreach($d in (Get-ChildItem -LiteralPath $op -Directory|?{$_.Name -notlike 'shootout*'})){
$mp=Join-Path $d.FullName 'metrics.jsonl';$sp=Join-Path $d.FullName 'run_state.json';$gp=Join-Path $d.FullName 'gpu_samples.csv'
$df=Get-ChildItem -LiteralPath $d.FullName -File|?{$_.Name -match '(?i)^wave.*_done\.txt$'}|Select -First 1
if(!(Test-Path $mp) -and !(Test-Path $sp) -and !(Test-Path $gp) -and !$df){continue}
$lf=Get-ChildItem -LiteralPath $d.FullName -Filter '*.log'|Sort LastWriteTime -Desc|Select -First 1
$dates=@($d.LastWriteTimeUtc)
if(Test-Path $mp){$dates+=(Get-Item -LiteralPath $mp).LastWriteTimeUtc}
if($lf){$dates+=$lf.LastWriteTimeUtc}
$nd=($dates|Sort -Desc|Select -First 1)
$act=((($ac.Contains($c.Name.ToLowerInvariant()) -or $ac.Contains($d.Name.ToLowerInvariant())) -or (([DateTime]::UtcNow-$nd).TotalSeconds -lt 180)) -and !$df)
$gv=$null;$gpw=$null;$gtp=$null
if(Test-Path $gp){foreach($gl in (Get-Content -LiteralPath $gp -Tail 120)){$cl=$gl.Split(',');if($cl.Count -ge 6){$v=0;$p=0.0;$tp=0;if([int]::TryParse($cl[1].Trim(),[ref]$v)){if($null -eq $gv -or $v -gt $gv){$gv=$v}};if([double]::TryParse($cl[4].Trim(),[ref]$p)){if($null -eq $gpw -or $p -gt $gpw){$gpw=$p}};if([int]::TryParse($cl[5].Trim(),[ref]$tp)){if($null -eq $gtp -or $tp -gt $gtp){$gtp=$tp}}}}}
$mLines=if(Test-Path $mp){@([System.IO.File]::ReadAllLines($mp))}else{@()}
$out+=[PSCustomObject]@{id="$($c.Name):$($d.Name)";name=$d.Name;campaign=$c.Name;stage=$d.Name;path=$d.FullName;log_path=if($lf){$lf.FullName}else{$null};updated_at=$nd.ToString('yyyy-MM-ddTHH:mm:ssZ');active=[bool]$act;done_text=if($df){Get-Content -LiteralPath $df.FullName -Raw}else{$null};run_state_raw=if(Test-Path $sp){Get-Content -LiteralPath $sp -Raw}else{$null};metrics_lines=$mLines;eval_jsons=$ep;gpu_peak_vram=$gv;gpu_peak_power=$gpw;gpu_peak_temp=$gtp}
}}}
ConvertTo-Json -InputObject @($out) -Depth 4 -Compress
"""#
    let encoded = (psScript.data(using: .utf16LittleEndian) ?? Data()).base64EncodedString()
    let res = Self.runProcess(
      "/usr/bin/ssh",
      args: ["-o", "BatchMode=yes", "-o", "ConnectTimeout=3", "-o", "StrictHostKeyChecking=no", sshTarget,
             "powershell -NoProfile -EncodedCommand \(encoded)"],
      timeout: 4.5
    )
    guard res.exitCode == 0, let data = res.stdout.data(using: .utf8), !data.isEmpty else {
      return []
    }
    return Self.parseRemoteTrainingsJSON(data, host: sshTarget, now: now)
  }

  public static func parseRemoteTrainingsJSON(_ data: Data, host: String = "medical-mechanica", now: Date = Date()) -> [TrainingRunEntry] {
    let trimmedText = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let cleanData = trimmedText.data(using: .utf8),
          let parsed = try? JSONSerialization.jsonObject(with: cleanData) else {
      return []
    }
    let rows: [[String: Any]]
    if let arr = parsed as? [[String: Any]] {
      rows = arr
    } else if let obj = parsed as? [String: Any] {
      if let nested = obj["runs"] as? [[String: Any]] {
        rows = nested
      } else {
        rows = [obj]
      }
    } else {
      return []
    }

    return rows.compactMap { row -> TrainingRunEntry? in
      let rawID = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let campaign = (row["campaign"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let stage = (row["stage"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = ((row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        ?? stage
        ?? rawID
      let id = rawID.isEmpty ? [campaign, stage].compactMap { $0 }.joined(separator: ":") : rawID
      guard !id.isEmpty else { return nil }

      let unwrapPSStrings: (Any?) -> [String] = { raw in
        (raw as? [Any])?.compactMap { item -> String? in
          if let s = item as? String { return s }
          if let dict = item as? [String: Any], let v = dict["value"] as? String { return v }
          return nil
        } ?? []
      }
      let metricLines = unwrapPSStrings(row["metrics_lines"])
      let parsedMetrics = parseMetricsLines(metricLines, defaultHost: host)

      let doneText = (row["done_text"] as? String) ?? ""
      let doneKV = doneText.isEmpty ? [:] : parseDoneKV(doneText)

      var stateObj: [String: Any]?
      if let rawState = row["run_state_raw"] as? String,
         let stateData = rawState.data(using: .utf8),
         let obj = (try? JSONSerialization.jsonObject(with: stateData)) as? [String: Any] {
        stateObj = obj
      } else if let obj = row["run_state"] as? [String: Any] {
        stateObj = obj
      }

      var evalSummary: String? = row["eval_summary"] as? String
      if evalSummary == nil {
        let rawEvals = unwrapPSStrings(row["eval_jsons"])
        if !rawEvals.isEmpty {
          evalSummary = summarizeEvalPayloads(rawEvals)
        }
      }

      let active = (row["active"] as? Bool) ?? false
      let updatedAt = parsedMetrics.latestTimestamp
        ?? (stateObj?["updated_at"] as? String)
        ?? (row["updated_at"] as? String)
        ?? isoString(from: now)

      let gpuPeakVRAM = (row["gpu_peak_vram"] as? NSNumber)?.intValue
      let gpuPeakPower = (row["gpu_peak_power"] as? NSNumber)?.doubleValue
      let gpuPeakTemp = (row["gpu_peak_temp"] as? NSNumber)?.intValue
      let path = (row["path"] as? String) ?? ""
      let logPath = row["log_path"] as? String

      return assembleTrainingRun(
        id: id,
        name: name,
        host: parsedMetrics.host,
        backend: "local-rtx",
        isRemote: true,
        campaign: campaign,
        stage: stage,
        isActiveProcess: active,
        activeRecent: active,
        maxSteps: parsedMetrics.maxSteps,
        allPoints: parsedMetrics.points,
        peakAllocatedMiB: parsedMetrics.peakAllocatedMiB,
        peakReservedMiB: parsedMetrics.peakReservedMiB,
        gpuPeakVRAM: gpuPeakVRAM,
        gpuPeakPower: gpuPeakPower,
        gpuPeakTemp: gpuPeakTemp,
        doneKV: doneKV,
        stateObj: stateObj,
        evalSummary: evalSummary,
        path: path,
        logPath: logPath,
        updatedAt: updatedAt
      )
    }
  }

  public static func mergeTrainingRuns(local: [TrainingRunEntry], remote: [TrainingRunEntry]) -> [TrainingRunEntry] {
    var combined = remote + local
    combined.sort { lhs, rhs in
      let lRunning = lhs.status.lowercased() == "running"
      let rRunning = rhs.status.lowercased() == "running"
      if lRunning != rRunning { return lRunning && !rRunning }
      let ld = parseISO(lhs.updatedAt) ?? .distantPast
      let rd = parseISO(rhs.updatedAt) ?? .distantPast
      if ld != rd { return ld > rd }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
    return combined
  }

  private static func summarizeEvalPayloads(_ rawPayloads: [String]) -> String? {
    var snippets: [String] = []
    for raw in rawPayloads.prefix(3) {
      guard let data = raw.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let passed = (obj["passed"] as? NSNumber)?.intValue,
            let total = (obj["total"] as? NSNumber)?.intValue else { continue }
      let model = (obj["model"] as? String) ?? "eval"
      let shortModel = model
        .replacingOccurrences(of: "trained_", with: "")
        .replacingOccurrences(of: "stock_", with: "stock:")
      snippets.append("\(shortModel) \(passed)/\(total)")
    }
    return snippets.isEmpty ? nil : snippets.joined(separator: " | ")
  }

  public static func primaryLogURL(in dir: URL) -> URL? {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(
      at: dir,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return nil }

    let logs = files.filter { $0.pathExtension.lowercased() == "log" }
    guard !logs.isEmpty else { return nil }
    return logs.sorted { lhs, rhs in
      let lp = lhs.lastPathComponent.lowercased()
      let rp = rhs.lastPathComponent.lowercased()
      let lWave = lp.hasPrefix("wave") || lp.hasPrefix("train")
      let rWave = rp.hasPrefix("wave") || rp.hasPrefix("train")
      if lWave != rWave { return lWave && !rWave }
      let lm = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
      let rm = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
      return lm > rm
    }.first
  }

  private static func summarizeEvals(in files: [URL]) -> String? {
    let evalFiles = files.filter { $0.lastPathComponent.lowercased().hasSuffix(".regraded.json") }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard !evalFiles.isEmpty else { return nil }
    var snippets: [String] = []
    for url in evalFiles.prefix(3) {
      guard let data = try? Data(contentsOf: url),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let passed = (obj["passed"] as? NSNumber)?.intValue,
            let total = (obj["total"] as? NSNumber)?.intValue else { continue }
      let model = (obj["model"] as? String) ?? url.deletingPathExtension().deletingPathExtension().lastPathComponent
      let shortModel = model
        .replacingOccurrences(of: "trained_", with: "")
        .replacingOccurrences(of: "stock_", with: "stock:")
      snippets.append("\(shortModel) \(passed)/\(total)")
    }
    return snippets.isEmpty ? nil : snippets.joined(separator: " | ")
  }

  public static func downsample(_ points: [TrainingMetricPoint], maxCount: Int) -> [TrainingMetricPoint] {
    guard maxCount >= 2, points.count > maxCount else { return points }
    var out: [TrainingMetricPoint] = []
    out.reserveCapacity(maxCount)
    let step = Double(points.count - 1) / Double(maxCount - 1)
    var lastIdx = -1
    for i in 0..<maxCount {
      let idx = min(points.count - 1, Int((Double(i) * step).rounded()))
      if idx != lastIdx {
        out.append(points[idx])
        lastIdx = idx
      }
    }
    if out.last?.step != points.last?.step, let last = points.last {
      out[out.count - 1] = last
    }
    return out
  }

  // MARK: - Helpers

  public static func parseNvidiaSMILine(_ csv: String) -> MachineGPUInfo? {
    let cols = csv.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard cols.count >= 4, !cols[0].isEmpty else { return nil }
    let name = cols[0]
    let used = Int(cols[1]) ?? 0
    let total = Int(cols[2]) ?? 0
    let util = Int(cols[3]) ?? 0
    let temp = cols.count > 4 ? Int(cols[4]) : nil
    let power = cols.count > 5 ? Double(cols[5]) : nil
    return MachineGPUInfo(
      name: name,
      vramUsedMiB: used,
      vramTotalMiB: total,
      utilizationPct: util,
      tempC: temp,
      powerW: power
    )
  }

  private static func stripBOM(_ s: String) -> String {
    s.hasPrefix("\u{feff}") ? String(s.dropFirst()) : s
  }

  private static func dirModificationDate(_ url: URL, fm: FileManager) -> Date {
    (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
  }

  private static func readTailUTF8(url: URL, maxBytes: UInt64) -> String {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return "" }
    defer { try? fh.close() }
    let size = (try? fh.seekToEnd()) ?? 0
    let start = size > maxBytes ? size - maxBytes : 0
    try? fh.seek(toOffset: start)
    let data = fh.readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self)
  }

  private static func cleanSSHError(_ raw: String) -> String {
    let lines = raw
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("** WARNING:") && !$0.contains("mlkem768") && !$0.contains("store now or upgrade") }
    return lines.last ?? ""
  }

  private static func localUptimeString() -> String? {
    let secs = Int(ProcessInfo.processInfo.systemUptime)
    let days = secs / 86400
    let hours = (secs % 86400) / 3600
    let mins = (secs % 3600) / 60
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(mins)m" }
    return "\(mins)m"
  }

  private static func runProcess(_ exe: String, args: [String], timeout: TimeInterval) -> (exitCode: Int32, stdout: String, stderr: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    var env = ProcessInfo.processInfo.environment
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    env["HOME"] = env["HOME"] ?? home
    env["PATH"] = [
      "\(home)/.local/bin",
      "/opt/homebrew/bin",
      "/usr/local/bin",
      env["PATH"] ?? "/usr/bin:/bin",
    ].joined(separator: ":")
    proc.environment = env

    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    proc.standardInput = FileHandle.nullDevice
    do { try proc.run() } catch { return (-1, "", error.localizedDescription) }

    final class Box: @unchecked Sendable { var data = Data() }
    let outBox = Box()
    let errBox = Box()
    let ioGroup = DispatchGroup()
    ioGroup.enter()
    DispatchQueue.global(qos: .utility).async {
      outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
      ioGroup.leave()
    }
    ioGroup.enter()
    DispatchQueue.global(qos: .utility).async {
      errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
      ioGroup.leave()
    }

    let deadline = Date().addingTimeInterval(timeout)
    while proc.isRunning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.02)
    }
    if proc.isRunning {
      proc.terminate()
      let termDeadline = Date().addingTimeInterval(0.4)
      while proc.isRunning && Date() < termDeadline {
        Thread.sleep(forTimeInterval: 0.02)
      }
      if proc.isRunning {
        Darwin.kill(proc.processIdentifier, SIGKILL)
      }
    }
    proc.waitUntilExit()
    _ = ioGroup.wait(timeout: .now() + 1.5)

    return (
      proc.terminationStatus,
      String(decoding: outBox.data, as: UTF8.self),
      String(decoding: errBox.data, as: UTF8.self)
    )
  }

  private static func httpGetData(_ urlString: String, timeout: TimeInterval) -> Data? {
    guard let url = URL(string: urlString) else { return nil }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = "GET"
    final class ResultBox: @unchecked Sendable { var data: Data? }
    let box = ResultBox()
    let sem = DispatchSemaphore(value: 0)
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = timeout
    cfg.timeoutIntervalForResource = timeout
    let session = URLSession(configuration: cfg)
    session.dataTask(with: req) { data, response, _ in
      if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
        box.data = data
      }
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + timeout + 0.25)
    session.invalidateAndCancel()
    return box.data
  }

  private static func isoNow() -> String {
    isoString(from: Date())
  }

  private static func isoString(from date: Date) -> String {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fmt.string(from: date)
  }

  private static func parseISO(_ raw: String) -> Date? {
    guard !raw.isEmpty else { return nil }
    let frac = ISO8601DateFormatter()
    frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = frac.date(from: raw) { return d }
    return ISO8601DateFormatter().date(from: raw)
  }

  // MARK: - Canonical Mac Model Registry, Retention, Portfolio Plan & Datasets

  public static func discoverModelPlanURL(
    home: URL,
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    let fm = FileManager.default
    if let override = env["BARISTA_MODEL_PLAN_PATH"], !override.isEmpty {
      let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
      if fm.isReadableFile(atPath: url.path) { return url }
    }
    let worktreePlan = home.appendingPathComponent("src/worktrees/zelda-v2-reset-20261120/docs/MODEL_PORTFOLIO_PLAN_20261126.md")
    if fm.isReadableFile(atPath: worktreePlan.path) { return worktreePlan }

    let searchDirs = [
      home.appendingPathComponent("src/training/docs", isDirectory: true),
      home.appendingPathComponent("src/docs", isDirectory: true),
    ]
    var candidates: [URL] = []
    for dir in searchDirs {
      if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
        candidates.append(contentsOf: files.filter {
          $0.lastPathComponent.hasPrefix("MODEL_PORTFOLIO_PLAN_") && $0.pathExtension.lowercased() == "md"
        })
      }
    }
    if let newest = candidates.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).first {
      return newest
    }
    return discoverModelCatalogURL(home: home, env: env)
  }

  public static func discoverModelCatalogURL(
    home: URL,
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    let fm = FileManager.default
    if let override = env["BARISTA_MODEL_CATALOG_PATH"], !override.isEmpty {
      let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
      if fm.isReadableFile(atPath: url.path) { return url }
    }
    let catalog = home.appendingPathComponent("src/docs/MODEL_CATALOG.md")
    return fm.isReadableFile(atPath: catalog.path) ? catalog : nil
  }

  public static func hasMLXEmbeddingsRuntime(homeRoot: URL, modelsRoot: URL) -> Bool {
    let fm = FileManager.default
    let embedDir = modelsRoot.appendingPathComponent("mlx/embeddings", isDirectory: true)
    let hasLocalWeights: Bool = {
      guard let items = try? fm.contentsOfDirectory(at: embedDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
        return false
      }
      return items.contains { fm.fileExists(atPath: $0.appendingPathComponent("config.json").path) }
    }()
    let venvRoots = [
      homeRoot.appendingPathComponent("src/runtime/afs/.venv/lib", isDirectory: true),
      homeRoot.appendingPathComponent("src/lab/afs/.venv/lib", isDirectory: true),
    ]
    let hasPackage = venvRoots.contains { libRoot in
      guard let pyDirs = try? fm.contentsOfDirectory(at: libRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
        return false
      }
      return pyDirs.contains { pyDir in
        fm.fileExists(atPath: pyDir.appendingPathComponent("site-packages/mlx_embeddings/__init__.py").path)
      }
    }
    return hasPackage && (hasLocalWeights || fm.fileExists(atPath: embedDir.path))
  }

  public static func canonicalModelStem(_ raw: String) -> String {
    var s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if let slash = s.lastIndex(of: "/") {
      s = String(s[s.index(after: slash)...])
    }
    for prefix in ["text-embedding-", "registry:"] where s.hasPrefix(prefix) {
      s.removeFirst(prefix.count)
    }
    if s.hasSuffix(".gguf") {
      s.removeLast(5)
    }
    for suffix in [".q8_0", "-q8_0", "-q4_k_m", "-q5_k_m", "-q4km", "-dwq"] where s.hasSuffix(suffix) {
      s.removeLast(suffix.count)
    }
    return s
  }

  public static func loadModelRegistry(
    modelsRoot: URL,
    homeRoot: URL? = nil,
    localModels: [LocalModelEntry] = [],
    mlxEmbeddingsAvailable: Bool = false
  ) -> (entries: [ModelRegistryEntry], registryPath: String?) {
    let fm = FileManager.default
    let effectiveHome = homeRoot ?? modelsRoot.deletingLastPathComponent()
    let registryURL = modelsRoot.appendingPathComponent("registry.json")
    guard fm.isReadableFile(atPath: registryURL.path),
          let data = try? Data(contentsOf: registryURL),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let rows = root["models"] as? [[String: Any]] else {
      return ([], nil)
    }

    let retentionURL = modelsRoot.appendingPathComponent("model-retention.toml")
    let retentionMap = parseRetentionTOML(at: retentionURL, homeRoot: effectiveHome)
    let loadedStems = Set(localModels.filter(\.loaded).flatMap { [canonicalModelStem($0.id), canonicalModelStem($0.displayName)] })

    let entries: [ModelRegistryEntry] = rows.compactMap { row in
      let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !name.isEmpty else { return nil }
      let lane = (row["lane"] as? String) ?? ""
      let status = (row["status"] as? String) ?? "active"
      let ggufPath = (row["gguf_path"] as? String).flatMap { $0.isEmpty ? nil : expandPath($0, homeRoot: effectiveHome) }
      let mlxPath = (row["mlx_path"] as? String).flatMap { $0.isEmpty ? nil : expandPath($0, homeRoot: effectiveHome) }

      let path = ggufPath ?? mlxPath ?? ""
      let format = ggufPath != nil ? "GGUF" : (mlxPath != nil ? "MLX" : "Unknown")
      let exists = !path.isEmpty && fm.fileExists(atPath: path)
      let sizeBytes: Int64? = exists ? artifactByteSize(atPath: path, fm: fm) : nil

      let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
      let fileKey = URL(fileURLWithPath: path).lastPathComponent.lowercased()
      let ret = retentionMap[stdPath] ?? retentionMap[fileKey]
      let stem = canonicalModelStem(name)
      let isLoaded = loadedStems.contains(stem)
        || (lane.lowercased() == "embeddings" && format == "MLX" && exists && mlxEmbeddingsAvailable)

      return ModelRegistryEntry(
        id: name,
        lane: lane,
        status: status,
        format: format,
        path: path,
        existsOnDisk: exists,
        sizeBytes: sizeBytes,
        retentionDecision: ret?.decision,
        retentionReason: ret?.because,
        loaded: isLoaded
      )
    }

    return (entries, registryURL.path)
  }

  private static func parseRetentionTOML(
    at url: URL,
    homeRoot: URL
  ) -> [String: (decision: String, because: String)] {
    guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var out: [String: (decision: String, because: String)] = [:]
    var currentPath: String?
    var currentDecision: String?
    var currentBecause: String?

    func flush() {
      guard let p = currentPath, !p.isEmpty, let d = currentDecision, !d.isEmpty else { return }
      let expanded = expandPath(p, homeRoot: homeRoot)
      let std = URL(fileURLWithPath: expanded).standardizedFileURL.path
      let pair = (d, currentBecause ?? "")
      out[std] = pair
      let leaf = URL(fileURLWithPath: std).lastPathComponent.lowercased()
      if !leaf.isEmpty && out[leaf] == nil {
        out[leaf] = pair
      }
    }

    for rawLine in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty || line.hasPrefix("#") { continue }
      if line.hasPrefix("[[") {
        flush()
        currentPath = nil
        currentDecision = nil
        currentBecause = nil
        continue
      }
      if let eq = line.firstIndex(of: "=") {
        let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
        let val = unquoteTOMLValue(String(line[line.index(after: eq)...]))
        switch key {
        case "path": currentPath = val
        case "decision": currentDecision = val
        case "because": currentBecause = val
        default: break
        }
      }
    }
    flush()
    return out
  }

  private static func unquoteTOMLValue(_ raw: String) -> String {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
      if trimmed.count >= 2 {
        trimmed = String(trimmed.dropFirst().dropLast())
      }
    }
    return trimmed
  }

  private static func expandPath(_ raw: String, homeRoot: URL) -> String {
    if raw == "~" { return homeRoot.path }
    if raw.hasPrefix("~/") {
      return homeRoot.appendingPathComponent(String(raw.dropFirst(2))).path
    }
    return (raw as NSString).expandingTildeInPath
  }

  private static func artifactByteSize(atPath path: String, fm: FileManager) -> Int64? {
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
    if !isDir.boolValue {
      let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
      return (size ?? 0) > 0 ? size : nil
    }
    guard let children = try? fm.contentsOfDirectory(
      at: URL(fileURLWithPath: path, isDirectory: true),
      includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    ) else { return nil }
    var total: Int64 = 0
    for child in children {
      guard let vals = try? child.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]) else { continue }
      if vals.isRegularFile == true {
        total += Int64(vals.fileSize ?? 0)
      } else if vals.isDirectory == true {
        if let grand = try? fm.contentsOfDirectory(
          at: child,
          includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
          options: [.skipsHiddenFiles]
        ) {
          for g in grand {
            if let gvals = try? g.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               gvals.isRegularFile == true {
              total += Int64(gvals.fileSize ?? 0)
            }
          }
        }
      }
    }
    return total > 0 ? total : nil
  }

  public static func loadModelPortfolioPlan(
    planURL: URL?,
    catalogURL: URL?,
    trainings: [TrainingRunEntry] = [],
    registry: [ModelRegistryEntry] = [],
    datasets: [TrainingDatasetEntry] = []
  ) -> [ModelPlanSlot] {
    let sourceURL = [planURL, catalogURL].compactMap { $0 }.first {
      FileManager.default.isReadableFile(atPath: $0.path)
    }
    guard let sourceURL, let raw = try? String(contentsOf: sourceURL, encoding: .utf8) else {
      return []
    }
    let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    var slots: [ModelPlanSlot] = []
    var seenSlots = Set<String>()

    var currentSection = ""
    var headerColumns: [String] = []
    for rawLine in lines {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("## ") {
        currentSection = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        headerColumns = []
        continue
      }
      guard line.hasPrefix("|"), line.hasSuffix("|") else {
        if !line.isEmpty { headerColumns = [] }
        continue
      }
      let cols = splitMarkdownRow(line)
      guard cols.count >= 4 else { continue }
      if cols.allSatisfy({ $0.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "").isEmpty }) {
        continue
      }
      if cols[0].lowercased().contains("public slot") || cols[0].lowercased() == "artifact" {
        headerColumns = cols.map { $0.lowercased() }
        continue
      }
      if currentSection.localizedCaseInsensitiveContains("Oracle Family") {
        let isCatalogStyle = headerColumns.count >= 5 && headerColumns[1].contains("status")
        let rawSlot = stripMarkdown(cols[0])
        let slot = rawSlot
          .replacingOccurrences(of: "*(Fallback)*", with: "")
          .replacingOccurrences(of: "(Fallback)", with: "")
          .trimmingCharacters(in: .whitespaces)
        guard !slot.isEmpty else { continue }
        let targetRaw = stripMarkdown(isCatalogStyle ? cols[2] : cols[1])
        let statusRaw = stripMarkdown(isCatalogStyle ? cols[1] : (cols.count > 4 ? cols[4] : cols[3]))
        let hostRaw = stripMarkdown(isCatalogStyle ? cols[3] : (cols.count > 3 ? cols[3] : ""))
        let roleRaw = stripMarkdown(isCatalogStyle ? (cols.count > 4 ? cols[4] : "") : cols[2])
        let detail = [roleRaw, hostRaw.isEmpty ? nil : "Host: \(hostRaw)"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let priority = extractPriorityNumber(from: statusRaw) ?? defaultSlotPriority(slot: slot)
        seenSlots.insert(slot.lowercased())
        slots.append(ModelPlanSlot(
          slot: slot,
          pillar: "Oracle Family",
          targetModel: conciseTarget(targetRaw),
          status: statusRaw.isEmpty ? "planned" : statusRaw,
          priority: priority,
          detail: detail
        ))
      }
    }

    // Pillar 2: scawfulbot Persona Family (synced against canonical registry.json)
    if raw.localizedCaseInsensitiveContains("scawfulbot") {
      let botEntries = registry.filter { $0.lane.lowercased() == "scawfulbot" && $0.existsOnDisk }
      let targets = botEntries.isEmpty
        ? "scawfulbot-qwen35-v1-dpo-q5_k_m · gemma4-e4b · mlx/qwen3-8b-v1p1-repair-dpo"
        : botEntries.map(\.id).joined(separator: " · ")
      let status = botEntries.isEmpty ? "active (3 baselines)" : "active · \(botEntries.count) on Mac"
      slots.append(ModelPlanSlot(
        slot: "scawfulbot",
        pillar: "scawfulbot Persona",
        targetModel: targets,
        status: status,
        priority: 5,
        detail: "Personal writing & Halext conversational persona lab; next refresh targets Qwen3.8."
      ))
    }

    // Pillar 3: Mac M5 Infrastructure Sidecars (Voice + Embeddings)
    if raw.localizedCaseInsensitiveContains("Embedding") {
      let embedEntries = registry.filter { $0.lane.lowercased() == "embeddings" && $0.existsOnDisk }
      let embedTarget = embedEntries.isEmpty
        ? "nomic-embed-text-v1.5.Q8_0 · Qwen3-Embedding-0.6B · EmbeddingGemma-300M"
        : embedEntries.map { "\($0.id) (\($0.format))" }.joined(separator: " + ")
      let hasMLX = embedEntries.contains { $0.format == "MLX" }
      let hasGGUF = embedEntries.contains { $0.format == "GGUF" }
      let embedStatus = (hasMLX && hasGGUF) ? "active · LM Studio + MLX live" : (embedEntries.isEmpty ? "live (LM Studio)" : "active · \(embedEntries.count) backend(s)")
      slots.append(ModelPlanSlot(
        slot: "embeddings",
        pillar: "Mac M5 Sidecars",
        targetModel: embedTarget,
        status: embedStatus,
        priority: 4,
        detail: "Apple Silicon local vector retrieval for AFS & Obsidian; benchmark Qwen3-Embedding-0.6B vs nomic-embed-text."
      ))
    }

    if raw.localizedCaseInsensitiveContains("Voice Engine") {
      slots.append(ModelPlanSlot(
        slot: "voice-engine",
        pillar: "Mac M5 Sidecars",
        targetModel: "parakeet-tdt-0.6b-v3 / whisper-large-v3-turbo (STT) + Kokoro-82M (TTS)",
        status: "planned (#4)",
        priority: 4,
        detail: "OpenAI-compatible Mac audio sidecar (/v1/audio/transcriptions + /v1/audio/speech)."
      ))
    }

    // Enrich Oracle Family slots with live training runs, registry state, and dataset counts.
    for idx in slots.indices {
      let slotLower = slots[idx].slot.lowercased()
      if slotLower == "oracle-mythic" {
        if let run = trainings.first(where: {
          let lower = ($0.name + " " + ($0.campaign ?? "")).lowercased()
          return lower.contains("somaria-27b") || lower.contains("zelda-v2p2")
        }) {
          slots[idx].activeRunID = run.id
          if run.status.lowercased() == "running" {
            let stepText = run.maxSteps.map { "step \(run.step)/\($0)" } ?? "step \(run.step)"
            let lossText = run.latestLoss.map { String(format: " · loss %.3f", $0) } ?? ""
            slots[idx].status = "running · \(stepText)\(lossText)"
          } else {
            slots[idx].status = "\(run.status) · step \(run.step)\(run.maxSteps.map { "/\($0)" } ?? "")"
          }
        }
      } else if slotLower == "oracle-pro" {
        if let reg = registry.first(where: { $0.lane.lowercased() == "oracle-pro" }), reg.existsOnDisk {
          slots[idx].status = "fallback kept (\(reg.format))"
        }
      } else if slotLower == "oracle-orchestrator" {
        if let ds = datasets.first(where: { $0.id == "oracle_orchestrator_v0" }), let rows = ds.rowCount {
          slots[idx].status = "seeded (#5 · \(rows) rows)"
        }
      } else if slotLower == "oracle-vision" {
        if let ds = datasets.first(where: { $0.id == "zelda_vision_eval_v1" }), let rows = ds.rowCount {
          slots[idx].status = "staged (#2 · \(rows) eval tasks)"
        }
      }
    }

    let pillarOrder: [String: Int] = ["Oracle Family": 0, "scawfulbot Persona": 1, "Mac M5 Sidecars": 2]
    return slots.sorted { lhs, rhs in
      let lp = pillarOrder[lhs.pillar] ?? 9
      let rp = pillarOrder[rhs.pillar] ?? 9
      if lp != rp { return lp < rp }
      let lprio = lhs.priority ?? 99
      let rprio = rhs.priority ?? 99
      if lprio != rprio { return lprio < rprio }
      return lhs.slot.localizedStandardCompare(rhs.slot) == .orderedAscending
    }
  }

  private static func splitMarkdownRow(_ line: String) -> [String] {
    var inner = line.trimmingCharacters(in: .whitespaces)
    if inner.hasPrefix("|") { inner.removeFirst() }
    if inner.hasSuffix("|") { inner.removeLast() }
    return inner.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
  }

  private static func stripMarkdown(_ text: String) -> String {
    text
      .replacingOccurrences(of: "**", with: "")
      .replacingOccurrences(of: "`", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func conciseTarget(_ raw: String) -> String {
    if raw.count <= 96 { return raw }
    return String(raw.prefix(93)).trimmingCharacters(in: .whitespaces) + "…"
  }

  private static func extractPriorityNumber(from status: String) -> Int? {
    for n in 1...5 where status.contains("#\(n)") {
      return n
    }
    return nil
  }

  private static func defaultSlotPriority(slot: String) -> Int? {
    switch slot.lowercased() {
    case "oracle-mythic": return 1
    case "oracle-vision": return 2
    case "oracle": return 3
    case "embeddings", "voice-engine": return 4
    case "oracle-orchestrator", "scawfulbot": return 5
    default: return nil
    }
  }

  public static func loadTrainingDatasets(datasetsRoot: URL, limit: Int = 10) -> [TrainingDatasetEntry] {
    let fm = FileManager.default
    guard let children = try? fm.contentsOfDirectory(
      at: datasetsRoot,
      includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }

    let priorityNames: Set<String> = [
      "oracle_orchestrator_v0",
      "zelda_v2p2_sft_4k",
      "zelda_v2p2_dpo",
      "zelda_v2p2_sft_8k",
      "zelda_vision_eval_v1",
    ]

    let dirs = children.compactMap { url -> (URL, Date, Bool)? in
      guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
            vals.isDirectory == true else { return nil }
      let isPriority = priorityNames.contains(url.lastPathComponent)
      return (url, vals.contentModificationDate ?? .distantPast, isPriority)
    }
    .sorted { lhs, rhs in
      if lhs.2 != rhs.2 { return lhs.2 && !rhs.2 }
      return lhs.1 > rhs.1
    }
    .prefix(24)

    var out: [TrainingDatasetEntry] = []
    for (dir, modDate, _) in dirs {
      let manifestURL = dir.appendingPathComponent("manifest.json")
      let summaryURL = dir.appendingPathComponent("summary.json")
      let metaURL = fm.isReadableFile(atPath: manifestURL.path)
        ? manifestURL
        : (fm.isReadableFile(atPath: summaryURL.path) ? summaryURL : nil)
      guard let metaURL,
            let data = try? Data(contentsOf: metaURL),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        continue
      }

      var rowCount: Int?
      var summaryParts: [String] = []
      if let buckets = obj["buckets"] as? [String: Any], !buckets.isEmpty {
        var bucketSum = 0
        var breakdown: [String] = []
        for (key, val) in buckets.sorted(by: { $0.key < $1.key }) {
          if let dict = val as? [String: Any], let total = (dict["total"] as? NSNumber)?.intValue {
            bucketSum += total
            let label = key
              .replacingOccurrences(of: "_sft", with: "")
              .replacingOccurrences(of: "_candidates", with: "")
              .replacingOccurrences(of: "correction_", with: "")
            breakdown.append("\(total) \(label)")
          }
        }
        if bucketSum > 0 { rowCount = bucketSum }
        if !breakdown.isEmpty { summaryParts.append(breakdown.joined(separator: " · ")) }
        if let roles = obj["sessions_by_role"] as? [String: Any] {
          let coord = (roles["oracle_coordinator"] as? NSNumber)?.intValue ?? 0
          let worker = (roles["oracle_worker"] as? NSNumber)?.intValue ?? 0
          if coord + worker > 0 {
            summaryParts.append("\(coord) coord · \(worker) worker sessions")
          }
        }
      } else if let total = (obj["total"] as? NSNumber)?.intValue {
        rowCount = total
        let trainCount = (obj["train"] as? NSNumber)?.intValue
        let valCount = (obj["val"] as? NSNumber)?.intValue
        if let trainCount, let valCount {
          summaryParts.append("train \(trainCount) · val \(valCount)")
        }
        if let schema = obj["schema"] as? String, !schema.isEmpty {
          summaryParts.append(schema)
        }
      } else if let selected = (obj["selected"] as? NSNumber)?.intValue {
        rowCount = selected
        let totalImages = (obj["total_images"] as? NSNumber)?.intValue
        let uniqueSessions = (obj["unique_sessions"] as? NSNumber)?.intValue
        var parts = ["\(selected) tasks"]
        if let totalImages { parts.append("\(totalImages) PNGs") }
        if let uniqueSessions { parts.append("\(uniqueSessions) sessions") }
        summaryParts.append(parts.joined(separator: " · "))
      }

      let metaMod = (try? metaURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? modDate
      out.append(TrainingDatasetEntry(
        id: dir.lastPathComponent,
        path: dir.path,
        rowCount: rowCount,
        summary: summaryParts.isEmpty ? metaURL.lastPathComponent : summaryParts.joined(separator: " · "),
        updatedAt: isoString(from: metaMod)
      ))
      if out.count >= limit { break }
    }
    return out
  }
}
