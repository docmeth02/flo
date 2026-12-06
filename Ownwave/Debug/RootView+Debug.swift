//
//  RootView+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only, on the hook's own window. FLO_DEBUG_COMPACT=1
  // gives an iPad window the compact size class before the tabs show, so they
  // take the iPhone's shell; FLO_DEBUG_SIDEBAR=1 opens the sidebar, which
  // starts closed, once the screen hook has chosen a tab, and
  // FLO_DEBUG_SIDEBAR=action runs the sidebar's first section action as a
  // tap on it would;
  // FLO_DEBUG_SCREEN=widgets|login-error present over the window.
  extension View {
    func debugWindow() -> some View {
      background(DebugWindowProbe(found: DebugWindow.run))
    }

    // FLO_DEBUG_CANVAS=<width>x<height> lays the window out at that size,
    // scaled to fit, so the landscape artboards can be shot on a portrait
    // simulator: iPadOS ignores orientation requests and simctl cannot
    // rotate.
    func debugCanvas() -> some View {
      debugScaled(sizeIn: "FLO_DEBUG_CANVAS") { $0.frame(width: $1.width, height: $1.height) }
    }

    /// While the environment variable `key` holds <width>x<height>: the view
    /// as `layout` lays it out at that size, scaled to fit the room it has.
    @ViewBuilder func debugScaled(
      sizeIn key: String, layout: (Self, CGSize) -> some View
    ) -> some View {
      let size = ProcessInfo.processInfo.environment[key]?
        .split(separator: "x").compactMap { Double($0) }
      if let size, size.count == 2 {
        let laidOut = layout(self, CGSize(width: size[0], height: size[1]))
        GeometryReader { proxy in
          let scale = min(proxy.size.width / size[0], proxy.size.height / size[1])
          laidOut
            .scaleEffect(scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
      } else {
        self
      }
    }
  }

  @MainActor private enum DebugWindow {
    static func run(_ window: UIWindow) async {
      let env = ProcessInfo.processInfo.environment
      if env["FLO_DEBUG_COMPACT"] == "1" {
        window.traitOverrides.horizontalSizeClass = .compact
        debugLog("compact hook")
      }
      try? await Task.sleep(for: .seconds(2))
      switch env["FLO_DEBUG_SCREEN"] {
      case "widgets": present(WidgetGallery(), in: window)
      case "login-error": presentLoginError(in: window)
      default: break
      }
      guard let sidebar = env["FLO_DEBUG_SIDEBAR"] else { return }
      // After the screen hook's tab, whose selection closes an overlaid
      // sidebar.
      try? await Task.sleep(for: .seconds(3))
      let tabBar = window.rootViewController.flatMap(tabBarController)
      tabBar?.sidebar.isHidden = false
      debugLog("sidebar hook: \(tabBar == nil ? "no tab bar controller" : "shown")")
      guard sidebar == "action" else { return }
      try? await Task.sleep(for: .seconds(2))
      let action = tabBar?.tabs.lazy.compactMap { ($0 as? UITabGroup)?.sidebarActions.first }.first
      action?.performWithSender(nil, target: nil)
      debugLog("sidebar hook: action \(action?.title ?? "none")")
    }

    private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
      controller as? UITabBarController
        ?? controller.children.lazy.compactMap(tabBarController).first
    }

    /// Covers whatever the window shows.
    private static func present(_ view: some View, in window: UIWindow) {
      guard var top = window.rootViewController else { return }
      while let presented = top.presentedViewController { top = presented }
      let host = UIHostingController(rootView: view)
      host.modalPresentationStyle = .fullScreen
      top.present(host, animated: false)
    }

    /// The sign-in screen as a rejected sign-in leaves it, over the signed-in
    /// app, so the simulator keeps its login.
    private static func presentLoginError(in window: UIWindow) {
      let auth = AuthViewModel()
      auth.serverUrl = "https://music.example.com"
      auth.username = "anna"
      auth.password = "password"
      auth.loginError = .invalidCredentials(message: "")
      let palette =
        window.traitCollection.userInterfaceStyle == .dark ? Palette.dark : Palette.light
      present(
        LoginView()
          .environmentObject(auth)
          .environment(\.palette, palette)
          .tint(palette.accent)
          .foregroundStyle(palette.text),
        in: window)
    }
  }

  /// Hands the window it is in to `found`, once.
  private struct DebugWindowProbe: UIViewRepresentable {
    let found: @MainActor (UIWindow) async -> Void

    func makeUIView(context: Context) -> Probe { Probe(found: found) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
      private var found: (@MainActor (UIWindow) async -> Void)?

      init(found: @escaping @MainActor (UIWindow) async -> Void) {
        self.found = found
        super.init(frame: .zero)
        isUserInteractionEnabled = false
      }

      required init?(coder: NSCoder) { nil }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, let found else { return }
        self.found = nil
        Task { await found(window) }
      }
    }
  }
#endif
