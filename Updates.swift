import Combine
import SwiftUI

enum ReleaseCheck {
  static let repo = "Pawankrjb/PowNin"
  static let version =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
  static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
  static func parts(_ tag: String) -> [Int]? {
    var s = tag[...]
    if s.first == "v" || s.first == "V" { s = s.dropFirst() }
    let fields = s.split(separator: ".", omittingEmptySubsequences: false)
    guard fields.count == 3 else { return nil }
    let nums = fields.compactMap { part -> Int? in
      guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
      return Int(part)
    }
    return nums.count == 3 ? nums : nil
  }
  static func newer(_ tag: String, than local: String = version) -> Bool {
    guard let a = parts(tag), let b = parts(local) else { return false }
    return b.lexicographicallyPrecedes(a)
  }
  struct Release: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
  }
  enum Outcome: Equatable { case available(String), current, unavailable }
  static func parse(_ data: Data?, _ status: Int) -> Outcome {
    guard status == 200, let data,
      let release = try? JSONDecoder().decode(Release.self, from: data), !release.draft,
      !release.prerelease, parts(release.tag_name) != nil
    else { return .unavailable }
    return newer(release.tag_name) ? .available(release.tag_name) : .current
  }
}
final class Updates: ObservableObject {
  private let defaults: UserDefaults
  @Published var automatic: Bool {
    didSet {
      defaults.set(automatic, forKey: "checkReleases")
      if automatic { check() }
    }
  }
  @Published private(set) var tag: String?
  @Published private(set) var checking = false
  @Published private(set) var status = "No update check yet."
  private var attempted: Date?
  init(_ defaults: UserDefaults = .standard) {
    self.defaults = defaults
    automatic = defaults.object(forKey: "checkReleases") as? Bool ?? true
    if let last = defaults.string(forKey: "newRelease"), ReleaseCheck.newer(last) { tag = last }
  }
  func scheduled() {
    guard automatic, Date().timeIntervalSince(attempted ?? .distantPast) >= 21600 else { return }
    check()
  }
  func check() {
    guard !checking else { return }
    checking = true
    attempted = Date()
    let api = URL(string: "https://api.github.com/repos/" + ReleaseCheck.repo + "/releases/latest")!
    var request = URLRequest(
      url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("PowNin/" + ReleaseCheck.version, forHTTPHeaderField: "User-Agent")
    URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      let result = ReleaseCheck.parse(data, error == nil ? code : 0)
      DispatchQueue.main.async { self?.apply(result, code) }
    }.resume()
  }
  func apply(_ result: ReleaseCheck.Outcome, _ code: Int) {
    checking = false
    switch result {
    case .available(let name):
      tag = name
      defaults.set(name, forKey: "newRelease")
      status = "New version available"
    case .current:
      tag = nil
      defaults.removeObject(forKey: "newRelease")
      status = "You’re up to date."
    case .unavailable:
      status =
        code == 404 ? "No public release found." : "Couldn’t verify updates. Try again later."
    }
  }
}
struct UpdateBadge: View {
  @ObservedObject var updates: Updates
  var body: some View {
    if updates.tag != nil {
      Text("1").font(.caption.bold()).foregroundStyle(.black).frame(width: 19, height: 19)
        .background(Color.orange, in: Circle()).accessibilityLabel("1 update available")
    }
  }
}
struct HomeUpdate: View {
  @ObservedObject var updates: Updates
  let model: Model
  var body: some View {
    if updates.tag != nil {
      Button {
        model.go(7)
      } label: {
        HStack {
          UpdateBadge(updates: updates)
          Text("Update available").bold()
          Image(systemName: "chevron.right")
        }.padding(.horizontal, 14).padding(.vertical, 9).background(.regularMaterial, in: Capsule())
      }.buttonStyle(.plain).padding(22).disabled(model.busy)
    }
  }
}
struct UpdatePanel: View {
  @ObservedObject var updates: Updates
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Brand()
        Spacer()
        Button("Check for Updates") { updates.check() }.disabled(updates.checking)
      }
      Text("Version " + ReleaseCheck.version + " · Build " + ReleaseCheck.build).font(.headline)
      if let tag = updates.tag {
        HStack {
          UpdateBadge(updates: updates)
          Text("Update available · " + tag).bold()
          Spacer()
          Link(
            "View release ↗",
            destination: URL(
              string: "https://github.com/" + ReleaseCheck.repo + "/releases/tag/" + tag)!)
        }.padding(12).background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
        Text("Download the new DMG from GitHub, quit PowNin and replace the app in Applications.")
          .font(.callout)
      }
      Text(updates.checking ? "Checking GitHub…" : updates.status).foregroundStyle(.secondary)
      Toggle("Automatically check for updates", isOn: $updates.automatic)
      Text("Checks GitHub on launch and every six hours while open. No scan results are sent.")
        .font(.caption).foregroundStyle(.secondary)
    }.padding(16).background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
  }
}
func updateTests(_ defaults: UserDefaults) {
  assert(Int(ReleaseCheck.build) != nil)
  var parts = ReleaseCheck.parts(ReleaseCheck.version)!
  parts[2] += 1
  let next = "v" + parts.map(String.init).joined(separator: ".")
  let current = "v" + ReleaseCheck.version
  assert(ReleaseCheck.newer("v1.10.0", than: "1.9.9"))
  assert(!ReleaseCheck.newer(ReleaseCheck.version) && !ReleaseCheck.newer("v0.9.8"))
  assert(!ReleaseCheck.newer("v2.0.0-beta") && !ReleaseCheck.newer("2.0.0/path"))
  func fixture(_ tag: String, _ draft: Bool = false, _ pre: Bool = false) -> ReleaseCheck.Outcome {
    ReleaseCheck.parse(
      try! JSONSerialization.data(withJSONObject: [
        "tag_name": tag, "draft": draft, "prerelease": pre,
      ]), 200)
  }
  assert(fixture("v2.0.0", true) == .unavailable && fixture("v2.0.0", false, true) == .unavailable)
  assert(fixture(current) == .current && fixture(next) == .available(next))
  let u = Updates(defaults)
  u.apply(fixture(next), 200)
  assert(Updates(defaults).tag == next)
  u.apply(ReleaseCheck.parse(nil, 404), 404)
  assert(u.tag == next)
  u.apply(fixture(current), 200)
  assert(Updates(defaults).tag == nil)
  print("Release comparison, badge persistence, offline and reset tests passed")
}
