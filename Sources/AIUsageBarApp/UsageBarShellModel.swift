import Foundation
import Observation
import UsageCore

protocol UsageControlling: Sendable {
    func start() async
    func stop() async
    func refreshNow() async
    func setPollingInterval(_ interval: TimeInterval) async
}

enum CloudflareSettingsError: Error, Equatable {
    case invalidAccountID
    case tokenNotSaved

    var message: String {
        switch self {
        case .invalidAccountID: "Enter a Cloudflare account ID with exactly 32 hexadecimal characters."
        case .tokenNotSaved: "Could not save the Cloudflare API token in Keychain."
        }
    }
}

@MainActor
@Observable
final class UsageBarShellModel {
    let appState: AppState
    let settingsStore: SettingsStore
    let cursorDashboardOnly: Bool
    private let usageController: any UsageControlling
    private let launchAtLoginManager: any LaunchAtLoginManaging
    private let now: @MainActor () -> Date

    private(set) var pollInterval: TimeInterval
    private(set) var warningThresholds: [Int]
    private(set) var launchAtLoginEnabled: Bool
    private(set) var openCodeGoWorkspaceID: String?
    private(set) var xaiTeamID: String?
    private let xaiManagementKeyStore: any XAIManagementKeyStoring
    private let cloudflareTokenStore: (any CloudflareTokenStoring)?
    private var providerVisibility: [ProviderID: Bool]
    private var settingsOpener: (@MainActor () -> Void)?
    var launchAtLoginError: String?

    init(
        appState: AppState,
        settingsStore: SettingsStore,
        usageController: any UsageControlling,
        launchAtLoginManager: any LaunchAtLoginManaging,
        xaiManagementKeyStore: any XAIManagementKeyStoring = InMemoryXAIManagementKeyStore(),
        cloudflareTokenStore: (any CloudflareTokenStoring)? = nil,
        now: @escaping @MainActor () -> Date = Date.init,
        cursorDashboardOnly: Bool = true
    ) {
        self.appState = appState
        self.settingsStore = settingsStore
        self.usageController = usageController
        self.launchAtLoginManager = launchAtLoginManager
        self.xaiManagementKeyStore = xaiManagementKeyStore
        self.cloudflareTokenStore = cloudflareTokenStore
        self.now = now
        self.cursorDashboardOnly = cursorDashboardOnly
        self.pollInterval = settingsStore.pollInterval
        self.warningThresholds = settingsStore.warningThresholds
        self.launchAtLoginEnabled = launchAtLoginManager.status.isRegistered
        self.openCodeGoWorkspaceID = settingsStore.openCodeGoWorkspaceID
        self.xaiTeamID = settingsStore.xaiTeamID
        self.providerVisibility = Dictionary(uniqueKeysWithValues: ProviderID.allCases.map { provider in
            (provider, settingsStore.isProviderVisible(provider))
        })
        applyStoredProviderVisibility()
        applyLaunchAtLoginStatus()
    }

    func start() async {
        await usageController.start()
    }

    func stop() async {
        await usageController.stop()
    }

    func refreshNow() async {
        await usageController.refreshNow()
    }

    /// Installs the action that opens the Settings window. The view layer wires this to
    /// the SwiftUI `openSettings` environment action once the scene is available.
    func setSettingsOpener(_ opener: @escaping @MainActor () -> Void) {
        settingsOpener = opener
    }

    /// User intent: bring up the Settings dialog. No-op until an opener is installed.
    func presentSettings() {
        settingsOpener?()
    }

    func setPollInterval(_ interval: TimeInterval) {
        pollInterval = interval
        settingsStore.pollInterval = interval
        Task {
            await usageController.setPollingInterval(interval)
        }
    }

    func isProviderVisible(_ provider: ProviderID) -> Bool {
        providerVisibility[provider] ?? true
    }

    func setProvider(_ provider: ProviderID, visible: Bool) {
        providerVisibility[provider] = visible
        settingsStore.setProvider(provider, visible: visible)
        appState.setProvider(provider, visible: visible)
    }

    func setWarningThresholds(_ warningThresholds: [Int]) {
        // Normalize here, not just in the store: the persisted copy has always
        // been deduped/clamped/capped, and the in-memory copy must not diverge
        // from it (the Settings dialog re-captures from the model).
        let normalized = WarningThresholds.normalized(warningThresholds)
        self.warningThresholds = normalized
        settingsStore.warningThresholds = normalized
    }

    func setOpenCodeGoWorkspace(_ rawValue: String?) {
        let normalized = OpenCodeGoWorkspace.normalizedID(from: rawValue)
        openCodeGoWorkspaceID = normalized
        settingsStore.openCodeGoWorkspaceID = normalized
    }

    func setXAITeamID(_ rawValue: String?) {
        let normalized = XAITeamID.normalizedID(from: rawValue)
        xaiTeamID = normalized
        settingsStore.xaiTeamID = normalized
    }

    func setXAIManagementKey(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        try? xaiManagementKeyStore.write(trimmed)
    }

    var hasStoredXAIManagementKey: Bool {
        (try? xaiManagementKeyStore.read(mode: .background))?.isEmpty == false
    }

    func saveCloudflareSettings(accountID rawID: String, token rawToken: String) throws(CloudflareSettingsError) {
        let accountID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedID = CloudflareAccountID.normalizedID(from: accountID)
        guard accountID.isEmpty || normalizedID != nil else {
            throw .invalidAccountID
        }
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            guard let cloudflareTokenStore else { throw .tokenNotSaved }
            do {
                try cloudflareTokenStore.write(token)
            } catch {
                throw .tokenNotSaved
            }
        }
        if settingsStore.cloudflareAccountID != normalizedID {
            settingsStore.cloudflareAccountID = normalizedID
        }
    }

    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        do {
            try launchAtLoginManager.setEnabled(enabled)
            applyLaunchAtLoginStatus()
        } catch LaunchAtLoginError.requiresApproval {
            applyLaunchAtLoginStatus()
        } catch {
            launchAtLoginError = "Launch at login could not be updated."
        }
    }

    private func applyLaunchAtLoginStatus() {
        let status = launchAtLoginManager.status
        launchAtLoginEnabled = status.isRegistered
        settingsStore.launchAtLoginEnabled = status.isRegistered
        launchAtLoginError = status == .requiresApproval ? "Approve launch at login in System Settings." : nil
    }

    private func applyStoredProviderVisibility() {
        for (provider, visible) in providerVisibility where !visible {
            appState.setProvider(provider, visible: false)
        }
    }

    private func lastUpdatedDates() -> [ProviderID: Date] {
        Dictionary(uniqueKeysWithValues: ProviderID.allCases.compactMap { provider in
            guard let updatedAt = appState.lastUpdated(provider: provider) else {
                return nil
            }

            return (provider, updatedAt)
        })
    }
}

extension UsageBarShellModel {
    var menuBarSegments: [MenuBarTitleSegment] {
        MenuBarTitleFormatter.segments(automaticUsageStates)
    }

    private var automaticUsageStates: [ProviderID: ProviderState] {
        var states = appState.states
        if cursorDashboardOnly {
            states.removeValue(forKey: .cursor)
        }
        return states
    }

    var showsCursorDashboard: Bool {
        cursorDashboardOnly && isProviderVisible(.cursor)
    }

    var dropdownViewModel: DropdownViewModel {
        DropdownViewModel(
            states: automaticUsageStates,
            lastUpdatedAt: lastUpdatedDates(),
            now: now()
        )
    }

    /// Per-provider `State · method · age` status lines, plus the expandable
    /// retrieval chain behind each, for Settings › Providers.
    var providerStatusViewModel: ProviderStatusViewModel {
        providerStatusViewModel(stagedVisibility: [:])
    }

    /// Same rows, previewed against the Settings draft's staged visibility.
    ///
    /// Visibility is only committed on OK, but the disclosure has to react to the
    /// toggle immediately: turning a provider off must hide its chain, and
    /// turning one on must reveal it — otherwise OpenCode Go's workspace field,
    /// which now lives inside that disclosure, would be unreachable in the same
    /// visit that enables the provider.
    func providerStatusViewModel(
        stagedVisibility: [ProviderID: Bool]
    ) -> ProviderStatusViewModel {
        var states = appState.states
        var dataSources = appState.dataSources
        var chains = appState.chains
        var lastUpdatedAt = lastUpdatedDates()
        for (provider, isVisible) in stagedVisibility {
            if isVisible {
                // Staged on but not yet polled: no state at all, which renders
                // as `Checking…`. Everything the last poll before the provider
                // was hidden left behind has to go with it — a retained chain
                // would render a green "Used 3 h ago" step, and a retained
                // timestamp an age, directly under a row that says nothing has
                // reported yet. Whatever AppState still holds resurfaces once OK
                // actually makes the provider visible again.
                guard states[provider] == .hidden else { continue }
                states.removeValue(forKey: provider)
                dataSources.removeValue(forKey: provider)
                chains.removeValue(forKey: provider)
                lastUpdatedAt.removeValue(forKey: provider)
            } else {
                states[provider] = .hidden
            }
        }

        return ProviderStatusViewModel(
            states: states,
            dataSources: dataSources,
            chains: chains,
            lastUpdatedAt: lastUpdatedAt,
            workspaceID: openCodeGoWorkspaceID,
            xaiTeamID: xaiTeamID,
            hasStoredXAIManagementKey: hasStoredXAIManagementKey,
            now: now()
        )
    }
}

struct UsagePollerController: UsageControlling {
    let poller: UsagePoller

    func start() async {
        await poller.start()
    }

    func stop() async {
        await poller.shutdown()
    }

    func refreshNow() async {
        await poller.refreshNow()
    }

    func setPollingInterval(_ interval: TimeInterval) async {
        await poller.setPollingInterval(interval)
    }
}

extension UsageBarShellModel {
    static func live() -> UsageBarShellModel {
        let settingsStore = SettingsStore()
        let appState = AppState()
        let xaiKeyStore = KeychainXAIManagementKeyStore()
        let cloudflareTokenStore = KeychainCloudflareTokenStore()
        let providers = liveProviders(settingsStore: settingsStore, xaiKeyStore: xaiKeyStore,
                                      cloudflareTokenStore: cloudflareTokenStore)
        let notifier = ThresholdNotifier(sender: UserNotificationSender())
        let poller = UsagePoller(
            providers: providers,
            appState: appState,
            interval: settingsStore.pollInterval,
            wakeEvents: { WorkspaceWakeEvents.stream() },
            thresholdNotifier: notifier,
            thresholdProvider: { settingsStore.warningThresholds }
        )

        return UsageBarShellModel(
            appState: appState,
            settingsStore: settingsStore,
            usageController: UsagePollerController(poller: poller),
            launchAtLoginManager: SystemLaunchAtLoginManager(),
            xaiManagementKeyStore: xaiKeyStore,
            cloudflareTokenStore: cloudflareTokenStore
        )
    }

    static func liveProviders(
        settingsStore: SettingsStore,
        xaiKeyStore: any XAIManagementKeyStoring,
        cloudflareTokenStore: any CloudflareTokenStoring = KeychainCloudflareTokenStore()
    ) -> [ProviderID: any UsageProvider] {
        // Both OpenCode providers borrow the same Chrome session and share
        // one locked-down transport; each fetches and qualifies on its own.
        let openCodeSessionReader = ChromeOpenCodeSessionReader()
        let openCodeTransport = OpenCodeGoHTTPTransport()
        let openCodeWorkspaceOverride: @Sendable () -> String? = { settingsStore.openCodeGoWorkspaceID }

        return [
            .claude: ClaudeUsageProvider(
                credentialReader: ClaudeCredentialReader(
                    store: KeychainCredentialStore(),
                    fallbackStore: ClaudeCredentialsFileStore()
                ),
                cacheReader: ClaudeStatuslineCacheReader(
                    cacheURL: claudeStatuslineCacheURL(),
                    maximumAge: UsagePoller.defaultInterval * 3
                ),
                webSessionReader: ChromeClaudeWebSessionReader(),
                webTransport: ClaudeWebHTTPTransport()
            ),
            .codex: CodexUsageProvider(
                credentialReader: CodexCredentialReader(store: KeychainCredentialStore()),
                appServerReader: CodexAppServerUsageReader(
                    helperDiscovery: CodexDesktopHelperDiscovery(),
                    processLauncher: FoundationCodexAppServerProcessLauncher()
                )
            ),
            .openCodeGo: OpenCodeGoProvider(
                sessionReader: openCodeSessionReader,
                transport: openCodeTransport,
                workspaceOverride: openCodeWorkspaceOverride
            ),
            .openCodeCredits: OpenCodeCreditsProvider(
                sessionReader: openCodeSessionReader,
                transport: openCodeTransport,
                workspaceOverride: openCodeWorkspaceOverride
            ),
            .miniMax: MiniMaxUsageProvider(
                credentialReader: OpenCodeAuthFileCredentialReader(),
                transport: MiniMaxHTTPTransport()
            ),
            .kimi: KimiOpenPlatformUsageProvider(
                credentialReader: MoonshotAuthFileCredentialReader(),
                transport: KimiOpenPlatformHTTPTransport()
            ),
            .xai: XAIPrepaidUsageProvider(
                credentialReader: XAIManagementCredentialReader(
                    keyStore: xaiKeyStore,
                    teamID: { settingsStore.xaiTeamID }
                ),
                transport: XAIPrepaidHTTPTransport()
            ),
            .cloudflare: CloudflareCreditsProvider(
                tokenStore: cloudflareTokenStore,
                accountID: { settingsStore.cloudflareAccountID }
            ),
            .gemini: GeminiUsageProvider(),
        ]
    }

    private static func claudeStatuslineCacheURL() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["AI_USAGE_BAR_CLAUDE_STATUS_JSON"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }

        let homeDirectory = FileManager.default.homeDirectoryForCurrentUser
        let cacheRoot: URL
        if let xdgCacheHome = environment["XDG_CACHE_HOME"], !xdgCacheHome.isEmpty {
            cacheRoot = URL(fileURLWithPath: xdgCacheHome, isDirectory: true)
        } else {
            cacheRoot = homeDirectory.appendingPathComponent(".cache", isDirectory: true)
        }

        return cacheRoot
            .appendingPathComponent("ai-usage-bar", isDirectory: true)
            .appendingPathComponent("claude-status.json")
    }
}
