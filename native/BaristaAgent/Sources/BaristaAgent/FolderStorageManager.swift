import AppKit
import CryptoKit
import Foundation
import SwiftUI

// MARK: - Models

enum StorageFileCategory: String, CaseIterable, Identifiable {
  case video = "Videos"
  case image = "Images"
  case audio = "Audio"
  case archive = "Archives"
  case document = "Documents"
  case other = "Other"

  var id: String { rawValue }

  var color: Color {
    switch self {
    case .video: return .blue
    case .image: return .mint
    case .audio: return .purple
    case .archive: return .orange
    case .document: return .teal
    case .other: return .gray
    }
  }

  var symbol: String {
    switch self {
    case .video: return "film"
    case .image: return "photo"
    case .audio: return "waveform"
    case .archive: return "archivebox"
    case .document: return "doc.text"
    case .other: return "doc"
    }
  }

  static func classify(_ url: URL) -> StorageFileCategory {
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "flv", "ts", "mts", "m2ts":
      return .video
    case "jpg", "jpeg", "png", "webp", "heic", "heif", "gif", "tiff", "tif", "bmp", "raw", "dng", "cr2", "nef", "arw", "avif", "psd":
      return .image
    case "mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "aiff":
      return .audio
    case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg", "sparsebundle":
      return .archive
    case "pdf", "md", "txt", "rtf", "doc", "docx", "pages", "xls", "xlsx", "csv", "ppt", "pptx", "json", "yaml", "yml", "xml", "html":
      return .document
    default:
      return .other
    }
  }
}

struct ScannedFileRecord: Identifiable, Hashable {
  let id: String
  let url: URL
  let size: Int64
  let modified: Date
  let category: StorageFileCategory

  var name: String { url.lastPathComponent }
}

struct TrueDuplicateGroup: Identifiable {
  let id: String // full SHA-256 hex
  let size: Int64
  var files: [ScannedFileRecord]

  var reclaimableBytes: Int64 {
    Int64(max(0, files.count - 1)) * size
  }
}

enum DuplicateKeepPolicy: String, CaseIterable, Identifiable {
  case oldest = "Keep Oldest"
  case newest = "Keep Newest"
  case shortestPath = "Keep Shortest Name"

  var id: String { rawValue }
}

struct CategoryStorageSlice: Identifiable {
  let category: StorageFileCategory
  let bytes: Int64
  let count: Int
  var id: String { category.id }
}

struct SimilarPhotoGroup: Identifiable {
  let id: String
  var files: [ScannedFileRecord]
}

// MARK: - Scanner

@MainActor
final class FolderStorageScanner: ObservableObject {
  @Published var isScanning = false
  @Published var phase = "Ready"
  @Published var progress: Double = 0
  @Published var totalFilesScanned = 0
  @Published var totalBytesScanned: Int64 = 0
  @Published var duplicateGroups: [TrueDuplicateGroup] = []
  @Published var similarPhotoGroups: [SimilarPhotoGroup] = []
  @Published var isScanningSimilar = false
  @Published var largestFiles: [ScannedFileRecord] = []
  @Published var categoryBreakdown: [CategoryStorageSlice] = []
  @Published var selectedForTrash: Set<URL> = []
  @Published var keepPolicy: DuplicateKeepPolicy = .oldest
  @Published var includeSubfolders = false
  @Published var includeHidden = false
  @Published var lastActionMessage: String?

  private var scanTask: Task<Void, Never>?

  var totalReclaimableBytes: Int64 {
    duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
  }

  var selectedBytesToTrash: Int64 {
    var total: Int64 = 0
    for group in duplicateGroups {
      for file in group.files where selectedForTrash.contains(file.url) {
        total += file.size
      }
    }
    return total
  }

  func cancel() {
    scanTask?.cancel()
    scanTask = nil
    isScanning = false
  }

  func scan(folder: URL) {
    scanTask?.cancel()
    isScanning = true
    phase = "Enumerating files…"
    progress = 0.05
    totalFilesScanned = 0
    totalBytesScanned = 0
    duplicateGroups = []
    similarPhotoGroups = []
    largestFiles = []
    categoryBreakdown = []
    selectedForTrash = []
    lastActionMessage = nil

    let recursive = includeSubfolders
    let hidden = includeHidden
    let policy = keepPolicy

    scanTask = Task { [weak self] in
      let reporter: @Sendable (String, Double) -> Void = { [weak self] phaseText, prog in
        Task { @MainActor in
          self?.phase = phaseText
          self?.progress = prog
        }
      }
      let result = await Task.detached(priority: .userInitiated) {
        Self.performScan(folder: folder, recursive: recursive, includeHidden: hidden, onProgress: reporter)
      }.value

      guard !Task.isCancelled, let self else { return }
      self.totalFilesScanned = result.totalFiles
      self.totalBytesScanned = result.totalBytes
      self.duplicateGroups = result.groups
      self.largestFiles = result.largest
      self.categoryBreakdown = result.breakdown
      self.applyKeepPolicy(policy)
      self.progress = 1.0
      self.phase = result.groups.isEmpty
        ? "No true duplicates found across \(result.totalFiles) files"
        : "Found \(result.groups.count) true duplicate group\(result.groups.count == 1 ? "" : "s")"
      self.isScanning = false
    }
  }

  func applyKeepPolicy(_ policy: DuplicateKeepPolicy) {
    keepPolicy = policy
    var nextTrash = Set<URL>()
    for group in duplicateGroups {
      let ordered: [ScannedFileRecord]
      switch policy {
      case .oldest:
        ordered = group.files.sorted {
          if $0.modified != $1.modified { return $0.modified < $1.modified }
          return $0.url.path.count < $1.url.path.count
        }
      case .newest:
        ordered = group.files.sorted {
          if $0.modified != $1.modified { return $0.modified > $1.modified }
          return $0.url.path.count < $1.url.path.count
        }
      case .shortestPath:
        ordered = group.files.sorted {
          if $0.name.count != $1.name.count { return $0.name.count < $1.name.count }
          if $0.url.path.count != $1.url.path.count { return $0.url.path.count < $1.url.path.count }
          return $0.modified < $1.modified
        }
      }
      for file in ordered.dropFirst() {
        nextTrash.insert(file.url)
      }
    }
    selectedForTrash = nextTrash
  }

  func toggleSelection(for url: URL, in group: TrueDuplicateGroup) {
    if selectedForTrash.contains(url) {
      selectedForTrash.remove(url)
    } else {
      // Safety guard: keep at least one copy in the group unchecked
      let remaining = group.files.filter { $0.url != url && !selectedForTrash.contains($0.url) }
      if remaining.isEmpty {
        lastActionMessage = "At least one original copy is kept in each duplicate group."
        return
      }
      selectedForTrash.insert(url)
      lastActionMessage = nil
    }
  }

  /// Safely moves all selected duplicate files to the macOS Trash (recoverable).
  func trashSelectedDuplicates() -> (trashed: Int, reclaimed: Int64, failed: Int) {
    var trashed = 0
    var reclaimed: Int64 = 0
    var failed = 0
    var removedURLs = Set<URL>()

    for group in duplicateGroups {
      let targets = group.files.filter { selectedForTrash.contains($0.url) }
      // Never delete every copy of a group in bulk
      let safeTargets = targets.count >= group.files.count ? Array(targets.dropLast()) : targets
      for rec in safeTargets {
        do {
          try FileManager.default.trashItem(at: rec.url, resultingItemURL: nil)
          trashed += 1
          reclaimed += rec.size
          removedURLs.insert(rec.url)
        } catch {
          failed += 1
        }
      }
    }

    if !removedURLs.isEmpty {
      duplicateGroups = duplicateGroups.compactMap { grp in
        let remaining = grp.files.filter { !removedURLs.contains($0.url) }
        guard remaining.count >= 2 else { return nil }
        return TrueDuplicateGroup(id: grp.id, size: grp.size, files: remaining)
      }
      largestFiles.removeAll { removedURLs.contains($0.url) }
      selectedForTrash.subtract(removedURLs)
      totalBytesScanned = max(0, totalBytesScanned - reclaimed)
      totalFilesScanned = max(0, totalFilesScanned - trashed)
    }

    let sizeStr = ByteCountFormatter.string(fromByteCount: reclaimed, countStyle: .file)
    if failed > 0 {
      lastActionMessage = "Moved \(trashed) duplicate\(trashed == 1 ? "" : "s") (\(sizeStr)) to Trash · \(failed) could not be moved."
    } else if trashed > 0 {
      lastActionMessage = "Moved \(trashed) true duplicate\(trashed == 1 ? "" : "s") to Trash — reclaimed \(sizeStr)."
    }
    return (trashed, reclaimed, failed)
  }

  func trashSingleFile(_ record: ScannedFileRecord) -> Bool {
    do {
      try FileManager.default.trashItem(at: record.url, resultingItemURL: nil)
      largestFiles.removeAll { $0.url == record.url }
      duplicateGroups = duplicateGroups.compactMap { grp in
        let remaining = grp.files.filter { $0.url != record.url }
        guard remaining.count >= 2 else { return nil }
        return TrueDuplicateGroup(id: grp.id, size: grp.size, files: remaining)
      }
      similarPhotoGroups = similarPhotoGroups.compactMap { grp in
        let remaining = grp.files.filter { $0.url != record.url }
        guard remaining.count >= 2 else { return nil }
        return SimilarPhotoGroup(id: grp.id, files: remaining)
      }
      selectedForTrash.remove(record.url)
      totalBytesScanned = max(0, totalBytesScanned - record.size)
      totalFilesScanned = max(0, totalFilesScanned - 1)
      let sizeStr = ByteCountFormatter.string(fromByteCount: record.size, countStyle: .file)
      lastActionMessage = "Moved “\(record.name)” (\(sizeStr)) to Trash."
      return true
    } catch {
      lastActionMessage = "Could not move “\(record.name)” to Trash: \(error.localizedDescription)"
      return false
    }
  }

  /// Scans images in the folder using 64-bit perceptual dHash (Hamming <= 6) to find
  /// rapid-burst and near-duplicate photos that aren't byte-for-byte identical.
  func scanSimilarPhotos(in folder: URL) {
    guard !isScanningSimilar else { return }
    isScanningSimilar = true
    let recursive = includeSubfolders
    let hidden = includeHidden
    Task { [weak self] in
      let groups = await Task.detached(priority: .userInitiated) {
        Self.performSimilarPhotoScan(folder: folder, recursive: recursive, includeHidden: hidden)
      }.value
      guard let self else { return }
      self.similarPhotoGroups = groups
      self.isScanningSimilar = false
    }
  }

  private nonisolated static func performSimilarPhotoScan(folder: URL, recursive: Bool, includeHidden: Bool) -> [SimilarPhotoGroup] {
    let fm = FileManager.default
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
    var images: [ScannedFileRecord] = []

    func consider(_ url: URL) {
      guard StorageFileCategory.classify(url) == .image,
            let v = try? url.resourceValues(forKeys: keys),
            v.isRegularFile == true, v.isSymbolicLink != true, v.isDirectory != true, v.isPackage != true else { return }
      if !includeHidden && (v.isHidden == true || url.lastPathComponent.hasPrefix(".")) { return }
      let std = url.standardizedFileURL
      images.append(ScannedFileRecord(id: std.path, url: std, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? .distantPast, category: .image))
    }

    if recursive {
      var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
      if !includeHidden { opts.insert(.skipsHiddenFiles) }
      if let en = fm.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: opts) {
        while let next = en.nextObject() as? URL { consider(next) }
      }
    } else {
      let opts: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
      if let kids = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: opts) {
        for url in kids { consider(url) }
      }
    }

    var hashed: [(rec: ScannedFileRecord, hash: UInt64)] = []
    hashed.reserveCapacity(images.count)
    for rec in images.prefix(2000) {
      if let h = ImagePerceptualHasher.dHash(url: rec.url) {
        hashed.append((rec, h))
      }
    }

    var visited = [Bool](repeating: false, count: hashed.count)
    var groups: [SimilarPhotoGroup] = []
    for i in 0..<hashed.count {
      if visited[i] { continue }
      var cluster = [hashed[i].rec]
      visited[i] = true
      let anchorHash = hashed[i].hash
      for j in (i + 1)..<hashed.count where !visited[j] {
        if ImagePerceptualHasher.hammingDistance(anchorHash, hashed[j].hash) <= 6 {
          cluster.append(hashed[j].rec)
          visited[j] = true
        }
      }
      if cluster.count >= 2 {
        cluster.sort { $0.size > $1.size }
        groups.append(SimilarPhotoGroup(id: "\(anchorHash)", files: cluster))
      }
    }
    return groups.sorted { $0.files.count > $1.files.count }
  }

  // MARK: - Detached Three-Pass Scanner

  private struct ScanResult {
    let totalFiles: Int
    let totalBytes: Int64
    let groups: [TrueDuplicateGroup]
    let largest: [ScannedFileRecord]
    let breakdown: [CategoryStorageSlice]
  }

  private nonisolated static func performScan(
    folder: URL,
    recursive: Bool,
    includeHidden: Bool,
    onProgress: @escaping @Sendable (String, Double) -> Void
  ) -> ScanResult {
    let fm = FileManager.default
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey,
      .isSymbolicLinkKey,
      .isDirectoryKey,
      .isPackageKey,
      .fileSizeKey,
      .contentModificationDateKey,
      .isHiddenKey,
    ]

    var records: [ScannedFileRecord] = []
    var bySize: [Int64: [ScannedFileRecord]] = [:]
    var catBytes: [StorageFileCategory: Int64] = [:]
    var catCounts: [StorageFileCategory: Int] = [:]
    var totalBytes: Int64 = 0

    func ingest(_ url: URL) {
      guard let values = try? url.resourceValues(forKeys: keys) else { return }
      if !includeHidden && (values.isHidden == true || url.lastPathComponent.hasPrefix(".")) { return }
      if values.isSymbolicLink == true || values.isDirectory == true || values.isPackage == true { return }
      guard values.isRegularFile == true else { return }
      let size = Int64(values.fileSize ?? 0)
      let mod = values.contentModificationDate ?? .distantPast
      let cat = StorageFileCategory.classify(url)
      let std = url.standardizedFileURL
      let rec = ScannedFileRecord(id: std.path, url: std, size: size, modified: mod, category: cat)
      records.append(rec)
      totalBytes += size
      catBytes[cat, default: 0] += size
      catCounts[cat, default: 0] += 1
      if size > 0 {
        bySize[size, default: []].append(rec)
      }
    }

    if recursive {
      var opts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
      if !includeHidden { opts.insert(.skipsHiddenFiles) }
      if let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: opts) {
        while let next = enumerator.nextObject() as? URL {
          if Task.isCancelled { break }
          ingest(next)
          if records.count % 250 == 0 {
            onProgress("Enumerated \(records.count) files…", 0.22)
          }
        }
      }
    } else {
      let opts: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
      if let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: opts) {
        for url in children {
          if Task.isCancelled { break }
          ingest(url)
        }
      }
    }

    let sizeCollisions = bySize.values.filter { $0.count >= 2 }
    let candidateCount = sizeCollisions.reduce(0) { $0 + $1.count }

    // Pass 2: Fast head+tail partial SHA-256 on same-size files
    onProgress("Checking \(candidateCount) same-size candidates…", 0.45)
    var byPartial: [String: [ScannedFileRecord]] = [:]
    var checked = 0
    for bucket in sizeCollisions {
      if Task.isCancelled { break }
      for rec in bucket {
        if Task.isCancelled { break }
        if let partial = partialSHA256(url: rec.url, size: rec.size) {
          byPartial["\(rec.size):\(partial)", default: []].append(rec)
        }
        checked += 1
        if checked % 50 == 0 {
          let frac = 0.45 + 0.20 * (Double(checked) / Double(max(1, candidateCount)))
          onProgress("Quick-hashing \(checked)/\(candidateCount)…", frac)
        }
      }
    }

    // Pass 3: Full streaming SHA-256 verification for exact byte-for-byte identity
    let partialCollisions = byPartial.values.filter { $0.count >= 2 }
    let fullTargetCount = partialCollisions.reduce(0) { $0 + $1.count }
    var byFullHash: [String: [ScannedFileRecord]] = [:]
    var hashed = 0
    for bucket in partialCollisions {
      if Task.isCancelled { break }
      for rec in bucket {
        if Task.isCancelled { break }
        if let digest = fullSHA256(url: rec.url) {
          byFullHash[digest, default: []].append(rec)
        }
        hashed += 1
        if hashed % 10 == 0 || hashed == fullTargetCount {
          let frac = 0.65 + 0.33 * (Double(hashed) / Double(max(1, fullTargetCount)))
          onProgress("Verifying SHA-256 (\(hashed)/\(fullTargetCount))…", frac)
        }
      }
    }

    let groups: [TrueDuplicateGroup] = byFullHash.compactMap { digest, files in
      guard files.count >= 2, let size = files.first?.size else { return nil }
      let sortedFiles = files.sorted { $0.modified < $1.modified }
      return TrueDuplicateGroup(id: digest, size: size, files: sortedFiles)
    }
    .sorted {
      if $0.reclaimableBytes != $1.reclaimableBytes { return $0.reclaimableBytes > $1.reclaimableBytes }
      return $0.files.count > $1.files.count
    }

    let largest = Array(records.sorted { $0.size > $1.size }.prefix(40))
    let breakdown = StorageFileCategory.allCases.compactMap { cat -> CategoryStorageSlice? in
      let b = catBytes[cat] ?? 0
      let c = catCounts[cat] ?? 0
      guard c > 0 else { return nil }
      return CategoryStorageSlice(category: cat, bytes: b, count: c)
    }
    .sorted { $0.bytes > $1.bytes }

    return ScanResult(
      totalFiles: records.count,
      totalBytes: totalBytes,
      groups: groups,
      largest: largest,
      breakdown: breakdown
    )
  }

  private nonisolated static func partialSHA256(url: URL, size: Int64) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    let sampleLen = 16_384
    if let head = try? handle.read(upToCount: sampleLen) {
      hasher.update(data: head)
    }
    if size > Int64(sampleLen * 2) {
      do {
        try handle.seek(toOffset: UInt64(size - Int64(sampleLen)))
        if let tail = try? handle.read(upToCount: sampleLen) {
          hasher.update(data: tail)
        }
      } catch {
        return nil
      }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private nonisolated static func fullSHA256(url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var hasher = SHA256()
    let chunkSize = 1 << 20 // 1 MB
    while true {
      if Task.isCancelled { return nil }
      guard let data = try? handle.read(upToCount: chunkSize), !data.isEmpty else { break }
      hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

// MARK: - Sheet UI

struct FolderStorageSheet: View {
  let folder: URL
  let onRefresh: () -> Void
  let onReveal: (URL) -> Void

  @Environment(\.dismiss) private var dismiss
  @StateObject private var scanner = FolderStorageScanner()
  @ObservedObject private var prefs = SidebarPreferences.shared
  @State private var tab: StorageTab = .duplicates
  @State private var confirmTrashAlert = false

  enum StorageTab: String, CaseIterable, Identifiable {
    case duplicates = "True Duplicates"
    case similar = "Similar Bursts"
    case storage = "Storage & Largest"
    var id: String { rawValue }
  }

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      Divider()
      summaryStrip
      Divider()

      if scanner.isScanning {
        scanningBody
      } else {
        switch tab {
        case .duplicates:
          duplicatesBody
        case .similar:
          similarBurstsBody
        case .storage:
          storageBody
        }
      }

      if let msg = scanner.lastActionMessage {
        Divider()
        HStack(spacing: 8) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
          Text(msg).font(prefs.font(12)).lineLimit(2)
          Spacer()
          Button("Dismiss") { scanner.lastActionMessage = nil }
            .buttonStyle(.borderless)
            .font(prefs.font(11.5))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
      }
    }
    .frame(minWidth: 780, idealWidth: 920, minHeight: 560, idealHeight: 680)
    .onAppear { scanner.scan(folder: folder) }
    .onDisappear { scanner.cancel() }
    .confirmationDialog(
      "Move \(scanner.selectedForTrash.count) True Duplicate\(scanner.selectedForTrash.count == 1 ? "" : "s") to Trash?",
      isPresented: $confirmTrashAlert,
      titleVisibility: .visible
    ) {
      Button("Move to Trash (\(ByteCountFormatter.string(fromByteCount: scanner.selectedBytesToTrash, countStyle: .file)))", role: .destructive) {
        let outcome = scanner.trashSelectedDuplicates()
        if outcome.trashed > 0 { onRefresh() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Files are verified byte-for-byte identical (SHA-256) and moved safely to the macOS Trash. At least one original copy is kept in every group.")
    }
  }

  private var headerBar: some View {
    HStack(spacing: 12) {
      Image(systemName: "internaldrive")
        .font(.system(size: prefs.scaled(18), weight: .medium))
        .foregroundStyle(prefs.resolvedTheme.accent)
      VStack(alignment: .leading, spacing: 2) {
        Text("Storage & True Duplicates")
          .font(prefs.font(15, weight: .semibold))
        Text((folder.path as NSString).abbreviatingWithTildeInPath)
          .font(prefs.monoFont(11.5))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      Toggle("Include Subfolders", isOn: $scanner.includeSubfolders)
        .toggleStyle(.checkbox)
        .font(prefs.font(12))
        .onChange(of: scanner.includeSubfolders) { _, _ in scanner.scan(folder: folder) }
      Button {
        scanner.scan(folder: folder)
      } label: {
        Label("Rescan", systemImage: "arrow.clockwise")
      }
      .buttonStyle(.bordered)
      .controlSize(prefs.controlSize)
      .disabled(scanner.isScanning)
      Button("Done") { dismiss() }
        .buttonStyle(.borderedProminent)
        .controlSize(prefs.controlSize)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
  }

  private var summaryStrip: some View {
    HStack(spacing: 16) {
      Picker("View", selection: $tab) {
        ForEach(StorageTab.allCases) { item in
          Text(item.rawValue).tag(item)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(width: max(390, prefs.scaled(420)))
      .onChange(of: tab) { _, newTab in
        if newTab == .similar && scanner.similarPhotoGroups.isEmpty && !scanner.isScanningSimilar {
          scanner.scanSimilarPhotos(in: folder)
        }
      }

      Spacer()

      metricPill(label: "Scanned", value: "\(scanner.totalFilesScanned) files · \(ByteCountFormatter.string(fromByteCount: scanner.totalBytesScanned, countStyle: .file))")
      metricPill(
        label: "Reclaimable",
        value: "\(scanner.duplicateGroups.count) groups · \(ByteCountFormatter.string(fromByteCount: scanner.totalReclaimableBytes, countStyle: .file))",
        tint: scanner.totalReclaimableBytes > 0 ? .orange : .secondary
      )
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(Color.primary.opacity(0.025))
  }

  private func metricPill(label: String, value: String, tint: Color = .primary) -> some View {
    VStack(alignment: .trailing, spacing: 1) {
      Text(label.uppercased())
        .font(prefs.font(10, weight: .semibold))
        .foregroundStyle(.secondary)
      Text(value)
        .font(prefs.monoFont(12, weight: .semibold))
        .foregroundStyle(tint)
    }
  }

  private var scanningBody: some View {
    VStack(spacing: 14) {
      Spacer()
      ProgressView(value: scanner.progress)
        .frame(width: 340)
      Text(scanner.phase)
        .font(prefs.font(13, weight: .medium))
        .foregroundStyle(.secondary)
      Text("Pass 1: Size Grouping → Pass 2: Quick Head/Tail Hash → Pass 3: Full SHA-256")
        .font(prefs.font(11.5))
        .foregroundStyle(.tertiary)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private var duplicatesBody: some View {
    if scanner.duplicateGroups.isEmpty {
      VStack(spacing: 10) {
        Spacer()
        Image(systemName: "checkmark.seal")
          .font(.system(size: prefs.scaled(34), weight: .light))
          .foregroundStyle(.mint)
        Text("No True Duplicates Found")
          .font(prefs.font(15, weight: .semibold))
        Text(scanner.includeSubfolders
             ? "Every file in this folder tree has unique SHA-256 content."
             : "No byte-identical files in this folder. Enable “Include Subfolders” above to scan nested directories.")
          .font(prefs.font(12.5))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 440)
        Spacer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Text("Auto-Keep Rule:")
            .font(prefs.font(12, weight: .medium))
            .foregroundStyle(.secondary)
          Picker("Keep Rule", selection: Binding(
            get: { scanner.keepPolicy },
            set: { scanner.applyKeepPolicy($0) }
          )) {
            ForEach(DuplicateKeepPolicy.allCases) { p in
              Text(p.rawValue).tag(p)
            }
          }
          .labelsHidden()
          .frame(width: max(180, prefs.scaled(190)))

          Spacer()

          if !scanner.selectedForTrash.isEmpty {
            Text("\(scanner.selectedForTrash.count) selected · \(ByteCountFormatter.string(fromByteCount: scanner.selectedBytesToTrash, countStyle: .file))")
              .font(prefs.monoFont(12, weight: .medium))
              .foregroundStyle(.orange)
          }

          Button(role: .destructive) {
            confirmTrashAlert = true
          } label: {
            Label("Move Selected to Trash", systemImage: "trash")
          }
          .buttonStyle(.borderedProminent)
          .tint(.red)
          .controlSize(prefs.controlSize)
          .disabled(scanner.selectedForTrash.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        Divider()

        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(scanner.duplicateGroups) { group in
              duplicateGroupSection(group)
            }
          }
          .padding(18)
        }
      }
    }
  }

  private func duplicateGroupSection(_ group: TrueDuplicateGroup) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("\(group.files.count) identical copies")
          .font(prefs.font(13, weight: .semibold))
        Text("· \(ByteCountFormatter.string(fromByteCount: group.size, countStyle: .file)) each")
          .font(prefs.monoFont(12))
          .foregroundStyle(.secondary)
        Text("· Save \(ByteCountFormatter.string(fromByteCount: group.reclaimableBytes, countStyle: .file))")
          .font(prefs.monoFont(12, weight: .medium))
          .foregroundStyle(.orange)
        Spacer()
        Text("SHA-256 \(group.id.prefix(10))…")
          .font(prefs.monoFont(11))
          .foregroundStyle(.tertiary)
      }

      VStack(spacing: 4) {
        ForEach(group.files) { rec in
          let markedForTrash = scanner.selectedForTrash.contains(rec.url)
          HStack(spacing: 10) {
            Button {
              scanner.toggleSelection(for: rec.url, in: group)
            } label: {
              Image(systemName: markedForTrash ? "trash.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: prefs.scaled(16)))
                .foregroundStyle(markedForTrash ? .red : .mint)
                .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(markedForTrash ? "Marked to Trash — click to Keep" : "Keeping Original — click to Trash")

            Image(nsImage: NSWorkspace.shared.icon(forFile: rec.url.path))
              .resizable()
              .frame(width: prefs.scaled(20), height: prefs.scaled(20))

            VStack(alignment: .leading, spacing: 1) {
              Text(rec.name)
                .font(prefs.font(12.5, weight: markedForTrash ? .regular : .semibold))
                .strikethrough(markedForTrash, color: .secondary)
                .foregroundStyle(markedForTrash ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
              Text(relativePath(of: rec.url))
                .font(prefs.monoFont(11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }

            Spacer()

            Text(markedForTrash ? "TRASH" : "KEEP")
              .font(prefs.font(10.5, weight: .semibold))
              .foregroundStyle(markedForTrash ? .red : .mint)
              .padding(.horizontal, 7)
              .padding(.vertical, 2)
              .background((markedForTrash ? Color.red : Color.mint).opacity(0.12), in: Capsule())

            Text(rec.modified.formatted(date: .abbreviated, time: .shortened))
              .font(prefs.monoFont(11))
              .foregroundStyle(.secondary)
              .frame(width: max(130, prefs.scaled(140)), alignment: .trailing)

            Button {
              quickPreview(rec.url)
            } label: {
              Image(systemName: "eye")
                .font(.system(size: prefs.scaled(13)))
                .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quick Preview")

            Button {
              onReveal(rec.url)
              dismiss()
            } label: {
              Image(systemName: "arrow.right.circle")
                .font(.system(size: prefs.scaled(14)))
                .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Reveal in Barista Files")
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(markedForTrash ? Color.red.opacity(0.05) : Color.primary.opacity(0.03))
          )
        }
      }
      Divider().padding(.top, 4)
    }
  }

  @ViewBuilder
  private var similarBurstsBody: some View {
    if scanner.isScanningSimilar {
      VStack(spacing: 12) {
        Spacer()
        ProgressView().controlSize(.regular)
        Text("Computing 64-bit perceptual dHashes to detect similar burst photos…")
          .font(prefs.font(13))
          .foregroundStyle(.secondary)
        Spacer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if scanner.similarPhotoGroups.isEmpty {
      VStack(spacing: 10) {
        Spacer()
        Image(systemName: "photo.on.rectangle.angled")
          .font(.system(size: prefs.scaled(32), weight: .light))
          .foregroundStyle(.mint)
        Text("No Similar Burst Photos Found")
          .font(prefs.font(15, weight: .semibold))
        Text("All scanned images have distinct visual compositions (dHash Hamming distance > 6).")
          .font(prefs.font(12.5))
          .foregroundStyle(.secondary)
        Button("Scan Again") { scanner.scanSimilarPhotos(in: folder) }
          .buttonStyle(.bordered)
          .controlSize(prefs.controlSize)
        Spacer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          ForEach(scanner.similarPhotoGroups) { group in
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text("\(group.files.count) visually similar photos")
                  .font(prefs.font(13, weight: .semibold))
                Text("· Sorted largest first")
                  .font(prefs.font(11.5))
                  .foregroundStyle(.secondary)
                Spacer()
              }
              ForEach(group.files) { rec in
                HStack(spacing: 10) {
                  Image(nsImage: NSWorkspace.shared.icon(forFile: rec.url.path))
                    .resizable()
                    .frame(width: prefs.scaled(20), height: prefs.scaled(20))
                  VStack(alignment: .leading, spacing: 1) {
                    Text(rec.name)
                      .font(prefs.font(12.5, weight: .medium))
                      .lineLimit(1)
                      .truncationMode(.middle)
                    Text(relativePath(of: rec.url))
                      .font(prefs.monoFont(11))
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }
                  Spacer()
                  Text(ByteCountFormatter.string(fromByteCount: rec.size, countStyle: .file))
                    .font(prefs.monoFont(11.5))
                    .foregroundStyle(.secondary)
                  Button { quickPreview(rec.url) } label: {
                    Image(systemName: "eye")
                      .font(.system(size: prefs.scaled(13)))
                      .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                  }
                  .buttonStyle(.plain)
                  .help("Quick Preview")
                  Button {
                    if scanner.trashSingleFile(rec) { onRefresh() }
                  } label: {
                    Image(systemName: "trash")
                      .font(.system(size: prefs.scaled(13)))
                      .foregroundStyle(.red.opacity(0.85))
                      .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                  }
                  .buttonStyle(.plain)
                  .help("Move to Trash")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
              }
              Divider().padding(.top, 4)
            }
          }
        }
        .padding(18)
      }
    }
  }

  private func quickPreview(_ url: URL) {
    if ViewerKind.of(url) != nil {
      _ = ViewerController.shared.open(url)
    } else {
      NSWorkspace.shared.open(url)
    }
  }

  private var storageBody: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if !scanner.categoryBreakdown.isEmpty && scanner.totalBytesScanned > 0 {
          VStack(alignment: .leading, spacing: 8) {
            Text("Space by File Type")
              .font(prefs.font(13, weight: .semibold))
            GeometryReader { geo in
              HStack(spacing: 2) {
                ForEach(scanner.categoryBreakdown) { slice in
                  let ratio = max(0.015, Double(slice.bytes) / Double(max(1, scanner.totalBytesScanned)))
                  RoundedRectangle(cornerRadius: 4)
                    .fill(slice.category.color)
                    .frame(width: max(4, geo.size.width * ratio))
                    .help("\(slice.category.rawValue): \(ByteCountFormatter.string(fromByteCount: slice.bytes, countStyle: .file)) (\(slice.count) files)")
                }
              }
            }
            .frame(height: 16)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: max(170, prefs.scaled(180))), spacing: 10)], spacing: 8) {
              ForEach(scanner.categoryBreakdown) { slice in
                HStack(spacing: 8) {
                  Circle().fill(slice.category.color).frame(width: 9, height: 9)
                  Text(slice.category.rawValue).font(prefs.font(12, weight: .medium))
                  Spacer()
                  Text(ByteCountFormatter.string(fromByteCount: slice.bytes, countStyle: .file))
                    .font(prefs.monoFont(11.5))
                    .foregroundStyle(.secondary)
                  Text("(\(slice.count))")
                    .font(prefs.font(11))
                    .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
              }
            }
          }
          Divider()
        }

        VStack(alignment: .leading, spacing: 8) {
          Text("Largest Files (\(scanner.largestFiles.count))")
            .font(prefs.font(13, weight: .semibold))
          if scanner.largestFiles.isEmpty {
            Text("No files found in this folder.")
              .font(prefs.font(12.5))
              .foregroundStyle(.secondary)
          } else {
            ForEach(scanner.largestFiles) { rec in
              HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: rec.url.path))
                  .resizable()
                  .frame(width: prefs.scaled(20), height: prefs.scaled(20))
                VStack(alignment: .leading, spacing: 1) {
                  Text(rec.name)
                    .font(prefs.font(12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                  Text(relativePath(of: rec.url))
                    .font(prefs.monoFont(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: rec.size, countStyle: .file))
                  .font(prefs.monoFont(12, weight: .semibold))
                  .frame(width: max(84, prefs.scaled(90)), alignment: .trailing)
                Button {
                  quickPreview(rec.url)
                } label: {
                  Image(systemName: "eye")
                    .font(.system(size: prefs.scaled(13)))
                    .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Quick Preview")
                Button {
                  onReveal(rec.url)
                  dismiss()
                } label: {
                  Image(systemName: "arrow.right.circle")
                    .font(.system(size: prefs.scaled(14)))
                    .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Reveal in Barista Files")

                Button {
                  if scanner.trashSingleFile(rec) { onRefresh() }
                } label: {
                  Image(systemName: "trash")
                    .font(.system(size: prefs.scaled(13)))
                    .foregroundStyle(.red.opacity(0.85))
                    .frame(width: max(28, prefs.scaled(28)), height: max(28, prefs.scaled(28)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Move to Trash")
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
            }
          }
        }
      }
      .padding(18)
    }
  }

  private func relativePath(of url: URL) -> String {
    let base = folder.standardizedFileURL.path
    let full = url.deletingLastPathComponent().standardizedFileURL.path
    if full == base { return "./" }
    if full.hasPrefix(base + "/") {
      return "./" + String(full.dropFirst(base.count + 1))
    }
    return (full as NSString).abbreviatingWithTildeInPath
  }
}
