//
//  RoutePicker.swift
//  Ownwave
//

import AVKit
import SwiftUI

/// The system's AirPlay button, which opens the system's list of speakers
/// and TVs; the place it sits in gives it its frame, the round glass of
/// Now Playing's header or the mini player's bar.
struct RoutePicker: View {
  @Environment(\.palette) private var palette

  var body: some View {
    SystemButton(tint: UIColor(palette.text), activeTint: UIColor(palette.accent))
      .accessibilityLabel("AirPlay")
  }

  private struct SystemButton: UIViewRepresentable {
    let tint: UIColor
    let activeTint: UIColor

    func makeUIView(context: Context) -> AVRoutePickerView {
      let view = AVRoutePickerView()
      view.prioritizesVideoDevices = false
      return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
      view.tintColor = tint
      view.activeTintColor = activeTint
    }
  }
}
