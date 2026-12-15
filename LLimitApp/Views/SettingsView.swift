import SwiftUI
import AppKit
import QuotaCore

struct SettingsView: View {
  private enum SettingsItem: Hashable {
    case overview
    case general
    case appearance
    case widgets
    case addAccount
    case account(String)
  }

  private let accountTopAnchor = "account-top"

  /// One account text field. Drafts are keyed by account, so a draft always commits
  /// to the account it was typed for, whichever account is selected by then.
  private struct AccountFieldKey: Hashable {
    let accountID: String
    let field: EditableAccountField
  }

  /// Holds the hosting window by reference, so recording it never invalidates the view.
  private final class HostWindowReference {
    weak var window: NSWindow?
  }

  @ObservedObject var model: AppModel
  @ObservedObject var settingsWindow: SettingsWindowController
  @State private var selection: SettingsItem? = .overview
  @State private var inspectingCacheFile = false
  @State private var cacheFileResult: String?
  /// Uncommitted text of account name and credential fields. Saving a credential can
  /// clear a Venice account's history, so keystrokes stay here until the field commits:
  /// on Return, focus loss, leaving the field or account, window close, or quit.
  /// A rejected draft stays visible with its reason and is retried by the next commit.
  @State private var accountDrafts = PendingEdits<AccountFieldKey>()
  @FocusState private var focusedAccountField: AccountFieldKey?
  @State private var autofillingAccountIDs: Set<String> = []
  @State private var hostWindow = HostWindowReference()

  private let refreshIntervalOptions = [15, 30, 45, 60, 90, 120, 180]
  private let settingsLabelWidth: CGFloat = 180

  private var availableRefreshIntervalOptions: [Int] {
    Array(Set(refreshIntervalOptions + [model.refreshIntervalMinutes])).sorted()
  }

  private var pendingWidgetNavigation: SettingsWindowController.WidgetNavigation? {
    model.hasLoadedLocalState ? settingsWindow.widgetNavigation : nil
  }

  var body: some View {
    HSplitView {
      sidebar
        .frame(minWidth: 210, idealWidth: 240, maxWidth: 340, maxHeight: .infinity)

      detail
        .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .frame(
      minWidth: 720, idealWidth: 960, maxWidth: .infinity,
      minHeight: 480, idealHeight: 680, maxHeight: .infinity
    )
    .background(WindowAccessor { window in
      // The SwiftUI `Settings` window ships without the resizable style mask and with
      // its max size pinned to the content size. Force it open so the window can grow.
      window.styleMask.insert(.resizable)
      window.minSize = NSSize(width: 720, height: 480)
      window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      hostWindow.window = window
    })
    .navigationTitle("LLimit Settings")
    .sheet(item: $model.claudeTerminalSession) { session in
      ClaudeTerminalSheet(
        session: session, title: "Connect Claude",
        message: "Sign in with the Claude account you want to track. Each LLimit account has its own login. Your usual Claude Code login stays separate.",
        onClose: { model.dismissClaudeTerminal() })
    }
    .sheet(item: $model.codexLogin, onDismiss: { model.dismissCodexLogin() }) { _ in
      CodexLoginView(model: model)
    }
    .sheet(item: $model.mimoLogin, onDismiss: { model.dismissMiMoLogin() }) { session in
      MiMoLoginView(session: session, onClose: { model.dismissMiMoLogin() })
        .interactiveDismissDisabled()
    }
    .sheet(item: $model.stepFunLogin, onDismiss: { model.dismissStepFunLogin() }) { session in
      StepFunLoginView(session: session, onClose: { model.dismissStepFunLogin() })
        .interactiveDismissDisabled()
    }
    .sheet(item: $model.mistralLogin, onDismiss: { model.dismissMistralLogin() }) { session in
      MistralLoginView(session: session, onClose: { model.dismissMistralLogin() })
        .interactiveDismissDisabled()
    }
    .sheet(item: $model.miniMaxLogin, onDismiss: { model.dismissMiniMaxLogin() }) { session in
      MiniMaxLoginView(session: session, onClose: { model.dismissMiniMaxLogin() })
        .interactiveDismissDisabled()
    }
    .sheet(item: $model.balanceLogin, onDismiss: { model.dismissBalanceLogin() }) { session in
      BalanceLoginView(session: session, onClose: { model.dismissBalanceLogin() })
        .interactiveDismissDisabled()
    }
    .sheet(item: $model.veniceLogin, onDismiss: { model.dismissVeniceLogin() }) { session in
      VeniceLoginView(session: session, onClose: { model.dismissVeniceLogin() })
        .interactiveDismissDisabled()
    }
    .onChange(of: pendingWidgetNavigation, initial: true) { _, navigation in
      guard let navigation else { return }
      if case .account(let id) = navigation.destination, model.account(withID: id) != nil {
        selection = .account(id)
      } else {
        selection = .widgets
        settingsWindow.widgetNavigation = nil
      }
    }
    .onChange(of: model.providerAccounts.map(\.id)) { _, accountIDs in
      if case .account(let accountID) = selection, !accountIDs.contains(accountID) {
        if settingsWindow.widgetNavigation?.destination == .account(accountID) {
          selection = .widgets
          settingsWindow.widgetNavigation = nil
        } else {
          selection = .overview
        }
      }
    }
    .onChange(of: selection) { _, _ in
      commitAccountDrafts()
    }
    .onChange(of: focusedAccountField) { previousField, _ in
      if let previousField {
        // Disabling fields during Auto-fill must not commit an old draft just
        // before the imported authentication replaces it.
        if autofillingAccountIDs.contains(previousField.accountID), case .credential = previousField.field { return }
        commitAccountDraft(previousField)
      }
    }
    // The window is reused after closing (`isReleasedWhenClosed` is false), so closing
    // it does not reliably make this view disappear. Commit when it closes instead.
    // Rejected drafts survive the close and show again, with their reason, on reopen.
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
      guard let window = notification.object as? NSWindow, window === hostWindow.window else { return }
      model.dismissMiMoLogin()
      model.dismissStepFunLogin()
      model.dismissMistralLogin()
      model.dismissMiniMaxLogin()
      model.dismissBalanceLogin()
      commitAccountDrafts()
    }
    // One last attempt on quit. A draft that is still rejected cannot be saved and
    // is lost with the process; it is not retried.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
      commitAccountDrafts()
    }
    .onDisappear {
      commitAccountDrafts()
    }
  }

  // MARK: - Sidebar

  private var sidebar: some View {
    List(selection: $selection) {
      Section {
        Label("Overview", systemImage: "gauge.with.dots.needle.bottom.50percent")
          .tag(SettingsItem.overview)
        Button {
          commitAccountDrafts()
          BenchmarkWindowController.shared.show(model: model)
        } label: {
          Label("Benchmarks…", systemImage: "chart.bar.xaxis")
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .help("Open the benchmark window.")
      }

      Section("Accounts") {
        ForEach(model.providerAccounts) { account in
          accountSidebarRow(account)
            .tag(SettingsItem.account(account.id))
            .contextMenu {
              Button("Move Up") { model.moveProviderAccount(account.id, direction: .up) }
                .disabled(model.providerAccounts.first?.id == account.id)
              Button("Move Down") { model.moveProviderAccount(account.id, direction: .down) }
                .disabled(model.providerAccounts.last?.id == account.id)
            }
        }
        .onMove { offsets, destination in
          model.moveProviderAccounts(fromOffsets: offsets, toOffset: destination)
        }
        Label("Add Account…", systemImage: "plus.circle")
          .tag(SettingsItem.addAccount)
      }

      Section("Settings") {
        Label("General", systemImage: "gearshape")
          .tag(SettingsItem.general)
        Label("Appearance", systemImage: "paintpalette")
          .tag(SettingsItem.appearance)
        Label("Widgets", systemImage: "square.grid.2x2")
          .tag(SettingsItem.widgets)
      }
    }
    .listStyle(.sidebar)
  }

  private func accountSidebarRow(_ account: ProviderAccount) -> some View {
    let status = accountStatus(for: account)
    let canMoveUp = model.providerAccounts.first?.id != account.id
    let canMoveDown = model.providerAccounts.last?.id != account.id

    return HStack(spacing: 8) {
      Circle()
        .fill(status.color)
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 1) {
        Text(account.resolvedDisplayName)
          .lineLimit(1)
        Text(account.provider.displayName)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 4)
      Image(systemName: "line.3.horizontal")
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
    .padding(.vertical, 2)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(account.resolvedDisplayName), \(account.provider.displayName)")
    .accessibilityValue(status.label)
    .accessibilityActions {
      if canMoveUp { Button("Move Up") { model.moveProviderAccount(account.id, direction: .up) } }
      if canMoveDown { Button("Move Down") { model.moveProviderAccount(account.id, direction: .down) } }
    }
    .help("Drag to reorder accounts and their menu bar bars, or use Move Up and Move Down in the context menu.")
  }

  /// Dot and spoken status share one state machine.
  private enum AccountStatus {
    case disabled
    case refreshFailed
    case needsAttention
    case ready

    var color: Color {
      switch self {
      case .disabled: return .secondary
      case .refreshFailed: return .orange
      case .needsAttention: return .red
      case .ready: return .green
      }
    }

    var label: String {
      switch self {
      case .disabled: return "Disabled"
      case .refreshFailed: return "Refresh failed"
      case .needsAttention: return "Needs attention"
      case .ready: return "Ready"
      }
    }
  }

  private func accountStatus(for account: ProviderAccount) -> AccountStatus {
    guard account.isEnabled else { return .disabled }
    if accountFailure(for: account.id) != nil { return .refreshFailed }
    return model.isAccountAvailable(account.id) ? .ready : .needsAttention
  }

  // MARK: - Detail router

  @ViewBuilder
  private var detail: some View {
    switch selection ?? .overview {
    case .overview:
      overviewDetail
    case .general:
      scrollSection { generalSettingsSection }
    case .appearance:
      scrollSection { styleSettingsSection }
    case .widgets:
      scrollSection { widgetTilesSection }
    case .addAccount:
      addAccountDetail
    case .account(let accountID):
      accountTab(for: accountID)
    }
  }

  private func scrollSection<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    ScrollView {
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
  }

  // MARK: - Overview

  private var overviewDetail: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text("Overview")
            .font(.title2.weight(.semibold))
          Spacer()
          Button {
            Task { await model.refreshNow() }
          } label: {
            if model.isRefreshing {
              ProgressView().controlSize(.small)
                .accessibilityLabel("Refreshing")
            } else {
              Label("Refresh Now", systemImage: "arrow.clockwise")
            }
          }
          .buttonStyle(.borderedProminent)
          .disabled(!model.refreshAvailability.allowsRefresh)
          .help(model.refreshAvailability.help)
        }

        if model.providerAccounts.isEmpty {
          emptyAccountsCard
        }

        latestSnapshotCard

        if !model.statusMessage.isEmpty {
          Text(model.statusMessage)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(24)
    }
  }

  private var emptyAccountsCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("No accounts yet")
        .font(.subheadline.weight(.semibold))
      Text("Use “Add Account…” in the sidebar to add a provider — enter its credentials or import a login detected on this Mac, then Refresh.")
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  // MARK: - Add account

  private var addAccountDetail: some View {
    ScrollView {
      ProviderChooserView(isRefreshing: model.isRefreshing,
        detectedCredentials: model.detectedCredentials,
        addedCredentialIDs: Set(model.detectedCredentials.filter { model.isDetectedCredentialImported($0) }.map(\.stableID)),
        accountCounts: Dictionary(grouping: model.providerAccounts, by: \.provider).mapValues(\.count),
        isScanningCredentials: model.isScanningCredentials, hasScannedCredentials: model.hasScannedCredentials,
        discoveryDiagnostics: model.discoveryDiagnostics, discoveryImportMessage: model.discoveryImportMessage,
        onScan: { Task { _ = await model.scanForDetectedCredentials() } },
        onImport: { _ = model.importAccount(from: $0) },
        onOpen: { detected in
          if let account = model.providerAccounts.first(where: { detected.matchesStoredAccount($0) }) {
            selection = .account(account.id)
          }
        },
        onAdd: { provider in
          let account = model.addProviderAccount(provider: provider)
          selection = .account(account.id)
          if provider == .anthropic { model.connectClaudeAccount(account.id) }
          if provider == .openAI { model.connectCodexAccount(account.id) }
          if provider == .xiaomiMiMo { model.connectMiMoAccount(account.id) }
          if provider == .stepFun { model.connectStepFunAccount(account.id) }
          if provider == .mistral { model.connectMistralAccount(account.id) }
          if provider == .longcat || provider == .lumo { model.connectBalanceAccount(account.id) }
          if provider == .venice { model.connectVeniceAccount(account.id) }
        })
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
    .task { await model.scanForDetectedCredentialsAutomatically() }
  }

  private func inspectCacheFile() {
    let panel = NSOpenPanel()
    panel.title = "Inspect cache usage"
    panel.prompt = "Inspect"
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    guard let window = hostWindow.window else { return }
    panel.beginSheetModal(for: window) { result in
      guard result == .OK, let url = panel.url else { return }
      inspectingCacheFile = true
      cacheFileResult = nil
      Task { @MainActor in
        cacheFileResult = await Task.detached(priority: .utility) {
          do {
            let rate = try CacheUsageExport.read(url: url)
            return "\(rate.label) · \(rate.displayPercent)"
          } catch { return error.localizedDescription }
        }.value
        inspectingCacheFile = false
      }
    }
  }

  // MARK: - General

  private var generalSettingsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("General")
        .font(.title2.weight(.semibold))

      VStack(spacing: 0) {
        settingsRow(title: "Refresh interval") {
          Picker("", selection: model.refreshIntervalBinding()) {
            ForEach(availableRefreshIntervalOptions, id: \.self) { minutes in
              Text("\(minutes) min").tag(minutes)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .frame(minWidth: 160, maxWidth: 220, alignment: .leading)
          .accessibilityLabel("Refresh interval")
        }

        Divider()

        settingsRow(title: "Launch at Login") {
          Toggle("", isOn: model.launchAtLoginBinding())
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityLabel("Launch at login")
        }

        Divider()

        settingsRow(title: "Dashboard shortcut") {
          DashboardShortcutPicker(hotkeys: .shared)
        }

        Divider()

        settingsRow(title: "Harness cache hit rate") {
          VStack(alignment: .leading, spacing: 6) {
            Button("Inspect usage file…") { inspectCacheFile() }
              .disabled(inspectingCacheFile)
            if let cacheFileResult { Text(cacheFileResult).font(.caption).textSelection(.enabled) }
          }
          .help("Read token usage from an API response or harness export on this Mac.")
        }

        Divider()

        settingsRow(title: "Notifications") {
          VStack(alignment: .leading, spacing: 10) {
            settingsGroupCard(title: "Quota Alerts") {
              Toggle(
                "Enable quota alerts",
                isOn: model.alertSettingsBinding(for: \.enabled)
              )
              Toggle(
                "Alert on sign-in and unreadable usage",
                isOn: model.alertSettingsBinding(for: \.notifyOnFailure)
              )

              visibilityStepperRow(
                title: "Warn at or below %",
                value: model.alertThresholdBinding(for: \.warningPercent),
                range: QuotaAlertSettings.warningRange,
                displayedValue: model.alertSettings.warningPercent
              )
              visibilityStepperRow(
                title: "Critical at or below %",
                value: model.alertThresholdBinding(for: \.criticalPercent),
                range: QuotaAlertSettings.criticalRange,
                displayedValue: model.alertSettings.criticalPercent
              )
            }
          }
        }
        .help("Enabling alerts requests macOS notification permission. Alerts include low quota, observed resets, recovery, and mostly unused weekly or monthly windows.")

        Divider()

        settingsRow(title: "Visible information") {
          VStack(alignment: .leading, spacing: 10) {
            settingsGroupCard(title: "All Widgets") {
              Toggle(
                "Show percentages in widgets",
                isOn: model.widgetVisibilityBinding(for: \.showPercentageValues)
              )
            }

            settingsGroupCard(title: "Dashboard Widgets") {
              Toggle(
                "Show both limits in dashboard rows",
                isOn: model.widgetVisibilityBinding(for: \.showDualLimitPercentagesInDashboard)
              )
              Toggle(
                "Show progress bars in medium dashboard",
                isOn: model.widgetVisibilityBinding(for: \.showMediumProgressBars)
              )
              Toggle(
                "Show timestamp in dashboard widgets",
                isOn: model.widgetVisibilityBinding(for: \.showTimestamp)
              )
              Toggle(
                "Show failure count in dashboard widgets",
                isOn: model.widgetVisibilityBinding(for: \.showFailureCount)
              )
              Toggle(
                "Show summary in small dashboard",
                isOn: model.widgetVisibilityBinding(for: \.showOverviewMetricSummary)
              )

              visibilityStepperRow(
                title: "Accounts shown in small dashboard",
                value: model.widgetVisibilityIntBinding(for: \.smallDashboardProviderLimit, range: 1...4),
                range: 1...4,
                displayedValue: model.widgetVisibility.smallDashboardProviderLimit
              )

              visibilityStepperRow(
                title: "Accounts shown in medium dashboard",
                value: model.widgetVisibilityIntBinding(for: \.mediumProviderLimit, range: 1...12),
                range: 1...12,
                displayedValue: model.widgetVisibility.mediumProviderLimit
              )
            }

            settingsGroupCard(title: "Trend Widget") {
              Toggle(
                "Show short-term limits in trend chart",
                isOn: model.widgetVisibilityBinding(for: \.showShortTermLimitsInTrend)
              )
              .help("When off, the trend chart shows only long-term limits — usually the weekly ones. An account whose only limit is short-term keeps its line.")

              visibilityStepperRow(
                title: "Days shown in trend chart",
                value: model.widgetVisibilityIntBinding(for: \.trendHistoryDays, range: 1...30),
                range: 1...30,
                displayedValue: model.widgetVisibility.trendHistoryDays
              )

              trendChartAccountToggles
            }
          }
          .toggleStyle(.switch)
        }
      }
    }
  }

  private struct DashboardShortcutPicker: View {
    @ObservedObject var hotkeys: GlobalHotkeyService

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Picker("Dashboard shortcut", selection: Binding(get: { hotkeys.shortcut }, set: { hotkeys.select($0) })) {
          ForEach(DashboardHotkey.allCases, id: \.self) { shortcut in
            Text(shortcut.displayName).tag(shortcut)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(minWidth: 160, maxWidth: 220, alignment: .leading)

        if let error = hotkeys.registrationError {
          Label(error, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
        } else {
          Text("Shows or hides the floating dashboard from any app.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  /// One switch per enabled account, so a crowded chart can drop the lines
  /// you don't need. New accounts start charted. Disabled accounts never
  /// chart, so they get no switch; their choice returns when re-enabled.
  @ViewBuilder
  private var trendChartAccountToggles: some View {
    let enabledAccounts = model.providerAccounts.filter(\.isEnabled)
    if !enabledAccounts.isEmpty {
      Divider()

      Text("Accounts in trend chart")
        .font(.caption)
        .foregroundStyle(.secondary)

      ForEach(enabledAccounts) { account in
        Toggle(tileAccountLabel(for: account), isOn: model.trendChartAccountBinding(for: account.id))
      }
    }
  }

  // MARK: - Widgets

  private var widgetTilesSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Widgets")
        .font(.title2.weight(.semibold))

      Text("""
        Each numbered Provider Tile widget shows one account's quota rings. \
        Tiles left on Automatic fill with the accounts that aren't pinned to \
        another tile — place tiles 1 through \(AppSettings.providerTileSlotCount) \
        and they cover your accounts with no setup. Assignments here update the \
        desktop tiles immediately; the widgets themselves are not editable.
        """)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      VStack(spacing: 0) {
        ForEach(0..<AppSettings.providerTileSlotCount, id: \.self) { index in
          if index > 0 {
            Divider()
          }

          settingsRow(title: "Provider Tile \(index + 1)") {
            Picker("", selection: model.providerTileSlotBinding(for: index)) {
              Text(automaticLabel(forSlot: index)).tag("")
              ForEach(model.providerAccounts) { account in
                Text(tileAccountLabel(for: account))
                  .tag(account.id)
              }
              if let dangling = danglingTileAssignment(forSlot: index) {
                Text("Missing account").tag(dangling)
              }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 220, maxWidth: 320, alignment: .leading)
            .accessibilityLabel("Provider Tile \(index + 1) account")
          }
        }
      }
    }
  }

  /// Mirrors the widgets' resolution exactly, so the "Automatic" label names
  /// the account an unassigned tile will actually show.
  private var tileSettings: AppSettings {
    AppSettings(accounts: model.providerAccounts, providerTileSlots: model.providerTileSlots)
  }

  private func automaticLabel(forSlot index: Int) -> String {
    // Rank as if this slot were unassigned, since the label describes what
    // choosing "Automatic" would do.
    var settings = tileSettings
    if settings.providerTileSlots.indices.contains(index) {
      settings.providerTileSlots[index] = ""
    }
    let rank = settings.providerTileAutoRank(forSlot: index) ?? 0
    let candidates = settings.providerTileAutoCandidates()
    guard candidates.indices.contains(rank) else {
      return "Automatic (no account left)"
    }
    return "Automatic (\(candidates[rank].resolvedDisplayName))"
  }

  private func tileAccountLabel(for account: ProviderAccount) -> String {
    var label = "\(account.resolvedDisplayName) — \(account.provider.displayName)"
    if !account.isEnabled {
      label += " (disabled)"
    }
    return label
  }

  /// A stored assignment pointing at an account that no longer exists; surfaced
  /// so the picker doesn't render an empty selection.
  private func danglingTileAssignment(forSlot index: Int) -> String? {
    guard model.providerTileSlots.indices.contains(index) else { return nil }
    let value = model.providerTileSlots[index]
    guard !value.isEmpty else { return nil }
    return model.providerAccounts.contains(where: { $0.id == value }) ? nil : value
  }

  // MARK: - Appearance

  private var styleSettingsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Appearance")
        .font(.title2.weight(.semibold))

      VStack(spacing: 0) {
        settingsRow(title: "Style preset") {
          VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: model.widgetStylePresetBinding()) {
              Text("Custom").tag(model.customStylePresetID)
                .selectionDisabled(true)
              ForEach(model.stylePresets) { preset in
                Text(preset.displayName).tag(preset.id)
              }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel("Style preset")

            Text("Adjust any color below and the style becomes Custom.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(minWidth: 180, maxWidth: 260, alignment: .leading)
        }

        Divider()

        settingsRow(title: "Transparent background") {
          Toggle("", isOn: model.widgetTransparentBackgroundBinding())
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityLabel("Transparent background")
        }

        Divider()

        settingsRow(title: "Background color") {
          ColorPicker("", selection: model.widgetBackgroundColorBinding(), supportsOpacity: true)
            .labelsHidden()
            .frame(width: 48)
            .disabled(model.widgetStyle.useTransparentBackground)
            .accessibilityLabel("Background color")
        }

        Divider()

        settingsRow(title: "Dashboard background") {
          VStack(alignment: .leading, spacing: 8) {
            Toggle("Override global background", isOn: model.widgetBackgroundOverrideBinding(for: .dashboard))

            if model.widgetBackgroundOverride(for: .dashboard).useCustomBackground {
              HStack(spacing: 10) {
                Toggle("Transparent", isOn: model.widgetTransparentBackgroundBinding(for: .dashboard))
                  .toggleStyle(.switch)
                  .accessibilityLabel("Dashboard background transparent")
                Spacer()
                ColorPicker("", selection: model.widgetBackgroundColorBinding(for: .dashboard), supportsOpacity: true)
                  .labelsHidden()
                  .frame(width: 48)
                  .disabled(model.widgetBackgroundOverride(for: .dashboard).useTransparentBackground)
                  .accessibilityLabel("Dashboard background color")
              }
            }
          }
          .toggleStyle(.switch)
        }

        Divider()

        settingsRow(title: "Trend background") {
          VStack(alignment: .leading, spacing: 8) {
            Toggle("Override global background", isOn: model.widgetBackgroundOverrideBinding(for: .trend))

            if model.widgetBackgroundOverride(for: .trend).useCustomBackground {
              HStack(spacing: 10) {
                Toggle("Transparent", isOn: model.widgetTransparentBackgroundBinding(for: .trend))
                  .toggleStyle(.switch)
                  .accessibilityLabel("Trend background transparent")
                Spacer()
                ColorPicker("", selection: model.widgetBackgroundColorBinding(for: .trend), supportsOpacity: true)
                  .labelsHidden()
                  .frame(width: 48)
                  .disabled(model.widgetBackgroundOverride(for: .trend).useTransparentBackground)
                  .accessibilityLabel("Trend background color")
              }
            }
          }
          .toggleStyle(.switch)
        }

        Divider()

        settingsRow(title: "Limit color palette") {
          VStack(alignment: .leading, spacing: 6) {
            Picker("Limit color palette", selection: model.limitKindPaletteBinding()) {
              Text("Custom").tag("").selectionDisabled(true)
              ForEach(LimitKindPalette.allCases, id: \.self) { palette in
                Text(palette.displayName).tag(palette.rawValue)
              }
            }
            .labelsHidden()
            .pickerStyle(.menu)

            Text("Themes the default limit-window colors everywhere: rings, bars, sparklines, the menu bar, widgets and the trend chart. Adjust a color below and the palette becomes Custom.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .frame(minWidth: 180, maxWidth: 300, alignment: .leading)
        }

        Divider()

        settingsRow(title: "Limit colors") {
          VStack(alignment: .leading, spacing: 6) {
            Text("Default colors for limit windows in rings, bars, sparklines, and the trend chart. You can choose a primary color in each account's settings.")
              .font(.caption)
              .foregroundStyle(.secondary)

            ringColorPickerRow(
              title: QuotaWindowKind.session.displayName,
              binding: model.limitKindColorBinding(for: .session)
            )
            ringColorPickerRow(
              title: QuotaWindowKind.daily.displayName,
              binding: model.limitKindColorBinding(for: .daily)
            )
            ringColorPickerRow(
              title: QuotaWindowKind.weekly.displayName,
              binding: model.limitKindColorBinding(for: .weekly)
            )
            ringColorPickerRow(
              title: QuotaWindowKind.monthly.displayName,
              binding: model.limitKindColorBinding(for: .monthly)
            )
            ringColorPickerRow(
              title: "Other A",
              binding: model.limitKindColorBinding(for: .other, otherSlot: 0)
            )
            ringColorPickerRow(
              title: "Other B",
              binding: model.limitKindColorBinding(for: .other, otherSlot: 1)
            )
            ringColorPickerRow(
              title: "Unlimited",
              binding: model.limitKindUnlimitedColorBinding()
            )

            Button("Reset to defaults") {
              model.resetLimitKindColors()
            }
            .buttonStyle(.link)
            .font(.caption)
          }
        }

      }
    }
  }

  // MARK: - Latest snapshot card

  private var latestSnapshotCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Latest Snapshot")
          .font(.headline)
        Spacer()

        if let snapshot = model.snapshot {
          Text(snapshot.generatedAt.formatted(date: .abbreviated, time: .shortened))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      if let snapshot = model.snapshot {
        HStack(spacing: 8) {
          summaryPill(title: "Loaded", value: "\(snapshot.providers.count)", tint: .blue)
          summaryPill(
            title: "Failures",
            value: "\(snapshot.failures.count)",
            tint: snapshot.failures.isEmpty ? .green : .orange
          )
        }

        if snapshot.providers.isEmpty {
          Text(snapshot.failures.isEmpty
            ? "No account data in latest snapshot."
            : "Latest refresh returned failures only. No account data was loaded."
          )
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(snapshot.providers) { usage in
              HStack {
                Text(shortName(for: usage))
                  .font(.caption.weight(.semibold))
                  .frame(width: 110, alignment: .leading)
                  .lineLimit(1)

                if let metric = usage.metrics.first {
                  Text(metric.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                  Spacer()

                  Text(percentText(metric))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                } else {
                  Spacer()
                  Text("No metrics")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
        }

        if !snapshot.failures.isEmpty {
          Divider()
          VStack(alignment: .leading, spacing: 6) {
            ForEach(snapshot.failures) { failure in
              Text("\(failureTitle(for: failure)): \(failure.message)")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
            }
          }
        }
      } else {
        Text("No snapshot available yet. Use Refresh Now to fetch usage.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  // MARK: - Account detail

  private func codexCredentials(for account: ProviderAccount) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      let managed = model.codexAccountIsManaged(account.id)
      Button(model.codexLoginIsOpen(account.id) ? "Continue Sign-In" : managed ? "Reconnect OpenAI" : "Connect OpenAI") {
        commitAccountDrafts()
        model.connectCodexAccount(account.id)
      }
      .buttonStyle(.borderedProminent)
      .disabled(model.isRefreshing || (model.codexAccountIsBusy(account.id) && !model.codexLoginIsOpen(account.id)))

      if let email = model.codexAccountEmail(account.id) {
        Text(email).font(.subheadline).textSelection(.enabled)
      }
      Text("Each account signs in separately in your browser. Keep Codex installed to renew the login and load usage automatically.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      if let message = model.codexAccountMessages[account.id] {
        Text(message)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !managed {
        DisclosureGroup("Import or paste a token") {
          VStack(alignment: .leading, spacing: 10) {
            Text("Importing copies the current credentials into LLimit. To sign in independently of your usual Codex account, connect above.")
              .font(.caption)
              .foregroundStyle(.secondary)
            manualCredentials(for: account)
          }
          .padding(.top, 8)
        }
      }
    }
  }

  private func claudeCredentials(for account: ProviderAccount) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      let managed = ClaudeCodeProfile.profile(from: account.credentials) != nil
      Button(model.claudeLoginIsOpen(account.id) ? "Open Login Terminal" : managed ? "Reconnect Claude" : "Connect Claude") {
        commitAccountDrafts()
        model.connectClaudeAccount(account.id)
      }
      .buttonStyle(.borderedProminent)
      .disabled(model.isRefreshing || (model.claudeAccountIsBusy(account.id) && !model.claudeLoginIsOpen(account.id)))

      if let email = ClaudeCodeProfile.identity(from: account.credentials)?.email {
        Text(email).font(.subheadline).textSelection(.enabled)
      }
      Text("Each account signs in separately in an embedded terminal. Claude Code must stay installed for automatic renewal.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      if let message = model.claudeAccountMessages[account.id] {
        Text(message)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !managed {
        DisclosureGroup("Import or paste a token") {
          VStack(alignment: .leading, spacing: 10) {
            Text("Tokens imported here are not renewed automatically. Reimport them when they expire, or connect above.")
              .font(.caption)
              .foregroundStyle(.secondary)
            manualCredentials(for: account)
          }
          .padding(.top, 8)
        }
      }
    }
  }

  private func manualCredentials(for account: ProviderAccount, excludingFields: [String] = []) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if account.provider != .xiaomiMiMo && account.provider != .stepFun && account.provider != .mistral && account.provider != .longcat {
        HStack(spacing: 10) {
          Button {
            // Auto-fill replaces every credential field at once; a draft committed
            // later would overwrite it. A failed auto-fill keeps the drafts.
            autofillingAccountIDs.insert(account.id)
            Task {
              defer { autofillingAccountIDs.remove(account.id) }
              if await model.autofillCredentials(forAccountID: account.id) {
                discardCredentialDrafts(for: account.id)
              }
            }
          } label: {
            Label("Auto-fill from this Mac", systemImage: "sparkles")
          }
          .buttonStyle(.bordered)
          Text("Detects a \(account.provider.displayName) login from a local tool.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      ForEach(account.provider.credentialFields) { field in
        if !excludingFields.contains(field.key) && !CredentialField.cacheAnalyticsFields.contains(field.key) {
          credentialField(field, accountID: account.id)
        }
      }
    }
    .disabled(model.isScanningCredentials)
  }

  private func veniceCredentials(for account: ProviderAccount) -> some View {
    let connected = VeniceWebProfile.profile(from: account.credentials) != nil
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Button(connected ? "Reconnect Venice" : "Connect Venice") {
          commitAccountDrafts()
          model.connectVeniceAccount(account.id)
        }
        .buttonStyle(.borderedProminent)
        if connected {
          Button("Disconnect web sign-in") { model.disconnectVeniceAccount(account.id) }
        }
      }
      .disabled(model.isRefreshing)
      Text("Sign in for the remaining subscription percentage, including rolled-over credits, and the next refill. Add an API key to track daily DIEM as well.")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if let refill = accountUsage(for: account.id)?.metrics.first(where: { $0.id == VeniceWebSubscription.metricID })?.refillAt {
        Text("Next refill: \(refill.formatted(date: .abbreviated, time: .shortened))")
          .font(.caption)
      }
      if let message = model.veniceAccountMessages[account.id] {
        Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
      }
      DisclosureGroup("API key and manual subscription settings") {
        manualCredentials(for: account)
      }
    }
  }

  private func accountTab(for accountID: String) -> some View {
    ScrollViewReader { scroll in
      accountDetail(for: accountID)
        .onChange(of: pendingWidgetNavigation, initial: true) { _, navigation in
          guard navigation?.destination == .account(accountID),
                model.account(withID: accountID) != nil else { return }
          scroll.scrollTo(accountTopAnchor, anchor: .top)
          settingsWindow.widgetNavigation = nil
        }
    }
    .id(accountID)
  }

  @ViewBuilder
  private func accountDetail(for accountID: String) -> some View {
    if let account = model.account(withID: accountID) {
      let providerStyle = model.providerStyle(for: accountID)
      let credentialsAvailable = model.isAccountAvailable(accountID)
      let dataStatus = accountDataStatus(for: accountID)

      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          settingsRow(title: "Display name") {
            let nameKey = AccountFieldKey(accountID: accountID, field: .displayName)
            committingDraft(
              TextField("Account name", text: draftBinding(for: nameKey))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 340)
                .accessibilityLabel("Display name"),
              key: nameKey
            )
          }
          .id(accountTopAnchor)

          Divider()

          settingsRow(title: "Provider") {
            Text(account.provider.displayName)
              .font(.subheadline)
          }

          Divider()

          settingsRow(title: "Enabled") {
            Toggle("", isOn: model.accountEnabledBinding(for: accountID))
              .labelsHidden()
              .toggleStyle(.switch)
              .accessibilityLabel("Enabled")
          }

          Divider()

          providerStatusRow(
            title: "Credentials",
            message: model.status(for: accountID)?.detail ?? "Not checked",
            isPositive: credentialsAvailable
          )

          Divider()

          providerStatusRow(
            title: "Data",
            message: dataStatus.message,
            isPositive: dataStatus.isPositive
          )

          Divider()

          settingsRow(title: "Credentials") {
            if account.provider == .anthropic {
              claudeCredentials(for: account)
            } else if account.provider == .openAI {
              codexCredentials(for: account)
            } else if account.provider == .xiaomiMiMo {
              VStack(alignment: .leading, spacing: 10) {
                Button("Connect MiMo") { commitAccountDrafts(); model.connectMiMoAccount(account.id) }
                  .buttonStyle(.borderedProminent).disabled(model.isRefreshing)
                if account.hasRequiredCredentials && account.credentials[CredentialField.mimoBrowserSession] == nil {
                  Text("Connect MiMo to save a Xiaomi login for automatic renewal. Manual console cookies expire.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Text("Sign in to the API Platform to read Token Plan usage. MiMo Code login supplies an inference key; it does not supply this console session. LLimit stays signed in and renews automatically. Reconnect if Xiaomi asks.")
                  .font(.caption).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
                mimoResetDateField(for: AccountFieldKey(accountID: account.id, field: .credential(CredentialField.mimoResetAt)))
                DisclosureGroup("Manual setup") { manualCredentials(for: account, excludingFields: [CredentialField.mimoResetAt]) }
              }
            } else if account.provider == .venice {
              veniceCredentials(for: account)
            } else if account.provider == .longcat || account.provider == .lumo {
              VStack(alignment: .leading, spacing: 10) {
                let name = account.provider.displayName
                Button(account.hasRequiredCredentials ? "Reconnect \(name)" : "Connect \(name)") {
                  commitAccountDrafts(); model.connectBalanceAccount(account.id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isRefreshing)
                Text(account.provider == .lumo
                  ? "The first positive API balance and each increase set the estimated 100% mark. Sign in again when your Lumo session expires."
                  : "Tracks your remaining token allowance and pack expiry. When no allowance is reported, each token increase sets a new estimated 100% baseline. Pack expiry does not imply a refill. Sign in again if Longcat expires the session.")
                  .font(.caption).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
            } else if account.provider == .mistral {
              VStack(alignment: .leading, spacing: 10) {
                Button(account.hasRequiredCredentials ? "Reconnect Mistral" : "Connect Mistral") {
                  commitAccountDrafts(); model.connectMistralAccount(account.id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isRefreshing)
                Text("Tracks the included monthly allowance shared across Studio, API, and Vibe Code. Sign in again if Mistral expires the session.")
                  .font(.caption).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
            } else if account.provider == .stepFun {
              VStack(alignment: .leading, spacing: 10) {
                Button("Import Step Code login") {
                  autofillingAccountIDs.insert(account.id)
                  Task {
                    defer { autofillingAccountIDs.remove(account.id) }
                    if await model.autofillCredentials(forAccountID: account.id) {
                      discardCredentialDrafts(for: account.id)
                    }
                  }
                }
                .buttonStyle(.bordered)
                .disabled(model.isRefreshing || autofillingAccountIDs.contains(account.id))
                if let message = model.credentialAutofillMessages[account.id] {
                  Text(message)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Text(account.credentials[CredentialField.stepFunPlanKey]?.isEmpty == false
                  ? "Uses your imported personal Step Plan key. Reimport or connect below if the key is revoked."
                  : "Import a global personal Plan login saved by Step Code (step), or sign in below.")
                  .font(.caption).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
                Button(account.hasRequiredCredentials ? "Reconnect StepFun" : "Connect StepFun") {
                  commitAccountDrafts(); model.connectStepFunAccount(account.id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isRefreshing || autofillingAccountIDs.contains(account.id))
                Text("Sign in to StepFun inside LLimit. LLimit keeps each account separately signed in and renews automatically when possible. Reconnect if StepFun requires it.")
                  .font(.caption).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
                stepFunResetDateField(for: AccountFieldKey(accountID: account.id, field: .credential(CredentialField.stepFunResetAt)))
                stepFunPaceWindowField(for: AccountFieldKey(accountID: account.id, field: .credential(CredentialField.stepFunPaceWindow)))
              }
            } else {
              manualCredentials(for: account)
            }
          }

          Divider()

          settingsRow(title: "Subscription cost") {
            SubscriptionPricingEditor(pricing: account.subscriptionPricing) { pricing in
              model.updateSubscriptionPricing(accountID: accountID, pricing: pricing)
            }
            .id(accountID)
          }

          Divider()

          let analyticsFields = account.provider.credentialFields.filter { CredentialField.cacheAnalyticsFields.contains($0.key) }
          if !analyticsFields.isEmpty {
            settingsRow(title: "Cache hit rate") {
              DisclosureGroup("Analytics connection") {
                VStack(alignment: .leading, spacing: 12) {
                  if account.provider == .minimax {
                    let linkedGroup = account.credentials[CredentialField.minimaxAnalyticsGroupID]
                    HStack {
                      Button(linkedGroup?.isEmpty != false ? "Connect MiniMax Console" : "Reconnect MiniMax Console") {
                        commitAccountDrafts()
                        model.connectMiniMaxAnalytics(accountID)
                      }
                      .disabled(!account.hasRequiredCredentials || model.isRefreshing || autofillingAccountIDs.contains(accountID))
                      if linkedGroup?.isEmpty == false {
                        Button("Disconnect") { model.disconnectMiniMaxAnalytics(accountID) }
                          .disabled(model.isRefreshing)
                      }
                    }
                    if let group = linkedGroup, MiniMaxCacheSession.isValidGroupID(group) {
                      Text("Linked console group · " + group).font(.caption).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Manual connection") {
                      ForEach(analyticsFields) { field in credentialField(field, accountID: accountID) }
                    }
                  } else {
                    ForEach(analyticsFields) { field in credentialField(field, accountID: accountID) }
                  }
                }
                .padding(.top, 8)
              }
            }
            Divider()
          }

          settingsRow(title: "Primary color") {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 12) {
                ColorPicker("Primary color", selection: model.providerPrimaryColorBinding(for: accountID), supportsOpacity: false)
                  .labelsHidden()
                  .frame(width: 48)
                  .accessibilityLabel("Primary color")
                Button("Reset to automatic") {
                  model.resetProviderPrimaryColor(for: accountID)
                }
                .buttonStyle(.link)
                .disabled(providerStyle.primaryHexColor == nil)
              }
              Text("Colors this account's longest limit in its ring and chart line. Other limits keep their window colors.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }

          Divider()

          settingsRow(title: "Override global styling") {
            Toggle("", isOn: model.providerOverrideEnabledBinding(for: accountID))
              .labelsHidden()
              .toggleStyle(.switch)
              .accessibilityLabel("Override global styling")
          }

          if providerStyle.useCustomStyle {
            Divider()

            settingsRow(title: "Style preset") {
              VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: model.providerStylePresetBinding(for: accountID)) {
                  Text("Custom").tag(model.customStylePresetID)
                    .selectionDisabled(true)
                  ForEach(model.stylePresets) { preset in
                    Text(preset.displayName).tag(preset.id)
                  }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("Style preset")

                Text("Choose a preset or set a background below. Unmatched combinations show as Custom. Your primary color is kept when you change presets.")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .frame(minWidth: 180, maxWidth: 260, alignment: .leading)
            }

            Divider()

            settingsRow(title: "Transparent background") {
              Toggle("", isOn: model.providerTransparentBackgroundBinding(for: accountID))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel("Transparent background")
            }

            Divider()

            settingsRow(title: "Background color") {
              ColorPicker("", selection: model.providerBackgroundColorBinding(for: accountID), supportsOpacity: true)
                .labelsHidden()
                .frame(width: 48)
                .disabled(providerStyle.style.useTransparentBackground)
                .accessibilityLabel("Background color")
            }

          }

          Divider()

          settingsRow(title: "Actions") {
            HStack(spacing: 10) {
              Button {
                commitAccountDrafts()
                Task { await model.refreshNow() }
              } label: {
                if model.isRefreshing {
                  ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Refreshing")
                } else {
                  Text("Refresh Now")
                }
              }
              .buttonStyle(.borderedProminent)
              // A refresh would skip this account until its own sign-in ends.
              .disabled(!model.refreshAvailability.allowsRefresh || model.codexAccountIsBusy(accountID))
              .help(model.codexAccountIsBusy(accountID)
                ? "Waiting for this account’s OpenAI sign-in" : model.refreshAvailability.help)

              Button("Remove Account", role: .destructive) {
                model.removeProviderAccount(accountID: accountID)
              }
              .buttonStyle(.bordered)
              .disabled(model.isRefreshing || model.claudeAccountIsBusy(accountID) || model.codexAccountIsBusy(accountID))
            }
          }
          if model.claudeRemovalRetainsLogin(accountID) {
            Text("Removing this account will keep its local Claude login because renewal may still be running. LLimit will stop tracking the account.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
      }
    } else {
      Text("Account not found")
        .font(.headline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func credentialField(_ field: CredentialFieldDescriptor, accountID: String) -> some View {
    let key = AccountFieldKey(accountID: accountID, field: .credential(field.key))
    return VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(field.label)
          .font(.caption.weight(.semibold))
        if !field.isRequired {
          Text("Optional")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }

      if field.key == CredentialField.junieResetAt,
         model.account(withID: accountID)?.provider == .junie {
        junieResetDateField(for: key)
      } else if field.key == CredentialField.mimoResetAt,
         model.account(withID: accountID)?.provider == .xiaomiMiMo {
        mimoResetDateField(for: key)
      } else if field.key == CredentialField.stepFunResetAt,
         model.account(withID: accountID)?.provider == .stepFun {
        stepFunResetDateField(for: key)
      } else if field.key == CredentialField.stepFunPaceWindow,
         model.account(withID: accountID)?.provider == .stepFun {
        stepFunPaceWindowField(for: key)
      } else if field.isSecret {
        committingDraft(
          SecureField(field.label, text: draftBinding(for: key))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 520),
          key: key
        )
      } else {
        committingDraft(
          TextField(field.label, text: draftBinding(for: key))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 520),
          key: key
        )
      }

      if field.key != CredentialField.junieResetAt, field.key != CredentialField.mimoResetAt,
         field.key != CredentialField.stepFunResetAt, field.key != CredentialField.stepFunPaceWindow,
         let help = field.help, !help.isEmpty {
        Text(help)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private func formatResetDate(_ date: Date, for key: AccountFieldKey) {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    let minute = Calendar.current.dateInterval(of: .minute, for: date)?.start ?? date
    accountDrafts.edit(key, text: formatter.string(from: minute))
  }

  @ViewBuilder
  private func resetDateField(
    for key: AccountFieldKey,
    pickerLabel: String,
    helpText: String
  ) -> some View {
    let text = draftBinding(for: key).wrappedValue
    let isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

    Toggle("Set a purchase date", isOn: Binding(
      get: { !draftBinding(for: key).wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
      set: { enabled in
        if enabled {
          formatResetDate(Date(), for: key)
        } else {
          accountDrafts.edit(key, text: "")
        }
        commitAccountDraft(key)
      }
    ))
    .toggleStyle(.switch)

    if isEnabled {
      if let parsed = parseQuotaResetDate(text) {
        committingDraft(
          DatePicker("Purchase date and time", selection: Binding(
            get: { parseQuotaResetDate(draftBinding(for: key).wrappedValue) ?? parsed },
            set: {
              formatResetDate($0, for: key)
              commitAccountDraft(key)
            }
          ), displayedComponents: [.date, .hourAndMinute])
            .labelsHidden()
            .accessibilityLabel(pickerLabel),
          key: key
        )
      } else {
        committingDraft(
          TextField("YYYY-MM-DD or ISO 8601 timestamp", text: draftBinding(for: key))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 520),
          key: key
        )
        Text("Enter your purchase date as YYYY-MM-DD or an ISO 8601 timestamp with a timezone, or turn off the purchase date.")
          .font(.caption)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
    } else if let rejection = accountDrafts.rejection(for: key) {
      Text(rejection.message)
        .font(.caption)
        .foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }

    Text(helpText)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder
  private func junieResetDateField(for key: AccountFieldKey) -> some View {
    resetDateField(
      for: key,
      pickerLabel: "Junie purchase date and time",
      helpText: "Enter when you bought the subscription. Resets repeat every calendar month in UTC; the picker shows your local time. Shorter months use their last day. Leave off if unknown."
    )
  }

  @ViewBuilder
  private func mimoResetDateField(for key: AccountFieldKey) -> some View {
    resetDateField(
      for: key,
      pickerLabel: "MiMo purchase date and time",
      helpText: "Enter when you bought the subscription. Plan-credit resets repeat every calendar month in UTC; the picker shows your local time. Shorter months use their last day. Leave off if unknown."
    )
  }

  @ViewBuilder
  private func stepFunResetDateField(for key: AccountFieldKey) -> some View {
    resetDateField(
      for: key,
      pickerLabel: "StepFun purchase date and time",
      helpText: "Enter when you bought the subscription. This anchors monthly resets when StepFun reports none and can anchor the monthly pace period when a server reset is close. Resets repeat in UTC; the picker shows local time. Leave off if unknown."
    )
  }

  private func stepFunPaceWindowField(for key: AccountFieldKey) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Picker("Plan credit period", selection: Binding(
        get: { draftBinding(for: key).wrappedValue },
        set: { value in
          accountDrafts.edit(key, text: value)
          commitAccountDraft(key)
        }
      )) {
        Text("Automatic").tag("")
        Text("Weekly").tag("weekly")
        Text("Monthly").tag("monthly")
      }
      Text("Choose a period for the pace marker when StepFun supplies a reset but no period. Server resets remain authoritative; top-up credits are excluded.")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if let rejection = accountDrafts.rejection(for: key) {
        Text(rejection.message).font(.caption).foregroundStyle(.orange)
      }
    }
  }

  // MARK: - Account drafts

  private func draftBinding(for key: AccountFieldKey) -> Binding<String> {
    Binding(
      get: { accountDrafts.text(for: key) ?? model.account(withID: key.accountID)?.savedText(for: key.field) ?? "" },
      set: { accountDrafts.edit(key, text: $0) }
    )
  }

  /// Commits on Return and when the field leaves the screen, such as a collapsed
  /// disclosure group. Focus moving elsewhere commits through `focusedAccountField`.
  /// Shows why the last commit was rejected while the draft waits for another try.
  private func committingDraft(_ field: some View, key: AccountFieldKey) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      field
        .focused($focusedAccountField, equals: key)
        .onSubmit { commitAccountDraft(key) }
        .onDisappear { commitAccountDraft(key) }

      if let rejection = accountDrafts.rejection(for: key) {
        Text(rejection.message)
          .font(.caption)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func commitAccountDraft(_ key: AccountFieldKey) {
    accountDrafts.commit(key, using: saveAccountDraft)
  }

  /// Also runs before connecting or refreshing an account: clicking a button keeps
  /// text focus, and those actions should use what you typed.
  private func commitAccountDrafts() {
    accountDrafts.commitAll(using: saveAccountDraft)
  }

  private func saveAccountDraft(_ key: AccountFieldKey, _ text: String) -> AccountEditOutcome {
    model.commitAccountEdit(text, to: key.field, accountID: key.accountID)
  }

  private func discardCredentialDrafts(for accountID: String) {
    accountDrafts.discard { key in
      key.accountID == accountID && key.field != .displayName
    }
  }

  // MARK: - Shared row helpers

  private func providerStatusRow(
    title: String,
    message: String,
    isPositive: Bool
  ) -> some View {
    HStack(spacing: 16) {
      Text(title)
        .frame(width: settingsLabelWidth, alignment: .leading)

      HStack(spacing: 8) {
        Circle()
          .fill(isPositive ? Color.green : Color.red)
          .frame(width: 8, height: 8)
          .accessibilityHidden(true)
        Text(message)
          .font(.subheadline)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 8)
  }

  private func settingsRow<Content: View>(
    title: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    HStack(alignment: .top, spacing: 16) {
      Text(title)
        .frame(width: settingsLabelWidth, alignment: .leading)
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 8)
  }

  private func settingsGroupCard<Content: View>(
    title: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)

      VStack(alignment: .leading, spacing: 8) {
        content()
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func visibilityStepperRow(
    title: String,
    value: Binding<Int>,
    range: ClosedRange<Int>,
    displayedValue: Int
  ) -> some View {
    HStack(spacing: 10) {
      Text(title)
      Spacer()

      Stepper("", value: value, in: range)
        .labelsHidden()
        .accessibilityLabel(title)

      Text("\(displayedValue)")
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .frame(minWidth: 24, alignment: .trailing)
    }
  }

  private func ringColorPickerRow(title: String, binding: Binding<Color>) -> some View {
    HStack(spacing: 10) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(width: 130, alignment: .leading)

      ColorPicker("", selection: binding, supportsOpacity: false)
        .labelsHidden()
        .frame(width: 48)
        .accessibilityLabel(title)
    }
  }

  private func summaryPill(title: String, value: String, tint: Color) -> some View {
    HStack(spacing: 6) {
      Text(title)
      Text(value)
        .fontWeight(.semibold)
    }
    .font(.caption)
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .background(tint.opacity(0.16), in: Capsule())
    .foregroundStyle(tint)
  }

  // MARK: - Status helpers

  private func shortName(for usage: ProviderUsage) -> String {
    if !usage.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return usage.title
    }
    return usage.provider.displayName
  }

  private func failureTitle(for failure: ProviderFailure) -> String {
    if let account = model.account(withID: failure.accountID) {
      return account.resolvedDisplayName
    }

    if let account = soleConfiguredAccount(for: failure.provider), failure.accountID == failure.provider.rawValue {
      return account.resolvedDisplayName
    }

    return failure.provider.displayName
  }

  private func accountDataStatus(for accountID: String) -> (message: String, isPositive: Bool) {
    guard let account = model.account(withID: accountID) else {
      return ("Account not found", false)
    }

    guard model.snapshot != nil else {
      return ("No snapshot available", false)
    }

    if let failure = accountFailure(for: accountID) {
      let cachedDataNote = accountUsage(for: accountID) != nil ? "\nShowing cached data." : ""
      return ("Refresh failed: \(failure.message)\(cachedDataNote)", false)
    }

    if let usage = accountUsage(for: accountID) {
      if account.provider == .venice, let warning = usage.warning { return (warning, false) }
      return ("Data loaded", true)
    }

    if !account.isEnabled {
      return ("Account disabled", false)
    }

    if !account.hasRequiredCredentials {
      return ("Credentials incomplete", false)
    }

    if hasAmbiguousProviderKeyedSnapshotEntry(for: account) {
      return ("Refresh again to match this account", false)
    }

    if let snapshot = model.snapshot, snapshot.providers.isEmpty, !snapshot.failures.isEmpty {
      return ("Latest refresh returned failures only", false)
    }

    return ("No data in latest snapshot", false)
  }

  private func accountUsage(for accountID: String) -> ProviderUsage? {
    guard let snapshot = model.snapshot else {
      return nil
    }

    if let exactMatch = snapshot.providers.first(where: { $0.accountID == accountID }) {
      return exactMatch
    }

    guard
      let account = model.account(withID: accountID),
      soleConfiguredAccount(for: account.provider) != nil
    else {
      return nil
    }

    return snapshot.providers.first { usage in
      usage.provider == account.provider && usage.accountID == account.provider.rawValue
    }
  }

  private func accountFailure(for accountID: String) -> ProviderFailure? {
    guard let account = model.account(withID: accountID),
          let failures = model.snapshot?.preferredFailures else { return nil }
    let key = QuotaAccountKey(provider: account.provider, accountID: accountID)
    if let exactMatch = failures[key] { return exactMatch }
    guard soleConfiguredAccount(for: account.provider) != nil else { return nil }
    return failures[QuotaAccountKey(provider: account.provider, accountID: account.provider.rawValue)]
  }

  private func soleConfiguredAccount(for provider: QuotaProvider) -> ProviderAccount? {
    let accounts = model.providerAccounts.filter { $0.provider == provider }
    return accounts.count == 1 ? accounts[0] : nil
  }

  private func hasAmbiguousProviderKeyedSnapshotEntry(for account: ProviderAccount) -> Bool {
    guard soleConfiguredAccount(for: account.provider) == nil, let snapshot = model.snapshot else {
      return false
    }

    return snapshot.providers.contains { usage in
      usage.provider == account.provider && usage.accountID == account.provider.rawValue
    } || snapshot.failures.contains { failure in
      failure.provider == account.provider && failure.accountID == account.provider.rawValue
    }
  }

  private func percentText(_ metric: UsageMetric?) -> String {
    guard let metric else {
      return "--"
    }

    if metric.isUnlimited {
      return "INF"
    }

    guard let remaining = metric.remainingPercent else {
      return "--"
    }

    return "\(remaining)%"
  }
}

/// Explicit Save keeps incomplete amounts and currencies out of persisted accounts.
/// A separate identity per account prevents a draft from being saved to a sibling.
private struct SubscriptionPricingEditor: View {
  let pricing: SubscriptionPricing?
  let save: (SubscriptionPricing?) -> AccountEditOutcome
  @State private var baseline: SubscriptionPricing?
  @State private var enabled: Bool
  @State private var amount: String
  @State private var currency: String
  @State private var billingPeriod: SubscriptionBillingPeriod
  @State private var errorMessage: String?
  @State private var saved = false

  init(pricing: SubscriptionPricing?, save: @escaping (SubscriptionPricing?) -> AccountEditOutcome) {
    self.pricing = pricing
    self.save = save
    _baseline = State(initialValue: pricing)
    _enabled = State(initialValue: pricing != nil)
    _amount = State(initialValue: pricing.map { String($0.amount) } ?? "")
    _currency = State(initialValue: pricing?.currency ?? "USD")
    _billingPeriod = State(initialValue: pricing?.billingPeriod ?? .monthly)
  }

  private var hasChanges: Bool {
    guard enabled else { return baseline != nil }
    return baseline == nil || Double(amount.trimmingCharacters(in: .whitespacesAndNewlines)) != baseline?.amount
      || currency.trimmingCharacters(in: .whitespacesAndNewlines) != baseline?.currency
      || billingPeriod != baseline?.billingPeriod
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Toggle("Track subscription price", isOn: $enabled)
        .toggleStyle(.checkbox)

      if enabled {
        HStack(spacing: 8) {
          TextField("Amount", text: $amount)
            .frame(minWidth: 90, maxWidth: 150)
            .accessibilityLabel("Subscription price")
          TextField("Currency", text: Binding(
            get: { currency }, set: { currency = $0.uppercased() }
          ))
          .frame(width: 70)
          .accessibilityLabel("Subscription currency")
          Picker("Billing period", selection: $billingPeriod) {
            ForEach(SubscriptionBillingPeriod.allCases, id: \.self) { period in
              Text(period.displayName).tag(period)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .accessibilityLabel("Subscription billing period")
        }
        .textFieldStyle(.roundedBorder)

        Text("Enter the price you actually pay and its three-letter currency code. Zero represents a free subscription. This account-owned setting is retained when you reconnect or reimport credentials.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack(spacing: 10) {
        Button("Save") { commit() }
          .disabled(!hasChanges)
        if hasChanges {
          Button("Reset") { load(pricing) }
          Text("Unsaved changes")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if saved {
          Text("Saved")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      if let errorMessage {
        Text(errorMessage)
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .onChange(of: pricing) { _, current in
      // External changes may update a clean editor, but never replace a draft.
      if !hasChanges, current != baseline { load(current) }
    }
    .onChange(of: hasChanges) { _, changed in
      if changed { saved = false }
      errorMessage = nil
    }
  }

  private func load(_ value: SubscriptionPricing?) {
    baseline = value
    enabled = value != nil
    amount = value.map { String($0.amount) } ?? ""
    currency = value?.currency ?? "USD"
    billingPeriod = value?.billingPeriod ?? .monthly
    errorMessage = nil
    saved = false
  }

  private func commit() {
    let proposed: SubscriptionPricing?
    if enabled {
      guard let value = Double(amount.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        errorMessage = AccountEditRejection.invalidSubscriptionPricing.message
        return
      }
      do {
        proposed = try SubscriptionPricing(amount: value,
          currency: currency.trimmingCharacters(in: .whitespacesAndNewlines), billingPeriod: billingPeriod).validated()
      } catch {
        errorMessage = AccountEditRejection.invalidSubscriptionPricing.message
        return
      }
    } else { proposed = nil }

    switch save(proposed) {
    case .applied, .unchanged:
      load(proposed)
      saved = true
    case .accountMissing:
      errorMessage = "This account is no longer available."
    case .rejected(let reason):
      errorMessage = reason.message
    }
  }
}

/// Reaches the AppKit `NSWindow` hosting a SwiftUI view so we can adjust window-level
/// properties SwiftUI doesn't expose (here: making the Settings window resizable).
private struct WindowAccessor: NSViewRepresentable {
  let configure: (NSWindow) -> Void

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async { [weak view] in
      if let window = view?.window { configure(window) }
    }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async { [weak nsView] in
      if let window = nsView?.window { configure(window) }
    }
  }
}
