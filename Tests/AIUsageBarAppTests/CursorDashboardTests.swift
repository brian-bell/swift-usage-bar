import SwiftUI
import Testing
import UsageCore

@testable import AIUsageBarApp

extension HostedUITests {
    @Test
    func cursorDashboardReplacesMenuParseFailure() throws {
        // The approved dashboard replaces the failed automatic meter.
        let (host, model) = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.cursor, visible: true)
            let model = UsageBarShellModel(
                appState: AppState(providerStates: [.cursor: .stale(last: nil, reason: .parseFailure)]),
                settingsStore: store,
                usageController: RecordingUsageController(),
                launchAtLoginManager: RecordingLaunchAtLoginManager()
            )
            let view = MenuBarContentView(model: model).environment(\.colorScheme, .light)
            return (UITestHost.dropdown(view), model)
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil { ax.exists(AccessibilityID.menuBarProvider(.cursor)) })
        let link = ax.snapshot(label: "Open Cursor usage dashboard")
        let stale = ax.exists(AccessibilityID.menuBarProviderStale(.cursor))
        print("Hosted Cursor menu: dashboard link=\(link != nil), parse error label=\(stale)")
        #expect(link != nil)
        #expect(!stale)
        #expect(!ax.exists(AccessibilityID.menuBarWindow(.cursor, .monthly)))
        #expect(onMain { model.menuBarSegments.allSatisfy { $0.provider != .cursor } })
        onMain { model.setProvider(.cursor, visible: false) }
        #expect(pollUntil { !ax.exists(AccessibilityID.menuBarProvider(.cursor)) })
    }

    @Test
    func cursorSettingsExplainsDashboardMode() throws {
        // The existing toggle controls the approved dashboard link, not a poller.
        let host = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.cursor, visible: true)
            let model = UsageBarShellModel(
                appState: AppState(providerStates: [.cursor: .stale(last: nil, reason: .parseFailure)]),
                settingsStore: store,
                usageController: RecordingUsageController(),
                launchAtLoginManager: RecordingLaunchAtLoginManager()
            )
            return UITestHost.settings(
                ProvidersSettingsPane(
                    draft: .constant(.capture(from: model)),
                    expandedProviders: .constant([.cursor]),
                    statusRows: model.providerStatusViewModel.rows,
                    cursorDashboardOnly: model.cursorDashboardOnly
                )
                .environment(\.colorScheme, .light)
            )
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil { ax.exists(role: "AXScrollArea") })
        // Provider rows flatten AX identifiers in hosted Settings; static text
        // may appear as an AX value rather than the combined status label.
        let dashboard = pollUntil {
            ax.firstValue(containing: "Dashboard only") != nil
                || ax.firstLabel(containing: "Dashboard only") != nil
        }
        print("Hosted Cursor settings: dashboard only=\(dashboard)")
        #expect(dashboard, "Cursor status missing. Tree:\n\(ax.dumpIdentifiers())")
    }
}

@Test @MainActor
func cursorDashboardDoesNotRegisterAnAutomaticProvider() {
    // The approved dashboard must never read Cursor credentials on any poll.
    let settings = SettingsStore(defaults: isolatedDefaults())
    settings.setProvider(.cursor, visible: true)
    let providers = UsageBarShellModel.liveProviders(
        settingsStore: settings,
        xaiKeyStore: InMemoryXAIManagementKeyStore()
    )
    #expect(providers[.cursor] == nil)
}
