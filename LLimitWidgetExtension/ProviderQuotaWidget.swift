import Foundation
import SwiftUI
import WidgetKit
import QuotaCore

// The provider tiles deliberately have NO widget-side configuration. The macOS
// "Edit Widget" flow proved unreliable across builds 7-13 (see BACKLOG.md), so
// account selection lives in LLimit's Settings instead: each numbered tile reads
// its slot assignment from the shared settings file, and the app reloads widget
// timelines whenever an assignment changes. Unassigned tiles auto-fill with the
// enabled accounts not pinned to any tile (AppSettings.providerTileAutoCandidates)
// and wear a #N badge, so placing tiles 1..N maps them 1:1 onto accounts with no
// setup and auto tiles never duplicate pinned ones.
//
// WidgetKit registers widget kinds at compile time, one type per kind — the slot
// count cannot be dynamic. Keep these types in sync with
// AppSettings.providerTileSlotCount.

struct ProviderTileSlot1Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 0, displayName: "Provider Tile 1")
  }
}

struct ProviderTileSlot2Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 1, displayName: "Provider Tile 2")
  }
}

struct ProviderTileSlot3Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 2, displayName: "Provider Tile 3")
  }
}

struct ProviderTileSlot4Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 3, displayName: "Provider Tile 4")
  }
}

struct ProviderTileSlot5Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 4, displayName: "Provider Tile 5")
  }
}

struct ProviderTileSlot6Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 5, displayName: "Provider Tile 6")
  }
}

struct ProviderTileSlot7Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 6, displayName: "Provider Tile 7")
  }
}

struct ProviderTileSlot8Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 7, displayName: "Provider Tile 8")
  }
}

struct ProviderTileSlot9Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 8, displayName: "Provider Tile 9")
  }
}

struct ProviderTileSlot10Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 9, displayName: "Provider Tile 10")
  }
}

struct ProviderTileSlot11Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 10, displayName: "Provider Tile 11")
  }
}

struct ProviderTileSlot12Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 11, displayName: "Provider Tile 12")
  }
}

struct ProviderTileSlot13Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 12, displayName: "Provider Tile 13")
  }
}

struct ProviderTileSlot14Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 13, displayName: "Provider Tile 14")
  }
}

struct ProviderTileSlot15Widget: Widget {
  var body: some WidgetConfiguration {
    providerTileConfiguration(slotIndex: 14, displayName: "Provider Tile 15")
  }
}

// configurationDisplayName/description MUST be plain, non-formatted text: an
// interpolated string literal becomes a LocalizedStringKey with format
// arguments, and WidgetKit fatal-errors on those when archiving the gallery
// metadata ("Formatted text for `configurationDisplayName` is not supported"),
// killing the whole extension. Hence literal per-slot names + Text(verbatim:).
private func providerTileConfiguration(
  slotIndex: Int,
  displayName: String
) -> some WidgetConfiguration {
  StaticConfiguration(
    kind: SharedConstants.providerSlotWidgetKinds[slotIndex],
    provider: ProviderTileTimelineProvider(slotIndex: slotIndex)
  ) { entry in
    ProviderQuotaTileView(entry: entry)
      .providerTileBackground(entry: entry)
      .widgetURL(entry.account.flatMap { ProviderTileDestination.account($0.id).url }
        ?? ProviderTileDestination.widgets.url)
  }
  .configurationDisplayName(Text(verbatim: displayName))
  .description(Text(verbatim: "Quota rings for one LLimit account. Assign accounts in LLimit's Settings → Widgets."))
  .supportedFamilies([.systemSmall])
  .contentMarginsDisabled()
}

/// The account a tile resolved for display.
struct ProviderTileSelection: Sendable {
  let id: String
  let displayName: String
  let provider: QuotaProvider
}

extension ProviderTileSelection {
  init(_ account: ProviderAccount) {
    self.init(
      id: account.id,
      displayName: account.resolvedDisplayName,
      provider: account.provider
    )
  }
}

/// How the tile's account was resolved, so the view can explain every state
/// instead of silently showing the wrong thing.
enum ProviderTileAccountState: Sendable {
  case configured
  /// Unassigned slot showing the Nth enabled account automatically.
  case autoSelected
  case accountDisabled
  case accountRemoved
  /// Unassigned slot whose number exceeds the enabled-account count.
  case awaitingAccount
  case noAccounts
}

private enum ProviderTileStatus: Equatable {
  case current
  case stale
  case repair(QuotaAccountRepair)

  var repair: QuotaAccountRepair? {
    guard case .repair(let repair) = self else { return nil }
    return repair
  }
}

private extension QuotaAccountRepair {
  var title: String {
    switch self {
    case .reconnect: return "Reconnect"
    case .finishSetup: return "Finish setup"
    }
  }
}

struct ProviderQuotaEntry: TimelineEntry {
  var date: Date
  let slotIndex: Int
  let account: ProviderTileSelection?
  let accountState: ProviderTileAccountState
  let usage: ProviderUsage?
  let failure: ProviderFailure?
  /// Effective style for the shown account: per-account override merged with
  /// the global style, same resolution as the dashboard widget.
  let style: WidgetStyleSettings
  let refreshIntervalMinutes: Int
  var needsSetup = false
  /// Which color-scheme variant this account wears (accountColorStep) — the
  /// rings double as the trend chart's legend, so tiles for different
  /// accounts must never share an exact scheme.
  var accountColorStep = 0
  var primaryHexColor: String?

  fileprivate var status: ProviderTileStatus {
    if let repair = QuotaAccountRepair(needsSetup: needsSetup, failureKind: failure?.kind) {
      return .repair(repair)
    }
    if let freshnessDeadline, date >= freshnessDeadline { return .stale }
    return .current
  }

  fileprivate var freshnessDeadline: Date? {
    guard let usage else { return nil }
    return QuotaFreshness.deadline(fetchedAt: usage.fetchedAt,
      refreshIntervalMinutes: refreshIntervalMinutes, metrics: displayedMetrics)
  }

  fileprivate var displayedMetrics: [UsageMetric] {
    guard let usage else { return [] }
    let rings = defaultRingMetrics(for: usage)
    return rings.isEmpty ? Array(usage.metrics.filter { $0.usageLine != nil }.prefix(3)) : rings
  }
}

struct ProviderTileTimelineProvider: TimelineProvider {
  let slotIndex: Int

  func placeholder(in context: Context) -> ProviderQuotaEntry {
    Self.sampleEntry(slotIndex: slotIndex, at: Date())
  }

  func getSnapshot(in context: Context, completion: @escaping (ProviderQuotaEntry) -> Void) {
    if context.isPreview {
      completion(Self.sampleEntry(slotIndex: slotIndex, at: Date()))
      return
    }
    completion(loadEntry(at: Date()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<ProviderQuotaEntry>) -> Void) {
    let now = Date()
    let entry = loadEntry(at: now)
    let refreshMinutes = min(max(entry.refreshIntervalMinutes, 15), 180)
    let refreshInterval = TimeInterval(refreshMinutes) * 60
    let nextRefresh = now.addingTimeInterval(refreshInterval)

    var entryDates: Set<Date> = [now, nextRefresh]
    var offset: TimeInterval = 5 * 60
    while offset < refreshInterval {
      entryDates.insert(now.addingTimeInterval(offset))
      offset += 5 * 60
    }
    if let deadline = entry.freshnessDeadline, deadline > now, deadline < nextRefresh {
      entryDates.insert(deadline)
    }
    let paceEnds = entry.displayedMetrics.compactMap { $0.paceWindow?.end }
    let refills = entry.usage?.metrics.compactMap(\.refillAt) ?? []
    for boundary in paceEnds + refills where boundary > now && boundary < nextRefresh {
      entryDates.insert(boundary)
    }
    let entries = entryDates.sorted().map { date in
      var datedEntry = entry
      datedEntry.date = date
      return datedEntry
    }
    completion(Timeline(entries: entries, policy: .after(nextRefresh)))
  }

  private func loadEntry(at date: Date) -> ProviderQuotaEntry {
    let settings = loadSettings()
    let allAccounts = settings.accounts
    let enabledAccounts = allAccounts.filter(\.isEnabled)

    let accountState: ProviderTileAccountState
    let effectiveAccount: ProviderAccount?
    let selection: ProviderTileSelection?

    if let assignedID = settings.providerTileAssignment(forSlot: slotIndex) {
      if let match = enabledAccounts.first(where: { $0.id == assignedID }) {
        accountState = .configured
        effectiveAccount = match
        selection = ProviderTileSelection(match)
      } else if let disabled = allAccounts.first(where: { $0.id == assignedID }) {
        accountState = .accountDisabled
        effectiveAccount = nil
        selection = ProviderTileSelection(disabled)
      } else {
        accountState = .accountRemoved
        effectiveAccount = nil
        selection = nil
      }
    } else {
      // Unassigned slot: auto-fill from the enabled accounts that are not
      // pinned to any tile, so auto tiles never duplicate pinned ones and
      // placing tiles 1..N covers all accounts without any configuration.
      let candidates = settings.providerTileAutoCandidates()
      let rank = settings.providerTileAutoRank(forSlot: slotIndex) ?? 0
      if candidates.indices.contains(rank) {
        accountState = .autoSelected
        effectiveAccount = candidates[rank]
        selection = ProviderTileSelection(candidates[rank])
      } else if enabledAccounts.isEmpty {
        accountState = .noAccounts
        effectiveAccount = nil
        selection = nil
      } else {
        accountState = .awaitingAccount
        effectiveAccount = nil
        selection = nil
      }
    }

    let snapshot = loadSnapshot()
    let usage = effectiveAccount.flatMap { account in
      snapshot?.providers.first(where: { $0.accountID == account.id && $0.provider == account.provider })
        ?? legacyUsage(for: account, in: snapshot, accounts: allAccounts)
    }
    let failure = effectiveAccount.flatMap { account in
      accountFailure(for: account, in: snapshot, accounts: allAccounts)
    }

    // Hoisted into typed locals: this construction once tripped the type
    // checker's per-expression budget on CI (Swift "unable to type-check
    // this expression in reasonable time").
    let style: WidgetStyleSettings = effectiveStyle(for: selection?.id, settings: settings)
    let refreshMinutes: Int = max(15, settings.refreshIntervalMinutes)
    let colorStep: Int = selection.map { accountColorStep(forAccountID: $0.id, in: allAccounts) } ?? 0
    let needsSetup = effectiveAccount.map { settings.widgetAccountIDsNeedingSetup.contains($0.id) } ?? false
    return ProviderQuotaEntry(
      date: date,
      slotIndex: slotIndex,
      account: selection,
      accountState: accountState,
      usage: usage,
      failure: failure,
      style: style,
      refreshIntervalMinutes: refreshMinutes,
      needsSetup: needsSetup,
      accountColorStep: colorStep,
      primaryHexColor: selection.flatMap { settings.primaryHexColor(for: $0.id) }
    )
  }

  private func loadSettings() -> AppSettings {
    guard
      let fileURL = try? SharedPaths.settingsFileURL(),
      let settings = try? SettingsStore(fileURL: fileURL).load()
    else {
      return .default
    }
    return settings
  }

  private func loadSnapshot() -> QuotaSnapshot? {
    guard let fileURL = try? SharedPaths.snapshotFileURL() else { return nil }
    return try? SnapshotStore(
      fileURL: fileURL,
      appGroupIdentifier: SharedConstants.appGroupIdentifier
    ).load()
  }

  private func legacyUsage(
    for account: ProviderAccount,
    in snapshot: QuotaSnapshot?,
    accounts: [ProviderAccount]
  ) -> ProviderUsage? {
    guard accounts.filter({ $0.provider == account.provider }).count == 1 else { return nil }
    return snapshot?.providers.first {
      $0.provider == account.provider && $0.accountID == account.provider.rawValue
    }
  }

  private func accountFailure(
    for account: ProviderAccount,
    in snapshot: QuotaSnapshot?,
    accounts: [ProviderAccount]
  ) -> ProviderFailure? {
    guard let failures = snapshot?.preferredFailures else { return nil }
    let key = QuotaAccountKey(provider: account.provider, accountID: account.id)
    if let exactMatch = failures[key] { return exactMatch }
    guard accounts.filter({ $0.provider == account.provider }).count == 1 else { return nil }
    return failures[QuotaAccountKey(provider: account.provider, accountID: account.provider.rawValue)]
  }

  private func effectiveStyle(for accountID: String?, settings: AppSettings) -> WidgetStyleSettings {
    guard let accountID else { return settings.widgetStyle }
    let override = settings.styleOverride(for: accountID)
    guard override.useCustomStyle else { return settings.widgetStyle }
    // Limit-kind colors are global identity — per-account overrides only
    // customize the background.
    return WidgetStyleSettings(
      backgroundHexColor: override.style.backgroundHexColor ?? settings.widgetStyle.backgroundHexColor,
      ringColors: override.style.ringColors,
      limitKindColors: settings.widgetStyle.limitKindColors,
      useTransparentBackground: override.style.useTransparentBackground
    )
  }

  private static func sampleEntry(slotIndex: Int, at date: Date) -> ProviderQuotaEntry {
    let account = ProviderTileSelection(id: "sample-zai", displayName: "Z.ai", provider: .zai)
    // Folded constants: integer-literal arithmetic in a Double context sends
    // the type checker into its pathological ambiguous-literal search — the
    // spelled-out sums repeatedly failed CI with "unable to type-check this
    // expression in reasonable time".
    let tokensReset: TimeInterval = 13_440 // 3h 44m
    let mcpReset: TimeInterval = 589_380 // 6d 19h 43m
    let metrics: [UsageMetric] = [
      UsageMetric(
        id: "tokens",
        label: "Token limit",
        remainingPercent: 82,
        resetAt: date.addingTimeInterval(tokensReset)
      ),
      UsageMetric(
        id: "mcp",
        label: "MCP monthly quota",
        remainingPercent: 64,
        resetAt: date.addingTimeInterval(mcpReset)
      )
    ]
    let usage = ProviderUsage(
      accountID: account.id,
      provider: .zai,
      title: account.displayName,
      metrics: metrics,
      fetchedAt: date
    )
    return ProviderQuotaEntry(
      date: date,
      slotIndex: slotIndex,
      account: account,
      accountState: .configured,
      usage: usage,
      failure: nil,
      style: WidgetStyleSettings(),
      refreshIntervalMinutes: 30,
      // Gallery previews cycle the scheme variants so slots visibly differ.
      accountColorStep: slotIndex % accountColorVariantCount
    )
  }
}

private struct ProviderQuotaTileView: View {
  let entry: ProviderQuotaEntry

  var body: some View {
    // The gradient container background is the tile's only frame; anything drawn
    // near the edge reads as a second border inside the system's rounded corner.
    Group {
      if
        let account = entry.account,
        let usage = entry.usage,
        !defaultRingMetrics(for: usage).isEmpty || usage.metrics.contains(where: { $0.usageLine != nil })
      {
        loadedContent(account: account, usage: usage)
      } else if let account = entry.account {
        unavailableContent(account: account, hasUsageWithoutPercentage: entry.usage != nil)
      } else {
        switch entry.accountState {
        case .accountRemoved:
          slotPlaceholder(
            symbol: "questionmark.circle",
            message: "Assigned account no longer exists — reassign in LLimit's Settings"
          )
        case .awaitingAccount:
          slotPlaceholder(
            symbol: "person.crop.circle.badge.plus",
            message: "No account left for this tile — lower-numbered tiles cover them all. Add an account or assign one in LLimit's Settings"
          )
        default:
          noAccountsContent
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilitySummary)
  }

  private func loadedContent(account: ProviderTileSelection, usage: ProviderUsage) -> some View {
    let status = entry.status
    let metrics = defaultRingMetrics(for: usage)
    let tints = ringTints(for: metrics, in: usage)
    let paces = status == .current ? metrics.map { pace(for: $0, in: usage) } : []
    let showsTokenQuota = usage.provider == .longcat
    let subscription = subscriptionMetric(in: usage)
    let refill = subscription.flatMap { subscriptionRefillDate(for: $0) }
    let footerMetrics = usage.provider == .venice
      ? usage.metrics.filter { $0.id == "daily-diem" || ($0.isVeniceSubscription && ($0.remainingPercent != nil || $0.refillAt != nil)) }
      : metrics
    let footerTints = usage.provider == .venice ? ringTints(for: footerMetrics, in: usage) : tints

    return VStack(spacing: 5) {
      if metrics.isEmpty {
        balanceContent(account: account, usage: usage, status: status)
          .padding(.top, entry.accountState == .autoSelected ? 14 : 0)
      } else {
        ProviderConcentricRings(
          metrics: metrics,
          name: account.displayName,
          tints: tints,
          paces: paces,
          showsTokenQuota: showsTokenQuota,
          subscriptionBalance: subscription.flatMap { subscriptionBalance(for: $0) },
          subscriptionPercent: subscription?.remainingPercent,
          status: status
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if status == .current {
          VStack(spacing: 2) {
            if let refill {
              veniceFooter(metrics: footerMetrics, tints: footerTints, refill: refill)
            } else {
              quotaFooter(metrics: footerMetrics, tints: footerTints, provider: usage.provider)
            }
            if showsTokenQuota, metrics.count == 1, let pace = paces.first ?? nil {
              Text(pace.phrase.capitalized)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
            }
          }
        }
      }

      switch status {
      case .current:
        EmptyView()
      case .stale:
        Label(updatedSummary(for: usage), systemImage: "clock")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.white.opacity(0.82))
          .lineLimit(1)
          .minimumScaleFactor(0.75)
          .frame(minHeight: 13)
      case .repair(let repair):
        repairFooter(repair)
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 13)
    .padding(.bottom, 12)
    .overlay(alignment: .topLeading) {
      // Number badge only while the tile is auto-mapped, so users can match
      // desktop tiles to the numbered rows in Settings → Widgets.
      HStack(spacing: 4) {
        if entry.accountState == .autoSelected {
          Text("#\(entry.slotIndex + 1) AUTO")
            .tracking(0.5)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.25), in: Capsule())
        }
        if metrics.contains(where: \.isPercentageEstimated) {
          Text(usage.provider == .venice ? "DIEM ESTIMATE" : "ESTIMATED")
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.25), in: Capsule())
        }
      }
      .font(.system(size: 7, weight: .bold))
      .foregroundStyle(.white.opacity(0.6))
      .padding(10)
      .accessibilityHidden(true)
    }
  }

  private func balanceContent(
    account: ProviderTileSelection, usage: ProviderUsage, status: ProviderTileStatus
  ) -> some View {
    VStack(alignment: .leading, spacing: status == .current ? 10 : 5) {
      VStack(alignment: .leading, spacing: 1) {
        Text(account.displayName)
          .font(.headline)
          .lineLimit(status == .current ? 2 : 1)
          .minimumScaleFactor(0.8)
        if status.repair != nil {
          Text("Last known").font(.caption2).foregroundStyle(.white.opacity(0.82))
        }
      }

      ForEach(Array(usage.metrics.filter { $0.usageLine != nil }.prefix(3))) { metric in
        VStack(alignment: .leading, spacing: 1) {
          Text(metric.label)
            .font(.system(size: 9))
            .foregroundStyle(.white.opacity(0.72))
            .lineLimit(1)
          Text(balanceLine(for: metric, provider: usage.provider, showsCountdown: status == .current))
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
          if status == .current, usage.provider == .venice, let refill = subscriptionRefillDate(for: metric) {
            refillCaption(Text(refill.formatted(date: .abbreviated, time: .standard)))
          }
          if status == .current, let expiry = expirySummary(for: metric, showsCountdown: false) {
            Text(expiry)
              .font(.caption2)
              .foregroundStyle(.white.opacity(0.72))
              .lineLimit(1)
          }
        }
        .opacity(status == .current ? 1 : 0.72)
      }
    }
    .foregroundStyle(.white)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  private func repairFooter(_ repair: QuotaAccountRepair) -> some View {
    HStack(spacing: 4) {
      Text(repair.title)
      Image(systemName: "arrow.up.right")
    }
    .font(.caption2.weight(.semibold))
    .foregroundStyle(Color(red: 0.27, green: 0.14, blue: 0.07))
    .lineLimit(1)
    .minimumScaleFactor(0.8)
    .padding(.horizontal, 8)
    .padding(.vertical, 3)
    .background(Color(red: 1, green: 0.89, blue: 0.69), in: Capsule())
  }

  private func updatedSummary(for usage: ProviderUsage) -> String {
    guard entry.date.timeIntervalSince(usage.fetchedAt) >= 60 else { return "Updated just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    let age = formatter.localizedString(for: usage.fetchedAt, relativeTo: entry.date)
    return "Updated \(age)"
  }

  private func unavailableContent(
    account: ProviderTileSelection,
    hasUsageWithoutPercentage: Bool
  ) -> some View {
    VStack(spacing: 7) {
      Image(systemName: unavailableSymbol(hasUsageWithoutPercentage: hasUsageWithoutPercentage))
        .font(.title2)
      Text(account.displayName)
        .font(.headline)
        .lineLimit(2)
        .multilineTextAlignment(.center)
      Text(unavailableMessage(hasUsageWithoutPercentage: hasUsageWithoutPercentage))
        .font(.caption2)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      if let repair = entry.status.repair {
        repairFooter(repair)
      }
    }
    .padding(16)
  }

  private func unavailableSymbol(hasUsageWithoutPercentage: Bool) -> String {
    switch entry.accountState {
    case .accountDisabled:
      return "pause.circle"
    default:
      if entry.status.repair != nil { return "person.crop.circle" }
      if entry.failure != nil { return "clock.arrow.circlepath" }
      return hasUsageWithoutPercentage ? "questionmark.circle" : "arrow.clockwise.circle"
    }
  }

  private func unavailableMessage(hasUsageWithoutPercentage: Bool) -> String {
    switch entry.accountState {
    case .accountDisabled:
      return "Account disabled in LLimit"
    default:
      if entry.failure != nil || entry.status.repair != nil { return "Quota unavailable" }
      return hasUsageWithoutPercentage ? "Quota percentage unavailable" : "Refresh in LLimit"
    }
  }

  private func slotPlaceholder(symbol: String, message: String) -> some View {
    VStack(spacing: 7) {
      Image(systemName: symbol)
        .font(.title2)
      Text("Tile \(entry.slotIndex + 1)")
        .font(.headline)
      Text(message)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(14)
  }

  private var noAccountsContent: some View {
    VStack(spacing: 7) {
      Image(systemName: "gauge.with.dots.needle.bottom.50percent")
        .font(.title2)
      Text("No accounts yet")
        .font(.headline)
      Text("Add an account in LLimit to fill this tile")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(16)
  }

  private func balanceLine(for metric: UsageMetric, provider: QuotaProvider, showsCountdown: Bool = true) -> String {
    let amount = provider == .venice && metric.isVeniceSubscription
      ? (subscriptionBalance(for: metric) ?? "")
      : (metric.usageLine ?? "")
    guard showsCountdown else { return amount }
    if provider == .venice, let refill = subscriptionRefillDate(for: metric) {
      return "\(amount) · \(refillCountdown(to: refill))"
    }
    if provider == .venice, metric.resetAt != nil {
      return "\(amount) · \(resetSummary(for: metric))"
    }
    return amount
  }

  private func subscriptionMetric(in usage: ProviderUsage) -> UsageMetric? {
    guard usage.provider == .venice else { return nil }
    return usage.metrics.first { $0.isVeniceSubscription && $0.usageLine != nil }
  }

  private func subscriptionRefillDate(for metric: UsageMetric) -> Date? {
    guard metric.isVeniceSubscription else { return nil }
    return metric.refillAt ?? metric.paceWindow?.end
  }

  private func veniceFooter(metrics: [UsageMetric], tints: [Color], refill: Date) -> some View {
    let balances = zip(metrics, tints).prefix(2).enumerated().reduce(Text("")) { row, element in
      let (index, (metric, tint)) = element
      let marker = Text(Image(systemName: index == 0 ? "circle" : "smallcircle.filled.circle"))
        .font(.system(size: 7, weight: .bold))
        .foregroundColor(tint)
      let separator = index == 0 ? "" : "  ·  "
      let balance = balanceLine(for: metric, provider: .venice, showsCountdown: false)
      return Text("\(row)\(separator)\(marker) \(balance)")
    }
    let sameYear = Calendar.current.isDate(refill, equalTo: entry.date, toGranularity: .year)
    let day = sameYear
      ? refill.formatted(.dateTime.day().month(.abbreviated))
      : refill.formatted(date: .numeric, time: .omitted)
    let time = refill.formatted(date: .omitted, time: .standard)

    return VStack(spacing: 2) {
      refillCaption(balances)
      refillCaption(Text("\(day) \(time) · \(refillCountdown(to: refill))"))
    }
  }

  private func refillCaption(_ caption: Text) -> some View {
    caption
      .font(.caption2.weight(.semibold))
      .monospacedDigit()
      .foregroundStyle(.white.opacity(0.72))
      .lineLimit(1)
      .minimumScaleFactor(0.65)
  }

  private func refillCountdown(to refill: Date) -> String {
    let seconds = refill.timeIntervalSince(entry.date)
    return seconds > 0 ? compactCountdown(seconds) : "refill due"
  }

  private func subscriptionBalance(for metric: UsageMetric) -> String? {
    if metric.id == VeniceWebSubscription.metricID { return metric.usedDisplay }
    // Retain sub-cent amounts and balances from snapshots saved before remainingAmount.
    guard let amount = metric.remainingAmount, amount.isFinite,
          amount == 0 || abs(amount) >= 0.01 else { return metric.usedDisplay }
    return amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
  }

  private func quotaFooter(metrics: [UsageMetric], tints: [Color], provider: QuotaProvider) -> some View {
    let showsTokenQuota = provider == .longcat
    let stacked = (showsTokenQuota || provider == .venice) && metrics.count > 1
    let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
    return layout {
      ForEach(Array(metrics.prefix(2).enumerated()), id: \.offset) { index, metric in
        let label = switch provider {
        case .longcat:
          [stacked ? tokenPercentage(metric) : nil, expirySummary(for: metric, showsCountdown: !stacked)]
            .compactMap { $0 }.joined(separator: " ")
        case .venice, .lumo:
          balanceLine(for: metric, provider: provider)
        default:
          resetSummary(for: metric)
        }
        if !label.isEmpty {
          if index > 0 && !stacked {
            Text("•")
              .foregroundStyle(.white.opacity(0.42))
          }
          HStack(spacing: 6) {
            Image(systemName: index == 0 ? "circle" : "smallcircle.filled.circle")
              .font(.system(size: 7, weight: .bold))
              .foregroundStyle(index < tints.count ? tints[index] : .white)
            Text(label)
              .font(.caption2.weight(.semibold))
              .monospacedDigit()
              .lineLimit(1)
              .minimumScaleFactor(0.75)
          }
        }
      }
    }
    .foregroundStyle(.white.opacity(0.72))
    .frame(height: stacked ? 28 : 13)
  }

  /// Each ring wears its metric's limit-kind identity color, resolved against
  /// the account's full metric list so the tile, the dashboard, and the trend
  /// chart always agree about which color a limit owns.
  private func ringTints(for metrics: [UsageMetric], in usage: ProviderUsage) -> [Color] {
    let metricColors = LimitKindColorScheme.colors(
      for: usage.metrics,
      colors: entry.style.limitKindColors,
      step: entry.accountColorStep,
      primaryHexColor: entry.primaryHexColor
    )

    return metrics.map { metric in
      guard let index = usage.metrics.firstIndex(of: metric) else {
        return LimitKindColorScheme.color(hex: entry.style.limitKindColors.hexColor(for: .other)) ?? .white
      }
      return metricColors[index]
    }
  }

  private func pace(for metric: UsageMetric, in usage: ProviderUsage) -> QuotaPace? {
    QuotaPace(metric: metric, provider: usage.provider, fetchedAt: usage.fetchedAt, now: entry.date)
  }

  private var accessibilitySummary: String {
    guard let account = entry.account else {
      switch entry.accountState {
      case .accountRemoved:
        return "LLimit provider tile \(entry.slotIndex + 1). The assigned account no longer exists. Reassign it in LLimit's settings."
      case .awaitingAccount:
        return "LLimit provider tile \(entry.slotIndex + 1). No account left for this tile; lower-numbered tiles cover them all. Add another account or assign one in LLimit's settings."
      default:
        return "LLimit provider quota. Add an account in LLimit."
      }
    }

    if entry.accountState == .accountDisabled {
      return "\(account.displayName). Account is disabled in LLimit."
    }

    guard let usage = entry.usage else {
      return unavailableAccessibilitySummary(account: account, hasUsageWithoutPercentage: false)
    }

    let metrics = defaultRingMetrics(for: usage)
    let readableMetrics: [UsageMetric]
    if metrics.isEmpty {
      readableMetrics = usage.metrics.filter { $0.usageLine != nil }
    } else if usage.provider == .venice {
      readableMetrics = usage.metrics.filter { $0.id == "daily-diem" || $0.isVeniceSubscription }
    } else {
      readableMetrics = metrics
    }
    guard !readableMetrics.isEmpty else {
      return unavailableAccessibilitySummary(account: account, hasUsageWithoutPercentage: true)
    }

    let status = entry.status
    let metricSummary = readableMetrics.map { metric in
      let quota: String
      if metric.isUnlimited {
        quota = "unlimited"
      } else if usage.provider == .longcat, let percent = tokenPercentage(metric) {
        quota = "\(percent) remaining"
      } else if let remaining = metric.remainingPercent {
        let percentage = "\(metric.isPercentageEstimated ? "estimated " : "")\(remaining) percent remaining"
        if [.venice, .lumo].contains(usage.provider), let amount = metric.usedDisplay {
          quota = "\(percentage), \(amount) remaining"
        } else {
          quota = percentage
        }
      } else {
        quota = metric.usageLine ?? "remaining quota unknown"
      }
      guard status == .current else { return "\(metric.label), \(quota)" }
      let paceSummary = pace(for: metric, in: usage).map { ", \($0.phrase)" } ?? ""
      let reset = metric.resetAt != nil || metric.resetIn != nil
        ? ", \(resetSummary(for: metric, expanded: true))" : ""
      let expiry = expirySummary(for: metric, expanded: true).map { ", \($0)" } ?? ""
      let refill = subscriptionRefillDate(for: metric).map {
        ", next refill \($0.formatted(date: .abbreviated, time: .standard)), \(refillCountdown(to: $0))"
      } ?? ""
      return "\(metric.label), \(quota)\(paceSummary)\(reset)\(expiry)\(refill)"
    }.joined(separator: ". ")

    switch status {
    case .current:
      let warning = usage.warning.map { " \($0)." } ?? ""
      return "\(account.displayName). \(metricSummary).\(warning)"
    case .stale:
      return "\(account.displayName). \(updatedSummary(for: usage)). Last known quota. \(metricSummary)."
    case .repair(let repair):
      return "\(account.displayName). \(repair.title) in LLimit. Last known quota. \(metricSummary)."
    }
  }

  private func unavailableAccessibilitySummary(
    account: ProviderTileSelection, hasUsageWithoutPercentage: Bool
  ) -> String {
    let message = unavailableMessage(hasUsageWithoutPercentage: hasUsageWithoutPercentage)
    let action = entry.status.repair.map { " \($0.title) in LLimit." } ?? ""
    return "\(account.displayName). \(message).\(action)"
  }

  private func expirySummary(for metric: UsageMetric, expanded: Bool = false, showsCountdown: Bool = true) -> String? {
    let date = metric.expiryDateLabel ?? metric.expiresAt?.formatted(.dateTime.month(.abbreviated).day())
    guard let date else { return nil }
    let label = expanded ? "expires on \(date)" : "Exp. \(date)"
    guard let interval = metric.expiresAt?.timeIntervalSince(entry.date) else { return label }
    guard interval.isFinite, interval > 0 else { return "Expired" }
    guard showsCountdown else { return label }
    let countdown = compactCountdown(interval)
    return expanded ? "\(label), in \(countdown)" : "\(label) · \(countdown)"
  }

  private func compactCountdown(_ interval: TimeInterval) -> String {
    let totalMinutes = Int(min(interval / 60, 525_600))
    let days = totalMinutes / 1_440
    let hours = (totalMinutes % 1_440) / 60
    let minutes = totalMinutes % 60
    if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
    if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
    return "\(minutes)m"
  }

  private func resetSummary(for metric: UsageMetric, expanded: Bool = false) -> String {
    if let resetAt = metric.resetAt {
      let interval = resetAt.timeIntervalSince(entry.date)
      guard interval.isFinite, interval > 0 else { return expanded ? "reset due" : "now" }
      let compact = compactCountdown(interval)
      return expanded ? "resets in \(compact)" : compact
    }

    let fallback = metric.resetIn?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let fallback, !fallback.isEmpty {
      return expanded ? "resets in \(fallback)" : fallback
    }
    return expanded ? "reset time unknown" : "--"
  }
}

private func tokenPercentage(_ metric: UsageMetric) -> String? {
  guard let fraction = metric.remainingFraction else { return nil }
  let percent = fraction.formatted(.percent.precision(.fractionLength(0...1)))
  return metric.isPercentageEstimated ? "≈\(percent)" : percent
}

private struct ProviderConcentricRings: View {
  let metrics: [UsageMetric]
  let name: String
  let tints: [Color]
  let paces: [QuotaPace?]
  let showsTokenQuota: Bool
  let subscriptionBalance: String?
  let subscriptionPercent: Int?
  let status: ProviderTileStatus

  var body: some View {
    GeometryReader { proxy in
      let side = min(proxy.size.width, proxy.size.height)
      let outer = metrics.first
      let inner = metrics.dropFirst().first
      let innerScale = subscriptionPercent == nil ? 0.62 : 0.68

      ZStack {
        if let outer {
          ProviderTileRing(
            metric: outer,
            color: tints.first ?? .white,
            lineWidth: max(9, side * 0.095),
            pace: paces.first ?? nil,
            hasFlatCaps: showsTokenQuota
          )
          .frame(width: side, height: side)
          .opacity(status == .current ? 1 : 0.56)
        }

        if let inner {
          ProviderTileRing(
            metric: inner,
            color: tints.dropFirst().first ?? .white,
            lineWidth: max(7, side * 0.08),
            pace: paces.dropFirst().first ?? nil,
            hasFlatCaps: showsTokenQuota
          )
          .frame(width: side * innerScale, height: side * innerScale)
          .opacity(status == .current ? 1 : 0.56)
        }

        VStack(spacing: 2) {
          Text(name)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 2)
            .lineLimit(subscriptionPercent == nil ? 2 : 1)
            .minimumScaleFactor(0.68)
            .multilineTextAlignment(.center)
          if let subscriptionBalance {
            Text(subscriptionPercent.map { "\($0)%" } ?? subscriptionBalance)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.white.opacity(0.85))
              .monospacedDigit()
              .lineLimit(1)
              .minimumScaleFactor(0.65)
          }
          if status.repair != nil {
            Text("Last known")
              .font(.caption2)
              .foregroundStyle(.white.opacity(0.82))
              .lineLimit(1)
              .minimumScaleFactor(0.75)
          } else if showsTokenQuota, inner == nil, let outer, let percent = tokenPercentage(outer) {
            Text("\(percent) left")
              .font(.caption.weight(.semibold))
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.85))
              .lineLimit(1)
              .minimumScaleFactor(0.75)
          }
        }
        .frame(width: side * (inner == nil ? 0.56 : innerScale - 0.14))
      }
      .frame(width: side, height: side)
      .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
    }
  }
}

private struct ProviderTileRing: View {
  let metric: UsageMetric
  let color: Color
  let lineWidth: CGFloat
  let pace: QuotaPace?
  let hasFlatCaps: Bool

  var body: some View {
    ZStack {
      Circle()
        .strokeBorder(Color.white.opacity(0.14), lineWidth: lineWidth)
      if progress > 0.001 {
        Circle()
          .trim(from: 0, to: progress)
          .stroke(
            AngularGradient(
              gradient: Gradient(colors: [color.opacity(0.55), color]),
              center: .center,
              startAngle: .degrees(0),
              endAngle: .degrees(360 * progress)
            ),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: hasFlatCaps ? .butt : .round, lineJoin: .round)
          )
          .rotationEffect(.degrees(-90))
          .shadow(color: color.opacity(0.45), radius: 2.5)
          .padding(lineWidth / 2)
      }
      if let pace {
        ProviderTileRingPaceTick(remainingFraction: pace.evenPaceRemainingFraction, lineWidth: lineWidth)
      }
    }
  }

  private var progress: CGFloat {
    if metric.isUnlimited { return 1 }
    return CGFloat(metric.remainingFraction ?? 0)
  }
}

/// A neutral notch marks even remaining quota without repainting the arc.
private struct ProviderTileRingPaceTick: View {
  let remainingFraction: Double
  let lineWidth: CGFloat

  private static let color = Color.white.opacity(0.9)
  private static let width: CGFloat = 2

  var body: some View {
    GeometryReader { proxy in
      let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
      let outerRadius = min(proxy.size.width, proxy.size.height) / 2
      let innerRadius = max(0, outerRadius - lineWidth)
      let fraction = min(max(remainingFraction, 0), 1)
      let angle = Angle.degrees(360 * fraction - 90).radians
      let dx = CGFloat(cos(angle))
      let dy = CGFloat(sin(angle))

      Path { path in
        path.move(to: CGPoint(x: center.x + dx * innerRadius, y: center.y + dy * innerRadius))
        path.addLine(to: CGPoint(x: center.x + dx * outerRadius, y: center.y + dy * outerRadius))
      }
      .stroke(Self.color, style: StrokeStyle(lineWidth: Self.width, lineCap: .butt))
      .shadow(color: .black.opacity(0.45), radius: 0.5)
    }
  }
}

private extension View {
  /// Honors the effective style like the dashboard widget: transparent wins,
  /// then a custom background color, then the provider-toned gradient.
  @ViewBuilder
  func providerTileBackground(entry: ProviderQuotaEntry) -> some View {
    if entry.style.useTransparentBackground {
      self.containerBackground(.clear, for: .widget)
    } else {
      self.containerBackground(for: .widget) {
        ProviderTileBackground(
          provider: entry.account?.provider,
          customHexColor: entry.style.backgroundHexColor
        )
      }
    }
  }
}

private struct ProviderTileBackground: View {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  let provider: QuotaProvider?
  let customHexColor: String?

  var body: some View {
    ContainerRelativeShape()
      .fill(
        LinearGradient(
          colors: palette,
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )
      )
      .overlay {
        ContainerRelativeShape()
          .fill(
            LinearGradient(
              colors: [
                Color.white.opacity(reduceTransparency ? 0.05 : 0.15),
                Color.clear,
                Color.black.opacity(0.16)
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
      }
  }

  private var palette: [Color] {
    // A configured background color replaces the provider tint; the gloss
    // overlay above still gives the flat color its dimensionality.
    if let customHexColor, let custom = Color(providerTileHex: customHexColor) {
      return [custom, custom]
    }

    switch provider {
    case .anthropic:
      return [Color(red: 0.72, green: 0.39, blue: 0.25), Color(red: 0.38, green: 0.21, blue: 0.16)]
    case .openAI:
      return [Color(red: 0.19, green: 0.36, blue: 0.34), Color(red: 0.08, green: 0.14, blue: 0.15)]
    case .gitHubCopilot:
      return [Color(red: 0.34, green: 0.24, blue: 0.62), Color(red: 0.12, green: 0.13, blue: 0.28)]
    case .zhipu:
      return [Color(red: 0.24, green: 0.45, blue: 0.74), Color(red: 0.16, green: 0.22, blue: 0.43)]
    case .zai:
      return [Color(red: 0.63, green: 0.44, blue: 0.27), Color(red: 0.35, green: 0.22, blue: 0.12)]
    case .kimi:
      return [Color(red: 0.52, green: 0.27, blue: 0.55), Color(red: 0.24, green: 0.13, blue: 0.30)]
    case .googleAntigravity:
      return [Color(red: 0.28, green: 0.48, blue: 0.75), Color(red: 0.25, green: 0.24, blue: 0.38)]
    case .devin:
      return [Color(red: 0.38, green: 0.36, blue: 0.62), Color(red: 0.17, green: 0.16, blue: 0.30)]
    case .metaMuse:
      return [Color(red: 0.10, green: 0.42, blue: 0.95), Color(red: 0.05, green: 0.18, blue: 0.45)]
    case .openCodeGo:
      return [Color(red: 0.35, green: 0.36, blue: 0.39), Color(red: 0.13, green: 0.14, blue: 0.16)]
    case .venice:
      return [Color(red: 0.28, green: 0.42, blue: 0.45), Color(red: 0.10, green: 0.20, blue: 0.24)]
    case .cline:
      return [Color(red: 0.20, green: 0.45, blue: 0.52), Color(red: 0.08, green: 0.20, blue: 0.25)]
    case .junie:
      return [Color(red: 0.27, green: 0.42, blue: 0.30), Color(red: 0.12, green: 0.17, blue: 0.15)]
    case .xiaomiMiMo:
      return [Color(red: 0.78, green: 0.45, blue: 0.18), Color(red: 0.45, green: 0.22, blue: 0.08)]
    case .minimax:
      return [Color(red: 0.55, green: 0.25, blue: 0.35), Color(red: 0.28, green: 0.12, blue: 0.18)]
    case .stepFun:
      return [Color(red: 0.30, green: 0.50, blue: 0.55), Color(red: 0.14, green: 0.25, blue: 0.30)]
    case .mistral:
      return [Color(red: 0.78, green: 0.45, blue: 0.18), Color(red: 0.45, green: 0.22, blue: 0.08)]
    case .longcat:
      return [Color(red: 0.45, green: 0.45, blue: 0.50), Color(red: 0.22, green: 0.22, blue: 0.28)]
    case .commandCode:
      return [Color(red: 0.35, green: 0.36, blue: 0.39), Color(red: 0.13, green: 0.14, blue: 0.16)]
    case .lumo:
      return [Color(red: 0.52, green: 0.27, blue: 0.55), Color(red: 0.24, green: 0.13, blue: 0.30)]
    case nil:
      return [Color(red: 0.32, green: 0.39, blue: 0.52), Color(red: 0.16, green: 0.2, blue: 0.29)]
    }
  }
}

private extension Color {
  init?(providerTileHex value: String) {
    var raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if raw.hasPrefix("#") { raw.removeFirst() }
    if raw.count == 3 || raw.count == 4 {
      raw = raw.map { "\($0)\($0)" }.joined()
    }
    guard (raw.count == 6 || raw.count == 8), let parsed = UInt64(raw, radix: 16) else {
      return nil
    }

    if raw.count == 6 {
      self = Color(
        red: Double((parsed >> 16) & 0xFF) / 255,
        green: Double((parsed >> 8) & 0xFF) / 255,
        blue: Double(parsed & 0xFF) / 255
      )
    } else {
      self = Color(
        red: Double((parsed >> 24) & 0xFF) / 255,
        green: Double((parsed >> 16) & 0xFF) / 255,
        blue: Double((parsed >> 8) & 0xFF) / 255,
        opacity: Double(parsed & 0xFF) / 255
      )
    }
  }
}
