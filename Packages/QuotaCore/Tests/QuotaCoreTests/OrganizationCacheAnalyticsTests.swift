import XCTest
@testable import QuotaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class OrganizationCacheAnalyticsTests: XCTestCase {
  private let now = parseISO8601("2026-12-04T13:00:00Z")!

  private func configuration(_ provider: QuotaProvider, _ credentials: [String: String]) -> ProviderRuntimeConfiguration {
    ProviderRuntimeConfiguration(provider: provider, isEnabled: true, credentials: credentials)
  }

  func testOrganizationKeysAreOptionalAndSeparateFromSubscriptionCredentials() async throws {
    let http = AnalyticsReportHTTP([])
    let analytics = ProviderCacheAnalytics(httpClient: http)
    let ordinary: [(QuotaProvider, String)] = [(.openAI, CredentialField.openAIAccessToken),
      (.anthropic, CredentialField.anthropicAccessToken), (.mistral, CredentialField.mistralSessionCookies),
      (.minimax, CredentialField.minimaxAPIKey)]
    for (provider, key) in ordinary {
      let rates = try await analytics.rates(for: configuration(provider, [key: "ordinary"]), now: now)
      XCTAssertTrue(rates.isEmpty)
    }
    let requests = await http.requests
    XCTAssertTrue(requests.isEmpty)
  }

  func testOpenAIReadsAllPagesAndUsesInclusivePromptCounts() async throws {
    let http = AnalyticsReportHTTP([
      #"{"data":[{"results":[{"input_cached_tokens":100,"input_tokens":100,"input_cache_write_tokens":0,"output_tokens":400}]}],"has_more":true,"next_page":"a+b/c="}"#,
      #"{"data":[{"results":[{"input_cached_tokens":0,"input_tokens":300,"input_cache_write_tokens":100}]}],"has_more":false}"#
    ])
    let analytics = ProviderCacheAnalytics(httpClient: http)
    let rates = try await analytics.openAIRates(configuration(.openAI, [CredentialField.openAIAnalyticsAdminKey: "admin-fixture"]), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.25])
    let requests = await http.requests
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests[0].url?.host, "api.openai.com")
    XCTAssertEqual(requests[0].url?.path, "/v1/organization/usage/completions")
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer admin-fixture")
    let secondURL = try XCTUnwrap(requests[1].url)
    let query = URLComponents(url: secondURL, resolvingAgainstBaseURL: false)?.queryItems
    XCTAssertEqual(query?.last, URLQueryItem(name: "page", value: "a+b/c="))
    XCTAssertTrue(secondURL.absoluteString.contains("a%2Bb"))
  }

  func testClaudeDenominatorIncludesCacheCreationAndExcludesOutput() async throws {
    let http = AnalyticsReportHTTP([
      #"{"data":[{"usage":{"cache_read_input_tokens":3200000,"total_tokens":5375500,"output_tokens":891000}}],"has_more":false}"#
    ])
    let rates = try await ProviderCacheAnalytics(httpClient: http).anthropicRates(
      configuration(.anthropic, [CredentialField.anthropicAnalyticsAdminKey: "test-analytics",
                                 CredentialField.anthropicAccessToken: "unrelated"]), now: now)
    XCTAssertEqual(try XCTUnwrap(rates.first).fraction, 3_200_000.0 / 4_484_500.0, accuracy: 1e-10)
    let requests = await http.requests
    XCTAssertEqual(requests[0].url?.host, "api.anthropic.com")
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "x-api-key"), "test-analytics")
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "anthropic-beta"), "analytics-usage-cost-2026-08-24")
  }

  func testVibeEnterpriseAggregatesDailyRowsAndNumberEncodings() async throws {
    let http = AnalyticsReportHTTP([#"{"consumed_tokens":[{"cached_tokens":"128000","input_tokens":"512000","output_tokens":"98000"},{"cached_tokens":128000,"input_tokens":128000}]}"#])
    let rates = try await ProviderCacheAnalytics(httpClient: http).mistralRates(
      configuration(.mistral, [CredentialField.mistralAnalyticsAPIKey: "vibe-fixture", CredentialField.mistralSessionCookies: "other-cookie"]), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.4])
    let requests = await http.requests
    XCTAssertEqual(requests[0].url?.path, "/v1/admin/analytics/vibe/code/usage/by_workspace")
    XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer vibe-fixture")
    XCTAssertNil(requests[0].value(forHTTPHeaderField: "Cookie"))
  }

  func testInvalidOrMissingRowNeverProducesPartialRate() async throws {
    for invalid in [#"{"input_tokens":5,"input_cached_tokens":8}"#, #"{"input_tokens":500}"#] {
      let http = AnalyticsReportHTTP(["{\"data\":[{\"results\":[{\"input_tokens\":10,\"input_cached_tokens\":8},\(invalid)]}],\"has_more\":false}"])
      do {
        _ = try await ProviderCacheAnalytics(httpClient: http).openAIRates(
          configuration(.openAI, [CredentialField.openAIAnalyticsAdminKey: "admin-fixture"]), now: now)
        XCTFail("Invalid rows must reject the report")
      } catch {}
    }
  }

  func testMiniMaxUsesOnlyVerifiedConsoleGroupAndReturnsReportedPercent() async throws {
    let http = AnalyticsReportHTTP([#"{"groups":[{"group_id":"12345"}],"base_resp":{"status_code":0}}"#,
      #"{"cache_hit_percent":"98.8","language_model_token":"63140000","base_resp":{"status_code":0}}"#])
    let rates = try await ProviderCacheAnalytics(httpClient: http).miniMaxRates(
      configuration(.minimax, [CredentialField.minimaxAnalyticsGroupID: "12345",
                               CredentialField.minimaxAnalyticsSession: "opaque-fixture", CredentialField.minimaxAPIKey: "plan-fixture"]), now: now)
    XCTAssertEqual(try XCTUnwrap(rates.first).displayPercent, "98.8%")
    let requests = await http.requests
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests[0].url?.path, "/backend/group/list")
    XCTAssertNil(requests[0].value(forHTTPHeaderField: "X-Group-Id"))
    XCTAssertEqual(requests[1].url?.absoluteString, "https://platform.minimax.io/backend/account/token_plan/usage_overview?period=day")
    XCTAssertEqual(requests[1].value(forHTTPHeaderField: "X-Group-Id"), "12345")
    XCTAssertTrue(requests.allSatisfy { $0.url?.host == "platform.minimax.io" && $0.value(forHTTPHeaderField: "Cookie") == "_token=opaque-fixture" && $0.value(forHTTPHeaderField: "Authorization") == nil })
  }

  func testMiniMaxRequiresUsageEvidenceAndAcceptsVerifiedEmptyPeriod() async throws {
    let groups = #"{"groups":[{"group_id":12345,"is_default":true}]}"#
    let credentials = [CredentialField.minimaxAnalyticsGroupID: "12345", CredentialField.minimaxAnalyticsSession: "test-token=="]
    let emptyHTTP = AnalyticsReportHTTP([groups, #"{"language_model_token":0,"cache_hit_percent":null}"#])
    try await MiniMaxCacheSession.verify(token: "test-token==", groupID: "12345", httpClient: emptyHTTP)
    for invalid in [#"{"cache_hit_percent":0}"#, #"{"language_model_token":-1,"cache_hit_percent":0}"#] {
      let http = AnalyticsReportHTTP([groups, invalid])
      do {
        _ = try await ProviderCacheAnalytics(httpClient: http).miniMaxRates(configuration(.minimax, credentials), now: now)
        XCTFail("A malformed period must not validate")
      } catch {}
    }
    let http = AnalyticsReportHTTP([groups, #"{"language_model_token":10,"cache_hit_percent":0}"#])
    let rates = try await ProviderCacheAnalytics(httpClient: http).miniMaxRates(configuration(.minimax, credentials), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0])
  }

  func testMiniMaxRejectsExpiredBrowserSessionBeforeSendingIt() async throws {
    for expiry in ["invalid", "nan", String(now.timeIntervalSince1970)] {
      let http = AnalyticsReportHTTP([])
      let credentials = [CredentialField.minimaxAnalyticsGroupID: "12345", CredentialField.minimaxAnalyticsSession: "test-token",
                         CredentialField.minimaxAnalyticsExpiresAt: expiry]
      do {
        _ = try await ProviderCacheAnalytics(httpClient: http).miniMaxRates(configuration(.minimax, credentials), now: now)
        XCTFail("An expired or invalid browser session must be rejected")
      } catch {}
      let count = await http.requests.count
      XCTAssertEqual(count, 0)
    }
  }

  func testMiniMaxRejectsWrongGroupAndCookieDumps() async throws {
    let http = AnalyticsReportHTTP([#"{"groups":[{"group_id":"67890"}]}"#])
    let credentials = [CredentialField.minimaxAnalyticsGroupID: "12345", CredentialField.minimaxAnalyticsSession: "fixture"]
    do {
      _ = try await ProviderCacheAnalytics(httpClient: http).miniMaxRates(configuration(.minimax, credentials), now: now)
      XCTFail("A missing group must stop analytics")
    } catch {}
    let count = await http.requests.count
    XCTAssertEqual(count, 1)
    for value in ["_token=hello", "a=b; c=d", "a\r\ncookie", "x y", ""] {
      XCTAssertFalse(MiniMaxCacheSession.isValidToken(value))
    }
  }
}

private actor AnalyticsReportHTTP: HTTPClient {
  private var responses: [String]
  private(set) var requests: [URLRequest] = []

  init(_ responses: [String]) { self.responses = responses }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    XCTFail("Analytics must refuse redirects")
    throw URLError(.unsupportedURL)
  }

  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    XCTAssertEqual(redirects, .refuse)
    XCTAssertFalse(request.httpShouldHandleCookies)
    XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
    requests.append(request)
    guard !responses.isEmpty else { throw URLError(.badServerResponse) }
    return (Data(responses.removeFirst().utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}
