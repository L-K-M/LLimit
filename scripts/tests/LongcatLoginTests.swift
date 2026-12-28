import AppKit
import Foundation
import WebKit
import QuotaCore

/// Offline integration uses only temporary stores and synthetic credentials.
@main
struct LongcatLoginTests {
  @MainActor static func main() throws {
    _ = NSApplication.shared
    let blank = URL(string: "about:blank")!
    var callbacks = 0
    let first = BalanceLoginSession(accountID: "first", service: .longcat, startURL: blank) { _, _ in callbacks += 1 }
    let second = BalanceLoginSession(accountID: "second", service: .longcat, startURL: blank) { _, _ in callbacks += 1 }
    defer { first.cancel(); second.cancel() }
    let firstStore = first.webView.configuration.websiteDataStore
    let secondStore = second.webView.configuration.websiteDataStore
    precondition(!firstStore.isPersistent && !secondStore.isPersistent)
    precondition(firstStore !== secondStore, "Each account must own a separate temporary browser")
    seed([cookie("platform_session_fixture", "first-session")], in: first)
    loadFixture(in: first)
    var firstCookies: [HTTPCookie]?
    var secondCookies: [HTTPCookie]?
    firstStore.httpCookieStore.getAllCookies { firstCookies = $0 }
    secondStore.httpCookieStore.getAllCookies { secondCookies = $0 }
    wait(until: { firstCookies != nil && secondCookies != nil })
    precondition(firstCookies?.contains(where: { $0.name == "platform_session_fixture" }) == true)
    precondition(secondCookies?.isEmpty == true, "One account cannot inherit another account's login")
    first.cancel()
    first.connect()
    second.connect()
    precondition(callbacks == 0 && !first.isConnecting && !second.isConnecting)
    precondition(second.message.contains("Finish signing in"))

    var connected: (UUID, LongcatBrowserSession)?
    var connectionCallbacks = 0
    let signedIn = BalanceLoginSession(accountID: "signed-in", service: .longcat, startURL: blank) { attemptID, session in
      connectionCallbacks += 1
      guard case .longcat(let browser) = session else { preconditionFailure() }
      connected = (attemptID, browser)
    }
    defer { signedIn.cancel() }
    seed([
      cookie("platform_session_fixture", "owned-session"),
      cookie("uuid", "owned-uuid", secure: false, httpOnly: false),
      cookie("api_session_fixture", "owned-api-session", path: "/api/"),
      cookie("_ga", "excluded-analytics"),
      cookie("_lxsdk_s", "excluded-lingxi-analytics"),
      cookie("visible_cookie", "excluded-script-readable", httpOnly: false),
      cookie("insecure_session", "excluded-insecure", secure: false),
      cookie("scoped_session", "excluded-platform-path", path: "/platform"),
      cookie("subdomain_session", "excluded-subdomain", domain: "api.longcat.ai"),
      cookie("china_cookie", "excluded-china-cookie", domain: ".longcat.chat"),
      cookie("passport_session", "excluded-auth-origin", domain: "passport.meituan.com"),
      cookie("sso_token", "excluded-sso", domain: "passport.mykeeta.com")
    ], in: signedIn)
    loadFixture(in: signedIn)
    signedIn.connect()
    wait(until: { !signedIn.isConnecting })
    precondition(connectionCallbacks == 1 && connected?.0 == signedIn.id)
    let browser = connected!.1
    precondition(browser.cookieHeader.contains("platform_session_fixture=owned-session"))
    precondition(browser.cookieHeader.contains("api_session_fixture=owned-api-session"))
    precondition(browser.cookieHeader.contains("uuid=owned-uuid"))
    precondition(!browser.cookieHeader.contains("excluded"), "Only API-scoped protected authentication and optional UUID context can be saved")
    let encoded = try browser.encoded()
    precondition(!encoded.contains("excluded"))
    let credentials = try browser.credentials(userID: "fixture-user")
    precondition(credentials[CredentialField.longcatUserID] == "fixture-user")
    precondition(credentials[CredentialField.longcatBrowserSession] == encoded)

    // Passport is navigable during sign-in but cannot be adopted as an API Platform login.
    var wrongOriginCallbacks = 0
    let wrongOrigin = BalanceLoginSession(accountID: "wrong-origin", service: .longcat, startURL: blank) { _, _ in
      wrongOriginCallbacks += 1
    }
    defer { wrongOrigin.cancel() }
    seed([cookie("platform_session_fixture", "wrong-origin-session")], in: wrongOrigin)
    let authURL = URL(string: "https://passport.mykeeta.com/pc/login")!
    precondition(LongcatSignInPolicy.allowsNavigation(to: authURL))
    loadFixture(in: wrongOrigin, origin: authURL)
    wrongOrigin.connect()
    precondition(!wrongOrigin.isConnecting && wrongOriginCallbacks == 0)
    precondition(wrongOrigin.message.contains("Finish signing in"))

    // A rendered Platform origin alone is insufficient without protected authentication.
    var missingCookieCallbacks = 0
    let missingCookie = BalanceLoginSession(accountID: "missing-cookie", service: .longcat, startURL: blank) { _, _ in
      missingCookieCallbacks += 1
    }
    defer { missingCookie.cancel() }
    seed([cookie("_ga", "analytics-only"),
          cookie("uuid", "context-only", secure: false, httpOnly: false)], in: missingCookie)
    loadFixture(in: missingCookie)
    missingCookie.connect()
    wait(until: { !missingCookie.isConnecting })
    precondition(missingCookieCallbacks == 0)

    // Cancellation before cookie enumeration finishes cannot invoke verification.
    var cancelledCallbacks = 0
    let cancelled = BalanceLoginSession(accountID: "cancelled", service: .longcat, startURL: blank) { _, _ in
      cancelledCallbacks += 1
    }
    defer { cancelled.cancel() }
    seed([cookie("platform_session_fixture", "cancelled-session")], in: cancelled)
    loadFixture(in: cancelled)
    cancelled.connect()
    cancelled.cancel()
    wait(until: { !cancelled.isConnecting })
    precondition(cancelledCallbacks == 0)
    precondition(cancelled.webView.navigationDelegate == nil && cancelled.webView.uiDelegate == nil)

    // Cancellation while asynchronous verification awaits prevents a subsequent save.
    var asyncCallbacks = 0
    var saved = false
    var finished = false
    let asyncCancelled = BalanceLoginSession(accountID: "async-cancelled", service: .longcat, startURL: blank) { _, _ in
      asyncCallbacks += 1
      defer { finished = true }
      try await Task.sleep(for: .seconds(2))
      try Task.checkCancellation()
      saved = true
    }
    defer { asyncCancelled.cancel() }
    seed([cookie("platform_session_fixture", "async-session")], in: asyncCancelled)
    loadFixture(in: asyncCancelled)
    asyncCancelled.connect()
    wait(until: { asyncCallbacks == 1 })
    asyncCancelled.connect()
    precondition(asyncCallbacks == 1, "Repeated clicks must not create concurrent connection attempts")
    asyncCancelled.cancel()
    wait(until: { finished && !asyncCancelled.isConnecting })
    precondition(asyncCallbacks == 1 && !saved)

    var rejectedCallbacks = 0
    let rejected = BalanceLoginSession(accountID: "rejected", service: .longcat, startURL: blank) { _, _ in
      rejectedCallbacks += 1
      throw ProviderClientError(kind: .auth, message: "Longcat requires a new sign-in.")
    }
    defer { rejected.cancel() }
    seed([cookie("platform_session_fixture", "rejected-session")], in: rejected)
    loadFixture(in: rejected)
    rejected.connect()
    wait(until: { !rejected.isConnecting })
    precondition(rejectedCallbacks == 1 && rejected.message == "Longcat requires a new sign-in.")
    precondition(!rejected.message.contains("rejected-session"))

    var lumoCredentials: [String: String]?
    let lumo = BalanceLoginSession(accountID: "lumo", service: .lumo, startURL: blank) { _, login in
      guard case .lumo(let session) = login else { preconditionFailure() }
      lumoCredentials = session.credentials
    }
    defer { lumo.cancel() }
    let store = lumo.webView.configuration.websiteDataStore
    precondition(!store.isPersistent && store !== firstStore)
    seed([cookie("AUTH-guest", "guest-value", domain: "lumo.proton.me", path: "/api/"),
          cookie("AUTH-fixture", "session-value", domain: "lumo.proton.me", path: "/api/"),
          cookie("REFRESH-fixture", "excluded", domain: "lumo.proton.me"),
          cookie("AUTH-sso", "excluded", domain: "account.proton.me")], in: lumo)
    loadFixture(in: lumo, origin: URL(string: "https://account.proton.me/")!)
    lumo.connect()
    precondition(!lumo.isConnecting && lumoCredentials == nil)
    let lumoURL = URL(string: "https://lumo.proton.me/u/1")!
    lumo.webView.loadHTMLString("""
      <script>
        localStorage.setItem('ps-1', JSON.stringify({UID:'fixture',blob:'excluded'}));
        localStorage.setItem('ps-2', JSON.stringify({UID:'another'}));
      </script>
      """, baseURL: lumoURL)
    wait(until: { lumo.webView.url == lumoURL && !lumo.webView.isLoading })
    lumo.connect()
    wait(until: { !lumo.isConnecting })
    precondition(lumoCredentials == [CredentialField.lumoSessionCookie: "AUTH-fixture=session-value"])

    lumoCredentials = nil
    for path in ["/guest", "/u/2", "/u/3", "/"] {
      loadFixture(in: lumo, origin: URL(string: "https://lumo.proton.me\(path)")!)
      lumo.connect()
      wait(until: { !lumo.isConnecting })
      precondition(lumoCredentials == nil, "Never adopt the wrong session when the active account is unavailable")
      precondition(lumo.message.contains(path == "/u/2" ? "session cookie" : "identify"))
      precondition(!lumo.message.contains("fixture") && !lumo.message.contains("another"))
    }

    let apiURL = URL(string: "https://lumo.proton.me/docs/api")!
    lumo.webView.loadHTMLString("<script>localStorage.removeItem('ps-2')</script>", baseURL: apiURL)
    wait(until: { lumo.webView.url == apiURL && !lumo.webView.isLoading })
    lumo.connect()
    wait(until: { !lumo.isConnecting })
    precondition(lumoCredentials == [CredentialField.lumoSessionCookie: "AUTH-fixture=session-value"])

    print("Longcat and Lumo WebKit isolation, cookie capture, origin, verification, and cancellation checks passed")
  }

  private static func cookie(_ name: String, _ value: String, domain: String = ".longcat.ai",
                             path: String = "/", secure: Bool = true, httpOnly: Bool = true) -> HTTPCookie {
    var properties: [HTTPCookiePropertyKey: Any] = [
      .name: name, .value: value, .domain: domain, .path: path
    ]
    if secure { properties[.secure] = "TRUE" }
    if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
    return HTTPCookie(properties: properties)!
  }

  @MainActor private static func seed(_ cookies: [HTTPCookie], in session: BalanceLoginSession) {
    for cookie in cookies {
      var stored = false
      session.webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { stored = true }
      wait(until: { stored })
    }
  }

  @MainActor private static func loadFixture(in session: BalanceLoginSession,
                                             origin: URL = LongcatSignInPolicy.startURL) {
    session.webView.loadHTMLString("<html><body>Offline token balance fixture</body></html>", baseURL: origin)
    wait(until: { session.webView.url == origin && !session.webView.isLoading })
  }

  @MainActor private static func wait(until complete: () -> Bool) {
    let deadline = Date().addingTimeInterval(15)
    while !complete(), Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    precondition(complete(), "WebKit did not complete the offline operation within 15 seconds")
  }
}
