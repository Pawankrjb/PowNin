import Combine
import SwiftUI

struct QuitTarget: Identifiable {
  let app: NSRunningApplication
  let id: pid_t
  let bundle: String
  let url: URL
  let name: String
}
func eligible(
  _ id: String, _ path: String, _ pid: pid_t, _ regular: Bool, _ filter: Set<String>?,
  _ excluded: [String]
) -> Bool {
  guard regular, pid > 0, pid != getpid(), !id.isEmpty, id != "in.sunnykishan.PowNin",
    !id.hasPrefix("com.apple."), filter?.contains(id) ?? true
  else { return false }
  let u = URL(fileURLWithPath: path)
  return u.pathExtension.lowercased() == "app"
    && installRoots.contains(where: { path.hasPrefix($0.path + "/") }) && !blocked(u, excluded)
}
final class QuitGroup: ObservableObject {
  @Published var targets = [QuitTarget]()
  @Published var selected = Set<pid_t>()
  @Published var showing = false
  @Published var message = ""
  @Published var confirming = false
  @Published var working = false
  func load(_ filter: Set<String>?, _ excluded: [String]) {
    targets = NSWorkspace.shared.runningApplications.compactMap { app in
      guard !app.isTerminated, let url = app.bundleURL?.resolvingSymlinksInPath(),
        let id = app.bundleIdentifier,
        eligible(
          id, url.path, app.processIdentifier, app.activationPolicy == .regular, filter, excluded)
      else { return nil }
      return QuitTarget(
        app: app, id: app.processIdentifier, bundle: id, url: url,
        name: app.localizedName ?? url.lastPathComponent)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    selected = Set(targets.map(\.id))
    message = ""
    showing = true
  }
  func apply(_ force: Bool, _ excluded: [String]) {
    guard !working else { return }
    let batch = targets.filter { selected.contains($0.id) }
    working = true
    for target in batch {
      let app = target.app
      guard !app.isTerminated, app.processIdentifier == target.id,
        app.bundleIdentifier == target.bundle,
        app.bundleURL?.resolvingSymlinksInPath() == target.url,
        eligible(
          target.bundle, target.url.path, target.id, app.activationPolicy == .regular, nil, excluded
        )
      else { continue }
      if force { _ = app.forceTerminate() } else { _ = app.terminate() }
    }
    message = "Waiting for apps to close…"
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
      let closed = batch.filter { $0.app.isTerminated }.count
      message =
        "Closed \(closed) of \(batch.count)."
        + (closed < batch.count ? " Check save prompts or quit manually." : "")
      targets.removeAll { $0.app.isTerminated }
      selected.formIntersection(targets.map(\.id))
      working = false
    }
  }
}
struct QuitControl: View {
  @ObservedObject var group: QuitGroup
  let excluded: [String]
  var filter: Set<String>? = nil
  var body: some View {
    Button(filter == nil ? "Quit All…" : "Quit related apps…") { group.load(filter, excluded) }
      .sheet(isPresented: $group.showing) {
        VStack(alignment: .leading, spacing: 14) {
          Text("Quit running apps").font(.title.bold())
          Text(
            "Only eligible third-party apps are listed. Save work first. Force Quit closes apps without waiting for a save prompt."
          )
          HStack {
            Button("Select all") { group.selected = Set(group.targets.map(\.id)) }
            Button("Deselect all") { group.selected = [] }
            Spacer()
            Text("\(group.selected.count) selected")
          }
          List(group.targets) { t in
            Toggle(
              isOn: Binding(
                get: { group.selected.contains(t.id) },
                set: { on in
                  if on { group.selected.insert(t.id) } else { group.selected.remove(t.id) }
                })
            ) {
              HStack {
                FileBadge(url: t.url, bundle: "")
                Text(t.name)
                Spacer()
                Text("PID \(t.id)").foregroundStyle(.secondary)
              }
            }
          }.overlay {
            if group.targets.isEmpty { Text("No eligible apps open").foregroundStyle(.secondary) }
          }
          Text(group.message)
          HStack {
            Button("Done") { group.showing = false }.keyboardShortcut(.cancelAction)
            Spacer()
            Button("Quit Selected") { group.apply(false, excluded) }.disabled(
              group.selected.isEmpty)
            Button("Force Quit Selected…", role: .destructive) { group.confirming = true }.disabled(
              group.selected.isEmpty)
          }
        }.disabled(group.working).interactiveDismissDisabled(group.working).padding(22).frame(
          width: 610, height: 450
        )
        .alert("Force quit \(group.selected.count) apps?", isPresented: $group.confirming) {
          Button("Cancel", role: .cancel) {}
          Button("Force Quit", role: .destructive) { group.apply(true, excluded) }
        } message: {
          Text(
            "Unsaved work can be lost. No cleanup will run automatically.\n"
              + group.targets.filter { group.selected.contains($0.id) }.map(\.name).joined(
                separator: ", "))
        }
      }
  }
}
struct Area: Identifiable {
  let id: String
  let root: URL
  let size: Int64
  let partial: Bool
}
func nestedRoots(_ path: String, _ list: [(String, String)]) -> Set<String> {
  Set(list.filter { $0.1.hasPrefix(path + "/") }.map { home.appendingPathComponent($0.1).path })
}
let locations = [
  ("Simulator system caches", "/Library/Developer/CoreSimulator/Caches"),
  ("Diagnostic logs", "/private/var/log"),
  ("Notion update packages", "Library/Application Support/Caches/notion-updater"),
  ("Codex updates", "Library/Caches/com.openai.codex/org.sparkle-project.Sparkle"),
  ("Copilot search index", "Library/Caches/copilot/tgrep-index"),
  ("Notion updates", "Library/Caches/notion-updater"),
  ("Other user caches", "Library/Caches"),
  ("App logs", "Library/Logs"),
  ("Xcode build data", "Library/Developer/Xcode/DerivedData"),
  ("Gradle caches", ".gradle/caches"),
  ("AI model downloads", ".cache/huggingface"),
  ("System caches", "/Library/Caches"),
  ("System logs", "/Library/Logs"),
  ("Trash", ".Trash"),
]
func measure(
  _ name: String, _ root: URL, _ omit: Set<String>, _ stop: Progress, _ progress: (Int) -> Void
) -> Area {
  var bytes: Int64 = 0
  var count = 0
  var partial = false
  var omit = omit
  if name == "Other user caches" {
    for (_, p) in locations where p.hasPrefix("Library/Caches/") {
      omit.insert(home.appendingPathComponent(p).path)
    }
  }
  func result(_ incomplete: Bool) -> Area {
    Area(id: name, root: root, size: bytes, partial: incomplete)
  }
  let canonical = root.resolvingSymlinksInPath()
  if omit.contains(root.path) { return result(false) }
  guard canonical.path == root.path,
    !omit.contains(where: {
      canonical.path == $0 || canonical.path.hasPrefix($0 + "/") || $0 == "/"
    })
  else { return result(true) }
  var st = stat()
  if lstat(root.path, &st) != 0 { return result(errno != ENOENT) }
  let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileAllocatedSizeKey]
  guard
    let e = fm.enumerator(
      at: root, includingPropertiesForKeys: Array(keys),
      errorHandler: { _, _ in
        partial = true
        return true
      })
  else { return result(true) }
  for case let u as URL in e {
    if stop.isCancelled { return result(true) }
    if omit.contains(u.path) {
      e.skipDescendants()
      continue
    }
    guard let v = try? u.resourceValues(forKeys: keys) else {
      partial = true
      continue
    }
    if v.isRegularFile == true && v.isSymbolicLink != true {
      bytes += Int64(v.fileAllocatedSize ?? 0)
      count += 1
      if count % 2000 == 0 { progress(count) }
    }
  }
  return result(partial)
}
final class DeepModel: ObservableObject {
  @Published var showingDependencies = false
  @Published var level = 1
  @Published var steps = 1
  @Published var expanded = Set<Int>()
  @Published var rows = [Area]()
  @Published var active = false
  @Published var task = ""
  @Published var done = 0
  @Published var completed = false
  var cancel = Progress(totalUnitCount: 1)
  func run(_ m: Model) {
    guard !active && !m.busy else { return }
    let protected = m.excluded
    let flag = Progress(totalUnitCount: 1)
    cancel = flag
    m.deepBusy = true
    active = true
    rows = []
    expanded = []
    completed = false
    done = 0
    task = "Checking supported caches…"
    m.chosen = []
    m.report = ""
    m.items = []
    DispatchQueue.global(qos: .utility).async { [self] in
      let caches = deepCandidates(protected, flag)
      let list = inventory()
      DispatchQueue.main.async { self.steps = list.count + 1 }
      let skip = Set(protected + caches.map { $0.url.path })
      DispatchQueue.main.async {
        m.items = caches
        m.disk = capacity()
        self.done = 1
      }
      for (name, path) in list {
        if flag.isCancelled { break }
        DispatchQueue.main.async { self.task = name }
        let url =
          path.hasPrefix("/") ? URL(fileURLWithPath: path) : home.appendingPathComponent(path)
        let area = measure(name, url, skip.union(nestedRoots(path, list)), flag) { count in
          DispatchQueue.main.async { self.task = name + " · \(count) files" }
        }
        if flag.isCancelled { break }
        DispatchQueue.main.async {
          if area.size > 0 || area.partial { self.rows.append(area) }
          self.done += 1
        }
      }
      DispatchQueue.main.async {
        m.deepBusy = false
        self.rows.sort { $0.size > $1.size }
        m.syncOpen()
        self.active = false
        self.completed = !flag.isCancelled
        self.task = flag.isCancelled ? "Scan stopped" : "Scan complete"
      }
    }
  }
}
func deepPaths() -> [(String, String, String)] {
  var paths = [
    ("Library/Caches/copilot/tgrep-index", "Copilot search index", "com.microsoft.VSCode"),
    ("Library/Caches/com.apple.python", "Python bytecode", ""),
    ("Library/Caches/vscode-cpptools", "VS Code C++ index", "com.microsoft.VSCode"),
    ("Library/Caches/node-gyp", "Node build headers", ""),
    ("Library/Caches/Codex/Default/Code Cache", "Codex code cache", "com.openai.codex"),
    ("Library/Caches/com.spotify.client/Default/Cache", "Spotify web cache", "com.spotify.client"),
    (
      "Library/Caches/com.spotify.client/Default/Code Cache", "Spotify code cache",
      "com.spotify.client"
    ),
    ("Library/Caches/com.spotify.client/ShaderCache", "Spotify shaders", "com.spotify.client"),
    (
      "Library/Caches/com.spotify.client/GrShaderCache", "Spotify graphics cache",
      "com.spotify.client"
    ),
    (
      "Library/Caches/com.spotify.client/Browser/Cache", "Spotify browser cache",
      "com.spotify.client"
    ),
  ]
  for part in [
    "CompilationCache.noindex", "ModuleCache.noindex", "SDKExplicitPrecompiledModules",
    "SDKStatCaches.noindex", "SymbolCache.noindex",
  ] {
    paths.append(
      ("Library/Developer/Xcode/DerivedData/" + part, "Xcode · " + part, "com.apple.dt.Xcode"))
  }
  for (root, app, bundle) in [
    ("Library/Caches/Google/Chrome", "Chrome", "com.google.Chrome"),
    ("Library/Caches/Microsoft Edge", "Edge", "com.microsoft.edgemac"),
    ("Library/Caches/BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser"),
  ] {
    guard identity(root) != nil else { continue }
    for profile in (try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(root).path))
      ?? [] where profile == "Default" || profile.hasPrefix("Profile ")
    {
      for leaf in ["Code Cache", "GPUCache"] {
        paths.append(
          (root + "/" + profile + "/" + leaf, app + " · " + profile + " · " + leaf, bundle))
      }
    }
  }
  return paths
}
func oldLog(_ url: URL) -> Bool {
  let n = url.lastPathComponent.lowercased()
  guard n.hasSuffix(".log") || n.hasSuffix(".log.gz"),
    let attr = try? fm.attributesOfItem(atPath: url.path),
    attr[.type] as? FileAttributeType == .typeRegular, let date = attr[.modificationDate] as? Date
  else { return false }
  return date.timeIntervalSinceNow < -30 * 86400
}
func logItems(_ exclude: [String]) -> [Item] {
  let root = home.appendingPathComponent("Library/Logs")
  guard identity("Library/Logs") != nil,
    let e = fm.enumerator(
      at: root, includingPropertiesForKeys: [.fileAllocatedSizeKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants])
  else { return [] }
  var rows = [Item]()
  for case let u as URL in e {
    guard oldLog(u), !blocked(u, exclude), u.path.hasPrefix(root.path + "/"),
      u.resolvingSymlinksInPath().path == u.path,
      let n = try? u.resourceValues(forKeys: [.fileAllocatedSizeKey]).fileAllocatedSize, n > 0,
      let inode = try? fm.attributesOfItem(atPath: u.path)[.systemFileNumber] as? NSNumber
    else { continue }
    rows.append(
      Item(
        id: String(u.path.dropFirst(home.path.count + 1)), name: u.lastPathComponent, bundle: "",
        size: Int64(n), inode: inode.uint64Value, signature: fileMark(u) ?? Data()))
  }
  return rows
}
extension Item {
  var isLog: Bool { id.hasPrefix("Library/Logs/") }
  var deepGroup: Int {
    if level == 2 { return 6 }
    if id.contains("Service Worker/") { return 7 }
    if id.hasPrefix("Library/Application Support/") && extra { return 2 }
    if isLog { return 5 }
    if id == "Library/Caches/copilot/tgrep-index" { return 4 }
    return group
  }
  func unchanged() -> Bool {
    if !isLog { return identity(id) == inode }
    guard oldLog(url), url.resolvingSymlinksInPath().path == url.path,
      let num = try? fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
    else { return false }
    return num.uint64Value == inode
  }
}
func deepCandidates(_ excluded: [String], _ stop: Progress? = nil) -> [Item] {
  (scan(excluded: excluded, extended: true, stop: stop) + logItems(excluded)).sorted {
    $0.size > $1.size
  }
}
final class DependencyScan: ObservableObject {
  @Published var root: URL?
  @Published var busy = false
  @Published var partial = false
  private var token = Progress(totalUnitCount: 1)
  @Published var dependencies = [DependencyFolder]()
  @Published var selectedDependencies = Set<URL>()
  @Published var pendingDependencies: [DependencyFolder]?
  @Published var dependencyFailures = [URL: String]()
  @Published var dependencyReport = ""
  @Published var dependencyAge = DependencyAge.threeMonths
  private func resetDependencies() {
    dependencies = []
    selectedDependencies = []
    pendingDependencies = nil
    dependencyFailures = [:]
    dependencyReport = ""
  }

  func moveSelectedDependencies(_ folders: [DependencyFolder], model: Model) {
    guard !busy, !model.busy, !folders.isEmpty else { return }
    model.note = "Moving selected folders to Mac Trash…"
    model.busy = true
    let exclusions = model.excluded
    DispatchQueue.global(qos: .userInitiated).async {
      let result = trashDependencies(folders, excluding: exclusions)
      DispatchQueue.main.async {
        if let root = self.root, result.moved.contains(root) {
          self.open(root.deletingLastPathComponent(), excluding: exclusions)
        } else {
          self.dependencies.removeAll { result.moved.contains($0.id) }
          self.selectedDependencies.subtract(result.moved)
        }
        self.dependencyFailures = result.failures
        self.dependencyReport =
          "Moved \(result.moved.count) of \(folders.count) folders to Mac Trash."
        model.note = self.dependencyReport
        model.busy = false
      }
    }
  }
  func stop() {
    token.cancel()
    busy = false
  }
  func open(_ url: URL, excluding: [String]) {
    stop()
    resetDependencies()
    root = url
    busy = true
    partial = false
    let flag = Progress(totalUnitCount: 1)
    token = flag
    let cutoff = dependencyAge.cutoff()
    DispatchQueue.global(qos: .userInitiated).async {
      let partial = findOldDependencies(
        in: url, modifiedThrough: cutoff, excluding: excluding, stop: flag
      ) { folder in
        DispatchQueue.main.async {
          if !flag.isCancelled { self.dependencies.append(folder) }
        }
      }
      DispatchQueue.main.async {
        guard !flag.isCancelled else { return }
        self.dependencies.sort { $0.area.size > $1.area.size }
        self.partial = partial
        self.busy = false
      }
    }
  }
}

func dependencySize(_ folders: [DependencyFolder]) -> String {
  let bytes = folders.reduce(Int64(0)) { $0 + $1.area.size }
  return (folders.contains { $0.area.partial } ? "≥ " : "") + fmt(bytes)
}

struct DependencyCleanup: View {
  @ObservedObject var model: Model
  @StateObject private var disk = DependencyScan()
  @Binding var showing: Bool
  var selected: [DependencyFolder] {
    disk.dependencies.filter { disk.selectedDependencies.contains($0.id) }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button("Back to Deep Clean") { showing = false }
        Spacer()
        Button("Scan Home") { disk.open(home, excluding: model.excluded) }
        Button("Choose folder…") {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          if panel.runModal() == .OK, let url = panel.url {
            disk.open(url, excluding: model.excluded)
          }
        }
        if disk.busy {
          Button("Stop") { disk.stop(); disk.partial = true }
        } else if let root = disk.root {
          Button("Rescan") { disk.open(root, excluding: model.excluded) }
        }
      }
      Text("Old node_modules").font(.title2.bold())
      if let root = disk.root {
        Text(root.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
      }
      dependencyResults
    }.disabled(model.busy).onDisappear { disk.stop() }
  }
  @ViewBuilder var dependencyResults: some View {
    Picker("Last modified at least", selection: $disk.dependencyAge) {
      ForEach(DependencyAge.allCases, id: \.self) { age in
        Text(age.rawValue).tag(age)
      }
    }.pickerStyle(.menu)
      .onChange(of: disk.dependencyAge) { _, _ in
        if let root = disk.root {
          disk.open(root, excluding: model.excluded)
        }
      }
    Text("Active projects can still use older dependencies.").font(.callout)
    let picked = selected
    HStack {
      Text(
        (disk.busy ? "Searching… · " : "") + String(disk.dependencies.count) + " folders found"
          + (disk.partial ? " · Partial scan" : "")
      ).font(.headline)
      Spacer()
      Text("\(picked.count) selected · " + dependencySize(picked)).bold().monospacedDigit()
    }
    HStack {
      Button("Select All") { disk.selectedDependencies = Set(disk.dependencies.map(\.id)) }
        .disabled(disk.busy || disk.dependencies.isEmpty)
      Button("Deselect All") { disk.selectedDependencies.removeAll() }
        .disabled(disk.selectedDependencies.isEmpty)
      Spacer()
      Button("Move Selected to Mac Trash…") {
        disk.pendingDependencies = picked
      }.disabled(disk.busy || disk.selectedDependencies.isEmpty)
    }
    .alert(
      "Move selected node_modules to Mac Trash?",
      isPresented: Binding(
        get: { disk.pendingDependencies != nil }, set: { if !$0 { disk.pendingDependencies = nil } }
      ), presenting: disk.pendingDependencies
    ) { folders in
      Button("Cancel", role: .cancel) {}
      Button("Move to Mac Trash", role: .destructive) {
        disk.moveSelectedDependencies(folders, model: model)
      }
    } message: { folders in
      Text(
        "This moves the \(folders.count) selected node_modules folders (\(dependencySize(folders))) and their contents. Their parent projects stay in place."
      )
    }
    if !disk.dependencyReport.isEmpty { Text(disk.dependencyReport).font(.callout) }
    List(disk.dependencies) { folder in
      HStack {
        Toggle(
          isOn: Binding(
            get: { disk.selectedDependencies.contains(folder.id) },
            set: { selected in
              if selected {
                disk.selectedDependencies.insert(folder.id)
              } else {
                disk.selectedDependencies.remove(folder.id)
              }
            })
        ) { Text("Select " + folder.id.path) }.labelsHidden().toggleStyle(.checkbox)
        VStack(alignment: .leading) {
          Text(folder.id.path).lineLimit(2).truncationMode(.middle).help(folder.id.path)
          Text("Modified " + folder.modified.formatted(date: .abbreviated, time: .omitted))
            .font(.caption).foregroundStyle(.secondary)
          if let failure = disk.dependencyFailures[folder.id] {
            Text(failure).font(.caption).foregroundStyle(.orange)
          }
        }
        Spacer()
        Text((folder.area.partial ? "≥ " : "") + fmt(folder.area.size)).monospacedDigit()
        Panel(m: model).reveal(folder.id)
        Menu {
          Button("Move to Mac Trash…") { disk.pendingDependencies = [folder] }
          Button("Move to Smart Bin…") { model.offer(folder.id, fromAnalyzer: true) }
        } label: {
          Label("Move folder", systemImage: "trash")
        }.labelStyle(.iconOnly).menuIndicator(.hidden).disabled(disk.busy)
      }
    }
  }
}

struct DeepPage: View {
  @ObservedObject var m: Model
  @ObservedObject var scanState: DeepModel
  let names = [
    "", "Chrome", "App caches", "Developer tools", "AI caches & indexes", "Logs older than 30 days",
    "Builds & dependencies · review each project", "Offline web data · sync first",
  ]
  func total(_ items: [Item]) -> String { fmt(items.reduce(Int64(0)) { $0 + $1.size }) }
  func section(_ g: Int, _ items: [Item]) -> some View {
    let ids = Set(items.map(\.id))
    let picked = m.chosen.intersection(ids)
    let full = picked == ids
    return VStack(spacing: 5) {
      HStack(spacing: 10) {
        Button {
          if full { m.chosen.subtract(ids) } else { m.chosen.formUnion(ids) }
        } label: {
          Image(
            systemName: full
              ? "checkmark.square.fill" : picked.isEmpty ? "square" : "minus.square.fill"
          ).font(.title3)
        }.buttonStyle(.plain).accessibilityLabel((full ? "Deselect " : "Select ") + names[g])
        Button {
          if scanState.expanded.contains(g) {
            scanState.expanded.remove(g)
          } else {
            scanState.expanded.insert(g)
          }
        } label: {
          HStack {
            Text(names[g]).bold()
            Text("· \(items.count)").foregroundStyle(.secondary)
            Spacer()
            Text(total(items.filter { picked.contains($0.id) }) + " / " + total(items))
              .monospacedDigit()
            Image(systemName: scanState.expanded.contains(g) ? "chevron.up" : "chevron.down")
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }.padding(12)
      if scanState.expanded.contains(g) {
        ForEach(Array(items.enumerated()), id: \.element.id) { idx, i in
          Panel(m: m).cacheRow(i, idx)
        }
      }
    }.background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
  }
  var visible: [Item] { m.items.filter { $0.level <= scanState.level } }
  var body: some View {
    if scanState.showingDependencies {
      DependencyCleanup(model: m, showing: $scanState.showingDependencies)
    } else {
      cleanup
    }
  }
  var cleanup: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("Mode", selection: $scanState.level) {
        Text("Safe Clean").tag(0)
        Text("Deep Clean").tag(1)
        Text("Advanced Clean").tag(2)
      }.pickerStyle(.segmented).disabled(scanState.active || m.busy).onChange(of: scanState.level) {
        _, _ in
        m.deselectAll()
        scanState.expanded = []
      }
      Text(
        [
          "Standard app and package caches. Close apps and finish installs first.",
          "Adds offline web caches and old logs. Sync offline work before cleanup.",
          "Adds builds and dependencies. Reinstall or rebuild after removal. Only standard app caches allow permanent deletion.",
        ][scanState.level]
      ).font(.callout)
      HStack {
        Text(
          m.busy
            ? m.note
            : scanState.task.isEmpty ? "Find removable caches and old logs." : scanState.task)
        Spacer()
        if scanState.level == 1 && !scanState.active {
          Button("Old node_modules…") { scanState.showingDependencies = true }
        }
        if scanState.active {
          Button("Stop") { scanState.cancel.cancel() }
        } else {
          Button(scanState.done == 0 ? "Run Deep Scan" : "Rescan") { scanState.run(m) }.buttonStyle(
            .borderedProminent)
        }
      }
      if scanState.active {
        ProgressView(value: Double(scanState.done), total: Double(scanState.steps))
      }
      if scanState.done > 0 {
        HStack {
          Text(total(visible)).font(.title.bold())
          Text("eligible").foregroundStyle(.secondary)
          Spacer()
          Text(fmt(scanState.rows.reduce(Int64(0)) { $0 + $1.size }) + " review only")
            .foregroundStyle(.secondary)
        }
        Text(
          "Expand a category to check paths. Finish builds and installs first. Caches and indexes may be rebuilt."
        ).font(.callout)
        ScrollView {
          LazyVStack(spacing: 8) {
            ForEach(1..<8) { g in
              let list = visible.filter { $0.deepGroup == g }
              if !list.isEmpty { section(g, list).disabled(scanState.active) }
            }
            if visible.isEmpty && !scanState.active { Text("No eligible items found.").padding() }
            Divider()
            DisclosureGroup("Review only · excluded from cleanup") {
              ForEach(scanState.rows, id: \.root) { a in
                HStack {
                  Text(a.id)
                  Spacer()
                  Text(
                    a.partial && a.size == 0
                      ? "Unavailable" : fmt(a.size) + (a.partial ? " · partial" : ""))
                  Panel(m: m).reveal(a.root).disabled(!fm.fileExists(atPath: a.root.path))
                }.padding(6)
              }
            }.padding(8)
          }
        }
        if !m.report.isEmpty { Text(m.report).font(.callout).textSelection(.enabled) }
        HStack {
          Button("Recommended") {
            m.chosen = Set(visible.filter { $0.level == 0 && !m.opened.contains($0.id) }.map(\.id))
          }
          Button("Select all") { m.chosen = Set(visible.map(\.id)) }
          Button("None") { m.deselectAll() }
          Spacer()
          Text("\(m.selected.count) selected · " + total(m.selected)).bold()
          Button("Review & Clean…") {
            m.syncOpen()
            m.confirm = true
          }.buttonStyle(.borderedProminent).disabled(m.selected.isEmpty)
        }.disabled(scanState.active)
      } else {
        Text(
          "Review each category before moving files to Smart Bin. System data, backups, pending updates, models and Trash are excluded."
        ).foregroundStyle(.secondary)
        Spacer()
      }
    }.disabled(m.busy).onAppear { m.syncOpen() }.onReceive(
      Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    ) { _ in m.syncOpen() }
  }
}
func deepTests(_ folder: URL) {
  let root = folder.resolvingSymlinksInPath()
  let p = Progress(totalUnitCount: 1)
  let all = measure("fixture", root, [], p) { _ in }
  let skip = measure("fixture", root, [root.appendingPathComponent("node_modules").path], p) { _ in
  }
  assert(skip.size <= all.size && !skip.partial)
  assert(measure("fixture", root, [root.path], p) { _ in }.size == 0)
  assert(
    measure("fixture", root, [root.appendingPathComponent("node_modules").path], p) { _ in }.size
      == skip.size)
  let log = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".log")
  try! Data("test".utf8).write(to: log, options: .withoutOverwriting)
  defer { try? fm.removeItem(at: log) }
  let build = Item(
    id: "projects/x/node_modules", name: "test", bundle: "", size: 1, inode: 1, extra: true)
  assert(build.level == 2 && !build.canErase)
  assert(!build.canErase && Set(offlinePaths().map { $0.0 }).count == offlinePaths().count)
  assert(!oldLog(log))
  try! fm.setAttributes(
    [.modificationDate: Date(timeIntervalSinceNow: -32 * 86400)], ofItemAtPath: log.path)
  assert(oldLog(log))
  assert(!oldLog(root.appendingPathComponent("copy")))
  assert(Set(deepPaths().map { $0.0 }).count == deepPaths().count)
  let u = "/Applications/Example.app"
  assert(eligible("org.example", u, 999999, true, nil, []))
  assert(!eligible("com.apple.finder", u, 999999, true, nil, []))
  assert(!eligible("org.example", u, getpid(), true, nil, []))
  assert(!eligible("org.example", u, 999999, true, ["org.other"], []))
  assert(!eligible("org.example", u, 999999, true, nil, [u]))
  assert(!eligible("org.example", u, 999999, false, nil, []))
  print("Deep scan and quit eligibility tests passed")
}
