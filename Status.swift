import Combine
import IOKit
import Network
import SwiftUI

struct FileBadge: View {
  let url: URL
  let bundle: String
  var body: some View {
    let path =
      bundle.isEmpty
      ? url : (NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) ?? url)
    Image(nsImage: NSWorkspace.shared.icon(forFile: path.path)).renderingMode(.original).resizable()
      .scaledToFit().frame(width: 29, height: 29).accessibilityHidden(true)
  }
}
private func property(_ service: String, _ key: String) -> Any? {
  let item = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
  guard item != 0 else { return nil }
  defer { IOObjectRelease(item) }
  return IORegistryEntryCreateCFProperty(item, key as CFString, kCFAllocatorDefault, 0)?
    .takeRetainedValue()
}
private func sys<T>(_ key: String, _ initial: T) -> T? {
  var value = initial
  var n = MemoryLayout<T>.size
  let rc = withUnsafeMutablePointer(to: &value) { sysctlbyname(key, $0, &n, nil, 0) }
  return rc == 0 ? value : nil
}
private func chipName() -> String {
  var bytes = [CChar](repeating: 0, count: 256)
  var count = 256
  return sysctlbyname("machdep.cpu.brand_string", &bytes, &count, nil, 0) == 0
    ? String(cString: bytes) : "Mac"
}
private func cores() -> [[Double]] {
  var count: natural_t = 0
  var ptr: processor_info_array_t?
  var len: mach_msg_type_number_t = 0
  let port = mach_host_self()
  defer { mach_port_deallocate(mach_task_self_, port) }
  guard host_processor_info(port, PROCESSOR_CPU_LOAD_INFO, &count, &ptr, &len) == KERN_SUCCESS,
    let ptr
  else { return [] }
  defer {
    vm_deallocate(
      mach_task_self_, vm_address_t(UInt(bitPattern: ptr)),
      vm_size_t(Int(len) * MemoryLayout<integer_t>.size))
  }
  return (0..<Int(count)).map { index in
    let i = index * 4
    return [Double(ptr[i]) + Double(ptr[i + 1]) + Double(ptr[i + 3]), Double(ptr[i + 2])]
  }
}
private func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }
private func rate(_ n: Double) -> String { n < 1 ? "0 KB/s" : fmt(Int64(max(0, n))) + "/s" }
struct Reading {
  var name: String, symbol: String, color: Color, value: String, badge: String, detail: String,
    point: Double?
  init(
    _ n: String, _ s: String, _ c: Color, _ v: String, _ b: String, _ d: String, _ p: Double? = nil
  ) {
    name = n
    symbol = s
    color = c
    value = v
    badge = b
    detail = d
    point = p
  }
}
private func powerCard() -> Reading {
  func read(_ key: String) -> Int? { (property("AppleSmartBattery", key) as? NSNumber)?.intValue }
  let data = property("AppleSmartBattery", "BatteryData") as? [String: Any]
  let cap = read("CurrentCapacity")
  let cycles = read("CycleCount").map { "\($0) cycles" } ?? ""
  let plugged = read("ExternalConnected")
  var state =
    plugged == nil
    ? "Unavailable"
    : plugged == 1 ? (read("IsCharging") == 1 ? "Charging" : "Plugged in") : "On battery"
  if let a = read("Amperage"), let v = read("Voltage") {
    state += String(format: " · %.1f W", abs(Double(a)) * Double(v) / 1e6)
  }
  if let design = data?["DesignCapacity"] as? Int,
    let full = data?["NominalChargeCapacity"] as? Int, design > 0 && full > 0
  {
    state += " · ~" + percent(100 * Double(full) / Double(design)) + " health"
  }
  return Reading(
    "Battery", "battery.75percent", .green, cap.map { "\($0)%" } ?? "—", cycles, state,
    cap.map { Double($0) })
}
struct AppReading: Identifiable {
  let id: Int32, name: String, icon: NSImage?, memory: UInt64?, cpu: Double?, watts: Double?
}
private struct Usage {
  let cpu: Double, energy: Double, start: UInt64
}
final class Meter: ObservableObject {
  @Published var cards = [Reading]()
  @Published var apps = [AppReading]()
  @Published var query = ""
  @Published var order = 0
  @Published var connection = "Network"
  var traces = [[Double]](repeating: [], count: 8)
  var coreLoad = [Double]()
  private var previous = metrics(), lastCores = cores(), prior = [Int32: Usage]()
  private var reads: Double?, writes: Double?
  private let chip = chipName()
  private var watcher: NWPathMonitor?
  func start() {
    guard watcher == nil else { return }
    let w = NWPathMonitor()
    watcher = w
    w.pathUpdateHandler = { [weak self] path in
      let label =
        path.status != .satisfied
        ? "Offline"
        : path.usesInterfaceType(.wifi)
          ? "Wi-Fi" : path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : "Network"
      DispatchQueue.main.async { self?.connection = label }
    }
    w.start(queue: .main)
    previous = metrics()
    lastCores = cores()
    prior = [:]
    reads = nil
    writes = nil
    update()
  }
  func stop() {
    watcher?.cancel()
    watcher = nil
  }
  private func processes(_ dt: Double) {
    var next = [Int32: Usage]()
    var result = [AppReading]()
    let running = NSWorkspace.shared.runningApplications
    var targets = [Int32:NSRunningApplication]()
    for app in running where !app.isTerminated && app.processIdentifier > 0 {
      targets[app.processIdentifier] = app
    }
    for pid in Set(targets.keys).union([getpid()]) {
      let app = targets[pid]
      let name = app?.localizedName ?? (pid == getpid() ? "PowNin" : "PID " + String(pid))
      var v = rusage_info_v6()
      let ok = withUnsafeMutablePointer(to: &v) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
          proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
        }
      }
      guard ok == 0 else {
        result.append(
          AppReading(id: pid, name: name, icon: app?.icon, memory: nil, cpu: nil, watts: nil))
        continue
      }
      let current = Usage(
        cpu: Double(v.ri_user_time) + Double(v.ri_system_time), energy: Double(v.ri_energy_nj),
        start: v.ri_proc_start_abstime)
      var load: Double?
      var watts: Double?
      if let old = prior[pid], old.start == current.start {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        load =
          max(0, current.cpu - old.cpu) * Double(timebase.numer) / Double(timebase.denom) / 1e7 / dt
        if current.energy > 0 { watts = max(0, current.energy - old.energy) / 1e9 / dt }
      }
      next[pid] = current
      result.append(
        AppReading(
          id: pid, name: name, icon: app?.icon, memory: v.ri_phys_footprint, cpu: load, watts: watts)
      )
    }
    prior = next
    apps = result
  }
  func update() {
    let now = metrics()
    let t = max(0.001, now[5] - previous[5])
    let delta = now[0] - previous[0]
    var cpu = 100 * delta / max(1, delta + now[1] - previous[1])
    let newCores = cores()
    coreLoad = zip(newCores, lastCores).map { a, b in
      let used = a[0] - b[0]
      return max(0, used / max(1, used + a[1] - b[1]))
    }
    if !coreLoad.isEmpty { cpu = 100 * coreLoad.reduce(0,+) / Double(coreLoad.count) }
    lastCores = newCores
    let ram = 100 * now[2] / Double(ProcessInfo.processInfo.physicalMemory)
    let pressure =
      [1: "Normal", 2: "Warning", 4: "Critical"][
        Int(sys("kern.memorystatus_vm_pressure_level", Int32(0)) ?? 0)] ?? "Estimate"
    let swap = sys("vm.swapusage", xsw_usage()).map { fmt(Int64($0.xsu_used)) + " swap" } ?? "Swap unavailable"
    let disk = capacity()
    let used = 100 * (1 - disk.1 / max(1, disk.0))
    let io = property("IOBlockStorageDriver", "Statistics") as? [String: Any]
    let r = (io?["Bytes (Read)"] as? NSNumber)?.doubleValue
    let w = (io?["Bytes (Write)"] as? NSNumber)?.doubleValue
    var ioLabel = "Measuring disk activity"
    if let r, let w, let reads, let writes, t > 0.1 {
      ioLabel = "R " + rate((r - reads) / t) + " · W " + rate((w - writes) / t)
    } else if r == nil || w == nil {
      ioLabel = "Disk rates unavailable"
    }
    reads = r
    writes = w
    let gpu =
      (property("IOAccelerator", "PerformanceStatistics") as? [String: Any])?[
        "Device Utilization %"] as? NSNumber
    let thermal = ProcessInfo.processInfo.thermalState
    let heat = ["Normal", "Fair", "Serious", "Critical"][min(3, thermal.rawValue)]
    let up = Int(now[5])
    let low = disk.1 < max(10e9, disk.0 * 0.1)
    let condition =
      low
      ? "Low space"
      : thermal.rawValue >= 2 ? "Hot" : pressure == "Critical" ? "High load" : "Stable"
    var avg = [Double](repeating: 0, count: 3)
    getloadavg(&avg, 3)
    let down = max(0, now[3] - previous[3]) / t
    let upload = max(0, now[4] - previous[4]) / t
    previous = now
    processes(t)
    let top = apps.filter { ($0.watts ?? 0) > 0 }.max { ($0.watts ?? 0) < ($1.watts ?? 0) }
    var battery = powerCard()
    if let top { battery.detail += "\nTop measured power · " + top.name }
    cards = [
      Reading(
        "Health", "heart.text.square", low ? .orange : .green, condition, chip,
        "Up \(up/86400)d \(up/3600%24)h · " + fmt(Int64(disk.1)) + " free"),
      Reading(
        "CPU", "cpu", .blue, t > 0.1 ? percent(cpu) : "…", "\(newCores.count) cores",
        String(format: "1 min load %.2f", avg[0]), cpu),
      Reading(
        "GPU", "display", .purple, gpu.map { percent($0.doubleValue) } ?? "—", "",
        gpu == nil ? "Unavailable" : "Device utilization", gpu?.doubleValue),
      Reading(
        "Memory", "memorychip", .orange, percent(ram), pressure, fmt(Int64(now[2])) + " · " + swap,
        ram),
      battery,
      Reading(
        "Free space", "internaldrive", used > 90 ? .red : .blue, fmt(Int64(disk.1)),
        fmt(Int64(disk.0)), ioLabel, used),
      Reading(
        "Network", "network", .cyan, t > 0.1 ? "↓ " + rate(down) : "…", connection,
        t > 0.1 ? "Upload " + rate(upload) : "Measuring traffic", down),
      Reading(
        "Thermal", "thermometer.medium", .teal, heat, "macOS", "System thermal state",
        Double(thermal.rawValue)),
    ]
    for (i, card) in cards.enumerated() {
      if let v = card.point { traces[i] = Array((traces[i] + [v]).suffix(60)) }
    }
  }
}
struct Trend: View {
  let series: [Double], color: Color, kind: Int
  var body: some View {
    Canvas { g, s in
      guard !series.isEmpty else { return }
      if kind == 1 {
        let step = s.width / Double(series.count)
        for (j, v) in series.enumerated() {
          let height = max(2, s.height * min(1, v))
          let box = CGRect(
            x: Double(j) * step, y: s.height - height, width: step * 0.83, height: height)
          g.fill(Path(roundedRect: box, cornerRadius: 2), with: .color(color.opacity(0.85)))
        }
      } else if [4, 5, 7].contains(kind) {
        let ratio = kind == 7 ? (series.last! + 1) / 4 : series.last! / 100
        let box = CGRect(x: 0, y: s.height / 2 - 3, width: s.width, height: 6)
        g.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(.secondary.opacity(0.16)))
        g.fill(
          Path(
            roundedRect: CGRect(x: 0, y: box.minY, width: s.width * min(1, ratio), height: 6),
            cornerRadius: 3), with: .color(color))
      } else {
        let maxY = kind == 6 ? max(1, series.max() ?? 0) : 100
        var line = Path()
        for (index, y) in series.enumerated() {
          let pt = CGPoint(
            x: Double(index) * s.width / Double(max(1, series.count - 1)),
            y: 1 + (s.height - 2) * (1 - min(1, y / maxY)))
          if index == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
        }
        g.stroke(line, with: .color(color), lineWidth: 2)
      }
    }.frame(height: 27)
  }
}
struct Monitor: View {
  @ObservedObject var meter: Meter
  let style: Appearance
  let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
  var filtered: [AppReading] {
    meter.apps.filter {
      meter.query.isEmpty || $0.name.localizedCaseInsensitiveContains(meter.query)
        || String($0.id).contains(meter.query)
    }.sorted { a, b in
      switch meter.order {
      case 1: return (a.cpu ?? -1) > (b.cpu ?? -1)
      case 2: return (a.watts ?? -1) > (b.watts ?? -1)
      default: return (a.memory ?? 0) > (b.memory ?? 0)
      }
    }
  }
  func card(_ i: Int) -> some View {
    let c = meter.cards[i]
    let tone = style == .mono ? Color.primary : c.color
    return VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 5) {
        Image(systemName: c.symbol).foregroundStyle(tone)
        Text(c.name.uppercased()).font(.caption.bold())
        Spacer(minLength: 0)
        Text(c.badge).font(.caption).foregroundStyle(.secondary)
      }.lineLimit(1).minimumScaleFactor(0.72)
      Text(c.value).font(.system(size: 25, weight: .semibold, design: .rounded)).monospacedDigit()
        .minimumScaleFactor(0.58).lineLimit(1)
      if i == 0 {
        Label("Disk & thermals", systemImage: "macbook").font(.caption).foregroundStyle(tone).frame(
          height: 27)
      } else {
        Trend(series: i == 1 ? meter.coreLoad : meter.traces[i], color: tone, kind: i)
      }
      Text(c.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(
        0.82
      ).frame(height: 30, alignment: .topLeading).help(c.detail)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(
      style == .black ? Color.white.opacity(0.065) : Color(nsColor: .controlBackgroundColor),
      in: RoundedRectangle(cornerRadius: 14)
    ).overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.14)))
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 10)], spacing: 10) {
          ForEach(meter.cards.indices, id: \.self) { i in card(i) }
        }
        HStack {
          Text("Running apps (\(filtered.count))").font(.headline)
          Spacer()
          TextField("Name or PID", text: $meter.query).textFieldStyle(.roundedBorder).frame(
            width: 140)
          Picker("Sort", selection: $meter.order) {
            Text("Memory").tag(0)
            Text("CPU").tag(1)
            Text("Power").tag(2)
          }.frame(width: 140)
        }
        HStack {
          Text("NAME")
          Spacer()
          Text("MEMORY").frame(width: 90)
          Text("CPU").frame(width: 75)
          Text("POWER").frame(width: 80)
          Text("PID").frame(width: 60)
        }.font(.caption.bold()).foregroundStyle(.secondary)
        LazyVStack(spacing: 6) {
          ForEach(filtered) { a in
            HStack {
              if let icon = a.icon {
                Image(nsImage: icon).renderingMode(.original).resizable().frame(
                  width: 23, height: 23)
              }
              Text(a.name).lineLimit(1)
              Spacer()
              Text(a.memory.map { fmt(Int64($0)) } ?? "—").frame(width: 90)
              Text(a.cpu.map { String(format: "%.1f%%", $0) } ?? "—").frame(width: 75)
              Text(a.watts.map { String(format: "%.2f W", $0) } ?? "—").frame(width: 80)
              Text(String(a.id)).frame(width: 60)
            }.monospacedDigit()
            Divider()
          }
        }
        Text(
          "Local app processes only. CPU can exceed 100% on multiple cores. RAM and power are estimates. Disk bar shows used space. A dash means unavailable."
        ).font(.caption).foregroundStyle(.secondary)
      }.padding(.horizontal, 2)
    }.onReceive(timer) { _ in meter.update() }.onAppear { meter.start() }.onDisappear {
      meter.stop()
    }
  }
}
