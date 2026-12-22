import CryptoKit
import SwiftUI

struct BinFailure: LocalizedError {
  let reason: String
  init(_ s: String) { reason = s }
  var errorDescription: String? { reason }
}
struct FileStamp: Codable, Equatable {
  let inode: UInt64
  let born: Int
  let ns: Int
  let directory: Bool
  init(_ url: URL) throws {
    var s = stat()
    guard lstat(url.path, &s) == 0,
      (s.st_mode & S_IFMT) == S_IFDIR || (s.st_mode & S_IFMT) == S_IFREG
    else { throw BinFailure("Missing item or unsupported link.") }
    inode = s.st_ino
    born = s.st_birthtimespec.tv_sec
    ns = s.st_birthtimespec.tv_nsec
    directory = (s.st_mode & S_IFMT) == S_IFDIR
  }
}
struct BinRecord: Identifiable, Codable, Equatable {
  let id: UUID
  let path: String
  let stamp: FileStamp
  let date: Date
  let size: Int64?
  var url: URL { URL(fileURLWithPath: path, isDirectory: stamp.directory) }
  var name: String { url.lastPathComponent }
  var kind: String {
    stamp.directory ? (url.pathExtension.lowercased() == "app" ? "App" : "Folder") : "File"
  }
}
struct Vault {
  let root: URL
  static let standard = Vault(
    root: home.appendingPathComponent(
      "Library/Application Support/in.sunnykishan.PowNin/SmartBin", isDirectory: true))
  func slot(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
  func payload(_ id: UUID) -> URL { slot(id).appendingPathComponent("payload") }
  func metadata(_ id: UUID) -> URL { slot(id).appendingPathComponent("record.json") }
  func validDir(_ dir: URL) -> Bool {
    dir.resolvingSymlinksInPath().path == dir.path && (try? FileStamp(dir).directory) == true
  }
  func read(_ id: UUID) -> BinRecord? {
    guard validDir(root), validDir(slot(id)), (try? FileStamp(metadata(id)).directory) == false,
      let data = try? Data(contentsOf: metadata(id)),
      let row = try? JSONDecoder().decode(BinRecord.self, from: data),
      row.id == id, row.path.hasPrefix("/"), row.url.standardizedFileURL.path == row.path,
      (try? FileStamp(payload(id))) == row.stamp
    else { return nil }
    return row
  }
  func list() throws -> [BinRecord] {
    if !fm.fileExists(atPath: root.path) { return [] }
    guard validDir(root) else { throw BinFailure("Smart Bin location changed.") }
    return try fm.contentsOfDirectory(atPath: root.path).compactMap { UUID(uuidString: $0) }
      .compactMap { read($0) }.sorted { $0.date > $1.date }
  }
  func move(_ from: URL, _ to: URL) throws {
    guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
      let code = errno
      if code == EEXIST {
        throw BinFailure("Original path occupied. Rename the existing item first.")
      }
      if code == EXDEV { throw BinFailure("Cross-volume moves are unavailable.") }
      throw BinFailure(String(cString: strerror(code)))
    }
  }
  func store(_ u: URL, _ bytes: Int64?, _ excluded: [String], expected: FileStamp? = nil) throws {
    let stamp = try FileStamp(u)
    guard expected == nil || stamp == expected, u.resolvingSymlinksInPath().path == u.path,
      !blocked(u, excluded + [root.path, home.appendingPathComponent(".Trash").path]), u.path != "/"
    else { throw BinFailure("Protected, changed or linked item.") }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard validDir(root) else { throw BinFailure("Invalid Smart Bin location.") }
    let r = BinRecord(id: UUID(), path: u.path, stamp: stamp, date: Date(), size: bytes)
    try fm.createDirectory(
      at: slot(r.id), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    do {
      try JSONEncoder().encode(r).write(to: metadata(r.id), options: .atomic)
      guard try FileStamp(u) == stamp else { throw BinFailure("Item changed.") }
      try move(u, payload(r.id))
    } catch {
      tidy(r.id)
      throw error
    }
  }
  func tidy(_ id: UUID) {
    guard validDir(root), validDir(slot(id)) else { return }
    var s = stat()
    guard lstat(payload(id).path, &s) != 0, errno == ENOENT else { return }
    unlink(metadata(id).path)
    rmdir(slot(id).path)
  }
  func finish(_ r: BinRecord, restore: Bool, excluded: [String]) throws {
    guard read(r.id) == r else { throw BinFailure("Stored item changed or missing.") }
    if restore {
      let parent = r.url.deletingLastPathComponent()
      guard parent.resolvingSymlinksInPath().path == parent.path,
        !blocked(r.url, [root.path, home.appendingPathComponent(".Trash").path])
      else { throw BinFailure("Destination changed. Check the original folder.") }
      if !fm.fileExists(atPath: parent.path), parent.path.hasPrefix(home.path + "/") {
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
      }
      guard validDir(parent) else { throw BinFailure("Original folder unavailable.") }
      try move(payload(r.id), r.url)
    } else {
      guard !blocked(r.url, excluded), !blocked(payload(r.id), excluded) else {
        throw BinFailure("Protected. Restore this item instead.")
      }
      try fm.removeItem(at: payload(r.id))
    }
    tidy(r.id)
  }
}

struct ManualMove: Identifiable {
  let id: URL
  let stamp: FileStamp
  let fromAnalyzer: Bool
  let destination: MoveDestination
}
enum MoveDestination: String {
  case smartBin = "Move to Smart Bin"
  case macTrash = "Move to Mac Trash"

  func allowsSharedPath(_ path: String) -> Bool {
    self == .macTrash && (path.hasPrefix("/Applications/") || path.hasPrefix("/Library/"))
  }
}
private let standardHomeFolders: Set<String> = [
  "applications", "desktop", "documents", "downloads", "library", "movies", "music", "pictures",
  "public", "sites",
]
func personalStamp(
  _ u: URL, _ excluded: [String], homeFolder: URL = home, fromAnalyzer: Bool = false,
  destination: MoveDestination = .smartBin
) throws -> FileStamp {
  let path = u.path
  guard !blocked(u, excluded) else {
    throw BinFailure("This item is protected or contains a protected folder.")
  }
  let inHome = path.hasPrefix(homeFolder.path + "/")
  guard inHome || destination.allowsSharedPath(path) else {
    throw BinFailure(
      destination == .macTrash
        ? "Choose an item inside your home folder, /Applications or /Library."
        : "Choose a personal item inside your home folder.")
  }
  guard u.resolvingSymlinksInPath().path == path else {
    throw BinFailure("This path goes through a link. Open its original location in Finder.")
  }
  let parts = path.dropFirst(inHome ? homeFolder.path.count + 1 : 1).split(separator: "/")
  let top = parts.first?.lowercased() ?? ""
  if inHome, parts.count == 1, standardHomeFolders.contains(top) {
    throw BinFailure(
      "PowNin keeps the \(u.lastPathComponent) folder in place. Open it in Storage Analyzer and use the trash button beside the item you want to remove."
    )
  }
  if blocked(u, [Vault.standard.root.path, homeFolder.appendingPathComponent(".Trash").path]) {
    throw BinFailure("This location is used by Smart Bin or macOS Trash.")
  }
  let extensions = parts.map { ($0.description as NSString).pathExtension.lowercased() }
  if destination == .macTrash {
    if extensions.contains("app") {
      guard extensions.last == "app", let app = Installed.read(u) else {
        throw BinFailure("Select the whole app in Applications to remove it.")
      }
      if let reason = app.restriction(excluded, open: openApps()) {
        throw BinFailure("This app cannot be moved to Trash. " + reason)
      }
    }
    return try FileStamp(u)
  }
  guard !extensions.contains("app") else {
    throw BinFailure("Use the Applications page to review apps for removal.")
  }
  guard
    !extensions.contains(where: {
      ["photoslibrary", "photolibrary", "raw", "qcow2", "bundle", "framework"].contains($0)
    })
  else {
    throw BinFailure(
      "PowNin excludes photo libraries, disk images and software bundles from manual cleanup.")
  }
  if !fromAnalyzer
    && (top == "library" || top == "applications" || parts.contains(where: { $0.hasPrefix(".") }))
  {
    throw BinFailure(
      "Open this location in Storage Analyzer to review and move the individual item.")
  }
  return try FileStamp(u)
}
func personalItem(_ u: URL, _ excluded: [String]) -> Bool {
  (try? personalStamp(u, excluded)) != nil
}
final class SmartBin: ObservableObject {
  @Published var rows = [BinRecord]()
  @Published var measured = [UUID: Int64]()
  var measureToken = UUID()
  func size(_ record: BinRecord) -> Int64? { record.size ?? measured[record.id] }
  func total(_ records: [BinRecord]) -> String {
    let values = records.compactMap { size($0) }
    if values.isEmpty && !records.isEmpty { return "Measuring…" }
    return (values.count < records.count ? "≥ " : "") + fmt(values.reduce(0, +))
  }
  @Published var selected = Set<UUID>()
  @Published var query = ""
  @Published var message = ""
  @Published var pending = [BinRecord]()
  @Published var confirm = false
  @Published var busy = false
  @Published var all = false
  func reload() {
    do {
      rows = try Vault.standard.list()
      selected.formIntersection(rows.map { $0.id })
      let ticket = UUID()
      measureToken = ticket
      let missing = rows.filter { $0.size == nil }
      if !missing.isEmpty {
        DispatchQueue.global(qos: .utility).async {
          for record in missing {
            if let bytes = bundleBytes(Vault.standard.payload(record.id)) {
              DispatchQueue.main.async {
                if self.measureToken == ticket { self.measured[record.id] = bytes }
              }
            }
          }
        }
      }
    } catch {
      message = error.localizedDescription
      rows = []
      selected = []
    }
  }
  var shown: [BinRecord] {
    rows.filter { query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) }
  }
  var picked: [BinRecord] { shown.filter { selected.contains($0.id) } }
  func ask(_ empty: Bool) {
    all = empty
    pending = empty ? rows : picked
    confirm = true
  }
  func run(_ entries: [BinRecord], restore: Bool, model: Model) {
    guard !busy, !entries.isEmpty else { return }
    busy = true
    model.busy = true
    model.note = restore ? "Restoring…" : "Emptying selected Smart Bin items…"
    let exclusions = model.excluded
    DispatchQueue.global(qos: .userInitiated).async {
      var failures = [String]()
      for r in entries.sorted(by: { $0.path.count < $1.path.count }) {
        do { try Vault.standard.finish(r, restore: restore, excluded: exclusions) } catch {
          failures.append(r.name + " · " + error.localizedDescription)
        }
      }
      let result =
        (restore ? "Restored " : "Permanently deleted ") + String(entries.count - failures.count)
        + " of " + String(entries.count)
      let detail = failures.joined(separator: "\n")
      DispatchQueue.main.async {
        model.busy = false
        model.note = ""
        self.busy = false
        self.pending = []
        self.selected = []
        self.message = result + (detail.isEmpty ? "" : "\n" + detail)
        model.history = Array(([Date().formatted() + " · " + result] + model.history).prefix(50))
        model.catalog.hasLoaded = false
        model.disk = capacity()
        self.reload()
      }
    }
  }
}
extension Model {
  func chooseBinItem() {
    let p = NSOpenPanel()
    p.canChooseFiles = true
    p.canChooseDirectories = true
    p.prompt = "Review"
    if p.runModal() == .OK, let u = p.url { offer(u) }
  }
  func offer(_ u: URL, fromAnalyzer: Bool = false, destination: MoveDestination = .smartBin) {
    do {
      let stamp = try personalStamp(
        u, excluded, fromAnalyzer: fromAnalyzer, destination: destination)
      manual = ManualMove(id: u, stamp: stamp, fromAnalyzer: fromAnalyzer, destination: destination)
    } catch {
      binNotice = error.localizedDescription
    }
  }
  func movePersonal(_ item: ManualMove) {
    do {
      guard
        try personalStamp(
          item.id, excluded, fromAnalyzer: item.fromAnalyzer, destination: item.destination)
          == item.stamp
      else {
        throw BinFailure("The item changed. Review it again before moving it.")
      }
      switch item.destination {
      case .smartBin:
        try Vault.standard.store(
          item.id, bundleBytesForBin(item.id, item.stamp), excluded, expected: item.stamp)
        bin.message = "Moved " + item.id.lastPathComponent + " to Smart Bin."
        bin.reload()
      case .macTrash:
        try fm.trashItem(at: item.id, resultingItemURL: nil)
      }
      rows.removeAll { $0.id.path == item.id.path || $0.id.path.hasPrefix(item.id.path + "/") }
      if page == 2 {
        diskMap.refreshAfterMove(item.id)
      } else {
        go(10)
      }
    } catch { binNotice = error.localizedDescription }
  }
}
func bundleBytesForBin(_ u: URL, _ stamp: FileStamp) -> Int64? {
  if stamp.directory { return nil }
  var s = stat()
  guard lstat(u.path, &s) == 0 else { return nil }
  return s.st_blocks * 512
}
struct BinPage: View {
  @ObservedObject var model: Model
  @ObservedObject var bin: SmartBin
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("PowNin Trash", systemImage: "trash").font(.title3.bold())
        Text("· " + String(bin.rows.count) + " items · " + bin.total(bin.rows)).foregroundStyle(
          .secondary)
        Spacer()
        Button("Move files or folders…") { model.chooseBinItem() }
        Button("Refresh") { bin.reload() }
      }
      Text(
        "Stored separately from macOS Trash. Restore returns items to their original paths. Only permanent deletion frees space."
      ).foregroundStyle(.secondary)
      TextField("Search original names and paths", text: $bin.query).textFieldStyle(.roundedBorder)
      HStack {
        Button("Select shown") { bin.selected = Set(bin.shown.map { $0.id }) }
        Button("None") { bin.selected = [] }
        Spacer()
        Button("Restore All") { bin.run(bin.rows, restore: true, model: model) }.disabled(
          bin.rows.isEmpty)
        Button("Empty PowNin Trash…", role: .destructive) { bin.ask(true) }.disabled(
          bin.rows.isEmpty)
      }
      if bin.shown.isEmpty {
        Spacer()
        Text(bin.rows.isEmpty ? "Smart Bin is empty" : "No matching items").font(.title3)
          .foregroundStyle(.secondary).frame(maxWidth: .infinity)
        Spacer()
      } else {
        List(bin.shown) { r in
          HStack(spacing: 10) {
            Toggle(
              "",
              isOn: Binding(
                get: { bin.selected.contains(r.id) },
                set: { on in if on { bin.selected.insert(r.id) } else { bin.selected.remove(r.id) }
                })
            ).toggleStyle(.checkbox).labelsHidden()
            Image(systemName: r.kind == "App" ? "app" : r.stamp.directory ? "folder.fill" : "doc")
              .foregroundStyle(model.appearance.tint).font(.title2)
            VStack(alignment: .leading, spacing: 3) {
              Text(r.name).bold().lineLimit(1)
              Text(r.path).lineLimit(1).truncationMode(.middle).help(r.path)
              Text(r.kind + " · " + r.date.formatted()).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(bin.size(r).map(fmt) ?? "—").monospacedDigit()
            Button("Restore") { bin.run([r], restore: true, model: model) }.buttonStyle(.bordered)
          }.padding(.vertical, 5)
        }.scrollContentBackground(.hidden)
      }
      if !bin.message.isEmpty {
        ScrollView {
          Text(bin.message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 54)
      }
      HStack {
        Text(String(bin.picked.count) + " selected · " + bin.total(bin.picked)).bold()
        Spacer()
        Button("Delete Permanently…", role: .destructive) { bin.ask(false) }
        Button("Restore Selected") { bin.run(bin.picked, restore: true, model: model) }.buttonStyle(
          .borderedProminent)
      }.disabled(bin.picked.isEmpty)
    }.onAppear {
      bin.selected = []
      bin.query = ""
      bin.reload()
    }
    .alert(
      bin.all ? "Empty PowNin Trash?" : "Delete selected items forever?", isPresented: $bin.confirm
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Delete Permanently", role: .destructive) {
        bin.run(bin.pending, restore: false, model: model)
      }
    } message: {
      Text(
        String(bin.pending.count) + " items (" + bin.total(bin.pending) + ")"
          + (bin.all ? ", including any hidden by search" : "")
          + " will be permanently deleted. This cannot be undone. Your macOS Trash is untouched.")
    }
  }
}
func testSmartBin() throws {
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
    UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let v = Vault(root: root.appendingPathComponent("vault", isDirectory: true))
  let one = root.appendingPathComponent("one")
  let two = root.appendingPathComponent("two")
  try fm.createDirectory(at: one, withIntermediateDirectories: false)
  try fm.createDirectory(at: two, withIntermediateDirectories: false)
  let a = one.appendingPathComponent("same")
  let b = two.appendingPathComponent("same")
  try Data([1]).write(to: a)
  try Data([2]).write(to: b)
  let stamp = try personalStamp(one, [], homeFolder: root)
  try v.store(one, nil, [], expected: stamp)
  let movedFolder = try v.list()[0]
  try v.finish(movedFolder, restore: true, excluded: [])
  assert((try? Data(contentsOf: a)) == Data([1]))
  assert((try? personalStamp(one, [a.path], homeFolder: root)) == nil)
  let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
  try fm.createDirectory(at: downloads, withIntermediateDirectories: false)
  let project = downloads.appendingPathComponent("old-project", isDirectory: true)
  try fm.createDirectory(at: project, withIntermediateDirectories: false)
  assert((try? personalStamp(downloads, [], homeFolder: root)) == nil)
  assert((try? personalStamp(project, [], homeFolder: root))?.directory == true)
  for relative in ["Library/Caches/sample", "Applications/old-project", ".workspace/node_modules"] {
    let folder = root.appendingPathComponent(relative, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let stamp = try personalStamp(folder, [], homeFolder: root, fromAnalyzer: true)
    let trashStamp = try personalStamp(
      folder, [], homeFolder: root, fromAnalyzer: true, destination: .macTrash)
    assert(trashStamp == stamp)
    assert((try? personalStamp(folder, [folder.path], homeFolder: root, fromAnalyzer: true)) == nil)
    try v.store(folder, nil, [], expected: stamp)
    let stored = try v.list()[0]
    try v.finish(stored, restore: true, excluded: [])
    assert((try? FileStamp(folder)) == stamp)
  }
  for relative in ["Library", "Applications", ".Trash/test", "Applications/Test.app/Contents"] {
    let folder = root.appendingPathComponent(relative, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    assert((try? personalStamp(folder, [], homeFolder: root, fromAnalyzer: true)) == nil)
    assert(
      (try? personalStamp(folder, [], homeFolder: root, fromAnalyzer: true, destination: .macTrash))
        == nil)
  }
  for path in ["/Applications/Old Project", "/Library/Application Support/Old Project"] {
    assert(MoveDestination.macTrash.allowsSharedPath(path))
    assert(!MoveDestination.smartBin.allowsSharedPath(path))
  }
  for path in ["/Applications", "/Library", "/LibraryBackup/project", "/System/Library/project"] {
    assert(!MoveDestination.macTrash.allowsSharedPath(path))
  }
  let app = root.appendingPathComponent("Demo.app", isDirectory: true)
  try fm.createDirectory(at: app, withIntermediateDirectories: false)
  try v.store(app, nil, [])
  let original = try v.list()[0]
  try v.finish(original, restore: true, excluded: [])
  assert(fm.fileExists(atPath: app.path))
  let outside = root.appendingPathComponent("outside")
  try Data([3]).write(to: outside)
  let sig = fileMark(a)
  Thread.sleep(forTimeInterval: 0.01)
  try Data([7]).write(to: a)
  assert(sig != fileMark(a))
  try Data([1]).write(to: a)
  assert(blocked(a, [one.path.uppercased()]))
  try v.store(a, 1, [])
  try v.store(b, 1, [])
  let restored = try Vault(root: v.root).list()
  assert(restored.count == 2)
  try Data([8]).write(to: a)
  let item = restored.first { $0.path == a.path }!
  do {
    try v.finish(item, restore: true, excluded: [])
    fatalError("collision")
  } catch {}
  assert((try? Data(contentsOf: a)) == Data([8]))
  try fm.removeItem(at: a)
  try v.finish(item, restore: true, excluded: [])
  assert((try? Data(contentsOf: a)) == Data([1]))
  try v.store(one, nil, [])
  for r in try v.list() { try v.finish(r, restore: true, excluded: []) }
  assert((try? Data(contentsOf: a)) == Data([1]) && (try? Data(contentsOf: b)) == Data([2]))
  try v.store(two, nil, [])
  for r in try v.list() {
    do {
      try v.finish(r, restore: false, excluded: [two.path])
      fatalError("protection")
    } catch {}
    try v.finish(r, restore: false, excluded: [])
  }
  assert((try? v.list().count) == 0 && (try? Data(contentsOf: outside)) == Data([3]))
  print(
    "Smart Bin duplicate names, reload, original paths, conflict, protected erase and isolated empty passed"
  )
}
func fileMark(_ u: URL) -> Data? {
  var s = stat()
  guard lstat(u.path, &s) == 0 else { return nil }
  return Data(
    "\(u.path)\u{0}\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)\n"
      .utf8)
}
