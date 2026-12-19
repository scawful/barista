import AppKit
import ImageIO
import SwiftUI

enum SequenceClipRole: String, Codable, CaseIterable, Identifiable {
  case auto = "auto"
  case motionBase = "motion_base"
  case styleRef = "style_ref"
  case subjectRef = "subject_ref"
  case keyframe = "keyframe"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .auto: return "Auto"
    case .motionBase: return "Motion Base"
    case .styleRef: return "Style / Grade"
    case .subjectRef: return "Subject Ref"
    case .keyframe: return "Keyframe"
    }
  }
}

struct SequenceClipMeta: Codable, Equatable {
  var role: SequenceClipRole = .auto
  var trimStart: Double? = nil
  var trimEnd: Double? = nil
  var bridgePrompt: String = ""
}

struct SpotRegion: Codable, Identifiable, Equatable {
  var id: String = UUID().uuidString
  var x: Double
  var y: Double
  var w: Double
  var h: Double
  var startSec: Double? = nil
  var endSec: Double? = nil
  var prompt: String = ""
  var feather: Double = 0.14

  var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
  var isValid: Bool { w >= 0.02 && h >= 0.02 }

  func toConfigDict() -> [String: Any] {
    var d: [String: Any] = ["x": x, "y": y, "w": w, "h": h, "feather": feather, "prompt": prompt]
    if let s = startSec, s >= 0 { d["start"] = s }
    if let e = endSec, e > (startSec ?? 0) { d["end"] = e }
    return d
  }
}

/// Fast 64-bit difference hash for near-duplicate photo clustering in Barista Files storage manager.
enum ImagePerceptualHasher {
  nonisolated static func dHash(of cgImage: CGImage) -> UInt64? {
    let w = 9, h = 8
    var pixels = [UInt8](repeating: 0, count: w * h)
    guard let ctx = CGContext(
      data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    var hash: UInt64 = 0
    var bit = 0
    for row in 0..<h {
      let rowStart = row * w
      for col in 0..<(w - 1) {
        if pixels[rowStart + col] > pixels[rowStart + col + 1] { hash |= (UInt64(1) << UInt64(bit)) }
        bit += 1
      }
    }
    return hash
  }

  nonisolated static func dHash(url: URL) -> UInt64? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 64,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return dHash(of: cg)
  }

  nonisolated static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
    (a ^ b).nonzeroBitCount
  }
}

/// Lightweight media entry for Barista View's inline Enhance drawer & recent outputs.
/// Full AI photo/video synthesis, LoRA training, projects, and recipes live in standalone Kino.app.
struct AIMediaEntry: Codable, Identifiable, Equatable {
  let id: String
  let createdAt: String
  let kind: String
  let outputPath: String
  let sourcePath: String
  let engine: String
  let node: String
  let preset: String
  let scale: Int
  let prompt: String
  let seed: Int
  let width: Int
  let height: Int
  let elapsedMs: Int

  enum CodingKeys: String, CodingKey {
    case id, kind, engine, node, preset, scale, prompt, seed, width, height
    case createdAt = "created_at"
    case outputPath = "output_path"
    case sourcePath = "source_path"
    case elapsedMs = "elapsed_ms"
  }

  init(id: String = UUID().uuidString, createdAt: String = "", kind: String, outputPath: String,
       sourcePath: String = "", engine: String = "", node: String = "local", preset: String = "",
       scale: Int = 1, prompt: String = "", seed: Int = 0, width: Int = 0, height: Int = 0, elapsedMs: Int = 0) {
    self.id = id
    self.createdAt = createdAt
    self.kind = kind
    self.outputPath = outputPath
    self.sourcePath = sourcePath
    self.engine = engine
    self.node = node
    self.preset = preset
    self.scale = scale
    self.prompt = prompt
    self.seed = seed
    self.width = width
    self.height = height
    self.elapsedMs = elapsedMs
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
    createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    kind = (try? c.decode(String.self, forKey: .kind)) ?? "enhance_image"
    outputPath = (try? c.decode(String.self, forKey: .outputPath)) ?? ""
    sourcePath = (try? c.decode(String.self, forKey: .sourcePath)) ?? ""
    engine = (try? c.decode(String.self, forKey: .engine)) ?? ""
    node = (try? c.decode(String.self, forKey: .node)) ?? "local"
    preset = (try? c.decode(String.self, forKey: .preset)) ?? ""
    scale = (try? c.decode(Int.self, forKey: .scale)) ?? 1
    prompt = (try? c.decode(String.self, forKey: .prompt)) ?? ""
    seed = (try? c.decode(Int.self, forKey: .seed)) ?? 0
    width = (try? c.decode(Int.self, forKey: .width)) ?? 0
    height = (try? c.decode(Int.self, forKey: .height)) ?? 0
    elapsedMs = (try? c.decode(Int.self, forKey: .elapsedMs)) ?? 0
  }

  var outputURL: URL { URL(fileURLWithPath: outputPath) }
  var sourceURL: URL? { sourcePath.isEmpty ? nil : URL(fileURLWithPath: sourcePath) }
  var isVideo: Bool { kind == "enhance_video" || kind == "gen_video" || ViewerKind.of(outputURL) == .video }
  var isGenerated: Bool { kind == "gen_image" || kind == "gen_video" }

  var badgeTitle: String {
    switch kind {
    case "enhance_image": return scale > 1 ? "ENHANCE \(scale)×" : "RESTORE"
    case "enhance_video": return scale > 1 ? "VIDEO \(scale)×" : "VIDEO AI"
    case "gen_image": return "GEN IMAGE"
    case "gen_video": return "GEN VIDEO"
    default: return "STUDIO"
    }
  }

  var badgeColor: Color {
    switch kind {
    case "enhance_image": return .mint
    case "enhance_video": return .cyan
    case "gen_image": return .purple
    case "gen_video": return .orange
    default: return .accentColor
    }
  }
}

/// Lightweight studio folder & index store shared with Barista View's quick Enhance drawer.
final class AIMediaLibraryStore: ObservableObject {
  static let shared = AIMediaLibraryStore()

  static var studioFolder: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Pictures/Kino Studio", isDirectory: true)
  }

  static var legacyStudioFolder: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Pictures/Barista AI Studio", isDirectory: true)
  }

  static var indexURLs: [URL] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return [
      home.appendingPathComponent(".local/state/kino/library.json"),
      home.appendingPathComponent(".local/state/barista/ai_studio.json"),
    ]
  }

  @Published private(set) var items: [AIMediaEntry] = []

  private init() {
    refresh()
  }

  func ensureStudioFolder() -> URL {
    let dir = Self.studioFolder
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  func refresh() {
    DispatchQueue.global(qos: .userInitiated).async {
      let fm = FileManager.default
      var entries: [AIMediaEntry] = []
      var knownPaths = Set<String>()

      for idxURL in Self.indexURLs {
        if let data = try? Data(contentsOf: idxURL),
           let decoded = try? JSONDecoder().decode([AIMediaEntry].self, from: data) {
          for item in decoded where !item.outputPath.isEmpty && fm.fileExists(atPath: item.outputPath) {
            let std = item.outputURL.standardizedFileURL.path
            if knownPaths.insert(std).inserted { entries.append(item) }
          }
        }
      }

      for folder in [Self.studioFolder, Self.legacyStudioFolder] {
        if let files = try? fm.contentsOfDirectory(
          at: folder,
          includingPropertiesForKeys: [.contentModificationDateKey],
          options: [.skipsHiddenFiles]
        ) {
          let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
          }
          for file in sorted {
            guard let kind = ViewerKind.of(file), kind.isMedia else { continue }
            let std = file.standardizedFileURL.path
            guard knownPaths.insert(std).inserted else { continue }
            entries.append(AIMediaEntry(
              id: std,
              kind: kind == .video ? "gen_video" : "gen_image",
              outputPath: std,
              engine: "Kino Studio"
            ))
          }
        }
      }

      DispatchQueue.main.async { self.items = entries }
    }
  }
}

/// Lightweight launch bridge shown only if a legacy `.studio` tab is reopened in Barista Files.
struct AIMediaStudioView: View {
  var onRevealInFiles: ((URL) -> Void)? = nil

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "film.stack")
        .font(.system(size: 40, weight: .regular))
        .foregroundStyle(.secondary)
      Text("AI Media Studio Moved to Kino")
        .font(.title3.weight(.semibold))
      Text("Image/video generation, Subject LoRAs, projects, and render recipes now run in standalone Kino.app so Barista Files stays fast and lean.")
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
      HStack(spacing: 10) {
        Button {
          KinoHandoff.open(AIMediaStudioQueue.shared.stagedURLs)
        } label: {
          Label("Open Kino", systemImage: "arrow.up.forward.app")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)

        Button {
          let dir = AIMediaLibraryStore.shared.ensureStudioFolder()
          if let onRevealInFiles { onRevealInFiles(dir) }
          else { NSWorkspace.shared.activateFileViewerSelecting([dir]) }
        } label: {
          Label("Browse Studio Renders", systemImage: "folder")
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
