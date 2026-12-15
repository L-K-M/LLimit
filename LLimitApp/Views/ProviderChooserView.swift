import SwiftUI
import QuotaCore

/// Browsing never creates accounts; detected Add and provider setup are explicit actions.
struct ProviderChooserView: View {
  let isRefreshing: Bool
  let detectedCredentials: [DiscoveredCredential]
  let addedCredentialIDs: Set<String>
  let accountCounts: [QuotaProvider: Int]
  let isScanningCredentials: Bool
  let hasScannedCredentials: Bool
  let discoveryDiagnostics: [String]
  let discoveryImportMessage: String?
  let onScan: () -> Void
  let onImport: (DiscoveredCredential) -> Void
  let onOpen: (DiscoveredCredential) -> Void
  let onAdd: (QuotaProvider) -> Void
  @State private var query = ""
  @State private var selectedProvider: QuotaProvider?
  @FocusState private var searchFocused: Bool
  @FocusState private var focusedProvider: QuotaProvider?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 8) {
        Text("Add Account")
          .font(.title2.weight(.semibold))
        Text("Add a login found on this Mac, or choose a provider to connect another account.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let selectedProvider {
        setup(for: selectedProvider)
      } else {
        catalog
      }
    }
  }

  private var catalog: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        TextField("Search services, companies, or plans", text: $query)
          .textFieldStyle(.plain)
          .focused($searchFocused)
          .accessibilityLabel("Search providers")
          .onSubmit {
            let matches = ProviderCatalog.search(query)
            guard matches.count == 1 else { return }
            searchFocused = false
            selectedProvider = matches[0].provider
          }
        if !query.isEmpty {
          Button {
            query = ""
            searchFocused = true
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Clear provider search")
        }
      }
      .padding(10)
      .background(.background, in: RoundedRectangle(cornerRadius: 8))
      .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }

      let matches = ProviderCatalog.search(query)
      let detectedMatches = ProviderCatalog.search(query, credentials: detectedCredentials)
      DetectedAccountsView(credentials: detectedMatches, addedCredentialIDs: addedCredentialIDs,
        isScanning: isScanningCredentials, hasScanned: hasScannedCredentials, query: query,
        diagnostics: discoveryDiagnostics, errorMessage: discoveryImportMessage,
        onScan: onScan, onAdd: onImport, onOpen: onOpen)

      Divider().padding(.vertical, 4)
      if !matches.isEmpty || detectedMatches.isEmpty {
        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          ? "Connect another provider" : (matches.count == 1 ? "1 provider found" : "\(matches.count) providers found"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      }

      if matches.isEmpty && detectedMatches.isEmpty {
        ContentUnavailableView {
          Label("No matching providers", systemImage: "magnifyingglass")
        } description: {
          Text("Try a service name like Codex, a company like Cognition, or a plan like GLM.")
        } actions: {
          Button("Show All Providers") { query = "" }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
          ForEach(matches) { entry in
            Button {
              searchFocused = false
              selectedProvider = entry.provider
            } label: {
              HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                  HStack(spacing: 6) {
                    Text(entry.title)
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(.primary)
                    if let count = accountCounts[entry.provider], count > 0 {
                      Text("\(count) added")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    }
                  }
                  Text(entry.context)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.tertiary)
                  .accessibilityHidden(true)
              }
              .frame(minHeight: 46)
              .padding(12)
              .contentShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(ProviderCardStyle())
            .focused($focusedProvider, equals: entry.provider)
            .overlay {
              if focusedProvider == entry.provider {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2)
                  .allowsHitTesting(false)
              }
            }
            .accessibilityLabel(providerAccessibilityLabel(entry))
            .accessibilityHint("Show account setup")
          }
        }
      }
    }
  }

  private func providerAccessibilityLabel(_ entry: ProviderCatalogEntry) -> String {
    let label = "\(entry.title), \(entry.context)"
    let count = accountCounts[entry.provider, default: 0]
    guard count > 0 else { return label }
    return "\(label), \(count) \(count == 1 ? "account" : "accounts") added"
  }

  private func setup(for provider: QuotaProvider) -> some View {
    let entry = ProviderCatalog.entry(for: provider)
    return VStack(alignment: .leading, spacing: 18) {
      Button {
        selectedProvider = nil
      } label: {
        Label("Choose Another Provider", systemImage: "chevron.left")
      }
      .buttonStyle(.borderless)

      VStack(alignment: .leading, spacing: 8) {
        Text(entry.title).font(.title3.weight(.semibold))
        Text(entry.context).font(.subheadline).foregroundStyle(.secondary)
        Text(entry.summary)
          .font(.subheadline)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)

        Text(connectionHelp(for: provider))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 6)

        Button(usesSignIn(provider) ? "Connect Account" : "Add Account") { onAdd(provider) }
          .buttonStyle(.borderedProminent)
          .disabled(usesSignIn(provider) && isRefreshing)
          .padding(.top, 8)

        if usesSignIn(provider) && isRefreshing {
          Text("Wait for the current refresh to finish before connecting.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(18)
      .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
  }

  private func usesSignIn(_ provider: QuotaProvider) -> Bool {
    [.anthropic, .openAI, .xiaomiMiMo, .stepFun, .mistral, .longcat, .lumo].contains(provider)
  }

  private func connectionHelp(for provider: QuotaProvider) -> String {
    switch provider {
    case .anthropic:
      return "Sign in inside LLimit with Claude Code installed on this Mac. Each account has its own login and renews automatically."
    case .openAI:
      return "Sign in with ChatGPT in your browser, using Codex installed on this Mac. Each account stays signed in separately."
    case .xiaomiMiMo:
      return "Sign in to the MiMo API Platform inside LLimit. LLimit renews the saved login automatically when possible."
    case .mistral:
      return "Sign in to Mistral Admin inside LLimit. Tracks included monthly Vibe Code and API allowances. Sign in again if Mistral expires the session."
    case .lumo:
      return "Sign in to Lumo inside LLimit with an account that can view the API balance. The dashboard requires a Lumo session. Reconnect when it expires."
    case .longcat:
      return "Sign in to the Longcat API Platform inside LLimit. Tracks your remaining token allowance and pack expiry. Sign in again if Longcat expires the session."
    case .stepFun:
      return "Import a global personal Plan login from Step Code in Found on this Mac, or sign in to StepFun inside LLimit."
    default:
      return "Add the account, then enter its credentials. To use a detected login, go back to Found on this Mac."
    }
  }
}

private struct ProviderCardStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(configuration.isPressed ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035),
                  in: RoundedRectangle(cornerRadius: 10))
      .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }
      .opacity(isEnabled ? 1 : 0.5)
  }
}
