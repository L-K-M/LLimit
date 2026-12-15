import Foundation
import WebKit
import QuotaCore

/// Each connection owns a temporary browser. Only scoped authentication cookies
/// leave it for verification before the caller saves a balance connection.
@MainActor
final class BalanceLoginSession: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
  enum Service {
    case longcat, lumo

    init?(_ provider: QuotaProvider) {
      switch provider {
      case .longcat: self = .longcat
      case .lumo: self = .lumo
      default: return nil
      }
    }

    var provider: QuotaProvider { self == .lumo ? .lumo : .longcat }
    var startURL: URL { self == .lumo ? LumoSignInPolicy.startURL : LongcatSignInPolicy.startURL }

    func allows(_ url: URL, subframe: Bool = false) -> Bool {
      switch self {
      case .lumo: return LumoSignInPolicy.allowsNavigation(to: url, subframe: subframe)
      case .longcat:
        return subframe ? LongcatSignInPolicy.allowsSubframeNavigation(to: url) : LongcatSignInPolicy.allowsNavigation(to: url)
      }
    }

    func capture(_ cookies: [HTTPCookie]) throws -> Login {
      switch self {
      case .longcat: return .longcat(try LongcatBrowserSession(cookies: cookies))
      case .lumo: return .lumo(try LumoSession(cookies: cookies))
      }
    }
  }

  enum Login {
    case longcat(LongcatBrowserSession)
    case lumo(LumoSession)
  }

  let service: Service
  let id = UUID()
  let accountID: String
  let webView: WKWebView
  @Published private(set) var isConnecting = false
  @Published private(set) var message: String
  private var connection: Task<Void, Never>?
  private var cancelled = false
  private let onConnect: @MainActor (UUID, Login) async throws -> Void

  init(accountID: String, service: Service, startURL: URL? = nil,
       onConnect: @escaping @MainActor (UUID, Login) async throws -> Void) {
    self.service = service
    message = "Sign in to \(service.provider.displayName), then choose Connect Account."
    let startURL = startURL ?? service.startURL
    self.accountID = accountID
    self.onConnect = onConnect
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    webView = WKWebView(frame: .zero, configuration: configuration)
    super.init()
    webView.navigationDelegate = self
    webView.uiDelegate = self
    if service.allows(startURL) { webView.load(URLRequest(url: startURL)) }
  }

  func connect() {
    guard !cancelled, !isConnecting else { return }
    guard let url = webView.url, service.allows(url),
          url.scheme == "https", url.host == service.startURL.host else {
      message = "Finish signing in and return to \(service.provider.displayName) first."
      return
    }
    isConnecting = true
    message = "Verifying your sign-in and balance…"
    connection = Task { [weak self] in
      guard let self else { return }
      do {
        let cookies = await withCheckedContinuation { continuation in
          self.webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        let session = try service.capture(cookies)
        try await onConnect(id, session)
      } catch is CancellationError {
      } catch let error as ProviderClientError {
        message = error.message
      } catch {
        message = "Could not save this \(service.provider.displayName) login. Check LLimit’s storage permissions and try again."
      }
      isConnecting = false
    }
  }

  func cancel() {
    cancelled = true
    connection?.cancel()
    connection = nil
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard let url = navigationAction.request.url,
          service.allows(url, subframe: navigationAction.targetFrame?.isMainFrame == false) else {
      message = "That link cannot be opened in this sign-in window. Continue with \(service.provider.displayName) sign-in."
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
               for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    guard let url = navigationAction.request.url, service.allows(url) else { return nil }
    webView.load(navigationAction.request)
    return nil
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    guard (error as NSError).code != NSURLErrorCancelled else { return }
    message = "The \(service.provider.displayName) sign-in page could not load. Check your connection and try again."
  }
}
