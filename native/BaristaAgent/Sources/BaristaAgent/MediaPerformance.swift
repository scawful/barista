import AVFoundation
import AppKit
import CryptoKit
import Darwin
import Foundation

/// Memory and concurrency scaling profiles for media viewing and browsing.
/// Higher profiles scale dynamically with the Mac's physical RAM and core count
/// so dozens of simultaneous videos and high-res pictures stay responsive.
enum MemoryProfile: String, CaseIterable, Identifiable, Codable {
  case low, balanced, high, maximum

  var id: String { rawValue }

  var title: String {
    switch self {
    case .low: return "Eco (Low Memory)"
    case .balanced: return "Balanced"
    case .high: return "High Performance"
    case .maximum: return "Maximum (Scale to RAM)"
    }
  }

  var summary: String {
    switch self {
    case .low: return "8 active videos, compact caches"
    case .balanced: return "16 active videos, 512 MB thumbnails"
    case .high: return "32 active videos, 1 GB thumbnails, fast decode"
    case .maximum: return "Unlimited videos, scales caches to system RAM"
    }
  }

  /// Default active decoder slot limit when `viewerMaxActiveVideos == 0` (Auto).
  /// `0` means unlimited (no LRU pool eviction).
  var defaultMaxActiveVideos: Int {
    switch self {
    case .low: return 8
    case .balanced: return 16
    case .high: return 32
    case .maximum: return 0
    }
  }

  /// Concurrent image decode operations on `MediaState.decodeQueue`.
  var decodeConcurrency: Int {
    let cores = max(2, ProcessInfo.processInfo.activeProcessorCount)
    switch self {
    case .low: return 2
    case .balanced: return min(4, cores)
    case .high: return max(4, min(8, cores / 2 + 2))
    case .maximum: return max(6, cores - 1)
    }
  }

  /// Thumbnail cache byte budget, scaled safely against physical RAM.
  var thumbnailCacheBytes: Int {
    let ram = Int(min(UInt64(Int.max / 2), ProcessInfo.processInfo.physicalMemory))
    switch self {
    case .low: return 128 << 20
    case .balanced: return 512 << 20
    case .high: return min(1024 << 20, max(512 << 20, ram / 12))
    case .maximum: return min(4096 << 20, max(1024 << 20, ram / 4))
    }
  }

  var thumbnailCacheCount: Int {
    switch self {
    case .low: return 1200
    case .balanced: return 4000
    case .high: return 8000
    case .maximum: return 20000
    }
  }

  /// Seconds of forward buffer per `AVPlayerItem`, throttled smoothly as
  /// simultaneous active video counts grow.
  func forwardBufferDuration(activeVideos: Int) -> TimeInterval {
    switch self {
    case .low:
      return activeVideos > 6 ? 1.0 : 1.5
    case .balanced:
      return activeVideos > 12 ? 1.5 : 3.0
    case .high:
      if activeVideos > 24 { return 1.5 }
      return activeVideos > 10 ? 2.5 : 5.0
    case .maximum:
      if activeVideos > 36 { return 2.5 }
      return activeVideos > 16 ? 4.0 : 8.0
    }
  }

  /// Grace period before an occluded (off-space) viewer window suspends its decoders.
  var suspendDelay: TimeInterval {
    switch self {
    case .low: return 15
    case .balanced: return 60
    case .high: return 180
    case .maximum: return 600
    }
  }

  /// Maximum base decode pixels per tile when sharing a window with > 4 tiles.
  func multiTileBasePixels(screenPixels: CGFloat) -> CGFloat {
    switch self {
    case .low: return min(screenPixels, 1024)
    case .balanced: return min(screenPixels, 1600)
    case .high: return min(screenPixels, 2560)
    case .maximum: return screenPixels
    }
  }

  /// Disk cache budget for remuxed / hardware-transcoded non-AVFoundation videos.
  var videoBridgeCacheBytes: Int64 {
    switch self {
    case .low: return 512 << 20
    case .balanced: return 2 << 30
    case .high: return 4 << 30
    case .maximum: return 8 << 30
    }
  }
}

/// Manages macOS process priority, I/O priority, App Nap suppression, and
/// live memory telemetry so active media viewing and file browsing stay fast
/// even when heavy background jobs are running.
final class PerformanceController: ObservableObject {
  static let shared = PerformanceController()

  @Published private(set) var priorityActive = false
  @Published private(set) var residentMemoryBytes: UInt64 = 0
  @Published private(set) var physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory

  private var activityToken: NSObjectProtocol?
  private var videoPlaybackToken: NSObjectProtocol?
  private var observers: [NSObjectProtocol] = []
  private var started = false

  private init() {}

  func start() {
    guard !started else { return }
    started = true
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        self?.refreshActivity()
      },
      center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
        self?.refreshActivity()
      },
    ]
    applyProfile(ViewerPreferences.shared.memoryProfile,
                 maxActiveVideos: ViewerPreferences.shared.maxActiveVideos,
                 priorityBoost: ViewerPreferences.shared.priorityBoost)
    refreshTelemetry()
  }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
    endActivities()
  }

  func applyProfile(_ profile: MemoryProfile, maxActiveVideos: Int, priorityBoost: Bool) {
    let effectiveLimit: Int
    if maxActiveVideos < 0 {
      effectiveLimit = 0 // Unlimited
    } else if maxActiveVideos > 0 {
      effectiveLimit = maxActiveVideos
    } else {
      effectiveLimit = profile.defaultMaxActiveVideos
    }
    MediaPlayerPool.shared.setLimit(effectiveLimit)
    MediaState.configureDecodeQueue(concurrency: profile.decodeConcurrency, highPriority: priorityBoost)
    GalleryThumbnails.shared.configure(countLimit: profile.thumbnailCacheCount,
                                       byteLimit: profile.thumbnailCacheBytes)
    FileIcons.shared.configure(countLimit: max(2000, profile.thumbnailCacheCount),
                               byteLimit: max(128 << 20, profile.thumbnailCacheBytes / 2),
                               highPriority: priorityBoost)
    VideoFormatBridge.shared.maxCacheBytes = profile.videoBridgeCacheBytes
    refreshActivity(priorityBoost: priorityBoost)
    refreshTelemetry()
  }

  /// Engages or releases macOS scheduling & disk I/O priority based on whether
  /// Barista is actively viewing/browsing or playing videos, honoring the user's
  /// `BackgroundPolicy` so unfocused apps yield smoothly when requested.
  func refreshActivity(priorityBoost: Bool = ViewerPreferences.shared.priorityBoost) {
    let fleet = MediaFleetState.shared
    let policy = ViewerPreferences.shared.backgroundPolicy
    let hasVisibleViewer = ViewerController.shared.hasVisibleViewerWindow
    let hasVisibleBrowser = BrowserController.shared.browserWindows.contains { $0.isVisible && !$0.isMiniaturized }
    let hasPlayingVideo = fleet.playingCount > 0
    let activeViewing: Bool
    if NSApp.isActive {
      activeViewing = true
    } else {
      switch policy {
      case .pauseUnfocused:
        activeViewing = false
      case .smart:
        activeViewing = hasPlayingVideo
      case .keepPlaying:
        activeViewing = hasPlayingVideo || hasVisibleViewer || hasVisibleBrowser
      }
    }

    if priorityBoost && activeViewing {
      if activityToken == nil {
        activityToken = ProcessInfo.processInfo.beginActivity(
          options: [.userInitiated, .latencyCritical, .automaticTerminationDisabled, .suddenTerminationDisabled],
          reason: "Barista active media viewing and file browsing"
        )
      }
      // Elevate disk I/O priority so media streams and directory scans win over background tasks.
      _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_IMPORTANT)
      pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
      if !priorityActive { priorityActive = true }
    } else {
      if let token = activityToken {
        ProcessInfo.processInfo.endActivity(token)
        activityToken = nil
      }
      _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_STANDARD)
      if priorityActive { priorityActive = false }
    }

    if hasPlayingVideo {
      if videoPlaybackToken == nil {
        videoPlaybackToken = ProcessInfo.processInfo.beginActivity(
          options: [.idleDisplaySleepDisabled, .userInitiated],
          reason: "Barista active video playback"
        )
      }
    } else if let token = videoPlaybackToken {
      ProcessInfo.processInfo.endActivity(token)
      videoPlaybackToken = nil
    }
  }

  private func endActivities() {
    if let token = activityToken {
      ProcessInfo.processInfo.endActivity(token)
      activityToken = nil
    }
    if let token = videoPlaybackToken {
      ProcessInfo.processInfo.endActivity(token)
      videoPlaybackToken = nil
    }
    _ = setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_STANDARD)
  }

  func refreshTelemetry() {
    residentMemoryBytes = Self.currentResidentMemoryBytes()
    physicalMemoryBytes = ProcessInfo.processInfo.physicalMemory
  }

  func flushCaches() {
    GalleryThumbnails.shared.removeAll()
    FileIcons.shared.removeAll()
    ViewerController.shared.shedBackgroundMemory()
    refreshTelemetry()
  }

  /// Resident memory footprint of this process via `mach_task_basic_info`.
  static func currentResidentMemoryBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
      }
    }
    return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
  }

  var formattedMemoryUsage: String {
    let used = ByteCountFormatter.string(fromByteCount: Int64(residentMemoryBytes), countStyle: .memory)
    let total = ByteCountFormatter.string(fromByteCount: Int64(physicalMemoryBytes), countStyle: .memory)
    return "\(used) / \(total) RAM"
  }
}

/// Bridges non-AVFoundation video containers (MKV, WebM, AVI, FLV, WMV, TS,
/// OGV, MPEG, MXF, etc.) to native macOS VideoToolbox/AVFoundation playback via
/// instant lossless remux (`-c:v copy`) or Apple Silicon VideoToolbox hardware
/// transcode, backed by a content-addressed LRU disk cache.
final class VideoFormatBridge: @unchecked Sendable {
  static let shared = VideoFormatBridge()

  /// Video container extensions supported via FFmpeg remux / VideoToolbox bridge.
  static let extendedExtensions: Set<String> = [
    "mkv", "webm", "avi", "flv", "wmv", "asf", "ogv", "mpg", "mpeg",
    "m2ts", "mts", "ts", "vob", "mxf", "f4v", "divx", "rm", "rmvb",
    "3gp", "3g2", "m2v", "m4v", "mp4", "mov",
  ]

  /// Extensions outside Apple's built-in `AVURLAsset.audiovisualTypes()` that
  /// require the bridge for playback.
  static let bridgedOnlyExtensions: Set<String> = [
    "mkv", "webm", "avi", "flv", "wmv", "asf", "ogv", "mpg", "mpeg",
    "m2ts", "mts", "ts", "vob", "mxf", "f4v", "divx", "rm", "rmvb",
  ]

  /// Codecs AVFoundation plays directly inside an MP4 container with zero re-encode.
  private static let nativeVideoCodecs: Set<String> = ["h264", "hevc", "h265", "prores", "mpeg4"]
  private static let nativeAudioCodecs: Set<String> = ["aac", "mp3", "alac", "ac3", "eac3", "flac"]

  struct ProbeInfo: Sendable {
    var width: Int = 0
    var height: Int = 0
    var fps: Double = 30
    var duration: Double = 0
    var videoCodec: String = ""
    var audioCodec: String = ""

    var size: CGSize? {
      width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
    }
  }

  let cacheDirectory: URL
  var maxCacheBytes: Int64 = 4 << 30
  private let lock = NSLock()
  private var inFlight: [String: Task<URL, Error>] = [:]

  /// Resolved path to `ffmpeg`, or nil if unavailable.
  static let ffmpegPath: String? = {
    let env = ProcessInfo.processInfo.environment
    if let override = env["BARISTA_FFMPEG_BIN"], !override.isEmpty {
      return FileManager.default.isExecutableFile(atPath: override) ? override : nil
    }
    return ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
      .first { FileManager.default.isExecutableFile(atPath: $0) }
  }()

  /// Resolved path to `ffprobe`, or nil if unavailable.
  static let ffprobePath: String? = {
    let env = ProcessInfo.processInfo.environment
    if let override = env["BARISTA_FFPROBE_BIN"], !override.isEmpty {
      return FileManager.default.isExecutableFile(atPath: override) ? override : nil
    }
    return ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"]
      .first { FileManager.default.isExecutableFile(atPath: $0) }
  }()

  static var isAvailable: Bool { ffmpegPath != nil }

  init(cacheDirectory: URL? = nil) {
    if let cacheDirectory {
      self.cacheDirectory = cacheDirectory
    } else {
      let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSTemporaryDirectory())
      self.cacheDirectory = caches.appendingPathComponent("barista-agent/video-bridge", isDirectory: true)
    }
  }

  /// True when `url` is a video extension that requires FFmpeg bridging rather than direct AVFoundation open.
  static func needsBridge(_ url: URL) -> Bool {
    bridgedOnlyExtensions.contains(url.pathExtension.lowercased())
  }

  /// Fast `ffprobe` metadata read for any video container.
  func probe(_ url: URL) -> ProbeInfo? {
    guard let ffprobe = Self.ffprobePath else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffprobe)
    process.arguments = [
      "-v", "error",
      "-print_format", "json",
      "-show_format",
      "-show_streams",
      url.path,
    ]
    if ViewerPreferences.shared.priorityBoost { process.qualityOfService = .userInteractive }
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return nil
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }

    var info = ProbeInfo()
    if let format = json["format"] as? [String: Any],
       let durStr = format["duration"] as? String, let dur = Double(durStr), dur.isFinite {
      info.duration = dur
    }
    if let streams = json["streams"] as? [[String: Any]] {
      for stream in streams {
        let codecType = stream["codec_type"] as? String ?? ""
        let codecName = (stream["codec_name"] as? String ?? "").lowercased()
        if codecType == "video", info.width == 0 {
          info.width = stream["width"] as? Int ?? 0
          info.height = stream["height"] as? Int ?? 0
          // Respect rotation tags (e.g. phone videos in MKV/WebM).
          if let sideData = stream["side_data_list"] as? [[String: Any]] {
            for entry in sideData {
              if let rot = entry["rotation"] as? Int, abs(rot) == 90 || abs(rot) == 270 {
                swap(&info.width, &info.height)
              }
            }
          }
          info.videoCodec = codecName
          if let rate = stream["avg_frame_rate"] as? String ?? stream["r_frame_rate"] as? String {
            let parts = rate.split(separator: "/")
            if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0, num > 0 {
              let fps = num / den
              if fps.isFinite && fps > 0 && fps <= 240 { info.fps = fps }
            }
          }
          if info.duration == 0, let durStr = stream["duration"] as? String, let dur = Double(durStr), dur.isFinite {
            info.duration = dur
          }
        } else if codecType == "audio", info.audioCodec.isEmpty {
          info.audioCodec = codecName
        }
      }
    }
    return info
  }

  /// Extracts a quick JPEG poster frame for non-AVFoundation video formats.
  func posterImage(for url: URL, maxPixels: Int = 960, at seconds: Double = 0) -> NSImage? {
    guard let ffmpeg = Self.ffmpegPath else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    var args = ["-v", "error"]
    if seconds > 0.05 { args += ["-ss", String(format: "%.3f", seconds)] }
    args += [
      "-i", url.path,
      "-frames:v", "1",
      "-vf", "scale='min(\(maxPixels),iw)':-2",
      "-f", "image2pipe",
      "-vcodec", "mjpeg",
      "pipe:1",
    ]
    process.arguments = args
    if ViewerPreferences.shared.priorityBoost { process.qualityOfService = .userInitiated }
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return nil
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, !data.isEmpty else { return nil }
    return NSImage(data: data)
  }

  /// Returns a cached or freshly remuxed/hardware-transcoded MP4 URL for native AVPlayer playback.
  func playableURL(for source: URL, onStatus: (@Sendable (String) -> Void)? = nil) async throws -> URL {
    let key = cacheKey(for: source)
    let target = cacheDirectory.appendingPathComponent("\(key).mp4")
    if FileManager.default.fileExists(atPath: target.path) {
      // Touch modification date for LRU retention.
      try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
      return target
    }

    let existingTask: Task<URL, Error>? = lock.withLock { inFlight[key] }
    if let existingTask {
      return try await existingTask.value
    }

    let task = Task.detached(priority: ViewerPreferences.shared.priorityBoost ? .high : .userInitiated) { [self] () throws -> URL in
      defer {
        self.lock.withLock { self.inFlight[key] = nil }
      }
      guard let ffmpeg = Self.ffmpegPath else {
        throw MediaEdit.Failure("Install ffmpeg (`brew install ffmpeg`) to play \(source.pathExtension.uppercased()) videos natively.")
      }
      try FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
      let probe = self.probe(source)
      let canCopyVideo = probe.map { Self.nativeVideoCodecs.contains($0.videoCodec) } ?? false
      let canCopyAudio = probe.map { $0.audioCodec.isEmpty || Self.nativeAudioCodecs.contains($0.audioCodec) } ?? false
      let temp = self.cacheDirectory.appendingPathComponent(".\(key)-\(UUID().uuidString).mp4")
      defer { try? FileManager.default.removeItem(at: temp) }

      if canCopyVideo {
        onStatus?("Remuxing \(source.pathExtension.uppercased())…")
        var args = ["-y", "-v", "error", "-i", source.path, "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy"]
        if canCopyAudio {
          args += ["-c:a", "copy"]
        } else {
          args += ["-c:a", "aac", "-b:a", "192k"]
        }
        if probe?.videoCodec == "hevc" || probe?.videoCodec == "h265" {
          args += ["-tag:v", "hvc1"]
        }
        args += ["-movflags", "+faststart", "-f", "mp4", temp.path]
        if self.runFFmpeg(ffmpeg, arguments: args) {
          try self.finalizeCachedFile(temp: temp, target: target)
          return target
        }
      }

      // Apple Silicon VideoToolbox GPU hardware transcode (fast, low CPU).
      onStatus?("Hardware decoding \(source.pathExtension.uppercased())…")
      let hwArgs = [
        "-y", "-v", "error",
        "-hwaccel", "videotoolbox",
        "-i", source.path,
        "-map", "0:v:0", "-map", "0:a:0?",
        "-c:v", "h264_videotoolbox", "-q:v", "68",
        "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-b:a", "192k",
        "-movflags", "+faststart",
        "-f", "mp4", temp.path,
      ]
      if self.runFFmpeg(ffmpeg, arguments: hwArgs) {
        try self.finalizeCachedFile(temp: temp, target: target)
        return target
      }

      // Universal fallback for exotic pixel formats/codecs.
      onStatus?("Converting \(source.pathExtension.uppercased())…")
      let swArgs = [
        "-y", "-v", "error",
        "-i", source.path,
        "-map", "0:v:0", "-map", "0:a:0?",
        "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
        "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-b:a", "192k",
        "-movflags", "+faststart",
        "-f", "mp4", temp.path,
      ]
      guard self.runFFmpeg(ffmpeg, arguments: swArgs) else {
        throw MediaEdit.Failure("Could not decode \(source.lastPathComponent).")
      }
      try self.finalizeCachedFile(temp: temp, target: target)
      return target
    }

    lock.withLock { inFlight[key] = task }
    return try await task.value
  }

  private func runFFmpeg(_ binary: String, arguments: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = arguments
    if ViewerPreferences.shared.priorityBoost { process.qualityOfService = .userInteractive }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return false
    }
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  private func finalizeCachedFile(temp: URL, target: URL) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
    try fm.moveItem(at: temp, to: target)
    pruneCacheIfNeeded()
  }

  func pruneCacheIfNeeded() {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(
      at: cacheDirectory,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return }
    var entries: [(url: URL, size: Int64, date: Date)] = []
    var total: Int64 = 0
    for url in files {
      let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      let size = Int64(vals?.fileSize ?? 0)
      let date = vals?.contentModificationDate ?? .distantPast
      entries.append((url, size, date))
      total += size
    }
    guard total > maxCacheBytes else { return }
    let sorted = entries.sorted { $0.date < $1.date }
    for entry in sorted where total > maxCacheBytes {
      try? fm.removeItem(at: entry.url)
      total -= entry.size
    }
  }

  func clearCache() {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return }
    for file in files { try? fm.removeItem(at: file) }
  }

  private func cacheKey(for url: URL) -> String {
    let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let size = vals?.fileSize ?? 0
    let mtime = Int(vals?.contentModificationDate?.timeIntervalSince1970 ?? 0)
    let raw = "\(url.standardizedFileURL.path)|\(size)|\(mtime)"
    let digest = SHA256.hash(data: Data(raw.utf8))
    return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
  }
}
