import AppKit
import CryptoKit
import SwiftUI

enum DedupeKeepRule: String, CaseIterable, Identifiable {
  case oldest, newest, shallowest

  var id: Self { self }

  var title: String {
    switch self {
    case .oldest: return "Keep Oldest"
    case .newest: return "Keep Newest"
    case .shallowest: return "Keep Shortest Path"
    }
  }
}

struct DuplicateItem: Identifiable, Equatable {
  let url: URL
  let relativePath: String
  let modified: Date
  let created: Date
  var markedForTrash: Bool

  var id: URL { url }
}

struct DuplicateGroup: Identifiable, Equatable {
  let id: String
  let size: Int64
  var items: [DuplicateItem]

  var reclaimableBytes: Int64 {
    Int64(items.filter(\.markedForTrash).count) * size
  }

  var potentialBytes: Int64 {
    Int64(max(items.count - 1, 0)) * size
  }

  var keptCount: Int {
    items.filter { !$0.markedForTrash }.count
  }

  var name: String {
    items.first?.url.lastPathComponent ?? "Duplicate"
  }
}

/// Multi-stage duplicate scanner:
/// 1) Bucket regular files by exact byte size.
/// 2) Compare fast 64 KB edge fingerprints before reading full large files.
/// 3) Group confirmed duplicates by streaming `SHA256` digest.
enum FileDeduplicator {
  struct Progress: Sendable {
    var scannedFiles = 0
    var candidateFiles = 0
    var hashedFiles = 0
    var phase = "Scanning files…"
  }

  private struct RawEntry {
    let url: URL
    let relativePath: String
    let size: Int64
    let modified: Date
    let created: Date
  }

  private static let skippedDirectories: Set<String> = [
    ".git", "node_modules", ".build", "DerivedData", ".Trash", "__pycache__", ".venv",
  ]

  static func scan(folder: URL, recursive: Bool = true, includeHidden: Bool = false,
                   minimumSize: Int64 = 1,
                   onProgress: @Sendable @escaping (Progress) -> Void = { _ in }) async -> [DuplicateGroup] {
    let root = folder.standardizedFileURL
    return await Task.detached(priority: .userInitiated) {
      var progress = Progress()
      let fm = FileManager.default
      let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey,
                                       .fileSizeKey, .contentModificationDateKey, .creationDateKey,
                                       .fileResourceIdentifierKey]
      var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
      if !recursive { opts.insert(.skipsSubdirectoryDescendants) }
      if !includeHidden { opts.insert(.skipsHiddenFiles) }

      guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: opts) else {
        return []
      }

      var bySize: [Int64: [RawEntry]] = [:]
      var seenResourceIDs: Set<AnyHashable> = []
      let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
      while let next = enumerator.nextObject() as? URL {
        if Task.isCancelled { return [] }
        let values = try? next.resourceValues(forKeys: keys)
        if values?.isDirectory == true, Self.skippedDirectories.contains(next.lastPathComponent) {
          enumerator.skipDescendants()
          continue
        }
        guard let values,
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize.map(Int64.init),
              fileSize >= minimumSize
        else { continue }
        if let resourceID = values.fileResourceIdentifier as? NSObject,
           !seenResourceIDs.insert(AnyHashable(resourceID)).inserted {
          continue
        }
        let full = next.standardizedFileURL
        let rel = full.path.hasPrefix(rootPath) ? String(full.path.dropFirst(rootPath.count)) : full.lastPathComponent
        bySize[fileSize, default: []].append(RawEntry(
          url: full,
          relativePath: rel,
          size: fileSize,
          modified: values.contentModificationDate ?? .distantPast,
          created: values.creationDate ?? .distantPast
        ))
        progress.scannedFiles += 1
        if progress.scannedFiles % 200 == 0 { onProgress(progress) }
      }

      let sizeBuckets = bySize.values.filter { $0.count > 1 }
      progress.candidateFiles = sizeBuckets.reduce(0) { $0 + $1.count }
      progress.phase = "Fingerprinting \(progress.candidateFiles) candidates…"
      onProgress(progress)

      var partialBuckets: [[RawEntry]] = []
      for bucket in sizeBuckets {
        if Task.isCancelled { return [] }
        var byPartial: [String: [RawEntry]] = [:]
        for entry in bucket {
          if let edge = edgeDigest(for: entry.url, size: entry.size) {
            byPartial[edge, default: []].append(entry)
          }
        }
        for partialBucket in byPartial.values where partialBucket.count > 1 {
          partialBuckets.append(partialBucket)
        }
      }

      let edgeSurvivorsCount = partialBuckets.reduce(0) { $0 + $1.count }
      progress.candidateFiles = edgeSurvivorsCount
      progress.phase = edgeSurvivorsCount > 0 ? "Verifying SHA-256 (0/\(edgeSurvivorsCount))…" : "Finishing…"
      onProgress(progress)

      var groups: [DuplicateGroup] = []
      for partialBucket in partialBuckets {
        if Task.isCancelled { return [] }
        var byFull: [String: [RawEntry]] = [:]
        for entry in partialBucket {
          if Task.isCancelled { return [] }
          if let full = fullDigest(for: entry.url) {
            byFull[full, default: []].append(entry)
          }
          progress.hashedFiles += 1
          if progress.hashedFiles % 25 == 0 || progress.hashedFiles == edgeSurvivorsCount {
            progress.phase = "Verifying SHA-256 (\(progress.hashedFiles)/\(edgeSurvivorsCount))…"
            onProgress(progress)
          }
        }
        for (digest, matches) in byFull where matches.count > 1 {
          let items = matches.map {
            DuplicateItem(url: $0.url, relativePath: $0.relativePath,
                          modified: $0.modified, created: $0.created, markedForTrash: false)
          }
          groups.append(DuplicateGroup(id: digest, size: matches[0].size, items: items))
        }
      }

      applyKeepRule(.oldest, to: &groups)
      groups.sort {
        if $0.potentialBytes != $1.potentialBytes { return $0.potentialBytes > $1.potentialBytes }
        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
      return groups
    }.value
  }

  static func applyKeepRule(_ rule: DedupeKeepRule, to groups: inout [DuplicateGroup]) {
    for idx in groups.indices {
      guard !groups[idx].items.isEmpty else { continue }
      let sortedIndices = groups[idx].items.indices.sorted { a, b in
        let lhs = groups[idx].items[a], rhs = groups[idx].items[b]
        switch rule {
        case .oldest:
          if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
          return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
        case .newest:
          if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
          return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
        case .shallowest:
          let depthA = lhs.relativePath.split(separator: "/").count
          let depthB = rhs.relativePath.split(separator: "/").count
          if depthA != depthB { return depthA < depthB }
          return lhs.relativePath.count < rhs.relativePath.count
        }
      }
      let keepIndex = sortedIndices[0]
      for itemIndex in groups[idx].items.indices {
        groups[idx].items[itemIndex].markedForTrash = (itemIndex != keepIndex)
      }
    }
  }

  private static let edgeChunk = 65_536
  private static let fullChunk = 1_048_576

  private static func edgeDigest(for url: URL, size: Int64) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    if let head = try? handle.read(upToCount: edgeChunk) {
      hasher.update(data: head)
    }
    if size > Int64(edgeChunk) {
      let tailOffset = UInt64(max(Int64(0), size - Int64(edgeChunk)))
      try? handle.seek(toOffset: tailOffset)
      if let tail = try? handle.read(upToCount: edgeChunk) {
        hasher.update(data: tail)
      }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func fullDigest(for url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let data = (try? handle.read(upToCount: fullChunk)) ?? Data()
      if data.isEmpty { break }
      hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

struct DedupeSheetView: View {
  @ObservedObject var state: BrowserState
  @Environment(\.dismiss) private var dismiss

  @State private var recursive = true
  @State private var includeHidden = false
  @State private var keepRule: DedupeKeepRule = .oldest
  @State private var scanning = false
  @State private var hasScanned = false
  @State private var progress = FileDeduplicator.Progress()
  @State private var groups: [DuplicateGroup] = []
  @State private var filter = ""
  @State private var scanTask: Task<Void, Never>?
  @State private var confirmingTrash = false

  private var trashURLs: [URL] {
    groups.flatMap { group in group.items.filter(\.markedForTrash).map(\.url) }
  }

  private var reclaimBytes: Int64 {
    groups.reduce(0) { $0 + $1.reclaimableBytes }
  }

  private var filteredGroups: [DuplicateGroup] {
    let q = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return groups }
    return groups.filter { group in
      group.items.contains { $0.relativePath.localizedCaseInsensitiveContains(q) }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      controlsBar
      Divider()
      content
      Divider()
      footer
    }
    .frame(width: 720, height: 520)
    .onDisappear { scanTask?.cancel() }
  }

  private var header: some View {
    HStack(spacing: 12) {
      Image(systemName: "doc.on.doc.fill")
        .font(.title2)
        .foregroundStyle(Color.accentColor)
      VStack(alignment: .leading, spacing: 2) {
        Text("Find Duplicate Files")
          .font(.headline)
        Text("In \(state.location.lastPathComponent) — exact SHA-256 verification")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Toggle("Include Subfolders", isOn: $recursive)
        .controlSize(.small)
      Toggle("Hidden", isOn: $includeHidden)
        .controlSize(.small)
      Button(scanning ? "Stop" : "Scan") {
        if scanning { scanTask?.cancel(); scanning = false } else { startScan() }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
    }
    .padding(14)
  }

  private var controlsBar: some View {
    HStack(spacing: 8) {
      Picker("Selection", selection: $keepRule) {
        ForEach(DedupeKeepRule.allCases) { rule in
          Text(rule.title).tag(rule)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .onChange(of: keepRule) { _, rule in
        FileDeduplicator.applyKeepRule(rule, to: &groups)
      }
      Spacer(minLength: 8)
      TextField("Filter duplicates…", text: $filter)
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
        .frame(width: 190)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }

  @ViewBuilder
  private var content: some View {
    if scanning {
      VStack(spacing: 10) {
        ProgressView()
        Text(progress.phase)
          .font(.callout)
        Text("\(progress.scannedFiles) files scanned · \(progress.candidateFiles) candidates · \(progress.hashedFiles) verified")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if !hasScanned {
      VStack(spacing: 10) {
        Image(systemName: "doc.on.doc")
          .font(.system(size: 32, weight: .light))
          .foregroundStyle(.secondary)
        Text("Ready to Scan \(state.location.lastPathComponent)")
          .font(.headline)
        Text("Compares sizes and SHA-256 digests to find duplicate copies while keeping at least one original.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 380)
        Button("Scan Folder") { startScan() }
          .buttonStyle(.borderedProminent)
          .controlSize(.regular)
          .padding(.top, 4)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if groups.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "checkmark.seal")
          .font(.system(size: 32, weight: .light))
          .foregroundStyle(.secondary)
        Text("No Duplicate Files Found")
          .font(.headline)
        Text("Every file scanned has unique contents.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      List {
        ForEach(filteredGroups) { group in
          duplicateSection(group)
        }
      }
      .listStyle(.inset(alternatesRowBackgrounds: true))
    }
  }

  private func duplicateSection(_ group: DuplicateGroup) -> some View {
    let sizeText = ByteCountFormatter.string(fromByteCount: group.size, countStyle: .file)
    let wasted = ByteCountFormatter.string(fromByteCount: group.potentialBytes, countStyle: .file)
    return Section {
      ForEach(group.items) { item in
        HStack(spacing: 10) {
          Toggle("", isOn: Binding(
            get: { item.markedForTrash },
            set: { marked in setMarked(marked, itemID: item.id, groupID: group.id) }
          ))
          .toggleStyle(.checkbox)
          .labelsHidden()

          FileIcon(url: item.url, points: 20, modified: item.modified)
          VStack(alignment: .leading, spacing: 1) {
            Text(item.relativePath)
              .font(.system(size: 12, weight: item.markedForTrash ? .regular : .semibold))
              .strikethrough(item.markedForTrash)
              .lineLimit(1)
              .truncationMode(.middle)
            Text("Modified \(item.modified.formatted(date: .abbreviated, time: .shortened))")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 8)
          if !item.markedForTrash {
            Text("Keep")
              .font(.caption2.weight(.semibold))
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(Color.green.opacity(0.18), in: Capsule())
              .foregroundStyle(.green)
          }
          Button {
            if !ViewerController.shared.open(item.url) {
              NSWorkspace.shared.open(item.url)
            }
          } label: {
            Image(systemName: "eye")
          }
          .buttonStyle(.borderless)
          .help("Preview or Open")
        }
        .contentShape(Rectangle())
        .contextMenu {
          Button("Preview / Open") {
            if !ViewerController.shared.open(item.url) {
              NSWorkspace.shared.open(item.url)
            }
          }
          Button("Reveal in Files") {
            BrowserController.shared.open(item.url)
            dismiss()
          }
          Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        }
      }
    } header: {
      HStack {
        Text(group.name).font(.subheadline.weight(.semibold))
        Text("· \(group.items.count) copies · \(sizeText) each")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Text("\(wasted) reclaimable")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
  }

  private var footer: some View {
    let selected = trashURLs
    let reclaim = ByteCountFormatter.string(fromByteCount: reclaimBytes, countStyle: .file)
    return HStack {
      if !groups.isEmpty {
        Text("\(groups.count) duplicate group\(groups.count == 1 ? "" : "s") · \(selected.count) marked (\(reclaim))")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button("Close") { dismiss() }
      Button("Move \(selected.count) to Trash") { confirmingTrash = true }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .disabled(selected.isEmpty || scanning)
        .confirmationDialog(
          "Move \(selected.count) duplicate file\(selected.count == 1 ? "" : "s") to the Trash?",
          isPresented: $confirmingTrash
        ) {
          Button("Move to Trash (\(reclaim))", role: .destructive) { trashMarked(selected) }
        } message: {
          Text("At least one original copy per group remains kept. Undo (⌘Z) puts trashed files back.")
        }
    }
    .padding(14)
  }

  private func setMarked(_ marked: Bool, itemID: URL, groupID: String) {
    guard let gIdx = groups.firstIndex(where: { $0.id == groupID }),
          let iIdx = groups[gIdx].items.firstIndex(where: { $0.id == itemID }) else { return }
    // Always protect at least one copy so a whole group is never deleted accidentally.
    if marked && groups[gIdx].keptCount <= 1 && !groups[gIdx].items[iIdx].markedForTrash {
      NSSound.beep()
      return
    }
    groups[gIdx].items[iIdx].markedForTrash = marked
  }

  private func startScan() {
    scanTask?.cancel()
    hasScanned = true
    scanning = true
    groups = []
    progress = FileDeduplicator.Progress()
    let folder = state.location
    let rec = recursive
    let hid = includeHidden
    let rule = keepRule
    scanTask = Task {
      var found = await FileDeduplicator.scan(folder: folder, recursive: rec, includeHidden: hid) { p in
        DispatchQueue.main.async { self.progress = p }
      }
      FileDeduplicator.applyKeepRule(rule, to: &found)
      await MainActor.run {
        self.groups = found
        self.scanning = false
      }
    }
  }

  private func trashMarked(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    FileOperations.trash(urls, undo: state.undoManager, target: state) { _, _, problem in
      if let problem { state.problem = problem }
      state.reload()
      dismiss()
    }
  }
}
