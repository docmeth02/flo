//
//  AppPlatform.swift
//  Ownwave
//

import AVFoundation

#if os(watchOS)
  import WatchKit
#else
  import Network
  import UIKit
#endif

/// The few app and audio calls that differ between watchOS and iOS. Shared
/// code goes through these and imports neither WatchKit nor UIKit for them.
enum AppPlatform {
  #if os(watchOS)
    static let name = "watchOS"
    /// The name queue sync saves under, so each kind of device tells its
    /// saves from another's.
    static let syncClient = "watchOS"
    /// This device inside a sentence: "on this watch".
    static let deviceName = "watch"
    static let didBecomeActive = WKApplication.didBecomeActiveNotification
    static let willResignActive = WKApplication.willResignActiveNotification
    /// Cover tiles are 36 to 100 points at 2x, so 200 px is the largest the
    /// watch shows.
    static let coverArtSize = 200
    /// Recently Played on the watch's Home.
    static let recentAlbumCount = 4
    /// The largest stream cache Settings offers; the downloads need the room.
    static let largestStreamCache: Int64 = 1_073_741_824
    /// The watch's streaming limit applies on every network.
    static let isOnCellular = false
    /// The output setup interrupts a start without an end (watchOS 26 with
    /// AirPods); the start is kept through it instead of pausing.
    static let keepsStartThroughInterruptions = true

    static var isInBackground: Bool {
      WKApplication.shared().applicationState == .background
    }

    /// The OS and its version for the diagnostics, e.g. "watchOS 26.6".
    @MainActor static var systemDescription: String {
      let device = WKInterfaceDevice.current()
      return "\(device.systemName) \(device.systemVersion)"
    }

    /// The room left on the watch: the file system's free size, since the
    /// volume's available capacity can be negative on watchOS and its
    /// important-usage figure does not exist there.
    static func freeBytes() -> Int64 {
      let system = try? FileManager.default.attributesOfFileSystem(
        forPath: URL.documentsDirectory.path)
      return max(0, (system?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0)
    }

    /// Activates the session and connects an output, asking for a device
    /// when none is in reach. Reports `false` without an error when the
    /// user dismissed the device list.
    static func activateAudio(_ done: @escaping (Bool, Error?) -> Void) {
      AVAudioSession.sharedInstance().activate(options: [], completionHandler: done)
    }
  #else
    /// The platform in the transcode ClientInfo, on an iPad too.
    static let name = "iOS"
    /// An iPad and a Mac save under names of their own, so the iPhone offers
    /// their queue. A Mac runs the iPad app and reports the iPad idiom.
    @MainActor static let syncClient = isMac ? "macOS" : isPad ? "iPadOS" : "iOS"
    /// This device inside a sentence: "on this iPad".
    @MainActor static let deviceName = isMac ? "Mac" : isPad ? "iPad" : "iPhone"
    static let didBecomeActive = UIApplication.didBecomeActiveNotification
    static let willResignActive = UIApplication.willResignActiveNotification
    /// Now Playing's cover is 322 points wide at 3x.
    static let coverArtSize = 1000
    /// Home shows the first few, Recently Played's See all the rest.
    static let recentAlbumCount = 24
    static let largestStreamCache: Int64 = 5_368_709_120
    static let keepsStartThroughInterruptions = false

    @MainActor static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    static var isMac: Bool { ProcessInfo.processInfo.isMacCatalystApp }

    private static let path: NWPathMonitor = {
      let monitor = NWPathMonitor()
      monitor.start(queue: DispatchQueue(label: "flo.path"))
      return monitor
    }()

    /// On a cellular link without Wi-Fi or Ethernet; never on a Mac, whose
    /// Settings offer no cellular limits.
    static var isOnCellular: Bool {
      guard !isMac else { return false }
      let current = path.currentPath
      return current.usesInterfaceType(.cellular) && !current.usesInterfaceType(.wifi)
        && !current.usesInterfaceType(.wiredEthernet)
    }

    static var isInBackground: Bool {
      UIApplication.shared.applicationState == .background
    }

    @MainActor static var systemDescription: String {
      let device = UIDevice.current
      return "\(device.systemName) \(device.systemVersion)"
    }

    /// The room left for what the user keeps, counting what iOS would purge
    /// to make it.
    static func freeBytes() -> Int64 {
      let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
      let values = try? URL.homeDirectory.resourceValues(forKeys: [key])
      return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func activateAudio(_ done: @escaping (Bool, Error?) -> Void) {
      do {
        try AVAudioSession.sharedInstance().setActive(true)
        done(true, nil)
      } catch {
        done(false, error)
      }
    }
  #endif
}
