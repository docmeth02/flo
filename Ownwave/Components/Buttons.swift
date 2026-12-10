//
//  Buttons.swift
//  Ownwave
//

import SwiftUI

/// A filled capsule with an ink label: Play, Resume or Pause, Update, Sign
/// in. The fill is the palette's unless a cover tint is given.
struct FillButtonStyle: ButtonStyle {
  var tint: Color?
  var height: CGFloat = 52

  @Environment(\.palette) private var palette
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.buttonLabel)
      // A cover tint is light in dark mode and dark in light mode, like the
      // fill, so the palette's ink suits both.
      .foregroundStyle(palette.ink)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .background(tint ?? palette.fill, in: Capsule())
      .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
  }
}

/// A capsule on the platter color with a text-colored label: Shuffle in a
/// wide column, Try Again, Add Songs.
struct PlatterButtonStyle: ButtonStyle {
  var height: CGFloat = 52

  @Environment(\.palette) private var palette

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.buttonLabel)
      .foregroundStyle(palette.text)
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .background(palette.surface, in: Capsule())
      .opacity(configuration.isPressed ? 0.75 : 1)
  }
}

/// A round button on a platter: the header's Watch and Settings buttons, the
/// album's download button.
struct CircleButtonStyle: ButtonStyle {
  var size: CGFloat = 44
  var foreground: Color?

  @Environment(\.palette) private var palette

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: size * 0.42, weight: .semibold))
      .foregroundStyle(foreground ?? palette.text)
      .frame(width: size, height: size)
      .background(palette.surface, in: Circle())
      .opacity(configuration.isPressed ? 0.7 : 1)
  }
}

/// A 40 pt round glass button: the chevrons and the song's •••.
struct GlassCircle: View {
  let systemImage: String
  let action: () -> Void

  var body: some View {
    Button(action: action) { Self.label(systemImage) }.buttonStyle(.plain)
  }

  static func label(_ systemImage: String) -> some View {
    Image(systemName: systemImage)
      .font(.system(size: 17, weight: .semibold))
      .glassCircle()
  }
}

extension View {
  /// The 40 pt round glass of `GlassCircle` and the AirPlay button.
  func glassCircle() -> some View {
    frame(width: 40, height: 40).glassEffect(.regular.interactive(), in: Circle())
  }
}

/// The gear that opens Settings, on a tab root's title row. Home has it
/// wherever its header shows; the other roots only under the bar at the top
/// of a regular width window, where the sidebar's server card is out of
/// sight.
struct SettingsButton: View {
  var onlyUnderTopBar = false

  @Environment(\.openSettings) private var openSettings
  @Environment(\.tabBarPlacement) private var barPlacement

  var body: some View {
    if !onlyUnderTopBar || barPlacement == .topBar {
      Button {
        openSettings()
      } label: {
        Image(systemName: "gearshape")
      }
      .buttonStyle(CircleButtonStyle(size: 38))
      .accessibilityLabel("Settings")
    }
  }
}
