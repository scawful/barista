import BaristaCore
import Foundation

public struct BaristaAFSConfig: Sendable {
  public var home: String
  public var baristaRoot: String
  public var afsBinary: String?
  public var contextRootsOverride: [String]?

  public init(
    home: String,
    baristaRoot: String,
    afsBinary: String? = nil,
    contextRootsOverride: [String]? = nil
  ) {
    self.home = home
    self.baristaRoot = baristaRoot
    self.afsBinary = afsBinary
    self.contextRootsOverride = contextRootsOverride
  }

  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> BaristaAFSConfig {
    let fm = FileManager.default
    let home = (env["BARISTA_AGENTS_HOME"].flatMap { $0.isEmpty ? nil : $0 })
      ?? fm.homeDirectoryForCurrentUser.path
    let baristaRoot = (env["BARISTA_ROOT"].flatMap { $0.isEmpty ? nil : $0 })
      ?? "\(home)/src/lab/barista"

    let explicitAFS = env["BARISTA_AFS_BIN"].flatMap { $0.isEmpty ? nil : $0 }
    let afsCandidates = [
      explicitAFS,
      "\(home)/src/runtime/afs/scripts/afs",
      "/opt/homebrew/bin/afs",
      "/usr/local/bin/afs",
    ].compactMap { $0 }
    let detectedAFS = afsCandidates.first { fm.isExecutableFile(atPath: $0) }

    let contextRootsOverride: [String]?
    if let rawRoots = env["BARISTA_CONTEXT_ROOTS"],
       !rawRoots.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let parsed = rawRoots
        .split(separator: ":")
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      contextRootsOverride = parsed.isEmpty ? nil : parsed
    } else {
      contextRootsOverride = nil
    }

    return BaristaAFSConfig(
      home: home,
      baristaRoot: baristaRoot,
      afsBinary: detectedAFS,
      contextRootsOverride: contextRootsOverride
    )
  }
}

public enum BaristaAFSError: Error, LocalizedError {
  case invalidRequest(String)
  case forbidden(String)
  case notFound(String)
  case commandFailed(String)

  public var errorDescription: String? {
    switch self {
    case .invalidRequest(let msg): return msg
    case .forbidden(let msg): return msg
    case .notFound(let msg): return msg
    case .commandFailed(let msg): return msg
    }
  }
}

public final class BaristaAFSService: @unchecked Sendable {
  public static let shared = BaristaAFSService()

  public let config: BaristaAFSConfig
  public let dispatcher: BaristaDispatcher
  public var onMutation: (@Sendable (String, String?) -> Void)?
  private let fm = FileManager.default

  public init(
    config: BaristaAFSConfig = .fromEnvironment(),
    dispatcher: BaristaDispatcher = BaristaDispatcher()
  ) {
    self.config = config
    self.dispatcher = dispatcher
  }

  public func explorerSnapshot(scope: String = "all", query: String = "", limit: Int = 80) -> AFSExplorerResponse {
    let discovered = discoverContextRoots()
    return explorerSnapshot(
      roots: discovered.map { (name: $0.name, rootPath: $0.rootPath) },
      scope: scope,
      query: query,
      limit: limit
    )
  }

  public func explorerSnapshot(
    roots: [(name: String, rootPath: String)],
    scope: String = "all",
    query: String = "",
    limit: Int = 80
  ) -> AFSExplorerResponse {
    let cleanScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveScope = cleanScope.isEmpty ? "all" : cleanScope
    let scopeLower = effectiveScope.lowercased()
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowerQuery = trimmedQuery.lowercased()
    let effectiveLimit = max(1, min(limit, 500))
    let docCategoryCap = 120

    var normalizedRoots: [(id: String, name: String, rootPath: String)] = []
    var seenPaths: Set<String> = []
    var usedIDs: Set<String> = []

    for item in roots {
      let resolved = URL(fileURLWithPath: (item.rootPath as NSString).expandingTildeInPath)
        .resolvingSymlinksInPath()
        .standardizedFileURL
        .path
      guard !seenPaths.contains(resolved) else { continue }
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue else { continue }
      seenPaths.insert(resolved)

      let rawName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = rawName.isEmpty ? inferContextName(forRootPath: resolved) : rawName
      var candidateID = name
      var suffix = 2
      while usedIDs.contains(candidateID.lowercased()) {
        candidateID = "\(name)-\(suffix)"
        suffix += 1
      }
      usedIDs.insert(candidateID.lowercased())
      normalizedRoots.append((id: candidateID, name: name, rootPath: resolved))
    }

    var contextSummaries: [AFSContextSummary] = []
    var topicSet: Set<String> = []
    var messagesByID: [String: AFSMessageEntry] = [:]
    var sessionsByID: [String: AFSSessionEntry] = [:]
    var subscriptions: [AFSSubscriptionEntry] = []
    var rawDocCandidates: [RawDocCandidate] = []
    var tasks: [AFSTaskEntry] = []
    var ftsDocsByPath: [String: AFSDocumentEntry] = [:]

    let docCategories = ["knowledge", "memory", "scratchpad", "handoffs", "proposals"]
    let messageQueryLimit = lowerQuery.isEmpty ? effectiveLimit : max(effectiveLimit * 3, 240)
    let sessionQueryLimit = lowerQuery.isEmpty ? effectiveLimit : max(effectiveLimit * 2, 160)

    for ctx in normalizedRoots {
      let dbPath = URL(fileURLWithPath: ctx.rootPath).appendingPathComponent("hivemind/messages.sqlite3").path
      let hasDB = fm.fileExists(atPath: dbPath)

      var messageCount = 0
      var unackedCount = 0
      var sessionCount = 0
      var subscriptionCount = 0

      if hasDB {
        messageCount = scalarIntQuery(path: dbPath, sql: "SELECT COUNT(*) AS cnt FROM messages") ?? 0
        unackedCount = scalarIntQuery(
          path: dbPath,
          sql: "SELECT COUNT(*) AS cnt FROM messages m WHERE NOT EXISTS (SELECT 1 FROM message_acks a WHERE a.message_id = m.id)"
        ) ?? messageCount
        sessionCount = scalarIntQuery(path: dbPath, sql: "SELECT COUNT(*) AS cnt FROM sessions") ?? 0
        subscriptionCount = scalarIntQuery(path: dbPath, sql: "SELECT COUNT(*) AS cnt FROM subscriptions") ?? 0
      }

      let ctxDocs = scanDocumentCandidates(rootPath: ctx.rootPath, project: ctx.name)
      var categoryCounts: [String: Int] = [:]
      for doc in ctxDocs {
        categoryCounts[doc.category, default: 0] += 1
      }

      let ctxTasks = scanTaskEntries(rootPath: ctx.rootPath, project: ctx.name)
      let closedStatuses: Set<String> = ["done", "completed", "closed", "cancelled", "canceled", "archived"]
      let activeTaskCount = ctxTasks.filter { !closedStatuses.contains($0.status.lowercased()) }.count

      let matchesScope = scopeLower == "all"
        || ctx.id.lowercased() == scopeLower
        || ctx.name.lowercased() == scopeLower
        || ctx.rootPath == effectiveScope

      let isEmptyStub = messageCount == 0
        && sessionCount == 0
        && subscriptionCount == 0
        && ctxDocs.isEmpty
        && ctxTasks.isEmpty
      if !isEmptyStub || ctx.name == "global" || ctx.name == "lab" || (scopeLower != "all" && matchesScope) {
        contextSummaries.append(AFSContextSummary(
          id: ctx.id,
          name: ctx.name,
          rootPath: ctx.rootPath,
          messageCount: messageCount,
          unackedCount: unackedCount,
          sessionCount: sessionCount,
          subscriptionCount: subscriptionCount,
          knowledgeCount: categoryCounts["knowledge", default: 0],
          memoryCount: categoryCounts["memory", default: 0],
          scratchpadCount: categoryCounts["scratchpad", default: 0],
          handoffCount: categoryCounts["handoffs", default: 0],
          activeTaskCount: activeTaskCount,
          proposalCount: categoryCounts["proposals", default: 0]
        ))
      }

      guard matchesScope else { continue }

      rawDocCandidates.append(contentsOf: ctxDocs)
      tasks.append(contentsOf: ctxTasks)

      if hasDB {
        let ackRows = (try? BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: "SELECT DISTINCT message_id FROM message_acks"
        )) ?? []
        let ackedIDs = Set(ackRows.compactMap { $0["message_id"]?.stringValue })

        let topicRows = (try? BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: "SELECT DISTINCT topic FROM messages WHERE topic IS NOT NULL AND TRIM(topic) != '' ORDER BY timestamp DESC LIMIT 50"
        )) ?? []
        for row in topicRows {
          if let t = row["topic"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            topicSet.insert(t)
          }
        }

        let msgRows = (try? BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: """
            SELECT id, from_agent, to_raw, broadcast, msg_type, COALESCE(topic, '') AS topic,
                   payload_json, timestamp, COALESCE(scope_id, '') AS scope_id, COALESCE(reply_to, '') AS reply_to
            FROM messages
            ORDER BY timestamp DESC
            LIMIT ?
            """,
          bindings: [.int(Int64(messageQueryLimit))]
        )) ?? []
        for row in msgRows {
          guard let id = row["id"]?.stringValue, !id.isEmpty else { continue }
          let payloadRaw = row["payload_json"]?.stringValue ?? ""
          let topicVal = row["topic"]?.stringValue ?? ""
          if !topicVal.isEmpty { topicSet.insert(topicVal) }
          let entry = AFSMessageEntry(
            id: id,
            fromAgent: row["from_agent"]?.stringValue ?? "",
            toRaw: row["to_raw"]?.stringValue ?? "",
            broadcast: (row["broadcast"]?.intValue ?? 0) != 0,
            msgType: row["msg_type"]?.stringValue ?? "status",
            topic: topicVal,
            text: extractText(from: payloadRaw),
            timestamp: row["timestamp"]?.stringValue ?? "",
            scopeID: row["scope_id"]?.stringValue ?? "",
            project: ctx.name,
            replyTo: row["reply_to"]?.stringValue ?? "",
            acked: ackedIDs.contains(id)
          )
          if messagesByID[id] == nil || (!entry.project.isEmpty && messagesByID[id]?.project == "global") {
            messagesByID[id] = entry
          }
        }

        let sessRows = (try? BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: """
            SELECT host, session_id, scope_id, cwd, source, registered_at, extra_json
            FROM sessions
            ORDER BY registered_at DESC
            LIMIT ?
            """,
          bindings: [.int(Int64(sessionQueryLimit))]
        )) ?? []
        for row in sessRows {
          let host = row["host"]?.stringValue ?? ""
          let sessionID = row["session_id"]?.stringValue ?? ""
          guard !sessionID.isEmpty || !host.isEmpty else { continue }
          let extraRaw = row["extra_json"]?.stringValue ?? "{}"
          let extra = (extraRaw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] ?? [:]
          let regAt = row["registered_at"]?.stringValue ?? ""
          let lastSeen = (extra["last_seen_at"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? regAt
          let agent = (extra["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? host
          let entryID = "\(ctx.name):\(host):\(sessionID)"
          if sessionsByID[entryID] == nil {
            sessionsByID[entryID] = AFSSessionEntry(
              id: entryID,
              agent: agent,
              host: host,
              project: ctx.name,
              registeredAt: regAt,
              lastSeenAt: lastSeen
            )
          }
        }

        let subRows = (try? BaristaSQLite.queryReadOnly(
          path: dbPath,
          sql: """
            SELECT agent_name, topics_json, created_at, updated_at
            FROM subscriptions
            ORDER BY updated_at DESC
            LIMIT ?
            """,
          bindings: [.int(Int64(effectiveLimit))]
        )) ?? []
        for row in subRows {
          let agentName = row["agent_name"]?.stringValue ?? ""
          guard !agentName.isEmpty else { continue }
          let topicsRaw = row["topics_json"]?.stringValue ?? "[]"
          let decodedTopics: [String]
          if let data = topicsRaw.data(using: .utf8),
             let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String] {
            decodedTopics = arr.filter { !$0.isEmpty }
          } else {
            decodedTopics = []
          }
          for t in decodedTopics { topicSet.insert(t) }
          let updatedAt = (row["updated_at"]?.stringValue).flatMap { $0.isEmpty ? nil : $0 }
            ?? (row["created_at"]?.stringValue ?? "")
          subscriptions.append(AFSSubscriptionEntry(
            id: "\(ctx.name):\(agentName)",
            agent: agentName,
            topics: decodedTopics,
            project: ctx.name,
            updatedAt: updatedAt
          ))
        }
      }

      if !lowerQuery.isEmpty {
        let indexHits = queryContextIndexFTS(rootPath: ctx.rootPath, project: ctx.name, query: trimmedQuery, limit: 60)
        for hit in indexHits {
          if ftsDocsByPath[hit.path] == nil {
            ftsDocsByPath[hit.path] = hit
          }
        }
      }
    }

    contextSummaries.sort { lhs, rhs in
      if lhs.name == "global" && rhs.name != "global" { return true }
      if rhs.name == "global" && lhs.name != "global" { return false }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    var filteredMessages = messagesByID.values.sorted { $0.timestamp > $1.timestamp }
    var filteredSessions = sessionsByID.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    var filteredSubscriptions = subscriptions.sorted { $0.updatedAt > $1.updatedAt }
    var filteredTasks = tasks.sorted { $0.updatedAt > $1.updatedAt }

    if !lowerQuery.isEmpty {
      filteredMessages = filteredMessages.filter {
        $0.fromAgent.lowercased().contains(lowerQuery)
          || $0.toRaw.lowercased().contains(lowerQuery)
          || $0.topic.lowercased().contains(lowerQuery)
          || $0.msgType.lowercased().contains(lowerQuery)
          || $0.text.lowercased().contains(lowerQuery)
          || $0.project.lowercased().contains(lowerQuery)
      }
      filteredSessions = filteredSessions.filter {
        $0.agent.lowercased().contains(lowerQuery)
          || $0.host.lowercased().contains(lowerQuery)
          || $0.project.lowercased().contains(lowerQuery)
          || $0.id.lowercased().contains(lowerQuery)
      }
      filteredSubscriptions = filteredSubscriptions.filter { sub in
        sub.agent.lowercased().contains(lowerQuery)
          || sub.project.lowercased().contains(lowerQuery)
          || sub.topics.contains(where: { $0.lowercased().contains(lowerQuery) })
      }
      filteredTasks = filteredTasks.filter {
        $0.title.lowercased().contains(lowerQuery)
          || $0.status.lowercased().contains(lowerQuery)
          || $0.owner.lowercased().contains(lowerQuery)
          || $0.project.lowercased().contains(lowerQuery)
          || ($0.taskID?.lowercased().contains(lowerQuery) ?? false)
          || $0.id.lowercased().contains(lowerQuery)
      }
    }

    var finalDocs: [AFSDocumentEntry] = []
    if lowerQuery.isEmpty {
      for category in docCategories {
        let newest = rawDocCandidates
          .filter { $0.category == category }
          .sorted { $0.modifiedDate > $1.modifiedDate }
          .prefix(docCategoryCap)
        for cand in newest {
          finalDocs.append(materializeDocument(from: cand))
        }
      }
      finalDocs.sort { $0.modifiedAt > $1.modifiedAt }
    } else {
      var seenDocPaths: Set<String> = []
      var perCategoryCount: [String: Int] = [:]

      // FTS5 hits come first for boosted relevance
      let sortedFTS = ftsDocsByPath.values.sorted { $0.modifiedAt > $1.modifiedAt }
      for doc in sortedFTS {
        guard perCategoryCount[doc.category, default: 0] < docCategoryCap else { continue }
        seenDocPaths.insert(doc.path)
        perCategoryCount[doc.category, default: 0] += 1
        finalDocs.append(doc)
      }

      for category in docCategories {
        let sortedCands = rawDocCandidates
          .filter { $0.category == category && !seenDocPaths.contains($0.path) }
          .sorted { $0.modifiedDate > $1.modifiedDate }
        // Check metadata match across all candidates, plus snippet match on up to 200 newest
        var snippetInspected = 0
        for cand in sortedCands {
          guard perCategoryCount[category, default: 0] < docCategoryCap else { break }
          let pathHit = cand.filename.lowercased().contains(lowerQuery)
            || cand.path.lowercased().contains(lowerQuery)
            || cand.project.lowercased().contains(lowerQuery)
          if pathHit {
            let doc = materializeDocument(from: cand)
            seenDocPaths.insert(doc.path)
            perCategoryCount[category, default: 0] += 1
            finalDocs.append(doc)
          } else if snippetInspected < 200 {
            snippetInspected += 1
            let doc = materializeDocument(from: cand)
            if doc.title.lowercased().contains(lowerQuery)
              || doc.snippet.lowercased().contains(lowerQuery) {
              seenDocPaths.insert(doc.path)
              perCategoryCount[category, default: 0] += 1
              finalDocs.append(doc)
            }
          }
        }
      }
    }

    let sortedTopics = Array(topicSet.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.prefix(80))
    return AFSExplorerResponse(
      ok: true,
      generatedAt: isoNow(),
      scope: effectiveScope,
      contexts: contextSummaries,
      topics: sortedTopics,
      messages: Array(filteredMessages.prefix(effectiveLimit)),
      sessions: Array(filteredSessions.prefix(effectiveLimit)),
      subscriptions: Array(filteredSubscriptions.prefix(effectiveLimit)),
      documents: finalDocs,
      tasks: Array(filteredTasks.prefix(effectiveLimit))
    )
  }

  public func promoteToKnowledge(
    sourcePath: String,
    title: String? = nil,
    targetContextRoot: String? = nil
  ) throws -> AFSDocumentEntry {
    let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedSource.isEmpty else {
      throw BaristaAFSError.invalidRequest("source_path cannot be empty")
    }

    let expandedSource = (trimmedSource as NSString).expandingTildeInPath
    let resolvedSourceURL = URL(fileURLWithPath: expandedSource).resolvingSymlinksInPath().standardizedFileURL
    let resolvedSourcePath = resolvedSourceURL.path

    let discovered = discoverContextRoots()
    var allowedRoots: [String] = [
      URL(fileURLWithPath: config.home).resolvingSymlinksInPath().standardizedFileURL.path,
      URL(fileURLWithPath: config.baristaRoot).resolvingSymlinksInPath().standardizedFileURL.path,
    ]
    allowedRoots.append(contentsOf: discovered.map(\.resolvedRootPath))

    guard allowedRoots.contains(where: { isPath(resolvedSourcePath, inside: $0) }) else {
      throw BaristaAFSError.forbidden("Source path is outside allowed AFS context roots")
    }

    var isSourceDir: ObjCBool = false
    guard fm.fileExists(atPath: resolvedSourcePath, isDirectory: &isSourceDir), !isSourceDir.boolValue else {
      throw BaristaAFSError.notFound("Source file not found: \(sourcePath)")
    }

    let chosenRootPath: String
    if let explicitTarget = targetContextRoot?.trimmingCharacters(in: .whitespacesAndNewlines),
       !explicitTarget.isEmpty {
      let expandedTarget = (explicitTarget as NSString).expandingTildeInPath
      let targetURL = URL(fileURLWithPath: expandedTarget)
      var stdTarget = targetURL.standardizedFileURL.path
      var resolvedTarget = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
      guard allowedRoots.contains(where: { isPath(resolvedTarget, inside: $0) }) else {
        throw BaristaAFSError.forbidden("Target context root is outside allowed AFS roots")
      }
      let nestedContext = URL(fileURLWithPath: resolvedTarget).appendingPathComponent(".context").path
      if URL(fileURLWithPath: resolvedTarget).lastPathComponent != ".context",
         fm.fileExists(atPath: nestedContext) {
        stdTarget = URL(fileURLWithPath: stdTarget).appendingPathComponent(".context").standardizedFileURL.path
        resolvedTarget = URL(fileURLWithPath: nestedContext).resolvingSymlinksInPath().standardizedFileURL.path
      }
      chosenRootPath = discovered.first(where: { $0.resolvedRootPath == resolvedTarget })?.rootPath ?? stdTarget
    } else if let matchingCtx = discovered
      .filter({ isPath(resolvedSourcePath, inside: $0.resolvedRootPath) })
      .max(by: { $0.resolvedRootPath.count < $1.resolvedRootPath.count }) {
      chosenRootPath = matchingCtx.rootPath
    } else {
      chosenRootPath = URL(fileURLWithPath: config.home)
        .appendingPathComponent(".context", isDirectory: true)
        .standardizedFileURL
        .path
    }

    let knowledgeDir = URL(fileURLWithPath: chosenRootPath).appendingPathComponent("knowledge", isDirectory: true)
    try fm.createDirectory(at: knowledgeDir, withIntermediateDirectories: true)

    let rawData = try Data(contentsOf: resolvedSourceURL)
    let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveTitle = (cleanTitle?.isEmpty == false) ? cleanTitle! : nil

    let ext = resolvedSourceURL.pathExtension.isEmpty ? "md" : resolvedSourceURL.pathExtension
    let baseStem: String
    if let effectiveTitle {
      let slug = slugifyTitle(effectiveTitle)
      baseStem = slug.isEmpty ? resolvedSourceURL.deletingPathExtension().lastPathComponent : slug
    } else {
      baseStem = resolvedSourceURL.deletingPathExtension().lastPathComponent
    }

    var destURL = knowledgeDir.appendingPathComponent("\(baseStem).\(ext)")
    if fm.fileExists(atPath: destURL.path) {
      for idx in 1...999 {
        let candidate = knowledgeDir.appendingPathComponent("\(baseStem)-\(idx).\(ext)")
        if !fm.fileExists(atPath: candidate.path) {
          destURL = candidate
          break
        }
      }
    }

    var outputData = rawData
    if let effectiveTitle, ["md", "markdown"].contains(ext.lowercased()),
       let text = String(data: rawData, encoding: .utf8),
       !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# ") {
      outputData = Data("# \(effectiveTitle)\n\n\(text)".utf8)
    }

    try outputData.write(to: destURL, options: .atomic)
    onMutation?("afs_knowledge_promoted", destURL.path)

    let projectName = discovered.first(where: { $0.rootPath == chosenRootPath })?.name
      ?? inferContextName(forRootPath: chosenRootPath)
    let meta = extractDocTitleAndSnippet(from: destURL)
    return AFSDocumentEntry(
      id: destURL.path,
      title: effectiveTitle ?? meta.title,
      category: "knowledge",
      project: projectName,
      path: destURL.path,
      modifiedAt: isoNow(),
      sizeBytes: Int64(outputData.count),
      snippet: meta.snippet
    )
  }

  public func listMessages(project: String = "", limit: Int = 60) -> [AFSMessageEntry] {
    let dbs = discoverMessageDBs(projectFilter: project)
    var byID: [String: AFSMessageEntry] = [:]

    for item in dbs {
      let ackRows = (try? BaristaSQLite.queryReadOnly(
        path: item.dbPath,
        sql: "SELECT DISTINCT message_id FROM message_acks"
      )) ?? []
      let ackedIDs = Set(ackRows.compactMap { $0["message_id"]?.stringValue })

      let rows = (try? BaristaSQLite.queryReadOnly(
        path: item.dbPath,
        sql: """
          SELECT id, from_agent, to_raw, broadcast, msg_type, COALESCE(topic, '') AS topic,
                 payload_json, timestamp, COALESCE(scope_id, '') AS scope_id, COALESCE(reply_to, '') AS reply_to
          FROM messages
          ORDER BY timestamp DESC
          LIMIT ?
          """,
        bindings: [.int(Int64(max(1, limit)))]
      )) ?? []

      for row in rows {
        guard let id = row["id"]?.stringValue, !id.isEmpty else { continue }
        let payloadRaw = row["payload_json"]?.stringValue ?? ""
        let text = extractText(from: payloadRaw)
        let entry = AFSMessageEntry(
          id: id,
          fromAgent: row["from_agent"]?.stringValue ?? "",
          toRaw: row["to_raw"]?.stringValue ?? "",
          broadcast: (row["broadcast"]?.intValue ?? 0) != 0,
          msgType: row["msg_type"]?.stringValue ?? "status",
          topic: row["topic"]?.stringValue ?? "",
          text: text,
          timestamp: row["timestamp"]?.stringValue ?? "",
          scopeID: row["scope_id"]?.stringValue ?? "",
          project: item.projectName,
          replyTo: row["reply_to"]?.stringValue ?? "",
          acked: ackedIDs.contains(id)
        )
        if byID[id] == nil || (!entry.project.isEmpty && byID[id]?.project == "global") {
          byID[id] = entry
        }
      }
    }

    let sorted = byID.values.sorted { $0.timestamp > $1.timestamp }
    return Array(sorted.prefix(max(1, limit)))
  }

  public func targets(from messages: [AFSMessageEntry]) -> [String] {
    var list: [String] = ["all", "agy", "claude", "codex", "cursor", "local"]
    var seen = Set(list.map { $0.lowercased() })

    for db in discoverMessageDBs(projectFilter: "") {
      let rows = (try? BaristaSQLite.queryReadOnly(
        path: db.dbPath,
        sql: "SELECT DISTINCT host FROM sessions ORDER BY registered_at DESC LIMIT 20"
      )) ?? []
      for row in rows {
        if let host = row["host"]?.stringValue, !host.isEmpty, !seen.contains(host.lowercased()) {
          seen.insert(host.lowercased())
          list.append(host)
        }
      }
    }

    for msg in messages.prefix(25) {
      if !msg.fromAgent.isEmpty, !seen.contains(msg.fromAgent.lowercased()) {
        seen.insert(msg.fromAgent.lowercased())
        list.append(msg.fromAgent)
      }
    }
    return list
  }

  public func sendMessage(
    from: String = "scawful",
    to: String,
    text: String,
    msgType: String = "ask",
    topic: String = "",
    project: String = "",
    ring: Bool = false,
    replyTo: String = ""
  ) throws -> (message: AFSMessageEntry, detail: String, deliverySummary: String) {
    let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanText.isEmpty else {
      throw BaristaAFSError.invalidRequest("Message text cannot be empty")
    }
    let cleanTo = to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "all" : to.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanFrom = from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "scawful" : from.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanType = msgType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ask" : msgType.trimmingCharacters(in: .whitespacesAndNewlines)

    let resolvedProjectPath = resolveProjectPath(project)

    if let afsBin = config.afsBinary, fm.isExecutableFile(atPath: afsBin) {
      var args = [
        "messages", "send",
        "--from", cleanFrom,
        "--to", cleanTo,
        "--type", cleanType,
        "--text", cleanText,
        "--json",
      ]
      if !topic.isEmpty { args.append(contentsOf: ["--topic", topic]) }
      if !replyTo.isEmpty { args.append(contentsOf: ["--reply-to", replyTo]) }
      if ring { args.append("--ring") }
      if let projPath = resolvedProjectPath {
        args.append(contentsOf: ["--path", projPath])
      } else {
        args.append(contentsOf: ["--context-root", "\(config.home)/.context"])
      }

      let res = runCommand(afsBin, args: args, timeout: 6.0)
      if res.exitCode == 0 {
        let projectLabel = resolvedProjectPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "global"
        let decoded = decodeCLISendResult(
          stdout: res.stdout,
          fallbackFrom: cleanFrom,
          fallbackTo: cleanTo,
          fallbackType: cleanType,
          fallbackTopic: topic,
          fallbackText: cleanText,
          fallbackProject: projectLabel,
          fallbackReplyTo: replyTo,
          ringRequested: ring
        )
        onMutation?("afs_message", decoded.entry.id)
        return (decoded.entry, decoded.summary, decoded.summary)
      }
    }

    // Direct SQLite fallback (used when AFS CLI is unavailable or in isolated test sandboxes).
    let targetContextRoot: URL
    let projectLabel: String
    if let projPath = resolvedProjectPath, fm.fileExists(atPath: "\(projPath)/.context") {
      targetContextRoot = URL(fileURLWithPath: projPath).appendingPathComponent(".context", isDirectory: true)
      projectLabel = URL(fileURLWithPath: projPath).lastPathComponent
    } else {
      targetContextRoot = URL(fileURLWithPath: config.home).appendingPathComponent(".context", isDirectory: true)
      projectLabel = "global"
    }
    let dbURL = targetContextRoot.appendingPathComponent("hivemind/messages.sqlite3")
    try fm.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let db = try BaristaSQLite.openReadWrite(path: dbURL.path, create: true)
    try ensureMessagesSchema(db: db)

    let now = isoNow()
    let msgID = makeMessageID()
    let payloadData = try JSONSerialization.data(withJSONObject: ["text": cleanText], options: [.sortedKeys])
    let payloadJSON = String(decoding: payloadData, as: UTF8.self)
    let isBroadcast = cleanTo.lowercased() == "all" ? 1 : 0

    _ = try db.execute(
      """
      INSERT INTO messages (id, from_agent, from_norm, to_raw, broadcast, msg_type, topic, payload_json, timestamp, expires_at, scope_id, reply_to, revision)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, 'common', ?, 1)
      """,
      bindings: [
        .text(msgID),
        .text(cleanFrom),
        .text(cleanFrom.lowercased()),
        .text(cleanTo),
        .int(Int64(isBroadcast)),
        .text(cleanType),
        topic.isEmpty ? .null : .text(topic),
        .text(payloadJSON),
        .text(now),
        replyTo.isEmpty ? .null : .text(replyTo),
      ]
    )

    for rawRecipient in cleanTo.split(whereSeparator: { $0 == "," || $0 == "/" }) {
      let token = String(rawRecipient).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !token.isEmpty else { continue }
      _ = try? db.execute(
        "INSERT OR IGNORE INTO message_recipients (message_id, token, family) VALUES (?, ?, ?)",
        bindings: [.text(msgID), .text(token), .text(token.split(separator: "-").first.map(String.init) ?? token)]
      )
    }

    let entry = AFSMessageEntry(
      id: msgID,
      fromAgent: cleanFrom,
      toRaw: cleanTo,
      broadcast: isBroadcast == 1,
      msgType: cleanType,
      topic: topic,
      text: cleanText,
      timestamp: now,
      scopeID: "common",
      project: projectLabel,
      replyTo: replyTo,
      acked: false
    )
    onMutation?("afs_message", msgID)
    return (entry, "Saved to AFS hivemind", "Saved to AFS hivemind")
  }

  public func ackMessage(id: String, by: String = "scawful", status: String = "done", project: String = "") throws {
    let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanID.isEmpty else {
      throw BaristaAFSError.invalidRequest("Message id cannot be empty")
    }
    let cleanStatus = status.isEmpty ? "done" : status
    let cleanBy = by.isEmpty ? "scawful" : by

    let resolvedProjectPath = resolveProjectPath(project)

    if let afsBin = config.afsBinary, fm.isExecutableFile(atPath: afsBin) {
      var args = ["messages", "ack", cleanID, "--by", cleanBy, "--status", cleanStatus, "--json"]
      if let projPath = resolvedProjectPath {
        args.append(contentsOf: ["--path", projPath])
      } else {
        args.append(contentsOf: ["--context-root", "\(config.home)/.context"])
      }
      let res = runCommand(afsBin, args: args, timeout: 4.0)
      if res.exitCode == 0 {
        onMutation?("afs_message", cleanID)
        return
      }
    }

    let now = isoNow()
    var ackedAny = false
    for dbItem in discoverMessageDBs(projectFilter: project) {
      let found = (try? BaristaSQLite.queryReadOnly(
        path: dbItem.dbPath,
        sql: "SELECT 1 AS hit FROM messages WHERE id = ? LIMIT 1",
        bindings: [.text(cleanID)]
      )) ?? []
      guard !found.isEmpty, let rw = try? BaristaSQLite.openReadWrite(path: dbItem.dbPath) else { continue }
      _ = try? rw.execute(
        "INSERT INTO message_acks (message_id, by_norm, status, note, at) VALUES (?, ?, ?, '', ?)",
        bindings: [.text(cleanID), .text(cleanBy.lowercased()), .text(cleanStatus), .text(now)]
      )
      ackedAny = true
    }

    if !ackedAny {
      throw BaristaAFSError.notFound("AFS message not found: \(cleanID)")
    }
    onMutation?("afs_message", cleanID)
  }

  public func readSessionTranscript(path rawPath: String, app: String = "", lines limit: Int = 80) throws -> SessionTailResponse {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw BaristaAFSError.invalidRequest("path cannot be empty")
    }
    let resolved = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).resolvingSymlinksInPath()
    let resolvedPath = resolved.path

    let allowedPrefixes = [
      URL(fileURLWithPath: "\(config.home)/.gemini/antigravity").resolvingSymlinksInPath().path,
      URL(fileURLWithPath: "\(config.home)/.claude").resolvingSymlinksInPath().path,
      URL(fileURLWithPath: "\(config.home)/.codex").resolvingSymlinksInPath().path,
      URL(fileURLWithPath: "\(config.home)/.cursor").resolvingSymlinksInPath().path,
      URL(fileURLWithPath: "\(config.home)/.local/state/barista").resolvingSymlinksInPath().path,
    ]
    guard allowedPrefixes.contains(where: { resolvedPath == $0 || resolvedPath.hasPrefix($0 + "/") }) else {
      throw BaristaAFSError.forbidden("Session path outside allowed agent transcript roots")
    }
    guard fm.fileExists(atPath: resolvedPath) else {
      throw BaristaAFSError.notFound("Transcript not found")
    }

    if resolved.pathExtension == "sqlite" || resolved.pathExtension == "vscdb" {
      return SessionTailResponse(
        ok: true,
        title: resolved.lastPathComponent,
        app: app,
        status: "idle",
        lines: [SessionTranscriptLine(id: "db", role: "system", text: "SQLite session store (\(resolved.lastPathComponent)). Steer via AFS or launch a direct run below.", time: "", model: "")],
        rawOutput: ""
      )
    }

    let rawTail = readTailText(fileURL: resolved, maxBytes: 262_144)
    let rawLines = rawTail.components(separatedBy: .newlines).filter { !$0.isEmpty }
    let detectedApp = detectTranscriptApp(appHint: app, path: resolvedPath)

    var turns: [SessionTranscriptLine] = []
    var sessionStatus = "idle"
    var sessionTitle = resolved.deletingPathExtension().lastPathComponent

    for (idx, line) in rawLines.enumerated() {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }

      switch detectedApp {
      case "agy":
        let type = (obj["type"] as? String) ?? ""
        let time = (obj["created_at"] as? String) ?? ""
        let model = (obj["model"] as? String) ?? ""
        let status = (obj["status"] as? String) ?? ""
        if type == "USER_INPUT" {
          let text = cleanTranscriptBody((obj["content"] as? String) ?? "")
          if !text.isEmpty {
            if sessionTitle == "transcript" {
              sessionTitle = String(text.prefix(48))
            }
            turns.append(SessionTranscriptLine(id: "agy-\(idx)", role: "user", text: text, time: time, model: model))
          }
        } else if type == "PLANNER_RESPONSE" {
          if status == "RUNNING" { sessionStatus = "working" }
          let content = cleanTranscriptBody((obj["content"] as? String) ?? "")
          if !content.isEmpty {
            turns.append(SessionTranscriptLine(id: "agy-\(idx)", role: "assistant", text: content, time: time, model: model))
          } else if let toolCalls = obj["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
            let names = toolCalls.compactMap { ($0["name"] as? String) ?? ($0["tool_name"] as? String) }.joined(separator: ", ")
            turns.append(SessionTranscriptLine(id: "agy-tool-\(idx)", role: "tool", text: "Tools: \(names.isEmpty ? "\(toolCalls.count) call(s)" : names)", time: time, model: model))
          }
        }

      case "claude":
        let ts = (obj["timestamp"] as? String) ?? ""
        // Only conversation entries: Claude Code also writes `api-request-blob` copies
        // (including the system prompt) and meta lines that the user never typed.
        let entryType = (obj["type"] as? String) ?? ""
        if entryType == "user" || entryType == "assistant",
           (obj["isMeta"] as? Bool) != true,
           let msg = obj["message"] as? [String: Any],
           let role = msg["role"] as? String, role == "user" || role == "assistant" {
          let model = (msg["model"] as? String) ?? ""
          let body = extractClaudeMessageContent(msg["content"])
          if !body.isEmpty {
            turns.append(SessionTranscriptLine(id: "cl-\(idx)", role: role == "user" ? "user" : "assistant", text: body, time: ts, model: model))
          }
        }

      case "codex":
        let ts = (obj["timestamp"] as? String) ?? ""
        if let payload = obj["payload"] as? [String: Any],
           (obj["type"] as? String) == "event_msg" {
          let evType = (payload["type"] as? String) ?? ""
          switch evType {
          case "user_message":
            if let text = payload["message"] as? String, !text.isEmpty {
              turns.append(SessionTranscriptLine(id: "cx-\(idx)", role: "user", text: text, time: ts, model: ""))
            }
          case "agent_message":
            if let text = payload["message"] as? String, !text.isEmpty {
              turns.append(SessionTranscriptLine(id: "cx-\(idx)", role: "assistant", text: text, time: ts, model: ""))
            }
          case "request_user_input", "request_user_input_async":
            sessionStatus = "waiting"
            turns.append(SessionTranscriptLine(id: "cx-\(idx)", role: "system", text: "Waiting for user input", time: ts, model: ""))
          case "task_started":
            sessionStatus = "working"
          case "task_complete":
            sessionStatus = "idle"
          default:
            break
          }
        }

      default:
        break
      }
    }

    let clipped = Array(turns.suffix(max(1, limit)))
    let formattedRaw = clipped.map { "[\($0.role.uppercased())] \($0.text)" }.joined(separator: "\n\n")
    return SessionTailResponse(
      ok: true,
      title: sessionTitle,
      app: detectedApp,
      status: sessionStatus,
      lines: clipped,
      rawOutput: formattedRaw.isEmpty ? rawLines.suffix(25).joined(separator: "\n") : formattedRaw
    )
  }

  // MARK: - Helpers

  private struct DiscoveredContext {
    var id: String
    var name: String
    var rootPath: String
    var resolvedRootPath: String
    var projectPath: String
  }

  private struct RawDocCandidate {
    var path: String
    var filename: String
    var category: String
    var project: String
    var modifiedDate: Date
    var sizeBytes: Int64
  }

  private func resolveProjectPath(_ project: String) -> String? {
    let trimmed = project.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.lowercased() != "global" else { return nil }
    if trimmed.hasPrefix("/"), fm.fileExists(atPath: trimmed) {
      return trimmed
    }
    let lower = trimmed.lowercased()
    for ctx in discoverContextRoots() {
      if (ctx.name.lowercased() == lower || ctx.id.lowercased() == lower), !ctx.projectPath.isEmpty {
        return ctx.projectPath
      }
    }
    if let match = dispatcher.listProjects().first(where: { $0.name.lowercased() == lower }) {
      return match.path
    }
    return nil
  }

  private func discoverMessageDBs(projectFilter: String) -> [(dbPath: String, projectName: String, projectPath: String)] {
    let filter = projectFilter.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowerFilter = filter.lowercased()
    var out: [(String, String, String)] = []
    var seen: Set<String> = []

    for ctx in discoverContextRoots() {
      if !filter.isEmpty {
        let matches = ctx.name.lowercased() == lowerFilter
          || ctx.id.lowercased() == lowerFilter
          || ctx.projectPath == filter
          || ctx.rootPath == filter
        if !matches { continue }
      }
      let dbPath = URL(fileURLWithPath: ctx.rootPath).appendingPathComponent("hivemind/messages.sqlite3").path
      let resolved = URL(fileURLWithPath: dbPath).resolvingSymlinksInPath().standardizedFileURL.path
      guard !seen.contains(resolved), fm.fileExists(atPath: resolved) else { continue }
      seen.insert(resolved)
      out.append((resolved, ctx.name, ctx.projectPath))
    }

    return out
  }

  private func discoverContextRoots() -> [DiscoveredContext] {
    var out: [DiscoveredContext] = []
    var seenResolved: Set<String> = []
    var usedIDs: Set<String> = []

    let globalStd = URL(fileURLWithPath: "\(config.home)/.context").standardizedFileURL.path
    let globalResolved = URL(fileURLWithPath: globalStd).resolvingSymlinksInPath().standardizedFileURL.path

    func add(rootContext: String, preferredName: String? = nil, projectPath: String? = nil) {
      let expanded = (rootContext as NSString).expandingTildeInPath
      let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
      let resolvedPath = URL(fileURLWithPath: stdPath).resolvingSymlinksInPath().standardizedFileURL.path
      guard !seenResolved.contains(resolvedPath) else { return }
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: resolvedPath, isDirectory: &isDir), isDir.boolValue else { return }
      seenResolved.insert(resolvedPath)

      let name: String
      if resolvedPath == globalResolved || stdPath == globalStd {
        name = "global"
      } else if let preferredName, !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        name = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
      } else {
        name = inferContextName(forRootPath: stdPath)
      }

      let inferredProjectPath: String
      if let projectPath {
        inferredProjectPath = projectPath
      } else if name == "global" {
        inferredProjectPath = ""
      } else if URL(fileURLWithPath: stdPath).lastPathComponent == ".context" {
        inferredProjectPath = URL(fileURLWithPath: stdPath).deletingLastPathComponent().path
      } else {
        inferredProjectPath = ""
      }

      var candidateID = name
      var suffix = 2
      while usedIDs.contains(candidateID.lowercased()) {
        candidateID = "\(name)-\(suffix)"
        suffix += 1
      }
      usedIDs.insert(candidateID.lowercased())

      out.append(DiscoveredContext(
        id: candidateID,
        name: name,
        rootPath: stdPath,
        resolvedRootPath: resolvedPath,
        projectPath: inferredProjectPath
      ))
    }

    if let overrides = config.contextRootsOverride, !overrides.isEmpty {
      for raw in overrides {
        add(rootContext: raw)
      }
      return out
    }

    add(rootContext: "\(config.home)/.context", preferredName: "global", projectPath: "")
    add(rootContext: "\(config.home)/src/lab/.context", preferredName: "lab", projectPath: "\(config.home)/src/lab")
    add(rootContext: "\(config.baristaRoot)/.context", projectPath: config.baristaRoot)

    for proj in dispatcher.listProjects() {
      add(rootContext: "\(proj.path)/.context", preferredName: proj.name, projectPath: proj.path)
    }

    let skippedDirNames: Set<String> = [
      ".git", "node_modules", ".build", "DerivedData", "__pycache__",
      ".venv", "agy-sdk-venv", "archived", "legacy", "quarantine",
    ]
    let scanBases = [
      "\(config.home)/src/hobby",
      "\(config.home)/src/lab",
      "\(config.home)/src/runtime",
    ]

    for base in scanBases {
      let baseURL = URL(fileURLWithPath: base)
      var isBaseDir: ObjCBool = false
      guard fm.fileExists(atPath: baseURL.path, isDirectory: &isBaseDir), isBaseDir.boolValue else { continue }
      add(
        rootContext: baseURL.appendingPathComponent(".context").path,
        preferredName: baseURL.lastPathComponent,
        projectPath: baseURL.path
      )

      guard let level1 = try? fm.contentsOfDirectory(
        at: baseURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      ) else { continue }

      for child in level1 {
        let childName = child.lastPathComponent
        if childName.hasPrefix(".") || childName.hasPrefix("_worktree") || skippedDirNames.contains(childName) {
          continue
        }
        let childVals = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard childVals?.isDirectory == true, childVals?.isSymbolicLink != true else { continue }

        add(
          rootContext: child.appendingPathComponent(".context").path,
          preferredName: childName,
          projectPath: child.path
        )

        guard let level2 = try? fm.contentsOfDirectory(
          at: child,
          includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
          options: [.skipsHiddenFiles]
        ) else { continue }

        for grandChild in level2 {
          let gcName = grandChild.lastPathComponent
          if gcName.hasPrefix(".") || gcName.hasPrefix("_worktree") || skippedDirNames.contains(gcName) {
            continue
          }
          let gcVals = try? grandChild.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
          guard gcVals?.isDirectory == true, gcVals?.isSymbolicLink != true else { continue }
          add(
            rootContext: grandChild.appendingPathComponent(".context").path,
            preferredName: gcName,
            projectPath: grandChild.path
          )
        }
      }
    }

    return out
  }

  private func scanDocumentCandidates(rootPath: String, project: String) -> [RawDocCandidate] {
    let rootURL = URL(fileURLWithPath: rootPath)
    let allowedExts: Set<String> = [
      "md", "markdown", "txt", "org", "json", "jsonl", "yaml", "yml", "toml", "mmd", "rst", "log",
    ]
    let skipFiles: Set<String> = [
      ".keep", ".ds_store", "embedding_index.json", "knowledge_graph.json",
      "metadata.json", "councils.json", "pending.json",
    ]
    let skipSubdirs: Set<String> = [
      "embeddings", "payloads", "disassembly", "gigaleak_ref", "roms", "skills",
      "agent_runs", "rollback", "afs_repo_review_artifacts", ".git", "node_modules", "__pycache__",
    ]

    var results: [RawDocCandidate] = []
    var seenResolved: Set<String> = []

    func collect(dirURL: URL, category: String, maxDepth: Int, excludingTopDirs: Set<String> = []) {
      var isDir: ObjCBool = false
      guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else { return }

      var stack: [(url: URL, depth: Int)] = [(dirURL, 0)]
      while !stack.isEmpty {
        let current = stack.removeLast()
        guard let children = try? fm.contentsOfDirectory(
          at: current.url,
          includingPropertiesForKeys: [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
          ],
          options: [.skipsHiddenFiles]
        ) else { continue }

        for item in children {
          let name = item.lastPathComponent
          let lowerName = name.lowercased()
          if lowerName.hasPrefix(".") || lowerName.hasSuffix(".lock") { continue }

          let vals = try? item.resourceValues(forKeys: [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
          ])

          if vals?.isDirectory == true {
            guard current.depth < maxDepth, vals?.isSymbolicLink != true else { continue }
            if skipSubdirs.contains(lowerName) { continue }
            if current.depth == 0 && excludingTopDirs.contains(lowerName) { continue }
            stack.append((item, current.depth + 1))
            continue
          }

          guard vals?.isRegularFile == true else { continue }
          if skipFiles.contains(lowerName) { continue }
          let ext = item.pathExtension.lowercased()
          guard allowedExts.contains(ext) else { continue }

          let resolvedFile = item.resolvingSymlinksInPath().standardizedFileURL.path
          guard !seenResolved.contains(resolvedFile) else { continue }
          seenResolved.insert(resolvedFile)

          let mod = vals?.contentModificationDate ?? Date.distantPast
          let size = Int64(vals?.fileSize ?? 0)
          results.append(RawDocCandidate(
            path: item.standardizedFileURL.path,
            filename: name,
            category: category,
            project: project,
            modifiedDate: mod,
            sizeBytes: size
          ))
        }
      }
    }

    collect(dirURL: rootURL.appendingPathComponent("knowledge"), category: "knowledge", maxDepth: 2)
    collect(dirURL: rootURL.appendingPathComponent("memory"), category: "memory", maxDepth: 2)
    collect(
      dirURL: rootURL.appendingPathComponent("scratchpad"),
      category: "scratchpad",
      maxDepth: 2,
      excludingTopDirs: ["handoffs", "proposals"]
    )
    collect(dirURL: rootURL.appendingPathComponent("handoffs"), category: "handoffs", maxDepth: 2)
    collect(dirURL: rootURL.appendingPathComponent("scratchpad/handoffs"), category: "handoffs", maxDepth: 2)
    collect(dirURL: rootURL.appendingPathComponent("proposals"), category: "proposals", maxDepth: 2)
    collect(dirURL: rootURL.appendingPathComponent("hivemind/proposals"), category: "proposals", maxDepth: 2)
    collect(dirURL: rootURL.appendingPathComponent("scratchpad/proposals"), category: "proposals", maxDepth: 2)

    // Also include weekly hivemind/proposals-*.json files directly inside hivemind/
    let hivemindDir = rootURL.appendingPathComponent("hivemind")
    if let hivemindFiles = try? fm.contentsOfDirectory(
      at: hivemindDir,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) {
      for item in hivemindFiles {
        let lowerName = item.lastPathComponent.lowercased()
        guard lowerName.hasPrefix("proposals"), item.pathExtension.lowercased() == "json" else { continue }
        let vals = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard vals?.isRegularFile == true else { continue }
        let resolvedFile = item.resolvingSymlinksInPath().standardizedFileURL.path
        guard !seenResolved.contains(resolvedFile) else { continue }
        seenResolved.insert(resolvedFile)
        results.append(RawDocCandidate(
          path: item.standardizedFileURL.path,
          filename: item.lastPathComponent,
          category: "proposals",
          project: project,
          modifiedDate: vals?.contentModificationDate ?? Date.distantPast,
          sizeBytes: Int64(vals?.fileSize ?? 0)
        ))
      }
    }

    return results
  }

  private func scanTaskEntries(rootPath: String, project: String) -> [AFSTaskEntry] {
    let itemsDir = URL(fileURLWithPath: rootPath).appendingPathComponent("items")
    guard let children = try? fm.contentsOfDirectory(
      at: itemsDir,
      includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      return []
    }

    var tasks: [AFSTaskEntry] = []
    for fileURL in children {
      let name = fileURL.lastPathComponent
      guard name.hasPrefix("task-"), fileURL.pathExtension.lowercased() == "json" else { continue }
      let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
      guard vals?.isRegularFile == true else { continue }

      let fallbackID = String(fileURL.deletingPathExtension().lastPathComponent.dropFirst("task-".count))
      let modISO = Self.isoFormatter.string(from: vals?.contentModificationDate ?? Date.distantPast)

      guard let data = try? Data(contentsOf: fileURL),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { continue }

      let rawTaskID = firstNonEmptyString(obj, keys: ["id"]) ?? fallbackID
      let title = firstNonEmptyString(obj, keys: ["title", "name"])
        ?? fileURL.deletingPathExtension().lastPathComponent
      let status = firstNonEmptyString(obj, keys: ["status"]) ?? "pending"
      let owner = firstNonEmptyString(obj, keys: ["owner", "assigned_to", "assignee", "created_by"]) ?? ""
      let priority = obj["priority"] as? Int
      let updatedAt = firstNonEmptyString(obj, keys: ["updated_at", "created_at"]) ?? modISO

      tasks.append(AFSTaskEntry(
        id: "\(project):\(rawTaskID)",
        taskID: rawTaskID,
        title: title,
        status: status,
        owner: owner,
        priority: priority,
        project: project,
        path: fileURL.standardizedFileURL.path,
        updatedAt: updatedAt
      ))
    }
    return tasks
  }

  private func queryContextIndexFTS(rootPath: String, project: String, query: String, limit: Int) -> [AFSDocumentEntry] {
    let dbPath = URL(fileURLWithPath: rootPath).appendingPathComponent("global/context_index.sqlite3").path
    guard fm.fileExists(atPath: dbPath), let ftsQuery = buildFTSQuery(from: query) else { return [] }

    let rows = (try? BaristaSQLite.queryReadOnly(
      path: dbPath,
      sql: """
        SELECT fi.mount_type, fi.relative_path, fi.absolute_path, fi.size_bytes, fi.modified_at,
               substr(COALESCE(fi.content_text, ''), 1, 240) AS snippet
        FROM file_index AS fi
        JOIN file_index_fts ON fi.id = file_index_fts.rowid
        WHERE file_index_fts MATCH ? AND fi.is_dir = 0
        ORDER BY bm25(file_index_fts)
        LIMIT ?
        """,
      bindings: [.text(ftsQuery), .int(Int64(max(1, limit)))]
    )) ?? []

    var out: [AFSDocumentEntry] = []
    for row in rows {
      let absPath = (row["absolute_path"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let relPath = row["relative_path"]?.stringValue ?? ""
      let mountType = (row["mount_type"]?.stringValue ?? "").lowercased()
      guard !absPath.isEmpty else { continue }

      let category: String
      let lowerRel = relPath.lowercased()
      let lowerAbs = absPath.lowercased()
      if lowerRel.contains("handoff") || lowerAbs.contains("/handoffs/") || mountType == "handoffs" {
        category = "handoffs"
      } else if lowerRel.contains("proposal") || lowerAbs.contains("/proposals/") || mountType == "proposals" {
        category = "proposals"
      } else if mountType == "knowledge" || mountType == "memory" || mountType == "scratchpad" {
        category = mountType
      } else if lowerAbs.contains("/knowledge/") {
        category = "knowledge"
      } else if lowerAbs.contains("/memory/") {
        category = "memory"
      } else if lowerAbs.contains("/scratchpad/") {
        category = "scratchpad"
      } else {
        continue
      }

      let url = URL(fileURLWithPath: absPath)
      let title = url.deletingPathExtension().lastPathComponent
      let rawSnippet = row["snippet"]?.stringValue ?? ""
      let snippet = normalizeSnippet(rawSnippet)
      out.append(AFSDocumentEntry(
        id: absPath,
        title: title,
        category: category,
        project: project,
        path: absPath,
        modifiedAt: row["modified_at"]?.stringValue ?? "",
        sizeBytes: row["size_bytes"]?.int64Value ?? 0,
        snippet: snippet
      ))
    }
    return out
  }

  private func buildFTSQuery(from rawQuery: String) -> String? {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
    let tokens = rawQuery
      .components(separatedBy: allowed.inverted)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !tokens.isEmpty else { return nil }
    return tokens.map { "\"\($0)\"" }.joined(separator: " ")
  }

  private func materializeDocument(from candidate: RawDocCandidate) -> AFSDocumentEntry {
    let fileURL = URL(fileURLWithPath: candidate.path)
    let meta = extractDocTitleAndSnippet(from: fileURL)
    return AFSDocumentEntry(
      id: candidate.path,
      title: meta.title,
      category: candidate.category,
      project: candidate.project,
      path: candidate.path,
      modifiedAt: Self.isoFormatter.string(from: candidate.modifiedDate),
      sizeBytes: candidate.sizeBytes,
      snippet: meta.snippet
    )
  }

  private func extractDocTitleAndSnippet(from fileURL: URL) -> (title: String, snippet: String) {
    let fallbackTitle = fileURL.deletingPathExtension().lastPathComponent
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
      return (fallbackTitle, "")
    }
    defer { try? handle.close() }
    let prefixData = (try? handle.read(upToCount: 4096)) ?? Data()
    guard !prefixData.isEmpty else {
      return (fallbackTitle, "")
    }

    if fileURL.pathExtension.lowercased() == "json" {
      if let obj = (try? JSONSerialization.jsonObject(with: prefixData)) as? [String: Any] {
        let title = firstNonEmptyString(obj, keys: ["title", "name"]) ?? fallbackTitle
        let body = firstNonEmptyString(obj, keys: ["summary", "text", "description", "next_action"])
          ?? String(decoding: prefixData, as: UTF8.self)
        return (title, normalizeSnippet(body))
      }
    }

    let text = String(decoding: prefixData, as: UTF8.self)
    var resolvedTitle = fallbackTitle
    var bodyLines: [String] = []
    var inFrontmatter = false
    let lines = text.components(separatedBy: .newlines)

    for (idx, rawLine) in lines.enumerated() {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      if idx == 0 && trimmed == "---" {
        inFrontmatter = true
        continue
      }
      if inFrontmatter {
        if trimmed == "---" {
          inFrontmatter = false
          continue
        }
        if trimmed.lowercased().hasPrefix("title:") && resolvedTitle == fallbackTitle {
          let val = trimmed.dropFirst("title:".count).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
          if !val.isEmpty { resolvedTitle = val }
        }
        continue
      }

      if resolvedTitle == fallbackTitle {
        if trimmed.hasPrefix("# ") {
          let val = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
          if !val.isEmpty { resolvedTitle = val }
          continue
        }
        if trimmed.lowercased().hasPrefix("#+title:") {
          let val = trimmed.dropFirst("#+title:".count).trimmingCharacters(in: .whitespaces)
          if !val.isEmpty { resolvedTitle = val }
          continue
        }
      }
      if !trimmed.isEmpty {
        bodyLines.append(trimmed)
      }
    }

    let rawBody = bodyLines.isEmpty ? text : bodyLines.joined(separator: " ")
    return (resolvedTitle, normalizeSnippet(rawBody))
  }

  private func normalizeSnippet(_ raw: String) -> String {
    let collapsed = raw
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if collapsed.count <= 240 {
      return collapsed
    }
    return String(collapsed.prefix(237)) + "..."
  }

  private func firstNonEmptyString(_ dict: [String: Any], keys: [String]) -> String? {
    for key in keys {
      if let value = dict[key] as? String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
      }
    }
    return nil
  }

  private func scalarIntQuery(path: String, sql: String) -> Int? {
    guard let rows = try? BaristaSQLite.queryReadOnly(path: path, sql: sql),
          let first = rows.first,
          let val = first.values.first?.intValue
    else { return nil }
    return val
  }

  private func inferContextName(forRootPath rootPath: String) -> String {
    let url = URL(fileURLWithPath: rootPath)
    let last = url.lastPathComponent
    if last == ".context" {
      let parent = url.deletingLastPathComponent().lastPathComponent
      return parent.isEmpty ? "global" : parent
    }
    return last.isEmpty ? "context" : last
  }

  private func slugifyTitle(_ raw: String) -> String {
    let lower = raw.lowercased()
    var out = ""
    var lastHyphen = false
    for scalar in lower.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) {
        out.unicodeScalars.append(scalar)
        lastHyphen = false
      } else if !lastHyphen && !out.isEmpty {
        out.append("-")
        lastHyphen = true
      }
    }
    return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
  }

  private func isPath(_ candidate: String, inside root: String) -> Bool {
    if candidate == root { return true }
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return candidate.hasPrefix(prefix)
  }

  private func ensureMessagesSchema(db: BaristaSQLite) throws {
    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY,
        from_agent TEXT NOT NULL,
        from_norm TEXT NOT NULL,
        to_raw TEXT,
        broadcast INTEGER NOT NULL DEFAULT 0,
        msg_type TEXT NOT NULL,
        topic TEXT,
        payload_json TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        expires_at TEXT,
        scope_id TEXT NOT NULL DEFAULT '',
        reply_to TEXT,
        revision INTEGER NOT NULL DEFAULT 1
      )
      """)
    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS message_recipients (
        message_id TEXT NOT NULL,
        token TEXT NOT NULL,
        family TEXT NOT NULL,
        PRIMARY KEY (message_id, token)
      )
      """)
    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS message_acks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        message_id TEXT NOT NULL,
        by_norm TEXT NOT NULL,
        status TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        at TEXT NOT NULL
      )
      """)
    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS subscriptions (
        agent_name TEXT PRIMARY KEY,
        topics_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        ttl_hours INTEGER
      )
      """)
    _ = try db.execute("""
      CREATE TABLE IF NOT EXISTS sessions (
        host TEXT NOT NULL,
        session_id TEXT NOT NULL,
        scope_id TEXT NOT NULL DEFAULT '',
        cwd TEXT NOT NULL DEFAULT '',
        source TEXT NOT NULL DEFAULT '',
        registered_at TEXT NOT NULL,
        extra_json TEXT NOT NULL DEFAULT '{}',
        PRIMARY KEY (host, session_id)
      )
      """)
  }

  private func extractText(from rawPayload: String) -> String {
    guard let data = rawPayload.data(using: .utf8),
          let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return rawPayload }
    for key in ["text", "message", "summary", "body", "note"] {
      if let s = obj[key] as? String, !s.isEmpty {
        return s
      }
    }
    return rawPayload
  }

  private func decodeCLISendResult(
    stdout: String,
    fallbackFrom: String,
    fallbackTo: String,
    fallbackType: String,
    fallbackTopic: String,
    fallbackText: String,
    fallbackProject: String,
    fallbackReplyTo: String,
    ringRequested: Bool
  ) -> (entry: AFSMessageEntry, summary: String) {
    if let data = stdout.data(using: .utf8),
       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
      let msgObj = (obj["message"] as? [String: Any]) ?? obj
      let id = (msgObj["id"] as? String) ?? makeMessageID()
      let ts = (msgObj["timestamp"] as? String) ?? isoNow()
      let entry = AFSMessageEntry(
        id: id,
        fromAgent: (msgObj["from_agent"] as? String) ?? fallbackFrom,
        toRaw: (msgObj["to_raw"] as? String) ?? fallbackTo,
        broadcast: ((msgObj["broadcast"] as? Bool) ?? (fallbackTo.lowercased() == "all")),
        msgType: (msgObj["msg_type"] as? String) ?? fallbackType,
        topic: (msgObj["topic"] as? String) ?? fallbackTopic,
        text: fallbackText,
        timestamp: ts,
        scopeID: (msgObj["scope_id"] as? String) ?? "common",
        project: fallbackProject,
        replyTo: (msgObj["reply_to"] as? String) ?? fallbackReplyTo,
        acked: false
      )
      let summary = summarizeDelivery(obj: obj, ringRequested: ringRequested)
      return (entry, summary)
    }
    let fallbackEntry = AFSMessageEntry(
      id: makeMessageID(),
      fromAgent: fallbackFrom,
      toRaw: fallbackTo,
      broadcast: fallbackTo.lowercased() == "all",
      msgType: fallbackType,
      topic: fallbackTopic,
      text: fallbackText,
      timestamp: isoNow(),
      scopeID: "common",
      project: fallbackProject,
      replyTo: fallbackReplyTo,
      acked: false
    )
    return (fallbackEntry, "Saved to AFS")
  }

  private func summarizeDelivery(obj: [String: Any], ringRequested: Bool) -> String {
    guard ringRequested else { return "Saved to AFS" }
    var notes: [String] = []
    if let rings = obj["rings"] as? [[String: Any]], !rings.isEmpty {
      for r in rings {
        let host = (r["host"] as? String) ?? "agent"
        let status = (r["status"] as? String) ?? ""
        let thread = (r["thread"] as? String) ?? ""
        switch status {
        case "rang":
          let short = thread.isEmpty ? "" : " (\(thread.prefix(8)))"
          notes.append(host == "agy" ? "Woke agy\(short)" : "Rang \(host)\(short)")
        case "queued_for_hook":
          let count = (r["live_sessions"] as? NSNumber)?.intValue ?? 0
          notes.append(count > 0 ? "Queued for \(host) hook (\(count))" : "Queued for \(host) hook")
        case "broadcast_queued":
          notes.append("Delivered via hooks & inbox across agents")
        case "failed":
          notes.append("\(host) ring failed")
        case "skipped":
          if let reason = r["reason"] as? String, !reason.isEmpty {
            notes.append("\(host): \(reason)")
          }
        default:
          break
        }
      }
    } else if let ring = obj["ring"] as? [String: Any] {
      let status = (ring["status"] as? String) ?? ""
      let host = (ring["host"] as? String) ?? "codex"
      let thread = (ring["thread"] as? String) ?? ""
      if status == "rang" {
        notes.append("Rang \(host)\(thread.isEmpty ? "" : " (\(thread.prefix(8)))")")
      } else if status == "broadcast_queued" {
        notes.append("Delivered via hooks & inbox across agents")
      } else if let reason = ring["reason"] as? String, !reason.isEmpty {
        notes.append(reason)
      }
    }
    return notes.isEmpty ? "Saved to AFS" : "Saved to AFS · " + notes.joined(separator: ", ")
  }

  private func detectTranscriptApp(appHint: String, path: String) -> String {
    let lower = appHint.lowercased()
    if ["agy", "claude", "codex", "cursor"].contains(lower) { return lower }
    if path.contains("/.gemini/antigravity/") { return "agy" }
    if path.contains("/.claude/") { return "claude" }
    if path.contains("/.codex/") { return "codex" }
    if path.contains("/.cursor/") { return "cursor" }
    return "other"
  }

  private func cleanTranscriptBody(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.contains("<USER_REQUEST>") {
      if let start = trimmed.range(of: "<USER_REQUEST>"),
         let end = trimmed.range(of: "</USER_REQUEST>", range: start.upperBound..<trimmed.endIndex) {
        return String(trimmed[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
    return String(trimmed.prefix(1500))
  }

  private func extractClaudeMessageContent(_ raw: Any?) -> String {
    if let text = raw as? String {
      return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let blocks = raw as? [[String: Any]] {
      var parts: [String] = []
      for b in blocks {
        let type = (b["type"] as? String) ?? ""
        if type == "text", let t = b["text"] as? String, !t.isEmpty {
          parts.append(t)
        } else if type == "tool_use", let name = b["name"] as? String {
          parts.append("[tool: \(name)]")
        }
      }
      return parts.joined(separator: "\n")
    }
    return ""
  }

  private func readTailText(fileURL: URL, maxBytes: Int) -> String {
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return "" }
    defer { try? handle.close() }
    guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
          let size = (attrs[.size] as? NSNumber)?.uint64Value
    else { return "" }
    let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
    try? handle.seek(toOffset: offset)
    let data = handle.readDataToEndOfFile()
    var text = String(decoding: data, as: UTF8.self)
    if offset > 0, let firstNL = text.firstIndex(of: "\n") {
      text = String(text[text.index(after: firstNL)...])
    }
    return text
  }

  private func runCommand(_ exe: String, args: [String], timeout: TimeInterval) -> (exitCode: Int32, stdout: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    let outPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = Pipe()
    do { try proc.run() } catch { return (-1, "") }
    let deadline = Date().addingTimeInterval(timeout)
    while proc.isRunning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    if proc.isRunning { proc.terminate() }
    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
  }

  private func makeMessageID() -> String {
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.timeZone = TimeZone(secondsFromGMT: 0)
    fmt.dateFormat = "yyyyMMdd'T'HHmmss"
    let suffix = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    return "\(fmt.string(from: Date()))-\(suffix)"
  }

  private func isoNow() -> String {
    Self.isoFormatter.string(from: Date())
  }

  private static let isoFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
}
