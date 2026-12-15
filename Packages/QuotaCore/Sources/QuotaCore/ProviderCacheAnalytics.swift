import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ProviderCacheAnalytics: Sendable {
  let httpClient: any HTTPClient

  // A slow history export or multipage report must not hold up the other accounts' quotas.
  func ratesBeforeDeadline(for configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    try await withThrowingTaskGroup(of: [CacheHitRate].self) { group in
      group.addTask { try await rates(for: configuration, now: now) }
      group.addTask {
        try await Task.sleep(nanoseconds: 12_000_000_000)
        throw URLError(.timedOut)
      }
      defer { group.cancelAll() }
      guard let result = try await group.next() else { throw CancellationError() }
      return result
    }
  }

  func rates(for configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    switch configuration.provider {
    case .zai, .zhipu: return try await codingPlanRates(configuration, now: now)
    case .xiaomiMiMo: return try await mimoRates(configuration, now: now)
    case .lumo: return try await lumoRates(configuration, now: now)
    case .longcat: return try await longcatRates(configuration, now: now)
    case .gitHubCopilot: return try await copilotRates(configuration, now: now)
    case .openCodeGo: return try await openCodeRates(configuration, now: now)
    case .venice: return try await veniceRates(configuration, now: now)
    case .stepFun: return try await stepFunRates(configuration, now: now)
    case .cline: return try await clineRates(configuration, now: now)
    case .anthropic: return try await anthropicRates(configuration, now: now)
    case .openAI: return try await openAIRates(configuration, now: now)
    case .mistral: return try await mistralRates(configuration, now: now)
    case .minimax: return try await miniMaxRates(configuration, now: now)
    default: return []
    }
  }

  func data(for request: URLRequest) async throws -> Data {
    var request = request
    request.httpShouldHandleCookies = false
    request.cachePolicy = .reloadIgnoringLocalCacheData
    let (data, response) = try await httpClient.data(for: request, redirects: .refuse)
    guard response.url == request.url, (200..<300).contains(response.statusCode),
          data.count <= 8 * 1024 * 1024 else {
      throw ProviderClientError(kind: .api, message: "Cache statistics unavailable.", statusCode: response.statusCode)
    }
    return data
  }
}
