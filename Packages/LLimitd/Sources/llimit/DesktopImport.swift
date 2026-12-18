import Foundation
import LLimitdCore
import QuotaCore

/// Private, single-use pipe to the desktop chooser. Send only display fields,
/// then wait for row indices. EOF (window closed) must never import anything.
/// Neither the settings lock nor a writable settings session spans the prompt.
private struct LoginChoice: Encodable {
  let name: String
  let source: String
  let imported: Bool
  let separate: Bool
}

private struct DesktopScan: Encodable {
  let choices: [LoginChoice]
  let active: Int
}

func desktopImport() {
  let environment = ProcessInfo.processInfo.environment
  guard let home = environment["HOME"], home.hasPrefix("/") else { fail("No home directory.") }
  let daemon = QuotaDaemon(paths: LinuxPaths(), makeDiscovery: {
    CredentialDiscovery(homeDirectories: [URL(fileURLWithPath: home)], environment: environment)
  }, log: { _ in })
  daemon.loadConfiguration(access: .inspect)
  guard daemon.settingsLoadError == nil else { fail("Could not read account settings.") }
  daemon.scanForDetectedCredentials()
  let scan = daemon.detectedCredentials
  let choices = scan.map { login in
    let separate: Bool
    if case .updateCandidates = daemon.importMatch(for: login, among: scan) {
      separate = true
    } else {
      separate = false
    }
    return LoginChoice(name: login.suggestedName, source: login.sourceLabel,
                       imported: daemon.isDetectedCredentialImported(login), separate: separate)
  }
  let active = daemon.settings.accounts.filter { $0.isEnabled && $0.missingCredentialLabels.isEmpty }.count
  guard var line = try? JSONEncoder().encode(DesktopScan(choices: choices, active: active)) else {
    fail("Could not list local logins.")
  }
  line.append(0x0a)
  FileHandle.standardOutput.write(line)

  guard let answer = readLine() else { return }
  guard let indices = try? JSONDecoder().decode([Int].self, from: Data(answer.utf8)),
        Set(indices).count == indices.count,
        indices.allSatisfy({ choices.indices.contains($0) && !choices[$0].imported }) else {
    fail("Invalid selection.")
  }
  guard !indices.isEmpty else { return }

  // A login may have changed while the window was open. Never substitute
  // another account for the one the user saw or import a superseded grant.
  daemon.scanForDetectedCredentials()
  let selected = indices.map { scan[$0] }
  guard selected.allSatisfy(daemon.detectedCredentials.contains) else {
    fail("A login changed. Scan again.")
  }
  do {
    try daemon.editingSettings { transaction in
      for login in selected where !daemon.isDetectedCredentialImported(login) {
        try transaction.importAccount(from: login)
      }
    }
  } catch {
    fail("Could not save every selected account.")
  }
}
