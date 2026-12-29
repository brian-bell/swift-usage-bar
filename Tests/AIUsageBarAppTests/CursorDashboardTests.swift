import AppKit
import SwiftUI
import Testing
import UsageCore

@testable import AIUsageBarApp

extension HostedUITests {
    @Test(arguments: [false, true])
    func cursorMenuKeepsDashboardBesideWeeklyReading(stale: Bool) throws {
        let usage = ProviderUsage(fiveHour: .init(percentRemaining: nil, resetsAt: nil),
                                  weekly: .init(percentRemaining: 57, resetsAt: uiTestNow.addingTimeInterval(33_120)))
        let state: ProviderState = stale ? .stale(last: usage, reason: .cursorCLI(.signInRequired))
            : .fresh(usage, asOf: uiTestNow)
        let (host, model) = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.cursor, visible: true)
            let model = UsageBarShellModel(appState: appState([.cursor: state]), settingsStore: store,
                usageController: RecordingUsageController(), launchAtLoginManager: RecordingLaunchAtLoginManager(),
                now: { uiTestNow })
            return (UITestHost.dropdown(MenuBarContentView(model: model).environment(\.colorScheme, .light)), model)
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil { ax.exists(AccessibilityID.menuBarProvider(.cursor)) })
        #expect(ax.snapshot(label: "Open Cursor usage dashboard") != nil)
        #expect(ax.exists(AccessibilityID.menuBarWindow(.cursor, .weekly)))
        #expect(ax.exists(AccessibilityID.menuBarWindowCountdown(.cursor, .weekly)))
        #expect(ax.exists(AccessibilityID.menuBarProviderStale(.cursor)) == stale)
        if stale { #expect(ax.firstValue(containing: "Sign in to Grok Build") != nil) }
        #expect(onMain { model.menuBarSegments.first { $0.provider == .cursor } }
                == MenuBarTitleSegment(provider: .cursor, value: "57", isStale: stale))
        onMain { model.setProvider(.cursor, visible: false) }
        #expect(pollUntil { ax.snapshot(label: "Open Cursor usage dashboard") == nil })
    }

    @Test func cursorWithoutAReadingStillOffersTheDashboard() throws {
        let host = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.cursor, visible: true)
            let state: ProviderState = .stale(last: nil, reason: .cursorCLI(.usageUnavailable))
            let model = shellModel(appState: appState([.cursor: state]), settingsStore: store)
            return UITestHost.dropdown(MenuBarContentView(model: model).environment(\.colorScheme, .light))
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil { ax.exists(AccessibilityID.menuBarProvider(.cursor)) })
        #expect(ax.snapshot(label: "Open Cursor usage dashboard") != nil)
        #expect(ax.firstValue(containing: "No Cursor usage reported") != nil)
        #expect(!ax.exists(AccessibilityID.menuBarWindow(.cursor, .weekly)))
        #expect(!ax.exists(AccessibilityID.menuBarWindow(.cursor, .monthly)))
    }

    @Test func cursorSettingsNamesTheCLIAndItsFailure() throws {
        let host = onMain {
            let store = SettingsStore(defaults: isolatedDefaults())
            store.setProvider(.cursor, visible: true)
            let state: ProviderState = .stale(last: nil, reason: .cursorCLI(.cliMissing))
            let model = shellModel(appState: appState([.cursor: state]), settingsStore: store)
            return UITestHost.settings(ProvidersSettingsPane(draft: .constant(.capture(from: model)),
                expandedProviders: .constant([.cursor]), statusRows: model.providerStatusViewModel.rows))
        }
        defer { onMain { host.close() } }
        let ax = AXQuery(windowTitle: host.windowTitle)
        try #require(pollUntil { ax.exists(role: "AXScrollArea") })
        #expect(ax.firstValue(containing: "Grok Build CLI") != nil)
        #expect(ax.firstValue(containing: "Grok Build not installed") != nil
                || ax.firstLabel(containing: "Grok Build not installed") != nil)
    }
}

@Test @MainActor
func cursorIsRegisteredForAutomaticUsage() {
    let settings = SettingsStore(defaults: isolatedDefaults())
    let providers = UsageBarShellModel.liveProviders(
        settingsStore: settings, xaiKeyStore: InMemoryXAIManagementKeyStore()
    )
    #expect(providers[.cursor] != nil)
}

@Test @MainActor
func staleCursorGlyphUsesTheTemplateAlphaWithoutChangingItsDimensions() throws {
    // Cursor's approved stale state keeps its number but dims it in the menu bar.
    let fresh = MenuBarTitleSegment(provider: .cursor, value: "~57", isStale: false)
    let stale = MenuBarTitleSegment(provider: .cursor, value: "57", isStale: true)
    let freshImage = try #require(MenuBarLabelImage.image(for: [fresh]))
    let staleImage = try #require(MenuBarLabelImage.image(for: [stale]))
    #expect(freshImage.size == staleImage.size)
    #expect(try peakAlpha(staleImage) < peakAlpha(freshImage))
}

@MainActor private func peakAlpha(_ image: NSImage) throws -> CGFloat {
    let data = try #require(image.tiffRepresentation)
    let pixels = try #require(NSBitmapImageRep(data: data))
    return (0..<pixels.pixelsHigh).lazy.flatMap { y in
        (0..<pixels.pixelsWide).lazy.compactMap { x in pixels.colorAt(x: x, y: y)?.alphaComponent }
    }.max() ?? 0
}
