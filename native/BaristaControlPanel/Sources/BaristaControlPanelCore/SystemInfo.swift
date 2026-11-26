import Darwin
import Foundation

/// One user launch agent, from `helpers/launch_agent_manager.sh list`.
public struct LaunchAgent: Identifiable, Hashable {
  public var id: String { label }
  public let label: String
  public let plist: String
  public let pid: Int?
  public let running: Bool
  public let status: Int?

  public var stateText: String {
    if running { return pid.map { "Running · pid \($0)" } ?? "Running" }
    if let status, status != 0 { return "Stopped · exit \(status)" }
    return status == nil ? "Not loaded" : "Stopped"
  }

  public static func decode(_ output: String) -> [LaunchAgent] {
    guard let start = output.firstIndex(of: "["),
          let parsed = try? JSONParser.parse(String(output[start...])),
          let items = parsed.value.arrayValue else { return [] }
    return items.compactMap { item in
      guard let label = item[["label"]]?.stringValue else { return nil }
      return LaunchAgent(
        label: label,
        plist: item[["plist"]]?.stringValue ?? "",
        pid: item[["pid"]]?.doubleValue.map { Int($0) },
        running: item[["running"]]?.boolValue ?? false,
        status: item[["status"]]?.doubleValue.map { Int($0) }
      )
    }
  }
}

/// CPU and memory for the Performance page, measured in-process.
public struct SystemLoad: Equatable {
  public var cpuUser: Double
  public var cpuSystem: Double
  public var cpuIdle: Double
  public var memoryUsed: UInt64
  public var memoryTotal: UInt64

  public var cpuBusy: Double { max(0, min(100, cpuUser + cpuSystem)) }
  public var memoryFraction: Double { memoryTotal == 0 ? 0 : Double(memoryUsed) / Double(memoryTotal) }
}

/// Samples host CPU ticks between calls (the Objective-C panel ran `top -l 1`
/// every 2 s; the host statistics are the same numbers without a process).
public final class SystemLoadSampler {
  private var previous: host_cpu_load_info?

  public init() {}

  public func sample() -> SystemLoad? {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    let ticks = info.cpu_ticks
    let current = [ticks.0, ticks.1, ticks.2, ticks.3].map(Double.init)
    let before = previous.map { [$0.cpu_ticks.0, $0.cpu_ticks.1, $0.cpu_ticks.2, $0.cpu_ticks.3].map(Double.init) }
      ?? [0, 0, 0, 0]
    previous = info
    let delta = zip(current, before).map { $0 - $1 }
    let total = max(1, delta.reduce(0, +))
    // CPU_STATE_USER 0, SYSTEM 1, IDLE 2, NICE 3
    let user = (delta[0] + delta[3]) / total * 100
    let system = delta[1] / total * 100
    let idle = delta[2] / total * 100
    let memory = Self.memory()
    return SystemLoad(cpuUser: user, cpuSystem: system, cpuIdle: idle, memoryUsed: memory.used,
                      memoryTotal: memory.total)
  }

  /// Active + wired + compressed pages, as the Objective-C panel counted them
  /// (it assumed 16 KB pages; this uses the real page size).
  static func memory() -> (used: UInt64, total: UInt64) {
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &stats) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
      }
    }
    let total = ProcessInfo.processInfo.physicalMemory
    guard result == KERN_SUCCESS else { return (0, total) }
    var pageSize: vm_size_t = 0
    host_page_size(mach_host_self(), &pageSize)
    let pages = UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
    return (pages * UInt64(pageSize), total)
  }
}
