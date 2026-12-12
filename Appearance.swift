import SwiftUI

// The home screen always uses the original snow artwork.
enum Appearance: String, CaseIterable, Identifiable {
  case classic = "Default"
  case light = "Light"
  case mono = "Black & White"
  case black = "Dark"
  case glass = "Mac Glass"
  var id: String { rawValue }
  static func load(_ defaults: UserDefaults) -> Self {
    Self(rawValue: defaults.string(forKey: "appearance10") ?? "") ?? .classic
  }
  func save(_ defaults: UserDefaults) { defaults.set(rawValue, forKey: "appearance10") }
  var scheme: ColorScheme? {
    switch self {
    case .glass: return nil
    case .classic, .black: return .dark
    default: return .light
    }
  }
  var tint: Color {
    switch self {
    case .mono: return .black
    case .light: return .blue
    case .classic: return Color.orange
    case .black: return Color.cyan
    case .glass: return .accentColor
    }
  }
  var surface: Color {
    switch self {
    case .mono: return .white
    case .classic: return Color(red: 0.145, green: 0.145, blue: 0.145)
    case .black: return Color(red: 0.119, green: 0.157, blue: 0.19)
    case .light: return Color(red: 0.96, green: 0.98, blue: 1)
    case .glass: return Color(nsColor: .windowBackgroundColor)
    }
  }
  var selection: Color {
    switch self {
    case .mono: return .black
    case .classic, .black: return Color.white.opacity(0.15)
    case .glass: return .accentColor.opacity(0.19)
    case .light: return Color(red: 0.77, green: 0.9, blue: 1)
    }
  }
  var help: String {
    switch self {
    case .mono: return "White pages, black controls and a high-contrast sidebar."
    case .classic: return "Finder-style charcoal, warm grey sidebar and orange controls."
    case .black: return "Soft charcoal pages, a blue-grey sidebar and cool blue controls."
    case .light: return "Ice-white pages with soft blue highlights."
    case .glass: return "Follows your Mac’s appearance and transparency settings."
    }
  }
}
struct ThemeChooser: View {
  @Binding var choice: Appearance
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Appearance").font(.title3.bold())
      HStack(spacing: 10) {
        ForEach(Appearance.allCases) { style in
          Button {
            choice = style
          } label: {
            VStack(spacing: 9) {
              HStack(spacing: 0) {
                VStack(spacing: 6) {
                  ForEach(0..<3) { i in
                    Capsule().fill(i == 0 ? style.tint : Color.gray.opacity(0.32)).frame(height: 4)
                  }
                }.padding(6).frame(width: 39).frame(maxHeight: .infinity).background(
                  style == .glass ? Color.cyan.opacity(0.23) : Color.gray.opacity(0.12))
                VStack(alignment: .leading, spacing: 6) {
                  Capsule().fill(
                    style.scheme == .dark
                      ? Color.white : (style == .glass ? Color.primary : Color.black)
                  ).frame(width: 36, height: 5)
                  Capsule().fill(Color.gray.opacity(0.4)).frame(height: 3)
                  Capsule().fill(Color.gray.opacity(0.4)).frame(height: 3)
                }.padding(8)
              }.frame(height: 64).background(style.surface).clipShape(
                RoundedRectangle(cornerRadius: 9)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 9).stroke(
                  choice == style ? choice.tint : Color.gray.opacity(0.4),
                  lineWidth: choice == style ? 2 : 1))
              HStack(spacing: 4) {
                if choice == style { Image(systemName: "checkmark.circle.fill") }
                Text(style.rawValue).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(
                  0.8)
              }
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel(style.rawValue).accessibilityAddTraits(
            choice == style ? .isSelected : [])
        }
      }
      Text(choice.help).foregroundStyle(.secondary)
      Text("Your scan screen stays snowy. Changes save automatically.").font(.caption)
        .foregroundStyle(.secondary)
    }
  }
}
extension View {
  @ViewBuilder func navigationSurface(_ style: Appearance, reduced: Bool) -> some View {
    switch style {
    case .glass:
      if reduced {
        self.background(Color(nsColor: .controlBackgroundColor))
      } else if #available(macOS 26.0, *) {
        self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22)).padding(10)
      } else {
        self.background(.regularMaterial)
      }
    case .classic:
      self.background(
        LinearGradient(
          colors: [
            Color(red: 0.165, green: 0.165, blue: 0.17), Color(red: 0.18, green: 0.16, blue: 0.13),
            Color(white: 0.15),
          ], startPoint: .topLeading, endPoint: .bottomTrailing))
    case .black:
      self.background(
        LinearGradient(
          colors: [
            Color(red: 0.075, green: 0.19, blue: 0.30), Color(red: 0.12, green: 0.16, blue: 0.21),
          ], startPoint: .top, endPoint: .bottom))
    case .mono: self.background(Color(white: 0.955))
    case .light:
      self.background(
        LinearGradient(
          colors: [.white, Color(red: 0.88, green: 0.94, blue: 1)], startPoint: .top,
          endPoint: .bottom))
    }
  }
}
