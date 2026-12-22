import Foundation

typealias Target = (String, String, String)
func children(_ folder: String) -> [String] {
  guard identity(folder) != nil else { return [] }
  return (try? fm.contentsOfDirectory(atPath: home.appendingPathComponent(folder).path)) ?? []
}
func offlinePaths() -> [Target] {
  let support = "Library/Application Support/"
  var result: [Target] = [
    (
      support + "Notion/Partitions/notion/Service Worker/CacheStorage", "Notion · offline cache",
      "notion.id"
    ),
    (
      support + "Google/Chrome/component_crx_cache", "Chrome · component cache", "com.google.Chrome"
    ),
    (
      support + "azuredatastudio/CachedData", "Azure Data Studio · compiled cache",
      "com.microsoft.azuredatastudio"
    ),
    (support + "HackerRank/Code Cache", "HackerRank · code cache", "com.hackerrank.HackerRank"),
    (support + "Spotify/PersistentCache", "Spotify · persistent cache", "com.spotify.client"),
    (".cargo/registry/src", "Cargo · unpacked crates", ""),
    (".cargo/registry/cache", "Cargo · crate downloads", ""),
    (".gradle/wrapper/dists", "Gradle · distributions", ""),
  ]
  for (folder, title, bundle) in [
    ("Google/Chrome", "Chrome", "com.google.Chrome"),
    ("Microsoft Edge", "Edge", "com.microsoft.edgemac"),
    ("BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser"),
  ] {
    for profile in children(support + folder)
    where profile == "Default" || profile.hasPrefix("Profile ") {
      result.append(
        (
          support + folder + "/" + profile + "/Service Worker/CacheStorage",
          title + " · " + profile + " offline cache", bundle
        ))
    }
  }
  return result
}
let oldDependencyAge: TimeInterval = 90 * 86400
enum DependencyAge: String, CaseIterable {
  case week = "1 week ago"
  case month = "1 month ago"
  case threeMonths = "3 months ago"
  case year = "1 year ago"

  func cutoff(from now: Date = Date(), calendar: Calendar = .current) -> Date {
    let offset: DateComponents
    switch self {
    case .week: offset = DateComponents(day: -7)
    case .month: offset = DateComponents(month: -1)
    case .threeMonths: offset = DateComponents(month: -3)
    case .year: offset = DateComponents(year: -1)
    }
    return calendar.date(byAdding: offset, to: now) ?? .distantPast
  }
}

struct DependencyFolder: Identifiable {
  let id: URL
  let stamp: FileStamp
  let modified: Date
  let area: Area
}

func trashDependencies(
  _ folders: [DependencyFolder], excluding: [String], homeFolder: URL = home,
  moveToTrash: (URL) throws -> Void = { try fm.trashItem(at: $0, resultingItemURL: nil) }
) -> (moved: Set<URL>, failures: [URL: String]) {
  var moved = Set<URL>()
  var failures = [URL: String]()
  for folder in folders {
    do {
      // Use a fresh URL so Foundation reads the current modification date from disk.
      let url = URL(fileURLWithPath: folder.id.path, isDirectory: true)
      guard url.lastPathComponent == "node_modules", folder.stamp.directory,
        try personalStamp(
          url, excluding, homeFolder: homeFolder, fromAnalyzer: true, destination: .macTrash)
          == folder.stamp,
        try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
          == folder.modified
      else { throw BinFailure("Folder changed. Rescan before moving it.") }
      try moveToTrash(url)
      moved.insert(folder.id)
    } catch {
      failures[folder.id] = error.localizedDescription
    }
  }
  return (moved, failures)
}

// Return one result per dependency tree, including when the chosen root is the tree itself.
func findOldDependencies(
  in root: URL, modifiedThrough cutoff: Date, excluding exclusions: [String], stop: Progress,
  found: (DependencyFolder) -> Void
) -> Bool {
  var partial = false
  func review(_ folder: URL) {
    guard !blocked(folder, exclusions) else { return }
    guard
      let stamp = try? FileStamp(folder), stamp.directory,
      let modified = try? folder.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
    else {
      partial = true
      return
    }
    guard modified <= cutoff else { return }
    let area = measure("node_modules", folder, [], stop) { _ in }
    partial = partial || area.partial
    if !stop.isCancelled {
      found(DependencyFolder(id: folder, stamp: stamp, modified: modified, area: area))
    }
  }
  let skipped =
    exclusions + [Vault.standard.root.path, home.appendingPathComponent(".Trash").path]
  let skipPaths = Set(skipped.map { $0.lowercased() })
  let rootPath = root.path.lowercased()
  guard !stop.isCancelled, root.path == root.resolvingSymlinksInPath().path,
    !skipPaths.contains(where: { $0 == "/" || rootPath == $0 || rootPath.hasPrefix($0 + "/") })
  else { return false }
  var directories = [root]
  while let directory = directories.popLast() {
    if stop.isCancelled { break }
    if directory.lastPathComponent == "node_modules" {
      review(directory)
      continue
    }
    let failed = diskChildren(
      directory.path,
      { raw, _, isDirectory in
        guard isDirectory != 0, let raw else { return }
        let name = String(cString: raw)
        let child = directory.appendingPathComponent(name, isDirectory: true)
        guard !skipPaths.contains(child.path.lowercased()),
          !(root.path == "/" && ["/System", "/Volumes", "/dev", "/net"].contains(child.path))
        else { return }
        guard let values = try? child.resourceValues(forKeys: [.isPackageKey]) else {
          partial = true
          return
        }
        if values.isPackage != true { directories.append(child) }
      }, { stop.isCancelled ? 1 : 0 })
    partial = partial || failed != 0
  }
  return partial
}

func testOldDependencies() throws {
  let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
    UUID().uuidString)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  let now = calendar.date(from: DateComponents(year: 2024, month: 3, day: 31, hour: 12))!
  let old = DependencyAge.month.cutoff(from: now, calendar: calendar)
  assert(old == calendar.date(from: DateComponents(year: 2024, month: 2, day: 29, hour: 12)))
  let vault = Vault(root: root.appendingPathComponent(".vault"))
  func makeTree(_ path: String, modified: Date) throws -> URL {
    let folder = root.appendingPathComponent(path, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(repeating: 1, count: 16384).write(to: folder.appendingPathComponent("module.js"))
    try fm.setAttributes([.modificationDate: modified], ofItemAtPath: folder.path)
    return folder
  }
  let path = "Library/Custom Workspace/.projects/a/b/c/d/e/f/g/h/project/node_modules"
  _ = try makeTree(path + "/dependency/node_modules", modified: old)
  let expected = try makeTree(path, modified: old)
  let recent = try makeTree(
    "Applications/project/node_modules", modified: old.addingTimeInterval(1))
  let protected = try makeTree("protected/node_modules", modified: old)
  try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: expected)
  func search(
    _ at: URL, _ flag: Progress = Progress(totalUnitCount: 1), through: Date = old
  ) -> [DependencyFolder] {
    var matches = [DependencyFolder]()
    let partial = findOldDependencies(
      in: at, modifiedThrough: through, excluding: [protected.path, vault.root.path], stop: flag
    ) {
      matches.append($0)
    }
    assert(!partial)
    return matches
  }
  let matches = search(root)
  assert(matches.map(\.id.path) == [expected.path] && matches[0].area.size > 0)
  let sample = matches[0]
  func sizedFolder(_ url: URL, partial: Bool = false) -> DependencyFolder {
    DependencyFolder(
      id: url, stamp: sample.stamp, modified: sample.modified,
      area: Area(id: "node_modules", root: url, size: 750_000_000, partial: partial))
  }
  assert(dependencySize([]) == fmt(0))
  assert(dependencySize([sizedFolder(expected), sizedFolder(recent)]) == fmt(1_500_000_000))
  assert(dependencySize([sizedFolder(expected, partial: true)]) == "≥ " + fmt(750_000_000))
  for age in [DependencyAge.threeMonths, .year] {
    assert(search(root, through: age.cutoff(from: now, calendar: calendar)).isEmpty)
  }
  assert(
    Set(
      search(root, through: DependencyAge.week.cutoff(from: now, calendar: calendar)).map(\.id.path)
    ) == [expected.path, recent.path])
  assert(search(expected).count == 1)
  let stopped = Progress(totalUnitCount: 1)
  stopped.cancel()
  assert(search(root, stopped).isEmpty)
  try vault.store(expected, nil, [])
  assert(search(root).isEmpty)
  let records = try vault.list()
  assert(records.count == 1)
  try vault.finish(records[0], restore: true, excluded: [])
  assert(search(root).count == 1)
  let unselected = try makeTree("keep/node_modules", modified: old)
  let changed = try makeTree("updated/node_modules", modified: old)
  let locked = try makeTree("locked/node_modules", modified: old)
  let selected = search(root, through: now).filter { $0.id != unselected }
  try fm.setAttributes([.modificationDate: now], ofItemAtPath: changed.path)
  let batch = trashDependencies(selected, excluding: [locked.path], homeFolder: root) { url in
    try vault.store(url, nil, [])
  }
  assert(batch.moved == [expected, recent] && Set(batch.failures.keys) == [changed, locked])
  assert(
    [expected, recent].allSatisfy {
      !fm.fileExists(atPath: $0.path) && fm.fileExists(atPath: $0.deletingLastPathComponent().path)
    })
  assert([unselected, changed, locked, protected].allSatisfy { fm.fileExists(atPath: $0.path) })
  print(
    "Old node_modules discovery, age filters, bulk selection, partial failures, move and restore passed"
  )
}

func projectPaths(_ excluded: [String], _ stop: Progress?) -> [Target] {
  var output = [Target]()
  for base in ["projects", "project", "appmake", "Downloads", "Developer", "Code", "Development"] {
    guard identity(base) != nil else { continue }
    let root = home.appendingPathComponent(base)
    guard
      let e = fm.enumerator(
        at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { continue }
    for case let u as URL in e {
      if stop?.isCancelled == true { return [] }
      guard let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        v.isDirectory == true, v.isSymbolicLink != true
      else { continue }
      let leaf = u.lastPathComponent
      if e.level > 7 || ["vendor", "Pods", "build", "dist"].contains(leaf)
        || excluded.contains(where: { u.path == $0 || u.path.hasPrefix($0 + "/") })
      {
        e.skipDescendants()
        continue
      }
      guard ["target", "node_modules"].contains(leaf) else { continue }
      e.skipDescendants()
      let parent = u.deletingLastPathComponent()
      let rust = leaf == "target"
      let markers = rust ? ["Cargo.toml"] : ["package.json"]
      guard markers.allSatisfy({ fm.fileExists(atPath: parent.appendingPathComponent($0).path) })
      else { continue }
      if rust {
        guard
          let tag = try? String(
            contentsOf: u.appendingPathComponent("CACHEDIR.TAG"), encoding: .utf8),
          tag.hasPrefix("Signature: 8a477f597d28d172789f06886806bc55")
        else { continue }
      } else {
        guard
          ["package-lock.json", "pnpm-lock.yaml", "yarn.lock"].contains(where: {
            fm.fileExists(atPath: parent.appendingPathComponent($0).path)
          }),
          let modified = try? u.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate, modified.timeIntervalSinceNow <= -oldDependencyAge
        else { continue }
      }
      output.append(
        (
          String(u.path.dropFirst(home.path.count + 1)),
          parent.lastPathComponent + " · " + (rust ? "Rust build output" : "dependencies · 90d+"),
          ""
        ))
    }
  }
  return output
}
extension Item {
  var level: Int {
    if isLog { return 1 }
    if !extra { return 0 }
    if id.hasSuffix("/node_modules") || id.hasSuffix("/target") || id.hasPrefix(".cargo/")
      || id.hasPrefix(".gradle/")
    {
      return 2
    }
    return 1
  }
  var canErase: Bool {
    level == 0 && !bundle.isEmpty
      && ["Cache", "Code Cache", "GPUCache"].contains(url.lastPathComponent)
  }
}
func inventory() -> [(String, String)] {
  var list = locations
  let apps = installedApps()
  var known = [String: String]()
  for app in apps where !app.identifier.isEmpty { known[app.identifier] = app.name }
  for id in children("Library/Caches")
  where id.contains(".") && !id.hasPrefix(".") && !["com.openai.codex"].contains(id)
    && identity("Library/Caches/" + id) != nil
  {
    let title = known[id] ?? (id.hasPrefix("com.apple.") ? id : "Unmatched cache · " + id)
    list.append((title + " · user cache", "Library/Caches/" + id))
  }
  for id in children("Library/Containers") where !id.hasPrefix(".") {
    let path = "Library/Containers/" + id + "/Data/Library/Caches"
    if identity(path) != nil { list.append(((known[id] ?? id) + " · container", path)) }
  }
  let extensions = ".vscode/extensions"
  if let data = try? Data(contentsOf: home.appendingPathComponent(extensions + "/.obsolete")),
    let old = try? JSONDecoder().decode([String: Bool].self, from: data)
  {
    for id in children(extensions) where old[id] == true {
      list.append(("VS Code · obsolete " + id, extensions + "/" + id))
    }
  }
  let chrome =
    "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions"
  if let current = try? fm.destinationOfSymbolicLink(atPath: chrome + "/Current") {
    for id in (try? fm.contentsOfDirectory(atPath: chrome)) ?? []
    where id != (current as NSString).lastPathComponent && id.first?.isNumber == true {
      list.append(("Chrome · alternate version " + id, chrome + "/" + id))
    }
  }
  return list
}
