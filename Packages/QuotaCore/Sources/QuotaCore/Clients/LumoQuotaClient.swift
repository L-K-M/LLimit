import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads the same balance as Lumo's API dashboard. AutoTopUp.SpendingLimit
/// caps purchases and cannot be used as the denominator of a quota ring.
public struct LumoQuotaClient: QuotaProviderClient {
  public let provider: QuotaProvider = .lumo
  private let httpClient: any HTTPClient

  public init(httpClient: any HTTPClient) { self.httpClient = httpClient }

  public func verifiedManualCredentials(cookie: String, now: Date = Date()) async throws -> [String: String] {
    let credentials = try LumoSession(cookie: cookie).credentials
    _ = try await fetchUsage(configuration: ProviderRuntimeConfiguration(provider: provider,
      isEnabled: true, credentials: credentials), now: now)
    return credentials
  }

  public func fetchUsage(configuration: ProviderRuntimeConfiguration, now: Date) async throws -> ProviderUsage {
    let session = try LumoSession(credentials: configuration.credentials, now: now)
    let request = session.request(path: "payments/v5/products/lumo-credit")
    let data: Data
    let response: HTTPURLResponse
    do { (data, response) = try await httpClient.data(for: request, redirects: .refuse) }
    catch is CancellationError { throw CancellationError() }
    catch let error as URLError where error.code == .cancelled { throw CancellationError() }
    catch { throw ProviderClientError(kind: .network, message: "Could not reach Lumo. Check your connection and try again.") }

    guard response.url == request.url else { throw LumoSession.reconnect }
    switch response.statusCode {
    case 200: break
    case 300..<400: throw LumoSession.reconnect
    case 401:
      throw ProviderClientError(kind: .auth, message: "Lumo rejected this session (401). Sign in again or reimport Lumo Code.",
        statusCode: 401)
    case 403:
      throw ProviderClientError(kind: .auth,
        message: "Lumo denied access to the API balance (403). Check that you can view the balance under API in Lumo.",
        statusCode: 403)
    case 429:
      throw ProviderClientError(kind: .rateLimit, message: "Lumo is rate limiting balance requests. Try again later.",
        statusCode: 429, retryAfter: parseRetryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: now))
    default:
      throw ProviderClientError(kind: .api, message: "Lumo could not report the API credit balance. Try again later.",
        statusCode: response.statusCode)
    }

    struct CreditResponse: Decodable {
      let Code: Int
      let Balance: String
    }
    guard data.count <= 65_536, let result = try? JSONDecoder().decode(CreditResponse.self, from: data),
          result.Code == 1000, result.Balance.utf8.count <= 64,
          result.Balance.range(of: #"^-?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
          let balance = Double(result.Balance), balance.isFinite else {
      throw ProviderClientError(kind: .decoding, message: "Lumo returned an invalid credit balance. Try again later.")
    }
    let remaining = max(0, balance)
    let amount = remaining == 0 ? "0" : result.Balance.replacingOccurrences(
      of: #"(\.[0-9]*[1-9])0+$|\.0+$"#, with: "$1", options: .regularExpression)
    let metric = UsageMetric(id: "credit-balance", label: "API balance", remainingAmount: remaining,
      estimateKeyHash: credentialFingerprint("lumo\n\(session.uid)\n\(session.token)"),
      usedDisplay: "\(amount) \(remaining == 1 ? "credit" : "credits")")
    return ProviderUsage(accountID: configuration.accountID, provider: provider, title: configuration.displayName,
      subtitle: "Lumo API credits", metrics: [metric], warning: remaining == 0 ? "No Lumo API credits left" : nil,
      fetchedAt: now)
  }
}
