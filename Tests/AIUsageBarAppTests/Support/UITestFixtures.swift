import Foundation
import UsageCore

@testable import AIUsageBarApp

let uiTestNow = Date(timeIntervalSince1970: 1_767_268_800)

/// Legacy alias used by existing shell-model tests.
let referenceNow = uiTestNow

let uiTestClaudeUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: 62, resetsAt: uiTestNow.addingTimeInterval(2 * 60 * 60)),
    weekly: UsageWindow(percentRemaining: 81, resetsAt: uiTestNow.addingTimeInterval(5 * 24 * 60 * 60))
)

let uiTestCodexUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: nil, resetsAt: nil),
    weekly: UsageWindow(percentRemaining: 90, resetsAt: uiTestNow.addingTimeInterval(6 * 24 * 60 * 60))
)

let uiTestOpenCodeGoUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: 88, resetsAt: uiTestNow.addingTimeInterval(3 * 60 * 60)),
    weekly: UsageWindow(percentRemaining: 74, resetsAt: uiTestNow.addingTimeInterval(4 * 24 * 60 * 60)),
    monthly: UsageWindow(percentRemaining: 92, resetsAt: uiTestNow.addingTimeInterval(20 * 24 * 60 * 60))
)

let uiTestOpenCodeCreditsUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: nil, resetsAt: nil),
    weekly: UsageWindow(percentRemaining: nil, resetsAt: nil),
    credits: CreditBalance(
        balanceUSD: 42.50,
        monthlyUsedUSD: 2.96,
        monthlyLimitUSD: 50
    )
)

let uiTestMiniMaxUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: 76, resetsAt: uiTestNow.addingTimeInterval(2 * 60 * 60)),
    weekly: UsageWindow(percentRemaining: 55, resetsAt: uiTestNow.addingTimeInterval(5 * 24 * 60 * 60))
)

let uiTestCursorGrokBotUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: nil, resetsAt: nil),
    weekly: UsageWindow(percentRemaining: 95, resetsAt: uiTestNow.addingTimeInterval(3 * 24 * 60 * 60)),
    monthly: UsageWindow(percentRemaining: 90, resetsAt: uiTestNow.addingTimeInterval(3 * 24 * 60 * 60)),
    grokBot: UsageWindow(percentRemaining: 88, resetsAt: uiTestNow.addingTimeInterval(90 * 60))
)

/// Legacy aliases used by existing shell-model tests.
let claudeUsage = uiTestClaudeUsage
let codexUsage = uiTestCodexUsage

func isolatedDefaults(suiteName: String = UUID().uuidString) -> UserDefaults {
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

func withIsolatedDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
    let suiteName = "UITestFixtures.\(UUID().uuidString)"
    let defaults = isolatedDefaults(suiteName: suiteName)
    defer {
        defaults.removePersistentDomain(forName: suiteName)
    }
    try body(defaults)
}

@MainActor
func appState(_ states: [ProviderID: ProviderState]) -> AppState {
    AppState(providerStates: states)
}

@MainActor
func freshState(
    claude: ProviderUsage = uiTestClaudeUsage,
    codex: ProviderUsage = uiTestCodexUsage,
    asOf: Date = uiTestNow
) -> AppState {
    appState([
        .claude: .fresh(claude, asOf: asOf),
        .codex: .fresh(codex, asOf: asOf),
    ])
}

/// Claude + Codex live with ages suitable for "updated 2 min ago" status lines.
@MainActor
func liveProvidersState(
    asOf: Date = uiTestNow,
    lastSuccess: Date = uiTestNow.addingTimeInterval(-120)
) -> AppState {
    AppState(
        providerStates: [
            .claude: .fresh(uiTestClaudeUsage, asOf: asOf),
            .codex: .fresh(uiTestCodexUsage, asOf: asOf),
            .openCodeGo: .hidden,
            .openCodeCredits: .hidden,
            .miniMax: .hidden,
            .cursor: .hidden,
            .kimi: .hidden,
            .xai: .hidden,
        ],
        lastSuccessfulRefreshes: [
            .claude: lastSuccess,
            .codex: lastSuccess,
        ],
        lastDataSources: [
            .claude: .claudeWebSession,
            .codex: .codexAPI,
        ]
    )
}

let uiTestKimiUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: nil, resetsAt: nil),
    weekly: UsageWindow(percentRemaining: nil, resetsAt: nil),
    credits: CreditBalance(balanceUSD: 12.34)
)

/// Kimi visible and fresh, wallet-only (no monthly remaining / bar).
@MainActor
func kimiFreshState(
    asOf: Date = uiTestNow,
    lastSuccess: Date = uiTestNow.addingTimeInterval(-120)
) -> AppState {
    AppState(
        providerStates: [
            .kimi: .fresh(uiTestKimiUsage, asOf: asOf),
        ],
        lastSuccessfulRefreshes: [
            .kimi: lastSuccess,
        ],
        lastDataSources: [
            .kimi: .kimiOpenPlatformBalance,
        ]
    )
}

let uiTestXAIUsage = ProviderUsage(
    fiveHour: UsageWindow(percentRemaining: nil, resetsAt: nil),
    weekly: UsageWindow(percentRemaining: nil, resetsAt: nil),
    credits: CreditBalance(balanceUSD: 10)
)

@MainActor
func xaiFreshState(
    asOf: Date = uiTestNow,
    lastSuccess: Date = uiTestNow.addingTimeInterval(-120)
) -> AppState {
    AppState(
        providerStates: [
            .xai: .fresh(uiTestXAIUsage, asOf: asOf),
        ],
        lastSuccessfulRefreshes: [
            .xai: lastSuccess,
        ],
        lastDataSources: [
            .xai: .xaiPrepaidBalance,
        ]
    )
}

/// OpenCode Credits visible and fresh, for the credits-row hosted UI tests.
/// Every other provider stays hidden so the rows don't drown the credits
/// row in noise.
@MainActor
func openCodeCreditsFreshState(
    asOf: Date = uiTestNow,
    lastSuccess: Date = uiTestNow.addingTimeInterval(-120)
) -> AppState {
    AppState(
        providerStates: [
            .openCodeCredits: .fresh(uiTestOpenCodeCreditsUsage, asOf: asOf),
        ],
        lastSuccessfulRefreshes: [
            .openCodeCredits: lastSuccess,
        ],
        lastDataSources: [
            .openCodeCredits: .openCodeCreditsChromeCookie,
        ]
    )
}

/// Cursor visible with Grok Bot, for the Bot-row hosted UI test. Other
/// providers stay hidden so the AX tree is just the Cursor windows.
@MainActor
func cursorGrokBotFreshState(
    asOf: Date = uiTestNow,
    lastSuccess: Date = uiTestNow.addingTimeInterval(-120)
) -> AppState {
    AppState(
        providerStates: [
            .cursor: .fresh(uiTestCursorGrokBotUsage, asOf: asOf),
        ],
        lastSuccessfulRefreshes: [
            .cursor: lastSuccess,
        ],
        lastDataSources: [
            .cursor: .cursorUsageSummary,
        ]
    )
}

/// Bounded poll for hosted UI tests. Runs on the test's background thread and
/// simply re-checks `condition` with a short sleep between attempts — the
/// hosted view's main run loop stays free, so SwiftUI state and AX updates
/// converge on their own. This is poll-until, not sleep-then-assert: tests
/// still fail immediately when the condition never holds.
func pollUntil(
    timeout: TimeInterval = 5,
    interval: TimeInterval = 0.01,
    _ condition: () -> Bool
) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while Date() < deadline {
        if condition() {
            return true
        }
        Thread.sleep(forTimeInterval: interval)
    }
    return condition()
}

@MainActor
func staleState(
    provider: ProviderID,
    last: ProviderUsage?,
    reason: StaleReason,
    others: [ProviderID: ProviderState] = [:]
) -> AppState {
    var states = others
    states[provider] = .stale(last: last, reason: reason)
    return appState(states)
}

@MainActor
func shellModel(
    appState: AppState = AppState(),
    settingsStore: SettingsStore = SettingsStore(defaults: isolatedDefaults()),
    usageController: any UsageControlling = RecordingUsageController(),
    launchAtLoginManager: any LaunchAtLoginManaging = RecordingLaunchAtLoginManager(),
    xaiManagementKeyStore: any XAIManagementKeyStoring = InMemoryXAIManagementKeyStore(),
    now: @MainActor @escaping () -> Date = { uiTestNow }
) -> UsageBarShellModel {
    UsageBarShellModel(
        appState: appState,
        settingsStore: settingsStore,
        usageController: usageController,
        launchAtLoginManager: launchAtLoginManager,
        xaiManagementKeyStore: xaiManagementKeyStore,
        now: now,
        cursorDashboardOnly: false
    )
}

actor RecordingUsageController: UsageControlling {
    private var refreshCalls = 0
    private var intervals: [TimeInterval] = []

    func start() async {}

    func stop() async {}

    func refreshNow() async {
        refreshCalls += 1
    }

    func setPollingInterval(_ interval: TimeInterval) async {
        intervals.append(interval)
    }

    func refreshCallCount() -> Int {
        refreshCalls
    }

    func recordedIntervals() -> [TimeInterval] {
        intervals
    }
}

final class RecordingLaunchAtLoginManager: LaunchAtLoginManaging {
    private let error: (any Error)?
    private let statusAfterSet: LaunchAtLoginStatus?
    var requests: [Bool] = []
    var status: LaunchAtLoginStatus

    init(
        status: LaunchAtLoginStatus = .disabled,
        error: (any Error)? = nil,
        statusAfterSet: LaunchAtLoginStatus? = nil
    ) {
        self.status = status
        self.error = error
        self.statusAfterSet = statusAfterSet
    }

    func setEnabled(_ enabled: Bool) throws {
        if status == .requiresApproval, enabled {
            throw LaunchAtLoginError.requiresApproval
        }

        if let error {
            throw error
        }

        requests.append(enabled)
        if let statusAfterSet {
            status = statusAfterSet
        } else {
            status = enabled ? .enabled : .disabled
        }
    }
}

enum LaunchAtLoginTestError: Error {
    case failed
}

final class ObservationChangeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedCount = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedCount
    }

    func record() {
        lock.lock()
        recordedCount += 1
        lock.unlock()
    }
}
