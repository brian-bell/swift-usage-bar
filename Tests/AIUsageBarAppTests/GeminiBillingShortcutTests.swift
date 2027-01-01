import Foundation
import Testing
import UsageCore

@testable import AIUsageBarApp

extension HostedUITests {
    // The approved AI Studio shortcut is opt-in, with its own Settings control.
    @Test func geminiBillingSettingStartsOff() throws {
        let host = onMain {
            UITestHost.settings(AppSettingsView(model: shellModel()))
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil { ax.snapshot(label: "Launch at login") != nil })
        let toggle = try #require(ax.snapshot(label: "Show Gemini API billing link"))
        #expect(toggle.role == "AXCheckBox")
        #expect(toggle.value == "0")
    }

    enum AntigravityState: CaseIterable {
        case disabled, missingCLI, stale
    }

    // The approved shortcut must remain available without a live Antigravity reading.
    @Test(arguments: AntigravityState.allCases)
    func geminiBillingShortcutFollowsOnlyItsOwnSetting(antigravity: AntigravityState) throws {
        let suite = "GeminiBillingShortcutTests.\(UUID().uuidString)"
        let (host, model) = onMain {
            let store = SettingsStore(defaults: isolatedDefaults(suiteName: suite))
            store.setProvider(.gemini, visible: antigravity != .disabled)
            let state: ProviderState = switch antigravity {
            case .disabled: .hidden
            case .missingCLI: .stale(last: nil, reason: .gemini(.cliMissing))
            case .stale:
                .stale(last: ProviderUsage(
                    fiveHour: .init(percentRemaining: nil, resetsAt: nil),
                    weekly: .init(percentRemaining: 64, resetsAt: uiTestNow.addingTimeInterval(7_200))
                ), reason: .gemini(.quotaUnavailable))
            }
            let model = shellModel(appState: appState([.gemini: state]), settingsStore: store)
            return (UITestHost.dropdown(MenuBarContentView(model: model)), model)
        }
        defer {
            onMain { host.close() }
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let ax = AXQuery(windowTitle: host.windowTitle)
        let label = "Open Gemini API billing"
        try #require(pollUntil { ax.exists(AccessibilityID.menuBarRefresh) })
        #expect(ax.snapshot(label: label) == nil)

        let quotaSegments = onMain { model.menuBarSegments }
        onMain {
            var draft = AppSettingsDraft.capture(from: model)
            draft.showsGeminiBillingLink = true
            draft.apply(to: model)
        }
        #expect(pollUntil { ax.snapshot(label: label) != nil })
        #expect(ax.snapshot(label: label)?.url?.absoluteString == "https://aistudio.google.com/billing")
        #expect(onMain { model.menuBarSegments } == quotaSegments)

        onMain {
            var draft = AppSettingsDraft.capture(from: model)
            draft.showsGeminiBillingLink = false
            draft.apply(to: model)
        }
        #expect(pollUntil { ax.snapshot(label: label) == nil })
    }
}

// The approved opt-in follows the app's staged OK/Cancel settings behavior.
@Test @MainActor func geminiBillingPreferencePersistsOnlyWhenApplied() {
    withIsolatedDefaults { defaults in
        let model = shellModel(settingsStore: SettingsStore(defaults: defaults))
        var draft = AppSettingsDraft.capture(from: model)
        draft.showsGeminiBillingLink = true
        #expect(!model.showsGeminiBillingLink)

        draft.apply(to: model)
        let reopenedModel = shellModel(settingsStore: SettingsStore(defaults: defaults))
        var reopenedDraft = AppSettingsDraft.capture(from: reopenedModel)
        #expect(reopenedDraft.showsGeminiBillingLink)

        reopenedDraft.showsGeminiBillingLink = false
        reopenedDraft.apply(to: reopenedModel)
        let resetModel = shellModel(settingsStore: SettingsStore(defaults: defaults))
        #expect(!AppSettingsDraft.capture(from: resetModel).showsGeminiBillingLink)
    }
}
