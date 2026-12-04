import AppKit
import Foundation
import QuotaCore
import WebKit

/// Offline WebKit check, linked against the app's QuotaCore build.
@main
struct MiniMaxLoginTests {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let now = Date()
    let good = cookie("_token", "example-token", host: "platform.minimax.io", path: "/", expiry: now.addingTimeInterval(3600))
    let analytics = cookie("analytics", "discard", host: ".minimax.io")
    let anonymous = cookie("HERTZ-SESSION", "anonymous-session", host: "platform.minimax.io")
    let sso = cookie("_token", "wrong-origin", host: "account.minimax.io")
    let domain = cookie("_token", "parent-domain", host: ".minimax.io")
    let narrow = cookie("_token", "wrong-scope", host: "platform.minimax.io", path: "/console")
    let expired = cookie("_token", "expired", host: "platform.minimax.io", expiry: now.addingTimeInterval(-60))
    let insecure = cookie("_token", "insecure", host: "platform.minimax.io", secure: false)
    let scriptReadable = cookie("_token", "visible", host: "platform.minimax.io", httpOnly: false)
    let other = cookie("_token", "ambiguous", host: "platform.minimax.io")
    let excluded = [analytics, anonymous, sso, domain, narrow, expired, insecure, scriptReadable]
    let selected = try MiniMaxLoginSession.sessionCookie(in: excluded + [good], now: now)
    precondition(selected.value == good.value && selected.expiresDate == good.expiresDate)
    precondition((try? MiniMaxLoginSession.sessionCookie(in: [good, other], now: now)) == nil)
    precondition((try? MiniMaxLoginSession.sessionCookie(in: excluded, now: now)) == nil)
    precondition(!MiniMaxLoginSession.allows(URL(string: "https://platform.minimax.io.other.test/console/usage")!))
    precondition(!MiniMaxLoginSession.allows(URL(string: "http://platform.minimax.io/console/usage")!))

    let blank = URL(string: "about:blank")!
    var saved = false
    let first = MiniMaxLoginSession(accountID: "first", previousGroupID: nil, startURL: blank, client: FixtureHTTP()) {
      _, token, group, expiry in
      precondition(token == good.value && group == "20" && expiry != nil)
      saved = true
    }
    let second = MiniMaxLoginSession(accountID: "second", previousGroupID: nil, startURL: blank, client: FixtureHTTP()) {
      _, _, _, _ in preconditionFailure("Unexpected callback")
    }
    defer { first.cancel(); second.cancel() }
    let store = first.webView.configuration.websiteDataStore
    precondition(!store.isPersistent && store !== second.webView.configuration.websiteDataStore)
    await store.httpCookieStore.setCookie(good)
    first.webView.loadHTMLString("<html><body>Offline console</body></html>", baseURL: MiniMaxLoginSession.console)
    for _ in 0..<200 where first.webView.url?.host != "platform.minimax.io" || first.webView.isLoading {
      try await Task.sleep(for: .milliseconds(20))
    }
    first.loadGroups()
    for _ in 0..<200 where first.isBusy { try await Task.sleep(for: .milliseconds(20)) }
    precondition(first.groups.map(\.id) == ["10", "20"] && first.selectedGroupID.isEmpty && !saved)
    first.selectedGroupID = "20"
    first.connect()
    for _ in 0..<200 where first.isBusy { try await Task.sleep(for: .milliseconds(20)) }
    precondition(saved)
    let otherCookies = await second.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
    precondition(otherCookies.isEmpty && second.groups.isEmpty)
    print("MiniMax browser isolation, cookie scope, group selection, and verified zero-usage connection passed.")
  }

  static func cookie(_ name: String, _ value: String, host: String, path: String = "/", expiry: Date? = nil,
                     secure: Bool = true, httpOnly: Bool = true) -> HTTPCookie {
    var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: host, .path: path]
    if secure { properties[.secure] = "TRUE" }
    if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
    if let expiry { properties[.expires] = expiry }
    return HTTPCookie(properties: properties)!
  }
}

private struct FixtureHTTP: HTTPClient {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.unsupportedURL) }
  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    precondition(redirects == .refuse && request.url?.host == "platform.minimax.io")
    precondition(request.value(forHTTPHeaderField: "Cookie") == "_token=example-token")
    let body: String
    switch request.url?.path {
    case "/backend/group/list":
      body = #"{"groups":[{"group_id":"10"},{"group_id":"20","group_name":"Example"}],"base_resp":{"status_code":0}}"#
    case "/backend/account/token_plan/usage_overview":
      precondition(request.value(forHTTPHeaderField: "X-Group-Id") == "20")
      body = #"{"language_model_token":0,"cache_hit_percent":null,"base_resp":{"status_code":0}}"#
    default: preconditionFailure("Unexpected resource")
    }
    return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}
