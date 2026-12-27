# llimitd — LLimit for Linux

LLimit for Linux pairs desktop setup with the `llimit` CLI and refresh daemon,
reusing the verified `QuotaCore` package untouched. `llimit status --json` is the
credential-free display contract; drop-in bar modules for waybar, polybar and eww
live in [`examples/`](examples/).

## Layout

- `Sources/LLimitdCore/` — the testable core:
  - `LinuxPaths.swift` — XDG path resolution, replacing `Shared/SharedConstants.swift`.
  - `QuotaDaemon.swift` — headless orchestration (settings, refresh loop, account
    mutations, token hygiene), ported from `LLimitApp/AppModel.swift` +
    `Services/RefreshService.swift` minus `@MainActor`/Combine/Keychain/WidgetKit.
  - `SettingsLock.swift` — flock-based mutual exclusion for settings read-modify-write
    (daemon token refresh vs. concurrent `llimit accounts …`).
  - `StatusRenderer.swift` — human-readable status and the waybar JSON contract.
  - `StatusReader.swift` loads the snapshot without settings or reconciliation.
  - `ScriptCommands.swift` and `StatusTemplate.swift` handle status/check/pick options,
    selection and templates. QuotaCore owns headroom ranking and freshness.
  - `QuotaAlerts.swift`, `AlertDelivery.swift`: opt-in alerts through QuotaCore's
    `QuotaEvents` detector, with dedupe state, notify-send and `--on-event` hooks.
- `Sources/llimit/` — the CLI executable (`main.swift`).
- `examples/` — waybar / polybar / eww modules consuming `llimit status --json`,
  and `--on-event` hooks in `examples/hooks/`.
- `tray/` — the tray icon (Python/PyGObject; see "Tray icon"). `llimit_tray.py`
  keeps its menu model as a pure function so it is unit-tested without GTK;
  `tray/tests/` holds those tests and `tray/icons/` the per-status SVGs.
- `systemd/` — user units replacing the macOS launch-at-login path.
- `packaging/build-linux.sh` builds RPM and Debian packages.

## Files

| What | Where | Notes |
| --- | --- | --- |
| settings | `$XDG_CONFIG_HOME/LLimit/quota-settings.json` | mode 0600, the only file with credentials |
| settings lock | `$XDG_CONFIG_HOME/LLimit/quota-settings.lock` | flock sidecar; never holds data |
| snapshot | `$XDG_DATA_HOME/LLimit/quota-snapshot.json` | credential-free; the IPC contract |
| history | `$XDG_DATA_HOME/LLimit/quota-history.json` | credential-free |
| alerts state | `$XDG_DATA_HOME/LLimit/alerts-state.json` | mode 0600, credential-free; only written with alerts on |

XDG defaults (`~/.config`, `~/.local/share`) apply when the variables are unset;
relative XDG values are ignored per the spec. Run `llimit paths` to see the
resolved locations.

### Credentials from the environment

Store `env:NAME` in any credential field instead of a secret, for example
`llimit accounts add venice --set venice.api_key=env:VENICE_API_KEY`.
Requests resolve the value from the daemon's process environment, such as a
systemd `EnvironmentFile`. Settings retain the reference. An unset variable
counts as a missing credential; an invalid variable name remains a literal.

Automatic OpenAI token rotation skips accounts with an environment-referenced
access or refresh token because it cannot save the rotated grant back into a
variable. Keep those tokens fresh externally. Automatic adoption and settings
merges preserve references. Managed CLI profiles retain their own credentials.

On macOS, LLimit uses its launch environment, not `.zshrc`. `launchctl setenv`
does not survive a reboot; a LaunchAgent `EnvironmentVariables` dictionary does.
The environment-file setup above is supported on Linux.

## Usage

```
llimit accounts list
llimit accounts add --provider anthropic        # prompts for that provider's fields
llimit accounts add --provider opencode-go      # prompts for your OpenCode Go API key
llimit accounts add --provider venice           # prompts for your Venice API key
llimit accounts add --provider cline            # prompts for your Cline API key
llimit accounts add --provider lumo             # prompts for a Lumo dashboard session cookie
llimit accounts add --provider command-code     # prompts for your Command Code API key
llimit accounts add --provider junie            # prompts for your Junie API key
llimit accounts add --provider minimax          # prompts for your global M Plan Subscription Key
llimit accounts add --provider xiaomi-mimo      # prompts for console session cookies
llimit accounts import                          # list discovered local logins, import one
llimit accounts enable|disable|remove <id>      # id may be a unique prefix
llimit accounts rename <id> <name>
llimit accounts update <id> --set anthropic.access_token  # hidden terminal prompt
llimit accounts reimport <id> [--from <stable-id>]
llimit refresh                                  # one-shot fetch, writes the snapshot
llimit status                                   # human-readable
llimit status --json                            # waybar/polybar contract
llimit status --compact                         # short percentages or balances
llimit status --worst --format '{name} {remaining}'
llimit check [<id|provider>] --min 10            # script exit status
llimit pick --provider anthropic,openai          # most current headroom
llimit resets [--json] [--days 7]                # chronological radar
llimit export [--format csv|json] [--days N]     # history only
llimit --version
llimit daemon                                   # refresh loop in the foreground
llimit daemon --notify                          # ...with desktop alerts (see "Alerts")
```

Fetch errors never crash the daemon: a failed account records a `ProviderFailure`
and keeps showing its last-known usage (same `mergingStaleUsage(from:)` behavior as
the macOS app). The daemon reloads settings every cycle, so `llimit accounts …`
edits from another shell take effect without a restart.

`status`, `check`, `pick` and `resets`, including compact and watch output, read
only the snapshot. They neither open settings nor rewrite the cache. `export`
reads only history. Missing or corrupt snapshots render as no data.

`update`, `rename` and `reimport` keep the account ID, style and history. A changed
login clears its cached results, including any estimated Venice allowance.
In-flight requests using the old credentials cannot publish after the edit.
`--set key=value` sets a field directly; `--set key` prompts with input hidden
and needs a terminal. Enter keeps the current value. Reimport replaces the
complete credential set; use `--from` when multiple local logins exist.

Import compares primary access tokens or API keys. A different login prompts
you to update an existing account, add a new account, or skip. In scripts, use
`accounts reimport <id> --from <stable-id>` or `accounts import --id <stable-id>
--new` to make that choice explicit. Managed Codex logins remain profile-owned.

Unreadable settings block account edits and refreshes without overwriting the
file or dropping the saved snapshot. The daemon logs each distinct load error
once, naming its structural location without printing credential values.

OpenCode Go reports rolling, weekly, and monthly subscription limits. Add it with
`--provider opencode-go`, or import the `opencode-go` API key from OpenCode's
`auth.json` under `$XDG_DATA_HOME/opencode` (default `~/.local/share/opencode`).
The key is copied into LLimit's local settings. No OpenCode process is required
after import, and usage polling does not make inference requests.

Venice tracks daily DIEM with its server reset countdown and shows subscription
credits, earned credits when reported, and USD as separate dollar balances. An Admin key
provides the daily DIEM allocation; other keys use an estimated upper bound from
the first positive balance, a balance increase, or a new server reset period.
The bound survives daemon restarts; percentages are marked `≈` and metrics expose
`estimated: true` in JSON. The first reading may already be partly spent. Import reads
`~/.venice/config.json` (`api_key`) or OpenCode's `venice` entry in `auth.json`.
Venice applies DIEM first, then earned credits, subscription credits, and USD,
subject to per-key spending limits. The API reports the remaining subscription
balance, which can include credits carried over from previous months. Set an
optional USD subscription allowance with
`llimit accounts update <name-or-id> --set venice.credit_allowance=75` to include
a percentage. Set an empty value to return to the dollar balance alone.
Optional `venice.refill_at` records a monthly refill anchor as YYYY-MM-DD (UTC)
or an ISO 8601 date-time with a timezone.
[Venice billing](https://github.com/veniceai/skills/blob/main/skills/venice-billing/SKILL.md).

StepFun accepts a Plan API key or manual console session credentials. Add a Plan
key with `llimit accounts add --provider stepfun` — the command prompts for the
key and saves it in local settings. Or import a Step Code login:

```
llimit accounts import
```

This scans `~/.stepcode/auth.json` for a global personal Plan key (profile
`step_plan_oversea`) and optional numeric UID. The key is copied into LLimit's
owned mode-600 settings; the Passport refresh grant, `step-login.json`, and CLI
session state are never imported. No Step Code CLI runtime dependency is required
after import. The imported key is not renewed by LLimit; reimport or replace if
revoked. Generic PAYG/gateway/inference API keys and China profile are excluded.
For an existing account, use `llimit accounts reimport <id>` to update from a
changed Step Code login.

Alternatively, enter manual console credentials: run
`llimit accounts add --provider stepfun` and provide the **Oasis-Token** and
matching **Oasis-Webid** from the [global Step Plan
console](https://platform.stepfun.ai/plan-subscribe). To obtain them, sign in,
open your browser's Developer Tools → Application/Storage → Cookies for
`platform.stepfun.ai`, and copy both values. Avoid putting session credentials in
shell history.

Subscription credits and top-up credits remain separate; older Step Plans report
5-hour and weekly limits. Server resets are preserved, top-up expiry is text only,
and no monthly cycle duration is invented. The daemon reads quota without
generating tokens. Credentials are stored only
in local settings and need replacement after expiry. Linux does not renew manual
sessions. On macOS, **Connect StepFun** signs in inside LLimit and can renew its
separate saved login automatically. Organization quotas and pay-as-you-go balances
are not supported. When the server does not report a monthly subscription reset,
anchor one with `llimit accounts update <id> --set stepfun.reset_at=2026-10-19T00:00:00Z`.
Date-only `YYYY-MM-DD` means midnight UTC; date-times require a timezone.
The schedule only applies to monthly subscription credits, never to top-up or
5-hour/weekly limits. A past date shows the current month window and pace;
a future date counts down until the cycle starts. Clear with
`--set stepfun.reset_at=`. No quota refill occurs. The setting survives reimport.
To show subscription-credit pace when StepFun reports a reset without a duration,
set `stepfun.pace_window=monthly` or `stepfun.pace_window=weekly` with
`llimit accounts update`. The server reset remains authoritative. Monthly uses
the purchase-anchored start when its next reset is within a day of the server's;
otherwise it uses one UTC calendar month before the server reset. Weekly uses
seven days. Blank restores automatic behavior. Top-ups are unaffected.

Cline tracks both billing modes. ClinePass, the monthly subscription, reports
five-hour, weekly, and monthly window limits with reset times; Cline credits, the
prepaid pay-as-you-go balance, has no reported total or reset and stays an amount
without a percentage. Add it with `--provider cline`, or import a Cline login from
`~/.cline/data/settings/providers.json` (`providers.cline.settings.apiKey` or
`settings.auth.accessToken`) and the legacy flat `~/.cline/data/secrets.json`
(`clineApiKey`). Only the access token is imported: LLimit does not renew Cline
sessions, so an expired one needs a fresh import. No Cline process is required
after import, and polling reads the account API without making inference requests.

**Proton Lumo** tracks your remaining API credits. After signing in to Lumo
Code, run `llimit accounts import --id lumo:cli`. For a file-backed production
login in `~/.lumo` or an absolute `LUMO_HOME`, LLimit copies the session UID,
access token and client ID. The refresh token, encryption key and model API key
stay with Lumo Code. Reimport when the session expires.

Without the CLI, run `llimit accounts add --provider lumo`. At the hidden
prompt, enter only the `AUTH-<UID>=<value>` cookie for `lumo.proton.me` from
the [API dashboard](https://lumo.proton.me/docs/api#api-usage). Keep the cookie
private. Use an account with access to the balance. To replace an expired
session, run `llimit accounts update <account-id> --set lumo.session_cookie`.
LLimit checks the balance before saving a manually entered cookie.

The balance is in credits. The percentage is estimated from the first positive
balance or the most recent increase. The dashboard supplies no total allowance
or reset time. Cache hit rates cover your API traffic today and over the last
seven UTC days. These read-only requests generate no model usage.

Command Code reads its account and billing API without generating tokens. Run
`llimit accounts add --provider command-code` and enter a key from
[Studio → API Keys](https://commandcode.ai/docs/studio#api-keys) at the hidden prompt.
After `cmd login`, `llimit accounts import --id command-code:cli` can instead copy
the production CLI's top-level API key from `~/.commandcode/auth.json`. Other
provider OAuth sessions and CLI metadata stay with Command Code. The imported
account does not require the CLI at runtime. Replace a revoked key with
`llimit accounts update <account-id> --set commandcode.api_key` at the hidden
prompt, or reimport explicitly; LLimit does not renew Command Code keys.

The 5-hour and weekly subscription meters use reported consumption and caps, with
their server reset times. Monthly plan, purchased, and free credits remain separate
amounts. Credits are usage-value units whose value varies by model, not USD cash.
No monthly percentage is invented from plan names or prices. An active or trialing,
renewing subscription with a reported 28–31-day period supplies the monthly reset
and cycle length; annual, canceled, and unknown periods do not imply a monthly
refill. Purchased and free credits have no inferred reset. Organization billing
requests use the organization resolved by the API key's authenticated identity.
See [Command Code usage limits](https://commandcode.ai/docs/resources/usage-limits).

Junie reads your JetBrains AI balance as credits or USD without generating tokens.
Add it with `--provider junie` and a key from
[Junie CLI](https://junie.jetbrains.com/cli), or use
`llimit accounts add --provider junie --set junie.api_key=env:JUNIE_API_KEY`.
AI Ultimate defaults to the personal 35-credit allowance per 30 days, enabling
percentages and monthly trend lines. Override the allowance for organization
accounts or other plans with `--set junie.credit_allowance=70` when adding an
account, or `llimit accounts update <id> --set junie.credit_allowance=35`.
Set it to `0` for balance only. Other license types need an explicit allowance.
Changing it clears that account's previous chart history. Reimport preserves
the allowance and purchase-date setting. One credit equals US$1. Percentages cap
at 100% while the full balance, including additional purchased credits, remains
available in JSON. The API does not report a reset date, but you can enter the date
you bought the subscription to anchor monthly resets:
`llimit accounts update <id> --set junie.reset_at=2026-10-19T00:00:00Z`.
It accepts `YYYY-MM-DD` (midnight UTC) or ISO 8601 date-time with timezone,
anchoring a reset every calendar month using the purchase date's UTC day and time.
Shorter months use their last day, then restore the original day in later months.
Past dates advance to the next future reset; clear the setting with
`--set junie.reset_at=` if unknown. With a configured schedule and percentage
allowance enabled, it shows a reset countdown and pace using the current monthly
cycle's actual length once the cycle starts.
Setting allowance to `0` still shows the balance and known reset but no
percentage or pace. No automatic balance refill occurs. GZL licenses do not
report a usable balance. Import supports `JUNIE_API_KEY` and the permanent
`simpleToken` in `<JUNIE_HOME>/secure_credentials.json` (default `~/.junie`),
but excludes browser refresh grants and third-party provider keys.
macOS Keychain-only logins require a manually entered Junie API key. Saved keys
work without Junie running and need explicit replacement when revoked or expired.

Mistral reports one included monthly allowance shared across Studio, API, and
Vibe Code from Mistral Admin. Older responses with separate budgets retain both
allowance metrics. Run `llimit accounts add --provider mistral` and paste the
authentication Cookie header from `admin.mistral.ai` at the hidden prompt.
LLimit keeps only Ory session authentication and optional CSRF cookies, verifies
the quota and user/organization before saving, and checks that identity on refresh.
LLimit uses the saved Admin session, not Vibe CLI keys. Chat-message limits,
prepaid balances, and spending caps are not reported.

When the session expires, replace it with
`llimit accounts update <account-id> --set mistral.session_cookies` and use the
hidden prompt. Validation happens before acquiring the settings lock; a concurrent
credential edit causes the update to fail instead of overwriting the other edit.
On macOS, **Connect Mistral** handles sign-in in a separate browser inside LLimit.

Longcat reads remaining tokens from your authenticated Longcat international
platform session. Run `llimit accounts add --provider longcat` and paste the
authentication Cookie header from `longcat.ai/platform/usage` at the hidden prompt.
LLimit validates the account and token balance before saving. API keys cannot read
this quota. Percentages use Longcat's reported total allowance when available.
Token-pack expiry appears in the quota details and does not imply an automatic
refill or reset. When no usable allowance is reported, the first positive balance
sets the ring to 100%; every observed token increase sets a new 100% baseline,
even below an older peak. Decreases show the fraction left against that baseline,
which survives restarts. These fallback percentages are marked as estimated.

When the session expires, use
`llimit accounts update <account-id> --set longcat.session_cookies` and the hidden
prompt to replace it explicitly. Old sessions scoped to `longcat.chat` will not be
forwarded to the international platform. Validation runs before taking the settings
lock and refuses to overwrite a concurrent credential edit. On macOS, **Connect
Longcat** uses a separate sign-in window inside LLimit.

MiniMax reports global (`minimax.io`) M Plan interval and weekly usage, including
server reset times and any separate quota buckets. Add it with
`llimit accounts add --provider minimax` and your M Plan **Subscription Key**.
The command prompts for your key and saves it in local settings. Discovery does
not read `MINIMAX_API_KEY`. Import accepts only OpenCode's `minimax-coding-plan`
API-key entry in `auth.json`, with absolute `XDG_DATA_HOME` supported.
Standard pay-as-you-go and China entries are excluded. Percentages use reported
quota, with no manual denominator or annual billing inference. Unlimited windows
are preserved, and weekly boosts above 100% appear in details while progress
caps at 100%. Credit-pack and pay-as-you-go balances are not reported by this
quota endpoint. Polling makes no inference requests and requires no OpenCode
process. See the [M Plan FAQ](https://platform.minimax.io/docs/m-plan/faq).

Xiaomi MiMo supports personal API Platform Token Plans. Run
`llimit accounts add --provider xiaomi-mimo` to enter the console Cookie header
in a hidden terminal prompt. Sign in to
[Subscription Management](https://platform.xiaomimimo.com/console/plan-manage),
then copy the Cookie request header for `/api/v1/tokenPlan/usage` from your
browser's developer tools. The secret field is `mimo.session_cookies`.
LLimit retains only the platform service cookies and `userId` in its own local
settings; snapshots and status output contain usage data only. Replace the header
when the session expires. MiMo Code and OpenCode API-key imports do not provide
this console session. On macOS, **Connect MiMo** offers a separate sign-in window.

Quota checks read the personal plan detail and usage endpoints without inference
or balance requests. Status includes remaining percentages, reported credit counts,
and separate bonus credits. Expiry is preserved as detail, with no inferred
monthly/annual reset or pace. Enter the date you bought the subscription to anchor
monthly plan-credit resets with
`llimit accounts update <id> --set mimo.reset_at=2026-10-19T00:00:00Z`.
Date-only `YYYY-MM-DD` means midnight UTC; date-times require a timezone. The
setting survives cookie replacement. Resets repeat every calendar month using the
purchase date's UTC day and time. Shorter months use their last day, then restore
the original day in later months. The schedule supplies a countdown and pace using
the current monthly cycle's actual length once the cycle starts. Clear it with
`--set mimo.reset_at=` if unknown. It does not reset bonus credits or refill quota.
Team/project quotas and MiMo Desktop memberships
are not supported. See [Xiaomi's MiMo Code guide](https://mimo.mi.com/docs/en-US/tokenplan/integration/mimo-code)
for inference-key setup and its separate console usage page.

## Agent benchmarks

`llimit bench` runs repeatable coding tasks through installed agent CLIs and
compares their results with two independently configured judges. It uses the
repository's committed `HEAD`; uncommitted, ignored and untracked files are not
included. Each trial gets a fresh local workspace, preserving your checkout.
The task's instructions and acceptance command execute in that workspace.

```bash
umask 077
llimit bench template > benchmark-plan.json
# Edit the task, rubric, repositoryPath, executable paths, model arguments,
# account IDs and optional cost configuration before running.
llimit accounts list
llimit refresh
llimit status --json
llimit bench run benchmark-plan.json --exclusive-accounts > benchmark-result.json
llimit bench list
llimit bench show <report-UUID>
```

The template contains Codex and Claude Code commands and two judges. Their
configured default models are used until you add explicit model arguments.
Any executable with noninteractive input/output can be configured: `executable`
must be an absolute path, `arguments` is a JSON array, and `outputFormat` is
`text`, `codexJSON` or `claudeJSON`. A literal `{prompt}` in an argument receives
the task or judge prompt; otherwise it arrives on standard input. Arguments
are passed directly, without a shell. An optional `acceptanceCommand` is a shell
command, such as `swift test`, and must exit zero to pass.

Pi and OpenCode have native model discovery without inference:

```bash
llimit bench models pi
llimit bench models opencode --repository /absolute/path/to/repository
```

The JSON list contains provider IDs, model IDs and display names. Use
`--executable /absolute/path/to/cli` for a custom installation, and `--plugins`
to load the CLI's configured Pi extensions or OpenCode plugins. External plugins
are disabled by default. Without `--repository`, discovery uses global CLI
configuration; with it, discovery uses a disposable committed snapshot, matching
trial settings. A listed model is configured, not proof of entitlement or a
working login. Credentials, endpoint headers and raw model objects are excluded.

For Pi commands use `outputFormat: "piJSON"`, arguments
`["--mode","json","--print","--no-session","--offline","--no-extensions","--provider","PROVIDER","--model","MODEL"]`,
and stdin prompts. Add `--no-tools` for judges. OpenCode uses
`outputFormat: "opencodeJSON"` and
`["run","--format","json","--pure","--model","PROVIDER/MODEL"]`.
For an OpenCode judge add `--agent llimit-benchmark-judge-<UUID>`, using a unique
UUID. LLimit supplies that private runtime agent with all tools denied. Omit
`--no-extensions` or `--pure` when using plugin models, consistently with discovery.
Runs start fresh sessions. The app builds these commands for selected models.

Native outputs preserve final assistant text and reported token counts, excluding
tool traces. An incomplete/error event is not a successful result. Some OpenCode
versions can omit the final completion event. LLimit then checks a bounded,
read-only export of that exact session, retaining only final assistant text and
token counts. If completion cannot be verified, the run remains unconfirmed.

The `--exclusive-accounts` flag confirms two conditions: each agent CLI is signed
in to its selected `accountID`, and no other work consumes that account while
its quota is being measured. Commands use their own stored CLI authentication;
LLimit does not inject account credentials, inherit provider API-key variables,
or reuse its private managed Claude/Codex profiles. CLI quota measurement accepts
enabled manual/imported LLimit accounts. Run `llimit refresh` before a benchmark
when quota credentials need renewal; expired credentials fail the trial's
measurement rather than falling back to cached usage. Avoid concurrent account
edits or token renewals; changed credentials invalidate a reading.

For each candidate, optional `accountID` selects a full ID from `accounts list`.
`quotaMetricID` selects a metric ID from that account's `status --json` entry.
Save an account's subscription price, three-letter currency and billing period
with:

```bash
llimit accounts update ID --subscription-cost 200 --subscription-currency USD --subscription-period monthly
llimit accounts update ID --subscription-cost off
```

Use `yearly` for annual billing; `off` clears the saved price. On macOS, the same
settings are under **Settings → Accounts → Subscription cost**. Zero represents
a free subscription. Saved prices are retained when credentials are reimported.

Automatic estimates allocate the fee across all available quota in the selected
window. Yearly prices are divided by 12 to obtain their monthly equivalent.
Monthly windows of 28–31 days use that monthly equivalent; other known durations
are prorated using a 365.2425-day average year. The account currency must match
the plan's `currency` (default `USD`), and the selected metric must report a
usable duration. Currencies are not converted. Only the selected window is
used; overlapping window costs are never added together.

The window's allocated cost is multiplied by the measured fraction consumed.
For example, a USD 200 monthly subscription and a 2 percentage-point drop in a
weekly allowance estimates `200 × 12 × 7 / 365.2425 × 0.02`, about USD 0.92.
Optional `allowanceCost` overrides the automatic allocation with your own cost
for 100% of the selected metric's allowance, in the plan currency. An override
of USD 10 and the same drop estimates USD 0.20. These are estimates of allocated
subscription value, not extra provider charges or exact money spent. Without a
usable measurement, the cost stays unavailable.

`settleSeconds` adds a reporting delay before the after reading; increase it
for providers with delayed reporting. The runner spaces Anthropic measurements
by at least 180 seconds to respect its quota endpoint's polling limits. Pause
quota polling by other LLimit processes during a benchmark, especially for providers whose quota probe
itself consumes usage. Candidate measurements finish before either judge runs.

`repetitions` accepts 1–20, `timeoutSeconds` accepts 1–86,400 (24 hours) per agent or check,
and `settleSeconds` accepts 0–300. Ctrl-C/SIGTERM cancels work and preserves
recorded trials. The report records timeouts, failures and missing measurements;
they are not silently removed from the comparison. Both judges must return
valid, agreeing acceptance votes for a trial to count as accepted. Disagreement
or a missing verdict requires review. Objective acceptance failure always wins.
The headline cost per accepted task includes measured costs from failed trials.

`run` and `show` write JSON with `report` and computed `summaries`; progress goes
to stderr. `list` writes report metadata and summaries. Reports are written with
mode 0600 in the mode-0700 `$XDG_DATA_HOME/LLimit/Benchmarks` directory, alongside
the isolated trial workspaces. They are private local artifacts rather than
part of the status-bar contract, shared snapshots or ordinary quota history.
Known LLimit credentials are redacted from reports; review a report before
sharing it because task and repository content may itself be confidential.

Harness transcripts have no fixed size limit. LLimit captures stdout in private,
temporary storage and extracts final answers and usage without retaining tool
traces in reports. Complete final answers and patches reach the judges without
size truncation. Stderr is a bounded diagnostic preview; its volume does not
invalidate a completed trial. Incomplete harness responses and capture failures
(for example, insufficient disk space) still prevent evaluation.

No live providers are needed to verify the runner's CLI integration:

```bash
swift build --package-path Packages/LLimitd
python3 scripts/tests/test_benchmark_cli.py Packages/LLimitd/.build/debug/llimit -v
```

## systemd

```
Packages/LLimitd/systemd/install.sh             # daemon service (default)
Packages/LLimitd/systemd/install.sh -- --timer  # one-shot service + 30-min timer
```

Units land in `~/.config/systemd/user/` and assume the binary at `~/.local/bin/llimit`.
The daemon service is the launch-at-login replacement (`WantedBy=default.target`);
the timer pair is an alternative for people who prefer no long-running process.

## Alerts

Alerts share macOS's QuotaCore detector and are off by default. With them on,
the daemon tells you when quota runs low, when a low window resets, when an account needs a new sign-in,
and when a weekly or monthly window is about to reset mostly unused.

```
llimit daemon --notify                          # desktop notifications through notify-send
llimit daemon --on-event ~/bin/llimit-hook      # run your own executable per event
llimit daemon --notify --thresholds 30,10       # thresholds in % remaining (default 20,5)
LLIMIT_NOTIFY=1 llimit daemon                   # same as --notify; meant for the systemd unit
```

| `LLIMIT_EVENT` | when | severity |
| --- | --- | --- |
| `threshold` | remaining falls to or below a threshold; a drop past several sends one alert for the lowest | `critical` at the lowest threshold, otherwise `normal` |
| `reset` | a window that had reached the highest threshold resets and its quota comes back | `normal` |
| `failure` | an account fails authentication or its usage response cannot be read (network and rate-limit errors are ignored) | `critical` |
| `recovered` | that account refreshes successfully again | `normal` |
| `expiringUnused` | a weekly or monthly window resets within 24 hours with 50% or more left | `normal` |

Each event is attempted once, including conditions already present when you
enable alerts. A threshold rearms after remaining climbs more than 5 points
above it or a fresh observation follows its window end. Failing/carried usage
cannot rearm or announce a reset. `expiringUnused` fires once per window.
Attempts are recorded before delivery in private, atomically replaced, fsynced
`alerts-state.json`: a crash or failed hook can lose an alert, rather than
repeat it after restart. Alerts need the daemon: `llimit refresh` and
the timer units do not send them.

`--notify` needs `notify-send` (`libnotify-bin` on Debian and Ubuntu). When it
is missing, the daemon logs one warning and keeps running without it.

### Hooks

`--on-event <cmd>` runs an executable (a path, or a name on `PATH`) once per
event, without a shell and without arguments. It inherits the daemon's
environment and receives the event only through these variables, which are
unset when they do not apply:

| variable | value |
| --- | --- |
| `LLIMIT_EVENT` | `threshold`, `reset`, `failure`, `recovered` or `expiringUnused` |
| `LLIMIT_SEVERITY` | `normal` or `critical` |
| `LLIMIT_ACCOUNT_ID`, `LLIMIT_ACCOUNT_NAME`, `LLIMIT_PROVIDER` | the account |
| `LLIMIT_METRIC`, `LLIMIT_METRIC_LABEL` | the limit's id and display label |
| `LLIMIT_REMAINING` | remaining percent, a whole number (`4`) |
| `LLIMIT_ESTIMATED` | `1` when that percentage is an estimate |
| `LLIMIT_THRESHOLD` | the threshold crossed, a whole number (`5`) |
| `LLIMIT_RESETS_AT` | when the current window resets, ISO 8601 |
| `LLIMIT_FAILURE_KIND` | `auth` or `decoding` |
| `LLIMIT_SUMMARY`, `LLIMIT_BODY` | a ready-made notification title and text |

Provider error messages and credentials are never passed. Hooks run one at a
time with stdin on `/dev/null`. One still running after 10 seconds is stopped
(SIGTERM, then SIGKILL, along with anything it started), so a slow hook never
delays a refresh. Examples: [`examples/hooks/notify-send.sh`](examples/hooks/notify-send.sh)
for custom desktop notifications and [`examples/hooks/ntfy.sh`](examples/hooks/ntfy.sh)
to push alerts to a phone through [ntfy](https://ntfy.sh). The event contract and
hooks originate in [#110](https://github.com/L-K-M/LLimit/pull/110).

### With systemd

The shipped unit leaves alerts off. Turn them on with a drop-in, which
survives reinstalls and package upgrades:

```
systemctl --user edit llimit.service
```

```ini
[Service]
Environment=LLIMIT_NOTIFY=1
```

For a hook, replace the command line in the same drop-in (`/usr/bin/llimit`
for either release package):

```ini
[Service]
ExecStart=
ExecStart=%h/.local/bin/llimit daemon --on-event %h/.config/LLimit/hooks/ntfy.sh
Environment=NTFY_TOPIC=your-unguessable-topic
```

Then run `systemctl --user restart llimit.service`. Desktop notifications use
the session bus address the systemd user manager normally provides.

## Prompt cache hit rates

`llimit status` includes the rate and its scope when the provider supplies cache usage. `llimit status --json` exposes it as `accounts[].cacheHitRates[]` with a `label` and a `fraction` between 0 and 1. A failed report can set `cacheReportUnavailable` while the account continues to show current quota. See the [provider coverage table](../../README.md#prompt-cache-hit-rates).

Most eligible accounts use their existing credentials. To link MiniMax's console report, enter the console group ID and bare session cookie value at the prompts:

```sh
llimit accounts update <account-id> --set minimax.analytics_group_id --set minimax.analytics_session
```

For organization reporting, use the same prompted command with `anthropic.analytics_admin_key`, `openai.analytics_admin_key` or `mistral.analytics_api_key`. An OpenAI API organization reading covers API usage billed to that organization. Local session inspection is also available with `llimit cache <usage-file>`.

## Status bars

`llimit status --json` prints one JSON object (`text`, `tooltip`, `class`,
`percentage`, plus an `accounts` array) built only from the snapshot — no
credentials, ever. Ready-made modules:

- `examples/waybar/` — `custom` module config + CSS for the `ok` / `warning` /
  `critical` / `error` / `empty` classes.
- `examples/polybar/` — `custom/script` module + `jq`-based renderer script.
- `examples/eww/` — `defpoll` widget; eww parses the JSON natively.

See [`examples/README.md`](examples/README.md) for the full key-by-key contract.

## Status lines and scripts

`status --format '<template>'` expands one line per account, joined by
`--separator` (default ` · `). Unknown placeholders remain literal; values
contain no control characters, newlines or tabs.

| Placeholder | Value |
| --- | --- |
| `{id}`, `{name}`, `{provider}` | Account ID, display name, provider ID |
| `{remaining}` | Lowest bounded percentage, `≈` for estimates, `unlimited`, or `n/a` |
| `{metric}`, `{kind}` | Limiting window label and kind |
| `{reset}` | Live limiting-window countdown; empty when unknown |
| `{class}` | Same account classification as status JSON |
| `{age}`, `{stale}` | Reading age; `stale` or empty |

`--account <id|provider>` is repeatable. IDs accept case-insensitive unique
prefixes; provider IDs select only their own accounts. `--worst` selects the
least headroom, including carried usage. `--kind` selects session, daily,
weekly, monthly or other for templates and ranking. Blank templates and
ambiguous prefixes are usage errors.

`--watch [duration]` reloads and renders every interval, default 60s, range
1s to 1d. Human, compact and template output redraw on a terminal. Pipes get
plain frames; JSON always gets one clean object per tick. Diagnostics are
deduplicated during watch.

### Check and pick

`check <id>` tests one account; `check <provider>` tests that provider's best
current account. `pick` chooses the most current headroom, optionally restricted
by repeated or comma-separated `--provider` values. Unlimited quota ranks above
percentages. Ties prefer the sooner reset; equally limiting windows use their
latest reset. Amount-only metrics never become percentages.

With no target, `check` tests every account and lists every issue. Failure or
stale data takes exit priority over missing quota, then below-minimum quota.
A healthy account cannot mask another account's failure.

| Exit | Meaning |
| --- | --- |
| 0 | Meets `--min` (default 1) |
| 1 | Below `--min`; equality passes |
| 2 | Stale or failing |
| 3 | No snapshot, matching account or quota data |
| 64 | Usage error |

`pick` prints `<id><TAB><name>` or `--format`. On failure stdout stays empty;
the reason goes to stderr. `check` prints its verdict on stdout, except usage
errors, which go to stderr.

Default freshness is `max(60 minutes, 2 × refreshIntervalMinutes)`. The daemon
records that optional, credential-free metadata in `QuotaSnapshot`; legacy
snapshots use 2h. `--max-age` overrides it for check/pick. Durations accept
`90`, `90s`, `30m`, `2h`, `1.5h` and `1d`.

## Reset radar and export

`resets` lists future absolute reset dates, soonest first, within `--days`
(1–90, default 7). Unlimited and amount-only limits keep their context. Failed
accounts contribute no rows and the output states how many may be missing.
JSON distinguishes no snapshot from an empty schedule and includes the
snapshot timestamp, stale flag, failure count, window kind, amounts and live
countdowns. Status JSON adds the same radar under `resets`.

`export` defaults to JSON; `--format csv` emits one row per metric sample.
`--days` filters the complete archive without the widget's sample cap. CSV
quotes delimiters and line breaks and neutralizes formula prefixes, including
whitespace-masked formulas. Empty history produces an empty export and a
diagnostic on stderr.

## Tray icon

`llimit-tray` puts LLimit in the system tray and shows every account and every
limit in a popup — the Linux counterpart of the macOS menu-bar item.

```
$ llimit-tray                 # or: systemctl --user enable --now llimit-tray.service
```

It is a display surface only: it shells out to `llimit status --json` and never
reads the settings file, so it never touches credentials. Account management
stays in the CLI. The tray icon colour follows the same
`ok`/`warning`/`critical`/`error`/`empty` classes the bar modules use.
Failed accounts have named error rows. Reset countdowns use absolute dates;
text-only changes relabel an open menu instead of rebuilding it.

The popup, dumped straight off the D-Bus menu a panel would render:

```
Updated 4 min ago
---
Claude — 8% left
Session — 62% left · resets in 3h 12m
Weekly — 8% left · resets in 4d 2h
---
Zhipu AI — unlimited
Plan — unlimited
---
Refresh now
Quit
```

`--print-menu` prints exactly that without needing GTK, which is the quickest
way to check the tray sees your data:

```
llimit-tray --print-menu
```

Options: `--interval` (seconds between snapshot reads, default 60), `--llimit`
(path to the binary), `--icon-dir`, and `--show-label` to put the quota text
beside the icon. The label is exported as Ayatana's `XAyatanaLabel`, so panels
that only implement the strict KDE spec ignore it.

### Why this part is Python

The tray protocol is StatusNotifierItem over D-Bus, and the popup is a *second*
protocol (`com.canonical.dbusmenu`). Swift has no D-Bus binding, so a native
implementation means hand-marshalling both — roughly 1,000 lines that CI cannot
meaningfully exercise. PyGObject wraps them already, and the tray needs nothing
from QuotaCore but the JSON the CLI already emits.

The desktop window and traditional tray use GTK. Fedora and openSUSE install the
desktop bindings on systems with GTK, Plasma Workspace or a desktop portal. The
tray library is recommended for Plasma, Cinnamon, XFCE and MATE. Debian and Ubuntu
use recommended packages. Headless Debian installations can use
`--no-install-recommends`. If you skipped the desktop dependencies, install them
for your distribution.

```bash
# Fedora
sudo dnf install python3-gobject gobject-introspection libappindicator-gtk3

# openSUSE
sudo zypper install python3-gobject typelib-1_0-Gtk-3_0 typelib-1_0-AyatanaAppIndicator3-0_1

# Debian or Ubuntu
sudo apt install python3-gi gir1.2-ayatanaappindicator3-0.1
```

### Desktop support

KDE, Cinnamon, XFCE, MATE and most wlroots bars (Waybar's `tray` module)
support the traditional tray. The quota window works independently.

### GNOME top bar

Packages built after v1.3.2 include a native extension for GNOME Shell 46–51.
Open **LLimit** and choose **Show quota in the GNOME top bar** during setup
or in the quota window. If GNOME hasn't discovered the extension yet, sign
out and back in once. LLimit retries your request at that login. You can
also turn **LLimit** on or off in the GNOME Extensions app.

The top bar shows the lowest remaining quota percentage when available.
Open it to see each account's limits and reset times, refresh quota, or
open **Accounts**. The indicator reads `llimit status --json` once a minute
and on opening. **Refresh now** runs the one-shot user service.

The LLimit extension shows only LLimit. To hide other apps' tray icons,
turn off **AppIndicator and KStatusNotifierItem Support** in Extensions.
On Fedora you can also run
`gnome-extensions disable appindicatorsupport@rgcjonas.gmail.com`.
This leaves quota tracking and other extensions alone. The separate
`libappindicator-gtk3` library can remain installed.

## Install a Linux package

Download the file matching `uname -m` from [Releases](https://github.com/L-K-M/LLimit/releases/latest).
No Swift toolchain is required.

| Architecture | Fedora or openSUSE | Debian or Ubuntu |
| --- | --- | --- |
| `x86_64` | `llimit-<version>-1.x86_64.rpm` | `llimit_<version>_amd64.deb` |
| `aarch64` | `llimit-<version>-1.aarch64.rpm` | `llimit_<version>_arm64.deb` |

Open the package in your software installer and approve installation. You can
also use the matching command from the download directory.

```bash
# Fedora
sudo dnf install ./llimit-*."$(uname -m)".rpm

# openSUSE
sudo zypper install --allow-unsigned-rpm ./llimit-*."$(uname -m)".rpm

# Debian or Ubuntu
sudo apt install ./llimit_*_"$(dpkg --print-architecture)".deb
```

These are standalone, unsigned packages. Check the SHA-256 digest shown on
GitHub before installing. For updates, download the newer package and repeat
the installation command. Neither package adds a software repository.

Both install `/usr/bin/llimit`, systemd user units in `/usr/lib/systemd/user/`,
the optional tray launcher and bar examples in `/usr/share/llimit/examples/`.

### Desktop setup

Packages built after v1.3.1 include **LLimit** in Applications. Open it after
installation, or let your desktop launch it once at the next login. Existing
settings suppress the automatic prompt. Closing setup without confirming
leaves your accounts and services alone. You can reopen it from Applications.

LLimit looks for supported logins on this computer. Select the accounts you
want and choose **Import and start**. Only selected logins are copied into
your private LLimit settings. Existing accounts stay intact. A different login
for the same provider is added separately. If no logins appear, sign in to a
supported local tool and choose **Scan again**.

Tracking starts immediately and at login for your user. Existing timer schedules
are preserved. On GNOME the [top bar indicator](#gnome-top-bar) is opt-in.
On other desktops, clear **Show the tray icon at login** to skip the tray.
Open **LLimit** to check quota, or choose **Accounts** to add another login.

### Headless setup

You can also use the CLI as your usual user, including on v1.3.1.

```bash
llimit accounts add --provider anthropic    # or: llimit accounts import
systemctl --user daemon-reload
systemctl --user enable --now llimit.service
llimit status
```

### Build the packages locally

Run on the target architecture with Swift 6.2.3, its static Linux SDK, Python 3
and `rpmbuild` (RPM) or `dpkg-deb` (Debian). Set `version` to the release version.

```bash
version=1.3.1
python3 scripts/stamp-llimit-version.py "$version"
swift build -c release --swift-sdk "$(uname -m)-swift-linux-musl" --package-path Packages/LLimitd
Packages/LLimitd/packaging/build-linux.sh rpm "$version"  # or deb or both
```

Packages land in `Packages/LLimitd/.build/`. The script generates license
notices from `packaging/licenses/` and checks them against the static binary.

## Build & test

```
swift build --package-path Packages/LLimitd
swift test  --package-path Packages/LLimitd
```

No third-party dependencies; the only dependency is `../QuotaCore` by path.
`scripts/release.sh` stamps the CLI through the shared post-bump hook; the tag
build also stamps it before compilation. Packaging rejects a version mismatch.

## License

LLimit's own code is released under the [Unlicense](../../LICENSE). The static
`llimit` binary includes curl, BoringSSL, ICU, musl, musl-fts, zlib and the Swift
runtime, which keep their own licenses. Both packages ship their notices in
`/usr/share/doc/llimit/` as `copyright` and `Third-Party-Notices.txt`.
