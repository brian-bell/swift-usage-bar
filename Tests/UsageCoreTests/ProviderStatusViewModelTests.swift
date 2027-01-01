import Foundation
import Testing
import UsageCore

// 2026-01-01 12:00 UTC
private let statusNow = Date(timeIntervalSince1970: 1_767_268_800)

private let statusUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: 88, resetsAt: statusNow.addingTimeInterval(3_600)),
    weekly: UsageWindow(percentRemaining: 74, resetsAt: statusNow.addingTimeInterval(86_400))
)

// MARK: - Source display names

@Test
func providerDataSourceExposesStatusLineDisplayNames() {
    #expect(ProviderDataSource.claudeWebSession.displayName == "claude.ai web session")
    #expect(ProviderDataSource.claudeOAuthAPI.displayName == "OAuth usage API")
    #expect(ProviderDataSource.claudeStatuslineCache.displayName == "Statusline cache")
    #expect(ProviderDataSource.codexAPI.displayName == "ChatGPT API (local Codex credential)")
    #expect(ProviderDataSource.codexAppServer.displayName == "Codex desktop app")
    #expect(ProviderDataSource.openCodeGoChromeCookie.displayName == "Chrome cookie")
}

@Test
func providerDataSourceExposesChainStepNamesForTheChainUI() {
    // Consumed by the per-step chain UI (slice #32); only `displayName` is
    // rendered by the one-line status in this slice.
    #expect(ProviderDataSource.claudeWebSession.chainStepName == "claude.ai web session")
    #expect(ProviderDataSource.claudeOAuthAPI.chainStepName == "OAuth usage API")
    #expect(ProviderDataSource.claudeStatuslineCache.chainStepName == "Statusline cache")
    #expect(ProviderDataSource.codexAPI.chainStepName == "ChatGPT API \u{00B7} Local Codex credential")
    #expect(ProviderDataSource.codexAppServer.chainStepName == "Codex app-server \u{00B7} Desktop sign-in")
    #expect(ProviderDataSource.openCodeGoChromeCookie.chainStepName == "Chrome cookie \u{00B7} opencode.ai")
}

@Test
func providerDataSourceKnowsItsOwningProvider() {
    #expect(ProviderDataSource.claudeWebSession.provider == .claude)
    #expect(ProviderDataSource.claudeOAuthAPI.provider == .claude)
    #expect(ProviderDataSource.claudeStatuslineCache.provider == .claude)
    #expect(ProviderDataSource.codexAPI.provider == .codex)
    #expect(ProviderDataSource.codexAppServer.provider == .codex)
    #expect(ProviderDataSource.openCodeGoChromeCookie.provider == .openCodeGo)
}

// MARK: - Status line rendering

@Test
func providerStatusRendersLiveClaudeWebSessionLine() throws {
    let model = ProviderStatusViewModel(
        states: [.claude: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.claude: .claudeWebSession],
        lastUpdatedAt: [.claude: statusNow.addingTimeInterval(-120)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .claude })
    #expect(row.indicator == .live)
    #expect(row.stateLabel == "Live")
    #expect(row.methodLabel == "claude.ai web session")
    #expect(row.ageLabel == "updated 2 min ago")
    #expect(row.text == "Live \u{00B7} claude.ai web session \u{00B7} updated 2 min ago")
}

@Test
func providerStatusRendersLiveCodexLine() throws {
    let model = ProviderStatusViewModel(
        states: [.codex: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.codex: .codexAPI],
        lastUpdatedAt: [.codex: statusNow.addingTimeInterval(-120)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .codex })
    #expect(row.text == "Live \u{00B7} ChatGPT API (local Codex credential) \u{00B7} updated 2 min ago")
}

@Test
func providerStatusRendersStaleOpenCodeSessionExpiryWithAmberDot() throws {
    let model = ProviderStatusViewModel(
        states: [.openCodeGo: .stale(last: statusUsage, reason: .sessionExpired)],
        dataSources: [.openCodeGo: .openCodeGoChromeCookie],
        lastUpdatedAt: [.openCodeGo: statusNow.addingTimeInterval(-3_600)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .openCodeGo })
    #expect(row.indicator == .stale)
    #expect(row.stateLabel == "Stale")
    #expect(row.methodLabel == "Chrome session expired")
    #expect(row.ageLabel == "last data 1 h ago")
    #expect(row.text == "Stale \u{00B7} Chrome session expired \u{00B7} last data 1 h ago")
}

@Test
func providerStatusUsesNeutralOpenCodeUnavailableGuidance() throws {
    let model = ProviderStatusViewModel(
        states: [.openCodeGo: .stale(last: nil, reason: .credentialUnavailable)],
        chains: [.openCodeGo: [
            ProviderDataSourceStep(.openCodeGoChromeCookie, .failed(.credentialUnavailable)),
        ]],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .openCodeGo })
    #expect(row.methodLabel == "OpenCode usage unavailable")
    #expect(row.chain.steps.map(\.stateText) == ["Usage unavailable"])
    #expect(
        row.chain.recoveryCallout
            == "Showing last-known data. Check your opencode.ai sign-in and workspace access "
                + "in Chrome, then choose Refresh Now from the menu bar."
    )
}

@Test
func providerStatusShowsMiniMaxRecoveryCalloutAndChainCaption() throws {
    // MiniMax's reachable-from-the-view-model strings: the disclosure caption
    // explains the source, the recovery callout names the next concrete step,
    // and the per-step failure phrase routes `.minimaxTokenPlanAPI` to
    // "No credential found" via the same catch-all as the other HTTPS API
    // sources. Slice 1 ships these strings even though no provider produces
    // the stale state yet — pin the copy so it can't drift before Slice 3.
    let model = ProviderStatusViewModel(
        states: [.miniMax: .stale(last: nil, reason: .credentialUnavailable)],
        chains: [.miniMax: [
            ProviderDataSourceStep(.minimaxTokenPlanAPI, .failed(.credentialUnavailable)),
        ]],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .miniMax })
    #expect(row.methodLabel == "No MiniMax key found")
    #expect(row.chain.caption == """
        Reads only the OpenCode auth.json key for the MiniMax provider. All access is \
        read-only.
        """)
    #expect(row.chain.steps.map(\.stateText) == ["No credential found"])
    #expect(
        row.chain.recoveryCallout
            == "Showing last-known data. No MiniMax key found. Sign in to the MiniMax provider in "
                + "OpenCode (run: opencode auth login) \u{2014} AIUsageBar borrows that key "
                + "read-only \u{2014} then choose Refresh Now from the menu bar."
    )
}

@Test
func providerStatusShowsMiniMaxLiveChain() throws {
    // Fresh MiniMax populates the one-line status with the source the
    // provider actually used (`.minimaxTokenPlanAPI` → "MiniMax token plan
    // API"), the disclosure below it shows a single Used step with a green
    // dot and no recovery callout, and the OpenCode-key caption explains the
    // source. The chain is a single step because MiniMax's
    // `dataSourceChain` is `[.minimaxTokenPlanAPI]`.
    let model = ProviderStatusViewModel(
        states: [.miniMax: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.miniMax: .minimaxTokenPlanAPI],
        chains: [.miniMax: [
            ProviderDataSourceStep(.minimaxTokenPlanAPI, .used),
        ]],
        lastUpdatedAt: [.miniMax: statusNow.addingTimeInterval(-120)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .miniMax })
    #expect(row.indicator == .live)
    #expect(row.stateLabel == "Live")
    #expect(row.methodLabel == "MiniMax token plan API")
    #expect(row.ageLabel == "updated 2 min ago")
    #expect(row.text == "Live \u{00B7} MiniMax token plan API \u{00B7} updated 2 min ago")
    #expect(row.chain.steps.map(\.stateText) == ["Used 2 min ago"])
    #expect(row.chain.steps.map(\.indicator) == [.live])
    #expect(row.chain.recoveryCallout == nil)
    #expect(row.chain.caption == """
        Reads only the OpenCode auth.json key for the MiniMax provider. All access is \
        read-only.
        """)
}

@Test
func providerStatusShowsMiniMaxTokenExpiredRecoveryCallout() throws {
    // `.tokenExpired` (the body-shaped `base_resp.status_code == 1004`)
    // surfaces a "MiniMax key rejected" method, a "Key rejected" chain-step
    // phrase (the failure is not a generic Token expired), and the
    // MiniMax-specific recovery callout that names the next concrete step.
    let model = ProviderStatusViewModel(
        states: [.miniMax: .stale(last: statusUsage, reason: .tokenExpired)],
        chains: [.miniMax: [
            ProviderDataSourceStep(.minimaxTokenPlanAPI, .failed(.tokenExpired)),
        ]],
        lastUpdatedAt: [.miniMax: statusNow.addingTimeInterval(-600)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .miniMax })
    #expect(row.methodLabel == "MiniMax key rejected")
    #expect(row.chain.steps.map(\.stateText) == ["Key rejected \u{00B7} 10 min ago"])
    #expect(row.chain.steps.map(\.indicator) == [.stale])
    #expect(
        row.chain.recoveryCallout
            == "Showing last-known data. The MiniMax key was rejected. Re-authenticate the MiniMax "
                + "provider in OpenCode, then choose Refresh Now from the menu bar."
    )
}

@Test(arguments: [
    (StaleReason.networkError, "Showing last-known data. Check your network connection, then choose Refresh Now from the menu bar."),
    (StaleReason.parseFailure, "Showing last-known data. The service returned an unexpected response; this usually clears on its own."),
])
func providerStatusShowsMiniMaxNetworkAndParseRecoveryCallouts(
    reason: StaleReason,
    expectedCallout: String
) throws {
    // Network/parse failures route through the generic catch-all in
    // `recoveryCallout(for:)` — proved here for MiniMax so the provider
    // can't quietly inherit OpenCode/Chrome-specific wording.
    let model = ProviderStatusViewModel(
        states: [.miniMax: .stale(last: statusUsage, reason: reason)],
        chains: [.miniMax: [
            ProviderDataSourceStep(.minimaxTokenPlanAPI, .failed(reason)),
        ]],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .miniMax })
    #expect(row.chain.recoveryCallout == expectedCallout)
}

@Test
func providerStatusAutoExpandsStaleMiniMax() throws {
    // The auto-expand-when-stale rule is provider-agnostic, but MiniMax
    // only became a real provider in Slice 3 — pin one case here so the
    // OpenCode-GO-only parametrized matrix in `ProviderChainViewModelTests`
    // doesn't silently drop the new provider.
    let model = ProviderStatusViewModel(
        states: [.miniMax: .stale(last: statusUsage, reason: .tokenExpired)],
        chains: [.miniMax: [
            ProviderDataSourceStep(.minimaxTokenPlanAPI, .failed(.tokenExpired)),
        ]],
        now: statusNow
    )

    #expect(model.expandedProviders(remembering: []).contains(.miniMax))
}

@Test
func providerStatusDoesNotAutoExpandFreshMiniMax() throws {
    // Belongs in the same companion test as the stale case: a fresh
    // MiniMax must not auto-expand, and a hidden one must not either.
    let freshModel = ProviderStatusViewModel(
        states: [.miniMax: .fresh(statusUsage, asOf: statusNow)],
        chains: [.miniMax: [
            ProviderDataSourceStep(.minimaxTokenPlanAPI, .used),
        ]],
        now: statusNow
    )
    #expect(!freshModel.expandedProviders(remembering: []).contains(.miniMax))

    let hiddenModel = ProviderStatusViewModel(
        states: [.miniMax: .hidden],
        now: statusNow
    )
    #expect(!hiddenModel.expandedProviders(remembering: []).contains(.miniMax))
}

@Test
func providerStatusRendersOffForHiddenProvider() throws {
    let model = ProviderStatusViewModel(
        states: [.openCodeGo: .hidden],
        dataSources: [.openCodeGo: .openCodeGoChromeCookie],
        lastUpdatedAt: [.openCodeGo: statusNow.addingTimeInterval(-3_600)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .openCodeGo })
    #expect(row.indicator == .off)
    #expect(row.stateLabel == "Off")
    #expect(row.methodLabel == nil)
    #expect(row.ageLabel == nil)
    #expect(row.text == "Off")
}

@Test
func providerStatusShowsKimiLiveChain() throws {
    let model = ProviderStatusViewModel(
        states: [.kimi: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.kimi: .kimiOpenPlatformBalance],
        chains: [.kimi: [
            ProviderDataSourceStep(.kimiOpenPlatformBalance, .used),
        ]],
        lastUpdatedAt: [.kimi: statusNow.addingTimeInterval(-120)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .kimi })
    #expect(row.indicator == .live)
    #expect(row.methodLabel == "Kimi Open Platform balance API")
    #expect(row.text == "Live \u{00B7} Kimi Open Platform balance API \u{00B7} updated 2 min ago")
    #expect(row.chain.steps.map(\.name) == ["Kimi Open Platform \u{00B7} OpenCode key"])
    #expect(row.chain.recoveryCallout == nil)
    #expect(row.chain.caption == """
        Reads only the OpenCode auth.json key for Moonshot AI (Kimi Open Platform). \
        All access is read-only.
        """)
}

@Test
func providerStatusShowsKimiKeyRejectedRecoveryCallout() throws {
    let model = ProviderStatusViewModel(
        states: [.kimi: .stale(last: statusUsage, reason: .tokenExpired)],
        chains: [.kimi: [
            ProviderDataSourceStep(.kimiOpenPlatformBalance, .failed(.tokenExpired)),
        ]],
        lastUpdatedAt: [.kimi: statusNow.addingTimeInterval(-600)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .kimi })
    #expect(row.methodLabel == "Kimi key rejected")
    #expect(row.chain.steps.map(\.stateText) == ["Key rejected \u{00B7} 10 min ago"])
    #expect(
        row.chain.recoveryCallout
            == "Showing last-known data. The Kimi key was rejected. Re-authenticate the Moonshot AI "
                + "provider in OpenCode, then choose Refresh Now from the menu bar."
    )
}

@Test
func providerStatusShowsXAILiveChain() throws {
    let model = ProviderStatusViewModel(
        states: [.xai: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.xai: .xaiPrepaidBalance],
        chains: [.xai: [
            ProviderDataSourceStep(.xaiPrepaidBalance, .used),
        ]],
        lastUpdatedAt: [.xai: statusNow.addingTimeInterval(-120)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .xai })
    #expect(row.indicator == .live)
    #expect(row.methodLabel == "xAI prepaid balance API")
    #expect(row.text == "Live \u{00B7} xAI prepaid balance API \u{00B7} updated 2 min ago")
    #expect(row.chain.steps.map(\.name) == ["xAI prepaid \u{00B7} Management key"])
    #expect(row.chain.showsXAICredentialFields)
    #expect(row.chain.recoveryCallout == nil)
}

@Test
func providerStatusSummarizesAMissingCreditsBalance() throws {
    // For credits, `.credentialUnavailable` most often means "billing not
    // configured on the workspace", not a missing cookie — the one-line
    // summary must not claim a credential problem the user can't find.
    let model = ProviderStatusViewModel(
        states: [.openCodeCredits: .stale(last: nil, reason: .credentialUnavailable)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .openCodeCredits })
    #expect(row.stateLabel == "Stale")
    #expect(row.methodLabel == "No credits balance found")
}

@Test
func providerStatusCoversEveryProviderInStableOrder() {
    let model = ProviderStatusViewModel(states: [:], dataSources: [:], lastUpdatedAt: [:], now: statusNow)

    #expect(model.rows.map(\.provider) == ProviderID.allCases)
    // SWUB-4 appends Cloudflare without changing the existing Settings labels or order.
    #expect(model.rows.map(\.providerName) == [
        "Claude", "Codex", "OpenCode Go", "OpenCode Credits", "MiniMax", "Grok", "Kimi", "xAI", "Cloudflare", "Gemini",
    ])
    #expect(model.rows.map(\.id) == ProviderID.allCases)
}

@Test
func providerStatusExplainsGrokWithoutCallingTheXAIBalanceGrok() throws {
    let model = ProviderStatusViewModel(
        states: [
            .cursor: .stale(last: nil, reason: .cursorCLI(.cliMissing)),
            .xai: .stale(last: nil, reason: .credentialUnavailable),
        ],
        now: statusNow
    )

    let grok = try #require(model.rows.first { $0.provider == .cursor })
    let xai = try #require(model.rows.first { $0.provider == .xai })
    #expect(grok.chain.caption == """
        Runs the signed Grok Build CLI for Grok plan usage. AIUsageBar never reads \
        your Grok sign-in or opens the dashboard automatically.
        """)
    #expect(xai.chain.caption == """
        Reads the prepaid credit balance from xAI's Management API. Requires a \
        management key (not an inference API key) and team ID. The Grok plan \
        allowance and SuperGrok are different products.
        """)
}

@Test
func providerStatusReportsNoDataBeforeTheFirstRefresh() throws {
    let model = ProviderStatusViewModel(states: [:], dataSources: [:], lastUpdatedAt: [:], now: statusNow)

    let row = try #require(model.rows.first { $0.provider == .claude })
    // A provider the poller hasn't reported on yet has not *failed*: at launch the
    // first poll is simply still in flight, so it must not raise an amber alarm.
    #expect(row.indicator == .checking)
    #expect(row.text == "Checking\u{2026}")
    #expect(row.methodLabel == nil)
    #expect(row.ageLabel == nil)
}

@Test
func providerStatusOmitsMethodWhenNoSourceHasBeenReported() throws {
    let model = ProviderStatusViewModel(
        states: [.claude: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [:],
        lastUpdatedAt: [.claude: statusNow.addingTimeInterval(-120)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .claude })
    #expect(row.methodLabel == nil)
    #expect(row.text == "Live \u{00B7} updated 2 min ago")
}

@Test
func providerStatusOmitsAgeWhenNoSuccessfulRefreshIsRecorded() throws {
    let model = ProviderStatusViewModel(
        states: [.claude: .stale(last: nil, reason: .credentialUnavailable)],
        dataSources: [:],
        lastUpdatedAt: [:],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .claude })
    #expect(row.ageLabel == nil)
    #expect(row.text == "Stale \u{00B7} No Claude Code credential found")
}

@Test(arguments: [
    (0.0, "updated just now"),
    (59.0, "updated just now"),
    (60.0, "updated 1 min ago"),
    (3_540.0, "updated 59 min ago"),
    (3_600.0, "updated 1 h ago"),
    (82_800.0, "updated 23 h ago"),
    (86_400.0, "updated 1 d ago"),
    (259_200.0, "updated 3 d ago"),
])
func providerStatusFormatsAgeAcrossMinuteHourAndDayBoundaries(
    elapsed: TimeInterval,
    expected: String
) throws {
    let model = ProviderStatusViewModel(
        states: [.claude: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.claude: .claudeOAuthAPI],
        lastUpdatedAt: [.claude: statusNow.addingTimeInterval(-elapsed)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .claude })
    #expect(row.ageLabel == expected)
}

@Test
func providerStatusClampsFutureRefreshTimestampsToJustNow() throws {
    let model = ProviderStatusViewModel(
        states: [.claude: .fresh(statusUsage, asOf: statusNow)],
        dataSources: [.claude: .claudeOAuthAPI],
        lastUpdatedAt: [.claude: statusNow.addingTimeInterval(30)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .claude })
    #expect(row.ageLabel == "updated just now")
}

// MARK: - Stale reason phrasing

@Test(arguments: [
    (ProviderID.claude, StaleReason.parseFailure, "Unexpected response format"),
    (.claude, .networkError, "Network error"),
    (.claude, .tokenExpired, "OAuth token expired"),
    (.claude, .credentialUnavailable, "No Claude Code credential found"),
    (.claude, .sessionExpired, "claude.ai session expired"),
    (.claude, .workspaceSelectionRequired, "Workspace selection required"),
    (.codex, .parseFailure, "Unexpected response format"),
    (.codex, .networkError, "Network error"),
    (.codex, .tokenExpired, "Keychain token expired"),
    (.codex, .credentialUnavailable, "No local Codex sign-in found"),
    (.codex, .sessionExpired, "Session expired"),
    (.codex, .workspaceSelectionRequired, "Workspace selection required"),
    (.openCodeGo, .parseFailure, "Unexpected response format"),
    (.openCodeGo, .networkError, "Network error"),
    (.openCodeGo, .tokenExpired, "Session token expired"),
    (.openCodeGo, .credentialUnavailable, "OpenCode usage unavailable"),
    (.openCodeGo, .sessionExpired, "Chrome session expired"),
    (.openCodeGo, .workspaceSelectionRequired, "Choose a workspace in Settings"),
    (.miniMax, .parseFailure, "Unexpected response format"),
    (.miniMax, .networkError, "Network error"),
    (.miniMax, .tokenExpired, "MiniMax key rejected"),
    (.miniMax, .credentialUnavailable, "No MiniMax key found"),
    (.miniMax, .sessionExpired, "MiniMax key rejected"),
    (.miniMax, .workspaceSelectionRequired, "Workspace selection required"),
    (.cursor, .parseFailure, "Unexpected response format"),
    (.cursor, .networkError, "Network error"),
    (.cursor, .tokenExpired, "Grok session expired"),
    (.cursor, .credentialUnavailable, "No Grok sign-in found"),
    (.cursor, .sessionExpired, "Grok session expired"),
    (.cursor, .workspaceSelectionRequired, "Workspace selection required"),
])
func providerStatusMapsEveryStaleReasonToProviderSpecificPhrasing(
    provider: ProviderID,
    reason: StaleReason,
    expected: String
) throws {
    let model = ProviderStatusViewModel(
        states: [provider: .stale(last: statusUsage, reason: reason)],
        dataSources: [:],
        lastUpdatedAt: [:],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == provider })
    #expect(row.methodLabel == expected)
}

@Test(arguments: [
    (StaleReason.parseFailure, "Unexpected response format"),
    (.networkError, "Network error"),
    (.tokenExpired, "Kimi key rejected"),
    (.credentialUnavailable, "No Kimi key found"),
    (.sessionExpired, "Kimi key rejected"),
    (.workspaceSelectionRequired, "Workspace selection required"),
])
func providerStatusMapsKimiStaleReasonsToProviderSpecificPhrasing(
    reason: StaleReason,
    expected: String
) throws {
    let model = ProviderStatusViewModel(
        states: [.kimi: .stale(last: statusUsage, reason: reason)],
        dataSources: [:],
        lastUpdatedAt: [:],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .kimi })
    #expect(row.methodLabel == expected)
}

@Test(arguments: [
    (StaleReason.parseFailure, "Unexpected response format"),
    (.networkError, "Network error"),
    (.tokenExpired, "xAI management key rejected"),
    (.credentialUnavailable, "No management key or team ID"),
    (.sessionExpired, "xAI management key rejected"),
    (.workspaceSelectionRequired, "Workspace selection required"),
])
func providerStatusMapsXAIStaleReasonsToProviderSpecificPhrasing(
    reason: StaleReason,
    expected: String
) throws {
    let model = ProviderStatusViewModel(
        states: [.xai: .stale(last: statusUsage, reason: reason)],
        dataSources: [:],
        lastUpdatedAt: [:],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .xai })
    #expect(row.methodLabel == expected)
}

@Test
func providerStatusPrefersFailureSummaryOverLastWinningSourceWhenStale() throws {
    // A provider that previously succeeded via a known source must still report
    // the failure in the method slot once it goes stale.
    let model = ProviderStatusViewModel(
        states: [.claude: .stale(last: statusUsage, reason: .tokenExpired)],
        dataSources: [.claude: .claudeOAuthAPI],
        lastUpdatedAt: [.claude: statusNow.addingTimeInterval(-600)],
        now: statusNow
    )

    let row = try #require(model.rows.first { $0.provider == .claude })
    #expect(row.text == "Stale \u{00B7} OAuth token expired \u{00B7} last data 10 min ago")
}
