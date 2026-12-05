import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import QuotaCore

final class ConsoleCacheHitRateTests: XCTestCase {
  private let utcNoon = ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z")!
  private let localNoon = Calendar(identifier: .gregorian).date(from: DateComponents(
    timeZone: .current, year: 2026, month: 12, day: 1, hour: 12))!

  func testMiMoUsesBothMonthsAndFiltersDaysAndNonlanguageModels() async throws {
    let november = """
      {"code":0,"data":[
       {"date":"2026-11-25","model":"mimo-v2.6-pro","inputHitToken":"3","inputMissToken":7},
       {"date":"2026-11-24","model":"mimo-v2.6-pro","inputHitToken":100,"inputMissToken":0}]}
      """
    let december = """
      {"code":200,"data":[
       {"date":"2026-12-01","model":"mimo-v2.6-pro","inputHitToken":9,"inputMissToken":1,"outputToken":400},
       {"date":"2026-12-01","model":"mimo-v2.5-asr","requestCount":99}]}
      """
    let http = ConsoleCacheHTTP(bodies: [november, december])
    let config = ProviderRuntimeConfiguration(provider: .xiaomiMiMo, isEnabled: true, credentials: [
      CredentialField.mimoSessionCookies: "api-platform_serviceToken=fixture; userId=42; analytics=unused"
    ])
    let rates = try await ProviderCacheAnalytics(httpClient: http).mimoRates(config, now: utcNoon)
    XCTAssertEqual(rates.map(\.fraction), [0.9, 0.6])
    let requests = await http.requests
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(try requests.map { try parseJSONObject(from: XCTUnwrap($0.httpBody))["month"] as? Int }, [11, 12])
    for request in requests {
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.url?.absoluteString, "https://platform.xiaomimimo.com/api/v1/usage/token-plan/list")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "api-platform_serviceToken=fixture; userId=42")
      XCTAssertEqual(request.value(forHTTPHeaderField: "x-timeZone"), "UTC")
    }
  }

  func testLongcatUsesAllInputSourcesAndExcludesOutput() async throws {
    let http = ConsoleCacheHTTP(bodies: ["""
      {"code":0,"data":{"series":[
       {"date":"2026-12-01","freeTokenPackCacheHitTokens":0,"freeTokenPackCacheMissTokens":1,
        "paidTokenPackCacheHitTokens":"2","paidTokenPackCacheMissTokens":"1","paygoCacheHitTokens":3,
        "paygoCacheMissTokens":3,"paygoOutputTokens":700},
       {"date":"2026-11-30","freeTokenPackCacheHitTokens":3,"freeTokenPackCacheMissTokens":7,
        "paidTokenPackCacheHitTokens":0,"paidTokenPackCacheMissTokens":0,"paygoCacheHitTokens":0,"paygoCacheMissTokens":0}]}}
      """])
    let rates = try await ProviderCacheAnalytics(httpClient: http).longcatRates(longcatConfig, now: localNoon)
    XCTAssertEqual(rates.map(\.fraction), [0.5, 0.4])
    let requests = await http.requests
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.url?.absoluteString, "https://longcat.ai/api/pay/quota/metering/token-usage/overview/details")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "auth=fixture")
    XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: XCTUnwrap(request.httpBody)),
                   ["startDate":"2026-11-25","endDate":"2026-12-01"])
  }

  func testLongcatUnverifiedAccountOrOriginCannotSendCookies() async throws {
    for field in [CredentialField.longcatUserID, CredentialField.longcatSessionOrigin] {
      var config = longcatConfig
      config.credentials.removeValue(forKey: field)
      let http = ConsoleCacheHTTP(bodies: [])
      do {
        _ = try await ProviderCacheAnalytics(httpClient: http).longcatRates(config, now: localNoon)
        XCTFail("Expected an unverified connection to be rejected")
      } catch { }
      let requests = await http.requests
      XCTAssertTrue(requests.isEmpty)
    }
  }

  func testLongcatMissingInputSplitNeverMeansZeroPercent() async {
    let http = ConsoleCacheHTTP(bodies: [#"{"code":0,"data":{"series":[{"date":"2026-12-01","totalTokens":900}]}}"#])
    do {
      _ = try await ProviderCacheAnalytics(httpClient: http).longcatRates(longcatConfig, now: localNoon)
      XCTFail("Expected missing cache data to be rejected")
    } catch { }
  }

  private var longcatConfig: ProviderRuntimeConfiguration {
    ProviderRuntimeConfiguration(provider: .longcat, isEnabled: true, credentials: [
      CredentialField.longcatUserID: "42", CredentialField.longcatSessionCookies: "auth=fixture; _ga=unused",
      CredentialField.longcatSessionOrigin: LongcatSignInPolicy.consoleOrigin.absoluteString
    ])
  }
}

private actor ConsoleCacheHTTP: HTTPClient {
  var bodies: [String]
  private(set) var requests: [URLRequest] = []
  init(bodies: [String]) { self.bodies = bodies }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    XCTFail("Statistics must refuse redirects")
    throw URLError(.badURL)
  }

  func data(for request: URLRequest, redirects: HTTPRedirectPolicy) async throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    XCTAssertEqual(redirects, .refuse)
    XCTAssertFalse(request.httpShouldHandleCookies)
    guard !bodies.isEmpty else { XCTFail("Unexpected request"); throw URLError(.badURL) }
    return (Data(bodies.removeFirst().utf8), HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                                             httpVersion: nil, headerFields: nil)!)
  }
}
