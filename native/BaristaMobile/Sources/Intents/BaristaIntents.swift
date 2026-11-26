import AppIntents
import BaristaCore
import Foundation

enum IntentProviderOption: String, AppEnum {
  case auto
  case agySDK = "agy-sdk"
  case agy
  case claude
  case codex
  case cursor
  case local

  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Agent Provider")
  static var caseDisplayRepresentations: [IntentProviderOption: DisplayRepresentation] = [
    .auto: "Auto (Best Available)",
    .agySDK: "Gemini",
    .agy: "agy",
    .claude: "Claude",
    .codex: "Codex",
    .cursor: "Cursor",
    .local: "Local AI",
  ]
}

enum IntentDecisionOption: String, AppEnum {
  case approve
  case reject

  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Decision")
  static var caseDisplayRepresentations: [IntentDecisionOption: DisplayRepresentation] = [
    .approve: "Approve",
    .reject: "Reject",
  ]
}

struct DispatchAgentIntent: AppIntent {
  static var title: LocalizedStringResource = "Dispatch Agent on Mac"
  static var description = IntentDescription("Launch an AI coding run on your Mac via Barista Hub.")
  static var openAppWhenRun = false

  @Parameter(title: "Prompt")
  var prompt: String

  @Parameter(title: "Provider", default: .auto)
  var provider: IntentProviderOption

  @Parameter(title: "Project Folder (optional)")
  var cwd: String?

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let client = BaristaClient()
    let cfg = BaristaSharedStore.loadConfig()
    let workDir = (cwd?.isEmpty == false ? cwd! : cfg.defaultProject)
    let res = try await client.dispatch(
      provider: provider.rawValue,
      prompt: prompt,
      cwd: workDir,
      mode: "interactive"
    )
    let runID = res.run?.runID ?? "run"
    return .result(dialog: "Dispatched \(runID) using \(provider.rawValue).")
  }
}

struct CheckNeedsIntent: AppIntent {
  static var title: LocalizedStringResource = "Check Waiting Agents"
  static var description = IntentDescription("Check how many agents or AFS approvals are waiting on your Mac.")
  static var openAppWhenRun = false

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let client = BaristaClient()
    let snap = try await client.snapshot(force: false)
    let waiting = snap.report.agents.filter { !$0.needs.isEmpty || $0.status == "waiting" }
    let reviews = snap.report.review
    let total = waiting.count + reviews.count
    if total == 0 {
      return .result(dialog: "Nothing waiting on \(snap.hostname).")
    }
    let head = waiting.first?.displayTitle ?? reviews.first?.title ?? "Pending item"
    return .result(dialog: "\(total) waiting on \(snap.hostname), starting with \(head).")
  }
}

struct ApproveRequestIntent: AppIntent {
  static var title: LocalizedStringResource = "Decide AFS Approval"
  static var description = IntentDescription("Approve or reject a pending AFS approval request on your Mac.")
  static var openAppWhenRun = false

  @Parameter(title: "Request ID")
  var requestID: String

  @Parameter(title: "Decision", default: .approve)
  var decision: IntentDecisionOption

  @Parameter(title: "Reason")
  var because: String

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let client = BaristaClient()
    try await client.decideApproval(requestID: requestID, decision: decision.rawValue, because: because)
    return .result(dialog: "\(decision.rawValue.capitalized)d \(requestID).")
  }
}

struct ShowOnMacIntent: AppIntent {
  static var title: LocalizedStringResource = "Show Mac File in Hub"
  static var description = IntentDescription("Pin an existing Mac file into Shown to You in Barista Hub.")
  static var openAppWhenRun = false

  @Parameter(title: "Mac File Path")
  var path: String

  @Parameter(title: "Note", default: "")
  var note: String

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let client = BaristaClient()
    try await client.showOnMac(path: path, note: note, from: "Shortcuts")
    return .result(dialog: "Pinned \(URL(fileURLWithPath: path).lastPathComponent) in Mac Hub.")
  }
}

struct BaristaShortcutsProvider: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: DispatchAgentIntent(),
      phrases: [
        "Dispatch agent with \(.applicationName)",
        "Start a Mac agent in \(.applicationName)",
      ],
      shortTitle: "Dispatch Agent",
      systemImageName: "paperplane.fill"
    )
    AppShortcut(
      intent: CheckNeedsIntent(),
      phrases: [
        "Check waiting agents in \(.applicationName)",
        "What needs me on my Mac in \(.applicationName)",
      ],
      shortTitle: "Check Waiting Agents",
      systemImageName: "hand.raised.fill"
    )
  }
}
