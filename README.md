# LLimit

**LLimit** tracks how much of your LLM subscription quota is left:

> [!IMPORTANT]
> LLM disclosure: This codebase was written with substantial help from large language models: AI coding agents working from the [`AGENTS.md`](AGENTS.md) brief in this repo.

- **macOS** — a menu-bar app + desktop widgets.
- **Linux** — a desktop account chooser, quota window, tray icon and headless CLI with status-bar modules
  (waybar, polybar, eww) and Fedora, openSUSE, Debian and Ubuntu packages.

**Latest release:** v<!-- version -->1.3.2<!-- /version --> · [Download](https://github.com/L-K-M/LLimit/releases/latest)
(macOS `.dmg`/`.zip` and Linux `.rpm`/`.deb` for x86-64 and ARM64)

![screenshot widgets](screenshot-widgets.png)

You manage your accounts **inside LLimit** — add as many as you like, including
several accounts for the same provider (e.g. two separate OpenAI accounts), each
tracked independently. Manual and imported accounts do not require the source tool
to remain installed. Optional managed Claude Code and Codex connections on macOS
use the installed official CLI to maintain each account's login.

To make setup painless, LLimit can **optionally detect** logins from AI tools you're
already signed in to (Claude Code, Codex, GitHub Copilot, Kimi, OpenCode, Devin, Muse Code, Step Code) and import
them into a new account with one click — so for the common case you never hunt for a
token. You can always add accounts manually too.

![screenshot floating window](screenshot-window.png)

## Linux quickstart

Download one package from the [latest release](https://github.com/L-K-M/LLimit/releases/latest).
Choose the RPM for Fedora or openSUSE or the Debian/Ubuntu package for your
processor.
Open it with your software installer and approve the installation.

**Desktop setup** is available in builds after v1.3.1. Open **LLimit** from
Applications or wait for setup at your next desktop login. Select the logins
you want to copy and choose **Import and start**. LLimit starts tracking quota
in the background. Open LLimit anytime to see your quota.

**GNOME 46–51** builds after v1.3.2 include an optional LLimit indicator.
Choose **Show quota in the GNOME top bar** during setup or in the quota
window. If asked, sign out and back in once. You can turn off **AppIndicator
and KStatusNotifierItem Support** in Extensions to hide other apps’ icons.
Other desktops can use the tray icon.

### Terminal setup

For v1.3.1 or a headless system, install the package from the download directory
with the command for your distribution.

```bash
# Fedora
sudo dnf install ./llimit-*."$(uname -m)".rpm

# openSUSE
sudo zypper install --allow-unsigned-rpm ./llimit-*."$(uname -m)".rpm

# Debian or Ubuntu
sudo apt install ./llimit_*_"$(dpkg --print-architecture)".deb
```

Then set up your accounts and start the daemon.

```bash
llimit accounts import                          # detect local tool logins, or:
llimit accounts add --provider anthropic        #   add manually (prompts for the token)
systemctl --user enable --now llimit.service    # refresh daemon
llimit status                                   # human-readable
llimit status --json                            # the status-bar contract
```

Then point your bar at `llimit status --json` — drop-in modules for waybar, polybar
and eww live in [`Packages/LLimitd/examples/`](Packages/LLimitd/examples/) (and in
both packages under `/usr/share/llimit/examples/`):

![waybar module showing an account at 5% remaining](Packages/LLimitd/examples/waybar/screenshot.png)

Everything in depth: [`Packages/LLimitd/README.md`](Packages/LLimitd/README.md).

## Quota alerts

Alerts are opt-in. On macOS, enable **Settings → Notifications → Quota Alerts**
and grant notification permission. Set ordered warning/critical bands there.
On Linux, use `llimit daemon --notify` or `--on-event <executable>`;
[`daemon options and hook payloads`](Packages/LLimitd/README.md#alerts) are documented separately.

Both platforms use QuotaCore's `QuotaEvents`: low quota (default 20%/5%),
observed resets after low windows, authentication/unreadable-usage failures,
recovery, and mostly unused weekly/monthly windows nearing reset. Thresholds
rearm after a five-point recovery or a fresh observation past the window end.
Carried or failing usage cannot trigger quota transitions; a timer alone cannot
confirm a reset. Notification copy excludes provider error messages and credentials.

macOS serializes permission, evaluation and persistence. Only accepted notification
requests latch; denied permission and failed delivery leave events retryable.
Linux records attempts before queued delivery for restart dedupe. Its state is
private (0600), atomically replaced and fsynced.

Integrated from [#110](https://github.com/L-K-M/LLimit/pull/110) (events/Linux hooks)
and [#100](https://github.com/L-K-M/LLimit/pull/100) (macOS settings/native notifications).

## Agent benchmarks

Open **Benchmarks** from Settings on macOS, or use
`llimit bench` on Linux, to compare
agent setups on your own coding tasks. Choose a committed Git repository, task,
evaluation criteria, repetitions, agent commands and two judges. Every trial
starts from the same commit in its own workspace. Results include elapsed time,
acceptance checks, independent judge scores and disagreements, and optional
before/after quota measurements. Failed trials count toward cost per accepted task.

The macOS setup saves privately as you edit, including unfinished plans. Run lists
any missing setup beside the button. Attempts can run for up to 24 hours each;
the dedicated window keeps attempt and evaluation progress, the current phase,
and elapsed time visible above the results. Closing the window leaves the run
active; reopen it from Settings > Benchmarks. Quitting LLimit cancels the run safely.

Completed reports open a comparison overview; individual attempts and detailed
judge explanations stay collapsed. **Re-evaluate saved results** runs only the
judges, creates a new report, and preserves the original agent runs, times and
quota costs. Older workspaces can be recovered when their files or branches
still exist; removed work cannot be reconstructed.
New reports record the execution rules given to their agents and preserve them
through re-evaluation. Older reports without that record are not graded against
later handoff or workspace requirements. Additional branch patches are complete
snapshots against the common baseline, so they can include inherited changes.

Benchmark tasks run locally. Remote pushes and PR steps are replaced by local
branches and a written handoff. Agents leave their primary result checked out
and write `LLIMIT_BENCHMARK_RESULT.md`; this handoff is captured even when ignored
by Git. Judges receive the primary changes and additional local-branch/worktree
patches. Configured acceptance commands check the primary checkout, not an
automatic merge of alternate branches.

Pi, Claude Code and OpenCode judge presets can inspect files in their disposable
evaluation workspace. Pi uses a local path guard with shell, editing and MCP
tools disabled; Claude uses its restricted mode, and OpenCode denies shell,
editing and external-directory access. Recent harness versions are required;
an unsupported inspection mode fails without enabling broader permissions.
Existing generated evidence-only judge commands are upgraded without changing
their provider or model. Custom commands retain their configured permissions.

Configure an acceptance test command for independently executed test evidence.
**Check on baseline** runs it in a fresh copy of committed HEAD before spending
agent quota. Each new candidate attempt gets its own check before judging.
Judges receive the recorded result; they do not execute arbitrary test commands.
A baseline check does not verify a candidate, and re-evaluating old evidence
does not recreate missing files or retroactively run a newly chosen check.

Agents use their own CLI login. Match it to the quota account you select and keep
that account idle elsewhere throughout the measurement. LLimit does not give
its credentials or private managed profiles to benchmark commands. Codex, Claude
Code and Junie presets are available in the app; custom executable arguments
support other installed agents. Model selection belongs to each command.

Pi and OpenCode also support native provider/model discovery. Choose their preset,
then **Discover models**, a provider and a model for an agent or judge. Listing
models does not submit a task. The list reflects CLI configuration and available
authentication, rather than verified model entitlement. Project settings come from
the same committed repository snapshot used by trials. Configured extensions/plugins
are optional and use the same setting during discovery and execution.

Set an account's optional price, currency and monthly/yearly billing period in
**Settings → Accounts → Subscription cost**. Benchmarks can allocate that price
across all available quota in the selected window: yearly prices are divided by
12, monthly windows of 28–31 days use the monthly equivalent, and other known
durations are prorated using a 365.2425-day average year. Automatic estimates
require matching account/report currencies and a known window duration.
Overlapping windows are never added together. A full-window cost override
(`allowanceCost` in CLI plans) takes precedence over the account price.

Task cost is the selected window's allocated cost multiplied by its measured
fraction consumed: estimated subscription value, not an extra charge or exact
money spent. Missing measurements, resets, quota increases and changes below
percentage resolution stay unavailable.
The overview shows any known cost subtotal together with the number of priced
attempts. Missing attempts are never treated as free, and attempt details explain
why an estimate is unavailable, including usage in a different selected window.
Prompts, patches and reports remain in a private local benchmark directory and
are excluded from widgets and normal quota history. Judges run after candidate
measurements, with their elapsed time reported separately.

See the [CLI benchmark guide](Packages/LLimitd/README.md#agent-benchmarks) for
configuration and offline verification commands.

## Supported providers

The same providers work on both platforms. Managed Claude Code and Codex connections,
and Claude Keychain import, are macOS-only. Linux Claude Code writes
`~/.claude/.credentials.json` directly, which LLimit reads on both platforms.

On macOS, **Settings → Add Account** automatically scans supported local tool
files and shows the logins it finds first. **Add** saves a copy in LLimit without
leaving the chooser, so you can add several accounts in succession. A matching
saved login shows **Added** and **Open**. Matching uses authentication and account
context; a shared provider, email, or plan setting alone does not mean the login
has already been added. Imported sessions may need reimporting when they expire.
Automatic scans do not read Keychain items or open permission dialogs. Choose
**Scan Again** to also check the ordinary Claude Code Keychain login.

The searchable catalog remains below detected logins for browser sign-in, manual
setup, and additional accounts. Search by product, company, plan, detected name,
or source. Provider cards show how many accounts are already added without
blocking another account. The GLM choices distinguish **China (Zhipu AI /
BigModel)** from **International (Z.ai)**. Choose a card to review setup before
creating an account. Providers without a supported local importer, including
MiMo, use their existing connection flows.

| Provider | Credential it needs | One-click import from |
| --- | --- | --- |
| **Claude** (Anthropic) | OAuth access token | Claude Code (macOS Keychain / `~/.claude/.credentials.json`), OpenCode |
| **OpenAI / ChatGPT** | ChatGPT OAuth access token (+ account id) | Codex CLI (`~/.codex/auth.json`), OpenCode |
| **GitHub Copilot** | OAuth token, or PAT + username | `~/.config/github-copilot`, `~/.copilot`, OpenCode |
| **Zhipu AI** | API key | OpenCode (`zhipuai-coding-plan`) |
| **Z.ai** | API key | OpenCode (`zai-coding-plan`) |
| **Kimi** (Moonshot AI) | API key or OAuth access token | Kimi CLI (`~/.kimi`), Kimi Code (`~/.kimi-code`), OpenCode (`kimi-for-coding`) |
| **Google Antigravity** | Refresh token + project id | Antigravity IDE / CLI (`~/.gemini`), OpenCode (`antigravity-accounts.json`) |
| **Devin** (Cognition) | Session API key | Devin CLI (`~/.local/share/devin/credentials.toml`) |
| **Meta Muse** | Meta API key | Muse Code (`~/.config/muse/auth.json`) |
| **OpenCode Go** | API key for a Go subscription | OpenCode (`opencode-go` in `auth.json`) |
| **Venice** | Web sign-in for subscription credits (macOS); API key for daily DIEM and API balances | Venice CLI (`~/.venice/config.json`), OpenCode (`venice` in `auth.json`) |
| **Cline** | API key | Cline (`~/.cline/data/settings/providers.json`, legacy `secrets.json`) |
| **Command Code** | Command Code API key | Command Code CLI (`~/.commandcode/auth.json`) |
| **JetBrains Junie** | Junie API key | `JUNIE_API_KEY`, Junie fallback file (`~/.junie/secure_credentials.json`) |
| **MiniMax M Plan** | Global (`minimax.io`) Subscription Key | OpenCode (`minimax-coding-plan` in `auth.json`) |
| **Mistral** | Shared monthly Studio, API, and Vibe Code allowance | Connect Mistral on macOS; manual Admin session on Linux |
| **Lumo** (Proton) | API dashboard session | Connect Lumo on macOS, file-backed Lumo Code login or manual session on Linux |
| **Longcat** | Remaining token allowance and pack expiry; observed baseline fallback | Connect Longcat on macOS; manual platform session on Linux |
| **Xiaomi MiMo** | Personal Token Plan console session | Connect MiMo on macOS; manual console cookies on Linux |
| **StepFun** | Global Step Plan API key or console session | Step Code (`~/.stepcode/auth.json`), Connect StepFun on macOS; manual console token on Linux |

For OpenCode Go, choose **Settings → Add Account → OpenCode Go** and enter your
OpenCode API key, or scan for a saved Go key. LLimit shows the rolling, weekly,
and monthly subscription limits and their server-provided reset times. Rings show
the rolling and monthly limits; the monthly limit uses the account's primary color.
The usage check does not generate tokens or consume model credits.

Go key import reads `opencode-go` entries in `$XDG_DATA_HOME/opencode/auth.json`
(default `~/.local/share/opencode/auth.json`), with `~/.config/opencode/auth.json`
as a compatibility fallback. If your OpenCode version stores credentials elsewhere,
add the API key manually. Imported accounts work without OpenCode running.

For Venice on macOS, choose **Connect Venice** in the account settings to
sign in. LLimit shows the dashboard's remaining subscription percentage,
including rolled-over credits, and the next refill. The widget uses that
date for its refill countdown and white pace marker. Reconnect in Settings
if the web session expires.

To also track daily DIEM and other API balances, add an API key from the same
[Venice account](https://venice.ai/settings/api) or import a saved Venice CLI
or OpenCode key. In API-key-only mode, **Subscription credit allowance (USD)**
and **Subscription refill date** supply the subscription ring and pace
marker. LLimit repeats the configured refill day and time monthly in UTC,
clamping in shorter months.

An Admin key provides the daily DIEM allocation for rings, trend lines, and menu-bar
percentages. When that allocation is unavailable, LLimit estimates a daily upper
bound from the first positive balance, each balance increase, or the first balance
in a new server reset period. Later balances show a percentage against that bound,
marked as estimated. The first reading may already be partly spent. The bound
survives restarts and is cleared when you replace the key. A reported allocation
always takes precedence.

Venice charges API usage to one eligible balance in this order: daily DIEM, earned
credits, subscription credits, then USD. Per-key spending limits still apply.
Subscription credits replenish monthly, and Pro+ and Max can carry unused credits
forward. A banked balance above the configured allowance fills the ring and
retains the full dollar amount. Venice's API-key endpoints report the combined
subscription balance, including rollover. Web sign-in supplies the cycle usage
and refill data.
Polling reads balances without making inference requests. Imported keys work
without Venice CLI or OpenCode running.
[Venice billing](https://github.com/veniceai/skills/blob/main/skills/venice-billing/SKILL.md),
[Venice subscription plans](https://venice.ai/blog/new-subscription-tiers).

For Cline, choose **Settings → Add Account → Cline** and enter an API key from
[app.cline.bot](https://app.cline.bot/dashboard) under Account → API Keys, or import
a Cline CLI/extension login. Cline bills two ways and LLimit shows both. ClinePass,
the monthly subscription, reports rolling five-hour, weekly, and monthly limits with
their reset times. Cline credits, the pay-as-you-go balance, has no reported total
or reset, so it shows as an amount. Rings use the five-hour and weekly windows and
the monthly window takes the account's primary color. Polling only reads the
account API and never makes an inference request. Imported keys work without Cline
running; because LLimit does not renew Cline sessions, an expired one needs a fresh
import or a replacement key.

For Command Code, choose **Settings → Add Account → Command Code** and enter a
key from [Studio → API Keys](https://commandcode.ai/docs/studio#api-keys), or use
**Found on this Mac** or **Auto-fill** after signing in with `cmd login`.
LLimit copies only the saved Command Code API key from `~/.commandcode/auth.json`;
imported accounts work without the CLI installed or running. Replace the key or
reimport if it is revoked; LLimit does not renew it automatically.

LLimit shows the reported 5-hour and weekly subscription limits with reset times,
plus separate monthly plan, purchased, and free credit balances. Credits represent
model usage value and are not a USD cash balance. Monthly credits remain an amount
because the API supplies no total allowance. A server-reported monthly subscription
period can supply a monthly reset; annual periods and canceled subscriptions do
not imply a monthly refill. Purchased and free balances have no inferred reset.
Polling only reads account and billing data, without generating tokens.
See the [official usage limits](https://commandcode.ai/docs/resources/usage-limits).

For Junie, choose **Settings → Add Account → Junie** and enter a key
generated at [Junie CLI](https://junie.jetbrains.com/cli), or import a detected
key. LLimit reads the JetBrains AI account balance without generating tokens.
It shows credits or USD as reported by Junie. AI Ultimate uses the personal
allowance of 35 AI credits per 30 days to show remaining percentages, quota
rings, the menu-bar graph, and trend lines. For example, 17.5 credits is 50% left.
In your Junie account settings, **30-day AI credit allowance** overrides the
default for organization accounts or other plans; enter `0` for balance only.
Other license types stay amount-only until you set an allowance.
Changing the allowance restarts that account's chart history. Auto-fill and
credential reimport preserve your configured allowance and purchase date.

The API does not report a reset date. Enable **Set a purchase date** in account
settings and enter when you bought the subscription. Resets repeat every calendar
month using the purchase date's UTC day and time; the picker shows local time.
Shorter months use their last day, then return to the original day in later months.
For example, a 31 January purchase resets on 28 February and 31 March in a
non-leap year. Leave it off if the date is unknown. With a configured schedule
and percentage allowance enabled, LLimit shows a reset countdown and pace using
the current monthly cycle's actual length once the cycle starts. Setting the
allowance to `0` still shows the balance and known reset but no percentage or pace.
No automatic balance refill occurs.

The [JetBrains plan allowance](https://www.jetbrains.com/help/ai-assistant/licensing-and-subscriptions.html)
is the percentage basis, rather than a total reported by the API. One AI credit
equals US$1, so USD balances use the same ratio. Additional purchased credits may
raise the balance above the allowance; the amount stays visible and percentages
cap at 100%. GZL licenses do not report a usable credit balance.

Import reads `JUNIE_API_KEY` and the permanent `simpleToken` in Junie's fallback
credential file under `JUNIE_HOME` (default `~/.junie`). Browser login refresh
grants and third-party provider keys are not imported. macOS Junie usually stores
its login in Keychain; generate and enter a Junie API key when the scan finds no
key. Imported accounts work without Junie installed, and a revoked or expired
key needs an explicit replacement or fresh import.

For **Lumo**, choose **Settings → Add Account → Lumo → Connect Account**.
Sign in to Proton in the separate window using an account that can see the
[Lumo API balance](https://lumo.proton.me/docs/api#api-usage), then choose
**Connect Account**. LLimit checks the balance before saving your Lumo session
cookie locally. Reconnect when the session expires. You can also import a
file-backed Lumo Code login. LLimit leaves the Lumo Code Keychain untouched.

The balance covers the API credits shared by Lumo Code and other apps using
Lumo. The [public API reference](https://developer.proton.me/lumo-api/reference)
provides no balance query for model API keys. Refreshing uses the dashboard
and sends no prompts. The ring shows an estimate relative to the first
positive balance or the most recent increase. LLimit shows the credit amount
without inferring a monthly cap or reset. Chat limits are separate.

For Longcat, choose **Settings → Add Account → Longcat → Connect Account**.
Sign in to the [international API Platform](https://longcat.ai/platform/usage)
inside LLimit, then click **Connect Account**. LLimit verifies the account and token
balance before saving its local session. Reconnect existing Longcat accounts once
to use the international site, and again when Longcat expires the session. Inference API keys do not provide this quota.
The ring uses Longcat's reported token allowance when available. Token-pack expiry
appears as expiry information; it does not imply an automatic refill or reset.
When Longcat supplies no usable allowance, the first positive balance starts at
100%. Every later increase establishes a new 100% baseline, even below an earlier
peak: 1,000 → 400 → 600 → 300 tokens displays 100% → 40% → 100% → 50%. This fallback
is marked as estimated, survives restarts, and stays separate for each account
and model scope. An initial zero without a reported allowance remains amount-only
until a positive balance is observed.

For Mistral, choose **Settings → Add Account → Mistral → Connect Account**.
Sign in to Mistral Admin, choose your organization, then click **Connect Account**.
LLimit reports the included monthly allowance shared across **Studio, API, and
Vibe Code**, with its server-reported reset. Older subscriptions that still report
separate API and Vibe Code budgets retain both metrics. This does not report
chat-message limits, prepaid PAYG balances, or spending caps. Each account uses its own temporary
browser and locally saved authentication; reconnect if Mistral expires the session.
LLimit verifies the user and organization before saving and on every refresh.

LLimit reads the Admin subscription page using its saved session. It does not
import Vibe credentials or require the CLI at runtime.

For MiniMax M Plan, choose **Settings → Add Account → MiniMax** and enter your
global (`minimax.io`) **Subscription Key** from
[M Plan](https://www.minimax.io/m-plan), or import OpenCode's
`minimax-coding-plan` API-key entry. Standard pay-as-you-go keys are separate.
LLimit reads quota without generating tokens and shows the server's interval
and weekly percentages, reset times, rings, and trend lines. Quotas and reset
dates come from MiniMax, including when you pay annually.

The response may report several buckets, such as general and video, or unlimited
windows. Explicit remaining percentages take precedence over count fields.
Weekly boosts above 100% remain visible in the metric details; progress geometry
caps at 100%. The quota response does not report a credit-pack or pay-as-you-go
balance, so those balances are not shown. Import reads only the exact global
plan entry in OpenCode's `auth.json`, honoring absolute `XDG_DATA_HOME` and the
legacy `~/.config/opencode/auth.json` path. Generic MiniMax and China entries
are excluded. Imported accounts work without OpenCode running.
See the [M Plan FAQ](https://platform.minimax.io/docs/m-plan/faq) for key and
usage-window details.

For Xiaomi MiMo, choose **Settings → Add Account → Xiaomi MiMo**, then
**Connect MiMo**. Sign in to the API Platform in LLimit's sign-in window and
choose **Connect Account**. LLimit checks your personal Token Plan before saving
its platform session cookies in your local settings. On macOS, LLimit keeps your
Xiaomi Account signed in and renews automatically in the background. If Xiaomi
requests a new sign-in, reconnect that account. Each LLimit account has its own
saved login, separate from your usual browser. Existing connections must reconnect
once to enable automatic renewal.

LLimit reads remaining percentages and reported credit counts without generating
tokens. Any bonus credits appear separately. Rings, the menu-bar graph, and trend
lines show the reported quota. The plan's expiry is shown as text. You can enable
**Set a purchase date** beside **Connect MiMo** and enter when you bought the
subscription. Plan-credit resets repeat every calendar month using the purchase
date's UTC day and time; the picker shows local time. Shorter months use their last
day, then return to the original day in later months. LLimit shows a countdown and
pace using the current monthly cycle's actual length once the cycle starts, and
keeps the setting when you reconnect. Turn it off if unknown. Bonus credits keep their
separate terms. The plan's expiry does not establish the reset schedule, and no
automatic credit refill occurs.

This supports the API Platform's personal Token Plan. Team/project quotas and
MiMo Desktop memberships are not supported. MiMo Code sign-in supplies an
inference key and account ID, which cannot replace the console session used here.
LLimit does not import MiMo CLI or OpenCode keys. Manual console cookies, including
those used on Linux, require replacement when expired; see the
[daemon guide](Packages/LLimitd/README.md).
See [Xiaomi's MiMo Code guide](https://mimo.mi.com/docs/en-US/tokenplan/integration/mimo-code)
for the distinction between inference credentials and console usage.

For StepFun on macOS, open **Settings → Add Account**. If you have signed in with Step Code,
choose **Add** beside its detected login under **Found on this Mac**.
Alternatively, choose **StepFun → Connect Account** to
sign in to the [global Step Plan console](https://platform.stepfun.ai/plan-subscribe)
inside LLimit. An existing StepFun account can import a Step Code login with
**Import Step Code login**. LLimit copies only the global personal Plan key and
optional account ID into its local settings. No Step Code CLI is required after
import, and the key is not renewed automatically; reimport or reconnect if
revoked. Generic PAYG/gateway/inference API keys and the China profile are excluded.

With **Connect StepFun**, LLimit verifies your account and quota before saving a
separate sign-in for that account. It renews automatically when possible;
reconnect if StepFun requires a new sign-in. Each account stays separate from
your usual browser. Linux supports Step Code import and manual credentials; see the
[daemon guide](Packages/LLimitd/README.md).

LLimit shows monthly subscription credits and top-up credits separately, using
server-reported percentages and bucket counts. Top-up expiry appears as text,
without creating a recurring reset. Older Step Plans show their 5-hour and weekly
limits. Reset times come from StepFun; no monthly cycle duration is invented.
For subscription credits, **Plan credit period** can explicitly set a weekly or
monthly pace period when StepFun supplies a reset but no duration. The server
reset stays authoritative. A matching purchase date anchors the monthly start;
otherwise the start is one UTC calendar month before the server reset. Weekly
periods are seven days. This does not create a quota reset or affect top-ups.
Polling makes no inference requests. Credentials stay in LLimit's local settings. LLimit
retains only its own console authentication cookies, without reading normal browser
profiles or retaining analytics cookies. Renewal follows the server's token expiry;
revoked or expired sign-ins and interactive challenges can require reconnecting.
This supports the global `platform.stepfun.ai` console and personal Step Plans;
it does not query organization quotas or pay-as-you-go balances.

When the server does not report a monthly subscription reset time, you can set
a purchase date to anchor monthly resets (**Set a purchase date** in account
settings). Local time is displayed; date-only `YYYY-MM-DD` means midnight UTC,
and ISO date-times require a timezone. The schedule only applies to monthly
subscription credits, never to top-up or 5-hour/weekly limits. A past date
shows the current month window and pace; a future date counts down until the
cycle starts. No quota refill occurs. The setting survives reimport and reconnect.

## Prompt cache hit rates

The macOS dashboard and `llimit status` show the share of **input tokens read from cache** beside each eligible account. The label identifies the reporting period and, when relevant, the workspace, organization or sample. A measured 0% means all reported input missed the cache. With no input or no usable counters, LLimit omits the percentage.

| Provider | What the rate covers |
| --- | --- |
| MiniMax M Plan | Today in the selected console group (UTC). In **Settings → Accounts → MiniMax → Cache hit rate**, choose **Connect MiniMax Console**, sign in and select the group shown on your Plan Usage page. The subscription key covers quota only. |
| Z.ai and Zhipu | Coding-plan input today and over the last seven days, using the saved plan key. |
| Lumo | Personal API input today and over the last seven UTC days. Excludes chat and other team members. |
| Xiaomi MiMo and Longcat | Today and the last seven days from the connected console. MiMo uses personal Token Plan usage. Longcat includes free packs, paid packs and pay-as-you-go. |
| GitHub Copilot | Today's personal AI-credit billing report, using a billing-authorized PAT and username. GitHub supplies the text-token breakdown from December 1, 2026. |
| OpenCode Go | Today and the last seven days for the workspace, including other providers used in that workspace. Requires usage export access. |
| Venice | Seven days of token-billed LLM usage with complete billing breakdowns. Requires access to billing analytics. |
| Cline | Token-weighted sample of reporting calls among the latest 100 personal usage records, within seven days. |
| StepFun | Routed-model traffic in the previous completed UTC hour, with a personal Step Plan console login and available model details. |
| Claude, OpenAI and Mistral | Seven completed UTC days from a separately authorized Claude organization, OpenAI API organization or Vibe Enterprise organization. Add the reporting key under the account’s **Cache hit rate → Analytics connection**. |

The [provider source notes](docs/account-cache-sources.md) document billing categories and coverage limits.

To inspect a harness recording, choose **Settings → General → Harness cache hit rate → Inspect usage file…**, or run `llimit cache path/to/usage.json`. This reads an OpenAI-compatible Chat Completions or Responses result, Anthropic Messages response, Gemini response, Claude Code result JSON, or Codex exec JSONL export on demand. A resumed Codex thread includes earlier turns in its reported totals. The file reading is shown on demand and kept out of account history. Compare like workloads and reporting windows when investigating a change in the rate.

## How accounts work

- **Settings → Accounts** (macOS) / **`llimit accounts …`** (Linux) is where you
  add/rename/enable/remove accounts and enter credentials. Add the same provider
  multiple times for multiple subscriptions.
- Drag account rows in the macOS Settings sidebar to reorder them, or use their
  **Move Up** and **Move Down** context-menu commands. The menu-bar bars follow
  that order and use each account's primary color. Automatic widget assignments
  and account color variants stay stable when you reorder the rows.
- While Settings is open, LLimit appears in the Dock and Cmd-Tab so you can return
  after browser sign-in. Closing Settings restores its menu-bar-only behavior.
- **Detected on this machine** lists logins LLimit found locally; import creates a
  pre-filled account. This is just a shortcut — imported accounts are copied into
  LLimit and stored locally; the source tool can be removed.
- **Connect Claude** on macOS opens an embedded terminal for that account.
  Complete Claude Code's sign-in flow, then repeat for another account. Each login
  has a private profile, so your usual CLI login stays unchanged. Keep Claude Code
  installed for these managed connections: it handles login and token renewal.
- **Connect OpenAI** on macOS opens ChatGPT sign-in in your browser. Choose the
  account you want to track, then repeat for another subscription. Each account
  uses its own private Codex profile, separate from your usual Codex login. Keep
  Codex installed: it owns the credentials, renews them, and provides usage to
  LLimit through its app-server interface. Existing imported accounts stay separate
  until you explicitly connect them.
- Imported or manually entered Claude tokens are not replaced with whichever
  account is currently signed in to the CLI. If one expires, reconnect that account
  or explicitly import its updated credentials.
- Credentials are stored in LLimit's own settings file (mode `600`;
  `~/Library/Application Support/LLimit/` on macOS, `$XDG_CONFIG_HOME/LLimit/` on
  Linux) and are **redacted before anything is shared** with the widgets or the
  status-bar JSON — those only ever see usage numbers.
- Managed Claude profiles live under `~/Library/Application Support/LLimit/ClaudeProfiles/`
  with private directory permissions. Their refresh tokens remain in Claude Code's
  profile-specific Keychain or credential file. LLimit stores an access-token cache
  and account identity, and never stores Claude refresh tokens in its settings.
  Removing an account always removes its cached token from LLimit's settings.
  If renewal or cleanup is uncertain, LLimit keeps the local Claude login and
  reports that cleanup is pending. Reconnecting can also retain the previous login.
  Private records in `ClaudeProfiles/RetainedProfiles/` identify these namespaces;
  they are not imported, polled, or automatically deleted. Cleanup must first
  establish that no account references the profile and no process is using it.
- Managed Codex profiles use a separate `CODEX_HOME` under
  `~/Library/Application Support/LLimit/CodexProfiles/`. Codex stores credentials
  within each private profile. LLimit stores the profile reference and verified
  account identity, without copying Codex tokens into its settings or the widget
  store. Managed accounts are excluded from global credential imports and token
  renewal by LLimit. Exclusive operation records prevent two processes from
  opening the same profile. If LLimit exits during an operation whose outcome
  cannot be verified, reconnect the account to create a new login. Removing or
  reconnecting an account can retain an uncertain old profile, with a cleanup
  notice; these profiles are not automatically deleted or imported.
- Each account can have its own widget styling on macOS; on Linux the bar module
  shows every enabled account.
- The trend chart plots every enabled account. To declutter it, turn accounts
  off under **Trend Widget** in Settings; their tiles and dashboard rows remain.
- In an account's settings, **Primary color** sets the color of its longest limit
  in the ring and matching chart line. You can change it without enabling the
  background styling override, or choose **Reset to automatic** to restore the
  default window color. Other limits keep their existing colors.
- Bars and provider rings mark even spending with a white tick. **Over pace**
  means faster consumption; **under pace** means slower. Pace uses the last
  reading and a reported, configured, or documented refill cycle, and disappears
  after reset. Documented cycles include Z.ai/Zhipu's 5-hour and weekly token
  limits, Venice's daily DIEM, Devin's daily/weekly limits, Muse's weekly limit,
  and OpenCode Go's weekly/monthly limits. Mistral and Copilot use the actual
  UTC calendar month, including February and leap years. Unknown cycle lengths
  and ambiguous short-month subscription anniversaries have no tick.

## Requirements

**macOS**

- macOS 14+
- Xcode 16+ (only to build; releases run with no Xcode GUI)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- Claude Code installed for the optional managed Claude connection
- Codex CLI 0.144.4 or later installed for the optional managed OpenAI connection

**Linux**

- Fedora or openSUSE (`.rpm`) or Debian/Ubuntu (`.deb`) on x86-64 or ARM64
- `systemd --user` for the daemon units and a bar that can run a command on an interval
- Swift 6.2+ (only to build from source)

## Build & run (macOS)

```bash
brew install xcodegen      # if needed
xcodegen generate          # or: ./scripts/bootstrap.sh
open LLimit.xcodeproj
```

1. Select your Apple Developer **signing team** for both targets (`LLimit` and
   `LLimitWidgetExtension`). The App Group is `$(TeamIdentifierPrefix)group.ch.lkmc.llimit`.
2. Run the `LLimit` target — it lives in the menu bar (no Dock icon).
3. Add an account (manually, via **Import**, **Connect Claude**, or **Connect OpenAI**),
   then **Refresh Now**.
4. Add the widget from the desktop / Notification Center gallery.

Connected Claude accounts read their login through `/usr/bin/security`, as Claude
Code does, so renewals do not ask for your keychain password. Importing the
ordinary Claude Code login may ask macOS for access.
Opening Settings does not scan credentials. Use **Scan** or Claude **Auto-fill**
to request an import; other providers' **Auto-fill** does not request Claude
Keychain access. Managed Claude accounts reuse their verified cached token until
it approaches expiry, unless a renewal is pending or authentication requires a
fresh profile check.
Explicit Claude renewals suppress the CLI's automatic startup authentication so
that startup renewal cannot race with the explicit exchange. Claude Code still performs
the exchange and stores the replacement in that account's private profile.
An account blocked by an earlier incomplete renewal must be reconnected once;
the update cannot safely reuse its possibly consumed refresh token.

## Build & run (Linux)

```bash
swift build --package-path Packages/LLimitd          # produces .build/debug/llimit
Packages/LLimitd/systemd/install.sh                  # binary + daemon unit into ~/.local
```

For the fully static release build and RPM and Debian packaging, see
[`Packages/LLimitd/README.md`](Packages/LLimitd/README.md#install-a-linux-package).

## Build & release from the command line (no Xcode GUI)

```bash
./scripts/build.sh                # build LLimit.app (dev-signed so the widget works) + reveal in Finder
./scripts/build.sh --dmg --zip    # also package dist/LLimit-<version>.{dmg,zip}
./scripts/release.sh 0.3.0        # bump version, tag, push -> GitHub Actions publishes the release
```

See [`RELEASING.md`](RELEASING.md) for Developer ID signing + notarization and the
GitHub Actions setup. Pushing a `v*` tag builds and attaches the macOS
`.zip`/`.dmg` **and** the Linux `.rpm` and `.deb` packages to a GitHub Release automatically.

## Why the app isn't sandboxed

The optional import feature reads credential files in your home directory and the
Claude Keychain item, which the App Sandbox blocks (or forces a "grant access" prompt
per file). LLimit is distributed directly rather than through the Mac App Store, so
the host app runs unsandboxed while the **widget extension stays sandboxed** and only
ever reads the shared App Group container. (No equivalent concern on Linux: there is
no sandbox, and the daemon reads the same XDG paths the AI tools use.) See
[`AGENTS.md`](AGENTS.md) for details.

## How it works

**macOS**

1. You configure accounts in LLimit (`QuotaCore.ProviderAccount`). `CredentialDiscovery`
   powers the optional import shortcut.
2. `QuotaCoordinator` fetches usage from each enabled account's provider API in parallel.
3. The result is written as a `QuotaSnapshot` JSON file into the App Group container
   (credentials are never included).
4. `WidgetCenter.reloadTimelines` nudges the widgets, which read the snapshot and render.

**Linux**

1. Same `QuotaCoordinator` + snapshot, driven by the `llimit` daemon (`llimit daemon`
   under `systemd --user`, or a timer) into `$XDG_DATA_HOME/LLimit/`.
2. Bars and scripts read it via `llimit status --json` — the credential-free contract
   the example waybar/polybar/eww modules consume.

The pure-Swift core (`Packages/QuotaCore`) and the Linux daemon (`Packages/LLimitd`)
are covered by unit tests that also run on Linux CI:

```bash
swift test --package-path Packages/QuotaCore
swift test --package-path Packages/LLimitd
```

The local HTTP integration fixtures in the tests require Python 3.

The Ubuntu port's design and phased plan: [`UBUNTU_PORT.md`](UBUNTU_PORT.md).

## License

LLimit's own code is released under the [Unlicense](LICENSE). The builds
bundle third-party code that keeps its own licenses: the macOS app includes
SwiftTerm (MIT) and its Unicode data tables (Unicode License V3); the Linux
`llimit` binary is built with Swift's static Linux SDK, which links in curl,
BoringSSL, ICU, musl, musl-fts and zlib, plus the Swift runtime under its
Runtime Library Exception. Their notices ship inside each artifact:

- macOS: `LLimit.app/Contents/Resources/Third-Party-Notices.txt`
- Linux `.rpm` and `.deb`: `/usr/share/doc/llimit/copyright` and
  `/usr/share/doc/llimit/Third-Party-Notices.txt`
