//
//  RootView.swift
//  Ownwave
//

import SwiftUI

/// The screens pushed onto a tab's stack.
enum Route: Hashable {
  case album(Album)
  case artist(Artist)
  /// The server's top songs of an artist, from its screen's See all.
  case topSongs(Artist)
  case playlist(Playlist)
  case settings
  case watch
  /// Home's Recently Played, all of it.
  case recent
  /// The server card of Settings: the account and Sign Out, with the
  /// version and user Settings already read.
  case server(version: String?, username: String)
  /// Everything on the watch.
  case watchAlbums
}

extension EnvironmentValues {
  /// Switches to the Library tab on one of its chips (Home's See all), or in
  /// a regular width window to that list's tab in the sidebar.
  @Entry var openLibrary = EnvironmentAction<LibraryChip> { _ in }
  /// Pushes a screen onto the tab in front, closing Now Playing first.
  @Entry var openRoute = EnvironmentAction<Route> { _ in }
  /// Opens Settings: pushed in a compact width window, as a sheet in a
  /// regular one.
  @Entry var openSettings = EnvironmentAction<Void> {}
  /// The album or artist whose screen a menu is on, so it does not offer to
  /// open that screen again.
  @Entry var shownItemId: String?
}

/// The app's look: follows the system, or stays dark or light (Settings).
enum Appearance: String, CaseIterable {
  case system, dark, light

  static let storageKey = "appearance"

  var colorScheme: ColorScheme? {
    switch self {
    case .system: nil
    case .dark: .dark
    case .light: .light
    }
  }
}

/// One window: the tabs, or the sign-in while signed out.
struct RootView: View {
  private let app = AppModel.shared
  @ObservedObject private var auth = AppModel.shared.auth
  @StateObject private var scene = SceneModel()
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Themed {
      if auth.isLoggedIn {
        AppTabs()
      } else {
        LoginView()
      }
    }
    .preferredColorScheme(appearance.colorScheme)
    #if DEBUG
      .debugCanvas()
      .debugWindow()
    #endif
    .onChange(of: scenePhase) { _, phase in
      RequestLog.shared.note("app \(phase)")
      if phase != .active { AuthService.shared.persistRenewedToken() }
    }
    .onChange(of: scenePhase, initial: true) { if $1 == .active { app.front = scene } }
    .focusedSceneObject(scene)
    .appObjects(app, scene: scene)
  }
}

extension View {
  /// The objects every screen of a window reads.
  fileprivate func appObjects(_ app: AppModel, scene: SceneModel) -> some View {
    environmentObject(app)
      .environmentObject(scene)
      .environmentObject(app.auth)
      .environmentObject(app.player)
      .environmentObject(app.albums)
      .environmentObject(DownloadSession.shared)
      .environmentObject(PinStore.shared)
  }
}

/// Hands the palette of the color scheme in use to everything below.
private struct Themed<Content: View>: View {
  @ViewBuilder var content: Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let palette = scheme == .dark ? Palette.dark : Palette.light
    content
      .environment(\.palette, palette)
      .tint(palette.accent)
      .foregroundStyle(palette.text)
  }
}

/// The tabs: four at the bottom in a compact width window (every iPhone),
/// and in a regular one a sidebar that holds the Library's lists and the
/// playlists as tabs of their own, or a bar at the top while it is hidden.
struct AppTabs: View {
  enum TabID: Hashable {
    case home, search, taste, library
    /// A Library list in the sidebar's Library section.
    case section(LibraryChip)
    /// A playlist in the sidebar's Playlists section, by id.
    case playlist(String)
  }

  @EnvironmentObject var app: AppModel
  @EnvironmentObject var scene: SceneModel
  @EnvironmentObject var albums: AlbumViewModel
  @ObservedObject private var handoff = WatchLink.shared.handoff
  @Environment(\.palette) private var palette
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Environment(\.scenePhase) private var scenePhase
  // Not private: the debug launch hook selects a tab and pushes onto it.
  @State var tab = TabID.home
  @State var paths: [TabID: [Route]] = [:]
  @SceneStorage("libraryChip") var libraryChip = LibraryChip.albums
  @AppStorage(TourStep.seenKey) private var tourSeen = false
  @AppStorage(PlaylistOrder.storageKey) private var playlistOrder = PlaylistOrder.initial
  // The last sort, so a redraw sorts again only when the list or order changed.
  @State private var playlistSort = SortMemo<PlaylistOrder>()

  /// Sidebar and sections; the size class, not the device, decides.
  var isRegular: Bool { sizeClass == .regular }

  /// The sidebar's playlists, in the order the Library lists them.
  private var playlists: [Playlist] {
    isRegular ? playlistSort.sorted(albums.playlists, by: playlistOrder) : []
  }

  /// `tab` as the shell in use has it. Until `adapt` or a playlist's removal
  /// catches up, `tab` can name a tab the shell hides, which the system
  /// refuses to select.
  private var shown: TabID {
    switch tab {
    case .library where isRegular: .section(libraryChip)
    case .section where !isRegular: .library
    case .playlist where !isRegular: .library
    case .playlist(let id) where !playlists.contains(where: { $0.id == id }):
      .section(.playlists)
    default: tab
    }
  }

  var body: some View {
    TabView(
      selection: Binding {
        shown
      } set: {
        select($0)
      }
    ) {
      Tab("Home", systemImage: "house", value: .home) {
        stack(.home) { HomeView() }
      }
      Tab("Library", systemImage: "books.vertical", value: .library) {
        stack(.library) { LibraryView(chip: $libraryChip) }
      }
      .hidden(isRegular)
      TabSection("Library") {
        ForEach(LibraryChip.allCases) { chip in
          Tab(chip.title, systemImage: chip.systemImage, value: TabID.section(chip)) {
            stack(.section(chip)) {
              LibraryView(
                chip: Binding {
                  chip
                } set: {
                  select(.section($0))
                }, isSection: true)
            }
          }
        }
      }
      .hidden(!isRegular)
      Tab("Search", systemImage: "magnifyingglass", value: .search, role: Self.searchRole) {
        stack(.search) { SearchView() }
      }
      Tab("Taste", systemImage: "slider.horizontal.3", value: .taste) {
        stack(.taste) { TasteView() }
      }
      TabSection("Playlists") {
        ForEach(playlists) { playlist in
          Tab(
            playlist.name, systemImage: playlist.isSmart ? Glyph.smartPlaylist : Glyph.playlist,
            value: TabID.playlist(playlist.id)
          ) {
            stack(.playlist(playlist.id)) { PlaylistView(playlist: playlist) }
          }
        }
      }
      .sectionActions {
        // A menu here draws its label and does nothing on a tap.
        Button("New Playlist", systemImage: "plus") { scene.askPlaylistKind() }
      }
      .tabPlacement(.sidebarOnly)
      .hidden(!isRegular)
    }
    .tabViewStyle(.sidebarAdaptable)
    .tabViewSidebarHeader { Wordmark() }
    .tabViewSidebarBottomBar { SidebarServerCard() }
    .environment(\.openLibrary, EnvironmentAction(openLibrary))
    .environment(\.openSettings, EnvironmentAction(openSettings))
    .tabBarMinimizeBehavior(.onScrollDown)
    .tabViewBottomAccessory { MiniPlayer() }
    .tourOverlay(tourStep)
    .fullScreenCover(isPresented: $scene.isNowPlayingPresented) {
      // A Mac presents the cover without the window's objects.
      NowPlayingView().appObjects(app, scene: scene)
    }
    .sheet(isPresented: $scene.isSettingsPresented) { settingsSheet }
    .sheet(item: $scene.editing) { editorSheet($0) }
    .playlistPicker(isOnTop: !scene.isNowPlayingPresented)
    .playlistPrompts()
    // Outside the cover, so Now Playing's menu gets it too.
    .environment(\.openRoute, EnvironmentAction(push))
    .onOpenURL(perform: open)
    .onChange(of: scene.tour) { follow($1) }
    .onChange(of: isRegular) { adapt(toRegular: $1) }
    .onChange(of: albums.playlists.map(\.id)) { leaveRemovedPlaylist($1) }
    .onReceive(scene.requests) { request in
      switch request {
      case .search:
        // As Settings: an open editor or Add to Playlist keeps its draft.
        guard scene.takeOver() else { return }
        show(.search)
      case .settings: openSettings()
      }
    }
    // How Play on Watch went, from Now Playing or the Watch screen.
    .onChange(of: handoff.phase) { if let message = handoff.message { app.show(message) } }
    // The sidebar lists the playlists as the Library's Playlists loads them,
    // and again when the window comes back to a list grown old.
    .task(id: isRegular) { if isRegular { albums.fetch(.playlists) } }
    .onChange(of: scenePhase) { if $1 == .active, isRegular { albums.fetch(.playlists) } }
    .task { await startTourOnce() }
    #if DEBUG
      // Again once a debug trait override changed the size class.
      .task(id: isRegular) { await runDebugScreen() }
      .task { await runDebugIntent() }
      .task { await runDebugMenuAction() }
      .task { await runDebugPlaylistAdd() }
    #endif
  }

  /// The tab the user picked. The Library remembers its list, for the bar
  /// at the top, whose Library entry is the list shown last, and for the
  /// compact shell's chips. Not private: the debug launch hook switches
  /// lists as a chip does.
  func select(_ id: TabID) {
    tab = id
    if case .section(let chip) = id { libraryChip = chip }
  }

  /// Pushes `route` onto the tab in front, over a closed Now Playing.
  func push(_ route: Route) {
    guard scene.takeOver() else { return }
    paths[shown, default: []].append(route)
  }

  /// The Library on `chip`: the Library tab on that chip, or its tab in the
  /// sidebar.
  func openLibrary(_ chip: LibraryChip) {
    if isRegular {
      show(.section(chip))
    } else {
      libraryChip = chip
      show(.library)
    }
  }

  /// Settings as a sheet in a regular width window, else pushed. Decided as
  /// it opens: an open Settings stays as it is when the window changes.
  func openSettings() {
    // One presentation at a time: the sheet cannot open over the cover, and
    // pushed Settings would sit under it.
    guard scene.takeOver() else { return }
    if isRegular {
      scene.isSettingsPresented = true
    } else if paths[shown]?.contains(.settings) != true {
      // Once: Settings may already be on the stack, with Server over it.
      push(.settings)
    }
  }

  private var settingsSheet: some View {
    NavigationStack {
      SettingsView(isSheet: true)
        .navigationTitle("Settings")
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { scene.isSettingsPresented = false }
          }
        }
        .containerBackground(palette.background, for: .navigation)
        .navigationDestination(for: Route.self, destination: destination)
    }
    .measuresContentWidth()
    .presentationSizing(.form)
  }

  /// A playlist editor in a sheet of its own size, like Settings'.
  private func editorSheet(_ editing: SceneModel.PlaylistEditing) -> some View {
    PlaylistEditors(editing: editing, opened: openPlaylist)
      .measuresContentWidth()
      .presentationSizing(.form)
  }

  /// A playlist just created: its tab in the sidebar once the list has it,
  /// else pushed onto the tab in front.
  private func openPlaylist(_ playlist: Playlist) {
    if isRegular, playlists.contains(where: { $0.id == playlist.id }) {
      show(.playlist(playlist.id))
    } else {
      push(.playlist(playlist))
    }
  }

  /// Keeps the place when the window crosses between the sidebar and the
  /// tab bar: a Library list is the Library on that chip, and a playlist
  /// the Library's Playlists with the playlist pushed.
  private func adapt(toRegular regular: Bool) {
    if regular {
      guard tab == .library else { return }
      var path = paths[.library] ?? []
      if libraryChip == .playlists, case .playlist(let playlist)? = path.first,
        playlists.contains(where: { $0.id == playlist.id })
      {
        path.removeFirst()
        move(to: .playlist(playlist.id), path: path)
      } else {
        move(to: .section(libraryChip), path: path)
      }
    } else {
      switch tab {
      case .section(let chip):
        libraryChip = chip
        move(to: .library, path: paths[tab] ?? [])
      case .playlist(let id):
        guard let playlist = albums.playlists.first(where: { $0.id == id }) else {
          return openLibrary(.playlists)
        }
        libraryChip = .playlists
        move(to: .library, path: [.playlist(playlist)] + (paths[tab] ?? []))
      default: break
      }
    }
  }

  /// Selects `id` with `path` on its stack, leaving the tab in front empty.
  private func move(to id: TabID, path: [Route]) {
    paths[tab] = nil
    paths[id] = path
    tab = id
  }

  /// A playlist removed from the server takes its tab with it, back to the
  /// list of playlists.
  private func leaveRemovedPlaylist(_ ids: [String]) {
    guard case .playlist(let id) = tab, !ids.contains(id) else { return }
    paths[tab] = nil
    openLibrary(.playlists)
  }

  /// The widgets' links: `ownwave://nowplaying`, `ownwave://album/<id>`, and
  /// `ownwave://`, which only brings the app forward.
  private func open(_ url: URL) {
    guard url.scheme == "ownwave" else { return }
    switch url.host() {
    case "nowplaying":
      if app.player.nowPlaying != nil { scene.showNowPlaying() }
    case "album":
      let id = url.lastPathComponent
      Task {
        let listed: [Album] = await albums.loadedOrCached(albums.albums, .albums)
        guard
          let album = albums.recentAlbums.first(where: { $0.id == id })
            ?? listed.first(where: { $0.id == id })
        else { return }
        // A draft opened while the albums were read stays.
        guard scene.takeOver() else { return }
        tab = .home
        paths[.home, default: []].append(.album(album))
      }
    default: break
    }
  }

  /// The tour's step shown over the tabs; open Now Playing shows its own.
  private var tourStep: TourStep? {
    guard let step = scene.tour, !(step.isOnNowPlaying && scene.isNowPlayingPresented) else {
      return nil
    }
    return step
  }

  /// The tour starts once, shortly after the tabs first show, in one window.
  private func startTourOnce() async {
    var step = tourSeen ? nil : TourStep.play
    #if DEBUG
      step = await debugTourStep() ?? step
    #endif
    guard let step, scene.tour == nil else { return }
    // The tabs went away meanwhile (a logout): no tour over the login.
    do { try await Task.sleep(for: .seconds(0.7)) } catch { return }
    scene.startTour(at: step)
  }

  /// Takes the tour to its step's screen; its end returns to Home.
  private func follow(_ step: TourStep?) {
    // A logout ends the tour without it counting as seen.
    if step == nil, app.auth.isLoggedIn { tourSeen = true }
    switch step {
    case .rate?, .why?, .peek?:
      // With nothing queued Now Playing closes itself, and the card stays
      // on the tabs.
      if app.player.nowPlaying != nil { scene.showNowPlaying() }
    case .play?, nil: if scene.takeOver() { show(.home) }
    case .taste?: if scene.takeOver() { show(.taste) }
    case .send?: if scene.takeOver() { show(.home, .watch) }
    }
  }

  /// Selects the tab `id` with only `routes` on its stack.
  private func show(_ id: TabID, _ routes: Route...) {
    select(id)
    paths[id] = routes
  }

  /// iOS 27 draws a search role tab inside the bar; the prominent role keeps
  /// the design's round button beside it, and SearchView brings its own field.
  private static var searchRole: TabRole {
    if #available(iOS 27, *) { .prominent } else { .search }
  }

  private func stack(_ id: TabID, @ViewBuilder _ root: () -> some View) -> some View {
    NavigationStack(
      path: Binding {
        paths[id] ?? []
      } set: {
        paths[id] = $0
      }
    ) {
      root()
        .containerBackground(palette.background, for: .navigation)
        .navigationDestination(for: Route.self, destination: destination)
    }
    // Over the column, clear of whatever bars the shell has at its bottom:
    // the stack's safe area ends above them.
    .toastOverlay(scene.toast, bottom: 35)
    .measuresContentWidth()
  }

  private func destination(_ route: Route) -> some View {
    Group {
      switch route {
      case .album(let album): AlbumView(album: album)
      case .artist(let artist): ArtistView(artist: artist)
      case .topSongs(let artist): TopSongsView(artist: artist)
      case .playlist(let playlist): PlaylistView(playlist: playlist)
      case .settings: SettingsView()
      case .watch: WatchView()
      case .recent: RecentlyPlayedView()
      case .server(let version, let username):
        ServerView(username: username, version: version)
      case .watchAlbums: WatchAlbumsView()
      }
    }
    .containerBackground(palette.background, for: .navigation)
  }
}

/// The server and the user at the sidebar's foot; opens Settings.
private struct SidebarServerCard: View {
  @Environment(\.openSettings) private var openSettings
  @Environment(\.palette) private var palette
  @State private var username = ""

  var body: some View {
    Button {
      openSettings()
    } label: {
      // The version is left out: Settings asks the server for it.
      ServerCard(version: nil, username: username, isCompact: true) {
        Image(systemName: "gearshape").foregroundStyle(palette.secondary)
      }
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens Settings")
    .onAppear { username = ServerAccount.username }
  }
}
