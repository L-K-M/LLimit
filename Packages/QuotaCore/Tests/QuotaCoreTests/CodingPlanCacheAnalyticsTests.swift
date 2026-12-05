import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import QuotaCore

final class CodingPlanCacheAnalyticsTests: XCTestCase {
  private let now = ISO8601DateFormatter().date(from: "2026-12-04T17:30:00Z")! // Dec 5 in Shanghai.

  func testRegionalEndpointAndWeightedInputAcrossModels() async throws {
    for provider in [QuotaProvider.zai, .zhipu] {
      let http = CodingCacheHTTP(token: """
        {"code":200,"success":true,"data":{
          "summary":{"cacheHitRate":{"value":"0.812345"}},
          "modelUsage":{"xTime":["2026-12-02","2026-12-05"],"modelDataList":[
            {"cachedInputTokensUsage":[100,7],"uncachedInputTokensUsage":[5,3],"outputTokensUsage":[90,500]},
            {"cachedInputTokensUsage":[20,3],"uncachedInputTokensUsage":[0,7],"outputTokensUsage":[55,10]}
          ]}}}
        """)
      let rates = try await ProviderCacheAnalytics(httpClient: http).codingPlanRates(config(provider), now: now)
      XCTAssertEqual(rates.map(\.fraction), [0.5, 0.812345])
      let requests = await http.requests
      let request = try XCTUnwrap(requests.first)
      XCTAssertEqual(requests.count, 1)
      XCTAssertEqual(request.url?.host, provider == .zai ? "api.z.ai" : "bigmodel.cn")
      XCTAssertEqual(request.url?.path, "/api/monitor/token-usage/usage-detail")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "synthetic-key")
      let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
      XCTAssertTrue(query?.contains(URLQueryItem(name: "startTime", value: "2026-11-29 00:00:00")) == true)
      XCTAssertTrue(query?.contains(URLQueryItem(name: "endTime", value: "2026-12-05 23:59:59")) == true)
      XCTAssertTrue(query?.contains(URLQueryItem(name: "usageType", value: "MODEL")) == true)
    }
  }

  func testCreditPlanUsesReportedTokenFractionAndNeverDividesCredits() async throws {
    let http = CodingCacheHTTP(token: #"{"code":200,"data":{"modelUsage":{"modelDataList":[]}}}"#,
      credit: """
        {"code":200,"data":{"summary":{"cacheHitRate":{"value":"0.75"}},"modelUsage":{
          "xTime":["2026-12-05"], "modelDataList":[{"cachedInputCreditsUsage":["0.4"],"uncachedInputCreditsUsage":[4]}]}}}
        """)
    let rates = try await ProviderCacheAnalytics(httpClient: http).codingPlanRates(config(.zai), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.75])
    let paths = await http.requests.map { $0.url?.path }
    XCTAssertEqual(paths, ["/api/monitor/token-usage/usage-detail", "/api/monitor/credit-usage/usage-detail"])
  }

  func testZeroInputIsUnavailableAndRealMissIsZeroPercent() async throws {
    for (misses, expected) in [(0, [] as [Double]), (5, [0, 0])] {
      let http = CodingCacheHTTP(token: """
        {"code":200,"data":{"summary":{"cacheHitRate":{"value":0}},"modelUsage":{"xTime":["2026-12-05"],
        "modelDataList":[{"cachedInputTokensUsage":[0],"uncachedInputTokensUsage":[\(misses)],"outputTokensUsage":[100]}]}}}
        """)
      let rates = try await ProviderCacheAnalytics(httpClient: http).codingPlanRates(config(.zai), now: now)
      XCTAssertEqual(rates.map(\.fraction), expected)
    }
  }

  func testMalformedTokenCountCannotBeSilentlyTurnedIntoZero() async {
    let http = CodingCacheHTTP(token: """
      {"code":200,"data":{"summary":{"cacheHitRate":{"value":"0.99"}},"modelUsage":{"xTime":["2026-12-05"],
      "modelDataList":[{"cachedInputTokensUsage":["8oops"],"uncachedInputTokensUsage":[1]}]}}}
      """)
    do {
      _ = try await ProviderCacheAnalytics(httpClient: http).codingPlanRates(config(.zai), now: now)
      XCTFail("Expected invalid token data")
    } catch { }
  }

  private func config(_ provider: QuotaProvider) -> ProviderRuntimeConfiguration {
    ProviderRuntimeConfiguration(provider: provider, isEnabled: true,
      credentials: [provider == .zai ? CredentialField.zaiAPIKey : CredentialField.zhipuAPIKey: "synthetic-key"])
  }
}

private actor CodingCacheHTTP: HTTPClient {
  let token: String
  let credit: String
  private(set) var requests: [URLRequest] = []

  init(token: String, credit: String = #"{"code":200,"data":{}}"#) {
    self.token = token
    self.credit = credit
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    XCTFail("Statistics must refuse redirects")
    throw URLError(.badURL)
  }

  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    XCTAssertEqual(redirects, .refuse)
    requests.append(request)
    let url = try XCTUnwrap(request.url)
    let body = url.path.contains("token-usage") ? token : credit
    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}
