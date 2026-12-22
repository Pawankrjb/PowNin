import Combine
import CoreServices
import SwiftUI

func lastUse(_ url: URL) -> Date? {
  guard let item = MDItemCreateWithURL(nil, url as CFURL),
    let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date, date <= Date()
  else { return nil }
  return date
}
func ageLabel(_ date: Date?) -> String {
  guard let date else { return "Unknown" }
  let cal = Calendar.current
  let days =
    cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: Date())).day
    ?? 0
  return days < 1 ? "Today" : days == 1 ? "Yesterday" : String(days) + " days ago"
}

let installRoots = [
  URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
]
let systemRoots = [
  "/System/Applications", "/System/Library/CoreServices/Applications",
  "/System/Library/CoreServices",
].map { URL(fileURLWithPath: $0) }
struct Installed: Identifiable {
  let id: URL
  let name: String
  let identifier: String
  let version: String
  let number: UInt64
  let device: UInt64
  var lastUsed: Date? = nil
  var bytes: Int64?
  var measured = false
  var path: String { id.path }
  var apple: Bool { identifier.hasPrefix("com.apple.") || path.hasPrefix("/System/") }
  var own: Bool {
    identifier == "in.sunnykishan.PowNin"
      || id.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
  }
  static func read(_ u: URL) -> Installed? {
    guard u.pathExtension.lowercased() == "app",
      let attr = try? fm.attributesOfItem(atPath: u.path),
      attr[.type] as? FileAttributeType == .typeDirectory,
      let inode = attr[.systemFileNumber] as? NSNumber,
      let device = attr[.systemNumber] as? NSNumber
    else { return nil }
    let plist = u.appendingPathComponent("Contents/Info.plist")
    let dict = (try? Data(contentsOf: plist)).flatMap {
      try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
    }
    return Installed(
      id: u, name: u.deletingPathExtension().lastPathComponent,
      identifier: dict?["CFBundleIdentifier"] as? String ?? "",
      version: dict?["CFBundleShortVersionString"] as? String ?? "", number: inode.uint64Value,
      device: device.uint64Value)
  }
  func restriction(_ excluded: [String], open: Set<String>) -> String? {
    if own { return "PowNin" }
    if apple { return "System" }
    if identifier.isEmpty { return "Unverified" }
    if !installRoots.contains(where: { path.hasPrefix($0.path + "/") })
      || id.resolvingSymlinksInPath().path != path
    {
      return "View only"
    }
    if blocked(id, excluded) { return "Protected" }
    if open.contains(identifier) || open.contains(path) { return "Quit app first" }
    return nil
  }
}
func installedApps(extra: URL? = nil) -> [Installed] {
  var seen = Set<String>()
  var items = [Installed]()
  for root in installRoots + systemRoots + (extra.map { [$0] } ?? []) {
    let base = root.resolvingSymlinksInPath()
    guard
      let e = fm.enumerator(
        at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true })
    else { continue }
    for case let url as URL in e {
      guard url.pathExtension.lowercased() == "app" else { continue }
      e.skipDescendants()
      guard let app = Installed.read(url), seen.insert(app.path).inserted else { continue }
      items.append(app)
    }
  }
  return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}
func bundleBytes(_ u: URL) -> Int64? {
  var complete = true
  var total: Int64 = 0
  let keys: Set<URLResourceKey> = [
    .isRegularFileKey, .isSymbolicLinkKey, .fileAllocatedSizeKey, .fileSizeKey,
  ]
  guard
    let e = fm.enumerator(
      at: u, includingPropertiesForKeys: Array(keys),
      errorHandler: { _, _ in
        complete = false
        return false
      })
  else { return nil }
  for case let file as URL in e {
    guard let v = try? file.resourceValues(forKeys: keys) else { return nil }
    if v.isRegularFile == true && v.isSymbolicLink != true {
      total += Int64(v.fileAllocatedSize ?? v.fileSize ?? 0)
    }
  }
  return complete ? total : nil
}
func openApps() -> Set<String> {
  Set(
    NSWorkspace.shared.runningApplications.flatMap {
      [$0.bundleIdentifier, $0.bundleURL?.resolvingSymlinksInPath().path].compactMap { $0 }
    })
}
func canRemove(_ item: Installed, _ excluded: [String], _ open: Set<String>) -> Bool {
  guard item.restriction(excluded, open: open) == nil, let current = Installed.read(item.id) else {
    return false
  }
  return current.number == item.number && current.device == item.device
    && current.identifier == item.identifier && current.version == item.version
}
final class Catalog: ObservableObject {
  @Published var items = [Installed]()
  @Published var query = ""
  @Published var sort = 0
  @Published var filter = 4
  @Published var busy = false
  @Published var message = ""
  @Published var pending: Installed?
  @Published var opened = Set<String>()
  @Published private var activity = [String: Date]()
  private var observer: NSObjectProtocol?
  init() {
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
        let url = app.bundleURL, app.activationPolicy == .regular
      else { return }
      self?.record(url.path, Date())
    }
  }
  deinit { if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }
  func record(_ path: String, _ date: Date) { activity[path] = date }
  func used(_ item: Installed) -> Date? {
    if let date = activity[item.path] { return max(date, item.lastUsed ?? date) }
    return item.lastUsed
  }
  var extra: URL?
  var hasLoaded = false
  @Published var age = 0
  func active(_ app: Installed) -> Bool {
    opened.contains(app.path) || (!app.identifier.isEmpty && opened.contains(app.identifier))
  }
  func matches(_ item: Installed) -> Bool {
    if age == 0 { return true }
    if active(item) { return age == -1 }
    guard let date = used(item) else { return false }
    return age == -1
      ? date >= Date().addingTimeInterval(-86400)
      : date <= Date().addingTimeInterval(-Double(age) * 86400)
  }
  var visible: [Installed] {
    items.filter { item in
      matches(item)
        && (filter == 0 || (filter == 4 && !item.path.hasPrefix("/System/Library/"))
          || (filter == 1 && !item.apple) || (filter == 2 && item.apple)
          || (filter == 3 && opened.contains(item.identifier)))
        && (query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
          || item.identifier.localizedCaseInsensitiveContains(query)
          || item.path.localizedCaseInsensitiveContains(query))
    }.sorted { a, b in
      if sort >= 2 {
        let x = active(a) ? Date.distantFuture : used(a)
        let y = active(b) ? Date.distantFuture : used(b)
        if let x, let y, x != y { return sort == 2 ? x < y : x > y }
        if (x == nil) != (y == nil) { return x != nil }
      }
      if sort == 0 && a.bytes != b.bytes { return (a.bytes ?? -1) > (b.bytes ?? -1) }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }
  func refreshOpen() {
    let ids = openApps()
    if opened != ids { opened = ids }
  }
  func reload() {
    guard !busy else { return }
    busy = true
    hasLoaded = true
    message = ""
    refreshOpen()
    let extra = self.extra
    DispatchQueue.global(qos: .utility).async {
      let catalog = installedApps(extra: extra).map { original in
        var app = original
        app.lastUsed = lastUse(app.id)
        return app
      }
      DispatchQueue.main.async { self.items = catalog }
      var batch = [Installed]()
      for var item in catalog {
        item.bytes = bundleBytes(item.id)
        item.measured = true
        batch.append(item)
        if batch.count == 5 || item.id == catalog.last?.id {
          let updates = batch
          DispatchQueue.main.async {
            var rows = self.items
            for app in updates {
              if let index = rows.firstIndex(where: { $0.id == app.id }) { rows[index] = app }
            }
            self.items = rows
          }
          batch = []
        }
      }
      DispatchQueue.main.async { self.busy = false }
    }
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Include folder"
    if panel.runModal() == .OK, let folder = panel.url {
      extra = folder
      reload()
    }
  }
  func uninstall(_ item: Installed, files: [AppFile], model: Model) {
    pending = nil
    guard canRemove(item, model.excluded, openApps()) else {
      message = "App is open, protected or changed. Quit it and refresh."
      return
    }
    do {
      guard files.isEmpty || uniqueAppData(item, among: items) else {
        throw BinFailure("App data may be shared. Refresh the app list.")
      }
      let failed = try storeUninstall(item, files: files, excluded: model.excluded, vault: .standard)
      items.removeAll { $0.id == item.id }
      message = "Moved \(item.name) and \(files.count - failed.count) related items to Smart Bin."
      if let first = failed.first {
        message += " \(failed.count) left in place. " + first
      }
      model.history = Array(([Date().formatted() + " · " + message + "\n" + item.path]
        + model.history).prefix(50))
    } catch { message = "Could not move \(item.name) to Smart Bin. " + error.localizedDescription }
  }
}

func storeUninstall(_ item: Installed, files: [AppFile], excluded: [String], vault: Vault) throws -> [String] {
  for file in files { try file.validate(excluded) }
  try vault.store(item.id, item.bytes, excluded)
  var failed = [String]()
  for file in files {
    do {
      try vault.store(file.id, file.bytes, excluded, expected: file.stamp)
    } catch { failed.append(file.id.path + " · " + error.localizedDescription) }
  }
  return failed
}

struct AppFile: Identifiable {
  let id: URL
  let category: String
  let stamp: FileStamp
  let bytes: Int64

  func validate(_ excluded: [String]) throws {
    guard id.resolvingSymlinksInPath().path == id.path,
      !blocked(id, excluded + [Vault.standard.root.path]), try FileStamp(id) == stamp
    else { throw BinFailure("Changed or protected item. Review again. " + id.path) }
  }
}

// Use known product paths for apps that store data outside their bundle ID.
private let productPaths = [
  "com.spotify.client": "Spotify", "com.microsoft.VSCode": "Code",
  "com.google.Chrome": "Google/Chrome", "com.microsoft.edgemac": "Microsoft Edge",
  "com.brave.Browser": "BraveSoftware/Brave-Browser", "com.openai.codex": "Codex",
  "com.anthropic.claudefordesktop": "Claude", "com.todesktop.230313mzl4w4u92": "Cursor",
  "com.hnc.Discord": "discord", "com.tinyspeck.slackmacgap": "Slack",
  "notion.id": "Notion", "com.microsoft.azuredatastudio": "azuredatastudio",
]

func uniqueAppData(_ app: Installed, among apps: [Installed]) -> Bool {
  let key = app.identifier.lowercased()
  return !key.hasPrefix("com.apple.") && key != "in.sunnykishan.pownin"
    && key.range(of: #"^[a-z0-9-]+(?:\.[a-z0-9-]+)+\z"#, options: .regularExpression) != nil
    && !apps.contains { $0.path != app.path && $0.identifier.lowercased() == key }
}

func appFiles(_ identifier: String, excluded: [String], library: URL, stop: Progress)
  -> (files: [AppFile], skipped: Int)
{
  var paths = [
    ("Caches", identifier), ("Logs", identifier), ("Application Support", identifier),
    ("Preferences", identifier + ".plist"), ("Saved Application State", identifier + ".savedState"),
    ("HTTPStorages", identifier), ("HTTPStorages", identifier + ".binarycookies"),
    ("Cookies", identifier + ".binarycookies"), ("WebKit", identifier),
    ("Application Scripts", identifier), ("Containers", identifier),
  ]
  if let product = productPaths[identifier] {
    for category in ["Caches", "Logs", "Application Support"] {
      paths.append((category, product))
    }
  }
  var files = [AppFile]()
  var skipped = 0
  for (category, leaf) in paths {
    if stop.isCancelled { break }
    let directory = category != "Preferences" && !leaf.hasSuffix(".binarycookies")
    let url = library.appendingPathComponent(category + "/" + leaf, isDirectory: directory)
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno != ENOENT { skipped += 1 }
      continue
    }
    guard let stamp = try? FileStamp(url), url.resolvingSymlinksInPath().path == url.path,
      !blocked(url, excluded + [Vault.standard.root.path]),
      stamp.directory == directory
    else { skipped += 1; continue }
    let bytes: Int64
    if stamp.directory {
      let area = measure(category, url, [], stop) { _ in }
      guard !area.partial else { skipped += 1; continue }
      bytes = area.size
    } else {
      bytes = info.st_blocks * 512
    }
    files.append(AppFile(id: url, category: category, stamp: stamp, bytes: bytes))
  }
  return (files.sorted { $0.bytes > $1.bytes }, skipped)
}

final class UninstallScan: ObservableObject {
  @Published var files = [AppFile]()
  @Published var selected = Set<URL>()
  @Published var bytes: Int64?
  @Published var scanning = true
  @Published var notice = ""
  let stop = Progress(totalUnitCount: 1)

  func scan(_ app: Installed, catalog: Catalog, model: Model) {
    let unique = uniqueAppData(app, among: catalog.items)
    let excluded = model.excluded
    let token = stop
    let item = app
    DispatchQueue.global(qos: .userInitiated).async {
      let result = unique
        ? appFiles(item.identifier, excluded: excluded, library: home.appendingPathComponent("Library"), stop: token)
        : (files: [AppFile](), skipped: 0)
      let size = item.bytes ?? (token.isCancelled ? nil : bundleBytes(item.id))
      DispatchQueue.main.async { [self] in
        guard !token.isCancelled else { return }
        files = result.files
        bytes = size
        if !unique {
          notice = "Shared or unverified app identifier. Only the app can be moved."
        } else if result.skipped > 0 {
          notice = "Skipped \(result.skipped) protected, linked or unreadable locations."
        } else if files.isEmpty {
          notice = "No matching files found in your Library."
        }
        scanning = false
      }
    }
  }

}

struct UninstallReview: View {
  let app: Installed
  @ObservedObject var catalog: Catalog
  @ObservedObject var model: Model
  @StateObject private var review = UninstallScan()
  var body: some View {
    let picked = review.files.filter { review.selected.contains($0.id) }
    let total = picked.reduce(review.bytes ?? 0) { $0 + $1.bytes }
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        FileBadge(url: app.id, bundle: "")
        VStack(alignment: .leading) {
          Text("Complete Uninstall · " + app.name).font(.title2.bold()).lineLimit(1)
          Text("Version " + (app.version.isEmpty ? "unknown" : app.version)
            + " · Last used " + (catalog.used(app)?.formatted() ?? "Unknown")).font(.caption)
        }
        Spacer()
        Text(review.bytes.map(fmt) ?? (review.scanning ? "Measuring…" : "Size unknown"))
      }
      Text(app.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
      Divider()
      HStack {
        Text("Related files").font(.headline)
        Spacer()
        Button("Select All") { review.selected = Set(review.files.map(\.id)) }.disabled(review.files.isEmpty)
        Button("App Only") { review.selected.removeAll() }.disabled(review.selected.isEmpty)
      }
      Text("Check each path. App data can include local documents, profiles and unsynced work. Shared group folders are excluded.").font(.callout)
      if review.scanning {
        ProgressView("Checking your Library…").controlSize(.small)
      }
      if !review.notice.isEmpty { Text(review.notice).foregroundStyle(.secondary) }
      List(review.files) { file in
        HStack {
          Toggle(isOn: Binding(
            get: { review.selected.contains(file.id) },
            set: { if $0 { review.selected.insert(file.id) } else { review.selected.remove(file.id) } }
          )) {
            VStack(alignment: .leading) {
              Text(file.category).bold()
              Text(file.id.path).font(.caption).lineLimit(1).truncationMode(.middle)
                .help(file.id.path)
            }
          }.toggleStyle(.checkbox)
          Spacer()
          Text(fmt(file.bytes)).monospacedDigit()
          Panel(m: model).reveal(file.id)
        }.padding(.vertical, 3)
      }
      Text("Restore items individually in Smart Bin. Space is freed after permanent deletion.")
        .font(.caption).foregroundStyle(.secondary)
      HStack {
        Button("Cancel") { catalog.pending = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Text("App + \(picked.count) items · " + (review.bytes == nil ? "≥ " : "") + fmt(total)).bold()
        Button("Move to Smart Bin", role: .destructive) {
          var item = app
          item.bytes = review.bytes
          catalog.uninstall(item, files: picked, model: model)
        }.disabled(review.scanning || app.restriction(model.excluded, open: catalog.opened) != nil)
      }
    }.padding(22).frame(width: 630, height: 510)
      .onAppear { review.scan(app, catalog: catalog, model: model) }.onDisappear { review.stop.cancel() }
  }
}

struct AppsPage: View {
  @ObservedObject var catalog: Catalog
  @ObservedObject var model: Model
  func row(_ app: Installed) -> some View {
    HStack(spacing: 12) {
      FileBadge(url: app.id, bundle: "")
      VStack(alignment: .leading, spacing: 4) {
        Text(app.name).fontWeight(.semibold).lineLimit(1)
        Text(app.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(
          .middle
        ).help(app.path)
      }
      Spacer()
      VStack(alignment: .trailing, spacing: 3) {
        Text("Last used").font(.caption).foregroundStyle(.secondary)
        Text(catalog.active(app) ? "Running" : ageLabel(catalog.used(app))).font(.callout)
          .lineLimit(1)
      }.frame(width: 100, alignment: .trailing).help(
        catalog.used(app)?.formatted() ?? "No recorded use available")
      Text(app.bytes.map(fmt) ?? (app.measured ? "Unknown" : "…")).monospacedDigit().fixedSize()
      Button {
        NSWorkspace.shared.activateFileViewerSelecting([app.id])
      } label: {
        Image(systemName: "folder")
      }.buttonStyle(.plain).help("Show in Finder")
      if let why = app.restriction(model.excluded, open: catalog.opened) {
        if why == "Quit app first" && catalog.opened.contains(app.path) {
          QuitButton(bundle: app.identifier, path: app.path).frame(width: 100)
        } else {
          Text(why).font(.caption).foregroundStyle(.secondary).frame(width: 100)
        }
      } else {
        Button("Uninstall…") { catalog.pending = app }.buttonStyle(.bordered).frame(width: 100)
      }
    }.padding(.vertical, 7)
  }
  var body: some View {
    let list = catalog.visible
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("\(list.count) apps · " + fmt(list.compactMap { $0.bytes }.reduce(0, +))).font(
          .title3.bold())
        if catalog.busy {
          ProgressView().controlSize(.small)
          Text("Measuring…")
        }
        Spacer()
        QuitControl(group: model.batch, excluded: model.excluded)
        Button("Include folder…") { catalog.choose() }.disabled(catalog.busy)
        Button("Refresh") { catalog.reload() }.disabled(catalog.busy)
      }
      Text(
        "Choose Uninstall to review related files for a complete uninstall. System apps and extra locations are view only."
      ).foregroundStyle(.secondary)
      TextField("Search apps by name, path or bundle ID", text: $catalog.query).textFieldStyle(
        .roundedBorder)
      HStack {
        Picker("Filter", selection: $catalog.filter) {
          Text("Apps").tag(4)
          Text("All").tag(0)
          Text("Third-party").tag(1)
          Text("Apple").tag(2)
          Text("Running").tag(3)
        }.pickerStyle(.segmented).labelsHidden()
        Picker("Sort", selection: $catalog.sort) {
          Text("Size ↓").tag(0)
          Text("Name ↑").tag(1)
          Text("Oldest use").tag(2)
          Text("Recent use").tag(3)
        }.frame(width: 145)
      }
      HStack {
        Picker("Last used", selection: $catalog.age) {
          Text("Any time").tag(0)
          Text("Last 24h").tag(-1)
          ForEach([30, 60, 90], id: \.self) { days in Text(String(days) + "d+ ago").tag(days) }
        }.pickerStyle(.segmented)
      }
      if !catalog.message.isEmpty { Text(catalog.message).textSelection(.enabled) }
      List(list) { app in row(app) }.scrollContentBackground(.hidden)
      Text(
        "Uses Spotlight and foreground activity this session. Time filters skip unknown dates. Last 24h includes running apps."
      ).font(.caption).foregroundStyle(.secondary)
    }.onAppear {
      catalog.refreshOpen()
      if !catalog.hasLoaded { catalog.reload() }
    }
    .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
      catalog.refreshOpen()
    }
    .sheet(item: $catalog.pending) { app in
      UninstallReview(app: app, catalog: catalog, model: model)
    }
  }
}

struct QuitButton: View {
  let bundle: String
  var path: String? = nil
  var body: some View {
    Button("Quit App") {
      guard !bundle.isEmpty else { return }
      for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
      where app.processIdentifier != getpid() {
        if let path, app.bundleURL?.resolvingSymlinksInPath().path != path { continue }
        _ = app.terminate()
      }
    }.buttonStyle(.bordered).controlSize(.small).help(
      "Request a normal quit. Save your work first.")
  }
}
extension Item {
  var group: Int {
    if name.hasPrefix("Chrome") { return 1 }
    if [
      "com.openai.chat", "com.openai.codex", "com.anthropic.claudefordesktop",
      "com.todesktop.230313mzl4w4u92",
    ].contains(bundle) {
      return 4
    }
    if name.hasPrefix("Spotify")
      || [
        "com.hnc.Discord", "com.tinyspeck.slackmacgap", "com.microsoft.edgemac",
        "com.brave.Browser",
      ].contains(bundle)
    {
      return 2
    }
    return 3
  }
}
func testUninstall() throws {
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
  let library = root.appendingPathComponent("Library")
  let vault = Vault(root: root.appendingPathComponent("Bin"))
  defer { try? fm.removeItem(at: root) }
  let key = "com.spotify.client"
  let app = Installed(id: root.appendingPathComponent("Spotify.app"), name: "Spotify",
    identifier: key, version: "1", number: 0, device: 0)
  let other = Installed(id: root.appendingPathComponent("Copy.app"), name: "Copy",
    identifier: key, version: "1", number: 0, device: 0)
  assert(uniqueAppData(app, among: [app]))
  assert(!uniqueAppData(app, among: [app, other]))
  func fixture(_ path: String) throws -> URL {
    let url = library.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 42, count: 8192).write(to: url)
    return url
  }
  let cache = try fixture("Caches/" + key + "/data")
  let prefs = try fixture("Preferences/" + key + ".plist")
  let support = try fixture("Application Support/Spotify/db")
  let protected = try fixture("Logs/" + key + "/keep")
  let shared = try fixture("Group Containers/" + key + "/shared")
  let similar = try fixture("Caches/" + key + ".helper/data")
  let link = library.appendingPathComponent("Caches/Spotify")
  try fm.createSymbolicLink(at: link, withDestinationURL: shared.deletingLastPathComponent())
  let result = appFiles(key, excluded: [protected.path], library: library, stop: Progress(totalUnitCount: 1))
  assert(result.skipped == 2)
  assert(Set(result.files.map(\.category)) == ["Caches", "Preferences", "Application Support"])
  assert(result.files.reduce(Int64(0)) { $0 + $1.bytes } > 0)
  let selection = result.files.filter { $0.category != "Preferences" }
  try fm.createDirectory(at: app.id, withIntermediateDirectories: true)
  let failed = try storeUninstall(app, files: selection, excluded: [protected.path], vault: vault)
  assert(failed.isEmpty)
  let records = try vault.list()
  assert(records.count == 3)
  assert([prefs, protected, shared, similar].allSatisfy { fm.fileExists(atPath: $0.path) })
  assert([cache, support, app.id].allSatisfy { !fm.fileExists(atPath: $0.path) })
  for record in records { try vault.finish(record, restore: true, excluded: []) }
  assert([cache, support, app.id].allSatisfy { fm.fileExists(atPath: $0.path) })
  try fm.moveItem(at: prefs, to: root.appendingPathComponent("old.plist"))
  _ = try fixture("Preferences/" + key + ".plist")
  assert((try? storeUninstall(app, files: result.files, excluded: [], vault: vault)) == nil)
  assert(fm.fileExists(atPath: app.path))
  let refreshed = appFiles(key, excluded: [protected.path], library: library, stop: Progress(totalUnitCount: 1))
  let complete = try storeUninstall(app, files: refreshed.files, excluded: [], vault: vault)
  assert(complete.isEmpty && !fm.fileExists(atPath: prefs.path))
  print("Complete uninstall, selective removal, protected paths, changed files and restore passed")
}

func testCatalog() {
  try! testUninstall()
  let known = installedApps()
  print("Installed bundles", known.count)
  assert(Set(known.map { $0.path }).count == known.count)
  for app in known where app.apple || app.own { assert(!canRemove(app, [], [])) }
  if let app = known.first(where: { $0.restriction([], open: []) == nil }) {
    assert(!canRemove(app, [app.path], []))
    assert(!canRemove(app, [], [app.identifier]))
    assert(canRemove(app, [], []))
  }
  let catalog = Catalog()
  catalog.items = known
  print("Default app list", catalog.visible.count)
  catalog.query = "___noSuchPowNinApp___"
  assert(catalog.visible.isEmpty)
  print("Spotlight usage dates available", known.filter { lastUse($0.id) != nil }.count)
  if var app = known.first {
    catalog.query = ""
    catalog.filter = 0
    catalog.age = 30
    app.lastUsed = nil
    catalog.items = [app]
    assert(catalog.visible.isEmpty)
    app.lastUsed = Date().addingTimeInterval(-91 * 86400)
    catalog.items = [app]
    assert(catalog.visible.count == 1)
    catalog.opened = [app.path]
    assert(catalog.visible.isEmpty)
    catalog.age = -1
    assert(catalog.visible.count == 1)
  }
  if let app = known.first {
    catalog.record(app.path, Date())
    catalog.opened = []
    catalog.items = [app]
    catalog.age = -1
    assert(catalog.visible.count == 1 && ageLabel(catalog.used(app)) == "Today")
    catalog.age = 30
    assert(catalog.visible.isEmpty)
  }
  print("Last used, app protections and search passed")
}
