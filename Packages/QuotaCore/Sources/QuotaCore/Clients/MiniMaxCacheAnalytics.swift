import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Validates the console's root-scoped OAuth cookie against the explicitly linked group.
public enum MiniMaxCacheSession {
  public struct Group: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
  }

  /// A single cookie value, optionally base64-padded. Never accept a name, header or copied command.
  public static func isValidToken(_ value: String) -> Bool {
    let bytes = value.utf8
    guard !bytes.isEmpty, bytes.count <= 8192 else { return false }
    let body = bytes.prefix(while: { $0 != 61 })
    let padding = bytes.dropFirst(body.count)
    return !body.isEmpty && padding.count <= 2 && padding.allSatisfy { $0 == 61 } && body.allSatisfy {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) ||
        [45, 46, 95, 126, 43, 47].contains($0)
    }
  }

  public static func isValidGroupID(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 32 && value.utf8.allSatisfy { (48...57).contains($0) }
  }

  public static func validManualValue(_ value: String, for field: String) -> Bool {
    if value.isEmpty || value.isEnvironmentReference { return true }
    switch field {
    case CredentialField.minimaxAnalyticsSession: return isValidToken(value)
    case CredentialField.minimaxAnalyticsGroupID: return isValidGroupID(value)
    default: return true
    }
  }

  public static func groups(token: String, httpClient: any HTTPClient) async throws -> [Group] {
    guard isValidToken(token) else { throw invalidCredentials }
    let request = request(URL(string: "https://platform.minimax.io/backend/group/list")!, token: token)
    let contents = try await ProviderCacheAnalytics(httpClient: httpClient).data(for: request)
    let list = try JSONDecoder().decode(ConsoleGroups.self, from: contents)
    guard (list.base_resp?.status_code ?? 0) == 0 else { throw invalidCredentials }
    return try list.groups.map { item in
      guard isValidGroupID(item.id) else { throw invalidReport }
      let name = item.group_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let safeName = !name.isEmpty && name.count <= 100 && name.rangeOfCharacter(from: .controlCharacters) == nil
      return Group(id: item.id, displayName: item.is_default == true ? "Personal space" : (safeName ? name : "Group " + item.id))
    }
  }

  /// Verify access to the selected group and its analytics even when the period contains no usage.
  public static func verify(token: String, groupID: String, httpClient: any HTTPClient) async throws {
    _ = try await rates(token: token, groupID: groupID, httpClient: httpClient)
  }

  fileprivate static func rates(token: String, groupID: String, httpClient: any HTTPClient) async throws -> [CacheHitRate] {
    guard isValidGroupID(groupID) else { throw invalidCredentials }
    let available = try await groups(token: token, httpClient: httpClient)
    guard available.contains(where: { $0.id == groupID }) else { throw invalidCredentials }
    var overview = request(URL(string: "https://platform.minimax.io/backend/account/token_plan/usage_overview?period=day")!, token: token)
    overview.setValue(groupID, forHTTPHeaderField: "X-Group-Id")
    let contents = try await ProviderCacheAnalytics(httpClient: httpClient).data(for: overview)
    let usage = try JSONDecoder().decode(ConsoleOverview.self, from: contents)
    guard (usage.base_resp?.status_code ?? 0) == 0, usage.language_model_token.value >= 0 else { throw invalidReport }
    guard usage.language_model_token.value > 0, let percent = usage.cache_hit_percent?.value else { return [] }
    guard let rate = CacheHitRate(label: "Linked console group · today UTC", fraction: percent / 100) else { throw invalidReport }
    return [rate]
  }

  private static func request(_ url: URL, token: String) -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("_token=" + token, forHTTPHeaderField: "Cookie")
    return request
  }

  private static var invalidCredentials: ProviderClientError {
    ProviderClientError(kind: .auth, message: "Verify the MiniMax console login and its linked group.")
  }

  private static var invalidReport: ProviderClientError {
    ProviderClientError(kind: .decoding, message: "MiniMax returned invalid usage details.")
  }
}

private struct ConsoleStatus: Decodable {
  let status_code: Int
}

private struct ConsoleGroups: Decodable {
  struct Group: Decodable {
    let id: String
    let group_name: String?
    let is_default: Bool?
    enum CodingKeys: String, CodingKey { case group_id, group_name, is_default }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      if let value = try? fields.decode(String.self, forKey: .group_id) { id = value }
      else { id = String(try fields.decode(UInt64.self, forKey: .group_id)) }
      group_name = try fields.decodeIfPresent(String.self, forKey: .group_name)
      is_default = try fields.decodeIfPresent(Bool.self, forKey: .is_default)
    }
  }
  let groups: [Group]
  let base_resp: ConsoleStatus?
}

private struct ConsoleOverview: Decodable {
  let base_resp: ConsoleStatus?
  let cache_hit_percent: DecimalField?
  let language_model_token: DecimalField

  struct DecimalField: Decodable {
    let value: Double
    init(from decoder: Decoder) throws {
      let field = try decoder.singleValueContainer()
      if let number = try? field.decode(Double.self) {
        value = number
      } else if let number = Double(try field.decode(String.self)), number.isFinite {
        value = number
      } else {
        throw ProviderClientError(kind: .decoding, message: "MiniMax returned invalid usage details.")
      }
    }
  }
}

extension ProviderCacheAnalytics {
  func miniMaxRates(_ configuration: ProviderRuntimeConfiguration, now: Date) async throws -> [CacheHitRate] {
    let credentials = configuration.credentials
    let token = credentials[CredentialField.minimaxAnalyticsSession] ?? ""
    let group = credentials[CredentialField.minimaxAnalyticsGroupID] ?? ""
    guard !token.isEmpty || !group.isEmpty else { return [] }
    if let rawExpiry = credentials[CredentialField.minimaxAnalyticsExpiresAt] {
      guard let expiry = Double(rawExpiry), expiry.isFinite, expiry > now.timeIntervalSince1970 else {
        throw ProviderClientError(kind: .auth, message: "Reconnect the expired MiniMax console session.")
      }
    }
    return try await MiniMaxCacheSession.rates(token: token, groupID: group, httpClient: httpClient)
  }
}
