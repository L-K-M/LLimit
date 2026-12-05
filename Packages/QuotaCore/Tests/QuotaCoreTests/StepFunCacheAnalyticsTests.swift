import XCTest
@testable import QuotaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class StepFunCacheAnalyticsTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 1_800_000_001) // 2027-01-15 08:00:01 UTC
  let route = #"{"modelType":12,"modelId":"route","fromTime":"1799996400000","toTime":"1799999999999"}"#
  let direct = #"{"modelType":1,"modelId":"direct","inAmount":"10","cacheAmount":"9"}"#
  let detail = """
    {"status":"CODE_OK","records":[
      {"in_amount":"100","cache_amount":"90","out_amount":"1000000"},
      {"inAmount":50,"cacheAmount":0,"outAmount":250}]}
    """

  func testOnlyRoutedModelDrilldownContributesAndUsesExistingGlobalSession() async throws {
    let http = StepCacheStub(history: history([direct, route]), details: detail)
    let rates = try await ProviderCacheAnalytics(httpClient: http).rates(for: configuration(), now: now)
    XCTAssertEqual(rates.map(\.fraction), [0.6])
    XCTAssertEqual(rates.map(\.label), ["Routed models · Previous UTC hour"])
    let requests = await http.requests
    XCTAssertEqual(requests.map { $0.url!.lastPathComponent }, ["UserInfo", "QueryStepPlanUsages", "QueryRouteModelUsages"])
    for request in requests {
      XCTAssertEqual(request.url?.host, "platform.stepfun.ai")
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Oasis-Token"), "test-session")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Oasis-Appid"), "20700")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Oasis-Webid"), "test-device")
      XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }
    let query = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[2].httpBody!) as? [String: Any])
    XCTAssertEqual(query["routeModelId"] as? String, "route")
    XCTAssertEqual(query["billingScene"] as? String, "ROUTE_MODEL_BILLING_SCENE_STEP_PLAN")
  }

  func testRejectsUnverifiedOrIncompleteHistory() async throws {
    for (account, page, details, expectedCalls) in [
      (configuration(pinned: "456"), history([route]), detail, 1),
      (configuration(), history([direct]), detail, 2),
      (configuration(), history([route], total: 2), detail, 2),
      (configuration(), history([route]), #"{"status":1,"records":[{"inAmount":1}]}"#, 3),
      (configuration(), history([route]), #"{"status":1,"records":[{"inAmount":1,"cacheAmount":2}]}"#, 3),
      (configuration(planKey: "test-plan-key"), history([route]), detail, 0)
    ] {
      let http = StepCacheStub(history: page, details: details)
      let rates = try await ProviderCacheAnalytics(httpClient: http).rates(for: account, now: now)
      XCTAssertTrue(rates.isEmpty)
      let count = await http.requests.count
      XCTAssertEqual(count, expectedCalls)
    }
  }

  private func configuration(pinned: String = "123", planKey: String? = nil) -> ProviderRuntimeConfiguration {
    var credentials = [CredentialField.stepFunSessionToken: "test-session", CredentialField.stepFunWebID: "test-device",
                       CredentialField.stepFunUserID: pinned]
    credentials[CredentialField.stepFunPlanKey] = planKey
    return .init(accountID: "sample", provider: .stepFun, displayName: "Test", isEnabled: true, credentials: credentials)
  }

  private func history(_ rows: [String], total: Int? = nil) -> String {
    #"{"status":1,"total":\#(total ?? rows.count),"records":[\#(rows.joined(separator: ","))]}"#
  }
}

private actor StepCacheStub: HTTPClient {
  let history: String, details: String
  var requests: [URLRequest] = []
  init(history: String, details: String) { self.history = history; self.details = details }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    XCTFail("Session transport must refuse redirects")
    throw URLError(.badURL)
  }

  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    XCTAssertEqual(redirects, .refuse)
    XCTAssertFalse(request.httpShouldHandleCookies)
    requests.append(request)
    let url = try XCTUnwrap(request.url)
    let body: String
    switch url.lastPathComponent {
    case "UserInfo": body = #"{"status":1,"uid":"123"}"#
    case "QueryStepPlanUsages": body = history
    case "QueryRouteModelUsages": body = details
    default: throw URLError(.badURL)
    }
    return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
  }
}
