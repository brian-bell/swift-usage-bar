# AIUsageBar

A native macOS menu bar app that shows how much of your **Claude**, **ChatGPT/Codex**, **OpenCode Go**, or **Google Gemini** subscription rate limits you have left — always visible, at a glance.

The menu bar shows percent **remaining** (fuel-gauge semantics) in at most two rows, e.g. `Cl 62/81/56  Cx 88/56` over `Go 88/74/92`. Claude is 5-hour/weekly plus a third slot for the model-scoped weekly window (Fable) when the usage API reports one; unlike Go's optional monthly window, that slot is omitted rather than dashed when absent, so Claude reads `Cl 62/81` on the statusline-cache fallback. Codex is the same 5-hour/weekly pair when the payload carries a five-hour window, and the weekly number alone when it does not (`Cx 90`). OpenCode Go uses 5-hour/weekly/monthly order and `--` for an unavailable optional window. The dropdown adds progress bars, exact percentages, reset countdowns, and a Refresh-now button with last-updated time. Settings live in the standard macOS Settings window (⌘,).

Access is strictly **read-only** of CLI/browser/IDE state: the app borrows credentials your tools already maintain. AIUsageBar does not write those items or refresh OAuth tokens itself. Signed helpers may maintain their own sign-ins. The app degrades to a greyed "stale" display when data is unavailable. The optional xAI and Cloudflare providers store only the xAI **management** key and Cloudflare API token you paste in Settings, in separate AIUsageBar-owned Keychain items.

## Features

- Claude 5-hour + weekly (plus the model-scoped Fable weekly window when reported), Codex 5-hour + weekly when the five-hour window is reported (weekly alone otherwise), and optional OpenCode Go 5-hour + weekly + monthly usage; stale values are marked with `~` and missing windows with `--`
- **Settings → General → Show Gemini API billing link** adds **Open Gemini API billing** to the dropdown after you click **OK**. Off by default and independent of Antigravity, it opens [Google AI Studio Billing](https://aistudio.google.com/billing) in your default browser. AIUsageBar does not read or display your balance.
- Optional Gemini (`Gm`) shows Antigravity’s Gemini allowance only: 5-hour and weekly when reported, plus a separate model’s weekly number when available. An automatic Gemini check waits at least five minutes after the previous check; **Refresh now** bypasses that wait.
- Dropdown with per-window progress bars and reset countdowns ("resets in 2h 14m", or weekday + time when more than a day out)
- Polls every 2 minutes (configurable: 1/2/5/10 min), plus on Mac wake and on manual refresh
- Notification when a window drops below a threshold (default 20%, configurable) — fired once per window per reset cycle
- Settings keeps **OK** and **Cancel** visible beneath the scrollable tab content. Per-provider show/hide toggles, launch-at-login, and other changes are staged until **OK**; OpenCode Go, OpenCode Credits, MiniMax, Grok, Kimi, xAI, Cloudflare, and Gemini are off by default
- Optional Grok (`Gr`): turn it on in Settings → Providers to see the percent left and reset time for your weekly or monthly plan allowance. **Open usage dashboard** stays available even if the reading fails. Background reads are at least five minutes apart; **Refresh now** bypasses that wait. Pay-as-you-go spend is not shown.
- Menu-bar-only app (`LSUIElement`): no Dock icon

## How it gets the data

| Provider | Source |
|---|---|
| Claude | Reads Claude Code's Keychain credential (read-only, falling back to `~/.claude/.credentials.json` on Claude Code versions that store the credential there) and calls `GET https://api.anthropic.com/api/oauth/usage`, falling back to the statusline JSON cached locally by `scripts/claude-statusline-cache` when the API path is unavailable |
| Codex | Codex CLI's Keychain credential (read-only) → `GET https://chatgpt.com/backend-api/wham/usage` |
| OpenCode Go | Reads only Chrome's `auth` or `__Host-auth` cookie for `opencode.ai`, discovers the qualifying workspace (or uses the optional Settings override), then reads `https://opencode.ai/workspace/<workspace-id>/go` |
| Kimi | Reads the OpenCode `auth.json` `moonshotai` key (read-only) → `GET https://api.moonshot.ai/v1/users/me/balance` (remaining USD balance; hidden by default) |
| xAI | Settings team ID + management key (Keychain) → `GET https://management-api.x.ai/v1/billing/teams/{team_id}/prepaid/balance` (prepaid USD remaining; hidden by default). Not the Grok plan allowance and not SuperGrok. |
| Cloudflare | Settings account ID + API token (Keychain) → `GET https://api.cloudflare.com/client/v4/accounts/{account_id}/ai-gateway/billing/credit-balance` (AI Gateway credits remaining in USD; hidden by default). |
| Grok | X.AI-signed Grok Build CLI (`~/.local/bin/grok`, 2.0.31 or later) → `grok usage --json`, using Grok Build’s own sign-in. AIUsageBar does not open the sign-in file, browser cookies, or Keychain for Grok. |
| Gemini | Google-signed Antigravity CLI (`~/.local/bin/agy`, 1.5.22 or later) → `agy usage --json`, using Antigravity’s own sign-in. Enable Gemini in Settings → Providers. |

Background polls read the Keychain in a prompt-proof mode: if macOS would need to ask for permission, the read fails silently, so a Keychain dialog can only appear from a manual **Refresh now**. The app never refreshes OAuth tokens or imported browser cookies. Claude can fall back to its statusline cache; other unavailable providers degrade to a greyed stale display while preserving their last-known usage.

See `docs/endpoints.md` for the discovered contracts and evidence.

## Requirements

- macOS 14+
- Swift 6 toolchain to build (developed with CommandLineTools-only Swift 6.3)
- [Claude Code](https://claude.com/claude-code) logged in, with the statusline cache wrapper below configured for automatic Claude updates (manual refreshes work without it)
- [Codex CLI](https://github.com/openai/codex) logged in via ChatGPT, for Codex numbers
- Google Chrome signed in to `opencode.ai`, for optional OpenCode Go numbers

## Install

```sh
git clone https://github.com/brian-bell/swift-usage-bar.git
cd swift-usage-bar
./scripts/bundle.sh          # builds, signs (ad-hoc by default), and verifies ./AIUsageBar.app
open AIUsageBar.app
```

To avoid repeated Keychain prompts after every rebuild (see below), sign with a stable
identity instead of ad-hoc:

```sh
CODESIGN_IDENTITY="AIUsageBar Signing" ./scripts/bundle.sh
```

Enable "Launch at login" from the dropdown settings if you want it to persist across restarts (macOS may ask you to approve it in System Settings › Login Items).

On the first manual refresh macOS may ask whether AIUsageBar can read the `Claude Code-credentials`, `Codex Auth`, and (when OpenCode Go is enabled) `Chrome Safe Storage` Keychain items — click **Always Allow**. If you only click Allow, the prompt can return on a later manual refresh; if you deny, the Claude row falls back to the statusline cache and the other affected provider becomes stale. Background polls fail silently instead of prompting.

An ad-hoc signature pins the Keychain grant to the exact binary hash, so **every rebuild re-triggers the prompt**. To make the grant survive rebuilds, sign with a stable code-signing certificate:

1. Create a self-signed cert once in **Keychain Access › Certificate Assistant › Create a Certificate…** — Identity Type *Self-Signed Root*, Certificate Type *Code Signing* (e.g. named `AIUsageBar Signing`). It does not need to be trusted for Gatekeeper; `codesign` only needs its private key.
2. Build with `CODESIGN_IDENTITY="AIUsageBar Signing" ./scripts/bundle.sh`. The signature's designated requirement is then pinned to the certificate rather than the binary hash, so it stays constant across rebuilds.
3. Click **Always Allow** once for each item — the grant now persists until the certificate changes.

### Cloudflare AI Gateway credits

In **Settings › Providers**, turn on **Cloudflare** and expand its row. Enter the
32-character hexadecimal Cloudflare account ID and paste an account-wide API token
with **AI Gateway Metadata Read**. If Cloudflare does not offer that permission,
use **AI Gateway Read**, which grants broader read access. A token restricted to
one gateway cannot read the account balance. Click **OK**, then **Refresh now**.

The menu bar shows whole dollars (`Cf $12`), rounded down. The dropdown shows
**AI Gateway credits** with cents, including negative balances. The app never
reads a percentage from this balance, sends no low-usage warnings for it, and
does not show payment details or change billing settings.

### Claude statusline cache setup

Between manual refreshes, Claude usage comes from a local cache written by your Claude Code statusline — without it, the Claude row only updates when you click **Refresh now** (which fetches live from the OAuth usage API, using the cache as its fallback). Run the installer to wire it up:

```sh
scripts/setup-statusline
```

It rewrites `statusLine.command` in `~/.claude/settings.json` (respecting `CLAUDE_CONFIG_DIR`) to run `scripts/claude-statusline-cache`, which tees the statusline JSON to `${XDG_CACHE_HOME:-~/.cache}/ai-usage-bar/claude-status.json` before rendering. With several Claude Code sessions open at once, the wrapper keeps whichever session's rate-limit data is freshest — idle sessions re-rendering stale numbers can't overwrite it. Your existing statusline keeps rendering exactly as before: the previous command is preserved in a passthrough shim at `~/.claude/ai-usage-bar/statusline-passthrough.sh` that the wrapper forwards to (if none was configured, the statusline stays blank). The original `settings.json` is backed up to `settings.json.ai-usage-bar-backup` on first run, and rerunning the script is a no-op. To undo, restore the backup or set `statusLine.command` back to the shim's contents.

If you'd rather configure it by hand: set `statusLine.command` to `scripts/claude-statusline-cache` (override the forwarded binary with `CCSTATUSLINE_BIN`, the cache path with `AI_USAGE_BAR_CLAUDE_STATUS_JSON`). Until the cache exists, the Claude row shows a stale hint.

## Develop

```sh
swift build                        # debug build (clean under Swift 6 strict concurrency)
swift test --enable-swift-testing  # build the Swift Testing suites
scripts/run-swift-tests            # full local harness
scripts/bundle.sh --verify         # verify an existing AIUsageBar.app
```

Note: on a CommandLineTools-only install, `swift test` builds but does not execute the suites (no XCTest runner ships with CLT); executing them requires full Xcode. `scripts/run-swift-tests` adds linkage and smoke checks to compensate.

All logic lives in the `UsageCore` library target and is unit-tested with Swift Testing; `AIUsageBarApp` is a thin SwiftUI shell. See `AGENTS.md` for the architecture tour and `docs/PLAN.md` for the original phased plan.

## License

MIT — see [LICENSE](LICENSE).
