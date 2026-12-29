import Testing
import UsageCore
@testable import AIUsageBarApp

extension HostedUITests {
    @Test func dropdownRendersTheEnabledWeeklyOnlyGeminiReading() {
        let host = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.gemini, visible: true)
            let usage = ProviderUsage(
                fiveHour: UsageWindow(percentRemaining: nil, resetsAt: nil),
                weekly: UsageWindow(percentRemaining: 64, resetsAt: uiTestNow.addingTimeInterval(7200))
            )
            let model = shellModel(appState: appState([.gemini: .fresh(usage, asOf: uiTestNow)]), settingsStore: store)
            return UITestHost.dropdown(MenuBarContentView(model: model))
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        #expect(pollUntil { ax.exists(AccessibilityID.menuBarProvider(.gemini)) })
        #expect(ax.exists(AccessibilityID.menuBarWindow(.gemini, .weekly)))
        #expect(ax.firstValue(containing: "64% remaining") != nil)
        #expect(!ax.exists(AccessibilityID.menuBarWindow(.gemini, .fiveHour)))
        #expect(!ax.exists(AccessibilityID.menuBarWindow(.gemini, .geminiModel)))
    }
}
