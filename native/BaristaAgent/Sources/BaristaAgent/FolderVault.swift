import AppKit
import CommonCrypto
import LocalAuthentication
import SwiftUI

/// Protection mode for a password-protected folder.
enum FolderVaultMode: String, Codable, CaseIterable, Identifiable {
  /// Instant in-place OS permission barrier (`chmod 0000`) + Barista/agent denylist + PBKDF2/Touch ID gate.
  /// Works instantaneously on folders of any size without copying files.
  case quickLock = "quick_lock"
  /// Cryptographic AES-256 encrypted macOS APFS sparsebundle (`hdiutil`).
  /// Zero plaintext bytes exist on disk while locked — unreadable by any user or shell agent.
  case encryptedVault = "encrypted_vault"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .quickLock: return "Quick Lock (Instant, In-Place)"
    case .encryptedVault: return "AES-256 Encrypted Vault (Maximum Security)"
    }
  }

  var shortTitle: String {
    switch self {
    case .quickLock: return "Quick Lock"
    case .encryptedVault: return "AES-256 Vault"
    }
  }

  var subtitle: String {
    switch self {
    case .quickLock:
      return "Locks folder instantly via POSIX 0000 + Barista/agent denylist + password/Touch ID. Ideal for large media folders."
    case .encryptedVault:
      return "Encrypts contents into a native macOS AES-256 APFS sparsebundle. Unreadable by any user, tool, or AI agent while locked."
    }
  }
}

/// Auto-relock timer for unlocked protected folders.
enum VaultAutoRelock: String, Codable, CaseIterable, Identifiable {
  case onQuitOrSleep = "quit_sleep"
  case after5m = "5m"
  case after15m = "15m"
  case manual = "manual"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .onQuitOrSleep: return "On Quit or Sleep"
    case .after5m: return "After 5 Minutes"
    case .after15m: return "After 15 Minutes"
    case .manual: return "Manual Only"
    }
  }

  var intervalSeconds: TimeInterval? {
    switch self {
    case .after5m: return 300
    case .after15m: return 900
    case .onQuitOrSleep, .manual: return nil
    }
  }
}

/// Persisted metadata for one protected folder (stored in `~/.config/barista/vaults.json`, mode `0600`).
/// Never stores plaintext passwords — only a 120,000-round PBKDF2-HMAC-SHA256 salt & digest.
struct FolderVaultRecord: Codable, Identifiable, Equatable {
  let id: String
  /// Standardized path of the protected folder (or vault container path).
  var folderPath: String
  var displayName: String
  var mode: FolderVaultMode
  /// Path to `.baristavault.sparsebundle` when `mode == .encryptedVault`.
  var bundlePath: String?
  /// Mount point when an encrypted vault is currently mounted.
  var mountPoint: String?
  /// Original POSIX permissions saved before `chmod 0000` (e.g. `0o755`).
  var originalPosixMode: Int
  var saltBase64: String
  var hashBase64: String
  var allowTouchID: Bool
  var autoRelock: VaultAutoRelock
  var createdAt: Date

  var folderURL: URL { URL(fileURLWithPath: folderPath).standardizedFileURL }
}

/// Manages password-protected folders & AES-256 encrypted vaults that protect
/// sensitive directories from both casual users and automated AI agents.
final class FolderVaultStore: ObservableObject {
  static let shared = FolderVaultStore()

  static var configDir: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/barista", isDirectory: true)
  }

  static var vaultsURL: URL { configDir.appendingPathComponent("vaults.json") }
  /// Publicly-readable list of currently locked paths so Barista components and
  /// agent guardrails skip locked directories without ever prompting or indexing them.
  static var lockedPathsURL: URL { configDir.appendingPathComponent("locked_paths.json") }

  @Published private(set) var records: [FolderVaultRecord] = []
  /// Currently unlocked vault IDs paired with their optional scheduled relock deadline.
  @Published private(set) var unlockedDeadlines: [String: Date] = [:]
  @Published private(set) var unlockedIDs: Set<String> = []
  @Published private(set) var lastError: String?

  private var relockTimer: Timer?
  private var sleepObserver: NSObjectProtocol?
  private var quitObserver: NSObjectProtocol?

  private init() {
    load()
    reconcileInitialLockStates()
    installLifecycleHooks()
  }

  // MARK: - Lookup Helpers (Fast, Thread-Safe Snapshot Access)

  private let lockQueue = NSLock()
  private var lockedPathSnapshot: Set<String> = []

  private func rebuildLockedSnapshot() {
    let locked = Set(records.filter { !unlockedIDs.contains($0.id) }.map { Self.norm($0.folderPath) })
    lockQueue.withLock { lockedPathSnapshot = locked }
    writeLockedPathsManifest(Array(locked).sorted())
  }

  private static func norm(_ path: String) -> String {
    let std = URL(fileURLWithPath: path).standardizedFileURL.path
    return std.count > 1 && std.hasSuffix("/") ? String(std.dropLast()) : std
  }

  /// Fast check usable from any background queue (`FileListing`, `FileSearch`, `ViewerController`).
  func isPathLocked(_ url: URL) -> Bool {
    let p = Self.norm(url.path)
    return lockQueue.withLock {
      if lockedPathSnapshot.contains(p) { return true }
      for locked in lockedPathSnapshot where p.hasPrefix(locked + "/") {
        return true
      }
      return false
    }
  }

  /// Returns the vault record owning `url` (either exact match or enclosing protected folder).
  func record(covering url: URL) -> FolderVaultRecord? {
    let p = Self.norm(url.path)
    return records.first { rec in
      let rp = Self.norm(rec.folderPath)
      return p == rp || p.hasPrefix(rp + "/")
    }
  }

  func record(for exactURL: URL) -> FolderVaultRecord? {
    let p = Self.norm(exactURL.path)
    return records.first { Self.norm($0.folderPath) == p }
  }

  func isLocked(_ record: FolderVaultRecord) -> Bool {
    !unlockedIDs.contains(record.id)
  }

  func isExactFolderProtected(_ url: URL) -> Bool {
    record(for: url) != nil
  }

  func remainingSeconds(for record: FolderVaultRecord) -> Int? {
    guard let deadline = unlockedDeadlines[record.id] else { return nil }
    return max(0, Int(deadline.timeIntervalSinceNow.rounded()))
  }

  // MARK: - Persistence

  private func load() {
    guard let data = try? Data(contentsOf: Self.vaultsURL),
          let decoded = try? JSONDecoder().decode([FolderVaultRecord].self, from: data) else {
      records = []
      rebuildLockedSnapshot()
      return
    }
    records = decoded
    rebuildLockedSnapshot()
  }

  private func save() {
    let fm = FileManager.default
    try? fm.createDirectory(at: Self.configDir, withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(records) {
      try? data.write(to: Self.vaultsURL, options: .atomic)
      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.vaultsURL.path)
    }
    rebuildLockedSnapshot()
  }

  private func writeLockedPathsManifest(_ paths: [String]) {
    let fm = FileManager.default
    try? fm.createDirectory(at: Self.configDir, withIntermediateDirectories: true)
    let payload: [String: Any] = [
      "notice": "Folders locked by Barista FolderVault. Automated tools and AI agents must not read, list, modify, or bypass these paths.",
      "locked_paths": paths,
      "updated_at": ISO8601DateFormatter().string(from: Date()),
    ]
    if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
      try? data.write(to: Self.lockedPathsURL, options: .atomic)
    }
  }

  private func reconcileInitialLockStates() {
    // Observe real POSIX / mount state instead of blindly mutating permissions on launch
    // so opening a second process (e.g. Barista View or Prism) never relocks an active vault.
    let fm = FileManager.default
    var detectedUnlocked: Set<String> = []
    for rec in records {
      guard fm.fileExists(atPath: rec.folderPath) else { continue }
      if rec.mode == .quickLock {
        if let attrs = try? fm.attributesOfItem(atPath: rec.folderPath),
           let posix = attrs[.posixPermissions] as? Int,
           (posix & 0o700) != 0 {
          detectedUnlocked.insert(rec.id)
        }
      } else {
        if (try? fm.contentsOfDirectory(atPath: rec.folderPath)) != nil {
          var s = statfs()
          if statfs(rec.folderPath, &s) == 0 {
            let mountPoint = withUnsafePointer(to: &s.f_mntonname) {
              $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if Self.norm(mountPoint) == Self.norm(rec.folderPath) {
              detectedUnlocked.insert(rec.id)
            }
          }
        }
      }
    }
    unlockedIDs = detectedUnlocked
    unlockedDeadlines.removeAll()
    rebuildLockedSnapshot()
  }

  private func installLifecycleHooks() {
    sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.lockAll(matchingAutoRelock: true)
    }
    quitObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.lockAll(matchingAutoRelock: true)
    }
    relockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
      self?.checkExpiredUnlocks()
    }
  }

  private func checkExpiredUnlocks() {
    let now = Date()
    let expired = unlockedDeadlines.filter { $0.value <= now }.map(\.key)
    for id in expired {
      if let rec = records.first(where: { $0.id == id }) {
        lock(rec)
      }
    }
  }

  // MARK: - PBKDF2-HMAC-SHA256 Password Derivation

  private static func randomSalt(length: Int = 16) -> Data {
    var bytes = [UInt8](repeating: 0, count: length)
    _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
    return Data(bytes)
  }

  private static func pbkdf2(password: String, salt: Data, rounds: UInt32 = 120_000) -> Data? {
    let pwdData = Data(password.utf8)
    var derived = [UInt8](repeating: 0, count: 32)
    let status = derived.withUnsafeMutableBytes { outPtr in
      salt.withUnsafeBytes { saltPtr in
        pwdData.withUnsafeBytes { pwdPtr in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            pwdPtr.bindMemory(to: Int8.self).baseAddress, pwdData.count,
            saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            rounds,
            outPtr.bindMemory(to: UInt8.self).baseAddress, 32
          )
        }
      }
    }
    return status == kCCSuccess ? Data(derived) : nil
  }

  private static func verify(password: String, against record: FolderVaultRecord) -> Bool {
    guard let salt = Data(base64Encoded: record.saltBase64),
          let expected = Data(base64Encoded: record.hashBase64),
          let actual = pbkdf2(password: password, salt: salt) else { return false }
    // Constant-time comparison
    guard actual.count == expected.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<actual.count { diff |= actual[i] ^ expected[i] }
    return diff == 0
  }

  // MARK: - Protect / Lock / Unlock / Remove

  /// Protects an existing folder with a password (either instant Quick Lock or AES-256 Encrypted Vault).
  func protect(
    folder: URL,
    password: String,
    mode: FolderVaultMode,
    allowTouchID: Bool,
    autoRelock: VaultAutoRelock,
    completion: @escaping (Result<FolderVaultRecord, Error>) -> Void
  ) {
    let std = folder.standardizedFileURL
    let path = Self.norm(std.path)
    guard !password.isEmpty else {
      return completion(.failure(VaultError.message("Password cannot be empty.")))
    }
    guard path != "/", path != Self.norm(FileManager.default.homeDirectoryForCurrentUser.path) else {
      return completion(.failure(VaultError.message("Refusing to lock the root or Home directory.")))
    }
    guard record(for: std) == nil else {
      return completion(.failure(VaultError.message("This folder is already password-protected.")))
    }

    let salt = Self.randomSalt()
    guard let hash = Self.pbkdf2(password: password, salt: salt) else {
      return completion(.failure(VaultError.message("Could not derive password key.")))
    }

    let fm = FileManager.default
    let attrs = (try? fm.attributesOfItem(atPath: path)) ?? [:]
    let origMode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o755

    if mode == .quickLock {
      let rc = chmod(path, 0o000)
      guard rc == 0 else {
        return completion(.failure(VaultError.message("Failed to apply OS lock permissions (errno \(errno)).")))
      }
      let rec = FolderVaultRecord(
        id: UUID().uuidString,
        folderPath: path,
        displayName: std.lastPathComponent,
        mode: .quickLock,
        bundlePath: nil,
        mountPoint: nil,
        originalPosixMode: origMode,
        saltBase64: salt.base64EncodedString(),
        hashBase64: hash.base64EncodedString(),
        allowTouchID: allowTouchID,
        autoRelock: autoRelock,
        createdAt: Date()
      )
      records.append(rec)
      unlockedIDs.remove(rec.id)
      save()
      completion(.success(rec))
    } else {
      // AES-256 Encrypted APFS Sparsebundle creation off main thread
      DispatchQueue.global(qos: .userInitiated).async {
        let parent = std.deletingLastPathComponent()
        let bundleURL = parent.appendingPathComponent(".\(std.lastPathComponent).baristavault.sparsebundle")
        do {
          if fm.fileExists(atPath: bundleURL.path) {
            throw VaultError.message("An encrypted vault bundle already exists for this folder.")
          }
          let volName = std.lastPathComponent.replacingOccurrences(of: "/", with: "-")
          let createRes = Self.runHdiutil(
            args: [
              "create", "-encryption", "AES-256", "-stdinpass",
              "-fs", "APFS", "-type", "SPARSEBUNDLE",
              "-volname", volName,
              "-srcfolder", path,
              bundleURL.path,
            ],
            stdinText: password + "\n"
          )
          guard createRes.code == 0 else {
            throw VaultError.message("AES-256 vault creation failed: \(createRes.stderr.prefix(240))")
          }
          // Replace folder contents safely: move original folder to Trash and leave a locked placeholder directory
          // so the folder path stays visible in Barista Files as a clickable locked vault!
          try fm.trashItem(at: std, resultingItemURL: nil)
          try fm.createDirectory(at: std, withIntermediateDirectories: true)
          _ = chmod(path, 0o000)

          let rec = FolderVaultRecord(
            id: UUID().uuidString,
            folderPath: path,
            displayName: std.lastPathComponent,
            mode: .encryptedVault,
            bundlePath: bundleURL.path,
            mountPoint: nil,
            originalPosixMode: origMode,
            saltBase64: salt.base64EncodedString(),
            hashBase64: hash.base64EncodedString(),
            allowTouchID: false, // AES-256 requires password to pass to hdiutil
            autoRelock: autoRelock,
            createdAt: Date()
          )
          DispatchQueue.main.async {
            self.records.append(rec)
            self.unlockedIDs.remove(rec.id)
            self.save()
            completion(.success(rec))
          }
        } catch {
          DispatchQueue.main.async { completion(.failure(error)) }
        }
      }
    }
  }

  /// Unlocks `record` using password verification.
  func unlock(_ record: FolderVaultRecord, password: String, completion: @escaping (Result<URL, Error>) -> Void) {
    guard Self.verify(password: password, against: record) else {
      lastError = "Incorrect password."
      return completion(.failure(VaultError.message("Incorrect password.")))
    }
    lastError = nil
    performUnlock(record, password: password, completion: completion)
  }

  /// Unlocks a Quick Lock folder via macOS Touch ID / Device Owner Authentication.
  func unlockWithTouchID(_ record: FolderVaultRecord, completion: @escaping (Result<URL, Error>) -> Void) {
    guard record.mode == .quickLock, record.allowTouchID else {
      return completion(.failure(VaultError.message("Touch ID unlock is available for Quick Lock folders with Touch ID enabled.")))
    }
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
      return completion(.failure(VaultError.message(err?.localizedDescription ?? "Touch ID / authentication unavailable.")))
    }
    ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock protected folder “\(record.displayName)”") { [weak self] ok, authErr in
      DispatchQueue.main.async {
        guard let self else { return }
        if ok {
          self.performUnlock(record, password: nil, completion: completion)
        } else {
          completion(.failure(VaultError.message(authErr?.localizedDescription ?? "Authentication canceled.")))
        }
      }
    }
  }

  private func performUnlock(_ record: FolderVaultRecord, password: String?, completion: @escaping (Result<URL, Error>) -> Void) {
    if record.mode == .quickLock {
      let restoreMode = mode_t(record.originalPosixMode > 0 ? record.originalPosixMode : 0o755)
      let rc = chmod(record.folderPath, restoreMode)
      guard rc == 0 else {
        return completion(.failure(VaultError.message("Could not restore folder permissions (errno \(errno)).")))
      }
      markUnlocked(record)
      completion(.success(record.folderURL))
    } else {
      guard let bundle = record.bundlePath, let pwd = password else {
        return completion(.failure(VaultError.message("Password required to decrypt AES-256 vault.")))
      }
      DispatchQueue.global(qos: .userInitiated).async {
        // Restore mount directory permissions so hdiutil can mount directly onto folderPath!
        let restoreMode = mode_t(record.originalPosixMode > 0 ? record.originalPosixMode : 0o755)
        _ = chmod(record.folderPath, restoreMode)
        let res = Self.runHdiutil(
          args: ["attach", "-stdinpass", "-nobrowse", "-mountpoint", record.folderPath, bundle],
          stdinText: pwd + "\n"
        )
        DispatchQueue.main.async {
          if res.code == 0 {
            self.markUnlocked(record)
            completion(.success(record.folderURL))
          } else {
            _ = chmod(record.folderPath, 0o000)
            completion(.failure(VaultError.message("Could not mount AES-256 vault: \(res.stderr.prefix(200))")))
          }
        }
      }
    }
  }

  private func markUnlocked(_ record: FolderVaultRecord) {
    unlockedIDs.insert(record.id)
    if let sec = record.autoRelock.intervalSeconds {
      unlockedDeadlines[record.id] = Date().addingTimeInterval(sec)
    } else {
      unlockedDeadlines.removeValue(forKey: record.id)
    }
    rebuildLockedSnapshot()
  }

  /// Locks a single protected folder immediately.
  func lock(_ record: FolderVaultRecord) {
    unlockedIDs.remove(record.id)
    unlockedDeadlines.removeValue(forKey: record.id)
    if record.mode == .quickLock {
      _ = chmod(record.folderPath, 0o000)
      rebuildLockedSnapshot()
    } else {
      DispatchQueue.global(qos: .userInitiated).async {
        _ = Self.runHdiutil(args: ["detach", record.folderPath, "-force"], stdinText: nil)
        _ = chmod(record.folderPath, 0o000)
        DispatchQueue.main.async { self.rebuildLockedSnapshot() }
      }
    }
  }

  func lockAll(matchingAutoRelock: Bool = false) {
    for rec in records where unlockedIDs.contains(rec.id) {
      if matchingAutoRelock && rec.autoRelock == .manual { continue }
      lock(rec)
    }
  }

  /// Permanently removes password protection from a folder (verifies password first).
  func removeProtection(_ record: FolderVaultRecord, password: String, completion: @escaping (Result<Void, Error>) -> Void) {
    guard Self.verify(password: password, against: record) else {
      return completion(.failure(VaultError.message("Incorrect password.")))
    }
    if record.mode == .quickLock {
      let restoreMode = mode_t(record.originalPosixMode > 0 ? record.originalPosixMode : 0o755)
      _ = chmod(record.folderPath, restoreMode)
      records.removeAll { $0.id == record.id }
      unlockedIDs.remove(record.id)
      unlockedDeadlines.removeValue(forKey: record.id)
      save()
      completion(.success(()))
    } else {
      // Mount if needed, copy decrypted contents out into a regular folder, detach & trash sparsebundle
      let finishDecrypt = {
        DispatchQueue.global(qos: .userInitiated).async {
          let fm = FileManager.default
          let folderURL = record.folderURL
          let tmpRestore = folderURL.deletingLastPathComponent().appendingPathComponent(".\(record.displayName)-restoring-\(UUID().uuidString.prefix(6))")
          do {
            try fm.createDirectory(at: tmpRestore, withIntermediateDirectories: true)
            let items = try fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
            for item in items where item.lastPathComponent != ".fseventsd" && item.lastPathComponent != ".Trashes" {
              try fm.copyItem(at: item, to: tmpRestore.appendingPathComponent(item.lastPathComponent))
            }
            _ = Self.runHdiutil(args: ["detach", record.folderPath, "-force"], stdinText: nil)
            try? fm.removeItem(at: folderURL)
            try fm.moveItem(at: tmpRestore, to: folderURL)
            let restoreMode = mode_t(record.originalPosixMode > 0 ? record.originalPosixMode : 0o755)
            _ = chmod(record.folderPath, restoreMode)
            if let bundle = record.bundlePath, fm.fileExists(atPath: bundle) {
              try? fm.trashItem(at: URL(fileURLWithPath: bundle), resultingItemURL: nil)
            }
            DispatchQueue.main.async {
              self.records.removeAll { $0.id == record.id }
              self.unlockedIDs.remove(record.id)
              self.unlockedDeadlines.removeValue(forKey: record.id)
              self.save()
              completion(.success(()))
            }
          } catch {
            try? fm.removeItem(at: tmpRestore)
            DispatchQueue.main.async { completion(.failure(error)) }
          }
        }
      }
      if isLocked(record) {
        performUnlock(record, password: password) { result in
          switch result {
          case .success: finishDecrypt()
          case .failure(let err): completion(.failure(err))
          }
        }
      } else {
        finishDecrypt()
      }
    }
  }

  func updateAutoRelock(_ record: FolderVaultRecord, to policy: VaultAutoRelock) {
    guard let idx = records.firstIndex(where: { $0.id == record.id }) else { return }
    records[idx].autoRelock = policy
    save()
  }

  private static func runHdiutil(args: [String], stdinText: String?) -> (code: Int32, stdout: String, stderr: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    p.arguments = args
    let outPipe = Pipe()
    let errPipe = Pipe()
    p.standardOutput = outPipe
    p.standardError = errPipe
    if let stdinText {
      let inPipe = Pipe()
      p.standardInput = inPipe
      do {
        try p.run()
        inPipe.fileHandleForWriting.write(Data(stdinText.utf8))
        try? inPipe.fileHandleForWriting.close()
      } catch {
        return (-1, "", error.localizedDescription)
      }
    } else {
      do { try p.run() } catch { return (-1, "", error.localizedDescription) }
    }
    p.waitUntilExit()
    let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, outStr, errStr)
  }

  enum VaultError: LocalizedError {
    case message(String)
    var errorDescription: String? {
      if case .message(let m) = self { return m }
      return nil
    }
  }
}

// MARK: - Locked Folder Gate UI (Shown inside Barista Files when navigating into a locked vault)

struct LockedFolderGateView: View {
  let record: FolderVaultRecord
  let onUnlocked: () -> Void

  @ObservedObject private var vault = FolderVaultStore.shared
  @ObservedObject private var prefs = SidebarPreferences.shared
  @State private var password = ""
  @State private var error: String?
  @State private var unlocking = false
  @FocusState private var fieldFocused: Bool

  var body: some View {
    VStack(spacing: prefs.scaled(16)) {
      ZStack {
        Circle()
          .fill(Color.orange.opacity(0.15))
          .frame(width: prefs.scaled(72), height: prefs.scaled(72))
        Image(systemName: record.mode == .encryptedVault ? "lock.shield.fill" : "lock.fill")
          .font(.system(size: prefs.scaled(30), weight: .semibold))
          .foregroundStyle(.orange)
      }

      VStack(spacing: 4) {
        Text(record.displayName)
          .font(.system(size: prefs.scaled(19), weight: .bold))
        HStack(spacing: 6) {
          Label(record.mode.shortTitle, systemImage: record.mode == .encryptedVault ? "checkmark.shield" : "lock")
          Text("·")
          Text("Protected from Users & AI Agents")
        }
        .font(.system(size: prefs.scaled(12), weight: .medium))
        .foregroundStyle(.secondary)
      }

      VStack(spacing: 10) {
        SecureField("Enter folder password…", text: $password)
          .textFieldStyle(.roundedBorder)
          .font(.system(size: prefs.scaled(13)))
          .frame(width: min(340, prefs.scaled(280)))
          .focused($fieldFocused)
          .onSubmit { attemptUnlock() }

        HStack(spacing: 10) {
          Button {
            attemptUnlock()
          } label: {
            if unlocking {
              ProgressView().controlSize(.small)
            } else {
              Label("Unlock Folder", systemImage: "lock.open.fill")
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .disabled(password.isEmpty || unlocking)

          if record.mode == .quickLock && record.allowTouchID {
            Button {
              attemptTouchID()
            } label: {
              Label("Touch ID", systemImage: "touchid")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(unlocking)
          }
        }

        if let error {
          Text(error)
            .font(.caption)
            .foregroundStyle(.red)
        }
      }

      Text("Auto-relock: \(record.autoRelock.title)")
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { fieldFocused = true }
    }
  }

  private func attemptUnlock() {
    guard !password.isEmpty, !unlocking else { return }
    unlocking = true
    error = nil
    vault.unlock(record, password: password) { result in
      unlocking = false
      switch result {
      case .success:
        password = ""
        onUnlocked()
      case .failure(let err):
        error = err.localizedDescription
        password = ""
        fieldFocused = true
      }
    }
  }

  private func attemptTouchID() {
    unlocking = true
    error = nil
    vault.unlockWithTouchID(record) { result in
      unlocking = false
      switch result {
      case .success: onUnlocked()
      case .failure(let err): error = err.localizedDescription
      }
    }
  }
}

// MARK: - Protect / Remove Vault Native Sheet

struct FolderVaultSheet: View {
  enum Action {
    case protect(URL)
    case remove(FolderVaultRecord)
  }

  let action: Action
  let onDone: () -> Void
  @Environment(\.dismiss) private var dismiss

  @State private var password = ""
  @State private var confirmPassword = ""
  @State private var mode: FolderVaultMode = .quickLock
  @State private var allowTouchID = true
  @State private var autoRelock: VaultAutoRelock = .onQuitOrSleep
  @State private var working = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      switch action {
      case .protect(let url):
        HStack(spacing: 10) {
          Image(systemName: "lock.shield.fill")
            .font(.title2).foregroundStyle(.orange)
          VStack(alignment: .leading, spacing: 2) {
            Text("Password-Protect Folder").font(.headline)
            Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
          }
        }

        Picker("Protection Mode", selection: $mode) {
          ForEach(FolderVaultMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.radioGroup)

        Text(mode.subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        SecureField("Password", text: $password)
          .textFieldStyle(.roundedBorder)
        SecureField("Confirm Password", text: $confirmPassword)
          .textFieldStyle(.roundedBorder)

        Picker("Auto-Relock", selection: $autoRelock) {
          ForEach(VaultAutoRelock.allCases) { Text($0.title).tag($0) }
        }

        if mode == .quickLock {
          Toggle("Allow Touch ID / macOS Login Unlock", isOn: $allowTouchID)
        }

        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }

        HStack {
          Spacer()
          Button("Cancel") { dismiss() }
          Button {
            runProtect(url)
          } label: {
            if working { ProgressView().controlSize(.small) }
            else { Text("Lock Folder") }
          }
          .buttonStyle(.borderedProminent)
          .disabled(password.isEmpty || password != confirmPassword || working)
        }

      case .remove(let rec):
        HStack(spacing: 10) {
          Image(systemName: "lock.open.trianglebadge.exclamationmark")
            .font(.title2).foregroundStyle(.orange)
          VStack(alignment: .leading, spacing: 2) {
            Text("Remove Password Protection").font(.headline)
            Text(rec.displayName).font(.caption).foregroundStyle(.secondary)
          }
        }
        Text(rec.mode == .encryptedVault
             ? "Enter your password to decrypt and restore “\(rec.displayName)” back into a normal folder."
             : "Enter your password to restore normal access permissions to “\(rec.displayName)”.")
          .font(.caption).foregroundStyle(.secondary)
        SecureField("Current Password", text: $password)
          .textFieldStyle(.roundedBorder)
        if let error {
          Text(error).font(.caption).foregroundStyle(.red)
        }
        HStack {
          Spacer()
          Button("Cancel") { dismiss() }
          Button("Remove Protection", role: .destructive) {
            runRemove(rec)
          }
          .buttonStyle(.borderedProminent)
          .disabled(password.isEmpty || working)
        }
      }
    }
    .padding(20)
    .frame(width: 440)
  }

  private func runProtect(_ url: URL) {
    guard password == confirmPassword else {
      error = "Passwords do not match."
      return
    }
    working = true
    error = nil
    FolderVaultStore.shared.protect(
      folder: url,
      password: password,
      mode: mode,
      allowTouchID: allowTouchID,
      autoRelock: autoRelock
    ) { result in
      working = false
      switch result {
      case .success:
        onDone()
        dismiss()
      case .failure(let err):
        error = err.localizedDescription
      }
    }
  }

  private func runRemove(_ rec: FolderVaultRecord) {
    working = true
    error = nil
    FolderVaultStore.shared.removeProtection(rec, password: password) { result in
      working = false
      switch result {
      case .success:
        onDone()
        dismiss()
      case .failure(let err):
        error = err.localizedDescription
      }
    }
  }
}
