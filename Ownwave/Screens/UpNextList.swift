//
//  UpNextList.swift
//  Ownwave
//

import CoreData
import SwiftUI
import UIKit

/// The song playing and the songs after it in play order, with drag handles
/// to reorder them, a swipe to remove one with Undo and the item menu on a
/// long press. SwiftUI's List shows reorder handles only in edit mode, where
/// swipe actions are off, so this is a UIKit list of SwiftUI rows. The
/// playing song scrolls with the rows.
struct UpNextList: View {
  enum Mode: Equatable {
    /// Now Playing's second page, under a header that returns to the player,
    /// with the rows on a platter. It goes back to its top while the player
    /// shows.
    case page(isShown: Bool)
    /// A glass panel beside or under the player, which brings its own header;
    /// the song playing sits on `backdrop`.
    case panel(backdrop: Color)

    var isPanel: Bool {
      if case .panel = self { true } else { false }
    }
  }

  let tint: Color
  let mode: Mode
  /// What the list keeps clear at its edges.
  let insets: EdgeInsets
  /// Back to the player: the page's chevron, a tap on the song playing, and
  /// a pull down at the top. Nil where the player shows beside the list.
  let close: (() -> Void)?

  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var pins: PinStore
  @Environment(\.palette) private var palette
  @Environment(\.colorScheme) private var scheme
  @Environment(\.openRoute) private var openRoute

  var body: some View {
    QueueCollection(
      upNext: Array(player.upNext), tint: tint, mode: mode,
      palette: palette, scheme: scheme, insets: insets, app: app, scene: scene, pins: pins,
      openRoute: openRoute, player: player, close: close
    )
    #if DEBUG
      .task { await Self.runDebugAction(app: app, scene: scene, openRoute: openRoute) }
    #endif
  }
}

/// The collection view behind `UpNextList`. Its rows are keyed by the queue
/// entries' object ids, so a snapshot is applied only when the order changes.
private struct QueueCollection: UIViewRepresentable {
  let upNext: [QueueEntity]
  let tint: Color
  let mode: UpNextList.Mode
  let palette: Palette
  let scheme: ColorScheme
  let insets: EdgeInsets
  // The item menu on a row needs these: a hosted row gets nothing from the
  // list's environment.
  let app: AppModel
  let scene: SceneModel
  let pins: PinStore
  let openRoute: EnvironmentAction<Route>
  let player: PlayerViewModel
  let close: (() -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> UICollectionView { context.coordinator.makeView() }

  func updateUIView(_ view: UICollectionView, context: Context) {
    context.coordinator.update(self)
  }

  @MainActor
  final class Coordinator: NSObject, UICollectionViewDelegate {
    private enum Section: Int { case top, songs }

    private enum Item: Hashable {
      /// The header, the playing song and the count.
      case top
      case song(NSManagedObjectID)
    }

    private var list: QueueCollection
    private var entries: [NSManagedObjectID: QueueEntity] = [:]
    private weak var collectionView: UICollectionView?
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>?

    init(_ list: QueueCollection) { self.list = list }

    func makeView() -> UICollectionView {
      let view = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
      view.backgroundColor = .clear
      view.contentInsetAdjustmentBehavior = .never
      view.alwaysBounceVertical = true
      view.showsVerticalScrollIndicator = false
      view.delegate = self
      collectionView = view
      dataSource = makeDataSource(view)
      update(list, animated: false)
      return view
    }

    func update(_ new: QueueCollection, animated: Bool = true) {
      let old = list
      list = new
      guard let view = collectionView, let dataSource else { return }
      let inset = UIEdgeInsets(top: new.insets.top, left: 0, bottom: new.insets.bottom, right: 0)
      if view.contentInset != inset { view.contentInset = inset }
      if old.mode == .page(isShown: true), new.mode == .page(isShown: false) {
        view.setContentOffset(CGPoint(x: 0, y: -inset.top), animated: false)
      }
      if old.scheme != new.scheme || old.insets != new.insets {
        view.setCollectionViewLayout(makeLayout(), animated: false)
      }
      applyQueue(animated: animated)
      if old.scheme != new.scheme || old.tint != new.tint {
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
      }
    }

    /// Shows the queue's order, unless the list shows it already.
    private func applyQueue(animated: Bool) {
      guard let dataSource else { return }
      let songs = list.upNext.map { Item.song($0.objectID) }
      let shown = dataSource.snapshot()
      if shown.sectionIdentifiers == [.top, .songs],
        shown.itemIdentifiers(inSection: .songs) == songs
      {
        return
      }
      entries = Dictionary(list.upNext.map { ($0.objectID, $0) }) { first, _ in first }
      var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
      snapshot.appendSections([.top, .songs])
      snapshot.appendItems([.top], toSection: .top)
      snapshot.appendItems(songs, toSection: .songs)
      dataSource.apply(snapshot, animatingDifferences: animated)
    }

    // MARK: Layout and cells

    private func makeLayout() -> UICollectionViewCompositionalLayout {
      UICollectionViewCompositionalLayout { [weak self] index, environment in
        let isSongs = index == Section.songs.rawValue
        var config = UICollectionLayoutListConfiguration(
          appearance: isSongs ? .insetGrouped : .plain)
        config.backgroundColor = .clear
        config.showsSeparators = isSongs
        if isSongs, let self {
          config.separatorConfiguration.color = UIColor(list.palette.hairline)
          // Under the titles, past the cover.
          config.separatorConfiguration.bottomSeparatorInsets = NSDirectionalEdgeInsets(
            top: 0, leading: UpNextRow.textInset, bottom: 0, trailing: 0)
          config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            self?.swipeActions(at: indexPath)
          }
        }
        let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
        section.contentInsetsReference = .none
        if let self {
          section.contentInsets = NSDirectionalEdgeInsets(
            top: 0, leading: list.insets.leading, bottom: 0, trailing: list.insets.trailing)
        }
        return section
      }
    }

    private func makeDataSource(_ view: UICollectionView)
      -> UICollectionViewDiffableDataSource<Section, Item>
    {
      let top = UICollectionView.CellRegistration<UICollectionViewListCell, Item> {
        [weak self] cell, _, _ in
        guard let self else { return }
        cell.contentConfiguration = UIHostingConfiguration {
          UpNextHeader(
            tint: self.list.tint, mode: self.list.mode, close: self.list.close,
            clear: { [weak self] in
              guard let list = self?.list else { return }
              list.scene.clearUpNext(of: list.player)
            }
          )
          .environmentObject(self.list.player)
          .environment(\.palette, self.list.palette)
        }
        .margins(.all, 0)
        cell.backgroundConfiguration = .clear()
      }
      let song = UICollectionView.CellRegistration<UICollectionViewListCell, NSManagedObjectID> {
        [weak self] cell, _, id in
        guard let self, let entry = entries[id] else { return }
        let list = list
        let palette = list.palette
        let isPanel = list.mode.isPanel
        cell.contentConfiguration = UIHostingConfiguration {
          UpNextRow(entry: entry, remove: { [weak self] in _ = self?.remove(id) })
            // The menu acts on the row it was opened on, wherever the queue
            // moved it meanwhile.
            .itemMenu(.queued(entry))
            .environment(\.palette, palette)
            .environmentObject(list.app)
            .environmentObject(list.scene)
            .environmentObject(list.pins)
            .environment(\.openRoute, list.openRoute)
        }
        .margins(.horizontal, UpNextRow.margin)
        .margins(.vertical, 10)
        cell.accessories = [
          .reorder(
            displayed: .always,
            options: .init(tintColor: UIColor(palette.secondary), showsVerticalSeparator: false))
        ]
        cell.configurationUpdateHandler = { cell, state in
          var background = UIBackgroundConfiguration.listCell()
          let isPressed = state.isHighlighted || state.isSelected
          // On a panel the rows sit on its glass.
          background.backgroundColor = UIColor(
            isPanel
              ? (isPressed ? palette.hairline : .clear)
              : (isPressed ? palette.surface2 : palette.surface))
          cell.backgroundConfiguration = background
        }
      }
      let dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: view) {
        view, indexPath, item in
        switch item {
        case .top: view.dequeueConfiguredReusableCell(using: top, for: indexPath, item: item)
        case .song(let id):
          view.dequeueConfiguredReusableCell(using: song, for: indexPath, item: id)
        }
      }
      dataSource.reorderingHandlers.canReorderItem = { item in item != .top }
      dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
        self?.didReorder(transaction)
      }
      return dataSource
    }

    // MARK: Actions

    /// The entry's index in the play order.
    private func index(of id: NSManagedObjectID) -> Int? {
      list.player.queue.firstIndex { $0.objectID == id }
    }

    private func remove(_ id: NSManagedObjectID) -> Bool {
      let player = list.player
      guard let index = index(of: id), let removed = player.removeFromQueue(at: index) else {
        return false
      }
      list.scene.showUndo(of: [removed], in: player, "Removed from Up Next")
      return true
    }

    private func swipeActions(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
      guard case .song(let id) = dataSource?.itemIdentifier(for: indexPath) else { return nil }
      let action = UIContextualAction(style: .destructive, title: "Remove") {
        [weak self] _, _, done in
        done(self?.remove(id) ?? false)
      }
      action.image = UIImage(systemName: "minus.circle.fill")
      action.backgroundColor = UIColor(Color.destructive)
      return UISwipeActionsConfiguration(actions: [action])
    }

    /// Hands a drag to the queue, both positions in play order; a refused
    /// move, or one made on rows the queue moved past meanwhile (the song
    /// ended mid-drag), puts the rows back in the queue's order.
    private func didReorder(_ transaction: NSDiffableDataSourceTransaction<Section, Item>) {
      let player = list.player
      let shown = transaction.initialSnapshot.itemIdentifiers(inSection: .songs)
      let upcoming = player.upNext.map { Item.song($0.objectID) }
      guard shown == upcoming,
        let changes = transaction.sectionTransactions.first(where: {
          $0.sectionIdentifier == .songs
        })?
        .difference
      else { return applyQueue(animated: true) }
      var from: Int?
      var to: Int?
      for change in changes {
        switch change {
        case .remove(let offset, _, _): from = offset
        case .insert(let offset, _, _): to = offset
        }
      }
      let start = player.upNext.startIndex
      if let from, let to, player.moveInQueue(from: start + from, to: start + to) { return }
      applyQueue(animated: true)
    }

    // MARK: UICollectionViewDelegate

    func collectionView(_ view: UICollectionView, shouldHighlightItemAt indexPath: IndexPath)
      -> Bool
    {
      indexPath.section == Section.songs.rawValue
    }

    func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
      view.deselectItem(at: indexPath, animated: true)
      guard case .song(let id) = dataSource?.itemIdentifier(for: indexPath),
        let index = index(of: id)
      else { return }
      list.player.playFromQueue(idx: index)
    }

    /// Rows move among the songs only, never above them.
    func collectionView(
      _ view: UICollectionView,
      targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
      atCurrentIndexPath current: IndexPath, toProposedIndexPath proposed: IndexPath
    ) -> IndexPath {
      proposed.section == Section.songs.rawValue
        ? proposed : IndexPath(item: 0, section: Section.songs.rawValue)
    }

    func scrollViewWillEndDragging(
      _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
      targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
      if let close = list.close,
        scrollView.contentOffset.y + scrollView.contentInset.top < -NowPlayingView.threshold
      {
        close()
      }
    }
  }
}

/// The list's top: the page's header, the song playing, how many follow
/// and Clear.
private struct UpNextHeader: View {
  let tint: Color
  let mode: UpNextList.Mode
  let close: (() -> Void)?
  let clear: () -> Void

  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette

  private var count: Int { max(player.queue.count - player.activeQueueIdx - 1, 0) }

  private var meta: String {
    player.isSmartMix ? player.upNextSource : counted(player.queue.count, "song")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if case .page = mode, let close {
        HStack(spacing: 12) {
          GlassCircle(systemImage: "chevron.down", action: close)
          Text("Up Next").font(.sectionTitle).frame(maxWidth: .infinity, alignment: .leading)
          Text(meta).font(.meta).foregroundStyle(palette.secondary)
        }
      }
      if let song = player.nowPlaying { current(song).padding(.top, mode.isPanel ? 0 : 16) }
      if count > 0 {
        HStack(alignment: .firstTextBaseline) {
          Text("Next · \(counted(count, "song"))").foregroundStyle(palette.secondary)
          Spacer(minLength: 8)
          Button(action: clear) {
            // The small text alone is too small a target.
            Text("Clear").contentShape(Rectangle().inset(by: -10))
          }
          .buttonStyle(.plain)
          .foregroundStyle(tint)
          .accessibilityLabel("Clear Up Next")
        }
        .font(.counter)
        .tracking(0.12 * 11)
        .textCase(.uppercase)
        .padding(.horizontal, 4)
        .padding(.top, 22)
        .padding(.bottom, 8)
      } else {
        EndOfQueue().padding(.top, 38)
      }
    }
  }

  /// The song playing on glass; a panel is glass already, so there it sits
  /// on its cover's shade.
  @ViewBuilder private func current(_ song: QueueEntity) -> some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    switch mode {
    case .page: card(song).glassEffect(.regular, in: shape)
    case .panel(let backdrop): card(song).background(backdrop, in: shape)
    }
  }

  private func card(_ song: QueueEntity) -> some View {
    HStack(spacing: 12) {
      CoverArt(albumId: player.nowPlayingAlbumId, url: player.coverArt, radius: 8)
        .frame(width: 52, height: 52)
      VStack(alignment: .leading, spacing: 1) {
        Text(song.title)
          .font(.rowTitle.weight(.bold))
          .foregroundStyle(tint)
        Text(song.artist)
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
        ProgressLine(clock: player.clock, tint: tint).padding(.top, 6)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: player.togglePlayback) {
        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
          .font(.system(size: 20))
          .foregroundStyle(palette.text)
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
    }
    .padding(.vertical, 10)
    .padding(.leading, 10)
    .padding(.trailing, 8)
    .contentShape(Rectangle())
    .onTapGesture { close?() }
  }
}

/// What the queue's end says, in the list and on the panel under the player.
struct EndOfQueue: View {
  @Environment(\.palette) private var palette

  private var text: String {
    UserDefaultsManager.keepPlaying
      ? "Nothing up next. Keep Playing will continue with a Smart Mix."
      : "Nothing up next."
  }

  var body: some View {
    Text(text)
      .font(.rowSubtitle)
      .foregroundStyle(palette.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
  }
}

/// A song in Up Next: cover, title, and the artist with the mix's short
/// reason. The panel under the player shows the first few without the
/// list's actions.
struct UpNextRow: View {
  let entry: QueueEntity
  var remove: (() -> Void)?

  /// Where the titles start: the row's margin, the cover and the gap.
  static let textInset: CGFloat = margin + coverSize + 12
  /// The row's leading margin in the list.
  static let margin: CGFloat = 12
  private static let coverSize: CGFloat = 44

  @ObservedObject private var mixes = RecommendationLog.shared
  @Environment(\.palette) private var palette

  var body: some View {
    HStack(spacing: 12) {
      CoverArt(albumId: entry.albumId ?? "", radius: 7)
        .frame(width: Self.coverSize, height: Self.coverSize)
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.title).font(.rowTitle.weight(.semibold))
        HStack(spacing: 4) {
          Text(entry.artist).layoutPriority(1)
          if let why = mixes.shownReason(for: entry) {
            Text("·").opacity(0.5)
            ReasonLabel(reason: why)
          }
        }
        .font(.meta)
        .foregroundStyle(palette.secondary)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityActions {
      if let remove { Button("Remove", action: remove) }
    }
  }
}

extension SceneModel {
  /// Up Next's Clear, with the toast to take it back.
  func clearUpNext(of player: PlayerViewModel) {
    showUndo(of: player.clearUpNext(), in: player, "Cleared Up Next")
  }

  /// The toast for rows taken out of Up Next, whose Undo puts them back
  /// where they were; none when nothing was taken out.
  func showUndo(of removed: [RemovedQueueEntry], in player: PlayerViewModel, _ text: String) {
    guard !removed.isEmpty else { return }
    show(text) { player.undoRemove(removed) }
  }
}
