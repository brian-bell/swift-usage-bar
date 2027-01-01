import AppKit
import SwiftUI
import Testing
import UsageCore

@testable import AIUsageBarApp

extension HostedUITests {
    // A reported stale Gemini disclosure pushed Cancel and OK below the Settings window.
    @Test(arguments: SettingsTab.allCases, [240, 616])
    func settingsFooterFitsWithLongPaneContent(tab: SettingsTab, height: Int) throws {
        let suite = "SettingsFooterLayoutTests.\(UUID().uuidString)"
        let host = onMain {
            let defaults = isolatedDefaults(suiteName: suite)
            let store = SettingsStore(defaults: defaults)
            store.setProvider(.gemini, visible: true)
            store.warningThresholds = [50, 30, 20, 10, 5]
            let state = staleState(provider: .gemini, last: nil, reason: .gemini(.cliUnavailable), others: [
                .codex: .fresh(uiTestCodexUsage, asOf: uiTestNow),
                .claude: .fresh(uiTestClaudeUsage, asOf: uiTestNow),
            ])
            let model = shellModel(appState: state, settingsStore: store)
            let root = AppSettingsView(model: model, openingTab: tab)
                .environment(\.colorScheme, .dark)
                .frame(width: UITestHost.settingsWidth, height: CGFloat(height), alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipped()
            let host = UITestHost(root: root, size: NSSize(width: UITestHost.settingsWidth, height: CGFloat(height)))
            host.hostingView.window?.appearance = NSAppearance(named: .darkAqua)
            return host
        }
        defer {
            onMain { host.close() }
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil {
            switch tab {
            case .general: ax.snapshot(label: "Refresh every") != nil
            case .providers: ax.firstValue(containing: "Antigravity usage check failed") != nil
            case .notifications: ax.snapshot(label: "Add warning") != nil
            }
        }, "Selected \(tab.title) pane did not publish its fixture.\n\(ax.dumpIdentifiers())")

        let window = try #require(ax.windowFrame())
        let viewport = try #require(ax.snapshot(role: "AXScrollArea")?.frame)
        for id in [AccessibilityID.settingsCancel, AccessibilityID.settingsOK] {
            let button = try #require(ax.snapshot(id: id))
            #expect(button.enabled == true)
            let frame = try #require(button.frame)
            #expect(!frame.isEmpty && window.contains(frame), "\(id) at \(frame) must fit inside \(window)")
            #expect(viewport.maxY <= frame.minY)
            #expect(ax.hitIdentifier(at: CGPoint(x: frame.midX, y: frame.midY)) == id)
        }
    }
}
