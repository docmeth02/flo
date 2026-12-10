//
//  SettingsView+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  extension SettingsView {
    /// FLO_DEBUG_SETTINGS_SCROLL=center|bottom opens Settings scrolled there,
    /// for screenshots of its lower sections.
    static var debugScrollAnchor: UnitPoint? {
      switch ProcessInfo.processInfo.environment["FLO_DEBUG_SETTINGS_SCROLL"] {
      case "center": .center
      case "bottom": .bottom
      default: nil
      }
    }
  }

  extension StorageWarning {
    /// FLO_DEBUG_STORAGE_WARNING=1 shows the warning on Home and in
    /// Settings with the store on disk, for screenshots.
    static let debugShows =
      ProcessInfo.processInfo.environment["FLO_DEBUG_STORAGE_WARNING"] == "1"
  }
#endif
