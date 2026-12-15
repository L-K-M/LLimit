import XCTest
@testable import QuotaCore
@testable import LLimitdCore

final class StatusRendererTests: XCTestCase {
  func testCacheMissesAppearInDetailsWithoutAffectingQuotaStatus() throws {
    var value = snapshot(remaining: [90])
    value.providers[0].cacheHitRates = [try XCTUnwrap(CacheHitRate(label: "Today", fraction: 0))]
    let json = StatusRenderer.waybarJSON(snapshot: value, now: now)
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    XCTAssertEqual(object["percentage"] as? Int, 90)
    XCTAssertEqual(object["class"] as? String, "ok")
    XCTAssertTrue((object["tooltip"] as? String)?.contains("Cache hit rate (Today): 0.0%") == true)
    let accounts = try XCTUnwrap(object["accounts"] as? [[String: Any]])
    let rates = try XCTUnwrap(accounts.first?["cacheHitRates"] as? [[String: Any]])
    XCTAssertEqual(rates.first?["fraction"] as? Double, 0)
  }

  private let now = Date(timeIntervalSince1970: 1_700_000_000)

  private func snapshot(remaining: [Int], failures: [ProviderFailure] = []) -> QuotaSnapshot {
    QuotaSnapshot(
      generatedAt: now.addingTimeInterval(-300),
      providers: remaining.enumerated().map { index, percent in
        ProviderUsage(
          accountID: "account-\(index)",
          provider: .anthropic,
          title: "Claude \(index + 1)",
          metrics: [UsageMetric(id: "five-hour", label: "5-hour limit", remainingPercent: percent)],
          fetchedAt: now.addingTimeInterval(-300)
        )
      },
      failures: failures
    )
  }

  private func decodedWaybar(_ snapshot: QuotaSnapshot?) throws -> [String: Any] {
    let json = StatusRenderer.waybarJSON(snapshot: snapshot, now: now)
    let data = try XCTUnwrap(json.data(using: .utf8))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  func testWaybarJSONHasWaybarContractKeys() throws {
    let object = try decodedWaybar(snapshot(remaining: [73, 41]))

    XCTAssertEqual(object["text"] as? String, "Claude 1 73% · Claude 2 41%")
    XCTAssertEqual(object["class"] as? String, "ok")
    XCTAssertEqual(object["percentage"] as? Int, 41)
    XCTAssertNotNil(object["tooltip"])
    XCTAssertEqual((object["accounts"] as? [[String: Any]])?.count, 2)
  }

  // MARK: - Per-metric rows (consumed by the tray popup)

  func testAccountsCarryEveryMetricAsItsOwnRow() throws {
    let usage = ProviderUsage(
      accountID: "acct",
      provider: .anthropic,
      title: "Claude",
      metrics: [
        UsageMetric(id: "session", label: "Session", remainingPercent: 62, resetIn: "3h 12m"),
        UsageMetric(id: "weekly", label: "Weekly", remainingPercent: 8, resetIn: "4d 2h")
      ],
      fetchedAt: now
    )
    let object = try decodedWaybar(
      QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    )

    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])
    XCTAssertEqual(metrics.count, 2)
    XCTAssertEqual(metrics[0]["label"] as? String, "Session")
    XCTAssertEqual(metrics[0]["remainingPercent"] as? Int, 62)
    XCTAssertEqual(metrics[0]["resetIn"] as? String, "3h 12m")
    XCTAssertEqual(metrics[1]["label"] as? String, "Weekly")
    XCTAssertEqual(metrics[1]["remainingPercent"] as? Int, 8)
    // The headline stays the worst metric, so existing bars are unchanged.
    XCTAssertEqual(account["remainingPercent"] as? Int, 8)
  }

  func testUnlimitedMetricIsFlaggedAndOmitsRemainingPercent() throws {
    let usage = ProviderUsage(
      accountID: "acct",
      provider: .zhipu,
      title: "Zhipu AI",
      metrics: [UsageMetric(id: "plan", label: "Plan", isUnlimited: true)],
      fetchedAt: now
    )
    let object = try decodedWaybar(
      QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    )

    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metric = try XCTUnwrap((account["metrics"] as? [[String: Any]])?.first)
    XCTAssertEqual(metric["unlimited"] as? Bool, true)
    // Absent, not null: the tray uses plain key lookup.
    XCTAssertNil(metric["remainingPercent"])
    XCTAssertNil(metric["resetIn"])
    XCTAssertEqual(metric["usageLine"] as? String, "Unlimited")
  }

  func testMetricsAreEmittedForEveryAccount() throws {
    let object = try decodedWaybar(snapshot(remaining: [73, 41]))
    let accounts = try XCTUnwrap(object["accounts"] as? [[String: Any]])
    for account in accounts {
      XCTAssertEqual((account["metrics"] as? [[String: Any]])?.count, 1)
    }
  }

  func testWaybarClassFollowsLowestRemainingPercent() throws {
    XCTAssertEqual(try decodedWaybar(snapshot(remaining: [80]))["class"] as? String, "ok")
    XCTAssertEqual(try decodedWaybar(snapshot(remaining: [25]))["class"] as? String, "warning")
    XCTAssertEqual(try decodedWaybar(snapshot(remaining: [5]))["class"] as? String, "critical")
  }

  func testWaybarWithoutSnapshotIsEmpty() throws {
    let object = try decodedWaybar(nil)
    XCTAssertEqual(object["class"] as? String, "empty")
  }

  func testBalanceOnlyAccountShowsAmountsWithoutInventingPercentage() throws {
    let usage = ProviderUsage(
      accountID: "balance-account",
      provider: .venice,
      title: "Balance account",
      metrics: [
        UsageMetric(id: "daily-diem", label: "Daily DIEM remaining", usedDisplay: "12.50 DIEM"),
        UsageMetric(id: "usd-balance", label: "USD balance", usedDisplay: "$3.25")
      ],
      fetchedAt: now
    )
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    let object = try decodedWaybar(snapshot)

    XCTAssertEqual(object["text"] as? String,
                   "Balance account Daily DIEM remaining 12.50 DIEM / USD balance $3.25")
    XCTAssertNil(object["percentage"])
    XCTAssertEqual(object["class"] as? String, "ok")
    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    XCTAssertTrue(account["remainingPercent"] is NSNull)
    let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])
    XCTAssertTrue(metrics.allSatisfy { $0["remainingPercent"] == nil })
    XCTAssertEqual(metrics[1]["usageLine"] as? String, "$3.25")
    XCTAssertTrue(StatusRenderer.humanReadable(snapshot: snapshot, now: now)
      .contains("Daily DIEM remaining 12.50 DIEM · USD balance $3.25"))
  }

  func testLumoKeepsCreditAmountVisibleWithEstimatedPercentageOrInitialZero() throws {
    for amount in [0.0, 1.25] {
      let metric = UsageMetric(id: "credit-balance", label: "API balance", remainingPercent: amount > 0 ? 25 : nil,
        remainingAmount: amount, estimatedTotal: amount > 0 ? 5 : nil, usedDisplay: amount > 0 ? "1.25 credits" : "0 credits")
      let usage = ProviderUsage(provider: .lumo, title: "Lumo", metrics: [metric], fetchedAt: now)
      let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
      let object = try decodedWaybar(snapshot)
      XCTAssertTrue(StatusRenderer.humanReadable(snapshot: snapshot, now: now).contains(metric.usedDisplay!))
      let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
      let row = try XCTUnwrap((account["metrics"] as? [[String: Any]])?.first)
      XCTAssertEqual(row["remainingAmount"] as? Double, amount)
      if amount == 0 {
        XCTAssertNil(object["percentage"])
        XCTAssertTrue((object["text"] as? String)?.contains("0 credits") == true)
      } else {
        XCTAssertEqual(object["percentage"] as? Int, 25)
        XCTAssertEqual(object["estimated"] as? Bool, true)
      }
    }
  }

  func testCommandCodeBalancesStayVisibleWithAndWithoutSubscriptionWindows() throws {
    let balances = [
      UsageMetric(id: "monthly-credits", label: "Monthly plan credits", remainingAmount: 50, usedDisplay: "50 credits left"),
      UsageMetric(id: "purchased-credits", label: "Purchased credits", remainingAmount: 5, usedDisplay: "5 credits left"),
      UsageMetric(id: "free-credits", label: "Free credits", remainingAmount: 2, usedDisplay: "2 credits left")
    ]
    for hasWindows in [false, true] {
      let windows = hasWindows ? [UsageMetric(id: "five-hour", label: "5-hour plan credits", remainingPercent: 75),
                                 UsageMetric(id: "weekly", label: "Weekly plan credits", remainingPercent: 80)] : []
      let usage = ProviderUsage(accountID: "command-code", provider: .commandCode, title: "Command Code",
        metrics: windows + balances, fetchedAt: now)
      let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
      let object = try decodedWaybar(snapshot)
      let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
      let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])
      XCTAssertEqual(metrics.count, hasWindows ? 5 : 3)
      for (id, line) in [("monthly-credits", "50 credits left"), ("purchased-credits", "5 credits left"), ("free-credits", "2 credits left")] {
        let metric = try XCTUnwrap(metrics.first { $0["id"] as? String == id })
        XCTAssertNil(metric["remainingPercent"])
        XCTAssertEqual(metric["usageLine"] as? String, line)
        XCTAssertTrue(StatusRenderer.humanReadable(snapshot: snapshot, now: now).contains(line))
      }
      if hasWindows {
        XCTAssertEqual(object["percentage"] as? Int, 75)
      } else {
        XCTAssertNil(object["percentage"])
        XCTAssertTrue((object["text"] as? String)?.contains("50 credits left") == true)
      }
    }
  }

  func testEstimatedDailyBalanceIsMarkedInTextAndJSON() throws {
    let usage = ProviderUsage(
      accountID: "estimated-account", provider: .venice, title: "Venice",
      metrics: [UsageMetric(
        id: "daily-diem", label: "Daily DIEM remaining", remainingPercent: 50,
        remainingAmount: 20, estimatedTotal: 40, usedDisplay: "20.00 DIEM", resetIn: "3h"
      )],
      fetchedAt: now
    )
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    let object = try decodedWaybar(snapshot)

    XCTAssertEqual(object["text"] as? String, "Venice ≈50%")
    XCTAssertEqual(object["percentage"] as? Int, 50)
    XCTAssertEqual(object["estimated"] as? Bool, true)
    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metric = try XCTUnwrap((account["metrics"] as? [[String: Any]])?.first)
    XCTAssertEqual(account["estimated"] as? Bool, true)
    XCTAssertEqual(metric["estimated"] as? Bool, true)
    let expected = "Daily DIEM remaining ≈50% left (estimated) (resets in 3h)"
    XCTAssertTrue(StatusRenderer.humanReadable(snapshot: snapshot, now: now).contains(expected))
    XCTAssertTrue((object["tooltip"] as? String)?.contains(expected) == true)
  }

  func testOfficialPercentageHasNoEstimatedFlag() throws {
    let object = try decodedWaybar(snapshot(remaining: [73]))
    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metric = try XCTUnwrap((account["metrics"] as? [[String: Any]])?.first)

    XCTAssertNil(object["estimated"])
    XCTAssertNil(account["estimated"])
    XCTAssertNil(metric["estimated"])
    XCTAssertFalse((object["text"] as? String)?.contains("≈") == true)
    XCTAssertFalse((object["tooltip"] as? String)?.contains("estimated") == true)
  }

  func testNonHeadlineEstimateDoesNotMarkOfficialHeadline() throws {
    let usage = ProviderUsage(
      accountID: "mixed-account", provider: .venice, title: "Venice",
      metrics: [
        UsageMetric(id: "official", label: "Official", remainingPercent: 25),
        UsageMetric(id: "daily-diem", label: "Daily DIEM remaining", remainingPercent: 75,
                    estimatedTotal: 40)
      ],
      fetchedAt: now
    )
    let object = try decodedWaybar(QuotaSnapshot(generatedAt: now, providers: [usage], failures: []))
    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])

    XCTAssertEqual(object["text"] as? String, "Venice 25%")
    XCTAssertNil(object["estimated"])
    XCTAssertNil(account["estimated"])
    XCTAssertNil(metrics[0]["estimated"])
    XCTAssertEqual(metrics[1]["estimated"] as? Bool, true)
  }

  func testTopLevelEstimatedFlagFollowsLowestAccount() throws {
    var snapshot = snapshot(remaining: [25, 75])
    snapshot.providers[1].metrics[0].estimatedTotal = 100
    let object = try decodedWaybar(snapshot)
    let accounts = try XCTUnwrap(object["accounts"] as? [[String: Any]])

    XCTAssertEqual(object["text"] as? String, "Claude 1 25% · Claude 2 ≈75%")
    XCTAssertNil(object["estimated"])
    XCTAssertNil(accounts[0]["estimated"])
    XCTAssertEqual(accounts[1]["estimated"] as? Bool, true)
  }

  func testEstimatedFlagSurvivesEqualOfficialMinimum() throws {
    var snapshot = snapshot(remaining: [25, 25])
    snapshot.providers[1].metrics[0].estimatedTotal = 100
    let object = try decodedWaybar(snapshot)

    XCTAssertEqual(object["estimated"] as? Bool, true)
    XCTAssertEqual(object["percentage"] as? Int, 25)
  }

  func testEstimateWithoutPercentageDoesNotClaimEstimatedPercentage() {
    let metric = UsageMetric(id: "daily-diem", label: "Daily DIEM remaining",
                             estimatedTotal: 40, usedDisplay: "0.00 DIEM")
    let object = StatusRenderer.metricObject(metric)

    XCTAssertNil(object["remainingPercent"])
    XCTAssertNil(object["estimated"])
  }

  func testWaybarWithOnlyFailuresIsError() throws {
    let failed = QuotaSnapshot(
      generatedAt: now,
      providers: [],
      failures: [ProviderFailure(provider: .kimi, kind: .auth, message: "token expired")]
    )
    let object = try decodedWaybar(failed)
    XCTAssertEqual(object["class"] as? String, "error")
  }

  func testBalanceWarningReachesHumanAndJSONStatus() throws {
    let warning = "API key spending unavailable. Check its limits in Venice."
    let usage = ProviderUsage(
      accountID: "capped-key", provider: .venice, title: "Venice",
      metrics: [UsageMetric(id: "usd-balance", label: "USD balance", usedDisplay: "$5.00")],
      warning: warning, fetchedAt: now
    )
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    let object = try decodedWaybar(snapshot)

    XCTAssertEqual(object["class"] as? String, "warning")
    XCTAssertNil(object["percentage"])
    XCTAssertTrue(StatusRenderer.humanReadable(snapshot: snapshot, now: now).contains(warning))
    XCTAssertTrue((object["tooltip"] as? String)?.contains(warning) == true)
    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    XCTAssertEqual(account["warning"] as? String, warning)
  }

  func testWarningElevatesHealthyQuotaWithoutMaskingCriticalQuota() throws {
    for (remaining, expectedClass) in [(80, "warning"), (25, "warning"), (5, "critical")] {
      var snapshot = snapshot(remaining: [remaining])
      snapshot.providers[0].warning = "Account needs attention"
      let object = try decodedWaybar(snapshot)
      XCTAssertEqual(object["class"] as? String, expectedClass)
      XCTAssertEqual(object["percentage"] as? Int, remaining)
    }
  }

  func testEmptyWarningsDoNotChangeHealthyStatusOrJSONContract() throws {
    for warning in [nil, "", " \n "] as [String?] {
      var snapshot = snapshot(remaining: [80])
      snapshot.providers[0].warning = warning
      let object = try decodedWaybar(snapshot)
      XCTAssertEqual(object["class"] as? String, "ok")
      let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
      XCTAssertNil(account["warning"])
      XCTAssertFalse(StatusRenderer.humanReadable(snapshot: snapshot, now: now).contains("WARNING"))
    }
  }

  func testWaybarJSONIsValidAndCredentialFree() throws {
    let json = StatusRenderer.waybarJSON(snapshot: snapshot(remaining: [50]), now: now)
    XCTAssertFalse(json.contains("access_token"))
    XCTAssertFalse(json.contains("api_key"))
  }

  func testHumanReadableListsAccountsAndFailures() {
    let text = StatusRenderer.humanReadable(
      snapshot: snapshot(
        remaining: [73],
        failures: [ProviderFailure(provider: .kimi, kind: .rateLimit, message: "slow down")]
      ),
      now: now
    )

    XCTAssertTrue(text.contains("5 min ago"))
    XCTAssertTrue(text.contains("Claude 1: 5-hour limit 73% left"))
    XCTAssertTrue(text.contains("Kimi: ERROR slow down"))
  }

  func testClinePassHeadlineAndCreditBalanceShareOneLine() throws {
    // The headline is the constrained ClinePass window; the credit balance has
    // no percentage and must not become one.
    let usage = ProviderUsage(
      accountID: "cline-account", provider: .cline, title: "Cline",
      metrics: [
        UsageMetric(id: "five_hour", label: "5-hour remaining", remainingPercent: 75, usedDisplay: "25% used"),
        UsageMetric(id: "monthly", label: "Monthly remaining", remainingPercent: 20, usedDisplay: "80% used"),
        UsageMetric(id: "credit-balance", label: "Credit balance", usedDisplay: "$4.25")
      ],
      maxUsagePercent: 80, fetchedAt: now
    )
    let object = try decodedWaybar(QuotaSnapshot(generatedAt: now, providers: [usage], failures: []))

    XCTAssertEqual(object["text"] as? String, "Cline 20%")
    XCTAssertEqual(object["percentage"] as? Int, 20)
    XCTAssertEqual(object["class"] as? String, "warning")
    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])
    XCTAssertNil(metrics[2]["remainingPercent"])
    XCTAssertEqual(metrics[2]["usageLine"] as? String, "$4.25")
    XCTAssertTrue(StatusRenderer.humanReadable(snapshot: QuotaSnapshot(generatedAt: now, providers: [usage], failures: []), now: now)
      .contains("5-hour remaining 75% left · Monthly remaining 20% left · Credit balance $4.25"))
  }

  func testClineCreditOnlyAccountRendersAmountsWithoutInventingPercentage() throws {
    let usage = ProviderUsage(
      accountID: "cline-credits-only", provider: .cline, title: "Cline",
      metrics: [UsageMetric(id: "credit-balance", label: "Credit balance", usedDisplay: "$0.00")],
      warning: "No Cline credits left", fetchedAt: now
    )
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    let object = try decodedWaybar(snapshot)

    XCTAssertEqual(object["text"] as? String, "Cline Credit balance $0.00")
    XCTAssertNil(object["percentage"])
    XCTAssertEqual(object["class"] as? String, "warning")
    XCTAssertTrue(StatusRenderer.humanReadable(snapshot: snapshot, now: now).contains("No Cline credits left"))
  }

  func testHumanReadableWithoutSnapshotExplainsNextStep() {
    XCTAssertTrue(StatusRenderer.humanReadable(snapshot: nil, now: now).contains("llimit refresh"))
  }

  func testMistralTwoMonthlyMetrics() throws {
    let usage = ProviderUsage(
      accountID: "mistral-personal",
      provider: .mistral,
      title: "Mistral",
      metrics: [
        UsageMetric(id: "vibe-monthly", label: "Monthly Vibe credits", remainingPercent: 100, resetIn: "2d"),
        UsageMetric(id: "api-monthly", label: "Monthly API credits", remainingPercent: 96, resetIn: "2d")
      ],
      fetchedAt: now
    )
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    let object = try decodedWaybar(snapshot)

    XCTAssertEqual(object["text"] as? String, "Mistral 96%")
    XCTAssertEqual(object["percentage"] as? Int, 96)
    XCTAssertEqual(object["class"] as? String, "ok")

    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])
    XCTAssertEqual(metrics.count, 2)
    XCTAssertEqual(metrics[0]["label"] as? String, "Monthly Vibe credits")
    XCTAssertEqual(metrics[0]["remainingPercent"] as? Int, 100)
    XCTAssertEqual(metrics[1]["label"] as? String, "Monthly API credits")
    XCTAssertEqual(metrics[1]["remainingPercent"] as? Int, 96)

    let human = StatusRenderer.humanReadable(snapshot: snapshot, now: now)
    XCTAssertTrue(human.contains("Monthly Vibe credits"))
    XCTAssertTrue(human.contains("100%"))
    XCTAssertTrue(human.contains("Monthly API credits"))
    XCTAssertTrue(human.contains("96%"))
  }

  func testMistralSharedAllowanceRendersOneMonthlyMetric() throws {
    let usage = ProviderUsage(accountID: "mistral-personal", provider: .mistral, title: "Mistral",
      metrics: [UsageMetric(id: "shared-monthly", label: "Monthly shared allowance", remainingPercent: 44,
                            resetIn: "9d", detail: "56.0% used · USD 300.00 included")], fetchedAt: now)
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [usage], failures: [])
    let object = try decodedWaybar(snapshot)
    XCTAssertEqual(object["text"] as? String, "Mistral 44%")
    XCTAssertEqual(object["percentage"] as? Int, 44)
    XCTAssertEqual(object["class"] as? String, "ok")

    let account = try XCTUnwrap((object["accounts"] as? [[String: Any]])?.first)
    let metrics = try XCTUnwrap(account["metrics"] as? [[String: Any]])
    XCTAssertEqual(metrics.count, 1)
    XCTAssertEqual(metrics[0]["id"] as? String, "shared-monthly")
    XCTAssertEqual(metrics[0]["label"] as? String, "Monthly shared allowance")
    XCTAssertEqual(metrics[0]["remainingPercent"] as? Int, 44)

    let human = StatusRenderer.humanReadable(snapshot: snapshot, now: now)
    XCTAssertTrue(human.contains("Monthly shared allowance 44% left"))
    XCTAssertFalse(human.contains("Monthly Vibe"))
    XCTAssertFalse(human.contains("Monthly API"))
  }
}
