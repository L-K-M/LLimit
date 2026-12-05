import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension ProviderCacheAnalytics {
  func copilotRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = cacheCredential(configuration, CredentialField.copilotPATToken),
          let username = cacheCredential(configuration, CredentialField.copilotUsername),
          username.utf8.allSatisfy(isAccountIDByte) else { return [] }
    let day = utcDay(now)
    // GitHub's billing REST API only includes the token breakdown from 2026-12-01.
    guard day >= "2026-12-01" else { return [] }
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return [] }
    let url = URL(string: "https://api.github.com/users/\(username)/settings/billing/ai_credit/usage")!
      .appending(queryItems: [
        URLQueryItem(name: "year", value: String(parts[0])), URLQueryItem(name: "month", value: String(parts[1])),
        URLQueryItem(name: "day", value: String(parts[2]))
      ])
    var request = bearerRequest(url, key: key, accept: "application/vnd.github+json")
    request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
    let report = try JSONDecoder().decode(CopilotTokenReport.self, from: await data(for: request))
    guard report.user.caseInsensitiveCompare(username) == .orderedSame,
          report.timePeriod.year == parts[0], report.timePeriod.month == parts[1],
          report.timePeriod.day == parts[2] else { return [] }

    var reads = 0.0, total = 0.0
    for item in report.usageItems where item.isCopilotCredit {
      // The AI credit bill breaks out text input, cache reads, and cache writes as
      // separately priced quantities. Output and image tokens are different SKUs.
      guard let input = item.tokenInput, let read = item.tokenCacheRead, let write = item.tokenCacheWrite else { return [] }
      reads += Double(read)
      total += Double(input) + Double(read) + Double(write)
    }
    return [CacheHitRate(label: "Reported text billing · Today UTC", cachedInput: reads, totalInput: total)].compactMap { $0 }
  }

  func openCodeRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = cacheCredential(configuration, CredentialField.openCodeGoAPIKey) else { return [] }
    let url = URL(string: "https://opencode.ai/console/api/v2/usage/export?range=7d")!
    let export = try await data(for: bearerRequest(url, key: key, accept: "text/csv"))
    guard let counts = OpenCodeCacheExport.read(export, today: utcDay(now)) else { return [] }
    // The export can include Go, paid, and other connected subscriptions in the workspace.
    return [
      CacheHitRate(label: "Workspace · Today UTC", cachedInput: counts.today.cached, totalInput: counts.today.total),
      CacheHitRate(label: "Workspace · Last 7 days", cachedInput: counts.week.cached, totalInput: counts.week.total)
    ].compactMap { $0 }
  }

  func veniceRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = cacheCredential(configuration, CredentialField.veniceAPIKey) else { return [] }
    let url = URL(string: "https://api.venice.ai/api/v1/billing/usage-analytics?lookback=7d")!
    let report = try JSONDecoder().decode(VeniceTokenReport.self, from: await data(for: bearerRequest(url, key: key)))
    guard report.lookback == "7d" else { return [] }
    var reads = 0.0, total = 0.0
    for model in report.byModel where model.modelType == "LLM" && model.unitType == "tokens" {
      // Only a complete billing breakdown can establish zero cache reads. A
      // missing breakdown (e.g. a model with just one token type) cannot.
      guard let entries = model.breakdown, !entries.isEmpty, let modelTotal = model.totalUnits,
            Set(entries.map(\.type)).count == entries.count,
            entries.allSatisfy({ ["Input", "Cache Read", "Cache Write", "Output"].contains($0.type)
              && $0.units.isFinite && $0.units >= 0 && $0.units.rounded() == $0.units }),
            entries.reduce(0, { $0 + $1.units }) == modelTotal else { continue }
      for entry in entries where entry.type != "Output" {
        total += entry.units
        if entry.type == "Cache Read" { reads += entry.units }
      }
    }
    // Earned-credit usage is excluded by Venice from its billing analytics.
    return [CacheHitRate(label: "Billing breakdown · Last 7 days", cachedInput: reads, totalInput: total)].compactMap { $0 }
  }

  func clineRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = cacheCredential(configuration, CredentialField.clineAPIKey) else { return [] }
    let users = URL(string: "https://api.cline.bot/api/v1/users")!
    let profile = try JSONDecoder().decode(ClineCacheEnvelope<ClineCacheUser>.self,
      from: await data(for: bearerRequest(users.appendingPathComponent("me"), key: key)))
    guard profile.success, let id = profile.data?.id, !id.isEmpty, id.utf8.allSatisfy(isAccountIDByte) else { return [] }
    let url = users.appendingPathComponent(id).appendingPathComponent("usages")
      .appending(queryItems: [URLQueryItem(name: "limit", value: "100")])
    let page = try JSONDecoder().decode(ClineCacheEnvelope<ClineCachePage>.self,
      from: await data(for: bearerRequest(url, key: key)))
    guard page.success, let rows = page.data?.items else { return [] }
    var reads = 0.0, total = 0.0
    var included = Set<String>()
    for row in rows {
      // Personal transaction records may omit cache data for older models.
      // Count only observed pairs in this bounded sample; never convert missing to zero.
      guard let date = parseISO8601(row.createdAt), date <= now, now.timeIntervalSince(date) < 7 * 86_400,
            let read = row.cachedTokens, let input = row.promptTokens, input > 0,
            // The dashboard defines total as prompt + completion. Reconcile
            // the personal history row before treating its prompt count as inclusive.
            let totalTokens = row.totalTokens, let output = row.completionTokens,
            output <= totalTokens, totalTokens - output == input,
            read <= input, !row.id.isEmpty, included.insert(row.id).inserted else { continue }
      reads += Double(read)
      total += Double(input)
    }
    let label = "Recent calls · \(included.count) reporting in 7 days"
    return [CacheHitRate(label: label, cachedInput: reads, totalInput: total)].compactMap { $0 }
  }
}

private func bearerRequest(_ url: URL, key: String, accept: String = "application/json") -> URLRequest {
  var request = URLRequest(url: url)
  request.httpShouldHandleCookies = false
  request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
  request.setValue(accept, forHTTPHeaderField: "Accept")
  request.setValue("LLimit/0.1", forHTTPHeaderField: "User-Agent")
  return request
}

private func cacheCredential(_ configuration: ProviderRuntimeConfiguration, _ field: String) -> String? {
  guard let value = configuration.credentials[field]?.trimmingCharacters(in: .whitespacesAndNewlines),
        !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
  else { return nil }
  return value
}

private func isAccountIDByte(_ byte: UInt8) -> Bool {
  (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
}

private func utcDay(_ now: Date) -> String {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withFullDate]
  formatter.timeZone = TimeZone(secondsFromGMT: 0)
  return formatter.string(from: now)
}

private struct CopilotTokenReport: Decodable {
  struct Period: Decodable {
    let year: Int
    let month, day: Int?
  }
  struct Item: Decodable {
    let product, sku, unitType: String
    var isCopilotCredit: Bool {
      ["copilot", "copilot ai credits"].contains(product.lowercased()) &&
        ["ai credit", "copilot ai credits"].contains(sku.lowercased()) &&
        ["ai-credits", "credits"].contains(unitType.lowercased())
    }
    let tokenInput, tokenCacheRead, tokenCacheWrite: UInt64?
  }
  let timePeriod: Period
  let user: String
  let usageItems: [Item]
}

private struct VeniceTokenReport: Decodable {
  struct Model: Decodable {
    struct Entry: Decodable {
      let type: String
      let units: Double
    }
    let unitType: String
    let modelType: String?
    let totalUnits: Double?
    let breakdown: [Entry]?
  }
  let lookback: String
  let byModel: [Model]
}

private struct ClineCacheEnvelope<T: Decodable>: Decodable {
  let success: Bool
  let data: T?
}

private struct ClineCacheUser: Decodable { let id: String }
private struct ClineCachePage: Decodable {
  struct Row: Decodable {
    let id, createdAt: String
    let cachedTokens, promptTokens, totalTokens, completionTokens: UInt64?
  }
  let items: [Row]
}
