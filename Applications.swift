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
  func uninstall(_ item: Installed, model: Model) {
    pending = nil
    guard canRemove(item, model.excluded, openApps()) else {
      message = "App is open, protected or changed. Quit it and refresh."
      return
    }
    do {
      try Vault.standard.store(item.id, item.bytes, model.excluded)
      items.removeAll { $0.id == item.id }
      message = "Moved \(item.name) to Smart Bin. Restore it from Smart Bin."
      model.history = Array(
        ([Date().formatted() + " · App moved to Smart Bin\n" + item.path] + model.history).prefix(
          50))
    } catch { message = "Could not move \(item.name) to Smart Bin. " + error.localizedDescription }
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
        "App bundles only. Documents, settings and caches stay on your Mac. System apps and extra locations are view only."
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
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          FileBadge(url: app.id, bundle: "")
          Text("Uninstall " + app.name + "?").font(.title2.bold())
        }
        Text("Last recorded use · " + (catalog.used(app)?.formatted() ?? "Unknown"))
        Text(app.path).textSelection(.enabled)
        Text(
          "Version " + (app.version.isEmpty ? "unknown" : app.version) + " · "
            + (app.bytes.map(fmt) ?? "Size pending"))
        Text(
          "Only this app bundle will move to Smart Bin. Files inside the bundle move with it. Your separate documents and preferences stay in place."
        )
        HStack {
          Button("Cancel") { catalog.pending = nil }.keyboardShortcut(.cancelAction)
          Spacer()
          Button("Move to Smart Bin", role: .destructive) { catalog.uninstall(app, model: model) }
            .disabled(app.restriction(model.excluded, open: catalog.opened) != nil)
        }
      }.padding(24).frame(width: 500)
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
func testCatalog() {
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
