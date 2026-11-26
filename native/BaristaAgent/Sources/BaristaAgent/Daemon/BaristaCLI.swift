import BaristaCore
import Dispatch
import Foundation

enum BaristaCLI {
  private static var signalSources: [DispatchSourceSignal] = []

  static func serve(_ args: [String]) -> Int32 {
    var portOverride: UInt16?
    var localOnly = false
    var printURL = false
    var pairURI = false

    var i = 0
    while i < args.count {
      switch args[i] {
      case "--port":
        if i + 1 < args.count, let parsed = UInt16(args[i + 1]) {
          portOverride = parsed
          i += 1
        }
      case "--local-only":
        localOnly = true
      case "--print-url":
        printURL = true
      case "--pair-uri":
        pairURI = true
      default:
        break
      }
      i += 1
    }

    let cfg = BaristaServerConfig.fromEnvironment(portOverride: portOverride, localOnly: localOnly)

    if printURL {
      let host = cfg.magicDNS ?? cfg.tailscaleIP ?? cfg.hosts.first ?? "127.0.0.1"
      print("http://\(host):\(cfg.port)")
      return 0
    }

    if pairURI {
      let host = cfg.magicDNS ?? cfg.tailscaleIP ?? "127.0.0.1"
      print(BaristaPairing.makePairURI(host: host, ip: cfg.tailscaleIP ?? "", port: Int(cfg.port), token: cfg.token))
      return 0
    }

    let server = BaristaHTTPServer(config: cfg)
    do {
      try server.start()
    } catch {
      fputs("barista-agent serve error: \(error.localizedDescription)\n", stderr)
      return 1
    }

    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    for sig in [SIGINT, SIGTERM] {
      let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      src.setEventHandler {
        server.stop()
        exit(0)
      }
      src.resume()
      signalSources.append(src)
    }

    fputs("barista-agent serve listening on \(server.config.hosts.joined(separator: ", ")):\(server.boundPort)\n", stderr)
    dispatchMain()
  }

  static func hubJSON(_ args: [String]) -> Int32 {
    var noCache = false
    var limit = 25
    var i = 0
    while i < args.count {
      switch args[i] {
      case "--no-cache":
        noCache = true
      case "--limit":
        if i + 1 < args.count, let v = Int(args[i + 1]), v > 0 {
          limit = v
          i += 1
        }
      default:
        break
      }
      i += 1
    }

    let report = BaristaHubEngine().buildReport(limit: limit, forceRefresh: noCache)
    return printEncodable(report)
  }

  static func sessions(_ args: [String]) -> Int32 {
    let sub = args.first ?? "apply"
    let svc = BaristaSessions()
    switch sub {
    case "json":
      return printEncodable(svc.snapshot())
    case "apply":
      _ = svc.applyToSketchyBar()
      return 0
    case "badges":
      do {
        _ = try svc.writeBadges()
        return 0
      } catch {
        fputs("barista-agent sessions badges error: \(error.localizedDescription)\n", stderr)
        return 1
      }
    case "focus":
      guard args.count >= 2 else {
        fputs("usage: barista-agent sessions focus TARGET\n", stderr)
        return 2
      }
      return svc.focus(target: args[1]) ? 0 : 1
    default:
      fputs("usage: barista-agent sessions {apply|json|badges|focus TARGET}\n", stderr)
      return 2
    }
  }

  static func dispatch(_ args: [String]) -> Int32 {
    guard let sub = args.first else {
      fputs("usage: barista-agent dispatch {providers|projects|runs|dispatch|tail|reply|stop|handoff|approve|reject} ...\n", stderr)
      return 2
    }
    let rest = Array(args.dropFirst())
    let dispatcher = BaristaDispatcher()

    do {
      switch sub {
      case "providers":
        return printJSON(["ok": true, "providers": try encodeToAny(dispatcher.probeProviders())])

      case "projects":
        return printJSON(["ok": true, "projects": try encodeToAny(dispatcher.listProjects())])

      case "runs":
        let limit = parseIntFlag("--limit", in: rest) ?? 40
        let status = parseStringFlag("--status", in: rest)
        return printJSON(["ok": true, "runs": try encodeToAny(dispatcher.listRuns(limit: limit, statusFilter: status))])

      case "dispatch":
        let prompt = parseStringFlag("--prompt", in: rest) ?? ""
        let provider = parseStringFlag("--provider", in: rest)
        let cwd = parseStringFlag("--cwd", in: rest)
        let model = parseStringFlag("--model", in: rest)
        let mode = parseStringFlag("--mode", in: rest)
        let title = parseStringFlag("--title", in: rest)
        let dryRun = rest.contains("--dry-run")
        let files = parseVariadicFlag("--files", in: rest)
        let run = try dispatcher.dispatch(BaristaDispatchRequest(
          provider: provider,
          prompt: prompt,
          cwd: cwd,
          title: title,
          model: model,
          mode: mode,
          files: files,
          dryRun: dryRun
        ))
        return printJSON(["ok": true, "run": try encodeToAny(run)])

      case "tail":
        guard let runID = rest.first, !runID.hasPrefix("--") else {
          fputs("usage: barista-agent dispatch tail RUN_ID [--lines N]\n", stderr)
          return 2
        }
        let lines = parseIntFlag("--lines", in: rest) ?? 120
        guard let tail = dispatcher.tailRun(runID: runID, lines: lines) else {
          return printJSON(["ok": false, "error": "Run not found: \(runID)"], exitCode: 1)
        }
        return printJSON([
          "ok": true,
          "run_id": tail.run.runID,
          "status": tail.run.status,
          "source": "log",
          "output": tail.log,
        ])

      case "reply":
        guard let runID = rest.first, !runID.hasPrefix("--") else {
          fputs("usage: barista-agent dispatch reply RUN_ID --message TEXT\n", stderr)
          return 2
        }
        let msg = parseStringFlag("--message", in: rest) ?? ""
        let run = try dispatcher.replyRun(runID: runID, text: msg)
        return printJSON(["ok": true, "run": try encodeToAny(run)])

      case "stop":
        guard let runID = rest.first, !runID.hasPrefix("--") else {
          fputs("usage: barista-agent dispatch stop RUN_ID\n", stderr)
          return 2
        }
        let run = try dispatcher.stopRun(runID: runID)
        return printJSON(["ok": true, "run": try encodeToAny(run)])

      case "handoff":
        guard let runID = rest.first, !runID.hasPrefix("--") else {
          fputs("usage: barista-agent dispatch handoff RUN_ID --to PROVIDER [--note TEXT]\n", stderr)
          return 2
        }
        let to = parseStringFlag("--to", in: rest) ?? parseStringFlag("--provider", in: rest)
        let note = parseStringFlag("--note", in: rest)
        let run = try dispatcher.handoffRun(runID: runID, targetProvider: to, title: note)
        return printJSON(["ok": true, "run": try encodeToAny(run)])

      case "approve", "reject":
        guard let reqID = rest.first, !reqID.hasPrefix("--") else {
          fputs("usage: barista-agent dispatch \(sub) REQUEST_ID [--because TEXT]\n", stderr)
          return 2
        }
        let because = parseStringFlag("--because", in: rest) ?? parseStringFlag("--note", in: rest)
        let res = try dispatcher.decideApproval(requestID: reqID, decision: sub, note: because)
        return printJSON(["ok": true, "result": res])

      case "_finish":
        guard rest.count >= 2, let rc = Int(rest[1]) else {
          return 2
        }
        try dispatcher.finishRun(runID: rest[0], exitCode: rc)
        return 0

      default:
        fputs("unknown dispatch subcommand: \(sub)\n", stderr)
        return 2
      }
    } catch {
      return printJSON(["ok": false, "error": error.localizedDescription], exitCode: 1)
    }
  }

  private static func parseStringFlag(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
  }

  private static func parseIntFlag(_ flag: String, in args: [String]) -> Int? {
    parseStringFlag(flag, in: args).flatMap(Int.init)
  }

  private static func parseVariadicFlag(_ flag: String, in args: [String]) -> [String] {
    guard let idx = args.firstIndex(of: flag) else { return [] }
    var out: [String] = []
    var cursor = idx + 1
    while cursor < args.count && !args[cursor].hasPrefix("--") {
      out.append(args[cursor])
      cursor += 1
    }
    return out
  }

  private static func printEncodable<T: Encodable>(_ value: T) -> Int32 {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(value) else { return 1 }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0A]))
    return 0
  }

  private static func encodeToAny<T: Encodable>(_ value: T) throws -> Any {
    let data = try JSONEncoder().encode(value)
    return try JSONSerialization.jsonObject(with: data)
  }

  private static func printJSON(_ obj: [String: Any], exitCode: Int32 = 0) -> Int32 {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
      return 1
    }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0A]))
    return exitCode
  }
}
