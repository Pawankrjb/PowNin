import Combine
import CryptoKit
import IOKit
import SwiftUI

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
struct Item: Identifiable {
  let id: String, name: String, bundle: String, size: Int64, inode: UInt64
  var signature = Data()
  var extra = false
  var url: URL { home.appendingPathComponent(id) }
}
func identity(_ path: String) -> UInt64? {
  var u = home
  for part in path.split(separator: "/") {
    u.appendPathComponent(String(part))
    guard (try? fm.attributesOfItem(atPath: u.path)[.type] as? FileAttributeType) == .typeDirectory
    else { return nil }
  }
  return (try? fm.attributesOfItem(atPath: u.path)[.systemFileNumber] as? NSNumber)?.uint64Value
}
struct Tick {
  var path = "Preparing folders"
  var files = 0, done = 0, total = 0
  var bytes: Int64 = 0
}
func scan(
  excluded: [String] = [], extended: Bool = false, stop: Progress? = nil,
  _ report: (Tick) -> Void = { _ in }
)
  -> [Item]
{
  let chrome = "Library/Caches/Google/Chrome"
  var paths = [
    (".npm/_cacache", "npm packages", ""),
    ("Library/Caches/Homebrew/downloads", "Homebrew downloads", ""),
    ("Library/Caches/pip", "Python pip", ""),
    ("Library/Caches/com.spotify.client/Data", "Spotify streaming", "com.spotify.client"),
  ]
  for dir in ["Cache", "Code Cache", "GPUCache"] {
    paths.append(
      ("Library/Application Support/Code/" + dir, "VS Code · " + dir, "com.microsoft.VSCode"))
  }
  if identity(chrome) != nil {
    for p in (try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(chrome).path)) ?? []
    where p == "Default" || p.hasPrefix("Profile ") {
      paths.append((chrome + "/" + p + "/Cache", "Chrome · " + p, "com.google.Chrome"))
    }
  }
  for (folder, title, bundle) in [
    ("Codex", "Codex", "com.openai.codex"),
    ("Claude", "Claude", "com.anthropic.claudefordesktop"),
    ("Cursor", "Cursor", "com.todesktop.230313mzl4w4u92"),
    ("discord", "Discord", "com.hnc.Discord"),
    ("Slack", "Slack", "com.tinyspeck.slackmacgap"),
  ] {
    for d in ["Cache", "Code Cache", "GPUCache"] {
      paths.append(("Library/Application Support/" + folder + "/" + d, title + " · " + d, bundle))
    }
  }
  paths += [
    (
      "Library/Caches/com.openai.chat/com.onevcat.Kingfisher.ImageCache", "ChatGPT images",
      "com.openai.chat"
    ),
    ("Library/Caches/com.openai.codex/fsCachedData", "Codex HTTP cache", "com.openai.codex"),
    ("Library/Caches/Codex/Default/Cache", "Codex browser cache", "com.openai.codex"),
    ("Library/Caches/Yarn/v6", "Yarn packages", ""),
    ("Library/Caches/org.swift.swiftpm/package-metadata", "SwiftPM metadata", ""),
    (
      "Library/Caches/com.microsoft.VSCode/fsCachedData", "VS Code HTTP cache",
      "com.microsoft.VSCode"
    ),
  ]
  for (root, name, bundle) in [
    ("Library/Caches/Microsoft Edge", "Edge", "com.microsoft.edgemac"),
    ("Library/Caches/BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser"),
  ] {
    if identity(root) != nil {
      for profile in (try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(root).path))
        ?? [] where profile == "Default" || profile.hasPrefix("Profile ")
      {
        paths.append((root + "/" + profile + "/Cache", name + " · " + profile, bundle))
      }
    }
  }
  let basic = Set(paths.map { $0.0 })
  if extended { paths += deepPaths() + offlinePaths() + projectPaths(excluded, stop) }
  paths = paths.filter {
    identity($0.0) != nil && !blocked(home.appendingPathComponent($0.0), excluded)
  }
  var tick = Tick(total: paths.count)
  var last = Date.distantPast
  return paths.compactMap { path, name, bundle in
    if stop?.isCancelled == true { return nil }
    tick.path = "~/" + path
    report(tick)
    let base = tick.bytes
    var accepted = false
    defer {
      if !accepted { tick.bytes = base }
      tick.done += 1
      report(tick)
    }
    guard let num = identity(path) else { return nil }
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileAllocatedSizeKey, .isSymbolicLinkKey]
    var failed = false
    guard
      let e = fm.enumerator(
        at: home.appendingPathComponent(path), includingPropertiesForKeys: Array(keys),
        errorHandler: { _, _ in
          failed = true
          return false
        })
    else { return nil }
    var bytes: Int64 = 0
    var hash = SHA256()
    for case let u as URL in e {
      guard stop?.isCancelled != true, let v = try? u.resourceValues(forKeys: keys) else {
        return nil
      }
      guard let mark = fileMark(u) else { return nil }
      hash.update(data: mark)
      if v.isSymbolicLink != true && v.isRegularFile == true {
        bytes += Int64(v.fileAllocatedSize ?? 0)
        tick.files += 1
        tick.bytes = base + bytes
        if tick.files % 64 == 0 && Date().timeIntervalSince(last) > 0.035 {
          report(tick)
          last = Date()
        }
      }
    }
    accepted = !failed
    return failed || bytes == 0
      ? nil
      : Item(
        id: path, name: name, bundle: bundle, size: bytes, inode: num,
        signature: Data(hash.finalize()), extra: !basic.contains(path))
  }.sorted { $0.size > $1.size }
}
func fmt(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
class Model: ObservableObject {
  @Published var appearance = Appearance.load(.standard) {
    didSet { appearance.save(.standard) }
  }
  let orbitStart = Date()
  @Published var items: [Item] = []
  @Published var chosen: Set<String> = []
  @Published var busy = false
  @Published var confirm = false
  @Published var erasePrompt = false
  @Published var note = ""
  let bin = SmartBin()
  @Published var manual: ManualMove?
  @Published var binNotice = ""
  let updates = Updates()
  let catalog = Catalog()
  let deep = DeepModel()
  let diskMap = DiskMap()
  let batch = QuitGroup()
  @Published var deepBusy = false
  @Published var category = 0
  @Published var byName = false
  @Published var opened = Set<String>()
  func syncOpen() {
    let ids = Set(items.filter(running).map(\.id))
    if ids != opened { opened = ids }
  }
  var shown: [Item] {
    items.filter { item in
      let type = item.group
      return (category == 0 || type == category)
        && (query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
          || item.id.localizedCaseInsensitiveContains(query))
    }.sorted { byName ? $0.name < $1.name : $0.size > $1.size }
  }
  func toggle(_ item: Item) {
    if chosen.contains(item.id) { chosen.remove(item.id) } else { chosen.insert(item.id) }
  }
  func selectShown() { chosen.formUnion(shown.map(\.id)) }
  func deselectAll() { chosen.removeAll() }
  func selectionTests() {
    let a = Item(id: "a", name: "Chrome", bundle: "", size: 15, inode: 1)
    let b = Item(id: "b", name: "npm", bundle: "", size: 3, inode: 2)
    items = [a, b]
    opened = [a.id]
    toggle(a)
    assert(selected.count == 1)
    toggle(a)
    assert(selected.isEmpty)
    query = "npm"
    selectShown()
    assert(chosen == ["b"])
    query = ""
    selectShown()
    assert(selected.count == 2)
    chosen.subtract(opened)
    assert(chosen == ["b"])
    deselectAll()
    assert(selected.isEmpty)
    category = 1
    selectShown()
    assert(chosen == ["a"])
    deselectAll()
    category = 0
    opened = []
    items = []
    assert(retained([a, b], [a, b], ["a"]) == ["b"])
    assert(retained([a, b], [], []).isEmpty)
    print("Selection, open-app filtering and deselection passed")
  }
  var selected: [Item] { items.filter { chosen.contains($0.id) } }
  @Published var screen = 0
  @Published var tick = Tick()
  func refresh(_ msg: String = "") {
    guard !busy else { return }
    report = ""
    deep.done = 0
    deep.task = ""
    screen = 1
    tick = Tick()
    note = msg
    query = ""
    page = 1
    category = 0
    busy = true
    chosen.removeAll()
    let omit = excluded
    DispatchQueue.global(qos: .userInitiated).async {
      let result = scan(excluded: omit) { t in DispatchQueue.main.async { self.tick = t } }
      let disk = capacity()
      DispatchQueue.main.async { [self] in
        self.disk = disk
        items = result
        busy = false
        note = msg
        screen = 2
      }
    }
  }
  @Published var disk = capacity()
  @Published var page = 0
  @Published var query = ""
  let meter = Meter()
  @Published var status = ""
  @Published var rows = [Entry]()
  @Published var mode = 0
  @Published var minimum =
    UserDefaults.standard.integer(forKey: "minimum") == 0
    ? 100 : UserDefaults.standard.integer(forKey: "minimum")
  { didSet { UserDefaults.standard.set(minimum, forKey: "minimum") } }
  @Published var still = UserDefaults.standard.bool(forKey: "still") {
    didSet { UserDefaults.standard.set(still, forKey: "still") }
  }
  @Published var excluded = UserDefaults.standard.stringArray(forKey: "protected") ?? [] {
    didSet { UserDefaults.standard.set(excluded, forKey: "protected") }
  }
  @Published var history = UserDefaults.standard.stringArray(forKey: "history") ?? [] {
    didSet { UserDefaults.standard.set(history, forKey: "history") }
  }
  func go(_ n: Int) {
    guard !busy && !deepBusy else { return }
    if page == n && screen == 3 { return }
    if n == 1 {
      category = 0
      items.removeAll { $0.isLog || $0.extra }
      deep.done = 0
      deep.task = ""
    }
    page = n
    screen = n == 0 ? 0 : 3
    query = ""
    status = ""
    rows = []
    mode = 0
    chosen = []
  }
  func protect(_ u: URL) {
    if page != 9 {
      deep.done = 0
      deep.task = ""
    }
    let p = u.resolvingSymlinksInPath().path
    if !excluded.contains(p) { excluded.append(p) }
    items.removeAll { blocked($0.url, excluded) }
    chosen.formIntersection(items.map(\.id))
    rows = []
  }
  func choose(_ protectOnly: Bool = false) {
    let p = NSOpenPanel()
    p.canChooseFiles = false
    p.canChooseDirectories = true
    p.prompt = protectOnly ? "Protect folder" : "Inspect folder"
    guard p.runModal() == .OK, let u = p.url else { return }
    if protectOnly { protect(u) } else { run(u) }
  }
  func run(_ u: URL) {
    guard !busy else { return }
    let kind = page
    let filter = mode
    let omit = excluded
    rows = []
    query = ""
    busy = true
    status = "Reading " + u.lastPathComponent + "…"
    DispatchQueue.global(qos: .utility).async {
      let (list, partial) = inspect(u, kind, filter, omit)
      DispatchQueue.main.async { [self] in
        rows = list
        busy = false
        status =
          u.lastPathComponent + " · " + String(list.count) + " results"
          + (partial ? " · Some items unavailable or skipped" : "")
      }
    }
  }
  @Published var report = ""
  func retained(_ requested: [Item], _ fresh: [Item], _ moved: [String]) -> Set<String> {
    Set(
      requested.filter { item in
        !moved.contains(item.id) && fresh.contains { $0.id == item.id && $0.inode == item.inode }
      }.map(\.id))
  }
  func clean(erase: Bool = false) {
    guard !busy && !selected.isEmpty else { return }
    let requested = selected
    guard !erase || (page == 9 && deep.level == 2 && requested.allSatisfy({ $0.canErase })) else {
      return
    }
    let omit = excluded
    busy = true
    chosen = []
    let isDeep = page == 9
    if !isDeep {
      deep.done = 0
      deep.task = ""
    }
    note = "Rechecking selection…"
    DispatchQueue.global(qos: .utility).async {
      let fresh = isDeep ? deepCandidates(omit) : scan(excluded: omit)
      DispatchQueue.main.async { [self] in
        var moved = [String]()
        var skipped = [String]()
        for i in requested {
          guard
            fresh.contains(where: {
              $0.id == i.id && $0.inode == i.inode && $0.size == i.size
                && $0.signature == i.signature && !i.signature.isEmpty
            }),
            !blocked(i.url, excluded), i.unchanged(), !running(i)
          else {
            skipped.append(
              i.name + (running(i) ? " (app still open)" : " (changed or unavailable, rescan)"))
            continue
          }
          do {
            if erase {
              try fm.removeItem(at: i.url)
            } else {
              try Vault.standard.store(i.url, i.size, excluded)
            }
            moved.append(i.id)
          } catch { skipped.append(i.name + " (" + error.localizedDescription + ")") }
        }
        let result =
          (erase ? "Permanently deleted: " : "Moved to Smart Bin: ") + String(moved.count)
          + " · Skipped: " + String(skipped.count)
        history = Array(
          ([
            Date().formatted() + " · " + result + "\n" + moved.joined(separator: "\n")
              + (skipped.isEmpty ? "" : "\nSkipped: " + skipped.joined(separator: ", "))
          ] + history).prefix(50))
        busy = false
        items = fresh.filter { !moved.contains($0.id) }
        if isDeep { deep.task = "Cleanup finished · Rescan to refresh review-only sizes" }
        chosen = retained(requested, fresh, moved)
        disk = capacity()
        query = ""
        category = 0
        note = ""
        report =
          result + " · "
          + (skipped.first
            ?? (erase ? "Deletion complete." : "Restore or empty items in Smart Bin."))
          + (skipped.count > 1 ? " · See Protection for all details." : "")
        syncOpen()
      }
    }
  }
}
func running(_ i: Item) -> Bool {
  if !i.bundle.isEmpty {
    return !NSRunningApplication.runningApplications(withBundleIdentifier: i.bundle).isEmpty
  }
  return false
}
func blocked(_ url: URL, _ paths: [String]) -> Bool {
  let p = url.resolvingSymlinksInPath().standardizedFileURL.path
  let key = p.lowercased()
  return paths.contains {
    let q = $0.lowercased()
    return key == q || key.hasPrefix(q + "/") || q.hasPrefix(key + "/") || q == "/"
  }
}
func capacity() -> (Double, Double) {
  let v = try? home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
  return (Double(v?.volumeTotalCapacity ?? 0), Double(v?.volumeAvailableCapacity ?? 0))
}
struct Entry: Identifiable {
  var virtualSize: Int64? = nil
  var id: URL
  var size: Int64
  var date: Date?
}
func digest(_ u: URL) -> String? {
  guard let f = try? FileHandle(forReadingFrom: u) else { return nil }
  defer { try? f.close() }
  var hash = SHA256()
  do { while let d = try f.read(upToCount: 524288), !d.isEmpty { hash.update(data: d) } } catch {
    return nil
  }
  return Data(hash.finalize()).base64EncodedString()
}
func inspect(_ input: URL, _ kind: Int, _ mode: Int, _ omit: [String]) -> ([Entry], Bool) {
  let root = input.resolvingSymlinksInPath()
  if omit.contains(where: {
    $0 == "/" || root.path == $0 || root.path.hasPrefix($0 + "/") || $0 == "/"
  }) {
    return ([], true)
  }
  let keys: Set<URLResourceKey> = [
    .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .isUbiquitousItemKey,
    .contentModificationDateKey,
  ]
  var partial = false
  var rows = [Entry]()
  var totals = [URL: Int64]()
  guard
    let e = fm.enumerator(
      at: root, includingPropertiesForKeys: Array(keys), options: [.skipsPackageDescendants],
      errorHandler: { _, _ in
        partial = true
        return true
      })
  else { return ([], true) }
  for case let u as URL in e {
    let name = u.lastPathComponent
    if !omit.isEmpty && omit.contains(u.resolvingSymlinksInPath().path) {
      e.skipDescendants()
      partial = true
      continue
    }
    guard let a = try? u.resourceValues(forKeys: keys) else {
      partial = true
      continue
    }
    if a.isSymbolicLink == true {
      if kind == 4 && mode == 3 {
        var statbuf = stat()
        if stat(u.path, &statbuf) != 0 && errno == ENOENT { rows.append(Entry(id: u, size: 0)) }
      }
      continue
    }
    if name.hasPrefix(".") && kind != 3 && kind != 2 {
      e.skipDescendants()
      continue
    }
    guard a.isRegularFile == true else { continue }
    let size = Int64(a.fileSize ?? 0)
    if (kind == 3 || (kind == 4 && mode == 0)) && ["Docker.raw", "Docker.qcow2"].contains(name) {
      var meta = stat()
      guard lstat(u.path, &meta) == 0, (meta.st_mode & S_IFMT) == S_IFREG else {
        partial = true
        continue
      }
      rows.append(
        Entry(
          virtualSize: Int64(meta.st_size), id: u, size: Int64(meta.st_blocks) * 512,
          date: a.contentModificationDate))
      continue
    }
    if kind == 2 || kind == 3 {
      let parts = u.pathComponents.suffix(e.level)
      if kind == 2 {
        if let first = parts.first {
          totals[root.appendingPathComponent(first), default: 0] += size
        }
      } else {
        var parent = root
        for part in parts.dropLast() {
          parent.appendPathComponent(part)
          if [
            "node_modules", "dist", "target", "build", ".git", ".venv", "venv", "__pycache__",
            "DerivedData", ".next", "Docker.raw", "Docker.qcow2",
          ].contains(part) {
            totals[parent, default: 0] += size
            break
          }
        }

      }
    } else if mode == 0
      || (mode == 1 && ["dmg", "pkg", "mpkg", "iso"].contains(u.pathExtension.lowercased()))
      || (mode == 2 && size > 0 && a.isUbiquitousItem != true)
    {
      rows.append(Entry(id: u, size: size, date: a.contentModificationDate))
    }
  }
  if kind == 4 && mode == 2 {
    var matches = [Entry]()
    for group in Dictionary(grouping: rows, by: { $0.size }).values where group.count > 1 {
      var hashes = [String: [Entry]]()
      for entry in group {
        if let hash = digest(entry.id) {
          hashes[hash, default: []].append(entry)
        } else {
          partial = true
        }
      }
      for same in hashes.values where same.count > 1 { matches += same }
    }
    rows = matches
  }
  rows += totals.map { Entry(id: $0.key, size: $0.value) }
  return (rows.sorted { $0.size > $1.size }, partial)
}
func checks(_ folder: URL) {
  let root = folder.resolvingSymlinksInPath()
  print("Testing inspections")
  let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try! fm.createDirectory(at: tmp, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: tmp) }
  let raw = tmp.appendingPathComponent("Docker.raw")
  try! Data([1]).write(to: raw)
  let file = try! FileHandle(forWritingTo: raw)
  try! file.truncate(atOffset: 1_000_000_000)
  try! file.close()
  for page in [3, 4] {
    let rows = inspect(tmp, page, 0, []).0
    assert(rows.count == 1 && rows[0].virtualSize == 1_000_000_000 && rows[0].size < 1_000_000_000)
  }
  print("Sparse Docker image checks passed")
  assert(inspect(root, 3, 0, []).0.first?.size == 123)
  assert(inspect(root, 4, 2, []).0.count == 2)
  assert(inspect(root, 4, 1, []).0.count == 1)
  assert(inspect(root, 4, 3, []).0.count == 1)
  assert(inspect(root, 4, 2, [root.appendingPathComponent("node_modules").path]).0.isEmpty)
  assert(blocked(root, [root.path + "/child"]))
  assert(scan(excluded: [home.path]).isEmpty)
  assert(inspect(root, 2, 0, []).0.reduce(0) { $0 + $1.size } == 369)
}
func metrics() -> [Double] {
  var cpu = host_cpu_load_info()
  var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / 4)
  let port = mach_host_self()
  defer { mach_port_deallocate(mach_task_self_, port) }
  _ = withUnsafeMutablePointer(to: &cpu) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      host_statistics(port, HOST_CPU_LOAD_INFO, $0, &count)
    }
  }
  let (a, b, c, d) = cpu.cpu_ticks
  var mem = vm_statistics64()
  var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / 4)
  _ = withUnsafeMutablePointer(to: &mem) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
      host_statistics64(port, HOST_VM_INFO64, $0, &n)
    }
  }
  let ram =
    (Double(mem.active_count) + Double(mem.wire_count) + Double(mem.compressor_page_count))
    * Double(vm_kernel_page_size)
  var ptr: UnsafeMutablePointer<ifaddrs>?
  var down = 0.0
  var up = 0.0
  if getifaddrs(&ptr) == 0 {
    var cur = ptr
    while let p = cur {
      let f = p.pointee
      cur = f.ifa_next
      if f.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
        String(cString: f.ifa_name).hasPrefix("en"),
        let info = f.ifa_data?.assumingMemoryBound(to: if_data.self).pointee
      {
        down += Double(info.ifi_ibytes)
        up += Double(info.ifi_obytes)
      }
    }
    freeifaddrs(ptr)
  }
  return [
    Double(a) + Double(b) + Double(d), Double(c), ram, down, up,
    ProcessInfo.processInfo.systemUptime,
  ]
}
func localList(_ startup: Bool) -> [Entry] {
  let roots =
    startup
    ? [
      home.appendingPathComponent("Library/LaunchAgents"),
      URL(fileURLWithPath: "/Library/LaunchAgents"),
    ] : [home.appendingPathComponent("Library/Caches")]
  return roots.flatMap { dir in
    (try? fm.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
  }.filter { u in
    let name = u.lastPathComponent
    if startup { return name.hasSuffix(".plist") }
    return name.contains(".") && !name.hasPrefix("com.apple.")
      && NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) == nil
  }.map { Entry(id: $0, size: 0) }.sorted { $0.id.lastPathComponent < $1.id.lastPathComponent }
}
let labels = [
  "Home", "Smart Clean", "Storage Analyzer", "Developer Tools", "File Manager", "Status",
  "Protection", "Settings", "Applications", "Deep Scan", "Smart Bin",
]
let glyphs = [
  "house", "sparkles", "internaldrive", "terminal", "folder", "waveform.path.ecg", "shield",
  "gearshape", "square.grid.2x2", "magnifyingglass.circle", "trash",
]
struct Brand: View {
  var body: some View {
    HStack {
      if let url = Bundle.main.url(forResource: "Logo", withExtension: "png"),
        let src = CGImageSourceCreateWithURL(url as CFURL, nil),
        let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
      {
        Image(decorative: cg, scale: 1).resizable().frame(width: 50, height: 50).clipShape(
          RoundedRectangle(cornerRadius: 11))
      }
      Text("PowNin").font(.system(size: 24, weight: .heavy))
    }
  }
}
struct Panel: View {
  @ObservedObject var m: Model
  var page: Int { m.page }
  @Environment(\.accessibilityReduceTransparency) var reduced
  var sidebar: some View {
    VStack(alignment: .leading, spacing: 6) {
      Brand().padding(.bottom, 16)
      ForEach([0, 1, 9, 8, 2, 3, 4, 10, 5, 6, 7], id: \.self) { i in
        if i == 2 || i == 6 { Divider().padding(.vertical, 6) }
        Button {
          m.go(i)
        } label: {
          HStack(spacing: 10) {
            Image(systemName: glyphs[i]).frame(width: 20).foregroundStyle(
              m.appearance == .classic
                ? Color.orange : (m.appearance == .mono && page == i ? .white : m.appearance.tint))
            Text(labels[i]).fontWeight(page == i ? .bold : .regular)
            Spacer()
            if i == 7 { UpdateBadge(updates: m.updates) }
          }.padding(8).foregroundStyle(
            page == i && m.appearance == .mono ? Color.white : Color.primary
          ).background(
            page == i ? m.appearance.selection : .clear, in: RoundedRectangle(cornerRadius: 9)
          ).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      Spacer()
      Label("Local scans", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
    }.padding(16).frame(width: 212).navigationSurface(m.appearance, reduced: reduced)
  }
  func reveal(_ u: URL) -> some View {
    Button {
      NSWorkspace.shared.activateFileViewerSelecting([u])
    } label: {
      Image(systemName: "folder").foregroundStyle(m.appearance.tint)
    }.buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")
  }
  func info(_ title: String, _ u: URL, _ size: Int64, bundle: String = "") -> some View {
    HStack(spacing: 12) {
      FileBadge(url: u, bundle: bundle)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).fontWeight(.medium).lineLimit(1)
        Text(u.path.replacingOccurrences(of: home.path, with: "~")).font(.caption).foregroundStyle(
          .secondary
        ).lineLimit(1).truncationMode(.middle).help(u.path)
      }
      Spacer()
      if size > 0 { Text(fmt(size)).monospacedDigit().fixedSize() }
      reveal(u)
      if (page == 3 || (page == 4 && m.mode < 3)) && personalItem(u, m.excluded) {
        Button {
          m.offer(u)
        } label: {
          Image(systemName: "trash")
        }.buttonStyle(.plain).help("Move to Smart Bin")
      }
    }.padding(.vertical, 6)
  }
  var search: some View {
    TextField("Search names or paths", text: $m.query).textFieldStyle(.roundedBorder)
  }
  func cacheRow(_ i: Item, _ index: Int, review: Bool = false) -> some View {
    let picked = m.chosen.contains(i.id)
    let open = m.opened.contains(i.id)
    return HStack(spacing: 10) {
      Button {
        m.toggle(i)
      } label: {
        HStack(spacing: 11) {
          Image(systemName: picked ? "checkmark.square.fill" : "square").font(
            .system(size: 18, weight: .medium)
          )
          .foregroundStyle(picked ? m.appearance.tint : Color.secondary)
          FileBadge(url: i.url, bundle: i.bundle)
          VStack(alignment: .leading, spacing: 3) {
            Text(i.name).fontWeight(.semibold).lineLimit(1)
            Text("~/" + i.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer(minLength: 2)

          Text(fmt(i.size)).monospacedDigit().fixedSize()
        }.padding(.vertical, 9).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel((picked ? "Deselect " : "Select ") + i.name)
      if open { QuitButton(bundle: i.bundle) }
      reveal(i.url)
      if !review {
        Button {
          m.protect(i.url)
        } label: {
          Image(systemName: "shield")
        }.buttonStyle(.plain).help("Protect this cache")
      }
    }.padding(.horizontal, 12).background(
      picked ? m.appearance.tint.opacity(0.14) : Color.primary.opacity(index % 2 == 0 ? 0 : 0.05),
      in: RoundedRectangle(cornerRadius: 9))
  }
  var caches: some View {
    let visible = m.shown
    let total = max(1, m.disk.0)
    return VStack(alignment: .leading, spacing: 11) {
      HStack {
        Label("Mac storage", systemImage: "internaldrive").bold()
        Spacer()
        Text(fmt(Int64(m.disk.1)) + " available of " + fmt(Int64(total))).foregroundStyle(
          .secondary)
      }
      ProgressView(value: max(0, total - m.disk.1), total: total)
      Divider()
      HStack {
        Text(fmt(visible.reduce(0) { $0 + $1.size })).font(.title2.bold())
        Text("in \(visible.count) folders").foregroundStyle(.secondary)
        Spacer()
        Picker("Filter", selection: $m.category) {
          Text("All").tag(0)
          Text("Chrome").tag(1)
          Text("Apps").tag(2)
          Text("Developer").tag(3)
          Text("AI").tag(4)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 340)
      }
      HStack {
        search
        Button(m.byName ? "Name ↑" : "Size ↓") { m.byName.toggle() }
        Button(m.query.isEmpty && m.category == 0 ? "Select all" : "Select shown") {
          m.selectShown()
        }.disabled(visible.isEmpty)
      }
      ScrollView {
        LazyVStack(spacing: 1) {
          if visible.isEmpty {
            Text(
              m.items.isEmpty ? "Use Rescan caches to check for new files." : "No matching caches"
            ).padding()
          }
          ForEach(1..<5) { group in
            let list = visible.filter { $0.group == group }
            if !list.isEmpty {
              HStack {
                Text(["", "Chrome", "App caches", "Developer tools", "AI caches"][group]).bold()
                Spacer()
                Text(
                  fmt(list.filter { m.chosen.contains($0.id) }.reduce(Int64(0)) { $0 + $1.size })
                    + " / " + fmt(list.reduce(Int64(0)) { $0 + $1.size })
                ).font(.caption)
              }.padding(.vertical, 8)
              ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in cacheRow(item, idx)
              }
            }
          }
        }
      }
      if !m.report.isEmpty {
        HStack {
          Text(m.report).font(.callout).lineLimit(3).help(m.report)
          Spacer()
          Button("Dismiss") { m.report = "" }
        }
      }
      Text(
        "Save work before Quit App. Finish package installs first. Trash and system data are excluded."
      ).font(.caption).foregroundStyle(.secondary)
      HStack {
        Text(
          m.chosen.isEmpty
            ? "No folders selected"
            : "\(m.chosen.count) selected · " + fmt(m.selected.reduce(0) { $0 + $1.size })
        ).bold()
        Spacer()
        Button("Deselect all") { m.deselectAll() }.disabled(m.chosen.isEmpty)
        Button("Review selection") {
          m.syncOpen()
          m.confirm = true
        }.buttonStyle(.borderedProminent).disabled(m.chosen.isEmpty)
      }
    }.onAppear { m.syncOpen() }.onReceive(
      Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    ) { _ in m.syncOpen() }
  }
  var reviewSheet: some View {
    let waiting = m.chosen.intersection(m.opened)
    return VStack(alignment: .leading, spacing: 14) {
      Text("Review selected items").font(.title.bold())
      Text(
        "Click a row to deselect it. Finish builds and sync offline work first.")
      if !waiting.isEmpty {
        Text("Save your work, then choose Quit App or deselect open apps.")
          .foregroundStyle(.orange)
        HStack {
          QuitControl(
            group: m.batch, excluded: m.excluded, filter: Set(m.selected.map { $0.bundle }))
          Button("Deselect open apps") { m.chosen.subtract(m.opened) }
        }
      }
      ScrollView {
        ForEach(Array(m.selected.enumerated()), id: \.element.id) { idx, item in
          cacheRow(item, idx, review: true)
        }
      }
      HStack {
        Button("Cancel") { m.confirm = false }.keyboardShortcut(.cancelAction)
        Spacer()
        Text("\(m.selected.count) selected · " + fmt(m.selected.reduce(Int64(0)) { $0 + $1.size })).bold()
        if m.page == 9 && m.deep.level == 2 {
          Button("Delete forever…", role: .destructive) { m.erasePrompt = true }
            .disabled(
              !waiting.isEmpty || m.selected.isEmpty || !m.selected.allSatisfy { $0.canErase }
            )
            .help("Only standard app Cache, Code Cache and GPUCache folders qualify.")
            .alert(
              "Permanently delete " + fmt(m.selected.reduce(Int64(0)) { $0 + $1.size }) + "?",
              isPresented: $m.erasePrompt
            ) {
              Button("Cancel", role: .cancel) {}
              Button("Delete forever", role: .destructive) {
                m.confirm = false
                m.clean(erase: true)
              }
            } message: {
              Text("These selected caches will bypass Smart Bin. This cannot be undone.")
            }
        }
        Button("Move to Smart Bin", role: .destructive) {
          m.syncOpen()
          guard m.chosen.isDisjoint(with: m.opened) else { return }
          m.confirm = false
          m.clean()
        }.disabled(!waiting.isEmpty || m.selected.isEmpty)
      }
    }.padding(22).frame(width: 650, height: 474).background(m.appearance.surface).tint(
      m.appearance.tint
    )
    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in m.syncOpen() }
  }
  var visible: [Entry] {
    m.rows.filter { e in
      (page != 4 || m.mode != 0 || e.size >= Int64(m.minimum) * 1_000_000)
        && (m.query.isEmpty || e.id.path.localizedCaseInsensitiveContains(m.query))
    }
  }
  var files: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Review paths before moving items to Smart Bin.", systemImage: "eye").font(
        .headline)
      if page == 4 {
        Picker("Find", selection: $m.mode) {
          ForEach(0..<6) { i in
            Text(
              ["Large files", "Installers", "Duplicates", "Broken links", "App traces", "Startup"][
                i]
            ).tag(i)
          }
        }.pickerStyle(.segmented).onChange(of: m.mode) { _, _ in
          m.rows = []
          m.status = ""
          m.query = ""
        }
        Text(
          [
            "Filter files by size.", "Find DMG, PKG and ISO installers.",
            "Compare same-size files by SHA-256. Empty and iCloud files are skipped. Matching files may both be needed.",
            "Find symbolic links with missing targets.",
            "Cache names with no matching app identifier. These may still be in use.",
            "Launch agents can run at login. Open System Settings for the full login items list.",
          ][m.mode]
        ).foregroundStyle(.secondary)
      } else {
        Text(
          page == 2
            ? "Compare the size of top-level folders and files. Totals exclude package contents and inaccessible items."
            : "Choose a project to find node_modules, build outputs, .git, virtual environments and Docker disk images. Docker images show space on disk. Other sizes are logical."
        ).foregroundStyle(.secondary)
      }
      HStack {
        if page == 4 && m.mode >= 4 {
          Button("Inspect") {
            m.rows = localList(m.mode == 5).filter { !blocked($0.id, m.excluded) }
            m.status = "Checked local entries"
          }
          if m.mode == 5 {
            Button("Login Items") {
              NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
            }
          }
        } else {
          Button("Choose folder") { m.choose() }.buttonStyle(.borderedProminent)
          if page == 3 {
            Button("Xcode") { m.run(home.appendingPathComponent("Library/Developer/Xcode")) }
            Button("Docker") {
              m.run(home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms"))
            }
          } else {
            Button("Downloads") { m.run(home.appendingPathComponent("Downloads")) }
          }
          if page == 4 && m.mode == 0 {
            Picker("Minimum", selection: $m.minimum) {
              ForEach([10, 100, 500, 1000], id: \.self) { v in Text("\(v) MB").tag(v) }
            }.frame(width: 175)
          }
        }
        Spacer()
      }
      search
      Text(
        m.status.isEmpty ? "Select a location to begin." : m.status + " · \(visible.count) shown"
      ).font(.caption)
      List(visible) { e in
        VStack {
          info(e.id.lastPathComponent, e.id, e.size)
          if let logical = e.virtualSize {
            Label(
              "On disk " + fmt(e.size) + "  ·  Logical size " + fmt(logical)
                + "  ·  Manage in Docker Desktop", systemImage: "externaldrive"
            ).font(.callout).foregroundStyle(.secondary).frame(
              maxWidth: .infinity, alignment: .leading)
          }
          if page == 2 {
            ProgressView(value: Double(e.size), total: Double(max(1, m.rows.first?.size ?? 1)))
          }
        }
      }.scrollContentBackground(.hidden).background(m.appearance.surface).clipShape(
        RoundedRectangle(cornerRadius: 10))
    }
  }
  var protection: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Label("Personal files are outside Smart Clean.", systemImage: "lock.shield").font(.headline)
        Text(
          "Restore items from Smart Bin. Permanent deletion cannot be undone."
        )
        Button("Protect a folder") { m.choose(true) }
        ForEach(m.excluded, id: \.self) { p in
          HStack {
            Text(p).lineLimit(2)
            Spacer()
            Button("Remove exclusion") { m.excluded.removeAll { $0 == p } }
          }
        }
        Divider()
        Text("Cleanup history").font(.title3.bold())
        if m.history.isEmpty { Text("No cleanup actions yet.") }
        ForEach(m.history.indices, id: \.self) { i in
          Text(m.history[i]).font(.callout).textSelection(.enabled)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  var body: some View {
    Group {
      if m.screen != 3 {
        Orbit(m: m).overlay(alignment: .topTrailing) { HomeUpdate(updates: m.updates, model: m) }
      } else {
        HStack(spacing: 0) {
          sidebar.disabled(m.deepBusy)
          Divider()
          VStack(alignment: .leading, spacing: 16) {
            HStack {
              Text(page == 1 ? "All caches" : labels[page]).font(.title.bold())
              if page == 1 {
                Spacer()
                Button("Rescan caches") { m.refresh() }
              }
              Spacer()
              if page == 5 {
                Label("Live · 2s", systemImage: "waveform.path.ecg").foregroundStyle(.secondary)
              }
            }
            if m.busy {
              ProgressView(page == 9 || m.note == "Rechecking selection…" ? m.note : "Inspecting files…")
            }
            if page == 1 {
              caches
            } else if page == 2 {
              StorageMap(disk: m.diskMap, model: m)
            } else if (3...4).contains(page) {
              files
            } else if page == 10 {
              BinPage(model: m, bin: m.bin)
            } else if page == 9 {
              DeepPage(m: m, scanState: m.deep)
            } else if page == 8 {
              AppsPage(catalog: m.catalog, model: m)
            } else if page == 5 {
              Monitor(meter: m.meter, style: m.appearance)
            } else if page == 6 {
              protection
            } else {
              ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                  UpdatePanel(updates: m.updates)
                  ThemeChooser(choice: $m.appearance)
                  Divider()
                  Text("Preferences").font(.title3.bold())
                  Picker("Default large file limit", selection: $m.minimum) {
                    ForEach([10, 100, 500, 1000], id: \.self) { v in Text("\(v) MB").tag(v) }
                  }.frame(width: 320)
                  Toggle("Reduce radar motion", isOn: $m.still)
                  Text(
                    "The last 50 cleanup reports are kept on this Mac. Protected folders are managed in Protection."
                  )
                  Button("Clear history") { m.history = [] }.disabled(m.history.isEmpty)
                }.frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.background {
          m.appearance.surface
          if m.appearance == .glass && !reduced {
            LinearGradient(
              colors: [.cyan.opacity(0.18), .clear, .indigo.opacity(0.09)], startPoint: .topLeading,
              endPoint: .bottomTrailing)
          }
        }.tint(m.appearance.tint).disabled(m.busy)
      }
    }.frame(minWidth: 870, minHeight: 620).preferredColorScheme(
      m.screen == 3 ? m.appearance.scheme : .light
    ).navigationTitle("PowNin")
      .sheet(isPresented: $m.confirm) { reviewSheet }
      .alert(
        (m.manual?.destination.rawValue ?? "Move item") + "?",
        isPresented: Binding(get: { m.manual != nil }, set: { if !$0 { m.manual = nil } }),
        presenting: m.manual
      ) { item in
        Button("Cancel", role: .cancel) {}
        Button(item.destination.rawValue, role: .destructive) { m.movePersonal(item) }
      } message: { item in
        Text(
          item.id.path
            + "\nThe entire item will move, including all contents. Close related apps first. Synced items may disappear from other devices."
        )
      }
      .alert(
        "Couldn’t Move Item",
        isPresented: Binding(get: { !m.binNotice.isEmpty }, set: { if !$0 { m.binNotice = "" } })
      ) {
        Button("OK") {}
      } message: {
        Text(m.binNotice)
      }
  }
}
@main struct PowNin: App {
  let model = Model()
  init() {
    if CommandLine.arguments.contains("--deep-check") {
      let caches = deepCandidates(model.excluded)
      assert(Set(caches.map { $0.id }).count == caches.count)
      print(
        "Groups",
        (1...5).map { g in fmt(caches.filter { $0.deepGroup == g }.reduce(0) { $0 + $1.size }) })
      let skip = Set(model.excluded + caches.map { $0.url.path })
      print("Candidates", fmt(caches.reduce(0) { $0 + $1.size }))
      for level in 0...2 {
        print("Mode", level, fmt(caches.filter { $0.level <= level }.reduce(0) { $0 + $1.size }))
      }
      let inventoryList = inventory()
      for (name, path) in inventoryList {
        let url =
          path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
        let a = measure(
          name, url, skip.union(nestedRoots(path, inventoryList)), Progress(totalUnitCount: 1)
        ) { _ in }
        if locations.contains(where: { $0.1 == path }) { print(name, a.size, a.partial) }
      }
      exit(0)
    }
    if CommandLine.arguments.contains("--app-check") {
      let apps = installedApps()
      let sizes = apps.compactMap { bundleBytes($0.id) }
      print("Bundles", apps.count, "measured", sizes.count, "total", fmt(sizes.reduce(0, +)))
      let items = scan()
      for g in 1...4 { print(g, fmt(items.filter { $0.group == g }.reduce(0) { $0 + $1.size })) }
      exit(0)
    }
    if CommandLine.arguments.contains("--scan-only") {
      var t = Tick()
      let items = scan { a in
        assert(a.done >= t.done && a.files >= t.files)
        t = a
      }
      assert(t.done == t.total && t.bytes == items.reduce(Int64(0)) { $0 + $1.size })
      print(t)
      print(capacity())
      exit(0)
    }
    if CommandLine.arguments.contains("--test") {
      assert(island != nil)
      guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
      else { fatalError("Missing icon") }
      print(
        "Icon sizes",
        (0..<CGImageSourceGetCount(source)).compactMap {
          CGImageSourceCreateImageAtIndex(source, $0, nil)?.width
        })

      let folder = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("fixture")
      let suite = "PowNinTests-" + UUID().uuidString
      let defaults = UserDefaults(suiteName: suite)!
      assert(Appearance.load(defaults) == .classic)
      for style in Appearance.allCases {
        style.save(defaults)
        assert(Appearance.load(defaults) == style)
      }
      assert(Appearance.glass.scheme == nil && Appearance.black.scheme == .dark)
      updateTests(defaults)
      defaults.removePersistentDomain(forName: suite)
      print("All theme preferences passed")
      try! testSmartBin()
      model.selectionTests()
      testCatalog()
      deepTests(folder)
      mapTests(folder)
      try! testOldDependencies()
      incrementalTests()
      checks(folder)
      model.meter.update()
      Thread.sleep(forTimeInterval: 0.3)
      model.meter.update()
      assert(model.meter.cards.count == 8)
      print(model.meter.cards.map { $0.value })
      print("Readable processes", model.meter.apps.count)
      assert(model.meter.traces.count == 8)
      assert(model.meter.apps.contains { $0.id == getpid() && $0.memory != nil })
      print(model.meter.cards.map { $0.detail })
      assert(model.chosen.isEmpty)
      print("Inspection tests passed")
      exit(0)
    }
  }
  var body: some Scene {
    Window("PowNin", id: "main") {
      Panel(m: model).onAppear { model.updates.scheduled() }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
          model.updates.scheduled()
        }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in model.updates.scheduled() }
    }.defaultSize(width: 1020, height: 680)
  }
}

let gold = Color.blue
let island: CGImage? = {
  guard let path = Bundle.main.url(forResource: "Island", withExtension: "png"),
    let src = CGImageSourceCreateWithURL(path as CFURL, nil)
  else { return nil }
  return CGImageSourceCreateImageAtIndex(src, 0, nil)
}()
struct Radar: View {
  let phase: Double
  var body: some View {
    Canvas { c, s in
      let r = s.width / 2
      c.translateBy(x: r, y: r)
      func dot(_ x: Double, _ y: Double, _ d: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - d, y: y - d, width: d * 2, height: d * 2))
      }
      c.clip(to: dot(0, 0, r))
      c.fill(dot(0, 0, r), with: .color(.blue.opacity(0.05)))
      for i in -4...4 {
        let p = Double(i) * r / 4
        var line = Path()
        line.move(to: CGPoint(x: p, y: -r))
        line.addLine(to: CGPoint(x: p, y: r))
        line.move(to: CGPoint(x: -r, y: p))
        line.addLine(to: CGPoint(x: r, y: p))
        c.stroke(line, with: .color(.white.opacity(0.2)), lineWidth: 0.7)
      }
      for j in 1...4 {
        c.stroke(
          dot(0, 0, r * Double(j) / 4 - 1), with: .color(gold.opacity(j == 4 ? 0.9 : 0.32)),
          lineWidth: 1)
      }
      for i in 0..<5 {
        let a = Double(i) * 2.52
        let d = r * Double(i + 2) / 7
        c.fill(dot(cos(a) * d, sin(a) * d, 2.5), with: .color(gold))
      }
      c.rotate(by: .radians(phase * 4.7))
      c.fill(
        dot(0, 0, r),
        with: .conicGradient(
          Gradient(colors: [.clear, .clear, .clear, gold.opacity(0.46)]), center: .zero))
      var ray = Path()
      ray.move(to: .zero)
      ray.addLine(to: CGPoint(x: r, y: 0))
      c.stroke(ray, with: .color(gold), lineWidth: 2)
    }
  }
}
struct Orbit: View {
  @ObservedObject var m: Model
  @Environment(\.accessibilityReduceMotion) var reduced
  var active: Bool { m.screen == 1 }
  var ready: Bool { m.screen == 0 }
  func content(_ phase: Double) -> some View {
    let t = m.tick
    return VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Brand()
      }
      Spacer(minLength: 5)
      Radar(phase: phase).frame(width: 68, height: 68)
      if !ready {
        Text(ready ? "READY TO SCAN" : active ? "SCANNING" : "SCAN COMPLETE").tracking(3).font(
          .system(size: 13, weight: .heavy)
        ).foregroundStyle(gold)
      }
      Text(ready ? "Cache Scan" : fmt(t.bytes)).font(.system(size: 58, weight: .black)).fontWidth(
        .condensed
      ).monospacedDigit().minimumScaleFactor(0.65).lineLimit(1)
      Text(
        ready
          ? "Find cache files on your Mac."
          : "\(t.files.formatted()) files checked   /   \(t.done) of \(t.total) folders"
      ).font(.system(size: 18, weight: .medium)).monospacedDigit()
      Text(
        active
          ? t.path
          : ready
            ? "Review them before cleanup."
            : m.note.isEmpty ? "\(m.items.count) cache folders found. Nothing moved." : m.note
      ).font(.system(size: ready ? 17 : 13, design: ready ? .default : .monospaced))
        .foregroundStyle(.black.opacity(0.8)).lineLimit(3).truncationMode(.middle).frame(
          minHeight: 36, alignment: .topLeading)
      Spacer().frame(height: 6)
      if active {
        VStack(alignment: .leading) {
          Text("FOLDER PROGRESS").font(.caption.bold()).tracking(2)
          GeometryReader { b in
            ZStack(alignment: .leading) {
              Rectangle().fill(.blue.opacity(0.18))
              Rectangle().fill(gold).frame(
                width: b.size.width * Double(t.done) / Double(max(1, t.total)))
            }
          }.frame(height: 7)
        }.frame(height: 56)
      } else {
        Button {
          if ready { m.refresh() } else { m.screen = 3 }
        } label: {
          HStack {
            Text(ready ? "Start Scan" : "Review Results")
            Spacer()
            Image(systemName: "arrow.right")
          }
          .font(.system(size: 20, weight: .black)).foregroundStyle(.black).padding(.horizontal, 22)
          .frame(width: 265, height: 56).background(
            Color(red: 0.79, green: 0.92, blue: 1), in: RoundedRectangle(cornerRadius: 12)
          ).overlay(RoundedRectangle(cornerRadius: 12).stroke(.blue, lineWidth: 1.5))
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
      }
      HStack(spacing: 15) {
        if !active {
          if !ready { Button("Scan again") { m.refresh() } }
          Button(ready ? "Downloads" : "Files") {
            m.go(4)
            m.run(home.appendingPathComponent("Downloads"))
          }
          if ready { Button("Deep Scan") { m.go(9) } }
          Button("Apps") { m.go(8) }
          Button("Status") { m.go(5) }
        }
      }.frame(height: 24).buttonStyle(.plain).font(.headline)
      Spacer(minLength: 5)
    }.frame(width: 350, alignment: .leading).padding(.leading, 48).padding(.vertical, 38)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background {
        GeometryReader { g in
          ZStack {
            if let island {
              Image(decorative: island, scale: 1).resizable().scaledToFill().frame(
                width: g.size.width, height: g.size.height, alignment: .trailing
              ).clipped()
            }
            LinearGradient(
              colors: [.white.opacity(0.94), .white.opacity(0.78), .clear, .clear],
              startPoint: .leading, endPoint: .trailing)
          }
        }
      }.foregroundStyle(.black).environment(\.colorScheme, .light)
  }
  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 25, paused: reduced || m.still || !active)) {
      ctx in
      content(reduced || m.still || !active ? 0 : ctx.date.timeIntervalSince(m.orbitStart))
    }
  }
}
