import XCTest
@testable import QuotaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class LumoTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00 UTC
  private let cookie = "AUTH-sessionID=private-token"
  private func account(_ value: String? = nil, id: String = "personal") -> ProviderAccount {
    ProviderAccount(id: id, provider: .lumo, displayName: "Personal", credentials: [CredentialField.lumoSessionCookie: value ?? cookie])
  }

  func testDashboardReadsBalanceAndWeightedAPIInputOnly() async throws {
    let http = LumoHTTP(balance: #"{"Code":1000,"Balance":"4.123456700","AutoTopUp":{"SpendingLimit":100,"Spent":75}}"#,
      history: """
      {"Code":1000,"Days":[
        {"Date":"2025-12-26","Usage":[{"ClientType":"api","InputTokens":5}]},
        {"Date":"2026-01-01","Usage":[
          {"ClientType":"api","InputTokens":1,"CachedInputTokens":2,"OutputTokens":40},
          {"ClientType":"api","InputTokens":1,"CachedInputTokens":1},
          {"ClientType":"frontend","InputTokens":200,"CachedInputTokens":0}
        ]}]}
      """)
    let config = account().runtimeConfiguration()
    let snapshot = await QuotaCoordinator.live(httpClient: http).refresh(configurations: [config], now: now)
    let usage = try XCTUnwrap(snapshot.providers.first)
    XCTAssertEqual(usage.accountID, "personal")
    XCTAssertEqual(usage.title, "Personal")
    XCTAssertEqual(usage.metrics.count, 1)
    let metric = try XCTUnwrap(defaultRingMetrics(for: usage).first)
    XCTAssertEqual(metric.remainingAmount, 4.1234567)
    XCTAssertEqual(metric.usedDisplay, "4.1234567 credits")
    XCTAssertNil(metric.resetAt)
    XCTAssertNil(metric.totalAmount)
    XCTAssertNil(metric.windowSeconds)
    XCTAssertTrue(metric.isPercentageEstimated)
    XCTAssertEqual(usage.cacheHitRates.map(\.fraction), [0.6, 0.3])
    XCTAssertEqual(usage.cacheHitRates.map(\.label), ["Today", "Last 7 days"])
    XCTAssertEqual(ProviderCatalog.search("Proton Lumo Code").map(\.provider), [.lumo])
    XCTAssertEqual(QuotaProvider.lumo.rawValue, "lumo")
    XCTAssertEqual(account().redactedCredentials().credentials, [:])
    let requests = await http.requests
    XCTAssertEqual(requests.map { $0.url!.absoluteString }, [
      "https://lumo.proton.me/api/payments/v5/products/lumo-credit",
      "https://lumo.proton.me/api/ai/v1/usage/summary?From=2025-12-26&To=2026-01-01&Scope=self&ClientType=api"
    ])
    for request in requests {
      XCTAssertEqual(request.value(forHTTPHeaderField: "x-pm-uid"), "sessionID")
      XCTAssertTrue(request.value(forHTTPHeaderField: "x-pm-appversion")?.hasPrefix("web-lumo@") == true)
      XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), cookie)
      XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }
    let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
    for secret in ["sessionID", "private-token"] {
      XCTAssertFalse(encoded.contains(secret))
      XCTAssertEqual(BenchmarkRedactor(configurations: [config]).redact(secret), "[redacted]")
    }
  }

  func testEstimateTracksRefillsWithoutMixingCredentialsOrAccounts() async throws {
    func read(_ amount: String, _ prior: QuotaSnapshot?, _ current: ProviderAccount) async -> QuotaSnapshot {
      let http = LumoHTTP(balance: "{\"Code\":1000,\"Balance\":\"\(amount)\"}")
      return await QuotaCoordinator.live(httpClient: http).refresh(configurations: [current.runtimeConfiguration()],
        now: now, previousSnapshot: prior)
    }
    let first = await read("0.00", nil, account())
    XCTAssertEqual(first.providers.first?.metrics.first?.usedDisplay, "0 credits")
    XCTAssertNil(first.providers.first?.metrics.first?.remainingPercent)
    let start = await read("10", first, account())
    let spent = await read("2.5", start, account())
    XCTAssertEqual(spent.providers.first?.metrics.first?.remainingPercent, 25)
    XCTAssertEqual(spent.providers.first?.maxUsagePercent, 75)
    let refill = await read("5.0", spent, account())
    XCTAssertEqual(refill.providers.first?.metrics.first?.estimatedTotal, 5)
    let exhausted = await read("0", refill, account())
    XCTAssertEqual(exhausted.providers.first?.metrics.first?.remainingPercent, 0)
    XCTAssertNotNil(exhausted.providers.first?.warning)
    for changed in [account("AUTH-sessionID=replacement"), account(id: "work")] {
      let newLogin = await read("1", spent, changed)
      XCTAssertEqual(newLogin.providers.first?.metrics.first?.remainingPercent, 100)
      XCTAssertEqual(newLogin.providers.first?.metrics.first?.usedDisplay, "1 credit")
    }
  }

  func testFailuresKeepLastGoodBalanceAndHideResponses() async throws {
    let configs = [account().runtimeConfiguration()]
    let prior = await QuotaCoordinator.live(httpClient: LumoHTTP(history: "broken")).refresh(configurations: configs, now: now)
    XCTAssertTrue(try XCTUnwrap(prior.providers.first).cacheReportUnavailable)
    for (code, kind) in [(401, QuotaErrorKind.auth), (403, .auth), (302, .auth), (429, .rateLimit), (503, .api)] {
      let http = LumoHTTP(balance: "private-token response-secret", status: code)
      let result = await QuotaCoordinator.live(httpClient: http).refresh(configurations: configs, now: now)
      let failure = try XCTUnwrap(result.failures.first)
      XCTAssertEqual(failure.kind, kind)
      XCTAssertFalse(failure.message.contains("response-secret"))
      if code == 401 || code == 403 { XCTAssertTrue(failure.message.contains("(\(code))")) }
      if code == 429 { XCTAssertEqual(failure.retryAt, now.addingTimeInterval(90)) }
      XCTAssertEqual(result.mergingStaleUsage(from: prior).providers.first?.metrics, prior.providers.first?.metrics)
      let calls = await http.requests
      XCTAssertEqual(calls.count, 1)
    }
    for body in [#"{"Code":1000}"#, #"{"Code":1001,"Balance":"100"}"#, #"{"Code":1000,"Balance":true}"#,
                 #"{"Code":1000,"Balance":"NaN"}"#, #"{"Code":1000,"Balance":"0 private-token"}"#] {
      let result = await QuotaCoordinator.live(httpClient: LumoHTTP(balance: body)).refresh(configurations: configs, now: now)
      XCTAssertEqual(result.failures.first?.kind, .decoding)
      XCTAssertTrue(result.providers.isEmpty)
    }
  }

  func testOnlySingleScopedUnexpiredAuthCookieIsAccepted() throws {
    func seed(_ name: String, value: String = "private-token", host: String = "lumo.proton.me",
              path: String = "/", secure: Bool = true, protected: Bool = true, ttl: Double = 60) -> HTTPCookie {
      var fields: [HTTPCookiePropertyKey: Any] = [
        .name: name, .value: value, .domain: host, .path: path, .expires: now.addingTimeInterval(ttl)
      ]
      if secure { fields[.secure] = "TRUE" }
      if protected { fields[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
      return HTTPCookie(properties: fields)!
    }
    let excluded = [seed("REFRESH-user"), seed("AUTH-other", host: "account.proton.me"), seed("AUTH-other", host: ".proton.me"),
                    seed("AUTH-other", path: "/api/ai"), seed("AUTH-other", secure: false),
                    seed("AUTH-other", protected: false), seed("AUTH-expired", ttl: 0)]
    let session = try LumoSession(cookies: excluded + [seed("AUTH-sessionID", path: "/api/")], now: now)
    XCTAssertEqual(session.credentials[CredentialField.lumoSessionCookie], cookie)
    XCTAssertEqual(session.credentials.count, 2)

    let guest = seed("AUTH-guest", value: "guest-token", ttl: 120)
    let signedIn = seed("AUTH-sessionID")
    let signedInExpiry = String(try XCTUnwrap(signedIn.expiresDate).timeIntervalSince1970)
    for orderedCookies in [[guest, signedIn], [signedIn, guest]] {
      let selected = try LumoSession(cookies: orderedCookies, activeUID: "sessionID", now: now)
      XCTAssertEqual(selected.credentials, [
        CredentialField.lumoSessionCookie: cookie,
        CredentialField.lumoCookieExpiry: signedInExpiry
      ])
    }
    XCTAssertThrowsError(try LumoSession(cookies: [signedIn], activeUID: "anotherUID", now: now))
    XCTAssertThrowsError(try LumoSession(cookies: [signedIn, seed("AUTH-sessionID", path: "/api")],
                                         activeUID: "sessionID", now: now))
    XCTAssertThrowsError(try LumoSession(cookies: [seed("AUTH-sessionID", host: ".proton.me")],
                                         activeUID: "sessionID", now: now))
    XCTAssertThrowsError(try LumoSession(cookies: [seed("AUTH-sessionID", path: "/api/ai")],
                                         activeUID: "sessionID", now: now))
    XCTAssertThrowsError(try LumoSession(cookies: [seed("AUTH-sessionID", ttl: 0)],
                                         activeUID: "sessionID", now: now))
    XCTAssertThrowsError(try LumoSession(cookies: [signedIn], activeUID: "", now: now))

    let scoped = try LumoSession(cookies: [seed("AUTH-sessionID", host: ".lumo.proton.me")], now: now)
    XCTAssertEqual(scoped.credentials, session.credentials)
    XCTAssertThrowsError(try LumoSession(credentials: session.credentials, now: now.addingTimeInterval(60)))
    XCTAssertThrowsError(try LumoSession(cookies: excluded, now: now))
    XCTAssertThrowsError(try LumoSession(cookies: [seed("AUTH-user"), seed("AUTH-other")], now: now))
    for value in ["sk-example", "AUTH-=token", "AUTH-user=", "REFRESH-test=secret", "AUTH-user=env:TOKEN",
                  cookie + "; other=value", cookie + "\r\nX-Bad: true", "AUTH-user=bad value"] {
      XCTAssertThrowsError(try LumoSession(cookie: value))
    }
    XCTAssertTrue(LumoSignInPolicy.allowsNavigation(to: URL(string: "https://account.proton.me/lumo")!))
    for url in ["http://lumo.proton.me", "https://lumo.proton.me.attacker.test", "https://name@lumo.proton.me", "https://lumo.proton.me:444"] {
      XCTAssertFalse(LumoSignInPolicy.allowsNavigation(to: URL(string: url)!))
    }
  }

  func testFileLoginCopiesOnlyProductionSessionAndUsesBearerTransport() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let dir = home.appendingPathComponent(".lumo")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func write(_ name: String, _ json: String) throws {
      try Data(json.utf8).write(to: dir.appendingPathComponent(name))
    }
    let meta = #"{"store":"file","api_url":"https://lumo.proton.me/api","client_id":"linux-lumo-cli"}"#
    try write("account.json", meta)
    let payload = """
      {"tokens":{"uid":"secretUID","access_token":"access-secret","refresh_token":"refresh-secret"},
       "master_key":"master-secret","api_key":{"key":"inference-secret"}}
      """
    try write("credentials.json", payload)
    func scan(_ env: [String: String] = [:]) -> CredentialDiscoveryResult {
      CredentialDiscovery(homeDirectories: [home], environment: env).discover()
    }
    let discovery = scan()
    let login = try XCTUnwrap(discovery.credentials.first { $0.provider == .lumo })
    XCTAssertEqual(login.stableID, "lumo:cli")
    XCTAssertEqual(login.credentials, [CredentialField.lumoSessionUID: "secretUID",
      CredentialField.lumoAccessToken: "access-secret", CredentialField.lumoClientID: "linux-lumo-cli"])
    XCTAssertFalse(discovery.diagnostics.joined().contains("secret"))
    var saved = ProviderAccount(provider: .lumo, credentials: login.credentials)
    XCTAssertTrue(login.matchesStoredAccount(saved))
    XCTAssertTrue(saved.hasRequiredCredentials)
    let config = saved.runtimeConfiguration()
    XCTAssertEqual(BenchmarkRedactor(configurations: [config]).redact("secretUID access-secret"), "[redacted] [redacted]")
    saved.credentials[CredentialField.lumoSessionUID] = "different"
    XCTAssertFalse(login.matchesStoredAccount(saved))
    let http = LumoHTTP()
    _ = try await LumoQuotaClient(httpClient: http).fetchUsage(configuration: config, now: now)
    let calls = await http.requests
    let request = try XCTUnwrap(calls.first)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-secret")
    XCTAssertEqual(request.value(forHTTPHeaderField: "x-pm-uid"), "secretUID")
    XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    XCTAssertTrue(scan(["LUMO_HOME": "relative"]).credentials.isEmpty)
    for (field, replacement) in [("file", "keychain"), ("lumo.proton.me", "other.test"), ("linux-lumo-cli", "other")] {
      try write("account.json", meta.replacingOccurrences(of: field, with: replacement))
      XCTAssertTrue(scan().credentials.isEmpty)
    }
    try write("account.json", meta)
    for bad in ["env:ACCESS", "$ACCESS", "", "bad value"] {
      try write("credentials.json", payload.replacingOccurrences(of: "access-secret", with: bad))
      XCTAssertTrue(scan().credentials.isEmpty)
    }
  }
}

private actor LumoHTTP: HTTPClient {
  private(set) var requests: [URLRequest] = []
  private let balance: String
  private let history: String
  private let status: Int

  init(balance: String = #"{"Code":1000,"Balance":"5"}"#, history: String = #"{"Code":1000,"Days":[]}"#, status: Int = 200) {
    self.balance = balance
    self.history = history
    self.status = status
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    XCTFail("Unsafe transport")
    throw URLError(.badURL)
  }

  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    XCTAssertEqual(redirects, .refuse)
    XCTAssertFalse(request.httpShouldHandleCookies)
    XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertNil(request.httpBody)
    let url = try XCTUnwrap(request.url)
    let data = url.path == "/api/payments/v5/products/lumo-credit" ? balance : history
    return (Data(data.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Retry-After": "90"])!)
  }
}
