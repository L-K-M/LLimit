import XCTest
import QuotaCore
@testable import LLimitdCore

final class LumoAccountTests: XCTestCase {
  func testImportedSessionIsPrivateAndReplacementDropsPreviousHistory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = LinuxPaths(configHome: root.appendingPathComponent("config"), dataHome: root.appendingPathComponent("data"))
    let daemon = QuotaDaemon(paths: paths, coordinator: QuotaCoordinator(clients: []), environment: [:], log: { _ in })
    daemon.loadConfiguration()
    var login = DiscoveredCredential(stableID: "lumo:cli", provider: .lumo, suggestedName: "Lumo", sourceLabel: "Fixture",
      credentials: [CredentialField.lumoClientID: "linux-lumo-cli", CredentialField.lumoAccessToken: "fixture-token",
                    CredentialField.lumoSessionUID: "fixture-uid"])
    let account = try daemon.editingSettings { try $0.addAccount(provider: .lumo, credentials: login.credentials) }
    XCTAssertTrue(daemon.isDetectedCredentialImported(login))
    login.credentials[CredentialField.lumoSessionUID] = "another-uid"
    XCTAssertFalse(daemon.isDetectedCredentialImported(login))
    XCTAssertEqual(QuotaDaemon.editableCredentialKeys(of: account), [CredentialField.lumoSessionCookie])
    XCTAssertTrue(account.hasRequiredCredentials)
    XCTAssertEqual(daemon.settings.redactedCredentials().account(withID: account.id)?.credentials, [:])
    let saved = try SettingsStore(fileURL: paths.settingsFileURL).load().account(withID: account.id)
    XCTAssertEqual(saved?.credentials[CredentialField.lumoAccessToken], "fixture-token")

    let now = Date()
    let snapshot = QuotaSnapshot(generatedAt: now, providers: [ProviderUsage(accountID: account.id, provider: .lumo,
      title: "Lumo", metrics: [UsageMetric(id: "credit-balance", label: "API balance", remainingAmount: 5)], fetchedAt: now)], failures: [])
    try SnapshotStore(fileURL: paths.snapshotFileURL).save(snapshot)
    try QuotaHistoryStore(fileURL: paths.historyFileURL).save([snapshot])
    XCTAssertThrowsError(try daemon.editingSettings {
      try $0.updateAccount(account.id, credentials: .merging([CredentialField.lumoSessionCookie: "AUTH-a=value; REFRESH-a=extra"]))
    })
    XCTAssertEqual(try SnapshotStore(fileURL: paths.snapshotFileURL).load()?.providers.count, 1)
    let cookie = [CredentialField.lumoSessionCookie: "AUTH-new=fixture-new"]
    let changed = try daemon.editingSettings { try $0.updateAccount(account.id, credentials: .replacing(with: cookie)) }
    XCTAssertEqual(changed.credentials, cookie)
    XCTAssertEqual(try SnapshotStore(fileURL: paths.snapshotFileURL).load()?.providers.count, 0)
    XCTAssertTrue(try QuotaHistoryStore(fileURL: paths.historyFileURL).load().flatMap(\.providers).isEmpty)
  }
}
