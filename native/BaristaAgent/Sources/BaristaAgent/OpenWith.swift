import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Barista's own choice of app for an extension, under one folder or
/// everywhere, which Barista Files uses before the system's default.
struct OpenRule: Codable, Equatable {
  /// Lowercased, without the dot.
  var ext: String
  /// `~`-abbreviated; nil applies everywhere.
  var folder: String?
  var app: String

  enum CodingKeys: String, CodingKey { case ext = "extension", folder, app }

  var folderPath: String? { folder.map { ($0 as NSString).expandingTildeInPath } }
  var appURL: URL { URL(fileURLWithPath: (app as NSString).expandingTildeInPath) }

  var availableApp: URL? {
    let url = appURL
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  func applies(to file: URL) -> Bool {
    file.pathExtension.lowercased() == ext && (folderPath.map { file.isWithin(URL(fileURLWithPath: $0)) } ?? true)
  }
}

/// The rules, in `files.json` beside `dock.json`, where they can be edited
/// by hand: `{"open_with": [{"extension": "asm", "folder": "~/src/x", "app": "/Applications/Cursor.app"}]}`.
enum OpenRules {
  static let url = DockConfigFile.url.deletingLastPathComponent().appendingPathComponent("files.json")

  private struct File: Codable {
    var openWith: [OpenRule] = []
    enum CodingKeys: String, CodingKey { case openWith = "open_with" }
  }

  static func load(from url: URL = url) -> [OpenRule] {
    (try? read(from: url)) ?? []
  }

  private static func read(from url: URL) throws -> [OpenRule] {
    do {
      return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).openWith
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
  }

  /// The deepest folder's rule for `file`, else the one for everywhere.
  static func rule(for file: URL, in rules: [OpenRule]) -> OpenRule? {
    rules.filter { $0.applies(to: file) }.max { ($0.folderPath?.count ?? -1) < ($1.folderPath?.count ?? -1) }
  }

  /// The app Barista opens `file` with, when a rule names one still installed.
  static func app(for file: URL, from url: URL = url) -> URL? {
    app(for: file, in: load(from: url))
  }

  static func app(for file: URL, in rules: [OpenRule]) -> URL? {
    rule(for: file, in: rules)?.availableApp
  }

  /// Opens `ext` files under `folder` (everywhere when nil) with `app`, or
  /// with `app` nil drops that rule.
  static func set(_ app: URL?, ext: String, folder: URL?, in url: URL = url) throws {
    func abbreviated(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
    let ext = ext.lowercased()
    let folder = folder.map { abbreviated($0.standardizedFileURL.path) }
    // Keep opening files when a hand-edited configuration is unreadable,
    // but never replace that file with an empty set of rules.
    var rules = try read(from: url)
    rules.removeAll { $0.ext == ext && $0.folder == folder }
    if let app { rules.append(OpenRule(ext: ext, folder: folder, app: abbreviated(app.path))) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try (encoder.encode(File(openWith: rules)) + Data("\n".utf8)).write(to: url, options: .atomic)
  }
}

/// The system's default apps, as Finder's Open With and Get Info show them.
enum DefaultApps {
  /// The apps that open `file`, its default first, then the editors Barista
  /// knows even when they don't claim the type.
  static func choices(for file: URL, excluding missing: URL? = nil) -> [URL] {
    var apps = NSWorkspace.shared.urlForApplication(toOpen: file).map { [$0] } ?? []
    for app in NSWorkspace.shared.urlsForApplications(toOpen: file) + PopoverController.editors.map(\.app)
    where !apps.contains(app) {
      apps.append(app)
    }
    return Array(apps.filter { $0.path != missing?.path }.prefix(24))
  }

  static func name(_ app: URL) -> String {
    FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
  }

  /// Finder's Change All: every file of `file`'s type opens in `app`, in
  /// every app. Asks first, as Finder does.
  static func changeAll(to app: URL, for file: URL, problem: @escaping (String) -> Void, done: @escaping () -> Void) {
    guard let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType else {
      return problem("macOS doesn't know what kind of file “\(file.lastPathComponent)” is.")
    }
    let alert = NSAlert()
    alert.messageText = "Change all \(description(of: file)) to open with “\(name(app))”?"
    alert.informativeText = "This is the system's default, so Finder and other apps follow it too."
    alert.addButton(withTitle: "Change All")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { error in
      DispatchQueue.main.async {
        if let error { problem("Couldn't change the default app: \(error.localizedDescription)") } else { done() }
      }
    }
  }

  /// What opening `file` in Barista Files uses, in words.
  static func opener(for file: URL, in rules: [OpenRule] = OpenRules.load()) -> String {
    let rule = OpenRules.rule(for: file, in: rules)
    if let rule, let app = rule.availableApp {
      let scope = rule.folderPath.map { " in \(DisplayNames.name(of: URL(fileURLWithPath: $0)))" } ?? ""
      return "\(name(app)) (Barista's choice\(scope))"
    }
    let fallback: String
    if ViewerKind.readable(file) != nil {
      fallback = "Barista Viewer"
    } else if let app = NSWorkspace.shared.urlForApplication(toOpen: file), app.path != rule?.appURL.path {
      fallback = "\(name(app)) (default)"
    } else {
      fallback = "No app"
    }
    guard let rule else { return fallback }
    return "\(fallback) · \(name(rule.appURL)) unavailable"
  }

  typealias Launch = (_ file: URL, _ app: URL, _ finished: @escaping (Error?) -> Void) -> Void

  static func launch(_ file: URL, _ app: URL, _ finished: @escaping (Error?) -> Void) {
    NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in finished(error) }
  }

  /// "“.asm” documents", or the type's name when there's no extension.
  static func description(of file: URL) -> String {
    let ext = file.pathExtension
    if !ext.isEmpty { return "“.\(ext)” documents" }
    return (try? file.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription ?? "documents like this"
  }
}

extension BrowserState {
  /// Double-click and explicit Open With share the same failure feedback.
  /// A choice made while a drive was mounted can go stale before the click.
  func openDocument(_ file: URL, with app: URL, launch: DefaultApps.Launch = DefaultApps.launch) {
    guard FileManager.default.fileExists(atPath: app.path) else {
      problem = "“\(DefaultApps.name(app))” is unavailable. Reconnect it or choose another app in Open With."
      return
    }
    launch(file, app) { [weak self] error in
      guard let error else { return }
      DispatchQueue.main.async {
        self?.problem = "Couldn’t open “\(file.lastPathComponent)” with “\(DefaultApps.name(app))”. \(error.localizedDescription)"
      }
    }
  }
}

/// Open With: Barista's choice and the default first, then the other apps;
/// below them, changing which app opens files like this one.
struct OpenWithMenu: View {
  @ObservedObject var state: BrowserState
  let url: URL

  var body: some View {
    let rule = OpenRules.rule(for: url, in: OpenRules.load())
    let chosen = rule?.availableApp
    let missing = chosen == nil ? rule?.appURL : nil
    let apps = DefaultApps.choices(for: url, excluding: missing)
    let preferred = NSWorkspace.shared.urlForApplication(toOpen: url)
    Menu("Open With") {
      if let missing {
        Text("\(DefaultApps.name(missing)) (Barista, unavailable)")
      }
      if let chosen {
        Button("\(DefaultApps.name(chosen)) (Barista)") { state.openDocument(url, with: chosen) }
      } else if ViewerKind.readable(url) != nil {
        Button("Barista Viewer") {
          if !ViewerController.shared.open(url) { state.problem = "Can’t read “\(url.lastPathComponent)”." }
        }
      }
      if let preferred, preferred.path != missing?.path, preferred.path != chosen?.path {
        Button("\(DefaultApps.name(preferred)) (default)") { state.openDocument(url, with: preferred) }
      }
      Divider()
      ForEach(apps.filter { $0.path != preferred?.path && $0.path != chosen?.path }, id: \.self) { app in
        Button(DefaultApps.name(app)) { state.openDocument(url, with: app) }
      }
      Divider()
      ChangeAppMenu(file: url, folder: state.location, apps: apps, rule: rule) { state.problem = $0 }
    }
  }
}

/// Which app opens files like `file`: the system's default for the type,
/// or Barista's for the extension, in `folder` or everywhere.
struct ChangeAppMenu: View {
  let file: URL
  let folder: URL
  let apps: [URL]
  let rule: OpenRule?
  let problem: (String) -> Void
  var changed: () -> Void = {}

  var body: some View {
    let ext = file.pathExtension.lowercased()
    Menu("Always Open With") {
      ForEach(apps, id: \.self) { app in
        Button(DefaultApps.name(app)) {
          DefaultApps.changeAll(to: app, for: file, problem: problem, done: changed)
        }
      }
    }
    .help("Finder's Change All: the system's default for \(DefaultApps.description(of: file))")
    if !ext.isEmpty {
      Menu("In Barista, Open .\(ext) With") {
        Section("In \(DisplayNames.name(of: folder))") {
          ForEach(apps, id: \.self) { app in
            Button(DefaultApps.name(app)) { set(app, ext: ext, folder: folder) }
          }
        }
        Section("Everywhere") {
          ForEach(apps, id: \.self) { app in
            Button(DefaultApps.name(app)) { set(app, ext: ext, folder: nil) }
          }
        }
        if let rule {
          Divider()
          Button("Stop Opening .\(ext) with \(DefaultApps.name(rule.appURL))") {
            set(nil, ext: ext, folder: rule.folderPath.map { URL(fileURLWithPath: $0) })
          }
        }
      }
      .help("Barista Files only; kept in \((OpenRules.url.path as NSString).abbreviatingWithTildeInPath)")
    }
  }

  private func set(_ app: URL?, ext: String, folder: URL?) {
    do {
      try OpenRules.set(app, ext: ext, folder: folder)
      changed()
    } catch {
      problem(error.localizedDescription)
    }
  }
}
