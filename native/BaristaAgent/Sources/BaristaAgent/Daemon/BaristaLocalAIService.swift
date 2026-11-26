import BaristaCore
import Darwin
import Foundation

public struct BaristaLocalAIConfig: Sendable {
  public var home: String
  public var lmStudioURL: String
  public var ollamaURL: String
  public var lmsBinary: String?

  public init(
    home: String,
    lmStudioURL: String = "http://127.0.0.1:1234",
    ollamaURL: String = "http://127.0.0.1:11434",
    lmsBinary: String? = nil
  ) {
    self.home = home
    self.lmStudioURL = lmStudioURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    self.ollamaURL = ollamaURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    self.lmsBinary = lmsBinary
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaLocalAIConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let lmStudioURL = (env["BARISTA_LMSTUDIO_URL"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "http://127.0.0.1:1234"
    let ollamaURL = (env["BARISTA_OLLAMA_URL"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "http://127.0.0.1:11434"
    let candidates = [
      env["BARISTA_LMS_BIN"],
      "\(home)/.lmstudio/bin/lms",
      "/opt/homebrew/bin/lms",
      "/usr/local/bin/lms",
    ].compactMap { $0 }
    let detected = candidates.first { fm.isExecutableFile(atPath: $0) }
    return BaristaLocalAIConfig(home: home, lmStudioURL: lmStudioURL, ollamaURL: ollamaURL, lmsBinary: detected)
  }
}

public enum BaristaLocalAIError: Error, LocalizedError {
  case invalidRequest(String)
  case unavailable(String)
  case commandFailed(String)

  public var errorDescription: String? {
    switch self {
    case .invalidRequest(let m), .unavailable(let m), .commandFailed(let m):
      return m
    }
  }
}

public final class BaristaLocalAIService {
  public let config: BaristaLocalAIConfig
  public var onMutation: (@Sendable (String, String?) -> Void)?
  private let fm = FileManager.default

  public init(config: BaristaLocalAIConfig = .fromEnvironment()) {
    self.config = config
  }

  public func listModels() -> LocalModelsResponse {
    var models: [LocalModelEntry] = []

    let lsRes = config.lmsBinary.map { runCommand($0, args: ["ls", "--json"], timeout: 4.0) }
    let psRes = config.lmsBinary.map { runCommand($0, args: ["ps", "--json"], timeout: 4.0) }
    let lsData = (lsRes?.exitCode == 0) ? Data(lsRes!.stdout.utf8) : nil
    let psData = (psRes?.exitCode == 0) ? Data(psRes!.stdout.utf8) : nil
    let v0Data = httpGetData("\(config.lmStudioURL)/api/v0/models", timeout: 0.6)
    let v1Data = v0Data == nil ? httpGetData("\(config.lmStudioURL)/v1/models", timeout: 0.5) : nil
    let lmStudioReachable = (v0Data != nil || v1Data != nil)

    let lmsModels = Self.parseLMStudioModels(lsData: lsData, psData: psData, v0Data: v0Data ?? v1Data)
    models.append(contentsOf: lmsModels)

    let ollamaTags = httpGetData("\(config.ollamaURL)/api/tags", timeout: 0.4)
    let ollamaPS = httpGetData("\(config.ollamaURL)/api/ps", timeout: 0.4)
    let ollamaReachable = (ollamaTags != nil || ollamaPS != nil)
    if ollamaReachable {
      models.append(contentsOf: Self.parseOllamaModels(tagsData: ollamaTags, psData: ollamaPS))
    }

    models.sort { lhs, rhs in
      if lhs.loaded != rhs.loaded { return lhs.loaded && !rhs.loaded }
      let lhsEmbed = lhs.kind == "embedding"
      let rhsEmbed = rhs.kind == "embedding"
      if lhsEmbed != rhsEmbed { return !lhsEmbed && rhsEmbed }
      return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
    }

    return LocalModelsResponse(
      ok: true,
      lmStudioReachable: lmStudioReachable,
      ollamaReachable: ollamaReachable,
      lmsAvailable: config.lmsBinary.map { fm.isExecutableFile(atPath: $0) } ?? false,
      detail: lmStudioReachable ? "LM Studio ready" : (ollamaReachable ? "Ollama ready" : "Local server offline"),
      models: models
    )
  }

  public func loadModel(
    model: String,
    backend: String = "lmstudio",
    contextLength: Int? = nil,
    gpu: String = "max"
  ) throws -> LocalModelsResponse {
    let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanModel.isEmpty else {
      throw BaristaLocalAIError.invalidRequest("model cannot be empty")
    }

    if backend.lowercased() == "ollama" {
      let body: [String: Any] = ["model": cleanModel, "keep_alive": "15m"]
      let (_, status) = try httpPostJSON("\(config.ollamaURL)/api/generate", jsonBody: body, timeout: 60)
      guard (200..<300).contains(status) else {
        throw BaristaLocalAIError.commandFailed("Ollama failed to load \(cleanModel) (HTTP \(status))")
      }
      onMutation?("local_models_changed", cleanModel)
      return listModels()
    }

    guard let lmsBin = config.lmsBinary, fm.isExecutableFile(atPath: lmsBin) else {
      throw BaristaLocalAIError.unavailable("lms CLI not found (~/.lmstudio/bin/lms)")
    }

    if httpGetData("\(config.lmStudioURL)/v1/models", timeout: 0.5) == nil {
      _ = runCommand(lmsBin, args: ["server", "start"], timeout: 8.0)
    }

    var args = ["load", cleanModel, "--identifier", cleanModel, "--gpu", gpu.isEmpty ? "max" : gpu]
    if let contextLength, contextLength >= 512 {
      args.append(contentsOf: ["-c", String(contextLength)])
    }
    let res = runCommand(lmsBin, args: args, timeout: 90.0)
    guard res.exitCode == 0 else {
      let msg = [res.stderr, res.stdout].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      throw BaristaLocalAIError.commandFailed(msg.isEmpty ? "lms load failed (\(res.exitCode))" : msg)
    }

    onMutation?("local_models_changed", cleanModel)
    return listModels()
  }

  public func unloadModel(
    identifier: String = "",
    all: Bool = false,
    backend: String = "lmstudio"
  ) throws -> LocalModelsResponse {
    let cleanID = identifier.trimmingCharacters(in: .whitespacesAndNewlines)

    if backend.lowercased() == "ollama" {
      let targets: [String]
      if all || cleanID.isEmpty {
        targets = listModels().models.filter { $0.backend == "ollama" && $0.loaded }.map(\.id)
      } else {
        targets = [cleanID]
      }
      for target in targets {
        _ = try? httpPostJSON("\(config.ollamaURL)/api/generate", jsonBody: ["model": target, "keep_alive": 0], timeout: 15)
      }
      onMutation?("local_models_changed", cleanID.isEmpty ? "all" : cleanID)
      return listModels()
    }

    guard let lmsBin = config.lmsBinary, fm.isExecutableFile(atPath: lmsBin) else {
      throw BaristaLocalAIError.unavailable("lms CLI not found (~/.lmstudio/bin/lms)")
    }

    let args = (all || cleanID.isEmpty) ? ["unload", "--all"] : ["unload", cleanID]
    let res = runCommand(lmsBin, args: args, timeout: 30.0)
    guard res.exitCode == 0 else {
      let msg = [res.stderr, res.stdout].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      throw BaristaLocalAIError.commandFailed(msg.isEmpty ? "lms unload failed (\(res.exitCode))" : msg)
    }

    onMutation?("local_models_changed", all ? "all" : cleanID)
    return listModels()
  }

  public func streamChatCompletion(
    backend: String = "lmstudio",
    model: String,
    messages: [[String: String]],
    onDelta: @escaping @Sendable (String) -> Void,
    isCancelled: @escaping @Sendable () -> Bool
  ) throws -> (text: String, tokensIn: Int?, tokensOut: Int?) {
    let base = backend.lowercased() == "ollama" ? config.ollamaURL : config.lmStudioURL
    guard let url = URL(string: "\(base)/v1/chat/completions") else {
      throw BaristaLocalAIError.invalidRequest("Invalid local chat completion URL")
    }

    var req = URLRequest(url: url, timeoutInterval: 180)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let payload: [String: Any] = [
      "model": model,
      "messages": messages,
      "stream": true,
      "stream_options": ["include_usage": true],
    ]
    req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

    let collector = OpenAIStreamCollector(onDelta: onDelta, isCancelled: isCancelled)
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 180
    cfg.timeoutIntervalForResource = 300
    let session = URLSession(configuration: cfg, delegate: collector, delegateQueue: nil)
    let task = session.dataTask(with: req)
    collector.attach(task: task)
    task.resume()

    let cancelWatcher = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    cancelWatcher.schedule(deadline: .now() + .milliseconds(150), repeating: .milliseconds(150))
    cancelWatcher.setEventHandler {
      if isCancelled() {
        task.cancel()
        collector.markCancelled()
      }
    }
    cancelWatcher.resume()
    collector.wait()
    cancelWatcher.cancel()
    session.invalidateAndCancel()

    if let err = collector.error {
      throw BaristaLocalAIError.commandFailed(err)
    }
    let finalText = collector.accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines)
    return (finalText, collector.tokensIn, collector.tokensOut)
  }

  // MARK: - Parsers

  public static func parseLMStudioModels(lsData: Data?, psData: Data?, v0Data: Data?) -> [LocalModelEntry] {
    var byKey: [String: LocalModelEntry] = [:]

    if let lsData,
       let arr = (try? JSONSerialization.jsonObject(with: lsData)) as? [[String: Any]] {
      for obj in arr {
        guard let key = obj["modelKey"] as? String, !key.isEmpty else { continue }
        let quantObj = obj["quantization"] as? [String: Any]
        byKey[key] = LocalModelEntry(
          id: key,
          displayName: (obj["displayName"] as? String) ?? key,
          backend: "lmstudio",
          kind: (obj["type"] as? String) ?? "llm",
          loaded: false,
          identifier: key,
          architecture: (obj["architecture"] as? String) ?? "",
          params: (obj["paramsString"] as? String) ?? "",
          quantization: (quantObj?["name"] as? String) ?? "",
          sizeBytes: (obj["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
          maxContextLength: (obj["maxContextLength"] as? NSNumber)?.intValue ?? 0,
          loadedContextLength: 0,
          vision: (obj["vision"] as? Bool) ?? false,
          toolUse: (obj["trainedForToolUse"] as? Bool) ?? false
        )
      }
    }

    if let v0Data,
       let root = (try? JSONSerialization.jsonObject(with: v0Data)) as? [String: Any],
       let dataArr = root["data"] as? [[String: Any]] {
      for obj in dataArr {
        guard let mid = obj["id"] as? String, !mid.isEmpty else { continue }
        let isLoaded = (obj["state"] as? String) == "loaded"
        let caps = (obj["capabilities"] as? [String]) ?? []
        let loadedCtx = (obj["loaded_context_length"] as? NSNumber)?.intValue ?? 0
        let maxCtx = (obj["max_context_length"] as? NSNumber)?.intValue ?? 0
        if var existing = byKey[mid] {
          existing.loaded = existing.loaded || isLoaded
          if loadedCtx > 0 { existing.loadedContextLength = loadedCtx }
          if existing.maxContextLength == 0 && maxCtx > 0 { existing.maxContextLength = maxCtx }
          if existing.architecture.isEmpty { existing.architecture = (obj["arch"] as? String) ?? "" }
          byKey[mid] = existing
        } else {
          let rawType = (obj["type"] as? String) ?? "llm"
          let normKind = rawType == "embeddings" ? "embedding" : rawType
          byKey[mid] = LocalModelEntry(
            id: mid,
            displayName: mid,
            backend: "lmstudio",
            kind: normKind,
            loaded: isLoaded,
            identifier: mid,
            architecture: (obj["arch"] as? String) ?? "",
            quantization: (obj["quantization"] as? String) ?? "",
            maxContextLength: maxCtx,
            loadedContextLength: loadedCtx,
            vision: normKind == "vlm",
            toolUse: caps.contains("tool_use")
          )
        }
      }
    }

    if let psData,
       let arr = (try? JSONSerialization.jsonObject(with: psData)) as? [[String: Any]] {
      for obj in arr {
        guard let key = obj["modelKey"] as? String, !key.isEmpty else { continue }
        let identifier = (obj["identifier"] as? String) ?? key
        let ctxLen = (obj["contextLength"] as? NSNumber)?.intValue ?? 0
        if var existing = byKey[key] {
          existing.loaded = true
          existing.identifier = identifier
          if ctxLen > 0 { existing.loadedContextLength = ctxLen }
          byKey[key] = existing
        } else {
          byKey[key] = LocalModelEntry(
            id: key,
            displayName: (obj["displayName"] as? String) ?? key,
            backend: "lmstudio",
            kind: (obj["type"] as? String) ?? "llm",
            loaded: true,
            identifier: identifier,
            architecture: (obj["architecture"] as? String) ?? "",
            params: (obj["paramsString"] as? String) ?? "",
            sizeBytes: (obj["sizeBytes"] as? NSNumber)?.int64Value ?? 0,
            maxContextLength: (obj["maxContextLength"] as? NSNumber)?.intValue ?? 0,
            loadedContextLength: ctxLen,
            vision: (obj["vision"] as? Bool) ?? false,
            toolUse: (obj["trainedForToolUse"] as? Bool) ?? false
          )
        }
      }
    }

    return Array(byKey.values)
  }

  public static func parseOllamaModels(tagsData: Data?, psData: Data?) -> [LocalModelEntry] {
    var loadedSet = Set<String>()
    var psMap: [String: [String: Any]] = [:]
    if let psData,
       let obj = (try? JSONSerialization.jsonObject(with: psData)) as? [String: Any],
       let models = obj["models"] as? [[String: Any]] {
      for item in models {
        if let name = item["name"] as? String, !name.isEmpty {
          loadedSet.insert(name)
          psMap[name] = item
        }
      }
    }

    var out: [LocalModelEntry] = []
    var seen = Set<String>()
    if let tagsData,
       let obj = (try? JSONSerialization.jsonObject(with: tagsData)) as? [String: Any],
       let models = obj["models"] as? [[String: Any]] {
      for item in models {
        guard let name = item["name"] as? String, !name.isEmpty else { continue }
        seen.insert(name)
        let details = item["details"] as? [String: Any]
        let lower = name.lowercased()
        let kind = lower.contains("embed") ? "embedding" : "llm"
        out.append(LocalModelEntry(
          id: name,
          displayName: name,
          backend: "ollama",
          kind: kind,
          loaded: loadedSet.contains(name),
          identifier: name,
          architecture: (details?["family"] as? String) ?? "",
          params: (details?["parameter_size"] as? String) ?? "",
          quantization: (details?["quantization_level"] as? String) ?? "",
          sizeBytes: (item["size"] as? NSNumber)?.int64Value ?? 0
        ))
      }
    }

    for (name, _) in psMap where !seen.contains(name) {
      out.append(LocalModelEntry(id: name, displayName: name, backend: "ollama", kind: "llm", loaded: true, identifier: name))
    }
    return out
  }

  // MARK: - HTTP & Process Helpers

  private func httpGetData(_ rawURL: String, timeout: TimeInterval) -> Data? {
    guard let url = URL(string: rawURL) else { return nil }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = "GET"
    let sem = DispatchSemaphore(value: 0)
    var result: Data?
    URLSession.shared.dataTask(with: req) { data, resp, _ in
      if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
        result = data
      }
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + timeout + 0.25)
    return result
  }

  private func httpPostJSON(_ rawURL: String, jsonBody: [String: Any], timeout: TimeInterval) throws -> (Data, Int) {
    guard let url = URL(string: rawURL) else {
      throw BaristaLocalAIError.invalidRequest("Invalid URL: \(rawURL)")
    }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody, options: [])
    let sem = DispatchSemaphore(value: 0)
    var outData = Data()
    var outStatus = 0
    var outError: Error?
    URLSession.shared.dataTask(with: req) { data, resp, err in
      if let data { outData = data }
      if let http = resp as? HTTPURLResponse { outStatus = http.statusCode }
      outError = err
      sem.signal()
    }.resume()
    _ = sem.wait(timeout: .now() + timeout + 1.0)
    if let outError {
      throw BaristaLocalAIError.commandFailed(outError.localizedDescription)
    }
    return (outData, outStatus)
  }

  private func runCommand(_ exe: String, args: [String], timeout: TimeInterval) -> (exitCode: Int32, stdout: String, stderr: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = [
      "\(config.home)/.lmstudio/bin",
      "\(config.home)/.local/bin",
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

    final class DataBox: @unchecked Sendable { var data = Data() }
    let outBox = DataBox()
    let errBox = DataBox()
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
      let termDeadline = Date().addingTimeInterval(0.5)
      while proc.isRunning && Date() < termDeadline {
        Thread.sleep(forTimeInterval: 0.02)
      }
      if proc.isRunning {
        Darwin.kill(proc.processIdentifier, SIGKILL)
      }
    }
    proc.waitUntilExit()
    _ = ioGroup.wait(timeout: .now() + 2.0)

    let stdout = String(decoding: outBox.data, as: UTF8.self)
    let stderr = String(decoding: errBox.data, as: UTF8.self)
    return (proc.terminationStatus, stdout, stderr)
  }
}

private final class OpenAIStreamCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private let sem = DispatchSemaphore(value: 0)
  private let onDelta: @Sendable (String) -> Void
  private let isCancelled: @Sendable () -> Bool

  private weak var task: URLSessionDataTask?
  private var buffer = Data()
  private var fullRawBody = Data()
  private var httpStatus = 200
  private var isSSE = false
  private var lastEmit = Date.distantPast
  private var cancelledByCaller = false

  private(set) var accumulatedText = ""
  private(set) var tokensIn: Int?
  private(set) var tokensOut: Int?
  private(set) var error: String?

  init(onDelta: @escaping @Sendable (String) -> Void, isCancelled: @escaping @Sendable () -> Bool) {
    self.onDelta = onDelta
    self.isCancelled = isCancelled
  }

  func attach(task: URLSessionDataTask) {
    lock.lock()
    self.task = task
    lock.unlock()
  }

  func markCancelled() {
    lock.lock()
    cancelledByCaller = true
    lock.unlock()
  }

  func wait() {
    sem.wait()
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
    if let http = response as? HTTPURLResponse {
      httpStatus = http.statusCode
      let ctype = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
      isSSE = ctype.contains("text/event-stream")
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    if isCancelled() {
      markCancelled()
      dataTask.cancel()
      return
    }
    lock.lock()
    fullRawBody.append(data)
    buffer.append(data)
    var linesToProcess: [String] = []
    while let nl = buffer.firstIndex(of: 10) {
      let lineData = buffer[..<nl]
      buffer.removeSubrange(...nl)
      let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
      if !line.isEmpty { linesToProcess.append(line) }
    }
    lock.unlock()

    var emitText: String?
    for line in linesToProcess {
      guard line.hasPrefix("data:") else { continue }
      let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
      if payload == "[DONE]" { continue }
      guard let pData = payload.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: pData)) as? [String: Any] else { continue }
      isSSE = true
      if let usage = obj["usage"] as? [String: Any] {
        tokensIn = (usage["prompt_tokens"] as? NSNumber)?.intValue ?? tokensIn
        tokensOut = (usage["completion_tokens"] as? NSNumber)?.intValue ?? tokensOut
      }
      if let choices = obj["choices"] as? [[String: Any]], let first = choices.first {
        let delta = (first["delta"] as? [String: Any])?["content"] as? String
        let msg = (first["message"] as? [String: Any])?["content"] as? String
        let chunk = delta ?? msg ?? ""
        if !chunk.isEmpty {
          lock.lock()
          accumulatedText += chunk
          let now = Date()
          if now.timeIntervalSince(lastEmit) >= 0.18 {
            lastEmit = now
            emitText = accumulatedText
          }
          lock.unlock()
        }
      }
    }
    if let emitText {
      onDelta(emitText)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
    lock.lock()
    defer {
      lock.unlock()
      sem.signal()
    }
    if cancelledByCaller {
      error = "Stopped by user."
      return
    }
    if let err {
      error = err.localizedDescription
      return
    }
    if !(200..<300).contains(httpStatus) {
      let raw = String(decoding: fullRawBody, as: UTF8.self)
      if let obj = (try? JSONSerialization.jsonObject(with: fullRawBody)) as? [String: Any],
         let errObj = obj["error"] as? [String: Any],
         let msg = errObj["message"] as? String {
        error = msg
      } else {
        error = "Local AI HTTP \(httpStatus): \(raw.prefix(200))"
      }
      return
    }
    if !isSSE && accumulatedText.isEmpty,
       let obj = (try? JSONSerialization.jsonObject(with: fullRawBody)) as? [String: Any] {
      if let usage = obj["usage"] as? [String: Any] {
        tokensIn = (usage["prompt_tokens"] as? NSNumber)?.intValue
        tokensOut = (usage["completion_tokens"] as? NSNumber)?.intValue
      }
      if let choices = obj["choices"] as? [[String: Any]],
         let content = (choices.first?["message"] as? [String: Any])?["content"] as? String {
        accumulatedText = content
      }
    }
    if !accumulatedText.isEmpty {
      onDelta(accumulatedText)
    }
  }
}
