//
//  Artwork.swift
//  Ownwave
//

import SwiftUI

/// An album's cover from the download or the cover cache, decoded off the
/// main thread at the size it is shown; a note glyph while it loads or when
/// there is none. A row lets go of its bitmap when it scrolls away, and
/// `CoverArt.thumbnails` keeps the recent ones within a memory budget.
struct CoverArt: View {
  let albumId: String
  /// A local path for a downloaded album, else empty.
  var url: String = ""
  /// Another cover the server keeps under `albumId`, as a playlist's.
  var artId: String?
  var radius: CGFloat = 8

  @Environment(\.palette) private var palette
  @Environment(\.displayScale) private var scale
  @State private var side: CGFloat = 0
  // Remembered with the album it is for, so a reused view never shows the
  // previous album's cover.
  @State private var loaded: (key: String, image: UIImage?)?

  private static let thumbnails: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.totalCostLimit = 64 << 20
    return cache
  }()

  /// A thumbnail's key in memory: `key` with the date of the file it was
  /// decoded from, so a cover replaced on disk, as a playlist's mosaic after
  /// its songs changed, is decoded again. Nil without the file.
  private static func cacheKey(_ key: String, file: String) -> NSString? {
    let date = try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate]
    return (date as? Date).map { "\(key)@\($0.timeIntervalSince1970)" as NSString }
  }

  /// The album and the pixel size, rounded up so a few points of layout do
  /// not decode it again.
  private var key: String {
    let pixels = Int((side * scale / 64).rounded(.up)) * 64
    return "\(albumId)@\(pixels)"
  }

  var body: some View {
    Color.clear
      .overlay {
        if let image = loaded?.key == key ? loaded?.image : nil {
          Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
          palette.surface2
            .overlay {
              Image(systemName: "music.note")
                .font(.system(size: 20))
                .foregroundStyle(palette.secondary)
            }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
      .onGeometryChange(for: CGFloat.self) {
        max($0.size.width, $0.size.height)
      } action: {
        side = $0
      }
      .task(id: key) {
        guard !albumId.isEmpty, side > 0, loaded?.key != key else { return }
        let key = key
        // A cover on disk already is shown from memory when it was decoded
        // before; one still to fetch has no thumbnail that could be its.
        let known = url.isEmpty ? DownloadStore.coverURL(albumId: albumId) : url
        if let cacheKey = Self.cacheKey(key, file: known),
          let cached = Self.thumbnails.object(forKey: cacheKey)
        {
          loaded = (key, cached)
          return
        }
        let pixels = Int(side * scale)
        let path = await CoverTint.coverFile(albumId: albumId, url: url, artId: artId)
        let cgImage = await Task.detached(priority: .userInitiated) {
          path.flatMap { Thumbnail.image(URL(fileURLWithPath: $0), pixels: pixels) }
        }.value
        guard !Task.isCancelled else { return }
        let image = cgImage.map(UIImage.init(cgImage:))
        if let image, let cgImage, let path, let cacheKey = Self.cacheKey(key, file: path) {
          Self.thumbnails.setObject(
            image, forKey: cacheKey, cost: cgImage.bytesPerRow * cgImage.height)
        }
        loaded = (key, image)
      }
      .onDisappear { loaded = nil }
  }
}

/// An artist's picture from the server, round; the microphone tile where
/// the server has none.
struct ArtistArt: View {
  let artist: Artist

  var body: some View {
    if artist.hasImage {
      CoverArt(albumId: artist.imageId, artId: artist.imageId, radius: 0).clipShape(Circle())
    } else {
      GlyphTile.artist
    }
  }
}

/// An accent glyph on a tile: artists and radios round, playlists square.
struct GlyphTile: View {
  let systemImage: String
  var round = false
  var radius: CGFloat = 10

  @Environment(\.palette) private var palette

  var body: some View {
    GeometryReader { proxy in
      let side = min(proxy.size.width, proxy.size.height)
      palette.surface2
        .overlay {
          Image(systemName: systemImage)
            .font(.system(size: side * 0.42, weight: .medium))
            .foregroundStyle(palette.accent)
        }
        .clipShape(RoundedRectangle(cornerRadius: round ? side / 2 : radius, style: .continuous))
    }
  }

  static let artist = GlyphTile(systemImage: Glyph.artist, round: true)
  static let playlist = GlyphTile(systemImage: Glyph.playlist)
  static let radio = GlyphTile(systemImage: Glyph.radio, round: true)
}
