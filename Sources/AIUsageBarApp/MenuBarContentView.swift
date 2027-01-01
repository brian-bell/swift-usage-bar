import AppKit
import SwiftUI
import UsageCore

struct MenuBarContentView: View {
    @Bindable var model: UsageBarShellModel
    @Environment(\.openSettings) private var openSettings
    static let cursorUsageDashboard = URL(string: "https://grok.com/dashboard/usage")!
    private static let geminiBillingDashboard = URL(string: "https://aistudio.google.com/billing")!

    var body: some View {
        let rows = model.dropdownViewModel.rows
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows) { row in
                ProviderUsageRowView(row: row)
            }

            if model.isProviderVisible(.cursor), !rows.contains(where: { $0.provider == .cursor }) {
                HStack {
                    ProviderIconView(provider: .cursor, size: 16)
                    Text("Grok")
                        .font(.headline)
                        .accessibilityIdentifier(AccessibilityID.menuBarProvider(.cursor))
                    Spacer()
                    CursorDashboardLink()
                }
            }

            if model.showsGeminiBillingLink {
                Link("Open Gemini API billing", destination: Self.geminiBillingDashboard)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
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
                if row.provider == .cursor {
                    CursorDashboardLink()
                } else if let staleMessage = row.staleMessage {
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
                    window: .weekly,
                    greysProgress: row.provider == .cursor && row.isStale
                )
            }
            if let monthly = row.monthly {
                UsageWindowRowView(
                    row: monthly,
                    provider: row.provider,
                    window: .monthly,
                    greysProgress: row.provider == .cursor && row.isStale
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
            if row.provider == .cursor, let message = row.staleMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(AccessibilityID.menuBarProviderStale(.cursor))
            }
        }
        .foregroundStyle(row.isStale ? .secondary : .primary)
    }
}

private struct CursorDashboardLink: View {
    var body: some View {
        Link("Open usage dashboard", destination: MenuBarContentView.cursorUsageDashboard)
            .font(.caption)
            .foregroundStyle(Color.accentColor)
            .accessibilityLabel("Open Grok usage dashboard")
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
    var greysProgress = false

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

            Group {
                if provider == .cursor {
                    ProgressView(value: row.barFraction)
                        .tint(greysProgress ? .gray : .accentColor)
                } else {
                    ProgressView(value: row.barFraction)
                }
            }
            .progressViewStyle(.linear)
            .accessibilityIdentifier(AccessibilityID.menuBarWindowBar(provider, window))
            .accessibilityValue(row.percentLabel)
        }
    }
}
