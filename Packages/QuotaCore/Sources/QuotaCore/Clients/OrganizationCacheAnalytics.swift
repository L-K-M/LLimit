import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let invalidReport = ProviderClientError(kind: .decoding, message: "The provider returned incomplete cache analytics.")

// Accept both the numeric schema and the decimal strings used in Mistral's reference responses.
private struct TokenCount: Decodable {
  let value: Double

  init(from decoder: Decoder) throws {
    let field = try decoder.singleValueContainer()
    if let number = try? field.decode(UInt64.self) {
      value = Double(number)
    } else if let number = UInt64(try field.decode(String.self)) {
      value = Double(number)
    } else {
      throw invalidReport
    }
  }
}

private struct InputTotals {
  var cached = 0.0
  var input = 0.0

  mutating func add(cached reads: Double, input tokens: Double) throws {
    guard reads >= 0, tokens >= reads else { throw invalidReport }
    cached += reads
    input += tokens
  }

  func rate(_ label: String) -> [CacheHitRate] {
    [CacheHitRate(label: label, cachedInput: cached, totalInput: input)].compactMap { $0 }
  }
}

private struct ReportPage<Row: Decodable>: Decodable {
  let data: [Row]
  let has_more: Bool
  let next_page: String?
}

private struct CompletionsBucket: Decodable {
  struct Result: Decodable {
    let input_cached_tokens: TokenCount
    let input_tokens: TokenCount
  }
  let results: [Result]
}

private struct ClaudeAnalyticsRow: Decodable {
  struct Usage: Decodable {
    let cache_read_input_tokens: TokenCount
    let total_tokens: TokenCount
    let output_tokens: TokenCount
  }
  let usage: Usage
}

private struct VibeAnalytics: Decodable {
  struct Row: Decodable {
    let input_tokens: TokenCount
    let cached_tokens: TokenCount
  }
  let consumed_tokens: [Row]
}

private func optionalKey(_ configuration: ProviderRuntimeConfiguration, field: String) throws -> String? {
  guard let key = configuration.credentials[field]?.trimmingCharacters(in: .whitespacesAndNewlines),
        !key.isEmpty else { return nil }
  guard key.utf8.allSatisfy({ (33...126).contains($0) }) else {
    throw ProviderClientError(kind: .notConfigured, message: "Check the analytics credential for whitespace or control characters.")
  }
  return key
}

// Seven complete UTC days work with both daily billing buckets and Claude's hour-aligned reports.
private func lastWeek(endingBefore now: Date) -> (start: Int, end: Int) {
  let day = 86_400
  let end = Int(floor(now.timeIntervalSince1970 / Double(day))) * day
  return (end - 7 * day, end)
}

private func analyticsRequest(_ url: URL, query: [URLQueryItem], headers: [String: String]) throws -> URLRequest {
  var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
  if !query.isEmpty {
    components?.queryItems = query
    let escaped = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    components?.percentEncodedQuery = escaped
  }
  guard let target = components?.url else { throw invalidReport }
  var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
  request.httpMethod = "GET"
  request.httpShouldHandleCookies = false
  request.setValue("application/json", forHTTPHeaderField: "Accept")
  for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
  return request
}

extension ProviderCacheAnalytics {
  func openAIRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = try optionalKey(configuration, field: CredentialField.openAIAnalyticsAdminKey) else { return [] }
    let period = lastWeek(endingBefore: now)
    let query = [URLQueryItem(name: "start_time", value: String(period.start)),
      URLQueryItem(name: "end_time", value: String(period.end)), URLQueryItem(name: "bucket_width", value: "1d"),
      URLQueryItem(name: "limit", value: "7")]
    let totals = try await organizationReport(
      url: URL(string: "https://api.openai.com/v1/organization/usage/completions")!,
      headers: ["Authorization": "Bearer " + key], query: query
    ) { (bucket: CompletionsBucket, totals: inout InputTotals) in
      for row in bucket.results {
        try totals.add(cached: row.input_cached_tokens.value, input: row.input_tokens.value)
      }
    }
    return totals.rate("API organization · previous 7 UTC days")
  }

  func anthropicRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = try optionalKey(configuration, field: CredentialField.anthropicAnalyticsAdminKey) else { return [] }
    let period = lastWeek(endingBefore: now)
    let formatter = ISO8601DateFormatter()
    let query = [URLQueryItem(name: "starting_at", value: formatter.string(from: Date(timeIntervalSince1970: Double(period.start)))),
      URLQueryItem(name: "ending_at", value: formatter.string(from: Date(timeIntervalSince1970: Double(period.end))))]
    let totals = try await organizationReport(
      url: URL(string: "https://api.anthropic.com/v1/organizations/analytics/usage")!,
      headers: ["x-api-key": key, "anthropic-version": "2026-10-21", "anthropic-beta": "analytics-usage-cost-2026-08-24"],
      query: query
    ) { (row: ClaudeAnalyticsRow, totals: inout InputTotals) in
      // The total includes uncached input, both cache-write durations, cache reads and output.
      let usage = row.usage
      try totals.add(cached: usage.cache_read_input_tokens.value, input: usage.total_tokens.value - usage.output_tokens.value)
    }
    return totals.rate("Claude organization · previous 7 UTC days")
  }

  private func organizationReport<Row: Decodable>(url: URL, headers: [String: String], query: [URLQueryItem],
    accumulate: (Row, inout InputTotals) throws -> Void) async throws -> InputTotals {
    var totals = InputTotals()
    var cursor: String?
    var visited = Set<String>()
    while true {
      try Task.checkCancellation()
      var params = query
      if let cursor { params.append(URLQueryItem(name: "page", value: cursor)) }
      let request = try analyticsRequest(url, query: params, headers: headers)
      let contents = try await data(for: request)
      let page = try JSONDecoder().decode(ReportPage<Row>.self, from: contents)
      for row in page.data { try accumulate(row, &totals) }
      if !page.has_more { return totals }
      // No grouping is requested. A seven-day report should normally fit on one page.
      guard let next = page.next_page, !next.isEmpty, visited.count < 16, visited.insert(next).inserted else {
        throw invalidReport
      }
      cursor = next
    }
  }

  func mistralRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard let key = try optionalKey(configuration, field: CredentialField.mistralAnalyticsAPIKey) else { return [] }
    let period = lastWeek(endingBefore: now)
    // The generated Admin API reference specifies /vibe/code/ and Bearer AdminApiKey.
    let request = try analyticsRequest(URL(string: "https://api.mistral.ai/v1/admin/analytics/vibe/code/usage/by_workspace")!,
      query: [URLQueryItem(name: "start_time", value: String(period.start)), URLQueryItem(name: "end_time", value: String(period.end))],
      headers: ["Authorization": "Bearer " + key])
    let report = try JSONDecoder().decode(VibeAnalytics.self, from: await data(for: request))
    var totals = InputTotals()
    for row in report.consumed_tokens { try totals.add(cached: row.cached_tokens.value, input: row.input_tokens.value) }
    return totals.rate("Vibe Enterprise organization · previous 7 UTC days")
  }
}
