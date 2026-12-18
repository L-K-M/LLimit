import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Only a dashboard AUTH cookie or a copied Lumo Code access grant can read
/// the credit balance. Never accept a general Cookie header or a refresh grant.
public struct LumoSession: Sendable {
  let uid: String
  let token: String
  private let cliClient: String?
  private let expiry: Date?

  public var credentials: [String: String] {
    if let cliClient {
      return [CredentialField.lumoSessionUID: uid, CredentialField.lumoAccessToken: token,
              CredentialField.lumoClientID: cliClient]
    }
    var values = [CredentialField.lumoSessionCookie: "AUTH-\(uid)=\(token)"]
    values[CredentialField.lumoCookieExpiry] = expiry.map { String($0.timeIntervalSince1970) }
    return values
  }

  public init(cookies: [HTTPCookie], activeUID: String? = nil, now: Date = Date()) throws {
    let activeName = activeUID.map { "AUTH-\($0)" }
    let candidates = cookies.filter {
      ["lumo.proton.me", ".lumo.proton.me"].contains($0.domain.lowercased())
        && ["/", "/api", "/api/"].contains($0.path)
        && $0.name.hasPrefix("AUTH-") && $0.isSecure && $0.isHTTPOnly
        && (activeName == nil || $0.name == activeName)
        && ($0.expiresDate.map { $0 > now } ?? true)
    }
    guard candidates.count == 1, let cookie = candidates.first else {
      throw ProviderClientError(kind: .auth,
        message: "Couldn’t match a Lumo session cookie to this account. Open API in Lumo and try Connect Account again.")
    }
    try self.init(uid: String(cookie.name.dropFirst(5)), token: cookie.value, expiry: cookie.expiresDate)
  }

  init(cookie: String) throws {
    try self.init(cookie: cookie, expiry: nil)
  }

  private init(cookie: String, expiry: Date?) throws {
    guard cookie.hasPrefix("AUTH-"), let separator = cookie.firstIndex(of: "=") else { throw Self.invalid }
    try self.init(uid: String(cookie[..<separator].dropFirst(5)),
                  token: String(cookie[cookie.index(after: separator)...]), expiry: expiry)
  }

  init(uid: String, token: String, cliClient: String? = nil, expiry: Date? = nil) throws {
    let alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"
    guard (1...256).contains(uid.utf8.count), uid.utf8.allSatisfy(alphabet.utf8.contains),
          (1...8192).contains(token.utf8.count), token.utf8.allSatisfy((alphabet + ".+/=~").utf8.contains),
          token.first != "=", cliClient.map({ ["linux-lumo-cli", "macos-lumo-cli"].contains($0) }) ?? true
    else { throw Self.invalid }
    self.uid = uid
    self.token = token
    self.cliClient = cliClient
    self.expiry = expiry
  }

  public init(credentials: [String: String], now: Date = Date()) throws {
    let cookie = credentials[CredentialField.lumoSessionCookie] ?? ""
    if let uid = credentials[CredentialField.lumoSessionUID],
       let token = credentials[CredentialField.lumoAccessToken],
       let client = credentials[CredentialField.lumoClientID] {
      guard cookie.isEmpty, credentials[CredentialField.lumoCookieExpiry] == nil else { throw Self.invalid }
      try self.init(uid: uid, token: token, cliClient: client)
      return
    }
    guard credentials[CredentialField.lumoSessionUID] == nil, credentials[CredentialField.lumoAccessToken] == nil,
          credentials[CredentialField.lumoClientID] == nil else { throw Self.invalid }
    var expiry: Date?
    if let raw = credentials[CredentialField.lumoCookieExpiry] {
      guard let seconds = Double(raw), seconds.isFinite, seconds > now.timeIntervalSince1970 else { throw Self.reconnect }
      expiry = Date(timeIntervalSince1970: seconds)
    }
    try self.init(cookie: cookie, expiry: expiry)
  }

  func request(path: String, query: [URLQueryItem] = []) -> URLRequest {
    let url = URL(string: "https://lumo.proton.me/api/")!.appendingPathComponent(path)
    var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
    request.httpMethod = "GET"
    request.httpShouldHandleCookies = false
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/vnd.protonmail.v1+json", forHTTPHeaderField: "Accept")
    request.setValue(uid, forHTTPHeaderField: "x-pm-uid")
    if let cliClient {
      request.setValue("\(cliClient)@0.6.7", forHTTPHeaderField: "x-pm-appversion")
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    } else {
      request.setValue("web-lumo@2.1.2.0", forHTTPHeaderField: "x-pm-appversion")
      request.setValue("AUTH-\(uid)=\(token)", forHTTPHeaderField: "Cookie")
    }
    return request
  }

  static let reconnect = ProviderClientError(kind: .auth,
    message: "Reconnect Lumo or reimport a current Lumo Code login. Use an account that can view the API balance.")
  private static let invalid = ProviderClientError(kind: .notConfigured,
    message: "Connect Lumo, import Lumo Code, or enter only the AUTH-<UID>=<value> cookie from lumo.proton.me.")
}

public enum LumoSignInPolicy {
  public static let startURL = URL(string: "https://lumo.proton.me/docs/api#api-usage")!

  public static func allowsNavigation(to url: URL, subframe: Bool = false) -> Bool {
    if url.absoluteString == "about:blank" || (subframe && url.absoluteString == "about:srcdoc") { return true }
    guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
          let host = url.host?.lowercased() else { return false }
    return ["lumo.proton.me", "account.proton.me"].contains(host)
      || (subframe && ["verify.proton.me", "account-api.proton.me"].contains(host))
  }
}
