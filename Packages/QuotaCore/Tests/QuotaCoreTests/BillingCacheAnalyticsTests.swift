import XCTest
@testable import QuotaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class BillingCacheAnalyticsTests: XCTestCase {
  private let now = parseISO8601("2026-12-04T09:00:00Z")!

  func testPersonalCopilotBillingUsesPATAndOnlyTodaysTextBuckets() async throws {
    let report = """
    {"timePeriod":{"year":2026,"month":12,"day":4},"user":"sample","usageItems":[
      {"product":"Copilot AI Credits","sku":"AI Credit","unitType":"ai-credits","tokenInput":10,"tokenCacheRead":20,"tokenCacheWrite":10,"tokenOutput":1000},
      {"product":"Copilot","sku":"Copilot AI Credits","unitType":"credits","tokenInput":10,"tokenCacheRead":0,"tokenCacheWrite":0,"tokenImageInput":99},
      {"product":"Copilot","sku":"BYOK","unitType":"credits","tokenInput":1,"tokenCacheRead":100,"tokenCacheWrite":0},
      {"product":"other","sku":"AI Credit","unitType":"ai-credits"}
    ]}
    """
    let http = CacheBillingStub(["/users/Sample/settings/billing/ai_credit/usage": report])
    let config = configuration(.gitHubCopilot, [
      CredentialField.copilotPATToken: "sample-token", CredentialField.copilotUsername: "Sample",
      CredentialField.copilotOAuthToken: "unused"
    ])
    let rates = try await ProviderCacheAnalytics(httpClient: http).copilotRates(config, now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.4])
    let recorded = await http.requests
    let request = try XCTUnwrap(recorded.first)
    XCTAssertEqual(request.url?.absoluteString,
      "https://api.github.com/users/Sample/settings/billing/ai_credit/usage?year=2026&month=12&day=4")
    XCTAssertEqual(request.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2026-03-10")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sample-token")
  }

  func testCopilotSkipsUnsupportedDatesOAuthAndInvalidNames() async throws {
    let http = CacheBillingStub([:])
    let analytics = ProviderCacheAnalytics(httpClient: http)
    var credentials = [CredentialField.copilotOAuthToken: "oauth", CredentialField.copilotUsername: "sample"]
    let oauth = try await analytics.copilotRates(configuration(.gitHubCopilot, credentials), now: now)
    credentials[CredentialField.copilotPATToken] = "sample-token"
    let november = try await analytics.copilotRates(configuration(.gitHubCopilot, credentials),
      now: parseISO8601("2026-11-30T23:59:59Z")!)
    credentials[CredentialField.copilotUsername] = "../other"
    let badID = try await analytics.copilotRates(configuration(.gitHubCopilot, credentials), now: now)
    XCTAssertTrue((oauth + november + badID).isEmpty)
    let requests = await http.requests
    XCTAssertTrue(requests.isEmpty)
  }

  func testOpenCodeDownloadsWorkspaceCSVAndIncludesOtherProvidersAndWrites() async throws {
    let export = """
    day,provider,input_tokens,cache_read_tokens,cache_write_5m_tokens,cache_write_1h_tokens
    2026-12-04,opencode-go,10,80,10,0
    2026-12-03,opencode,20,20,10,50
    """
    let http = CacheBillingStub(["/console/api/v2/usage/export": export])
    let rates = try await ProviderCacheAnalytics(httpClient: http).openCodeRates(
      configuration(.openCodeGo, [CredentialField.openCodeGoAPIKey: "sample-token"]), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.8, 0.5])
    XCTAssertTrue(rates.allSatisfy { $0.label.contains("Workspace") })
    let request = await http.requests.first
    XCTAssertEqual(request?.url?.query, "range=7d")
    XCTAssertEqual(request?.value(forHTTPHeaderField: "Accept"), "text/csv")
  }

  func testVeniceCountsOnlyReportedLanguageModelBillingSplits() async throws {
    let report = """
    {"lookback":"7d","byModel":[
      {"modelType":"LLM","unitType":"tokens","totalUnits":10049,"breakdown":[{"type":"Input","units":10},{"type":"Cache Read","units":30},
        {"type":"Cache Write","units":10},{"type":"Output","units":9999}]},
      {"modelType":"LLM","unitType":"tokens","totalUnits":60,"breakdown":[{"type":"Input","units":50},{"type":"Output","units":10}]},
      {"modelType":"LLM","unitType":"tokens","totalUnits":800,"breakdown":[{"type":"Input","units":5}]},
      {"modelType":"LLM","unitType":"tokens"},
      {"modelType":"IMAGE","unitType":"images","breakdown":[{"type":"Cache Read","units":20}]}
    ]}
    """
    let http = CacheBillingStub(["/api/v1/billing/usage-analytics": report])
    let rates = try await ProviderCacheAnalytics(httpClient: http).veniceRates(
      configuration(.venice, [CredentialField.veniceAPIKey: "sample-token"]), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.3])
    let request = await http.requests.first
    XCTAssertEqual(request?.url?.query, "lookback=7d")
  }

  func testClineSamplesPublishedCacheCountersForVerifiedUser() async throws {
    let http = CacheBillingStub([
      "/api/v1/users/me": #"{"success":true,"data":{"id":"usr-sample"}}"#,
      "/api/v1/users/usr-sample/usages": """
      {"success":true,"data":{"nextToken":"next","items":[
        {"id":"a","createdAt":"2026-12-04T08:20:00Z","cachedTokens":90,"promptTokens":100,"totalTokens":110,"completionTokens":10},
        {"id":"b","createdAt":"2026-12-02T03:02:01Z","cachedTokens":0,"promptTokens":80,"totalTokens":80,"completionTokens":0},
        {"id":"unreconciled","createdAt":"2026-12-04T05:00:00Z","cachedTokens":100,"promptTokens":100,"totalTokens":110,"completionTokens":0},
        {"id":"missing","createdAt":"2026-12-03T10:04:30Z","promptTokens":2000},
        {"id":"old","createdAt":"2026-11-05T00:00:00Z","cachedTokens":1,"promptTokens":1},
        {"id":"a","createdAt":"2026-12-04T08:20:00Z","cachedTokens":90,"promptTokens":100,"totalTokens":110,"completionTokens":10}
      ]}}
      """
    ])
    let rates = try await ProviderCacheAnalytics(httpClient: http).clineRates(
      configuration(.cline, [CredentialField.clineAPIKey: "sample-token"]), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.5])
    XCTAssertEqual(rates.map(\.label), ["Recent calls · 2 reporting in 7 days"])
    let requests = await http.requests
    XCTAssertEqual(requests.map { $0.url?.host }, ["api.cline.bot", "api.cline.bot"])
    XCTAssertEqual(requests.last?.url?.query, "limit=100")
  }

  func testClineRejectsInvalidVerifiedUserIDBeforeReadingHistory() async throws {
    let http = CacheBillingStub(["/api/v1/users/me": #"{"success":true,"data":{"id":"../other"}}"#])
    let rates = try await ProviderCacheAnalytics(httpClient: http).clineRates(
      configuration(.cline, [CredentialField.clineAPIKey: "sample-token"]), now: now)
    XCTAssertTrue(rates.isEmpty)
    let requests = await http.requests
    XCTAssertEqual(requests.count, 1)
  }

  private func configuration(_ provider: QuotaProvider, _ credentials: [String: String]) -> ProviderRuntimeConfiguration {
    ProviderRuntimeConfiguration(accountID: "fixture", provider: provider, displayName: "Sample",
      isEnabled: true, credentials: credentials)
  }
}

private actor CacheBillingStub: HTTPClient {
  let bodies: [String: String]
  private(set) var requests: [URLRequest] = []

  init(_ bodies: [String: String]) { self.bodies = bodies }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    XCTFail("Cache analytics must refuse redirects")
    throw URLError(.badURL)
  }

  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    XCTAssertEqual(redirects, .refuse)
    XCTAssertFalse(request.httpShouldHandleCookies)
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertNil(request.httpBody)
    let url = try XCTUnwrap(request.url)
    let body = try XCTUnwrap(bodies[url.path], "Unexpected route")
    requests.append(request)
    return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
  }
}
