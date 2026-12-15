import Foundation
import SwiftUI
import AppKit
import WidgetKit
import ServiceManagement
import QuotaCore

struct ProviderAccountStatus: Identifiable, Hashable {
  let accountID: String
  let provider: QuotaProvider
  let available: Bool
  let enabled: Bool
  let detail: String

  var id: String { accountID }
}

struct CodexLoginPresentation: Identifiable {
  let id: UUID
  let accountID: String
  var title: String
  var message: String
  var authURL: URL?
  var isBusy: Bool
}

@MainActor
final class AppModel: ObservableObject {
  lazy var benchmarks = BenchmarkViewModel(model: self)
  private var benchmarkQuotaAttempts: [String: Date] = [:]
  @Published var refreshIntervalMinutes: Int = 30
  @Published var alertSettings: QuotaAlertSettings = QuotaAlertSettings()
  @Published var widgetStyle: WidgetStyleSettings = .default
  @Published var widgetBackgroundSettings: WidgetBackgroundSettings = .default
  @Published var widgetVisibility: WidgetVisibilitySettings = .default
  @Published var providerAccounts: [ProviderAccount] = []
  // A cold-start widget link waits for the accounts and saved snapshot to load.
  @Published private(set) var hasLoadedLocalState = false
  @Published var providerStyleSettings: [String: ProviderStyleSettings] = [:]
  /// Account ID per provider-tile widget slot; "" = automatic (Nth enabled account).
  @Published var providerTileSlots: [String] = []
  @Published var accountStatuses: [ProviderAccountStatus] = []
  @Published var snapshot: QuotaSnapshot?
  /// Recent slice of the local refresh history backing the dashboard sparklines.
  /// Publish derives this from append's archive; only bootstrap and purges reload.
  @Published private(set) var recentHistory: [QuotaSnapshot] = []
  private static let recentHistoryDays = 2
  @Published var statusMessage: String = ""
  @Published var isRefreshing = false
  @Published var launchAtLogin = false
  /// Credentials detected on this Mac from local AI tools, offered as one-click imports.
  /// This is a convenience only — imported accounts are fully owned and stored by LLimit.
  @Published var detectedCredentials: [DiscoveredCredential] = []
  /// Human-readable log of the last detection scan, shown in Settings to explain what
  /// was (or wasn't) found — including the macOS Keychain result for Claude.
  @Published var discoveryDiagnostics: [String] = []
  @Published private(set) var isScanningCredentials = false
  @Published private(set) var hasScannedCredentials = false
  @Published private(set) var discoveryImportMessage: String?
  @Published private(set) var credentialAutofillMessages: [String: String] = [:]
  private var discoveryRequestID = UUID()
  private var isExplicitDiscoveryRunning = false

  @Published var claudeTerminalSession: ClaudeTerminalSession?
  @Published private(set) var claudeAccountMessages: [String: String] = [:]
  @Published private var claudeRenewals: [String: UUID] = [:]
  private var claudeSessions: [String: ClaudeTerminalSession] = [:]
  private var claudeLoginProfiles: [String: ClaudeCodeProfile] = [:]
  private var claudeCredentialFailures: Set<String> = []
  private var claudeUsageReceipts: [String: ClaudeCodeUsageReceipt] = [:]
  private let claudeProfiles = ClaudeProfileService()
  private let claudeProcess = ClaudeCodeProcess()

  @Published var codexLogin: CodexLoginPresentation?
  @Published var mimoLogin: MiMoLoginSession?
  @Published var stepFunLogin: StepFunLoginSession?
  @Published var mistralLogin: MistralLoginSession?
  @Published var miniMaxLogin: MiniMaxLoginSession?
  @Published var balanceLogin: BalanceLoginSession?
  @Published var veniceLogin: VeniceLoginSession?
  @Published private(set) var veniceAccountMessages: [String: String] = [:]
  @Published private(set) var codexAccountMessages: [String: String] = [:]
  @Published private var codexBusyAccounts: Set<String> = []
  private var signInSkippedAccountIDs: Set<String> = []
  private var credentialEditRevisions: [String: UUID] = [:]
  private var benchmarkCredentialRevisions: [String: BenchmarkCredentialRevision] = [:]
  private var codexLoginHandles: [UUID: CodexLoginHandle] = [:]
  private var codexLoginIDs: [String: UUID] = [:]
  private var codexUsageReceipts: [String: (profile: UUID, fetchedAt: Date)] = [:]
  private let codexAccounts: CodexAccountService

  private let settingsStore: SettingsStore
  private let snapshotStore: SnapshotStore
  private let historyStore: QuotaHistoryStore
  private let refreshService: RefreshService
  private var cachedAppGroupSettingsStore: SettingsStore?
  private var cachedAppGroupSnapshotStore: SnapshotStore?
  private var cachedAppGroupHistoryStore: QuotaHistoryStore?
  private var autoRefreshTask: Task<Void, Never>?
  private var widgetReloadTask: Task<Void, Never>?
  private var hasBootstrapped = false
  private var configurationLoadFailed = false

  init() {
    let appSupportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let baseDirectory = appSupportDirectory.appendingPathComponent("LLimit", isDirectory: true)
    let urls: (settings: URL, snapshot: URL, history: URL) = (
      baseDirectory.appendingPathComponent(SharedConstants.settingsFileName),
      baseDirectory.appendingPathComponent(SharedConstants.snapshotFileName),
      baseDirectory.appendingPathComponent(SharedConstants.historyFileName)
    )

    let settingsStore = SettingsStore(fileURL: urls.settings)
    let snapshotStore = SnapshotStore(fileURL: urls.snapshot)
    let historyStore = QuotaHistoryStore(fileURL: urls.history)

    let codexAccounts = CodexAccountService(root: baseDirectory.appendingPathComponent("CodexProfiles", isDirectory: true))
    self.codexAccounts = codexAccounts
    self.settingsStore = settingsStore
    self.snapshotStore = snapshotStore
    self.historyStore = historyStore
    self.refreshService = RefreshService(
      coordinator: QuotaCoordinator.live(managedOpenAI: codexAccounts, veniceWeb: VeniceWebQuotaClient()),
      snapshotStore: snapshotStore
    )
    self.launchAtLogin = SMAppService.mainApp.status == .enabled

    // A coalesced settings write may still be pending when the app quits.
    // queue: nil runs the flush synchronously on the posting (main) thread —
    // willTerminate is posted inside terminate(), and an async hop to
    // OperationQueue.main is not guaranteed to drain before the process exits.
    terminationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.flushPendingConfigurationSave() }
    }
    // Flush on focus loss. Crashes and SIGKILL may skip both notifications.
    resignActiveObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willResignActiveNotification, object: nil, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.flushPendingConfigurationSave() }
    }

    Task { @MainActor [weak self] in
      await self?.bootstrap()
    }
  }

  deinit {
    if let terminationObserver {
      NotificationCenter.default.removeObserver(terminationObserver)
    }
    if let resignActiveObserver {
      NotificationCenter.default.removeObserver(resignActiveObserver)
    }
  }

  func bootstrap() async {
    guard !hasBootstrapped else { return }
    hasBootstrapped = true

    await loadConfiguration()
    reloadRecentHistory()

    do {
      snapshot = try loadSnapshotFromPreferredStore()
      reconcileSnapshotWithCurrentAccounts()
    } catch {
      statusMessage = "Could not load snapshot: \(error.localizedDescription)"
    }

    reloadAccountStatuses()
    hasLoadedLocalState = true
    if !configurationLoadFailed {
      let widgetSettings = currentSettings().redactedCredentials()
      if (try? appGroupSettingsStore()?.load()) != widgetSettings,
         syncSettingsToWidgetStore(widgetSettings) {
        reloadWidgetTimelines()
      }
    }
    restartAutoRefreshLoop()

    if shouldRefreshOnBootstrap() {
      await refreshNow()
    }
  }

  func loadConfiguration() async {
    let settings: AppSettings
    do {
      settings = try loadSettingsFromPreferredStore()
      configurationLoadFailed = false
    } catch {
      settings = .default
      configurationLoadFailed = true
      statusMessage = "Could not load settings. Using defaults. The existing file will not be overwritten."
    }

    refreshIntervalMinutes = settings.refreshIntervalMinutes
    alertSettings = settings.alertSettings
    quotaNotifications.updateSettings(alertSettings)
    widgetStyle = settings.widgetStyle
    widgetBackgroundSettings = settings.widgetBackgroundSettings
    widgetVisibility = settings.widgetVisibility
    providerAccounts = settings.accounts
    providerTileSlots = settings.providerTileSlots
    providerStyleSettings = Dictionary(
      uniqueKeysWithValues: providerAccounts.map { account in
        (account.id, settings.styleOverride(for: account.id))
      }
    )
    reloadAccountStatuses()
  }

  /// Pending coalesced save for high-frequency style mutations (color-picker
  /// drags, background wells). An explicit save supersedes it — the file always
  /// reflects current in-memory state. Account edits commit once via
  /// `commitAccountEdit` and save synchronously; they never coalesce.
  private var settingsSaveTask: Task<Void, Never>?
  private var terminationObserver: NSObjectProtocol?
  private var resignActiveObserver: NSObjectProtocol?
  private static let configurationSaveDelay: Duration = .milliseconds(400)

  private enum ConfigurationSaveTiming { case immediate, coalesced }

  /// Coalesced settings save for bindings that fire per drag event.
  /// Explicit actions keep calling saveConfiguration() directly.
  private func scheduleConfigurationSave() {
    settingsSaveTask?.cancel()
    settingsSaveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.configurationSaveDelay)
      guard !Task.isCancelled else { return }
      self?.saveConfiguration()
    }
  }

  private func flushPendingConfigurationSave() {
    guard settingsSaveTask != nil else { return }
    settingsSaveTask?.cancel()
    settingsSaveTask = nil
    saveConfiguration()
  }

  func saveConfiguration(showSuccessMessage: Bool = false) {
    settingsSaveTask?.cancel()
    settingsSaveTask = nil
    guard !configurationLoadFailed else {
      statusMessage = "Save blocked because the existing settings file could not be read. Fix or back up the file, then relaunch LLimit."
      return
    }

    do {
      let settings = currentSettings()

      try settingsStore.save(settings)
      let widgetSyncReady = syncSettingsToWidgetStore(settings.redactedCredentials())
      if widgetSyncReady {
        reloadWidgetTimelines()
      }
      if !widgetSyncReady {
        statusMessage = "Settings saved locally. Widget sync unavailable."
      } else if showSuccessMessage {
        statusMessage = "Configuration saved"
      }
    } catch {
      statusMessage = "Save failed: \(error.localizedDescription)"
    }
  }

  var refreshAvailability: RefreshAvailability {
    RefreshAvailability(isRefreshing: isRefreshing, accounts: providerAccounts, signingInAccountIDs: signingInAccountIDs)
  }

  private var signingInAccountIDs: Set<String> {
    codexBusyAccounts.union(mimoLogin.map { [$0.accountID] } ?? [])
      .union(stepFunLogin.map { [$0.accountID] } ?? [])
      .union(mistralLogin.map { [$0.accountID] } ?? [])
      .union(miniMaxLogin.map { [$0.accountID] } ?? [])
      .union(balanceLogin.map { [$0.accountID] } ?? [])
      .union(veniceLogin.map { [$0.accountID] } ?? [])
  }

  func benchmarkRevision(accountID: String) -> UUID? {
    let current = credentialEditRevisions[accountID]
    if let tracker = benchmarkCredentialRevisions[accountID] {
      return tracker.ownership(of: current)
    }
    return current
  }

  private func recordBenchmarkVerifiedRenewal(accountID: String, from previous: UUID?, to next: UUID) {
    benchmarkCredentialRevisions[accountID, default: BenchmarkCredentialRevision()]
      .recordVerifiedRenewal(from: previous, to: next)
  }

  func benchmarkUsage(accountID: String) async throws -> ProviderUsage {
    guard !isRefreshing else { throw BenchmarkError.busy }
    isRefreshing = true
    defer { isRefreshing = false }
    guard let selected = providerAccounts.first(where: { $0.id == accountID }) else { throw BenchmarkError.unavailableAccount }
    let lastObservation = snapshot?.providers.first(where: { $0.accountID == accountID && $0.provider == selected.provider })?.fetchedAt
    let delay = BenchmarkQuotaCadence.delay(provider: selected.provider, lastAttempt: benchmarkQuotaAttempts[accountID], lastObservation: lastObservation)
    if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    await refreshExpiringChatGPTTokens()
    await refreshExpiringStepFunSessions()
    let preparation = await prepareClaudeAccounts()
    guard let account = providerAccounts.first(where: { $0.id == accountID }), account.isEnabled,
          !signingInAccountIDs.contains(accountID),
          !preparation.failures.contains(where: { $0.accountID == accountID }) else { throw BenchmarkError.unavailableAccount }
    // Benchmark measurements must not poll other providers, some of which charge
    // for a quota probe. They also stay out of the shared dashboard history.
    benchmarkQuotaAttempts[accountID] = Date()
    let measurement = await QuotaCoordinator.live(managedOpenAI: codexAccounts).refresh(configurations: [account.runtimeConfiguration()], previousSnapshot: snapshot)
    guard measurement.failures.isEmpty, let usage = measurement.providers.first else { throw BenchmarkError.unavailableAccount }
    return usage
  }

  func refreshNow() async {
    guard !benchmarks.isRunning else { return }
    guard !isRefreshing else {
      return
    }

    isRefreshing = true
    defer { isRefreshing = false }

    await refreshExpiringChatGPTTokens()
    await refreshExpiringStepFunSessions()
    let preparation = await prepareClaudeAccounts()
    let claudeFailures = preparation.failures
    reloadAccountStatuses()

    // A sign-in owns only its account; siblings refresh and retain their own timestamps.
    let selection = RefreshSelection(
      configurations: runtimeConfigurations(), failedPreparation: Set(claudeFailures.map(\.accountID)),
      signingInAccountIDs: signingInAccountIDs)
    signInSkippedAccountIDs.formUnion(selection.skippedAccountIDs)
    let enabledConfigs = selection.fetched
    var provenance = RefreshProvenance(configurations: enabledConfigs, carriedConfigurations: selection.skipped,
                                       credentialRevisions: credentialEditRevisions)
    provenance.recordQueries(preparation.configurations, credentialRevisions: preparation.credentialRevisions)

    guard !enabledConfigs.isEmpty || !claudeFailures.isEmpty else {
      if selection.skippedAccountIDs.isEmpty {
        statusMessage = "No enabled provider accounts with complete credentials configured."
      }
      return
    }

    do {
      var refreshed = await refreshService.refresh(
        configurations: enabledConfigs, credentialFailures: claudeFailures, skippedAccountIDs: selection.skippedAccountIDs)
      // Preserve completed usage and real failures when cancellation arrives late.
      if Task.isCancelled, refreshed.providers.isEmpty, refreshed.failures.isEmpty { return }
      refreshed = validatedRefreshResults(refreshed, provenance: provenance)
      try refreshService.save(refreshed)
      let initiallySaved = refreshed
      recordClaudeUsage(in: refreshed, configurations: enabledConfigs)
      recordCodexUsage(in: refreshed, configurations: enabledConfigs)

      // Reactive recovery: if an enabled OpenAI account failed authentication (a token
      // revoked before its JWT exp, or a Codex rotation that landed mid-cycle), refresh
      // its token and retry — only the accounts we actually recovered, so healthy accounts
      // and the other providers aren't re-polled (Anthropic hard-rate-limits repeat pollers).
      let recovered = await recoverFailedOpenAITokens(in: refreshed, skipping: selection.skippedAccountIDs,
                                                     provenance: provenance)
      var retryConfigurations = recovered.configurations
      var retryRevisions = recovered.credentialRevisions
      for failure in refreshed.failures where failure.provider == .stepFun && failure.kind == .auth {
        guard let current = account(withID: failure.accountID),
              provenance.matchesQuery(current, credentialRevisions: credentialEditRevisions),
              await renewStepFunAccount(current), let renewed = account(withID: current.id) else { continue }
        retryConfigurations.append(renewed.runtimeConfiguration())
        retryRevisions[renewed.id] = credentialEditRevisions[renewed.id]
      }
      let renewedMiMo = await recoverFailedMiMoSessions(in: refreshed, provenance: provenance)
      provenance.recordQueries(renewedMiMo.configurations, credentialRevisions: renewedMiMo.credentialRevisions)
      let renewedSnapshot = QuotaSnapshot(generatedAt: Date(), providers: renewedMiMo.usages, failures: [])
      refreshed = refreshed.replacingResults(forAccountIDs: Set(renewedMiMo.configurations.map(\.accountID)),
        from: validatedRefreshResults(renewedSnapshot, provenance: provenance))
      let blockedClaudeIDs = Set(claudeFailures.map(\.accountID))
      for failure in refreshed.failures where failure.provider == .anthropic && failure.kind == .auth
        && !blockedClaudeIDs.contains(failure.accountID) {
        guard let current = account(withID: failure.accountID),
              provenance.matchesQuery(current, credentialRevisions: credentialEditRevisions) else { continue }
        let revision = credentialEditRevisions[current.id]
        let profile = ClaudeCodeProfile.profile(from: current.credentials)
        if await prepareClaudeAccount(id: failure.accountID, force: true) == nil,
           let account = account(withID: failure.accountID),
           account.provider == .anthropic, credentialEditRevisions[account.id] == revision,
           account.credentials[CredentialField.anthropicAccessToken]?.isEnvironmentReference != true,
           let preparedProfile = ClaudeCodeProfile.profile(from: account.credentials), preparedProfile == profile {
          retryConfigurations.append(account.runtimeConfiguration())
          retryRevisions[account.id] = revision
        }
      }
      if !retryConfigurations.isEmpty {
        let retryConfigs = retryConfigurations.filter { configuration in
          guard let current = account(withID: configuration.accountID), !codexAccountIsBusy(current.id) else { return false }
          return configuration.matchesCurrentAccount(current, expectedCredentialRevision: retryRevisions[current.id],
                                                      currentCredentialRevision: credentialEditRevisions[current.id])
            && configuration.provider.hasRequiredCredentials(configuration.credentials)
        }
        if !retryConfigs.isEmpty {
          let retriedIDs = Set(retryConfigs.map(\.accountID))
          provenance.recordQueries(retryConfigs, credentialRevisions: retryRevisions)
          // Merge stale-on-failure against the current snapshot so a still-failing retry
          // keeps the last-known usage, then splice only these accounts' results back in.
          let retrySnapshot = validatedRefreshResults(
            await refreshService.fetch(configurations: retryConfigs).mergingStaleUsage(from: refreshed), provenance: provenance)
          recordClaudeUsage(in: retrySnapshot, configurations: retryConfigs)
          recordCodexUsage(in: retrySnapshot, configurations: retryConfigs)
          refreshed = refreshed.replacingResults(forAccountIDs: retriedIDs, from: retrySnapshot)
        }
      }

      // Recovery suspends the cycle. Recheck every result and skipped carry
      // against its original ownership before snapshot, history and widgets.
      refreshed = validatedRefreshResults(refreshed, provenance: provenance)
      if refreshed != initiallySaved { try refreshService.save(refreshed) }
      publishSnapshot(refreshed)
    } catch {
      statusMessage = "Refresh failed: \(error.localizedDescription)"
    }
  }

  private func validatedRefreshResults(_ result: QuotaSnapshot, provenance: RefreshProvenance) -> QuotaSnapshot {
    provenance.validated(result, accounts: providerAccounts, credentialRevisions: credentialEditRevisions)
      .applyingVeniceSubscriptionAllowances(from: providerAccounts)
  }

  private func publishSnapshot(_ refreshed: QuotaSnapshot) {
    let now = Date()
    let archive: QuotaHistoryStore.Archive?
    let previous = snapshot
    do {
      archive = try historyStore.append(refreshed)
    } catch {
      print("[LLimit] Local history append failed: \(error.localizedDescription)")
      archive = nil
    }
    if let archive {
      recentHistory = QuotaHistoryStore.recent(archive.snapshots, days: Self.recentHistoryDays, now: now)
    }

    // Reuse append's decoded evidence; derived pace never becomes an observation.
    let refreshed = refreshed.applyingPaceEstimates(from: archive?.snapshots ?? [],
      accounts: providerAccounts, now: now, refreshInterval: TimeInterval(refreshIntervalMinutes * 60))
    do { try refreshService.save(refreshed) }
    catch { print("[LLimit] Paced snapshot save failed: \(error.localizedDescription)") }

    let widgetSyncReady = syncSnapshotToWidgetStore(refreshed)
    let historySyncReady = syncHistoryToWidgetStore(refreshed, archive: archive)

    if widgetSyncReady || historySyncReady {
      reloadWidgetTimelines()
    }

    snapshot = refreshed
    reloadAccountStatuses()
    let names = providerAccounts.map { ($0.id, $0.resolvedDisplayName) }
    quotaNotifications.updateSettings(alertSettings)
    quotaNotifications.submit(previous: previous, current: refreshed,
                              accountNames: Dictionary(names) { first, _ in first })

    if widgetSyncReady && historySyncReady {
      statusMessage = "Refreshed \(refreshed.providers.count) account(s), \(refreshed.failures.count) failure(s)"
    } else {
      statusMessage = "Refreshed \(refreshed.providers.count) account(s), \(refreshed.failures.count) failure(s). Widget sync partially unavailable."
    }
  }

  private lazy var quotaNotifications = QuotaNotifications.makeMonitor()

  /// Bind each successful result to the profile actually queried. A timestamp
  /// alone cannot distinguish an old imported login from its replacement.
  private func recordClaudeUsage(in result: QuotaSnapshot, configurations: [ProviderRuntimeConfiguration]) {
    for configuration in configurations where configuration.provider == .anthropic {
      let id = configuration.accountID
      guard !result.failures.contains(where: { $0.accountID == id }),
            let usage = result.providers.first(where: { $0.accountID == id }),
            let profile = ClaudeCodeProfile.profile(from: configuration.credentials) else {
        claudeUsageReceipts[id] = nil
        continue
      }
      claudeUsageReceipts[id] = ClaudeCodeUsageReceipt(profileID: profile.id, fetchedAt: usage.fetchedAt)
    }
  }

  /// A completed login needs fresh usage. Reuse a concurrent cycle's successful
  /// result only if it queried this new profile after login completed.
  private func refreshClaudeAccountAfterCurrentCycle(_ id: String, requestedAt: Date) async {
    while isRefreshing {
      do { try await Task.sleep(for: .seconds(1)) }
      catch { return }
    }
    guard !Task.isCancelled else { return }
    guard let account = account(withID: id), account.provider == .anthropic, account.isEnabled,
          let profile = ClaudeCodeProfile.profile(from: account.credentials) else { return }
    if snapshot?.failures.contains(where: { $0.accountID == id }) == false,
       claudeUsageReceipts[id]?.satisfies(profileID: profile.id, since: requestedAt) == true {
      return
    }
    isRefreshing = true
    defer { isRefreshing = false }
    let preparationRevision = credentialEditRevisions[id]
    let failure = await prepareClaudeAccount(id: id)
    var partial: QuotaSnapshot
    let configurations: [ProviderRuntimeConfiguration]
    let provenance: RefreshProvenance
    if let failure {
      configurations = [configurationAfterClaudePreparation(account, credentialRevision: preparationRevision)]
      var revisions: [String: UUID] = [:]
      revisions[id] = preparationRevision
      provenance = RefreshProvenance(configurations: configurations, credentialRevisions: revisions)
      partial = QuotaSnapshot(generatedAt: Date(), providers: [], failures: [failure])
    } else {
      guard let current = self.account(withID: id), current.isEnabled, current.provider == .anthropic,
            ClaudeCodeProfile.profile(from: current.credentials)?.id == profile.id,
            credentialEditRevisions[id] == preparationRevision else { return }
      configurations = [current.runtimeConfiguration()]
      provenance = RefreshProvenance(configurations: configurations, credentialRevisions: credentialEditRevisions)
      partial = await refreshService.fetch(configurations: configurations)
    }
    partial = validatedRefreshResults(partial.mergingStaleUsage(from: snapshot), provenance: provenance)
    recordClaudeUsage(in: partial, configurations: configurations)
    var refreshed = snapshot?.replacingResults(forAccountIDs: [id], from: partial) ?? partial
    refreshed.generatedAt = partial.generatedAt
    var saveFailed = false
    do { try refreshService.save(refreshed) }
    catch { saveFailed = true }
    publishSnapshot(refreshed)
    if saveFailed { statusMessage = "The Claude refresh result could not be saved locally. Check LLimit’s storage permissions." }
  }

  func reloadAccountStatuses() {
    accountStatuses = providerAccounts.map { account in
      let missing = account.missingCredentialLabels
      let codexFailure = CodexAccountProfile.isManaged(account.credentials)
        ? snapshot?.failures.first(where: { $0.accountID == account.id }) : nil
      let failed = claudeCredentialFailures.contains(account.id) || codexFailure != nil
      let pending = account.credentials[CredentialField.anthropicRenewalPending] != nil
      let needsRenewal = ClaudeCodeProfile.profile(from: account.credentials) != nil
        && account.credentials[CredentialField.anthropicAccessToken]?.isEnvironmentReference != true
        && ClaudeCodeProfile.readiness(for: ClaudeCodeProfile.credentials(from: account.credentials)) != .ready
      let detail: String
      if codexBusyAccounts.contains(account.id) {
        detail = "Connecting OpenAI…"
      } else if let codexFailure {
        detail = codexFailure.message
      } else if failed, let message = claudeAccountMessages[account.id] {
        detail = message
      } else if pending {
        detail = "Renewal needs verification. Reconnect if it does not finish."
      } else if needsRenewal {
        detail = "Credentials need renewal. Refresh this account."
      } else if missing.isEmpty {
        detail = account.isEnabled ? "Ready" : "Disabled"
      } else {
        detail = "Missing: \(missing.joined(separator: ", "))"
      }

      return ProviderAccountStatus(
        accountID: account.id,
        provider: account.provider,
        available: missing.isEmpty && !failed && !pending && !needsRenewal,
        enabled: account.isEnabled,
        detail: detail
      )
    }
  }

  @discardableResult
  func addProviderAccount(provider: QuotaProvider) -> ProviderAccount {
    let account = ProviderAccount(
      provider: provider,
      displayName: nextDisplayName(for: provider),
      isEnabled: true,
      credentials: provider.initialCredentials
    )

    providerAccounts.append(account)
    providerStyleSettings[account.id] = ProviderStyleSettings.defaultValue(
      for: account.id,
      provider: provider,
      fallbackStyle: widgetStyle
    )
    reloadAccountStatuses()
    saveConfiguration(showSuccessMessage: true)
    return account
  }

  func removeProviderAccount(accountID: String) {
    guard !isRefreshing, !claudeAccountIsBusy(accountID), !codexAccountIsBusy(accountID),
          let removedAccount = account(withID: accountID) else { return }
    if mimoLogin?.accountID == accountID { dismissMiMoLogin() }
    if stepFunLogin?.accountID == accountID { dismissStepFunLogin() }
    if mistralLogin?.accountID == accountID { dismissMistralLogin() }
    if miniMaxLogin?.accountID == accountID { dismissMiniMaxLogin() }
    if balanceLogin?.accountID == accountID { dismissBalanceLogin() }
    if veniceLogin?.accountID == accountID { dismissVeniceLogin() }
    var updated = currentSettings()
    updated.accounts.removeAll { $0.id == accountID }
    updated.providerStyleSettings.removeAll { $0.accountID == accountID }
    updated.providerTileSlots = updated.providerTileSlots.map { $0 == accountID ? "" : $0 }
    updated.widgetVisibility.trendHiddenAccountIDs.removeAll { $0 == accountID }
    let outcome: ClaudeCodeProfileRetirement.Outcome
    do {
      guard !configurationLoadFailed else { throw ClaudeProfileService.Failure.settingsUnavailable }
      let profile = ClaudeCodeProfile.profile(from: removedAccount.credentials)
      outcome = try ClaudeCodeProfileRetirement.commit(
        stored: removedAccount.credentials,
        refreshLocked: profile.map { claudeProfiles.isRefreshLocked($0) } ?? false,
        retain: { try claudeProfiles.retain($0) },
        commitAccountChange: { try settingsStore.save(updated) },
        deleteProfile: { try claudeProfiles.remove($0) })
    } catch {
      let message = "Could not remove this account safely. Check LLimit’s storage permissions and try again."
      claudeAccountMessages[accountID] = message
      statusMessage = message
      reloadAccountStatuses()
      return
    }
    if let codexProfile = CodexAccountProfile.profile(from: removedAccount.credentials) {
      // Account removal is already durable. A live or uncertain namespace stays
      // private and detached; never delete credentials underneath its writer.
      Task {
        if !(await codexAccounts.remove(codexProfile)) {
          statusMessage = "Account removed. Local OpenAI login cleanup is pending; credentials may still be stored on this Mac."
        }
      }
    }
    if removedAccount.provider == .venice, let profile = VeniceWebProfile.profile(from: removedAccount.credentials) {
      retireVeniceProfile(profile.id, accountID: accountID)
    }
    veniceAccountMessages[accountID] = nil
    codexAccountMessages[accountID] = nil
    codexUsageReceipts[accountID] = nil
    credentialEditRevisions[accountID] = nil
    benchmarkCredentialRevisions[accountID] = nil
    credentialAutofillMessages[accountID] = nil
    claudeSessions[accountID] = nil
    claudeAccountMessages[accountID] = nil
    claudeCredentialFailures.remove(accountID)
    claudeUsageReceipts[accountID] = nil
    providerAccounts = updated.accounts
    providerStyleSettings.removeValue(forKey: accountID)
    // Deleting the account is an explicit choice, so its tile slots fall back to
    // automatic (visibly badged on the tile) instead of a dead "reassign" state.
    providerTileSlots = updated.providerTileSlots
    widgetVisibility = updated.widgetVisibility
    reconcileSnapshotWithCurrentAccounts()
    purgeHistory(for: removedAccount)
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(updated.redactedCredentials()) { reloadWidgetTimelines() }
    statusMessage = outcome == .retained
      ? "Account removed. Local Claude login cleanup is pending; credentials may still be stored on this Mac."
      : "Account removed."
  }

  func moveProviderAccounts(fromOffsets offsets: IndexSet, toOffset destination: Int) {
    guard !configurationLoadFailed else {
      statusMessage = "Could not reorder accounts because the settings file could not be read. Relaunch LLimit after fixing the file."
      return
    }
    let reordered = reorderedAccounts(providerAccounts, fromOffsets: offsets, toOffset: destination)
    guard reordered != providerAccounts else { return }

    var settings = currentSettings()
    settings.accounts = reordered
    do {
      // Commit the display order before publishing it so a failed save leaves
      // the sidebar and menu bar aligned with the order restored on relaunch.
      try settingsStore.save(settings)
    } catch {
      statusMessage = "Could not save the account order. Check LLimit’s storage permissions and try again."
      return
    }
    providerAccounts = reordered
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(settings.redactedCredentials()) {
      reloadWidgetTimelines()
      statusMessage = "Account order saved."
    } else {
      statusMessage = "Account order saved locally. Widget sync unavailable."
    }
  }

  enum AccountMoveDirection { case up, down }

  func moveProviderAccount(_ accountID: String, direction: AccountMoveDirection) {
    guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else { return }
    let destination = direction == .up ? index - 1 : index + 2
    moveProviderAccounts(fromOffsets: IndexSet(integer: index), toOffset: destination)
  }

  // MARK: - Detect & import (convenience)

  /// Scans local AI tools for credentials you could import into a new LLimit account.
  /// Optional convenience so you don't have to hunt for tokens — nothing here is a
  /// runtime dependency; imported accounts are copied into LLimit and stored locally.
  func scanForDetectedCredentials(for provider: QuotaProvider? = nil) async -> CredentialDiscoveryResult? {
    guard !isExplicitDiscoveryRunning else { return nil }
    isExplicitDiscoveryRunning = true
    defer { isExplicitDiscoveryRunning = false }
    return await performCredentialScan(for: provider, interaction: .allowPrompts)
  }

  /// Opening Add Account reads supported tool logins off the main actor. A
  /// Keychain lookup waits for an explicit Scan Again action.
  func scanForDetectedCredentialsAutomatically() async {
    guard !isExplicitDiscoveryRunning else { return }
    _ = await performCredentialScan(interaction: .withoutPrompts)
  }

  private func performCredentialScan(for provider: QuotaProvider? = nil,
                                     interaction: LocalCredentialScanner.KeychainInteraction) async -> CredentialDiscoveryResult? {
    let requestID = UUID()
    discoveryRequestID = requestID
    isScanningCredentials = true
    defer {
      if discoveryRequestID == requestID { isScanningCredentials = false }
    }
    let result = await LocalCredentialScanner().discoverInBackground(for: provider, interaction: interaction)
    guard !Task.isCancelled, discoveryRequestID == requestID else { return nil }
    detectedCredentials = result.credentials
    discoveryDiagnostics = result.diagnostics
    hasScannedCredentials = true
    discoveryImportMessage = nil
    return result
  }

  /// Fills an existing account's credentials from a login detected on this Mac (the
  /// per-account "Auto-fill" action). Running this on demand also triggers the macOS
  /// Keychain prompt for Claude, which a background scan can't surface clearly.
  /// Returns true only when the detected login replaced authentication. Junie's
  /// account-owned credit allowance survives; false leaves credentials unchanged.
  @discardableResult
  func autofillCredentials(forAccountID accountID: String) async -> Bool {
    guard let original = account(withID: accountID) else { return false }
    credentialAutofillMessages[accountID] = nil
    let provider = original.provider
    let revision = credentialEditRevisions[accountID]
    guard acceptsCredentialAutofill(original) else { return false }

    guard let result = await scanForDetectedCredentials(for: provider) else {
      credentialAutofillMessages[accountID] = "The import was interrupted. Try again."
      return false
    }
    // A scan can wait on permission while the user edits, removes, or reconnects
    // an account. Never apply that result to changed authentication or an old index.
    guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }),
          providerAccounts[index].provider == provider,
          providerAccounts[index].credentials == original.credentials,
          credentialEditRevisions[accountID] == revision,
          acceptsCredentialAutofill(providerAccounts[index]) else {
      credentialAutofillMessages[accountID] = "The account changed while scanning. Try again."
      return false
    }

    guard let match = result.credentials.first(where: { $0.provider == provider }) else {
      statusMessage = "No \(provider.displayName) login detected on this Mac. Sign in to a supported tool, or paste the credentials manually."
      credentialAutofillMessages[accountID] = provider == .stepFun
        ? "No global personal Step Plan login found. Sign in with Step Code (step), then try again."
        : statusMessage
      return false
    }

    claudeAccountMessages[accountID] = nil
    claudeCredentialFailures.remove(accountID)
    let importedCredentials = providerAccounts[index].credentialsForImport(match.credentials)
    let outcome = updateAccount(accountID: accountID) { $0.credentials = importedCredentials }
    // Auto-fill uses the same committed replacement and revision boundary as typing.
    if case .rejected(let rejection) = outcome {
      statusMessage = rejection.message
      credentialAutofillMessages[accountID] = rejection.message
    }
    guard account(withID: accountID)?.credentials == importedCredentials else { return false }
    statusMessage = "Filled “\(providerAccounts[index].resolvedDisplayName)” from \(match.sourceLabel)."
    credentialAutofillMessages[accountID] = statusMessage
    return true
  }

  private func acceptsCredentialAutofill(_ account: ProviderAccount) -> Bool {
    !CodexAccountProfile.isManaged(account.credentials)
      && account.credentials[CredentialField.anthropicCredentialSource] != ClaudeCodeCredentialSource.managedProfile.rawValue
      && !codexAccountIsBusy(account.id) && !claudeAccountIsBusy(account.id)
      && stepFunLogin?.accountID != account.id
      && mistralLogin?.accountID != account.id
      && veniceLogin?.accountID != account.id
      && balanceLogin?.accountID != account.id
  }

  /// Creates a new LLimit-owned account pre-filled with a detected credential.
  @discardableResult
  func importAccount(from detected: DiscoveredCredential) -> ProviderAccount? {
    discoveryImportMessage = nil
    if let existing = providerAccounts.first(where: { detected.matchesStoredAccount($0) }) { return existing }
    guard !configurationLoadFailed else {
      discoveryImportMessage = "Accounts could not be loaded. Fix the settings file and relaunch LLimit before adding an account."
      return nil
    }
    guard detectedCredentials.contains(detected) else {
      discoveryImportMessage = "This detected login has changed. Choose Scan Again, then add it again."
      return nil
    }
    let name = detected.suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
    let account = ProviderAccount(
      provider: detected.provider,
      displayName: name.isEmpty ? nextDisplayName(for: detected.provider) : name,
      isEnabled: true,
      credentials: detected.credentials
    )

    let style = ProviderStyleSettings.defaultValue(
      for: account.id,
      provider: detected.provider,
      fallbackStyle: widgetStyle
    )
    var settings = currentSettings()
    settings.accounts.append(account)
    settings.providerStyleSettings.append(style)
    do { try settingsStore.save(settings) }
    catch {
      discoveryImportMessage = "Could not save this account. Check LLimit’s storage permissions, then try Add again."
      return nil
    }
    // Publish Added only after the owner-only settings file has been committed.
    settingsSaveTask?.cancel()
    settingsSaveTask = nil
    providerAccounts = settings.accounts
    providerStyleSettings[account.id] = style
    credentialEditRevisions[account.id] = UUID()
    reloadAccountStatuses()
    let widgetSyncReady = syncSettingsToWidgetStore(settings.redactedCredentials())
    if widgetSyncReady { reloadWidgetTimelines() }
    statusMessage = widgetSyncReady ? "Added \(account.resolvedDisplayName)"
      : "Added \(account.resolvedDisplayName) locally. Widget sync unavailable."
    return account
  }

  /// True when an existing account already holds the same token for this provider,
  /// so we can show "Added" instead of offering a duplicate import.
  func isDetectedCredentialImported(_ detected: DiscoveredCredential) -> Bool {
    providerAccounts.contains { detected.matchesStoredAccount($0) }
  }

  /// Prepares ChatGPT/Codex access tokens before a refresh: adopts the live tokens Codex
  /// maintains on disk, then refreshes anything still missing/expired. ChatGPT tokens
  /// expire hourly, so without this an imported OpenAI account 401s after ~an hour.
  ///
  /// OpenAI uses *rotating* refresh tokens — each refresh invalidates the previous one for
  /// sibling clients — so LLimit's one-time imported copy dies as soon as the Codex CLI
  /// refreshes (and vice-versa). Re-reading `~/.codex/auth.json` (matched by ChatGPT
  /// account id) and adopting Codex's current token keeps the two in sync instead of
  /// fighting over the grant.
  private func refreshExpiringChatGPTTokens() async {
    // Only enabled accounts: refreshing a disabled account would keep rotating the shared
    // Codex refresh token and log the user's Codex CLI out of an account they turned off.
    let openAIAccountIDs = providerAccounts.filter {
      $0.provider == .openAI && $0.isEnabled && !CodexAccountProfile.isManaged($0.credentials)
        && !codexBusyAccounts.contains($0.id)
    }.map(\.id)
    guard !openAIAccountIDs.isEmpty else { return }

    var didChange = false

    // 1. Adopt the freshest local Codex/OpenCode tokens first (Codex may have rotated).
    if adoptLiveOpenAITokens(forAccountIDs: openAIAccountIDs) {
      didChange = true
    }

    // 2. Refresh anything still missing or near expiry using the (possibly just-adopted)
    //    refresh token.
    for accountID in openAIAccountIDs {
      guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else { continue }
      let credentials = providerAccounts[index].credentials
      guard let refreshToken = credentials[CredentialField.openAIRefreshToken], !refreshToken.isEmpty else { continue }

      // Externally managed grants cannot be rotated back into their variables.
      if refreshToken.isEnvironmentReference
        || credentials[CredentialField.openAIAccessToken]?.isEnvironmentReference == true { continue }

      let access = credentials.resolvingEnvironmentReferences()[CredentialField.openAIAccessToken] ?? ""
      if !access.isEmpty, !ChatGPTOAuth.isAccessTokenExpired(access) { continue }

      if await refreshOpenAIAccount(id: accountID, refreshToken: refreshToken) {
        didChange = true
      }
    }

    if didChange {
      saveConfiguration()
    }
  }

  /// Adopts the live Codex/OpenCode tokens for the given accounts, matched by ChatGPT
  /// account id. Returns whether any account's credentials changed. Does not save.
  private func adoptLiveOpenAITokens(forAccountIDs accountIDs: [String]) -> Bool {
    let live = CredentialDiscovery().discover().credentials
      .filter { $0.provider == .openAI }
      .map(\.credentials)
    guard !live.isEmpty else { return false }

    var changed = false
    for accountID in accountIDs {
      guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else { continue }
      guard let updated = OpenAICredentialSync.adoption(
        for: providerAccounts[index].credentials,
        among: live,
        expiry: ChatGPTOAuth.accessTokenExpiry
      ) else { continue }
      providerAccounts[index].credentials = updated
      changed = true
    }
    return changed
  }

  /// Exchanges the stored refresh token for a fresh access token and persists the rotated
  /// tokens (in memory; caller saves). On failure — typically `invalid_grant` after Codex
  /// rotated the grant out from under us — re-reads the live Codex file and adopts its
  /// token as a last resort. Returns whether the account's credentials changed.
  @discardableResult
  private func refreshOpenAIAccount(id accountID: String, refreshToken: String) async -> Bool {
    guard let previous = account(withID: accountID)?.credentials,
          !CodexAccountProfile.isManaged(previous), !codexAccountIsBusy(accountID),
          !refreshToken.isEnvironmentReference,
          previous[CredentialField.openAIAccessToken]?.isEnvironmentReference != true else { return false }
    let revision = credentialEditRevisions[accountID]
    do {
      let result = try await ChatGPTOAuth.refresh(refreshToken: refreshToken)
      // A reconnect or credential edit must not be replaced by an older refresh.
      guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }),
            providerAccounts[index].credentials == previous,
            credentialEditRevisions[accountID] == revision else { return false }
      providerAccounts[index].credentials[CredentialField.openAIAccessToken] = result.accessToken
      if let newRefresh = result.refreshToken,
         previous[CredentialField.openAIRefreshToken]?.isEnvironmentReference != true {
        providerAccounts[index].credentials[CredentialField.openAIRefreshToken] = newRefresh
      }
      if let newAccountID = result.accountID,
         previous[CredentialField.openAIAccountID]?.isEnvironmentReference != true {
        providerAccounts[index].credentials[CredentialField.openAIAccountID] = newAccountID
      }
      return true
    } catch {
      print("[LLimit] ChatGPT token refresh failed: \(error.localizedDescription)")
      // Codex may have rotated the grant; re-read the live file and adopt if it changed.
      guard account(withID: accountID)?.credentials == previous,
            credentialEditRevisions[accountID] == revision else { return false }
      return adoptLiveOpenAITokens(forAccountIDs: [accountID])
    }
  }

  /// Reactive recovery for a ChatGPT access token that was revoked server-side before its
  /// JWT `exp` (logout, password change, refresh-token-family revocation): the proactive
  /// pass skips a not-yet-expired token, so such an account 401s every cycle. For each
  /// enabled OpenAI account that failed auth this cycle, first adopt a fresher live token;
  /// only if nothing fresher is on disk do we force a refresh (which rotates the grant).
  /// Capture each recovered login immediately: another recovery can suspend while
  /// the user changes it. Skipped failures belong to an earlier fetch.
  private func recoverFailedOpenAITokens(in snapshot: QuotaSnapshot, skipping skippedIDs: Set<String>,
                                        provenance: RefreshProvenance) async -> (configurations: [ProviderRuntimeConfiguration],
                                                                                credentialRevisions: [String: UUID]) {
    let failedIDs = snapshot.failures
      .filter { $0.provider == .openAI && $0.kind == .auth && !skippedIDs.contains($0.accountID) }
      .map(\.accountID)
    guard !failedIDs.isEmpty else { return ([], [:]) }

    var recovered: [ProviderRuntimeConfiguration] = []
    var revisions: [String: UUID] = [:]
    for accountID in failedIDs {
      guard
        let index = providerAccounts.firstIndex(where: { $0.id == accountID }),
        providerAccounts[index].provider == .openAI,
        providerAccounts[index].isEnabled,
        provenance.matchesQuery(providerAccounts[index], credentialRevisions: credentialEditRevisions),
        !codexAccountIsBusy(accountID),
        !CodexAccountProfile.isManaged(providerAccounts[index].credentials)
      else { continue }

      // Prefer adopting Codex's own fresher token — that recovers the account without
      // rotating the shared grant (which would log the Codex CLI out).
      if adoptLiveOpenAITokens(forAccountIDs: [accountID]) {
        recovered.append(providerAccounts[index].runtimeConfiguration())
        revisions[accountID] = credentialEditRevisions[accountID]
        continue
      }

      // Nothing fresher on disk: the stored token is genuinely bad, so force a refresh.
      let refreshToken = providerAccounts[index].credentials[CredentialField.openAIRefreshToken] ?? ""
      if !refreshToken.isEmpty, !refreshToken.isEnvironmentReference,
         providerAccounts[index].credentials[CredentialField.openAIAccessToken]?.isEnvironmentReference != true,
         await refreshOpenAIAccount(id: accountID, refreshToken: refreshToken) {
        if let current = account(withID: accountID) {
          recovered.append(current.runtimeConfiguration())
          revisions[accountID] = credentialEditRevisions[accountID]
        }
      }
    }

    if !recovered.isEmpty {
      saveConfiguration()
    }
    return (recovered, revisions)
  }

  // MARK: - Independent Codex accounts

  func connectMiniMaxAnalytics(_ accountID: String) {
    guard !isRefreshing, miniMaxLogin == nil, !configurationLoadFailed,
          let account = account(withID: accountID), account.provider == .minimax,
          account.hasRequiredCredentials else { return }
    signInSkippedAccountIDs.insert(accountID)
    let revision = credentialEditRevisions[accountID]
    miniMaxLogin = MiniMaxLoginSession(accountID: accountID,
      previousGroupID: account.credentials[CredentialField.minimaxAnalyticsGroupID]) { [weak self] attempt, token, group, expiry in
      try Task.checkCancellation()
      guard let self, self.miniMaxLogin?.id == attempt, !self.configurationLoadFailed,
            self.credentialEditRevisions[accountID] == revision else { throw CancellationError() }
      try self.saveMiniMaxAnalytics(accountID, token: token, groupID: group, expiry: expiry)
      self.dismissMiniMaxLogin()
    }
  }

  func dismissMiniMaxLogin() {
    guard let session = miniMaxLogin else { return }
    session.cancel()
    miniMaxLogin = nil
    catchUpAfterSignIn(session.accountID)
  }

  func disconnectMiniMaxAnalytics(_ accountID: String) {
    guard !isRefreshing, miniMaxLogin == nil, !configurationLoadFailed else { return }
    do {
      try saveMiniMaxAnalytics(accountID, token: nil, groupID: nil, expiry: nil)
      signInSkippedAccountIDs.insert(accountID)
      catchUpAfterSignIn(accountID)
    } catch {
      statusMessage = "Could not disconnect MiniMax analytics. Check LLimit’s storage permissions and try again."
    }
  }

  private func saveMiniMaxAnalytics(_ accountID: String, token: String?, groupID: String?, expiry: Date?) throws {
    guard let index = providerAccounts.firstIndex(where: { $0.id == accountID && $0.provider == .minimax }) else {
      throw CancellationError()
    }
    var settings = currentSettings()
    settings.accounts[index].credentials[CredentialField.minimaxAnalyticsSession] = token
    settings.accounts[index].credentials[CredentialField.minimaxAnalyticsGroupID] = groupID
    settings.accounts[index].credentials[CredentialField.minimaxAnalyticsExpiresAt] = expiry.map { String($0.timeIntervalSince1970) }
    try invalidateAccountSnapshot(for: accountID)
    try settingsStore.save(settings)
    providerAccounts[index].credentials = settings.accounts[index].credentials
    credentialEditRevisions[accountID] = UUID()
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(settings.redactedCredentials()) { reloadWidgetTimelines() }
  }

  func connectBalanceAccount(_ accountID: String) {
    guard !isRefreshing, balanceLogin == nil, !configurationLoadFailed,
          let provider = account(withID: accountID)?.provider,
          let service = BalanceLoginSession.Service(provider) else { return }
    signInSkippedAccountIDs.insert(accountID)
    let revision = credentialEditRevisions[accountID]
    balanceLogin = BalanceLoginSession(accountID: accountID, service: service) { [weak self] attemptID, browser in
      guard let self else { throw CancellationError() }
      try await self.finishBalanceLogin(attemptID: attemptID, accountID: accountID,
        originalRevision: revision, browser: browser)
    }
  }

  func dismissBalanceLogin() {
    guard let session = balanceLogin else { return }
    session.cancel()
    balanceLogin = nil
    catchUpAfterSignIn(session.accountID)
  }

  private func finishBalanceLogin(attemptID: UUID, accountID: String, originalRevision: UUID?,
                                  browser: BalanceLoginSession.Login) async throws {
    guard let attempt = balanceLogin, attempt.id == attemptID, let original = account(withID: accountID),
          original.provider == attempt.service.provider else { throw CancellationError() }
    var candidate = original.runtimeConfiguration()
    let credentials: [String: String]
    switch browser {
    case .longcat(let session):
      candidate.credentials = [CredentialField.longcatSessionCookies: session.cookieHeader,
        CredentialField.longcatBrowserSession: try session.encoded()]
      let connection = try await LongcatQuotaClient(httpClient: URLSessionHTTPClient())
        .verifiedConnection(configuration: candidate, now: Date())
      credentials = try session.credentials(userID: connection.userID)
    case .lumo(let session):
      credentials = session.credentials
      candidate.credentials = credentials
      _ = try await LumoQuotaClient(httpClient: URLSessionHTTPClient()).fetchUsage(configuration: candidate, now: Date())
    }
    try Task.checkCancellation()
    guard !configurationLoadFailed, balanceLogin?.id == attemptID,
          credentialEditRevisions[accountID] == originalRevision,
          let index = providerAccounts.firstIndex(where: { $0.id == accountID && $0.provider == original.provider }) else {
      throw CancellationError()
    }
    let previous = providerAccounts[index]
    if previous.credentials != credentials {
      // The observed denominator is bound to this authentication. Keep an old
      // login's baseline and trend from carrying over to its replacement.
      try invalidateAccountUsageAndHistory(for: previous)
    } else { try invalidateAccountSnapshot(for: accountID) }
    var settings = currentSettings()
    settings.accounts[index].credentials = credentials
    try settingsStore.save(settings)
    providerAccounts[index].credentials = credentials
    credentialEditRevisions[accountID] = UUID()
    balanceLogin?.webView.stopLoading()
    balanceLogin = nil
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(currentSettings().redactedCredentials()) { reloadWidgetTimelines() }
    catchUpAfterSignIn(accountID)
  }

  func connectVeniceAccount(_ accountID: String) {
    guard !isRefreshing, veniceLogin == nil, !configurationLoadFailed,
          account(withID: accountID)?.provider == .venice else { return }
    let revision = credentialEditRevisions[accountID]
    veniceAccountMessages[accountID] = nil
    signInSkippedAccountIDs.insert(accountID)
    veniceLogin = VeniceLoginSession(accountID: accountID) { [weak self] profileID, reading in
      guard let self, self.veniceLogin?.id == profileID,
            self.credentialEditRevisions[accountID] == revision else { throw CancellationError() }
      try self.saveVeniceConnection(VeniceWebProfile(id: profileID, userID: reading.userID), accountID: accountID)
      self.veniceLogin = nil
      self.catchUpAfterSignIn(accountID)
    }
  }

  func dismissVeniceLogin() {
    guard let session = veniceLogin else { return }
    session.cancel()
    veniceLogin = nil
    retireVeniceProfile(session.id, accountID: session.accountID)
    catchUpAfterSignIn(session.accountID)
  }

  func disconnectVeniceAccount(_ accountID: String) {
    guard !isRefreshing, veniceLogin?.accountID != accountID else { return }
    do {
      try saveVeniceConnection(nil, accountID: accountID)
      signInSkippedAccountIDs.insert(accountID)
      catchUpAfterSignIn(accountID)
    } catch {
      veniceAccountMessages[accountID] = "Could not disconnect Venice. Check LLimit’s storage permissions and try again."
    }
  }

  private func saveVeniceConnection(_ profile: VeniceWebProfile?, accountID: String) throws {
    guard !configurationLoadFailed,
          let index = providerAccounts.firstIndex(where: { $0.id == accountID && $0.provider == .venice }) else {
      throw CancellationError()
    }
    var settings = currentSettings()
    let old = VeniceWebProfile.profile(from: settings.accounts[index].credentials)
    if let old, let profile, old.userID != profile.userID {
      throw ProviderClientError(kind: .auth,
        message: "This is a different Venice account. Disconnect the existing web sign-in before connecting another.")
    }
    // The web login and API key are independent. Retain the observed daily
    // DIEM baseline so linking a subscription doesn't discard its estimate.
    if let current = try snapshotStore.load(policy: .recover) ?? snapshot {
      var updated = current.removingMetric(VeniceWebSubscription.metricID, forAccountID: accountID)
      updated.failures.removeAll { $0.accountID == accountID && $0.provider == .venice }
      if updated != current {
        try snapshotStore.save(updated)
        snapshot = updated
        if syncSnapshotToWidgetStore(updated) { reloadWidgetTimelines() }
      }
    }
    if profile == nil {
      try historyStore.remove(accountID: accountID, metricID: VeniceWebSubscription.metricID)
      reloadRecentHistory()
      do { try appGroupHistoryStore()?.remove(accountID: accountID, metricID: VeniceWebSubscription.metricID) }
      catch { invalidateAppGroupStores() }
    }
    settings.accounts[index].credentials[CredentialField.veniceWebProfile] = profile?.id.uuidString
    settings.accounts[index].credentials[CredentialField.veniceWebUserID] = profile?.userID
    try settingsStore.save(settings)
    settingsSaveTask?.cancel()
    settingsSaveTask = nil
    providerAccounts[index] = settings.accounts[index]
    credentialEditRevisions[accountID] = UUID()
    veniceAccountMessages[accountID] = nil
    if let old { retireVeniceProfile(old.id, accountID: accountID) }
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(settings.redactedCredentials()) { reloadWidgetTimelines() }
  }

  private func retireVeniceProfile(_ id: UUID, accountID: String) {
    Task { [weak self] in
      guard !(await VeniceWebBrowser.removeProfile(id)), let self else { return }
      let message = "Could not remove an old local Venice web sign-in."
      if self.account(withID: accountID) != nil { self.veniceAccountMessages[accountID] = message }
      else { self.statusMessage = message }
    }
  }

  func connectMistralAccount(_ accountID: String) {
    guard !isRefreshing, mistralLogin == nil, !configurationLoadFailed,
          account(withID: accountID)?.provider == .mistral else { return }
    signInSkippedAccountIDs.insert(accountID)
    let revision = credentialEditRevisions[accountID]
    mistralLogin = MistralLoginSession(accountID: accountID) { [weak self] attemptID, browser in
      guard let self else { throw CancellationError() }
      try await self.finishMistralLogin(attemptID: attemptID, accountID: accountID,
        originalRevision: revision, browser: browser)
    }
  }

  func dismissMistralLogin() {
    guard let session = mistralLogin else { return }
    session.cancel()
    mistralLogin = nil
    catchUpAfterSignIn(session.accountID)
  }

  private func finishMistralLogin(attemptID: UUID, accountID: String, originalRevision: UUID?,
                                  browser: MistralBrowserSession) async throws {
    guard mistralLogin?.id == attemptID, let original = account(withID: accountID),
          original.provider == .mistral else { throw CancellationError() }
    var candidate = original.runtimeConfiguration()
    // Explicit reconnect can select another identity. The server must identify
    // the user and active organization before this login replaces the old one.
    candidate.credentials = try browser.credentials(userID: "", organizationID: "")
    let connection = try await MistralQuotaClient(httpClient: URLSessionHTTPClient())
      .verifiedConnection(configuration: candidate, now: Date())
    var credentials = try browser.credentials(userID: connection.userID, organizationID: connection.organizationID)
    if original.credentials[CredentialField.mistralOrganizationID] == connection.organizationID {
      credentials[CredentialField.mistralAnalyticsAPIKey] = original.credentials[CredentialField.mistralAnalyticsAPIKey]
    }
    try Task.checkCancellation()
    guard !configurationLoadFailed, mistralLogin?.id == attemptID,
          credentialEditRevisions[accountID] == originalRevision,
          let index = providerAccounts.firstIndex(where: { $0.id == accountID && $0.provider == .mistral }) else {
      throw CancellationError()
    }
    let previous = providerAccounts[index]
    if previous.credentials[CredentialField.mistralUserID] != connection.userID
      || previous.credentials[CredentialField.mistralOrganizationID] != connection.organizationID {
      try invalidateAccountUsageAndHistory(for: previous)
    } else { try invalidateAccountSnapshot(for: accountID) }
    var settings = currentSettings()
    settings.accounts[index].credentials = credentials
    try settingsStore.save(settings)
    providerAccounts[index].credentials = credentials
    credentialEditRevisions[accountID] = UUID()
    mistralLogin?.webView.stopLoading()
    mistralLogin = nil
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(currentSettings().redactedCredentials()) { reloadWidgetTimelines() }
    catchUpAfterSignIn(accountID)
  }

  func connectStepFunAccount(_ accountID: String) {
    guard !isRefreshing, stepFunLogin == nil, !configurationLoadFailed,
          account(withID: accountID)?.provider == .stepFun else { return }
    signInSkippedAccountIDs.insert(accountID)
    let revision = credentialEditRevisions[accountID]
    stepFunLogin = StepFunLoginSession(accountID: accountID) { [weak self] attemptID, browser in
      guard let self else { throw CancellationError() }
      try await self.finishStepFunLogin(attemptID: attemptID, accountID: accountID,
        originalRevision: revision, browser: browser)
    }
  }

  func dismissStepFunLogin() {
    guard let session = stepFunLogin else { return }
    session.cancel()
    stepFunLogin = nil
    catchUpAfterSignIn(session.accountID)
  }

  private func finishStepFunLogin(attemptID: UUID, accountID: String, originalRevision: UUID?,
                                 browser: StepFunBrowserSession) async throws {
    guard stepFunLogin?.id == attemptID, let original = account(withID: accountID),
          original.provider == .stepFun else { throw CancellationError() }
    let http = URLSessionHTTPClient()
    // Prove that the saved grant can renew before promising a durable login.
    let renewed = try await browser.renewed(httpClient: http)
    let client = StepFunQuotaClient(httpClient: http)
    var candidate = original.runtimeConfiguration()
    candidate.credentials = original.credentialsForImport(try renewed.credentials(verifiedUserID: ""))
    let userID = try await client.verifyIdentity(configuration: candidate)
    candidate.credentials = original.credentialsForImport(try renewed.credentials(verifiedUserID: userID))
    _ = try await client.fetchUsage(configuration: candidate, now: Date())
    try Task.checkCancellation()
    guard !configurationLoadFailed, stepFunLogin?.id == attemptID,
          credentialEditRevisions[accountID] == originalRevision,
          let index = providerAccounts.firstIndex(where: { $0.id == accountID && $0.provider == .stepFun }) else {
      throw CancellationError()
    }
    let previous = providerAccounts[index]
    if previous.credentials[CredentialField.stepFunUserID] != userID {
      try invalidateAccountUsageAndHistory(for: previous)
    } else { try invalidateAccountSnapshot(for: accountID) }
    var settings = currentSettings()
    settings.accounts[index].credentials = candidate.credentials
    try settingsStore.save(settings)
    providerAccounts[index].credentials = candidate.credentials
    credentialEditRevisions[accountID] = UUID()
    stepFunLogin?.webView.stopLoading()
    stepFunLogin = nil
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(currentSettings().redactedCredentials()) { reloadWidgetTimelines() }
    catchUpAfterSignIn(accountID)
  }

  private func refreshExpiringStepFunSessions() async {
    for original in providerAccounts where original.provider == .stepFun && original.isEnabled {
      guard let raw = original.credentials[CredentialField.stepFunBrowserSession],
            let browser = try? StepFunBrowserSession(serialized: raw), browser.needsRenewal() else { continue }
      _ = await renewStepFunAccount(original)
    }
  }

  private func renewStepFunAccount(_ original: ProviderAccount) async -> Bool {
    guard !Task.isCancelled, !configurationLoadFailed, original.isEnabled,
          stepFunLogin?.accountID != original.id,
          let current = account(withID: original.id), current.isEnabled,
          current.provider == .stepFun, current.credentials == original.credentials,
          let userID = original.credentials[CredentialField.stepFunUserID], !userID.isEmpty,
          let raw = original.credentials[CredentialField.stepFunBrowserSession],
          let browser = try? StepFunBrowserSession(serialized: raw) else { return false }
    let revision = credentialEditRevisions[original.id]
    let configuration = original.runtimeConfiguration()
    do {
      let http = URLSessionHTTPClient()
      let renewed = try await browser.renewed(httpClient: http)
      var candidate = configuration
      candidate.credentials = current.credentialsForImport(try renewed.credentials(verifiedUserID: userID))
      guard try await StepFunQuotaClient(httpClient: http).verifyIdentity(configuration: candidate) == userID else { return false }
      try Task.checkCancellation()
      guard !configurationLoadFailed, let index = providerAccounts.firstIndex(where: { $0.id == original.id }),
            configuration.matchesCurrentAccount(providerAccounts[index], expectedCredentialRevision: revision,
              currentCredentialRevision: credentialEditRevisions[original.id]) else { return false }
      var settings = currentSettings()
      settings.accounts[index].credentials = candidate.credentials
      try settingsStore.save(settings)
      providerAccounts[index].credentials = candidate.credentials
      let renewedRevision = UUID()
      recordBenchmarkVerifiedRenewal(accountID: original.id, from: revision, to: renewedRevision)
      credentialEditRevisions[original.id] = renewedRevision
      return true
    } catch {
      // Browser and transport errors can carry secrets. Keep the saved login
      // and last good reading; a later cycle or explicit reconnect can recover.
      return false
    }
  }

  func connectMiMoAccount(_ accountID: String) {
    guard !isRefreshing, mimoLogin == nil, !configurationLoadFailed,
          account(withID: accountID)?.provider == .xiaomiMiMo else { return }
    signInSkippedAccountIDs.insert(accountID)
    let originalRevision = credentialEditRevisions[accountID]
    mimoLogin = MiMoLoginSession(accountID: accountID) { [weak self] attemptID, login in
      guard let self else { throw CancellationError() }
      try await self.finishMiMoLogin(attemptID: attemptID, accountID: accountID,
        originalRevision: originalRevision, login: login)
    }
  }

  func dismissMiMoLogin() {
    guard let session = mimoLogin else { return }
    session.cancel()
    mimoLogin = nil
    catchUpAfterSignIn(session.accountID)
  }

  private func finishMiMoLogin(attemptID: UUID, accountID: String, originalRevision: UUID?,
                               login: MiMoBrowserLogin) async throws {
    guard mimoLogin?.id == attemptID, let account = account(withID: accountID),
          account.provider == .xiaomiMiMo else { throw CancellationError() }
    let credentials = try login.credentials(replacing: account)
    let candidate = ProviderRuntimeConfiguration(accountID: accountID, provider: .xiaomiMiMo,
      displayName: account.resolvedDisplayName, isEnabled: true, credentials: credentials)
    // Browser login alone is insufficient: verify that this private session can
    // read an active Token Plan before replacing a previously working account.
    _ = try await MiMoQuotaClient(httpClient: URLSessionHTTPClient()).fetchUsage(configuration: candidate, now: Date())
    try Task.checkCancellation()
    guard mimoLogin?.id == attemptID, credentialEditRevisions[accountID] == originalRevision,
          !configurationLoadFailed,
          let index = providerAccounts.firstIndex(where: { $0.id == accountID && $0.provider == .xiaomiMiMo }) else {
      throw CancellationError()
    }
    let previous = providerAccounts[index]
    if MiMoSessionCookies.hasChangedIdentity(from: previous.credentials[CredentialField.mimoSessionCookies], to: login.console.header) {
      try invalidateAccountUsageAndHistory(for: previous)
    } else {
      try invalidateAccountSnapshot(for: accountID)
    }
    providerAccounts[index].credentials = credentials
    do { try settingsStore.save(currentSettings()) }
    catch { providerAccounts[index] = previous; throw error }
    credentialEditRevisions[accountID] = UUID()
    mimoLogin = nil
    reloadAccountStatuses()
    if syncSettingsToWidgetStore(currentSettings().redactedCredentials()) { reloadWidgetTimelines() }
    catchUpAfterSignIn(accountID)
  }

  private func recoverFailedMiMoSessions(in result: QuotaSnapshot, provenance: RefreshProvenance)
    async -> (configurations: [ProviderRuntimeConfiguration], credentialRevisions: [String: UUID], usages: [ProviderUsage]) {
    var configurations: [ProviderRuntimeConfiguration] = []
    var revisions: [String: UUID] = [:]
    var usages: [ProviderUsage] = []
    for failure in result.failures where failure.provider == .xiaomiMiMo && failure.kind == .auth {
      guard !Task.isCancelled, !configurationLoadFailed,
            let original = account(withID: failure.accountID), original.isEnabled,
            original.provider == .xiaomiMiMo,
            provenance.matchesQuery(original, credentialRevisions: credentialEditRevisions),
            let raw = original.credentials[CredentialField.mimoBrowserSession],
            let browser = try? MiMoBrowserSession(serialized: raw),
            let console = try? MiMoSessionCookies(header: original.credentials[CredentialField.mimoSessionCookies] ?? ""),
            browser.matches(console), !browser.cookies().isEmpty else { continue }
      let revision = credentialEditRevisions[original.id]
      let originalConfiguration = original.runtimeConfiguration()
      do {
        let renewal = MiMoSessionRenewal(browser: browser)
        let login = try await renewal.renew()
        try Task.checkCancellation()
        guard let current = account(withID: original.id),
              originalConfiguration.matchesCurrentAccount(current, expectedCredentialRevision: revision,
                currentCredentialRevision: credentialEditRevisions[current.id]),
              browser.matches(login.console) else { continue }
        let credentials = try login.credentials(replacing: current)
        let candidate = ProviderRuntimeConfiguration(accountID: current.id, provider: .xiaomiMiMo,
          displayName: current.resolvedDisplayName, isEnabled: true, credentials: credentials)
        // Redirect completion is not proof of a usable subscription. Verify quota
        // and then recheck ownership before saving any renewed authentication.
        let usage = try await MiMoQuotaClient(httpClient: URLSessionHTTPClient()).fetchUsage(configuration: candidate, now: Date())
        try Task.checkCancellation()
        guard !configurationLoadFailed,
              let index = providerAccounts.firstIndex(where: { $0.id == original.id }),
              originalConfiguration.matchesCurrentAccount(providerAccounts[index], expectedCredentialRevision: revision,
                currentCredentialRevision: credentialEditRevisions[original.id]) else { continue }
        var settings = currentSettings()
        settings.accounts[index].credentials = credentials
        try settingsStore.save(settings)
        providerAccounts[index].credentials = credentials
        let renewedRevision = UUID()
        recordBenchmarkVerifiedRenewal(accountID: original.id, from: revision, to: renewedRevision)
        credentialEditRevisions[original.id] = renewedRevision
        configurations.append(providerAccounts[index].runtimeConfiguration())
        revisions[original.id] = renewedRevision
        usages.append(usage)
      } catch is CancellationError { break }
      catch {
        // Keep the existing login and last good usage. A transient network error
        // must not erase SSO, and errors from browser navigation contain secrets.
      }
    }
    return (configurations, revisions, usages)
  }

  func codexAccountIsManaged(_ id: String) -> Bool {
    account(withID: id).map { CodexAccountProfile.isManaged($0.credentials) } ?? false
  }

  func codexAccountEmail(_ id: String) -> String? {
    account(withID: id).flatMap { CodexAccountProfile.identity(from: $0.credentials)?.email }
  }

  func codexAccountIsBusy(_ id: String) -> Bool { codexBusyAccounts.contains(id) }
  func codexLoginIsOpen(_ id: String) -> Bool { codexLoginIDs[id] != nil }

  func connectCodexAccount(_ accountID: String) {
    if codexLoginIDs[accountID] != nil { reopenCodexLoginBrowser(); return }
    guard !isRefreshing, codexBusyAccounts.isEmpty, !configurationLoadFailed,
          let account = account(withID: accountID), account.provider == .openAI else { return }
    let profile = CodexAccountProfile()
    codexLoginIDs[accountID] = profile.id
    codexBusyAccounts.insert(accountID)
    codexLogin = CodexLoginPresentation(id: profile.id, accountID: accountID, title: "Connect OpenAI",
                                       message: "Starting secure browser sign-in…", authURL: nil, isBusy: true)
    Task {
      do {
        let handle = try await codexAccounts.beginLogin(profile: profile)
        guard codexLoginIDs[accountID] == profile.id else {
          await codexAccounts.cancelLogin(handle)
          _ = await codexAccounts.remove(profile)
          return
        }
        codexLoginHandles[profile.id] = handle
        codexLogin?.authURL = handle.authURL
        codexLogin?.message = "Complete sign-in in your browser. LLimit will show the connected account here."
        reopenCodexLoginBrowser()
        let identity = try await codexAccounts.finishLogin(handle)
        guard codexLoginIDs[accountID] == profile.id,
              let current = self.account(withID: accountID), current.credentials == account.credentials else {
          _ = await codexAccounts.remove(profile)
          return
        }
        let others = providerAccounts.filter { $0.id != accountID && $0.provider == .openAI }
          .compactMap { CodexAccountProfile.identity(from: $0.credentials) }
        let credentials = try profile.loginCredentials(for: current.credentials, identity: identity, existingIdentities: others)
        try persistCodexCredentials(credentials, accountID: accountID)
        codexLoginIDs[accountID] = nil
        codexLoginHandles[profile.id] = nil
        if codexLogin?.id == profile.id { codexLogin = nil }
        // From this point the new login is committed. Failure to retire the old
        // profile is a cleanup notice, never a reason to delete the new login.
        var retained = false
        if let previous = CodexAccountProfile.profile(from: current.credentials) {
          retained = !(await codexAccounts.remove(previous))
        }
        codexAccountMessages[accountID] = retained
          ? "Connected. Previous login cleanup is pending; its credentials may still be stored on this Mac."
          : "Connected. Codex keeps this account signed in automatically."
        codexLoginIDs[accountID] = nil
        codexLoginHandles[profile.id] = nil
        codexBusyAccounts.remove(accountID)
        signInSkippedAccountIDs.remove(accountID)
        if codexLogin?.id == profile.id { codexLogin = nil }
        reloadAccountStatuses()
        await refreshCodexAccountAfterCurrentCycle(accountID, profileID: profile.id, requestedAt: Date())
      } catch {
        let removed = await codexAccounts.remove(profile)
        guard codexLoginIDs[accountID] == profile.id else { return }
        codexLoginIDs[accountID] = nil
        codexLoginHandles[profile.id] = nil
        codexBusyAccounts.remove(accountID)
        let message = codexErrorMessage(error) + (removed ? "" : " Local login cleanup is pending.")
        codexAccountMessages[accountID] = message
        if codexLogin?.id == profile.id {
          codexLogin?.message = message
          codexLogin?.authURL = nil
          codexLogin?.isBusy = false
        }
        reloadAccountStatuses()
        catchUpAfterSignIn(accountID)
      }
    }
  }

  func reopenCodexLoginBrowser() {
    guard let url = codexLogin?.authURL else { return }
    if !NSWorkspace.shared.open(url) {
      codexLogin?.message = "The browser could not be opened. Open your default browser, then try Open Browser Again."
    }
  }

  func dismissCodexLogin() {
    guard codexLogin?.isBusy != true else { return }
    codexLogin = nil
  }

  func cancelCodexLogin() {
    guard let login = codexLogin, codexLoginIDs[login.accountID] == login.id else { dismissCodexLogin(); return }
    // Invalidate first: a completion arriving during cancellation cannot commit.
    codexLoginIDs[login.accountID] = nil
    codexLogin?.message = "Canceling sign-in…"
    Task {
      if let handle = codexLoginHandles.removeValue(forKey: login.id) {
        await codexAccounts.cancelLogin(handle)
      }
      let removed = await codexAccounts.remove(CodexAccountProfile(id: login.id))
      codexBusyAccounts.remove(login.accountID)
      codexAccountMessages[login.accountID] = removed
        ? "Sign-in canceled. Your previous connection is unchanged."
        : "Sign-in canceled. Your previous connection is unchanged. Local login cleanup is pending."
      if codexLogin?.id == login.id { codexLogin = nil }
      reloadAccountStatuses()
      catchUpAfterSignIn(login.accountID)
    }
  }

  private func catchUpAfterSignIn(_ accountID: String) {
    guard signInSkippedAccountIDs.remove(accountID) != nil else { return }
    let endedAt = Date()
    Task {
      if let profile = account(withID: accountID).flatMap({ CodexAccountProfile.profile(from: $0.credentials) }) {
        await refreshCodexAccountAfterCurrentCycle(accountID, profileID: profile.id, requestedAt: endedAt)
        return
      }
      // Imported accounts still need the cycle's identity-matched adoption and recovery.
      while isRefreshing {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
      guard let current = account(withID: accountID), current.isEnabled, current.hasRequiredCredentials else { return }
      if let fetchedAt = snapshot?.providers.first(where: { $0.accountID == accountID })?.fetchedAt,
         fetchedAt >= endedAt { return }
      await refreshNow()
    }
  }

  private func persistCodexCredentials(_ credentials: [String: String], accountID: String) throws {
    guard !configurationLoadFailed, let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else {
      throw CodexConnectionError.storage
    }
    let previous = providerAccounts[index].credentials
    if previous != credentials {
      do { try invalidateAccountSnapshot(for: accountID) }
      catch { throw CodexConnectionError.storage }
    }
    providerAccounts[index].credentials = credentials
    do { try settingsStore.save(currentSettings()) }
    catch { providerAccounts[index].credentials = previous; throw CodexConnectionError.storage }
    if previous != credentials { credentialEditRevisions[accountID] = UUID() }
    codexUsageReceipts[accountID] = nil
    if syncSettingsToWidgetStore(currentSettings().redactedCredentials()) { reloadWidgetTimelines() }
  }

  private func codexErrorMessage(_ error: Error) -> String {
    if let error = error as? CodexConnectionError { return error.localizedDescription }
    // Profile policy errors have fixed copy and contain no credentials.
    if let error = error as? CodexAccountProfileError { return error.localizedDescription }
    return "Could not connect this OpenAI account. Try signing in again."
  }

  private func recordCodexUsage(in result: QuotaSnapshot, configurations: [ProviderRuntimeConfiguration]) {
    for config in configurations where config.provider == .openAI {
      guard let profile = CodexAccountProfile.profile(from: config.credentials),
            !result.failures.contains(where: { $0.accountID == config.accountID }),
            let usage = result.providers.first(where: { $0.accountID == config.accountID }) else {
        codexUsageReceipts[config.accountID] = nil
        continue
      }
      codexUsageReceipts[config.accountID] = (profile.id, usage.fetchedAt)
    }
  }

  private func refreshCodexAccountAfterCurrentCycle(_ id: String, profileID: UUID, requestedAt: Date) async {
    while isRefreshing || codexAccountIsBusy(id) {
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
    }
    guard let account = account(withID: id), account.provider == .openAI, account.isEnabled,
          CodexAccountProfile.profile(from: account.credentials)?.id == profileID else { return }
    if let receipt = codexUsageReceipts[id], receipt.profile == profileID, receipt.fetchedAt >= requestedAt,
       snapshot?.failures.contains(where: { $0.accountID == id }) == false { return }
    isRefreshing = true
    defer { isRefreshing = false }
    let configurations = runtimeConfigurations().filter { $0.accountID == id && $0.isEnabled }
    let provenance = RefreshProvenance(configurations: configurations, credentialRevisions: credentialEditRevisions)
    var partial = await refreshService.fetch(configurations: configurations)
    partial = validatedRefreshResults(partial.mergingStaleUsage(from: snapshot), provenance: provenance)
    recordCodexUsage(in: partial, configurations: configurations)
    var refreshed = snapshot?.replacingResults(forAccountIDs: [id], from: partial) ?? partial
    refreshed.generatedAt = partial.generatedAt
    var saveFailed = false
    do { try refreshService.save(refreshed) } catch { saveFailed = true }
    publishSnapshot(refreshed)
    if saveFailed { statusMessage = "The OpenAI refresh result could not be saved locally. Check LLimit’s storage permissions." }
  }

  // MARK: - Independent Claude Code profiles

  func claudeLoginIsOpen(_ accountID: String) -> Bool {
    guard let session = claudeSessions[accountID] else { return false }
    if case .exited = session.state { return false }
    return true
  }

  func claudeAccountIsBusy(_ accountID: String) -> Bool {
    if claudeRenewals[accountID] != nil { return true }
    guard let session = claudeSessions[accountID] else { return false }
    if case .exited = session.state { return false }
    return true
  }

  func claudeRemovalRetainsLogin(_ accountID: String) -> Bool {
    guard let account = account(withID: accountID),
          let profile = ClaudeCodeProfile.profile(from: account.credentials) else { return false }
    return account.credentials[CredentialField.anthropicRenewalPending] != nil
      || claudeProfiles.isRefreshLocked(profile)
  }

  func dismissClaudeTerminal() {
    if let session = claudeTerminalSession, case .exited = session.state {
      claudeSessions = claudeSessions.filter { $0.value.id != session.id }
    }
    claudeTerminalSession = nil
  }

  func connectClaudeAccount(_ accountID: String) {
    if let session = claudeSessions[accountID] {
      if case .exited = session.state {} else {
        claudeTerminalSession = session
        return
      }
    }
    guard !isRefreshing, !claudeAccountIsBusy(accountID),
          let account = account(withID: accountID), account.provider == .anthropic else { return }
    do {
      let executable = try claudeProfiles.executable()
      // Stage each login independently. Cancellation or signing into the wrong
      // account must leave an existing working connection untouched. This also
      // avoids racing a renewal left behind by an earlier app instance.
      let profile = ClaudeCodeProfile()
      let directory = try claudeProfiles.prepare(profile)
      let session = ClaudeTerminalSession(
        executable: executable, arguments: ["auth", "login", "--claudeai"],
        environment: ClaudeCodeProcess.environment(parent: ProcessInfo.processInfo.environment,
                                                    profileDirectory: directory, executable: executable),
        workingDirectory: directory.appendingPathComponent("work", isDirectory: true))
      session.onExit = { [weak self] status in
        self?.completeClaudeLogin(accountID: accountID, profile: profile, status: status)
      }
      claudeLoginProfiles[accountID] = profile
      claudeSessions[accountID] = session
      claudeAccountMessages[accountID] = "Finish signing in in this account’s terminal."
      claudeTerminalSession = session
      reloadAccountStatuses()
    } catch {
      claudeAccountMessages[accountID] = claudeErrorMessage(error)
      reloadAccountStatuses()
    }
  }

  private func completeClaudeLogin(accountID: String, profile: ClaudeCodeProfile, status: Int32?) {
    guard let account = account(withID: accountID), claudeLoginProfiles[accountID] == profile else { return }
    claudeLoginProfiles[accountID] = nil
    guard status == 0 else {
      try? claudeProfiles.remove(profile)
      claudeAccountMessages[accountID] = account.provider.hasRequiredCredentials(account.credentials)
        ? "Sign-in did not finish. Your previous connection is unchanged."
        : "Sign-in did not finish. Connect this account to try again."
      reloadAccountStatuses()
      return
    }
    do {
      let login = try claudeProfiles.read(profile, mode: .interactive)
      let otherIdentities = providerAccounts.filter { $0.id != accountID && $0.provider == .anthropic }
        .compactMap { ClaudeCodeProfile.identity(from: $0.credentials) }
      let credentials = try ClaudeCodeProfile.loginCredentials(
        for: account.credentials, credentials: login.credentials, identity: login.identity,
        profileID: profile.id, existingIdentities: otherIdentities)
      let previous = ClaudeCodeProfile.profile(from: account.credentials)
      let retired = try ClaudeCodeProfileRetirement.commit(
        stored: account.credentials,
        refreshLocked: previous.map { claudeProfiles.isRefreshLocked($0) } ?? false,
        retain: { try claudeProfiles.retain($0) },
        commitAccountChange: { try persistClaudeCredentials(credentials, accountID: accountID) },
        deleteProfile: { try claudeProfiles.remove($0) })
      claudeCredentialFailures.remove(accountID)
      claudeAccountMessages[accountID] = retired == .retained
        ? "Connected. Previous login cleanup is pending; its credentials may still be stored on this Mac."
        : "Connected. Credentials renew automatically."
      reloadAccountStatuses()
      let completedAt = Date()
      Task { await refreshClaudeAccountAfterCurrentCycle(accountID, requestedAt: completedAt) }
    } catch {
      try? claudeProfiles.remove(profile)
      claudeAccountMessages[accountID] = claudeErrorMessage(error)
      reloadAccountStatuses()
    }
  }

  /// Saving the pending marker must succeed before the CLI can rotate a grant.
  /// On a crash or ambiguous exit, a later run may adopt a newly saved token, but
  /// it must never replay the old refresh token automatically.
  private func persistClaudeCredentials(_ credentials: [String: String], accountID: String,
                                       expectedProfile: ClaudeCodeProfile? = nil) throws {
    guard !configurationLoadFailed,
          let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else {
      throw ClaudeProfileService.Failure.settingsUnavailable
    }
    if let expectedProfile,
       ClaudeCodeProfile.profile(from: providerAccounts[index].credentials) != expectedProfile {
      throw ClaudeProfileService.Failure.settingsUnavailable
    }
    let previous = providerAccounts[index].credentials
    if expectedProfile == nil, previous != credentials {
      do { try invalidateAccountSnapshot(for: accountID) }
      catch { throw ClaudeProfileService.Failure.settingsUnavailable }
    }
    providerAccounts[index].credentials = credentials
    do { try settingsStore.save(currentSettings()) }
    catch {
      providerAccounts[index].credentials = previous
      throw ClaudeProfileService.Failure.settingsUnavailable
    }
    if expectedProfile == nil, previous != credentials { credentialEditRevisions[accountID] = UUID() }
    if syncSettingsToWidgetStore(currentSettings().redactedCredentials()) { reloadWidgetTimelines() }
    reloadAccountStatuses()
  }

  private func prepareClaudeAccounts() async -> (failures: [ProviderFailure], configurations: [ProviderRuntimeConfiguration],
                                               credentialRevisions: [String: UUID]) {
    let ids = providerAccounts.filter {
      $0.provider == .anthropic && $0.isEnabled && ClaudeCodeProfile.profile(from: $0.credentials) != nil
    }.map(\.id)
    var failures: [ProviderFailure] = []
    var configurations: [ProviderRuntimeConfiguration] = []
    var revisions: [String: UUID] = [:]
    for id in ids {
      guard let before = account(withID: id) else { continue }
      let revision = credentialEditRevisions[id]
      if let failure = await prepareClaudeAccount(id: id) {
        failures.append(failure)
        configurations.append(configurationAfterClaudePreparation(before, credentialRevision: revision))
        revisions[id] = revision
      }
    }
    return (failures, configurations, revisions)
  }

  /// Pending markers and token caches may change during preparation. Only the
  /// same verified profile and edit revision may own its resulting failure.
  private func configurationAfterClaudePreparation(_ before: ProviderAccount, credentialRevision: UUID?) -> ProviderRuntimeConfiguration {
    guard let current = account(withID: before.id), current.provider == before.provider,
          credentialEditRevisions[before.id] == credentialRevision,
          ClaudeCodeProfile.profile(from: current.credentials) == ClaudeCodeProfile.profile(from: before.credentials),
          ClaudeCodeProfile.identity(from: current.credentials)?.accountID == ClaudeCodeProfile.identity(from: before.credentials)?.accountID,
          ClaudeCodeProfile.identity(from: current.credentials)?.organizationID == ClaudeCodeProfile.identity(from: before.credentials)?.organizationID else {
      return before.runtimeConfiguration()
    }
    return current.runtimeConfiguration()
  }

  private func prepareClaudeAccount(id: String, force: Bool = false) async -> ProviderFailure? {
    guard let account = account(withID: id), account.isEnabled,
          account.credentials[CredentialField.anthropicAccessToken]?.isEnvironmentReference != true,
          let profile = ClaudeCodeProfile.profile(from: account.credentials) else { return nil }
    do {
      if let operation = claudeRenewals[id] {
        if case .running = await claudeProcess.status(id: operation) {
          throw ClaudeCodeRenewalError.inProgress
        }
        claudeRenewals[id] = nil
      }
      guard !claudeAccountIsBusy(id), !claudeProfiles.isRefreshLocked(profile) else {
        throw ClaudeCodeRenewalError.inProgress
      }
      _ = try await ClaudeCodeRenewal.prepare(
        stored: account.credentials, force: force,
        read: { [claudeProfiles] in
          let login = try claudeProfiles.read(profile, mode: .background)
          return ClaudeCodeLogin(credentials: login.credentials, identity: login.identity, renewal: login.renewal)
        },
        persist: { [weak self] credentials in
          guard let self else { throw ClaudeProfileService.Failure.settingsUnavailable }
          try await self.persistClaudeCredentials(credentials, accountID: id, expectedProfile: profile)
        },
        renew: { [weak self] material in
          guard let self else { throw ClaudeProfileService.Failure.settingsUnavailable }
          return try await self.renewClaudeAccount(id: id, profile: profile, material: material)
        })
      // A credential check resolves credential errors, not action notices such
      // as a previous login whose cleanup is still pending after reconnect.
      if claudeCredentialFailures.remove(id) != nil { claudeAccountMessages[id] = nil }
      reloadAccountStatuses()
      return nil
    } catch {
      let message = claudeErrorMessage(error)
      claudeCredentialFailures.insert(id)
      claudeAccountMessages[id] = message
      reloadAccountStatuses()
      return ProviderFailure(accountID: id, provider: .anthropic, kind: .auth, message: message)
    }
  }

  private func renewClaudeAccount(id: String, profile: ClaudeCodeProfile,
                                 material: ClaudeCodeRenewalMaterial) async throws -> Bool {
    let directory: URL
    let executable: URL
    do {
      directory = try claudeProfiles.prepare(profile)
      executable = try claudeProfiles.executable()
    } catch {
      throw ClaudeCodeProcess.StartFailure(error)
    }
    let result = try await claudeProcess.run(
      executable: executable, arguments: ["auth", "login", "--claudeai"],
      environment: ClaudeCodeProcess.environment(parent: ProcessInfo.processInfo.environment,
                                                  profileDirectory: directory, executable: executable,
                                                  renewal: material),
      workingDirectory: directory.appendingPathComponent("work", isDirectory: true), timeout: 45)
    switch result {
    case .completed(let status):
      guard status == 0 else { throw ClaudeCodeRenewalError.renewalIncomplete }
      return true
    case .running(let operation):
      claudeRenewals[id] = operation
      // Keep observing a slow child without killing it or replaying its grant.
      Task { [weak self, claudeProcess] in
        while case .running = await claudeProcess.status(id: operation) {
          do { try await Task.sleep(for: .seconds(2)) }
          catch { return }
        }
        guard let self, self.claudeRenewals[id] == operation else { return }
        self.claudeRenewals[id] = nil
        while self.isRefreshing {
          do { try await Task.sleep(for: .seconds(1)) }
          catch { return }
        }
        // A concurrent manual refresh may already have adopted and fetched it.
        guard self.account(withID: id)?.credentials[CredentialField.anthropicRenewalPending] != nil else { return }
        await self.refreshClaudeAccountAfterCurrentCycle(id, requestedAt: Date())
      }
      return false
    }
  }

  private func claudeErrorMessage(_ error: Error) -> String {
    // Process and filesystem errors can embed paths or command details. Only
    // domain errors with fixed copy are allowed on snapshots and widgets.
    if let error = error as? ClaudeProfileService.Failure { return error.localizedDescription }
    if let error = error as? ClaudeCodeRenewalError { return error.localizedDescription }
    if let error = error as? ClaudeCodeLoginError { return error.localizedDescription }
    return "Could not connect this Claude account. Reconnect it to try again."
  }

  func account(withID accountID: String) -> ProviderAccount? {
    providerAccounts.first(where: { $0.id == accountID })
  }

  func status(for accountID: String) -> ProviderAccountStatus? {
    accountStatuses.first(where: { $0.accountID == accountID })
  }

  func isAccountAvailable(_ accountID: String) -> Bool {
    status(for: accountID)?.available ?? false
  }

  /// Pricing is account-owned metadata. Commit it locally before publishing it,
  /// without changing authentication revisions or invalidating usage history.
  func updateSubscriptionPricing(accountID: String, pricing: SubscriptionPricing?) -> AccountEditOutcome {
    guard !configurationLoadFailed else { return .rejected(.subscriptionSaveFailed) }
    guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else { return .accountMissing }
    let validated: SubscriptionPricing?
    do { validated = try pricing?.validated() }
    catch { return .rejected(.invalidSubscriptionPricing) }
    guard providerAccounts[index].subscriptionPricing != validated else { return .unchanged }

    var settings = currentSettings()
    settings.accounts[index].subscriptionPricing = validated
    do { try settingsStore.save(settings) }
    catch { return .rejected(.subscriptionSaveFailed) }

    providerAccounts[index].subscriptionPricing = validated
    // A pending style save reads currentSettings(), so it retains this price.
    if !syncSettingsToWidgetStore(settings.redactedCredentials()) {
      statusMessage = "Subscription cost saved locally. Widget sync unavailable."
    }
    return .applied
  }

  /// Saves one committed Settings text field. Settings keeps keystrokes in a draft and
  /// commits once (Return, focus loss, navigation, window close or quit), so a key
  /// replacement and its Venice history purge run only when the value really changed.
  /// A rejection leaves the account unchanged; Settings keeps the draft and its reason.
  func commitAccountEdit(_ draft: String, to field: EditableAccountField, accountID: String) -> AccountEditOutcome {
    guard let savedAccount = account(withID: accountID) else { return .accountMissing }
    guard let value = savedAccount.committedText(draft, for: field) else { return .unchanged }

    switch field {
    case .displayName:
      return updateAccount(accountID: accountID) { account in
        account.displayName = value
      }
    case .credential(let fieldKey):
      if savedAccount.provider == .venice,
         fieldKey == CredentialField.veniceCreditAllowance || fieldKey == CredentialField.veniceRefillAt {
        return commitVeniceSubscriptionSetting(value, fieldKey: fieldKey, accountID: accountID)
      }
      if mimoLogin?.accountID == accountID { return .rejected(.signInInProgress) }
      if stepFunLogin?.accountID == accountID { return .rejected(.signInInProgress) }
      if mistralLogin?.accountID == accountID { return .rejected(.signInInProgress) }
      if miniMaxLogin?.accountID == accountID { return .rejected(.signInInProgress) }
      if balanceLogin?.accountID == accountID { return .rejected(.signInInProgress) }
      if veniceLogin?.accountID == accountID { return .rejected(.signInInProgress) }
      if codexAccountIsBusy(accountID) { return .rejected(.signInInProgress) }
      // The CLI owns managed login credentials. A separately supplied reporting key
      // remains editable without changing the identity or contents of the CLI profile.
      let managed = codexAccountIsManaged(accountID) || ClaudeCodeProfile.profile(from: savedAccount.credentials) != nil
      if managed && !CredentialField.cacheAnalyticsFields.contains(fieldKey) {
        return .rejected(.managedConnection)
      }
      claudeAccountMessages[accountID] = nil
      claudeCredentialFailures.remove(accountID)
      if savedAccount.provider == .minimax, !MiniMaxCacheSession.validManualValue(value, for: fieldKey) {
        return .rejected(.invalidMiniMaxAnalytics)
      }
      var credentialValue = value
      if fieldKey == manualResetField(for: savedAccount.provider),
         !value.isEmpty, parseQuotaResetDate(value) == nil {
        return .rejected(.invalidResetDate)
      }
      if savedAccount.provider == .xiaomiMiMo, fieldKey == CredentialField.mimoSessionCookies,
         !value.isEmpty, !value.isEnvironmentReference {
        guard let cookies = try? MiMoSessionCookies(header: value) else { return .rejected(.invalidMiMoSession) }
        credentialValue = cookies.header
      }
      let outcome = updateAccount(accountID: accountID) { account in
        if account.provider == .openAI, [CredentialField.openAIAccountID, CredentialField.openAIAccessToken].contains(fieldKey) {
          account.credentials[CredentialField.openAIAnalyticsAdminKey] = nil
        }
        if account.provider == .anthropic && fieldKey == CredentialField.anthropicAccessToken {
          account.credentials[CredentialField.anthropicAnalyticsAdminKey] = nil
          account.credentials = ClaudeCodeProfile.clearManagedMetadata(from: account.credentials)
        }
        if account.provider == .minimax {
          if fieldKey == CredentialField.minimaxAnalyticsSession {
            account.credentials[CredentialField.minimaxAnalyticsExpiresAt] = nil
          } else if fieldKey == CredentialField.minimaxAPIKey {
            account.credentials[CredentialField.minimaxAnalyticsSession] = nil
            account.credentials[CredentialField.minimaxAnalyticsGroupID] = nil
            account.credentials[CredentialField.minimaxAnalyticsExpiresAt] = nil
          }
        }
        if account.provider == .xiaomiMiMo && fieldKey == CredentialField.mimoSessionCookies {
          account.credentials[CredentialField.mimoBrowserSession] = nil
        }
        if account.provider == .mistral, fieldKey == CredentialField.mistralSessionCookies {
          account.credentials[CredentialField.mistralAnalyticsAPIKey] = nil
          account.credentials[CredentialField.mistralBrowserSession] = nil
          account.credentials[CredentialField.mistralUserID] = nil
          account.credentials[CredentialField.mistralOrganizationID] = nil
        }
        if account.provider == .longcat, fieldKey == CredentialField.longcatSessionCookies {
          account.credentials[CredentialField.longcatBrowserSession] = nil
          account.credentials[CredentialField.longcatUserID] = nil
          account.credentials[CredentialField.longcatSessionOrigin] = nil
        }
        if account.provider == .stepFun,
           [CredentialField.stepFunPlanKey, CredentialField.stepFunSessionToken, CredentialField.stepFunWebID].contains(fieldKey) {
          account.credentials[CredentialField.stepFunBrowserSession] = nil
          account.credentials[CredentialField.stepFunUserID] = nil
          if fieldKey == CredentialField.stepFunPlanKey {
            account.credentials[CredentialField.stepFunSessionToken] = nil
            account.credentials[CredentialField.stepFunWebID] = nil
          } else {
            account.credentials[CredentialField.stepFunPlanKey] = nil
          }
        }
        account.credentials[fieldKey] = credentialValue
      }
      if outcome == .applied, fieldKey == manualResetField(for: savedAccount.provider)
        || (savedAccount.provider == .stepFun && fieldKey == CredentialField.stepFunPaceWindow) {
        let revision = credentialEditRevisions[accountID]
        let requestedAt = Date()
        Task { [weak self] in
          await self?.refreshManualResetAccount(accountID, revision: revision, requestedAt: requestedAt)
        }
      }
      return outcome
    }
  }

  private func commitVeniceSubscriptionSetting(_ text: String, fieldKey: String, accountID: String) -> AccountEditOutcome {
    guard !configurationLoadFailed else { return .rejected(.settingsUnreadable) }
    guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else { return .accountMissing }
    do {
      if fieldKey == CredentialField.veniceRefillAt {
        _ = try VeniceSubscriptionAllowance.parseRefillDate(text)
      } else {
        _ = try VeniceSubscriptionAllowance.parse(text)
      }
    } catch {
      return .rejected(fieldKey == CredentialField.veniceRefillAt ? .invalidResetDate : .invalidVeniceAllowance)
    }

    var settings = currentSettings()
    settings.accounts[index].credentials[fieldKey] = text.isEmpty ? nil : text
    do { try settingsStore.save(settings) }
    catch { return .rejected(.veniceAllowanceSaveFailed) }

    // Update the subscription display from the saved balance and its original
    // observation time. The daily DIEM estimate keeps its existing basis.
    providerAccounts[index] = settings.accounts[index]
    reconcileSnapshotWithCurrentAccounts()
    return .applied
  }

  private func manualResetField(for provider: QuotaProvider) -> String? {
    switch provider {
    case .junie: return CredentialField.junieResetAt
    case .xiaomiMiMo: return CredentialField.mimoResetAt
    case .stepFun: return CredentialField.stepFunResetAt
    default: return nil
    }
  }

  /// Coalesce edits behind the active cycle and query only the latest account
  /// configuration. An older response must not undo another edit or login.
  private func refreshManualResetAccount(_ id: String, revision: UUID?, requestedAt: Date) async {
    while isRefreshing {
      guard credentialEditRevisions[id] == revision else { return }
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
    }
    guard !Task.isCancelled, !configurationLoadFailed, credentialEditRevisions[id] == revision,
          let account = account(withID: id), account.isEnabled, account.hasRequiredCredentials,
          manualResetField(for: account.provider) != nil else { return }
    if let fetchedAt = snapshot?.providers.first(where: { $0.accountID == id })?.fetchedAt,
       fetchedAt >= requestedAt, snapshot?.failures.contains(where: { $0.accountID == id }) == false { return }
    isRefreshing = true
    defer { isRefreshing = false }
    let configuration = account.runtimeConfiguration()
    let provenance = RefreshProvenance(configurations: [configuration], credentialRevisions: credentialEditRevisions)
    let fetched = await refreshService.fetch(configurations: [configuration])
    guard let current = self.account(withID: id),
          configuration.matchesCurrentAccount(current, expectedCredentialRevision: revision,
            currentCredentialRevision: credentialEditRevisions[id]) else { return }
    let partial = validatedRefreshResults(fetched.mergingStaleUsage(from: snapshot), provenance: provenance)
    var refreshed = snapshot?.replacingResults(forAccountIDs: [id], from: partial) ?? partial
    refreshed.generatedAt = partial.generatedAt
    do { try refreshService.save(refreshed) }
    catch { statusMessage = "Could not save the updated reset schedule. Check LLimit's storage permissions."; return }
    publishSnapshot(refreshed)
  }

  func accountEnabledBinding(for accountID: String) -> Binding<Bool> {
    Binding(
      get: { self.account(withID: accountID)?.isEnabled ?? false },
      set: { newValue in
        self.updateAccount(accountID: accountID) { account in
          account.isEnabled = newValue
        }
      }
    )
  }

  func launchAtLoginBinding() -> Binding<Bool> {
    Binding(
      get: { self.launchAtLogin },
      set: { newValue in
        self.setLaunchAtLogin(newValue)
      }
    )
  }

  func setLaunchAtLogin(_ enabled: Bool) {
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      statusMessage = "Login item update failed: \(error.localizedDescription)"
    }
    launchAtLogin = SMAppService.mainApp.status == .enabled
  }

  /// Existing Bool bindings remain the settings UI's external API.
  func alertSettingsBinding(
    for keyPath: WritableKeyPath<QuotaAlertSettings, Bool>
  ) -> Binding<Bool> {
    Binding(
      get: { self.alertSettings[keyPath: keyPath] },
      set: { newValue in
        self.alertSettings[keyPath: keyPath] = newValue
        self.saveConfiguration()
        self.quotaNotifications.updateSettings(self.alertSettings)
        // Request permission from the foreground action before refresh delivery.
        if keyPath == \QuotaAlertSettings.enabled, newValue {
          self.quotaNotifications.requestAuthorization()
        }
      }
    )
  }

  func alertThresholdBinding(
    for keyPath: WritableKeyPath<QuotaAlertSettings, Int>
  ) -> Binding<Int> {
    Binding(
      get: { self.alertSettings[keyPath: keyPath] },
      set: { newValue in
        let band: QuotaAlertSettings.ThresholdBand = keyPath == \QuotaAlertSettings.criticalPercent ? .critical : .warning
        self.alertSettings.setThreshold(newValue, for: band)
        self.saveConfiguration()
        self.quotaNotifications.updateSettings(self.alertSettings)
      }
    )
  }

  func refreshIntervalBinding() -> Binding<Int> {
    Binding(
      get: { self.refreshIntervalMinutes },
      set: { newValue in
        self.refreshIntervalMinutes = min(
          max(newValue, AppSettings.refreshIntervalRange.lowerBound),
          AppSettings.refreshIntervalRange.upperBound
        )
        self.saveConfiguration()
        self.restartAutoRefreshLoop()
      }
    )
  }

  func providerTileSlotBinding(for index: Int) -> Binding<String> {
    Binding(
      get: {
        guard self.providerTileSlots.indices.contains(index) else { return "" }
        return self.providerTileSlots[index]
      },
      set: { newValue in
        var slots = self.providerTileSlots
        while slots.count < AppSettings.providerTileSlotCount {
          slots.append("")
        }
        guard slots.indices.contains(index) else { return }
        slots[index] = newValue
        self.providerTileSlots = slots
        // saveConfiguration syncs settings to the App Group store and reloads
        // widget timelines, which is how the tiles pick up the new assignment.
        self.saveConfiguration()
      }
    )
  }

  func widgetVisibilityBinding(
    for keyPath: WritableKeyPath<WidgetVisibilitySettings, Bool>
  ) -> Binding<Bool> {
    Binding(
      get: { self.widgetVisibility[keyPath: keyPath] },
      set: { newValue in
        self.widgetVisibility[keyPath: keyPath] = newValue
        self.saveConfiguration()
      }
    )
  }

  /// Shows or hides one account's lines in the trend widget. Hidden accounts
  /// keep their tiles and dashboard rows.
  func trendChartAccountBinding(for accountID: String) -> Binding<Bool> {
    Binding(
      get: { !self.widgetVisibility.trendHiddenAccountIDs.contains(accountID) },
      set: { isShown in
        var hiddenIDs = self.widgetVisibility.trendHiddenAccountIDs.filter { $0 != accountID }
        if !isShown {
          hiddenIDs.append(accountID)
        }
        self.widgetVisibility.trendHiddenAccountIDs = hiddenIDs
        self.saveConfiguration()
      }
    )
  }

  func widgetVisibilityIntBinding(
    for keyPath: WritableKeyPath<WidgetVisibilitySettings, Int>,
    range: ClosedRange<Int>
  ) -> Binding<Int> {
    Binding(
      get: { self.widgetVisibility[keyPath: keyPath] },
      set: { newValue in
        let clamped = min(max(newValue, range.lowerBound), range.upperBound)
        self.widgetVisibility[keyPath: keyPath] = clamped
        self.saveConfiguration()
      }
    )
  }

  var stylePresets: [WidgetStylePreset] {
    WidgetStylePreset.all
  }

  var customStylePresetID: String {
    WidgetStylePreset.customID
  }

  func widgetStylePresetBinding() -> Binding<String> {
    Binding(
      get: { WidgetStylePreset.id(for: self.widgetStyle) },
      set: { newValue in
        guard let preset = WidgetStylePreset.preset(withID: newValue) else {
          return
        }

        // Presets theme the background and menu bar status colors only; the
        // user's limit identity colors are not part of any preset and survive.
        var style = preset.style
        style.limitKindColors = self.widgetStyle.limitKindColors
        self.widgetStyle = style
        self.saveConfiguration()
      }
    )
  }

  func providerStylePresetBinding(for accountID: String) -> Binding<String> {
    Binding(
      get: { WidgetStylePreset.id(for: self.providerStyle(for: accountID).style) },
      set: { newValue in
        guard let preset = WidgetStylePreset.preset(withID: newValue) else {
          return
        }

        self.updateProviderStyle(for: accountID) { style in
          style.useCustomStyle = true
          style.style = preset.style
        }
      }
    )
  }

  func widgetBackgroundColorBinding() -> Binding<Color> {
    Binding(
      get: { Self.color(fromHex: self.widgetStyle.backgroundHexColor) },
      set: { newValue in
        self.widgetStyle.backgroundHexColor = Self.hexColor(from: newValue, allowTransparency: true)
        self.widgetStyle.useTransparentBackground = false
        self.scheduleConfigurationSave()
      }
    )
  }

  func widgetTransparentBackgroundBinding() -> Binding<Bool> {
    Binding(
      get: { self.widgetStyle.useTransparentBackground },
      set: { newValue in
        self.widgetStyle.useTransparentBackground = newValue
        self.saveConfiguration()
      }
    )
  }

  enum WidgetBackgroundTarget {
    case dashboard
    case trend
  }

  func widgetBackgroundOverride(for target: WidgetBackgroundTarget) -> WidgetBackgroundOverride {
    switch target {
    case .dashboard:
      return widgetBackgroundSettings.dashboard
    case .trend:
      return widgetBackgroundSettings.trend
    }
  }

  func widgetBackgroundOverrideBinding(for target: WidgetBackgroundTarget) -> Binding<Bool> {
    Binding(
      get: { self.widgetBackgroundOverride(for: target).useCustomBackground },
      set: { newValue in
        self.updateWidgetBackgroundOverride(for: target) { override in
          override.useCustomBackground = newValue
        }
      }
    )
  }

  func widgetBackgroundColorBinding(for target: WidgetBackgroundTarget) -> Binding<Color> {
    Binding(
      get: {
        let override = self.widgetBackgroundOverride(for: target)
        let resolvedHex = override.backgroundHexColor ?? self.widgetStyle.backgroundHexColor
        return Self.color(fromHex: resolvedHex)
      },
      set: { newValue in
        self.updateWidgetBackgroundOverride(for: target, saveTiming: .coalesced) { override in
          override.useCustomBackground = true
          override.backgroundHexColor = Self.hexColor(from: newValue, allowTransparency: true)
          override.useTransparentBackground = false
        }
      }
    )
  }

  func widgetTransparentBackgroundBinding(for target: WidgetBackgroundTarget) -> Binding<Bool> {
    Binding(
      get: { self.widgetBackgroundOverride(for: target).useTransparentBackground },
      set: { newValue in
        self.updateWidgetBackgroundOverride(for: target) { override in
          override.useCustomBackground = true
          override.useTransparentBackground = newValue
        }
      }
    )
  }

  func limitKindColorBinding(for kind: QuotaWindowKind, otherSlot: Int = 0) -> Binding<Color> {
    Binding(
      get: {
        Self.color(fromHex: self.widgetStyle.limitKindColors.hexColor(for: kind, otherSlot: otherSlot))
      },
      set: { newValue in
        guard let hex = Self.hexColor(from: newValue, allowTransparency: false) else {
          return
        }

        self.widgetStyle.limitKindColors.setHexColor(hex, for: kind, otherSlot: otherSlot)
        self.scheduleConfigurationSave()
      }
    )
  }

  func limitKindUnlimitedColorBinding() -> Binding<Color> {
    Binding(
      get: {
        Self.color(fromHex: self.widgetStyle.limitKindColors.unlimitedHexColor)
      },
      set: { newValue in
        guard let hex = Self.hexColor(from: newValue, allowTransparency: false) else {
          return
        }

        self.widgetStyle.limitKindColors.unlimitedHexColor = hex
        self.scheduleConfigurationSave()
      }
    )
  }

  func resetLimitKindColors() {
    widgetStyle.limitKindColors = .default
    saveConfiguration()
  }

  /// Replace the default window hues together; unmatched manual edits are Custom.
  func limitKindPaletteBinding() -> Binding<String> {
    Binding(
      get: { self.widgetStyle.limitKindColors.palette?.rawValue ?? "" },
      set: { newValue in
        guard let palette = LimitKindPalette(rawValue: newValue) else { return }
        self.widgetStyle.limitKindColors = palette.colors
        self.saveConfiguration()
      }
    )
  }

  var primaryColorsByAccountID: [String: String] {
    let settings = currentSettings()
    let identifiers = providerAccounts.map(\.id) + QuotaProvider.allCases.map(\.rawValue)
    return identifiers.reduce(into: [:]) { result, accountID in
      result[accountID] = settings.primaryHexColor(for: accountID)
    }
  }

  func providerPrimaryColorBinding(for accountID: String) -> Binding<Color> {
    Binding(
      get: {
        if let custom = LimitKindColorScheme.color(hex: self.providerStyle(for: accountID).primaryHexColor) {
          return custom
        }
        let account = self.account(withID: accountID)
        let usage = self.snapshot?.providers.first { $0.accountID == accountID }
          ?? self.snapshot?.providers.first {
            $0.provider == account?.provider && $0.accountID == $0.provider.rawValue
              && self.providerAccounts.filter { $0.provider == account?.provider }.count == 1
          }
        let slot = usage.flatMap { primaryLimitSlot(for: $0.metrics) }
          ?? LimitSeriesSlot(kind: Self.defaultPrimaryKind(for: account?.provider))
        return LimitKindColorScheme.steppedColor(
          hex: self.widgetStyle.limitKindColors.hexColor(for: slot),
          step: accountColorStep(forAccountID: accountID, in: self.providerAccounts)
        ) ?? .white
      },
      set: { newValue in
        guard let hex = Self.hexColor(from: newValue, allowTransparency: false) else { return }
        self.updateProviderStyle(for: accountID, saveTiming: .coalesced) { $0.primaryHexColor = hex }
      }
    )
  }

  func resetProviderPrimaryColor(for accountID: String) {
    updateProviderStyle(for: accountID) { $0.primaryHexColor = nil }
  }

  private static func defaultPrimaryKind(for provider: QuotaProvider?) -> QuotaWindowKind {
    switch provider {
    case .gitHubCopilot, .zhipu, .zai: return .monthly
    case .googleAntigravity: return .other
    case .junie: return .monthly
    case .xiaomiMiMo, .longcat, .lumo: return .other
    case .venice: return .daily
    // ClinePass reports a five-hour, weekly and monthly window; monthly is the
    // longest, and it owns the account's primary color once usage is live.
    case .cline: return .monthly
    case .stepFun, .mistral: return .monthly
    default: return .weekly
    }
  }

  func providerStyle(for accountID: String) -> ProviderStyleSettings {
    providerStyleSettings[accountID]
      ?? ProviderStyleSettings.defaultValue(
        for: accountID,
        provider: account(withID: accountID)?.provider,
        fallbackStyle: widgetStyle
      )
  }

  func effectiveStyle(for accountID: String) -> WidgetStyleSettings {
    let providerStyle = providerStyle(for: accountID)

    guard providerStyle.useCustomStyle else {
      return widgetStyle
    }

    // Limit-kind colors are global identity; per-account styling only
    // customizes the background and the menu bar status colors.
    return WidgetStyleSettings(
      backgroundHexColor: providerStyle.style.backgroundHexColor ?? widgetStyle.backgroundHexColor,
      ringColors: providerStyle.style.ringColors,
      limitKindColors: widgetStyle.limitKindColors,
      useTransparentBackground: providerStyle.style.useTransparentBackground
    )
  }

  func providerOverrideEnabledBinding(for accountID: String) -> Binding<Bool> {
    Binding(
      get: { self.providerStyle(for: accountID).useCustomStyle },
      set: { newValue in
        self.updateProviderStyle(for: accountID) { style in
          style.useCustomStyle = newValue
        }
      }
    )
  }

  func providerBackgroundColorBinding(for accountID: String) -> Binding<Color> {
    Binding(
      get: {
        let providerStyle = self.providerStyle(for: accountID).style
        let resolvedHex = providerStyle.backgroundHexColor ?? self.widgetStyle.backgroundHexColor
        return Self.color(fromHex: resolvedHex)
      },
      set: { newValue in
        self.updateProviderStyle(for: accountID, saveTiming: .coalesced) { style in
          style.style.backgroundHexColor = Self.hexColor(from: newValue, allowTransparency: true)
          style.style.useTransparentBackground = false
        }
      }
    )
  }

  func providerTransparentBackgroundBinding(for accountID: String) -> Binding<Bool> {
    Binding(
      get: { self.providerStyle(for: accountID).style.useTransparentBackground },
      set: { newValue in
        self.updateProviderStyle(for: accountID) { style in
          style.style.useTransparentBackground = newValue
        }
      }
    )
  }

  /// Returns `.applied` once the mutation is accepted, whether or not it changed
  /// anything, or why it was refused. Callers report a rejection on their own
  /// surface: Settings fields show it inline, Auto-fill uses the status message.
  @discardableResult
  private func updateAccount(
    accountID: String,
    mutate: (inout ProviderAccount) -> Void
  ) -> AccountEditOutcome {
    guard let index = providerAccounts.firstIndex(where: { $0.id == accountID }) else {
      return .accountMissing
    }

    let previousAccount = providerAccounts[index]
    var updatedAccount = previousAccount
    mutate(&updatedAccount)

    if previousAccount.credentials != updatedAccount.credentials {
      guard !configurationLoadFailed else {
        return .rejected(.settingsUnreadable)
      }
      do {
        // Old cache entries must not become stale-on-failure carries for the replacement login.
        let veniceKeyChanged = previousAccount.provider == .venice
          && previousAccount.credentials[CredentialField.veniceAPIKey] != updatedAccount.credentials[CredentialField.veniceAPIKey]
        let junieAllowanceChanged = previousAccount.provider == .junie
          && JunieCreditAllowance.hasChanged(
            from: previousAccount.credentials[CredentialField.junieCreditAllowance],
            to: updatedAccount.credentials[CredentialField.junieCreditAllowance])
        let mimoIdentityChanged = previousAccount.provider == .xiaomiMiMo
          && MiMoSessionCookies.hasChangedIdentity(
            from: previousAccount.credentials[CredentialField.mimoSessionCookies],
            to: updatedAccount.credentials[CredentialField.mimoSessionCookies])
        let stepFunIdentityChanged = previousAccount.provider == .stepFun
          && [CredentialField.stepFunPlanKey, CredentialField.stepFunSessionToken, CredentialField.stepFunWebID,
              CredentialField.stepFunBrowserSession, CredentialField.stepFunUserID].contains(where: {
            previousAccount.credentials[$0] != updatedAccount.credentials[$0]
          })
          && (previousAccount.credentials[CredentialField.stepFunUserID]?.isEmpty != false
            || previousAccount.credentials[CredentialField.stepFunUserID] != updatedAccount.credentials[CredentialField.stepFunUserID])
        let mistralIdentityChanged = previousAccount.provider == .mistral
          && [CredentialField.mistralSessionCookies, CredentialField.mistralBrowserSession,
              CredentialField.mistralUserID, CredentialField.mistralOrganizationID].contains(where: {
            previousAccount.credentials[$0] != updatedAccount.credentials[$0]
          })
          && (previousAccount.credentials[CredentialField.mistralUserID]?.isEmpty != false
            || previousAccount.credentials[CredentialField.mistralOrganizationID]?.isEmpty != false
            || previousAccount.credentials[CredentialField.mistralUserID] != updatedAccount.credentials[CredentialField.mistralUserID]
            || previousAccount.credentials[CredentialField.mistralOrganizationID] != updatedAccount.credentials[CredentialField.mistralOrganizationID])
        let longcatAuthenticationChanged = previousAccount.provider == .longcat
          && [CredentialField.longcatSessionCookies, CredentialField.longcatBrowserSession,
              CredentialField.longcatUserID, CredentialField.longcatSessionOrigin].contains(where: {
            previousAccount.credentials[$0] != updatedAccount.credentials[$0]
          })
        if previousAccount.provider == .lumo || veniceKeyChanged || junieAllowanceChanged || mimoIdentityChanged
          || stepFunIdentityChanged || mistralIdentityChanged || longcatAuthenticationChanged {
          // Different accounts or denominators cannot share a trend line.
          try invalidateAccountUsageAndHistory(for: previousAccount)
        } else {
          try invalidateAccountSnapshot(for: accountID)
        }
      } catch {
        return .rejected(.previousUsageNotCleared)
      }
    }
    providerAccounts[index] = updatedAccount

    if previousAccount.credentials != updatedAccount.credentials {
      credentialEditRevisions[accountID] = UUID()
    }

    let wasActive = previousAccount.isEnabled && previousAccount.hasRequiredCredentials
    let isActive = updatedAccount.isEnabled && updatedAccount.hasRequiredCredentials
    if wasActive != isActive || previousAccount.resolvedDisplayName != updatedAccount.resolvedDisplayName {
      reconcileSnapshotWithCurrentAccounts()
    }
    reloadAccountStatuses()
    saveConfiguration()
    return .applied
  }

  private func invalidateAccountUsageAndHistory(for account: ProviderAccount) throws {
    try invalidateAccountSnapshot(for: account.id)
    try historyStore.remove(accountIDs: [account.id])
    reloadRecentHistory()
    purgeWidgetHistory(accountIDs: [account.id])
  }

  private func invalidateAccountSnapshot(for accountID: String) throws {
    let current = try snapshotStore.load(policy: .recover) ?? snapshot
      ?? QuotaSnapshot(generatedAt: Date(), providers: [], failures: [])
    let empty = QuotaSnapshot(generatedAt: current.generatedAt, providers: [], failures: [])
    let cleared = current.replacingResults(forAccountIDs: [accountID], from: empty)
    try snapshotStore.save(cleared)
    snapshot = cleared
    if syncSnapshotToWidgetStore(cleared) { reloadWidgetTimelines() }
  }

  private func updateProviderStyle(
    for accountID: String,
    saveTiming: ConfigurationSaveTiming = .immediate,
    mutate: (inout ProviderStyleSettings) -> Void
  ) {
    var style = providerStyle(for: accountID)
    style.provider = account(withID: accountID)?.provider
    mutate(&style)
    providerStyleSettings[accountID] = style
    saveStyleConfiguration(timing: saveTiming)
  }

  private func updateWidgetBackgroundOverride(
    for target: WidgetBackgroundTarget,
    saveTiming: ConfigurationSaveTiming = .immediate,
    mutate: (inout WidgetBackgroundOverride) -> Void
  ) {
    switch target {
    case .dashboard:
      var override = widgetBackgroundSettings.dashboard
      mutate(&override)
      widgetBackgroundSettings.dashboard = override
    case .trend:
      var override = widgetBackgroundSettings.trend
      mutate(&override)
      widgetBackgroundSettings.trend = override
    }

    saveStyleConfiguration(timing: saveTiming)
  }

  private func saveStyleConfiguration(timing: ConfigurationSaveTiming) {
    switch timing {
    case .immediate: saveConfiguration()
    case .coalesced: scheduleConfigurationSave()
    }
  }

  private func nextDisplayName(for provider: QuotaProvider) -> String {
    let existingNames = Set(
      providerAccounts
        .filter { $0.provider == provider }
        .map { $0.resolvedDisplayName.lowercased() }
    )
    let baseName = provider.displayName
    if !existingNames.contains(baseName.lowercased()) {
      return baseName
    }

    var suffix = 2
    while existingNames.contains("\(baseName) \(suffix)".lowercased()) {
      suffix += 1
    }
    return "\(baseName) \(suffix)"
  }

  private func runtimeConfigurations() -> [ProviderRuntimeConfiguration] {
    providerAccounts.map { $0.runtimeConfiguration() }
  }

  private func loadSettingsFromPreferredStore() throws -> AppSettings {
    return try settingsStore.load()
  }

  private func loadSnapshotFromPreferredStore() throws -> QuotaSnapshot? {
    return try snapshotStore.load(policy: .recover)
  }

  private func currentSettings() -> AppSettings {
    AppSettings(
      refreshIntervalMinutes: refreshIntervalMinutes,
      accounts: providerAccounts,
      widgetStyle: widgetStyle,
      widgetBackgroundSettings: widgetBackgroundSettings,
      providerStyleSettings: providerAccounts.map { account in
        providerStyle(for: account.id)
      },
      widgetVisibility: widgetVisibility,
      providerTileSlots: providerTileSlots,
      alertSettings: alertSettings
    )
  }

  private func reconcileSnapshotWithCurrentAccounts() {
    guard let currentSnapshot = snapshot else { return }

    let activeAccounts = providerAccounts.filter { $0.isEnabled && $0.hasRequiredCredentials }
    let reconciled = currentSnapshot.reconciled(with: activeAccounts)
      .applyingVeniceSubscriptionAllowances(from: activeAccounts)
      .restoringVeniceDailyEstimates(from: recentHistory, now: Date())
    guard reconciled != currentSnapshot else { return }

    snapshot = reconciled
    do {
      try snapshotStore.save(reconciled)
    } catch {
      print("[LLimit] Snapshot reconciliation save failed: \(error.localizedDescription)")
    }

    if syncSnapshotToWidgetStore(reconciled) {
      reloadWidgetTimelines()
    }
  }

  private func purgeHistory(for account: ProviderAccount?) {
    guard let account else { return }

    var accountIDs: Set<String> = [account.id]
    if !providerAccounts.contains(where: { $0.provider == account.provider }) {
      accountIDs.insert(account.provider.rawValue)
    }

    do {
      try historyStore.remove(accountIDs: accountIDs)
    } catch {
      print("[LLimit] Local history purge failed: \(error.localizedDescription)")
    }
    reloadRecentHistory()
    purgeWidgetHistory(accountIDs: accountIDs)
  }

  private func purgeWidgetHistory(accountIDs: Set<String>) {
    do {
      guard let widgetHistoryStore = appGroupHistoryStore() else {
        print("[LLimit] Widget history purge failed: no App Group history store available")
        return
      }
      try widgetHistoryStore.remove(accountIDs: accountIDs)
      reloadWidgetTimelines()
    } catch {
      print("[LLimit] Widget history purge failed: \(error.localizedDescription)")
      invalidateAppGroupStores()
    }
  }

  private func reloadRecentHistory(now: Date = Date()) {
    recentHistory = (try? historyStore.loadRecent(days: Self.recentHistoryDays, now: now)) ?? []
  }

  private func restartAutoRefreshLoop() {
    autoRefreshTask?.cancel()

    autoRefreshTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else {
          return
        }

        let intervalNanoseconds = self.autoRefreshIntervalNanoseconds()
        do {
          try await Task.sleep(nanoseconds: intervalNanoseconds)
        } catch {
          return
        }

        if Task.isCancelled {
          return
        }

        await self.refreshNow()
      }
    }
  }

  private func autoRefreshIntervalNanoseconds() -> UInt64 {
    let clampedMinutes = min(
      max(refreshIntervalMinutes, AppSettings.refreshIntervalRange.lowerBound),
      AppSettings.refreshIntervalRange.upperBound
    )
    let seconds = UInt64(clampedMinutes * 60)
    return seconds * 1_000_000_000
  }

  private func shouldRefreshOnBootstrap(now: Date = Date()) -> Bool {
    guard !providerAccounts.isEmpty else {
      return false
    }

    guard let snapshot else {
      return true
    }

    // Upgrade cached one-off/30-day schedules without waiting for their normal
    // refresh interval. Account settings remain local; widgets receive usage only.
    for account in providerAccounts where account.isEnabled && account.hasRequiredCredentials {
      if account.provider == .longcat,
         let usage = snapshot.providers.first(where: { $0.accountID == account.id && $0.provider == .longcat }),
         usage.metrics.contains(where: { metric in
           // Older builds wrote the console's unzoned date only in the detail.
           // Refresh it from the provider so the widget gets a structured date.
           metric.expiryDateLabel == nil && metric.detail?.range(
             of: #"(?:Expires|expiry:) \d{4}-\d{2}-\d{2} "#, options: .regularExpression
           ) != nil
         }) { return true }
      guard let key = manualResetField(for: account.provider),
            let text = account.credentials[key], let cycle = MonthlyQuotaCycle(anchor: text) else { continue }
      guard let usage = snapshot.providers.first(where: { $0.accountID == account.id }) else { return true }
      if account.provider == .stepFun {
        // A configured fallback must not force fresh server resets onto the
        // manual schedule or apply it to top-ups and coding windows.
        if usage.metrics.contains(where: { metric in
          metric.id == "monthly-credits" && (metric.resetAt.map { $0 <= now } ?? true)
        }) { return true }
        continue
      }
      let metrics = usage.metrics.filter { $0.id != "plan-compensation_total_token" }
      if metrics.contains(where: { $0.resetAt != cycle.resetAt(after: now) }) { return true }
    }

    let clampedMinutes = min(
      max(refreshIntervalMinutes, AppSettings.refreshIntervalRange.lowerBound),
      AppSettings.refreshIntervalRange.upperBound
    )
    let maxAgeSeconds = TimeInterval(clampedMinutes * 60)
    return now.timeIntervalSince(snapshot.generatedAt) >= maxAgeSeconds
  }

  private static func color(fromHex hex: String?) -> Color {
    guard let components = parseHexColor(hex) else {
      return .clear
    }

    return Color(
      red: components.red,
      green: components.green,
      blue: components.blue,
      opacity: components.alpha
    )
  }

  private static func hexColor(from color: Color, allowTransparency: Bool) -> String? {
    guard let components = rgbaComponents(from: color) else {
      return nil
    }

    if allowTransparency && components.alpha <= 0.01 {
      return nil
    }

    let red = clampColorByte(components.red)
    let green = clampColorByte(components.green)
    let blue = clampColorByte(components.blue)

    if allowTransparency {
      let alpha = clampColorByte(components.alpha)
      return String(format: "#%02X%02X%02X%02X", red, green, blue, alpha)
    }

    return String(format: "#%02X%02X%02X", red, green, blue)
  }

  private static func rgbaComponents(from color: Color) -> (
    red: Double,
    green: Double,
    blue: Double,
    alpha: Double
  )? {
    let nsColor = NSColor(color)
    guard let converted = nsColor.usingColorSpace(.extendedSRGB) ?? nsColor.usingColorSpace(.sRGB) else {
      return nil
    }

    return (
      red: Double(converted.redComponent),
      green: Double(converted.greenComponent),
      blue: Double(converted.blueComponent),
      alpha: Double(converted.alphaComponent)
    )
  }

  private static func parseHexColor(_ value: String?) -> (
    red: Double,
    green: Double,
    blue: Double,
    alpha: Double
  )? {
    guard var raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }

    if raw.hasPrefix("#") {
      raw.removeFirst()
    }

    if raw.count == 3 || raw.count == 4 {
      raw = raw.map { "\($0)\($0)" }.joined()
    }

    guard raw.count == 6 || raw.count == 8, let parsed = UInt64(raw, radix: 16) else {
      return nil
    }

    if raw.count == 6 {
      let red = Double((parsed >> 16) & 0xFF) / 255.0
      let green = Double((parsed >> 8) & 0xFF) / 255.0
      let blue = Double(parsed & 0xFF) / 255.0
      return (red: red, green: green, blue: blue, alpha: 1)
    }

    let red = Double((parsed >> 24) & 0xFF) / 255.0
    let green = Double((parsed >> 16) & 0xFF) / 255.0
    let blue = Double((parsed >> 8) & 0xFF) / 255.0
    let alpha = Double(parsed & 0xFF) / 255.0
    return (red: red, green: green, blue: blue, alpha: alpha)
  }

  private static func clampColorByte(_ value: Double) -> Int {
    Int((max(0, min(1, value)) * 255.0).rounded())
  }

  @discardableResult
  private func syncSettingsToWidgetStore(_ settings: AppSettings) -> Bool {
    for attempt in 1...2 {
      guard let appGroupStore = appGroupSettingsStore() else {
        print("[LLimit] Settings sync failed: no App Group settings store available")
        invalidateAppGroupStores()
        continue
      }

      do {
        try appGroupStore.save(settings)
        print("[LLimit] Settings synced to widget store successfully")
        return true
      } catch {
        print("[LLimit] Settings sync attempt \(attempt) failed: \(error.localizedDescription)")
        invalidateAppGroupStores()
      }
    }

    return false
  }

  @discardableResult
  private func syncSnapshotToWidgetStore(_ snapshot: QuotaSnapshot) -> Bool {
    for attempt in 1...2 {
      guard let appGroupStore = appGroupSnapshotStore() else {
        print("[LLimit] Widget sync failed: no App Group store available")
        invalidateAppGroupStores()
        continue
      }

      do {
        try appGroupStore.save(snapshot)
        print("[LLimit] Snapshot synced to widget store successfully")
        print("[LLimit] Debug info:\n\(appGroupStore.debugInfo())")
        return true
      } catch {
        print("[LLimit] Widget sync attempt \(attempt) failed: \(error.localizedDescription)")
        invalidateAppGroupStores()
      }
    }

    return false
  }

  private func appGroupSettingsStore() -> SettingsStore? {
    resolveAppGroupStoresIfNeeded()
    return cachedAppGroupSettingsStore
  }

  private func appGroupSnapshotStore() -> SnapshotStore? {
    resolveAppGroupStoresIfNeeded()
    return cachedAppGroupSnapshotStore
  }

  private func appGroupHistoryStore() -> QuotaHistoryStore? {
    resolveAppGroupStoresIfNeeded()
    return cachedAppGroupHistoryStore
  }

  private func resolveAppGroupStoresIfNeeded() {
    guard
      cachedAppGroupSettingsStore == nil
        || cachedAppGroupSnapshotStore == nil
        || cachedAppGroupHistoryStore == nil
    else {
      return
    }

    do {
      let settingsURL = try SharedPaths.settingsFileURL()
      let snapshotURL = try SharedPaths.snapshotFileURL()
      let historyURL = try SharedPaths.historyFileURL()
      cachedAppGroupSettingsStore = SettingsStore(fileURL: settingsURL)
      cachedAppGroupSnapshotStore = SnapshotStore(
        fileURL: snapshotURL,
        appGroupIdentifier: SharedConstants.appGroupIdentifier
      )
      cachedAppGroupHistoryStore = QuotaHistoryStore(fileURL: historyURL)
      print("[LLimit] App Group container resolved: \(snapshotURL.deletingLastPathComponent().path)")
    } catch {
      print("[LLimit] Failed to resolve App Group container: \(error.localizedDescription)")
      invalidateAppGroupStores()
    }
  }

  private func invalidateAppGroupStores() {
    cachedAppGroupSettingsStore = nil
    cachedAppGroupSnapshotStore = nil
    cachedAppGroupHistoryStore = nil
  }

  @discardableResult
  private func syncHistoryToWidgetStore(_ snapshot: QuotaSnapshot, archive: QuotaHistoryStore.Archive?) -> Bool {
    for attempt in 1...2 {
      guard let appGroupStore = appGroupHistoryStore() else {
        print("[LLimit] History sync failed: no App Group history store available")
        invalidateAppGroupStores()
        continue
      }

      do {
        if let archive {
          try appGroupStore.save(archive)
        } else {
          try appGroupStore.append(snapshot)
        }
        return true
      } catch {
        print("[LLimit] History sync attempt \(attempt) failed: \(error.localizedDescription)")
        invalidateAppGroupStores()
      }
    }

    return false
  }

  /// Coalesce configuration and quota reloads to avoid exhausting WidgetKit's budget.
  private func reloadWidgetTimelines() {
    widgetReloadTask?.cancel()
    widgetReloadTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 800_000_000)
      if Task.isCancelled { return }
      WidgetCenter.shared.reloadAllTimelines()
      self?.widgetReloadTask = nil
    }
  }
}
