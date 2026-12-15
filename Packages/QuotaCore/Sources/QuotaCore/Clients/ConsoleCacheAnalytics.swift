import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension ProviderCacheAnalytics {
  func mimoRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    let cookies = try MiMoSessionCookies(header: configuration.credentials[CredentialField.mimoSessionCookies] ?? "")
    if let raw = configuration.credentials[CredentialField.mimoBrowserSession], !raw.isEmpty {
      guard try MiMoBrowserSession(serialized: raw).matches(cookies) else { throw ConsoleAnalyticsError.invalid }
    }
    // The console requests one whole calendar month at a time, using UTC day buckets.
    let week = AnalyticsWeek(now: now, zone: TimeZone(secondsFromGMT: 0)!)
    var daily = DailyCacheCounts()
    for month in Set([week.first.prefix(7), week.today.prefix(7)]).sorted() {
      var request = URLRequest(url: URL(string: "https://platform.xiaomimimo.com/api/v1/usage/token-plan/list")!)
      request.httpMethod = "POST"
      request.setValue(cookies.header, forHTTPHeaderField: "Cookie")
      request.setValue("UTC", forHTTPHeaderField: "x-timeZone")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: [
        "year": Int(month.prefix(4))!, "month": Int(month.suffix(2))!
      ])
      let envelope = try await parseJSONObject(from: data(for: request))
      guard [0, 200].contains(analyticsNumber(envelope["code"])),
            let rows = envelope["data"] as? [[String: Any]] else { throw ConsoleAnalyticsError.invalid }
      for row in rows {
        guard let rawDate = row["date"] as? String, let date = analyticsDay(rawDate),
              date.hasPrefix(month) else { throw ConsoleAnalyticsError.invalid }
        guard week.contains(date) else { continue }
        guard let model = nonEmptyString(row["model"])?.lowercased() else { throw ConsoleAnalyticsError.invalid }
        if model.contains("asr") || model.contains("tts") { continue }
        try daily.add(on: date, hits: row["inputHitToken"], misses: row["inputMissToken"])
      }
    }
    return daily.rates(for: week)
  }

  // Called only after quota refresh has verified the user ID with these same credentials.
  func longcatRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    guard nonEmptyString(configuration.credentials[CredentialField.longcatUserID]) != nil else { throw longcatReconnect }
    let header = try LongcatSessionCookies.verifiedHeader(configuration: configuration, now: now)
    let week = AnalyticsWeek(now: now, zone: .current)
    let origin = LongcatSignInPolicy.consoleOrigin
    var request = URLRequest(url: origin.appendingPathComponent("api/pay/quota/metering/token-usage/overview/details"))
    request.httpMethod = "POST"
    request.setValue(header, forHTTPHeaderField: "Cookie")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
    request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
    request.setValue(LongcatSignInPolicy.startURL.absoluteString, forHTTPHeaderField: "Referer")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["startDate": week.first, "endDate": week.today])
    let envelope = try await parseJSONObject(from: data(for: request))
    guard analyticsNumber(envelope["code"]) == 0,
          let payload = envelope["data"] as? [String: Any], let series = payload["series"] as? [[String: Any]]
    else { throw ConsoleAnalyticsError.invalid }
    var seen = Set<String>()
    var daily = DailyCacheCounts()
    for row in series {
      guard let day = row["date"] as? String, analyticsDay(day) == day,
            week.contains(day), seen.insert(day).inserted else { throw ConsoleAnalyticsError.invalid }
      for source in ["freeTokenPack", "paidTokenPack", "paygo"] {
        try daily.add(on: day, hits: row[source + "CacheHitTokens"], misses: row[source + "CacheMissTokens"])
      }
    }
    return daily.rates(for: week)
  }

  func lumoRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    let session = try LumoSession(credentials: configuration.credentials, now: now)
    let week = AnalyticsWeek(now: now, zone: TimeZone(secondsFromGMT: 0)!)
    let request = session.request(path: "ai/v1/usage/summary", query: [
      URLQueryItem(name: "From", value: week.first), URLQueryItem(name: "To", value: week.today),
      URLQueryItem(name: "Scope", value: "self"), URLQueryItem(name: "ClientType", value: "api")
    ])
    let envelope = try await parseJSONObject(from: data(for: request))
    guard analyticsNumber(envelope["Code"]) == 1000, let days = envelope["Days"] as? [[String: Any]] else {
      throw ConsoleAnalyticsError.invalid
    }
    var seen = Set<String>()
    var daily = DailyCacheCounts()
    for day in days {
      guard let date = day["Date"] as? String, week.contains(date), seen.insert(date).inserted,
            let rows = day["Usage"] as? [[String: Any]] else { throw ConsoleAnalyticsError.invalid }
      for row in rows where row["ClientType"] as? String == "api" {
        // Proton reports InputTokens net of the cached portion.
        try daily.add(on: date, hits: row["CachedInputTokens"] ?? 0, misses: row["InputTokens"])
      }
    }
    return daily.rates(for: week)
  }

  func codingPlanRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    let global = configuration.provider == .zai
    let credential = global ? CredentialField.zaiAPIKey : CredentialField.zhipuAPIKey
    guard let key = nonEmptyString(configuration.credentials[credential]),
          key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return [] }
    let host = global ? "api.z.ai" : "bigmodel.cn"
    let week = AnalyticsWeek(now: now, zone: TimeZone(identifier: "Asia/Shanghai")!)
    // The current and earlier plans have separate statistics routes. Both expose the
    // provider's token-based summary. Credit series must never be converted to token counts.
    for generation in ["token-usage", "credit-usage"] {
      var url = URLComponents()
      url.scheme = "https"
      url.host = host
      url.path = "/api/monitor/\(generation)/usage-detail"
      url.queryItems = [
        URLQueryItem(name: "startTime", value: week.first + " 00:00:00"),
        URLQueryItem(name: "endTime", value: week.today + " 23:59:59"),
        URLQueryItem(name: "type", value: "1"),
        URLQueryItem(name: "usageType", value: "MODEL")
      ]
      var request = URLRequest(url: url.url!)
      request.setValue(key, forHTTPHeaderField: "Authorization")
      let envelope: [String: Any]
      do {
        envelope = try await parseJSONObject(from: data(for: request))
      } catch let error as ProviderClientError where error.statusCode == 404 {
        continue
      }
      if let success = envelope["success"] as? Bool, !success { continue }
      guard analyticsNumber(envelope["code"]) == 200,
            let payload = envelope["data"] as? [String: Any],
            let modelUsage = payload["modelUsage"] as? [String: Any],
            let models = modelUsage["modelDataList"] as? [[String: Any]], !models.isEmpty else { continue }
      let summary = payload["summary"] as? [String: Any]
      let reported = (summary?["cacheHitRate"] as? [String: Any]).flatMap { analyticsNumber($0["value"]) }
      let times = modelUsage["xTime"] as? [String] ?? []
      let rates = try codingRates(models: models, times: times, reported: reported, week: week)
      if !rates.isEmpty { return rates }
    }
    return []
  }

  private func codingRates(models: [[String: Any]], times: [String], reported: Double?, week: AnalyticsWeek) throws -> [CacheHitRate] {
    var counts = DailyCacheCounts()
    var tokenTotal = 0.0
    var tokenHits = 0.0
    var hasInput = false
    var completeTokenSeries = true
    for model in models {
      if let hits = model["cachedInputTokensUsage"] as? [Any], let misses = model["uncachedInputTokensUsage"] as? [Any],
         !hits.isEmpty, hits.count == misses.count {
        for i in hits.indices {
          let hit = try analyticsCount(hits[i]), miss = try analyticsCount(misses[i])
          tokenHits += hit
          tokenTotal += hit + miss
          if times.count == hits.count, let day = analyticsDay(times[i]), week.contains(day) {
            counts.add(on: day, hits: hit, misses: miss)
          } else {
            completeTokenSeries = false
          }
        }
      } else {
        completeTokenSeries = false
        let creditCounts = [model["cachedInputCreditsUsage"], model["uncachedInputCreditsUsage"]]
        for case let values as [Any] in creditCounts {
          for value in values {
            guard let credits = analyticsNumber(value), credits >= 0 else { throw ConsoleAnalyticsError.invalid }
            if credits > 0 { hasInput = true }
          }
        }
      }
    }
    guard tokenTotal > 0 || hasInput else { return [] }
    let sevenDays: CacheHitRate?
    if let reported {
      sevenDays = CacheHitRate(label: "Last 7 days", fraction: reported)
    } else if completeTokenSeries {
      sevenDays = CacheHitRate(label: "Last 7 days", cachedInput: tokenHits, totalInput: tokenTotal)
    } else {
      sevenDays = nil
    }
    let today = completeTokenSeries ? counts.rate(on: week.today) : nil
    return [today, sevenDays].compactMap { $0 }
  }
}

private enum ConsoleAnalyticsError: Error { case invalid }

private struct AnalyticsWeek {
  let first: String
  let today: String
  private let days: Set<String>

  init(now: Date, zone: TimeZone) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = zone
    formatter.dateFormat = "yyyy-MM-dd"
    let dates = (0...6).map { formatter.string(from: calendar.date(byAdding: .day, value: -$0, to: now)!) }
    days = Set(dates)
    first = dates[6]
    today = dates[0]
  }

  func contains(_ day: String) -> Bool { days.contains(day) }
}

/// The consoles use yyyy-MM-dd calendar labels, sometimes followed by a time.
private func analyticsDay(_ value: String) -> String? {
  let bytes = Array(value.utf8.prefix(11))
  guard bytes.count >= 10, bytes[4] == 45, bytes[7] == 45,
        [0,1,2,3,5,6,8,9].allSatisfy({ (48...57).contains(bytes[$0]) }),
        bytes.count == 10 || bytes[10] == 32 || bytes[10] == 84 else { return nil }
  return String(value.prefix(10))
}

private func analyticsNumber(_ value: Any?) -> Double? {
  if let text = value as? String {
    guard let number = Double(text), number.isFinite else { return nil }
    return number
  }
  // For JSON numbers, parseNumeric rejects booleans and non-finite values.
  return (value as? NSNumber).flatMap(parseNumeric)
}

private func analyticsCount(_ value: Any?) throws -> Double {
  guard let count = analyticsNumber(value), count >= 0, count.rounded(.down) == count else {
    throw ConsoleAnalyticsError.invalid
  }
  return count
}

private struct DailyCacheCounts {
  private var totals: [String: (hits: Double, misses: Double)] = [:]

  mutating func add(on day: String, hits: Any?, misses: Any?) throws {
    add(on: day, hits: try analyticsCount(hits), misses: try analyticsCount(misses))
  }

  mutating func add(on day: String, hits: Double, misses: Double) {
    let prior = totals[day, default: (0, 0)]
    totals[day] = (prior.hits + hits, prior.misses + misses)
  }

  func rate(on day: String) -> CacheHitRate? {
    guard let counts = totals[day] else { return nil }
    return CacheHitRate(label: "Today", cachedInput: counts.hits, totalInput: counts.hits + counts.misses)
  }

  func rates(for week: AnalyticsWeek) -> [CacheHitRate] {
    let hits = totals.values.reduce(0) { $0 + $1.hits }
    let total = totals.values.reduce(0) { $0 + $1.hits + $1.misses }
    return [rate(on: week.today), CacheHitRate(label: "Last 7 days", cachedInput: hits, totalInput: total)].compactMap { $0 }
  }
}
