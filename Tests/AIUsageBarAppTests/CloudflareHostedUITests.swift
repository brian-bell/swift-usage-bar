import SwiftUI
import Testing
import UsageCore

@testable import AIUsageBarApp

extension HostedUITests {
    @Test func cloudflareSettingsPublishesTheAccountAndSecureTokenFields() {
        let host = onMain {
            let model = shellModel()
            var draft = AppSettingsDraft.capture(from: model)
            draft.providerVisibility[.cloudflare] = true
            return UITestHost.settings(ProvidersSettingsPane(
                draft: .constant(draft), expandedProviders: .constant([.cloudflare]),
                statusRows: model.providerStatusViewModel(stagedVisibility: draft.providerVisibility).rows
            ))
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)

        // SWUB-4: enabling Cloudflare reveals an account ID and a masked token, not an ordinary text field.
        #expect(pollUntil { ax.snapshot(label: "Cloudflare account ID")?.role == "AXTextField" })
        #expect(ax.snapshot(label: "Cloudflare API token")?.subrole == "AXSecureTextField")
    }

    @Test func cloudflareDropdownRendersOnlyTheCreditRow() {
        let host = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.cloudflare, visible: true)
            let emptyWindow = UsageWindow(percentRemaining: nil, resetsAt: nil)
            let usage = ProviderUsage(fiveHour: emptyWindow, weekly: emptyWindow,
                                      credits: CreditBalance(balanceUSD: 12.505))
            return UITestHost.dropdown(MenuBarContentView(model: shellModel(
                appState: appState([.cloudflare: .fresh(usage, asOf: uiTestNow)]), settingsStore: store
            )))
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)

        // SWUB-4: this is one dollar row, not a monthly credit limit or a percentage window.
        #expect(pollUntil { ax.exists(AccessibilityID.menuBarProviderCreditsAmount(.cloudflare)) })
        #expect(!ax.exists(AccessibilityID.menuBarWindow(.cloudflare, .weekly)))
        #expect(!ax.exists(AccessibilityID.menuBarProviderCreditsBar(.cloudflare)))
    }
}
