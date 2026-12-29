import AppKit
import SwiftUI
import UsageCore

struct MenuBarContentView: View {
    @Bindable var model: UsageBarShellModel
    @Environment(\.openSettings) private var openSettings
    static let cursorUsageDashboard = URL(string: "https://cursor.com/dashboard/usage")!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.dropdownViewModel.rows) { row in
                ProviderUsageRowView(row: row)
            }

            if model.showsCursorDashboard {
                HStack {
                    ProviderIconView(provider: .cursor, size: 16)
                    Text("Cursor")
                        .font(.headline)
                        .accessibilityIdentifier(AccessibilityID.menuBarProvider(.cursor))
                    Spacer()
                    Link("Open usage dashboard", destination: Self.cursorUsageDashboard)
                        .font(.caption)
                        .accessibilityLabel("Open Cursor usage dashboard")
                }
            }

            Divider()

            HStack {
                Button("Refresh now") {
                    Task {
                        await model.refreshNow()
                    }
                }
                .accessibilityIdentifier(AccessibilityID.menuBarRefresh)

                Spacer()

                Text(lastUpdatedText)
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .accessibilityIdentifier(AccessibilityID.menuBarUpdated)
            }

            Divider()

            HStack {
                Button {
                    model.presentSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings")
                .accessibilityLabel("Settings")
                .accessibilityIdentifier(AccessibilityID.menuBarSettings)
                .keyboardShortcut(",", modifiers: .command)

                Spacer()

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .accessibilityIdentifier(AccessibilityID.menuBarQuit)
                .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(14)
        .frame(width: 320)
        .modifier(MenuBarWindowFit())
        .onAppear {
            model.setSettingsOpener {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openSettings()
            }
        }
    }

    private var lastUpdatedText: String {
        model.dropdownViewModel.updatedLabel ?? "Not updated yet"
    }
}

private struct ProviderUsageRowView: View {
    let row: DropdownProviderRow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProviderIconView(provider: row.provider, size: 16)
                Text(row.providerName)
                    .font(.headline)
                    .accessibilityIdentifier(AccessibilityID.menuBarProvider(row.provider))
                Spacer()
                if let staleMessage = row.staleMessage {
                    Text(staleMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AccessibilityID.menuBarProviderStale(row.provider))
                }
            }

            if let fiveHour = row.fiveHour {
                UsageWindowRowView(
                    row: fiveHour,
                    provider: row.provider,
                    window: .fiveHour
                )
            }
            if let weekly = row.weekly {
                UsageWindowRowView(
                    row: weekly,
                    provider: row.provider,
                    window: .weekly
                )
            }
            if let monthly = row.monthly {
                UsageWindowRowView(
                    row: monthly,
                    provider: row.provider,
                    window: .monthly
                )
            }
            if let fable = row.fable {
                UsageWindowRowView(
                    row: fable,
                    provider: row.provider,
                    window: .fable
                )
            }
            if let grokBot = row.grokBot {
                UsageWindowRowView(
                    row: grokBot,
                    provider: row.provider,
                    window: .grokBot
                )
            }
            if let geminiModel = row.geminiModelWeekly {
                UsageWindowRowView(row: geminiModel, provider: row.provider, window: .geminiModel)
            }
            if let credits = row.credits {
                CreditsRowView(row: credits, provider: row.provider)
            }
        }
        .foregroundStyle(row.isStale ? .secondary : .primary)
    }
}

private struct CreditsRowView: View {
    let row: DropdownCreditsRow
    let provider: ProviderID

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.title)
                    .frame(width: provider == .cloudflare ? nil : 52, alignment: .leading)
                    .accessibilityIdentifier(AccessibilityID.menuBarProviderCredits(provider))
                Text(row.amountLabel)
                    .monospacedDigit()
                    .accessibilityIdentifier(AccessibilityID.menuBarProviderCreditsAmount(provider))
                Spacer()
                if let remainingLabel = row.remainingLabel {
                    Text(remainingLabel)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(
                            AccessibilityID.menuBarProviderCreditsRemaining(provider)
                        )
                }
            }
            .font(.caption)

            if let barFraction = row.barFraction {
                ProgressView(value: barFraction)
                    .progressViewStyle(.linear)
                    .accessibilityIdentifier(AccessibilityID.menuBarProviderCreditsBar(provider))
                    .accessibilityValue(row.remainingLabel ?? row.amountLabel)
            }
        }
    }
}

private struct UsageWindowRowView: View {
    let row: DropdownUsageWindowRow
    let provider: ProviderID
    let window: AccessibilityID.WindowKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.title)
                    .frame(width: 52, alignment: .leading)
                    .accessibilityIdentifier(AccessibilityID.menuBarWindow(provider, window))
                Text(row.percentLabel)
                    .monospacedDigit()
                    .accessibilityIdentifier(AccessibilityID.menuBarWindowPercent(provider, window))
                Spacer()
                Text(row.countdownLabel)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(AccessibilityID.menuBarWindowCountdown(provider, window))
            }
            .font(.caption)

            ProgressView(value: row.barFraction)
                .progressViewStyle(.linear)
                .accessibilityIdentifier(AccessibilityID.menuBarWindowBar(provider, window))
                .accessibilityValue(row.percentLabel)
        }
    }
}
