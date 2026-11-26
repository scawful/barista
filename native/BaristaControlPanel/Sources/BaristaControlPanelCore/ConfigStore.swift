import Combine
import Foundation
import SwiftUI

/// A JSON settings file (`state.json`, `dock.json`, `icon_map.json`) edited
/// through typed bindings.
///
/// Edits apply to `root` at once and are queued as patches; a save runs
/// `autosaveDelay` after the last edit, rereads the file, applies the
/// patches, and writes it losslessly (see `JSONFileStore`). `onSaved` then
/// runs once per save so the app can reload the bar a single time.
@MainActor
public final class ConfigStore: ObservableObject {
  public struct SaveOutcome {
    /// At least one saved edit asked for the bar to reload.
    public let reloadRequested: Bool
    public let wrote: Bool
    /// Set on the save that made this session's backup.
    public let newBackup: URL?
  }

  public let name: String
  public let file: JSONFileStore

  @Published public private(set) var root: JSONValue = .emptyObject
  @Published public private(set) var hasPendingChanges = false
  @Published public private(set) var loadError: String?
  @Published public private(set) var lastSaved: Date?
  @Published public private(set) var canRevert = false

  public var autosaveDelay: TimeInterval = 0.7
  public var autosaveEnabled = true
  public var onSaved: ((SaveOutcome) -> Void)?
  public var onError: ((String) -> Void)?
  /// Runs when an edit starts a new undo step (edits to the same group
  /// within `undoCoalesceWindow` join the previous step instead).
  public var onUndoStep: ((String) -> Void)?
  public var undoCoalesceWindow: TimeInterval = 1.5

  /// The previous values of the members one edit gesture changed.
  public struct UndoStep {
    public let label: String
    let group: String
    var previous: [(path: [String], value: JSONValue?)]
    var time: Date
  }

  @Published public private(set) var undoSteps: [UndoStep] = []
  @Published public private(set) var redoSteps: [UndoStep] = []
  private var recordingUndo = true

  private var pending: [JSONPatch] = []
  private var pendingReload = false
  private var saveWork: DispatchWorkItem?
  private var knownModification: Date?

  public init(name: String, file: JSONFileStore) {
    self.name = name
    self.file = file
    load()
  }

  public var url: URL { file.url }

  // MARK: Loading

  /// Reads the file, dropping edits that were not saved yet.
  public func load() {
    saveWork?.cancel()
    pending = []
    pendingReload = false
    hasPendingChanges = false
    do {
      root = try file.read()
      loadError = nil
    } catch {
      root = .emptyObject
      loadError = String(describing: error)
    }
    knownModification = file.modificationDate()
  }

  /// Picks up writes other tools made, unless edits are waiting to be saved
  /// (those saves merge with the file anyway). Returns true when it reloaded.
  @discardableResult
  public func reloadIfChangedOnDisk() -> Bool {
    guard pending.isEmpty else { return false }
    let stamp = file.modificationDate()
    guard stamp != knownModification else { return false }
    load()
    return true
  }

  // MARK: Reading

  public func value(_ path: String) -> JSONValue? { root[jsonPath(path)] }
  public func value(at path: [String]) -> JSONValue? { root[path] }

  public func bool(_ path: String, default fallback: Bool) -> Bool {
    value(path)?.boolValue ?? fallback
  }

  public func double(_ path: String, default fallback: Double) -> Double {
    value(path)?.doubleValue ?? fallback
  }

  public func string(_ path: String, default fallback: String = "") -> String {
    value(path)?.textValue ?? fallback
  }

  public func object(_ path: String) -> JSONObject {
    value(path)?.objectValue ?? JSONObject()
  }

  // MARK: Writing

  /// Sets (or with `nil` removes) the member at a dotted path. `reload`
  /// asks for the bar to reload after the save that writes it.
  public func set(_ path: String, _ value: JSONValue?, reload: Bool = true, undo label: String? = nil,
                  group: String? = nil) {
    set(path: jsonPath(path), value, reload: reload, undo: label, group: group)
  }

  /// Several members as one edit (one undo step).
  public func apply(_ patches: [StylePatch], reload: Bool = true, undo label: String, group: String) {
    for patch in patches {
      set(path: jsonPath(patch.path), patch.value, reload: reload, undo: label, group: group)
    }
  }

  public func set(path: [String], _ value: JSONValue?, reload: Bool = true, undo label: String? = nil,
                  group: String? = nil) {
    guard root[path] != value else { return }
    if recordingUndo {
      recordUndo(path: path, label: label ?? "Change \(path.last ?? "Setting")",
                 group: group ?? path.joined(separator: "."))
    }
    var updated = root
    do {
      try updated.set(value, at: path)
    } catch {
      onError?(String(describing: error))
      return
    }
    root = updated
    pending.removeAll { $0.path == path }
    pending.append(.set(path: path, value: value))
    queueSave(reload: reload)
  }

  /// Replaces the whole document, as the raw JSON editor does.
  public func replaceRoot(_ value: JSONValue, reload: Bool = true) {
    guard value != root else { return }
    root = value
    pending = [.replaceRoot(value)]
    queueSave(reload: reload)
  }

  private func queueSave(reload: Bool) {
    pendingReload = pendingReload || reload
    hasPendingChanges = true
    saveWork?.cancel()
    guard autosaveEnabled else { return }
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { _ = self?.saveNow() }
    }
    saveWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + autosaveDelay, execute: work)
  }

  /// Saves queued edits now. Returns false when the save failed.
  @discardableResult
  public func saveNow() -> Bool {
    saveWork?.cancel()
    saveWork = nil
    guard !pending.isEmpty else { return true }
    let patches = pending
    let reload = pendingReload
    let hadBackup = file.sessionBackupURL
    do {
      let result = try file.apply(patches)
      pending = []
      pendingReload = false
      hasPendingChanges = false
      root = result.root
      knownModification = file.modificationDate()
      canRevert = file.sessionBackupURL != nil
      if result.wrote { lastSaved = Date() }
      let backup = hadBackup == nil ? file.sessionBackupURL : nil
      onSaved?(SaveOutcome(reloadRequested: reload && result.wrote, wrote: result.wrote, newBackup: backup))
      return true
    } catch {
      onError?(String(describing: error))
      return false
    }
  }

  /// Restores the file from the session's backup and reloads it.
  public func revertToSessionBackup() throws {
    saveWork?.cancel()
    try file.restoreSessionBackup()
    load()
  }

  // MARK: Undo

  public var undoLabel: String? { undoSteps.last?.label }
  public var redoLabel: String? { redoSteps.last?.label }

  private func recordUndo(path: [String], label: String, group: String) {
    let now = Date()
    if var last = undoSteps.last, last.group == group, now.timeIntervalSince(last.time) < undoCoalesceWindow {
      if !last.previous.contains(where: { $0.path == path }) { last.previous.append((path, root[path])) }
      last.time = now
      undoSteps[undoSteps.count - 1] = last
      return
    }
    undoSteps.append(UndoStep(label: label, group: group, previous: [(path, root[path])], time: now))
    if undoSteps.count > 50 { undoSteps.removeFirst() }
    redoSteps.removeAll()
    onUndoStep?(label)
  }

  /// Puts back the members the last edit changed. Returns its label.
  @discardableResult
  public func undo() -> String? {
    guard let step = undoSteps.popLast() else { return nil }
    redoSteps.append(restore(step))
    return step.label
  }

  @discardableResult
  public func redo() -> String? {
    guard let step = redoSteps.popLast() else { return nil }
    undoSteps.append(restore(step))
    return step.label
  }

  /// Applies a step's values and returns the step that reverses it.
  private func restore(_ step: UndoStep) -> UndoStep {
    let inverse = UndoStep(label: step.label, group: step.group,
                           previous: step.previous.map { ($0.path, root[$0.path]) }, time: .distantPast)
    recordingUndo = false
    defer { recordingUndo = true }
    for (path, value) in step.previous.reversed() {
      set(path: path, value)
    }
    return inverse
  }

  // MARK: Bindings

  public func bool(_ path: String, default fallback: Bool, reload: Bool = true) -> Binding<Bool> {
    Binding(
      get: { self.bool(path, default: fallback) },
      set: { self.set(path, .bool($0), reload: reload) }
    )
  }

  /// `integer` writes whole numbers (`28`), as the bar's Lua expects for sizes.
  public func number(_ path: String, default fallback: Double, integer: Bool = true,
                     reload: Bool = true) -> Binding<Double> {
    Binding(
      get: { self.double(path, default: fallback) },
      set: { newValue in
        let value = integer ? newValue.rounded() : (newValue * 1000).rounded() / 1000
        self.set(path, .double(value, integer: integer), reload: reload)
      }
    )
  }

  /// `removeWhenEmpty` deletes the member for an empty field so the bar's default applies.
  public func text(_ path: String, default fallback: String = "", removeWhenEmpty: Bool = false,
                   reload: Bool = true) -> Binding<String> {
    Binding(
      get: { self.string(path, default: fallback) },
      set: { newValue in
        if removeWhenEmpty && newValue.trimmingCharacters(in: .whitespaces).isEmpty {
          self.set(path, nil, reload: reload)
        } else {
          self.set(path, .string(newValue), reload: reload)
        }
      }
    )
  }

  /// An optional integer field: empty removes the member ("Auto").
  public func optionalInteger(_ path: String, reload: Bool = true) -> Binding<String> {
    Binding(
      get: { self.value(path)?.textValue ?? "" },
      set: { newValue in
        let trimmed = newValue.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
          self.set(path, nil, reload: reload)
        } else if let number = Int(trimmed) {
          self.set(path, .int(number), reload: reload)
        }
      }
    )
  }

  /// A `0xAARRGGBB` color member.
  public func color(_ path: String, default fallback: String, reload: Bool = true) -> Binding<RGBA> {
    Binding(
      get: { RGBA(json: self.value(path)) ?? RGBA(hex: fallback) ?? .clear },
      set: { newValue in
        if let current = RGBA(json: self.value(path)), current == newValue { return }
        self.set(path, .string(newValue.hex), reload: reload)
      }
    )
  }
}
