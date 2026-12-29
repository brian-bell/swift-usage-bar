# AGENTS.md

Context for AI coding agents. `CLAUDE.md` is a symlink to this file.

Details live at their source, not here: endpoint/credential contracts and the
evidence behind them in `docs/endpoints.md`, mechanism rationale in doc
comments at the implementing types, behavior in the tests. When this file and
the code disagree, the code and its tests win.

## What this is

**AIUsageBar**: a native macOS menu bar app (SwiftUI `MenuBarExtra`, macOS
14+) showing **percent remaining** for Claude, Codex, OpenCode Go, MiniMax,
Cursor, and Gemini, plus remaining-balance providers for the **OpenCode workspace
credit balance** (`Oc $47`), **Kimi Open Platform** (`Km $12`,
`api.moonshot.ai` only), **xAI API prepaid credits** (`Xa $10`,
`management-api.x.ai` only), and **Cloudflare AI Gateway credits** (`Cf $12`,
`api.cloudflare.com` only). Balance providers are hidden by default;
OpenCode Credits toggles independently of OpenCode Go. Cursor is hidden by
default. When enabled, it shows one weekly or monthly allowance from Grok
Build and always offers Open usage dashboard. AIUsageBar does not read
Cursor’s sign-in in either refresh mode. Providers borrow
existing local state read-only (Keychain, Chrome cookies, OpenCode's
`auth.json`, a statusline cache file) except the xAI management key and
Cloudflare API token, which the user pastes in Settings and which are stored
in separate AIUsageBar-owned Keychain items (never CLI credentials). Providers
degrade to a greyed "stale" state instead of erroring. Per-provider retrieval
order and fallbacks: `ProviderID.dataSourceChain` in
`Sources/UsageCore/ProviderDataSource.swift` and `docs/endpoints.md`.
Credits stay out of tone and threshold notifications (a dollar balance has
no percent window); both OpenCode providers share the one workspace-ID
setting. Claude's menu-bar value is `5h/weekly` plus a third slot for the
model-scoped weekly window (`Cl 62/81/56`) whenever the payload carries
one — omitted rather than dashed when it doesn't, matching the dropdown,
which maps its Fable row from the same optional. Codex uses the same
`5h/weekly` pair when the payload carries a five-hour window, and weekly
alone when it does not. Fable is display-only and stays out of tone and
threshold notifications. The inactive Cursor summary and Grok Bot mappings are retained in UsageCore
with their sanitized fixtures. Gemini is hidden by default (`Gm`). It shows
only reported Antigravity Gemini windows; a separate model's weekly limit is
display-only.

## Build, test, run

No Makefile or CI; SwiftPM + shell scripts are the whole build system. Swift 6
strict concurrency must stay clean.

| Command | Purpose |
|---|---|
| `swift build` | Debug build |
| `scripts/run-swift-tests` | Build **and execute** every suite. Use this, not bare `swift test`: a CommandLineTools-only toolchain compiles the suites but silently skips execution, and the hosted UI suite must run in its own process — the script handles both |
| `scripts/bundle.sh` | Release build → `AIUsageBar.app` → codesign → verify (`--verify` checks an existing bundle) |
| `Tests/Scripts/*-test.sh` | Shell tests for the corresponding `scripts/` entries |
| `scripts/setup-statusline` | Wire the statusline cache wrapper into Claude Code settings |
| `scripts/make-signing-cert` | Local signing identity for machines without an Apple Development one |

Signing: when rebuilding the installed app, run plain `scripts/bundle.sh` and
confirm `codesign -dvvv` shows a `TeamIdentifier` and no `Signature=adhoc`.
Identity selection and its keychain-prompt consequences are documented in
`scripts/bundle.sh` and `scripts/make-signing-cert`.

## Layout

- `Sources/UsageCore/` — all logic: domain models, providers, parsers, poller,
  notifier, formatters, view models, settings store. UI-free; every seam is a
  protocol with injectable fakes.
- `Sources/AIUsageBarApp/` — thin SwiftUI shell + system adapters. Views
  contain no logic; they render state and call intents on the shell model.
- `Tests/UsageCoreTests/`, `Tests/AIUsageBarAppTests/` — Swift Testing
  (`@Test`/`#expect`, not XCTest).
- `Tests/Fixtures/` — sanitized captured payloads backing the parsers.
- `scripts/`, `Tests/Scripts/` — shell scripts and their tests.

UI tests are reads-only accessibility checks of hosted roots and must use the
fake shell-model wiring from `Tests/AIUsageBarAppTests/Support/`, never
`UsageBarShellModel.live()`. See `docs/ui-test-harness.md`.

## Hard rules

- **Read-only data access is a product constraint**: no credential writes,
  OAuth/key refresh, or anything that could mutate CLI state (see
  `docs/PLAN.md` non-goals). Sole approved exceptions: invoking OpenAI's signed
  Codex desktop `app-server` for `initialize` / `initialized` /
  `account/rateLimits/read` — no other RPC; running Google's signed
  Antigravity CLI for `agy usage --json` — no other command (the app checks
  the CLI version separately); running `~/.local/bin/grok` only when signed
  by X.AI Corporation (team `5Y6N3AJ54S`) and at version 2.0.31 or later,
  using only `--version` and `usage --json`. Grok Build may maintain its own
  sign-in and write its own support files; AIUsageBar never opens its auth file,
  IDE database, browser cookies, or Keychain for Cursor. The command disables
  auto-updates and browser opening, and is not a credential-refresh command.
  The other approved exception is storing the xAI **management**
  key and the Cloudflare API token the user pastes in Settings into
  AIUsageBar-owned Keychain items.
  Inference keys, OpenCode `xai` entries, and SuperGrok OAuth are not written
  or refreshed.
- Background polls must never present a prompt; only a manual Refresh-now may
  (`CredentialAccessMode` threads this from poller to credential readers).
- **TDD** with Swift Testing; every `UsageCore` behavior has a test.
- Parser and credential-source changes must be backed by a sanitized fixture
  in `Tests/Fixtures/` captured from a real payload. No speculative fallbacks,
  alias keys, extra hosts or regions, or browsers beyond Chrome without a new
  product decision (rejected alternatives are recorded in `docs/endpoints.md`).
  OpenCode credits: any change to the credits parser, formatter, or row
  layout must be backed by a sanitized observed fixture (the credit values
  are scrubbed to obviously-synthetic sentinels — see
  `Tests/Fixtures/opencode-go-usage-billing.html`). Kimi Open Platform:
  any change to the balance parser must be backed by
  `Tests/Fixtures/kimi-open-platform-balance.json` (synthetic
  `available_balance` only; voucher/cash stay in the fixture and are not
  decoded). xAI prepaid: any change to the prepaid parser must be backed by
  `Tests/Fixtures/xai-prepaid-balance.json` (synthetic inverted-cent
  `total.val`; `changes[]` stays in the fixture and is not decoded).
  Cloudflare AI Gateway: balance parser changes must use
  `Tests/Fixtures/cloudflare-ai-gateway-credit-balance.json` (Cloudflare’s
  documented `1250.5` cents; only `success` and `result.balance` are decoded).
  Never surface payment metadata (customer id, payment method, subscription,
  voucher/cash split, …); `CreditBalance` is numeric-only by construction,
  and that is the privacy guarantee.
- Never commit real credentials or unsanitized captures.
- Feature branches only; never commit or push directly to `main`.
