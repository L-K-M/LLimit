import Foundation
import WebKit
import QuotaCore

/// A sign-in attempt owns its WebKit session. Only the console authentication cookie can
/// be linked to an account, after MiniMax verifies the selected group and its usage.
@MainActor
final class MiniMaxLoginSession: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
  let id = UUID()
  let accountID: String
  let webView: WKWebView
  @Published private(set) var groups: [MiniMaxCacheSession.Group] = []
  @Published var selectedGroupID = ""
  @Published private(set) var isBusy = false
  @Published private(set) var message = "Sign in to MiniMax, then choose Load Groups."
  private let previousGroupID: String?
  private let client: any HTTPClient
  private let save: @MainActor (UUID, String, String, Date?) throws -> Void
  private var task: Task<Void, Never>?
  private var cancelled = false

  nonisolated static let console = URL(string: "https://platform.minimax.io/console/usage")!

  init(accountID: String, previousGroupID: String?, startURL: URL = MiniMaxLoginSession.console,
       client: any HTTPClient = URLSessionHTTPClient(),
       save: @escaping @MainActor (UUID, String, String, Date?) throws -> Void) {
    self.accountID = accountID
    self.previousGroupID = previousGroupID
    self.client = client
    self.save = save
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    webView = WKWebView(frame: .zero, configuration: config)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    if Self.allows(startURL) { webView.load(URLRequest(url: startURL)) }
  }

  func loadGroups() {
    guard !cancelled, !isBusy else { return }
    groups = []
    selectedGroupID = ""
    start(message: "Checking the groups available to this login…") {
      let cookie = try await self.consoleCookie()
      let groups = try await MiniMaxCacheSession.groups(token: cookie.value, httpClient: self.client)
      try Task.checkCancellation()
      guard !groups.isEmpty else { throw Self.signInRequired }
      self.groups = groups
      if let previous = self.previousGroupID, groups.contains(where: { $0.id == previous }) {
        self.selectedGroupID = previous
      } else if groups.count == 1 {
        self.selectedGroupID = groups[0].id
      }
      self.message = "Choose the group that owns this LLimit account’s M Plan key."
    }
  }

  func connect() {
    guard !cancelled, !isBusy, groups.contains(where: { $0.id == selectedGroupID }) else { return }
    let group = selectedGroupID
    start(message: "Verifying usage for the selected group…") {
      // Capture the current cookie again in case the user switched logins in the browser.
      let cookie = try await self.consoleCookie()
      try await MiniMaxCacheSession.verify(token: cookie.value, groupID: group, httpClient: self.client)
      try Task.checkCancellation()
      guard cookie.expiresDate.map({ $0 > Date() }) ?? true else { throw Self.signInRequired }
      try self.save(self.id, cookie.value, group, cookie.expiresDate)
    }
  }

  func cancel() {
    cancelled = true
    task?.cancel()
    task = nil
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
  }

  private func start(message: String, operation: @escaping @MainActor () async throws -> Void) {
    self.message = message
    isBusy = true
    task = Task {
      defer { isBusy = false; task = nil }
      do { try await operation() }
      catch is CancellationError { }
      catch let error as ProviderClientError { self.message = error.message }
      catch { self.message = "Could not connect MiniMax. Check your sign-in and try again." }
    }
  }

  private func consoleCookie() async throws -> HTTPCookie {
    guard let url = webView.url, Self.allows(url), url.host == Self.console.host else {
      throw Self.signInRequired
    }
    let store = webView.configuration.websiteDataStore.httpCookieStore
    let cookies = await withCheckedContinuation { completion in
      store.getAllCookies { completion.resume(returning: $0) }
    }
    try Task.checkCancellation()
    return try Self.sessionCookie(in: cookies, now: Date())
  }

  static func sessionCookie(in cookies: [HTTPCookie], now: Date) throws -> HTTPCookie {
    let candidates = cookies.filter {
      $0.name == "_token"
        && $0.domain.lowercased() == "platform.minimax.io" && $0.path == "/"
        && $0.isSecure && $0.isHTTPOnly
        && ($0.expiresDate.map { $0 > now } ?? true)
        && MiniMaxCacheSession.isValidToken($0.value)
    }
    guard Set(candidates.map(\.value)).count == 1,
          let cookie = candidates.min(by: {
            ($0.expiresDate ?? .distantFuture) < ($1.expiresDate ?? .distantFuture)
          }) else { throw signInRequired }
    return cookie
  }

  private static var signInRequired: ProviderClientError {
    ProviderClientError(kind: .auth, message: "Finish signing in and return to the MiniMax API Platform, then load your groups.")
  }

  static func allows(_ url: URL) -> Bool {
    if url.absoluteString == "about:blank" { return true }
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
          let host = url.host?.lowercased() else { return false }
    return ["platform.minimax.io", "www.minimax.io", "account.minimax.io", "accounts.google.com",
            "appleid.apple.com", "github.com"].contains(host)
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let url = action.request.url else { return .cancel }
    if Self.allows(url) { return .allow }
    if action.targetFrame?.isMainFrame == false {
      if url.absoluteString == "about:srcdoc" { return .allow }
      if url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
         let host = url.host, ["challenges.cloudflare.com", "www.google.com", "www.recaptcha.net"].contains(host) {
        return .allow
      }
    }
    return .cancel
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = navigationAction.request.url, Self.allows(url) { webView.load(navigationAction.request) }
    return nil
  }
}
