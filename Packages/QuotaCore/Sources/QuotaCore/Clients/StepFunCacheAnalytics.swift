import Foundation
import CoreFoundation

extension ProviderCacheAnalytics {
  func stepFunRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    let credentials = configuration.credentials
    // A Plan key takes precedence on quota refresh. Never mix another console
    // identity's history into that connection, or send the key to the console.
    guard (credentials[CredentialField.stepFunPlanKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !(credentials[CredentialField.stepFunSessionToken] ?? "").isEmpty else { return [] }

    let client = StepFunQuotaClient(httpClient: httpClient)
    if let pinned = credentials[CredentialField.stepFunUserID], !pinned.isEmpty {
      guard try await client.verifyIdentity(configuration: configuration, now: now) == pinned else { return [] }
    }
    // The web client uses milliseconds and an inclusive end timestamp.
    let end = Int64(floor(now.timeIntervalSince1970 / 3600)) * 3_600_000
    let start = end - 3_600_000
    let historyQuery: [String: Any] = [
      "startTime": String(start), "toTime": String(end - 1), "granularHour": 1,
      "mergeByTime": 0, "page": 1, "pageSize": 100
    ]
    let history = try await client.fetch(.planHistory, configuration: configuration, now: now,
      body: JSONSerialization.data(withJSONObject: historyQuery))
    guard let page = stepReport(history), let rows = page["records"] as? [[String: Any]],
          let count = stepCount(page["total"]), count == rows.count else { return [] }

    // The console expands only model_type 12. Its drilldown explicitly
    // displays cacheAmount as hits and inAmount - cacheAmount as misses.
    // https://platform.stepfun.com/_next/static/chunks/64227-78ad182682ccff0a.js
    let routes = rows.filter { stepCount($0["modelType"] ?? $0["model_type"]) == 12 }
    // A read per distinct routed-model group is required for a complete rate.
    // Avoid letting a large history page turn a periodic refresh into a burst.
    guard routes.count <= 8 else { return [] }
    var seen = Set<String>(), reads = 0.0, input = 0.0
    for row in routes {
      try Task.checkCancellation()
      guard let id = (row["modelId"] ?? row["model_id"]) as? String, !id.isEmpty, id.utf8.count <= 200,
            seen.insert(id).inserted,
            let from = stepCount(row["fromTime"] ?? row["from_time"]), let to = stepCount(row["toTime"] ?? row["to_time"]),
            from >= start, from < end, to >= from, to <= end else { return [] }
      let query: [String: Any] = [
        "uid": "0", "keyId": "0", "routeModelId": id, "fromTime": String(from), "toTime": String(to),
        "billingScene": "ROUTE_MODEL_BILLING_SCENE_STEP_PLAN"
      ]
      let detail = try await client.fetch(.routedModels, configuration: configuration, now: now,
        body: JSONSerialization.data(withJSONObject: query))
      guard let detailRows = stepReport(detail)?["records"] as? [[String: Any]], !detailRows.isEmpty else { return [] }
      for entry in detailRows {
        guard let total = stepCount(entry["inAmount"] ?? entry["in_amount"]),
              let cached = stepCount(entry["cacheAmount"] ?? entry["cache_amount"]), cached <= total else { return [] }
        input += Double(total)
        reads += Double(cached)
      }
    }
    return [CacheHitRate(label: "Routed models · Previous UTC hour", cachedInput: reads, totalInput: input)].compactMap { $0 }
  }
}

private func stepReport(_ data: Data) -> [String: Any]? {
  guard data.count <= 1024 * 1024,
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        StepFunQuotaClient.isOKStatus(object["status"]) else { return nil }
  return object
}

private func stepCount(_ raw: Any?) -> Int64? {
  let text: String
  if let string = raw as? String { text = string }
  else if let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { text = n.stringValue }
  else { return nil }
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
  return Int64(text)
}
