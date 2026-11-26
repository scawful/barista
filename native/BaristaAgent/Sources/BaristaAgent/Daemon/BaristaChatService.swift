import BaristaCore
import Darwin
import Foundation

public struct BaristaChatConfig: Sendable {
  public var home: String
  public var chatsDir: String
  public var baristaRoot: String

  public init(home: String, chatsDir: String, baristaRoot: String) {
    self.home = home
    self.chatsDir = chatsDir
    self.baristaRoot = baristaRoot
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaChatConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let chatsDir = (env["BARISTA_CHATS_DIR"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/.local/state/barista/chats"
    let baristaRoot = (env["BARISTA_ROOT"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/src/lab/barista"
    return BaristaChatConfig(home: home, chatsDir: chatsDir, baristaRoot: baristaRoot)
  }
}

public enum BaristaChatError: Error, LocalizedError {
  case notFound(String)
  case invalidRequest(String)
  case conflict(String)
  case commandFailed(String)

  public var errorDescription: String? {
    switch self {
    case .notFound(let m), .invalidRequest(let m), .conflict(let m), .commandFailed(let m):
      return m
    }
  }
}

public final class BaristaChatService {
  public let config: BaristaChatConfig
  public let localAI: BaristaLocalAIService
  public var onMutation: (@Sendable (String, String?) -> Void)?

  private let fm = FileManager.default
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "dev.barista.chat.turns", attributes: .concurrent)
  private var activeProcesses: [String: Process] = [:]
  private var cancelledThreads: Set<String> = []

  public init(
    config: BaristaChatConfig = .fromEnvironment(),
    localAI: BaristaLocalAIService = BaristaLocalAIService()
  ) {
    self.config = config
    self.localAI = localAI
    try? fm.createDirectory(atPath: config.chatsDir, withIntermediateDirectories: true)
  }

  public func listThreads() -> [ChatThreadEntry] {
    lock.lock()
    defer { lock.unlock() }
    let dirURL = URL(fileURLWithPath: config.chatsDir, isDirectory: true)
    guard let files = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
      return []
    }
    var out: [ChatThreadEntry] = []
    for file in files where file.pathExtension == "json" {
      if let data = try? Data(contentsOf: file),
         let thread = try? JSONDecoder().decode(ChatThreadEntry.self, from: data) {
        out.append(thread)
      }
    }
    return out.sorted { $0.updatedAt > $1.updatedAt }
  }

  public func getThread(id: String) throws -> ChatThreadEntry {
    let cleanID = sanitizeID(id)
    lock.lock()
    defer { lock.unlock() }
    return try loadLocked(id: cleanID)
  }

  public func createThread(
    provider rawProvider: String,
    model: String = "",
    title: String = "",
    cwd: String = "",
    systemPrompt: String = "",
    initialMessage: String = ""
  ) throws -> ChatThreadEntry {
    let provider = normalizeProvider(rawProvider)
    guard ["local", "agy", "gemini", "claude", "codex", "cursor"].contains(provider) else {
      throw BaristaChatError.invalidRequest("Unsupported chat provider: \(rawProvider)")
    }
    let cleanCwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedCwd = cleanCwd.isEmpty ? config.baristaRoot : cleanCwd
    let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    let firstLine = initialMessage
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: "\n")
      .first
      .map { String($0.prefix(48)) } ?? ""
    let cleanTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? title.trimmingCharacters(in: .whitespacesAndNewlines)
      : (!firstLine.isEmpty ? firstLine : defaultTitle(provider: provider, model: cleanModel, cwd: cleanCwd))

    let now = isoNow()
    let thread = ChatThreadEntry(
      id: "chat-\(UUID().uuidString.prefix(12).lowercased())",
      title: cleanTitle,
      provider: provider,
      model: cleanModel,
      cwd: resolvedCwd,
      systemPrompt: systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
      externalSessionID: "",
      status: "idle",
      createdAt: now,
      updatedAt: now,
      lastMessagePreview: "",
      messageCount: 0,
      messages: []
    )

    lock.lock()
    try saveLocked(thread)
    lock.unlock()
    onMutation?("chat_updated", thread.id)

    let trimmedInitial = initialMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedInitial.isEmpty {
      return try sendMessage(threadID: thread.id, text: trimmedInitial, modelOverride: cleanModel)
    }
    return thread
  }

  public func deleteThread(id: String) throws {
    let cleanID = sanitizeID(id)
    _ = try? cancelTurn(threadID: cleanID)
    lock.lock()
    defer { lock.unlock() }
    let url = fileURL(id: cleanID)
    guard fm.fileExists(atPath: url.path) else {
      throw BaristaChatError.notFound("Chat thread not found")
    }
    try fm.removeItem(at: url)
    onMutation?("chat_updated", cleanID)
  }

  public func sendMessage(
    threadID: String,
    text: String,
    modelOverride: String = "",
    replyTo: String = "",
    attachedFile: String = ""
  ) throws -> ChatThreadEntry {
    let cleanID = sanitizeID(threadID)
    let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanFile = attachedFile.trimmingCharacters(in: .whitespacesAndNewlines)
    let promptText = !trimmedText.isEmpty ? trimmedText : (cleanFile.isEmpty ? "" : "Please inspect \(cleanFile)")
    guard !promptText.isEmpty else {
      throw BaristaChatError.invalidRequest("Message text cannot be empty")
    }

    let now = isoNow()
    let userTurnID = "u-\(UUID().uuidString.prefix(8).lowercased())"
    let assistantTurnID = "a-\(UUID().uuidString.prefix(8).lowercased())"

    lock.lock()
    var thread = try loadLocked(id: cleanID)
    if thread.status == "thinking" {
      lock.unlock()
      throw BaristaChatError.conflict("Thread is already generating a reply")
    }
    cancelledThreads.remove(cleanID)

    let cleanModel = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanModel.isEmpty {
      thread.model = cleanModel
    }
    if thread.messages.isEmpty && (thread.title == "New Chat" || thread.title.hasSuffix(" Chat")) {
      let line = promptText.split(separator: "\n").first.map { String($0.prefix(44)) } ?? promptText
      thread.title = line
    }

    let fileNote = cleanFile.isEmpty ? "" : URL(fileURLWithPath: cleanFile).lastPathComponent
    thread.messages.append(ChatTurnEntry(
      id: userTurnID,
      role: "user",
      text: promptText,
      model: thread.model,
      timestamp: now,
      status: "sent",
      replyTo: replyTo,
      deliveryNote: fileNote
    ))
    thread.messages.append(ChatTurnEntry(
      id: assistantTurnID,
      role: "assistant",
      text: "",
      model: thread.model,
      timestamp: now,
      status: "thinking",
      replyTo: userTurnID,
      deliveryNote: "Thinking…"
    ))
    thread.status = "thinking"
    thread.updatedAt = now
    thread.lastMessagePreview = String(promptText.prefix(120))
    thread.messageCount = thread.messages.count
    try saveLocked(thread)
    let snapshotThread = thread
    lock.unlock()

    onMutation?("chat_updated", cleanID)

    let fullPrompt = cleanFile.isEmpty ? promptText : "[Attached file: \(cleanFile)]\n\n\(promptText)"
    queue.async { [weak self] in
      self?.executeTurn(threadSnapshot: snapshotThread, assistantTurnID: assistantTurnID, userPrompt: fullPrompt)
    }
    return snapshotThread
  }

  public func cancelTurn(threadID: String) throws -> ChatThreadEntry {
    let cleanID = sanitizeID(threadID)
    lock.lock()
    cancelledThreads.insert(cleanID)
    let proc = activeProcesses.removeValue(forKey: cleanID)
    var thread = try loadLocked(id: cleanID)
    if let idx = thread.messages.lastIndex(where: { $0.role == "assistant" && ($0.status == "thinking" || $0.status == "streaming") }) {
      thread.messages[idx].status = "error"
      if thread.messages[idx].text.isEmpty {
        thread.messages[idx].text = "Stopped by user."
      }
      thread.messages[idx].deliveryNote = "Cancelled"
    }
    thread.status = "idle"
    thread.updatedAt = isoNow()
    try? saveLocked(thread)
    lock.unlock()

    proc?.terminate()
    onMutation?("chat_updated", cleanID)
    return thread
  }

  // MARK: - Turn Execution

  private func executeTurn(threadSnapshot: ChatThreadEntry, assistantTurnID: String, userPrompt: String) {
    let start = Date()
    var resultText = ""
    var usedModel = threadSnapshot.model
    var newExtSession = threadSnapshot.externalSessionID
    var tokIn: Int?
    var tokOut: Int?
    var errorMsg: String?

    do {
      switch threadSnapshot.provider {
      case "local":
        let res = try runLocalTurn(thread: threadSnapshot, assistantTurnID: assistantTurnID)
        resultText = res.text
        usedModel = res.model
        tokIn = res.tokensIn
        tokOut = res.tokensOut

      case "agy", "gemini":
        let res = try runAgyTurn(thread: threadSnapshot, prompt: userPrompt)
        resultText = res.text
        if let sid = res.sessionID, !sid.isEmpty { newExtSession = sid }
        tokIn = res.tokensIn
        tokOut = res.tokensOut

      case "claude":
        let res = try runClaudeTurn(thread: threadSnapshot, prompt: userPrompt)
        resultText = res.text
        if let sid = res.sessionID, !sid.isEmpty { newExtSession = sid }
        tokIn = res.tokensIn
        tokOut = res.tokensOut

      case "codex":
        let res = try runCodexTurn(thread: threadSnapshot, prompt: userPrompt)
        resultText = res.text
        if let sid = res.sessionID, !sid.isEmpty { newExtSession = sid }
        tokIn = res.tokensIn
        tokOut = res.tokensOut

      case "cursor":
        let res = try runCursorTurn(thread: threadSnapshot, prompt: userPrompt)
        resultText = res.text
        if let sid = res.sessionID, !sid.isEmpty { newExtSession = sid }

      default:
        errorMsg = "Unsupported provider \(threadSnapshot.provider)"
      }
    } catch {
      errorMsg = error.localizedDescription
    }

    let durationMs = Int(Date().timeIntervalSince(start) * 1000)

    lock.lock()
    defer { lock.unlock() }
    let wasCancelled = cancelledThreads.contains(threadSnapshot.id)
    guard var latest = try? loadLocked(id: threadSnapshot.id) else { return }
    if !newExtSession.isEmpty { latest.externalSessionID = newExtSession }
    if !usedModel.isEmpty { latest.model = usedModel }

    if let idx = latest.messages.firstIndex(where: { $0.id == assistantTurnID }) {
      if wasCancelled {
        latest.messages[idx].status = "error"
        if latest.messages[idx].text.isEmpty {
          latest.messages[idx].text = "Stopped by user."
        }
      } else if let errorMsg {
        latest.messages[idx].status = "error"
        latest.messages[idx].text = errorMsg
        latest.messages[idx].deliveryNote = "Error"
      } else {
        latest.messages[idx].status = "done"
        latest.messages[idx].text = resultText.isEmpty ? "(No output returned)" : resultText
        latest.messages[idx].model = usedModel
        latest.messages[idx].tokensIn = tokIn
        latest.messages[idx].tokensOut = tokOut
        latest.messages[idx].durationMs = durationMs
        latest.messages[idx].deliveryNote = ""
      }
    }
    latest.status = (errorMsg != nil && !wasCancelled) ? "error" : "idle"
    latest.updatedAt = isoNow()
    if let lastText = latest.messages.last(where: { !$0.text.isEmpty })?.text {
      latest.lastMessagePreview = String(lastText.prefix(120))
    }
    latest.messageCount = latest.messages.count
    try? saveLocked(latest)
    onMutation?("chat_updated", latest.id)
  }

  private func runLocalTurn(
    thread: ChatThreadEntry,
    assistantTurnID: String
  ) throws -> (text: String, model: String, tokensIn: Int?, tokensOut: Int?) {
    let inventory = localAI.listModels()
    let chatCandidates = inventory.models.filter { $0.kind != "embedding" }
    let chosen: LocalModelEntry
    if !thread.model.isEmpty,
       let explicit = chatCandidates.first(where: { $0.id == thread.model || $0.identifier == thread.model }) {
      chosen = explicit
    } else if let firstLoaded = chatCandidates.first(where: \.loaded) {
      chosen = firstLoaded
    } else if let firstAny = chatCandidates.first {
      chosen = firstAny
    } else {
      throw BaristaChatError.invalidRequest("No local AI models found in LM Studio or Ollama.")
    }

    if !chosen.loaded {
      updateAssistantProgress(threadID: thread.id, turnID: assistantTurnID, text: "", status: "thinking", note: "Loading \(chosen.displayName)…", emitDelta: false)
      _ = try localAI.loadModel(model: chosen.id, backend: chosen.backend)
    }

    updateAssistantProgress(threadID: thread.id, turnID: assistantTurnID, text: "", status: "streaming", note: chosen.backend == "ollama" ? "Ollama" : "LM Studio", emitDelta: true)

    var payloadMessages: [[String: String]] = []
    if !thread.systemPrompt.isEmpty {
      payloadMessages.append(["role": "system", "content": thread.systemPrompt])
    }
    for msg in thread.messages where msg.id != assistantTurnID && msg.status != "error" && !msg.text.isEmpty {
      let role = msg.role == "assistant" ? "assistant" : "user"
      payloadMessages.append(["role": role, "content": msg.text])
    }

    let streamed = try localAI.streamChatCompletion(
      backend: chosen.backend,
      model: chosen.identifier,
      messages: payloadMessages,
      onDelta: { [weak self] partial in
        self?.updateAssistantProgress(threadID: thread.id, turnID: assistantTurnID, text: partial, status: "streaming", note: "", emitDelta: true)
      },
      isCancelled: { [weak self] in
        guard let self else { return true }
        self.lock.lock()
        let c = self.cancelledThreads.contains(thread.id)
        self.lock.unlock()
        return c
      }
    )
    return (streamed.text, chosen.identifier, streamed.tokensIn, streamed.tokensOut)
  }

  private func runAgyTurn(
    thread: ChatThreadEntry,
    prompt: String
  ) throws -> (text: String, sessionID: String?, tokensIn: Int?, tokensOut: Int?) {
    guard let agyBin = findBinary(["agy"], extras: [
      "\(config.home)/src/config/dotfiles/bin/agy",
      "\(config.home)/.gemini/antigravity/bin/agy",
      "\(config.home)/.antigravity/antigravity/bin/agy",
    ]) else {
      throw BaristaChatError.invalidRequest("agy CLI not found on Mac.")
    }

    var args = ["-p", prompt, "--output-format", "json", "--mode", "auto"]
    if !thread.model.isEmpty {
      args.append(contentsOf: ["--model", thread.model])
    } else if thread.provider == "gemini" {
      args.append(contentsOf: ["--model", "gemini"])
    }
    if !thread.externalSessionID.isEmpty {
      args.append(contentsOf: ["-r", thread.externalSessionID])
    }
    if !thread.cwd.isEmpty && fm.fileExists(atPath: thread.cwd) {
      args.append(contentsOf: ["--add-dir", thread.cwd])
    }

    let res = runCLI(threadID: thread.id, exe: agyBin, args: args, cwd: thread.cwd, timeout: 180)
    guard res.exitCode == 0 else {
      throw BaristaChatError.commandFailed(cliErrorMessage(res, defaultMsg: "agy exited with code \(res.exitCode)"))
    }
    return parseGenericAgentJSON(stdout: res.stdout)
  }

  private func runClaudeTurn(
    thread: ChatThreadEntry,
    prompt: String
  ) throws -> (text: String, sessionID: String?, tokensIn: Int?, tokensOut: Int?) {
    guard let claudeBin = findBinary(["claude"], extras: [
      "\(config.home)/src/config/dotfiles/bin/claude",
      "\(config.home)/.local/bin/claude",
    ]) else {
      throw BaristaChatError.invalidRequest("claude CLI not found on Mac.")
    }

    var args = ["-p", prompt, "--output-format", "json"]
    if !thread.model.isEmpty { args.append(contentsOf: ["--model", thread.model]) }
    if !thread.externalSessionID.isEmpty { args.append(contentsOf: ["--resume", thread.externalSessionID]) }

    let res = runCLI(threadID: thread.id, exe: claudeBin, args: args, cwd: thread.cwd, timeout: 180)
    guard res.exitCode == 0 else {
      throw BaristaChatError.commandFailed(cliErrorMessage(res, defaultMsg: "claude exited with code \(res.exitCode)"))
    }
    return parseGenericAgentJSON(stdout: res.stdout)
  }

  private func runCodexTurn(
    thread: ChatThreadEntry,
    prompt: String
  ) throws -> (text: String, sessionID: String?, tokensIn: Int?, tokensOut: Int?) {
    guard let codexBin = findBinary(["codex"], extras: []) else {
      throw BaristaChatError.invalidRequest("codex CLI not found on Mac.")
    }

    var args = ["exec"]
    if !thread.externalSessionID.isEmpty {
      args.append(contentsOf: ["resume", "--json", thread.externalSessionID, prompt])
    } else {
      args.append("--json")
      if !thread.model.isEmpty { args.append(contentsOf: ["-m", thread.model]) }
      args.append(prompt)
    }

    let res = runCLI(threadID: thread.id, exe: codexBin, args: args, cwd: thread.cwd, timeout: 180)
    guard res.exitCode == 0 else {
      throw BaristaChatError.commandFailed(cliErrorMessage(res, defaultMsg: "codex exited with code \(res.exitCode)"))
    }

    var sessionID: String?
    var messageParts: [String] = []
    var tokIn: Int?
    var tokOut: Int?

    for line in res.stdout.components(separatedBy: .newlines) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
      let type = (obj["type"] as? String) ?? ""
      if type == "thread.started", let tid = obj["thread_id"] as? String {
        sessionID = tid
      } else if type == "item.completed",
                let item = obj["item"] as? [String: Any],
                (item["type"] as? String) == "agent_message",
                let text = item["text"] as? String, !text.isEmpty {
        messageParts.append(text)
      } else if type == "turn.completed", let usage = obj["usage"] as? [String: Any] {
        tokIn = (usage["input_tokens"] as? NSNumber)?.intValue
        tokOut = (usage["output_tokens"] as? NSNumber)?.intValue
      }
    }

    let joined = messageParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    if !joined.isEmpty {
      return (joined, sessionID, tokIn, tokOut)
    }
    return (res.stdout.trimmingCharacters(in: .whitespacesAndNewlines), sessionID, tokIn, tokOut)
  }

  private func runCursorTurn(
    thread: ChatThreadEntry,
    prompt: String
  ) throws -> (text: String, sessionID: String?) {
    guard let cursorBin = findBinary(["agent", "cursor-agent"], extras: [
      "\(config.home)/.local/bin/agent",
    ]) else {
      throw BaristaChatError.invalidRequest("Cursor agent CLI (~/.local/bin/agent) not found on Mac.")
    }

    var args = ["-p", "--output-format", "json"]
    if !thread.model.isEmpty { args.append(contentsOf: ["--model", thread.model]) }
    if !thread.externalSessionID.isEmpty { args.append(contentsOf: ["--resume", thread.externalSessionID]) }
    args.append(prompt)

    let res = runCLI(threadID: thread.id, exe: cursorBin, args: args, cwd: thread.cwd, timeout: 180)
    guard res.exitCode == 0 else {
      throw BaristaChatError.commandFailed(cliErrorMessage(res, defaultMsg: "Cursor agent exited with code \(res.exitCode)"))
    }
    let parsed = parseGenericAgentJSON(stdout: res.stdout)
    return (parsed.text, parsed.sessionID)
  }

  // MARK: - Persistence & Helpers

  private func updateAssistantProgress(
    threadID: String,
    turnID: String,
    text: String,
    status: String,
    note: String,
    emitDelta: Bool
  ) {
    lock.lock()
    if var thread = try? loadLocked(id: threadID),
       let idx = thread.messages.firstIndex(where: { $0.id == turnID }) {
      thread.messages[idx].text = text
      thread.messages[idx].status = status
      if !note.isEmpty { thread.messages[idx].deliveryNote = note }
      thread.updatedAt = isoNow()
      if !text.isEmpty { thread.lastMessagePreview = String(text.prefix(120)) }
      try? saveLocked(thread)
    }
    lock.unlock()
    if emitDelta {
      onMutation?("chat_delta", threadID)
    } else {
      onMutation?("chat_updated", threadID)
    }
  }

  private func parseGenericAgentJSON(stdout: String) -> (text: String, sessionID: String?, tokensIn: Int?, tokensOut: Int?) {
    let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = trimmed.data(using: .utf8),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return (trimmed, nil, nil, nil)
    }
    let sessionID = (obj["session_id"] as? String)
      ?? (obj["conversation_id"] as? String)
      ?? (obj["chat_id"] as? String)
      ?? (obj["thread_id"] as? String)
    let text = (obj["result"] as? String)
      ?? (obj["response"] as? String)
      ?? (obj["text"] as? String)
      ?? (obj["content"] as? String)
      ?? (obj["message"] as? String)
      ?? trimmed
    let usage = obj["usage"] as? [String: Any]
    let tokIn = (usage?["input_tokens"] as? NSNumber)?.intValue
    let tokOut = (usage?["output_tokens"] as? NSNumber)?.intValue
    return (text.trimmingCharacters(in: .whitespacesAndNewlines), sessionID, tokIn, tokOut)
  }

  private func runCLI(
    threadID: String,
    exe: String,
    args: [String],
    cwd: String,
    timeout: TimeInterval
  ) -> (exitCode: Int32, stdout: String, stderr: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    if !cwd.isEmpty && fm.fileExists(atPath: cwd) {
      proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
    }
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = [
      "\(config.home)/src/config/dotfiles/bin",
      "\(config.home)/.local/bin",
      "\(config.home)/.lmstudio/bin",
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

    do {
      try proc.run()
    } catch {
      return (-1, "", error.localizedDescription)
    }

    lock.lock()
    activeProcesses[threadID] = proc
    lock.unlock()
    defer {
      lock.lock()
      activeProcesses.removeValue(forKey: threadID)
      lock.unlock()
    }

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
      lock.lock()
      let cancelled = cancelledThreads.contains(threadID)
      lock.unlock()
      if cancelled {
        proc.terminate()
        break
      }
      Thread.sleep(forTimeInterval: 0.04)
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

  private func findBinary(_ names: [String], extras: [String]) -> String? {
    for path in extras where fm.isExecutableFile(atPath: path) {
      return path
    }
    let searchDirs = [
      "\(config.home)/src/config/dotfiles/bin",
      "\(config.home)/.local/bin",
      "/opt/homebrew/bin",
      "/usr/local/bin",
      "/usr/bin",
    ]
    for name in names {
      for dir in searchDirs {
        let cand = "\(dir)/\(name)"
        if fm.isExecutableFile(atPath: cand) { return cand }
      }
    }
    return nil
  }

  private func normalizeProvider(_ raw: String) -> String {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch lower {
    case "agy-sdk": return "gemini"
    case "antigravity": return "agy"
    default: return lower
    }
  }

  private func defaultTitle(provider: String, model: String, cwd: String) -> String {
    let label: String
    switch provider {
    case "local": label = model.isEmpty ? "Local AI" : model
    case "agy": label = "agy"
    case "gemini": label = "Gemini"
    case "claude": label = "Claude"
    case "codex": label = "Codex"
    case "cursor": label = "Cursor"
    default: label = provider.capitalized
    }
    if !cwd.isEmpty && provider != "local" {
      return "\(label) · \(URL(fileURLWithPath: cwd).lastPathComponent)"
    }
    return "\(label) Chat"
  }

  private func sanitizeID(_ raw: String) -> String {
    let filtered = raw.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    return filtered.isEmpty ? "invalid" : filtered
  }

  private func fileURL(id: String) -> URL {
    URL(fileURLWithPath: config.chatsDir, isDirectory: true).appendingPathComponent("\(id).json")
  }

  private func loadLocked(id: String) throws -> ChatThreadEntry {
    let url = fileURL(id: id)
    guard fm.fileExists(atPath: url.path) else {
      throw BaristaChatError.notFound("Chat thread not found: \(id)")
    }
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(ChatThreadEntry.self, from: data)
  }

  private func saveLocked(_ thread: ChatThreadEntry) throws {
    try fm.createDirectory(atPath: config.chatsDir, withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(thread)
    try data.write(to: fileURL(id: thread.id), options: .atomic)
  }

  private func isoNow() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date())
  }

  private func cliErrorMessage(
    _ res: (exitCode: Int32, stdout: String, stderr: String),
    defaultMsg: String
  ) -> String {
    let s = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if !s.isEmpty { return String(s.suffix(400)) }
    let o = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    if !o.isEmpty { return String(o.suffix(400)) }
    return defaultMsg
  }
}
