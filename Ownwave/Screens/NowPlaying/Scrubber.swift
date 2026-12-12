//
//  Scrubber.swift
//  Ownwave
//

import SwiftUI

/// The song's position as a thin track with a knob, draggable, with elapsed
/// and remaining time; observes the clock itself so the player does not
/// redraw every second.
struct Scrubber: View {
  @ObservedObject var clock: PlayerClock
  let duration: Double
  let status: String?
  let seek: (Double) -> Void

  @Environment(\.palette) private var palette
  // The position under the finger while dragging.
  @State private var dragged: Double?
  // Decided when a drag starts: sideways seeks, up or down is the pager's.
  @State private var seeks: Bool?
  // A gesture state, so a drag the system cancels (the device locked
  // mid-drag) lets go of the knob without seeking.
  @GestureState private var isDragging = false

  var body: some View {
    let held = isDragging ? dragged : nil
    let shown = held ?? clock.clampedProgress
    VStack(spacing: 7) {
      GeometryReader { proxy in
        let width = max(proxy.size.width, 1)
        let knob: CGFloat = held == nil ? 10 : 14
        ZStack(alignment: .leading) {
          Capsule().fill(palette.hairline)
          Capsule().fill(palette.text).frame(width: width * shown)
        }
        .frame(height: 4)
        .overlay(alignment: .leading) {
          Circle()
            .fill(palette.text)
            .frame(width: knob, height: knob)
            .offset(x: min(max(width * shown - knob / 2, 0), width - knob))
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { seek(min(max($0.x / width, 0), 1)) }
        .gesture(
          DragGesture(minimumDistance: 6)
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged {
              if seeks == nil { seeks = abs($0.translation.width) > abs($0.translation.height) }
              guard seeks == true else { return }
              dragged = min(max($0.location.x / width, 0), 1)
            }
            .onEnded { _ in
              if let dragged { seek(dragged) }
            }
        )
        .onChange(of: isDragging) {
          guard !$1 else { return }
          dragged = nil
          seeks = nil
        }
      }
      .frame(height: 18)
      HStack {
        Text((shown * duration).minuteSecond)
        Spacer()
        if let status {
          Text(status).foregroundStyle(Color.warning)
          Spacer()
        }
        Text("-" + (duration * (1 - shown)).minuteSecond)
      }
      .font(.meta.weight(.semibold))
      .monospacedDigit()
      .foregroundStyle(palette.secondary)
    }
  }
}
