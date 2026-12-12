//
//  DownloadControl.swift
//  Ownwave Watch App
//

import SwiftUI

/// Download, progress, a playlist's update, missing songs, a failed download
/// and removal of an album or playlist.
struct DownloadControl: View {
  let state: CollectionDownload.State
  var onDownload: () -> Void
  var onCancel: () -> Void
  var onRemove: () -> Void

  private var remove: PlatterRows.Row {
    PlatterRows.Row(
      title: "Remove Download", systemImage: "trash", tint: .destructive,
      label: .destructive, action: onRemove)
  }

  var body: some View {
    switch state {
    case .none:
      PlatterRows([
        PlatterRows.Row(title: "Download", systemImage: "arrow.down.circle", action: onDownload)
      ])
    case .downloading(let percent), .updating(let percent), .receiving(let percent):
      VStack(spacing: 6) {
        HStack(alignment: .firstTextBaseline) {
          Text(state == .updating(percent: percent) ? "Updating" : "Downloading").font(.row)
          Spacer()
          Text("\(percent)%")
            .font(.counter)
            .foregroundStyle(Dusk.fill)
        }
        ProgressView(value: Double(percent), total: 100)
          .tint(Dusk.fill)
        // The iPhone alone can stop what it sends.
        if state != .receiving(percent: percent) {
          Button("Cancel", action: onCancel)
            .buttonStyle(
              TintedButtonStyle(tint: .destructive, platter: Dusk.surface2, height: 36))
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .background(
        RoundedRectangle(cornerRadius: WatchLayout.platterRadius, style: .continuous)
          .fill(Dusk.surface))
    case .partial(let missing):
      PlatterRows([
        PlatterRows.Row(
          title: "\(counted(missing, "song")) missing", systemImage: "exclamationmark.circle.fill",
          tint: .warning, label: Dusk.warningText),
        PlatterRows.Row(
          title: "Download Missing", systemImage: "arrow.down.circle", action: onDownload),
        remove,
      ])
    case .failed:
      PlatterRows([
        PlatterRows.Row(
          title: "Download failed", detail: "Try again", systemImage: "xmark.circle.fill",
          tint: .destructive, action: onDownload),
        remove,
      ])
    case .done:
      PlatterRows([
        PlatterRows.Row(
          title: "Downloaded", systemImage: "checkmark.circle.fill", tint: .downloaded,
          label: Dusk.downloadedText),
        remove,
      ])
    }
  }
}
