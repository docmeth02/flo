//
//  Chips.swift
//  Ownwave
//

import SwiftUI

/// The design's quiet chips, Library's lists and Taste's parts: the chosen
/// one filled in the text color, the others on the platter. They scroll
/// sideways to the screen's edges and keep the chosen one in view.
struct ChipBar<Value: Hashable>: View {
  /// A chip's value, its label, and a glyph before the label in its own
  /// colour, as Liked's red heart.
  let options: [(value: Value, label: String, glyph: (systemImage: String, color: Color)?)]
  @Binding var selection: Value

  @Environment(\.palette) private var palette

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(options, id: \.value) { option in
            chip(option).id(option.value)
          }
        }
        .pageMargins()
      }
      .pageMargins(outset: true)
      .onAppear { proxy.scrollTo(selection) }
      .onChange(of: selection) { withAnimation { proxy.scrollTo(selection) } }
    }
  }

  private func chip(
    _ option: (value: Value, label: String, glyph: (systemImage: String, color: Color)?)
  ) -> some View {
    let isOn = option.value == selection
    return Button {
      selection = option.value
    } label: {
      HStack(spacing: 5) {
        if let glyph = option.glyph {
          Image(systemName: glyph.systemImage)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isOn ? palette.background : glyph.color)
        }
        Text(option.label)
      }
    }
    .buttonStyle(ChipStyle(isOn: isOn))
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .animation(.snappy(duration: 0.2), value: isOn)
  }
}

/// A quiet chip: on the platter, or filled in the text color when chosen.
/// The chip bars and Search's recent queries.
struct ChipStyle: ButtonStyle {
  var isOn = false

  @Environment(\.palette) private var palette

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.rowSubtitle.weight(.semibold))
      .foregroundStyle(isOn ? palette.background : palette.text)
      .padding(.horizontal, 15)
      .padding(.vertical, 9)
      .background(isOn ? palette.text : palette.surface, in: Capsule())
      .contentShape(Capsule())
      .opacity(configuration.isPressed ? 0.75 : 1)
  }
}

/// A list's count on the left and, when it can be sorted, its order on the
/// right: "48 albums · Recently added ⌄". A list that can also be filtered
/// offers its filters in the same menu, under the orders.
struct ListHeader<Order: Hashable, Filter: Hashable>: View {
  let count: String
  var orders: [(value: Order, label: String)] = []
  var order: Binding<Order>?
  var filters: [(value: Filter, label: String)] = []
  var filter: Binding<Filter>?

  @Environment(\.palette) private var palette

  var body: some View {
    HStack {
      Text(count).foregroundStyle(palette.secondary)
      Spacer(minLength: 8)
      if let order, !orders.isEmpty {
        Menu {
          Picker("Sort", selection: order) {
            ForEach(orders, id: \.value) { Text($0.label).tag($0.value) }
          }
          if let filter, !filters.isEmpty {
            Picker("Show", selection: filter) {
              ForEach(filters, id: \.value) { Text($0.label).tag($0.value) }
            }
          }
        } label: {
          HStack(spacing: 4) {
            Text(orders.first { $0.value == order.wrappedValue }?.label ?? "")
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
          }
          .foregroundStyle(palette.accent)
        }
        .accessibilityLabel(filters.isEmpty ? "Sort" : "Sort and Filter")
      }
    }
    .font(.rowSubtitle.weight(.medium))
    .padding(.horizontal, 4)
  }
}

extension ListHeader where Filter == Never {
  /// A count and the list's order, for lists without a filter.
  init(count: String, orders: [(value: Order, label: String)], order: Binding<Order>) {
    self.count = count
    self.orders = orders
    self.order = order
  }
}

extension ListHeader where Order == Never, Filter == Never {
  /// A count alone, for lists without an order to pick.
  init(count: String) {
    self.count = count
  }
}
