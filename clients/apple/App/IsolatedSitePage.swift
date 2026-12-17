import ParkCore
import SwiftUI
import WebKit

#if os(iOS)
  typealias PlatformWebView = UIViewRepresentable
#else
  typealias PlatformWebView = NSViewRepresentable
#endif

@MainActor struct IsolatedSitePage: PlatformWebView {
  let policy: SitePagePolicy
  var originalSite: String? = nil
  var verification: VerificationWindow? = nil
  var controls: GamePageControls? = nil
  var suspended = false
  @Binding var ready: Bool
  @Binding var failed: Bool
  func makeCoordinator() -> Delegate {
    Delegate(policy: policy, originalSite: originalSite, controls: controls, verification: verification) { loaded, error in
      ready = loaded
      failed = error
    }
  }
  #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { context.coordinator.open() }
    func updateUIView(_ view: WKWebView, context: Context) {
      context.coordinator.setSuspended(suspended, view)
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Delegate) {
      coordinator.close(view)
    }
  #else
    func makeNSView(context: Context) -> WKWebView { context.coordinator.open() }
    func updateNSView(_ view: WKWebView, context: Context) {
      context.coordinator.setSuspended(suspended, view)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Delegate) {
      coordinator.close(view)
    }
  #endif

  @MainActor final class Delegate: NSObject, WKNavigationDelegate {
    let policy: SitePagePolicy
    let originalSite: String?
    let controls: GamePageControls?
    let verification: VerificationWindow?
    let state: (Bool, Bool) -> Void
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    private var active = true
    private var suspended = false
    private var videoReadiness: Task<Void, Never>?
    private var videoNavigation: WKNavigation?
    func setSuspended(_ value: Bool, _ view: WKWebView) {
      guard active, value != suspended else { return }
      suspended = value
      if value { controls?.releaseKeys() }
      view.setAllMediaPlaybackSuspended(value, completionHandler: nil)
    }
    init(policy: SitePagePolicy, originalSite: String?, controls: GamePageControls?, verification: VerificationWindow?, state: @escaping (Bool, Bool) -> Void)
    {
      self.verification = verification
      self.originalSite = originalSite
      self.policy = policy
      self.controls = controls
      self.state = state
    }
    func open() -> WKWebView {
      let config = WKWebViewConfiguration()
      if case .game(let game) = policy, #available(iOS 17, macOS 14, *),
        let id = game.websiteDataIdentifier
      {
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
      } else if case .confirmation = policy, let originalSite {
        // 关联到站点的原站窗口共用同一分区。临时验证和无痕窗口不传入站点标识。
        config.websiteDataStore = SiteBrowserCookies.store(for: originalSite)
      } else {
        config.websiteDataStore = .nonPersistent()
      }
      #if os(iOS)
        config.allowsInlineMediaPlayback = true
      #endif
      config.preferences.javaScriptCanOpenWindowsAutomatically = false
      config.mediaTypesRequiringUserActionForPlayback = .all
      let view = WKWebView(frame: .zero, configuration: config)
      view.navigationDelegate = self
      Task { await prepare(view) }
      return view
    }
    private func prepare(_ view: WKWebView) async {
      guard active else { return }
      guard let url = policy.url, policy.permits(url) else {
        state(false, true)
        return
      }
      if case .game(let game) = policy {
        guard #available(iOS 17, macOS 14, *), let id = game.websiteDataIdentifier,
          view.configuration.websiteDataStore.identifier == id
        else {
          state(false, true)
          return
        }
      }
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: directory) else {
          throw SiteReadError.malformed
        }
        let json = try policy.resourceRules()
        let compiled: WKContentRuleList = try await withCheckedThrowingContinuation { result in
          store.compileContentRuleList(forIdentifier: "resources", encodedContentRuleList: json) {
            list, error in
            if let list {
              result.resume(returning: list)
            } else {
              result.resume(throwing: error ?? SiteReadError.malformed)
            }
          }
        }
        guard active else { return }
        view.configuration.userContentController.add(compiled)
        let request = try await verification?.prepare(view, url: url) ?? URLRequest(url: url)
        guard active else { return }
        view.load(request)
      } catch { if active { state(false, true) } }
    }
    func close(_ view: WKWebView) {
      active = false
      videoReadiness?.cancel()
      verification?.close()
      controls?.detach(view)
      view.navigationDelegate = nil
      view.stopLoading()
      view.pauseAllMediaPlayback(completionHandler: nil)
      view.configuration.userContentController.removeAllContentRuleLists()
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
    func webView(
      _ view: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      guard let frame = action.targetFrame, !action.shouldPerformDownload else {
        decisionHandler(.cancel)
        return
      }
      decisionHandler(
        policy.permits(action.request.url, subframe: !frame.isMainFrame) ? .allow : .cancel)
    }
    func webView(
      _ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
      decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
      if !response.isForMainFrame, response.response.url?.absoluteString == "about:blank",
        policy.permits(response.response.url, subframe: true)
      {
        decisionHandler(.allow)
        return
      }
      let bad =
        (response.response as? HTTPURLResponse).map { !(200..<400).contains($0.statusCode) } ?? true
      let permit =
        policy.permits(response.response.url, subframe: !response.isForMainFrame)
        && (!bad || verification != nil && (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "cf-mitigated") == "challenge")
        && response.canShowMIMEType
      if !permit && response.isForMainFrame { state(false, true) }
      decisionHandler(permit ? .allow : .cancel)
    }
    func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
      if case .video = policy { videoNavigation = navigation }
      videoReadiness?.cancel()
      controls?.detach(view)
      state(false, false)
    }
    func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
      guard active, case .video = policy, navigation === videoNavigation, policy.permits(view.url) else { return }
      // A page can have usable controls long before its last subresource finishes.
      // Only enable interaction. Playback still requires a user gesture.
      videoReadiness?.cancel()
      videoReadiness = Task { [weak self, weak view] in
        for _ in 0..<90 {
          do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
          guard let self, self.active, let view, view.isLoading, self.policy.permits(view.url) else { return }
          let ready = try? await view.callAsyncJavaScript("""
            return Array.from(document.querySelectorAll('video')).some(v =>
              (document.readyState !== 'loading' || v.readyState >= 1) && !v.error &&
              v.clientWidth >= 120 && v.clientHeight >= 68 && v.getClientRects().length > 0);
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
          guard !Task.isCancelled, self.active, self.policy.permits(view.url) else { return }
          if ready as? Bool == true {
            self.state(true, false)
            return
          }
        }
      }
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
      if case .video = policy, !active || navigation !== videoNavigation { return }
      videoReadiness?.cancel()
      if active && policy.permits(view.url) { controls?.attach(view) }
      state(policy.permits(view.url), !policy.permits(view.url))
    }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      if case .video = policy, !active || navigation !== videoNavigation { return }
      videoReadiness?.cancel()
      state(false, true)
    }
    func webView(
      _ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      if case .video = policy, !active || navigation !== videoNavigation { return }
      videoReadiness?.cancel()
      state(false, true)
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
      videoReadiness?.cancel()
      controls?.detach(view)
      state(false, true)
    }
  }
}
