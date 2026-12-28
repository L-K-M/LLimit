# AGENTS.md

## What this is

**LLimit** tracks remaining LLM subscription quota across multiple providers on two
platforms: a **macOS** menu-bar app + WidgetKit widgets, and a
headless **Linux** daemon + CLI (`llimit`) with status-bar modules. On both, **the
app owns account management**: the user adds/edits/removes accounts inside LLimit,
including multiple accounts per provider, and credentials are stored by LLimit.
Manual and imported accounts do not require the source tool at runtime. Optional
managed Claude Code and Codex connections on macOS depend on the installed official
CLI for login and renewal, with a private profile for each account.

`CredentialDiscovery` exists only as an *optional import shortcut* — it can detect a
login from a locally installed tool (Claude Code, Codex, Copilot, Antigravity,
OpenCode, Devin CLI, Muse Code, Venice CLI, Cline, Junie, Step Code, Command Code, Lumo Code)
so the user can one-click create a pre-filled account instead of pasting a token. Once
imported, the account is copied into and owned by LLimit.

Managed Claude connections use the embedded terminal and an account-specific
`CLAUDE_CONFIG_DIR` under `~/Library/Application Support/LLimit/ClaudeProfiles/`.
Claude Code remains the sole owner of refresh-token rotation and storage. LLimit
caches the access token and verified account/organization identity; it never saves
Claude refresh tokens in its settings or alters the user's normal CLI login.

Managed OpenAI connections use browser sign-in through Codex's app-server and an
account-specific `CODEX_HOME` under
`~/Library/Application Support/LLimit/CodexProfiles/`. Codex owns credential storage
and renewal, and provides usage through app-server. LLimit stores the profile
reference and verified account identity, without copying Codex tokens into its
settings. The user's normal Codex login and existing imported accounts stay separate.

Providers: Claude (Anthropic), OpenAI/ChatGPT, GitHub Copilot, Zhipu, Z.ai, Kimi,
Google Antigravity, Devin, Meta Muse, OpenCode Go, Venice, Cline, JetBrains Junie,
MiniMax M Plan, Xiaomi MiMo personal Token Plan, StepFun Step Plan, Mistral, Longcat,
Command Code, Proton Lumo.

## Layout

- `Packages/QuotaCore` — pure-Foundation Swift package (the "brain"). No SwiftUI /
  AppKit / WidgetKit. **Compiles and is unit-tested on Linux** (`swift test`), so put
  all non-UI logic here.
  - `CredentialDiscovery.swift` — scans local config files for credentials.
  - `ClaudeCodeProfile.swift`, `ClaudeCodeProcess.swift` — profile identity/adoption
    rules and isolated CLI renewal execution; Security framework access stays in the app.
  - `ClaudeCodeKeychain.swift` — reads and deletes Claude Code's Keychain items through
    `/usr/bin/security`, with a deadline.
  - `Clients/*.swift` — one `QuotaProviderClient` per provider API.
  - `QuotaCoordinator.swift` — fans out client calls in parallel into a `QuotaSnapshot`.
  - `Models.swift`, `*Store.swift`, `Utilities.swift`.
- `LLimitApp/` — the menu-bar app (`MenuBarExtra`), `AppModel`, settings UI.
- `LLimitWidgetExtension/` — dashboard, trend, and configurable provider/account widgets.
- `Shared/SharedConstants.swift` — App Group id + shared file paths, used by both targets.
- `Packages/LLimitd` — the Linux port (SwiftPM, no third-party deps; depends on
  QuotaCore by path). Runs on macOS too, which is where its unit tests execute in
  macOS CI. See `Packages/LLimitd/README.md`.
  - `Sources/LLimitdCore/LinuxPaths.swift` — XDG paths replacing SharedConstants:
    settings in `$XDG_CONFIG_HOME/LLimit/quota-settings.json` (mode 600,
    credentials), snapshot/history in `$XDG_DATA_HOME/LLimit/` (credential-free).
  - `Sources/LLimitdCore/QuotaDaemon.swift` — headless AppModel/RefreshService
    equivalent: settings, refresh loop, account mutations, token hygiene.
  - `Sources/LLimitdCore/SettingsLock.swift` — flock on a `quota-settings.lock`
    sidecar (the settings file itself can't be flocked: saves are atomic renames).
    Serializes the daemon's token-refresh writes against `llimit accounts …` edits
    from another process. The daemon holds it only around the settings load and
    around the merge-save (`mergeAndSaveSettings` three-way merges credential
    deltas onto a fresh read) — never across a network fetch.
  - `Sources/LLimitdCore/StatusRenderer.swift` — `llimit status` output and the
    `status --json` bar contract (`text`/`tooltip`/`class`/`percentage` +
    `accounts`), built only from the snapshot.
  - `Sources/LLimitdCore/QuotaAlerts.swift`, `AlertDelivery.swift`: opt-in
    `daemon --notify`/`--on-event` delivery of QuotaCore's `QuotaEvents`. Hooks get
    an env-only payload: never provider error text or credentials.
  - `Sources/llimit/main.swift` — the CLI (accounts add/list/import/enable/
    disable/remove, refresh, status, daemon, paths).
  - `examples/` — waybar/polybar/eww modules consuming the JSON contract.
  - `systemd/` — user units (daemon service, or one-shot + timer).
  - `packaging/build-deb.sh` — assembles the `.deb` from a static musl build.

## Data flow

macOS:

1. The user manages `[ProviderAccount]` in Settings → Accounts (add/rename/enable/
   remove, multiple per provider, credentials entered or imported).
2. `AppModel.scanForDetectedCredentials()` (optional) runs `CredentialDiscovery().discover()`
   plus the macOS Keychain for Claude → `[DiscoveredCredential]`; `importAccount(from:)`
   copies one into a new owned account. Managed Claude accounts instead connect
   through the embedded terminal and refresh from their own profile's namespace.
   Managed OpenAI accounts connect through Codex browser sign-in and fetch usage
   through their profile's app-server process.
3. `QuotaCoordinator` fetches usage from each enabled account's provider in parallel.
4. The `QuotaSnapshot` is written to the App Group container; settings + history too.
5. `WidgetCenter.reloadAllTimelines()` triggers the widgets, which read the snapshot.

Linux:

1. The user manages accounts via `llimit accounts …` (a separate process from the
   daemon; `SettingsLock` serializes their writes).
2. `llimit daemon` (systemd user service or timer) reloads settings each cycle and
   runs the same `QuotaCoordinator` fetch, including identity-matched token
   adoption/refresh for Codex. Claude accounts use their saved access tokens;
   expired imports/manual tokens require explicit reimport or replacement.
3. The snapshot lands in `$XDG_DATA_HOME/LLimit/quota-snapshot.json`.
4. Bars poll `llimit status --json`, which renders the snapshot — never the
   settings file — into the waybar-style JSON contract. The example bar modules
   are pure config; adding a key to the contract is fine, renaming is not.

## Hard constraints

- LLimit account credentials are stored **locally only** in the app's own settings file
  (`~/Library/Application Support/LLimit/` on macOS, `$XDG_CONFIG_HOME/LLimit/` on
  Linux, mode `600`). Anything written to the App Group / widget store, the
  snapshot/history files, `llimit status` output, or logs must be redacted via
  `AppSettings.redactedCredentials()` — the display surfaces never need credentials.
- Managed Claude profiles are the exception to settings-only credential storage:
  the official CLI owns their refresh tokens in its profile-specific Keychain or
  credential file. Keep profile directories mode `700` and credential files mode
  `600`. Pass renewal material only to that CLI process; never log it or persist
  it in LLimit settings. A timed-out renewal may still be rotating its grant:
  retain the process, preserve the pending marker, and never replay the old token.
- Read and delete a managed profile's Keychain item only through `/usr/bin/security`
  (`ClaudeCodeKeychain`). Claude Code writes it with that tool, so the item trusts
  only `security`, and every renewal rewrite drops any grant given to LLimit. An
  in-process Security framework read would ask for the login password after each one.
- Never replace every Claude account with the current global CLI token. Managed
  profiles must match profile UUID plus verified account and organization UUIDs;
  imports without verified identity remain unchanged until explicit reimport.
- Managed Codex credentials are another exception to settings-only storage: the
  official CLI owns them in each private `CODEX_HOME`. Keep profile directories
  mode `700` and credential files mode `600`. LLimit must not adopt tokens from
  global Codex/OpenCode files into managed accounts or rotate their refresh tokens
  itself. Verify account identity before committing a login or publishing usage;
  never copy app-server authentication material to logs, snapshots, or widgets.
  Acquire an exclusive durable operation record before launching app-server;
  remove it only after its child has exited. Timeouts keep the child and record.
  An orphaned record requires reconnecting into a fresh profile, not replaying
  a possibly rotated grant. Never remove a namespace with a pending operation.
- The host app is **not sandboxed** (the import shortcut reads `~/.claude`, `~/.codex`,
  `~/.config/github-copilot`, `~/.kimi`, `~/.kimi-code`, `~/.gemini`,
  `~/.local/share/opencode`, `~/.local/share/devin`, `~/.config/muse`, `~/.venice`,
  `~/.cline`, `~/.junie`, `~/.stepcode`, `~/.commandcode`, `~/.lumo`, and the Keychain).
  The widget extension **stays sandboxed**; it only reads the App Group container.
- MiMo console cookies are owned by LLimit, stored only in local settings under
  `mimo.session_cookies`, and redacted like other credentials. macOS keeps an
  isolated per-account saved Xiaomi Account login, authentication cookies only,
  under the secret `mimo.browser_session`: only `passToken` and `userId` scoped
  to `account.xiaomi.com` at `/`, honoring server expiry and forcing HTTPS.
  Console cookies remain limited to
  `api-platform_serviceToken`, `api-platform_slh`, `api-platform_ph`, and `userId`.
  Temporary nonpersistent WebKit attempts load saved authentication
  only to renew after console authentication failure. Never access normal browser
  sessions, retain analytics cookies, send Xiaomi SSO to quota endpoints, or leak
  secrets to shared settings, widgets, snapshots, history, or logs. Validate personal
  Token Plan usage before saving a connection. Automatic renewal must match the
  saved `userId` before publishing usage or accepting renewed credentials.
  Existing macOS connections must reconnect once to adopt the saved login. Manual
  console cookies and Linux still require replacement or reconnect when expired.
  Xiaomi may request interactive sign-in if its saved login expires, is revoked,
  or requires a challenge. Monthly manual purchase/reset settings remain preserved.
  Quota transport must refuse redirects and avoid shared cookie jars and caches.
- Adding a `QuotaProvider` case is a breaking change for **eight** exhaustive `switch`es:
  `Models.displayName`, `Models.credentialFields`,
  `ProviderMetricSelection.defaultRingMetrics`, the widget's `compactProviderName`,
  the widget's `ProviderTile.palette`, `ProviderMark.symbolName`,
  `ProviderCatalog.entry(for:)`, and `DiscoveredCredential.matchesStoredAccount`. `AppModel`'s
  `defaultPrimaryKind(for:)` has a `default:` and needs a case only when the
  provider's longest window is not `.weekly`.
- Add Account automatically scans supported tool files off the main actor through
  `LocalCredentialScanner`. Automatic scans must not read the legacy Claude Code
  Keychain item: its dialogs do not honor `LAContext.interactionNotAllowed`.
  Only explicit Scan Again or Claude Auto-fill may request that default item.
  Never enumerate LLimit's private managed profiles. Match detected accounts by
  primary authentication plus account/project/server context, never arbitrary
  credential values. Commit an import to local settings before publishing Added.
- Provider APIs are undocumented and unstable. Fail gracefully (`ProviderFailure`) and
  keep showing the last good snapshot.

## Adding a provider

1. Add the case to `QuotaProvider` (+ `displayName`, `credentialFields`, widget name).
2. Add credential keys to `CredentialField`.
3. Add a `QuotaProviderClient` in `Clients/` and register it in `QuotaCoordinator.live()`.
4. Teach `CredentialDiscovery` where that tool stores its credentials.
5. Check `Packages/LLimitd/Sources/LLimitdCore/StatusRenderer.swift`: the JSON bar
   contract and the human-readable status render from `ProviderUsage` generically,
   but verify a metric with no `remainingPercent` still produces a sane `text`
   line, and that `QuotaWindowKind.classify` understands the new metric's labels.
6. Add unit tests (discovery parsing + client decoding) — these run on Linux.

## Provider API notes

- **Proton Lumo** (`lumo`) reads `GET https://lumo.proton.me/api/payments/v5/products/lumo-credit`.
  Use the decimal `Balance` in credits. Ignore auto-top-up and spending limits.
  The first positive balance and each increase set a new estimated 100% value,
  scoped to the account and session. Never infer a reset or issue inference or
  billing changes. Personal cache reporting uses `GET /api/ai/v1/usage/summary`
  with `Scope=self`, `ClientType=api` and seven UTC calendar dates.
  On macOS, use an isolated nonpersistent WebKit session. Lumo creates a
  guest AUTH cookie before sign-in. Match the visible `/u/<localID>` route
  to the UID in Proton's `ps-<localID>` entry. Without a route require a
  single signed-in session. Only the UID leaves page storage. Retain the
  matching Secure HttpOnly `AUTH-<UID>` cookie scoped to lumo.proton.me and
  the API, with expiry. Never try other accounts' cookies. Validate the
  balance before saving browser or manual credentials.
  File import accepts production Lumo Code `account.json` with `store=file`
  and `credentials.json` from `~/.lumo` or absolute `LUMO_HOME`. Copy only
  session UID, access token and platform client ID. Never import encryption
  keys, refresh grants, model API keys, general Proton cookies or Keychain data.
  Refuse redirects, shared cookies and caches. Reconnect or reimport on expiry.
  Sources checked 2026-12-15 include the [API reference](https://developer.proton.me/lumo-api/reference),
  [local account routing](https://github.com/ProtonMail/WebClients/blob/main/packages/shared/lib/authentication/pathnameHelper.ts),
  [session storage](https://github.com/ProtonMail/WebClients/blob/main/packages/shared/lib/authentication/persistedSessionStorage.ts),
  [dashboard credit schema](https://github.com/ProtonMail/WebClients/blob/main/packages/payments/core/api/lumoCredit.ts),
  [balance logic](https://github.com/ProtonMail/WebClients/blob/main/applications/lumo/src/app/features/api-keys/useLumoCredits.ts),
  [usage schema](https://github.com/ProtonMail/WebClients/blob/main/applications/lumo/src/app/remote/usage.ts),
  [CLI storage](https://github.com/ProtonLumo/lumo-code/blob/main/crates/lumo-auth/src/store.rs)
  and [CLI transport](https://github.com/ProtonLumo/lumo-code/blob/main/crates/lumo-auth/src/api.rs).
  The balance endpoint returned HTTP 401 without authentication. Authenticated
  responses and browser capture are fixture-tested.

- **Command Code**: provider `command-code`, secret `commandcode.api_key`.
  Read-only `GET https://api.commandcode.ai/alpha/whoami?limits=1` with
  `Authorization: Bearer` validates the key's user/organization identity. Use only
  the returned `org.id` as `orgId` for `GET /alpha/billing/credits` and
  `GET /alpha/billing/subscriptions`; a Studio URL slug is not an organization ID.
  Refuse redirects and isolate cookies and caches. Keep provider response bodies,
  reflected key material, and raw transport errors out of display surfaces/logs.
  `windowLimits.limited` gates `fiveHour` and `weekly`, each reporting `used`,
  `cap`, and `resetAt` in epoch milliseconds. Remaining is `1 - used / cap`,
  clamped for display. A zero reset denotes an unopened window. Preserve the
  documented durations of 18,000 and 604,800 seconds.
  `credits.monthlyCredits`, `purchasedCredits`, and `freeCredits` are separate
  remaining amounts. They are model-dependent usage-value credits, not USD.
  Never hardcode plan allowances, infer a monthly percentage, or combine extra
  credits with the rolling subscription caps. Only an `active` or `trialing`
  subscription not canceling at period end, with server `currentPeriodStart` and
  `currentPeriodEnd` spanning 28–31 days, supplies a monthly reset; its duration
  is available once the period starts. Unknown, annual, or canceled periods do
  not establish monthly refill. Purchased/free credits have no inferred reset.
  Optional discovery reads only the production `~/.commandcode/auth.json`
  top-level `apiKey`. Copy it into owned local settings, never other provider
  OAuth sessions, refresh grants, or metadata. Reject malformed or unresolved
  key references. No CLI runtime dependency or automatic key renewal; replace
  or explicitly reimport revoked keys. This support does not report per-model
  organization spend limits or cloud minutes.
  Sources: official [usage limits](https://commandcode.ai/docs/resources/usage-limits),
  [configuration reference](https://commandcode.ai/docs/settings), and the
  published [command-code 1.88.2 CLI bundle](https://registry.npmjs.org/command-code/-/command-code-1.88.2.tgz)
  (`dist/cli.mjs`), inspected 2026-11-04. Three authenticated, read-only calls
  verified identity, billing credit decoding, and subscription scope; no inference
  or billing changes were made.

- **Longcat**: provider `longcat`. Uses the international console at
  `https://longcat.ai` with owned cookies, not an inference API key. macOS **Connect Longcat** uses a separate nonpersistent WebKit attempt;
  Linux validates manually supplied `longcat.session_cookies` before saving.
  International sign-in uses `passport.mykeeta.com`; do not send users to China
  sign-in or forward `longcat.chat` cookies. Legacy unscoped manual headers need
  explicit replacement. Verification saves hidden nonsecret `longcat.session_origin`
  as `https://longcat.ai`; normalization never stamps legacy raw headers.
  Browser capture retains Secure HttpOnly cookies at exact `longcat.ai` scopes
  whose paths match all quota requests (`/`, `/api`, `/api/`), plus optional
  `uuid`/`passport_uuid` context. No normal browser profiles or Passport-host
  cookies are imported. Strip known analytics cookies; store only in local
  mode-600 settings, with browser expiry in secret `longcat.browser_session`.
  `GET https://longcat.ai/api/v1/user-current` must report `loginStatus: 1`
  and a user ID; pin `longcat.user_id` before saving and verify it on refresh.
  Never retain the response's `token` field. Read-only `POST
  /api/pay/quota/metering/token-packs/summary` with `{}` provides `currentLot`
  and `otherLots`; sum active `remainingToken` within each distinct `modelScope`.
  Use the corresponding reported `totalToken` allowance for the ring when usable;
  the console also reports `consumedToken` and `consumedRatio` (a used fraction).
  Preserve `expireTime` as token-pack expiry information, never as a refill reset.
  Live responses use unzoned `yyyy-MM-dd HH:mm:ss` expiry text; preserve it without
  assigning a timezone. Keep the console's calendar date alongside the instant
  derived from `remainSeconds` so the widget shows both the date and countdown.
  An active scope with one pack and a reported allowance can show even-spending
  pace when `effectiveTime` and `expireTime` provide a valid duration and the
  expiry instant is known. Compare unzoned endpoints as wall times on the same
  calendar. Skip pace for aggregated packs or incomparable timestamps.
  When the summary is empty or HTTP 404, `GET /api/lc-platform/v1/tokenUsage`
  supplies `usage.availableToken`, or `totalToken - usedToken`. Other errors
  fail the refresh and preserve last good usage. No claim, purchase, or inference
  requests. Refuse redirects and isolate cookies/caches. When no usable allowance
  is reported, a first positive token observation is 100%; every increase relative
  to the previous reading starts a new 100% denominator, even below an earlier
  peak. Keep the estimate in the snapshot, scoped to account, metric, console
  origin, verified user and authentication hash.
  Initial zero without a reported allowance remains amount-only; zero after a
  baseline is 0%. An expiry alone does not supply a window duration, pace, or
  reset. Reconnect expired sessions; no automatic renewal is promised.
  After verifying the user with these credentials, cache analytics sends a read-only
  `POST /api/pay/quota/metering/token-usage/overview/details` with `startDate`
  and `endDate` covering seven local calendar days. Sum daily `CacheHitTokens`
  and `CacheMissTokens` across the `freeTokenPack`, `paidTokenPack` and `paygo`
  fields. Today and Last 7 days each use cached input divided by total input
  for that period. Omit periods with zero input.
  [Console request](https://s3.meituan.net/static-prod01/com.sankuai.friday.longcat.platform/js/index-43dd7041.34a1e70112b38c99c2b4.js)
  and [daily usage fields](https://s3.meituan.net/static-prod01/com.sankuai.friday.longcat.platform/js/7916.bcbea64d59226b7589c6.js).
  Sources: official platform
  [usage page](https://longcat.ai/platform/usage) and its public bundles
  `index-dec5464e.c43fc0083a5a18d5bebb.js`,
  `index-6651bc05.799574a6805cbf5bec13.js`, and
  `95047.97dc8938eb3b9b10c99d.js`, inspected 2026-11-02. Legacy fields were
  cross-checked against CodexBar's LongCat plugin source. An identity-pinned,
  read-only refresh with an owned international session verified live quota
  decoding. Browser cookie capture is fixture-tested; interactive sign-in was
  not exercised by automation.

- **Mistral**: provider `mistral`. Read-only `GET
  https://admin.mistral.ai/subscription` with owned Admin session cookies, not an
  API key. Parse JSON frames from `self.__next_f.push` and resolve the subscription
  props' `user` Flight reference. Verify `user.uuid` plus `user.organization.uuid`
  before saving a connection and on refresh. The props' `budget.vibe_budget`
  reports `usage_percentage`, `initial_budget`, `currency`, and `reset_at`. Current
  responses omit `api_budget`: Vibe Code, Studio, and API now share this included
  monthly allowance (`shared-monthly`). Legacy responses with a valid `api_budget`
  retain separate `api-monthly` and `vibe-monthly` metrics; a malformed present
  bucket fails the refresh. Distinct IDs keep shared-budget history separate from
  the former allowances. Ignore the parent aggregate budget, billing totals, PAYG
  credits, and spending limits. Preserve server resets and unavailable percentages.
  For UTC-midnight first-day resets, QuotaPace uses the actual preceding calendar
  month; never assume a fixed 30-day duration or infer subscription renewal.
  macOS uses one nonpersistent WebKit session per attempt and saves only root-path Secure Ory
  session cookies (HttpOnly) plus optional CSRF at Admin-compatible scopes, with
  expiry, as secret `mistral.browser_session`; raw manual headers use secret
  `mistral.session_cookies`. Neither normal browser profiles nor Vibe credentials
  are imported. WebKit can retain quotes around the Ory session value: preserve
  its wire form and redact both quoted and unquoted values. Successful sign-in
  can land in Studio; return to Admin once without automatically saving a login.
  Linux validates new manual sessions outside the settings lock
  before committing verified IDs. Refuse redirects, shared cookie jars, and
  caches; never expose individual cookie values or response HTML in errors.
  Expired sessions require reconnecting; no automatic renewal is promised.
  Sources: official [subscription page](https://admin.mistral.ai/subscription)
  inspected signed-in 2026-11-21, [subscription documentation](https://docs.mistral.ai/admin/billing-usage/subscriptions),
  and Vibe commit `e76235b203b8965af584e88e69284bc704c31a1f`
  [`test_billing.py`](https://github.com/mistralai/mistral-vibe/blob/e76235b203b8965af584e88e69284bc704c31a1f/tests/app_server/test_billing.py).
  Current Vibe also reads `GET /v1/billing/budget` with a permitted API key or
  platform token; LLimit retains its existing Admin-cookie transport and has no
  Vibe CLI dependency. The shared-budget schema was verified with a read-only
  owned Admin session; the existing WebKit flow remains separately fixture-tested.

- **StepFun**: provider `stepfun`. Accepts either a Plan API key
  (`stepfun.plan_key`) or a console browser session (`stepfun.browser_session` /
  manual `stepfun.session_token` + `stepfun.web_id`). The Plan key authenticates
  `GET https://api.stepfun.ai/step_plan/v1/usage` with `Authorization: Bearer`,
  returning a versioned personal-account snapshot. Verify the response account
  matches the imported UID before publishing usage when a UID is saved. Optional
  `stepfun.user_id` (numeric UID from the auth file) is imported alongside the key
  but is not required for quota queries. Step Code stores its personal Plan key at
  `~/.stepcode/auth.json` under `step` with `type: "oauth"`, `profile:
  "step_plan_oversea"`, `access` (the key), and optional `uid`. Import copies only
  the global personal Plan key and optional UID into LLimit's owned mode-600
  settings; it never copies the Passport refresh grant, `step-login.json`, or any
  CLI session state. No Step Code CLI runtime dependency is required after import.
  The imported key is not renewed by LLimit; reimport or reconnect if revoked.
  Generic PAYG/gateway/inference API keys and China profile are excluded.
  macOS **Connect StepFun** with a separate nonpersistent WebKit session per
  attempt remains available as an alternative or fallback. Capture only the
  HttpOnly authentication cookies `Oasis-Token` and `Oasis-Webid` for host
  `platform.stepfun.ai`, path `/`. `Oasis-Token` contains an access JWT plus
  `...` plus a refresh JWT. Save them only as secret `stepfun.browser_session`
  in the mode-600 local settings, honoring expiry and HTTPS. Never access normal
  browser profiles or retain SSO/analytics cookies; shared settings, widgets,
  snapshots, history and logs remain secret-free. Validate signed-in renewal mode
  `2`, the server's UserInfo UID and quota before committing a connection. HTTP
  200 with anonymous mode `1` requires reconnecting; never adopt that response as
  a signed-in session. Renew using the actual access JWT expiry with a
  five-minute margin; authentication failure may also trigger renewal. Do not
  promise a fixed session lifetime: the observed anonymous two-hour expiry does
  not establish the signed-in contract. Honor refresh expiry; revoked sessions
  and interactive challenges may require reconnecting.
  Renewal is `POST https://platform.stepfun.ai/passport/proto.api.passport.v1.PassportService/RefreshToken`
  with `{}`, the owned compound `Oasis-Token` cookie, matching `Oasis-Webid`,
  `Oasis-Appid: 20700`, `Oasis-Platform: web`, and `Connect-Protocol-Version: 1`.
  Verify the renewed server UID matches the saved account before committing
  credentials or publishing usage.
  Linux retains the manual console fallback (`stepfun.session_token` +
  `stepfun.web_id`), replaced when expired; Linux does not renew manual
  credentials. If a compound token supplies the web ID, derive `device_id` from
  its refresh JWT, not its access JWT, only as a routing header and never as
  verified identity.
  Global personal Step Plan quota uses read-only `POST
  https://platform.stepfun.ai/api/step.openapi.devcenter.Dashboard/QueryStepPlanRateLimit`
  with `{}`, `Oasis-Token`, matching `Oasis-Webid`, `Oasis-Appid: 20700`, and
  `Oasis-Platform: web`. Refuse redirects and isolate cookies/caches for quota
  and renewal requests.
  Require protobuf status `CODE_OK`/`1`; `CODE_TOO_MANY`/`5` is rate limiting.
  Protobuf JSON accepts snake_case/camelCase and int64 strings; omitted scalar
  zeros are defaults when a reported reset or credit bucket establishes quota.
  `plan_family` 2/3 (`PLAN_FAMILY_TOKEN`/`PLAN_FAMILY_TOKEN_V3`) uses
  `plan_credit_rate_limit`: `subscription_credit_left_rate` is a remaining
  fraction, `subscription_credit_reset_time` is epoch seconds. Keep monthly
  subscription and top-up percentages separate. Top-up buckets (`TYPE_TOPUP`/2)
  report `credit_total`, `credit_residual`, and `expire_at`; sum live buckets
  using their own counts, and show the earliest expiry as text, never as reset.
  Subscription buckets are `TYPE_SUBSCRIPTION`/1. Fractions win over conflicting
  subscription counts. With no top-up buckets, use `topup_credit_left_rate`.
  Legacy plans use `five_hour_usage_left_rate`/`weekly_usage_left_rate` and
  corresponding `*_reset_time` seconds. No billing-derived reset/window length,
  organization quota, PAYG balance, or inference request. The Plan-key endpoint
  reports used percentages and millisecond reset/expiry timestamps; convert to
  remaining on display and preserve null percentages as unavailable. Exact count
  strings are preserved. No monthly window is invented.
  `stepfun.reset_at` is optional nonsecret account configuration for a monthly
  subscription purchase anchor, with the same UTC Gregorian monthly behavior as
  `junie.reset_at` and `mimo.reset_at`. It is a fallback only for the monthly
  subscription credits metric (`monthly-credits`) when the server reports no
  reset time; a server-reported reset always wins. Optional nonsecret
  `stepfun.pace_window` accepts blank (automatic), `weekly`, or `monthly` for
  subscription-credit pace when a server reset lacks a duration. Weekly uses
  seven days. Monthly uses the purchase-anchored window start when its end is
  within 24 hours of the server reset, otherwise one UTC calendar month before
  the server reset; a future purchase anchor cannot establish a spending window.
  Preserve this option across import and reconnect. Never assign the anchor to
  top-up credits or 5-hour/weekly metrics. Cycles use the original anchor UTC
  day/time, clamping in short months and restoring in longer ones, selecting the
  next strictly future reset. Past anchors provide the current month window for
  pace; future anchors supply a countdown until the cycle starts. No quota
  refill occurs. Blank turns it off. Preserve through Step Code Auto-fill,
  import/reimport, and browser reconnect/renewal.
  Sources: official [console](https://platform.stepfun.ai/plan-subscribe),
  [Step Code login renewal](https://github.com/stepfun-ai/Step-Code/blob/7b7c2d1dcee73752b29f0953ce56e4f1b514f4bf/packages/providers/src/step-provider/login-refresh.ts),
  [protobuf/auth bundle](https://platform.stepfun.ai/_next/static/chunks/8300-80e7d8753e1d65ea.js),
  [quota UI bundle](https://platform.stepfun.ai/_next/static/chunks/5731-6a1cbb3d71daa6f0.js),
  and Step Code commit `81e79bc`:
  [`packages/coding-agent/src/step/usage/account.ts`](https://github.com/stepfun-ai/Step-Code/blob/81e79bc4b699148d6823fedde9b5e70d9a80255f/packages/coding-agent/src/step/usage/account.ts),
  [`packages/coding-agent/src/step/login-flow.ts`](https://github.com/stepfun-ai/Step-Code/blob/81e79bc4b699148d6823fedde9b5e70d9a80255f/packages/coding-agent/src/step/login-flow.ts),
  inspected 2026-10-27. An authenticated Plan-key request confirmed HTTP 200 and
  an account ID matching the stored Step Code UID. Console account data remains
  fixture-tested.

- **MiniMax M Plan**: read-only `GET https://www.minimax.io/v1/token_plan/remains`
  with `Authorization: Bearer <global M Plan Subscription Key>`. Provider ID
  `minimax`, credential field `minimax.api_key`. Preserve each returned bucket's
  interval and weekly windows, server resets, and unlimited status. Explicit
  remaining percentages are authoritative. Legacy `*_usage_count` fields mean
  remaining counts unless the explicit percentage agrees with consumed counts;
  omit incompatible count detail. Apply `weekly_boost_permille` to the weekly
  percentage, retaining values above 100% in detail while clamping progress.
  Do not infer quota from billing frequency, invent a denominator, or report
  credit-pack/PAYG balances absent from this response. Discovery imports only
  OpenCode's exact `minimax-coding-plan` API-key entry, honoring absolute
  `XDG_DATA_HOME`; generic MiniMax, China entries, and environment variables
  are excluded. The Linux account command prompts for a key; `--set` stores
  literal values and does not resolve environment references. Sources:
  [M Plan FAQ](https://platform.minimax.io/docs/m-plan/faq),
  [official OpenCode setup](https://platform.minimax.io/docs/m-plan/opencode),
  and MiniMax CLI commit `38aba5f`:
  [`types/api.ts`](https://github.com/MiniMax-AI/cli/blob/38aba5f/src/types/api.ts),
  [`utils/quota.ts`](https://github.com/MiniMax-AI/cli/blob/38aba5f/src/utils/quota.ts),
  [`output/quota-table.ts`](https://github.com/MiniMax-AI/cli/blob/38aba5f/src/output/quota-table.ts).
  Cache analytics uses a separately linked global console group. The console's
  OAuth callback runs on `platform.minimax.io`. Its `/auth/logout` handler
  clears the exact-host, root-path Secure HttpOnly `_token` and also issues an
  anonymous `HERTZ-SESSION`. macOS accepts only `_token` from its private,
  nonpersistent sign-in window. Verify it with `GET /backend/group/list`,
  then query `GET /backend/account/token_plan/usage_overview?period=day`
  with the selected `X-Group-Id` using the same token alone. Positive
  `language_model_token` and a valid `cache_hit_percent` provide the UTC-day
  rate in percentage points. A group with zero usage can connect. The user
  identifies which group owns the plan key. These requests, cookie acceptance,
  and group selection are fixture-tested. Interactive sign-in and its resulting
  authenticated response have not been live-tested.
  [Console sign-in and request client](https://file.cdn.minimax.io/platform-web-overseas/prod-console-overseas-0.1.40/_next/static/chunks/3808-724759bda31de187.js),
  [group selection](https://file.cdn.minimax.io/platform-web-overseas/prod-console-overseas-0.1.40/_next/static/chunks/8068-2fd3984b295f8a8d.js),
  [usage page](https://platform.minimax.io/console/usage), and
  [the CLI's separate OAuth flow](https://github.com/MiniMax-AI/cli/blob/95de8fee916b1f1ae1d96069b31b9d7be05ed391/src/auth/oauth.ts).

- **Z.ai and Zhipu (BigModel)** use the configured Coding Plan key in
  `Authorization` on `api.z.ai` and `bigmodel.cn`, respectively. Cache
  analytics requests `GET /api/monitor/token-usage/usage-detail` or the plan's
  `credit-usage/usage-detail` route with `type=1`, `usageType=MODEL`, and
  seven Shanghai calendar days. `summary.cacheHitRate.value` is the provider's
  fraction for the requested period. The daily `cachedInputTokensUsage` and
  `uncachedInputTokensUsage` series supply today's weighted rate when available.
  Positive input credits can establish activity for a reported rate. Compute
  ratios only from input token counts. Both routes were checked with a global
  Coding Plan key. The China route and empty periods are fixture-tested.
  [Official Z.ai and BigModel Coding Plan statistics](https://zcode.z.ai/en/docs/usage-stats).

- **Xiaomi MiMo**: provider `xiaomi-mimo`, secret `mimo.session_cookies`.
  Read-only `GET https://platform.xiaomimimo.com/api/v1/tokenPlan/detail` and
  `/api/v1/tokenPlan/usage` use the console Cookie header. Linux accepts it through
  `accounts add --provider xiaomi-mimo`; macOS uses **Connect MiMo**. No credential
  discovery or inference-key import. MiMo Code's browser login yields an inference
  key plus UID/base URL, not this console session. Initial support covers personal
  Token Plans, excluding team/project quotas and Desktop memberships.
  Require wrapper `code: 0` or `200`; rate-limit codes fail with fixed errors.
  `data.usage.items[]` supplies `name`, `used`, `limit`, and `percent` (used fraction).
  Explicit percent wins; valid counts are fallback. Preserve separate
  `compensation_total_token` bonus quota, omitting it only when its limit is zero.
  Keep IDs `plan-<name>` stable. `detail.currentPeriodEnd` is expiry text only:
  preserve its precision/timezone, never populate reset or window fields from it
  or infer cadence from monthly/annual billing. No balance/inference requests.
  `mimo.reset_at` is optional nonsecret account configuration for a subscription
  purchase date anchoring plan-credit resets every calendar month. Date-only input
  means midnight UTC; ISO date-times require a timezone. Preserve it through
  storage and reconnects. Use Gregorian UTC calendar months and the original
  anchor day/time, clamping to a short month's last day and restoring the original
  day in later months. Select the next strictly future reset. The manual schedule
  supplies `resetAt`/countdown and the actual monthly cycle's `windowSeconds`
  after the cycle starts on ordinary plan metrics only, never bonus credits. A future
  purchase date supplies only a countdown until the cycle starts. Scheduled plan
  metrics use `Monthly plan credits`. Blank disables it; no credit refill is
  performed.
  Cache analytics uses the same personal console session for a read-only
  `POST /api/v1/usage/token-plan/list` with numeric `year`, `month` and
  `x-timeZone: UTC`. Assemble seven calendar days across the month boundary
  when necessary. Sum `inputHitToken` and `inputMissToken` by date and
  model, excluding speech recognition and synthesis. Today and Last 7 days
  each require a positive input-token count. [Personal usage report](https://platform.xiaomimimo.com/static/752.3071f4e95dc36f0a.chunk.js).
  Sources: official console
  [request/endpoint bundle](https://platform.xiaomimimo.com/static/main.1097440ce549c686.chunk.js)
  and [quota UI bundle](https://platform.xiaomimimo.com/static/279.384318a602760797.chunk.js),
  [MiMo Code authentication](https://github.com/XiaomiMiMo/MiMo-Code/blob/43c9daa2027f1edb5c83a176ccc35e62881eba2b/packages/cli/src/plugin/mimo.ts),
  [official configuration guide](https://mimo.mi.com/docs/en-US/tokenplan/integration/mimo-code),
  and the [API-key quota endpoint request](https://github.com/XiaomiMiMo/MiMo-Code/issues/2495).
- **JetBrains Junie**: current Junie CLI `/stats` reads `GET
  https://ingrazzio-cloud-prod.labs.jb.gg/auth/test` with `Authorization: Bearer
  <Junie API key>`, `X-Accept-EAP-License: false`, and
  `X-Accept-Release-License: true`. The response reports `balanceLeft` and
  `balanceUnit`: USD is unscaled, every other or absent unit is divided by
  100,000 and displayed as credits. No allowance total is supplied. The API
  does not report a reset date, but the user can configure one.
  `junie.reset_at` is an optional nonsecret per-account subscription purchase
  date. Blank means reset unknown. Accepts `YYYY-MM-DD` (midnight UTC) or ISO 8601
  date-time with timezone, e.g. `2026-10-19T00:00:00Z`. It anchors a reset every
  calendar month using the same Gregorian UTC rules as MiMo, including original
  day restoration after a shorter month. Select the next strictly future reset.
  The configured schedule supplies a reset countdown and the actual monthly
  cycle's window/pace after the cycle starts when percentage allowance is enabled;
  a future purchase date supplies only a countdown until then. Setting
  `credit_allowance` to `0` still shows balance and known
  reset but no percentage/pace. No automatic balance refill or reset of credits
  is performed. Reimport preserves the allowance and reset setting. macOS
  Settings has an optional date+time picker.
  `junie.credit_allowance` is an optional nonsecret per-account denominator:
  nonnegative finite AI credits per 30 days, with `0` disabling percentages.
  Without an override, license `AIPU` uses the personal AI Ultimate default of
  35 credits; other licenses stay amount-only. Organization Ultimate accounts
  must override the personal default. One credit equals US$1. Clamp percentage
  geometry but retain the full balance, including top-ups. Label percentage
  metrics `Monthly AI credits` with a manual schedule, otherwise `30-day AI credits`
  for monthly colors; preserve `credit-balance` ids.
  Keep `estimatedTotal` nil. When `reset_at` is configured, use it for the reset;
  otherwise keep `windowSeconds` and reset fields nil. Allowance edits
  clear the account's chart history. Credential reimport and Auto-fill preserve
  the account-owned allowance and reset setting while replacing authentication.
  Source: [JetBrains plan allowances](https://www.jetbrains.com/help/ai-assistant/licensing-and-subscriptions.html).
  Junie suppresses balances for `licenseType: GZL`;
  this does not establish unlimited access. Import `JUNIE_API_KEY` or
  `<JUNIE_HOME>/secure_credentials.json` (default `~/.junie`), whose `secrets`
  array holds `key: jb-account-stored` and a JSON-encoded `secret` containing
  `simpleToken`. Copy only that permanent API key, never browser refresh grants
  or BYOK credentials. macOS normally uses Keychain, which this import does not
  read; users can paste a key generated at junie.jetbrains.com/cli. Protocol and
  scale verified statically in the official Junie CLI release 3659.7 classes
  `CheckIngrazzioInteractiveKt`, `FormatCostKt`, `IngrazzioAuthInfoKt`, and
  `FallbackFileStorage`; the endpoint is undocumented. Official key/environment
  reference: [Junie environment variables](https://junie.jetbrains.com/docs/environment-variables.html).
- **Cline**: read-only account API at `https://api.cline.bot`, authenticated with
  `Authorization: Bearer <API key>` and `Accept: application/json`. Every response
  is wrapped in `{success, error, data}`; an on-premise or older deployment can
  return the bare object, so unwrap `data` only when the `success` marker is
  present, and carry `success: false` out as a typed API failure. `GET
  /api/v1/users/me` both validates the key and yields the `usr-…` id that
  `GET /api/v1/users/{id}/balance` needs, so never guess that id. Cline bills two
  ways and both are reported: `GET /api/v1/users/me/plan/usage-limits` returns
  `{limits: [{type, percentUsed, resetsAt?}]}` for the ClinePass subscription
  windows (`five_hour`, `weekly`, `monthly`), and `data: null` means the account
  has no subscription. Treat only 401/403/404 on that endpoint as "no windows";
  any other failure must fail the refresh rather than silently drop a window the
  user previously saw. `balance` is an integer in **millionths** of a US dollar
  (`4250000` is `$4.25`) — but `costUsd` in the same API is scaled by 1e8, so do
  not reuse a money scale across fields. The credit balance has no reported total
  or reset, so it is an amount only and never a percentage. Only the ClinePass
  access token is imported, never `auth.refreshToken`: LLimit does not rotate
  Cline's sessions, so an expired token needs an explicit reimport. Import
  `~/.cline/data/settings/providers.json` (`providers.cline.settings.apiKey`, or
  `settings.auth.accessToken` for a browser sign-in) and the legacy flat
  `~/.cline/data/secrets.json` (`clineApiKey`). Both schemas are read because
  Cline's storage has moved between releases, and standalone builds on macOS may
  keep the credential in the OS keychain instead, where discovery cannot see it.
  `GET /api/v1/users/{id}/usages` and `/usages/daily` exist but are history, not
  quota; LLimit does not page them. Sources: [Enterprise API reference](https://docs.cline.bot/enterprise-solutions/api-reference),
  [`cline-account-service.ts`](https://github.com/cline/cline/blob/main/sdk/packages/core/src/account/cline-account-service.ts)
  and the observed responses in [EDM115/cline-usage-tool](https://github.com/EDM115/cline-usage-tool).
- **Venice**: read-only `GET https://api.venice.ai/api/v1/api_keys/rate_limits`
  accepts either key type and reports `DIEM`, `USD`, `BUNDLED_CREDITS`,
  `accessPermitted`, and `nextEpochBegins` under `data`. Apply the epoch reset
  only to daily DIEM. Admin-only `GET /api/v1/billing/balance` supplies the
  account's `balances.diem` plus `diemEpochAllocation` for an exact daily
  percentage. Use the numerator and denominator from the same response.
  When no allocation is reported,
  estimate a daily DIEM upper bound from the first positive balance, each increase,
  or a new server reset period. Persist it per account in the snapshot, clear it
  on key replacement, and label estimated percentages on display surfaces. The
  first observation may already be spent; reported allocations always win.
  Show the subscription dollar balance inside the daily DIEM ring in the
  provider tile. Optional nonsecret `venice.credit_allowance` is a positive USD
  denominator for a subscription ring and percentage, with the dollar balance
  below the rings. Blank displays the subscription balance inside the DIEM ring.
  Bound geometry to 100% and retain banked balances in full. Optional nonsecret
  `venice.refill_at` anchors a UTC calendar month for the subscription pace marker
  and countdown when an allowance is configured. Accept a known refill within
  the next month as the end of the current window. Store this interval as a pace
  reference, since banked balances can remain available after refill. Changes
  recalculate cached subscription readings and preserve daily DIEM and history.
  Percentage charts compare subscription readings with the same denominator.
  Prefer `BUNDLED_CREDITS`, including zero, and fall back to Admin
  `balances.bundledCredits` when absent. Report Admin `balances.earnedCredits`
  and the key's `USD` separately. The API-key endpoints supply the combined
  subscription balance, including rollover, without a subscription total or
  refill date. On macOS, an explicit **Connect Venice** uses an isolated
  persistent WebKit data store per connection. Settings retain only its UUID and
  the pinned Venice user ID. Never import the normal browser session or copy
  Clerk cookies or tokens out of WebKit. On the trusted Venice origin, Clerk
  renews its session and authenticates read-only
  `GET https://outerface.venice.ai/api/user/session` with a fresh short-lived bearer.
  Refuse redirects and project only `authSystemUserId` and the subscription numeric
  fields out of the Venice response. Verify identity before publishing. Use
  available credits (which include rollover) divided by available plus used this
  cycle, the same basis as the dashboard. `nextRefillAt` is epoch milliseconds.
  Keep the exact refill separate from expiry/reset and monthly pace. The web
  metric takes precedence over a manual allowance; the configured API key
  remains the source for daily DIEM, earned and USD. Either can be configured
  independently on macOS. The web sign-in and API key must be selected for the
  same account by the user. API-only mode remains available on both platforms.
  Sources: [Venice settings dashboard](https://venice.ai/settings/api),
  the [dashboard's API bundle](https://venice.ai/_next/static/chunks/0w_1gf-3sgrvl.js)
  and [percentage calculation](https://venice.ai/_next/static/chunks/3-zpsk1plq1zf.js)
  inspected 2026-11-28, and [Clerk's browser SDK](https://clerk.com/docs/guides/development/making-requests).
  Pro+ and Max can bank credits across months. Venice spends from one eligible
  balance in the order DIEM, earned, subscription, USD. Quoted requests require
  a single balance that can cover the full cost, and key spending caps still apply.
  Import `~/.venice/config.json` (`api_key`) or OpenCode's exact `venice` API entry.
  [Rate limits](https://docs.venice.ai/api-reference/endpoint/api_keys/rate_limits),
  [billing balance](https://docs.venice.ai/api-reference/endpoint/billing/balance),
  [billing priority](https://github.com/veniceai/skills/blob/main/skills/venice-billing/SKILL.md),
  and [credit banking](https://venice.ai/blog/new-subscription-tiers).
- **OpenCode Go**: read-only `GET https://opencode.ai/zen/go/v1/usage` with
  `Authorization: Bearer <API key>`. `usage.rolling`, `.weekly`, and `.monthly`
  each contain `status` (`ok` or `rate-limited`), integer used `percent`, and ISO
  `resetsAt`. Preserve server resets; the monthly window follows the subscription
  anniversary, not the calendar month. Import only the `opencode-go` API entry in
  OpenCode's `auth.json`, honoring absolute `XDG_DATA_HOME`; a Zen-only key entry
  does not establish a Go subscription. This endpoint also proxies migrated keys.
  Source: [official usage handler](https://github.com/anomalyco/opencode/blob/b471c2b4495747353af768fbf2e0790c9d820ce2/packages/console/app/src/routes/zen/go/v1/usage.ts).
- **Anthropic**: `GET https://api.anthropic.com/api/oauth/usage` with `Authorization:
  Bearer`, `anthropic-beta: oauth-2025-04-20`, and a `User-Agent: claude-code/<ver>`
  (mandatory — without it the endpoint hard rate-limits). Returns `five_hour`,
  `seven_day`, `seven_day_opus` windows with `utilization` (0–100) + `resets_at`.
  Poll no faster than ~3 min; LLimit's ≥15 min interval is safe.
- **OpenAI**: ChatGPT web endpoint `https://chatgpt.com/backend-api/wham/usage` with the
  Codex/OpenCode OAuth access token + `ChatGPT-Account-Id` for imported/manual accounts.
  Managed macOS accounts use the official Codex app-server account authentication
  and rate-limit interfaces in an isolated profile instead.
- **Copilot**: GitHub internal `copilot_internal/user` (OAuth) or the public premium-
  request billing API (PAT + username).
- **Kimi**: `GET https://api.kimi.com/coding/v1/usages` with `Authorization: Bearer`
  (Kimi Code console API key, or the Kimi CLI's OAuth access token — both work; the
  endpoint 404s for Moonshot open-platform keys). Undocumented but implemented by the
  official CLI's `/usage` command (MoonshotAI/kimi-cli, ui/shell/usage.py). Returns
  `usage` (weekly plan quota) + `limits[]` (rolling windows, e.g. 300-minute);
  protobuf-JSON, so int64s are strings and `resetTime` has nanosecond fractions.
- **Google Antigravity**: `POST https://cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels`
  with `{"project": <id>}`, a Bearer access token minted from the stored refresh token
  at `https://oauth2.googleapis.com/token`, and the `antigravity/<ver>` User-Agent.
  Per-model `quotaInfo.remainingFraction` + `resetTime`, no window wording.
  Antigravity's own login lives under `~/.gemini` and has moved between releases:
  `antigravity/session.json`, `antigravity-cli/antigravity-oauth-token` (fallback
  `antigravity-auth-token`), and `jetski-standalone-oauth-token`, with the identity in
  `oauth_creds.json` (`id_token` JWT). Key spelling varies per writer, so
  `scanAntigravity` accepts snake_case and camelCase and treats every field but the
  refresh token as optional. Only those paths are confirmed; the per-file schemas are
  inferred from third-party importers, not from Google documentation.
- **Devin**: Connect-RPC `POST {api_server}/exa.seat_management_pb.SeatManagementService/GetUserStatus`
  — the call the Devin CLI's `/usage` command renders. The CLI shares the
  Windsurf/Codeium backend: the default server is `https://server.codeium.com`
  and the session key `devin auth login` writes to `credentials.toml`
  (`$XDG_DATA_HOME/devin`, `~/Library/Application Support/devin`) is still named
  `windsurf_api_key`. Auth is `metadata.api_key`; `ide_name`/`extension_name`
  are mandatory and their versions must be strict semver (two-part versions
  return a 500). Response: `userStatus.planStatus` carries
  `dailyQuotaRemainingPercent`/`weeklyQuotaRemainingPercent` + `*QuotaResetAtUnix`
  epoch strings, `availablePromptCredits` (-1 on quota-billed plans), and
  `planInfo.planName`.
- **Meta Muse**: no standalone usage endpoint exists (`/muse-code/usage` et al.
  404; `POST /muse-code/key` is only the login-time mint). The subscription
  snapshot rides the model stream: `POST https://api.meta.ai/v1/responses`
  emits an SSE `response.subscription_usage` event carrying
  `{window: {used_percent, window_duration_mins, resets_at}, weekly:
  {used_percent, resets_at}}` — the source of the CLI `/usage` panel's
  "Current"/"Weekly" rows. The probe therefore costs one request + a few
  tokens per refresh (contributor-tier model, `max_output_tokens` 16); the
  request sends `x-api-version: 1.0.0` and a `muse-build/<ver>` User-Agent
  like the CLI. Pay-as-you-go keys stream no such event. Credentials live at
  `~/.config/muse/auth.json` (`$XDG_CONFIG_HOME/muse`), `providers.meta.api_key`
  — browser sign-in mints the same key `muse auth set` stores; `muse logout`
  empties `providers` without deleting the file.

## Build

Requires macOS 14+, Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

### Widget registration

- Keep `REGISTER_WITH_LAUNCH_SERVICES: NO` on the host app target. Xcode must not
  register the intermediate `build/Build/Products/.../LLimit.app`; only the installed
  `/Applications/LLimit.app` may be registered.
- Do not remove the recursive `lsregister` cleanup/registration or `chronod` restart
  from `scripts/build.sh --install`. Registering both the intermediate and installed
  apps creates duplicate widget-extension `pluginUUID`s. WidgetKit then marks the
  extension bad with `Bundle version did not match; LaunchServices DB may need to be
  rebuilt`, and new widget kinds do not appear in the gallery.
- Successful installs also restart `NotificationCenter` after validation and
  registration. It owns the widget gallery and can retain previews from an older
  extension build even after `chronod` has loaded the new one.
- Keep the app and widget extension on the same, monotonically increasing
  `CURRENT_PROJECT_VERSION`, especially whenever the `WidgetBundle` catalog changes.
- Widgets carry NO widget-side configuration: the macOS "Edit Widget" flow never
  worked for this app across builds 7-13 (see BACKLOG.md) regardless of intent
  shape, so the provider tiles are static slot widgets whose account assignment
  lives in the app (Settings → Widgets, `AppSettings.providerTileSlots`). Do not
  reintroduce `AppIntentConfiguration`/`WidgetConfigurationIntent` without new
  evidence that the Edit flow works on this system.
- Treat placed widget `kind` strings as frozen; changing one orphans placed tiles
  (Apple forums thread 746574). The slot count is compile-time (one Widget type
  per kind) — keep `AppSettings.providerTileSlotCount`, the
  `ProviderTileSlotNWidget` types, `SharedConstants.providerSlotWidgetKinds`,
  and the slot loops in `scripts/build.sh`/`scripts/widget-diagnostics.sh` in
  sync when changing it. `WidgetBundleBuilder` takes at most ten widgets per
  block, so the tiles live in nested bundles in `LLimitWidgetBundle`.
- `configurationDisplayName`/`description` must be plain, non-formatted text.
  An interpolated string literal becomes a LocalizedStringKey with format
  arguments and WidgetKit fatal-errors on it at extension launch
  ("Formatted text for `configurationDisplayName` is not supported"), which
  kills every widget in the bundle and empties the gallery. Use literals or
  `Text(verbatim:)`. Kind strings must also exist as literals in the source
  (not built via interpolation) so the install-gate greps can find them in the
  binary.

### Color semantics

- Color encodes exactly one thing per surface. Identity surfaces (chart lines,
  sparklines, quota bars, tile/dropdown rings) wear the metric's limit-window
  color from `LimitKindColors` via `QuotaWindowKind.classify` +
  `Shared/LimitKindColorScheme` — one hue per window kind (session / daily /
  weekly / monthly, aux slots for `.other`), never repainted by the current
  value. Each ACCOUNT wears its own variant of every hue
  (`accountColorStep`: base / deep / pale, ranked over ALL accounts in
  `stableAccountOrder` so toggling one never recolors another): the provider
  tiles double as the trend chart's legend, so two accounts must never share
  an exact color scheme, and the chart deliberately has no legend of its own.
  The menu bar graph is identity-colored too: each bar wears its account's
  primary (longest bounded window) color, follows the persisted Settings account
  order, and carries the level in its height. Reordering accounts must not change
  `stableAccountOrder`, automatic tile assignments, or color variants. Magnitude is
  geometry (arc, bar, line height); danger is the reserved status accents
  (warning chips, low-value text). `WidgetRingColors` survives only for
  stored-settings compatibility — nothing renders from it.
- An account can set `ProviderStyleSettings.primaryHexColor` independently of
  its background override. `primaryLimitSlot` selects its longest bounded window
  from the full metric list; the chosen color renders exactly as selected on
  that slot across rings, bars, sparklines, and trend lines. Other slots retain
  automatic window colors and account variants. Unlimited and warning colors
  remain reserved. A missing override preserves the automatic palette.
- The default `LimitKindColors` palette is validator-checked (CVD all-pairs
  ΔE >= 12 for the six base hues, >= 8 with secondary encoding for the
  base+deep twelve; chroma >= 0.10; >= 3:1 contrast on the dropdown
  graphite). The deep variant formula in `LimitKindColorScheme.steppedColor`
  (darken 36% toward near-black, re-spread channels 1.5x around their mean)
  is part of what was validated — if you change a default hex or the formula,
  re-run the dataviz palette validator against both the graphite (`#1D1F27`)
  and default widget blue (`#5994F2`) surfaces rather than eyeballing it.
- `QuotaWindowKind.classify` parses metric ids/labels because providers do not
  report window lengths as data; new provider metrics with a reset cadence
  should either use labels the classifier understands ("N-hour", "N-day",
  "weekly", "monthly") or get a special case next to Copilot's `premium`.

```bash
xcodegen generate
open LLimit.xcodeproj            # set DEVELOPMENT_TEAM on both targets
cd Packages/QuotaCore && swift test
swift test --package-path Packages/LLimitd   # Linux daemon + CLI (runs on macOS too)
```

## Licensing

- LLimit's own code is Unlicense (`LICENSE`). Keep license statements in the
  READMEs, Info.plist and the `.deb`'s `copyright` consistent with it.
- Before adding a dependency, vendored file or bundled asset (fonts, images,
  icons, data), confirm its license allows redistribution in the app and the
  `.deb`. Never vendor third-party code without its license file.
- The LLimitApp build phase "Bundle license notices" (`scripts/bundle-notices.sh`,
  overrides in `scripts/third-party-notices.json`) writes
  `LLimit.app/Contents/Resources/Third-Party-Notices.txt` from
  `Package.resolved` and fails on a package without license text. It lists
  every resolved package, linked or not; a new pin needs its license text.
  Keep the phase in both `project.yml` and the committed `project.pbxproj`.
- `Packages/LLimitd/packaging/build-deb.sh` writes the `.deb`'s `copyright` and
  `Third-Party-Notices.txt` from `Packages/LLimitd/packaging/licenses/`. A Swift
  or static SDK bump fails there until the texts and versions are updated (see
  that directory's README). Keep the CI notice checks passing.

## Mac checks on GitHub

GitHub has few Mac machines, so its Mac jobs run only for releases and when
started by hand: `gh workflow run ci.yml --ref <branch>`. On pull requests
they are skipped. After changing code that only a Mac can build, run the build
and the tests on a Mac before merging, or start the job by hand and wait for
it.

<!-- shared-rules:start -->

## Working practices

- Follow explicit task instructions over the default workflow below.
- Writing the code is not finishing the task. A task is finished when
  its changes are merged to main through a PR that passed CI and review,
  or when the user explicitly accepts a different end state.
- Start every task on current code. Fetch first, then cut the task
  branch from origin/main — never from a stale local branch or an old
  checkout. To continue existing work, rebase or merge the latest
  origin/main into it before editing. Never overwrite existing work to
  update.
- Resolve ambiguity before making consequential changes. State low-risk
  assumptions; ask when scope, safety, or expected behavior is unclear.
- Keep changes focused. Do not modify unrelated code, formatting, or comments.
- Prefer surgical edits over whole-file rewrites when the result is equivalent.
- Stage only intended files. Inspect the diff before committing.

## Communication

- Be concise, factual, and direct. Preserve necessary context and uncertainty.
- Avoid praise, motivational filler, emojis, and em dashes in new prose.
- Address the reader directly in user-facing copy.
- Report what was verified and what remains unverified. Never imply that an
  unavailable check passed.

## Code design

- Prefer early returns and shallow nesting. Separate logical blocks with
  blank lines.
- Use descriptive constants or enums for meaningful or repeated values.
  Use existing standard definitions for protocol/specification constants.
  Keep obvious, one-off values inline.
- Use enums for behavioral modes that would otherwise require ambiguous
  boolean arguments.
- Default members to private. Widen visibility only for required consumers,
  and review the change as an API design decision.
- Follow the repository's declared dependency boundaries. UI and controllers
  must use application services rather than directly accessing databases,
  subprocesses, sockets, or other low-level mechanisms.
- Encapsulate low-level mechanics behind domain-oriented interfaces.
- Reuse genuinely shared logic. Avoid speculative abstractions and layers
  that only forward calls.
- Prefer pure functions for business rules and immutable data where practical.
  Isolate side effects; document non-obvious state ownership or synchronization.
- Explain non-obvious intent, constraints, and tradeoffs in comments.
  Do not narrate obvious code. Add examples or diagrams when they clarify it.

## Validation and errors

- Validate untrusted input at entry points. Where practical, represent valid
  states in types and enforce persistent invariants in database schemas.
- Represent absence and failure explicitly.
- Use assertions for internal programming invariants, not external-input
  validation or required runtime error handling.
- Prefer explicit, actionable errors over silent failure or undocumented
  fallback. Document intentional recovery behavior.
- Never report a skipped or failed operation as successful.

## Bug fixes

1. Identify the root cause and define an observable success criterion.
2. Add a regression test and observe the relevant failure before fixing it.
3. Implement the fix and observe the test passing.
4. Check surrounding behavior for regressions and architectural consistency.

If an automated regression test is impractical, document the reproduction
and verification procedure. State any inability to reproduce the failure.

## Verification

- Run relevant tests and lint after changes.
- Choose coverage by affected behavior and risk, not patch size.
- Use integration or end-to-end tests for critical workflows and boundaries;
  test isolated business rules at the lowest effective level.
- Run broader suites for cross-cutting or high-risk changes, and the full
  required release checks before releasing.
- Validate the requested command, options, platform, and configuration.
  Unrelated green CI is not proof that the reported problem is fixed.
- Recheck after the final edit. Distinguish local checks from CI results.

## Commit messages

- Use a capitalized, imperative subject without a final period.
- Target 50 characters; never exceed 72.
- Separate the subject and body with one blank line.
- Wrap body text at 72 characters.
- Explain what changed and why. Leave implementation mechanics to the code.

## Implementation and review

Unless explicitly instructed otherwise:

1. Work on a focused branch cut from the latest origin/main and open a PR
   against main before reporting the task as done.
2. Inspect CI results and completed review feedback for the latest commit.
   A successful reviewer job does not mean the review found no problems.
3. Address important findings or explain why they do not apply. Handle minor
   findings according to the stopping rules below.
4. Evaluate each fix in the surrounding project, add regression coverage,
   and rerun affected checks before pushing.
5. Repeat until a stopping criterion is met.
6. Merge without asking again once the stopping criterion is met, required
   checks pass on the latest commit, and no unresolved blockers or required
   human review requests remain.

### Reviewer context limits

The automated PR reviewer does not see the user's original prompt or
conversation. It may suggest changes that go against or beyond what the
user asked for. Do not implement such suggestions. Note each conflict and
report it to the user at the end of the thread.

### Automated review stopping rules

Judge findings by verified impact, not the reviewer's severity label.
Important findings concern correctness, security, data loss, broken builds,
or materially degraded behavior/performance.

Track completed review rounds and consecutive rounds without important
findings. Reruns of the same revision and integration failures do not count.

- No applicable actionable feedback: finish immediately.
- First minor-only round: optionally fix worthwhile, low-risk findings.
  Do not manufacture another push merely to obtain another review.
- Two consecutive rounds without important findings: stop responding to
  automated nitpicks, even if actionable minor suggestions remain.
  Defer worthwhile leftovers rather than continuing the cycle.
- A confirmed important finding resets the minor-only streak. Address it
  and verify the fix before continuing.

After ten completed rounds, enter stabilization:

- Stop optional cleanup, refactoring, and nitpick fixes.
- One completed review without confirmed important findings is sufficient
  to finish, even if minor suggestions remain.
- Continue only for confirmed important defects. If resolving them stalls,
  report the blockers rather than continuing indefinitely.

These limits end optional automated-feedback work. They do not waive
confirmed blockers, unresolved human review requests, or required checks.

### Reviewer integration failures

After two consecutive reviewer-integration failures, stop and report the
review gap. Do not treat failures as approval. An explicit user instruction
may waive review; report that waiver rather than claiming review passed.

## Ending a task

- A task ends with its changes merged to main — not with code written,
  and not with a PR merely opened. An open PR is work in progress:
  monitor CI on the latest commit, address review findings per the
  stopping rules, and merge once the criteria are met.
- Never finish with uncommitted changes or unpushed commits in the
  worktree. Commit, push, and open or update the PR first.
- If a step is impossible (missing push access, CI failure, reviewer
  outage), report the exact blocker instead. Never present unreviewed or
  unmerged work as finished.
- Before finishing, confirm: the requested behavior is implemented
  without unrelated changes; relevant checks pass on the latest code;
  important review findings are addressed or rejected with reasons;
  deferred suggestions, remaining risks, and validation gaps are
  disclosed.
- The final response states where the work stands: branch, PR, CI
  status, review rounds completed, and whether it is merged.

<!-- shared-rules:end -->
