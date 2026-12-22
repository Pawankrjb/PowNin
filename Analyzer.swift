import CryptoKit
import SwiftUI

struct DiskCell: Identifiable, Codable {
  let id: URL
  let directory: Bool
  var bytes: Int64 = 0
  var partial = false
  var name: String { id.lastPathComponent }
  var stage = 0
  var size: String {
    if stage == 1 { return "Queued" }
    if stage == 2 && bytes == 0 { return "Sizing…" }
    if partial && bytes == 0 { return "Unavailable" }
    return (partial || stage == 2 ? "≥ " : "") + fmt(bytes)
  }
}
func tileRects(_ weights: [Double], _ frame: CGRect) -> [CGRect] {
  guard weights.count > 1 else { return weights.isEmpty ? [] : [frame] }
  let sum = weights.reduce(0, +)
  var n = 1
  var first = weights[0]
  while n < weights.count - 1 && first + weights[n] / 2 < sum / 2 {
    first += weights[n]
    n += 1
  }
  let wide = frame.width >= frame.height
  let halves = frame.divided(
    atDistance: (wide ? frame.width : frame.height) * first / sum,
    from: wide ? .minXEdge : .minYEdge)
  return tileRects(Array(weights.prefix(n)), halves.slice)
    + tileRects(Array(weights.dropFirst(n)), halves.remainder)
}
struct Branch: Codable {
  var size: Int64
  var files: Int
  var top: [DiskCell]
}
struct MapIndex: Codable {
  var root: String
  var device: Int32
  var inode: UInt64
  var cursor: UInt64
  var saved = Date()
  var rows = [DiskCell]()
  var top = [DiskCell]()
  var count = 0
  var partial = false
  var branches = [String: Branch]()
  static var folder: URL {
    fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(
      "in.sunnykishan.PowNin/Analyzer-v1", isDirectory: true)
  }
  static func key(_ root: URL) -> URL {
    let name = SHA256.hash(data: Data(root.path.utf8)).map { String(format: "%02x", $0) }.joined()
    return folder.appendingPathComponent(name + ".plist")
  }
  static func load(_ root: URL) -> MapIndex? {
    var st = stat()
    guard lstat(root.path, &st) == 0,
      let data = try? Data(contentsOf: key(root)), data.count < 8_000_000,
      let s = try? PropertyListDecoder().decode(Self.self, from: data),
      s.root == root.path, s.device == st.st_dev, s.inode == st.st_ino,
      (0...86400).contains(Date().timeIntervalSince(s.saved))
    else { return nil }
    return s
  }
  static let io = NSLock()
  static func clear() {
    io.lock()
    defer { io.unlock() }
    try? fm.removeItem(at: folder)
  }
  func save(_ flag: Progress) {
    guard rows.count < 5000, let data = try? PropertyListEncoder().encode(self),
      data.count < 8_000_000
    else { return }
    Self.io.lock()
    defer { Self.io.unlock() }
    guard !flag.isCancelled else { return }
    do {
      try fm.createDirectory(
        at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let dest = Self.key(URL(fileURLWithPath: root, isDirectory: true))
      try data.write(to: dest, options: .atomic)
      let keys: Set<URLResourceKey> = [.contentModificationDateKey]
      let entries = try fm.contentsOfDirectory(
        at: Self.folder, includingPropertiesForKeys: Array(keys)
      ).filter { $0.pathExtension == "plist" }
      let dated = entries.map {
        ($0, (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? Date.distantPast)
      }
      for entry in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(8) {
        try? fm.removeItem(at: entry.0)
      }
    } catch { return }
  }
  func reusable(_ changes: Set<String>) -> [String: Branch] {
    var result = branches
    let prefix = root == "/" ? "/" : root + "/"
    for change in changes {
      let path = URL(fileURLWithPath: change, isDirectory: false).standardizedFileURL.path
      guard path.hasPrefix(prefix),
        let first = path.dropFirst(prefix.count).split(separator: "/").first
      else { return [:] }
      result.removeValue(forKey: prefix + first)
    }
    return result
  }
  func replay() -> [String: Branch] {
    guard cursor != 0, Date().timeIntervalSince(saved) < 3600 else { return [:] }
    var paths = Set<String>()
    let valid = mapChanges(root, cursor) { p in
      if let p, paths.count < 10001 { paths.insert(String(cString: p)) }
    }
    guard valid != 0, paths.count <= 10000 else { return [:] }
    return reusable(paths)
  }
}

private final class MapScan {
  let lock = NSLock()
  var branches = [String: Branch]()
  var slots = 0
  var rows = [DiskCell](), top = [DiskCell]()
  var count = 0, partial = false, last = 0.0
  func snapshot(_ force: Bool = false) -> ([DiskCell], [DiskCell], Int, Bool)? {
    lock.lock()
    defer { lock.unlock() }
    let now = ProcessInfo.processInfo.systemUptime
    guard force || now - last > 0.15 else { return nil }
    last = now
    return (rows.sorted { $0.bytes > $1.bytes }, top, count, partial)
  }
  func merge(
    _ index: Int, _ size: Int64, _ n: Int, _ files: [DiskCell], _ incomplete: Bool, _ done: Bool
  ) {
    lock.lock()
    defer { lock.unlock() }
    let path = rows[index].id.path
    if !incomplete && slots < 16000 {
      let prev = branches[path] ?? Branch(size: 0, files: 0, top: [])
      let best = Array((prev.top + files).sorted { $0.bytes > $1.bytes }.prefix(100))
      slots += best.count - prev.top.count
      branches[path] = Branch(size: size, files: n + prev.files, top: best)
    } else {
      branches[path] = nil
    }
    rows[index].bytes = size
    rows[index].stage = done ? 0 : 2
    rows[index].partial = incomplete
    partial = partial || incomplete
    count += n
    if !files.isEmpty { top = Array((top + files).sorted { $0.bytes > $1.bytes }.prefix(100)) }
  }
}
private let ignored: Set<String> = [
  "/Volumes", "/System/Volumes", "/dev", "/net", "/home", "/private/var/vm",
]
func inspectDisk(
  _ root: URL, _ flag: Progress, reuse: [String: Branch] = [:],
  finish: (([String: Branch]) -> Void)? = nil,
  _ publish: ([DiskCell], [DiskCell], Int, Bool) -> Void
) {
  let scan = MapScan()
  let cancel: () -> Int32 = { flag.isCancelled ? 1 : 0 }
  let base = root.path == "/" ? "" : root.path
  let error = diskChildren(
    root.path,
    { raw, b, d in
      guard let raw else { return }
      let path = base + "/" + String(cString: raw)
      guard !ignored.contains(path) else { return }
      let cell = DiskCell(
        id: URL(fileURLWithPath: path, isDirectory: d != 0), directory: d != 0, bytes: b,
        stage: d == 0 ? 0 : 1)
      scan.rows.append(cell)
      if d == 0 {
        scan.count += 1
        scan.top.append(cell)
      }
    }, cancel)
  if flag.isCancelled { return }
  scan.partial = error != 0
  scan.top = Array(scan.top.sorted { $0.bytes > $1.bytes }.prefix(100))
  func emit(_ force: Bool) {
    if let (rows, top, n, p) = scan.snapshot(force) { publish(rows, top, n, p) }
  }
  for i in scan.rows.indices where scan.rows[i].directory {
    if let old = reuse[scan.rows[i].id.path] {
      scan.merge(i, old.size, old.files, old.top, false, true)
    }
  }
  emit(true)
  let jobs = scan.rows.enumerated().filter { $0.element.directory && $0.element.stage == 1 }.map {
    ($0.offset, $0.element.id.path)
  }
  let queue = OperationQueue()
  queue.maxConcurrentOperationCount = 4
  queue.qualityOfService = .userInitiated
  let priority = ["/Users", "/Applications", "/opt", "/Library"]
  let sorted = jobs.sorted {
    (priority.firstIndex(of: $0.1) ?? 4) < (priority.firstIndex(of: $1.1) ?? 4)
  }
  for (index, path) in sorted {
    if flag.isCancelled { break }
    queue.addOperation {
      var stack = [path]
      var size: Int64 = 0
      var n = 0
      var partial = false
      var files = [DiskCell]()
      var last = ProcessInfo.processInfo.systemUptime
      var threshold: Int64 = -1
      scan.merge(index, 0, 0, [], false, false)
      while let dir = stack.popLast() {
        if flag.isCancelled { return }
        let failed = diskChildren(
          dir,
          { ptr, b, d in
            guard let ptr else { return }
            if d != 0 {
              let child = dir + "/" + String(cString: ptr)
              if !ignored.contains(child) { stack.append(child) }
            } else {
              size += b
              n += 1
              if b > threshold {
                files.append(
                  DiskCell(
                    id: URL(fileURLWithPath: dir + "/" + String(cString: ptr), isDirectory: false),
                    directory: false, bytes: b))
                if files.count >= 200 {
                  files = Array(files.sorted { $0.bytes > $1.bytes }.prefix(100))
                  threshold = files[99].bytes
                }
              }
            }
          }, cancel)
        partial = partial || failed != 0
        let now = ProcessInfo.processInfo.systemUptime
        if now - last > 0.12 {
          scan.merge(index, size, n, files, partial, false)
          files = []
          n = 0
          last = now
        }
      }
      scan.merge(index, size, n, files, partial, true)
    }
  }
  while queue.operationCount > 0 {
    if flag.isCancelled {
      queue.cancelAllOperations()
      return
    }
    Thread.sleep(forTimeInterval: 0.035)
    emit(false)
  }
  if !flag.isCancelled {
    emit(true)
    finish?(scan.branches)
  }
}
enum AnalyzerView {
  case folder, largest
}
final class DiskMap: ObservableObject {
  @Published var rows = [DiskCell]()
  @Published var large = [DiskCell]()
  @Published var root: URL? = nil
  @Published var busy = false
  @Published var partial = false
  @Published var view = AnalyzerView.folder
  @Published var finderError = ""
  @Published var count = 0
  @Published var reused = 0
  func clearHistory() {
    stop()
    MapIndex.clear()
    rows = []
    large = []
    root = nil
    count = 0
    cached = false
    reused = 0
  }
  @Published var cached = false
  var token = Progress(totalUnitCount: 1)
  func stop() {
    if busy {
      token.cancel()
      rows = rows.map { item in
        var c = item
        if c.stage != 0 {
          c.stage = 0
          c.partial = true
        }
        return c
      }
      partial = true
      busy = false
    }
  }
  func open(
    _ url: URL, refresh: Bool = false, view: AnalyzerView = .folder
  ) {
    stop()
    cached = false
    reused = 0
    let flag = Progress(totalUnitCount: 1)
    token = flag
    root = url
    rows = []
    large = []
    busy = true
    partial = false
    self.view = view
    count = 0
    DispatchQueue.global(qos: .userInitiated).async {
      let old = refresh ? nil : MapIndex.load(url)
      if let old {
        DispatchQueue.main.async {
          guard !flag.isCancelled else { return }
          self.cached = true
          self.rows = old.rows
          self.large = old.top
          self.count = old.count
          self.partial = old.partial
        }
      }
      let cursor = mapCursor()
      let reuse = old?.replay() ?? [:]
      if flag.isCancelled { return }
      var st = stat()
      let valid = lstat(url.path, &st) == 0
      var index = MapIndex(root: url.path, device: st.st_dev, inode: st.st_ino, cursor: cursor)
      inspectDisk(url, flag, reuse: reuse, finish: { index.branches = $0 }) { rows, top, n, p in
        index.rows = rows
        index.top = top
        index.count = n
        index.partial = p
        if old != nil { return }
        DispatchQueue.main.async {
          guard !flag.isCancelled else { return }
          self.rows = rows
          self.large = top
          self.count = n
          self.partial = p
        }
      }
      guard !flag.isCancelled else { return }
      let final = index
      DispatchQueue.main.async {
        guard !flag.isCancelled else { return }
        self.rows = final.rows
        self.large = final.top
        self.count = final.count
        self.partial = final.partial
        self.reused = final.branches.keys.filter { reuse[$0] != nil }.count
        self.cached = false
        self.busy = false
      }
      if valid { index.save(flag) }
    }
  }
  func visit(_ cell: DiskCell) {
    if cell.directory {
      open(cell.id)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([cell.id])
    }
  }
  func refreshAfterMove(_ item: URL) {
    guard let root else { return }
    open(
      item.path == root.path ? root.deletingLastPathComponent() : root, refresh: true,
      view: view)
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    if panel.runModal() == .OK, let url = panel.url {
      open(url)
    }
  }
}
struct StorageMap: View {
  @ObservedObject var disk: DiskMap
  @ObservedObject var model: Model
  let palette: [Color] = [
    Color(red: 0.52, green: 0.35, blue: 0.27), Color(red: 0.59, green: 0.37, blue: 0.13),
    Color(red: 0.65, green: 0.28, blue: 0.16), Color(red: 0.24, green: 0.4, blue: 0.42),
    Color(red: 0.36, green: 0.34, blue: 0.46),
  ]
  var list: [DiskCell] { disk.view == .largest ? disk.large : disk.rows }
  func navigate(_ url: URL) {
    disk.open(url)
  }
  var scanSummary: String {
    let status = disk.cached ? "Cached · Checking…  " : disk.busy ? "Sizing · ≥ " : ""
    let size = fmt(disk.rows.reduce(Int64(0)) { $0 + $1.bytes })
    return status + size + " · " + String(disk.count) + " files"
      + (disk.partial ? " · Partial scan" : "")
  }
  var trail: [URL] {
    var items = [URL]()
    var u = disk.root
    while let v = u {
      items.insert(v, at: 0)
      u = v.path == "/" ? nil : v.deletingLastPathComponent()
    }
    return items
  }
  func finderButton(_ url: URL, directory: Bool) -> some View {
    let title = directory ? "Open Folder in Finder" : "Show in Finder"
    return Button {
      if directory {
        if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path) {
          disk.finderError = "Finder could not open " + url.path
        }
      } else {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    } label: {
      Label(title, systemImage: "folder")
    }.help(title)
  }
  @ViewBuilder func actions(_ url: URL, directory: Bool) -> some View {
    finderButton(url, directory: directory)
    Menu {
      Button("Move to Mac Trash…") { model.offer(url, fromAnalyzer: true, destination: .macTrash) }
      Button("Move to Smart Bin…") { model.offer(url, fromAnalyzer: true) }
    } label: {
      Label("Move to Mac Trash or Smart Bin…", systemImage: "trash")
    }.menuIndicator(.hidden).help("Move \(url.lastPathComponent) to Mac Trash or Smart Bin…")
  }
  func tiles(_ size: CGSize) -> some View {
    let cells = Array(list.prefix(18).filter { $0.bytes > 0 })
    let rects = tileRects(cells.map { Double($0.bytes) }, CGRect(origin: .zero, size: size))
    return ZStack(alignment: .topLeading) {
      Color.clear
      ForEach(cells.indices, id: \.self) { i in
        let c = cells[i]
        let r = rects[i]
        Button {
          disk.visit(c)
        } label: {
          ZStack {
            RoundedRectangle(cornerRadius: 9).fill(palette[i % palette.count])
            if r.width > 55 && r.height > 40 {
              VStack(spacing: 5) {
                if r.height > 85 { Image(systemName: c.directory ? "folder" : "doc").font(.title2) }
                Text(c.name).bold().lineLimit(1).truncationMode(.middle)
                Text(c.size).font(.caption.monospacedDigit()).lineLimit(1)
              }.padding(5).foregroundStyle(.white)
            }
          }.frame(width: max(0, r.width - 4), height: max(0, r.height - 4)).clipped()
        }.buttonStyle(.plain).help(c.id.path + " · " + c.size).contextMenu {
          actions(c.id, directory: c.directory)
        }.position(x: r.midX, y: r.midY)
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button("Whole Disk") { navigate(URL(fileURLWithPath: "/")) }
        Button("Home") { navigate(home) }
        Button("Select folder…") { disk.choose() }.buttonStyle(
          .borderedProminent)
        Spacer()
        if disk.busy {
          ProgressView().controlSize(.small)
          Button("Stop") { disk.stop() }
        } else if let root = disk.root {
          Button("Rescan") {
            disk.open(root, refresh: true, view: disk.view)
          }
          Button {
            disk.clearHistory()
          } label: {
            Image(systemName: "clock.arrow.circlepath")
          }.help("Clear saved Analyzer scans")
        }
      }
      if let root = disk.root {
        HStack {
          Button {
            navigate(root.deletingLastPathComponent())
          } label: {
            Image(systemName: "chevron.left")
          }.disabled(root.path == "/")
          ScrollView(.horizontal, showsIndicators: false) {
            HStack {
              ForEach(trail.reversed(), id: \.self) { u in
                Button(u.path == "/" ? "Disk" : u.lastPathComponent) { navigate(u) }.buttonStyle(
                  .plain)
                if u.path != "/" { Image(systemName: "chevron.left").foregroundStyle(.secondary) }
              }
            }
          }
          finderButton(root, directory: true).labelStyle(.iconOnly)
        }
        Picker("Show", selection: $disk.view) {
          Text("This Folder").tag(AnalyzerView.folder)
          Text("Largest Files").tag(AnalyzerView.largest)
        }.labelsHidden().pickerStyle(.segmented)
        Text(scanSummary).font(.headline)
        if disk.reused > 0 {
          Text("Reused " + String(disk.reused) + " unchanged folders · Rescan for a full check")
            .font(.caption).foregroundStyle(.secondary)
        }
        HStack(spacing: 14) {
          VStack {
            ScrollView {
              LazyVStack(spacing: 6) {
                ForEach(list) { c in
                  HStack(spacing: 8) {
                    Button {
                      disk.visit(c)
                    } label: {
                      HStack {
                        Image(systemName: c.directory ? "folder" : "doc").foregroundStyle(
                          Color.accentColor)
                        VStack(alignment: .leading) {
                          Text(c.name).lineLimit(1).truncationMode(.middle)
                          Text(c.size).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: c.directory ? "chevron.right" : "arrow.up.right").font(
                          .caption)
                      }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(c.id.path)
                    actions(c.id, directory: c.directory).labelStyle(.iconOnly)
                  }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .contextMenu {
                      actions(c.id, directory: c.directory)
                    }
                }
              }
            }
          }.frame(width: 265)
          GeometryReader { geo in tiles(geo.size) }
        }
        Text(
          "Click a folder to explore. Use the Finder or trash button beside an item, or right-click a map tile for both actions."
        ).font(.caption).foregroundStyle(.secondary)
      } else {
        Spacer()
        VStack(spacing: 14) {
          Image(systemName: "rectangle.split.3x1").font(.system(size: 48)).foregroundStyle(.orange)
          Text("Where is your space going?").font(.title2.bold())
          Text("Choose a folder or disk above to map its contents.").foregroundStyle(.secondary)
          Button("Analyze Home") { disk.open(home) }.buttonStyle(.borderedProminent)
        }.frame(maxWidth: .infinity)
        Spacer()
      }
    }.onDisappear { disk.stop() }
      .alert(
        "Open in Finder",
        isPresented: Binding(
          get: { !disk.finderError.isEmpty }, set: { if !$0 { disk.finderError = "" } }
        )
      ) {
        Button("OK") {}
      } message: {
        Text(disk.finderError)
      }
  }
}
func mapTests(_ root: URL) {
  let boxes = tileRects([6, 3, 1], CGRect(x: 0, y: 0, width: 100, height: 100))
  assert(boxes.map { $0.width * $0.height } == [6000, 3000, 1000])
  var rows = [DiskCell]()
  var large = [DiskCell]()
  var n = 0
  inspectDisk(root.resolvingSymlinksInPath(), Progress(totalUnitCount: 1)) {
    if rows.isEmpty { assert($0.contains { $0.stage == 1 }) }
    rows = $0
    large = $1
    n = $2
    assert(!$3)
  }
  assert(rows.contains { $0.name == "node_modules" && $0.directory })
  assert(large.contains { $0.name == "a" })
  assert(n >= 3 && rows.allSatisfy { $0.stage == 0 })
  let flag = Progress(totalUnitCount: 1)
  flag.cancel()
  inspectDisk(root, flag) { _, _, _, _ in assertionFailure("Cancelled scan published results") }
  print("Storage map and nested file checks passed")
}

// Isolated fixture: inject the paths a change-history replay would report.
func incrementalTests() {
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    .resolvingSymlinksInPath()
  let a = root.appendingPathComponent("changed/nested", isDirectory: true)
  let b = root.appendingPathComponent("stable", isDirectory: true)
  try! fm.createDirectory(at: a, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  try! fm.createDirectory(at: b, withIntermediateDirectories: true)
  let old = a.appendingPathComponent("old")
  let new = a.appendingPathComponent("new")
  try! Data(repeating: 1, count: 32000).write(to: old)
  try! Data(repeating: 2, count: 8192).write(to: b.appendingPathComponent("keep"))
  func run(_ reuse: [String: Branch]) -> MapIndex {
    var s = MapIndex(root: root.path, device: 0, inode: 0, cursor: 0)
    inspectDisk(root, Progress(totalUnitCount: 1), reuse: reuse, finish: { s.branches = $0 }) {
      rows, top, count, partial in
      s.rows = rows
      s.top = top
      s.count = count
      s.partial = partial
    }
    return s
  }
  let encoded = try! PropertyListEncoder().encode(run([:]))
  let first = try! PropertyListDecoder().decode(MapIndex.self, from: encoded)
  assert(first.count == 2 && first.branches.count == 2)
  try! fm.removeItem(at: old)
  try! Data(repeating: 3, count: 64000).write(to: new)
  let reuse = first.reusable([old.path, new.path])
  assert(reuse.count == 1 && reuse[b.path] != nil && first.reusable([root.path]).isEmpty)
  let updated = run(reuse)
  let fresh = run([:])
  assert(updated.count == fresh.count && updated.count == 2 && !updated.partial)
  assert(updated.rows.map { $0.bytes } == fresh.rows.map { $0.bytes })
  assert(Set(updated.top.map { $0.id.path }) == Set(fresh.top.map { $0.id.path }))
  assert(updated.top.contains { $0.id.path == new.path })
  print("Incremental create/delete, largest files and snapshot checks passed")
}
