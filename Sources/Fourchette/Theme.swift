import AppKit
import SwiftUI

/// The single source of visual tokens. Views never hardcode colors, sizes, radii, fonts or durations.
struct Theme {
  // MARK: colors (adaptive: dark first, light of the same quality)
  let bg = Color.adaptive(dark: 0x121214, light: 0xF6F6F7)
  let surface = Color.adaptive(dark: 0x161618, light: 0xFFFFFF)
  let surfaceRaised = Color.adaptive(dark: 0x1B1B1E, light: 0xF1F1F3)
  let hover = Color.adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.04, lightAlpha: 0.04)
  let fill = Color.adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.06, lightAlpha: 0.06)

  // WCAG AA: tertiary is the weakest text and still >= 4.5:1 on every surface, selection included.
  let textPrimary = Color.adaptive(dark: 0xECECEF, light: 0x1C1C1F)
  let textSecondary = Color.adaptive(dark: 0xA3A3AB, light: 0x55555E)
  let textTertiary = Color.adaptive(dark: 0x8F8F98, light: 0x6A6A73)
  let lineNumber = Color.adaptive(dark: 0x6E6E76, light: 0x8E8E96)

  let accent = Color.adaptive(dark: 0x7AA2F7, light: 0x3D6FD9)
  /// Selected row: a neutral lift, so the graph lanes keep their color under it.
  let selection = Color.adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.07)
  let accentTint = Color.adaptive(
    dark: 0x7AA2F7, light: 0x3D6FD9, darkAlpha: 0.14, lightAlpha: 0.12)

  let diffAdded = Color.adaptive(dark: 0x60B87E, light: 0x2EA043, darkAlpha: 0.11, lightAlpha: 0.12)
  let diffAddedText = Color.adaptive(dark: 0x7FCB9A, light: 0x1A7F37)
  let diffRemoved = Color.adaptive(
    dark: 0xE56E6E, light: 0xCF222E, darkAlpha: 0.11, lightAlpha: 0.10)
  let diffRemovedText = Color.adaptive(dark: 0xE89494, light: 0xB3242C)

  let synKeyword = Color.adaptive(dark: 0xB9A8DE, light: 0x7A4FBF)
  let synString = Color.adaptive(dark: 0xCDB98F, light: 0x8A6A1F)
  let synComment = Color.adaptive(dark: 0x8A8A93, light: 0x6A6A73)

  /// Pull request and issue states, solid behind white text (>= 4.5:1 in both modes), as forges show them.
  let stateOpen = Color.adaptive(dark: 0x238636, light: 0x1F883D)
  let stateMerged = Color.adaptive(dark: 0x8250DF, light: 0x8250DF)
  let stateClosed = Color.adaptive(dark: 0xC93C37, light: 0xCF222E)
  let stateDraft = Color.adaptive(dark: 0x59636E, light: 0x59636E)

  /// Desaturated graph lanes. Light variants are darker so thin lines stay >= 3:1.
  let lanes: [Color] = [
    .adaptive(dark: 0x8AA4C8, light: 0x4F6E99), .adaptive(dark: 0x93B48A, light: 0x4F7F45),
    .adaptive(dark: 0xC9A66B, light: 0x94702E), .adaptive(dark: 0xC48DA2, light: 0x9A4F6B),
    .adaptive(dark: 0x8EBFB8, light: 0x3F7F77), .adaptive(dark: 0xA89BC9, light: 0x6A5A9A),
    .adaptive(dark: 0xC99A7E, light: 0x9A5F3E), .adaptive(dark: 0x9AA5B1, light: 0x5F6A76),
  ]
  func lane(_ i: Int) -> Color { lanes[i % lanes.count] }

  /// Avatar backgrounds: muted, text stays primary on top.
  let avatars: [Color] = [
    .adaptive(dark: 0x3A4252, light: 0xD9DEE8), .adaptive(dark: 0x3B3F4A, light: 0xDCDDE2),
    .adaptive(dark: 0x43394A, light: 0xE3DAE6), .adaptive(dark: 0x394A43, light: 0xD8E5DE),
    .adaptive(dark: 0x4A4339, light: 0xE6DFD5),
  ]

  // MARK: spacing (4 pt grid), radii
  let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16, s5: CGFloat = 20,
    s6: CGFloat = 24
  let radius: CGFloat = 6
  let radiusSmall: CGFloat = 4

  // MARK: density
  var compact = false
  var rowHeight: CGFloat { compact ? 18 : 22 }
  var sidebarRowHeight: CGFloat { compact ? 24 : 28 }
  var treeFolderHeight: CGFloat { 20 }
  var treeFileHeight: CGFloat { compact ? 20 : 22 }
  var laneSpacing: CGFloat { 10 }
  var nodeRadius: CGFloat { compact ? 2 : 2.5 }
  let lineWidth: CGFloat = 1.25
  let badgeHeight: CGFloat = 16
  let avatarSize: CGFloat = 14
  let iconSize: CGFloat = 12

  // MARK: type. Cascadia Code everywhere by default; both families are settings (phase 3).
  var uiFamily = "Cascadia Code"
  var codeFamily = "Cascadia Code"
  var uiSize: CGFloat = 12
  var codeSize: CGFloat = 12

  var body: Font { .custom(uiFamily, size: uiSize) }
  var small: Font { .custom(uiFamily, size: uiSize - 1) }
  var title: Font { .custom(uiFamily, size: uiSize + 4).weight(.medium) }
  var code: Font { .custom(codeFamily, size: codeSize) }
  var codeSmall: Font { .custom(codeFamily, size: codeSize - 1) }
  var codeLineHeight: CGFloat { (codeSize * 1.65).rounded() }

  // MARK: motion: short ease-out, only for selection and detail appearance
  let quick = Animation.easeOut(duration: 0.15)
  let appear = Animation.easeOut(duration: 0.2)
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme() }

extension EnvironmentValues {
  var theme: Theme {
    get { self[ThemeKey.self] }
    set { self[ThemeKey.self] = newValue }
  }
}

extension Color {
  static func adaptive(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1)
    -> Color
  {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? NSColor(hex: dark, alpha: darkAlpha) : NSColor(hex: light, alpha: lightAlpha)
      })
  }
}

extension NSColor {
  convenience init(hex: UInt32, alpha: CGFloat = 1) {
    self.init(
      srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
  }
}

/// Bundled fonts are registered once at launch so `Font.custom` finds them.
/// SwiftPM's `Bundle.module` only looks beside the .app, where codesign refuses extra files,
/// so the packaged app ships the resource bundle in Contents/Resources instead.
enum AppResources {
  static let bundle: Bundle =
    Bundle.main.url(forResource: "Fourchette_Fourchette", withExtension: "bundle").flatMap(Bundle.init(url:))
    ?? .module
}

enum Fonts {
  static func register() {
    guard let urls = AppResources.bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts")
    else { return }
    for url in urls { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
  }
}
