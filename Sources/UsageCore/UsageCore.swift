import CryptoKit
import Foundation
import Observation
import Security

public enum UsageCore {
    public static let version = "0.1.0"
}

public struct UsageWindow: Equatable, Sendable {
    /// `nil` when the provider reports that this rate-limit window is unavailable.
    public let percentRemaining: Int?
    public let resetsAt: Date?

    public init(percentRemaining: Int?, resetsAt: Date?) {
        self.percentRemaining = percentRemaining
        self.resetsAt = resetsAt
    }
}

/// Credit / remaining-balance snapshot. The type is intentionally
/// numeric-only: it has no fields for payment metadata (customer id,
/// payment method, subscription, voucher/cash split, …), so a parser that
/// pulls the numbers out of a raw payload cannot accidentally surface
/// anything else — the structural limit on the type is the privacy
/// guarantee.
public struct CreditBalance: Equatable, Sendable {
    /// Dollars remaining on the workspace balance. Raw — rounding to cents
    /// happens at the formatter, not here, so two captures compare equal.
    public let balanceUSD: Double
    /// Dollars spent from the balance this calendar month, when reported.
    /// The optionality of both monthly fields is reserved for a future
    /// observed record that omits them; today's fixture-backed parser
    /// requires all three numeric fields and always sets both.
    public let monthlyUsedUSD: Double?
    /// Whole-dollar monthly spend limit, when configured.
    public let monthlyLimitUSD: Int?

    public init(balanceUSD: Double, monthlyUsedUSD: Double? = nil, monthlyLimitUSD: Int? = nil) {
        self.balanceUSD = balanceUSD
        self.monthlyUsedUSD = monthlyUsedUSD
        self.monthlyLimitUSD = monthlyLimitUSD
    }

    /// Allowance remaining (`limit − used`) when both monthly fields exist
    /// and the limit is positive. `nil` otherwise — the credits dropdown
    /// then omits remaining / bar / limit and shows the wallet alone.
    /// The menu bar always uses `balanceUSD` (the Current Balance).
    public var monthlyRemainingUSD: Double? {
        guard let monthlyUsedUSD, let monthlyLimitUSD, monthlyLimitUSD > 0 else {
            return nil
        }
        return Double(monthlyLimitUSD) - monthlyUsedUSD
    }
}

public struct ProviderUsage: Equatable, Sendable {
    public let fiveHour: UsageWindow
    public let weekly: UsageWindow
    public let monthly: UsageWindow?
    // Model-scoped weekly window (Claude's "Fable" limit), when the API reports one.
    public let fable: UsageWindow?
    /// Cursor Grok Bot weekly allowance, from the same-host Sand status
    /// request. `nil` when the account has no included limit or that extra
    /// request fails. Display-only: stays out of tone and thresholds like
    /// Fable, so a broken Bot meter cannot fail Cursor Models / Other.
    public let grokBot: UsageWindow?
    /// Independent Gemini model quota does not participate in tone or warnings.
    public let geminiModelWeekly: UsageWindow?
    /// Dollar remaining-balance, set only by credits-style providers
    /// (OpenCode Credits, Kimi Open Platform, xAI prepaid). It renders as
    /// that provider's menu-bar segment and dropdown row, and is excluded
    /// from tone and threshold notifications (a dollar balance has no
    /// percent window). The type is numeric-only by design (no payment
    /// metadata).
    public let credits: CreditBalance?

    public init(
        fiveHour: UsageWindow,
        weekly: UsageWindow,
        monthly: UsageWindow? = nil,
        fable: UsageWindow? = nil,
        grokBot: UsageWindow? = nil,
        geminiModelWeekly: UsageWindow? = nil,
        credits: CreditBalance? = nil
    ) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.monthly = monthly
        self.fable = fable
        self.grokBot = grokBot
        self.geminiModelWeekly = geminiModelWeekly
        self.credits = credits
    }

    func attachingGrokBot(_ grokBot: UsageWindow?) -> ProviderUsage {
        ProviderUsage(
            fiveHour: fiveHour,
            weekly: weekly,
            monthly: monthly,
            fable: fable,
            grokBot: grokBot,
            geminiModelWeekly: geminiModelWeekly,
            credits: credits
        )
    }
}

private extension ProviderUsage {
    func windows(comparedWith previous: ProviderUsage) -> [UsageWindowComparison] {
        var comparisons = [
            UsageWindowComparison(kind: .fiveHour, previous: previous.fiveHour, current: fiveHour),
            UsageWindowComparison(kind: .weekly, previous: previous.weekly, current: weekly),
        ]
        if let monthly {
            comparisons.append(UsageWindowComparison(
                kind: .monthly,
                previous: previous.monthly ?? UsageWindow(percentRemaining: nil, resetsAt: nil),
                current: monthly
            ))
        }
        return comparisons
    }
}

private struct UsageWindowComparison {
    let kind: UsageWindowKind
    let previous: UsageWindow
    let current: UsageWindow
}

public enum UsageParsingError: Error, Equatable, Sendable {
    case parseFailure
}

public enum ProviderID: CaseIterable, Hashable, Sendable {
    case claude
    case codex
    case openCodeGo
    case openCodeCredits
    case miniMax
    case cursor
    case kimi
    case xai
    case cloudflare
    case gemini

    /// Providers that ship hidden: their menu-bar row, dropdown entry, and
    /// default Settings visibility all skip them until they are explicitly
    /// enabled and have produced data. The single source of truth — every
    /// site that needs to special-case a default-hidden provider reads from
    /// here rather than maintaining its own list.
    public static let defaultHiddenProviders: Set<ProviderID> = [
        .openCodeGo, .openCodeCredits, .miniMax, .cursor, .kimi, .xai, .cloudflare, .gemini,
    ]

    /// Providers whose product is a dollar remaining-balance, not percent
    /// windows. They stay out of tone and threshold notifications.
    public var reportsCreditsBalance: Bool {
        switch self {
        case .openCodeCredits, .kimi, .xai, .cloudflare:
            return true
        case .claude, .codex, .openCodeGo, .miniMax, .cursor, .gemini:
            return false
        }
    }

    /// Whether this provider ships hidden. The opposite direction of
    /// `isProviderVisible` for an unrecorded UserDefaults key.
    public var isHiddenByDefault: Bool {
        Self.defaultHiddenProviders.contains(self)
    }
}

public enum StaleReason: Equatable, Sendable {
    case parseFailure
    case unsupportedUsageFormat
    case networkError
    case tokenExpired
    case credentialUnavailable
    case workspaceSelectionRequired
    case sessionExpired
    case gemini(GeminiUnavailableReason)
}

public enum ProviderState: Equatable, Sendable {
    case fresh(ProviderUsage, asOf: Date)
    case stale(last: ProviderUsage?, reason: StaleReason)
    case hidden
}

public enum UsageWindowKind: Equatable, Hashable, Sendable {
    case fiveHour
    case weekly
    case monthly
}

public struct UsageThresholdNotification: Equatable, Sendable {
    public let provider: ProviderID
    public let window: UsageWindowKind
    public let percentRemaining: Int
    public let threshold: Int
    public let resetsAt: Date?

    public init(
        provider: ProviderID,
        window: UsageWindowKind,
        percentRemaining: Int,
        threshold: Int,
        resetsAt: Date?
    ) {
        self.provider = provider
        self.window = window
        self.percentRemaining = percentRemaining
        self.threshold = threshold
        self.resetsAt = resetsAt
    }

    public var title: String {
        let windowName = window.notificationDisplayName(for: provider)
        if provider == .cursor, window == .weekly {
            return "\(windowName) usage below \(threshold)%"
        }
        return "\(provider.notificationDisplayName) \(windowName) usage below \(threshold)%"
    }

    public var body: String {
        "\(percentRemaining)% remaining before this window resets."
    }
}

private extension ProviderID {
    var notificationDisplayName: String {
        switch self {
        case .claude:
            return "Claude"
        case .codex:
            return "Codex"
        case .openCodeGo:
            return "OpenCode Go"
        case .openCodeCredits:
            return "OpenCode Credits"
        case .miniMax:
            return "MiniMax"
        case .cursor:
            return "Cursor"
        case .kimi:
            return "Kimi"
        case .xai:
            return "xAI"
        case .cloudflare:
            return "Cloudflare"
        case .gemini:
            return "Gemini"
        }
    }
}

private extension UsageWindowKind {
    var notificationDisplayName: String {
        switch self {
        case .fiveHour:
            return "five-hour"
        case .weekly:
            return "weekly"
        case .monthly:
            return "monthly"
        }
    }

    func notificationDisplayName(for provider: ProviderID) -> String {
        switch (provider, self) {
        case (.cursor, .weekly):
            return "Cursor Models"
        case (.cursor, .monthly):
            return "Other Models"
        default:
            return notificationDisplayName
        }
    }
}

public protocol NotificationSending: Sendable {
    func send(_ notification: UsageThresholdNotification) async throws
}

public actor ThresholdNotifier {
    private let sender: any NotificationSending
    private var firedCycles: Set<ThresholdNotificationKey> = []
    private var failedCycles: Set<ThresholdNotificationKey> = []
    private var pendingCycles: [ThresholdNotificationPendingKey: ResetCycle] = [:]
    private var lastNotifiedPercentages: [ThresholdNotificationWindowKey: Int] = [:]
    private var windowsWithChangedUsage: Set<ThresholdNotificationWindowKey> = []
    private var latestSuccessfulDeliveryGenerations: [ThresholdNotificationWindowKey: UInt64] = [:]
    private var nextDeliveryGeneration: UInt64 = 0
    /// Furthest `resetsAt` seen for a level that has already alerted. Remaining-
    /// seconds sources revise this later without ending the cycle; the hold
    /// follows that estimate, not only the original fired key.
    private var latestObservedResets: [ThresholdNotificationPendingKey: Date] = [:]

    public init(sender: any NotificationSending) {
        self.sender = sender
    }

    /// Evaluates one provider's fresh poll against every configured warning
    /// level. A window alerts at most once per evaluation: when a drop crosses
    /// several levels at once, only the most severe (lowest) triggered level
    /// fires, so one poll earns one notification rather than a stack. Levels
    /// that were crossed but suppressed leave no state behind — each level
    /// still gets its own alert when it is the most severe *newly* triggered
    /// one (e.g. warnings at 30 and 10: 35→25 alerts 30, a later 25→5 alerts
    /// 10). A level that has already alerted does not fire again until the
    /// latest observed `resetsAt` for that level elapses — a drifting
    /// deadline plus a usage tick is not a new cycle. An empty `thresholds`
    /// list turns alerts off.
    public func evaluate(
        previous: ProviderUsage?,
        current: ProviderUsage,
        provider: ProviderID,
        thresholds: [Int],
        at evaluatedAt: Date = Date()
    ) async {
        guard let previous, !thresholds.isEmpty else {
            return
        }

        for window in current.windows(comparedWith: previous) {
            guard let currentPercentRemaining = window.current.percentRemaining else {
                continue
            }

            let windowKey = ThresholdNotificationWindowKey(
                provider: provider,
                window: window.kind
            )
            if let lastNotifiedPercentage = lastNotifiedPercentages[windowKey],
               window.previous.percentRemaining != lastNotifiedPercentage
                || currentPercentRemaining != lastNotifiedPercentage {
                windowsWithChangedUsage.insert(windowKey)
            }

            let previousResetCycle = ResetCycle(resetsAt: window.previous.resetsAt)
            let currentResetCycle = ResetCycle(resetsAt: window.current.resetsAt)
            let previousResetCycleElapsed = window.previous.resetsAt.map { $0 <= evaluatedAt } ?? false

            let triggered = thresholds.filter { threshold in
                isTriggered(
                    threshold: threshold,
                    provider: provider,
                    window: window,
                    currentPercentRemaining: currentPercentRemaining,
                    previousResetCycle: previousResetCycle,
                    currentResetCycle: currentResetCycle
                )
            }
            guard let threshold = triggered.min() else {
                continue
            }

            let newResetCycleAlreadyBelowThreshold = previousResetCycle != currentResetCycle
                && currentPercentRemaining < threshold
            let key = ThresholdNotificationKey(
                provider: provider,
                window: window.kind,
                threshold: threshold,
                resetCycle: currentResetCycle
            )
            let pendingKey = ThresholdNotificationPendingKey(
                provider: provider,
                window: window.kind,
                threshold: threshold
            )

            guard lastNotifiedPercentages[windowKey] == nil
                || windowsWithChangedUsage.contains(windowKey)
                || (newResetCycleAlreadyBelowThreshold && previousResetCycleElapsed) else {
                rememberObservedReset(
                    for: pendingKey,
                    previousResetCycle: previousResetCycle,
                    currentResetCycle: currentResetCycle,
                    evaluatedAt: evaluatedAt
                )
                if newResetCycleAlreadyBelowThreshold {
                    pendingCycles[pendingKey] = currentResetCycle
                }
                continue
            }

            // `firedCycles` keys include the exact `resetsAt`. A jittered
            // timestamp is a new key, so same-cycle insert-dedup would miss
            // it — block any fire for this level until the latest observed
            // deadline (not only the original fired key) has elapsed.
            guard !hasUnresetFire(
                for: pendingKey,
                previousResetCycle: previousResetCycle,
                currentResetCycle: currentResetCycle,
                evaluatedAt: evaluatedAt
            ) else {
                rememberObservedReset(
                    for: pendingKey,
                    previousResetCycle: previousResetCycle,
                    currentResetCycle: currentResetCycle,
                    evaluatedAt: evaluatedAt
                )
                if newResetCycleAlreadyBelowThreshold {
                    pendingCycles[pendingKey] = currentResetCycle
                }
                continue
            }

            guard firedCycles.insert(key).inserted else {
                continue
            }

            nextDeliveryGeneration += 1
            let deliveryGeneration = nextDeliveryGeneration
            do {
                try await sender.send(UsageThresholdNotification(
                    provider: provider,
                    window: window.kind,
                    percentRemaining: currentPercentRemaining,
                    threshold: threshold,
                    resetsAt: window.current.resetsAt
                ))
                failedCycles.remove(key)
                if pendingCycles[pendingKey] == currentResetCycle {
                    pendingCycles.removeValue(forKey: pendingKey)
                }
                if deliveryGeneration > latestSuccessfulDeliveryGenerations[windowKey, default: 0] {
                    latestSuccessfulDeliveryGenerations[windowKey] = deliveryGeneration
                    lastNotifiedPercentages[windowKey] = currentPercentRemaining
                    windowsWithChangedUsage.remove(windowKey)
                    if case .known(let resetAt) = currentResetCycle {
                        latestObservedResets[pendingKey] = resetAt
                    } else {
                        latestObservedResets.removeValue(forKey: pendingKey)
                    }
                }
            } catch {
                firedCycles.remove(key)
                failedCycles.insert(key)
            }
        }
    }

    private func isTriggered(
        threshold: Int,
        provider: ProviderID,
        window: UsageWindowComparison,
        currentPercentRemaining: Int,
        previousResetCycle: ResetCycle,
        currentResetCycle: ResetCycle
    ) -> Bool {
        let crossedThreshold = (window.previous.percentRemaining.map { $0 >= threshold } ?? false)
            && currentPercentRemaining < threshold
        let newResetCycleAlreadyBelowThreshold = previousResetCycle != currentResetCycle
            && currentPercentRemaining < threshold

        let key = ThresholdNotificationKey(
            provider: provider,
            window: window.kind,
            threshold: threshold,
            resetCycle: currentResetCycle
        )
        let pendingKey = ThresholdNotificationPendingKey(
            provider: provider,
            window: window.kind,
            threshold: threshold
        )
        let retryingFailedDelivery = failedCycles.contains(key)
            && currentPercentRemaining < threshold
        let resumingPendingCycle = pendingCycles[pendingKey] == currentResetCycle
            && currentPercentRemaining < threshold

        return crossedThreshold
            || newResetCycleAlreadyBelowThreshold
            || retryingFailedDelivery
            || resumingPendingCycle
    }

    /// True when this warning level has already been delivered (or is
    /// in-flight) for a reset cycle that has not ended. The hold follows the
    /// furthest observed deadline, not only the original fired key: a later
    /// remaining-seconds estimate keeps the block after the stale stamp
    /// passes. Unknown cycles only collide with other unknown cycles — a
    /// later known `resetsAt` is a distinct cycle, matching the
    /// nil-versus-known pin.
    private func hasUnresetFire(
        for pendingKey: ThresholdNotificationPendingKey,
        previousResetCycle: ResetCycle,
        currentResetCycle: ResetCycle,
        evaluatedAt: Date
    ) -> Bool {
        let matching = firedCycles.filter { $0.matches(pendingKey) }
        guard !matching.isEmpty else {
            return false
        }

        if matching.contains(where: { $0.resetCycle == currentResetCycle }) {
            return true
        }
        if matching.contains(where: {
            if case .known(let resetAt) = $0.resetCycle {
                return resetAt > evaluatedAt
            }
            return false
        }) {
            return true
        }
        if let latest = latestObservedResets[pendingKey], latest > evaluatedAt {
            return true
        }
        if case .known(let resetAt) = previousResetCycle, resetAt > evaluatedAt {
            return true
        }
        return false
    }

    /// Extends the hold to later known deadlines seen while this level is
    /// already armed. `current` is recorded only while the original fired
    /// deadline is still open — after that, a later stamp is the next cycle
    /// and must not stretch the hold.
    private func rememberObservedReset(
        for pendingKey: ThresholdNotificationPendingKey,
        previousResetCycle: ResetCycle,
        currentResetCycle: ResetCycle,
        evaluatedAt: Date
    ) {
        guard firedCycles.contains(where: { $0.matches(pendingKey) }) else {
            return
        }
        extendObservedReset(for: pendingKey, previousResetCycle)
        let originalDeadlineStillOpen = firedCycles.contains { key in
            guard key.matches(pendingKey), case .known(let resetAt) = key.resetCycle else {
                return false
            }
            return resetAt > evaluatedAt
        }
        if originalDeadlineStillOpen {
            extendObservedReset(for: pendingKey, currentResetCycle)
        }
    }

    private func extendObservedReset(
        for pendingKey: ThresholdNotificationPendingKey,
        _ cycle: ResetCycle
    ) {
        guard case .known(let resetAt) = cycle else {
            return
        }
        if let existing = latestObservedResets[pendingKey] {
            latestObservedResets[pendingKey] = max(existing, resetAt)
        } else {
            latestObservedResets[pendingKey] = resetAt
        }
    }
}

private struct ThresholdNotificationKey: Hashable, Sendable {
    let provider: ProviderID
    let window: UsageWindowKind
    let threshold: Int
    let resetCycle: ResetCycle

    func matches(_ pendingKey: ThresholdNotificationPendingKey) -> Bool {
        provider == pendingKey.provider
            && window == pendingKey.window
            && threshold == pendingKey.threshold
    }
}

private struct ThresholdNotificationWindowKey: Hashable, Sendable {
    let provider: ProviderID
    let window: UsageWindowKind
}

private struct ThresholdNotificationPendingKey: Hashable, Sendable {
    let provider: ProviderID
    let window: UsageWindowKind
    let threshold: Int
}

private enum ResetCycle: Hashable, Sendable {
    case known(Date)
    case unknown

    init(resetsAt: Date?) {
        if let resetsAt {
            self = .known(resetsAt)
        } else {
            self = .unknown
        }
    }
}

/// Whether a credential read may present an interactive Keychain prompt.
///
/// Background polls must never prompt: if access would require interaction, the
/// read fails and the provider degrades to its fallback (e.g. the Claude
/// statusline cache) instead of popping a dialog. Only user-initiated refreshes
/// use `.interactive`, so prompts are reserved for moments the user asked for.
public enum CredentialAccessMode: Sendable, Equatable {
    case interactive
    case background
}

public protocol UsageProvider: Sendable {
    func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState

    /// Same fetch, additionally naming which retrieval path produced the data.
    /// Providers that walk a fallback chain (Claude) implement this as the real
    /// entry point and express `fetch` in terms of it, so the two can't drift.
    func fetchReport(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderFetchReport
}

public protocol UsageProviderShuttingDown: Sendable {
    func shutdown() async
}

public protocol UsageProviderStopping: Sendable {
    func stop() async
}

public extension UsageProvider {
    /// Convenience for callers that don't distinguish access modes; defaults to
    /// the prompt-safe `.background` mode.
    func fetch(previous: ProviderUsage?) async -> ProviderState {
        await fetch(previous: previous, mode: .background)
    }

    /// Default for providers (and test doubles) that don't name a source: the
    /// state is reported with an unknown source rather than a fabricated one.
    func fetchReport(
        previous: ProviderUsage?,
        mode: CredentialAccessMode
    ) async -> ProviderFetchReport {
        ProviderFetchReport(state: await fetch(previous: previous, mode: mode), source: nil)
    }
}

public protocol UsageClock: Sendable {
    var now: Date { get async }

    func sleep(for duration: TimeInterval) async throws
}

public struct SystemUsageClock: UsageClock {
    public init() {}

    public var now: Date {
        get async { Date() }
    }

    public func sleep(for duration: TimeInterval) async throws {
        let seconds = max(0, duration)
        let nanoseconds = UInt64(seconds * 1_000_000_000)
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}

@MainActor
@Observable
public final class AppState: @unchecked Sendable {
    private var providerStates: [ProviderID: ProviderState]
    private var hiddenProviders: Set<ProviderID>
    private var lastAttemptedRefreshes: [ProviderID: Date]
    private var lastSuccessfulRefreshes: [ProviderID: Date]
    /// Which retrieval path last *produced data* for each provider. Retained
    /// across a subsequent failure (like `lastSuccessfulRefreshes`) so the UI can
    /// still say where the last-known numbers came from.
    private var lastDataSources: [ProviderID: ProviderDataSource]
    /// The retrieval chain each provider last reported. Unlike the winning
    /// source, a failing fetch's chain *is* the story the UI must tell, so a
    /// non-empty chain always replaces the previous one; only a provider that
    /// reports no steps at all leaves the last chain standing.
    private var lastChains: [ProviderID: [ProviderDataSourceStep]]

    public init(
        providerStates: [ProviderID: ProviderState] = [:],
        lastAttemptedRefreshes: [ProviderID: Date] = [:],
        lastSuccessfulRefreshes: [ProviderID: Date] = [:],
        lastDataSources: [ProviderID: ProviderDataSource] = [:],
        lastChains: [ProviderID: [ProviderDataSourceStep]] = [:]
    ) {
        self.providerStates = providerStates.filter { _, state in state != .hidden }
        self.hiddenProviders = Set(providerStates.compactMap { provider, state in
            state == .hidden ? provider : nil
        })
        self.lastAttemptedRefreshes = lastAttemptedRefreshes
        self.lastSuccessfulRefreshes = lastSuccessfulRefreshes
        self.lastDataSources = lastDataSources
        self.lastChains = lastChains
    }

    public var states: [ProviderID: ProviderState] {
        var states = providerStates
        for provider in hiddenProviders {
            states[provider] = .hidden
        }
        return states
    }

    public func providerState(for provider: ProviderID) -> ProviderState? {
        if hiddenProviders.contains(provider) {
            return .hidden
        }

        return providerStates[provider]
    }

    public func lastAttemptedRefresh(provider: ProviderID) -> Date? {
        lastAttemptedRefreshes[provider]
    }

    public func lastUpdated(provider: ProviderID) -> Date? {
        lastSuccessfulRefreshes[provider]
    }

    public func dataSource(provider: ProviderID) -> ProviderDataSource? {
        lastDataSources[provider]
    }

    public var dataSources: [ProviderID: ProviderDataSource] {
        lastDataSources
    }

    public func chain(provider: ProviderID) -> [ProviderDataSourceStep]? {
        lastChains[provider]
    }

    public var chains: [ProviderID: [ProviderDataSourceStep]] {
        lastChains
    }

    public func previousUsage(provider: ProviderID) -> ProviderUsage? {
        switch providerStates[provider] {
        case let .fresh(usage, asOf: _):
            return usage
        case let .stale(last: usage, reason: _):
            return usage
        case .hidden, nil:
            return nil
        }
    }

    public func isHidden(provider: ProviderID) -> Bool {
        hiddenProviders.contains(provider)
    }

    public func setProvider(_ provider: ProviderID, visible: Bool) {
        if visible {
            hiddenProviders.remove(provider)
        } else {
            hiddenProviders.insert(provider)
            lastDataSources.removeValue(forKey: provider)
            lastChains.removeValue(forKey: provider)
        }
    }

    public func recordRefreshAttempt(provider: ProviderID, at attemptedAt: Date) {
        lastAttemptedRefreshes[provider] = attemptedAt
    }

    @discardableResult
    public func recordRefreshAttemptAndApplyResult(
        provider: ProviderID,
        attemptedAt: Date,
        state: ProviderState,
        completedAt: Date,
        shouldApply: @Sendable () -> Bool = { true },
        source: ProviderDataSource? = nil,
        chain: [ProviderDataSourceStep] = []
    ) -> Bool {
        guard shouldApply() else {
            return false
        }

        if hiddenProviders.contains(provider) {
            return false
        }

        recordRefreshAttempt(provider: provider, at: attemptedAt)
        applyRefreshResult(
            provider: provider,
            state: state,
            completedAt: completedAt,
            source: source,
            chain: chain
        )
        return true
    }

    public func applyRefreshResult(
        provider: ProviderID,
        state: ProviderState,
        completedAt: Date,
        source: ProviderDataSource? = nil,
        chain: [ProviderDataSourceStep] = []
    ) {
        if hiddenProviders.contains(provider) {
            return
        }

        if state == .hidden {
            providerStates.removeValue(forKey: provider)
            hiddenProviders.insert(provider)
            lastDataSources.removeValue(forKey: provider)
            lastChains.removeValue(forKey: provider)
            return
        }

        // Only a path that produced data names itself; a failed fetch reports no
        // source and must not erase the last one that worked.
        if let source {
            lastDataSources[provider] = source
        }

        if !chain.isEmpty {
            lastChains[provider] = chain
        }

        let resolvedState: ProviderState
        switch state {
        case let .stale(last: nil, reason: reason):
            resolvedState = .stale(last: previousUsage(provider: provider), reason: reason)
        default:
            resolvedState = state
        }

        providerStates[provider] = resolvedState
        if case .fresh = resolvedState {
            lastSuccessfulRefreshes[provider] = completedAt
        }
    }
}

public actor UsagePoller {
    public static let defaultInterval: TimeInterval = 120
    private static let minimumInterval: TimeInterval = 1

    private let providers: [ProviderID: any UsageProvider]
    private let appState: AppState
    private let clock: any UsageClock
    private let wakeEvents: (@Sendable () -> AsyncStream<Void>)?
    private let thresholdNotifier: ThresholdNotifier?
    private let thresholdProvider: @Sendable () async -> [Int]
    private let lifecycle = PollLifecycle()
    private var interval: TimeInterval
    private var isRunning = false
    private var isPolling = false
    private var pendingPoll = false
    // Access mode for the in-flight cycle and for a coalesced pending poll. A
    // manual refresh (.interactive) that lands mid-cycle upgrades the pending
    // poll so the user-requested prompt isn't downgraded to a silent one.
    private var pollMode: CredentialAccessMode = .background
    private var pendingPollMode: CredentialAccessMode = .background
    private var lastGeminiCompletion: Date?
    private var pollGeneration: UInt64 = 0
    private var timerGeneration: UInt64 = 0
    private var timerTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var thresholdEvaluationTasks: [UUID: Task<Void, Never>] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        providers: [ProviderID: any UsageProvider],
        appState: AppState,
        clock: any UsageClock = SystemUsageClock(),
        interval: TimeInterval = UsagePoller.defaultInterval,
        wakeEvents: (@Sendable () -> AsyncStream<Void>)? = nil,
        thresholdNotifier: ThresholdNotifier? = nil,
        thresholdProvider: @escaping @Sendable () async -> [Int] = { WarningThresholds.defaultValue }
    ) {
        self.providers = providers
        self.appState = appState
        self.clock = clock
        self.interval = Self.normalizedInterval(interval)
        self.wakeEvents = wakeEvents
        self.thresholdNotifier = thresholdNotifier
        self.thresholdProvider = thresholdProvider
    }

    public func start() {
        guard !isRunning else {
            return
        }

        isRunning = true
        pollGeneration &+= 1
        lifecycle.markRunning(generation: pollGeneration)
        startWakeTask()
        requestPoll(mode: .background)
    }

    public func stop() async {
        isRunning = false
        isPolling = false
        pendingPoll = false
        pendingPollMode = .background
        pollGeneration &+= 1
        lifecycle.markStopped(generation: pollGeneration)
        timerGeneration &+= 1
        timerTask?.cancel()
        pollTask?.cancel()
        wakeTask?.cancel()
        for task in thresholdEvaluationTasks.values {
            task.cancel()
        }
        timerTask = nil
        pollTask = nil
        wakeTask = nil
        thresholdEvaluationTasks.removeAll()
        resumeIdleWaiters()

        for provider in providers.values {
            if let stoppingProvider = provider as? any UsageProviderStopping {
                await stoppingProvider.stop()
            }
        }
    }

    public func shutdown() async {
        await stop()

        for provider in providers.values {
            if let shutdownProvider = provider as? any UsageProviderShuttingDown {
                await shutdownProvider.shutdown()
            }
        }
    }

    public func refreshNow() {
        // User-initiated: allowed to present a Keychain prompt so the user can
        // grant access after a token rotation reset the item's ACL.
        requestPoll(mode: .interactive)
    }

    public func waitUntilIdle() async {
        if !isPolling, thresholdEvaluationTasks.isEmpty {
            return
        }

        await withCheckedContinuation { continuation in
            idleWaiters.append(continuation)
        }
    }

    public func setPollingInterval(_ interval: TimeInterval) {
        self.interval = Self.normalizedInterval(interval)
        guard isRunning else {
            return
        }

        if isPolling {
            return
        }

        scheduleTimer()
    }

    private func startWakeTask() {
        guard let wakeEvents else {
            return
        }

        let stream = wakeEvents()
        wakeTask = Task { [stream] in
            for await _ in stream {
                if Task.isCancelled {
                    return
                }

                self.wakeDidFire()
            }
        }
    }

    private func wakeDidFire() {
        requestPoll(mode: .background)
    }

    private func requestPoll(mode: CredentialAccessMode) {
        guard isRunning else {
            return
        }

        cancelTimer()

        if isPolling {
            pendingPoll = true
            if mode == .interactive {
                pendingPollMode = .interactive
            }
            return
        }

        isPolling = true
        pollMode = mode
        let generation = pollGeneration
        pollTask = Task {
            await self.runPollChain(generation: generation)
        }
    }

    private func runPollChain(generation: UInt64) async {
        while isRunning, !Task.isCancelled {
            await runPollCycle(generation: generation)

            guard generation == pollGeneration else {
                return
            }

            if pendingPoll, isRunning, !Task.isCancelled {
                pendingPoll = false
                pollMode = pendingPollMode
                pendingPollMode = .background
                continue
            }

            isPolling = false
            pollTask = nil
            if isRunning, !Task.isCancelled {
                scheduleTimer()
            }
            resumeIdleWaiters()
            return
        }

        guard generation == pollGeneration else {
            return
        }

        isPolling = false
        pollTask = nil
        resumeIdleWaiters()
    }

    private func runPollCycle(generation: UInt64) async {
        let providers = providers
        let appState = appState
        let clock = clock
        let thresholdNotifier = thresholdNotifier
        let thresholdProvider = thresholdProvider
        let mode = pollMode
        let lastGeminiCompletion = lastGeminiCompletion

        await withTaskGroup(of: ProviderPollResult?.self) { group in
            for (providerID, provider) in providers {
                group.addTask {
                    if Task.isCancelled {
                        return nil
                    }

                    if await appState.isHidden(provider: providerID) {
                        return nil
                    }

                    let previous = await appState.previousUsage(provider: providerID)
                    if Task.isCancelled {
                        return nil
                    }

                    let attemptedAt = await clock.now
                    if providerID == .gemini, mode == .background,
                       let lastGeminiCompletion,
                       attemptedAt.timeIntervalSince(lastGeminiCompletion) < GeminiUsageProvider.backgroundInterval {
                        return nil
                    }
                    if Task.isCancelled {
                        return nil
                    }

                    let report = await provider.fetchReport(previous: previous, mode: mode)
                    if Task.isCancelled {
                        return nil
                    }

                    let completedAt = await clock.now
                    if Task.isCancelled {
                        return nil
                    }

                    return ProviderPollResult(
                        provider: providerID,
                        previousUsage: previous,
                        attemptedAt: attemptedAt,
                        state: report.state,
                        source: report.source,
                        chain: report.chain,
                        completedAt: completedAt
                    )
                }
            }

            for await result in group {
                guard let result else {
                    continue
                }

                guard isRunning, generation == pollGeneration, lifecycle.isCurrent(generation), !Task.isCancelled else {
                    continue
                }

                if result.provider == .gemini {
                    self.lastGeminiCompletion = result.completedAt
                }

                let lifecycle = lifecycle
                let didApply = await appState.recordRefreshAttemptAndApplyResult(
                    provider: result.provider,
                    attemptedAt: result.attemptedAt,
                    state: result.state,
                    completedAt: result.completedAt,
                    shouldApply: { lifecycle.isCurrent(generation) },
                    source: result.source,
                    chain: result.chain
                )
                guard didApply else {
                    continue
                }

                if case .fresh = result.state, let thresholdNotifier {
                    scheduleThresholdEvaluation(
                        notifier: thresholdNotifier,
                        lifecycle: lifecycle,
                        generation: generation,
                        appState: appState,
                        thresholdProvider: thresholdProvider,
                        previous: result.previousUsage,
                        provider: result.provider,
                        evaluatedAt: result.completedAt
                    )
                }
            }
        }
    }

    private func scheduleThresholdEvaluation(
        notifier: ThresholdNotifier,
        lifecycle: PollLifecycle,
        generation: UInt64,
        appState: AppState,
        thresholdProvider: @escaping @Sendable () async -> [Int],
        previous: ProviderUsage?,
        provider: ProviderID,
        evaluatedAt: Date
    ) {
        let taskID = UUID()
        thresholdEvaluationTasks[taskID] = Task {
            let thresholds = await thresholdProvider()
            guard lifecycle.isCurrent(generation), !Task.isCancelled else {
                self.thresholdEvaluationDidFinish(taskID)
                return
            }

            let latestState = await appState.providerState(for: provider)
            guard lifecycle.isCurrent(generation), !Task.isCancelled else {
                self.thresholdEvaluationDidFinish(taskID)
                return
            }

            let current: ProviderUsage?
            switch latestState {
            case let .fresh(usage, asOf: _):
                current = usage
            case let .stale(last: usage, reason: _):
                current = usage
            case .hidden, nil:
                current = nil
            }

            guard let current else {
                self.thresholdEvaluationDidFinish(taskID)
                return
            }

            await notifier.evaluate(
                previous: previous,
                current: current,
                provider: provider,
                thresholds: thresholds,
                at: evaluatedAt
            )
            self.thresholdEvaluationDidFinish(taskID)
        }
    }

    private func thresholdEvaluationDidFinish(_ taskID: UUID) {
        thresholdEvaluationTasks.removeValue(forKey: taskID)
        resumeIdleWaiters()
    }

    private func scheduleTimer() {
        guard isRunning else {
            return
        }

        timerGeneration &+= 1
        let generation = timerGeneration
        let interval = interval
        let clock = clock
        timerTask?.cancel()
        timerTask = Task {
            do {
                try await clock.sleep(for: interval)
                self.timerDidFire(generation: generation)
            } catch {}
        }
    }

    private func cancelTimer() {
        timerGeneration &+= 1
        timerTask?.cancel()
        timerTask = nil
    }

    private func timerDidFire(generation: UInt64) {
        guard isRunning, generation == timerGeneration else {
            return
        }

        timerTask = nil
        requestPoll(mode: .background)
    }

    private func resumeIdleWaiters() {
        guard !isPolling, thresholdEvaluationTasks.isEmpty else {
            return
        }

        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private static func normalizedInterval(_ interval: TimeInterval) -> TimeInterval {
        max(minimumInterval, interval)
    }
}

private struct ProviderPollResult: Sendable {
    let provider: ProviderID
    let previousUsage: ProviderUsage?
    let attemptedAt: Date
    let state: ProviderState
    let source: ProviderDataSource?
    let chain: [ProviderDataSourceStep]
    let completedAt: Date
}

private final class PollLifecycle: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var generation: UInt64 = 0

    func markRunning(generation: UInt64) {
        lock.withLock {
            self.running = true
            self.generation = generation
        }
    }

    func markStopped(generation: UInt64) {
        lock.withLock {
            self.running = false
            self.generation = generation
        }
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        lock.withLock {
            running && self.generation == generation
        }
    }
}

public enum UsageStatusTone: Equatable, Sendable {
    case normal
    case warning
    case critical
}

public enum ClaudeStatuslineCacheReadResult: Equatable, Sendable {
    case fresh(data: Data, usage: ProviderUsage, asOf: Date)
    /// Reading the cache is a purely local file operation, so its `reason` is
    /// narrowed to the three things that can actually go wrong here, and never
    /// blames a network that was never involved:
    /// `.credentialUnavailable` — no cache file (the statusline wrapper is not
    /// wired), `.parseFailure` — the file exists but isn't usable statusline
    /// JSON, `.networkError` — the file parsed but is older than `maximumAge`.
    /// The retrieval-chain UI phrases each of those per source.
    case stale(last: ProviderUsage?, reason: StaleReason, hint: String)
}

public protocol ClaudeStatuslineCacheReading: Sendable {
    func read(now: Date) throws -> ClaudeStatuslineCacheReadResult
}

public struct ClaudeStatuslineCacheReader: Sendable {
    private let cacheURL: URL
    private let maximumAge: TimeInterval
    private let parser: ClaudeStatuslineParser

    public init(
        cacheURL: URL,
        maximumAge: TimeInterval,
        parser: ClaudeStatuslineParser = ClaudeStatuslineParser()
    ) {
        self.cacheURL = cacheURL
        self.maximumAge = maximumAge
        self.parser = parser
    }

    public func read(now: Date) throws -> ClaudeStatuslineCacheReadResult {
        guard FileManager.default.fileExists(atPath: cacheURL.path) else {
            // No cache file at all — the statusline wrapper has never run here.
            // That is a missing source, not a network failure.
            return .stale(
                last: nil,
                reason: .credentialUnavailable,
                hint: Self.configureStatuslineHint
            )
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: cacheURL.path)
        let modifiedAt = attributes[.modificationDate] as? Date ?? .distantPast
        let data = try Data(contentsOf: cacheURL)
        let usage: ProviderUsage
        do {
            usage = try parser.parse(data)
        } catch UsageParsingError.parseFailure {
            return .stale(
                last: nil,
                reason: .parseFailure,
                hint: Self.configureStatuslineHint
            )
        }

        if now.timeIntervalSince(modifiedAt) > maximumAge {
            // Parsed fine, just too old to call fresh. This is the one reason
            // the cache reports as `.networkError`, which the chain UI phrases
            // as "Cache out of date" for this source.
            return .stale(
                last: usage,
                reason: .networkError,
                hint: Self.configureStatuslineHint
            )
        }

        return .fresh(data: data, usage: usage, asOf: modifiedAt)
    }

    private static let configureStatuslineHint =
        "Configure Claude Code statusline to write its cache."
}

extension ClaudeStatuslineCacheReader: ClaudeStatuslineCacheReading {}

public struct ClaudeUsageProvider: UsageProvider {
    private let credentialReader: any ClaudeCredentialReading
    private let cacheReader: any ClaudeStatuslineCacheReading
    private let transport: any HTTPTransport
    private let webSessionReader: (any ClaudeWebSessionReading)?
    private let webTransport: (any ClaudeWebTransporting)?
    private let parser: ClaudeUsageParser
    private let now: @Sendable () -> Date

    public init(
        credentialReader: any ClaudeCredentialReading,
        cacheReader: any ClaudeStatuslineCacheReading,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        webSessionReader: (any ClaudeWebSessionReading)? = nil,
        webTransport: (any ClaudeWebTransporting)? = nil,
        parser: ClaudeUsageParser = ClaudeUsageParser(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentialReader = credentialReader
        self.cacheReader = cacheReader
        self.transport = transport
        self.webSessionReader = webSessionReader
        self.webTransport = webTransport
        self.parser = parser
        self.now = now
    }

    // The claude.ai browser-cookie path runs first when wired: its session
    // outlives the OAuth token (~30 days vs <24 h), so it yields fresh data on
    // machines with no recent Claude Code activity. Any failure — no cookie,
    // Cloudflare challenge, expired session, unparseable body — falls back
    // silently to the OAuth API path, which then falls back to the statusline
    // cache. The web path never surfaces its own failure reason.
    //
    // Both remaining paths differ only in the keychain layer, where a
    // `.background` read fails silently instead of presenting a prompt
    // (kSecUseAuthenticationUIFail), degrading to the statusline-cache fallback.
    public func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState {
        await fetchReport(previous: previous, mode: mode).state
    }

    public func fetchReport(
        previous: ProviderUsage?,
        mode: CredentialAccessMode
    ) async -> ProviderFetchReport {
        var chain: [ProviderDataSourceStep] = []

        guard !Task.isCancelled else {
            return ProviderFetchReport(state: .stale(last: previous, reason: .networkError), chain: chain)
        }

        switch await fetchFromWebSession(mode: mode) {
        case let .fresh(usage, asOf):
            chain.append(ProviderDataSourceStep(.claudeWebSession, .used))
            return ProviderFetchReport(state: .fresh(usage, asOf: asOf), chain: chain)
        case let .failed(webReason):
            // Recorded for the chain UI only. The web path fails *silently* by
            // design (CLAUDE.md): this reason is never surfaced as the
            // provider's `StaleReason` — the OAuth path's reason still wins.
            chain.append(ProviderDataSourceStep(.claudeWebSession, .failed(webReason)))
        case .notAttempted:
            break
        }

        // Cancellation is not a web-session failure: do not turn a stopped
        // refresh into a Keychain read or cache lookup in the fallback chain.
        guard !Task.isCancelled else {
            return ProviderFetchReport(state: .stale(last: previous, reason: .networkError), chain: chain)
        }

        switch await fetchFromAPI(mode: mode) {
        case let .fresh(usage, asOf):
            chain.append(ProviderDataSourceStep(.claudeOAuthAPI, .used))
            return ProviderFetchReport(state: .fresh(usage, asOf: asOf), chain: chain)
        case let .stale(apiReason):
            chain.append(ProviderDataSourceStep(.claudeOAuthAPI, .failed(apiReason)))
            return fallbackReport(apiReason: apiReason, previous: previous, chain: chain)
        }
    }

    /// Outcome of the claude.ai browser-cookie path. `failed` carries the reason
    /// purely so the chain UI can name what went wrong; the caller must not
    /// promote it to the provider's surfaced stale reason.
    private enum WebOutcome {
        case notAttempted
        case fresh(ProviderUsage, asOf: Date)
        case failed(StaleReason)
    }

    private func fetchFromWebSession(mode: CredentialAccessMode) async -> WebOutcome {
        guard let webSessionReader, let webTransport else { return .notAttempted }
        let sessions: [ClaudeWebSession]
        if let candidateReader = webSessionReader as? any ClaudeWebSessionCandidateReading {
            sessions = (try? candidateReader.readSessions(mode: mode)) ?? []
        } else if let session = try? webSessionReader.readSession(mode: mode) {
            sessions = [session]
        } else {
            sessions = []
        }

        guard !sessions.isEmpty else { return .failed(.credentialUnavailable) }

        var lastReason = StaleReason.networkError
        for session in sessions {
            do {
                let response = try await webTransport.fetchUsage(session: session)
                let usage = try parser.parse(response.data)
                return .fresh(usage, asOf: response.receivedAt)
            } catch {
                if Task.isCancelled { return .notAttempted }
                lastReason = Self.webStaleReason(for: error)
            }
        }
        return .failed(lastReason)
    }

    private static func webStaleReason(for error: any Error) -> StaleReason {
        if let transportError = error as? ClaudeWebTransportError {
            switch transportError {
            case .sessionExpired:
                return .sessionExpired
            case .parseFailure:
                return .parseFailure
            case .network, .notFound:
                return .networkError
            }
        }

        if error is UsageParsingError {
            return .parseFailure
        }

        return .networkError
    }

    private enum APIOutcome {
        case fresh(ProviderUsage, asOf: Date)
        case stale(StaleReason)
    }

    private func fetchFromAPI(mode: CredentialAccessMode) async -> APIOutcome {
        let credential: ClaudeCredential
        do {
            switch try credentialReader.read(mode: mode) {
            case let .fresh(freshCredential):
                credential = freshCredential
            case let .stale(reason):
                return .stale(reason)
            }
        } catch {
            return .stale(.credentialUnavailable)
        }

        do {
            let (data, response) = try await transport.send(Self.usageRequest(for: credential))
            guard response.statusCode == 200 else {
                return .stale(staleReason(forHTTPStatusCode: response.statusCode))
            }

            return .fresh(try parser.parse(data), asOf: now())
        } catch UsageParsingError.parseFailure {
            return .stale(.parseFailure)
        } catch {
            return .stale(.networkError)
        }
    }

    // The API's failure reason wins over the cache's: the API is the primary
    // path and its reason is more actionable (tokenExpired -> run Claude Code,
    // which also refreshes the statusline cache).
    private func fallbackReport(
        apiReason: StaleReason,
        previous: ProviderUsage?,
        chain: [ProviderDataSourceStep]
    ) -> ProviderFetchReport {
        var chain = chain
        guard let cacheResult = try? cacheReader.read(now: now()) else {
            // A throwing read is a local I/O failure (the file vanished between
            // the existence check and the read, or is unreadable) — the cache
            // could not be obtained, which is not a network failure either.
            chain.append(ProviderDataSourceStep(.claudeStatuslineCache, .failed(.credentialUnavailable)))
            return ProviderFetchReport(state: .stale(last: previous, reason: apiReason), chain: chain)
        }

        switch cacheResult {
        case let .fresh(data: _, usage: usage, asOf: asOf):
            // The cache — not the API — is what actually produced these numbers.
            chain.append(ProviderDataSourceStep(.claudeStatuslineCache, .used))
            return ProviderFetchReport(state: .fresh(usage, asOf: asOf), chain: chain)
        case let .stale(last: last, reason: cacheReason, hint: _):
            // Like the web step, the cache's own reason is chain-only: the
            // surfaced reason stays the API's, which is the more actionable one.
            chain.append(ProviderDataSourceStep(.claudeStatuslineCache, .failed(cacheReason)))
            return ProviderFetchReport(state: .stale(last: last ?? previous, reason: apiReason), chain: chain)
        }
    }

    private static func usageRequest(for credential: ClaudeCredential) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("AIUsageBar/\(UsageCore.version)", forHTTPHeaderField: "User-Agent")

        return request
    }
}

public struct ClaudeCredential: Equatable, Sendable {
    public let accessToken: String
    public let expiresAt: Date

    public init(accessToken: String, expiresAt: Date) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
    }
}

public struct ClaudeCredentialParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> ClaudeCredential {
        do {
            let stored = try JSONDecoder().decode(ClaudeStoredCredential.self, from: data)
            guard stored.claudeAiOauth.hasUsableAccessToken else {
                throw UsageParsingError.parseFailure
            }

            return ClaudeCredential(
                accessToken: stored.claudeAiOauth.accessToken,
                expiresAt: Date(timeIntervalSince1970: stored.claudeAiOauth.expiresAt / 1000)
            )
        } catch {
            throw UsageParsingError.parseFailure
        }
    }
}

public struct CodexCredential: Equatable, Sendable {
    public let accessToken: String
    public let accountID: String?
    public let expiresAt: Date

    public init(accessToken: String, accountID: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.accountID = accountID
        self.expiresAt = expiresAt
    }
}

public struct CodexCredentialParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> CodexCredential {
        do {
            let stored = try JSONDecoder().decode(CodexStoredCredential.self, from: data)
            guard stored.tokens.hasRequiredValues else {
                throw UsageParsingError.parseFailure
            }

            return CodexCredential(
                accessToken: stored.tokens.accessToken,
                accountID: stored.tokens.normalizedAccountID,
                expiresAt: try expiryDate(fromJWT: stored.tokens.accessToken)
            )
        } catch {
            throw UsageParsingError.parseFailure
        }
    }
}

public enum CredentialIdentifier: Hashable, Sendable {
    case claude
    case codex
}

public enum CredentialStoreReadError: Error, Equatable, Sendable {
    case unavailable
}

public protocol CredentialStore: Sendable {
    func read(_ credential: CredentialIdentifier, mode: CredentialAccessMode) throws -> Data?
}

public extension CredentialStore {
    /// Convenience defaulting to the prompt-safe `.background` mode.
    func read(_ credential: CredentialIdentifier) throws -> Data? {
        try read(credential, mode: .background)
    }
}

public enum ClaudeCredentialReadResult: Equatable, Sendable {
    case fresh(ClaudeCredential)
    case stale(reason: StaleReason)
}

public protocol ClaudeCredentialReading: Sendable {
    func read(mode: CredentialAccessMode) throws -> ClaudeCredentialReadResult
}

public extension ClaudeCredentialReading {
    /// Convenience defaulting to the prompt-safe `.background` mode.
    func read() throws -> ClaudeCredentialReadResult {
        try read(mode: .background)
    }
}

public struct ClaudeCredentialReader: Sendable {
    private let store: any CredentialStore
    private let fallbackStore: (any CredentialStore)?
    private let parser: ClaudeCredentialParser
    private let now: @Sendable () -> Date

    public init(
        store: any CredentialStore,
        fallbackStore: (any CredentialStore)? = nil,
        parser: ClaudeCredentialParser = ClaudeCredentialParser(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.store = store
        self.fallbackStore = fallbackStore
        self.parser = parser
        self.now = now
    }

    public func read(mode: CredentialAccessMode) throws -> ClaudeCredentialReadResult {
        let data: Data?
        do {
            data = try store.read(.claude, mode: mode)
        } catch {
            return fallingBack(from: .stale(reason: .credentialUnavailable), mode: mode)
        }

        let primary = evaluate(data)
        if case .fresh = primary {
            return primary
        }

        return fallingBack(from: primary, mode: mode)
    }

    // A present credentials file is the stronger evidence of CLI state (the
    // Keychain item may hold only mcpOAuth entries on Claude Code 2.1.x), so a
    // readable file's verdict wins over the Keychain's. An absent or unreadable
    // file proves nothing and keeps the Keychain's reason.
    private func fallingBack(from primary: ClaudeCredentialReadResult, mode: CredentialAccessMode) -> ClaudeCredentialReadResult {
        guard
            let fallbackStore,
            let data = try? fallbackStore.read(.claude, mode: mode)
        else {
            return primary
        }

        return evaluate(data)
    }

    private func evaluate(_ data: Data?) -> ClaudeCredentialReadResult {
        guard let data else {
            // Mirrors the Codex mapping: "no credential" and "expired
            // credential" have the same user remedy — run the CLI.
            return .stale(reason: .tokenExpired)
        }

        // The parser maps every failure to UsageParsingError.parseFailure.
        guard let credential = try? parser.parse(data) else {
            return .stale(reason: .parseFailure)
        }

        guard credential.expiresAt > now() else {
            return .stale(reason: .tokenExpired)
        }

        return .fresh(credential)
    }
}

extension ClaudeCredentialReader: ClaudeCredentialReading {}

public enum CodexCredentialReadResult: Equatable, Sendable {
    case fresh(CodexCredential)
    case stale(reason: StaleReason)
}

public protocol CodexCredentialReading: Sendable {
    func read(mode: CredentialAccessMode) throws -> CodexCredentialReadResult
}

public extension CodexCredentialReading {
    /// Convenience defaulting to the prompt-safe `.background` mode.
    func read() throws -> CodexCredentialReadResult {
        try read(mode: .background)
    }
}

public struct CodexCredentialReader: Sendable {
    private let store: any CredentialStore
    private let parser: CodexCredentialParser
    private let now: @Sendable () -> Date

    public init(
        store: any CredentialStore,
        parser: CodexCredentialParser = CodexCredentialParser(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.store = store
        self.parser = parser
        self.now = now
    }

    public func read(mode: CredentialAccessMode) throws -> CodexCredentialReadResult {
        let data: Data?
        do {
            data = try store.read(.codex, mode: mode)
        } catch CredentialStoreReadError.unavailable {
            return .stale(reason: .credentialUnavailable)
        } catch {
            return .stale(reason: .credentialUnavailable)
        }

        guard let data else {
            return .stale(reason: .credentialUnavailable)
        }

        let credential: CodexCredential
        do {
            credential = try parser.parse(data)
        } catch UsageParsingError.parseFailure {
            return .stale(reason: .parseFailure)
        }

        guard credential.expiresAt > now() else {
            return .stale(reason: .tokenExpired)
        }

        return .fresh(credential)
    }
}

extension CodexCredentialReader: CodexCredentialReading {}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        return (data, httpResponse)
    }
}

public struct CodexUsageProvider: UsageProvider {
    private let credentialReader: any CodexCredentialReading
    private let transport: any HTTPTransport
    private let appServerReader: (any CodexAppServerUsageReading)?
    private let parser: CodexUsageParser
    private let now: @Sendable () -> Date

    public init(
        credentialReader: any CodexCredentialReading,
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        appServerReader: (any CodexAppServerUsageReading)? = nil,
        parser: CodexUsageParser = CodexUsageParser(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.credentialReader = credentialReader
        self.transport = transport
        self.appServerReader = appServerReader
        self.parser = parser
        self.now = now
    }

    public func fetch(previous: ProviderUsage?, mode: CredentialAccessMode) async -> ProviderState {
        await fetchReport(previous: previous, mode: mode).state
    }

    public func fetchReport(
        previous: ProviderUsage?,
        mode: CredentialAccessMode
    ) async -> ProviderFetchReport {
        let credential: CodexCredential
        do {
            switch try credentialReader.read(mode: mode) {
            case let .fresh(freshCredential):
                credential = freshCredential
            case let .stale(reason):
                guard reason == .credentialUnavailable else {
                    let state = ProviderState.stale(last: previous, reason: reason)
                    return ProviderFetchReport(
                        state: state,
                        chain: [ProviderDataSourceStep(.codexAPI, .failed(reason))]
                    )
                }
                return await appServerFallback(previous: previous)
            }
        } catch {
            return await appServerFallback(previous: previous)
        }

        let state = await fetchAuthenticatedState(previous: previous, credential: credential)
        return ProviderFetchReport(
            state: state,
            chain: [ProviderDataSourceStep.singlePath(.codexAPI, state: state)]
        )
    }

    private func appServerFallback(previous: ProviderUsage?) async -> ProviderFetchReport {
        let originalReason = StaleReason.credentialUnavailable
        let primaryStep = ProviderDataSourceStep(.codexAPI, .failed(originalReason))
        guard let appServerReader else {
            return ProviderFetchReport(
                state: .stale(last: previous, reason: originalReason),
                chain: [primaryStep]
            )
        }

        switch await appServerReader.readUsage() {
        case let .fresh(usage):
            return ProviderFetchReport(
                state: .fresh(usage, asOf: now()),
                chain: [primaryStep, ProviderDataSourceStep(.codexAppServer, .used)]
            )
        case let .stale(reason):
            return ProviderFetchReport(
                state: .stale(last: previous, reason: originalReason),
                chain: [primaryStep, ProviderDataSourceStep(.codexAppServer, .failed(reason))]
            )
        }
    }

    private func fetchAuthenticatedState(
        previous: ProviderUsage?,
        credential: CodexCredential
    ) async -> ProviderState {
        do {
            let (data, response) = try await transport.send(Self.usageRequest(for: credential))
            guard response.statusCode == 200 else {
                return .stale(last: previous, reason: staleReason(forHTTPStatusCode: response.statusCode))
            }

            return .fresh(try parser.parse(data), asOf: now())
        } catch UsageParsingError.parseFailure {
            return .stale(last: previous, reason: .parseFailure)
        } catch {
            return .stale(last: previous, reason: .networkError)
        }
    }

    private static func usageRequest(for credential: CodexCredential) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("AIUsageBar/\(UsageCore.version)", forHTTPHeaderField: "User-Agent")
        if let accountID = credential.accountID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        return request
    }

    public func stop() async {
        await appServerReader?.stop()
    }

    public func shutdown() async {
        await appServerReader?.shutdown()
    }
}

extension CodexUsageProvider: UsageProviderStopping {}
extension CodexUsageProvider: UsageProviderShuttingDown {}

// Both Keychain prompt-suppressors `KeychainCredentialStore` relies on are
// deprecated — `SecKeychainSetUserInteractionAllowed` (macOS 10.10) and
// `kSecUseAuthenticationUIFail` (macOS 11.0) — yet they remain the only APIs that
// suppress the legacy ACL and partition-id prompts a background poll must avoid; the
// suggested replacement (`LAContext.interactionNotAllowed`) does not cover the
// partition-id prompt (see `read(_:mode:)`). We keep using them deliberately and
// confine the deprecation to this one type: the witnesses below are marked
// deprecated, which silences the references to the legacy symbols, and callers reach
// them through the protocol so protocol dispatch keeps the deprecation from
// resurfacing at each call site.
private protocol LegacyKeychainInteraction: Sendable {
    func setUserInteractionAllowed(_ allowed: Bool) -> OSStatus
    var suppressAuthenticationUIValue: CFString { get }
}

private struct SystemLegacyKeychainInteraction: LegacyKeychainInteraction {
    @available(macOS, deprecated: 10.10)
    func setUserInteractionAllowed(_ allowed: Bool) -> OSStatus {
        SecKeychainSetUserInteractionAllowed(allowed)
    }

    @available(macOS, deprecated: 11.0)
    var suppressAuthenticationUIValue: CFString {
        kSecUseAuthenticationUIFail
    }
}

private let legacyKeychainInteraction: any LegacyKeychainInteraction = SystemLegacyKeychainInteraction()

public struct KeychainCredentialStore: CredentialStore {
    public typealias CopyMatching = @Sendable (
        CFDictionary,
        UnsafeMutablePointer<CFTypeRef?>?
    ) -> OSStatus

    /// Toggles process-wide legacy-Keychain user interaction. Injectable so tests
    /// can observe the call without touching the real security subsystem.
    public typealias SetUserInteractionAllowed = @Sendable (Bool) -> OSStatus

    private let accountResolver: @Sendable (CredentialIdentifier) -> String?
    private let copyMatching: CopyMatching
    // `nil` means "use the real SecKeychain toggle"; tests inject a spy.
    private let setUserInteractionAllowedOverride: SetUserInteractionAllowed?

    public init() {
        self.accountResolver = Self.defaultAccount(for:)
        self.copyMatching = SecItemCopyMatching
        self.setUserInteractionAllowedOverride = nil
    }

    public init(
        copyMatching: @escaping CopyMatching,
        setUserInteractionAllowed: SetUserInteractionAllowed? = nil
    ) {
        self.accountResolver = Self.defaultAccount(for:)
        self.copyMatching = copyMatching
        self.setUserInteractionAllowedOverride = setUserInteractionAllowed
    }

    init(codexHomePath: String, copyMatching: @escaping CopyMatching) {
        self.accountResolver = { _ in codexKeychainAccount(codexHomePath: codexHomePath) }
        self.copyMatching = copyMatching
        self.setUserInteractionAllowedOverride = nil
    }

    public init(
        accountResolver: @escaping @Sendable (CredentialIdentifier) -> String?,
        copyMatching: @escaping CopyMatching = SecItemCopyMatching
    ) {
        self.accountResolver = accountResolver
        self.copyMatching = copyMatching
        self.setUserInteractionAllowedOverride = nil
    }

    public func read(_ credential: CredentialIdentifier, mode: CredentialAccessMode) throws -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: credential.keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        if let account = accountResolver(credential) {
            query[kSecAttrAccount as String] = account
        }

        // Background polls must never present a Keychain prompt. This item can
        // raise two DIFFERENT legacy prompts, each needing its own guard:
        //
        //  1. Trusted-application ACL prompt — suppressed by
        //     `kSecUseAuthenticationUIFail` on the query below.
        //  2. Partition-id password prompt — appears when the app's Team ID is
        //     absent from the item's partition list. Claude Code refreshes its
        //     OAuth token by shelling out to `/usr/bin/security`, whose write
        //     resets the partition list to `apple-tool:`, dropping the
        //     `teamid:<app>` entry that a prior "Always Allow" had added. On the
        //     next poll the partition check fails and macOS asks for the login
        //     password. `kSecUseAuthenticationUIFail` does NOT suppress this
        //     prompt (verified empirically: a UIFail read of a partition-mismatched
        //     item still pops the dialog). The only reliable suppressor is
        //     disabling legacy-Keychain UI process-wide, which makes the blocked
        //     read fail fast (errSecAuthFailed) so the provider degrades to its
        //     statusline-cache/file fallback silently.
        //
        // Interactive reads (manual refresh) re-enable UI so the user can act.
        // The toggle is process-global, but the poller runs one cycle at a time
        // and every provider in a cycle shares the same mode, so concurrent reads
        // never disagree on the value.
        _ = setUserInteractionAllowed(mode == .interactive)

        if mode == .background {
            query[kSecUseAuthenticationUI as String] = legacyKeychainInteraction.suppressAuthenticationUIValue
        }

        var item: CFTypeRef?
        let status = copyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw CredentialStoreReadError.unavailable
        }

        return item as? Data
    }

    /// Resolves to the injected spy in tests, else the real SecKeychain toggle.
    private var setUserInteractionAllowed: SetUserInteractionAllowed {
        setUserInteractionAllowedOverride ?? Self.systemSetUserInteractionAllowed
    }

    // Default for the injectable toggle: the real SecKeychain call, reached through
    // `LegacyKeychainInteraction` so its deprecation stays confined to that type.
    private static let systemSetUserInteractionAllowed: SetUserInteractionAllowed = { allowed in
        legacyKeychainInteraction.setUserInteractionAllowed(allowed)
    }

    private static func defaultAccount(for credential: CredentialIdentifier) -> String? {
        switch credential {
        case .claude:
            // The Claude Code item is unique per service; matching by service
            // alone stays robust to whatever account string Claude Code writes.
            return nil
        case .codex:
            return codexKeychainAccount(codexHomePath: defaultCodexHomePath())
        }
    }
}

/// Read-only access to Claude Code's on-disk credentials file
/// (`${CLAUDE_CONFIG_DIR:-~/.claude}/.credentials.json`), the fallback source
/// when the Keychain item can't produce a usable credential (e.g. Claude Code
/// versions that keep only `mcpOAuth` state in the Keychain).
public struct ClaudeCredentialsFileStore: CredentialStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Resolves Claude Code's config directory the way the CLI does:
    /// `$CLAUDE_CONFIG_DIR` when set, else `~/.claude`.
    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        let configDirectory: URL
        if let path = environment["CLAUDE_CONFIG_DIR"], !path.isEmpty {
            configDirectory = URL(fileURLWithPath: path)
        } else {
            configDirectory = homeDirectory.appendingPathComponent(".claude")
        }
        self.init(fileURL: configDirectory.appendingPathComponent(".credentials.json"))
    }

    public func read(_ credential: CredentialIdentifier, mode: CredentialAccessMode) throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            // Mirrors the Keychain store's errSecItemNotFound mapping: an absent
            // credential is "no data", not an access failure.
            return nil
        } catch {
            throw CredentialStoreReadError.unavailable
        }
    }
}

public func tone(for usage: ProviderUsage, warningThreshold: Int = 20) -> UsageStatusTone {
    let remaining = [
        usage.fiveHour.percentRemaining,
        usage.weekly.percentRemaining,
        usage.monthly?.percentRemaining,
    ]
        .compactMap { $0 }
        .min() ?? 100
    if remaining < 5 {
        return .critical
    }

    if remaining < warningThreshold {
        return .warning
    }

    return .normal
}

public struct OpenCodeGoUsageParser: Sendable {
    public init() {}

    public func parse(_ data: Data, now: Date) throws -> ProviderUsage {
        guard let text = String(data: data, encoding: .utf8), !Self.looksSignedOut(text) else {
            throw UsageParsingError.parseFailure
        }

        let rolling = try Self.window(named: "rollingUsage", in: text, now: now, required: true)
        let weekly = try Self.window(named: "weeklyUsage", in: text, now: now, required: false)
        let monthly = try Self.window(named: "monthlyUsage", in: text, now: now, required: false)
        guard let rolling else {
            throw UsageParsingError.parseFailure
        }

        // The billing record on the same page belongs to
        // OpenCodeCreditsParser; Go surfaces only its windows so the balance
        // has a single owner. The `window(named:)` validation below still
        // exempts the record's plain-number `monthlyUsage` key.
        return ProviderUsage(
            fiveHour: rolling,
            weekly: weekly ?? UsageWindow(percentRemaining: nil, resetsAt: nil),
            monthly: monthly
        )
    }

    private static func window(
        named name: String,
        in text: String,
        now: Date,
        required: Bool
    ) throws -> UsageWindow? {
        let number = #"[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?"#
        let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name)
            + #"\s*:\s*\$R\[\d+\]\s*=\s*\{[^}]*\bresetInSec\s*:\s*("#
            + number + #")\s*,[^}]*\busagePercent\s*:\s*("# + number + #")[^}]*\}"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)

        // Fixture-backed contract: an optional window may be omitted, but a
        // named value in any unobserved shape is drift and must not be guessed
        // at. Validate every occurrence so a canonical window cannot mask an
        // altered duplicate. The sole collision is the fixture-backed billing
        // record's plain-number `monthlyUsage`.
        if try Self.hasUnexpectedNamedWindowValue(
            name,
            in: text,
            validWindowLocations: Set(matches.map { $0.range.location })
        ) {
            throw UsageParsingError.parseFailure
        }

        guard let match = matches.first else {
            if required {
                throw UsageParsingError.parseFailure
            }
            return nil
        }
        guard let resetRange = Range(match.range(at: 1), in: text),
              let percentRange = Range(match.range(at: 2), in: text),
              let reset = Double(text[resetRange]), reset.isFinite, reset >= 0,
              let usedPercent = Double(text[percentRange]), usedPercent.isFinite
        else {
            throw UsageParsingError.parseFailure
        }

        return UsageWindow(
            percentRemaining: percentRemaining(fromUsedPercentage: usedPercent),
            resetsAt: now.addingTimeInterval(reset)
        )
    }

    private static func hasUnexpectedNamedWindowValue(
        _ name: String,
        in text: String,
        validWindowLocations: Set<Int>
    ) throws -> Bool {
        let namedPattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*:"#
        let namedRegex = try NSRegularExpression(pattern: namedPattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let namedMatches = namedRegex.matches(in: text, range: range)
        guard !namedMatches.isEmpty else {
            return false
        }

        // The observed billing record is a Seroval object beginning with
        // `{customerID:…}` and names its own `monthlyUsage` field. Capture only
        // that key. The gap stops at the record's closing `}` so a record that
        // omits the field cannot lend its exemption to a sibling object, and —
        // since the observed field precedes any nested Seroval assignment —
        // also at a new assignment or line. Broader layouts require a new
        // fixture-backed contract. Billing-value drift at the observed field
        // must never make otherwise valid Go windows stale; the record itself
        // is parsed — and strictly validated — by OpenCodeCreditsParser.
        let billingPattern = #"\{customerID:(?:\"[^\"]+\"|null)(?:(?!\$R\[\d+\]\s*=)[^}\r\n])*?(\bmonthlyUsage\s*:)"#
        let billingUsageRanges: [NSRange]
        if name == "monthlyUsage" {
            let billingRegex = try NSRegularExpression(pattern: billingPattern)
            billingUsageRanges = billingRegex.matches(in: text, range: range).map { $0.range(at: 1) }
        } else {
            billingUsageRanges = []
        }
        return namedMatches.contains { namedMatch in
            !validWindowLocations.contains(namedMatch.range.location)
                && !billingUsageRanges.contains { NSLocationInRange(namedMatch.range.location, $0) }
        }
    }

    private static func looksSignedOut(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("/auth/authorize") || lower.contains(">sign in<")
    }
}

public struct ClaudeStatuslineParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> ProviderUsage {
        do {
            let statusline = try JSONDecoder().decode(ClaudeStatuslineResponse.self, from: data)

            return ProviderUsage(
                fiveHour: usageWindow(
                    usedPercentage: statusline.rateLimits.fiveHour.usedPercentage,
                    resetAt: statusline.rateLimits.fiveHour.resetsAt
                ),
                weekly: usageWindow(
                    usedPercentage: statusline.rateLimits.sevenDay.usedPercentage,
                    resetAt: statusline.rateLimits.sevenDay.resetsAt
                )
            )
        } catch {
            throw UsageParsingError.parseFailure
        }
    }
}

public struct ClaudeUsageParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> ProviderUsage {
        do {
            let response = try JSONDecoder().decode(ClaudeUsageResponse.self, from: data)

            return ProviderUsage(
                fiveHour: try usageWindow(from: response.fiveHour),
                weekly: try usageWindow(from: response.sevenDay),
                fable: fableWindow(from: response.limits)
            )
        } catch {
            throw UsageParsingError.parseFailure
        }
    }

    private func usageWindow(from window: ClaudeUsageResponseWindow?) throws -> UsageWindow {
        guard let window else {
            // Lapsed window: nothing used, and no reset exists until usage
            // opens the next window.
            return UsageWindow(percentRemaining: 100, resetsAt: nil)
        }

        guard let resetsAt = claudeUsageResetDate(from: window.resetsAt) else {
            throw UsageParsingError.parseFailure
        }

        return UsageWindow(
            percentRemaining: percentRemaining(fromUsedPercentage: window.utilization),
            resetsAt: resetsAt
        )
    }

    // The Fable weekly limit arrives as a model-scoped entry in `limits`, not a
    // top-level window. A missing/unparseable reset degrades to nil (shown as
    // "reset unknown") rather than dropping the whole window.
    private func fableWindow(from limits: [FailableDecodable<ClaudeUsageLimit>]?) -> UsageWindow? {
        guard let limit = limits?.compactMap(\.value).first(where: {
            $0.scope?.model?.displayName?.caseInsensitiveCompare("Fable") == .orderedSame
        }) else {
            return nil
        }

        return UsageWindow(
            percentRemaining: percentRemaining(fromUsedPercentage: limit.percent),
            resetsAt: limit.resetsAt.flatMap(claudeUsageResetDate(from:))
        )
    }
}

public struct CodexUsageParser: Sendable {
    public init() {}

    public func parse(_ data: Data) throws -> ProviderUsage {
        do {
            let response = try JSONDecoder().decode(CodexUsageResponse.self, from: data)
            // Weekly stays required. Prefer secondary when it is not itself the
            // 5-hour window (legacy: primary=5h, secondary=weekly). Else use
            // primary only when it is weekly-shaped (Jul 2026: primary has
            // limit_window_seconds 604800 and secondary is null). A 5-hour
            // window (18000s) is optional: show it beside weekly, and omit the
            // slot when the payload has none. A 5h-only primary is still a
            // parse failure so it cannot be misreported as weekly.
            guard let weeklyWindow = response.rateLimit.weeklyWindow else {
                throw UsageParsingError.parseFailure
            }

            return ProviderUsage(
                fiveHour: response.rateLimit.fiveHourWindow.map(usageWindow(codexWindow:))
                    ?? UsageWindow(percentRemaining: nil, resetsAt: nil),
                weekly: usageWindow(codexWindow: weeklyWindow)
            )
        } catch {
            throw UsageParsingError.parseFailure
        }
    }
}

public enum CountdownFormatter {
    public static func format(
        resetAt: Date,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        let remainingSeconds = resetAt.timeIntervalSince(now)
        if remainingSeconds <= 0 {
            return "resetting..."
        }

        if remainingSeconds >= 24 * 60 * 60 {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.timeZone = calendar.timeZone

            // Beyond a week the weekday name repeats, so it can't say which week the
            // reset lands in — show the calendar-day count instead.
            if remainingSeconds > 7 * 24 * 60 * 60 {
                let days = calendar.dateComponents(
                    [.day],
                    from: calendar.startOfDay(for: now),
                    to: calendar.startOfDay(for: resetAt)
                ).day ?? 0
                formatter.dateFormat = "h:mm a"

                let unit = days == 1 ? "day" : "days"
                return "resets in \(days) \(unit) \(formatter.string(from: resetAt))"
            }

            formatter.dateFormat = "EEE h:mm a"

            return "resets \(formatter.string(from: resetAt))"
        }

        let remainingMinutes = max(0, Int(remainingSeconds / 60))
        let hours = remainingMinutes / 60
        let minutes = remainingMinutes % 60

        return "resets in \(hours)h \(minutes)m"
    }
}

public struct MenuBarTitleSegment: Equatable, Sendable {
    public let provider: ProviderID
    public let value: String
    public let isStale: Bool

    public init(provider: ProviderID, value: String, isStale: Bool) {
        self.provider = provider
        self.value = value
        self.isStale = isStale
    }
}

public enum MenuBarTitleFormatter {
    public static func segments(_ states: [ProviderID: ProviderState]) -> [MenuBarTitleSegment] {
        ProviderID.allCases.compactMap { provider -> MenuBarTitleSegment? in
            guard let state = states[provider] else {
                if Self.defaultHiddenProviders.contains(provider) {
                    return nil
                }
                return MenuBarTitleSegment(
                    provider: provider,
                    value: remainingPlaceholder(for: provider),
                    isStale: false
                )
            }

            switch state {
            case let .fresh(usage, _):
                return MenuBarTitleSegment(
                    provider: provider,
                    value: usage.remainingDisplay(for: provider),
                    isStale: false
                )
            case let .stale(last: usage?, reason: _):
                return MenuBarTitleSegment(
                    provider: provider,
                    value: usage.remainingDisplay(for: provider),
                    isStale: true
                )
            case .stale(last: nil, reason: _):
                return MenuBarTitleSegment(
                    provider: provider,
                    value: remainingPlaceholder(for: provider),
                    isStale: provider == .gemini
                )
            case .hidden:
                return nil
            }
        }
    }

    public static func format(_ states: [ProviderID: ProviderState]) -> AttributedString {
        let segments = segments(states).map { segment in
            let prefix = segment.isStale ? "~" : ""
            return "\(segment.provider.symbol) \(prefix)\(segment.value)"
        }

        return AttributedString(segments.joined(separator: "  "))
    }

    /// Providers that ship hidden and don't render a placeholder until they
    /// report at least once. The Settings tab lists them as `Off`; the menu bar
    /// title skips them entirely.
    private static let defaultHiddenProviders: Set<ProviderID> = ProviderID.defaultHiddenProviders
}

private struct ClaudeStatuslineResponse: Decodable {
    let rateLimits: ClaudeStatuslineRateLimits

    enum CodingKeys: String, CodingKey {
        case rateLimits = "rate_limits"
    }
}

private struct ClaudeStatuslineRateLimits: Decodable {
    let fiveHour: ClaudeStatuslineWindow
    let sevenDay: ClaudeStatuslineWindow

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }
}

private struct ClaudeStatuslineWindow: Decodable {
    // Claude Code computes this as a float; whole values serialize as ints
    // but floating-point noise (7.000000000000001) must still decode.
    let usedPercentage: Double
    let resetsAt: TimeInterval

    enum CodingKeys: String, CodingKey {
        case usedPercentage = "used_percentage"
        case resetsAt = "resets_at"
    }
}

private struct ClaudeUsageResponse: Decodable {
    // A window that saw no usage lapses to an explicit null (a five-hour
    // window closes after an idle night); decode it as absent rather than
    // failing the whole response.
    let fiveHour: ClaudeUsageResponseWindow?
    let sevenDay: ClaudeUsageResponseWindow?
    // Lossy: a malformed or restructured limit entry (e.g. a future non-Fable
    // limit missing `percent`) must not fail the whole decode and strand the
    // valid five_hour/seven_day windows in a parseFailure.
    let limits: [FailableDecodable<ClaudeUsageLimit>]?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case limits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A body carrying neither window key (an error payload, `{}`) is not
        // a usage response; treating it as "all windows lapsed" would render
        // 100% remaining from garbage. An explicit null still counts as
        // present: the key marks the body as a genuine usage response.
        guard container.contains(.fiveHour) || container.contains(.sevenDay) else {
            throw DecodingError.keyNotFound(CodingKeys.fiveHour, DecodingError.Context(
                codingPath: container.codingPath,
                debugDescription: "response has no usage window keys"
            ))
        }

        fiveHour = try container.decodeIfPresent(ClaudeUsageResponseWindow.self, forKey: .fiveHour)
        sevenDay = try container.decodeIfPresent(ClaudeUsageResponseWindow.self, forKey: .sevenDay)
        limits = try container.decodeIfPresent([FailableDecodable<ClaudeUsageLimit>].self, forKey: .limits)
    }
}

// Decodes each array element independently: an element that fails becomes nil
// instead of throwing out of the enclosing container.
private struct FailableDecodable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private struct ClaudeUsageResponseWindow: Decodable {
    let utilization: Double
    let resetsAt: String

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }
}

// A model-scoped rate-limit entry from the usage API's `limits` array; the app
// only reads its percent/reset for the Fable weekly window.
private struct ClaudeUsageLimit: Decodable {
    let percent: Double
    let resetsAt: String?
    let scope: ClaudeUsageLimitScope?

    enum CodingKeys: String, CodingKey {
        case percent
        case resetsAt = "resets_at"
        case scope
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        percent = try container.decode(Double.self, forKey: .percent)
        scope = try container.decodeIfPresent(ClaudeUsageLimitScope.self, forKey: .scope)
        // Lossy: a present-but-wrong-type `resets_at` (e.g. a number instead of
        // an ISO string) degrades this field to nil — shown as "reset unknown" —
        // instead of throwing and dropping the whole Fable row.
        resetsAt = try? container.decodeIfPresent(String.self, forKey: .resetsAt)
    }
}

private struct ClaudeUsageLimitScope: Decodable {
    let model: ClaudeUsageLimitModel?
}

private struct ClaudeUsageLimitModel: Decodable {
    let displayName: String?

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
    }
}

// The usage API emits ISO 8601 with 6-digit fractional seconds
// (2026-07-04T06:10:00.229359+00:00); ISO8601DateFormatter's
// .withFractionalSeconds only reliably parses exactly 3, so other
// fraction lengths are normalized before parsing.
private func claudeUsageResetDate(from string: String) -> Date? {
    let plain = ISO8601DateFormatter()
    if let date = plain.date(from: string) {
        return date
    }

    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: string) {
        return date
    }

    if let normalized = normalizingFractionalSeconds(string, to: 3) {
        return fractional.date(from: normalized)
    }

    return nil
}

private func normalizingFractionalSeconds(_ string: String, to digits: Int) -> String? {
    guard let dotIndex = string.firstIndex(of: ".") else {
        return nil
    }

    let fractionStart = string.index(after: dotIndex)
    var fractionEnd = fractionStart
    while fractionEnd < string.endIndex, string[fractionEnd].isNumber {
        fractionEnd = string.index(after: fractionEnd)
    }

    let fraction = string[fractionStart..<fractionEnd]
    guard !fraction.isEmpty, fraction.count != digits else {
        return nil
    }

    let normalized = fraction.count > digits
        ? String(fraction.prefix(digits))
        : fraction.padding(toLength: digits, withPad: "0", startingAt: 0)

    return string.replacingCharacters(in: fractionStart..<fractionEnd, with: normalized)
}

private struct CodexUsageResponse: Decodable {
    let rateLimit: CodexRateLimit

    enum CodingKeys: String, CodingKey {
        case rateLimit = "rate_limit"
    }
}

private extension CredentialIdentifier {
    var keychainService: String {
        switch self {
        case .claude:
            return "Claude Code-credentials"
        case .codex:
            return "Codex Auth"
        }
    }
}

private struct ClaudeStoredCredential: Decodable {
    let claudeAiOauth: OAuth

    struct OAuth: Decodable {
        let accessToken: String
        // Claude Code stores this as epoch milliseconds.
        let expiresAt: Double

        var hasUsableAccessToken: Bool {
            !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

private struct CodexStoredCredential: Decodable {
    let tokens: Tokens

    struct Tokens: Decodable {
        let accessToken: String
        let accountID: String?

        var hasRequiredValues: Bool {
            !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var normalizedAccountID: String? {
            guard let accountID else {
                return nil
            }

            let trimmed = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case accountID = "account_id"
        }
    }
}

private struct CodexRateLimit: Decodable {
    let primaryWindow: CodexRateLimitWindow?
    let secondaryWindow: CodexRateLimitWindow?

    enum CodingKeys: String, CodingKey {
        case primaryWindow = "primary_window"
        case secondaryWindow = "secondary_window"
    }

    /// Weekly quota. Secondary is weekly when present, unless it is explicitly
    /// the 5-hour window. Primary is weekly only when `limit_window_seconds`
    /// is 7 days — a bare 5h primary must fail the weekly read.
    var weeklyWindow: CodexRateLimitWindow? {
        if let secondaryWindow, !secondaryWindow.isFiveHourWindow {
            return secondaryWindow
        }
        guard let primaryWindow, primaryWindow.isWeeklyWindow else {
            return nil
        }
        return primaryWindow
    }

    /// Restored 5-hour quota. Only an explicit 18_000-second window counts.
    /// A missing duration is not treated as 5 hours.
    var fiveHourWindow: CodexRateLimitWindow? {
        if let primaryWindow, primaryWindow.isFiveHourWindow {
            return primaryWindow
        }
        if let secondaryWindow, secondaryWindow.isFiveHourWindow {
            return secondaryWindow
        }
        return nil
    }
}

private struct JWTPayload: Decodable {
    let exp: TimeInterval
}

private func expiryDate(fromJWT token: String) throws -> Date {
    let segments = token.split(separator: ".", omittingEmptySubsequences: false)
    guard segments.count >= 2 else {
        throw UsageParsingError.parseFailure
    }

    let payloadSegment = String(segments[1])
    guard let payloadData = Data(base64URLEncoded: payloadSegment) else {
        throw UsageParsingError.parseFailure
    }

    do {
        let payload = try JSONDecoder().decode(JWTPayload.self, from: payloadData)
        return Date(timeIntervalSince1970: payload.exp)
    } catch {
        throw UsageParsingError.parseFailure
    }
}

private struct CodexRateLimitWindow: Decodable {
    let resetAt: TimeInterval
    let usedPercent: Int
    let limitWindowSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case resetAt = "reset_at"
        case usedPercent = "used_percent"
        case limitWindowSeconds = "limit_window_seconds"
    }

    /// Live primary-as-weekly responses report a 7-day window (604800 s).
    var isWeeklyWindow: Bool {
        limitWindowSeconds == 604_800
    }

    /// Five-hour quota. 18000 s is 5 hours; nothing else is.
    var isFiveHourWindow: Bool {
        limitWindowSeconds == 18_000
    }
}

private func usageWindow(usedPercentage: Double, resetAt: TimeInterval) -> UsageWindow {
    UsageWindow(
        percentRemaining: percentRemaining(fromUsedPercentage: usedPercentage),
        resetsAt: Date(timeIntervalSince1970: resetAt)
    )
}

private func usageWindow(codexWindow: CodexRateLimitWindow) -> UsageWindow {
    usageWindow(
        usedPercentage: Double(codexWindow.usedPercent),
        resetAt: codexWindow.resetAt
    )
}

// Clamp before converting to Int: extreme doubles (1e300) would trap in Int().
private func percentRemaining(fromUsedPercentage usedPercentage: Double) -> Int {
    if usedPercentage <= 0 {
        return 100
    }

    if usedPercentage >= 100 {
        return 0
    }

    return 100 - Int(usedPercentage.rounded())
}

private func staleReason(forHTTPStatusCode statusCode: Int) -> StaleReason {
    if statusCode == 401 {
        return .tokenExpired
    }

    return .networkError
}

private extension ProviderUsage {
    func remainingDisplay(for provider: ProviderID) -> String {
        switch provider {
        case .claude:
            let leadingSlots = "\(fiveHour.percentRemaining.map(String.init) ?? "--")/\(weekly.percentRemaining.map(String.init) ?? "--")"
            // The model-scoped weekly window is appended only when the payload
            // reported one, so the bar and the dropdown show this window
            // together or not at all — `DropdownViewModel` maps its Fable row
            // from the same optional and likewise draws no placeholder, unlike
            // Go's monthly slot which is always present. A fixed third slot
            // would also sit permanently empty for anyone served by the
            // statusline-cache fallback, which carries no scoped window at
            // all. The cost is that the slot appears and disappears when the
            // winning source changes between polls.
            guard let fable else {
                return leadingSlots
            }

            return "\(leadingSlots)/\(fable.percentRemaining.map(String.init) ?? "--")"
        case .codex:
            // Claude-style 5h/weekly when the payload carries a five-hour
            // window. Omit that slot when it does not, rather than dashing it.
            guard let fiveHourRemaining = fiveHour.percentRemaining else {
                return weekly.percentRemaining.map(String.init) ?? "--"
            }
            let weeklyRemaining = weekly.percentRemaining.map(String.init) ?? "--"
            return "\(fiveHourRemaining)/\(weeklyRemaining)"
        case .gemini:
            let shared = [fiveHour.percentRemaining, weekly.percentRemaining]
            if let model = geminiModelWeekly?.percentRemaining {
                return (shared + [model]).map { $0.map(String.init) ?? "--" }.joined(separator: "/")
            }
            let windows = shared.compactMap { $0 }
            return windows.isEmpty ? "--" : windows.map(String.init).joined(separator: "/")
        case .openCodeGo:
            return "\(fiveHour.percentRemaining.map(String.init) ?? "--")/\(weekly.percentRemaining.map(String.init) ?? "--")/\(monthly?.percentRemaining.map(String.init) ?? "--")"
        case .openCodeCredits, .kimi, .xai, .cloudflare:
            // Current Balance (wallet), not monthly remaining. Rounded
            // down: a balance display must never claim money the user
            // doesn't have (percent segments round to nearest, but that
            // convention overstates a dollar figure by up to $0.50).
            // Int(exactly:) instead of Int(): a finite-but-huge upstream
            // balance (> Int.max after rounding) must degrade to the
            // placeholder, not trap and crash the whole menu bar.
            return credits.flatMap { Int(exactly: $0.balanceUSD.rounded(.down)).map { "$\($0)" } } ?? "--"
        case .miniMax:
            return "\(fiveHour.percentRemaining.map(String.init) ?? "--")/\(weekly.percentRemaining.map(String.init) ?? "--")"
        case .cursor:
            let otherModels = monthly?.percentRemaining.map(String.init) ?? "--"
            let pools: String
            if let cursorModels = weekly.percentRemaining {
                pools = "\(cursorModels)/\(otherModels)"
            } else {
                pools = otherModels
            }
            // Grok Bot is a third slot only when Sand reported an included
            // limit, matching Claude Fable: omit rather than dash.
            guard let grokBot else {
                return pools
            }
            return "\(pools)/\(grokBot.percentRemaining.map(String.init) ?? "--")"
        }
    }
}

private func remainingPlaceholder(for provider: ProviderID) -> String {
    switch provider {
    case .claude:
        return "--/--"
    case .codex:
        return "--"
    case .openCodeGo:
        return "--/--/--"
    case .openCodeCredits:
        return "--"
    case .miniMax:
        return "--/--"
    case .cursor:
        return "--/--"
    case .kimi, .xai, .cloudflare, .gemini:
        return "--"
    }
}

private extension ProviderID {
    var symbol: String {
        switch self {
        case .claude:
            return "*"
        case .codex:
            return "#"
        case .openCodeGo:
            return "G"
        case .openCodeCredits:
            return "Oc"
        case .miniMax:
            return "Mx"
        case .cursor:
            return "Cu"
        case .kimi:
            return "Km"
        case .xai:
            return "Xa"
        case .cloudflare:
            return "Cf"
        case .gemini:
            return "Gm"
        }
    }
}

func codexKeychainAccount(codexHomePath: String) -> String {
    "cli|\(codexHomeHashPrefix(codexHomePath: codexHomePath))"
}

private func defaultCodexHomePath() -> String {
    let environment = ProcessInfo.processInfo.environment

    return environment["CODEX_HOME"] ?? "\(environment["HOME"] ?? NSHomeDirectory())/.codex"
}

private func codexHomeHashPrefix(codexHomePath: String) -> String {
    let canonicalPath = URL(fileURLWithPath: codexHomePath)
        .standardizedFileURL
        .resolvingSymlinksInPath()
        .path
    let digest = SHA256.hash(data: Data(canonicalPath.utf8))

    return digest
        .prefix(8)
        .map { String(format: "%02x", $0) }
        .joined()
}

private extension Data {
    init?(base64URLEncoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")

        let paddingCount = (4 - base64.count % 4) % 4
        base64.append(String(repeating: "=", count: paddingCount))

        self.init(base64Encoded: base64)
    }
}
