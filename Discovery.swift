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
            .contentModificationDate, modified.timeIntervalSinceNow < -90 * 86400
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
