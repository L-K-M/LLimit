public enum CredentialField {
  public static let cacheAnalyticsFields: Set<String> = [
    anthropicAnalyticsAdminKey, openAIAnalyticsAdminKey, mistralAnalyticsAPIKey,
    minimaxAnalyticsSession, minimaxAnalyticsGroupID
  ]
  public static let anthropicAccessToken = "anthropic.access_token"
  public static let anthropicAnalyticsAdminKey = "anthropic.analytics_admin_key"
  public static let anthropicProfileID = "anthropic.profile_id"
  public static let anthropicAccountID = "anthropic.account_id"
  public static let anthropicOrganizationID = "anthropic.organization_id"
  public static let anthropicEmail = "anthropic.email"
  public static let anthropicExpiresAt = "anthropic.expires_at"
  public static let anthropicCredentialSource = "anthropic.credential_source"
  public static let anthropicRenewalPending = "anthropic.renewal_pending"

  public static let openAIAccessToken = "openai.access_token"
  public static let openAIAnalyticsAdminKey = "openai.analytics_admin_key"
  public static let openAIAccountID = "openai.account_id"
  public static let openAIRefreshToken = "openai.refresh_token"
  public static let openAICodexProfileID = "openai.codex_profile_id"
  public static let openAICodexUserID = "openai.codex_user_id"
  public static let openAICodexEmail = "openai.codex_email"

  public static let zhipuAPIKey = "zhipu.api_key"
  public static let zaiAPIKey = "zai.api_key"

  public static let kimiAPIKey = "kimi.api_key"
  public static let kimiRefreshToken = "kimi.refresh_token"

  public static let googleRefreshToken = "google.refresh_token"
  public static let googleProjectID = "google.project_id"
  public static let googleEmail = "google.email"

  public static let devinAPIKey = "devin.api_key"
  public static let devinAPIServer = "devin.api_server"

  public static let metaMuseAPIKey = "meta-muse.api_key"

  public static let openCodeGoAPIKey = "opencode-go.api_key"

  public static let veniceAPIKey = "venice.api_key"
  public static let veniceCreditAllowance = "venice.credit_allowance"
  public static let veniceRefillAt = "venice.refill_at"
  public static let veniceWebProfile = "venice.web_profile"
  public static let veniceWebUserID = "venice.web_user_id"

  public static let clineAPIKey = "cline.api_key"

  public static let lumoSessionCookie = "lumo.session_cookie"
  public static let lumoCookieExpiry = "lumo.cookie_expiry"
  public static let lumoAccessToken = "lumo.access_token"
  public static let lumoSessionUID = "lumo.session_uid"
  public static let lumoClientID = "lumo.client_id"

  public static let commandCodeAPIKey = "commandcode.api_key"

  public static let minimaxAPIKey = "minimax.api_key"
  public static let minimaxAnalyticsSession = "minimax.analytics_session"
  public static let minimaxAnalyticsExpiresAt = "minimax.analytics_expires_at"
  public static let minimaxAnalyticsGroupID = "minimax.analytics_group_id"

  public static let mimoSessionCookies = "mimo.session_cookies"
  public static let mimoBrowserSession = "mimo.browser_session"
  public static let mimoResetAt = "mimo.reset_at"

  public static let junieAPIKey = "junie.api_key"
  public static let junieCreditAllowance = "junie.credit_allowance"
  public static let junieResetAt = "junie.reset_at"

  public static let stepFunSessionToken = "stepfun.session_token"
  public static let stepFunPlanKey = "stepfun.plan_key"
  public static let stepFunResetAt = "stepfun.reset_at"
  public static let stepFunPaceWindow = "stepfun.pace_window"
  public static let stepFunWebID = "stepfun.web_id"
  public static let stepFunBrowserSession = "stepfun.browser_session"
  public static let stepFunUserID = "stepfun.user_id"

  public static let copilotOAuthToken = "copilot.oauth_token"
  public static let copilotPATToken = "copilot.pat_token"
  public static let copilotUsername = "copilot.username"
  public static let copilotTier = "copilot.tier"

  public static let mistralSessionCookies = "mistral.session_cookies"
  public static let mistralAnalyticsAPIKey = "mistral.analytics_api_key"
  public static let mistralBrowserSession = "mistral.browser_session"
  public static let mistralUserID = "mistral.user_id"
  public static let mistralOrganizationID = "mistral.organization_id"

  public static let longcatSessionCookies = "longcat.session_cookies"
  public static let longcatBrowserSession = "longcat.browser_session"
  public static let longcatUserID = "longcat.user_id"
  public static let longcatSessionOrigin = "longcat.session_origin"
}
